/*
** host.c - calls to host code, and back
** =====================================
**
** See hostcall.h for the big picture, and docs/HOST.md for the rules that
** programs must follow.
*/
#define _GNU_SOURCE
#include <signal.h>
#include <sys/mman.h>
#include <ucontext.h>
#include <unistd.h>
#include "compat.h"
#include "host.h"
#include "runtime.h"
#ifdef __SANITIZE_ADDRESS__
# include <sanitizer/common_interface_defs.h>
#endif
#ifdef __SANITIZE_THREAD__
# include <sanitizer/tsan_interface.h>
#endif

_Static_assert(HOST_MAX_PASSED <= MAX_ARGS, "callbacks pass their arguments like everybody");


/* ---- Copies of strings ----------------------------------------------------------------- */

static void *allocate(size_t bytes)
{
    void *p = malloc(bytes);
    if (!p) fatal("out of memory");
    return p;
}

const char *host_terminate(struct host_copy *copy, const void *bytes, size_t length)
{
    copy->large = NULL;
    if (!bytes || length % sizeof(word)) return bytes;      /* padded with zeros */
    char *s = length < sizeof copy->small ? copy->small : (copy->large = allocate(length + 1));
    memcpy(s, bytes, length);
    s[length] = 0;
    return s;
}

struct host_pin host_pin(word string)
{
    struct host_pin pin = { NULL, 0, 0 };
    if (string == FALSE) return pin;
    pin.at = STRING_BYTES(string);
    pin.length = STRING_LENGTH(string);
    if (never_moves(string)) return pin;
    size_t bytes = BYTES_TO_WORDS(pin.length) * sizeof(word);       /* the padding too, for host_terminate */
    pin.at = memcpy(allocate(bytes + 1), pin.at, bytes);
    pin.copied = 1;
    return pin;
}

void host_unpin(struct host_pin *pin, word string, int writes)
{
    if (!pin->copied) return;
    if (writes) memcpy(STRING_BYTES(string), pin->at, pin->length);
    free(pin->at);
}

word host_new_string(const void *bytes, size_t length)
{
    size_t n = BYTES_TO_WORDS(length);
    word s, *to;
    if (length >> 32) fatal("a host function returned a string of 4 GB or more");
    if (n + 1 >= LARGE_WORDS)
        to = allocate_large(&vm, n + 1);
    else {
        if (vm.hp + n + 1 + RESERVE > vm.sp) {
            /* The bytes may be in a string that is about to move. */
            void *copy = memcpy(allocate(length + 1), bytes, length);
            enter_runtime(&vm, n + 1);
            look_again(&vm);
            s = host_new_string(copy, length);
            free(copy);
            return s;
        }
        to = vm.hp;
        vm.hp += n + 1;
    }
    s = TAG_PTR(to, TAG_OBJECT);
    HEADER_OF(s) = HEADER(KIND_STRING, length);
    if (n) OBJECT_FIELD(s, n) = 0;
    if (length) memcpy(STRING_BYTES(s), bytes, length);
    return s;
}

word host_take_string(const void *bytes, size_t length, int owned)
{
    word s = host_new_string(bytes, length);
    if (owned) free((void *)bytes);
    return s;
}


/* ---- Host values ------------------------------------------------------------------------- */

word host_type[HOST_TYPES], host_export[HOST_TYPES];

/* The numbers of modules start from the end of the tables: see module.c. Have they met those of the program? */
static void set_once(word *place, word w)
{
    if (*place && *place != w) fatal("too many host types or procedures for the host");
    *place = w;
}
void host_set_type(int i, word descriptor)  { set_once(&host_type[i], descriptor); }
void host_set_export(int i, word procedure) { set_once(&host_export[i], procedure); }

/*
** Values to release when nobody refers to them anymore. The collector finds
** them: it moves the dead ones to `dead`, and the processor that started the
** collection calls the release functions afterwards, without any lock.
*/
static struct { word value; void (*release)(void *); } *managed;
static struct { void *address; void (*release)(void *); } *dead;
static size_t managed_count, managed_size, dead_count, dead_size;
static pthread_mutex_t managed_lock = PTHREAD_MUTEX_INITIALIZER;

