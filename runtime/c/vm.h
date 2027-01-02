/*
** vm.h - the instructions the C back end emits
** ============================================
**
** Generated code is a set of *segments*: C functions that never return to
** their caller, but jump to the next segment with a guaranteed tail call. A
** procedure is one segment, plus one for each place a call returns to. The C
** stack stays empty; our own stack is at `sp`. (Some procedures have another
** version that does use the C stack: see "Direct functions".)
**
** The virtual machine's registers are the parameters of every segment, which
** GCC keeps in machine registers throughout:
**
**     sp       top of the stack, which grows down
**     hp       next free word of the heap, which grows up
**     self     the closure being called
**     a1 a2 a3 arguments; a1 is also the value being returned
**
** The rest of the state is in `vm`, a variable of each OS thread: a program
** using several cores has as many virtual machines, which share their heap.
*/
#ifndef VM_H
#define VM_H

/* What both branches of a test compute, GCC would compute before it; if that is an addition with a
** test for overflow, its flag has to be saved, and the sum kept in a register meanwhile. */
#if defined(__GNUC__) && !defined(__clang__)
# pragma GCC optimize("no-code-hoisting")
/* Nor may GCC load two words at once that lie side by side, as two arguments in vm.more or two saved variables. They have
** just been stored one by one, and the processor cannot pass two stores on to one load: that waits until both are in the
** cache. (Counted loops are vectorized all the same: that is another pass.) */
# pragma GCC optimize("no-tree-slp-vectorize")
#endif

#include "word.h"
/* As the probe of the Makefile and bin/tower, for whoever compiles without them: GCC before 15 has no musttail, and clang
** does not take it between functions with different parameters. See below, TOWER_TRAMPOLINE. */
#ifndef TOWER_TRAMPOLINE
# if defined(__clang__) || !defined(__has_attribute)
#  define TOWER_TRAMPOLINE 1
# elif !__has_attribute(musttail)
#  define TOWER_TRAMPOLINE 1
# endif
#endif
#include <stdarg.h>

/* For each function gcc writes a table that tells how to find its caller. We need none, but gdb does. This tells the
** assembler to put them into .debug_frame, for gdb only, which is not loaded and which `strip` removes, and not into .eh_frame,
** for C++ exceptions and the reports of sanitizers, too. See "What gets into an executable" in docs/RUNTIME.md. */
#if defined(FRAMES_FOR_GDB) && defined(__ELF__)
asm(".cfi_sections .debug_frame");
#endif

/* Is part n of the generated file to be compiled? See `part-size` in backend-c.scm. */
#ifdef PART
# define IN_PART(n)  (PART == (n))
#else
# define IN_PART(n)  1
#endif

#define LIKELY(c)    __builtin_expect(!!(c), 1)
#define UNLIKELY(c)  __builtin_expect(!!(c), 0)


/* ---- Processors --------------------------------------------------------- */

#define REGISTER_ARGS  3
#define MAX_ARGS       255      /* in calls through a closure; `apply` keeps the others in a list */
#define MAX_PASSED     4000     /* to known segments: arguments and live variables. See backend-c.scm */

enum { BINDINGS_KEPT = 64 };
struct processor {
    word reserve;               /* see SPACE_FOR */
#ifdef REPLAY
    long fuel;                  /* tests to pass before the next event: see replay.c */
    int  enough;                /* what the last test found about space, whatever it found about fuel */
#endif
    word *floor, *heap_end;     /* see TRY_DIRECT */
    word direct_bytes;          /* the same */
    word stopped;               /* see STOPPED_DOUBLE */
    word argc;                  /* arguments passed to a procedure called through its closure */
    word blamed;                /* who makes a tail call: see TAIL_CALL_1 */
    word dynamic;               /* dynamic state of the current thread */
    word open_end;              /* see OPEN_END */
    word more[MAX_PASSED];      /* arguments 4, 5... */
    /* What to retry, for the runtime: see POLL */
    word retry_segment, retry_count;
    word more_list;             /* the arguments after the first MAX_ARGS: see rt_apply_long */
    /* The rest belongs to the runtime (runtime.c). */
    word *low, *high;           /* the region: heap and stack */
    word *sp, *hp;              /* saved while in the runtime */
    size_t allocated;           /* words, in regions before this one, and large objects */
    word thread;                /* the running green thread */
    int  id;
    int  preempt;               /* set by the ticker: let another thread run */
    int  exhausted;             /* a collection has found that the program needs too much memory: see heap.c */
    int  denied;                /* there was no room for a large object, so we collect: see ALLOCATE */
    int  leaving;               /* if not 0, the thread is not interrupted: see HOLD */
    struct host_call *host;     /* the last host call in progress, see hostcall.h */
    const char *calling;        /* the last host function called: see HOST_CALLING */
    word levels;                /* number of callbacks so far */
    struct host_call *parked;   /* those whose callback waits, each on a C stack of its own */
    struct host_call *ready;    /* among them, those that can go on; others add to this list */
    struct host_call *ready_first;      /* the same, oldest first; our own */
    word random;                /* see rt_any_of */
    int  wakes;                 /* how often it may still wake another one for its threads: see wake_for_ours */
    struct processor *helped;   /* whose threads it has taken, and when; or NULL */
    word helping_since;
    int  interrupted;           /* the last thread did not stop by itself: its time was over */
    unsigned turn;              /* counts threads run. For what follows see own_thread in scheduler.c */
    int  class;                 /* of the thread that runs */
    unsigned since, now;        /* when its turn began; the last tick we have seen: these times are numbers of ticks */
    int  debt, shared_debt, owes, owes_shared;
    word chosen;                /* with priorities: the thread that runs, or 0; */
    double rank, boosted;       /* its rank, and the same with its boost; its time slice, in ticks */
    int  slice;
    struct c_stack *idle_stacks;
    struct { word state, key, binding; } found[BINDINGS_KEPT];     /* see DYNAMIC_BINDING; empty after each collection, as objects have moved */
#ifdef CHECK_HEAP
    word untouched;             /* see CHECK_SPACE */
    const char *must_test;      /* see RARE_FRAME */
#endif
    word urgent;                /* as `reserve`, but only for what cannot wait: see QUIET_SPACE_FOR */
#ifdef TOWER_TRAMPOLINE
    /* A jump: the next segment or direct function and the words it gets, for tower_run and tower_direct_... See GOTO below. */
    void *jump_f; word *jump_sp; word jump_a[9]; int jumped;
#endif
};


/*
** What a thread does to the state of others happens whole: from before it takes one of
** them out of a queue until it has made it ready, it is not interrupted, and its
** time slice does not end. It must not wait or fail there. Such sections can be inside of
** each other, so `leaving` counts them. In its lowest bit we write down that a space
** test has failed in vain; then we make another one fail at the end.
**
** The time in which others may already run our thread is such a section too: see rt_suspend.
*/
enum { MISSED = 1, HELD = 2, ON_THE_WAY = 256 };
#define HOLD()     (vm.leaving += HELD)
#define LET_GO(n)  do { if (UNLIKELY((vm.leaving -= (n)) == MISSED)) let_in(); } while (0)
void let_in(void);

/* (%dynamic-binding key): the innermost pair (key . value) in the dynamic state, or FALSE. The state is a list, and programs that nest `parameterize'
** make it long: Gerbil's compiler has 65 bindings in the mean, and asks 180 million times, mostly in the same state as before. So each processor
** remembers what it has found. States are never changed, only replaced, so what is remembered is right until objects move. */
#define FOUND_AT(key)  (&vm.found[((key) >> 4 ^ (key) >> 10) % BINDINGS_KEPT])
word rt_dynamic_binding(word key);
#define DYNAMIC_BINDING(k)                                                              \
    ({ word key_ = (k); __typeof__(FOUND_AT(key_)) f_ = FOUND_AT(key_);                 \
       LIKELY(f_->state == vm.dynamic && f_->key == key_) ? f_->binding : rt_dynamic_binding(key_); })


/* ---- Segments ------------------------------------------------------------ */

/* The processor we run on. An OS thread is a processor, so this is a variable
** of the thread: on x86-64, reached through %fs in a single instruction. */
#if defined(FOR_MODULE) && !defined(FOR_EXECUTABLE)
extern _Thread_local struct processor vm __attribute__((tls_model("initial-exec")));    /* the program's own thread variable, known when a module is loaded */
#else                           /* in the same executable: its offset is a constant, and no register is needed for it */
extern _Thread_local struct processor vm __attribute__((tls_model("local-exec")));
#endif

#define REGISTERS   word *sp, word *hp, word self, word a1, word a2, word a3

/* With preserve_none, GCC passes 6 arguments in registers, none of which has
** to be saved by anybody. */
#if defined(__has_attribute)
# if __has_attribute(preserve_none)
#  define CONVENTION  __attribute__((preserve_none, aligned(16)))
# endif
#endif
#ifndef CONVENTION
# define CONVENTION   __attribute__((aligned(16)))
#endif

typedef CONVENTION word (*segment)(REGISTERS);
/* By a type, so that GCC need not make the parameters of each: a large program declares 90,000, in its part with the data 0.4 GB. */
typedef CONVENTION word segment_type(REGISTERS);
#define DECLARE(name)   extern segment_type name
#define SEGMENT(name)   PIECE_CODE CONVENTION word name(REGISTERS)

/* The library is divided into pieces: below. Its C defines DIVIDED, and PIECE to be the number of the present one. */
#ifdef DIVIDED
# define PIECE_CODE         __attribute__((section(PIECE_SECTION(PIECE))))
# define PIECE_SECTION(n)   PIECE_SECTION_(n)
# define PIECE_SECTION_(n)  ".text.piece_" #n
#else
# define PIECE_CODE
#endif

/*
** Code addresses are multiples of 16, so there is room for the tag 100. As
** return addresses are the only words with this tag on the stack, the runtime
** can find the frames by looking at tags.
*/
#define CODE(name)      ((word)(uintptr_t)(name) + TAG_CODE)
#define SEGMENT_OF(c)   ((segment)(uintptr_t)((c) - TAG_CODE))

/* A value where there is none, but something may be stored: the collector will look at it. */
#define NOTHING  FIX(0)

/*
** For a register that nobody will read: it keeps what it holds, which saves clearing it. This tells GCC that some
** instruction, which is empty, has put a word there, and GCC chooses the register. (The number makes it another
** instruction each time. Of two that are the same, GCC would do one, and copy its result.) What is there need not be a
** value, and must never get into memory: `self` is saved by a space test that fails only if the test says so, WITH_SELF below.
** With -DCHECK_HEAP it is always the same pointer to nothing, and check_word in heap.c stops when it finds that somewhere:
** what the registers really hold is so often harmless that mistakes would not show.
*/
#ifdef CHECK_HEAP
# define UNUSED  ((word)0xBAD0BAD8 + TAG_OBJECT)
#else
# define UNUSED  __extension__({ word w_; __asm__("" : "=r"(w_) : "i"(__COUNTER__)); w_; })
#endif

