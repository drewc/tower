# What would make our programs faster?

[REAL.md](REAL.md) has the same question for twelve programs of everyday kinds, where library and runtime weigh more.

A study, December 2026. Nothing here is built. "Measured" means counted for this page, on our generated C; what is from a paper or from other sources
has a number in brackets; what is neither is called a guess. The machine was busy (load 20 to 30), so we counted instructions and did not take times.

## 1. Type checks: remove them ahead of time, at run time, or with a profile?

**In short.** If no test for types, indices or overflow could ever fail, and no slow path of arithmetic were in the way, the code of programs that work on lists and trees
would execute 14 to 20% fewer instructions, and loops over vectors and numbers 12 to 68% fewer (measured, 15 programs). In time it is less, 0 to 14% and 10 to 50% (below): static basic block
versioning removed more than half of the tests and gained about 10% [1]. Of the tests that ecraven's programs execute, 23% ask about a value that has one type in the whole run, though no simple
analysis can prove it. **But for a single test for a pair or a fixnum, the guard of a JIT compiler is the same test.** A guess only wins if one guard takes the place of several tests, or if it
allows something else, such as inlining. So: ahead of time, first inside procedures and above all in loops, then two versions where paths meet, then types across calls inside a module; no JIT compiler
now. Its best case is the calls of unknown procedures, and few programs live from these.

**What is there to gain?** We took the C of programs from ecraven's collection (`--whole`, small inputs) and told gcc, with `__builtin_unreachable()`, that some things never
happen. Then the tests for them disappear, with all that they keep gcc from doing. Instructions of the program's own code, relative to now; own code is its share of all:

| loops | no test fails | and no slow arithmetic | own | | others | no test fails | and no slow arithmetic | own |
|---|--:|--:|--:|---|---|--:|--:|--:|
| puzzle | 0.39 | 0.32 | 99% | | conform | 0.80 | 0.80 | 98% |
| array1 | 0.46 | 0.34 | 60% | | nucleic | 0.81 | 0.80 | 66% |
| sum | 1.00 | 0.50 | 100% | | maze | 0.90 | 0.80 | 91% |
| simplex | 0.72 | 0.59 | 69% | | nqueens | 0.94 | 0.81 | 100% |
| fft | 0.76 | 0.60 | 99% | | dynamic | 0.86 | 0.84 | 17% |
| quicksort | 0.83 | 0.73 | 96% | | browse | 0.85 | 0.85 | 57% |
| matrix | 0.85 | 0.81 | 94% | | earley | 0.90 | 0.86 | 75% |
| ray | 0.90 | 0.88 | 63% | | | | | |

- This is the most that *any* removal of tests can give. "No slow arithmetic" drops only the calls that this run never made.
- We checked that gcc does not drop work instead of tests: with a counter in each turn of each loop that it cannot remove, puzzle, array1 and matrix make the same number
  of turns in both variants (puzzle: 824546 turns, 45.9 and 18.9 instructions each), and vectorizing and unrolling play no part.
- A bound for profiles, and for JIT compilers that inline nothing new: also drop every branch that this run did not take. nqueens 0.56, puzzle 0.25,
  nucleic 0.67, quicksort 0.70, maze 0.71, conform 0.77, browse 0.82, dynamic 0.83, earley 0.84. It needs a perfect prediction and guards that cost nothing, and it drops branches of
  the program itself, so it is too good. gcc's own profile feedback on our C: 0.95 to 1.05.
- **Time gains less than instructions**, as processors predict these tests well. CPU time of the same variants, relative to now, of the whole program with its library and collector (some 0.35 s each, by turns, the
  least of 9 runs; the machine was busy, so differences below 0.05 mean nothing):

| loops | no test fails | and no slow arithmetic | | others | no test fails | and no slow arithmetic |
|---|--:|--:|---|---|--:|--:|
| puzzle | 0.53 | 0.51 | | conform | 0.86 | 0.86 |
| array1 | 0.72 | 0.70 | | nucleic | 0.89 | 0.89 |
| sum | 1.43 | 0.65 | | browse | 0.91 | 0.92 |
| fft | 0.82 | 0.74 | | maze | 0.92 | 0.89 |
| simplex | 0.85 | 0.77 | | nqueens | 1.03 | 0.92 |
| matrix | 0.93 | 0.89 | | dynamic | 0.97 | 0.95 |
| quicksort | 0.94 | 0.90 | | earley | 1.00 | 1.02 |
| ray | 0.97 | 0.94 | | | | |

  So whoever removes all tests, by whatever way, makes loops over vectors and numbers 10 to 50% faster, and other programs at most 14%, some not at all. (sum: a loop of a few instructions, for which gcc found
  worse code without the test than with it.)

