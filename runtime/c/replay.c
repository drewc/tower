/*
** replay.c - record a run, do exactly the same again, and go back in it
** =====================================================================
**
** Only with -DREPLAY: `tower record`, `tower replay`, `tower debug --replay`. See
** docs/REPLAY.md. The idea:
**
**  - The tests for space that generated code passes are counted (vm.h). This number
**    is the *time* of a run. It says exactly where we are, and does not depend on the
**    collector or on where objects are.
**  - There is one processor, and no other OS thread. A time slice is a number of tests.
**  - So the only things that a program does not determine are results of system calls,
**    which it makes at places that it does determine. They go to a log.
**
** To go back to a time, a copy of the process made before (with fork: a checkpoint of
** everything, at no cost) runs forward to it.
*/
#define _GNU_SOURCE
#include "runtime.h"

#ifndef REPLAY

SEGMENT(rt_replay) { RETURN(FALSE); }                   /* (%replay operation a b): #f, we cannot */

#else

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <semaphore.h>
#include <signal.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include "compat.h"

/*
** What we are doing. In a debugger (LIVE), the program has stopped, and time with it:
** system calls are real. FLUSHING is the moment before, for output that is still in
** the buffers of the program.
*/
static enum { OFF, RECORD, PLAY, FLUSHING, LIVE } mode;

int replay_playing(void) { return mode == PLAY; }


/* ---- Time ------------------------------------------------------------------------------- */

static long start, armed;                               /* at time `start`, there was fuel for `armed` tests */
static long slice_end;
static word seed, random_state;                         /* 0: all slices have the same length */
static volatile sig_atomic_t signals, in_event;
static int exhausted;                                   /* too little memory, and the program does not know yet */

static long now(void)
{
    if (mode == FLUSHING || mode == LIVE) return start;
    for (;;) {                                          /* a signal may change them: see replay_signal */
        int before = signals;
        long t = start + armed - (vm.fuel > 0 ? vm.fuel : 0);
        if (before == signals) return t;
    }
}

/* The next slice. Different lengths, from 2^10 to 2^20, make different runs of a program with threads. */
static void next_slice(long t)
{
    long length = 1 << 19;
    if (random_state) {
        random_state ^= random_state << 13, random_state ^= random_state >> 7, random_state ^= random_state << 17;
        length = 1L << (10 + random_state % 10);
        length += (random_state >> 32) % length;
    }
    slice_end = t + length;
}

static void arm(void);


/* ---- The log ------------------------------------------------------------------------------ */

/*
** A sequence of events: a letter, the time since the event before, and what it says,
** all numbers in as few bytes as possible, 7 bits in each. The file is mapped into
** memory, and so survives whatever happens to us; it ends with a zero.
*/
#define CHUNK  ((size_t)1 << 20)
static unsigned char *record, *at;
static size_t record_size;
static int record_file = -1;
static long event_time, event_places;                   /* of the last event */
static long places;                                     /* where something could happen, see replay_optional */

static void put_byte(int b)
{
    if (at + 1 >= record + record_size) {
        size_t used = at - record;
        if (ftruncate(record_file, record_size + CHUNK)) fatal("cannot write the log");
#ifdef __linux__
        record = mremap(record, record_size, record_size + CHUNK, MREMAP_MAYMOVE);
#else
        munmap(record, record_size);                    /* it is a file: map it again */
        record = mmap(NULL, record_size + CHUNK, PROT_READ | PROT_WRITE, MAP_SHARED, record_file, 0);
#endif
        if (record == MAP_FAILED) record = 0, fatal("cannot write the log");
        record_size += CHUNK;
        at = record + used;
    }
    *at++ = b;
}
static void put_number(word n)
{
    for (; n >= 128; n >>= 7) put_byte(n | 128);
    put_byte(n);
}
static word get_number(void)
{
    word n = 0;
    int shift = 0;
    do n |= (word)(*at & 127) << shift, shift += 7; while (*at++ & 128 && shift < 70);
    return n;
}
/* Numbers with a sign: 0, -1, 1, -2... */
static void  put_signed(sword n) { put_number((word)n << 1 ^ (word)(n >> 63)); }
static sword get_signed(void)    { word n = get_number(); return (sword)(n >> 1 ^ -(n & 1)); }

static void put_event(int kind)
{
    long t = now();
    put_byte(kind);
    put_number(t - event_time);
    event_time = t;
}

/* The time of the event at `at`. */
static long time_of_next(void)
{
    unsigned char *here = at++;
    long t = event_time + get_number();
    at = here;
    return t;
}

static int ended;                                       /* we have replayed the entire log, and it has no end */

static const char *kind_name(int kind)
{
    switch (kind) {
    case 0:   return "ended";
    case 'c': return "read the clock";
    case 'w': return "asked for the date";
    case 'r': return "read from a file";
    case 'W': return "wrote to a file";
    case 'o': case 'e': return "opened a file";
    case 'x': return "closed a file";
    case 'f': case '?': return "asked if a file is ready";
    case 'I': return "waited";
    case 'E': return "called exit";
    case 'u': return "changed files";
    case 's': return "asked about a file";
    case 'd': case 'n': return "read a directory";
    case 'p': return "asked for a path";
    case 'g': case 'G': case '!': return "ran a program";
    case 'S': return "was interrupted";
    case 'M': case 'm': return "had not enough memory";
    case 'F': return "ended for lack of memory";
    default:  return "made another system call";
    }
}