static void *grow(void *p, size_t *size, size_t element)
{
    p = realloc(p, (*size = 2 * *size + 64) * element);
    if (!p) fatal("out of memory");
    return p;
}

void host_manage(word w, void (*release)(void *))
{
    pthread_mutex_lock(&managed_lock);
    if (managed_count == managed_size) managed = grow(managed, &managed_size, sizeof *managed);
    managed[managed_count].value = w;
    managed[managed_count++].release = release;
    pthread_mutex_unlock(&managed_lock);
}

/* All processors are stopped. `survivor` gives the new address of a value, or 0. */
void host_values_survive(word (*survivor)(word))
{
    size_t kept = 0;
    for (size_t i = 0; i < managed_count; i++) {
        word value = managed[i].value, new = survivor(value);
        void *address = HOST_ADDRESS(value);                /* still there if it is dead */
        if (new) {
            managed[kept].value = new;
            managed[kept].release = managed[i].release;
            if (HOST_ADDRESS(new)) kept++;                  /* otherwise it has been released */
        } else if (address) {
            if (dead_count == dead_size) dead = grow(dead, &dead_size, sizeof *dead);
            dead[dead_count].address = address;
            dead[dead_count].release = managed[i].release;
            __atomic_store_n(&dead_count, dead_count + 1, __ATOMIC_RELAXED);
        }
    }
    managed_count = kept;
}

#ifdef GENERATIONAL
size_t host_values_managed(void) { return managed_count; }
#endif

void host_release_values(void)
{
    if (!__atomic_load_n(&dead_count, __ATOMIC_RELAXED)) return;
    struct host_call *host = vm.host;
    vm.host = NULL;                                         /* release functions cannot call back */
    for (;;) {
        pthread_mutex_lock(&managed_lock);
        size_t n = dead_count;
        void *address = n ? dead[n - 1].address : NULL;
        void (*release)(void *) = n ? dead[n - 1].release : NULL;
        if (n) __atomic_store_n(&dead_count, n - 1, __ATOMIC_RELAXED);
        pthread_mutex_unlock(&managed_lock);
        if (!n) break;
        release(address);
    }
    vm.host = host;
}


/* ---- Crashes --------------------------------------------------------------------------------- */

/*
** When host code crashes, the system would only say how. We also say where, and write what is
** left in the buffers of the output ports. A signal handler can do little: `write` is allowed,
** and reading memory if nobody changes it at the same time. No collection can be going on, as
** those wait for all processors: except for us if we are in a call that blocks. What the crash
** has destroyed is another matter. So first comes the message; should the rest crash too, that is
** the end, as the signal is blocked now.
**
** Afterwards the signal has its usual effect: the exit status and a core dump are those of the crash.
*/
static word watched = FALSE;                                /* (stdout . a record of the list of open files) */

static void say(const char *s) { if (write(2, s, strlen(s)) < 0) return; }

/* What the port has not written yet, unless somebody is using it. */
static void rescue(word port)
{
    word buffer = RECORD_REF(port, output_port_buffer);
    size_t n = UNFIX(RECORD_REF(port, output_port_fill));
    if (n == 0) return;
    if (RECORD_REF(RECORD_REF(port, output_port_mutex), mutex_state) != FALSE) { say("some output is lost\n"); return; }
    for (size_t i = 0; i < n && n <= STRING_LENGTH(buffer); ) {
        ssize_t written = write(UNFIX(RECORD_REF(port, output_port_fd)), STRING_BYTES(buffer) + i, n - i);
        if (written <= 0) break;
        i += written;
    }
}

