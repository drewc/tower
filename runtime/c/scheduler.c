/*
** scheduler.c - green threads on several cores
** ============================================
**
** A green thread is a record of the language (lib/threads.scm), whose first
** field, `resume`, says how to go on: a continuation, or for a new thread a
** closure to call. Everything else about threads (join, mutexes, channels...)
** is written in the language, with these operations:
**
**     (%suspend f)   save the stack in the current thread, then call (f thread).
**                    If f returns, the thread just goes on. Otherwise f has put
**                    the thread where somebody will find it, and calls:
**     (%schedule)    abandon the stack and run some other thread
**     (%ready! t)    let t run again
**     (%yield)       let others run
**     (%sleep ns)    let others run for some time
**
** Saving the stack makes it an object of the heap. From then on any processor
** can run the thread, even before the one that saved it has called %schedule.
**
** There is a processor (an OS thread) for each core, started when the first
** green thread is. Each has a queue of threads ready to run; when it is empty,
** the processor steals from the others, and when nothing is found, sleeps.
** (Work stealing: Blumofe, Leiserson, FOCS 1994.)
*/
#define _GNU_SOURCE
#ifdef __linux__
#include <sys/prctl.h>
#endif
#include <time.h>
#include <unistd.h>
#include "compat.h"
#include "runtime.h"
#include "explore.h"

/* The fields of threads: see lib/threads.scm. */
#define THREAD_RESUME(t)     RECORD_REF(t, thread_resume)
#define THREAD_MORE(t)       RECORD_REF(t, thread_more)
#define THREAD_SLOT(t)       RECORD_REF(t, thread_slot)
#define THREAD_PENDING(t)    RECORD_REF(t, thread_pending)
#define THREAD_WAITS_FOR(t)  RECORD_REF(t, thread_waits_for)

/*
** What THREAD_RESUME can be:
**
**     #f              the thread is running, or has ended
**     a closure       it is new: call this
**     a continuation  return to it
**     a vector        [continuation, host call]: it waits inside a callback, on the
**                     C stack of that call
*/


/* ---- Queues ------------------------------------------------------------------------ */

/*
** Who runs next? A ready thread is in one of three classes:
**
**     WOKEN    it waited for something, which has come. Most such threads soon wait again, and others
**              wait for them: so they go first.
**     FRESH    it is new, or has called %yield.
**     SPENT    it computes: it has used up a whole time slice since it last waited.
**
** (Gambit does this with numbers: the priority of a thread that blocks is raised by its `boost' until it has
** used up its quantum. Marc Feeley, lib/_thread.scm; SRFI 21, 2001.) In each class the oldest goes first. So that nobody
** starves, those that are passed over have a right to as much time as the others have had: see own_thread.
**
** Each processor has queues of its own for the first two, and works without locks as long as it finds something
** there. All spent threads are in one queue, `shared', with a lock: each of them runs for milliseconds, and so
** all get the same time, however their number and that of the processors divide.
*/
enum { WOKEN, FRESH, SPENT, NOBODY };

/* The unit of time for all this, and what a thread may use at once: see `ticks'. */
#ifndef TICK                                            /* tests/smp: much less, to interrupt threads everywhere */
# define TICK       1000000                             /* nanoseconds */
#endif
#define SLICE       5                                   /* ticks */

/*
** The queue of a processor: slots head..tail-1 of a ring, whose size is a power of two. Only the owner adds, at the
** tail. Everybody takes from the head, by moving it with compare-and-swap. A slot is not reused before the head has
** passed it, so if the swap succeeds, what was read before from the slot was good. If the ring is full,
** the owner replaces it by a larger one with the same content. Others may still be reading the old one, which
** is not changed any more; it is freed at the next collection, when nobody is.
*/
struct ring {
    struct ring *older;
    size_t size;
    word slot[];
};
struct queue {
    _Alignas(64) size_t head;
    _Alignas(64) size_t tail;
    struct ring *ring;
};

static struct queue (*queues)[2];                       /* for each processor: WOKEN, FRESH */

#ifndef FIRST_SIZE                                       /* tests/smp: 4, so that queues grow all the time */
# define FIRST_SIZE 256
#endif
#define AT_MOST    256                                  /* threads that are moved at once */

static struct ring *new_ring(size_t size, struct ring *older)
{
    struct ring *r = malloc(sizeof *r + size * sizeof(word));
    if (!r) fatal("out of memory");
    r->older = older, r->size = size;
    return r;
}

static size_t length(struct queue *q)                   /* about */
{
    size_t head = __atomic_load_n(&q->head, __ATOMIC_ACQUIRE), tail = __atomic_load_n(&q->tail, __ATOMIC_ACQUIRE);
    return tail > head ? tail - head : 0;
}
static int occupied(struct queue *q)
{
    return __atomic_load_n(&q->head, __ATOMIC_ACQUIRE) != __atomic_load_n(&q->tail, __ATOMIC_ACQUIRE);
}

static __attribute__((noinline)) struct ring *enlarge(struct queue *q, size_t head, size_t tail)
{
    struct ring *r = q->ring, *larger = new_ring(2 * r->size, r);
    for (size_t i = head; i != tail; i++) larger->slot[i & (larger->size - 1)] = r->slot[i & (r->size - 1)];
    __atomic_store_n(&q->ring, larger, __ATOMIC_RELEASE);
    return larger;
}
static inline __attribute__((always_inline)) void add(struct queue *q, word thread)     /* q is ours */
{
    struct ring *r = q->ring;
    size_t head = __atomic_load_n(&q->head, __ATOMIC_ACQUIRE), tail = q->tail;
    if (UNLIKELY(tail - head == r->size)) r = enlarge(q, head, tail);
    __atomic_store_n(&r->slot[tail & (r->size - 1)], thread, __ATOMIC_RELAXED);
    __atomic_store_n(&q->tail, tail + 1, __ATOMIC_RELEASE);
}

/* Take a thread from q; 0 if there is none. The ring is read after the tail, so it has all before that. */
static inline word take(struct queue *q)
{
    size_t head = __atomic_load_n(&q->head, __ATOMIC_ACQUIRE);
    for (;;) {
        if (head == __atomic_load_n(&q->tail, __ATOMIC_ACQUIRE)) return 0;
        struct ring *r = __atomic_load_n(&q->ring, __ATOMIC_ACQUIRE);
        word thread = __atomic_load_n(&r->slot[head & (r->size - 1)], __ATOMIC_RELAXED);
        if (__atomic_compare_exchange_n(&q->head, &head, head + 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE))
            return thread;
    }
}

/* The queue that all share. While somebody computes, those that yield go there as well: they want all others to go
** first, also those. `spent' counts the threads in it that are not of this kind. */
static struct entry { word thread; int class; } *shared;
static size_t shared_first, shared_count, shared_size, spent;
#define SHARED(i)  shared[(shared_first + (i)) & (shared_size - 1)]
static pthread_mutex_t shared_lock = PTHREAD_MUTEX_INITIALIZER;

static int idle;                                        /* number of processors: see "Finding something to do" */

static void add_shared(word thread, int class)
{
    pthread_mutex_lock(&shared_lock);
    if (shared_count == shared_size) {
        size_t size = shared_size ? 2 * shared_size : FIRST_SIZE;
        struct entry *larger = malloc(size * sizeof *larger);
        if (!larger) fatal("out of memory");
        for (size_t i = 0; i < shared_count; i++) larger[i] = SHARED(i);
        free(shared);
        shared = larger, shared_first = 0, shared_size = size;
    }
    SHARED(shared_count) = (struct entry){ thread, class };
    if (class == SPENT) __atomic_store_n(&spent, spent + 1, __ATOMIC_RELAXED);
    __atomic_store_n(&shared_count, shared_count + 1, __ATOMIC_RELEASE);
    pthread_mutex_unlock(&shared_lock);
}

