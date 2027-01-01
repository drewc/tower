/*
** runtime.h - what the parts of the runtime share
** ===============================================
**
**     heap.c      blocks, regions, garbage collection, stopping the world
**     control.c   retry, call/cc, returning into the heap, apply
**     scheduler.c green threads, processors
**     inspect.c   for debuggers: what is in a closure, in a stack
**     poll.c      threads waiting for files
**     module.c    adding compiled code to a running program
**     replay.c    record a run, and do the same again; does nothing without -DREPLAY
**     host.c      host calls that block or call back, host values
**     system.c    strings, symbols, input/output, start-up
**
** Rules for everybody:
**
**  - Memory only moves in `enter_runtime` (heap.c). Before calling it, every
**    live value must be on the stack or in a host_call (hostcall.h).
**  - Between entering and leaving a `blocking` section (heap.c), a processor
**    counts as stopped: it must not touch the heap at all.
*/
#ifndef RUNTIME_H
#define RUNTIME_H

#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#define TESTS_DO_NOT_COUNT                              /* see vm.h, REPLAY */
#include "vm.h"
#include "hostcall.h"
#include "replay.h"

/* ---- Heap ---- */

#ifndef BLOCK_BYTES                                     /* tests make it small, to collect often */
#define BLOCK_BYTES   ((size_t)1 << 20)                 /* a power of two */
#endif
#define BLOCK_WORDS   (BLOCK_BYTES / sizeof(word))
#define MAX_C_STACK   ((size_t)8 << 20)                 /* what we use of one: see TRY_DIRECT in vm.h */
#define LARGE_WORDS   (BLOCK_WORDS / 8)                 /* objects from this size on get blocks of their own */

void  heap_init(void);
void  start_processor(struct processor *P);             /* called by its OS thread; gives it a region */
void  interrupt(struct processor *P);                   /* make its next space test fail */
void  look_again(struct processor *P);                  /* after enter_runtime or end_blocking, unless SERVE_SIGNALS follows */

/* Make sure `words` can be allocated beyond the reserve, collect garbage if
** needed, let other processors stop us. Uses P->sp and P->hp. */
void  enter_runtime(struct processor *P, size_t words);

int   room_for(struct processor *P, size_t words);      /* see ALLOCATE in system.c */
word *allocate_large(struct processor *P, size_t words);  /* may be called after enter_runtime; never moves anything */

void  begin_blocking(struct processor *P);
void  end_blocking(struct processor *P);
int   never_moves(word object);                         /* static, or large */
void  let_collect(struct processor *P);                 /* wait here if somebody wants to collect garbage */

size_t bytes_allocated(word *hp);                       /* so far, by all; hp: where our processor is now */
word  collecting_ns(void);
size_t heap_in_use(void);                              /* bytes, in whole blocks */
size_t collection_count(void);                          /* so far */

void  add_root(word *place);                            /* a C variable holding a value */

#define PATH_BYTES 4096
int   c_path(word string, char path[PATH_BYTES]);       /* 0, or -errno if it cannot name a file */

#define MAX_PROCESSORS 256
extern struct processor *processors[MAX_PROCESSORS];
extern int processor_count;
extern void (*visit_scheduler_roots)(void (*visit)(word *));

/* ---- Control ---- */

DECLARE(rt_underflow);
DECLARE(rt_restart);
DECLARE(rt_return_again);
DECLARE(rt_schedule);
DECLARE(rt_schedule_again);
DECLARE(rt_serve_signals);
DECLARE(rt_yield);
void  push_underflow(struct processor *P, word continuation, size_t offset);
word  capture(struct processor *P);                     /* turn the stack into a continuation */

/* The size of the frame of rt_restart at p: with what the segment had on the stack before (PUSH in vm.h). */
static inline size_t restart_words(const word *p, const word *end)
{
    size_t n = 4 + UNFIX(p[2]);
    while (p + n < end && TAG_OF(p[n]) != TAG_CODE) n++;
    return n;
}

#define SAVE_REGISTERS()   (vm.sp = sp, vm.hp = hp)
#ifdef CHECK_HEAP                                       /* a new region: the last test means nothing here */
# define LOAD_REGISTERS()  (sp = vm.sp, hp = vm.hp, vm.untouched = 0)
#else
# define LOAD_REGISTERS()  (sp = vm.sp, hp = vm.hp)
#endif

