# The runtime

How compiled programs run: stack, continuations, memory, threads. The C code
(`runtime/c/`, about 4000 lines with its comments; a fifth is for host code) follows this document closely.

## One region, one test

Each processor allocates objects from the bottom of a 1 MB *region*, and pushes
frames from the top:

    low        hp ->            <- sp          high
     [ objects  |      free      |  stack frames ]

One comparison, `sp - hp < reserve`, made at the start of segments that allocate
or push, detects four things: the heap is full, the stack is full, the time slice
of the thread is over, another processor wants to collect garbage. In the last
two cases somebody has changed `reserve` to a huge number. When the test fails,
the segment's arguments are saved in a frame that will start the segment again
(`rt_retry`), and the runtime does whatever is needed. So there are no other
points where anything can happen to a program, and code between two tests can use
untagged pointers and half-initialized objects freely.

Two places go without a test, though they take space. A loop is not tested when it is entered, only each time it goes around: the
segment has tested for the first turn. And a call of slow arithmetic, which is rare, pushes its frame out
of the reserve; the procedure that is called always tests.

What a segment does not pass on stays in the registers as it was (`UNUSED` in `vm.h`). That may be a word that is
no value any more, so it must never get into memory. Hence each test says how many arguments there are, and if `self` counts.
With `-DCHECK_HEAP`, these registers hold a pointer that the check of the heap recognizes.

Procedures whose recursion is a tree, like fib, are also compiled to ordinary C functions,
which call each other on the stack of C. They have the same tests. When one fails, or anything else happens
that they do not know about, they put on our stack the frames that they did not push,
and segments go on from there. So the rest of this document applies to them as well: see DIRECT.md. *Leaves*, also there, are functions of C for what calls and
allocates nothing: they touch neither our stack nor the heap, and when they stop, the usual call is made.

## The stack is an object waiting to happen

A continuation is a heap object: a header, the dynamic state, and stack words. To
capture the current one, we write a header and the dynamic state *just below the
stack, where it is*, and go on below that:

    before:   [ free           | frame | frame | frame ]
                               sp                      high

    after:    [ free   | underflow | header dynamic frame | frame | frame ]
                       sp          high

Nothing is copied. The *underflow frame* contains a pointer to the continuation;
returning into it copies a frame back, and leaves another underflow frame for the rest.
The next time it copies as much again as so far, up to 32 words at once: so a deep stack takes
few steps, and two stacks that take turns, as generators do, copy only what they use. If only
an underflow frame is left in the continuation, it comes along; otherwise a loop that captures
its stack each time would make a chain of continuations. This one mechanism gives us:

- `call/cc` in constant time, whatever the depth;
- **deep recursion**: when stack and heap meet, capture the stack, continue in a
  new region. There is no limit but memory, and no "stack overflow";
- **green threads**: a thread that is not running is just a continuation;
- **a precise collector without stack maps**: at a collection, the stacks are
  captured, and then there are only objects.

**Notes.** After a tail call, nothing on the stack tells who made it: that is the point of
tail calls. But when `(define (f l) (length l))` fails in `length`, one wants to see `f` and
its variables. So the evaluator puts a *note* on the stack before a tail call, a frame that
does nothing when it is returned to, or replaces the note that is there already. Hence there
is never more than one between two real frames, and loops take no space. The top of the stack
may also be an underflow frame, under which there is a note in the continuation: it is skipped
by moving the offset (`rt_drop_note`). Without this, a loop would leave a note behind at each
collection.

**What the program gets** is one closure of four words, which `rt_continue` runs: the continuation, the level of
callbacks from C, and a procedure for what the runtime does not do by itself. For `call/cc` of the core there is none. That of R7RS
gives a fixed procedure of its library, `%go-to`: if the continuation gets not just one value, or if the dynamic state is
not that of the capture and there may be a `dynamic-wind` in between, `rt_continue` calls it with the continuation,
the list of the values, and that state. So nobody pays for this whose continuation is called in the usual way; and nothing is
allocated for it, as all that `%go-to` needs is in the closure that it gets.