/* The first of them. If that only yields, take others of this kind that follow it, our share, for our own queue: else that would
** be a turn for each lock, and thousands of them would remain here when nobody computes any more. */
static word take_shared(struct processor *P)
{
    word thread = 0;
    if (__atomic_load_n(&shared_count, __ATOMIC_ACQUIRE) == 0) return 0;
    pthread_mutex_lock(&shared_lock);
    size_t more = 1 + shared_count / __atomic_load_n(&processor_count, __ATOMIC_RELAXED), n = 0;
    for (; n < shared_count && n < more && n < AT_MOST; n++) {
        struct entry e = SHARED(n);
        if (e.class == SPENT && n) break;
        if (e.class == SPENT) __atomic_store_n(&spent, spent - 1, __ATOMIC_RELAXED), more = 1;
        if (n) add(&queues[P->id][FRESH], e.thread); else thread = e.thread;
    }
    shared_first += n;
    __atomic_store_n(&shared_count, shared_count - n, __ATOMIC_RELEASE);
    pthread_mutex_unlock(&shared_lock);
    return thread;
}

/*
** Only one processor can continue a thread suspended inside a callback (see
** hostcall.h). Such a thread resumes with a vector #(continuation host-call), and
** instead of a queue goes to the list `ready` of that processor.
*/
static struct host_call *waits_in(word thread)
{
    word resume = THREAD_RESUME(thread);
    return IS_VECTOR(resume) ? (struct host_call *)AT_ADDRESS(VECTOR_REF(resume, 1)) : NULL;
}

static void push_ready(struct host_call *h)
{
    struct host_call **ready = &h->processor->ready;        /* h may be gone as soon as it is in the list */
    h->next_ready = __atomic_load_n(ready, __ATOMIC_RELAXED);
    while (!__atomic_compare_exchange_n(ready, &h->next_ready, h, 0, __ATOMIC_ACQ_REL, __ATOMIC_RELAXED)) ;
}


/* ---- Priorities ---------------------------------------------------------------------- */

/*
** Those of SRFI 21 (Marc Feeley, 2001): of the threads that are ready, those with the highest priority run, on all processors. No
** queue of one processor can promise that. So as soon as a program gives a thread a priority, all ready threads are in one heap, the
** highest first, and among equals the one that has waited longest. This is what Gambit has for all programs. Those that do not use
** priorities only look at `ranked', which tells that they do not.
**
** The Scheme side (lib/priorities.scm) says what the priority of a thread is: `rank', the highest of its own and of those that wait for its
** mutexes. A thread that was woken is ahead of others with the same rank by its `boost', until it has used up its time slice. Those that wake each
** other up all the time would keep their equals waiting for ever. So here, too, there are debts: when woken threads have had a time slice more than
** the others, nobody gets a boost until the others have had as much.
*/
#define BOOST  1e-6                                     /* if a thread has none of its own; the same as in Gambit */
static int boost_debt, no_boost;                        /* in ticks */
static struct ranked { double boosted, rank; unsigned long turn; word thread; int class; } *heap;
static size_t heap_count, heap_size;
static unsigned long ranked_turns;
static int ranked;                                      /* has any thread been given a priority? Never becomes 0 again */
static double highest = -INFINITY;                      /* rank of the first, with its boost, for the ticker */
static pthread_mutex_t ranked_lock = PTHREAD_MUTEX_INITIALIZER;        /* protects the heap, and P->rank and P->chosen */
#define RANKED()  UNLIKELY(__atomic_load_n(&ranked, __ATOMIC_RELAXED))

/* The numbers of a thread: flonums, or #f for 0. (So they are never raw doubles: see word.h.) */
static double number(word w) { return w == FALSE ? 0 : flonum_value(w); }
static word self_word(word thread, int field)
{
    word self = __atomic_load_n(&THREAD_MORE(thread), __ATOMIC_ACQUIRE);
    return self == FALSE ? FALSE : __atomic_load_n(&RECORD_REF(self, field), __ATOMIC_ACQUIRE);
}
static double rank_of(word thread) { return number(self_word(thread, self_rank)); }

static int before(struct ranked a, struct ranked b) { return a.boosted > b.boosted || (a.boosted == b.boosted && a.turn < b.turn); }
static void note_highest(void)
{
    double r = heap_count ? heap[0].boosted : -INFINITY;
    __atomic_store(&highest, &r, __ATOMIC_RELAXED);
}
static void lift(size_t i, struct ranked e)
{
    for (; i > 0 && before(e, heap[(i - 1) / 2]); i = (i - 1) / 2) heap[i] = heap[(i - 1) / 2];
    heap[i] = e;
}
/* Others read heap_count without the lock: to see that there is something. */
static void insert(struct ranked e) { lift(__atomic_fetch_add(&heap_count, 1, __ATOMIC_RELEASE), e); }
static struct ranked take_ranked(size_t i)              /* number i of the heap */
{
    struct ranked e = heap[i], last = heap[heap_count - 1];
    __atomic_store_n(&heap_count, heap_count - 1, __ATOMIC_RELAXED);
    if (i < heap_count) {
        for (size_t child; (child = 2 * i + 1) < heap_count; i = child) {
            if (child + 1 < heap_count && before(heap[child + 1], heap[child])) child++;
            if (!before(heap[child], last)) break;
            heap[i] = heap[child];
        }
        lift(i, last);
    }
    return e;
}
static void add_ranked(word thread, int class)
{
    if (heap_count == heap_size) {
        heap = realloc(heap, (heap_size = 2 * heap_size + 64) * sizeof *heap);
        if (!heap) fatal("out of memory");
    }
    double rank = rank_of(thread), boost = 0;
    if (class == WOKEN && !no_boost) {
        word own = self_word(thread, self_boost);
        boost = own == FALSE ? BOOST : flonum_value(own);
    }
    insert((struct ranked){ rank + boost, rank, ranked_turns++, thread, class });
}

/* If the first of the heap shall run before some thread that runs now, the lowest of these has to stop. If a processor is idle, or
** about to choose, that one will take it. */
static void take_away(struct processor *P);
static void make_room(void)
{
#ifndef REPLAY                                          /* there, only the fuel decides when a thread stops */
    struct processor *lowest = NULL;
    if (!heap_count || __atomic_load_n(&idle, __ATOMIC_RELAXED)) return;
    for (int i = 0; i < __atomic_load_n(&processor_count, __ATOMIC_ACQUIRE); i++) {
        struct processor *P = processors[i];
        if (!P->chosen) return;
        if (!__atomic_load_n(&P->preempt, __ATOMIC_RELAXED) && (!lowest || P->boosted < lowest->boosted)) lowest = P;
    }
    if (lowest && lowest->boosted < heap[0].boosted) take_away(lowest);
#endif
}

/* What is in the other queues, from before there were priorities. */
static void gather(void)
{
    word t;
    for (int i = 0; i < __atomic_load_n(&processor_count, __ATOMIC_ACQUIRE); i++)
        for (int class = WOKEN; class <= FRESH; class++)
            while ((t = take(&queues[i][class]))) add_ranked(t, class);
    while (__atomic_load_n(&shared_count, __ATOMIC_ACQUIRE)) {
        pthread_mutex_lock(&shared_lock);
        if (shared_count) {
            struct entry e = SHARED(0);
            shared_first++;
            __atomic_store_n(&shared_count, shared_count - 1, __ATOMIC_RELEASE);
            if (e.class == SPENT) __atomic_store_n(&spent, spent - 1, __ATOMIC_RELAXED);
            add_ranked(e.thread, e.class);
        }
        pthread_mutex_unlock(&shared_lock);
    }
}

static void set_rank(struct processor *P, double rank, double boosted)
{
    __atomic_store(&P->rank, &rank, __ATOMIC_RELAXED);
    __atomic_store(&P->boosted, &boosted, __ATOMIC_RELAXED);
}
static void choose(struct processor *P, word thread, double rank, double boosted)       /* 0: nobody. We hold ranked_lock */
{
    word quantum = thread ? self_word(thread, self_quantum) : FALSE;
    P->chosen = thread;
    set_rank(P, rank, boosted);
    __atomic_store_n(&P->slice, quantum == FALSE ? SLICE : (int)UNFIX(quantum), __ATOMIC_RELAXED);
}

static __attribute__((noinline)) void push_ranked(word thread, int class)
{
    pthread_mutex_lock(&ranked_lock);
    add_ranked(thread, class);
    note_highest();
    make_room();
    pthread_mutex_unlock(&ranked_lock);
}

