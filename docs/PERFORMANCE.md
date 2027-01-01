# Performance: what was tried

User time in seconds, best of several interleaved runs of old and new programs.
The machine is shared: compare columns of one row, not rows. Instructions were
counted by single-stepping small runs with `ptrace` (the kernel does not let us
use the hardware counters).

| change | programs | before | after | C -O2 |
|---|---|--:|--:|--:|
| a deep stack no longer forces a collection (see RUNTIME.md) | list-ops | 5.3 | 0.65 | 0.47 |
| arithmetic with one known flonum is done on doubles; numbers only used as doubles are doubles | matmul | 2.27 | 0.92 | 0.24 |
| | mandelbrot | 1.24 | 0.34 | 0.28 |
| the same, and record types are checked once on each path | nbody | 4.36 | 1.97 | 0.27 |
| flonum tag added after the rotation, `-fno-math-errno` | nbody | 1.89 | 1.77 | 0.26 |
| first iteration of indexing loops done separately, facts kept at joins | matmul | 1.36 | 0.91 | 0.35 |
| | sieve | 0.52 | 0.45 | 0.34 |
| recursion made a loop, specialization for a known procedure argument | matmul | 1.04 | 0.70 | 0.28 |
| | list-ops | 0.53 | 0.43 | 0.59 |
| | spectral-norm | 2.12 | 1.91 | 0.26 |
| returns that take no more space than the frame they pop do not test for it | fib | 2.54 | 2.36 | 0.40 |
| | ack | 1.13 | 0.95 | 0.25 |
| procedures that only compute are inlined up to a size of 40, not 14 | sha256 | 6.40 | 3.03 | 0.79 |
| | spectral-norm | 1.88 | 0.61 | 0.26 |
| loops up to a size of 150, not 40, have their first iteration done separately | sha256 | 3.03 | 2.43 | 0.79 |
| | spectral-norm | 0.61 | 0.55 | 0.26 |
| procedures whose recursion is a tree also become C functions, see [DIRECT.md](DIRECT.md); fib 38 | fib | 0.67 | 0.31 | 0.17 |

All rows from the sixth on were measured under a heavy load (10 and more), two or three
runs each: trust the direction, not the digits.

## Why it works

- **One known flonum is enough.** `(+ sum t)` with `sum` a flonum gives a flonum
  whatever `t` is, so only `t` needs a test and a conversion, and the result stays
  in a register. The back end sees this without help: `sum` is a C `double`.
- **Demand.** In `(+ sum (* x y))` the product might be a fixnum, but nobody can
  tell: it is only used as a double. `sweep` walks backwards, so it knows.
- **`%trap` does not return.** The compiler used to generate a frame and a join
  point after each one, which hid what a record access had proved.
- **`rotl(bits, 4) + 3`** and `rotl(bits + (3 << 60), 4)` are the same for all
  valid words, but only the first needs no 64-bit constants.
- **Peeling** is hoisting for free: no analysis finds the invariant checks. The first
  iteration makes them, and the type pass already knows how to remember. It is
  done only for small innermost loops that index something that does not change.
  The inner loop of matmul went from 57 to 36 instructions.
- **Specialization.** `(define (map1 f l) ...)`, which passes `f` along unchanged, becomes
  a procedure containing a loop in which `f` is free. A call with a known `f` gets
  its own copy, and there the call to `f` is inlined. The library needs no
  special versions of anything. The compiler's own C code grew by 9%, its speed
  did not change.
- **Leaves.** What a call costs is mostly what surrounds it: a frame, saved variables, types
  forgotten. A procedure without calls and allocation is worth more inline than its
  size tells. The compiler's C code grew by 0.4%; raising the limit for all
  procedures to 28 would have cost 8%, for less.
- **A test for overflow belongs beside its addition.** GCC computes before a test what both of its branches
  compute: in `ack`, `(- m 1)`. Then `jo` is no longer enough: the flag is saved, and the difference
  kept over a call. Without this (`no-code-hoisting`, in vm.h) `ack` executes 16% fewer instructions, `nqueens`
  5%, the other 14 programs of `bench/` the same number. Not measured yet: time.
- **Write where the text is wanted.** `write` of R7RS puts numbers and strings straight into the buffer of the port. Instructions for each
  datum, before and after: a small integer 889, 273; a flonum with 17 digits 29022, 882; a symbol 6461, 307; strings of 26 bytes on average 4524, 605.
  It costs every R7RS program that prints 25 KB (`hello`, stripped: 786 to 812 KB, 3%), also one that never prints a flonum.

## Placement