static void crashed(int signal, siginfo_t *info, void *context)
{
    (void)context;
    say("error: ");
    say(signal == SIGSEGV ? "segmentation fault" : signal == SIGBUS ? "bus error" : signal == SIGILL ? "illegal instruction"
        : signal == SIGFPE ? "arithmetic exception" : "abort");
    if (!vm.low) say(", in an OS thread that is not one of ours");
    if (vm.calling) say(", in or after the host procedure "), say(vm.calling);
    say("\n");
    if (!vm.low || (vm.host && vm.host->blocked && __atomic_load_n(&processor_count, __ATOMIC_ACQUIRE) > 1))
        say("output that was not yet written is lost\n");       /* others may be moving it */
    else {
        rescue(CAR(watched));
        for (word l = RECORD_REF(CDR(watched), 1); l != NIL; l = CDR(l)) rescue(CAR(l));
    }
    if (info->si_code <= 0) raise(signal);                  /* sent by somebody: it would not happen again by itself */
}

/* The stack may be what is too small. */
static void crash_stack(void)
{
    size_t size = 65536;
    stack_t stack = { .ss_sp = allocate(size), .ss_size = size }, before;
    if (!sigaltstack(NULL, &before) && !(before.ss_flags & SS_DISABLE)) free(stack.ss_sp);
    else sigaltstack(&stack, NULL);
}

void host_start_processor(void) { if (watched != FALSE) crash_stack(); }

void host_watch(word ports)
{
    static const int signals[] = { SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGABRT };
    if (watched != FALSE) return;
    watched = ports;
    add_root(&watched);
    crash_stack();
    for (size_t i = 0; i < sizeof signals / sizeof *signals; i++) {
        struct sigaction action = { .sa_sigaction = crashed, .sa_flags = SA_SIGINFO | SA_ONSTACK | SA_RESETHAND }, before;
        /* Leave those alone that somebody else cares about, such as a sanitizer. */
        if (sigaction(signals[i], NULL, &before)) continue;
        if (before.sa_handler == SIG_DFL) sigaction(signals[i], &action, NULL);
#ifndef GENERATIONAL
        else if (before.sa_sigaction == written_to && segv_action.sa_handler == SIG_DFL) segv_action = action;      /* there was a collection already */
#endif
    }
}


/* ---- Calls that block or call back ---------------------------------------------------------- */

static void visit_calls(struct host_call *h, void (*visit)(word *))
{
    for (; h; h = h->previous) {
        for (int j = 0; j < h->count; j++) visit(&h->value[j]);
        for (int j = 0; h->passed && j < *h->passed_count; j++) visit(&h->passed[j]);
        visit(&h->escape);
        visit(&h->escape_value);
        visit(&h->thread);
    }
}

void host_visit_roots(void (*visit)(word *))
{
    for (int i = 0; i < HOST_TYPES; i++) visit(&host_type[i]), visit(&host_export[i]);
    for (int i = 0; i < processor_count; i++) {
        visit_calls(processors[i]->host, visit);
        for (struct host_call *h = processors[i]->parked; h; h = h->next_parked) visit_calls(h, visit);
    }
}

void host_begin(struct host_call *h, const char *procedure, word *value, int count, int flags)
{
    h->previous = vm.host;
    h->procedure = procedure;
    h->calling = vm.calling;
    h->value = value;
    h->count = count;
    h->flags = flags;
    h->depth = vm.host ? vm.host->depth + 1 : 0;
    h->blocked = 0;
    h->level = h->escape = h->escape_value = h->thread = 0;
    h->passed = NULL;
    h->processor = &vm;
    vm.host = h;
}

/* Collect garbage or whatever else is needed. Everything is in our roots and on the stack. */
static void make_room(void)
{
    if ((sword)((char *)vm.sp - (char *)vm.hp) < (sword)__atomic_load_n(&vm.reserve, __ATOMIC_RELAXED)) {
        enter_runtime(&vm, 0);
        look_again(&vm);
    }
}

word host_end(struct host_call *h, word result)
{
    if (h->flags & HOST_CALLS_BACK && !h->escape && result != UNBOUND) {
        /* Callbacks have used some of the space our segment tested for. Those who are returned to rely on it. */
        h->value = &result;
        h->count = 1;
        make_room();
    }
    vm.host = h->previous;
    if (!h->escape) return result;
    vm.more[0] = h->escape;
    vm.more[1] = h->escape_value;
    return UNBOUND;
}