/* Returns true if another processor must be told, with wake_all. */
static int push(struct processor *P, word thread, int class)
{
    if (EXPLORING) return add_shared(thread, SPENT), 0;     /* for rt_made_ready, which wants one at a time */
    struct host_call *h = waits_in(thread);
    if (h) {
        struct processor *owner = h->processor;
        push_ready(h);
        return owner != P;
    }
    if (RANKED()) return push_ranked(thread, class), 0;
    if (class == SPENT) add_shared(thread, SPENT);
    else add(&queues[P->id][class], thread);
    return 0;
}

/* Take half of what another processor has in one of its queues. */
static word steal_from(struct processor *P, struct queue *victim, int class)
{
    word thread = take(victim);
    size_t more = length(victim) / 2;
    for (size_t i = 0; thread && i < more && i < AT_MOST; i++) {
        word t = take(victim);
        if (!t) break;
        add(&queues[P->id][class], t);
    }
    return thread;
}


/* ---- Sleeping threads ------------------------------------------------------------------ */

/* A binary heap: the first to wake up is at 0. Protected by idle_lock, except
** next_wake: the time of the first, or a time that never comes. Each thread knows
** its place, in its slot, so that a timer that is no longer needed can be removed.
** Some also wait for a file, fd; for the others it is -1. */
static struct sleeper { word when, thread; int fd; } *sleepers;
static size_t sleeper_count, sleeper_size;
#define NEVER  (~(word)0)
static word next_wake = NEVER;

static void set_next_wake(void)
{
    __atomic_store_n(&next_wake, sleeper_count ? sleepers[0].when : NEVER, __ATOMIC_RELAXED);
}
static int somebody_wakes(word time) { return __atomic_load_n(&next_wake, __ATOMIC_RELAXED) <= time; }

static void place(size_t i, struct sleeper s)
{
    sleepers[i] = s;
    STORE(THREAD_SLOT(s.thread), FIX(i));
}

/* Put s at i, where there is a hole, or closer to the first. */
static void move_up(size_t i, struct sleeper s)
{
    for (; i > 0 && sleepers[(i - 1) / 2].when > s.when; i = (i - 1) / 2) place(i, sleepers[(i - 1) / 2]);
    place(i, s);
}

static void add_sleeper(word when, word thread, int fd)
{
    if (sleeper_count == sleeper_size) {
        sleepers = realloc(sleepers, (sleeper_size = 2 * sleeper_size + 64) * sizeof *sleepers);
        if (!sleepers) fatal("out of memory");
    }
    move_up(sleeper_count++, (struct sleeper){ when, thread, fd });
    set_next_wake();
}

static word remove_sleeper(size_t i)
{
    word thread = sleepers[i].thread;
    size_t n = --sleeper_count;
    struct sleeper last = sleepers[n];
    if (i < n) {
        for (size_t child; (child = 2 * i + 1) < n; i = child) {
            if (child + 1 < n && sleepers[child + 1].when < sleepers[child].when) child++;
            if (last.when <= sleepers[child].when) break;
            place(i, sleepers[child]);
        }
        move_up(i, last);
    }
    STORE(THREAD_SLOT(thread), FALSE);
    set_next_wake();
    return thread;
}

/* If it waits for a file as well, it no longer does: it must not be made ready twice. */
int cancel_sleep(word thread)
{
    word i = THREAD_SLOT(thread);
    if (!IS_FIXNUM(i) || (size_t)UNFIX(i) >= sleeper_count || sleepers[UNFIX(i)].thread != thread) return 0;
    int fd = sleepers[UNFIX(i)].fd;
    remove_sleeper(UNFIX(i));
    if (fd >= 0) stop_waiting(fd, thread);
    return 1;
}


/* ---- Finding something to do --------------------------------------------------------------- */

/*
** Time goes by in ticks, which the ticker counts while there is something to do. A thread that computes is
** interrupted after a time slice if others wait, and at the next tick if one of them is WOKEN.
*/
static unsigned ticks;
/* #f, or a procedure that is called instead of switching (%gambit-heartbeat!): Gambit's ##thread-heartbeat!, when a program sets it. Then
** sleepers and files are looked at only when no thread is ready. */
static word gambit_beat = FALSE;
static unsigned beat_at;                                /* the tick of the last beat: a beat does not wait for one thread's turn to be long */
#define OWN_BEAT() UNLIKELY(__atomic_load_n(&gambit_beat, __ATOMIC_RELAXED) != FALSE)
#ifdef REPLAY                                           /* there is no ticker, and time may not decide */
# define NOW(P)  ((P)->turn / 16)
#else
# define NOW(P)  __atomic_load_n(&ticks, __ATOMIC_RELAXED)
#endif

/*
** A processor with an empty queue first searches: it looks at the queues of the
** others for some microseconds. If it finds nothing it sleeps, that is, becomes
** idle. Waking up an idle processor takes a system call, so we only do it if
** nobody is searching.
**
** One of the idle processors is the watchman: it sleeps in poll_files, waiting for
** files and for the first sleeper, and the others wait for `work`. When the watchman
** has something to do, nobody takes its place at once: often it will be back in a
** moment. Until then, and if no processor is idle, the ticker watches, and tells one of them.
*/
static pthread_mutex_t idle_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t  work = PTHREAD_COND_INITIALIZER; /* signaled when there is some */
static int searching;                                   /* number of processors */
static pthread_cond_t busy;                             /* the ticker rests until some processor is */
static int resting;
static int watching, alarmed;                           /* is there a watchman? told to wake up? */
static word watch_until;                                /* when it will wake up by itself */
static word tick_until;                                 /* the same for the ticker, if it is watching, else 0 */

void lock_scheduler(void)           { pthread_mutex_lock(&idle_lock); }
void unlock_scheduler(void)         { pthread_mutex_unlock(&idle_lock); }

/* We hold idle_lock. */
static void wake_watchman(void)
{
    if (watching && !alarmed) alarmed = 1, poll_alarm(1);
}

/*
** The processors are started one after the other, when there is work for them: a program with a few threads that mostly wait
** needs one or two of 16, and each costs an OS thread and a region.
*/
static int wanted;                                      /* how many there may be; 0 as long as there are no threads */
static int starting;                                    /* one is on its way; it will look for work */
static void *run_processor(void *);

static int start_another(void)
{
    pthread_t t;
    int most = __atomic_load_n(&wanted, __ATOMIC_RELAXED);
    if (__atomic_load_n(&processor_count, __ATOMIC_RELAXED) >= most || __atomic_exchange_n(&starting, 1, __ATOMIC_SEQ_CST)) return 0;
    /* Now nobody else starts one; and processor_count is right, as it changes before `starting'. */
    if (__atomic_load_n(&processor_count, __ATOMIC_ACQUIRE) >= most) { __atomic_store_n(&starting, 0, __ATOMIC_RELEASE); return 0; }
    if (pthread_create(&t, NULL, run_processor, NULL)) {
        __atomic_store_n(&wanted, 0, __ATOMIC_RELAXED); /* the system allows no more: then we do with these */
        __atomic_store_n(&starting, 0, __ATOMIC_RELEASE);
        return 0;
    }
    pthread_detach(t);
    return 1;
}

/* Call after adding a thread to a queue. Returns true if somebody had to be woken for it. */
int wake_somebody(void)
{
    /* Either we see that a processor is idle or searching, or it sees the thread
    ** we added when it looks at the queues one last time: hence this fence, and
    ** its counterparts in search() and next_thread(). */
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    if (__atomic_load_n(&searching, __ATOMIC_RELAXED)) return 0;
    if (!__atomic_load_n(&idle, __ATOMIC_RELAXED)) return start_another();
    pthread_mutex_lock(&idle_lock);
    if (idle > watching) pthread_cond_signal(&work);
    else wake_watchman();
    pthread_mutex_unlock(&idle_lock);
    return 1;
}

/*
** Is it worth it? To wake a processor takes some microseconds, here and there. If all it finds is a thread that passes on a message and
** waits again, that was a waste; worse, two threads that talk to each other are now on two processors, and have to wake one for each word. Nobody
** knows beforehand what a thread will do. So we learn it: a processor may wake others for its threads only WAKES times, until one that
** has taken some of them was busy for longer than that costs; then WAKES times again. If it may not, its threads wait for their turn
** here, or for the ticker: at each tick it wakes somebody as long as there is a thread that waits anywhere, and each
** processor may try once more. So threads that have something to do are on all processors at once; those that only talk to each other stay on
** one, and are as fast as if there were no others.
*/
#define WAKES  4
#if defined(__x86_64__)
# define CYCLES()  __builtin_ia32_rdtsc()               /* only compared with others of the same processor */
# define WORTH     50000                                /* 10 to 20 microseconds */
#else
# define CYCLES()  clock_ns()
# define WORTH     15000
#endif