/*
** With musttail (GCC 15, clang 18), a jump passes to the next segment by a tail call: GOTO. A compiler without one
** (TOWER_TRAMPOLINE, set by the Makefile) returns instead: the segment puts the next one and its registers in
** vm.jump and returns JUMPED, and the loop of tower_run calls it. The C stack is never deeper than one call, and it
** is slower: what it is for is building with older compilers.
*/
#ifdef TOWER_TRAMPOLINE
# define JUMPED  ((word)TAG_PAIR)                       /* not a value: as STOPPED is none */
# define GOTO    return                                 /* plain tail calls left to C; the macros below jump through a loop */
/* A jump to a segment: hp, self and the three arguments. */
static inline word tower_jump(void *f, word *sp, word *hp, word self, word a1, word a2, word a3)
{
    vm.jump_f = f; vm.jump_sp = sp;
    vm.jump_a[0] = (word)(uintptr_t)hp; vm.jump_a[1] = self; vm.jump_a[2] = a1; vm.jump_a[3] = a2; vm.jump_a[4] = a3;
    return JUMPED;
}
/* A jump to a direct function: nine words, those of its parameters (room, hp, self, arguments), padded with zeros. */
#if defined(__has_attribute) && __has_attribute(preserve_none)
# define TOWER_DIRECT_CALLEE __attribute__((preserve_none))
#else
# define TOWER_DIRECT_CALLEE
#endif
typedef word TOWER_DIRECT_CALLEE (*tower_direct_word_type)(word, word, word, word, word, word, word, word, word);
typedef unsigned __int128 TOWER_DIRECT_CALLEE (*tower_direct_hp_type)(word, word, word, word, word, word, word, word, word);
static inline word tower_direct_jump(void *f, word a0, word a1, word a2, word a3, word a4, word a5, word a6, word a7, word a8)
{
    vm.jump_f = f; vm.jumped = 1;
    vm.jump_a[0] = a0; vm.jump_a[1] = a1; vm.jump_a[2] = a2; vm.jump_a[3] = a3; vm.jump_a[4] = a4;
    vm.jump_a[5] = a5; vm.jump_a[6] = a6; vm.jump_a[7] = a7; vm.jump_a[8] = a8;
    return 0;
}
static inline word tower_direct_word(void *f, word a0, word a1, word a2, word a3, word a4, word a5, word a6, word a7, word a8)
{
    for (;;) {
        word r = ((tower_direct_word_type)f)(a0, a1, a2, a3, a4, a5, a6, a7, a8);
        if (LIKELY(!vm.jumped)) return r;
        vm.jumped = 0; f = vm.jump_f;
        a0 = vm.jump_a[0]; a1 = vm.jump_a[1]; a2 = vm.jump_a[2]; a3 = vm.jump_a[3]; a4 = vm.jump_a[4];
        a5 = vm.jump_a[5]; a6 = vm.jump_a[6]; a7 = vm.jump_a[7]; a8 = vm.jump_a[8];
    }
}
static inline unsigned __int128 tower_direct_hp(void *f, word a0, word a1, word a2, word a3, word a4, word a5, word a6, word a7, word a8)
{
    for (;;) {
        unsigned __int128 r = ((tower_direct_hp_type)f)(a0, a1, a2, a3, a4, a5, a6, a7, a8);
        if (LIKELY(!vm.jumped)) return r;
        vm.jumped = 0; f = vm.jump_f;
        a0 = vm.jump_a[0]; a1 = vm.jump_a[1]; a2 = vm.jump_a[2]; a3 = vm.jump_a[3]; a4 = vm.jump_a[4];
        a5 = vm.jump_a[5]; a6 = vm.jump_a[6]; a7 = vm.jump_a[7]; a8 = vm.jump_a[8];
    }
}
# define TOWER_CAST_WORD(x)  ((word)(uintptr_t)(x))
# define DIRECT_CALL_1(f, a1) tower_direct_word((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_CALL_2(f, a1, a2) tower_direct_word((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_CALL_3(f, a1, a2, a3) tower_direct_word((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_CALL_4(f, a1, a2, a3, a4) tower_direct_word((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(a4), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_CALL_5(f, a1, a2, a3, a4, a5) tower_direct_word((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(a4), TOWER_CAST_WORD(a5), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_CALL_6(f, a1, a2, a3, a4, a5, a6) tower_direct_word((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(a4), TOWER_CAST_WORD(a5), TOWER_CAST_WORD(a6), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_CALL_7(f, a1, a2, a3, a4, a5, a6, a7) tower_direct_word((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(a4), TOWER_CAST_WORD(a5), TOWER_CAST_WORD(a6), TOWER_CAST_WORD(a7), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_CALL_8(f, a1, a2, a3, a4, a5, a6, a7, a8) tower_direct_word((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(a4), TOWER_CAST_WORD(a5), TOWER_CAST_WORD(a6), TOWER_CAST_WORD(a7), TOWER_CAST_WORD(a8), TOWER_CAST_WORD(0))
# define DIRECT_CALL_9(f, a1, a2, a3, a4, a5, a6, a7, a8, a9) tower_direct_word((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(a4), TOWER_CAST_WORD(a5), TOWER_CAST_WORD(a6), TOWER_CAST_WORD(a7), TOWER_CAST_WORD(a8), TOWER_CAST_WORD(a9))
# define DIRECT_CALL_HP_1(f, a1) tower_direct_hp((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_CALL_HP_2(f, a1, a2) tower_direct_hp((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_CALL_HP_3(f, a1, a2, a3) tower_direct_hp((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_CALL_HP_4(f, a1, a2, a3, a4) tower_direct_hp((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(a4), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_CALL_HP_5(f, a1, a2, a3, a4, a5) tower_direct_hp((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(a4), TOWER_CAST_WORD(a5), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_CALL_HP_6(f, a1, a2, a3, a4, a5, a6) tower_direct_hp((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(a4), TOWER_CAST_WORD(a5), TOWER_CAST_WORD(a6), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_CALL_HP_7(f, a1, a2, a3, a4, a5, a6, a7) tower_direct_hp((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(a4), TOWER_CAST_WORD(a5), TOWER_CAST_WORD(a6), TOWER_CAST_WORD(a7), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_CALL_HP_8(f, a1, a2, a3, a4, a5, a6, a7, a8) tower_direct_hp((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(a4), TOWER_CAST_WORD(a5), TOWER_CAST_WORD(a6), TOWER_CAST_WORD(a7), TOWER_CAST_WORD(a8), TOWER_CAST_WORD(0))
# define DIRECT_CALL_HP_9(f, a1, a2, a3, a4, a5, a6, a7, a8, a9) tower_direct_hp((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(a4), TOWER_CAST_WORD(a5), TOWER_CAST_WORD(a6), TOWER_CAST_WORD(a7), TOWER_CAST_WORD(a8), TOWER_CAST_WORD(a9))
# define DIRECT_TAIL_1(f, a1) return tower_direct_jump((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_TAIL_2(f, a1, a2) return tower_direct_jump((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_TAIL_3(f, a1, a2, a3) return tower_direct_jump((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_TAIL_4(f, a1, a2, a3, a4) return tower_direct_jump((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(a4), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_TAIL_5(f, a1, a2, a3, a4, a5) return tower_direct_jump((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(a4), TOWER_CAST_WORD(a5), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_TAIL_6(f, a1, a2, a3, a4, a5, a6) return tower_direct_jump((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(a4), TOWER_CAST_WORD(a5), TOWER_CAST_WORD(a6), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_TAIL_7(f, a1, a2, a3, a4, a5, a6, a7) return tower_direct_jump((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(a4), TOWER_CAST_WORD(a5), TOWER_CAST_WORD(a6), TOWER_CAST_WORD(a7), TOWER_CAST_WORD(0), TOWER_CAST_WORD(0))
# define DIRECT_TAIL_8(f, a1, a2, a3, a4, a5, a6, a7, a8) return tower_direct_jump((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(a4), TOWER_CAST_WORD(a5), TOWER_CAST_WORD(a6), TOWER_CAST_WORD(a7), TOWER_CAST_WORD(a8), TOWER_CAST_WORD(0))
# define DIRECT_TAIL_9(f, a1, a2, a3, a4, a5, a6, a7, a8, a9) return tower_direct_jump((void *)(f), TOWER_CAST_WORD(a1), TOWER_CAST_WORD(a2), TOWER_CAST_WORD(a3), TOWER_CAST_WORD(a4), TOWER_CAST_WORD(a5), TOWER_CAST_WORD(a6), TOWER_CAST_WORD(a7), TOWER_CAST_WORD(a8), TOWER_CAST_WORD(a9))
/* A plain C tail call between direct functions (doubles keep their C type) leaves the caller's C frame behind:
   charge room for it, so a loop of them cannot outgrow DIRECT_BYTES. */
# define TAIL_ROOM(n)  (room - (n) * sizeof(word))
# define TAIL_LEFT     ((sword)TAIL_ROOM(1) >= (sword)(__atomic_load_n(&vm.reserve, __ATOMIC_RELAXED) + DIRECT_MINIMUM))
#else
# define GOTO  __attribute__((musttail)) return
# define DIRECT_CALL_1(f, a1) f(a1)
# define DIRECT_CALL_2(f, a1, a2) f(a1, a2)
# define DIRECT_CALL_3(f, a1, a2, a3) f(a1, a2, a3)
# define DIRECT_CALL_4(f, a1, a2, a3, a4) f(a1, a2, a3, a4)
# define DIRECT_CALL_5(f, a1, a2, a3, a4, a5) f(a1, a2, a3, a4, a5)
# define DIRECT_CALL_6(f, a1, a2, a3, a4, a5, a6) f(a1, a2, a3, a4, a5, a6)
# define DIRECT_CALL_7(f, a1, a2, a3, a4, a5, a6, a7) f(a1, a2, a3, a4, a5, a6, a7)
# define DIRECT_CALL_8(f, a1, a2, a3, a4, a5, a6, a7, a8) f(a1, a2, a3, a4, a5, a6, a7, a8)
# define DIRECT_CALL_9(f, a1, a2, a3, a4, a5, a6, a7, a8, a9) f(a1, a2, a3, a4, a5, a6, a7, a8, a9)
# define DIRECT_CALL_HP_1(f, a1) f(a1)
# define DIRECT_CALL_HP_2(f, a1, a2) f(a1, a2)
# define DIRECT_CALL_HP_3(f, a1, a2, a3) f(a1, a2, a3)
# define DIRECT_CALL_HP_4(f, a1, a2, a3, a4) f(a1, a2, a3, a4)
# define DIRECT_CALL_HP_5(f, a1, a2, a3, a4, a5) f(a1, a2, a3, a4, a5)
# define DIRECT_CALL_HP_6(f, a1, a2, a3, a4, a5, a6) f(a1, a2, a3, a4, a5, a6)
# define DIRECT_CALL_HP_7(f, a1, a2, a3, a4, a5, a6, a7) f(a1, a2, a3, a4, a5, a6, a7)
# define DIRECT_CALL_HP_8(f, a1, a2, a3, a4, a5, a6, a7, a8) f(a1, a2, a3, a4, a5, a6, a7, a8)
# define DIRECT_CALL_HP_9(f, a1, a2, a3, a4, a5, a6, a7, a8, a9) f(a1, a2, a3, a4, a5, a6, a7, a8, a9)
# define DIRECT_TAIL_1(f, a1) __attribute__((musttail)) return f(a1)
# define DIRECT_TAIL_2(f, a1, a2) __attribute__((musttail)) return f(a1, a2)
# define DIRECT_TAIL_3(f, a1, a2, a3) __attribute__((musttail)) return f(a1, a2, a3)
# define DIRECT_TAIL_4(f, a1, a2, a3, a4) __attribute__((musttail)) return f(a1, a2, a3, a4)
# define DIRECT_TAIL_5(f, a1, a2, a3, a4, a5) __attribute__((musttail)) return f(a1, a2, a3, a4, a5)
# define DIRECT_TAIL_6(f, a1, a2, a3, a4, a5, a6) __attribute__((musttail)) return f(a1, a2, a3, a4, a5, a6)
# define DIRECT_TAIL_7(f, a1, a2, a3, a4, a5, a6, a7) __attribute__((musttail)) return f(a1, a2, a3, a4, a5, a6, a7)
# define DIRECT_TAIL_8(f, a1, a2, a3, a4, a5, a6, a7, a8) __attribute__((musttail)) return f(a1, a2, a3, a4, a5, a6, a7, a8)
# define DIRECT_TAIL_9(f, a1, a2, a3, a4, a5, a6, a7, a8, a9) __attribute__((musttail)) return f(a1, a2, a3, a4, a5, a6, a7, a8, a9)
# define TAIL_ROOM(n)  room
# define TAIL_LEFT     1
#endif
/* Functions d_... call each other with `musttail' in tail position. clang takes it only between functions with the same parameters,
** so with it each has as many words as any may have (direct-args in src/direct.scm), and calls pass zeros for the rest. */
#ifdef __clang__
# define DIRECT_PAD1  , word unused1_
# define DIRECT_PAD2  DIRECT_PAD1, word unused2_
# define DIRECT_PAD3  DIRECT_PAD2, word unused3_
# define DIRECT_PAD4  DIRECT_PAD3, word unused4_
# define DIRECT_PAD5  DIRECT_PAD4, word unused5_
# define DIRECT_FILL1 , 0
# define DIRECT_FILL2 , 0, 0
# define DIRECT_FILL3 , 0, 0, 0
# define DIRECT_FILL4 , 0, 0, 0, 0
# define DIRECT_FILL5 , 0, 0, 0, 0, 0
#else
# define DIRECT_PAD1
# define DIRECT_PAD2
# define DIRECT_PAD3
# define DIRECT_PAD4
# define DIRECT_PAD5
# define DIRECT_FILL1
# define DIRECT_FILL2
# define DIRECT_FILL3
# define DIRECT_FILL4
# define DIRECT_FILL5
#endif

