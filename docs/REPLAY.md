# Checking and replaying concurrent programs

**Language: all.** The examples are in the core language. `tower record` and `replay` work for any program; for checks under all schedules, Scheme programs import the extension `(tower schedules)`. [Which language?](LANGUAGES.md)

Stress tests find a race if it happens. Two other ways are described here:

- **Exploration** (`tower explore`): run a small program under *all* schedules of its threads, one after the other,
  and show the first one that goes wrong, step by step.
- **Replay** (`tower record`, `tower replay`): write down what was not deterministic in a run of an ordinary program, and do
  exactly the same run again, in the debugger, also backwards.

## 1. Exploration

    (check-schedules
      (lambda ()
        (let* ((count 0) (work (lambda () (set! count (+ count 1)))) (t (spawn work)))
          (work) (thread-join t) count))
      'expect (lambda (n) (= n 2)))

    $ bin/tower explore --core count.scm
    BAD SCHEDULE, found in run 8 (0 ms): wrong result: 1
      main:
        sets thread 1.resume: #f -> <procedure start>   (%spawn, lib/threads.scm)
        reads count: 0   (work, count.scm:4)
      a processor for thread 1:
        sets thread 1.resume: <procedure start> -> #f   (count.scm:4)
        runs thread 1   (count.scm:4)
      thread 1:
        looks whether to interrupt thread 1: no   (count.scm:4)
        reads count: 0   (work, count.scm:4)
        sets count: 0 -> 1   (work, count.scm:4)
        ...
      main:
        sets count: 1   (count.scm:4)
        ...
    to repeat it: 'schedule '((0 3) (1 17) (0 15))

(This is `tests/schedules/count.scm`; `make check` compares the report.)

A schedule is bad if the result is not as expected, if a thread ends with an error, if at the end somebody still waits (a
deadlock or a lost wake-up), if a thread waits in a loop for something that never comes, or if the runtime notices that a
thread was made ready twice. R7RS programs get it from `(import (tower schedules))`, a library that exists only under `tower explore`. The options are listed in `lib/explore.scm`. `check-schedules` returns `#t`, or a string that
says what went wrong.

The procedure must create everything that it changes, and must do the same thing each time except for the schedule. If it
does not, that is noticed in most cases, and reported.

### What a step is

The real library and the real C of `scheduler.c` run, not a model of them. They are compiled in another way:

- `src/steps.scm` announces accesses to shared data: `(%step operation object field old)` is called before each. In
  `lib/threads.scm` and `lib/interrupt.scm` these are the fields of records and `%record-cas!`. In the program itself they are
  also the elements of vectors, global variables that are assigned, and local variables that are assigned and captured.
  Changes of the dynamic state and `%hold!` are steps too: nobody else sees them, but an interruption just before or after
  makes a difference. (Until they were, no schedule could show that a second error skips the clean-up of `with-mutex`.)
- `runtime/c/explore.h` does the same for C. `STEP` works like the test for space at the start of a segment: it saves the
  arguments in a frame, calls the explorer, and starts the segment again later. `NEXT_STEP` cuts a segment in two, so that
  something can happen between reading `resume` and swapping it. Without `-DEXPLORE` all of this expands to nothing.

There is one OS thread. The explorer (`lib/explore.scm`, in the language itself) is called before each step, on the stack of
whoever makes it. It captures that stack, which costs nothing, and jumps into another one.

### What happens inside a primitive

The things that are explored are not threads but processors. After `%suspend` has saved the stack of a thread, a
second processor can run it while the first is still on its way to `%schedule`. Several of our races were of this
kind. So the unit is a *context*: a processor with the thread it runs, which is no more when it gets to `%schedule`.
For each thread that is made ready there is a new context, whose first steps are those of `rt_schedule` after it has
found that thread. A thread in transition thus has two contexts, "main, on the way out" and "a processor for main".

This also removes blocking from the picture: a thread that waits is a context that has ended, and `%ready!` creates one.
Nothing is ever "disabled", with one exception below, which keeps the search simple. As there is a processor for every ready
thread, all that a smaller number of processors can do is included: a thread that waits in a queue is a context that is not
chosen for a while. What is lost is the order of the queue, which is no promise anyway.

Other events:

- **Interruptions.** A thread may notice what is in its `pending` field at any space test, so each step of a running
  thread with something pending has two alternatives: to notice it, or not yet. We count on it only if `%poke` or the
  thread's own look at the field has asked for a test to fail: then it notices before it waits. Every step of a
  thread therefore *reads* `pending`, as far as dependence is concerned. A processor says that it runs a thread, then looks
  at `pending`; `thread-interrupt!` writes `pending`, then looks who runs. These are four steps, tried in all orders.
- **Held back.** Between `%hold!` and `%let-go!`, and while others may already run the thread, there are no interruptions. If
  one is asked for meanwhile, the worst is assumed: a space test has failed in vain, and only `%let-go!` can bring it back.
  To wait, or to end, with a section still open is reported.
- **Signals.** With `'signal f`, any thread that runs may call `(f)` at any step, once.
- **Time slices** can end anywhere, but to those who do not hold interruptions back that only means that they go on later.
  With `'ticks n`, up to n times a thread goes back to the queue at any step, so that this is checked too.
- **Time.** `%clock` gives a time that moves only when a timer ends. The timer of a sleeping thread is a context of
  its own, so it may end at once, or after everything else. Timers can end in any order: a real thread can always be
  woken late.
- **Loops that wait** (`%spin`) would make schedules without end. Such a loop goes on only when another
  context has changed something that it has looked at since it was there the last time. If that never happens, it is an error.
- **`%any`**, the operation that `select` tries first, is a choice: all are tried.

### Not all of them: the reduction

Two steps depend on each other if they are about the same place and one changes it. Schedules that differ only in the order
of independent steps end in the same state. We use the *source sets* of Abdulla, Aronis, Jonsson and Sagonas (POPL 2014)
with sleep sets: run once; for any two dependent steps that nothing else orders, go back to the first and try somebody who
can bring the other one forward. All that is kept between runs is the current path of the tree, some hundred nodes. Each
run starts from the beginning, since undoing changes would be harder than repeating some fifty microseconds of work.

Which steps happened before which others is known from vector clocks, of one entry per context.

Schedules with few preemptions come first: 0, then 1, then 2, then without a limit, as most bugs need one or two
(Musuvathi and Qadeer, PLDI 2007), and their traces are the easiest to read. With a limit, sleep sets are not used,
and for each race we also go back to the last place where switching was free (Coons, Musuvathi, McKinley, OOPSLA
2013). If a limit has excluded nothing, that was all.

That nothing is lost is tested in `tests/schedules/reduction.scm`: random programs are run under really all schedules and
then with the reduction. The sets of possible results must be equal.

### What is not covered

- **Weak memory.** Steps happen one after the other, in one order for all. A real processor may delay a store beyond a later
  load, also on x86. A bug that needs this is not found.
- **Below the steps.** The queues of the processors, stealing, going to sleep and waking up (`idle_lock`,
  `wake_somebody`), `poll.c` and the collector are not explored: `%ready!` puts the thread in a bag. A lost wake-up of
  an OS *processor* is not found; that of a thread is.
- **The rest of the library** (output, hash tables...) runs as a single step, and lists are taken as immutable: if a
  program shares a table without a mutex, or uses `set-car!` on shared data, nothing is said.
- **Low-level procedures** ([LOWLEVEL.md](LOWLEVEL.md)) are a part of the step before them: what they do to shared data is not seen.
- **Places without a space test.** We may interrupt a thread at every step, a compiled program only at a test. So a report
  could show something that this compiler's code never does; but no code should rely on that.
- Threads that wait for files, idle processors (one of which watches the files), callbacks from C, threads that are
  `%busy` with a port, and the report of a deadlock by the runtime.
- A loop without any step runs for ever; if it allocates, it ends at 512 MB, the limit of the heap in this mode.

### Alternatives

- *A model of the scheduler, written in the language.* No change of the C code, but it checks the model. The first two
  bugs in the table below are two lines of C.
- *Switching anywhere, on real OS threads,* by a debugger or with random delays: finds races below our steps, but every
  run costs milliseconds instead of microseconds, and there is no end that proves something.
- *Undoing changes instead of starting again.* Saves work for long programs; ours have fifty steps.
- *Remembering states already seen* (instead of the order of steps): needs a hash of everything reachable, stacks included.

### Results

`tests/schedules/operations.scm` calls each operation of the two files from two or three threads.
`tests/schedules/run.sh` runs it in `make check` (300 schedules for each check; 55 s of CPU time with everything that
follows), then puts old bugs back into a copy of the source and looks if they are found: those of `scheduler.c`. `make
explore` does the same with 100000 schedules for each check, 1000 random programs and all of these bugs. That took
74 minutes of CPU time, 92 minutes on a busy machine (at 0435301): 29 of the 58 checks ended with all schedules
done, the others stopped at 100000; nothing new was found, and all of the bugs below were:

| bug put back | file | found in run | after |
|---|---|---|---|
| a request that came while the thread was `leaving` is forgotten (*) | scheduler.c | 55 | 10 ms |
| a thread that is woken does not look at `pending` | scheduler.c | 1 | 165 ms |
| the time slice of a thread that is `leaving` can end | scheduler.c | 140 | 23 ms |
| a thread that waits does not look at `pending` | threads.scm | 13 | 2 ms |
| `select` starts its timer before its stack is saved | threads.scm | 23 | 2 ms |
| `select` leaves an offer made after the choice | threads.scm | 8 | < 1 ms |
| a new thread can be interrupted before it has its handlers | threads.scm | 1 | < 1 ms |
| `wait-in!` releases the mutex twice (*) | threads.scm | 34 | 7 ms |
| an interruption overwrites a value that was just given (*) | interrupt.scm | 19 | 1 ms |
| an error ends a thread that has taken another out of a queue (*) | threads.scm | 1097 | 290 ms |
| a second error for a thread reaches the program (*) | threads.scm | 75 | 10 ms |
| a second error skips a clean-up that has not begun | errors.scm | 2016 | 563 ms |
| a second error ends a clean-up that has begun | interrupt.scm | 101 | 35 ms |

The last two came later, with `tests/schedules/cleanup.scm`; there, `dynamic-wind` of R7RS is explored as a part of a core program. The
bug itself was known. On 16 cores it left 74 of 20000 mutexes locked. The time is that of the search, on a busy machine; to compile the test takes much longer. Most checks were written knowing
these bugs, so this shows that such bugs are found, not that all are.

(*) These were in the library when we began to explore the new `thread-interrupt!`, and the stress tests had not found them:

- The forgotten request and the overwritten value were seen in the code, and shown with an ordinary program. The
  exploration then found both without help.
- That `wait-in!` releases the mutex twice was found by the exploration. It was not tried with real processors.
- An error that ended a sender, just after it had taken a receiver out of the queue, left the receiver asleep forever.
  Suspected from the code, found by the exploration. With real processors: 3 of 20000 times on 16 cores, never on 1, 2 or 4.
  This led to `%hold!` and `%let-go!`, see RUNTIME.md.
- A second error for a thread whose handler was running ended the whole program. Found by the exploration, while looking
  for something else; easy to show with real processors.

A sixth one is out of its reach, and was seen in the code: an interruption that came during a blocking host call was
forgotten. And our first correction of the second error broke `dynamic-wind` of R7RS threads, which the tests of
R7RS found: the exploration only knows what a check asks for.

`tests/schedules/channels.scm` does not depend on what we thought of: random programs of 2 or 3 threads that send, receive,
select and close are compared with a small model of channels in which each operation happens at once. 440 programs gave no
result that the model does not allow; 269 of them were run under all schedules, the others under the first 2000. (That was
before `%hold!`; `make check` runs 25 programs with the library as it is.)

## 2. Recording, replaying, going back

    tower record prog.scm arg ...        run on one processor; writes prog.replay
    tower replay prog.replay             exactly the same run again
    tower debug --replay prog.replay     the same, and look at any time of it

    $ tower debug --replay back.replay
    error: cannot share 1 0
      0 in share (back.scm:21): x = 1, divisor = 0
    1> ,when divisor                      where did it get this value?
    1> ,back 2                            two steps earlier
    1> ,when (cart-total cart)            the last write to this field, long ago
    (cart-total cart) is still 4 here; it changes right after this:
    at time 38
      0 in add-item! (back.scm:6): cart = #<cart items: (pear apple) total: 4>, name = plum
    1> ,go                                on to the error again

### The idea

**A run has an exact clock.** Compiled code tests for space on entry to procedures and in
loops (RUNTIME.md). With `-DREPLAY`, each test that passes also decrements `vm.fuel`: one
instruction. The number of tests passed is the *time*. It names a point of the run exactly, and
does not depend on where objects are or when the collector runs: the runtime's own tests, whose
number does, are not counted, and a test repeated after a collection counts once. For the last, tests at
the start of a segment made only for a loop or a join do not count: the program gets there by a `goto`, without
that test, or by a restart. The compiler calls them `LABEL_POLL` in this build (`--replay-build`).

For the same reason, a call always returns to a segment that tests, or always to one that does not. Otherwise a segment that is returned to may leave its test out if the one before it has left enough space
(`credit` in src/cut.scm), which depends on the way that led to the call. But a run that is observed goes other ways: where it stops in a loop, it goes on in the loop's own segment. With one test more or less, all
times after it would be wrong, and `,when` would show another moment. In this build no segment counts on what another has left, and the compiler stops if a call has two segments to return to.

**So no loop may depend on an address.** The table of `write`, `equal?` and the expander, and those of SRFI 69, have addresses as keys (`lib/r7rs/data.scm`), and how long one
searches in it differs from run to run. Search and new index are low-level procedures, which have no tests; keys stay in the order of insertion.
One case is left: a key of an `equal?` table that is a list or vector with a record or procedure *inside*, and a collection at another time than in the recording
(another `TOWER_MEMORY`): then the new index takes counted steps, and the replay says that it is not the same run.

**No direct functions** ([DIRECT.md](DIRECT.md)): how deep they go before they stop depends on the heap and the C
stack, and the segment that starts again would make its tests twice. So this build, and that for exploration, is
compiled without them, and a program that gains from them (`fib`) loses that when it is recorded. Nor are there leaves (also there): when one stops, the turns
of its loops are made again.

**Interruptions come at a test that counts.** `thread-interrupt!`, and `%let-go!` if something came while
interruptions were held back, take the fuel away, as a control-C does. An ordinary build makes the next test for
*space* fail instead, but which one that is may depend on the heap.

**A time slice is a number of tests**, not 5 ms. There is one processor, no ticker, and no OS thread
that waits for files: the processor itself calls `poll` between slices, and when all threads wait.

So everything a program does not determine is the result of a system call made at a time that it
does determine. The log is the sequence of these results, and nothing about thread switches, which
follow. Each event has the time since the one before, so that a replay notices at once if it is not the
same run; output is not kept, but a checksum of it is. Things that may happen but mostly do
not (a file is ready, a sleeper is due) are logged only when they happen, with the number of the
place. Three things come at an arbitrary time, and the log says at which: a control-C, the error that there is
too little memory, and the end of a program that such errors did not help. A collection notices the last two, and
a replay may collect at other tests; so there the collector has no say, and `TOWER_MEMORY` may be larger than it was. (Only
what takes twice the limit ends a replay by itself.)

**Another seed, another run.** The lengths of the slices are pseudo-random, from 2^10 to 2^20
tests. The seed is in the log; `-s seed` chooses it. The same seed and the same input give the same run: trying
seeds is a cheap way to look for races (`check-schedules` is the thorough one).

**Going back is going forward again.** As there is a single OS thread, `fork` copies everything, mutable data
included, and costs only the pages that change afterwards. While replaying, the debugger
leaves copies of the process behind, at most 14, at equal distances which double when there are too many (or when
they could keep more than 512 MB). To go to a time, the last copy before it makes a copy of itself,
which runs forward. The process in which you look around is thrown away: what you do there does not
disturb the run. Output that was shown is not shown again.

**Where did it get this value?** Run again, and look at each test (first at the last 2 million
of them, then 8 times as many, then from the copy before).

- *A variable*: an activation of a procedure is known by its thread, its procedure, and the amount of
  stack below it. We stop at the first test at which the variable had its present value in it.
- *A field of a record, an element of a vector, car, cdr, a global variable*: we stop at the last test
  before the write. Objects move, but runs from the same copy are the same down to the addresses.
  So a first run notes what the collector does to all objects of the same size; from there we know
  backwards where the object was, and a second run watches it.

This needs regions to end, and collections to happen, at the same tests, although looking pushes frames: an event that is
not about space never enters the collector. Each test notes whether there was enough space (`vm.enough`), as this cannot be found out
afterwards: the test may have popped words that are back by then.

### Commands of the debugger

The levels, frames and expressions are those of `tower debug` ([DEBUGGING.md](DEBUGGING.md)). But there are no breakpoints or
traces: they would be another run, and `tower debug` compiles calls in another way, while this must be the code that was
recorded.

`,go` to the error or the end; `,back n`, `,step n` in steps (tests in code of the program, not of
the library); `,to time`; `,when x`, `,when (point-x p)`, `(vector-ref v i)`, `(car l)`, `(cdr l)`.
All others as in the REPL. The debugger also stops where the program ends, or was interrupted: a loop
without end can be recorded, stopped with control-C, and looked at backwards.

### Rejected

- *Recording at which instruction a thread was interrupted*, as rr does, needs performance counters. Our clock
  is a counter in software; only the build that records pays for it.
- *Recording the order of thread switches*: with slices counted in tests there is nothing to record.
- *Identifying places by allocation pointer and stack pointer*, for free: loops that do neither look the
  same each time around, and it would forbid any difference in the heap.
- *Checkpoints inside of the language* (captured stacks): mutable data would need a log of all writes.
- *Counting in all builds*: one instruction in each loop.

### What is not covered

- Results of `define-host` functions are not recorded: they are called again. That is right for pure ones,
  wrong for those that ask the system.
- When replaying, files and directories are not touched, and other programs (`run-program`, `program-output`) are not run: all
  answers of the system, the output that `program-output` returns and the status come from the log. What a program
  started by `run-program` wrote to our terminal by itself is not shown again.
- Programs compiled to an executable. Only `tower record`, of programs in Scheme and in the core language.
- The program and compiler must be the same: the log has a checksum of the C code, and refuses another.
- Reads of a file that block without being announced (`poll` says a file on disk is always ready) stop all threads.
- `,when` for a variable captured by a closure finds where the frame got it, not where the closure was made. If the
  variable is also assigned, it finds the assignment. Writes of an equal value are not noticed.
- `,when` finds the test before the write, not the line.
- A recording that is killed (SIGKILL, no memory) has a log up to its last system call. The replay gets there, says that
  the log ends, and the debugger goes back from there (tried by hand).

### Measured

CPU time in seconds of a whole run without the C compiler and without the time for an empty program,
the least of 2 or 3 interleaved runs, on a machine with a load of about 50 on 16 cores, so
the second digit means little. *run* is `tower run` with `TOWER_CORES=1`.

| program      | run  | record | replay | record / run | log, bytes |
|--------------|-----:|-------:|-------:|-------------:|-----------:|
| fib          | 4.75 | 5.32   | 5.33   | 1.12 | 143 |
| binary-trees | 0.48 | 0.57   | 0.59   | 1.18 | 153 |
| sieve        | 0.76 | 0.88   | 0.88   | 1.15 | 144 |
| nqueens      | 2.72 | 2.99   | 2.97   | 1.10 | 148 |
| quicksort    | 1.75 | 1.84   | 1.80   | 1.05 | 149 |
| word-count   | 3.88 | 4.19   | 4.31   | 1.08 | 148 |
| sha256       | 2.70 | 2.78   | 2.78   | 1.03 | 147 |

This compares one processor with one: a program that uses 16 loses the other 15 when it is recorded. An empty program
has a log of about 50 bytes; the test with threads, timeouts and the clock (`tests/replay/threads.scm`), about 400.

Memory: recording and replaying take what an ordinary run takes (binary-trees: 44 and 51 MB, ordinary 53).
The debugger at the end of the same run, with all its copies: 214 MB. While it follows an object back, it also notes
each move of an object of the same size: at most 256 MB, then it gives up and says so (not tested).

Programs that are not recorded or explored pay nearly nothing. Compared with the same version without all this, the
executables of `bench/fib.scm` and `bench/threads.scm` are 8 bytes smaller. In the runtime, the machine code of `scheduler.c` is
64 bytes larger, as exploration cut functions into pieces, and that of `inspect.c` 112 bytes, as it hides where the stack is
cut; all other files give the same code. What the programs themselves are compiled to has not changed.

### Tests

`make check-replay`, part of `make check-long`. A program with threads, a race, `select` with timeouts, `sleep`, slow input and the clock
is recorded, then replayed 20 times: same output, same time of each event. A deadlock is searched from its first step on:
looking at each test must not change the run. A program with a race gives good and
bad results with different seeds, and the same one for the same log. A loop without end is interrupted and looked at.
`tests/replay/back.in` is a session with the debugger. Interruptions, a limited wait
for input, errors for too little memory and a program with a module are replayed, too. One that lists
directories, changes files and runs programs is replayed with other files there, then without its directory. All of it takes 49 s of CPU time
(60 to 80 s on a busy machine).

The same tests pass with blocks of 32 KB, which means collections all the time, and with 64 KB and `CHECK_HEAP`; these
are not part of `make check`. They found that a backtrace took another time if the runtime had cut the stack
elsewhere: now `%stack-frame` does not let the program see such cuts. A log recorded with ordinary blocks can be
replayed with small ones. Before the last merges, the tests also passed with the address and undefined behaviour
sanitizers in the runtime (not in the generated code).

## 3. Replay on several processors

Nothing here records a run on several processors. What it would take (not tried; the costs are guesses):

1. *A clock for each processor*, as now, and *time slices* that are its own count.
2. *The order of synchronizing operations.* All of them are few and go through the runtime or
   `%record-cas!`: compare-and-swap on a record, the queues of the scheduler (push, take, steal,
   overflow), sleepers, pending interruptions. For each object, the order in which processors came: a Lamport
   clock in a table of locks indexed by a hash of the object; the log of a processor gets an entry when the last
   access was not its own. Replay waits until it is its turn. The operation and its number must be one step, so
   each compare-and-swap would take a lock. Guess: 20 to 50 ns for each, 2 to 5 times the cost of a message
   through a channel, and nothing for code that only computes.
3. *An identity for objects* that does not change when they move: the address does not do. A number in the header,
   or the order of allocation for each processor.
4. *The collector*: when it stops the world depends on all processors. The tests at which each stopped must be
   logged, or be made not to matter, as here. With 3., it does not matter where objects go.
5. *Plain reads and writes of shared data* (a `set!` without a mutex) are the hard part. Their order is not visible to us.
   Either programs must be free of data races, which we would have to check (vector clocks at each access: guess,
   5 to 20 times slower), or each access to mutable data is logged as in 2 (guess: 3 to 10 times slower).
   Reads of the state of a mutex or channel are such accesses too, in our own library: a stale value makes the
   compare-and-swap fail, but in `ask!`, `thread-join` and others the read alone decides, so they must be marked.
6. On x86, a write can be delayed beyond a later read of the same processor. Replaying an order of operations cannot show that.

What rr does, and what we do here, is to give up parallelism: all threads on one processor, with switches at arbitrary points.
It finds races between tests for space, but not those inside of the runtime's own operations, such as a thread that runs
elsewhere while its processor is still leaving it. For these there is `check-schedules`, which has steps inside of them.
