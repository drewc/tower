/*
** control.c - segments that manipulate the stack
** ==============================================
**
** Retrying after a failed space test, continuations, apply.
*/
#include <signal.h>
#include <stdarg.h>
#include <sys/time.h>
#include <unistd.h>
#include "runtime.h"
#include "explore.h"

/* ---- Retry --------------------------------------------------------------------- */

/*
** (%on-signal which f): call f when something happens outside: when the user types
** control-C (which = 0), or for each tick of processor time (1; for profilers):
** 1 ms if the system can do that, or 4 or 10. A signal can come at any moment; so it
** only makes the next space tests fail, and the processor that is the first to come
** here calls (f n), on top of what it was doing: n signals have come since the last
** call. When f returns, the program goes on. If f is #f, there are no more calls.
**
** Two control-C without any test between them end the program: it is stuck,
** perhaps in C.
*/
static struct event { word handler; int count; } events[2] = { { FALSE, 0 }, { FALSE, 0 } };

static void on_signal(int signal)
{
#ifdef REPLAY
    if (signal == SIGINT) { replay_signal(); return; }
#endif
    struct event *e = &events[signal == SIGPROF];
    if (__atomic_fetch_add(&e->count, 1, __ATOMIC_RELAXED) && signal == SIGINT) { remove_directories(); _exit(130); }
    for (int i = 0; i < __atomic_load_n(&processor_count, __ATOMIC_ACQUIRE); i++) interrupt(processors[i]);
}

SEGMENT(rt_on_signal)
{
    static int known;                                       /* are the handlers, to the collector? */
    if (!known) add_root(&events[0].handler), add_root(&events[1].handler), known = 1;
    int which = a1 == FIX(1), on = a2 != FALSE;
    struct event *e = &events[which];
    e->handler = a2;
    __atomic_store_n(&e->count, 0, __ATOMIC_RELAXED);
    struct sigaction action = { .sa_handler = on ? on_signal : which ? SIG_IGN : SIG_DFL, .sa_flags = SA_RESTART };
    sigaction(which ? SIGPROF : SIGINT, &action, NULL);
    if (which) setitimer(ITIMER_PROF, &(struct itimerval){ { 0, on * 1000 }, { 0, on * 1000 } }, NULL);
    RETURN(VOID);
}

#define THREAD_PENDING(t)  RECORD_REF(t, thread_pending)

int interruption_pending(struct processor *P)
{
    return P->thread != FALSE && IS_CLOSURE(__atomic_load_n(&THREAD_PENDING(P->thread), __ATOMIC_SEQ_CST));
}

#ifdef REPLAY
/* A control-C is served where replay.c says. */
void interrupt_later(int n) { events[0].count += n; }
int  interrupt_handled(void) { return events[0].handler != FALSE; }
#endif

int signals_pending(void)
{
    return __atomic_load_n(&events[0].count, __ATOMIC_RELAXED) || __atomic_load_n(&events[1].count, __ATOMIC_RELAXED);
}

/* Call the handlers, and what others have asked our thread to do. The stack must be complete: whatever is on top will be returned to. */
#define SERVE_SIGNALS()                                                                     \
    do {                                                                                    \
        if (vm.leaving) { vm.leaving |= MISSED; break; }                                    \
        if (UNLIKELY(vm.exhausted)) { vm.exhausted = 0; TRAP(FALSE, intern("memory", 6, &vm), FALSE, FALSE); } \
        for (struct event *e = events; e < events + 2; e++)                                 \
            if (UNLIKELY(__atomic_load_n(&e->count, __ATOMIC_RELAXED))) {                   \
                int n = __atomic_exchange_n(&e->count, 0, __ATOMIC_RELAXED);                \
                word handler = __atomic_load_n(&e->handler, __ATOMIC_RELAXED);              \
                if (!n || handler == FALSE) continue;   /* another processor was faster; or it came while rt_on_signal removed the handler */ \
                JUMP1(ENTRY_OF(handler, 1), handler, FIX(n));                                   \
            }                                                                               \
        if (vm.thread != FALSE && MAY_NOTICE() && UNLIKELY(IS_CLOSURE(THREAD_PENDING(vm.thread)))) { \
            word f = THREAD_PENDING(vm.thread);                                             \
            if (compare_and_swap((word *)&THREAD_PENDING(vm.thread), f, FALSE)) { JUMP0(ENTRY_OF(f, 0), f); } \
        }                                                                                   \
    } while (0)