void host_go(struct host_call *h)
{
    if (h->flags & HOST_BLOCKS) { begin_blocking(&vm); h->blocked = 1; }
}

void host_back(struct host_call *h)
{
    if (h->blocked) { end_blocking(&vm); h->blocked = 0; }
}

word host_fail(word op, word value, word where)
{
    vm.more[0] = FALSE;
    vm.more[1] = op;
    vm.more[2] = value;
    vm.more[3] = where;
    return UNBOUND;
}

/* The call failed, or we are on our way to a continuation of an outer level. */
SEGMENT(rt_host_failed)
{
    if (vm.more[0] == FALSE) TRAP(FALSE, vm.more[1], vm.more[2], vm.more[3]);
    JUMP1(ENTRY_OF(vm.more[0], 1), vm.more[0], vm.more[1]);
}


/* ---- Callbacks --------------------------------------------------------------------------------- */

/* A program that breaks these rules cannot go on: we are in the middle of a C
** function that knows nothing about us. */
static _Noreturn void refuse(const struct host_where *where, const char *problem)
{
    fprintf(stderr, "fatal: %s: call of %s %s\n", where->procedure, where->part, problem);
    exit(70);
}

/*
** Start a callback. The procedure to run is either an argument of the host call
** that `where` is about, or number `export` of those made with define-for-host.
** False if there is nothing to run, because we are escaping.
*/
bool host_enter(struct host_callback *c, const struct host_where *where, int argument, int export)
{
    struct host_call *h = vm.host, *owner = h;
    if (!__atomic_load_n(&vm.low, __ATOMIC_RELAXED)) refuse(where, "from an OS thread that is not one of ours");
    if (!h || h->level || !(h->flags & HOST_CALLS_BACK))
        refuse(where, "during a host call that is not declared `calls-back`");
    if (argument >= 0) {
        while (owner && owner->procedure != where->procedure) owner = owner->previous;
        if (!owner) refuse(where, "after the end of the host call it was an argument of");
    }
    c->call = h;
    c->where = where;
    c->count = 0;
    c->failed = h->escape != 0;
    if (c->failed) return false;
    host_back(h);                                           /* if blocking: touch the heap again */
    c->word[c->count++] = argument >= 0 ? owner->value[argument] : host_export[export];
    if (c->word[0] == 0) refuse(where, "before the program has defined it");
    h->level = FIX(++vm.levels * MAX_PROCESSORS + vm.id);
    h->passed = c->word;
    h->passed_count = &c->count;
    make_room();
    return true;
}

/* What the segments of a callback return to: gives the value to host_run or host_trap. */
SEGMENT(rt_callback_end)
{
    POP_FRAME(0);
    SAVE_REGISTERS();
    return a1;
}

static void after_run(struct host_callback *c, word result)
{
    vm.calling = c->call->calling;                          /* back in that one */
    c->failed = c->call->escape != 0;
    c->word[0] = result;
    c->count = 1;
}

/* What is wrong with the value: see lib/host.scm. */
#define NOT_OF_TYPE  "host-argument"                        /* what the procedure returned */
#define IS_NULL      "host-null"                            /* what C passes to it */
#define TOO_LARGE    "host-overflow"

/* Call (%trap op value #(procedure part type)). It can only end by an escape. */
static void host_trap(struct host_callback *c, const char *op, word value)
{
    char part[200];
    snprintf(part, sizeof part, "%s of %s", strcmp(op, NOT_OF_TYPE) ? "an argument" : "the result", c->where->part);
    c->word[0] = value;
    c->count = 1;
    make_room();
    HOST_REGISTERS();
    word where;
    const char *text[] = { c->where->procedure, part, c->where->type };
    OBJECT(where, KIND_VECTOR, 3);
    for (int i = 0; i < 3; i++) VECTOR_REF(where, i) = intern(text[i], strlen(text[i]), &vm);
    FRAME(0, rt_callback_end);
    after_run(c, tower_run(f__trap, sp, hp, FALSE, intern(op, strlen(op), &vm), c->word[0], where));
    if (!c->failed) fatal("returned from %trap");
}