static inline void wake_for_ours(struct processor *P)
{
#ifndef NO_SECOND_LOOK
    if (__atomic_load_n(&P->wakes, __ATOMIC_RELAXED) <= 0) return;
#endif
    if (wake_somebody()) __atomic_fetch_sub(&P->wakes, 1, __ATOMIC_RELAXED);       /* one that helped may write it, too */
}

/* P has taken threads from another one, and has nothing to do any more. Did it pay? */
static inline void note_help(struct processor *P)
{
    if (!P->helped) return;
    if (CYCLES() - P->helping_since > WORTH) __atomic_store_n(&P->helped->wakes, WAKES, __ATOMIC_RELAXED);
    P->helped = NULL;
}

/* We hold idle_lock. */
void make_ready(word thread)
{
    if (push(&vm, thread, WOKEN)) {                         /* only one processor will do, but which? */
        pthread_cond_broadcast(&work);
        wake_watchman();
    }
}

void sleep_until(word when, word thread, int fd)
{
    add_sleeper(when, thread, fd);
    if (watching) { if (when < watch_until) wake_watchman(); }
    else if (when < tick_until) tick_until = 0, wake_ticker();
}

/* The first sleeper goes to our queue. If it waits for a file as well, `%wait` shall not return the number of that file: that would
** say that the file is ready. Perhaps it is, and nobody had time to look: if all processors are busy, or the program was stopped for a
** while, the time is over for many whose input came long ago. So we ask, or a server under load would drop its clients. */
static void wake_first(void)
{
    int fd = sleepers[0].fd;
    word thread = remove_sleeper(0);
    if (fd >= 0) {
        int ready = file_ready(fd, thread);
        stop_waiting(fd, thread);
        if (!ready) STORE(THREAD_WAITS_FOR(thread), FALSE);
    }
    make_ready(thread);
}

/* All whose time has come. */
static void wake_sleepers(void)
{
    int woken = 0;
    if (__atomic_load_n(&next_wake, __ATOMIC_RELAXED) == NEVER) return;
#ifdef REPLAY                                           /* the log says how many */
    word t = clock_ns();
    if (!replay_optional('Z', somebody_wakes(t))) return;
    if (replay_playing()) for (woken = (int)replay_more(0); woken > 0; woken--) wake_first();
    else {
        for (; sleeper_count && sleepers[0].when <= t; woken++) wake_first();
        replay_more(woken);
    }
    replay_end();
#else
    if (!somebody_wakes(about_now())) return;
    word t = clock_ns();
    if (!somebody_wakes(t)) return;
    pthread_mutex_lock(&idle_lock);
    for (; sleeper_count && sleepers[0].when <= t; woken++) wake_first();
    pthread_mutex_unlock(&idle_lock);
    if (woken > 1) wake_somebody();
#endif
}

/* A thread that waited inside a callback on P and can go on, or 0. */
static word take_ready(struct processor *P)
{
    if (!P->ready_first && __atomic_load_n(&P->ready, __ATOMIC_RELAXED))
        for (struct host_call *h = __atomic_exchange_n(&P->ready, NULL, __ATOMIC_ACQ_REL), *next; h; h = next) {
            next = h->next_ready;                           /* reverse them */
            h->next_ready = P->ready_first;
            P->ready_first = h;
        }
    struct host_call *h = P->ready_first;
    if (!h) return 0;
    P->ready_first = h->next_ready;
    return h->thread;
}

/* Once in a time slice: if another processor, any, has more waiting threads than we have, take half of the
** difference. So those that never leave the queues, as they only yield, get about the same time everywhere. */
static void balance(struct processor *P, unsigned now)
{
    int n = __atomic_load_n(&processor_count, __ATOMIC_RELAXED);
    if (n == 1) return;
    int v = (P->id + 1 + now / SLICE % (n - 1)) % n;
    for (int class = WOKEN; class <= FRESH; class++) {
        size_t ours = length(&queues[P->id][class]), theirs = length(&queues[v][class]);
        for (size_t more = theirs > ours ? (theirs - ours) / 2 : 0, i = 0; i < more && i < AT_MOST; i++) {
            word t = take(&queues[v][class]);
            if (!t) break;
            add(&queues[P->id][class], t);
        }
    }
}

/* Does another processor have a WOKEN thread that waits? */
static word others_woken(struct processor *P)
{
    for (int i = 1, n = __atomic_load_n(&processor_count, __ATOMIC_ACQUIRE); i < n; i++) {
        struct queue *q = &queues[(P->id + i) % n][WOKEN];
        if (occupied(q)) return steal_from(P, q, WOKEN);
    }
    return 0;
}

/*
** Who comes first? Decided at the first turn of a processor in each tick, so that the others cost no more than taking a
** thread from a queue. We know whose turn it was when the tick came, and count the ticks (as Unix always has done).
**
** `debt': how many ticks more the WOKEN threads have had than the FRESH and SPENT ones, while some of these waited. When it is a time
** slice, they come first, and are not interrupted, until it is paid. `shared_debt': the same for the FRESH threads and those of the
** shared queue. What somebody gets while the others do not want it is no credit for later: neither is less than 0.
*/
static void new_tick(struct processor *P, unsigned now, int some_fresh, int some_shared)
{
    int n = now - P->now < SLICE ? (int)(now - P->now) : SLICE, class = P->class;
    P->debt += class == WOKEN ? n : -n;
    if (class == NOBODY || P->debt < 0 || !(some_fresh || some_shared)) P->debt = 0;
    P->shared_debt += class == FRESH ? n : class == SPENT ? -n : 0;
    if (class == NOBODY || P->shared_debt < 0 || !some_shared) P->shared_debt = 0;
    __atomic_store_n(&P->owes, P->debt >= SLICE || (P->owes && P->debt > 0), __ATOMIC_RELAXED);
    P->owes_shared = P->shared_debt >= SLICE || (P->owes_shared && P->shared_debt > 0);
    if (now / SLICE != P->now / SLICE) balance(P, now);
    if (__atomic_load_n(&P->wakes, __ATOMIC_RELAXED) < 1) __atomic_store_n(&P->wakes, 1, __ATOMIC_RELAXED);
    P->now = now;
}

/* The ticker reads what we write here. */
static inline void begin_turn(struct processor *P, int class)
{
    __atomic_store_n(&P->since, P->now, __ATOMIC_RELAXED);
    __atomic_store_n(&P->class, class, __ATOMIC_RELAXED);
    if (__atomic_load_n(&P->preempt, __ATOMIC_RELAXED)) __atomic_store_n(&P->preempt, 0, __ATOMIC_RELAXED);     /* that was for the one before */
}

/* The same for a program with priorities. */
static __attribute__((noinline)) word own_ranked(struct processor *P, unsigned now)
{
    word thread = P->turn % 2 ? take_ready(P) : 0;      /* only we can run this one */
    int class = WOKEN;
    pthread_mutex_lock(&ranked_lock);
    if (P->class != NOBODY) {                           /* whose turn was it at the ticks since we last looked? */
        int ticks = now - P->now < SLICE ? now - P->now : SLICE;
        if (P->class == WOKEN) boost_debt += ticks;
        else boost_debt = boost_debt > ticks ? boost_debt - ticks : 0;
        if (boost_debt > SLICE) boost_debt = SLICE;
        no_boost = boost_debt == SLICE || (no_boost && boost_debt);
    }
    gather();
    if (!thread && heap_count) {
        struct ranked e = take_ranked(0);
        thread = e.thread, class = e.class;
        choose(P, thread, e.rank, e.boosted);
    } else {
        if (!thread) thread = take_ready(P);
        double rank = thread ? rank_of(thread) : -INFINITY;
        choose(P, thread, rank, rank);
    }
    note_highest();
    P->now = now;
    begin_turn(P, thread ? class : NOBODY);             /* before anybody can tell us to stop this one */
    pthread_mutex_unlock(&ranked_lock);
    return thread;
}