static _Noreturn void leave(int status);
static int  log_ended(void);
static int  searching(void);
static _Noreturn void finish_search(void);

static _Noreturn void other_run(const char *what)
{
    fprintf(stderr, "replay: this is not the run that was recorded: at time %ld it %s, but in the log it %s at time %ld\n",
            now(), what, kind_name(*at), time_of_next());
    leave(71);
}

/* The next event must be of this kind. False if there is none, and we shall stop. */
static int get_event(int kind)
{
    if (*at == 0) return log_ended();
    if (*at != kind || time_of_next() != now()) other_run(kind_name(kind));
    at++;
    event_time += get_number();
    return 1;
}

/* We have read an event. The next may be a control-C, that came at any time, or the end of
** the memory: we have to be there. */
static int at_any_time(void) { return *at == 'S' || *at == 'M' || *at == 'F'; }
void replay_end(void) { if (mode == PLAY && at_any_time()) arm(); }

sword replay_put(int kind, sword value)
{
    if (mode == RECORD) {
        put_event(kind);
        static sword last_clock;
        put_signed(kind == 'c' ? value - last_clock : value);
        if (kind == 'c') last_clock = value;
    }
    return value;
}

sword replay_get(int kind)
{
    static sword last_clock;
    if (!get_event(kind)) return 0;
    sword value = get_signed();
    if (kind == 'c') value = last_clock += value;
    if (kind != 'I') replay_end();                      /* there, more follows */
    return value;
}

/*
** Places where something may happen but mostly does not, like a file getting ready,
** are too many to write each one down. We count them; an event says at which it was.
*/
int replay_optional(int kind, int happens)
{
    places++;
    if (mode == RECORD && happens) {
        put_event(kind);
        put_number(places - event_places);
        event_places = places;
    } else if (mode == PLAY) {
        if (*at != kind || time_of_next() != now()) return 0;
        unsigned char *here = at++;
        long t = get_number(), n = get_number();
        if (event_places + n != places) { at = here; return 0; }
        event_time += t;
        event_places = places;
        return 1;
    }
    return happens;
}

sword replay_more(sword value)
{
    if (mode == RECORD) put_signed(value);
    if (mode != PLAY) return value;
    return get_signed();
}


/* ---- What is shared by all copies of the process --------------------------------------------- */

#define CHECKPOINTS 14
#define CHECKPOINT_BYTES  ((size_t)1 << 29)            /* memory for all of them, more or less */

/* What a copy shall do when it wakes up. */
enum { RUN, BACK, STEP, LOCAL, FOLLOW, PLACE };
struct request {
    int  kind;
    long stop;                                          /* go to this time; or search until there */
    long from;                                          /* look at each test from here on */
    long window;
    long count;                                         /* BACK, STEP: that many tests of the program */
    long origin;                                        /* where to go if nothing is found */
    word info, name, base;                              /* LOCAL: a variable of an activation: see observe_local */
    word object, header, index;                         /* FOLLOW, PLACE: a field of an object, at `stop` */
    int  collections;                                   /* PLACE: the object is there after that many, at `object` */
    long begin;                                         /* start at the last checkpoint before this time */
    long after;                                         /* do not stop before this time has passed, or -1 */
    long first;                                         /* LOCAL: the first time we saw it, in a later interval */
};

/* What to tell the user. */
enum { NOTHING_FOUND = 1, FOUND = 2, ALWAYS = 3, CHANGED = 4, CREATED = 5, FIRST = 6, DEFINED = 7, TOO_MUCH = 8 };

static struct shared {
    pid_t root;                                         /* the process that the user started */
    int   finished, status;
    int   count;                                        /* of checkpoints */
    struct checkpoint { long time; pid_t pid; int waiter; } checkpoint[CHECKPOINTS];
    sem_t wake[CHECKPOINTS + 1];
    long  interval;
    long  shown[3];                                     /* bytes of output the user has seen, by descriptor */
    struct request request;
    int   message;
    word  object, index;                                /* the place that message is about */
    struct text { size_t length; char bytes[1 << 16]; } text[2];    /* what the user has typed for the next */
                                                        /* commands; and what we were looking for */
} *shared;                                              /* NULL: no debugger */

static struct request request;                          /* ours */
static long written[3];                                 /* bytes of output, shown or not */
static long my_time;                                    /* of the checkpoint we started from */

/* The program is over, in this copy. The first process tells the system. */
static _Noreturn void leave(int status)
{
    if (mode == RECORD && record) {
        size_t used = at - record;
        munmap(record, record_size);
        if (ftruncate(record_file, used + 1)) {}
    }
    if (!shared) exit(status);
    shared->finished = 1;
    shared->status = status;
    sem_post(&shared->wake[0]);
    _exit(status);
}