/* The same for the ticker, which has found that our time is over. */
#define END_TURN()                                                                          \
    do {                                                                                    \
        if (__atomic_load_n(&vm.preempt, __ATOMIC_RELAXED) && vm.thread != FALSE && !vm.leaving && !CURRENT_LEVEL) { \
            __atomic_store_n(&vm.preempt, 0, __ATOMIC_RELAXED);                             \
            vm.interrupted = 1;                                                             \
            JUMP0(rt_yield, UNUSED);                                                        \
        }                                                                                   \
    } while (0)

/*
** A program that is recorded or replayed is only interrupted when it has no more
** fuel (replay.c); other tests that fail are about space, and may fail at other places
** the next time. A test that failed for lack of fuel only must not take a new region or collect: a run that is
** observed, and so has more events, has to put all objects at the same addresses. Only the test itself knows: it may have popped words
** that we get back, or not have looked at space at all.
*/
#ifdef REPLAY
# define TEST_FAILED(words)                                                                  \
    int fuel_ = vm.fuel >= 0, space_ = vm.enough
# define ENTER_RUNTIME(words, returning)                                                    \
    do {                                                                                    \
        if (fuel_) replay_observe(returning);                                               \
        if (fuel_ || !space_) enter_runtime(&vm, words);                                    \
    } while (0)
# define HANDLE_EVENT(returning)                                                            \
    do {                                                                                    \
        if (fuel_) RETURN(VOID);                                                            \
        SAVE_REGISTERS();                                                                   \
        int what = replay_event(returning);                                                 \
        if (what & REPLAY_STOP) {                                                           \
            word handler = replay_handler();                                                \
            JUMP1(ENTRY_OF(handler, 1), handler, FIX(0));                                       \
        }                                                                                   \
        if (what & REPLAY_SERVE) SERVE_SIGNALS();                                           \
        if (what & REPLAY_YIELD && vm.thread != FALSE && !vm.leaving && !CURRENT_LEVEL) JUMP0(rt_yield, UNUSED); \
        RETURN(VOID);                                                                       \
    } while (0)
#else
# define TEST_FAILED(words)                 ((void)0)
# define ENTER_RUNTIME(words, returning)    enter_runtime(&vm, words)
# define HANDLE_EVENT(returning)  ((void)0)
#endif

/*
** A segment whose space test failed comes here with its arguments still in the
** registers. We push them as a frame that starts the segment again, then let
** the runtime do its work: collect garbage, let another thread run... The
** segment address is a multiple of 16, hence a valid fixnum.
**
**     [CODE(rt_restart)] [segment] [n] [self or NOTHING] [argument 1] ... [argument n]
**
** What a jump has pushed for the segment (PUSH in vm.h) comes behind them, and so belongs to this frame.
*/
#define PUSH_RETRY_FRAME()                                                                  \
    size_t n = vm.retry_count & (WITH_SELF - 1), words = vm.retry_count >> 16;              \
    word arguments[REGISTER_ARGS] = { a1, a2, a3 };                                         \
    TEST_FAILED(words);                                                                     \
    FRAME(n + 3, rt_restart);                                                               \
    SAVED(1) = vm.retry_segment;                                                            \
    SAVED(2) = FIX(n);                                                                      \
    SAVED(3) = vm.retry_count & WITH_SELF ? self : NOTHING;                                 \
    for (size_t i = 0; i < n; i++)                                                          \
        SAVED(4 + i) = i < REGISTER_ARGS ? arguments[i] : vm.more[i - REGISTER_ARGS];       \
    SAVE_REGISTERS()

SEGMENT(rt_retry)
{
    PUSH_RETRY_FRAME();
    ENTER_RUNTIME(words, 0);
    LOAD_REGISTERS();
    HANDLE_EVENT(0);
    SERVE_SIGNALS();
    END_TURN();
    RETURN(VOID);
}

/* What a segment finds where its frame would be, or in its closure, until it asks whether it is resumed. It may load a word, a variable of a closure
** in the frame, or a double. So each word points to the beginning, and that looks like a flonum. */
word rt_no_frame[NO_FRAME + RESERVE] = { HEADER(KIND_FLONUM, 1), [1 ... NO_FRAME + RESERVE - 1] = TAG_PTR(rt_no_frame, TAG_OBJECT) };

/* Where to cut a stack that was left behind: a frame ends where the next return address is. */
static inline word *whole_frames(word *to, word *end)
{
    while (to < end && TAG_OF(*to) != TAG_CODE) to++;
    /* The last frame can lead on to another continuation. Take it along: if we led to it, a loop that
    ** captures its stack each time would make a chain. */
    if (to < end && *to == CODE(rt_underflow)) to = end;
    return to;
}