The same instructions take more or less time at another place. What counts is the address of the hot code modulo 64, the size of a
cache line. Segments start at multiples of 16, so there are four places, and any change to the code in front of them
may move them to another. The time at each, relative to the least (the same objects, linked with 0, 16, 32 or 48
bytes in front of the program's own; mean of two orders of the objects; the least CPU time of 7 runs by turns, Ryzen 6850U, Zen 3+, busy machine):

| | 0 | 16 | 32 | 48 | slowest/fastest | the other order, same place |
|---|--:|--:|--:|--:|--:|--:|
| lattice | 1.00 | 1.21 | 1.12 | 1.06 | 20.6% | 2.2% |
| fib | 1.02 | 1.05 | 1.13 | 1.00 | 12.7% | 1.3% |
| bytecode | 1.09 | 1.02 | 1.00 | 1.05 | 8.8% | 3.7% |
| nqueens | 1.02 | 1.05 | 1.07 | 1.00 | 7.0% | 1.7% |
| spectral-norm | 1.04 | 1.00 | 1.00 | 1.03 | 3.9% | 2.2% |
| quicksort | 1.02 | 1.00 | 1.01 | 1.00 | 2.5% | 2.1% |
| conform, earley, sha256 | | | | | 1.1 to 1.9% | 1.6 to 3.1% |

The last column is about the noise of the measurement. So the order of the objects, their distances and the place of the data and of `vm`
do not matter in these programs. No place is good for all of them.

**Comparing times.** One executable of each version cannot show a difference below 10 or 20%, however often it runs. `tools/compare-times` links
each program for all four places and compares the means: it shows differences of about 3% in one program, if the machine is not too busy.
Counting instructions has no such problem, but does not see these effects at all.

**Options against it: none of them helps.** The mean time relative to `-O2`, over bytecode, nqueens, sha256, quicksort, spectral-norm, fib,
conform, lattice and earley, each at the four places in two orders, least of 5 runs by turns, on a very busy machine (load 45):

| | mean, +-1.9% | worst program | size of the code and constants |
|---|--:|--:|--:|
| functions and segments at multiples of 32 | 0.997 | 1.05 | +3.5% |
| at multiples of 64 | 0.987 | 1.03 | +12% |
| `-fno-align-jumps -fno-align-loops -fno-align-labels` | 1.011 | 1.03 | -4% |
| `--param max-grow-copy-bb-insns=12` (8) | 1.002 | 1.02 | +0.2% |
| `-falign-loops=32` | 1.015 | 1.07 | +0.2% |
| `rt_retry`, `rt_retry_return` and `rt_trap` declared `cold` | 0.998 | 1.04 | +7% |

A single program is uncertain by 3 to 9% here, so its worst value says little; a gain of the mean below 2% would not show. The last one moves the blocks
that end in a slow path, a sixth to a fifth of the bytes of segments, away from the others; most of its 7% are tables for unwinding. GCC takes the same time for all, within 3%.

And over the twelve programs of `bench/real/`, which nobody has tuned for, in the same way: alignment to 32 gives 0.987 +-1.2%, worst program
1.02; `cold` 0.997 +-1.2%, worst 1.03. Alignment to 32 may be worth 1%, but for 3.5% more code, and we ask for 2% that are shown. So
nothing was changed. How much a program's time depends on the place was not made visibly smaller by any option: with this noise, it could not be told.

An example, 29 December: the benchmark showed cpstak 6% slower than the evening before, with the same number of instructions in the program. Segments at multiples of 16 or 32: 2.09 and 2.13 s before, 2.30 and
2.30 now; at multiples of 64 and 128: 2.13 and 2.13 before, 2.13 and 2.18 now. So nothing of what we generate had become worse.

`-falign-functions` does not reach segments, which have their own `aligned(16)` in vm.h: that was changed, too. `-mbranches-within-32B-boundaries`
is for an erratum of Intel's Skylake and its successors, and was not tried.

## Parts

GCC takes nearly all the time of a build, so a large program is divided into parts for it to compile at once, of 60000 to
150000 characters in a whole program (`part-ends?` in src/backend-c.scm). With 250000 characters, the
longest part of a small program took 7.0 s; with 90000 it took 3.3 s.

Each part declares what it uses, and nothing else. Low-level procedures, direct functions and leaves are repeated in the parts that use them,
since GCC must see them to inline them: nqueens executed 9.3% more instructions when the caller of a direct function was in
another part. With them, the programs in bench/ execute the same instructions as with large parts, but for at most 72 at the
start; fib 0.1% and binary-trees 2% less, as GCC inlines more levels of the recursion, for 10 and 7 KB more code.
(`threads` varies by several percent from run to run.) `#ifndef HAVE_d_f` around a repeated function lets one command compile the
whole file: `gcc prog.c`, without `-DPART`.

A program with host code is one part up to 300,000 characters, so that calls of C are inlined, and is divided if it is larger (docs/HOST.md).
`-ftrack-macro-expansion=0` saves gcc 40% of its memory with large tables; it only wants that information for messages about errors in macros.

GCC gets only the text of its own part: `runtime/c/parts.awk` cuts the file, in 0.1 s for the 14 MB of the compiler. With `-DPART=k`
and the whole file, GCC took 0.3 s for each of 81 parts just to skip the others. The parts exist only while GCC runs, in `prog.tower/`
next to the executable. By `#line`, messages and debuggers speak of the one file that people read.

**After a change, only the parts that differ are compiled again**, in modules and main programs compiled separately
([MODULES.md](MODULES.md)), and in whole programs if `TOWER_STORE` names a directory for objects, as `make` does ([COMPILE-TIME.md](COMPILE-TIME.md#the-development-loop)). For this, what GCC sees of a part must not depend on the rest:

| what depended on the rest of the program | now |
|---|---|
| numbers of variables and labels, and those of `gensym` | start anew in each procedure |
| direct functions and leaves, if they were only in the part that defined them | each part that uses them has them |
| places in `data[]` and `symbols[]`: a new constant moves all that follow | names like `k_fib_1` and `s_append`; the part with the data says where they are |
| the name of a string: from the first procedure that has it | from what it says: `k_not_a_pair_` and a hash |
| the numbers of procedures inside of others, as `%main/loop-7` | for each name from 1 |
| the declarations before the parts | in each part, only those that it uses |
| where a part begins: after one longer procedure, up to 5 others began elsewhere | a part ends after a procedure with a certain name, one of seven, if it has 8000 characters (60000 in a whole program), and at 30000 (150000) in any case |

After a change of one line in src/optimize.scm, GCC compiles 4 of the 480 parts of the two compilers: the changed one and
the data, for each. How long that takes is in [COMPILE-TIME.md](COMPILE-TIME.md#the-development-loop). The names of places cost nothing in the program: they are taken out of the executable, and the machine code of the
programs in bench/ that were compared is 0.4% smaller.

The size of the parts of `markdown` (308 lines) of examples/site, and what GCC takes for all of them and for one, in seconds:

| at least, at most | parts | all | the data | one of the others |
|---|--:|--:|--:|--:|
| not divided | 1 | 6.1 | | |
| 30000, 90000 characters | 6 | 6.6 | 0.4 | 0.9 to 1.9 |
| 15000, 40000 | 12 | 6.9 | 0.4 | 0.2 to 1.2 |
| 8000, 30000 (now) | 17 | 7.1 | 0.4 | 0.2 to 0.8 |

So a module costs 16% more when it is compiled for the first time. Probably most of that is for the functions that are repeated: a file with nothing but `#include "vm.h"` takes 0.02 s.
The machine code of the three divisions differs by less than 50 bytes in 96 KB. (The machine was busy: differences below 5% mean nothing.)

## Where the time of a build goes

CPU seconds, for programs of one file compiled from nothing (0), and after a change in one line (1). `nucleic` and `compiler` are from
the benchmarks of ecraven, 3562 and 11275 lines:

| | hello: 0 | 1 | nucleic: 0 | 1 | compiler: 0 | 1 |
|---|--:|--:|--:|--:|--:|--:|
| **all** | 0.46 | 0.47 | 28.4 | 3.9 | 152 | 7.9 |
| our compiler | 0.15 | 0.16 | 0.41 | 0.43 | 2.2 | 2.2 |
| ... of it, its collector | 0.02 | 0.02 | 0.06 | 0.06 | 0.27 | 0.27 |
| cutting the C into parts (awk) | 0.00 | 0.00 | 0.04 | 0.03 | 0.23 | 0.23 |
| GCC proper (cc1) | 0.05 | 0.05 | 27.0 | 3.1 | 143 | 4.6 |
| ... of it, the front end | 0.02 | 0.02 | 2.1 | 0.7 | 16 | 3.0 |
| assembler | 0.00 | 0.01 | 0.38 | 0.06 | 2.8 | 0.23 |
| joining the parts (ld -r, objcopy) | 0.00 | 0.00 | 0.02 | 0.02 | 0.24 | 0.24 |
| linking | 0.26 | 0.25 | 0.31 | 0.31 | 0.53 | 0.49 |
| parts compiled | 1 | 1 | 20 | 2 | 198 | 2 |
| elapsed | 0.56 | 0.59 | 15.8 | 3.4 | 86 | 7.2 |

(Ryzen 6850U, gcc 16, `-O2`, `JOBS=2`, no ccache, commit d2a4153; the least of 5 runs for hello, of 3 for the others. The machine was busy, with a
load of 32 to 45 for its 16 processors. With 9 to 25, an earlier version took 119 s for `compiler` from nothing, and 5.9 after a change.
The rows are not from the same runs as the sums.)

So what counts depends on the case:

- **From nothing**, it is GCC's back end. Its front end is a tenth, as each part has only the declarations that it needs.
- **After a change in a large program**, it is the part with the data. It is compiled each time, since other constants or other code
  move what is in it, and GCC reads 156549 words as C expressions: 3.9 s for `compiler`, against 0.8 s for the part with the change.
  In `nucleic` it takes 0.7 s, and the changed part 2.3 s.
- **For a small program**, it is the linker, with half of the time.
- Cutting the C took 1.0 s for `compiler` when it started a process for the directory of each part.
- Our compiler has 1 or 2% from nothing if the program is not tiny, and 11 or 28% after a change; its collector has an eighth of that.

The data of whole programs are therefore in assembler now (`word-asm` in src/backend-c.scm, `WORDS_ASM` in vm.h): one `__asm__` with lines like `.quad data1+33,s_car+2`,
which GCC only copies. And the low-level procedures, of which one part has definitions for the runtime, are no longer in that part: they do not change. So it takes 0.8 s for our compiler
instead of 4 to 5. The data of modules are still C: there are fewer, and one can read them.

`-ftime-report` is no help here: with it GCC took 49 s for `nucleic` instead of 27, and said that 18 were for parsing. The row "front end" is a run with `-fsyntax-only`,
and "our compiler" one with `CC=true`, without awk: it includes the shell that starts the others.

**The first collection.** With 32 MB instead of 4 allocated before the first collection, and 32 instead of 16 as the usual distance to the next,
our compiler would take 0.02 to 0.05 s less:

| | hello | nucleic | compiler |
|---|--:|--:|--:|
| 4 and 16 MB (now): collector, ms | 21 | 61 | 268 |
| 32 MB | 0 | 45 | 234 |
| 64 MB | 0 | 22 | 226 |
| 128 MB | 0 | 0 | 163 |
| 4 and 16 MB (now): most memory of the process, MB | 32 | 70 | 249 |
| 32 MB | 40 | 72 | 243 |
| 64 MB | 40 | 84 | 247 |
| 128 MB | 40 | 128 | 231 |

## Long procedures

After a call that is not the last thing, a procedure goes on in another C function, a segment. If the call is in one branch of a
conditional, the segment goes on behind it with all that follows. If each segment had its own copy of that, n `cond`s, `when`s or asserts in a row would be n^2/2 in C:
500 `cond`s that print something once took 127 MB. For a time, a procedure could repeat 1000 operations, and jumped after that.

Now what follows a join exists once, for all segments behind calls, and is copied only for a reason: [LOWER-IR.md](LOWER-IR.md), *Share, and copy with a reason*. So there is no
limit, and the C for a long procedure is proportional to its length from the start. For a procedure of so many `when`s, one of which is `(when (= x 7) (note 7))`, the C with the library, in KB:

| | 25 | 50 | 100 |
|---|--:|--:|--:|
| with copies up to 1000 operations | 1295 | 1428 | 1553 |
| shared | 994 | 1011 | 1045 |

Lines are indented by 60 columns at most: of the 12.3 MB for one `cond` of 1000 clauses, 11.7 were the spaces in front.

`tests/compiler/sizes.py` checks that twice as many forms of a kind take at most 2.3 times the C, without measuring time; `--table` prints
the sizes and seconds for 125 to 1000 of them.

## Calls, returns and loops

Three changes that every program gets:

- **A. Unused registers keep what they hold.** A jump passes six registers, and we cleared those that it does not use. Nobody reads them
  (`UNUSED` in runtime/c/vm.h), but `self` was saved when a procedure waits for a collection; now it is only if the procedure
  reads it (`WITH_SELF`). In C one says "anything" with an empty instruction that is said to set the variable. An earlier attempt gave nothing: GCC
  takes identical ones for the same, makes one, and copies its result to the other registers. So they are numbered.
- **B. A loop is not tested when it is entered**, only when it goes around: the segment has just made its own test.
- **C. A call of slow arithmetic needs no space test in the segment that makes it**, as that procedure always tests. Many returns
  tested only for such a call.

Millions of instructions, own code and library, of ecraven's programs with 2% of the iterations (`tools/r7rs-benchmarks --system count`):

| | before | A | A, B | A, B, C | |
|---|--:|--:|--:|--:|--:|
| conform | 877 | 770 | 766 | 766 | -13% |
| quicksort | 1000 | 940 | 939 | 889 | -11% |
| matrix | 388 | 359 | 350 | 345 | -11% |
| lattice | 5234 | 4882 | 4786 | 4785 | -9% |
| scheme | 770 | 700 | 703 | 703 | -9% |
| nqueens | 6210 | 5878 | 5878 | 5796 | -7% |
| maze | 202 | 181 | 178 | 173 | -14% |
| cpstak | 42998 | | 40961 | 40961 | -5% |
| nucleic | 343 | 333 | 332 | 331 | -3% |

CPU time against before, the least of 9 runs by turns, on a busy machine, so good to a few percent only; programs that run for less than 0.1 s are left out:

| | s before | A | A, B | A, B, C |
|---|--:|--:|--:|--:|
| lattice | 1.057 | 0.96 | 0.92 | 0.90 |
| nqueens | 1.074 | 1.00 | 0.99 | 0.97 |
| quicksort | 0.197 | 1.00 | 0.96 | 0.95 |
| conform | 0.188 | 0.94 | 0.92 | 0.93 |
| scheme | 0.157 | 0.82 | 0.94 | 0.90 |

A alone gives nqueens and quicksort 5 to 6% fewer instructions and no time. The code of the compiler shrinks from 4478 KB to 4349, that of fib with its library from 249 to 240.

## Continuations, handlers, dynamic state

Instructions for one of each kind (`bench/control`, whose README says what each stands for and where real programs do it), without the loop around it:

| | ours | Chez | Gambit | tried by hand |
|---|--:|--:|--:|--:|
| loop-exit | 120 | 528 | 672 | 237 |
| loop-no-exit | 158 | 580 | 613 | 244 |
| loop-by-hand | 133 | 100 | 130 | |
| recursion-exit | 484 | 516 | 892 | 446 |
| passed-on | 490 | 516 | 843 | |
| unknown-exit | 659 | 562 | 1002 | 588 |
| unknown-no-exit | 673 | 588 | 945 | 618 |
| capture | 162 | 217 | 425 | 173 |
| throw | 208 | 216 | 534 | 218 |
| nested-10 | 1737 | 1664 | 4265 | 1860 |
| generator-8 | 4707 | 4039 | 10547 | 5146 |
| threads-4-turns-10 | 11112 | 12706 | 24847 | 12708 |
| choices | 5643 | 7619 | 12581 | 6100 |
| guard | 214 | 583 | 514 | 153 |
| guard-raise | 493 | 1310 | 656 | 332 |
| guard-raise-else | 476 | 1307 | 674 | |
| guard-raise-again | 941 | 3742 | 1140 | |
| handler-exit | 388 | 1122 | 904 | 297 |
| handler-no-exit | 228 | 560 | 704 | 187 |
| raise-continuable | 156 | 729 | 724 | |
| dynamic-wind | 164 | 157 | 897 | |
| dynamic-wind-exit | 387 | 551 | 1164 | |
| parameterize | 235 | 302 | 931 | |

The table is of today. The numbers in the text below are from before and after each change, on the compiler of that day; since then more is inlined, so they are not always those of the table.
Small runs, so no garbage collection: what is allocated costs only the instructions that do it. Chez 10.4.1 at `optimize-level` 2, the whole program at once;
Gambit 4.9.7-86 with `(block)`, safe.

**Where ours went before the single closure** (every step counted, by function; [RUNTIME.md](RUNTIME.md) says what it is). For `capture`, 246, now 171:

| | |
|---|--:|
| the program: push a frame, call, return; the receiver, which stores the continuation | 33 |
| `call/cc` of R7RS, written in our language around that of the core: two closures, one for the test if a `dynamic-wind` is between | 47 |
| `rt_with_continuation`: the third closure, the one that the program gets | 30 |
| `rt_call_cc`: space test, a closure (which nobody uses but the lines above), the call | 36 |
| `capture`: header and dynamic state below the stack, the underflow frame | 24 |
| `rt_underflow`: find the end of the frame, 8 instructions for each word; space test; another underflow frame; copy it with `memcpy` (12) | 76 |

`throw` has `rt_continue`, 31, and 14 more in the program. So the capture itself is a tenth, the way back a third, and a third is for `dynamic-wind`, in
programs that have none. In `generator-8`, 1973 of 6378 are for the way back: 22 times, 77 and `memcpy`.

- **`guard`, 432, when nothing is raised**: 36 + 24 for the capture, 148 for *two* underflows, as the first brings back only one frame; the handler's binding and a
  search for the old ones 74; closures for the body, the clauses, the result and the winds, with their calls, the rest.
- **`guard-raise`, 926**: two captures. The second is only there for the case that no clause fits, and that is known soon after.
- **`dynamic-wind-exit`, 886**: 301 in `%rewind!` and `%clean-up`, to find out what two lists have in common, whose lengths are 1 and 0, and to call `after`; 168 to get there.
- **`parameterize`, 351**: 81 to make lists of the arguments of `(p)` and `(p %convert v)`, 70 for a `map` over one binding.

**Jumps.** `loop-exit` took 420 instructions, and 148 when it is written as a loop with two ends. Its continuation is only called, and by the same procedure: so
it has become a jump ([IR.md](IR.md)), and takes 133. `dynamic-wind-exit` gains, too: the body of its `dynamic-wind` is a part of the procedure, so what is left to do is to run `after`.

**The way back.** `rt_underflow` takes 7 instructions less in `capture`, where it brings back one small frame: its own frame stays in place, and words are copied by twos, without `memcpy`. With this,
and as `rt_continue` sees itself when only handlers or parameters are to be dropped, and `%rewind!` when nothing is to be entered: `capture` 171 to 164, `threads-4-turns-10`
12385 to 12063, `guard-raise` 861 to 662, `handler-exit` 616 to 431, `dynamic-wind-exit` 558 to 392, `parameterize` (no lists for a single one) 350 to 269.

**Exits.** Here the continuation is still only called, but by other procedures: a mark on the stack takes the place of the capture ([RUNTIME.md](RUNTIME.md)). `recursion-exit`
551 to 500, `guard` 383 to 220, and as the tests of its clauses run before the stack is left, `guard-raise` 662 to 513 and `guard-raise-again` 1705 to 996.
`dynamic-wind-exit` loses: 392 to 406, as what is left to do after `after` is now a call at the place where we go. `unknown-exit` gains nothing: its continuation is given to a procedure that is not known.
The last column of the table was tried before, by hand in the generated C, as in [DIRECT.md](DIRECT.md), to see what marks and a single closure would bring. Of the 12 real programs (`bench/real`) none
gains, as they do not spend their time here; `infer` executes 0.3% more.

## What a small program contains

`hello`, an R7RS program that displays one string, had 812 KB (stripped, linked to the compiled library, on the branch `write`).
Which procedure refers to which was read from the relocations of an executable linked with `--emit-relocs` and from its machine code.

| contents | KB | | source | KB |
|---|--:|---|---|--:|
| machine code | 390 | | lib/digits.scm: products and quotients of large integers | 118 |
| descriptions of procedures | 127 | | lib/numbers.scm: flonums to and from text, `expt`... | 78 |
| tables for unwinding | 75 | | lib/integers.scm | 59 |
| rows of the code table | 65 | | the tables of Unicode | 54 |
| pairs and vectors among the constants | 61 | | lib/output.scm | 54 |
| names, strings, numbers | 38 | | lib/exact.scm | 47 |
| symbols | 28 | | the runtime in C | 45 |

Large integers are there because three things need them, each of which is enough: `write` of a symbol asks whether its name could be read as a
number, and reads it; the text of integers and ratios; the powers of 10 for the text of flonums. Without the first, 67 KB less; without the
first two, 88; without all three, 297 (in `fib`, whose `+` needs some of it: 67, 85, 120). These are computed from the references, not measured.

- **The tables of Unicode are gone** from programs that do not ask for the class or case of a character: `hello` has 726 KB
  instead of 786 (main at d9bcba9, before and after). Only the code that starts the library referred to them, to store them
  in their variables. Now a variable whose value is a constant has it from the start, like a procedure: [RUNTIME](RUNTIME.md).
- **Pieces for the pairs and vectors alone** save 2.5 KB: that code still refers to them.
- **With `--whole`, all of these are gone, unless the program needs them** (29 December): what makes no flonum need not print one, see
  [TYPES](TYPES.md#kinds-that-nobody-makes). And `write` of a symbol does not read its name as a number any more to see whether it looks like one: a recognizer without
  arithmetic does (lib/r7rs/write.scm). A program of one line with `--whole`, before and after; processor time of `bin/tower` with all of gcc, without ccache, and the stripped executable:

| | lines of C | | seconds | | KB | |
|---|--:|--:|--:|--:|--:|--:|
| `(write 'hello)`, R7RS | 59,081 | 31,954 | 22.4 | 10.3 | 746 | 387 |
| `(print 'hello)`, core | 27,233 | 20,900 | 9.3 | 6.4 | 376 | 294 |

  Of what is left in the R7RS program, by the procedure through which it comes in: the message of an error that nobody handles, with the values of the variables and the lines of the backtrace, 14,000 lines (`%trap` 4,100, `show-frames` 2,900, the printer of
  core 2,300, `r7:uncaught` 1,000 ...); the printer of R7RS, 2,900.

## Why some programs were slower than elsewhere (27 December)

Eleven programs of ecraven's suite and four of `bench/` where another system, or C, was ahead. The profiles are samples of the program counter; the shares
of time, unless "instructions" is said, are of what a program took before the change.

| cause | share of the time | where | what was done |
|---|---|---|---|
| GCC loads two arguments or saved variables at once (SLP vectorization), which have just been stored one by one: the processor waits until both are in the cache | 30% quicksort, 16% parsing, 14% matrix, 8% kdtree | wherever arguments pass through memory | `no-tree-slp-vectorize` in vm.h; counted loops are vectorized as before |
| lifted procedures with many free variables: loops of calls pass on all of them through memory | 35% parsing (with the next) | recursive descent, automata, nested loops with calls | they are closures (`worth-a-closure`, src/lower.scm) |
| each captured variable is saved in the frame and loaded again | above | closures that call | the frame keeps the closure (`pack-captured!`, src/live.scm), if all it holds is still needed |
| global procedures taken for not yet defined | 40% conform | procedures mentioned in what a definition only makes, as in `(define get (make-getter 1))` | `find-early-reads!` (src/optimize.scm) knows what a definition runs |
| the test for interruptions, in each round | 20% takl | tiny loops in direct functions | once in four rounds, as elsewhere |
| `read-char`: a call with a frame for each character | 25% wc | loops that read characters | it is a leaf now: leaves may use a low-level procedure that says with its result whether it has changed anything (src/leaves.scm) |
| tests of an index, of the end and for interruptions in each round | 31% matmul, 12% sieve, 10% spectral-norm, 10 to 23% sha256 | loops over vectors and strings | counted loops (src/counted.scm) are no longer only for vectors of doubles |
| calls of unknown procedures, and the frames around them | the procedures that consist of them take 65% in quicksort and, roughly, 80% in lattice, 50% in matrix, 10% in conform | | not here, but by the loops around unknown calls: DIRECT.md |
| the collector | 36% of the instructions of graphs | | not touched: no generations |
| three loads of memory that is not in the cache for each word (index, entry, string), against two in C | 70% word-count | tables with more than some 10000 strings | nothing: to put a part of the hash into the index would save the third only for other keys |

All of it together, over the version that has the loops around unknown calls already (`tools/compare-times`, 8 executables each, least of 3 runs, load 9 to 15): the eleven programs and six others of
ecraven's 0.848 +- 3.7% (parsing 0.56, conform 0.60, ack 0.63, ntakl 0.66, takl 0.68; the others within the noise, none shown to be slower), bench/ 0.938 +- 1.5% (matmul 0.58,
spectral-norm 0.88, binary-trees and sieve 0.90), bench/real 0.984 +- 3.8%, no difference shown.

The eleven programs then take 1.03 times as long as the fastest of Tower, Chez 10.4.1 and Bigloo (`-O6`, its C with `-O3`), in the geometric mean; tools/r7rs-benchmarks, a tenth of
the iterations, least of 5 runs, load 7 to 19: wc 1.21 (Chez), lattice 1.08 (Bigloo), parsing, fibfp and takl 1.03 (Bigloo), quicksort and graphs 1.01; conform, ntakl, matrix and ack 1.00.

Tried, and not kept:

- **Direct functions for procedures on flonums.** `fibfp` becomes one, and takes the same time: probably what counts is the way
  of each number from a double to a word and back. ecraven's nucleic took 1.2 times as long, in two measurements.
- **Counted loops in which an element decides the way**, leaving them when it is the other one. ecraven's graphs took 1.17 times as long, `bench/quicksort` 1.35.
  Such loops are left soon, and all that was computed before them is lost.
- **Other options for GCC** (one was kept: see the end), over the twelve programs of `bench/real`, six of ecraven's and two of `bench/` (one executable each, least of 11 runs by turns, busy
  machine):

  | | bench/real | the other eight | size |
  |---|--:|--:|--:|
  | `-O3` | 0.963 | 0.918 | +33% |
  | `-O2 -march=x86-64-v3 -ffp-contract=off` | 0.996 | 0.980 | +0.6% |
  | `-O2 -fno-pie -no-pie` | 0.994 | 0.978 | +18% |

  Single programs are uncertain by 5 to 10% here. The passes of `-O3` that cost no size (`-ftree-partial-pre -fsplit-paths -fgcse-after-reload
  -fpeel-loops -funswitch-loops`: at most 1%) showed no difference in any program, measured with `tools/compare-times`. So what helps is what makes the code larger, inlining and copies.
  An option for a newer processor was not made, as it would not pay.

  **`-O3` for the program and its modules only**, the library and the runtime with `-O2` as before, makes executables 4% larger (pratt, json), and that is what
  is done now, but for `--whole` and `-g`. With `tools/compare-times` (8 executables each, least of 3 runs, load 12 to 18): all 57 of ecraven's 0.943 +- 3.0%, bench/real 0.978 +- 4.2%.
  Shown to be faster: ack 0.63, tak 0.80, gcbench and ntakl 0.83, cat 0.87, quicksort 0.88, ctak 0.89, sumfp 0.96; slower: earley 1.08, bv2string 1.07, mbrotZ 1.03.

## Inlining in the IR

What src/inline.scm does is in [PIPELINE.md](PIPELINE.md). Instructions of the program itself, counted by `tools/count-blocks` without the runtime, before and after (29 December):

| | | | | | |
|:--|--:|:--|--:|:--|--:|
| ray | -10.1% | query | -1.5% | rsa, squeeze, json, dynamic | 0 |
| matrix | -4.6% | sheet | -1.1% | earley, graphs, nqueens, browse, puzzle | 0 |
| maze | -3.8% | pratt | -0.9% | peval | +0.3% |
| nboyer | -2.5% | infer | -0.7% | lattice | +0.7% |
| conform | -2.4% | diff | -0.4% | | |
| kdtree | -0.3% | events, markdown, minilang | -0.2% | | |

The mean of the 25 programs is -1.2%, and the C of the compiler, for the same source, is 2.5% shorter: 31.8 instead of 32.6 MB. With the back end from before, which copied what follows a join, it was -1.4% (lattice -4.6%, matrix -6.8%),
and 1.0% more C.

What was tried on the way, each counted on the same 25 programs, with the back end from before:

- **Larger copies.** At most 12 operations instead of 5: -1.5% instead of -1.4%, and the compiler's C is 4% larger. 20 is larger again.
- **A loop into the middle of another procedure**: sheet +19%, squeeze +8%, puzzle +5%. A loop in a procedure of its own can be a leaf, a function of C with all in registers; and variables that live across it do not take
  registers from it. So loops only move into tail positions.
- **Into a procedure that is a leaf**: json +6%, as `write-char` was none any more. Now this is taken back.
- **Leaving the compiler's own rare calls alone** (`%detached`, two operations): 1.3% more C, as a call ends a segment. So a very small body is less C than its call, however rarely it runs.
- **Procedures that call themselves**: only the first of many calls is saved, and up to the limit the body is copied again and again. The compiler's C grew from 49 to 140 MB, without this rule and the next one.
- **Several results, with calls inside, not in tail position**: the back end copies what follows for each segment that comes there, 93 instead of 75 MB. Measured before the back end shared what follows a join ([LOWER-IR.md](LOWER-IR.md)).
  Tried again with the cut: for bodies of up to 5 operations, no program of the 25 has other counts (lattice: one million of 3,307), and the compiler's C is 0.6% longer. So the rule stays.

## What the IR still repeats

Before building more passes for the IR, we have counted what they could remove: in the IR of the compiler (52,000 operations, 20,700 tests, 12,600 allocations), and in that of the 12 programs of bench/real without the library.

| | compiler | bench/real | |
|:--|--:|--:|:--|
| a field is read again, nothing written between | 1357 | 177 of 6176 operations | gcc finds these itself, but for 97 and 52 with a call between |
| an allocation that does not leave its procedure | 118 | 31 of about 1200 | |
| a test whose result is known from an earlier one | 36 | 27 of 3323 | the facts have found the others |

So common subexpressions, escape analysis and further implied tests are not worth a pass now. Without what gcc finds, that is less than 1% of the operations and tests; of the allocations 1% and 3%. These are places in the code, not how often they are executed.

## Procedures with any number of arguments (29 December)

    (define (add a . l) (if (null? l) a (apply add (+ a (car l)) (cdr l))))
    (add x 1 2)

A benchmark of Gerbil, `ray`, was 2.8 times slower than with Gambit since `(##fl+ a b c)` made a list, which `apply` took apart again. But whoever compiles `(add x 1 2)` knows
that there are three arguments. So a global procedure with a rest parameter gets a clause for each number of arguments (up to 6) where the list is not needed: `computed-clauses` in
src/expand.scm, with `clauses-for` in src/clauses.scm, which did this for local procedures and the clauses of `case-lambda`. New is that the list may also be handed on: if its elements are known,
`(apply f x l)` is the call `(f x element ...)`. Here the clauses are `(a)`, `(a b)`, `(a b c)` ..., each calls the one before it, and what is left of `(add x 1 2)` is two additions.

| ns for a call, the same machine | before | after |
|:--|--:|--:|
| `(add x 1 2)` | 14.8 | 0.4 |
| `(sum x 1 2)`, a `case-lambda` whose last clause is `((a b . l) (apply sum (+ a b) l))` | 5.6 | 0.4 |
| `(opt x 1)`: `(define (opt a . b) (let ((b (if (pair? b) (car b) 10))) (+ a b)))` | 1.0 | 0.4 |
| `(biggest x 1 2)`, which loops over its list: as before | 2.7 | 2.7 |

The procedure as it was written stays, for all other calls; messages and `procedure-parameters` show only that. The copies have at most 100 operations together; the C of the compiler
grows by 0.4% (with 200: 3%). (One thing was overlooked until 30 December: in the core `(exit 1)` then calls `exit:clause2`, and the analysis of types knew only by the name `exit` that it does not return. So
`(if (flonum? x) x (exit 1))` could be anything, and fields of records that hold only such values were no longer raw doubles. `never-returns?` in src/places.scm.) If the list is wanted for one argument already, there are no clauses. `tower --to core` shows the clauses.

## Types of records come first (30 December)

After `(define table (make-table read-it))`, all that `read-it` mentions and that is defined later may be read too early, as far as the compiler can tell. Such a variable is read and tested each time, and what a
test of a type has told is forgotten, as the variable with the type could change. But the type of a record is made of constants, and its constructor, predicate and accessors depend on nothing but the type. The program
defines them first now (`types-first` in src/optimize.scm). In a small example, eleven tests of a type became one. It was found in our reader for Gerbil, which tested its port seven times for each character. ecraven's programs have
no such definitions, and nine of them take the same time as before.

## Start-up of a page (30 December)

The web app of Gerbil's tutorial at `--level small`, from `WebAssembly.instantiate` to the last element that it shows, 1x and 4x slower CPU (Chromium's
throttle), medians of 15 runs, headless, a local server, the machine loaded (load 5 to 10).

| engine | first visit | reload |
|---|---|---|
| Chromium 157 | 35 ms (150) | 6 to 7 ms |
| Chromium, everything compiled up front (`--no-wasm-lazy-compilation`, a switch for testing) | 14 ms (61) | |
| Firefox 160 | 9 to 12 ms (no throttle) | 5 to 6 ms |

*What costs.* Chromium compiles a function when it is first called, on the main thread: 2,376 of the program's 11,897 functions at start, 481 KB of bodies,
15 ms of baseline compile (V8's `--trace-wasm-compilation-times`). None is large (median 118 bytes, none over 4 KB); the time goes with the bytes, about
30 µs per KB. Firefox compiles the whole module while it downloads (`compileStreaming`: 25 ms with the fetch). Within a browser session the compiled module
is kept; after a restart all is compiled again (the code cache on disk holds optimised code only, and a start makes next to none). The default level has
2,755 functions, 633 KB, and starts in 53 ms.

*What does not pay.* Leaving out the calls that report errors (1% of the bytes compiled at start) or the code that restarts after a test for space (7%).
Deferring single top levels: most of their time is the first call of code that the program calls anyway. The library's part before the first top level is
1.4 ms. A page cannot ask for functions to be compiled ahead: compilation hints are a proposal that no browser reads.

*How to measure.* Count and bytes from the trace above, in a new profile each time. Time each top level only in a build like the one that is shipped: probes
after top levels can keep `eval` in the program (8.4 MB instead of 2.6), and probes themselves add to the time. `tests/gerbil/webapp/measure.js` gives
download, compile, start and two reloads in any engine.

## Dead ends

- **A case for flonums in line where `x` is compared with an exact constant**, `(> x 7)` in R7RS programs. Only fixnums are; a
  flonum takes a call, 80 instructions instead of 16. The case is five lines in `cases` (src/arithmetic.scm), with the constant
  made a flonum by the compiler, and costs programs 64 to 1344 bytes, at most 0.2%, and the library nothing. But of
  ecraven's simplex, ray, mbrot and nucleic, none executes fewer instructions with it (2% of the iterations, 429, 246, 247
  and 343 million). It would be worth it for a loop whose time goes into such comparisons.

- **Late space tests** (branch `space-tests`). In `(+ (fib ...) (fib ...))` of an R7RS program only the
  path for flonums takes space, for a box, and yet every return tests. Testing on that path
  only, by putting the popped frame back, saves 5 of 44 instructions for each call of fib, about 6% of
  the time. It works, but takes 75 lines of analysis to know where one may still go back.
  For slow paths that call a procedure, C above does it without going back; for boxes the test remains.

- **A higher inline limit for all procedures** (20, 28, 40): the C code of the compiler grows by
  2.5%, 8%, 9%. Of sha256, spectral-norm, nbody and bytecode only the first two gain,
  and these gain as much from the limit for leaves.
- **Shifts and wrapping operations without type tests** (sha256): fewer checks to read, but no
  difference in time, 1.07 and 1.05 s.
- **Keeping `rbp` out of the C compiler's hands** (`-ffixed-rbp`), as segments save it only for
  calls on their slow paths: 5% fewer instructions in ack, none in fib, no difference in
  time beyond the noise. bytecode was 24% faster in one run and 6% in the next, with the same
  number of instructions: that is the placement of the code, not the flag.