/* The recorded run was killed here. A debugger stops at the next test. */
static int log_ended(void)
{
    if (!shared) {
        fprintf(stderr, "replay: the log ends here, at time %ld\n", now());
        leave(71);
    }
    if (searching()) finish_search();
    ended = 1;
    request.kind = RUN, request.stop = now();
    arm();
    return 0;
}

/* A checkpoint: wait here until somebody wants to start from it. Returns in a new copy. */
static void wait_for_work(int i)
{
    signal(SIGINT, SIG_IGN);
    for (;;) {
        struct timespec t;
        clock_gettime(CLOCK_REALTIME, &t);
        t.tv_nsec += 200000000;
        if (t.tv_nsec >= 1000000000) t.tv_nsec -= 1000000000, t.tv_sec++;
        int woken = sem_timedwait(&shared->wake[i], &t) == 0, status;
        while (waitpid(-1, &status, WNOHANG) > 0)
            if (WIFSIGNALED(status) && WTERMSIG(status) != SIGKILL && !shared->finished) {
                fprintf(stderr, "replay: the program was killed by signal %d\n", WTERMSIG(status));
                shared->finished = 1, shared->status = 128 + WTERMSIG(status);
                sem_post(&shared->wake[0]);
            }
        if (i == 0 && shared->finished) {
            for (int j = 1; j < shared->count; j++) kill(shared->checkpoint[j].pid, SIGKILL);
            _exit(shared->status);
        }
        if (i && kill(shared->root, 0)) _exit(1);
        if (woken) {
            pid_t p = fork();
            if (p < 0) fatal("cannot start a process");
            if (p == 0) break;
        }
    }
    request = shared->request;
}

static void prepare(void);

/* Let a copy that starts at the last checkpoint before request.begin do the request, instead of us. */
static _Noreturn void pass_on(void)
{
    int i = shared->count - 1;
    while (i > 0 && shared->checkpoint[i].time >= request.begin) i--;
    shared->request = request;
    sem_post(&shared->wake[shared->checkpoint[i].waiter]);
    _exit(0);
}

/* Is it time for another one? We go on as before; the checkpoint is a copy of us. */
static void make_checkpoint(long t)
{
    /* Each keeps the pages that we change later: at most all of the heap. */
    size_t limit = CHECKPOINT_BYTES / (heap_bytes() + 1) + 2;
    if (shared->count == CHECKPOINTS || (size_t)shared->count >= limit) {       /* drop every other one */
        int n = 1;
        for (int i = 1; i < shared->count; i++)
            if (i % 2) {
                kill(shared->checkpoint[i].pid, SIGKILL);
                waitpid(shared->checkpoint[i].pid, NULL, WNOHANG);
            } else
                shared->checkpoint[n++] = shared->checkpoint[i];
        shared->count = n;
        shared->interval *= 2;
    }
    int waiter = 1;                                     /* a semaphore nobody uses */
    for (int i = 1; i < shared->count; i++)
        if (shared->checkpoint[i].waiter == waiter) waiter++, i = 0;
    while (sem_trywait(&shared->wake[waiter]) == 0) ;
    struct checkpoint *c = &shared->checkpoint[shared->count];
    pid_t p = fork();
    if (p < 0) return;
    if (p == 0) {
        wait_for_work(waiter);
        prepare();
        return;
    }
    *c = (struct checkpoint){ t, p, waiter };
    shared->count++;
}
static long next_checkpoint(void)
{
    if (!shared || request.kind != RUN) return LONG_MAX;
    long last = shared->checkpoint[shared->count - 1].time;
    return last + shared->interval > start ? last + shared->interval : start;
}


/* ---- Looking at each test ------------------------------------------------------------------------ */

/*
** To find out where something got its value, we run again and look at each test. The
** segment that made the test has left a frame with its variables on the stack: see
** rt_retry. As continuations are cut out of the stack at any place, the frame, or
** what is below it, may be in the heap.
*/
struct look {
    const struct code_info *code;                       /* NULL: nothing is known about it */
    word *value;                                        /* of its variables */
    word  base;                                         /* number of words on the stack below the procedure */
    int   entry;                                        /* it has just been called */
};

/* If there is an underflow frame at *p, go on where it leads to. */
static void follow_underflow(word **p, word **end)
{
    while (*p < *end && **p == CODE(rt_underflow)) {
        word k = (*p)[1];
        word *image = STACK_IMAGE(k);
        *p = image + UNFIX((*p)[2]);
        *end = image + IMAGE_WORDS(k);
    }
}

static word stack_depth(word *p, word *end)
{
    word n = 0;
    while (end - p >= UNDERFLOW_WORDS && end[-UNDERFLOW_WORDS] == CODE(rt_underflow)) {
        word k = end[1 - UNDERFLOW_WORDS], offset = UNFIX(end[2 - UNDERFLOW_WORDS]);
        n += end - UNDERFLOW_WORDS - p;
        p = STACK_IMAGE(k) + offset, end = STACK_IMAGE(k) + IMAGE_WORDS(k);
    }
    return n + (end - p);
}