/* Jump to a segment with n arguments in registers. S is what to put in `self`: a closure, or UNUSED. The arguments are
** evaluated first: one that is a FLO may move hp, and C does not say in which order the arguments of a call are read. */
#ifdef TOWER_TRAMPOLINE
# define JUMP0(f, S)           return tower_jump((void *)(f), sp, hp, (S), UNUSED, UNUSED, UNUSED)
# define JUMP1(f, S, a)        do { word j1_ = (a); return tower_jump((void *)(f), sp, hp, (S), j1_, UNUSED, UNUSED); } while (0)
# define JUMP2(f, S, a, b)     do { word j1_ = (a), j2_ = (b); return tower_jump((void *)(f), sp, hp, (S), j1_, j2_, UNUSED); } while (0)
# define JUMP3(f, S, a, b, c)  do { word j1_ = (a), j2_ = (b), j3_ = (c); return tower_jump((void *)(f), sp, hp, (S), j1_, j2_, j3_); } while (0)
# define FORWARD(f)  return tower_jump((void *)(f), sp, hp, self, a1, a2, a3)
/* The loop that runs them: see GOTO. */
static inline word tower_run(void *f, word *sp, word *hp, word self, word a1, word a2, word a3)
{
    segment s = (segment)f;
    for (;;) {
        word r = s(sp, hp, self, a1, a2, a3);
        if (LIKELY(r != JUMPED)) return r;
        s = (segment)vm.jump_f; sp = vm.jump_sp;
        hp = (word *)(uintptr_t)vm.jump_a[0]; self = vm.jump_a[1]; a1 = vm.jump_a[2]; a2 = vm.jump_a[3]; a3 = vm.jump_a[4];
    }
}
#else
# define JUMP0(f, S)           GOTO f(sp, hp, S, UNUSED, UNUSED, UNUSED)
# define JUMP1(f, S, a)        do { word j1_ = (a); GOTO f(sp, hp, S, j1_, UNUSED, UNUSED); } while (0)
# define JUMP2(f, S, a, b)     do { word j1_ = (a), j2_ = (b); GOTO f(sp, hp, S, j1_, j2_, UNUSED); } while (0)
# define JUMP3(f, S, a, b, c)  do { word j1_ = (a), j2_ = (b), j3_ = (c); GOTO f(sp, hp, S, j1_, j2_, j3_); } while (0)

/* Jump leaving all registers as they are. */
# define FORWARD(f)  GOTO f(sp, hp, self, a1, a2, a3)
# define tower_run(f, ...)  f(__VA_ARGS__)
#endif

/* The i-th argument, i > 3, for the callee; and in the callee. */
#define MORE(i)     (vm.more[(i) - REGISTER_ARGS - 1])

/*
** Call a procedure f that is not known. If TAKES(f, n) says that it is one, and takes n arguments, we jump to CODE_OF(f). Else
** CALL_n(f, arguments), or for a tail call TAIL_CALL_n(f, arguments, where), jumps to rt_call_n, which finds out what to do: it may be a procedure whose code
** looks at the number of arguments itself (CLOSURE_CODE in word.h), or an error. `where`: in which procedure, see TRAP. The runtime
** itself calls closures by ENTRY_OF.
*/
#define ENTRY(name)     ((word)(uintptr_t)(name))           /* as closures have it */
#define CODE_OF(f)      ((segment)(uintptr_t)CLOSURE_CODE(f))
#define ENTRY_OF(f, n)  entry_of(f, n)
DECLARE(rt_wrong_arguments);
static inline segment entry_of(word f, word n)
{
    word kind = KIND_BYTE(f);
    vm.argc = n;
    if (kind == KIND_CLOSURE || kind == CLOSURE_TAKING(n)) return CODE_OF(f);
    if (COUNT_OF(f) >= 3 && CLOSURE_VAR(f, 0) == CLAUSES) return (segment)(uintptr_t)CLOSURE_VAR(f, 1);
    return rt_wrong_arguments;
}
#define OTHER_CALLS(m)    m(0) m(1) m(2) m(3) m(4) m(5) m(6)
#define OTHER_CALL(n)     DECLARE(rt_call_##n); DECLARE(rt_tail_call_##n);
OTHER_CALLS(OTHER_CALL)
DECLARE(rt_call_many);                                      /* the number of arguments is in vm.argc */
DECLARE(rt_tail_call_many);
#define CALL_0(f)                      JUMP0(rt_call_0, f)
#define CALL_1(f, a)                   JUMP1(rt_call_1, f, a)
#define CALL_2(f, a, b)                JUMP2(rt_call_2, f, a, b)
#define CALL_3(f, a, b, c)             JUMP3(rt_call_3, f, a, b, c)
#define CALL_4(f, a, b, c)             JUMP3(rt_call_4, f, a, b, c)         /* the others: MORE */
#define CALL_5(f, a, b, c)             JUMP3(rt_call_5, f, a, b, c)
#define CALL_6(f, a, b, c)             JUMP3(rt_call_6, f, a, b, c)
#define CALL_MANY(f, a, b, c)          JUMP3(rt_call_many, f, a, b, c)
#define TAIL_CALL_0(f, where)          vm.blamed = (where); JUMP0(rt_tail_call_0, f)
#define TAIL_CALL_1(f, a, where)       vm.blamed = (where); JUMP1(rt_tail_call_1, f, a)
#define TAIL_CALL_2(f, a, b, where)    vm.blamed = (where); JUMP2(rt_tail_call_2, f, a, b)
#define TAIL_CALL_3(f, a, b, c, where) vm.blamed = (where); JUMP3(rt_tail_call_3, f, a, b, c)
#define TAIL_CALL_4(f, a, b, c, where) vm.blamed = (where); JUMP3(rt_tail_call_4, f, a, b, c)
#define TAIL_CALL_5(f, a, b, c, where) vm.blamed = (where); JUMP3(rt_tail_call_5, f, a, b, c)
#define TAIL_CALL_6(f, a, b, c, where) vm.blamed = (where); JUMP3(rt_tail_call_6, f, a, b, c)
#define TAIL_CALL_MANY(f, a, b, c, where) vm.blamed = (where); JUMP3(rt_tail_call_many, f, a, b, c)

/* Return: jump to the segment whose address is on top of the stack. */
#define RETURN(x)   JUMP1(SEGMENT_OF(sp[0]), UNUSED, x)


/* ---- Frames --------------------------------------------------------------- */

/* A frame: the address to return to at sp[0], then n saved words. */
#define FRAME(n, back)   (sp -= (n) + 1, CHECK_SPACE(), sp[0] = CODE(back))
#define SAVED(i)         (sp[i])                         /* i from 1 */

/* The same for a call of slow arithmetic, for which the segment has made no space test: the procedure
** that is called must make one, before it takes space or returns. With -DCHECK_HEAP we see to that: until
** the next test, only the segment that has pushed the frame may take space (to box doubles for it). */
#ifdef CHECK_HEAP
# define RARE_FRAME(n, back)  (FRAME(n, back), vm.must_test = __func__)
#else
# define RARE_FRAME(n, back)  FRAME(n, back)
#endif
#define POP_FRAME(n)     (sp += (n) + 1)
/* What a segment that is jumped to finds on the stack, besides its arguments: n words, without an address. Nobody sees them there but
** this segment: if its test fails, rt_retry pushes the arguments, and all of this is one frame. */
#define PUSH(n)          (sp -= (n), CHECK_SPACE())
#define PUSHED(i)        (sp[(i) - 1])                   /* i from 1 */
#define POP(n)           (sp += (n))
#ifdef CHECK_HEAP
# define RARE_PUSH(n)    (PUSH(n), vm.must_test = __func__)
#else
# define RARE_PUSH(n)    PUSH(n)
#endif
/* The same frame again, in the segment `back' itself, which has popped it: the address was `returned_to'. gcc sees that it is there already. */
#define FRAME_AGAIN(n, back)  (sp -= (n) + 1, CHECK_SPACE(), sp[0] = returned_to)
/* If we know that nothing has been written there, only what has changed is stored. */
#define SAME_FRAME(n, back)   (sp -= (n) + 1, CHECK_SPACE())


/* ---- Space and interrupts ---------------------------------------------------- */

/*
** Heap and stack grow toward each other. A test makes sure there are RESERVE
** words between them. It catches four things: the heap is full, the stack is
** full, the time slice of this green thread is over, another processor wants
** to collect garbage. In the last two cases, someone has set vm.reserve to a
** huge value.
**
** The rule: a segment tests before it allocates or pushes a frame; so does
** a procedure before a tail call, or at once if it has a rest parameter; a loop tests each
** time around. In this way only a bounded amount of work and space lies between
** two tests. A procedure does it only on the ways that need it, and not when it
** just returns: `place-tests` in src/segments.scm. A segment that is returned to needs none if it takes no more on the
** heap than the frame it pops, and a frame of up to 32 words: see `credit` in src/cut.scm. Nor does a frame for a call of
** slow arithmetic need one, up to 240 words: it is rare, and that procedure
** always tests (RARE_FRAME). What fits in the reserve: 240 words for the segment
** (more must be asked for: `words` below), 32 for a segment that it returns to, then either such a frame, or 510 for
** the rest list of the procedure it calls, then 259 for the frame of rt_retry, and
** 5 for `capture`. With -DCHECK_HEAP, everything that takes space verifies that
** the last test allowed for it: see CHECK_SPACE.
*/
#define RESERVE        1056                                /* words */
#define RESERVE_BYTES  ((word)RESERVE * sizeof(word))

#define SPACE_LEFT     ((word)((char *)sp - (char *)hp))
#define ENOUGH(words)  LIKELY((sword)SPACE_LEFT >= (sword)(RESERVE_NOW + (words) * sizeof(word)))

#ifdef CHECK_HEAP
/* What the last test found beyond what it guarantees must stay untouched, and
** 5 words must be left for `capture`. */
# define SPACE_LEFT_FOR(words)  (vm.must_test = NULL, ENOUGH(words) && (vm.untouched = SPACE_LEFT - RESERVE_BYTES - (words) * sizeof(word), 1))
# define CHECK_SPACE_FOR(words) \
    ((sword)(SPACE_LEFT - ((words) + 5) * sizeof(word)) < (sword)vm.untouched || (vm.must_test && vm.must_test != __func__) \
     ? space_error(__func__) : (void)0)
_Noreturn void space_error(const char *segment);
#else
# define SPACE_LEFT_FOR(words)  ENOUGH(words)
# define CHECK_SPACE_FOR(words)  ((void)0)
#endif
#define CHECK_SPACE()      CHECK_SPACE_FOR(0)
#define SPACE_FOR(words)   SPACE_LEFT_FOR(words)

/* Enough for a loop that uses no space: has someone changed the reserve? */
#define NO_INTERRUPT   LIKELY(RESERVE_NOW == RESERVE_BYTES)

/* Another thread may change it. For gcc, any operation __atomic may change all of memory, and it would not see that a frame is already in place: FRAME_AGAIN. */
#ifndef __SANITIZE_THREAD__
# define RESERVE_NOW   (*(volatile word *)&vm.reserve)
# define URGENT_NOW    (*(volatile word *)&vm.urgent)
#else
# define RESERVE_NOW   __atomic_load_n(&vm.reserve, __ATOMIC_RELAXED)
# define URGENT_NOW    __atomic_load_n(&vm.urgent, __ATOMIC_RELAXED)
#endif

