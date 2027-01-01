# Calls and returns: direct functions and leaves

fib took five times as long as in C, ack almost four times, and most other programs one to three
times. This is about where that time goes, and about the direct functions that remove most
of it: ordinary C functions that call each other with the calls of C, and that can turn into
segments (RUNTIME.md) at any moment.

## Where the time went

Small copies of the generated C, changed by hand and timed alone: ns per call, with all that
comes with it. (The machine was busy: compare within a column.)

| | fib | ack |
|---|--:|--:|
| segments, as generated | 5.8 - 7.0 | 3.1 - 3.8 |
| returns compare the address with the two known return points, and jump there directly | 7.1 | |
| a C function with the same tests, on the C stack | 3.5 - 4.6 | 4.1 - 4.4 |
| the same, and GCC may inline the recursion in itself (`inline`) | 2.0 - 2.4 | 2.4 - 2.7 |
| C | 1.1 - 1.4 | 0.9 - 1.2 |
| C without inlining of the recursion | 3.1 - 3.3 | |

- **The indirect jump of a return is not the problem here.** A mispredicted one costs about 10.7 ns (a
  leaf returning to 8 places at random: 12.8 ns, in turn: 3.4 ns), more than all the rest of
  a call. But the processor predicts those of fib and ack well.
- **It is the work around a call.** About 45 instructions for one call of fib: store the frame,
  load it again, two loads for the space test, moves to and from fixed registers. In C most calls
  do not exist: GCC inlines several levels of the recursion. It cannot inline a segment, as what follows
  the call is another function.
- **Type tests cost little**: without them, ack gains less than 10%. So types of results
  would not have helped much.

## How it works

    inline word d_fib(word room, word n) {
        int c; DIRECT_COMPARE(c, n, <, FIX(2), goto stop1);
        if (c) { return n; }
        word t; DIRECT_SUB(t, n, FIX(1), goto stop1);
        if (!STACK_LEFT) goto stop1;
        word v = d_fib(room - 2 * sizeof(word), t);
        if (UNLIKELY(v == STOPPED)) { LATE_FRAME(1, f_fib_r1); SAVED(1) = n; return STOPPED; }
        ...
      stop3:
        stop, and go on in f_fib_r1 with v, and n in the frame
      stop1:
        stop, and go on at the start of f_fib_slow with n
    }

(Shortened: see "Heads" below.) The segments of fib are still there. `f_fib`, the first one, calls `d_fib` and returns what it returns. So nobody
who calls fib needs to know.

**Stopping.** Whatever is not simple (no space, an interrupt, a wrong type, an overflow, a flonum) is left to
the segments. The function pushes a frame that starts the current segment again, from its
beginning, and returns `STOPPED`, which is not a value. Each caller sees this, pushes the frame that
the segments would have pushed for this call, and returns `STOPPED` as well. Back in
`f_fib`, our stack looks as if direct functions did not exist, and we return to its top.

`room` is a parameter: how many bytes would be left above `vm.floor`, had the frames been pushed. So each frame can be written to its
final place, innermost first, and the space test compares two numbers.

**What this keeps.**

- *call/cc, threads, collections, errors, backtraces with variables* only ever see our own stack:
  direct functions call nothing but direct functions, so all of this is done by segments. A
  capture still takes constant time.
- *Interrupts* make the space test fail, as always. There is a test before the first call in a
  segment of the function, before it allocates, and before a loop or a tail call to itself that
  has not made any of these. So every cycle has one.
- *Proper tail calls*: to itself a `goto`, to another a `musttail`.
- *Effects happen once.* The current segment starts again, so there must be no effect in it before a point where it
  may stop. Where this is not so, `with-resumptions` cuts the body: what comes after the effect gets a segment of its own (`f_x_resume_1`), and the
  function stops there. `check-direct` proves of each function that nothing can stop behind an effect; a mistake stops the compiler.
- *Allocation.* A function that allocates, or calls one that does, gets the end of the heap (`hp`) as a parameter and returns it beside the value, in
  a second register. So the end of the heap stays in a register throughout a recursion.

**Parts.** A large program is compiled in parts (docs/PERFORMANCE.md). Like low-level procedures, a direct function is repeated in
each part that uses it, for GCC to inline, and one external definition serves for the rest.

**Without `musttail`.** Where the C compiler has none (GCC 14 and older; `TOWER_TRAMPOLINE` in `runtime/c/vm.h`, set by the Makefile, `bin/tower`
and `src/run.scm`), a tail call between segments is not a C call either: the segment puts the next one and its arguments in `vm.jump` and returns
`JUMPED`, and `tower_run` calls it in a loop. Direct functions stay ordinary C functions, with `return` in place of a `musttail` return; their
`room` tests bound their stack. Correct and slower, for older compilers.