/*
** What P can run without searching. WOKEN threads go first, then FRESH ones, then those of the shared queue, unless there are debts. So as long
** as something waits in the other classes, they get at least half of the time of the processor; and among them, the shared queue
** at least half of that.
*/
static __attribute__((noinline)) word own_thread(struct processor *P)
{
    struct queue *woken = &queues[P->id][WOKEN], *fresh = &queues[P->id][FRESH];
    unsigned now = NOW(P), turn = P->turn++;
    int some_shared = __atomic_load_n(&shared_count, __ATOMIC_ACQUIRE) > 0, first = now != P->now;
    word thread = 0;

    if (!OWN_BEAT() || !(occupied(woken) || occupied(fresh) || some_shared || P->ready_first || __atomic_load_n(&P->ready, __ATOMIC_RELAXED)
                         || __atomic_load_n(&heap_count, __ATOMIC_RELAXED)))
        wake_sleepers();
    P->interrupted = 0;
    if (RANKED()) {
#ifdef REPLAY
        if (turn % 64 == 0) ask_files(0, 0);
#endif
        return own_ranked(P, now);
    }
    if (UNLIKELY(first)) new_tick(P, now, occupied(fresh), some_shared);
#ifdef REPLAY
    if (turn % 64 == 0) ask_files(0, 0);
#endif
    if (turn % 2) thread = take_ready(P);
    if (!thread && !P->owes) thread = take(woken);
    /* Those of the shared queue may compute for milliseconds, so we may look around before. */
    if (!thread && first && some_shared && !P->owes) thread = others_woken(P);
    if (thread) { begin_turn(P, WOKEN); return thread; }

    if (some_shared && P->owes_shared && (thread = take_shared(P))) { begin_turn(P, SPENT); return thread; }
    if ((thread = take(fresh))) { begin_turn(P, FRESH); return thread; }
    if (some_shared && (thread = take_shared(P))) { begin_turn(P, SPENT); return thread; }

    if (!(thread = take(woken))) thread = take_ready(P);
    begin_turn(P, thread ? WOKEN : NOBODY);
    return thread;
}

/* The same in the usual case, where nothing else is to be thought of: most turns take less than a microsecond. */
static inline word next_own_thread(struct processor *P)
{
#ifndef REPLAY
    word thread;
    if (LIKELY(NOW(P) == P->now && !P->interrupted && !P->owes && !RANKED() && __atomic_load_n(&next_wake, __ATOMIC_RELAXED) == NEVER
               && !P->ready_first && !__atomic_load_n(&P->ready, __ATOMIC_RELAXED))) {
        if ((thread = take(&queues[P->id][WOKEN]))) { begin_turn(P, WOKEN); return thread; }
        if (!P->owes_shared && (thread = take(&queues[P->id][FRESH]))) { begin_turn(P, FRESH); return thread; }
    }
#endif
    return own_thread(P);
}

/*
** Look for something to steal, but only take what has been waiting since the
** last time we looked. Threads that communicate wake each other up all the time;
** the one that is ready will run in a moment, where its data is. Moving it to
** another processor would only slow it down. (Searching longer than this takes CPU
** time from others: with 20 rounds, a quarter of all in a web server on 16 cores.)
*/
#define ROUNDS  2
#define PAUSES  128                                     /* between rounds; 2 to 5 microseconds */

static word search(struct processor *P)
{
    size_t seen[MAX_PROCESSORS][2];
    word thread = 0;
    __atomic_add_fetch(&searching, 1, __ATOMIC_SEQ_CST);
    for (int round = 0; round < ROUNDS && !thread; round++) {
        int n = __atomic_load_n(&processor_count, __ATOMIC_ACQUIRE);
        for (int class = WOKEN; class <= FRESH; class++)
            for (int i = 1; i < n && !thread; i++) {
                int v = (P->id + i) % n;
                struct queue *q = &queues[v][class];
                size_t head = __atomic_load_n(&q->head, __ATOMIC_ACQUIRE);
                if (round && seen[v][class] == head && occupied(q) && (thread = steal_from(P, q, class))) {
                    begin_turn(P, class);
                    P->helped = processors[v], P->helping_since = CYCLES();
                }
                seen[v][class] = head;
            }
        if (!thread) {
            for (int i = 0; i < PAUSES; i++) PAUSE();
            let_collect(P);
            thread = own_thread(P);
        }
    }
    int others = __atomic_sub_fetch(&searching, 1, __ATOMIC_SEQ_CST);
    if (thread && !others) wake_for_ours(P);            /* there may be more where this came from */
    return thread;
}

/* Is there a thread that will go on inside a callback, once its processor has woken up? */
static int somebody_ready(void)
{
    for (int i = 0; i < __atomic_load_n(&processor_count, __ATOMIC_ACQUIRE); i++)
        if (__atomic_load_n(&processors[i]->ready, __ATOMIC_ACQUIRE)) return 1;
    return 0;
}

/* We hold idle_lock. */
static int something_to_watch(void) { return sleeper_count || threads_poll(); }

/* We hold idle_lock, but not while we wait. Returns how many files are ready, for poll_wake. */
static int be_watchman(void)
{
    watch_until = next_wake;
    __atomic_store_n(&watching, 1, __ATOMIC_RELAXED);
    pthread_mutex_unlock(&idle_lock);
    int ready = poll_files(watch_until);
    pthread_mutex_lock(&idle_lock);
    __atomic_store_n(&watching, 0, __ATOMIC_RELAXED);
    if (alarmed) alarmed = 0, poll_alarm(0);
    return ready;
}

/* Why did next_thread return 0? Another processor may serve the signals before we do, so we cannot find out later. */
static _Thread_local int is_deadlock;

/* Is a thread waiting for its turn, anywhere? */
static int some_wait(void)
{
    if (__atomic_load_n(&shared_count, __ATOMIC_ACQUIRE) > 0 || __atomic_load_n(&heap_count, __ATOMIC_ACQUIRE) > 0) return 1;
    for (int i = 0; i < __atomic_load_n(&processor_count, __ATOMIC_ACQUIRE); i++)
        if (occupied(&queues[i][WOKEN]) || occupied(&queues[i][FRESH])) return 1;
    return 0;
}

/* The next thread to run on P, or 0 if there are signals, or if all are waiting for each other. Our stack must be
** empty: we may have to wait, and there may be collections meanwhile. */
static word next_thread(struct processor *P)
{
    is_deadlock = 0;
#ifdef REPLAY                                           /* there are no others */
    for (;;) {
        word thread = own_thread(P);
        if (thread) return thread;
        if (signals_pending()) return 0;
        if (!sleeper_count && !threads_poll()) { is_deadlock = 1; return 0; }
        if (!replay_wait(sleeper_count ? sleepers[0].when : 0)) return 0;
    }
#endif
    for (int again = 0;; again = 1) {
        /* If all are busy, somebody has to ask for files, too. */
        if (P->interrupted && !__atomic_load_n(&watching, __ATOMIC_RELAXED)) poll_now();
        word thread = next_own_thread(P);
        if (!thread && !__atomic_load_n(&watching, __ATOMIC_RELAXED)) {
            poll_now();
            thread = own_thread(P);
        }
        /* While we were searching, nobody was woken for threads that came: we have to do that when we find the first. Mostly that is in search(); but
        ** when we have seen them only in our last look, a tick may have come, and balance() has brought one. */
        if (thread && again && some_wait()) wake_for_ours(P);
        if (!thread) note_help(P);
        if (!thread && __atomic_load_n(&processor_count, __ATOMIC_RELAXED) > 1 && __atomic_load_n(&searching, __ATOMIC_RELAXED) < 2)
            thread = search(P);
        if (thread) return thread;
        if (signals_pending()) return 0;                /* whoever they are for may be waiting */

        begin_blocking(P);
        pthread_mutex_lock(&idle_lock);
        __atomic_store_n(&idle, idle + 1, __ATOMIC_RELAXED);
        __atomic_thread_fence(__ATOMIC_SEQ_CST);
        int deadlock = 0, ready = 0, found = __atomic_load_n(&vm.ready, __ATOMIC_ACQUIRE) || some_wait();
        if (!found) {
            if (!watching && something_to_watch())
                ready = be_watchman();
            else if (idle == __atomic_load_n(&processor_count, __ATOMIC_ACQUIRE) && !something_to_watch() && !somebody_ready())
                deadlock = 1;
            else
                pthread_cond_wait(&work, &idle_lock);
        }
        __atomic_store_n(&idle, idle - 1, __ATOMIC_RELAXED);
        if (resting) resting = 0, pthread_cond_signal(&busy);
        pthread_mutex_unlock(&idle_lock);
        end_blocking(P);
        if (deadlock) { is_deadlock = 1; return 0; }
        if (ready) poll_wake(ready);
    }
}