/*
** The same tests in code under (declare (not interrupts-enabled)), which no other thread gets into (src/declare.scm). They look at
** `urgent`, which is made huge only if the heap must be collected: not when the time slice is over, a signal has come or somebody has
** asked the thread to do something. So they fail for space alone, and what waits is done at the next test of other code, as `reserve`
** stays huge until then. Under -DREPLAY and -DEXPLORE they are the usual ones.
*/
#if !defined(REPLAY) && !defined(EXPLORE)
# define QUIET_ENOUGH(words)  LIKELY((sword)SPACE_LEFT >= (sword)(URGENT_NOW + (words) * sizeof(word)))
# ifdef CHECK_HEAP
#  define QUIET_SPACE_FOR(words) \
    (vm.must_test = NULL, QUIET_ENOUGH(words) && (vm.untouched = SPACE_LEFT - RESERVE_BYTES - (words) * sizeof(word), 1))
# else
#  define QUIET_SPACE_FOR(words)  QUIET_ENOUGH(words)
# endif
# define NO_COLLECT    LIKELY(URGENT_NOW == RESERVE_BYTES)
#else
# define QUIET_SPACE_FOR(words)  SPACE_FOR(words)
# define NO_COLLECT              NO_INTERRUPT
#endif

/* Rounds of a counted loop without tests, before others may run: src/counted.scm. `a`, which is below `limit`, grows by `step`. */
#define FAST_ROUNDS  1024
#define LIMIT_ROUNDS(a, limit, step, otherwise)                           \
    do {                                                                  \
        if (!((sword)(a) < (sword)(limit))) goto otherwise;               \
        word left = ((limit) - (a)) / FIX(step);                          \
        if (left < rounds) rounds = left;                                 \
    } while (0)
/* The same if the step is a variable, a fixnum. (Without a division, if there are many rounds.) */
#define LIMIT_ROUNDS_BY(a, limit, step, otherwise)                        \
    do {                                                                  \
        if (!((sword)(a) < (sword)(limit) && (sword)(step) > 0)) goto otherwise; \
        if (((limit) - (a)) / FAST_ROUNDS < (step)) {                     \
            word left = ((limit) - (a)) / (step);                         \
            if (left < rounds) rounds = left;                             \
        }                                                                 \
    } while (0)
#define ROOM_FOR_ROUNDS(a)  ((a) + ((word)1 << 62) < (word)1 << 63)   /* |a| < 2^62; it grows or falls by less than 2^20 * 2^10 */

/* The same rounds as a function, for processors with vectors of 256 bits. Others, and all if we compile for such a processor anyway,
** do them where they are. Not with "fma": one rounding instead of two would give other results than elsewhere. */
#define WIDE_ROUNDS  16
#if defined(__x86_64__) && !defined(__AVX2__) && !defined(__SANITIZE_ADDRESS__) && !defined(__SANITIZE_THREAD__)
# define WIDE          static __attribute__((noinline, target("avx2")))
# define WIDE_VECTORS  __builtin_cpu_supports("avx2")
#else
# define WIDE          static __attribute__((unused, noinline))
# define WIDE_VECTORS  0
#endif
/* Sums side by side, where the program allows any order. To start from -0. changes no sum, not even that of nothing but -0. */
#define LANES       16
#define NO_SUM      { -0., -0., -0., -0., -0., -0., -0., -0., -0., -0., -0., -0., -0., -0., -0., -0. }
#define NO_PRODUCT  { 1., 1., 1., 1., 1., 1., 1., 1., 1., 1., 1., 1., 1., 1., 1., 1. }

/*
** With -DREPLAY, for programs whose run is recorded or replayed (replay.c): the
** tests passed by generated code are counted, down from vm.fuel, in a single
** instruction, so that a signal cannot come in the middle. When there is no fuel
** left, the test fails. The runtime's own tests do not count: how often they are made
** depends on where stacks happen to be cut. For the same reason, tests at the start of
** a segment made for a loop or join do not: it only runs if we did not get there by a
** goto. The compiler calls them LABEL_POLL when asked to (--replay-build).
*/
#if defined(REPLAY) && !defined(TESTS_DO_NOT_COUNT)
# ifdef __x86_64__
#  define COUNTED() \
    __extension__({ int out_; __asm__("subq $1, %0" : "+m"(vm.fuel), "=@ccs"(out_)); LIKELY(!out_); })
# else
#  define COUNTED()  LIKELY(__atomic_sub_fetch(&vm.fuel, 1, __ATOMIC_RELAXED) >= 0)   /* one step, for signals */
# endif
# undef  SPACE_FOR
# define SPACE_FOR(words)   ((vm.enough = SPACE_LEFT_FOR(words)) && COUNTED())
# undef  NO_INTERRUPT
# define NO_INTERRUPT \
    ((vm.enough = LIKELY(__atomic_load_n(&vm.reserve, __ATOMIC_RELAXED) == RESERVE_BYTES)) && COUNTED())
# define LABEL_POLL(name, n, words, k)  POLL_IF(!((vm.enough = SPACE_LEFT_FOR(words)) && LIKELY(vm.fuel >= 0)), name, n, words, k)
#endif

DECLARE(rt_retry);              /* in control.c: do what is needed, then start `segment` again... */
DECLARE(rt_retry_return);       /* ... or return a1 again */

/* The test of segment `name`, on entry or later, but before anything has happened: if it fails, the segment starts
** again. It has n arguments, or n | WITH_SELF if it reads `self` as well. (If it does not, there may be anything in
** that register.) `words` is what it needs beyond the reserve: usually 0. */
#define WITH_SELF  (1 << 15)                                /* more than MAX_PASSED */
#define POLL_MORE(name, n, words, ...)  POLL_IF(!SPACE_FOR(words), name, n, words, 0, __VA_ARGS__)
/* The same if it has already popped k words, which are put back if the test fails: so sp is the same for this test and
** for that of a loop in the segment. Then gcc needs to keep only one value in a register. */
#define POLL_POPPED(name, n, words, k, ...)  POLL_IF(!SPACE_FOR(words), name, n, words, k, __VA_ARGS__)
#define POLL_IF(failed, name, n, words, k, ...)   /* after k: RESUMED_AT */ \
    do {                                                                  \
        if (failed) {                                                     \
            FIRST(__VA_ARGS__)                                            \
            sp -= (k);                                                    \
            vm.retry_segment = (word)(uintptr_t)(name);                   \
            vm.retry_count = (n) | (word)(words) << 16;                   \
            FORWARD(rt_retry);                                            \
        }                                                                 \
    } while (0)
#define POLL(name, n, ...)  POLL_MORE(name, n, 0, __VA_ARGS__)

/* The same for a segment that is returned to. */
#define POLL_RETURN(words)  POLL_RETURN_POPPED(words, 0)
#define POLL_RETURN_POPPED(words, k, ...)                                 \
    do {                                                                  \
        if (!SPACE_FOR(words)) {                                          \
            FIRST(__VA_ARGS__)                                            \
            sp -= (k);                                                    \
            vm.retry_count = (word)(words) << 16;                         \
            FORWARD(rt_retry_return);                                     \
        }                                                                 \
    } while (0)

/* The same if a loop goes around by returning to it, and that takes no space. */
#define POLL_INTERRUPT_RETURN(k)                                          \
    do {                                                                  \
        if (!NO_INTERRUPT) {                                              \
            sp -= (k);                                                    \
            vm.retry_count = 0;                                           \
            FORWARD(rt_retry_return);                                     \
        }                                                                 \
    } while (0)

/*
** Go on in the middle of segment f, at label number k from 1 to 7, with what is in the registers: for a loop that was interrupted (`home-of!` in src/cut.scm).
** f starts with loads and a test, like
**
**     POLL(f, 2, RESUMED_AT(1, loop_1_resumed));
**
** We see to it that the loads find something, and that the test fails: there seem to be -k bytes left. True numbers are multiples of 8. Only when
** the test has failed f looks at this, so it costs nothing on the usual way.
*/
#define RESUME(f, k)                                                      \
    do {                                                                  \
        vm.sp = sp, vm.hp = hp;                                           \
        sp = rt_no_frame + NO_FRAME, hp = (word *)((char *)sp + (k)), self = TAG_PTR(rt_no_frame, TAG_OBJECT); \
        FORWARD(f);                                                       \
    } while (0)
#define RESUMED_AT(k, label)  if (UNLIKELY((SPACE_LEFT & 7) == 8 - (k))) { sp = vm.sp; hp = vm.hp; goto label; }
#define NO_FRAME  8
extern word rt_no_frame[NO_FRAME + RESERVE];
#define FIRST(...)  FIRST_(__VA_ARGS__ __VA_OPT__(,) , , , , , , )
#define FIRST_(a, b, c, d, e, f, g, ...)  a b c d e f g

/* The tests in quiet code: see QUIET_SPACE_FOR. */
#if !defined(REPLAY) && !defined(EXPLORE)
DECLARE(rt_retry_quiet);
DECLARE(rt_retry_return_quiet);
# define QUIET_POLL_MORE(name, n, words, ...)  QUIET_POLL_IF(name, n, words, 0, __VA_ARGS__)
# define QUIET_POLL_POPPED(name, n, words, k, ...)  QUIET_POLL_IF(name, n, words, k, __VA_ARGS__)
# define QUIET_POLL_IF(name, n, words, k, ...)                            \
    do {                                                                  \
        if (!QUIET_SPACE_FOR(words)) {                                    \
            FIRST(__VA_ARGS__)                                            \
            sp -= (k);                                                    \
            vm.retry_segment = (word)(uintptr_t)(name);                   \
            vm.retry_count = (n) | (word)(words) << 16;                   \
            FORWARD(rt_retry_quiet);                                      \
        }                                                                 \
    } while (0)
# define QUIET_POLL_RETURN_POPPED(words, k, ...)                          \
    do {                                                                  \
        if (!QUIET_SPACE_FOR(words)) {                                    \
            FIRST(__VA_ARGS__)                                            \
            sp -= (k);                                                    \
            vm.retry_count = (word)(words) << 16;                         \
            FORWARD(rt_retry_return_quiet);                               \
        }                                                                 \
    } while (0)
# define QUIET_POLL_INTERRUPT_RETURN(k)                                   \
    do {                                                                  \
        if (!NO_COLLECT) {                                                \
            sp -= (k);                                                    \
            vm.retry_count = 0;                                           \
            FORWARD(rt_retry_return_quiet);                               \
        }                                                                 \
    } while (0)
#else
# define QUIET_POLL_MORE              POLL_MORE
# define QUIET_POLL_POPPED            POLL_POPPED
# define QUIET_POLL_RETURN_POPPED     POLL_RETURN_POPPED
# define QUIET_POLL_INTERRUPT_RETURN  POLL_INTERRUPT_RETURN
#endif
#define QUIET_POLL(name, n, ...)  QUIET_POLL_MORE(name, n, 0, __VA_ARGS__)
#define QUIET_POLL_RETURN(words)  QUIET_POLL_RETURN_POPPED(words, 0)

/* Or when it needs no test, as it takes at most `words`, and pops as many. */
#define UNTESTED_RETURN(words)  CHECK_SPACE_FOR(words)


/* ---- Procedures ----------------------------------------------------------------- */

/*
** A procedure with a rest parameter, or more than MAX_TAKEN arguments, has two entry points: `name`, for calls checked by the
** compiler, and `name_checked`, which closures point to. Others have one: closures say how many arguments they take.
*/
DECLARE(rt_collect_rest);

#define CHECKED(name, n)                                                  \
    SEGMENT(name##_checked) {                                             \
        if (UNLIKELY(vm.argc != (n))) FORWARD(rt_wrong_arguments);        \
        FORWARD(name);                                                    \
    }