**The depth** of the C stack is limited: `vm.floor` divides the space of the region, and leaves at most 1/16 of
the size of the C stack for frames (512 KB of 8 MB), as a frame of C takes up to 13 times
the space of ours, by `gcc -fstack-usage` (67 times without optimization: then the limit is 1/128). Deeper recursion stops, and starts again with a C stack that is empty.
What was pushed at a stop is popped by segments. So each frame is written at most once, and
stopping adds a constant to the cost of a call.

**Fixnums only.** Arithmetic on anything else stops. If instead it called a function for flonums and went on, fib
took 3.1 ns instead of 2.1: after the first test GCC knows that `n` is a fixnum, and
the values need not survive another call. But a recursion on flonums would stop each time. So the compiler looks at what is
meant (`look-for-doubles!`): if all flonums of a procedure are on the second way of an arithmetic whose first way is for fixnums, it is for integers, and stops at them. If
there is another one, as in `(- x 1.)`, it is for flonums, and calculates with C doubles, which can also be parameters and results: "Doubles as arguments and results" below. And
after a stop that had nothing to do with space or interrupts, `f_fib` does not try again for
1000 calls.
This count belongs to the procedure (a static variable in its first segment), not to a thread or processor: all
processors that call it share it. They read and write it without locking. If two count at
the same moment, one step is lost, and the pause is a call longer or shorter: it decides only which of two correct
ways is taken. Without a pause it is only read, so its cache line stays shared.

**Exact numbers** (NUMBERS.md, and R7RS programs). There a `+` is a test for two fixnums whose sum is one, a test for two
flonums, and else a call of `%exact+`. A direct function takes the first way and stops at the others, so such a call
does not exclude a procedure. The segment starts again, meets the same numbers, and goes the other way:
`(fib 100)` would be right, too, wherever in the recursion the first large integer appears (tests/numbers/numbers.scm).

**Rare calls.** The same way out is open to a procedure of the library that hardly ever needs one that is not direct:
`exact-procedure?` has the names. `equal?` compares without a table, and stops when it wants one.

**Ways without a call.** `equal?` and `hash` recurse as a tree, but are mostly called with strings and symbols. So the first
segment itself follows the paths that return without a call, an effect or allocation, and tries the direct function
only for the others. Without this, word-count executed 8.3% more instructions than before; with it 1.4% fewer.

**Heads.** What pays in fib is not the missing frame, but that GCC puts calls that end at once into the caller. With frames removed and nothing else, 66
programs needed 1.1% *more* instructions: a call of a segment costs about as much as one of C that is not inlined. So `split-direct` divides a function that has a
short way out before its first call into this *head* (at most 12 operations), which is always inlined, and the *rest*, to which the head jumps. A leaf of the recursion then costs no call at all.
Direct functions use `preserve_none`: nothing is saved that is not needed.

**In the compiler** the decision is data: `decide-direct` in src/direct.scm makes the body in the notation of the IR, with the tests, the ways to stop and the late
frames written out. `emit-direct` in src/direct-c.scm prints it as C with a few lines for each form, and `wasm-emit-direct` in src/direct-wasm.scm as WebAssembly. Two questions to the target (src/target.scm) go with it: `host-stack`, how
much of the host's stack they may use, or `none`; and `direct-recursion`, whether it must branch to be worth it. What is different in WebAssembly is in [WASM.md](WASM.md#direct-functions).

**GCC** 16 calls itself without end (`find_tail_calls`) if a `musttail` call stands beside a loop that calls nothing. That happened with low-level procedures
(LOWLEVEL.md) inlined into direct functions. A function that calls such ends with a plain call, and calls nothing that way that could come back to it.

**Which procedures?** Those that call only each other, have at most 8 parameters, 30 operations and no rest
parameter. Among these, those whose recursion branches: after a
recursive call comes another one, or the next turn of a loop. (In WebAssembly any recursion is enough.) What they call has a function too, but its
first segment does not try it: a loop called by segments gains nothing.

**Modules, the REPL, debuggers.** Direct functions call only what segments would jump to without looking
at a variable: procedures of the same program or module that nobody assigns.

- The library, compiled separately, says which of its procedures have a direct version (in the same list as its leaves), and
  those of programs call them.
- A procedure of another module is called through its global variable, as before: its first segment tries its own direct version. A procedure that
  calls such a one has no direct version, unless the whole program is compiled at once (`tower --whole`).