/* ---- Processors ------------------------------------------------------------------------------- */

#define REST        100000000                           /* nanoseconds, if there is nothing to do */
#define TOLD        100000                              /* how long we wait for somebody to do what we have told him */

/* If all processors wait, there is nothing to interrupt until one of them goes on. But signals
** can come, so have a look now and then. We hold idle_lock. */
static void rest(void)
{
    struct timespec until;
    clock_gettime(CLOCK_MONOTONIC, &until);
    until.tv_nsec += REST;
    if (until.tv_nsec >= 1000000000) until.tv_nsec -= 1000000000, until.tv_sec++;
    resting = 1;
    pthread_cond_timedwait(&busy, &idle_lock, &until);
    resting = 0;
}

/* Let another thread run on P, at its next test for space. */
static void take_away(struct processor *P)
{
    __atomic_store_n(&P->preempt, 1, __ATOMIC_RELAXED);
    interrupt(P);
}

/* Can a WOKEN thread take the place of the one on P? */
static int gives_way(struct processor *P)
{
    int class = __atomic_load_n(&P->class, __ATOMIC_RELAXED);
    return (class == FRESH || class == SPENT) && !__atomic_load_n(&P->owes, __ATOMIC_RELAXED)
        && !__atomic_load_n(&P->preempt, __ATOMIC_RELAXED);
}

/* Something is to be done at once: who shall do it? Somebody who is idle; or else, of those that can give way, the one whose turn
** is the longest. If there is none, all have short turns, or a right to theirs, and somebody will look soon. */
static void tell_somebody(unsigned now)
{
    struct processor *longest = NULL;
    if (__atomic_load_n(&idle, __ATOMIC_RELAXED)) { wake_somebody(); return; }
    for (int i = 0; i < __atomic_load_n(&processor_count, __ATOMIC_ACQUIRE); i++) {
        struct processor *P = processors[i];
        if (gives_way(P) && (!longest || now - __atomic_load_n(&P->since, __ATOMIC_RELAXED) > now - __atomic_load_n(&longest->since, __ATOMIC_RELAXED)))
            longest = P;
    }
    if (longest && !OWN_BEAT()) take_away(longest);     /* with another heartbeat, a sleeper waits until no thread is ready */
}

/* Once in each tick. `waits': does P get a sleeper or a file to look after, if its thread does not stop by itself? */
static void look_at(struct processor *P, unsigned now, int waits)
{
    static size_t seen[MAX_PROCESSORS];                 /* the head of the queue of WOKEN threads at the last tick */
    struct queue *woken = &queues[P->id][WOKEN], *fresh = &queues[P->id][FRESH];
    size_t head = __atomic_load_n(&woken->head, __ATOMIC_RELAXED);
    int some_woken = occupied(woken), some_ready = __atomic_load_n(&P->ready, __ATOMIC_RELAXED) != NULL;
    __attribute__((unused)) int stuck = some_woken && head == seen[P->id];
    seen[P->id] = head;
    if (OWN_BEAT()) {                                   /* once in a time slice, whether or not others wait */
        if (now - __atomic_load_n(&beat_at, __ATOMIC_RELAXED) >= SLICE) take_away(P);
    } else if (RANKED()) {
        double rank, boosted, theirs;
        __atomic_load(&P->rank, &rank, __ATOMIC_RELAXED), __atomic_load(&P->boosted, &boosted, __ATOMIC_RELAXED);
        __atomic_load(&highest, &theirs, __ATOMIC_RELAXED);
        int over = now - __atomic_load_n(&P->since, __ATOMIC_RELAXED) >= (unsigned)__atomic_load_n(&P->slice, __ATOMIC_RELAXED);
        if (waits || some_ready || some_woken || occupied(fresh) || theirs > boosted || (over && theirs >= rank)) take_away(P);
    } else if ((some_woken || some_ready) && gives_way(P)) take_away(P);
    else if (now - __atomic_load_n(&P->since, __ATOMIC_RELAXED) >= SLICE) {
        if (waits || some_woken || some_ready || occupied(fresh) || __atomic_load_n(&shared_count, __ATOMIC_RELAXED)) take_away(P);
    }
#ifndef NO_SECOND_LOOK                                  /* see the ticker */
    else if (stuck) tell_somebody(now);                 /* who will find it: see others_woken */
#endif
    /* Those that have nothing else to do only go on, but have to read all variables and objects from memory again: GCC may keep
    ** what a loop reads in a register, so without this, a thread that waits for another one to change a variable might
    ** never see it. */
    if (now % SLICE == 0) interrupt(P);
}

/*
** An OS thread of its own. It counts the ticks, and interrupts the processors whose thread has run for long enough; they will notice
** at their next test for space. While no idle processor watches files and sleepers, it does, but leaves the rest to the
** processors: it tells one of them, who finds the thread and runs it.
*/
__attribute__((unused)) static void *ticker(void *unused)
{
    word next_tick = clock_ns() + TICK, told = 0;       /* until when we do not look for sleepers and files again */
    for (;;) {
        pthread_mutex_lock(&idle_lock);
        if (idle == __atomic_load_n(&processor_count, __ATOMIC_ACQUIRE)) rest();
        int watch = !watching && something_to_watch();
        word until = next_tick;
        if (watch && next_wake < until) until = next_wake > told ? next_wake : told;
        if (until > next_tick) until = next_tick;
        tick_until = watch || !watching ? until : 0;
        pthread_mutex_unlock(&idle_lock);
        int files = tick_wait(until, watch && clock_ns() >= told);

        word time = clock_ns();
        if (signals_pending()) wake_somebody();         /* if all wait, nobody else would see them */
        pthread_mutex_lock(&idle_lock);
        watch = !watching && something_to_watch();
        tick_until = 0;
        pthread_mutex_unlock(&idle_lock);
        unsigned now = NOW(&vm);
        if (watch && time >= told && (files || somebody_wakes(time))) tell_somebody(now), told = time + TOLD;
        if (time < next_tick) continue;

        next_tick = time + TICK;
        __atomic_store_n(&ticks, ++now, __ATOMIC_RELAXED);
        if (watch && now % SLICE == 0) {                /* the next watchman, if somebody is idle */
            pthread_mutex_lock(&idle_lock);
            pthread_cond_signal(&work);
            pthread_mutex_unlock(&idle_lock);
        }
        __attribute__((unused)) int some = __atomic_load_n(&shared_count, __ATOMIC_RELAXED) > 0 || __atomic_load_n(&heap_count, __ATOMIC_RELAXED) > 0;
        for (int i = 0; i < __atomic_load_n(&processor_count, __ATOMIC_ACQUIRE); i++) {
            look_at(processors[i], now, watch);
            some |= occupied(&queues[i][WOKEN]) || occupied(&queues[i][FRESH]);
        }
#ifndef NO_SECOND_LOOK                                  /* for tests/smp: then a wake-up that is lost is not found here, but stops the program */
        if (some) wake_somebody();                      /* a thread that had others go first may have been overlooked */
#endif
    }
    return unused;
}

static void *run_processor(void *unused)
{
    struct processor *P = &vm;
    P->dynamic = NIL;
    P->thread = FALSE;
    start_processor(P);
    __atomic_store_n(&starting, 0, __ATOMIC_SEQ_CST);   /* we are going to search; or to look one last time, like all that become idle */
    host_start_processor();
    tower_run(rt_schedule, P->sp, P->hp, FALSE, FALSE, FALSE, FALSE);
    return unused;
}