static size_t list_length(word l) { size_t n = 0; for (; IS_PAIR(l); l = CDR(l)) n++; return n; }

static struct look look(int returning)
{
    word *p = vm.sp, *end = vm.high;
    struct look l = { 0 };
    follow_underflow(&p, &end);
    if (p[0] == CODE(returning ? rt_return_again : rt_restart)) {
        if (returning) {
            p += 2;
            follow_underflow(&p, &end);
            if (p >= end) return l;
            l.code = find_code(p[0]);
            if (l.code) l.value = p + 1, l.base = stack_depth(p + 1 + list_length(l.code->saved), end);
        } else {
            word code = CODE((segment)(uintptr_t)p[1]);
            l.code = find_code(code);
            l.value = p + 4;
            l.base = stack_depth(p + restart_words(p, end), end);
            /* In the table, the entry point of a procedure comes right after a row without variables. */
            l.entry = l.code && l.code[-1].saved == FALSE && l.code[-1].info == l.code->info;
        }
    }
    return l;
}

/* The description of the procedure that c is a part of. Code inlined there has #(description outer): lib/debug.scm. */
static word described(const struct code_info *c)
{
    word info = c ? c->info : FALSE;
    while (IS_VECTOR(info) && COUNT_OF(info) == 2) info = VECTOR_REF(info, 1);
    return info;
}

/* Is it a procedure of the program, not of the library? */
static int of_program(const struct code_info *c)
{
    word info = described(c);
    if (!IS_VECTOR(info)) return 0;
    word position = VECTOR_REF(info, 3);
    return IS_STRING(position) && strncmp((char *)STRING_BYTES(position), "lib/", 4)
        && strncmp((char *)STRING_BYTES(position), "src/", 4);
}

static long last_look = -1;                             /* the time of the last test we looked at */

/* BACK: the times of the last tests of the program. STEP: how many there were. */
#define MOST_STEPS 65536
static long passed[MOST_STEPS], passed_count;

/*
** LOCAL: request.info describes a procedure, request.base says how much stack there was
** below when it was called: together, for one thread, they identify an activation. As
** we do not know yet which thread it will be, we keep what we find for each.
*/
static struct activation { word thread, value; long since; int present, known; } *activations;
static int activation_count, activation_size;

static void observe_local(struct look *l, long t)
{
    struct activation *a = activations, *end = a + activation_count;
    while (a < end && a->thread != vm.thread) a++;
    if (!l->code || described(l->code) != request.info || l->base != request.base) {
        /* Something below us runs: this activation is over. */
        if (a < end && l->code && l->base <= request.base) a->present = 0, a->known = 1;
        return;
    }
    if (a == end) {
        if (activation_count == activation_size) {
            activations = realloc(activations, (activation_size = 2 * activation_size + 16) * sizeof *a);
            if (!activations) fatal("out of memory");
        }
        a = &activations[activation_count++];
        *a = (struct activation){ .thread = vm.thread };
    }
    word names = l->code->saved, *value = l->value;
    for (; IS_PAIR(names) && CAR(names) != request.name; names = CDR(names)) value++;
    if (!IS_PAIR(names)) {
        if (a->present || l->entry) a->present = 0;
        a->known = 1;                                   /* it is not there yet: we will see it come */
    } else {
        if (l->entry) a->known = 1;
        if (!a->present || a->value != *value || l->entry) a->since = t, a->known |= a->present;
        a->present = 1;
        a->value = *value;
    }
}

/*
** PLACE: a field of an object, which moves. The first run (FOLLOW) goes from the
** checkpoint to the time when the object is at a known address, and notes what
** collections do to all objects like it. As runs from a checkpoint are the same down to
** the addresses, going backward through these notes tells where the object was
** at the checkpoint, or when and where it was made. The second run follows it.
*/
static struct copied { word *to, *from; int collection; } *copies;
static size_t copy_count, copy_size;
word replay_header;
static int collections;

static word *object;                                    /* NULL as long as it does not exist */
static word  field;                                     /* what is in it */
static long  field_since = -1, before_change;           /* since when, or -1; and the test before that */
static int   field_created, field_defined, was_absent, was_seen;
static word *last_object, *object_before;               /* where it was at the last test; at before_change */

static _Noreturn void found(int message, long t);

void replay_copied(word *to, word *from)
{
    if (copy_count == copy_size) {
        if (copy_size * sizeof *copies > (size_t)256 << 20) found(TOO_MUCH, request.origin);
        copies = realloc(copies, (copy_size = 2 * copy_size + 1024) * sizeof *copies);
        if (!copies) fatal("out of memory");
    }
    copies[copy_count++] = (struct copied){ to, from, collections };
}