**The way back** is what costs: every capture is followed by at least one `rt_underflow`. The underflow frame stays where it is, and only its
offset changes, until nothing is left. The words are copied two at a time from the end; if their number is odd, one word more goes below the stack,
where nothing is. Whether there may be a `dynamic-wind` in between, `rt_continue` sees itself in the usual case: when up to 16 bindings were
added since the capture, and none is that of the winds (its key is `#t`), only handlers and parameters are to be dropped, which the state of
the continuation does. Rejected: `memcpy`, with which all of
`bench/control` that captures takes more instructions; a loop that copies word by word, and a minimum computed at each return though it is only of use from the
second frame of a stack on. With both, threads took 13240 instead of 12385 with `memcpy`, and without the minimum 12953; now 12063.

**Exits.** Many continuations are only called, and only while the `call/cc` that made them has not returned: the way out of a search, and those of
`guard` and `try`. They need no capture. `(%exit-to f otherwise)` pushes a *mark*, a frame of two words that does nothing when it is returned to,
and `(f k)` runs above it; to call `k` is to cut the stack at the mark. If the stack has been captured in between, the mark is in a
continuation that the stack leads to, and is found by going through the frames. The compiler finds the `call/cc` that can be written so
(src/downward.scm), over procedures as far as it knows them; the library says of its handlers that they are only called further
down (`%downward`), since a handler is in the dynamic state, and that is only in force on a stack with the mark. For this to be true, `before`
of a `dynamic-wind` runs on the stack that is entered, and `after` on that which is left (`%leave`). Should an exit be called
too late nevertheless, the mark is nowhere: an error with a message, in every build, and never a jump to a wrong place.
Two exits with the same meaning share a mark, also if a note lies between them, so a loop through a handler takes no stack. An exit that is made in a
tail call, as `guard` often is, says for backtraces which procedure made it, as the frame of a trap does; else there would be no trace of that procedure.

`guard` tests its clauses on top of the stack of the `raise`, in the dynamic state of the `guard`: when no clause fits there is nothing to come back to.
Only if there is a `dynamic-wind` in between, or memory has run out, does it leave first and capture a continuation to come back.

**Rejected: leave the frames where they are**, as nobody holds the continuation any more when the receiver has returned, or
has not stored it. In `(+ x (call/cc (lambda (c) (set! k c) 0)))` the frame with `x` would be used in place and popped after the first
return. The next push writes over it; and `(k 5)`, later, adds what is there now. So one must know at the return
whether anybody still has `k`: that takes a count of references, or a barrier on every store, which all programs would pay. To put off the
capture until the receiver returns meets the same question. (Flatt and Dybvig, *Compiler and runtime support for continuation marks*,
2020, join the frames to the stack again without a copy when the continuation is used once; theirs are made by the system itself for
its own calls, never given to the program, and `call/cc` makes ordinary ones of them.)

## Collection

The heap is a range of addresses divided into blocks of 1 MB. Collection copies
what is reachable to fresh blocks. Large objects have blocks of their own and stay
where they are. Every word says itself if it is a pointer, so all the collector
needs to know about objects is their size, which their header tells (pairs have
none: whatever does not start with a header is a pair).

Buffers and vectors of numbers from 8 KB on, which have no pointers, are copied only once, to blocks for such objects; from then on they are marked where they are, as large ones are (`copy_still`).
If less than half of what was put into such a block is alive, what is left is copied once more. They do not count for the size of the heap either (below): whoever has 100 MB of them needs no space in
proportion, as a collection does not touch them. Gerbil's HTTP server under load has 7.5 MB alive, 4 of them in 129 buffers of its connections: with this it takes 82 to 85 MB of memory instead of 98 to 100,
and answers no fewer requests. (Not with the generational collector, where what is old stays where it is anyway.)

Processors that stop for a collection help with it. What is still to be scanned is
represented by ranges of addresses, which the workers share when somebody has
nothing to do. To claim an object, a worker copies it, then replaces its first word
with the new address by compare-and-swap.

A stack that has been captured stays in one piece, though the program returns from its frames one by one. So the collector does not copy the
frames that have been returned to, nor what only they refer to: it puts what is left behind the frames of the stack (`without_old_frames`). Before, a
loop over a lazy structure could keep all of it alive, if the first collection had come in the middle of making a part of it. A stack of more than half a block,
and those of threads that wait, are left as they are.