#if !defined(REPLAY) && !defined(EXPLORE)
/* The test was one of quiet code (vm.h), so it is space that was lacking. What else waits for the thread goes on waiting: the next
** test of other code finds `reserve` huge again. Only that there is no memory is said at once, as that is no matter of another thread. */
#define KEEP_WAITING()                                                                                                      \
    do {                                                                                                                    \
        if (UNLIKELY(vm.exhausted) && !vm.leaving) { vm.exhausted = 0; TRAP(FALSE, intern("memory", 6, &vm), FALSE, FALSE); } \
        look_again(&vm);                                                                                                    \
    } while (0)

/* A collection, or a new region, leaves the stack behind, and returning into it is a test like any other (rt_underflow): another thread
** could get in between quiet code and its caller. So we fetch back its frames now: those on top, up to this many words and what
** completes the last frame. A quiet recursion that is deeper is not covered. */
#define QUIET_WORDS  4096

static void fetch_stack(struct processor *P)
{
    size_t wanted = QUIET_WORDS;
    while (wanted && P->sp[0] == CODE(rt_underflow)) {
        word *sp = P->sp, k = SAVED(1), *image = STACK_IMAGE(k), *end = image + IMAGE_WORDS(k), *from = image + UNFIX(SAVED(2));
        word *to = (size_t)(end - from) > wanted ? from + wanted : end;
        to = whole_frames(to, end);
        size_t n = to - from;
        if ((size_t)(sp - P->hp) < n + RESERVE) return;
        if (to < end) SAVED(2) = FIX(to - image);                       /* the frame stays, for what is left */
        else sp += UNDERFLOW_WORDS;
        P->sp = memcpy(sp - n, from, n * sizeof(word));
        wanted -= n < wanted ? n : wanted;
    }
}

SEGMENT(rt_retry_quiet)
{
    PUSH_RETRY_FRAME();
    ENTER_RUNTIME(words, 0);
    fetch_stack(&vm);
    LOAD_REGISTERS();
    KEEP_WAITING();
    RETURN(VOID);
}

SEGMENT(rt_retry_return_quiet)
{
    size_t words = vm.retry_count >> 16;
    TEST_FAILED(words);
    FRAME(1, rt_return_again);
    SAVED(1) = a1;
    SAVE_REGISTERS();
    ENTER_RUNTIME(words, 1);
    fetch_stack(&vm);
    LOAD_REGISTERS();
    KEEP_WAITING();
    RETURN(VOID);
}
#endif

/* For a processor without a thread. */
SEGMENT(rt_serve_signals)
{
    SERVE_SIGNALS();
    RETURN(VOID);
}

SEGMENT(rt_restart)
{
    segment s = (segment)(uintptr_t)SAVED(1);
    size_t n = UNFIX(SAVED(2));
    word r[REGISTER_ARGS] = { 0 };
    self = SAVED(3);
    for (size_t i = 0; i < n; i++)
        *(i < REGISTER_ARGS ? &r[i] : &vm.more[i - REGISTER_ARGS]) = SAVED(4 + i);
    POP_FRAME(n + 3);
    JUMP3(s, self, r[0], r[1], r[2]);
}

/* The same for a segment that was being returned to: return again. */
SEGMENT(rt_return_again)
{
    a1 = SAVED(1);
    POP_FRAME(1);
    RETURN(a1);
}

SEGMENT(rt_retry_return)
{
    size_t words = vm.retry_count >> 16;
    TEST_FAILED(words);
    FRAME(1, rt_return_again);
    SAVED(1) = a1;
    SAVE_REGISTERS();
    ENTER_RUNTIME(words, 1);
    LOAD_REGISTERS();
    HANDLE_EVENT(1);
    SERVE_SIGNALS();
    END_TURN();
    RETURN(VOID);
}

/* ---- Direct functions -------------------------------------------------------------- */

/*
** What they do when they cannot go on (see vm.h). The one that stops leaves a frame
** like those of rt_retry, to start a segment again...
*/
static void check_stop(word *sp, word *hp) { CHECK_SPACE(); }           /* with CHECK_HEAP */

word rt_stop(word *sp, segment s, word self, int n, ...)
{
    va_list arguments;
    sp -= n + 4;
    sp[0] = CODE(rt_restart);
    SAVED(1) = (word)(uintptr_t)s;
    SAVED(2) = FIX(n);
    SAVED(3) = self;
    va_start(arguments, n);
    for (int i = 0; i < n; i++) SAVED(4 + i) = va_arg(arguments, word);
    va_end(arguments);
    check_stop(sp, vm.hp);
    vm.sp = sp;
    return STOPPED;
}