/* ---- Scheduler, for poll.c ---- */

int   interruption_pending(struct processor *P);        /* does another thread want to interrupt the one on P? */
int   signals_pending(void);                            /* has something happened that nobody has served? */
void  start_scheduler(void);                            /* if that has not been done */
void  lock_scheduler(void);
void  unlock_scheduler(void);
/* The next four need the lock */
void  make_ready(word thread);                          /* and once the lock is released, wake_somebody */
void  sleep_until(word when, word thread, int fd);      /* fd: the file it waits for as well, or -1 */
int   cancel_sleep(word thread);                        /* was it asleep? */
int   stop_waiting(int fd, word thread);                /* was it waiting for fd? */
int   file_ready(int fd, word thread);                  /* is there what it waits for? */
int   wake_somebody(void);

int   threads_poll(void);                               /* how many threads wait for files? */
void  start_polling(void);
int   poll_files(word until);                           /* wait for some; how many are ready? */
void  poll_alarm(int on);                               /* poll_files shall return */
void  poll_wake(int n);                                 /* make ready the threads that wait for these n files */
void  poll_now(void);                                   /* the same, if there are any now */
int   tick_wait(word until, int files);
void  wake_ticker(void);
int   poll_close(int fd);                               /* and wake those who wait for it */
void  visit_waiters(void (*visit)(word *));

/* ---- Modules ---- */

void  visit_module_values(void (*visit)(word *));        /* the global variables */
void  add_constants(word *start, word *end);             /* pairs and vectors of the program that are not in the heap */
void  written_to(int signal, siginfo_t *info, void *context);     /* heap.c: what handles SIGSEGV, perhaps; and what does if it is none of ours */
extern struct sigaction segv_action;
/* The tables that the linker makes from IN_TABLE in vm.h. There may be no bindings. */
#define TABLE_OF(type, name)  extern type __start_##name[] __attribute__((weak, visibility("hidden"))), \
                                          __stop_##name[] __attribute__((weak, visibility("hidden")))
TABLE_OF(word, tower_data);
TABLE_OF(word, tower_symbols);
TABLE_OF(const struct code_info, tower_code);
TABLE_OF(struct binding, tower_bindings);

const struct code_info *find_module_code(word code);
DECLARE(rt_end);
void remove_directories(void);                              /* those of %temporary-directory; also in a signal handler */

/* ---- System ---- */

word  clock_ns(void);
word  about_now(void);
void  print_statistics(void);                           /* about the collector; at exit if TOWER_STATS is set */

word  intern_static(word symbol);       /* the symbol with the same name; this one from now on, if there was none */
word  intern(const char *bytes, size_t length, struct processor *P);     /* may allocate, within the reserve or in malloc memory */
_Noreturn void fatal(const char *message);
#define NO_MEMORY  "out of memory (the limit is TOWER_MEMORY, in MB)"

/* Low-level procedures of the library, in every program: see lib/low.scm. */
word  p_hash_bytes(word bytes, word n);
word  p_find_symbol(word table, word mask, word name, word n, word hash);     /* the address of its place */

/* Where the library has the fields of records that we use. tests/compiler/records.py compares
** this with its definitions: record_field = position. */
enum {
    thread_resume = 1, thread_slot = 2, thread_pending = 7, thread_waits_for = 8, thread_more = 9,
    self_base = 4, self_rank = 5, self_boost = 6, self_quantum = 7, self_lent = 8,
    mutex_state = 1,
    output_port_fd = 2, output_port_buffer = 3, output_port_fill = 4, output_port_mutex = 5,
};

/* For loops waiting for another processor. */
#if defined(__x86_64__)
# define PAUSE()  __builtin_ia32_pause()
#else
# define PAUSE()  __asm__ volatile("" ::: "memory")
#endif

/* A continuation: a header, the dynamic state, then stack words. */
#define STACK_IMAGE(k)    ((word *)&OBJECT_FIELD(k, 2))
#define IMAGE_WORDS(k)    (COUNT_OF(k) - 1)

DECLARE(rt_continue);
DECLARE(rt_leave);
DECLARE(rt_mark);
#define EXIT_PLACE(k)  CLOSURE_VAR(k, 4)                  /* the description of the procedure that made an exit, or #f */
DECLARE(rt_after_trap);

#define UNDERFLOW_WORDS  3                              /* size of an underflow frame */

#endif