**Constants** cost nothing unless they are changed. A program can change the pairs and vectors that are quoted in it, and then they may refer to the heap; but hardly any does it, and
a large one has megabytes of them. (Strings and numbers are elsewhere, as they refer to nothing.) So a collection looks only at the pages of them that have been written (heap.c, `struct constants`).
The generational collector has marks for that. For the copying one, a store does not say anything, and shall not: so after a collection that has found nothing in a page, the page is protected (`mprotect`). The first store there
is a SIGSEGV, whose handler notes the page, makes it writable and goes on. That takes some 3 microseconds; to look at a page takes 0.1. Therefore a page that has been written is protected again
only after 32 collections in which nothing in it referred to the heap: with that, no program does more than about twice the work of one that knows in advance what will be written. Nothing at all happens
before the first collection. (After Appel and Li, 1991, and Boehm, Demers and Shenker, 1991.)

Before → now, one processor, 60 million pairs made and some 180 collections, in ms: processor time of the whole program, and of the collector, the least of 9 runs by turns (load 10 to 17 of 16). The constant is a
vector of 1200 pages.

| | copying, all | its collector | generational, all | its collector |
|---|--:|--:|--:|--:|
| never written | 143 → 70 | 78 → 3 | 72 → 72 | 5 → 3 |
| a number stored in each page, once | 149 → 89 | 79 → 10 | 78 → 76 | 6 → 3 |
| a new pair stored in each page, once | 182 → 160 | 98 → 65 | 177 → 88 | 86 → 6 |
| a number stored in each page, in every third round | 160 → 167 | 85 → 49 | 81 → 81 | 5 → 4 |
| the same in every 33rd round | 147 → 113 | 78 → 25 | 75 → 75 | 5 → 3 |

100,000 quoted lists in a program that makes 40 million pairs: 77 → 2.7 ms in the collector; none: 1.3 → 1.4.

What to know about it: up to two pages for each module, at the ends of its constants, share a page with something else and are looked at each time. gdb stops at such a SIGSEGV: `handle SIGSEGV nostop noprint`.
If a library in C sets its own handler for SIGSEGV, the next collection sees that, makes everything writable, and from then on all constants are scanned as before; a constant changed between the two is an error of that
library's handler. A mistake in C is reported as always. The system itself would refuse to write into a protected page, but it is never asked to: it writes only into strings. The thread sanitizer cannot work with it, and then nothing
is protected.

Rejected: *to wait longer* for the next collection if there are many constants (Drew Crampsie found the problem so, and this made it four times smaller): each collection still reads all of them. *A test in each store*, whether the place is in
the heap: four instructions in every store of every program, more than a mark. *To ask the compiler which constants can change*: any `set-car!` may get any pair.

These things make copying fast (`scan_words` and `copy_list` in heap.c):

- *Lists stay in order.* After a pair comes the pair in its cdr. Programs find the next pair next to the last one, and so does
  the next collection.
- *Objects are asked for before they are needed.* A word that points to an object still to be copied waits in a queue of 16, while the
  processor fetches the object. This is worth most where the live data does not fit into the cache.
- *Work is divided when somebody has none.* Every 64 words a worker looks if another one is hungry, and gives it a range, or
  half of its own. Before, a list of short lists was copied by one worker alone.

- *One look tells what to do with a pointer.* There is a byte for each block of all addresses, not just of the heap, so static data need no test
  of their own: a shift and a load. That the table is for 2^48 addresses costs nothing, as only the pages with a block of the heap are ever written.
- *Small objects are copied without a loop*, four words or eight, also if they have less. So the space that a worker copies into ends 7 words before
  its block does.
- *A worker that is alone* writes the new address without compare-and-swap, and goes on scanning what it has just copied without leaving `scan_words`: the
  same text, compiled a second time.

Only processors that were running a thread help. In a program with one busy thread the collector works alone, however many processors there are; what
wakes up meanwhile waits for the end.

Measured against the collector before, CPU time of the collector in ms, the least of 4 runs by turns on a busy machine (load 40), one processor. The
number of collections and the memory are the same. The programs are ecraven's (`tools/r7rs-benchmarks`), the last two ours.

| | before | now | | before | now |
|---|--:|--:|---|--:|--:|
| gcbench | 2301 | 2216 | paraffins | 1052 | 849 |
| graphs | 1360 | 1338 | mperm | 1335 | 907 |
| earley (14) | 1391 | 840 | the compiler, compiling itself | 761 | 469 |
| dynamic | 738 | 484 | binary-trees | 75 | 68 |
| nboyer | 3040 | 1787 | sboyer | 465 | 263 |