/* ... or the frame of the segment it is in, and another that returns `value` to it. Its callers
** then add theirs. */
word rt_stop_returning(word *sp, word value, segment back, int n, ...)
{
    va_list saved;
    sp -= n + 1;
    sp[0] = CODE(back);
    va_start(saved, n);
    for (int i = 1; i <= n; i++) SAVED(i) = va_arg(saved, word);
    va_end(saved);
    sp -= 2;
    sp[0] = CODE(rt_return_again);
    SAVED(1) = value;
    check_stop(sp, vm.hp);
    vm.sp = sp;
    return STOPPED;
}

/* Back in the segment that called the first of them. Did it stop for lack of space or because of
** an interrupt? Otherwise such calls may do so each time: do not try for a while. */
void rt_stopped(int *pause)
{
    int limit = __atomic_load_n(&vm.reserve, __ATOMIC_RELAXED) != RESERVE_BYTES
        || (char *)vm.sp - (char *)vm.floor < (sword)RESERVE_BYTES
        || (char *)vm.heap_end - (char *)vm.hp < (sword)RESERVE_BYTES;
    if (!limit) __atomic_store_n(pause, DIRECT_PAUSE, __ATOMIC_RELAXED);
}


/* ---- Rest parameters ------------------------------------------------------------------ */

/* Arguments of a procedure with a rest parameter. There is no test here: this
** fits in the reserve, and `s` begins with a test, which makes room for the
** next time. */
SEGMENT(rt_collect_rest)
{
    size_t n = vm.retry_count, argc = vm.argc;
    word r[REGISTER_ARGS] = { a1, a2, a3 }, rest = NIL;
    segment s = (segment)(uintptr_t)vm.retry_segment;
    if (UNLIKELY(argc > MAX_ARGS)) {
        if (n > MAX_ARGS) FORWARD(rt_wrong_arguments);
        argc = MAX_ARGS, rest = vm.more_list;
    }
    for (size_t i = argc; i > n; i--)                       /* at most 255 pairs */
        CONS(rest, i <= REGISTER_ARGS ? r[i - 1] : MORE(i), rest);
    *(n < REGISTER_ARGS ? &r[n] : &MORE(n + 1)) = rest;
    JUMP3(s, self, r[0], r[1], r[2]);
}


/* ---- Calls of unknown procedures ------------------------------------------------------ */

/* `self' is a procedure that does not say that it takes n arguments, or something else: see CALL_1 in vm.h. */
#define CALL_WITH(n)                                                        \
    if (UNLIKELY(!IS_CLOSURE(self))) TRAP(vm.blamed, intern("call", 4, &vm), self, FIX(n)); \
    JUMP3(ENTRY_OF(self, n), self, a1, a2, a3);