/* With a rest parameter, in addition to n required ones. */
#define CHECKED_REST(name, n)                                             \
    SEGMENT(name##_checked) {                                             \
        CLAUSE_REST(n, name)                                              \
        FORWARD(rt_wrong_arguments);                                      \
    }

/* What a case-lambda does with n arguments, or with n and more. */
#define CLAUSE(n, name)       if (vm.argc == (n)) FORWARD(name)
#define CLAUSE_REST(n, name)                                              \
    if (LIKELY(vm.argc >= (n))) {                                         \
        vm.retry_segment = (word)(uintptr_t)(name);                       \
        vm.retry_count = (n);                                             \
        FORWARD(rt_collect_rest);                                         \
    }


/* ---- Failures ---------------------------------------------------------------------- */

/*
** Call (%trap op a b). `where` says in which procedure we are (its closure or
** description): rt_trap, in control.c, first pushes a frame with it, so that it shows
** up in backtraces. There are many of these, so all they do is one jump. The room for
** the frame is taken here: if the value of sp were one that the usual path needs too, gcc
** would compute it before the test, and then need a register more.
*/
DECLARE(rt_trap);
DECLARE(f__trap);                /* %trap, in lib/errors.scm */
DECLARE(rt_after_trap);

#ifdef TOWER_TRAMPOLINE
# define TRAP(where, op, a, b)  do { word j1_ = (a), j2_ = (b); return tower_jump((void *)rt_trap, sp - 2, hp, (where), (op), j1_, j2_); } while (0)
#else
# define TRAP(where, op, a, b)  do { word j1_ = (a), j2_ = (b); GOTO rt_trap(sp - 2, hp, where, op, j1_, j2_); } while (0)
#endif

/*
** A tail call leaves no trace of the procedure that made it. The evaluator (lib/eval.scm)
** leaves a note for debuggers: a frame with a word saying who called, that does nothing
** when it is returned to. If there is one already, it is replaced: so any number of tail
** calls in a row take the space of one.
*/
DECLARE(rt_note);
DECLARE(rt_underflow);
word *rt_drop_note(word *sp);

#define NOTE_CALLER(who)                                                  \
    do {                                                                  \
        if (sp[0] != CODE(rt_note)) {                                     \
            if (UNLIKELY(sp[0] == CODE(rt_underflow))) sp = rt_drop_note(sp); \
            FRAME(1, rt_note);                                            \
        }                                                                 \
        SAVED(1) = (who);                                                 \
    } while (0)


/* ---- Allocation ---------------------------------------------------------------------- */

/* Space has been checked. Note that the initial values may be FLO(d), which can
** allocate a box: in CONS they come first, and INIT finds the object by its
** address, not by hp. */
#define CONS(x, a, d)                                                     \
    do {                                                                  \
        word a_ = (a), d_ = (d);                                          \
        hp[0] = a_, hp[1] = d_, x = TAG_PTR(hp, TAG_PAIR), hp += 2;       \
        CHECK_SPACE();                                                    \
    } while (0)

#define OBJECT(x, kind, n)   /* the caller fills it with INIT */         \
    (hp[0] = HEADER(kind, n), x = TAG_PTR(hp, TAG_OBJECT), hp += (n) + 1, CHECK_SPACE())
#define INIT(x, i, v)        (UNTAG_PTR(x, TAG_OBJECT)[(i) + 1] = (v))  /* field i, from 0 */

/* A double as a value. It is boxed only if its exponent is extreme. The box is taken by a function: two FLO may be in one argument
** list, and C lets two changes of hp there be made at once, but not two calls. */
static inline __attribute__((always_inline)) word box_flonum(word **at, double d)
{
    word *p = *at;
    p[0] = HEADER(KIND_FLONUM, 1);
    memcpy(p + 1, &d, 8);
    *at = p + 2;
    return TAG_PTR(p, TAG_OBJECT);
}
#define FLO(d)                                                            \
    __extension__({                                                       \
        double d_ = (d); word w_ = flonum_encode(d_);                     \
        if (UNLIKELY(!IS_FLONUM_WORD(w_))) {                              \
            w_ = box_flonum(&hp, d_);                                     \
            CHECK_SPACE();                                                \
        }                                                                 \
        w_; })


/* A product that is rounded by itself: hidden from the C compiler, which could otherwise make one operation of it and a sum that follows
   (-ffp-contract=fast is what GCC does without an ISO standard). No instruction. */
#if defined(__x86_64__)
# define IN_FLONUM_REGISTER "+x"
#elif defined(__aarch64__)
# define IN_FLONUM_REGISTER "+w"
#else
# define IN_FLONUM_REGISTER "+m"
#endif
static inline double ROUNDED(double x) { __asm__("" : IN_FLONUM_REGISTER(x)); return x; }

/* ---- Complex numbers ------------------------------------------------------------------------- */

/* The parts of (x + yi) / (u + vi) and the magnitude of x + yi, step by step as lib/r7rs/complex.scm computes them. gcc finds
** what both parts have in common. Each product is rounded by itself: ARM64 compilers would fuse it with the sum. */
static inline double quotient_real(double x, double y, double u, double v)
{
    if (__builtin_fabs(u) >= __builtin_fabs(v)) { double r = v / u, d = u + ROUNDED(v * r); return (x + ROUNDED(y * r)) / d; }
    else                                        { double r = u / v, d = v + ROUNDED(u * r); return (ROUNDED(x * r) + y) / d; }
}
static inline double quotient_imag(double x, double y, double u, double v)
{
    if (__builtin_fabs(u) >= __builtin_fabs(v)) { double r = v / u, d = u + ROUNDED(v * r); return (y - ROUNDED(x * r)) / d; }
    else                                        { double r = u / v, d = v + ROUNDED(u * r); return (ROUNDED(y * r) - x) / d; }
}
static inline double complex_magnitude(double x, double y)
{
    double a = __builtin_fabs(x), b = __builtin_fabs(y);
    if (__builtin_isinf(a) || __builtin_isinf(b)) return __builtin_inf();
    double large = a < b ? b : a, small = a < b ? a : b;
    if (large == 0.0) return small;                     /* 0, or a nan, which is not larger than 0 */
    double q = small / large;
    return large * __builtin_sqrt(1.0 + ROUNDED(q * q));
}


/* ---- Direct functions ------------------------------------------------------------------------ */

/*
** Some procedures also become an ordinary C function d_..., which calls others
** with the calls of C: this is faster than segments. See docs/DIRECT.md.
**
**     inline word d_f(word room, word x)
**     inline value_and_hp d_g(word room, word *hp, word x)            if it, or what it calls, allocates
**
** Here `room` says where our own stack would end: so many bytes above vm.floor. But nothing is written there. When
** something happens that such functions cannot do, they stop: they leave on our stack a
** frame that starts the current segment again, and return STOPPED. The callers see
** this, save the frames that they did not push before, each at its place, and return
** STOPPED too. Then the segments go on as if they had come here themselves.
**
** STOP_AT(segment, self, n, arguments) is for a segment that is jumped to,
** STOP_RETURNING(value, segment, n, saved words) for one that is returned to.
*/
#define STOPPED  ((word)TAG_CODE)                           /* not a value */
/* What a direct function returns that may allocate. It gets the end of the heap as a parameter, too, so this stays in registers. */
typedef unsigned __int128 value_and_hp;                     /* a struct is in the same registers, but then GCC cannot always make a jump of a tail call */
#define NOT_STOPPED(v)  __extension__({ word v_ = (v); if (v_ == STOPPED) __builtin_unreachable(); v_; })     /* then the caller, if this gets inlined, need not ask */
#define WITH_HP(v)   ((value_and_hp)(uintptr_t)hp << 64 | (v))
#define VALUE_OF(b)  ((word)(b))
#define HP_OF(b)     ((word *)(uintptr_t)((b) >> 64))
/* If the result is a double, it can have any bits. So one that has stopped returns some nan, and says in vm.stopped that this is no value. Nobody looks there
** for another double. If such a function allocates, it leaves the end of the heap in vm.hp. The same for leaves. See src/doubles.scm. */
#define STOPPED_DOUBLE      __extension__({ vm.stopped = 1; __builtin_nan(""); })
#define DOUBLE_STOPPED(d)   (UNLIKELY((d) != (d)) && vm.stopped && (vm.stopped = 0, 1))
/* What a leaf returns, as a word: one that needs a box counts as stopped, or, if the leaf cannot be repeated, gets it. */
#define LEAF_WORD(call) \
    __extension__({ double r_ = (call); word e_ = flonum_encode(r_); UNLIKELY(!IS_FLONUM_WORD(e_)) ? ((void)DOUBLE_STOPPED(r_), STOPPED) : e_; })
#define LEAF_FLONUM(call)   __extension__({ double r_ = (call); DOUBLE_STOPPED(r_) ? STOPPED : FLO(r_); })
/* The double that a call has returned, where src/leaves.scm has seen that it is only used as one. (Unsafe code may return something else, which it then does not use.) */
#define FLONUM_OR_ZERO(w)   __extension__({ word u_ = (w); IS_FLONUM(u_) ? flonum_value(u_) : 0.0; })
/* Boxes for the doubles in frames are made when a function stops: there is space for them below vm.floor, TRY_DIRECT_BOXING. */
#ifdef CHECK_HEAP
# define BOXES_ALLOWED()  (vm.untouched = 0)
#else
# define BOXES_ALLOWED()  ((void)0)
#endif
#define LATE_BOXES()        word *hp = vm.hp; BOXES_ALLOWED()

__attribute__((cold, noinline)) word rt_stop(word *sp, segment s, word self, int n, ...);
__attribute__((cold, noinline)) word rt_stop_returning(word *sp, word value, segment back, int n, ...);
__attribute__((cold)) void rt_stopped(int *pause);
/* No register belongs to the caller: most of what is live is live in both ways. Saving six registers for each call, also of what returns at once, costs tak 16% */
#if defined(__has_attribute) && __has_attribute(preserve_none)
# define DIRECT  __attribute__((preserve_none))
#else
# define DIRECT
#endif
/* The head of a direct function has its short ways, and ends with a jump to the rest: see split-direct in src/direct.scm. Without always_inline, GCC puts
   heads into only some of the calls, and tak needs nearly twice the instructions. */
#define HEAD  inline __attribute__((always_inline))
#define STACK_END(n)             word *sp = (word *)((char *)vm.floor + room) - (n)
#define LATE_FRAME(n, back)  STACK_END((n) + 1); sp[0] = CODE(back)         /* for a caller; then SAVED(i) */

/*
** Call a direct function from the first segment of its procedure, and return what it
** returns. Without enough space for this to be worthwhile, or if there is an
** interrupt, do nothing: the segments will care about it. Nor if the function
** met something else than fixnums not long ago: to try and stop each time would be slow.
**
** `floor` divides the space between the frames that would be on the stack, above it, and
** the heap. This also limits how deep the C stack gets, and what has to be saved at
** once if a function stops: at most DIRECT_BYTES. That is 1/16 of the C stack, as a
** frame there takes up to 13 times as much as on ours, but usually less than 8
** (gcc -fstack-usage).
*/
#if defined(TOWER_TRAMPOLINE)
/* Direct functions call each other at the end with a plain `return' then, and not every compiler makes that a jump: GCC 11 and clang run out of
** stack. So they are not entered, and the segments do all the work. */
# define DIRECT_BYTES   ((word)0)
#elif defined(__OPTIMIZE__) && !defined(__SANITIZE_ADDRESS__) && !defined(__SANITIZE_THREAD__)
# define DIRECT_BYTES   (vm.direct_bytes)
#else                                                       /* the frames of C are much larger: up to 67 times */
# define DIRECT_BYTES   (vm.direct_bytes / 8)
#endif
/* For tests: with -DSTOP_EVERY=n, each n-th test of a direct function fails, and with TOWER_STOPS in the environment of the compiler, each operation that can stop
** one also makes such a test. So everything stops everywhere, at some time. */
#ifdef STOP_EVERY
# define DIRECT_PAUSE   2
static _Thread_local unsigned tests_before_stop;
# define STOP_NOW       UNLIKELY(++tests_before_stop % STOP_EVERY == 0)
#else
# define DIRECT_PAUSE   1000                                /* calls */
# define STOP_NOW       0
#endif
#define DIRECT_MINIMUM  1024                                /* bytes for frames: less is not worthwhile */