The last three of the list, and a queue of 16 instead of 8, came later. Time of the collector in ms, the least of 7 runs by turns, one processor but in the last row (load 10);
each program keeps many objects of one kind, and replaces them at random:

| | before | now | | before | now |
|---|--:|--:|---|--:|--:|
| trees of pairs | 28.2 | 24.6 | vectors of 200 | 76.3 | 74.6 |
| lists | 13.7 | 12.0 | strings | 40.4 | 27.9 |
| records | 115 | 94.6 | large and small ones | 148 | 121 |
| association lists | 76.4 | 56.0 | hardly anything | 6.6 | 2.4 |
| closures | 101 | 90.6 | four threads | 64.4 | 55.9 |

A chain that goes through the car, or through a field of vectors or records, and nothing else, gains nothing from the queue, as that holds one object at a time.

Tried without gain: a queue of 4 (records 11% slower than with 8), of 8 (records, closures 17% slower than with 16), of 24 and 32 (these are the same, but trees
28% and 39% slower: probably since they are copied in another order, and the next collection finds them scattered); prefetching for writing (the same); prefetching what the word 8 further on points to
(in dynamic 60% of the gain of the queue); copying at once, without the queue, what lies near the last object (slower by up to 46%: a jump that cannot be predicted).

The next collection happens when twice as much has been allocated as was found alive, so the cost of collection is
proportional to that of allocation. (With as much, not twice, 12 programs that allocate a lot take 20% more CPU time and 7% less memory at their
peak, on average; the extremes in memory are nboyer, 25% less, and mperm, 25% more.) If less than 16 MB for each processor are alive, it waits for 64 times as much, up to these 16 MB,
and at least for 4: a program that needs hardly any memory shall not take 16 MB more, and with 4 it stays in the cache of the processor. But copying a few hundred KB, which
a program with some tables has alive, costs as much as allocating 4 MB. (It was 16 times until 29 December. Four benchmarks of Gerbil that carry its runtime along spent 37 to 55% of
their time in the collector; with 64 they take 15 to 27% less, with 128 no less than that. Twelve of ecraven's programs take the same time and memory with both. At least 16 MB for all: slower, 12 MB more.)

Between 1 and 64 MB alive, neither rule is good for a program that runs for long. More space means fewer collections and more memory, and the best compromise between the two is proportional to the *square root* of what is alive (Kirisame, Shenoy and Panchekha,
[Optimal Heap Limits for Reducing Browser Memory Use](https://arxiv.org/abs/2204.10455), 2022). So for each processor it is 16 MB with 1 MB alive, 32 with 4, and 128 with 64, from where on it is twice what is alive.
But only for those who stay: memory that is new from the system costs as much as what one collection less saves, and with this rule alone `json` of bench/real, which runs for 0.2 s, took 15% longer
and 34 MB more. Therefore the space grows by 1 MB for each processor with each collection until it is what it should be. Then the short programs take what they took, and Gerbil's HTTP server (docs/GERBIL.md) answers
6.5% more requests of its JSON page and 7.5% more of its file, for 29 MB more. (Measured with the rule and without it. At first it seemed to be 13%, as each collection also read 12 MB of constants for nothing; see *Code loaded while running*.)

A program that needs too much memory gets an error of kind `memory` in the thread whose allocation led to
the collection, at that place, like an interruption. There `try` can catch it, and the REPL
starts a level. The limit is half of the memory of the machine, or `TOWER_MEMORY` in MB: that is all the
heap ever takes, including the copy during a collection. So the error comes when a third of it survives a
collection; the rest is for whoever handles it (heap.c, `most_blocks`). The error frees
nothing if nobody lets go: then there is another one when half of the rest is used, and so on, some four times. After each,
1/32 of the limit can be allocated, at least 4 MB; that is also why a program just below the end gets slower, but not without bound. Only when the last error has not helped either, the program ends. Only one thread
gets the error at a time: if many run away at once, that may come early. `(make-vector 1000000000 0)` (8 GB) gets the error at once, if there is no room.

**There is a second collector**, chosen when a program is compiled: `tower --gc=generational`. It is made of the same parts, but most of its collections look only at new objects,
and at old ones that have been changed since. For that, each store of a pointer into an object marks a place in a table (`STORE` in vm.h); in code for the usual collector there is
nothing of this. [GENERATIONS.md](GENERATIONS.md) says how it works, and what each of them is good for.

`TOWER_STATS=1` prints what the collector did. Compiling with `-DCHECK_HEAP`
verifies the entire heap before and after each collection; with
`-DBLOCK_BYTES=32768`, there are hundreds of times more of them. The tests do both.

## Code loaded while running

`,compile` in the REPL runs the same compiler on the definitions typed so far, has
gcc make a shared object, and loads it (`runtime/c/module.c`). Library procedures can
be inlined in it, and are called directly otherwise. Everything else it shares with the running system goes through
global variables, that is, through symbols: loading replaces the module's symbols by
those already there; one that is new is used as it is. So compiled and evaluated procedures mix freely. The module's
pairs and vectors, and the values of its symbols, become part of what the collector scans.

The static data of a program or a module is in several arrays, so that a collection looks only at what can have changed: `data` has
pairs and vectors, of which it scans the pages that have been changed, `symbols` the symbols, of which it scans the values, `names` strings and numbers, and
`info`, a constant, the descriptions of procedures, which it never looks at. For that reason `procedure-source` returns a copy.
(Modules had all of it in one array until 30 December, and each collection read all of it: 4 MB in a small program with a large library, 12 MB in Gerbil's HTTP server, while a few hundred KB were
alive. Of six benchmarks of Gerbil, the three that allocate much take 12, 19 and 23% less time without that, the others the same. Of the 1 MB of pairs and vectors that was left to be read in such a program, only what has been changed is read now: see *Constants* above.)

Modules ([MODULES.md](MODULES.md)) are the same thing. A shared object can contain several, and an executable, too:
the program made from the library then ends by linking the modules it finds in its table `linked_modules`, and running
them one after the other (`rt_end`).

## What gets into an executable

An executable contains the runtime and what the program needs of the library. The library is compiled once, so the linker has to
select, and four things make it possible:

1. **Pieces.** The library is cut into some 750 pieces of consecutive procedures. A piece has its code, constants, symbols
   and rows of the code table in sections of its own, and the linker drops those that nothing kept refers to
   (`--gc-sections`). What every program needs, because any error may lead to it (printing any value, backtraces), comes first,
   and is divided only where a part ends. Pieces are not files: gcc still runs only once for each part of the C, 17 times.
2. **Tables made by the linker.** The runtime needs all symbols, to intern names, all rows of the code table, for backtraces, and all
   pairs and vectors among the constants, for the collector, as they may refer to the heap. An array of them in the C
   would refer to everything. Instead each piece puts its own into the sections `tower_symbols`, `tower_code` and `tower_data`, and
   the runtime walks from `__start_tower_symbols` to `__stop_tower_symbols`. With `-z start-stop-gc`, this does not keep them.
3. **First values.** That a symbol is mentioned does not mean that somebody needs the procedure of that name: `'sort` is just a
   symbol. So the values of variables are not in the symbols, but in the section `tower_bindings`, next to the code of the
   procedures, and are stored when the program starts. The compiler knows which code uses a variable, and says it with
   `KEEP(f_sort)`: a relocation that changes nothing, but is a reference for the linker. A variable defined once, as a quoted pair
   or vector, is treated in the same way: it has a piece of its own, with nothing but a label and the binding. The objects of modules contain the same,
   weak, as `tower run` has no use for them.
4. **Names that are computed.** Code that applies `symbol-value`, `set-symbol-value!` or `symbol-bound?` to anything but a quoted symbol may
   mean any variable, and has `KEEP(everything)`. This is so in the library, too, and needs no list of such procedures: a program that
   uses `eval-core`, `describe` or `trace`, or `symbol-value` as a value, reaches a piece that says it. `(export-library)` does it
   for other cases. `--whole` follows the same rule (`find!` in `src/optimize.scm`).

With a linker that does not know these options the executable is larger, and otherwise the same.

The tables for unwinding of the C that we generate, 8 to 10% of an executable, are in `.debug_frame` and not in `.eh_frame` (`FRAMES_FOR_GDB` in
vm.h). Nothing in a program that runs needs them, as our own backtraces use the code table. gdb does: without them it finds only
the innermost call of a procedure that calls itself directly. There they are not loaded, and `strip` removes them. Bytes, before and after (d9bcba9):

| | as written | stripped |
|---|--:|--:|
| fib | 430416 → 412688 | 369904 → 341200 |
| lattice | 2816960 → 2618352 | 2334272 → 2088512 |
| the compiler | 7889016 → 7816944 | 6802480 → 6204592 |

The linker leaves the entries of dropped code in `.debug_frame`, 834 of 1953 in fib, so we have it compress that section; without, fib would be 6% larger
than before. With `--whole`, and for the compiler itself, it is not compressed. Sanitizers read only `.eh_frame`, so with `-fsanitize`
in `CFLAGS`, and with `-g`, the tables are there. The runtime and C files of the program are compiled as usual. A C++ exception cannot pass
through our procedures ([HOST](HOST.md#callbacks-the-rules)). It never could safely: with the tables the first ones arrived, but the runtime
did not know that the callback had been left, and after 646 of them a test crashed.

Rejected:

- *A section for each procedure and each constant.* The smallest executables, but reading 13000 sections takes the linker 0.4 s, not 0.15.
- *An object for each piece in the archive*, as in the C library, with no need for `--gc-sections`. gcc needs 0.03 s just to
  read `vm.h`, which makes 13 s more for the library; with 100 larger objects, a program gets twice as much of the library as it needs.
- *Division by source file.* The files use each other: 95% stay.
- *Fewer references from the start-up.* No single one brings more than 30 KB, and it would cost error messages.
- *`KEEP(everything)` as an option that the compiler gives to the linker.* Then interfaces would have to say which modules compute names.
- *Dropping what `symbol-value` finds by a computed name*, as `--whole` once did. Programs would change their meaning without a warning.

## Threads

C knows four operations (`runtime/c/scheduler.c`): save the current thread, make a
thread ready, run another one, sleep. All the rest (join, mutexes, condition
variables, channels, futures) is written in the language, in `lib/threads.scm`,
with one more primitive: compare-and-swap on a record field.

- There is an OS thread, or *processor*, for each core, started one after the other when there are
  threads for them. Sequential programs pay nothing. `TOWER_CORES=n` limits it.
- **Who runs next.** First the threads that have just been woken: most of them soon wait again, and others wait for them. Then those
  that are new or have yielded. Then those that compute: which have used up a whole time slice since they last waited. In each class the
  oldest goes first. No class starves: whoever is passed over has a right to as much time as the others had meanwhile.
- Each processor has a queue of its own for each of the first two classes, without locks. Those with nothing to
  do steal from others, but only threads that have been ready for a few
  microseconds: threads that talk to each other stay together (this made a round
  trip through a channel 25 times faster). Once in a time slice, a processor also compares its queues with those of another one, and
  takes half of the difference.
- The threads that compute are in one queue for all processors, with a lock. Each of them runs for milliseconds, so the lock
  costs nothing, and all get the same time, also if there are 5 for 4 processors.
- Time goes by in ticks of 1 ms, counted by the ticker, an OS thread of its own. A time slice is 5 of them; it ends a thread's turn if others
  wait. A thread that computes is interrupted at the next tick already if one that was woken waits; and at once, if a sleeping thread shall
  wake up or a file is ready, for which the ticker watches while no idle processor does.
- Before giving up, a processor searches for some 10 microseconds, and only then
  asks the operating system to put it to sleep. Whether it is woken again depends on whether that paid before:
  `wake_for_ours` in `scheduler.c`, and *Whom to wake* in THREADS.md.
- What this means for a program, time limits and priorities are in [THREADS.md](THREADS.md).
- A thread that waits for input or output does not occupy a processor. A processor that has
  nothing else to do asks the system which files are ready (`runtime/c/poll.c`). If all are
  idle, one of them, the watchman, waits for files and for the first thread that sleeps; if all
  are busy, the ticker does.
- `%close` closes a file without holding the scheduler's lock, as the system may need tens of microseconds for a socket:
  see `poll_close`.
- A thread that waits inside a callback from C keeps the C stack it is on, and goes on only on that
  processor. Meanwhile the processor uses another C stack. See HOST.md.
- If all threads wait for each other, that is an error in the main thread, raised where
  it is waiting: with a backtrace, and a handler can take it.
- One thread can interrupt another, whatever it is doing: see below.
- `STEP` and `NEXT_STEP` in `scheduler.c` are for the exploration of all schedules, [REPLAY.md](REPLAY.md).
  Otherwise they are empty. `make check-schedules` tests this file and `lib/threads.scm` in that way.

The state of a mutex or channel is one field holding immutable data. A change
computes the new state, then compare-and-swaps. Since a thread is saved *before* it
adds itself to a list of waiting threads, there is no window in which a wake-up can
be lost.

`select` waits in several channels at once. What it leaves in their queues are
*offers*, sharing one *choice*, which is claimed by compare-and-swap: by whoever
accepts an offer first, by the timer, or by the thread itself, if it finds while
making its offers that something is possible after all; then it starts over. This
way nobody ever needs to claim two choices at once, which is where such designs get
complicated.

One subtlety, which the tests found: once a thread has made itself visible to
others, another processor may be running it while the first is still on its way to
do something else. The first must not be interrupted then, or it would queue the
thread a second time. See `rt_suspend`.

What a thread does to the state of others happens whole. When it has taken a thread out of a queue, it must make
it ready: an interruption that raised an error in between would leave that one asleep forever. So
between `%hold!` and `%let-go!` there are no interruptions, and the time slice does not end. That is a counter in the
processor (`leaving`, in `vm.h`), added to and subtracted from by two instructions in the compiled code. A space test that
fails there still lets a collection happen; otherwise it leaves a mark, and `%let-go!` makes another test fail.

**What one thread changes, others see** at their next interruption at the latest, and every processor is interrupted each 5 ms,
also if no thread waits for it. GCC may read a variable once, before a loop, and keep it in a register; only the call of
the runtime after a failed test makes it read again. So such loops cost nothing more, and `(let loop () (if go-on? (loop)))` ends when
another thread changes `go-on?`. To wait for somebody, a channel or `wait-in!` is better: it takes no processor.

**Orders of memory.** The runtime is written for the memory model of C11, not for that of x86, which hides mistakes. There are three patterns. *Publication*: a field that others may
see is stored with `STORE` (release), and read with an acquire, or through the pointer itself. *You or I*: one side writes A and reads B, the other writes B and reads A, and
one of them must see the other: a processor that goes to sleep and one that adds a thread (`idle`, the queues); a thread that is going to wait and one that interrupts it (`waits-for`,
`pending`). That takes a sequentially consistent fence on both sides; in the library, where one side is a compare-and-swap, it is `(%in-order!)`, which on x86
is nothing but an order to GCC. *If it is over, read the result*: two loads, which ARM may exchange: `(%in-order!)` as well. We have no ARM machine: that these are right there is by reading, not by test.

**Tests of all this**: `tests/threads` (each operation, fairness, priorities) and `tests/smp`, whose programs check what cannot be right by accident: histories of channels, mutexes and
compare-and-swap for which an order must exist (linearizability); that each object and each number arrives once and whole; that nobody is forgotten. `tests/part smp variants` runs
them on 1, 2, 3 and 16 processors with blocks of 32 KB, so that there are collections all the time, with `-DCHECK_HEAP`, with the address and thread sanitizers, and 40 processes at once.
Some things make mistakes visible that the normal runtime hides. With `-DNO_SECOND_LOOK`, the ticker does not wake anybody for threads that were overlooked, and a processor always wakes
another one for its threads; `waking.scm` holds the processor until the thread it made ready has run elsewhere. So a wake-up that
is lost stops the program instead of costing a millisecond, and threads are stolen much more often than usual. `-DTICK=20000` interrupts them 50 times as often, `-DFIRST_SIZE=4` makes
queues grow. And with `-fsanitize=thread` each access to a field is atomic, but the first writing of a new object
is not: so an object that others see before it is complete is a data race, and reported. `tests/part smp mistakes` tests the tests: it plants mistakes in copies of the runtime
and and the library, one after the other, and each must be found, while the same program without it is right 20 times. A change of the scheduler should bring its own.
(What `waking.scm` found: a processor that was searching while two threads came, saw them only in its last look, and got the first one from `balance` as a tick came just then, woke nobody for the
second. The ticker did, up to a millisecond later, so nobody had noticed. Now `next_thread` wakes somebody in that case, too.)
A program hangs if it has printed nothing new for 90 s, however long it takes: its threads keep their processors while they wait for each other, so where 2 or 3 programs share each processor of the
machine, `waking.scm` takes 60 to 80 s instead of half a second. A wake-up that is lost stops it for good.
Two mistakes cannot be found here, as x86 does not do what they would allow: to leave out the fence in `wake_somebody`, and to publish the tail of a queue with a relaxed store.

**Interrupting a thread** (`thread-interrupt!`, `lib/interrupt.scm`) makes it call a
procedure on top of its stack. Control-C in the REPL, the report of a deadlock, and
`thread-raise!`, which can end a thread, are made of it. The procedure goes into the
thread's `pending` field, where it looks at the next space test. If the thread is waiting,
it must also be woken. Every thread that waits says for what, in its field `waits-for`:
so we can take it out of the queue of that mutex, channel, timer or file. Whoever takes a
thread out of a queue, and nobody else, makes it ready; so either we do, or somebody else
has just done it. The operation that was waiting finds that it was woken for nothing,
and starts over, after the interruption. Nothing is left behind in a queue, and a
deadlock can be explained: "thread one waits for a mutex held by thread two".

(The first design left the interrupted thread in its queue, and let a stand-in run on its
stack. It was three times as complicated, took four bugs to get right, and could lose a mutex.)

**What an interruption cannot tear apart.** It may raise an error, so it could end a thread halfway
through anything. There are two ways to keep it out; in both, it waits, and nothing is lost.
Between `%hold!` and `%let-go!` the *processor* does not interrupt what it runs, and does not switch threads. That costs two
instructions, but nothing in between may wait, fail, or call procedures of the user. It is for the few steps
in which a thread changes the state of others: take one out of a queue, make it ready.
A *thread* that is *busy* (`%busy`, `lib/interrupt.scm`) may wait, on whatever processor: requests are kept in a list in its
`pending` field, and it serves them itself, with `%not-busy!`. That costs two compare-and-swaps. It is for
printing, which waits for the port and for the system. It must not fail either, before it is no longer
busy; and it may only wait for what comes without anybody's interrupting it, since a deadlock could not be reported to it.
A thread that is ending has `closed` in that field: it can print, and is not interrupted any more. All the rest needs neither,
but cleans up after errors, as `with-mutex` does.

**Clean-up** must not be left out because a second error comes. Once the body of `with-mutex`, `wait-in!` or `with-cleanup`
has begun, or `before` of an R7RS `dynamic-wind`, its clean-up runs, whole and once. An error that another thread sends meanwhile is kept, and
raised when that is done. Everything else gets through at once: control-C, what `thread-interrupt!` calls, the
report of a deadlock. This takes no lock and no state in C (`%clean-up`, `lib/interrupt.scm`):

- A thread that cleans up has a binding `(thread . late)` in its dynamic state, and what `thread-raise!` makes it call looks for that. If
  it is there, the error goes into it, and nothing is raised.
- Body, clean-up and what follows are three dynamic states, and one assignment leads from each to the next. So an error
  finds either the handler of the body, or the binding, or the handlers outside.
- That handler is also the one outside of itself (`%on-error`, `lib/errors.scm`): between `raise` and the clean-up, another error starts it again.
  It cleans up on top of the stack that failed, and unwinds after that.

If nobody raises anything, `with-mutex` and `wait-in!` do nothing for this, `with-cleanup` and `dynamic-wind` allocate two pairs. To keep an error must be
fast: when it took longer than to send one, a thread that was sent errors without a pause got one on top of the other, until the memory was full.

Rejected: to run every handler like this, as Haskell does with `catch`. The handler of a `try` is called in tail position, and may be all that
the program does from then on; nobody could end such a thread any more. Haskell has an exception for operations that wait, but the clean-up of `wait-in!` is one of those.
To hold requests back until the handler has been entered is not enough, since the clean-up is in the handler. And with `%busy`,
control-C would have to wait too, and a clean-up that waits for ever would not be reported.

A program must protect data it shares (with mutexes, or better, by sending it
through channels). Races cannot corrupt memory: objects are published with release
stores, so whoever sees a pointer sees an initialized object.