- What is defined again in the REPL is seen by the same calls as before direct functions: those through the
  variable. After `,compile`, new versions call each other. `tests/debug/native.in` and `tests/modules` test
  both; their expected output was made by a compiler without direct functions.

## Leaves

Direct functions serve recursions that branch. The programs of bench/real have almost none, but make 425 million calls that push a frame (all
twelve together), and return from most of them without having called or allocated anything:

| returns, % | diff | events | infer | json | kdtree | markdown | minilang | pratt | query | rsa | sheet | squeeze |
|---|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|
| from known procedures that called and allocated nothing | 84 | 55 | 65 | 77 | 81 | 44 | 46 | 42 | 35 | 68 | 18 | 66 |

(That most activations are such leaves in effect, though few procedures have no call at all, is known from Chez Scheme: over two thirds, in Burger, Waddell,
Dybvig, *Register Allocation Using Lazy Saves, Eager Restores, and Greedy Shuffling*, PLDI 1995. There registers are saved only on the ways
that make a call. This inspired what follows, which does it with functions of C.)

The ways through a procedure that call nothing and allocate nothing are therefore also a function of C, its *leaf*:

    /* (index x l) */
    static inline word l_index(word x, word l) {
        word i = FIX(0);
      loop_1:;
        if (l == NIL) return FALSE;
        if (UNLIKELY(!IS_PAIR(l))) return STOPPED;
        ...
        if (!NO_INTERRUPT) return STOPPED;
        goto loop_1;
    }

and the caller tries it before it makes the usual call:

    word r = l_index(x, l);
    if (r == STOPPED) { POLL(...); FRAME(...); ... JUMP2(f_index, UNUSED, x, l); }
    word v = r;

No frame, no test for space, no arguments in fixed registers, a return that the processor predicts, and GCC can inline it. A loop around the call
stays a loop of C with its variables in registers; before, each turn went through two segments.

**When it stops, everything starts from the beginning**, by the usual call. So a leaf may stop only while nothing has changed: `as-leaf` in src/leaves.scm
follows all ways, and a procedure where one stops after an effect has no leaf. That holds for whatever can fail behind an effect, a double that might need
a box, and any loop with an effect, as an interrupt stops loops. Nor has one a leaf if it stops, other than for errors and slow arithmetic, after more than 12
operations, which would be done in vain (`leaf-waste`). An arm of an `if` from which nothing returns is not started at all.

**Leaves call leaves**, up to a height of 3 and never in a circle, so they need no test for the C stack. Everything else, calls of closures too, stops.

**Which calls try it?** What follows such a call exists twice, behind the leaf and in the segment that the procedure returns to. The limits are for the sum
over a procedure, starting with the calls that have least behind them: 1000 operations for calls in loops, 100 for others, and in the library, which is in every executable,
18 for others and none in loops (they gained nothing there, and made executables 3 to 10% larger).
If a leaf stops only for errors, interrupts and slow arithmetic, the segment behind the usual call is rare: loops in it are not copied, it jumps to
those of the hot code. That is 7% less C for the compiler, and the instructions of bench/ and bench/real are the same to 0.1% (docs/COMPILE-TIME.md).

That segment also tries no leaves: it makes the next call in the usual way, and what follows is in the segment of that. Otherwise it had all that
follows, leaves and fallbacks and all, and n calls in a row made n^2/2 of it. The same after any other leaf that has stopped, and outside loops the
segment is rare too. In loops it keeps its copies: leaves that often stop are called there, and without them squeeze made 1% more instructions. The C of
Gerbil's core is 4.7% smaller (164.1 to 156.4 MB), that of the compiler 2.0%, of the programs of bench/real up to 6%; instructions of bench/ and bench/real
are at most 0.2% more, markdown 1% less.

**Tests for space** are on the way of the usual call only, if the leaf has no effect and no loop; else before the leaf, since the segment starts again if the test fails.
(A loop stops for an interrupt. If the test failed for the same interrupt, and the leaf were tried again, a loop longer than a time slice would never end.) `place-tests`
and `check-tests` know this construction, which is written in IR: `(let r (%leaf f arg ...) (if (%stopped? r) ...))`.