/* The place that request.object had at the checkpoint, or when it was made: after how many collections? */
static void trace_back(void)
{
    word tag = TAG_OF(request.object), *p = UNTAG_PTR(request.object, tag);
    int n = collections;
    if (tag == TAG_OBJECT && never_moves(request.object)) n = 0;
    for (size_t i = copy_count; n > 0; n--) {
        while (i > 0 && copies[i - 1].collection == n - 1 && copies[i - 1].to != p) i--;
        if (i == 0 || copies[i - 1].collection != n - 1) break;
        p = copies[i - 1].from;
        while (i > 0 && copies[i - 1].collection == n - 1) i--;
    }
    request.object = TAG_PTR(p, tag);
    request.collections = n;
}

static void observe_place(long t)
{
    if (!object) {
        word *p = UNTAG_PTR(request.object, TAG_OF(request.object));
        if (collections < request.collections || !object_exists(p) || (request.header && *p != request.header)) {
            was_absent = 1;
            return;
        }
        object = p;
    }
    if (!was_seen) {
        was_seen = 1;
        field = object[request.index];
        if (was_absent) field_since = t, before_change = last_look, field_created = 1, object_before = object;
    } else if (object[request.index] != field) {
        field_defined = field == UNBOUND;
        field = object[request.index];
        field_since = t, before_change = last_look, field_created = 0, object_before = last_object;
    }
    last_object = object;
}

void replay_collected(word (*survivor)(word))
{
    if (mode != PLAY) return;
    if (request.kind == PLACE && !object && collections == request.collections)     /* we were not looking yet */
        object = UNTAG_PTR(request.object, TAG_OF(request.object));
    collections++;
    for (int i = 0; i < activation_count; i++) {
        activations[i].thread = survivor(activations[i].thread);
        activations[i].value = survivor(activations[i].value);
    }
    if (object) {
        word tag = TAG_OF(request.object), v = survivor(TAG_PTR(object, tag));
        object = v ? UNTAG_PTR(v, tag) : NULL;
        if (object && was_seen) field = object[request.index];      /* it has moved, too */
    }
}

static int searching(void) { return request.kind != RUN && request.kind != STEP; }

/* A copy starts to do its request. */
static void prepare(void)
{
    long t = my_time = now();
    last_look = -1;
    passed_count = 0;
    collections = 0;
    if (searching()) {
        if (!request.window) request.window = 1L << 21;
        request.from = request.stop - request.window;
        if (request.from < t) request.from = t;
        replay_header = request.kind == FOLLOW ? request.header ? request.header : 1 : 0;
    }
}

static _Noreturn void found(int message, long t)
{
    shared->message = message;
    request.kind = RUN;
    request.stop = request.begin = t;
    pass_on();
}

/* We have searched until request.stop. What next? */
static _Noreturn void finish_search(void)
{
    long begin = my_time;
    int last = request.from == begin;                   /* have we seen all of this interval? */
    switch (request.kind) {
    case BACK:
        if (passed_count >= request.count) found(FOUND, passed[(passed_count - request.count) % MOST_STEPS]);
        if (last && begin == 0) {
            if (passed_count) found(FIRST, passed[0]);
            found(NOTHING_FOUND, request.origin);
        }
        if (last) request.count -= passed_count;
        break;
    case LOCAL: {
        struct activation *a = activations, *end = a + activation_count;
        while (a < end && a->thread != vm.thread) a++;
        if (a < end && a->present) {
            if (a->known) found(FOUND, a->since);
            request.first = a->since;
        } else if (request.first >= 0)
            found(FOUND, request.first);
        if (last && begin == 0) request.first >= 0 ? found(FOUND, request.first) : found(NOTHING_FOUND, request.origin);
        break;
    }
    case FOLLOW:
        trace_back();
        request.kind = PLACE;
        pass_on();
    case PLACE:
        observe_place(request.stop);
        shared->object = TAG_PTR(object_before, TAG_OF(request.object)), shared->index = request.index;
        if (field_since >= 0) found(field_created ? CREATED : field_defined ? DEFINED : CHANGED, before_change < 0 ? field_since : before_change);
        if (last && begin == 0) found(ALWAYS, request.origin);
        if (last) request.kind = FOLLOW;
    }
    if (last) request.stop = request.begin = begin, request.window = 0;
    else request.window *= 8;
    pass_on();
}

/* Is each test an event? */
static int looking(long t)
{
    return request.kind == STEP ? t >= request.after : searching() && request.kind != FOLLOW && t >= request.from;
}

/* True if this is where to stop. */
static int look_at(int returning, long t)
{
    struct look l = { 0 };
    if (t <= last_look) return 0;
    if (request.kind != PLACE) l = look(returning);
    if (request.kind == LOCAL) observe_local(&l, t);
    if (request.kind == PLACE) observe_place(t);
    if (request.kind == BACK && of_program(l.code)) passed[passed_count++ % MOST_STEPS] = t;
    last_look = t;
    return request.kind == STEP && t > request.after && of_program(l.code) && --request.count <= 0;
}

/* Before a collection, which would hide a change. */
void replay_observe(int returning)
{
    if (mode == PLAY && last_look >= 0 && (request.kind == LOCAL || request.kind == PLACE)) look_at(returning, last_look + 1);
}