#define TRY_DIRECT_(share, boxes, HP, RESULT, call_and_result)                                 \
    do {                                                                  \
        static int pause_;                  /* so many calls without it */ \
        int p_ = __atomic_load_n(&pause_, __ATOMIC_RELAXED);              \
        word room = SPACE_LEFT / (share) & ~(word)7;    /* so there is as much for the heap */ \
        if (room > DIRECT_BYTES) room = DIRECT_BYTES;                     \
        if (UNLIKELY(p_)) __atomic_store_n(&pause_, p_ - 1, __ATOMIC_RELAXED); \
        else if (LIKELY((sword)room >= (sword)(__atomic_load_n(&vm.reserve, __ATOMIC_RELAXED) + DIRECT_MINIMUM))) { \
            vm.floor = (word *)((char *)sp - room);                       \
            vm.heap_end = (word *)((char *)vm.floor - (boxes) * room - RESERVE_BYTES); \
            HP;                                                           \
            RESULT(call_and_result);                                      \
            vm.hp = hp;                                                   \
            rt_stopped(&pause_);                                          \
            sp = vm.sp;                                                   \
            RETURN(VOID);                   /* to the frame of rt_stop */ \
        }                                                                 \
    } while (0)
#define WORD_RESULT(call_and_result)    word result_; call_and_result; if (LIKELY(result_ != STOPPED)) RETURN(result_)
#define DOUBLE_RESULT(call)             double result_ = call; hp = vm.hp; if (LIKELY(!DOUBLE_STOPPED(result_))) RETURN(FLO(result_))
#define TRY_DIRECT(call)     TRY_DIRECT_(2, 0, HP_IN_VM, WORD_RESULT, result_ = call)
#define TRY_DIRECT_HP(call)  TRY_DIRECT_(2, 0, HP_IN_VM, WORD_RESULT, value_and_hp both_ = call; result_ = VALUE_OF(both_); hp = HP_OF(both_))
/* The same if there are doubles, for which the function makes boxes when it stops: at most one for each word of its frames, which is twice as much. So the
   frames get a quarter of the space, their boxes a half. */
#define TRY_DIRECT_BOXING(call)     TRY_DIRECT_(4, 2, vm.hp = hp, WORD_RESULT, result_ = call; hp = vm.hp)
#define TRY_DIRECT_HP_BOXING(call)  TRY_DIRECT_(4, 2, vm.hp = hp, WORD_RESULT, value_and_hp both_ = call; result_ = VALUE_OF(both_); hp = HP_OF(both_))
#define TRY_DIRECT_DOUBLE(call)     TRY_DIRECT_(4, 2, vm.hp = hp, DOUBLE_RESULT, call)

/*
** The tests of direct functions. STACK_LEFT: is there space for the frames of this function? That stays so until it returns, as the heap
** does not grow beyond the floor. It also notices interrupts, as the tests of segments do; NO_INTERRUPT does only that. HEAP_LEFT does not.
*/
#define STACK_ENOUGH      LIKELY(!STOP_NOW && (sword)room >= (sword)__atomic_load_n(&vm.reserve, __ATOMIC_RELAXED))
#define HEAP_ENOUGH(words)  LIKELY(!STOP_NOW && hp + (words) <= vm.heap_end)
#ifdef CHECK_HEAP
# define UNTOUCHED(words)  (vm.untouched = (word)((char *)sp - (char *)hp) - RESERVE_BYTES - (words) * sizeof(word), 1)
# define STACK_LEFT        (STACK_ENOUGH && UNTOUCHED(0))
# define HEAP_LEFT(words)  (HEAP_ENOUGH(words) && UNTOUCHED(words))
# define HP_IN_VM          (vm.hp = hp)                     /* for functions without hp */
# define IN_DIRECT         STACK_END(0); (void)sp
/* A word, no pointer: only for the tests here. Whoever makes a box with it has forgotten LATE_BOXES, and must not be compiled, as it is not without CHECK_HEAP. */
# define IN_DIRECT_NO_HP   IN_DIRECT; word hp = (word)vm.hp; (void)hp
#else
# define STACK_LEFT        STACK_ENOUGH
# define HEAP_LEFT(words)  HEAP_ENOUGH(words)
# define HP_IN_VM          ((void)0)
# define IN_DIRECT         ((void)0)
# define IN_DIRECT_NO_HP   ((void)0)
#endif

/* The word of a double, or else, if it needs a box, do what follows. */
#define UNBOXED(d, ...) \
    __extension__({ word w_ = flonum_encode(d); if (UNLIKELY(!IS_FLONUM_WORD(w_))) __VA_ARGS__; w_; })


/* ---- Leaves ---------------------------------------------------------------------------------- */

/*
** The ways through a procedure that call nothing and allocate nothing are also a C function l_..., which a segment
** calls before it makes the usual call. See "Leaves" in docs/DIRECT.md.
**
**     inline word l_f(word x)
**
** It returns STOPPED when it cannot go on; nothing has changed then. The segment pushes a frame and jumps to the procedure,
** which starts from the beginning.
*/


/* ---- Stores ------------------------------------------------------------------------------ */

/*
** Every store into an object that may already be visible to others goes
** through here. A release store: whoever sees the pointer sees the object it
** points to fully initialized. (Free on x86.)
*/
#ifndef GENERATIONAL
# define STORE(place, v)  __atomic_store_n(&(place), (v), __ATOMIC_RELEASE)
# define WRITTEN(place)   ((void)0)
#else
/*
** Code for the generational collector defines GENERATIONAL (docs/GENERATIONS.md). Most of its collections look only at new objects, and must be
** told which old ones may point to them. For this, memory is divided into cards of 512 bytes, each with a byte in a table,
** and whoever stores a pointer marks the card of the place it is stored in:
**
**     address of the place:   | ignored |  number of the card (27 bits)  | 9 bits |
**
** The addresses of the heap are a range of 2^36 bytes, so its cards all have different numbers. Static data share
** some of them, which does no harm: a card that is marked for nothing is looked at for nothing. So there is no need to know what kind
** of object it is, or how old. Only if v is a pointer: that test costs less than the mark that it saves, and what holds only numbers is
** never looked at. If GCC can tell that v is no pointer (a constant, the result of fixnum arithmetic), there is no code at all.
**
** What the compiler knows better (`store-c' in src/backend-c.scm) it says with another name:
**
**     STORE_ROOT      the place is a global variable: every collection looks at all of them
**     STORE_UNMARKED  v is no pointer into the heap; or the object has been made in this segment, with no space test since: so it is new
**     STORE_POINTER   v is a pointer, most likely into the heap: a pair, for instance. No need to test it
**     STORE_DOUBLE    a flonum: it is a pointer only if it needs a box
*/
# define CARD_SHIFT      9
# define CARDS           ((size_t)1 << 27)
extern unsigned char card_of_generational_collector[CARDS]; /* the name says why the linker or loader misses it, if somebody mixes both */
# define CARD_NUMBER(p)  (((word)(uintptr_t)(p) >> CARD_SHIFT) % CARDS)
# define WRITTEN(place)  __atomic_store_n(&card_of_generational_collector[CARD_NUMBER(&(place))], 1, __ATOMIC_RELAXED)

# define STORE_ROOT(place, v)  __atomic_store_n(&(place), (v), __ATOMIC_RELEASE)
# define STORE(place, v)                                                  \
    do {                                                                  \
        word *at_ = (word *)&(place), new_ = (v);                                 \
        STORE_ROOT(*at_, new_);                                           \
        if (IS_POINTER(new_)) WRITTEN(*at_);                              \
    } while (0)
# define STORE_POINTER(place, v)                                          \
    do {                                                                  \
        word *at_ = (word *)&(place);                                     \
        STORE_ROOT(*at_, v);                                              \
        WRITTEN(*at_);                                                    \
    } while (0)
# define STORE_DOUBLE(place, d)                                           \
    do {                                                                  \
        word *to_ = (word *)&(place), f_ = flonum_encode(d);                      \
        if (LIKELY(IS_FLONUM_WORD(f_))) STORE_ROOT(*to_, f_);             \
        else STORE(*to_, FLO(d));                                         \
    } while (0)
# ifndef CHECK_HEAP
#  define STORE_UNMARKED(place, v)  STORE_ROOT(place, v)
# else
#  define STORE_UNMARKED(place, v)  do { word *at_ = (word *)&(place), new_ = (v); check_unmarked(at_, new_, __func__); STORE_ROOT(*at_, new_); } while (0)
void check_unmarked(word *place, word v, const char *segment);
# endif
#endif

/*
** What a thread reads after a load, or after a compare-and-swap, a processor may read before it, also with the orders of C11 that these have; but
** x86 never does, so there it is enough that GCC does not either. There are two uses. `If the thread is over, read its result': as the result is another field,
** and its address does not come from the first load, nothing else keeps the order. And `I say that I wait, then look whether somebody
** wants me; you say that you want me, then look whether I wait': one of us has to see the other.
*/
#ifdef __x86_64__
# define IN_ORDER()  __atomic_signal_fence(__ATOMIC_SEQ_CST)
#else
# define IN_ORDER()  __atomic_thread_fence(__ATOMIC_SEQ_CST)
#endif

/* Compare and swap: if the field is still `old`, make it `new`. True if done. */
#define RECORD_CAS(r, i, old, new)  compare_and_swap((word *)&RECORD_REF(r, i), old, new)
static inline int compare_and_swap(word *place, word old, word new)
{
    WRITTEN(*place);
    return __atomic_compare_exchange_n(place, &old, new, 0, __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE);
}


/* ---- Generic arithmetic ------------------------------------------------------------------- */

/* Two fixnums are the case to be fast at. Otherwise both must be numbers. */
#define BOTH_FIXNUMS(a, b)  LIKELY((((a) | (b)) & TAG_MASK) == 0)

#define BOTH_FLONUMS(a, b)  LIKELY(IS_FLONUM_WORD(a) && IS_FLONUM_WORD(b))
int    rt_is_number(word w);
int    rt_both_numbers(word a, word b);
struct doubles { double p, q; } rt_to_doubles(word a, word b);

/* Set the doubles x and y to the values of a and b, or else do what follows. */
#define TWO_DOUBLES(x, y, a, b, ...)                                      \
    if (BOTH_FLONUMS(a, b)) x = flonum_decode(a), y = flonum_decode(b);   \
    else if (rt_both_numbers(a, b)) {                                     \
        struct doubles d_ = rt_to_doubles(a, b); x = d_.p, y = d_.q;      \
    }                                                                     \
    else __VA_ARGS__

/* The last argument is a statement, run if an operand is not a number or on
** overflow. (It is `...` because it may contain commas once expanded.) */
#define ARITHMETIC(x, a, b, OVERFLOWS, operator, ...)                     \
    do {                                                                  \
        word a_ = (a), b_ = (b), r_;                                      \
        if (BOTH_FIXNUMS(a_, b_)) {                                       \
            if (UNLIKELY(OVERFLOWS(a_, b_, &r_))) __VA_ARGS__;            \
        } else {                                                          \
            double p_, q_;                                                \
            TWO_DOUBLES(p_, q_, a_, b_, __VA_ARGS__);                     \
            r_ = FLO(p_ operator q_);                                     \
        }                                                                 \
        x = r_;                                                           \
    } while (0)

#define ADD(x, a, b, ...)  ARITHMETIC(x, a, b, FIX_ADD_OVERFLOWS, +, __VA_ARGS__)
#define SUB(x, a, b, ...)  ARITHMETIC(x, a, b, FIX_SUB_OVERFLOWS, -, __VA_ARGS__)
#define MUL(x, a, b, ...)  ARITHMETIC(x, a, b, FIX_MUL_OVERFLOWS, *, __VA_ARGS__)