void host_run(struct host_callback *c)
{
    if (c->failed) return;
    make_room();
    HOST_REGISTERS();
    word f = c->word[0], *a = c->word;
    int n = c->count - 1;
    FRAME(0, rt_callback_end);
    for (int i = REGISTER_ARGS + 1; i <= n; i++) MORE(i) = a[i];
    for (int i = c->count; i <= REGISTER_ARGS; i++) a[i] = NOTHING;
    after_run(c, tower_run(ENTRY_OF(f, n), sp, hp, f, a[1], a[2], a[3]));
}

/*
** End a callback. If it did not end normally, false: the generated function then
** returns the value for this case, if there is one (`returns`), so that the
** host function can finish its work. Otherwise we abandon it now.
*/
bool host_leave(struct host_callback *c, bool returns)
{
    struct host_call *h = c->call;
    if (c->failed && !returns) {
        host_back(h);
        h->level = 0;
        h->passed = NULL;
        _longjmp(h->back, 1);
    }
    if (h->level) {
        h->level = 0;
        h->passed = NULL;
        host_go(h);
    }
    return !c->failed;
}


/* ---- Waiting inside a callback ------------------------------------------------------------------------- */

/*
** C stacks. A processor starts with the one of its OS thread, and makes others as
** needed. Each is in one of three states: in use; parked, below a callback that
** waits; or idle, and then it was left in host_continue, with nothing on it.
*/
struct c_stack {
    ucontext_t context;
    struct c_stack *next_idle;
#ifdef __SANITIZE_ADDRESS__
    void *fake; const void *bottom; size_t size;
#endif
#ifdef __SANITIZE_THREAD__
    void *fiber;
#endif
};
#define C_STACK_BYTES  MAX_C_STACK                          /* of addresses: memory is used on demand */

/* The sanitizers want to know about it. `arrive` is called on the new stack. */
static _Thread_local struct c_stack *left;

static void arrive(void *fake)
{
#ifdef __SANITIZE_ADDRESS__
    __sanitizer_finish_switch_fiber(fake, &left->bottom, &left->size);
#endif
    (void)fake;
}

/* Leave this C stack, whose description goes to `from`, for another. Returns when somebody comes back. */
static void switch_stack(struct c_stack *from, struct c_stack *to)
{
    left = from;
#ifdef __SANITIZE_ADDRESS__
    __sanitizer_start_switch_fiber(&from->fake, to->bottom, to->size);
#endif
#ifdef __SANITIZE_THREAD__
    from->fiber = __tsan_get_current_fiber();
    __tsan_switch_to_fiber(to->fiber, 0);
#endif
    if (swapcontext(&from->context, &to->context)) fatal("cannot switch C stacks");
#ifdef __SANITIZE_ADDRESS__
    arrive(from->fake);
#endif
}

static void run_new_stack(void)
{
    arrive(NULL);
    tower_run(rt_schedule, vm.sp, vm.hp, FALSE, FALSE, FALSE, FALSE);
}

/* The description of a new stack is at its top. Below everything, a page that cannot be used. */
static struct c_stack *new_stack(void)
{
    char *p = mmap(NULL, C_STACK_BYTES, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE | MAP_STACK, -1, 0);
    if (p == MAP_FAILED || mprotect(p, 4096, PROT_NONE)) fatal("too many threads wait inside of callbacks");
    struct c_stack *s = (struct c_stack *)(p + C_STACK_BYTES - (sizeof *s + 63) / 64 * 64);
    getcontext(&s->context);
    s->context.uc_stack.ss_sp = p + 4096;
    s->context.uc_stack.ss_size = (char *)s - (p + 4096);
    s->context.uc_link = NULL;
    makecontext(&s->context, run_new_stack, 0);
#ifdef __SANITIZE_ADDRESS__
    s->bottom = p + 4096;
    s->size = C_STACK_BYTES - 4096;
#endif
#ifdef __SANITIZE_THREAD__
    s->fiber = __tsan_create_fiber(0);
#endif
    return s;
}