/* ---- Events that are not system calls ----------------------------------------------------------------- */

static long event_done = -1;                            /* the time of the last call of replay_event */

/* Fuel until the next event. */
static void arm(void)
{
    in_event = 1;
    long t = now(), next = slice_end;
    if (mode == PLAY) {
        long c = next_checkpoint();
        if (c < next) next = c;
        if (request.stop < next) next = request.stop;
        if (at_any_time() && time_of_next() < next) next = time_of_next();
        if (looking(t)) next = t;
        else if (request.kind == STEP ? request.after < next : searching() && request.kind != FOLLOW && request.from < next)
            next = request.kind == STEP ? request.after : request.from;
    }
    if (next < t) next = t;
    if (next == t && event_done == t) next++;           /* this one has been here */
    if (mode != LIVE && mode != FLUSHING) start = t;
    armed = next - t;
    vm.fuel = armed;
    in_event = 0;
    if ((signals || exhausted) && mode != PLAY) armed = vm.fuel = event_done == t;  /* it came just now; one event at a time */
}

/* A control-C. If the program does not notice it, another one ends it. */
void replay_signal(void)
{
    if (mode == PLAY || signals++) leave(130);
    if (!in_event && vm.fuel > 0) armed -= vm.fuel, vm.fuel = 0;
}

static void serve_interrupt(void)
{
    signals = 0;
    if (interrupt_handled()) { interrupt_later(1); return; }
    if (mode == RECORD) fprintf(stderr, "interrupted at time %ld\n", now());
    leave(130);
}

enum { AT_TEST, AT_EXIT };
static int reason, exit_status;

/* The time stands still, and the program will not go on, in this copy. */
static int stop_here(void)
{
    start = now();
    mode = FLUSHING;
    vm.fuel = armed = 1 << 20;
    keep_objects_in_place();
    return REPLAY_STOP;
}

void replay_soon(void)
{
    if (vm.fuel > 0) armed -= vm.fuel, vm.fuel = 0;
}

void replay_exhausted(void)
{
    if (mode == PLAY) return;
    exhausted = 1;
    replay_soon();
}

int replay_no_memory(int too_much)
{
    if (mode == RECORD) put_event('F');
    return mode == RECORD || mode == OFF || too_much;
}

int replay_event(int returning)
{
    int todo = REPLAY_GO_ON;
    long t;
    vm.fuel = 0;
    t = now();
    if (mode == FLUSHING) { vm.fuel = armed; return todo; }
    if (mode == PLAY) {
        int over = *at == 'F' && time_of_next() <= t;       /* it ended after this test, or the one before */
        if (*at && time_of_next() < t && !over) other_run("goes on");
        if (looking(t) && t < request.stop && look_at(returning, t)) return stop_here();
        if (t >= request.stop) {
            if (searching()) finish_search();
            return stop_here();
        }
        if (t >= next_checkpoint() && t > shared->checkpoint[shared->count - 1].time) {
            make_checkpoint(t);                         /* maybe we are now another copy, with another request */
            if (t >= request.stop) return stop_here();
            if (looking(t) && look_at(returning, t)) return stop_here();
        }
        if (over) {
            if (searching()) finish_search();
            if (!shared) fatal(NO_MEMORY);
            fprintf(stderr, "fatal: %s\n", NO_MEMORY);
            ended = 1;
            return stop_here();
        }
        if (*at == 'S' && time_of_next() == t) {
            get_event('S');
            serve_interrupt();
            todo |= REPLAY_SERVE;
        } else if (*at == 'M' && time_of_next() == t) {
            get_event('M');
            vm.exhausted = 1;
        }
    } else if (signals && event_done != t) {
        if (mode == RECORD) put_event('S');
        serve_interrupt();
        todo |= REPLAY_SERVE;
    } else if (exhausted && event_done != t) {
        if (mode == RECORD) put_event('M');
        exhausted = 0;
        vm.exhausted = 1;
    }
    if (signals_pending() || interruption_pending(&vm) || vm.exhausted) todo |= REPLAY_SERVE;
    if (t >= slice_end || mode == LIVE) {
        next_slice(t);
        ask_files(0, 0);
        todo |= REPLAY_SERVE;
        if (others_ready()) todo |= REPLAY_YIELD;
    }
    event_done = mode == LIVE ? -1 : t;
    arm();
    return todo;
}

/* No thread can run: wait for files, or until a time (0: none). False if interrupted. */
int replay_wait(word until)
{
    if (mode != PLAY && signals) { if (mode == RECORD) replay_put('I', -1); }
    else if (ask_files(1, until) >= 0 && !ended) return 1;
    if (!ended) serve_interrupt(); else interrupt_later(1);
    return 0;
}


/* ---- System calls ----------------------------------------------------------------------------------------- */

static unsigned checksum(const char *s, size_t n)
{
    unsigned h = 0;
    while (n--) h = h * 33 + (unsigned char)*s++;
    return (h ^ h >> 16) & 0x3FFF;                      /* two bytes */
}