/* The same when x is a C double: for results that are only used as doubles. This makes no box, as `operation-cost`
** in src/backend-c.scm supposes: GENERIC does not for fixnums. */
#define ARITHMETIC_DOUBLE(x, a, b, GENERIC, operator, ...)                \
    do {                                                                  \
        word v_ = (a), w_ = (b);                                          \
        if (BOTH_FLONUMS(v_, w_)) x = flonum_decode(v_) operator flonum_decode(w_); \
        else if (BOTH_FIXNUMS(v_, w_)) { word n_; GENERIC(n_, v_, w_, __VA_ARGS__); x = number_value(n_); } \
        else { double p_, q_; TWO_DOUBLES(p_, q_, v_, w_, __VA_ARGS__); x = p_ operator q_; } \
    } while (0)

#define ADD_DOUBLE(x, a, b, ...)  ARITHMETIC_DOUBLE(x, a, b, ADD, +, __VA_ARGS__)
#define SUB_DOUBLE(x, a, b, ...)  ARITHMETIC_DOUBLE(x, a, b, SUB, -, __VA_ARGS__)
#define MUL_DOUBLE(x, a, b, ...)  ARITHMETIC_DOUBLE(x, a, b, MUL, *, __VA_ARGS__)
#define DIV_DOUBLE(x, a, b, ...)  ARITHMETIC_DOUBLE(x, a, b, DIV, /, __VA_ARGS__)

/* The value of any number as a double. */
static inline double number_value(word w) { return IS_FIXNUM(w) ? (double)UNFIX(w) : flonum_value(w); }

/* Set the double d to the value of w, or else do what follows. */
#define TO_DOUBLE(d, w, ...)                                              \
    do {                                                                  \
        word w_ = (w);                                                    \
        if (LIKELY(IS_FLONUM_WORD(w_))) d = flonum_decode(w_);            \
        else if (rt_is_number(w_)) d = number_value(w_);                  \
        else __VA_ARGS__;                                                 \
    } while (0)

/* Two operands known to be fixnums. */
#define FIX_OP(x, a, b, OVERFLOWS, fail) \
    do { word r_; if (UNLIKELY(OVERFLOWS(a, b, &r_))) fail; x = r_; } while (0)

/* The only quotient of fixnums that is not one. */
#define QUOTIENT_OVERFLOWS(a, b)  ((a) == FIX(FIX_MIN) && (b) == FIX(-1))

/* Fixnums divide exactly or give a flonum. */
#define DIV(x, a, b, ...)                                                 \
    do {                                                                  \
        word a_ = (a), b_ = (b), r_;                                      \
        if (BOTH_FIXNUMS(a_, b_)) {                                       \
            if (b_ == 0 || QUOTIENT_OVERFLOWS(a_, b_)) __VA_ARGS__;           \
            if ((sword)a_ % (sword)b_ == 0) r_ = FIX((sword)a_ / (sword)b_); \
            else r_ = FLO((double)UNFIX(a_) / (double)UNFIX(b_));         \
        } else {                                                          \
            double p_, q_;                                                \
            TWO_DOUBLES(p_, q_, a_, b_, __VA_ARGS__);                     \
            r_ = FLO(p_ / q_);                                            \
        }                                                                 \
        x = r_;                                                           \
    } while (0)

/* Sets the C integer c to the result of the comparison. */
#define COMPARE(c, a, operator, b, ...)                                   \
    do {                                                                  \
        word a_ = (a), b_ = (b);                                          \
        if (BOTH_FIXNUMS(a_, b_)) c = (sword)a_ operator (sword)b_;       \
        else {                                                            \
            double p_, q_;                                                \
            TWO_DOUBLES(p_, q_, a_, b_, __VA_ARGS__);                     \
            c = p_ operator q_;                                           \
        }                                                                 \
    } while (0)

/* The same in direct functions (see below). They stop if there are no two fixnums: this makes
** them small, so that GCC inlines a few levels of recursion, and all that follows
** knows that these are fixnums. */
#define DIRECT_ARITHMETIC(x, a, b, OVERFLOWS, stop)                       \
    do {                                                                  \
        word a_ = (a), b_ = (b), r_;                                      \
        if (!BOTH_FIXNUMS(a_, b_) || UNLIKELY(OVERFLOWS(a_, b_, &r_))) stop; \
        x = r_;                                                           \
    } while (0)
#define DIRECT_ADD(x, a, b, stop)  DIRECT_ARITHMETIC(x, a, b, FIX_ADD_OVERFLOWS, stop)
#define DIRECT_SUB(x, a, b, stop)  DIRECT_ARITHMETIC(x, a, b, FIX_SUB_OVERFLOWS, stop)
#define DIRECT_MUL(x, a, b, stop)  DIRECT_ARITHMETIC(x, a, b, FIX_MUL_OVERFLOWS, stop)
#define DIRECT_DIV(x, a, b, stop)                                         \
    do { word r_ = rt_divide(a, b); if (UNLIKELY(r_ == STOPPED)) stop; x = r_; } while (0)
#define DIRECT_ARITHMETIC_DOUBLE(x, a, b, operator, stop)                 \
    do {                                                                  \
        word v_ = (a), w_ = (b);                                          \
        if (!BOTH_FLONUMS(v_, w_)) stop;                                  \
        x = flonum_decode(v_) operator flonum_decode(w_);                 \
    } while (0)
#define DIRECT_ADD_DOUBLE(x, a, b, stop)  DIRECT_ARITHMETIC_DOUBLE(x, a, b, +, stop)
#define DIRECT_SUB_DOUBLE(x, a, b, stop)  DIRECT_ARITHMETIC_DOUBLE(x, a, b, -, stop)
#define DIRECT_MUL_DOUBLE(x, a, b, stop)  DIRECT_ARITHMETIC_DOUBLE(x, a, b, *, stop)
#define DIRECT_DIV_DOUBLE(x, a, b, stop)  DIRECT_ARITHMETIC_DOUBLE(x, a, b, /, stop)
#define DIRECT_COMPARE(c, a, operator, b, stop)                           \
    do {                                                                  \
        word a_ = (a), b_ = (b);                                          \
        if (!BOTH_FIXNUMS(a_, b_)) stop;                                  \
        c = (sword)a_ operator (sword)b_;                                 \
    } while (0)
word rt_divide(word a, word b);                             /* or STOPPED */

/* What to blame when fixnum arithmetic fails: the size of the result? */
#define BLAME(op, overflow, a, b)  (BOTH_FIXNUMS(a, b) ? (overflow) : (op))


/* ---- Checked operations ---------------------------------------------------------------- */

#define FIX_QUOTIENT(a, b)    FIX((sword)(a) / (sword)(b))
#define FIX_REMAINDER(a, b)   ((word)((sword)(a) % (sword)(b)))
#define SHIFT_LEFT(a, n)      ((a) << UNFIX(n))
#define SHIFT_RIGHT(a, n)     ((word)((sword)(a) >> UNFIX(n)) & ~TAG_MASK)
#define SHIFT_OK(n)           ((n) <= FIX(60))                   /* unsigned: also rejects negative counts */
#define FLONUM_HIGH(d)        FIX(double_to_bits(d) >> 32)
#define FLONUM_LOW(d)         FIX(double_to_bits(d) & 0xFFFFFFFF)
#define MAKE_DOUBLE(h, l)     bits_to_double((word)UNFIX(h) << 32 | (word)UNFIX(l))
#define HALF_OK(n)            ((n) <= FIX(0xFFFFFFFF))
#define FITS_FIXNUM(d)        ((d) >= -1152921504606846976.0 && (d) < 1152921504606846976.0)
#define BYTE_OK(b)            ((b) <= FIX(255) && IS_FIXNUM(b))
#define BYTE_AT(s, i)         (STRING_BYTES(s)[UNFIX(i)])
#define ELEMENT_AT(v, i)      (*(__typeof__(OBJECT_FIELD(v, 1)) *)((char *)&OBJECT_FIELD(v, 1) + (i)))    /* a fixnum is a byte offset */
#ifndef __SANITIZE_THREAD__
typedef double __attribute__((may_alias)) double_in_word;   /* GCC vectorizes loops over these, not over converted words */
# define DOUBLE_ELEMENT(v, i)        (*(double_in_word *)&ELEMENT_AT(v, i))
# define SET_DOUBLE_ELEMENT(v, i, d) (DOUBLE_ELEMENT(v, i) = (d))
#else
# define DOUBLE_ELEMENT(v, i)        RECORD_DOUBLE(v, UNFIX(i))
# define SET_DOUBLE_ELEMENT(v, i, d) SET_RECORD_DOUBLE(v, UNFIX(i), d)
#endif


/* ---- Words, in low-level procedures ------------------------------------------------------------ */

/* See docs/LOWLEVEL.md. Here a and b are untagged. All arithmetic is on `word`, which is
** unsigned, so that it wraps; what depends on the sign says so. */
#define WORD_QUOTIENT(a, b)     ((word)((sword)(a) / (sword)(b)))
#define WORD_REMAINDER(a, b)    ((word)((sword)(a) % (sword)(b)))
#define WORD_SHIFT_RIGHT(a, n)  ((word)((sword)(a) >> (n)))

typedef unsigned __int128 wide;                             /* two words: products, sums of them */

/* Memory at address p. It may hold anything, whatever C thinks it is. */
typedef word   __attribute__((may_alias)) any_word;
typedef double __attribute__((may_alias)) any_double;
#ifndef __SANITIZE_THREAD__
# define SEEN(p)  (p)
#else
# define SEEN(p)  ((word)(uintptr_t)seen((word *)(uintptr_t)((p) & ~TAG_MASK)) | ((p) & TAG_MASK))      /* see FIELD */
#endif
#define WORD_AT(p)          (*(any_word *)(uintptr_t)SEEN(p))
#ifdef GENERATIONAL
# define STORE_VALUE_AT(p, v)  STORE(*(any_word *)(uintptr_t)(p), v)     /* (store-value! p v): v may be a pointer */
#endif
#define DOUBLE_AT(p)        (*(any_double *)(uintptr_t)SEEN(p))
#define BYTE_AT_ADDRESS(p)  (*(unsigned char *)(uintptr_t)SEEN(p))
typedef float __attribute__((may_alias)) any_float;
#define FLOAT_AT(p)         (*(any_float *)(uintptr_t)SEEN(p))


/* ---- What the generated file provides ---------------------------------------------------------- */

/*
** STATIC_CELLS: the C of a program for Gambit whose data is not in assembler. Its words are initialized without casts, as `cell`s; else
** they are words. Both are the same in memory. See `static-cells?' in src/backend-c.scm.
*/
typedef union cell { word w; const char *p; } cell;

/* Describes the segments: which procedure they belong to, what they save. */
struct code_info {
    __attribute__((packed, aligned(8))) segment code;      /* or gcc aligns it as it aligns functions, to 16 */
    word info;          /* #(name parameters captured position source) */
    word saved;         /* list of names of the saved variables, or #f for an entry point */
};
struct code_row {                        /* the same, as it is written with STATIC_CELLS */
    __attribute__((packed, aligned(8))) segment code;
    union cell info, saved;
};

/*
** Static data, divided by what the collector has to look at. A program has four arrays, a module has them with the
** number 0, and the library, which is divided into pieces so that the linker can drop what a program does not
** need, has them for each piece n. See docs/RUNTIME.md, "What gets into an executable".
*/
#ifdef FOR_MODULE
# define FIXED                      /* module.c puts symbols there before anybody looks */
#else
# define FIXED  const
#endif
#ifdef STATIC_CELLS
#define PIECE_DATA(n)                                                     \
    extern cell data##n[];         /* pairs and vectors from the program: it can change them, so all of them */ \
    extern cell symbols##n[];      /* only the values, the global variables */ \
    extern cell names##n[];        /* strings and numbers: nothing */    \
    extern FIXED cell info##n[];   /* descriptions of procedures, closures: nothing, as nobody can change them */ \
    BYTES(data, n); BYTES(symbols, n); BYTES(names, n); BYTES(info, n)