### Who could remove which test?

Branch `facts` counted all tests executed (tools/count-checks, a89906c; in our C, before gcc removes any) and classified them by a flow analysis of the whole program (0-CFA, base e30d934; long programs were cut off after 12 s). Mean share of the
tests of a program, in %:

| | bench/ (16, core language) | ecraven (53) | who can remove it |
|---|--:|--:|---|
| repeats what is known in the same activation | 35 (13 surely) | 23 (14 surely) | analysis inside a procedure; everybody needs it first |
| polls and tests for space | 16 | 28 | nobody: how many are needed is a matter of design (section 6) |
| overflow, index | 25 | 10 | ranges, inside a procedure. Types do not help |
| types follow from the whole program | 15 | 12 | flow of types between procedures; a JIT too, with guards |
| several types in the run | 0.4 | 4 | nobody |
| only the types of the input decide | 5 | 0.1 | a guess |
| **one type in the run, not provable** (`u`) | 4 | **23** | *here the two ways differ* |

An earlier version of this page would have changed its mind if more than 20% of the tests depended on the input only. In its sense, `u` meets that, so the condition is argued anew here: what counts is
not whether a guess would be right, but whether it saves anything. So we asked where the values in `u` come from, following parameters back through all known calls (54 programs, mean, % of all tests):

| the value | % | ahead of time | with a guess |
|---|--:|---|---|
| was just read from a pair, vector, record or global | 5.9 | nothing: this is its first test | a guard: the same test |
| is a parameter, and some caller may have read it from memory | 8.5 | if the caller has tested it, a version of the procedure that knows (some callers know the type: 3.4) | the same version, chosen by a guard; if nobody has tested it, a guard: the same test |
| is a parameter that callers computed, or got as the result of a call | 4.5 | after its first test, all that is computed from it is known: versions by type | the same |
| is the result of a call or of arithmetic, in this procedure | 3.1 | arithmetic: known on the usual path. Results: a version of what follows the call | a guard after the call: the same test |
| came through a call of an unknown procedure | 0.8 | nothing | a guard: the same test |

**The case for ahead of time.** At least 5.9%, at most 14.4% of all tests are the first look at a value out of memory. There a guess costs what it saves: the test is two or three
instructions, and so is the guard. Of the other 8 to 17% most are known to somebody at compile time: to the caller, or on the usual path. Two versions with a static choice remove these without any guard. This is what
[4] did at run time (from 60% to 94% of the tests), and most of it does not need the run: it needs versions at procedure entries, which `facts` excludes and step 3 below only has for types that *all* calls agree on.

**The case for run time.** One guard can replace many tests when it is about a *container*: "all elements of this vector are flonums" is one test before a loop, instead of one for each element (V8's element
kinds; "typed shapes" gave [4] 18 points of its 94). And it finds the few versions that matter, while a compiler must bound them blindly. Lastly it opens what types cannot: **inlining an unknown call**, some 60
instructions here (section 5). *Against* the first: containers of one type can also be marked ahead of time, as a representation, at the price of a test in each `vector-set!`.

**Unknown calls are the best argument for run time**, and the numbers cut both ways. They are more than 4% of the tests in 9 of 54 programs. We counted how many go to the same procedure as the last call from the
same place, which is what a guess would hit, and to how many targets the flow analysis narrows them:

| | conform | quicksort | matrix | deriv | lattice | scheme | cpstak |
|---|--:|--:|--:|--:|--:|--:|--:|
| same target as last time (own code) | 100% | 100% | 98% | 100% | 48% | 59% | 6% |
| exactly one target by analysis | 97% | 6% | 75% | 18% | 1% | 0% | 0% |

In conform and quicksort such calls are 81 and 48% of the instructions of the own code, if each costs 60: more than all tests together. In conform the analysis finds the target. In quicksort it does not, as the benchmark hides its
`less?` from compilers on purpose; real programs are not so mean, but they load modules, and then it is the same. In lattice, scheme and cpstak a guess fails too. So a profile that names
targets would win something real in quicksort, deriv and part of matrix: three programs of 54.

### The three ways