/* Output that has been shown before we went back is not shown again. */
static void show(int fd, const char *buffer, long n)
{
    static long ours[3];
    long *shown = shared ? &shared->shown[fd] : &ours[fd], skip = *shown - written[fd];
    written[fd] += n;
    if (skip < 0) skip = 0;
    while (skip < n) {
        ssize_t k = write(fd, buffer + skip, n - skip);
        if (k <= 0 && errno != EINTR) break;
        if (k > 0) skip += k;
    }
    if (written[fd] > *shown) *shown = written[fd];
}

sword replay_bytes(int kind, char *buffer, sword n)
{
    if (mode == PLAY) {
        if (!get_event(kind)) return 0;
        n = get_signed();
        if (n > 0) memcpy(buffer, at, n), at += n;
        replay_end();
    } else if (mode == RECORD) {
        put_event(kind);
        put_signed(n);
        for (sword i = 0; i < n; i++) put_byte((unsigned char)buffer[i]);
    }
    return n;
}

sword replay_transfer(int writing, int fd, char *buffer, size_t count)
{
    ssize_t n;
    if (mode == PLAY) {
        if (!get_event(writing ? 'W' : 'r')) return writing ? (sword)count : 0;
        n = get_signed();
        if (writing) {
            if (get_number() != checksum(buffer, count)) {
                fprintf(stderr, "replay: this is not the run that was recorded: other output at time %ld\n", now());
                leave(71);
            }
            if ((fd == 1 || fd == 2) && n > 0) show(fd, buffer, n);
        } else if (n > 0) {
            memcpy(buffer, at, n);
            at += n;
        }
        replay_end();
        return n;
    }
    if (mode == FLUSHING && writing && (fd == 1 || fd == 2)) { show(fd, buffer, count); return count; }
    do n = writing ? write(fd, buffer, count) : read(fd, buffer, count); while (n < 0 && errno == EINTR);
    if (mode == RECORD) {
        put_event(writing ? 'W' : 'r');
        put_signed(n);
        if (writing) put_number(checksum(buffer, count));
        else for (ssize_t i = 0; i < n; i++) put_byte((unsigned char)buffer[i]);
    }
    return n;
}

int replay_exit_stops(int status)
{
    if (mode == RECORD) put_event('E'), put_number(status & 255);
    if (mode != PLAY) return 0;
    if (get_event('E') && (int)get_number() != (status & 255)) {
        fprintf(stderr, "replay: this is not the run that was recorded: another exit status\n");
        leave(71);
    }
    if (!shared) return 0;
    if (searching()) finish_search();
    reason = AT_EXIT, exit_status = status;
    return stop_here();
}
_Noreturn void replay_exit(int status) { leave(status); }


/* ---- (%replay operation a b), for src/replay.scm ----------------------------------------------------------- */

static word handler = FALSE;                            /* called to stop, if there is a debugger */
word replay_handler(void) { return handler; }

static const char *path_of(word s)
{
    static char path[4096];
    size_t n = STRING_LENGTH(s);
    if (n >= sizeof path) fatal("path too long");
    memcpy(path, STRING_BYTES(s), n);
    path[n] = 0;
    return path;
}

/* Start a log at path, with a text for whoever replays it. */
static word open_record(word path, word text, word number)
{
    record_file = open(path_of(path), O_RDWR | O_CREAT | O_TRUNC | O_CLOEXEC, 0666);
    if (record_file < 0 || ftruncate(record_file, CHUNK)) return FALSE;
    record = at = mmap(NULL, record_size = CHUNK, PROT_READ | PROT_WRITE, MAP_SHARED, record_file, 0);
    if (record == MAP_FAILED) return FALSE;
    size_t n = STRING_LENGTH(text);
    put_byte('H');
    put_number(n);
    for (size_t i = 0; i < n; i++) put_byte(STRING_BYTES(text)[i]);
    seed = UNFIX(number);
    put_number(seed);
    return TRUE;
}

/* Returns that text, or #f. */
static word open_log(word path)
{
    struct stat s;
    int fd = open(path_of(path), O_RDONLY | O_CLOEXEC);
    if (fd < 0 || fstat(fd, &s) || s.st_size < 4) return FALSE;
    record = at = mmap(NULL, (record_size = s.st_size) + 16, PROT_READ, MAP_PRIVATE, fd, 0);
    if (record == MAP_FAILED || *at++ != 'H') return FALSE;
    size_t n = get_number();
    if (n > record_size) return FALSE;
    word text = host_new_string(at, n);
    at += n;
    seed = get_number();
    return text;
}