#define OTHER_CALL_CODE(n)                                                  \
    SEGMENT(rt_tail_call_##n) { CALL_WITH(n) }                              \
    SEGMENT(rt_call_##n) { vm.blamed = FALSE; CALL_WITH(n) }
OTHER_CALLS(OTHER_CALL_CODE)
SEGMENT(rt_tail_call_many) { CALL_WITH(vm.argc) }
SEGMENT(rt_call_many) { vm.blamed = FALSE; CALL_WITH(vm.argc) }


/* ---- Failures --------------------------------------------------------------------- */

DECLARE(rt_continue_otherwise);
#define OTHERWISE()                                                         \
    do {                                                                    \
        vm.retry_segment = (word)(uintptr_t)rt_continue_otherwise;          \
        vm.retry_count = 0;                                                 \
        FORWARD(rt_collect_rest);                                           \
    } while (0)

/* The procedure `self' does not take vm.argc arguments. A continuation may take no value or several: see rt_call_cc_or. */
SEGMENT(rt_wrong_arguments)
{
    if ((CLOSURE_CODE(self) == ENTRY(rt_continue) || CLOSURE_CODE(self) == ENTRY(rt_leave)) && CLOSURE_VAR(self, 2) != FALSE) OTHERWISE();
    TRAP(self, intern("arity", 5, &vm), self, FIX(vm.argc));
}

#ifdef CHECK_HEAP
_Noreturn void space_error(const char *segment)
{
    fprintf(stderr, "%s: takes more space than the last test allowed for\n", segment);
    abort();
}

_Noreturn void not_a_flonum(word w)
{
    fprintf(stderr, "the compiler took %#llx for a flonum\n", (unsigned long long)w);
    abort();
}
#endif

/* What TRAP jumps to: self is where we were, the arguments are those of %trap. */
SEGMENT(rt_trap)
{
    CHECK_SPACE();
    sp[0] = CODE(rt_after_trap);
    SAVED(1) = self;
    JUMP3(f__trap, FALSE, a1, a2, a3);
}

/* The library's %trap does not return. This frame is there for backtraces. */
SEGMENT(rt_after_trap)
{
    fatal("returned from %trap");
}


/* ---- Continuations ------------------------------------------------------------------- */

/*
** A continuation is an object holding a stack. To capture the stack, we make it
** one *where it is*: we write the two words that such an object starts with just
** below, and go on below that, with a stack that contains an underflow frame:
**
**     sp ->  [CODE(rt_underflow)] [continuation] [offset]
**     high   [header] [dynamic state] [stack word]...
**
** Returning into the underflow frame copies back the frames found at that offset
** in the continuation, a few at a time. So capturing costs next to nothing, and
** resuming does not depend on how deep the stack is.
*/
void push_underflow(struct processor *P, word continuation, size_t offset)
{
    word *sp = P->sp -= UNDERFLOW_WORDS;
    sp[0] = CODE(rt_underflow);
    SAVED(1) = continuation;
    SAVED(2) = FIX(offset);
}

SEGMENT(rt_underflow)
{
    word k = SAVED(1), *image = STACK_IMAGE(k), *end = image + IMAGE_WORDS(k), *from = image + UNFIX(SAVED(2)), *to = from + 1;
    /* Whole frames only: a frame ends where the next return address is. First a single one, as the stack
    ** may soon be captured again, or left; then as much as before, so that a deep stack takes few steps. */
    if (UNLIKELY(from != image)) {
        to = from + (from - image < 32 ? from - image : 32);
        if (to > end) to = end;
    }
    to = whole_frames(to, end);
    /* Those who are returned to next rely on this test: see UNTESTED_RETURN. */
    POLL_RETURN(to - from);
    if (to < end) SAVED(2) = FIX(to - image);               /* our frame stays, for what is left */
    else POP_FRAME(2);
    /* Two words at a time, from the end. If their number is odd, one more goes below the stack, where nothing is:
    ** it is the one before `from`, a word of the image or of the header. */
    do {
        to -= 2, sp -= 2;
        memcpy(sp, to, 2 * sizeof(word));
    } while (to > from);
    sp += from - to;
    RETURN(a1);
}

/* What NOTE_CALLER leaves. */
SEGMENT(rt_note)
{
    POP_FRAME(1);
    RETURN(a1);
}

/* On top of the stack is an underflow frame. If it leads to a note, skip that; if it
** leads to another underflow frame, which is so when a note was skipped before,
** take its place. So a loop that captures its stack each time does not make a chain. */
word *rt_drop_note(word *sp)
{
    for (;;) {
        word *there = STACK_IMAGE(SAVED(1)) + UNFIX(SAVED(2));
        if (there[0] == CODE(rt_note)) SAVED(2) += FIX(2);
        else if (there[0] == CODE(rt_underflow)) SAVED(1) = there[1], SAVED(2) = there[2];
        else return sp;
    }
}

/* Turn the stack into a continuation. This takes five words: any space test
** done since the last allocation was enough. */
word capture(struct processor *P)
{
    word *sp = P->sp;
    /* Nothing but an underflow frame, at its start? Then this has been done before. */
    if (sp == P->high - UNDERFLOW_WORDS && sp[0] == CODE(rt_underflow) && sp[2] == FIX(0)
        && OBJECT_FIELD(sp[1], 1) == P->dynamic) return sp[1];
    size_t n = P->high - sp;
    word k = TAG_PTR(sp - 2, TAG_OBJECT);
    HEADER_OF(k) = HEADER(KIND_CONTINUATION, n + 1);
    OBJECT_FIELD(k, 1) = P->dynamic;
    P->sp = P->high = sp - 2;
    push_underflow(P, k, 0);
    return k;
}

/* The procedure that stands for the continuation k: k, the level, and see rt_call_cc_or. */
#define CONTINUATION(procedure, k, otherwise)                               \
    do {                                                                    \
        OBJECT(procedure, CLOSURE_TAKING(1), 4);                               \
        INIT(procedure, 0, ENTRY(rt_continue));                             \
        INIT(procedure, 1, k);                                              \
        INIT(procedure, 2, CURRENT_LEVEL);                                  \
        INIT(procedure, 3, otherwise);                                      \
    } while (0)

#define CALL_CC(otherwise)                                                  \
    do {                                                                    \
        vm.sp = sp;                                                         \
        word k_ = capture(&vm), procedure_;                                 \
        NEXT_OPEN_END();                                                    \
        sp = vm.sp;                                                         \
        CONTINUATION(procedure_, k_, otherwise);                            \
        if (UNLIKELY(!IS_CLOSURE(a1))) TRAP(FALSE, intern("call", 4, &vm), a1, FIX(1)); \
        JUMP1(ENTRY_OF(a1, 1), a1, procedure_);                                 \
    } while (0)

/* (call/cc f) */
SEGMENT(rt_call_cc)
{
    POLL(rt_call_cc, 1);
    CALL_CC(FALSE);
}

/* (%call/cc-or f otherwise): the same, but if the continuation gets not just one value, or is called in another
** dynamic state than that of the capture, it calls (otherwise k values state) instead, with its own state. R7RS
** needs this for dynamic-wind and multiple values: see lib/r7rs/control.scm. */
SEGMENT(rt_call_cc_or)
{
    POLL(rt_call_cc_or, 2);
    CALL_CC(a2);
}

word rt_dynamic_binding(word key)
{
    __typeof__(FOUND_AT(key)) found = FOUND_AT(key);
    word binding = FALSE;
    for (word l = vm.dynamic; IS_PAIR(l); l = CDR(l)) {
        if (l == found->state && key == found->key) { binding = found->binding; break; }    /* only a few bindings more than last time */
        if (CAR(CAR(l)) == key) { binding = CAR(l); break; }
    }
    found->state = vm.dynamic, found->key = key, found->binding = binding;
    return binding;
}

/* Is there no dynamic-wind between these dynamic states? Its binding has the key #t: see lib/r7rs/control.scm. We only look at
** the usual case, a few handlers and parameters bound since; if it is another, that library finds out. */
static int only_bindings(word from, word to)
{
    for (int i = 0; i < 16 && IS_PAIR(from); i++) {
        if (IS_PAIR(CAR(from)) && CAR(CAR(from)) == TRUE) return 0;
        from = CDR(from);
        if (from == to) return 1;
    }
    return 0;
}

/* The dynamic state of a continuation or an exit (below), as the program has it. */
#define STATE_OF(f)  (CLOSURE_CODE(f) == ENTRY(rt_continue) ? OBJECT_FIELD(CLOSURE_VAR(f, 0), 1) : CLOSURE_VAR(f, 0))

SEGMENT(rt_continue_otherwise)                              /* a1: the list of the values */
{
    POLL(rt_continue_otherwise, 1 | WITH_SELF);
    word otherwise = CLOSURE_VAR(self, 2);
    JUMP3(ENTRY_OF(otherwise, 3), otherwise, self, a1, STATE_OF(self));
}

/* To call `procedure` with `value` at an outer level of callbacks from C, we first leave the C functions in between: this
** returns to the last one, which returns UNBOUND to its caller, and so on. In the end rt_host_failed calls it. */
#define LEAVE_C(level, procedure, value)                                    \
    do {                                                                    \
        struct host_call *h_ = vm.host;                                     \
        if (level != 0) {                                   /* is that callback still in progress? */ \
            while (h_ && h_->level != level) h_ = h_->previous;             \
            if (!h_) TRAP(FALSE, intern("callback-over", 13, &vm), self, FALSE); \
        }                                                                   \
        vm.host->escape = procedure;                                        \
        vm.host->escape_value = value;                                      \
        vm.sp = sp;                                         /* an exit has its mark there */ \
        vm.hp = hp;                                                         \
        return 0;                                                           \
    } while (0)

/*
** An exit is a continuation that is only called while its call has not returned: that of `guard' and `try'
** (lib/errors.scm). It needs no capture. (%exit-to f otherwise) calls (f k), and before that pushes a frame that marks the place:
**
**     [CODE(rt_mark)] [k]
**
** To call k is to cut the stack there. k knows how far from the top the mark was; that is right for as long as the stack has not been captured
** in between. If the mark is not there, it is in one of the continuations that the stack leads to, and we search for
** it, frame by frame: this takes no longer than it took to push them. If it is nowhere, k has been called too late. No
** program can do that, as k is known only to handlers, which are in a dynamic state that is only in force on a stack with the mark. But
** should we be wrong in this, or a debugger call it, that is an error like others and not a jump to somewhere.
**
** The fields of k: the dynamic state, the level, what to call if a dynamic-wind may be in between, the distance of the mark, and
** who made it (EXIT_PLACE). The level is where the procedure of a continuation has it, too.
*/
SEGMENT(rt_mark)
{
    POP_FRAME(1);
    RETURN(a1);
}

#define EXIT_DISTANCE(k)  CLOSURE_VAR(k, 3)
#define SAME_EXIT(frame, otherwise)  /* would another mark mean the same? Then a loop needs only one */ \
    ((frame)[0] == CODE(rt_mark) && CLOSURE_VAR((frame)[1], 0) == vm.dynamic                 \
     && CLOSURE_VAR((frame)[1], 1) == CURRENT_LEVEL && CLOSURE_VAR((frame)[1], 2) == (otherwise))

SEGMENT(rt_exit_to)
{
    POLL(rt_exit_to, 2 | WITH_SELF);                        /* self: who calls, for debuggers; or #f, or this procedure */
    if (UNLIKELY(!IS_CLOSURE(a1))) TRAP(FALSE, intern("call", 4, &vm), a1, FIX(1));
    word k, *below = sp;
    for (;;) {                                              /* notes do nothing: the evaluator leaves one at each tail call */
        if (below[0] == CODE(rt_underflow)) below = STACK_IMAGE(below[1]) + UNFIX(below[2]);
        else if (below[0] == CODE(rt_note)) below += 2;
        else break;
    }
    if (SAME_EXIT(below, a2)) k = below[1];
    else {
        OBJECT(k, CLOSURE_TAKING(1), 6);
        INIT(k, 0, ENTRY(rt_leave));
        INIT(k, 1, vm.dynamic);
        INIT(k, 2, CURRENT_LEVEL);
        INIT(k, 3, a2);
        INIT(k, 5, IS_CLOSURE(self) ? FALSE : self);
        FRAME(1, rt_mark);
        SAVED(1) = k;
        INIT(k, 4, FIX(vm.high - sp));
    }
    JUMP1(ENTRY_OF(a1, 1), a1, k);
}

/* Cut the stack above the mark of k, which stays: then what %call-at calls can still use k, or an exit that shares the mark, and a loop
** through a handler finds it again. The new sp, or NULL if there is no mark. */
static word *cut(struct processor *P, word *sp, word k)
{
    word *place = P->high - UNFIX(EXIT_DISTANCE(k));
    if (LIKELY(place >= sp && place[0] == CODE(rt_mark) && place[1] == k)) return place;
    word *from = sp, *end = P->high, object = FALSE;
    for (;;) {
        for (word *p = from; p + 1 < end; p++)              /* only the first word of a frame has the tag of code */
            if (p[0] == CODE(rt_mark) && p[1] == k) {
                if (object == FALSE) return p;
                P->sp = P->high;
                push_underflow(P, object, p - STACK_IMAGE(object));
                return P->sp;
            }
        word *last = end - UNDERFLOW_WORDS;
        if (last < from || last[0] != CODE(rt_underflow)) return NULL;
        object = last[1];
        from = STACK_IMAGE(object) + UNFIX(last[2]), end = STACK_IMAGE(object) + IMAGE_WORDS(object);
    }
}
#define CUT(k)                                                              \
    do {                                                                    \
        word *to_ = cut(&vm, sp, k);                                        \
        if (UNLIKELY(!to_)) TRAP(FALSE, intern("exit-over", 9, &vm), k, FALSE); \
        sp = to_;                                                           \
        vm.dynamic = CLOSURE_VAR(k, 0);                                     \
        vm.leaving = 0;                                                     \
    } while (0)

SEGMENT(rt_leave)                                            /* (k value) */
{
    word state = CLOSURE_VAR(self, 0), level = CLOSURE_VAR(self, 1), otherwise = CLOSURE_VAR(self, 2);
    if (UNLIKELY(vm.dynamic != state) && otherwise != FALSE && !only_bindings(vm.dynamic, state)) { vm.argc = 1; OTHERWISE(); }
    if (UNLIKELY(level != CURRENT_LEVEL)) LEAVE_C(level, self, a1);
    CUT(self);
    if (LIKELY(sp[0] == CODE(rt_mark))) POP_FRAME(1);       /* not needed, but quicker */
    RETURN(a1);
}

/*
** Calling a continuation: drop the stack, return into the captured one.
**
** If it was captured outside of the callback we are in, the host functions below
** us on the C stack must go first. So we return to C, with a note for the
** callback, which will end the host call; then its segment comes back here
** (rt_host_failed). This repeats until we are at the right level.
*/
#define INSTALL(k)                                                          \
    do {                                                                    \
        vm.sp = vm.high;                                                    \
        push_underflow(&vm, k, 0);                                          \
        sp = vm.sp;                                                         \
        vm.dynamic = OBJECT_FIELD(k, 1);                                    \
        vm.leaving = 0;                                                     \
    } while (0)
DECLARE(rt_call_there);

SEGMENT(rt_continue)
{
    word k = CLOSURE_VAR(self, 0), level = CLOSURE_VAR(self, 1), otherwise = CLOSURE_VAR(self, 2);
    if (otherwise != FALSE && vm.dynamic != OBJECT_FIELD(k, 1) && !only_bindings(vm.dynamic, OBJECT_FIELD(k, 1))) {
        vm.argc = 1;
        OTHERWISE();
    }
    if (UNLIKELY(level != CURRENT_LEVEL)) LEAVE_C(level, self, a1);
    INSTALL(k);
    RETURN(a1);
}

/* (%call-at k f): go to k, a continuation or an exit, and call (f) there. The caller has dealt with dynamic-wind. */
SEGMENT(rt_call_at)
{
    POLL(rt_call_at, 2);
    word level = CLOSURE_VAR(a1, 1);
    if (UNLIKELY(level != CURRENT_LEVEL)) {
        word there;
        OBJECT(there, KIND_CLOSURE, 2);
        INIT(there, 0, ENTRY(rt_call_there));
        INIT(there, 1, a1);
        LEAVE_C(level, there, a2);
    }
    if (CLOSURE_CODE(a1) == ENTRY(rt_continue)) INSTALL(CLOSURE_VAR(a1, 0));
    else CUT(a1);
    JUMP0(ENTRY_OF(a2, 0), a2);
}
SEGMENT(rt_call_there) { JUMP2(rt_call_at, UNUSED, CLOSURE_VAR(self, 0), a1); }


/* ---- Apply ---------------------------------------------------------------------------- */

#define ARGUMENT(r, i)   (*((i) < REGISTER_ARGS ? &(r)[i] : &vm.more[(i) - REGISTER_ARGS]))    /* i from 0 */

/*
** More arguments than we can pass. Only a rest parameter can receive them, as a
** list, so we copy the list, and pass the first MAX_ARGS elements as usual and
** the pairs after them in vm.more_list. The callee compares vm.argc, the true
** number, as always; so calls with fewer arguments do not pay for this.
**
** a1 is the procedure, a2 the list, copied up to and including the pair a3.
** MORE(4) is the number of pairs copied. MORE(5) is a pair we have met, or #f:
** meeting it again means that the list is circular.
*/
#define APPLY_CHUNK  256                                    /* pairs to copy after each test for space */

SEGMENT(rt_apply_long)
{
    POLL_MORE(rt_apply_long, 5, 2 * APPLY_CHUNK);
    word l = CDR(a3), r[REGISTER_ARGS] = { 0 };
    size_t n = UNFIX(MORE(4));
    for (int i = 0; i < APPLY_CHUNK && IS_PAIR(l); i++) {
        if (l == MORE(5)) TRAP(FALSE, intern("apply", 5, &vm), a1, l);
        if ((n & (n - 1)) == 0) MORE(5) = l;                /* now and then, twice as late each time */
        word copy;
        CONS(copy, CAR(l), CDR(l));
        STORE(CDR(a3), copy);
        a3 = copy, l = CDR(copy), n++;
    }
    MORE(4) = FIX(n);
    if (IS_PAIR(l)) FORWARD(rt_apply_long);
    if (l != NIL) TRAP(FALSE, intern("apply", 5, &vm), a1, a2);
    for (int i = 0; i < MAX_ARGS; i++, a2 = CDR(a2)) ARGUMENT(r, i) = CAR(a2);
    vm.more_list = a2;
    JUMP3(ENTRY_OF(a1, n), a1, r[0], r[1], r[2]);
}

/* (apply f x ... list), called as a value: the number of arguments is in vm.argc. */
SEGMENT(rt_apply_checked)
{
    if (vm.argc < 2 || vm.argc > MAX_ARGS) FORWARD(rt_wrong_arguments);
    word f = a1, r[REGISTER_ARGS] = { a1, a2, a3 };
    size_t n = vm.argc - 2;
    word list = ARGUMENT(r, n + 1), l = list;
    if (UNLIKELY(!IS_CLOSURE(f))) TRAP(FALSE, intern("call", 4, &vm), f, FALSE);
    for (size_t i = 0; i < n; i++) ARGUMENT(r, i) = ARGUMENT(r, i + 1);
    for (; IS_PAIR(l); l = CDR(l)) {
        if (UNLIKELY(n == MAX_ARGS)) {                      /* put them back, on a list of our own */
            word last = FALSE;
            while (n--) {
                CONS(l, ARGUMENT(r, n), l);
                if (last == FALSE) last = l;
            }
            MORE(4) = FIX(MAX_ARGS), MORE(5) = FALSE;
            JUMP3(rt_apply_long, FALSE, f, l, last);
        }
        ARGUMENT(r, n) = CAR(l);
        n++;
    }
    if (l != NIL) TRAP(FALSE, intern("apply", 5, &vm), f, list);
    JUMP3(ENTRY_OF(f, n), f, r[0], r[1], r[2]);
}

/* (apply f list), which is what the compiler makes of the other forms. */
SEGMENT(rt_apply)
{
    vm.argc = 2;
    FORWARD(rt_apply_checked);
}