/*
** A word of the static data, as it is initialized. An address is written as one of bytes, without a cast, and a constant
** without one too: with casts, GCC needed 2.3 KB of memory for each word of a large program's data, and now 0.7.
** BYTES(data, 0) comes before the first of them: the names a##_B are the same arrays, as bytes. The tags are 1 and 2.
*/
#define BYTES(a, n)      extern const char a##n##_B[] __asm__(#a #n)
#define D_PAIR(n, i)     {.p = &data##n##_B[8 * (i) + 1]}
#define D_OBJECT(n, i)   {.p = &data##n##_B[8 * (i) + 2]}
#define D_SYMBOL(n, i)   {.p = &symbols##n##_B[8 * (i) + 2]}
#define D_NAME(n, i)     {.p = &names##n##_B[8 * (i) + 2]}
#define D_IPAIR(n, i)    {.p = &info##n##_B[8 * (i) + 1]}
#define D_INFO(n, i)     {.p = &info##n##_B[8 * (i) + 2]}
#define D_FALSE          {0x05u}
#define D_TRUE           {0x15u}
#define D_NIL            {0x25u}
#define D_VOID           {0x35u}
#define D_EOFVAL         {0x45u}
#define D_UNBOUND        {0x55u}
#define D_CLAUSES        {0x75u}
#else
#define PIECE_DATA(n)                                                     \
    extern word data##n[];         /* pairs and vectors from the program: it can change them, so all of them */ \
    extern word symbols##n[];      /* only the values, the global variables */ \
    extern word names##n[];        /* strings and numbers: nothing */    \
    extern FIXED word info##n[]    /* descriptions of procedures, closures: nothing, as nobody can change them */
#endif

/* Pointers to them */
#define PAIR(n, i)       ((word)(uintptr_t)&data##n[i] + TAG_PAIR)
#define OBJECT_AT(n, i)  ((word)(uintptr_t)&data##n[i] + TAG_OBJECT)
#define SYMBOL_AT(n, i)  ((word)(uintptr_t)&symbols##n[i] + TAG_OBJECT)      /* of a module itself: see SHARED_SYM */
#define NAME_AT(n, i)    ((word)(uintptr_t)&names##n[i] + TAG_OBJECT)
#define INFO_PAIR(n, i)  ((word)(uintptr_t)&info##n[i] + TAG_PAIR)
#define INFO_AT(n, i)    ((word)(uintptr_t)&info##n[i] + TAG_OBJECT)

/*
** The runtime needs all pairs and vectors, all symbols, all rows of the code table, and the first values of variables. These are in
** sections of the object file, one for each table, and the linker puts a table together from what it keeps: it runs
** from __start_NAME to __stop_NAME. With `unique', arrays in one C file can be kept or dropped one by one. (There is
** no other way to say this to GCC than in the name of the section; the rest of its line becomes a comment.)
*/
#if defined(DIVIDED) && !defined(__clang__) && !defined(NO_UNIQUE_SECTIONS)    /* binutils before 2.35 has no `unique' */
# define IN_TABLE(name, n)  __attribute__((aligned(8), section(name ",\"aw\",%progbits,unique," #n "\n#")))
#else
# define IN_TABLE(name, n)  __attribute__((aligned(8), section(name)))
#endif
#ifdef STATIC_CELLS
#define SYMBOLS(n)       IN_TABLE("tower_symbols", n) cell symbols##n[]
#define NAMES(n)         cell names##n[]
#define INFO(n)          FIXED cell info##n[]
#ifdef FOR_MODULE                   /* module.c knows where they are */
# define DATA(n)         cell data##n[]
# define SYMBOLS(n)      cell symbols##n[]
# define ROWS(n)         const struct code_row rows##n[]
#else
# define DATA(n)         IN_TABLE("tower_data", n) cell data##n[]
# define SYMBOLS(n)      IN_TABLE("tower_symbols", n) cell symbols##n[]
# define ROWS(n)         REFER_TO(".Lrows" #n); \
    static __attribute__((used)) IN_TABLE("tower_code", n) const struct code_row rows##n[] __asm__(".Lrows" #n)
#endif
#else
#define SYMBOLS(n)       IN_TABLE("tower_symbols", n) word symbols##n[]
#define NAMES(n)         word names##n[]
#define INFO(n)          FIXED word info##n[]
#ifdef FOR_MODULE                   /* module.c knows where they are */
# define DATA(n)         word data##n[]
# define SYMBOLS(n)      word symbols##n[]
# define ROWS(n)         const struct code_info rows##n[]
#else
# define DATA(n)         IN_TABLE("tower_data", n) word data##n[]
# define SYMBOLS(n)      IN_TABLE("tower_symbols", n) word symbols##n[]
# define ROWS(n)         REFER_TO(".Lrows" #n); \
    static __attribute__((used)) IN_TABLE("tower_code", n) const struct code_info rows##n[] __asm__(".Lrows" #n)
#endif
#endif

struct binding { word symbol, value; };
_Static_assert(sizeof(struct code_info) == 3 * sizeof(word) && sizeof(struct binding) == 2 * sizeof(word), "as ROWS_ASM and BINDINGS_ASM have them");
#define BINDINGS(n)      REFER_TO(".Lbindings" #n);                        \
    static __attribute__((used)) IN_TABLE("tower_bindings", n) struct binding bindings##n[] __asm__(".Lbindings" #n)

/* All that in assembler, for whole programs: GCC takes the text as it is, instead of 250,000 C expressions of our compiler. The words come
** as "... .quad 0x25,data1+17\n". A pointer has its tag in it, and s_x is the place of the symbol x: see PLACE_IS. */
#define WORDS_ASM(section, label, ...)                                    \
    __asm__(".pushsection " section ",\"aw\",%progbits\n.balign 8\n" label ":\n" __VA_ARGS__ ".popsection")
#define ARRAY_ASM(section, name, ...)  WORDS_ASM(section, ".globl " #name "\n.hidden " #name "\n" #name, __VA_ARGS__)
#define DATA_ASM(n, ...)      ARRAY_ASM("tower_data", data##n, __VA_ARGS__)
#define SYMBOLS_ASM(n, ...)   ARRAY_ASM("tower_symbols", symbols##n, __VA_ARGS__)
#define NAMES_ASM(n, ...)     ARRAY_ASM(".data", names##n, __VA_ARGS__)
#define INFO_ASM(n, ...)      ARRAY_ASM(".data.rel.ro", info##n, __VA_ARGS__)
#define ROWS_ASM(n, ...)      REFER_TO(".Lrows" #n); WORDS_ASM("tower_code", ".Lrows" #n, __VA_ARGS__)
/* "PLACE_IS s_x,symbols1+96\n", as PLACE_IS below */
#define PLACES_ASM(...)                                                   \
    __asm__(".macro PLACE_IS name, place\n.globl \\name\n.hidden \\name\n.set \\name, \\place\n.endm\n" __VA_ARGS__)
#define BINDINGS_ASM(n, ...)  REFER_TO(".Lbindings" #n); WORDS_ASM("tower_bindings", ".Lbindings" #n, __VA_ARGS__)

/* Without this code, the linker may drop what has that name; with it, not. This makes a relocation, which has
** no other effect. If there is no such thing, nothing happens: `tower run' has the whole library, which a module
** cannot see. */
#ifdef DIVIDED
# ifdef __clang__    /* clang 14 drops the name of a .reloc, and keeps nothing, if the file does not mention it otherwise */
#  define KEEP(name)       __asm__(".globl " #name); REFER_TO(#name)
# else
#  define KEEP(name)       REFER_TO(#name)
# endif
#else
# define KEEP(name)        __asm__(".weak " #name); REFER_TO(#name)
# define PIECE_SECTION(n)  ".text"
#endif
#define REFER_TO(name)                                                    \
    __asm__(".pushsection " PIECE_SECTION(PIECE) ",\"ax\",%progbits\n.reloc ., BFD_RELOC_NONE, " name "\n.popsection")
/* For the piece of a procedure of the runtime: after its relocations (1), as gold wants none at the end of a section. */
#define LABEL(name)                                                       \
    __asm__(".pushsection " PIECE_SECTION(PIECE) ",1,\"ax\",%progbits\n.globl " #name "\n" #name ": .byte 0\n.popsection")
/* For code that finds variables by names that it computes: KEEP(everything). */
#ifdef __clang__
# define EVERYTHING_GLOBL  ".globl \\name\n"
#else
# define EVERYTHING_GLOBL  ""
#endif
#define EVERYTHING(...)                                                   \
    __asm__(".pushsection .rodata.everything,\"a\",%progbits\n.globl everything\neverything: .byte 0\n" \
            ".irp name, " #__VA_ARGS__ "\n" EVERYTHING_GLOBL ".reloc everything, BFD_RELOC_NONE, \\name\n.endr\n.popsection")

/* The code has names for the places in the static data that it uses: k_f_1 for the first constant of f, s_x for
** a symbol. They are external, and the part with the data says where they are, with PLACE_IS: so the other parts do
** not depend on where in the data something is, and are compiled again only if they change themselves. */
#define PLACE(name)       extern word name[]
#define PLACE_IS(name, array, i)                                          \
    __asm__(".globl " #name "\n.hidden " #name "\n.set " #name ", " #array " + 8 * " #i)
#define PAIR_IN(name)     ((word)(uintptr_t)(name) + TAG_PAIR)
#define OBJECT_IN(name)   ((word)(uintptr_t)(name) + TAG_OBJECT)
/* A symbol, the one with a place s_x of its own, and the global variable of that name. Those that a module shares
** with the running program are found when it is linked, and then s_x is where it says so. (Only as an operand of ##
** is x left alone if some header defines a macro of that name.) */
#define SYM(x)            OBJECT_IN(s_##x)
#define SHARED_SYM(x)     (*s_##x)
#define GLOBAL(x)         SYMBOL_VALUE(OBJECT_IN(s_##x))
#define SHARED_GLOBAL(x)  SYMBOL_VALUE(*s_##x)

#ifdef GENERATIONAL                 /* so that no linker puts a program and the runtime for another collector together */
# define f__main  f__main_generational
#endif
DECLARE(f__main);

/* The same for a module: see module.c. */
struct module {
    word *data;     long data_size;         /* pairs and vectors */
    word *own;      long own_size;          /* its own symbols */
    word *info;     long info_size;
    word *symbols;  long symbols_size;      /* those that it mentions */
    const struct code_info *code;  long code_size;
    segment main;
    int *first_host_type, host_types;       /* see number_host_objects */
    int *first_host_export, host_exports;
    struct module *next;
};
#ifdef STATIC_CELLS
#define MODULE(name, ...)                                                 \
    __attribute__((visibility("default"))) struct module name = {         \
        &data0->w, sizeof data0 / sizeof data0[0], (word *)symbols0, sizeof symbols0 / sizeof symbols0[0] - 1, \
        (word *)info0, sizeof info0 / sizeof info0[0], (word *)symbols, sizeof symbols / sizeof symbols[0] - 1, \
        (const struct code_info *)rows0, sizeof rows0 / sizeof rows0[0], f__main __VA_OPT__(,) __VA_ARGS__ }
#else
#define MODULE(name, ...)                                                 \
    __attribute__((visibility("default"))) struct module name = {         \
        data0, sizeof data0 / sizeof data0[0], symbols0, sizeof symbols0 / sizeof symbols0[0] - 1, info0, sizeof info0 / sizeof info0[0], symbols, sizeof symbols / sizeof symbols[0] - 1, \
        rows0, sizeof rows0 / sizeof rows0[0], f__main __VA_OPT__(,) __VA_ARGS__ }
#endif

/* A program and the modules it uses, in the order in which they run. The name says for which collector they are: module.c looks for it, and
** other names of modules end in _generational (src/backend-c.scm), so that the linker refuses to mix them. */
#ifdef GENERATIONAL
# define linked_modules  linked_modules_generational
# define OTHER_MODULES   "linked_modules"
#else
# define OTHER_MODULES   "linked_modules_generational"
#endif
#define LINKED_MODULES(...)                                               \
    __attribute__((visibility("default"))) struct module *const linked_modules[] = { __VA_ARGS__, 0 }

#endif