static void visit_threads(void (*visit)(word *))
{
    /* The processors are stopped, or idle: then they do not touch any thread. */
    visit_waiters(visit);
    for (int i = 0; i < processor_count; i++)
        for (int class = WOKEN; class <= FRESH; class++) {
            struct queue *q = &queues[i][class];
            for (size_t j = q->head; j != q->tail; j++) visit(&q->ring->slot[j & (q->ring->size - 1)]);
            for (struct ring *r = q->ring->older, *older; r; r = older) older = r->older, free(r);
            q->ring->older = NULL;
        }
    for (size_t i = 0; i < shared_count; i++) visit(&SHARED(i).thread);
    for (size_t i = 0; i < heap_count; i++) visit(&heap[i].thread);
    for (int i = 0; i < processor_count; i++) if (processors[i]->chosen) visit(&processors[i]->chosen);
    visit(&gambit_beat);
    for (size_t i = 0; i < sleeper_count; i++) visit(&sleepers[i].thread);
}

#ifdef REPLAY
int others_ready(void) { return queues && (occupied(&queues[0][WOKEN]) || occupied(&queues[0][FRESH]) || shared_count || heap_count || sleeper_count || vm.ready || vm.ready_first); }

/* The program has stopped, and somebody looks at it in the debugger: none of its threads may go on, or it could even end meanwhile. This
** copy of the process will not continue it, so we need not know them any more. */
void stop_others(void)
{
    if (!queues) return;
    for (int class = WOKEN; class <= FRESH; class++) queues[0][class].head = queues[0][class].tail;
    shared_count = heap_count = spent = sleeper_count = 0;
    next_wake = NEVER;
}
#endif

/* How many processors? One for each core, unless TOWER_CORES says otherwise. */
static int cores(void)
{
#if defined(EXPLORE) || defined(REPLAY)
    return 1;
#endif
    char *s = getenv("TOWER_CORES");
    long n = s && *s ? strtol(s, NULL, 10) : sysconf(_SC_NPROCESSORS_ONLN);
    return n < 1 ? 1 : n > MAX_PROCESSORS ? MAX_PROCESSORS : (int)n;
}

/* Called once, by the first processor, when it starts the first thread. */
void start_scheduler(void)
{
    if (queues) return;
    int n = cores();
    queues = aligned_alloc(64, n * sizeof *queues);
    if (!queues) fatal("out of memory");
    memset(queues, 0, n * sizeof *queues);
    for (int i = 0; i < n; i++)
        for (int class = WOKEN; class <= FRESH; class++) queues[i][class].ring = new_ring(FIRST_SIZE, NULL);
    visit_scheduler_roots = visit_threads;
#ifdef REPLAY                                           /* replay.c counts the time */
    return;
#endif
    start_polling();
#ifdef __linux__
    prctl(PR_SET_TIMERSLACK, 1000, 0, 0, 0);            /* else Linux wakes us up to 50 microseconds late. Inherited by those we start */
#endif
    pthread_condattr_t monotonic;
    pthread_condattr_init(&monotonic);
    pthread_condattr_setclock(&monotonic, CLOCK_MONOTONIC);
    pthread_cond_init(&busy, &monotonic);
#ifndef EXPLORE                                          /* there, threads run until they wait */
    pthread_t t;
    if (pthread_create(&t, NULL, ticker, NULL)) fatal("cannot start an OS thread");
#endif
    __atomic_store_n(&wanted, n, __ATOMIC_RELAXED);
}


/* The end of a section in which a space test has failed in vain: let the next one fail again. */
void let_in(void)
{
    vm.leaving = 0;
    INTERRUPT_SELF();
}


/* ---- The operations --------------------------------------------------------------------------------- */

/*
** Drop the stack, run another thread.
**
** If we are in a callback, the others run on another C stack, and host_wait
** returns when our thread can go on. If the next thread is one that waited inside
** a callback, it is up to host_wait, on the C stack of that callback, to return it:
** we stay here until this C stack is needed again.
*/
static word thread_to_run(void)
{
    if (vm.host) return host_wait();
    for (;;) {
        word thread = next_thread(&vm);
        struct host_call *h = thread ? waits_in(thread) : NULL;
        if (!h) return thread;
        host_continue(h);
    }
}

SEGMENT(rt_schedule)
{
    start_scheduler();                                  /* the only thread may be the first to wait */
    sp = vm.high;
    __atomic_store_n(&vm.thread, FALSE, __ATOMIC_RELAXED);      /* rt_poke looks at it */
    if (EXPLORING && (vm.leaving & ~MISSED) != ON_THE_WAY && vm.leaving > (HELD | MISSED))      /* HELD: see %finish-thread */
        FAILED("a thread stops while it holds interruptions back");
    if (vm.leaving & MISSED && !EXPLORING) INTERRUPT(&vm);      /* it may be a signal */
    vm.leaving = 0;
    vm.dynamic = NIL;
    LAST_STEP();
    SAVE_REGISTERS();
    a1 = thread_to_run();
    LOAD_REGISTERS();
    sp = vm.high;
    if (!a1) {
        FRAME(0, rt_schedule_again);
        if (!is_deadlock) FORWARD(rt_serve_signals);
        TRAP(FALSE, intern("deadlock", 8, &vm), FALSE, FALSE);
    }
    /* Thread a1 is ours: its stack, and what it was waiting for or 'again (see %wait in lib/threads.scm). */
    NEXT_STEP(rt_run, 1, STEP_WRITE, a1, 1, FALSE);
    a2 = THREAD_RESUME(a1);
    if (a2 == FALSE) FAILED("a thread was made ready while it was running");
    THREAD_RESUME(a1) = FALSE;                          /* do not keep an old stack alive */
    NEXT_STEP(rt_run_why, 2, STEP_WRITE, a1, 8, FALSE);
    a3 = THREAD_WAITS_FOR(a1);
    STORE(THREAD_WAITS_FOR(a1), FALSE);
    /* First we say who is running, then look whether it is to be interrupted. Those who interrupt
    ** threads do it the other way round (rt_poke), so one of us will see the other. */
    NEXT_STEP(rt_run_thread, 3, STEP_RUN, a1, 0, FALSE);
    __atomic_exchange_n(&vm.thread, a1, __ATOMIC_SEQ_CST);
    NEXT_STEP(rt_run_look, 3, STEP_LOOK, a1, 7, FALSE);
    if (IS_CLOSURE(__atomic_load_n(&THREAD_PENDING(a1), __ATOMIC_SEQ_CST))) INTERRUPT_SELF();
    if (IS_VECTOR(a2)) a2 = VECTOR_REF(a2, 0);
    if (IS_CLOSURE(a2)) {
        FRAME(0, rt_schedule_again);
        JUMP0(ENTRY_OF(a2, 0), a2);
    }
    vm.sp = sp;
    push_underflow(&vm, a2, 0);
    sp = vm.sp;
    vm.dynamic = OBJECT_FIELD(a2, 1);
    RETURN(a3 == FALSE ? VOID : a3);
}

/* What a new thread returns to. */
SEGMENT(rt_schedule_again) { FORWARD(rt_schedule); }

/* (%poke thread): if it is running, it shall look at its pending field, soon. */
SEGMENT(rt_poke)
{
    STEP(rt_poke, 1, STEP_POKE, a1, 0, FALSE);
    IN_ORDER();                                         /* `pending' was written before, and the caller looks what the thread waits for afterwards */
    for (int i = 0; i < __atomic_load_n(&processor_count, __ATOMIC_ACQUIRE); i++)
        if (__atomic_load_n(&processors[i]->thread, __ATOMIC_SEQ_CST) == a1) INTERRUPT(processors[i]);
    RETURN(VOID);
}

/*
** (%suspend f)
**
** As soon as f has shown the thread to others, one of them may run it, while we
** are still on our way to %schedule. If our time slice ended just then, we would
** put the thread in our queue, and it would run twice. So as long as we are
** `leaving`, we are not interrupted.
*/
SEGMENT(rt_stay)                                        /* f returned: we go on */
{
    POP_FRAME(0);
    NEXT_STEP(rt_stay_here, 1, STEP_WRITE, vm.thread, 1, FALSE);
    if (EXPLORING && THREAD_RESUME(vm.thread) == FALSE) FAILED("a thread runs on two processors");
    THREAD_RESUME(vm.thread) = FALSE;
    NEXT_STEP(rt_stay_let_go, 1, STEP_LET_GO, vm.thread, 0, FALSE);
    LET_GO(ON_THE_WAY);
    RETURN(a1);
}