| | ahead of time, by analysis | at run time, from profiles (JIT) | ahead of time, with the profile of an earlier run |
|---|---|---|---|
| knows, and the others do not | what holds in *all* runs. So no guard is left, tests can move out of loops, and representations can change (raw doubles, no closure). Has time to think | types of this input; which procedure a variable holds; present values of globals; code of other modules and of `eval` | the same as a JIT, but about yesterday; and has time to think |
| cannot know | types of input; targets of most unknown calls; how often | anything for certain: a guard or a way back stays | this input: guards *and* the general version stay |
| checks removed, reported | static BBV with 2 versions: 54% and 62% (Bigloo, Gambit) [1]; type recovery in Chez: 60% [2] | lazy BBV, JavaScript: 71% [3]; across calls: 94% [4] | found none for a Scheme |
| time gained, reported | **about 10%** [1], with 2 versions as with 20 | 21% [3], and 14.5% more across calls [4], over a simple JIT without types whose tests cost more. Hopc, changing inline caches in the running machine code: fewer reads, **0% time** [5] | gcc's own feedback on our C, measured above: -5% to +5% instructions |
| code | with 2 versions about the same, in Bigloo smaller; with 20 up to 10 times [1] | only what runs: +0.2% [3], +2.2% [4] | larger where it is hot (measured: not) |
| compile time | up to 1.5 times with 2 versions, 22 times with 20 [1] | at run time: 1% more than that JIT took before [4]; Pycket spent less than 10%, in some programs more than 50% of the run compiling [6] | two builds and a run |
| compiler, lines | Bigloo: 8327, 746 of them for debugging [7]; Chez's type recovery: 2534, and 1547 for the lattice [8]; ours now: 540 in improve.scm for everything | Gambit's own code generator for x86-64: 8400 [9]; and profiles, guards and ways back on top | collecting and reading profiles, some 200, and guards: a guess |
| warm-up, memory | none | seconds in the worst case; the compiler (ours: 7.3 MB) in every executable | none |
| separate compilation | sees one module and the interfaces it uses | sees everything | one profile for each module |
| readable C | yes, there are two versions of some loops | no C at all | yes |
| same input, same bytes | yes | the executable yes, the code that runs no | yes, if the profile counts as input and is kept with the source |
| threads | nothing to do | code must be published to, and withdrawn from, processors that run it | nothing to do |
| debugger, backtraces | as now | must describe code that did not exist when the program was built, and go back to the general code in the middle of a procedure | as now |
| replay | as now | logs count space tests (`COUNTED` in vm.h), so either all versions make the same tests, or the log says when code was exchanged | as now |

Two more observations:

- **We already bet, without a JIT.** Direct functions ([DIRECT.md](DIRECT.md)) assume fixnums, have a way back to the general code in the middle of a computation, and stop betting
  for 1000 calls after they lost. And the split for flonums ([FLONUM-LOOPS.md](FLONUM-LOOPS.md), change 3) *is* basic block versioning with two versions, for one
  type and only at joins. "Numbers are most often fixnums" is right so often that a profile has little to add.
- **The leaders of ecraven's table use neither.** In his results the geometric means relative to Gambit are Chez 0.81, Loko 1.22, Bigloo 1.34 [10]. Chez
  has type recovery inside procedures; Bigloo has static BBV, but its switch is off by default [7]. Guile, which has a JIT (without profiles: from memory), takes 2.06.

### Doors, typed parts, and what they are worth (question 19)