**The door.** Two questions decide whether a way may be tried, and they must not be mixed up. How much work is lost if the leaf stops? A wrong guess costs time.
Has anything happened that others can see? A wrong answer there changes the result:

    (define-record door open?)
    (define (claim x door)
      (if (%record-cas! door 1 #f #t)               ; open it, if nobody has
          (if (eq? x 'quick) 'mine (list x 'mine))   ; the list needs space: a leaf would have to stop here
          'taken))

If the leaf opened the door and then stopped for the list, the usual call would find the door open and answer `taken`, though nobody else was there. So a
way that has changed something must not stop after it. A test that changes something, as here, is not in leaves at all: this one stops before the door, even for
`quick`, which it could serve. Other effects are, if nothing after them can stop. (tests/compiler/leaves.scm, `claims`)

**The library** is compiled separately (`tower prog.scm`). With it comes a list of its leaves (`leaves-for-programs`), and programs call them as functions that GCC does not
see. Modules and `tower run` use only leaves of what is compiled together. There are none where steps or tests are counted (REPLAY.md), nor in the REPL and in what the
profiler compiles, as they show the procedures that run. (Modules have them even then: there, the time in a leaf counts for its caller.)

What they gave, alone, over the version just before: CPU time on one core, the least of 27 interleaved runs, on a machine with little else to do (load 2 to 5):

| | diff | events | infer | json | kdtree | markdown | minilang | pratt | query | rsa | sheet | squeeze | mean |
|---|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|
| time after / before | 0.63 | 0.98 | 0.96 | 0.98 | 0.96 | 0.98 | 0.87 | 0.93 | 1.00 | 0.98 | 1.03 | 0.96 | 0.93 |

Without diff, whose inner loop became one loop of C, the mean is 0.97. The hot segments of sheet are the same as before: its 3% are at least in part placement (1 to 2% with other alignments of
functions). The executables are 5% larger. A call that is not inlined, in a loop: 17 instructions instead of 32.

Tried and rejected, by the time of the same programs (the first two on a busy machine):

- *Going on in the middle* where a leaf has stopped, instead of starting again: the machine code grew by 14% instead of 10.4% with the same limits, for no measurable time (0.956 and 0.961).
- *The frame first, then the leaf*, which saves writing the call twice: 0.90 to 0.98 for 15 to 18% more code.
- *Leaves tried in the loops of the library*: 3 to 10% more code, no faster.
- *Leaves of unknown procedures*, found by a word in front of their code. By hand in the C of sheet, for the two procedures that get half of its 21 million unknown calls, and with the
  address loaded from memory: 0.96. Only pratt and query also make many unknown calls, and most of what they call is no leaf: over all twelve programs, below 1%.

A leaf that gcc does not inline is a real call in the middle of a segment, and gcc then keeps the variables elsewhere on all ways through it, also on those that never call. That made a loop of an older mbrotZ 50% longer
in instructions, where `%check-number` was called behind a test that never holds. Since fixnums need no call for `exact?` this has no effect any more: refusing the leaf of `%check-number` changed the instructions of eleven programs of bench/real
by less than 0.1%, and those of json by +0.2%. So it has a leaf. In general the compiler does not know which side of a test is the usual one: open.

Not solved: some leaves nearly always stop, as those of `append` and `map`, which are only good for empty lists (query: 2.8 of 6.3 million tries in vain). Refusing leaves for procedures whose own recursion is not in them would also
refuse the best (`prune` in infer: 0.7 of 7.1 million in vain).

## Doubles as arguments and results

A flonum is a word: most have their bits rotated and a tag, a few (infinities, nans, very large and very small ones) are boxes. A call that passes one makes the word, and who gets it tests it and makes a
double again. So the C functions of a procedure, direct function and leaf, have a *signature*: which parameters are C doubles, and is the result one? (src/doubles.scm)

**Where may a parameter be a double?** One answer is: where all calls are known, and all pass flonums. But hardly anything is proved to be a flonum, and one call with `(f 1)` would spoil it for all. The other is a second
version of the procedure beside the general one. We have that already: the segments take words, as ever, and direct functions and leaves are attempts that can stop anywhere. So **the function has doubles, the procedure has not**,
and a signature need only be a good guess. A word that is passed as a double is tested where the call is, `IS_FLONUM`; if it is something else, the general way is taken, with the same words.

`find-signatures` supposes that all parameters and results are doubles, and takes back what is wrong until nothing changes. A parameter stays one if

- the function computes with it, and needs it nowhere as a word (to store it, for a test like `eq?`, for a call that wants a word);
- no call passes what is certainly something else (for leaves; the calls that go to a direct function from other direct functions stop there);
- it is clear that flonums are meant: some call passes one, or the procedure computes with it as with a flonum and never tests it, since src/places.scm has proved it.

A result is one if all that the function returns are flonums, and all functions that it ends with return doubles. Inside, `flonum?` of a double is yes and `fixnum?` no, so the ways for fixnums and for the general arithmetic
are gone, and more variables are doubles. These are doubles in this function only: var-info says so while it is looked at or written (`holding-doubles`), and not when the segments are cut.
The exception is the result of a leaf which is only used as a double: it is one in the segments, too, and decided before anything is written, as a direct function and the segments share their labels.

**The result says STOPPED.** A double can have any bits, and which nan a program computes must not decide whether it has stopped. So a function that stops returns a nan *and* sets `vm.stopped`: `DOUBLE_STOPPED(d)` is `d != d`,
which costs a comparison, and only then looks into memory. A double that is no nan is never looked at twice. We have rejected one special nan, which a program could make itself, and a struct of a double and a flag, with
which gcc did not always make jumps of last calls. A function that allocates leaves the end of the heap in `vm.hp` if its result is a double.

**Boxes only when it stops.** Frames are written when a function stops, and so are the words for the doubles in them (before, each call made these words first). Then a word may need a box. So the entry leaves space for
one box for each word of all frames: a quarter of the space for the frames, a half for the boxes (`TRY_DIRECT_BOXING` in vm.h). A function that does not allocate finds the end of the heap in `vm.hp`; `find-boxing!` finds those that
need it, and whoever calls them. The collector and other threads never see a double: it is a C variable, and what is in a frame is a word.

**Last calls.** A last call must be a jump for C, and finds only as many places in memory as the function has got arguments there itself. Doubles leave the registers for words, so a function can have fewer: then it has no
signature (`needs-more-places?`).

**Effects.** A leaf cannot stop after an effect. Returning a double needs no box, and neither do arithmetic on doubles and stores of raw doubles, so more procedures with effects have leaves. If a word is wanted of such a result, the
caller makes it, with a box if need be (`LEAF_FLONUM`), and not by another call.

What it gives, on 31 December, old against new (instructions of the program part by tools/count-blocks; times are the least of 15 by turns, user and system, on a machine with a load of 30 to 36, so they are rough):

| | instructions | ms | |
|---|--:|--:|---|
| a recursion like fib with flonums, `(fibfp 35.)` | 1202M to 299M | 198 to 62 | parameter, result and what waits in frames |
| versus-c/mandelbrot | -35.7% | 81 to 80 | a third fewer instructions, and hardly less time: why was not looked into |
| versus-c/nbody | -9.6% | 169 to 141 | `attract!` has a leaf now: arithmetic on doubles does not stop. That `dt` is a double as well is worth 0.4% |
| bench/mandelbrot | +3.4% | 507 to 500 | the C lost two conversions and is the same else; in two of the copies of the inner loop gcc has 20 instructions, not 19: one more copy between registers |
| bench/matmul | +0.2% | | not looked into |
| versus-c: stencil, numbers; bench: nbody, spectral-norm | 0 | | no such calls in their loops |
| the 12 of bench/real | 0, but kdtree -0.5% | | |
| ack, fib, binary-trees, nqueens, quicksort | 0, to the last one | | no flonums |

**Only in C.** A target says whether it wants this (`doubles-in-calls` in src/target.scm). In WebAssembly parameters and results are words, and a function makes the words of the doubles in a frame before each call.

How this is tested: tests/compiler/doubles.scm, also with every nth test failing and with a checked heap; random programs with `--direct`, of which two in five have mostly flonums, infinities and nans among them.
**In blocks of 32768 bytes these functions never run**: with a quarter of the space for frames there is too little. So the tests of doubles have blocks of 131072, and the fuzzer the modes `wide` and `wide-stops-n`. We had missed that at
first, and all was well; only a planted mistake that nobody caught has shown it (tests/compiler/fuzz/planted.py, `double-untested`).

## Measurements

Of the 17 programs in bench/, the generated C of 12 is the same as before. The others: CPU time, minimum of 7 interleaved
runs, on a busy machine; the mean for code that starts 0, 16, 32 and 48 bytes after a multiple of 64, as placement alone
can make a difference of 20%. (The first segments of fib, ack, nqueens and binary-trees did not yet care about leaves.)

| | before, times C | after | after / before | instructions |
|---|--:|--:|--:|--:|
| fib | 4.43 | 1.55 | 0.35 | |
| ack | 4.27 | 2.50 | 0.59 | |
| nqueens | 2.34 | 1.62 | 0.69 | 0.57 |
| binary-trees | 0.43 | 0.40 | 0.92 | 0.84 |
| word-count | 3.44 | 3.40 | 0.99 | 0.99 |

fib: minimum of 3 runs, word-count of 5. ack recurses 32000 deep, so it stops again and again. Instructions: `tools/count-instructions`, small sizes.

The compiler: C code 7.85 to 8.22 MB (+4.7%), of which direct functions are 1.0% and the rest is their
source; machine code +4.0%; processor time to build it 248 to 259 s (+4.5%, one run each). It is not slower: 1.18 and 1.19 s to compile
itself.

An interruption waits until the direct functions have left their frames: 5 microseconds as before when the
stack is shallow, 30 to 110 in recursion 20000 deep (medians, busy machine).

## Unknown calls, and loops around calls

    (let loop ((i 0) (x 0)) (if (< i n) (loop (+ i 1) (f x)) x))          ; f is a parameter

A turn took 47 instructions with an `f` that adds 1: 9 in the segment that `f` returns to, 32 in that of the loop, which it jumped to, and the rest in `f`. Now it takes 21,
in one segment, and `f` (instructions counted in the running program, tools/count-blocks). Three things did it:

- **The closure says how many arguments it takes** (VALUES.md), and the caller compares: `if (TAKES(f, 1)) jump to its code; CALL_1(f, x)`. Behind the test nothing is
  stored, and the procedure does not test again. `CALL_1` (runtime/c/control.c) is for all the rest: rest parameters, other clauses, continuations, errors.
- **The body of the loop is copied into the segment that its call returns to** (`emit-copies` in src/backend-c.scm). The next call pushes the frame that was just popped, at the
  same place: gcc sees which variables are there already, and does not store them again. For that the test for interrupts must be a volatile load; gcc takes
  an atomic one for something that may change all memory. The loop is copied where a procedure starts with it, too; if it has more than 30 operations, the segment jumps to that of the loop
  instead, and what is in the frame stays there ([LOWER-IR.md](LOWER-IR.md)).
- **What has been called is a closure**: in the next turn only the byte is compared, not the tag of the word.

A procedure that calls itself and goes on by itself, `(begin (walk (car t)) (walk (cdr t)))`, is a loop in the segment behind the first call: that gets a copy of the whole body (`know-self!`).
With captured variables it is one, too, if it calls itself with its own closure, as local loops do: `(define (up i) (if (less? (vector-ref v i) mid) (up (+ i 1)) i))`. The segment sets `self` to the closure from its frame, and the copy fetches the variables
from there. Until 29 December only gcc did that, if it chose to put the one segment into the other. And the estimate of the space that a segment takes (`segment-cost`) counted a push for each jump to a join,
although one within the segment is a `goto` that pushes nothing; so copies were left out that would have needed no test. Together, in instructions: ecraven's quicksort -10.6%, lattice -3.5%, diff -1.5%, and none of 68 programs has more.

**Tests.** Each cycle within a segment goes through a label with a test. If a turn takes nothing on the heap, and its frames are of usual size, it looks only for
interrupts; else it tests for space. If the test fails, it goes to the loop's own segment, as before, and that waits.
Copies are limited to 1000 operations for a procedure, 150 in the library. The C of small programs with the library grows by some 14%.

**What it gave**, over the version just before, by tools/compare-times (4 placements, twice, least of 5 runs, CPU time on one core; load 15 to 30 on the machine): bench/real 0.946 +- 2.7% of the time and 0.925 of the
instructions, none with more; of ecraven's, quicksort 0.58, lattice 0.86, conform 0.94; graphs 0.98 and cpstak 0.91 are within the noise. bench/control: unknown-exit 578 instead of 640, unknown-no-exit 583 instead of 652 (Chez 10.4.1: 581, 605).

**A price**: procedures with a variable number of arguments that are called as values take some 7 instructions more, as `CALL_n` calls them, unless they have clauses:

### Clauses with variables of their own

A local procedure with a rest parameter often only looks what is in the list: each `case-lambda` that captures variables, so each parameter, and what is written by hand,
`(lambda (x . more) (if (pair? more) (car more) ...))`. src/clauses.scm computes its body for 0, 1, 2... elements, as long as the tests of the list have known results and
the list itself is not needed. Each of these is a procedure without a list. They share the closure, whose header says the number of arguments of one of them (VALUES.md), so that one
is called like any plain procedure; the others after some comparisons. Known calls go to their clause directly, and if there are only known calls, no closure is made.
Numbers that have no clause of their own go to the procedure as it was written; that is a second copy of it, of up to 200 operations.

| bench/control, instructions | before | now | Chez 10.4.1 | Gambit |
|---|--:|--:|--:|--:|
| parameter: read one that is not bound | 70 | 24 | 1 | 363 |
| parameterize, one read | 232 | 129 | 300 | 975 |
| parameterize-10, ten reads | 1146 | 600 | 535 | 3943 |
| clauses: unknown, with 1, 2 and 0 arguments | 319 | 154 | 118 | 148 |
| optional: unknown, with 1 and 2 | 200 | 99 | 125 | 281 |

(We have not looked at how Chez gets the first line down to 1: it may well have moved the read out of the loop.)
What remains of a bound parameter is the search through the list of bindings, and since 29 December mostly a look into a table (docs/LIBRARY.md, *Dynamic binding*). Global procedures get clauses, too, if they are a
`case-lambda` or if they do without the list for some numbers of arguments (`split-clauses` and `computed-clauses` in src/expand.scm; docs/PERFORMANCE.md, *Procedures with any number of arguments*).

Rejected: the number of arguments in a register, as in Chez: `preserve_none` has only 6, all in use, and the test at the caller needs none.

### Recursion that conses: lists built from the front

`(cons (f (car l)) (loop (cdr l)))` has a call before and one after `f`: three segments for each element, and none is a loop. src/forwards.scm makes the pair first and
fills its cdr later, which is a loop like those above, without a frame for each element. In Scheme `f` can return twice, and then the list that was returned first must not
change. So an open cdr holds a number, `vm.open_end`, that changes whenever a continuation is captured. If the last pair still has the current one, we fill it. If not, what we have stays as it is, and a new
piece begins; at the end the pieces are joined, and all but the last are copied. A capture costs a constant amount, also if there is one for each element. If nothing that is called can capture, there is no
test. This is done for all procedures of this shape, also with several arguments, `cond`, `let`, elements that are left out, or several `cons`; not in the REPL and the debugger, as the frames would be missing in backtraces, and not for trees, where making an element calls the procedure again: direct functions do that better, and their lists are mostly short.
`vector-map` fills its vector for as long as nobody captures.

Instructions for a list of 100 elements (with the call of `f`, and a loop that counts the result, 10 for each element): `map` 6126 to 4835, the same written by the user 6323 to 5032, `map` with a known `f` 3514 to 2807,
`filter` 5372 to 4729, `append` 3825 to 3217, `append-map` 14322 to 12322, `vector-map` 7441 to 6423; a tree stays as it was. Where the procedure returns in a segment that has made its test just before, a loop there needs none of its own, and
if it pushes the same frame again, it stores only what has changed (`once-in-segment?`, `unchanged-in` in src/cut.scm).

**What both gave**, against the version just before, by tools/compare-times: bench/real 0.969 +- 1.6% of the time, up to 4% fewer instructions, none more. Of ecraven's 16 programs that
use lists or parameters most: 0.930 +- 3.6%; primes 0.57, earley 0.85, mazefun 0.88, browse 0.90, none slower beyond the noise. All of ecraven's, instructions: primes 0.54, divrec 0.72, earley 0.83, the others 0.93 to 1.00.
**Its price**: the C of small programs with the library grows by 15%, their executables by 7%, as loops are copied into the segments that go on with them. In backtraces there is one frame for such a loop, not one for each element.

## Stopping everywhere: how it is tested

With `TOWER_STOPS=1` in the environment of the compiler, and `-DSTOP_EVERY=n` in `CFLAGS`, each nth test that could stop a direct function does. With n = 1, 2, 3... every place where a function may
stop is used, in any depth of the recursion, and the results must be those of the segments. The fuzzer does this for programs made at random (modes `stops-1` to `stops-31`, and
`r7rs-stops`), with the heap checked and blocks of 32 KB. It has found control that fell from a join's body into the code for stopping, so that effects were
made twice, and a name that was used in a direct function after `cut` had dropped the segment.

In WebAssembly it is the number in `TOWER_STOPS` that counts, as there is no C compiler to tell (modes `wasm-stops-1` to `wasm-stops-31`). As these programs need no gcc, thousands can be run, and they found two mistakes that C had as well. An allocation behind an effect was
stopped by force though it cannot stop: `(%heap-left n)` has asked for it before the effect. That was a false alarm of the test. And the compiler refused a program in which a double is bound between an effect and what may stop behind it, as it did not know where the box would go.

`TOWER_CALLS=1` writes into the C what keeps each procedure from being direct, and which call each frame is for.

## Closures: designed, measured by hand, not built

Direct functions cannot call unknown procedures. Those that take procedures, and the evaluator (lib/eval.scm), which consists of
closures, gain nothing. A design that would change this:

- **Finding the function.** One word before each segment that closures point to: the address of the direct
  function plus n + 1, for n arguments; 0 if there is none. Functions are aligned to 16 bytes, so one load gives the
  address and checks the number of arguments. Closures do not grow; each procedure takes 16 bytes more. C cannot
  say this: it takes a line of `asm` before the segment, `-fno-toplevel-reorder`, and an address relative to its place,
  as executables and modules can be loaded anywhere.
- **The call.** `v = f(sp - n, closure, arguments)`, if the word fits; if not, stop. Then the segment makes the call.
- **STOPPED** needs nothing new. Whoever is called leaves its frames, returns `STOPPED`, and the caller adds its own,
  known or not. A tail call is a `musttail` with the same `sp`.
- **Tests.** Any call may now be part of a cycle, so each function that makes one tests for space first.
- **Which procedures?** Every one whose calls could be direct: far more than now. And what calls a procedure without
  a direct version stops each time, until it pauses.

We changed the generated C by hand: fib run by the evaluator, 8 kinds of closures; and quicksort with a `less?` that is known only at
run time. Median of the ratios of time in 10 to 40 rounds, each with four placements, in random order:

| time, relative to segments | evaluator | quicksort |
|---|--:|--:|
| address and number of arguments in two words | 0.90 | 0.94 |
| in one word, as above | 0.87 | 0.91 |
| also one word for the limit, instead of `floor` and `reserve` | 0.86 | 0.96 |
| no tests for closures, arguments and space (wrong) | 0.65 | 0.87 |
| C with function pointers and no tests at all | 0.47 | 0.37 |

**So it is not worth it**: 4 to 14%, for a second version of many procedures, whose size we have not even counted. An
unknown call cannot be inlined, and inlining made about half of the difference for fib; and the tests that a dynamic
language needs are most of what is left. The evaluator would gain more from fewer closure calls: variables and constants as
operands without a call of their own, for example. That is a guess.

## Rejected

- **Direct versions for all recursive procedures.** Copying a list by recursion gains nothing (0.82 to 1.03 of the
  time): allocation and memory dominate. The machine code of the compiler grew by 15%; now by 5%, most
  of it the new source, not direct functions.
- **The C stack as the only stack**: capture would have to copy or walk C frames, with
  unknown layouts. Here C's frames never need to be understood, as each function saves its own.
- **`call` and `ret` on our own stack**: with `rsp` as `sp`, returns would be predicted. But C cannot express it, return
  addresses on the stack would have no tag, and signals need another stack. And
  prediction is not what costs, see above.
- **The depth of the C stack as the space test** (the address of the frame) instead of `sp`: not faster, and the
  frames must be collected elsewhere and copied.
- **One word for the limit** instead of `floor` and `reserve`: no clear gain, and an interrupt that comes while the
  limit is being set would get lost, unless there is a fence.
- **Recursion inlined into itself by our compiler** (once planned in PERFORMANCE.md): GCC does it now.

- **To stop at calls that only segments can make**, so that procedures with one such call can be direct as well (31 December). Four times as many were, the C of
  the compiler grew by 38%, and equal needed 22% more instructions, sboyer 16%: such calls are not rare, and to stop costs more than the frames that were saved.
- **`no_callee_saved_registers`** instead of `preserve_none`: the same, or slightly more instructions.

## What the version of 31 December gave

Instructions of the program itself (tools/count-blocks), 66 programs (bench/real and ecraven's), over the version just before: geometric mean 0.969.

| | tak | fibfp | nqueens | fib | mperm | query | mazefun | takl | equal | ack | nboyer | sboyer | the 53 others |
|---|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|
| instructions | 0.41 | 0.76 | 0.77 | 0.77 | 0.81 | 0.96 | 0.97 | 0.97 | 0.97 | 1.012 | 1.015 | 1.015 | within 1% |
| time | 0.41 | 0.78 | **0.77** | **0.73** | **0.83** | | | 1.01 | **no difference** | **1.09** | **no difference** | **no difference** | conform: **no difference** |

(ntakl is as takl. Bold: tools/compare-times, 8 placements, +- 1 to 4%, load 2 to 5. The others: one placement, the least of 7 interleaved runs. One placement
said 1.10 for nboyer, which was wrong.) ack is slower by 9 +- 1.5%, and we do not know why: it recurses so deep that it stops again and again, it has no head, and without `preserve_none` it is as slow.

The limit of 30 operations: with 200, and with 60, conform had a direct function with eleven calls, of which two are recursive, and needed 19% more instructions; kdtree 4.5% more, with 200.
With 200, deriv needed 3.5% fewer. All that gain much are small. The compiler itself: C +1.8%, machine code +1.7%; with 200: +3.6% and +4.0%.

## Open

- Doubles between segments, for unknown calls, and for functions of the library that programs call: words, as ever. A direct function with a double for a parameter that is no flonum
  in some call tests it there, and the call goes the general way: there is no second function for such calls.
- A direct function calls the direct version of a library procedure, also if there is a leaf. A leaf is an ordinary function of C, over which our values can stay in registers; over
  a `preserve_none` one all must be saved. That was one reason why conform lost with larger functions.