/* Save the stack in the current thread. */
#define SAVE_THREAD()                                                       \
    do {                                                                    \
        vm.sp = sp;                                                         \
        word k_ = capture(&vm), resume_ = k_;                               \
        NEXT_OPEN_END();                                                    \
        sp = vm.sp;                                                         \
        if (CURRENT_LEVEL) {                                                \
            vm.host->thread = vm.thread;                                    \
            OBJECT(resume_, KIND_VECTOR, 2);                                \
            INIT(resume_, 0, k_);                                           \
            INIT(resume_, 1, ADDRESS(vm.host));                             \
        }                                                                   \
        STORE(THREAD_RESUME(vm.thread), resume_);                           \
    } while (0)

SEGMENT(rt_suspend)
{
    POLL(rt_suspend, 1);
    STEP(rt_suspend, 1, STEP_SUSPEND, vm.thread, 1, FALSE);
    if (EXPLORING && vm.leaving) FAILED("a thread waits while it holds interruptions back");
    SAVE_THREAD();
    vm.leaving = ON_THE_WAY;
    FRAME(0, rt_stay);
    JUMP1(ENTRY_OF(a1, 1), a1, vm.thread);
}

/* (%ready! thread) */
SEGMENT(rt_readyX)
{
    start_scheduler();
    if (push(&vm, a1, IS_CLOSURE(THREAD_RESUME(a1)) ? FRESH : WOKEN)) {      /* to a processor that may be idle */
        pthread_mutex_lock(&idle_lock);
        pthread_cond_broadcast(&work);
        wake_watchman();
        pthread_mutex_unlock(&idle_lock);
    } else
        wake_for_ours(&vm);
    RETURN(VOID);
}

/* (%yield), and the end of a time slice */
SEGMENT(rt_yield)
{
    if (!queues) RETURN(VOID);
    if (vm.interrupted && OWN_BEAT()) {                 /* the end of a time slice, and the program has its own way */
        word beat = __atomic_load_n(&gambit_beat, __ATOMIC_RELAXED);
        vm.interrupted = 0;
        __atomic_store_n(&beat_at, NOW(&vm), __ATOMIC_RELAXED);
        JUMP0(ENTRY_OF(beat, 0), beat);
    }
    POLL(rt_yield, 0);
    STEP(rt_yield, 0, STEP_SUSPEND, vm.thread, 1, FALSE);
    SAVE_THREAD();
    if (RANKED() && !EXPLORING) {
        int over = vm.class == SPENT || NOW(&vm) - vm.since >= (unsigned)vm.slice;
        pthread_mutex_lock(&ranked_lock);
        choose(&vm, 0, -INFINITY, -INFINITY);
        pthread_mutex_unlock(&ranked_lock);
        push(&vm, vm.thread, !vm.interrupted ? FRESH : over ? SPENT : vm.class);
        wake_somebody();
    } else if (!vm.interrupted) {                              /* all others first */
        if (UNLIKELY(__atomic_load_n(&spent, __ATOMIC_RELAXED)) && !CURRENT_LEVEL && !EXPLORING) add_shared(vm.thread, FRESH);
        else push(&vm, vm.thread, FRESH);
    } else {
        push(&vm, vm.thread, vm.class == SPENT || NOW(&vm) - vm.since >= SLICE ? SPENT : FRESH);
        wake_somebody();                                /* only another processor can be idle, and not know yet */
    }
    FORWARD(rt_schedule);
}

SEGMENT(rt_gambit_heartbeatX)
{
    start_scheduler();                                  /* which makes the procedure a root of the collector */
    __atomic_store_n(&gambit_beat, a1, __ATOMIC_RELAXED);
    RETURN(VOID);
}

/* (%gambit-beat): what the usual heartbeat does, for a program that calls it from its own */
SEGMENT(rt_gambit_beat)
{
    if (!queues) RETURN(VOID);
    wake_sleepers();
    poll_now();
    vm.interrupted = 0;
    FORWARD(rt_yield);
}

/* (%sleep-until thread nanoseconds): puts a suspended thread to sleep. */
SEGMENT(rt_sleep_until)
{
    STEP(rt_sleep_until, 2, STEP_SLEEP, a1, UNFIX(a2), FALSE);
    start_scheduler();
    pthread_mutex_lock(&idle_lock);
    sleep_until(UNFIX(a2), a1, -1);
    pthread_mutex_unlock(&idle_lock);
    RETURN(VOID);
}

/* (%cancel-sleep thread): if it is still asleep, it will not wake up. Was it? */
SEGMENT(rt_cancel_sleep)
{
    STEP(rt_cancel_sleep, 1, STEP_CANCEL_SLEEP, a1, 0, FALSE);
    pthread_mutex_lock(&idle_lock);
    int asleep = cancel_sleep(a1);
    pthread_mutex_unlock(&idle_lock);
    RETURN(BOOL(asleep));
}

/*
** (%rank! thread): its priority may have changed, or who waits for its mutexes. Its rank is its `base', or that of a thread that waits for
** a mutex it holds, if this is higher. `lent' is a list of the mutexes to look at. Has the rank changed? Then whoever the
** thread itself waits for is next: see lib/priorities.scm. The lock makes one such change after the other, and each looks at the
** states as they are by then: so the last one is right.
*/
static word rank_of_waiters(word thread, word rank)     /* the highest: a number of Scheme, so nothing is to be allocated */
{
    for (word l = RECORD_REF(THREAD_MORE(thread), self_lent); IS_PAIR(l); l = CDR(l)) {
        word state = __atomic_load_n(&RECORD_REF(CAR(l), mutex_state), __ATOMIC_ACQUIRE);
        if (!IS_PAIR(state) || CAR(state) != thread) continue;
        for (int back = 0; back < 2; back++)
            for (word w = back ? CDR(CDR(state)) : CAR(CDR(state)); IS_PAIR(w); w = CDR(w))
                if (rank_of(CAR(w)) > number(rank)) rank = self_word(CAR(w), self_rank);
    }
    return rank;
}
SEGMENT(rt_rankX)
{
    start_scheduler();
    pthread_mutex_lock(&ranked_lock);
    __atomic_store_n(&ranked, 1, __ATOMIC_RELAXED);
    word more = THREAD_MORE(a1), old = RECORD_REF(more, self_rank), new = rank_of_waiters(a1, RECORD_REF(more, self_base));
    int changed = number(old) != number(new);
    if (changed) {
        STORE(RECORD_REF(more, self_rank), new);
        for (size_t i = 0; i < heap_count; i++)
            if (heap[i].thread == a1) {
                struct ranked e = take_ranked(i);
                e.boosted += number(new) - e.rank, e.rank = number(new);
                insert(e);
                break;
            }
        /* One that starts just now has chosen nobody, or did so before we had the lock, and then we see it. */
        for (int i = 0; i < __atomic_load_n(&processor_count, __ATOMIC_ACQUIRE); i++)
            if (processors[i]->chosen == a1) set_rank(processors[i], number(new), number(new) + processors[i]->boosted - processors[i]->rank);
        note_highest();
        make_room();
    }
    pthread_mutex_unlock(&ranked_lock);
    RETURN(BOOL(changed));
}

/* (%core-count) */
SEGMENT(rt_core_count) { RETURN(FIX(cores())); }

#ifdef EXPLORE                                          /* for lib/explore.scm */

/* (%run-ready thread): a processor of its own for a thread that is ready; drops the stack. */
SEGMENT(rt_run_ready)
{
    sp = vm.high;
    vm.thread = FALSE, vm.leaving = 0;
    FORWARD(rt_run);
}

/* (%made-ready): one of the threads made ready since the last call, or #f. */
SEGMENT(rt_made_ready)
{
    word thread = take_shared(&vm);
    RETURN(thread ? thread : FALSE);
}

/* (%wake thread): if it is asleep, no longer. Was it? */
SEGMENT(rt_wake)
{
    RETURN(BOOL(cancel_sleep(a1)));
}
#endif