Counted in four of the real programs (bench/real, inputs of about a tenth, one run each, compiled whole). The C is made once; then groups of tests get the answer that they
always gave in this run as a constant, gcc compiles again, and the instructions of the program are counted (without the runtime's). So these are **upper bounds**: nothing is built, and
what makes a test needless may cost something itself. Time was not measured. Instructions saved, in percent; 1 to 5 add up, each counted after the ones above it:

| | diff | markdown | pratt | query | what could do it | code |
|---|---|---|---|---|---|---|
| 1. known in the procedure, but lost at a join or loop | 7.4 | 0.5 | 0.4 | 0.4 | (a) two versions of loops and joins | + |
| 2. **proved by types over the whole program** | 6.8 | 7.0 | 4.2 | 4.5 | (b) one analysis, then nothing at run time | **-** |
| 3. the caller, or who returned the value, had tested it | 2.4 | 8.3 | 1.9 | 1.9 | doors, or a version for each kind of caller | + |
| 4. always the same in this run, nothing proves it | 6.9 | 12.2 | 13.6 | 9.5 | (c) profiles, with guards; or a promise of the programmer | + |
| 5. indices, overflow | 9.5 | 1.1 | 0.8 | 1.2 | ranges | |
| *(d) doors for parameters, counted alone* | *1.5* | *6.3* | *1.1* | *1.4* | takes from rows 1 to 3 | + |

**(d) Doors**: one body, two entries. Tests that a procedure surely makes on its parameters move to its start, and a caller that has proved them enters behind them. 27 to 35% of all
executed tests are on parameters, but only 4 to 9% are made on every way before any effect or other error, so that they could move without changing which error comes first. Of these, a
third to nearly all are known to the caller, tested there or proved by (b): 2 to 8% of the tests, in 25 to 40 procedures of each program. The others stand behind a decision, as `(if (null? l) ... (car l))`. Doors for results
were not built into this count; tests on results are 0.3 to 1.9% of all.

**(e) Statically typed parts**: procedures in which types over the whole program prove every test run 4 to 14% of the instructions (diff 6.5, markdown 13.6, pratt 4.4, query 10.8), those without
any such test 2 to 7%. 79 to 89% are in procedures where at least one test stays open. (In pratt 9% could not be attributed.) So these programs do not fall into a typed and an untyped part, and a second, typed language inside
R7RS would find little to work on by itself.

**Recommendation: (b), ahead of time.** It gives 4 to 7% in all four, removes code, and never chooses at run time. Doors come after it, if at all: they pay in one program of four, and part of what
they save, (b) saves, too (how much was not counted). (a) pays in one of four; do it only where a loop is seen to need it. For row 4, the largest, a JIT would have to earn its guards back; a promise
in the source (branch `hints`) costs nothing to try. Open for (b): how long the analysis takes, and that it needs all callers, so modules compiled separately, `eval` and the REPL keep their tests.

### What I would do, and what would change my mind

**Ahead of time, in three steps, and stop when a step gives less than 3% of the instructions of ecraven's programs:**

1. What `facts` does: facts inside a procedure, with ranges, that a slow call does not destroy. This is needed whatever comes later.
2. *Two versions* of a join or loop where the facts that arrive differ and the code after it tests them: `worth-splitting?` in improve.scm, for all types and not
   only flonums, under the same budget. This is static BBV with a limit of 2 for the part of it that we lack, some 100 lines (a guess), not 8000.
3. *Types of parameters and results* of procedures that are never used as values: all their calls are known in a module. First the join over all calls,
   as branch `field-types` does it for a whole program (12% of the tests); then a second entry for the callers that know more (up to 8% more).

No profile format of our own, and no JIT. I would change my mind if

- after steps 1 to 3, tests of values out of containers are still more than 20% of the instructions of several programs, and a version of these written by hand, with one guard for the whole container, is 10%
  faster in *time*, on a quiet machine;
- or inlining a procedure that is known only at run time gives more than 20% *time* in several real programs, tried by hand in the C, quicksort first. Even then I would first try the third way: a
  profile that names the targets, kept with the source, and one guarded copy;
- or programs that `eval` much, or live in the REPL, become important. There, gcc's fraction of a second is what hurts, and not the checks.

## 2. Stalin

A closed world: the whole program, no `eval`, no REPL, no separate compilation, and it was never meant to be a tool for development. It says of itself that it is often several times faster than
Scheme->C, Gambit, Bigloo and Chez of 1999, "much of this" due to analysis of the whole program and closure conversion [11]. In ecraven's table, on the 33
programs that it could run, it takes 1.39 times Gambit's time and 1.52 times Chez's, but is the first in 8, most of them with flonums (fibfp, mbrot, pnpoly, simplex) or `call/cc` (ctak, fibc) [10]. (We do not know with what
options.) "Hello world" took somebody 5 s to compile [12].

| what it does | what it gives | does it fit us? | the smallest version for our passes |
|---|---|---|---|
| Flow analysis: for each expression the set of its types and procedures | the base of all that follows | per module only; `set!` from the REPL and `,compile` must be able to break it | a join over all calls for procedures that never escape: step 3 above |
| Representation by type set: no tag where there is one type | raw doubles in records and vectors | the debugger and the collector rely on tagged words | exists: branches `raw-fields` (declared) and `field-types` (inferred): nbody 39% less time, 14 of 16 programs the same |
| Closures that disappear | "in half of the benchmarks" all of them, with all indirections [11] | yes | **we have it.** lower.scm makes each local procedure a jump, a lifted procedure, or a closure as the last choice. Measured in nine programs: their own code makes at most one closure in 5900 instructions |
| Variables that become global when only one instance can exist | nothing to pass and save | no: two threads can run the same procedure | one pointer to a block of the variables that never change, instead of each as a parameter: earley saves 10 words in each frame (the others 2 to 5); its main procedure hands 6 of its 9 parameters on unchanged. Only worthwhile if more programs look like this |
| Allocation on the stack or in regions, by lifetime | no collector | stacks are captured in constant time, so nothing may point into them | nothing. The collector takes 1% of cat, equal, parsing and ray; where it takes much (earley, 54% of the time) the objects do live long |
| Direct style, except where `call/cc` needs more | cheap calls | our stack makes `call/cc` cheap for everybody | direct functions and leaves: built |

So of Stalin we lack the flow of *types* between procedures, and little else.

## 3. Chez, Gambit, Bigloo

| | what it gives | us |
|---|---|---|
| **cp0** (Chez): inlines if what is *left after folding* is small, not if the procedure is; 5880 lines, mostly folding of primitives [8] | not measured alone | `small?` looks at the size before. A procedure that is large, but small for a constant argument, is not inlined, except when that argument is a procedure (`worth-specializing?`). Smallest version: try, measure, and take it back, under the same budget; 60 lines (a guess) |
| **Type recovery** (Chez, `cptypes`) | 60% of checks [2] | step 1 above; it also stays inside a procedure |
| **Closure optimization** (Keep, Hearn, Dybvig) | 57% of closures, 58% of their allocation; time **3.6%** on average, from 0 to 20% [13] | nearly nothing left to gain: see "closures that disappear" |
| **Registers saved once** (Chez: lazily, and kept in the frame over several calls: from memory) | | we pop a frame at each return, and save again at the next call. Measured: 26 to 54% of the words saved were in the frame just popped. Keeping them there would save 0.6 to 4.7% of the instructions (nqueens 0.6, nucleic 1.0, earley 2.8, maze 4.7), at the price of frames that several segments share. Not now |
| **Segmented stack**, `call/cc` in constant time | | we have the same, by other means |
| **Collector with generations** (Chez) | | branch `generations`, 160 lines: programs that spend their time collecting take 5 to 30% less. See section 5 |
| **Library written by hand** (all three; Gambit partly in C) | | **our largest gap**, see section 5 |
| **Flow analysis** (Bigloo, `Cfa`: 7717 lines [7]) | direct calls, no tags inside | step 3 above has the useful half |
| **Static BBV** | about 10% [1] | steps 1 and 2 |

## 4. If there were to be a JIT compiler

**Large parts exist.** `,compile` makes native code of the running program with gcc, and branch `adaptive` does so in the background. Each point where a space test can fail is a point where code
can be exchanged: all live values are in a tagged frame, whose layout the debugger knows. Direct functions show how to leave fast code in the middle.

**What is missing:** counters and types at calls and joins; guards; a table of what depends on which assumption, and stopping all processors to
withdraw code; descriptions for backtraces; and a code generator that takes milliseconds.

| code generator | size | speed of its code |
|---|---|---|
| gcc, as now | 0 | the best, after 0.2 to 1 s |
| templates that gcc compiles from our macros, copied and filled in ("copy and patch") | one template for each operation and place of its operands: 1666 for WebAssembly [14]. Our segments have the form that this needs: all in registers, tail calls, `preserve_none`. 600 to 1000 lines, a guess | 14% faster than clang -O0, 22 to 25% slower than -O1 to -O3 [14]: *slower than what we have ahead of time*, unless guards and inlining win more than that |
| our own assembler for x86-64 | Gambit's: 8400 lines [9] | between the two |

CPython took the second way: after three releases it is 4 to 12% faster than its *interpreter*, and the proposal to make it a supported part was withdrawn [15].

**For simplicity** it is the worst of all steps: a second implementation of each IR operation, that must have the same errors, space tests and frames; machine code that nobody can read; and a
program whose speed depends on its history. **Recommendation: none.** If the REPL needs faster compilation one day, templates are the way, *without* profiles: that is a back end, not a JIT compiler.

## 5. Where the time goes in ecraven's programs

Usual builds (separate, -O2), 2% of the iterations but at least one, one core. Instructions counted as in tools/count-blocks: of the program's own code, of our library, and of the runtime in C,
which is nearly all collector (libc is not seen). Collector: its share of the *time*, by its own clock; it is larger than its instructions, as it waits for memory. 48 programs:

| | programs |
|---|---|
| **own code** 90% or more | ack, diviter, divrec, fft, fib, fibfp, lattice, mbrot, nqueens, primes, puzzle, sum, sumfp, triangl |
| 60 to 90% | quicksort 90, maze 89, sboyer 88, bv2string 83, conform 83, matrix 81, scheme 80, mazefun 76, parsing 73, simplex 67, array1 66, nucleic 65, deriv 62, ray 61 |
| **library** 25% or more | equal 98, sum1 97, read1 96, pi 93, cat 86, chudnovsky 84, wc 78, slatex 78, dynamic 69, browse 59, peval 48, destruc 42, ray 36, fibc 34, deriv 32, nucleic 31, simplex 29 |
| **collector** 15% of the time or more | mperm nearly all, paraffins 85, gcbench 76, nboyer 61, earley 54 (input 13), graphs 47, array1 31, dynamic 22, sboyer 16 |
| start | 80000 instructions, less than 1 ms: nothing to gain |

Mean over programs: own code 61%, library 26%, runtime 13%. So **the library is worth as much work as the compiler**, and for the programs where we are behind it is worth more. `seed` compared times (preliminary,
busy machine, main 34b962e): ours was the best in the geometric mean, 1.37 times the fastest system of each program, Chez 1.48, Gambit 1.61, Bigloo 1.74. Where we need more than 1.5 times the fastest:

| | why | counted |
|---|---|---|
| wc 4.5, cat 4.5 | library: ports | 392 and 638 instructions for *one character*. `(read-char p)` makes two lists of rest arguments, looks at the kind of port, and peeks at the byte twice; `write-char` is no better |
| sum1 3.0, read1 2.7 | library: `read`, numbers from text | 97 and 96% in the library |
| equal 2.5 | library: `equal?` | 98% in the library, nearly all in the one procedure that counts its steps to survive circular data |
| browse 2.4 | library: `symbol->string` | 59% in the library; some 40% of all to copy the names of symbols, byte by byte, into new strings (sampled by `seed`) |
| ctak 2.6, fibc 2.5 | `call/cc` | whole pieces of the stack were copied back for one frame; repaired since, ctak 0.20 to 0.14 s |
| conform 1.9 | unknown calls | 2.5 M of them in 180 M instructions |
| parsing 2.1 | not studied | 73% own code, 25% library, hardly any unknown calls |
| dynamic 1.8, simplex 1.6 | library, arithmetic | 69 and 29% in the library |
| graphs 1.7, gcbench 1.6 | collector | 47 and 76% of the time |

What is executed for one character of cat (one `read-char`, one `write-char`): 17 calls, 11 frames with 18 saved words, 21 tests for space or interrupts, and 4 pairs, which are the lists of
rest arguments. No bignums, hardly any collector. So it is layers, not checks. For equal: 413 M calls and 213 M frames, 33 instructions for each call. `%equal-steps` is a recursion on trees that carries a
fixnum, but it does not become a direct function ([DIRECT.md](DIRECT.md)); why has not been studied. (How much the tests cost inside the library we cannot say: with the method of section 1 it does not
even start, as it relies on some of its own errors.)

**The four recursions** tak, takl, ntakl and ack (1.2 to 1.3) are one direct function each. A call of tak takes 34 of our instructions and 73 of Gambit's, but not less time. The reason, found by hand in
the C (it was known when this study ended, but not to its author): each call saves and restores up to six registers in memory, also the three of four calls that return at once. With the base case tested before
that, and at the call itself, (tak 32 16 8) takes 0.14 s of CPU instead of 0.33; C takes 0.17 and Chez 0.23. Branch `entry` builds this in a general form.

### The call of an unknown procedure

A loop that calls a closure `f` and adds its results, compared with the same loop without the call; instructions followed one by one in the running program (ptrace), all systems safe:

| | loop with the call | without | the call |
|---|--:|--:|--:|
| Tower | 74 | 14 | **60** |
| Gambit | 76 | 29 | **47** |
| Chez (optimize-level 2) | 43 | 20 | **23** |

Chez has put two constants into the code (the result of `f`, the number of turns), which saves it a load and a saved word; otherwise the three do the same. Where our 37 more go, read from the instructions: two tests for space and one for interrupts in each turn, with the
address of `vm` for each (some 14; Chez has one test, in the loop); clearing registers that nobody reads (6; A below saves only 2 of them here, as gcc then needs moves); taking the tag off code addresses (2, and 2 for the kind of the object); the number of arguments, and the fourth variable of the loop,
through memory (4); one more word to save, and moves between registers (the rest).

**Yes, it can be cheaper for everybody.** Three changes that know nothing of any program:

| instructions, own code | A: unused registers keep what they hold | A and B: a loop is tested once when entered, not twice | A, B and C: a return tests for space only on the rare path, if only that needs it |
|---|--:|--:|--:|
| the loop above | 0.97 | 0.95 | 0.88 |
| conform | 0.95 | 0.94 | 0.94 |
| quicksort | 0.97 | 0.97 | 0.96 |
| matrix | 0.97 | 0.96 | 0.96 |
| maze | 0.96 | 0.95 | 0.93 |
| nqueens | 0.97 | 0.97 | 0.95 |
| earley, browse | 0.97 | 0.97 | 0.96 |
| nucleic | 0.99 | 0.99 | 0.99 |

A is one line, but its instructions are the cheapest there are, so the time may not follow. What Chez does beyond this (the count of arguments in a register, one test for each cycle and not for each segment) changes the convention of calls
and the rule for space tests in RUNTIME.md: larger, and only after A to C.

**Tried and rejected: return addresses without adding and subtracting a tag.** Four bytes in front of each segment would make its own address end in 100, the tag (VALUES.md):

- `patchable_function_entry(4, 4)` beside `aligned(16)` puts them there (gcc 15 and 16, also with `-fPIC` and `-flto`; clang not tried). It saves about one instruction for each return, not the two that
  one expects, as gcc mostly loads the address into a register anyway: 1.6% fewer instructions in the code of a program, at most some 1.3% executed (an estimate), for 2 to 3% more code. And it lists each
  function in a section of its own, 32 bytes with the relocation, 490 KB for the compiler, which only a script for the linker takes out again.
- `asm(".p2align 4; .skip 4")` in front of each function is wrong without `-fno-toplevel-reorder`: gcc moves the functions, but not the bytes.

Too little for an attribute that ties us to one compiler, a linker script, and a check at the start of each program.

**Since then** a turn of such a loop is one segment, and the call is one comparison and a jump: 21 instructions with the procedure that is called instead of 47. See "Unknown calls,
and loops around calls" in [DIRECT.md](DIRECT.md).

### The call of a known procedure

infer calls `prune` from `generalize`: a frame with two saved values, and `prune` returns at once. x86-64 instructions without the two bodies, the arguments and the saved values, which are the same:

| | before | now | Chez 10.4.1, optimize-level 2 | what is left |
|---|---|---|---|---|
| test of the caller | 5 | 5 | 4 | the address of `vm`: branches `tls` and `quiet-poll` |
| frame: address, stack pointer, store | 3 | 3 | 3 | |
| jump | 1 | 1 | 1 | |
| test of the procedure that is called | 5 | **0** | 0 | made only on the ways that take space: `place-tests` |
| return: load, take off the tag, jump | 3 | 3 | 1 | rejected, see above |
| pop | 1 | 1 | 1 | |
| together | 18 | **13** | 10 | |

What follows the call may test once more (5). It does so only if it takes more on the heap than its `credit` (src/cut.scm); that removed 58% of these tests in five programs (infer, json, pratt, query, rsa: 20.7 million
are left of 49.7). Over the twelve programs of bench/real, `place-tests` saves 1.6% of the instructions (0.1 to 3.6%), `credit` another 0.5% (0 to 1.2%).

Since then most calls of procedures like `prune` make none of this: they are tried as a function of C first, see "Leaves" in [DIRECT.md](DIRECT.md).

## 6. The list

By (gain over many programs) / (lines). Lines of things not built are guesses. "Failed if" is meant for time on a quiet machine, over all of ecraven's programs and bench/.

| | what | evidence | lines | failed if |
|---|---|---|--:|---|
| 1 | Cheaper calls and returns: A, B, C above | measured: 3 to 7% of the instructions in seven programs, 1% in nucleic | 40 | mean below 1% |
| 2 | Characters: `read-char`, `peek-char`, `write-char` and the like with a short path (port known, byte in the buffer, below 128) | 392 and 638 instructions for a character; Chez needs a fourth of our time | 60 | more than 100 instructions for a character |
| 3 | Rest parameters that build no list for the usual numbers of arguments (branch `variadic`) | two lists for each `read-char`; `(min a b)` some 50 instructions | there | nothing outside ports and `min` |
| 4 | `symbol->string` returns one string for each symbol, made once (R7RS forbids to change it) | browse: some 40%. A guess for others | 20 | only browse gains |
| 5 | **Facts in loops**, with ranges (branch `facts`) | bound: 12 to 68% of the instructions in loops, 14 to 20% elsewhere; 23% of all tests repeat something | there | loops over vectors gain below 10% |
| 6 | Generations (branch `generations`), decided anew with programs that allocate much | 9 of 48 programs spend 16 to 100% of their time in the collector; before, such programs took 5 to 30% less. *Against:* in paraffins, mperm and earley much of it lives long, and there it may give little; writes cost up to 15% more | 160, there | graphs, gcbench and nboyer gain below 10% |
| 7 | `equal?`: find out why it is no direct function; then `read` and numbers from text | equal 2.5 times Gambit, sum1 and read1 3 times Bigloo; 96 to 98% in the library | 100 | still 1.5 times the fastest |
| 8 | Types of parameters and results in a module (step 3; `field-types`) | 12% of the tests; nbody 39% of the time, 14 programs of 16 nothing | 200, there | as before: only two programs gain |
| 9 | Two versions at joins and loops for all types (step 2) | up to 8% of the tests, from the table in section 1 | 100 | below 3% of the instructions |
| 10 | Unknown calls with one possible target, found by the flow in a module: a direct call, then inlining | 60 instructions each; one target for 97% of the calls in conform and 75% in matrix, but only 9 of 54 programs call much, and in four of these the analysis finds many targets. conform needs less: a small procedure that returns a closure, inlined where a global is defined, makes that global known | 150, on top of 8 | only conform gains |
| 11 | Try inlining, and measure what is left (cp0) | none here | 60 | code grows more than programs gain |

**Not worth it, by what we know:** gcc's profile feedback (-5 to +5% instructions, not timed), sharing closures (3.6% in Chez, we make hardly any), faster start, a JIT compiler now.

**For the owner to decide:** ahead of time, at run time, or with a profile (section 1); generations, if they make programs that write much slower.

## Sources

1. Melançon, Feeley, Serrano: Static Basic Block Versioning, ECOOP 2024. drops.dagstuhl.de/entities/document/10.4230/LIPIcs.ECOOP.2024.28
2. Adams, Keep, Midtgaard, Might, Chauhan, Dybvig: Flow-sensitive type recovery in linear-log time, OOPSLA 2011 (only the abstract, which has no times). michaeldadams.org/papers/fast_flow_sensitive_cfa
3. Chevalier-Boisvert, Feeley: Simple and effective type check removal through lazy basic block versioning, ECOOP 2015, 5 versions. arxiv.org/abs/1411.0352
4. The same: Interprocedural type specialization of JavaScript programs without type analysis, 2015. arxiv.org/abs/1511.02956
5. Poirier, Rohou, Serrano: An attempt to catch up with JIT compilers: the false lead of optimizing inline caches, 2025. arxiv.org/abs/2502.20547
6. Bauman and others: Pycket, a tracing JIT for a functional language, ICFP 2015. There, relative to Racket's old JIT compiler: Pycket 2.01 ± 0.77 times as fast, Bigloo 1.51 ± 0.33, Gambit 1.38 ± 0.28.
7. Bigloo 4.7b, `comptime/SawBbv`, `comptime/Cfa`, `*saw-bbv?*` in `Engine/param.scm`; lines counted with `wc`
8. Chez Scheme 10.4.1, `s/cp0.ss`, `cptypes.ss`, `cptypes-lattice.ss`
9. Gambit, a copy of June 2026: `_t-cpu*.scm` without arm and riscv, `_x86.scm`, `_x86#.scm`, `_asm.scm`
10. `all.csv` in ecraven's r7rs-benchmarks, computed here. His machine, his options.
11. Siskind: Flow-directed lightweight closure conversion, NEC, 1999. engineering.purdue.edu/~qobi/papers/fdlcc.pdf
12. A user's post, seen in a search result only: weak evidence
13. Keep, Hearn, Dybvig: Optimizing closures in O(0) time, 2012. schemeworkshop.org/2012/papers/keep-hearn-dybvig-paper-sfp12.pdf
14. Xu, Kjolstad: Copy-and-patch compilation, OOPSLA 2021. arxiv.org/abs/2011.13127
15. PEP 836, 2026. peps.python.org/pep-0836