word host_wait(void)
{
    struct host_call *h = vm.host;
    struct c_stack here, *other = vm.idle_stacks;
    if (other) vm.idle_stacks = other->next_idle;
    else other = new_stack();
    h->stack = &here;
    h->next_parked = vm.parked;
    h->parked_at = &vm.parked;
    if (vm.parked) vm.parked->parked_at = &h->next_parked;
    vm.parked = h;
    vm.host = NULL;
    switch_stack(&here, other);
    vm.host = h;
    *h->parked_at = h->next_parked;
    if (h->next_parked) h->next_parked->parked_at = h->parked_at;
    word thread = h->thread;
    h->thread = 0;
    return thread;
}

void host_continue(struct host_call *h)
{
    struct c_stack here;
    here.next_idle = vm.idle_stacks;
    vm.idle_stacks = &here;
    switch_stack(&here, h->stack);
}


/* ---- Arguments and results of callbacks ------------------------------------------------------------ */

static void pass(struct host_callback *c, word w) { c->word[c->count++] = w; }

void host_pass_int(struct host_callback *c, int64_t n)
{
    if (c->failed) return;
    if (n < FIX_MIN || n > FIX_MAX) host_trap(c, TOO_LARGE, flonum_encode((double)n));
    else pass(c, FIX(n));
}
void host_pass_unsigned(struct host_callback *c, uint64_t n)
{
    if (c->failed) return;
    if (n > FIX_MAX) host_trap(c, TOO_LARGE, flonum_encode((double)n));
    else pass(c, FIX(n));
}
void host_pass_double(struct host_callback *c, double d)
{
    if (c->failed) return;
    HOST_REGISTERS();
    pass(c, FLO(d));
    vm.hp = hp;
}
void host_pass_bool(struct host_callback *c, bool b)        { if (!c->failed) pass(c, BOOL(b)); }
void host_pass_char(struct host_callback *c, uint32_t code) { if (!c->failed) pass(c, MAKE_CHAR(code)); }

void host_pass_string(struct host_callback *c, const void *s, bool maybe)
{
    if (c->failed) return;
    if (s) pass(c, host_new_string(s, strlen(s)));
    else if (maybe) pass(c, FALSE);
    else host_trap(c, IS_NULL, FALSE);
}
void host_pass_pointer(struct host_callback *c, const void *p, int type, bool maybe)
{
    if (c->failed) return;
    if (p) {
        HOST_REGISTERS();
        pass(c, HOST_VALUE(p, type));
        vm.hp = hp;
    } else if (maybe) pass(c, FALSE);
    else host_trap(c, IS_NULL, FALSE);
}

/* If the result is not acceptable, signal an error, and in the end return `otherwise`. */
#define TAKE(ok, value, otherwise)                                        \
    word w = c->word[0];                                                  \
    if (c->failed) return otherwise;                                      \
    if (!(ok)) { host_trap(c, NOT_OF_TYPE, w); return otherwise; }    \
    return value

int64_t host_take_int(struct host_callback *c, int64_t low, int64_t high)
                                                     { TAKE(HOST_IS_INT(w, low, high), UNFIX(w), 0); }
double host_take_double(struct host_callback *c)     { TAKE(HOST_IS_DOUBLE(w), host_double(w), 0); }
bool host_take_bool(struct host_callback *c)         { TAKE(1, w != FALSE, 0); }
uint32_t host_take_char(struct host_callback *c, uint32_t high)
                                                     { TAKE(HOST_IS_CHAR(w, (sword)high), CHAR_CODE(w), 0); }
void *host_take_pointer(struct host_callback *c, int type, bool maybe)
                                                     { TAKE((maybe && w == FALSE) || host_is(w, type), host_address(w), NULL); }