/* Time starts now. debug: f is called to stop. */
static void start_run(int debug, word f)
{
    start = armed = vm.fuel = 0;
    /* The compiler has been at work, and more so if there were modules to compile. */
    vm.turn = 0;
    vm.interrupted = vm.exhausted = exhausted = 0;
    places = event_places = 0;
    event_done = -1;
    request = (struct request){ .kind = RUN, .stop = LONG_MAX, .after = -1 };
    mode = record_file >= 0 ? RECORD : PLAY;
    if (mode == RECORD) {
        struct sigaction action = { .sa_handler = (void (*)(int))replay_signal, .sa_flags = SA_RESTART };
        sigaction(SIGINT, &action, NULL);
    }
    signals = 0;
    random_state = seed;
    next_slice(0);
    handler = f;
    add_root(&handler);
    if (debug) {
        shared = mmap(NULL, sizeof *shared, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
        if (shared == MAP_FAILED) fatal("out of memory");
        for (int i = 0; i <= CHECKPOINTS; i++) sem_init(&shared->wake[i], 1, 0);
        shared->root = getpid();
        shared->count = 1;                              /* the first is this process */
        shared->interval = 1L << 22;
        shared->request = request;
        sem_post(&shared->wake[0]);
        wait_for_work(0);
        prepare();
    }
    arm();
}

/* The operations. */
enum { CAN, OPEN_RECORD, OPEN_LOG, START, ARRIVE, GO_LIVE, TIME, MESSAGE, TEXT, GO, LOCAL_IS, SEARCH_LOCAL, SEARCH_PLACE, VALUE };

SEGMENT(rt_replay)
{
    POLL(rt_replay, 3);
    word result = VOID;
    long n = IS_FIXNUM(a2) ? (long)UNFIX(a2) : 0;
    SAVE_REGISTERS();
    switch (UNFIX(a1)) {
    case CAN: result = TRUE; break;
    case OPEN_RECORD: result = open_record(CAR(a2), CDR(a2), a3); break;
    case OPEN_LOG: result = open_log(a2); break;
    case START: start_run(a2 != FALSE, a3); break;

    case ARRIVE:                                        /* a handler has been called. #f: go on */
        if (searching() && mode == PLAY) finish_search();
        if (mode == PLAY && now() > request.after) stop_here();
        result = mode == FLUSHING ? ended ? FIX(2) : FIX(reason) : FALSE;
        break;
    case GO_LIVE: mode = LIVE; signals = 0; slice_end = 0; stop_others(); arm(); break;
    case TIME: result = FIX(a2 == FALSE ? now() : exit_status); break;
    case MESSAGE: result = shared ? FIX(shared->message) : FIX(0); if (shared) shared->message = 0; break;

    case TEXT: {                                        /* keep a string for the next copy; #f: get it */
        struct text *t = &shared->text[UNFIX(a3)];
        if (IS_STRING(a2)) {
            t->length = STRING_LENGTH(a2) < sizeof t->bytes ? STRING_LENGTH(a2) : sizeof t->bytes;
            memcpy(t->bytes, STRING_BYTES(a2), t->length);
        } else {
            result = host_new_string(t->bytes, t->length);
            t->length = 0;
        }
        break;
    }
    case VALUE:                                         /* of the place, now */
        result = UNTAG_PTR(shared->object, TAG_OF(shared->object))[shared->index];
        break;

    case GO:                                            /* n = 0: until the end; < 0: back; > 0: that many steps; */
        request = (struct request){ .kind = RUN, .stop = LONG_MAX, .begin = start, .after = start, .origin = start };
        if (a3 != FALSE) request.stop = request.begin = n, request.after = -1;      /* or to time n */
        else if (n > 0) request.kind = STEP, request.count = n;
        else if (n < 0) request.kind = BACK, request.count = -n, request.stop = start, request.after = -1;
        pass_on();

    /* The variable a3 of the frame at word n of the continuation CAR(a2). If closures share it, and it is
    ** assigned, it is in a cell: this is the result, and the place to look at. */
    case LOCAL_IS: {
        word k = CAR(a2);
        size_t i = UNFIX(CDR(a2));
        word *p = STACK_IMAGE(k) + i, *end = STACK_IMAGE(k) + IMAGE_WORDS(k);
        const struct code_info *c;
        follow_underflow(&p, &end);
        word *value = p + 1;
        if (*p == CODE(rt_restart)) c = find_code(CODE((segment)(uintptr_t)p[1])), value = p + 4, p += restart_words(p, end);
        else c = find_code(*p), p += 1 + (c ? list_length(c->saved) : 0);
        request = (struct request){ .kind = LOCAL, .stop = start, .begin = start, .origin = start, .after = -1, .first = -1,
                                    .name = a3, .info = described(c), .base = stack_depth(p, end) };
        word names = c ? c->saved : NIL;
        for (; IS_PAIR(names) && CAR(names) != a3; names = CDR(names)) value++;
        result = IS_PAIR(names) && IS_CELL(*value) ? *value : FALSE;
        break;
    }
    case SEARCH_LOCAL: pass_on();

    case SEARCH_PLACE:                                  /* field a3 (from 0) of the object a2 */
        request = (struct request){ .kind = FOLLOW, .stop = start, .begin = start, .origin = start, .after = -1, .first = -1,
                                    .object = a2, .header = IS_PAIR(a2) ? 0 : HEADER_OF(a2),
                                    .index = UNFIX(a3) + (IS_PAIR(a2) ? 0 : 1) };
        pass_on();
    }
    LOAD_REGISTERS();
    RETURN(result);
}
#endif

