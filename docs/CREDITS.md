# Credits

Whose ideas are in Tower, and where. The rule: nothing is copied, unless it is a small piece of code that makes sense to copy, and
then its authors, file and licence stand beside it. What only inspired us is named, too: here, and in a comment where it is used.

## Who wrote parts of it

- **Drew Crampsie**: the elementary functions, correctly rounded without libm (lib/elementary.scm, tests/numbers/elementary.py; what they rest on stands at the top of the file);
  the back end for WebAssembly (src/wasm.scm, src/backend-wasm.scm, src/wasm-runtime.scm, runtime/wasm/, tests/wasm/, docs/WASM.md), pull requests 2 and 3, December 2026.
  That back end also showed what two back ends have in common: src/checks.scm.

## In the code

| idea | from | where |
|---|---|---|
| Evaluation by closures: `eval`, the REPL and procedural macros | Feeley, Lapalme: *Using Closures for Code Generation*, Computer Languages 12(1), 1987, pages 47 to 66 | lib/eval.scm |
| The collector | Cheney: *A Nonrecursive List Compacting Algorithm*, CACM 1970 | runtime/c/heap.c |
| The generational collector (`--gc=generational`) | new objects are collected often, and old ones seldom: Lieberman, Hewitt: *A Real-Time Garbage Collector Based on the Lifetimes of Objects*, CACM 26(6), 1983; Ungar: *Generation Scavenging*, 1984. Marks for cards: Wilson, Moher: *Design of the Opportunistic Garbage Collector*, OOPSLA 1989 | runtime/c/heap.c, vm.h, docs/GENERATIONS.md |
| Constants that nobody has written are not scanned: the system tells who writes to a protected page | Appel, Li: *Virtual Memory Primitives for User Programs*, ASPLOS 1991; Boehm, Demers, Shenker: *Mostly Parallel Garbage Collection*, PLDI 1991, where the same finds what has changed in the heap. That the collections went through all constants: Drew Crampsie found it, with large programs | runtime/c/heap.c (`struct constants`), docs/RUNTIME.md |
| Division of complex numbers | Smith: *Algorithm 116: Complex Division*, CACM 5(8), 1962 | lib/r7rs/complex.scm, runtime/c/vm.h |
| The shortest decimal digits of a flonum | Steele, White: *How to Print Floating-Point Numbers Accurately*, PLDI 1990; Burger, Dybvig: *Printing Floating-Point Numbers Quickly and Accurately*, PLDI 1996, which ours follows | lib/numbers.scm |
| Quasiquotation | Bawden: *Quasiquotation in Lisp*, 1999 | src/r7rs.scm |
| Patterns of macros | Kohlbecker, Wand: *Macro-by-Example*, POPL 1987 | src/patterns.scm |
| Specialization | partial evaluation: Futamura, 1971; Jones, Gomard, Sestoft: *Partial Evaluation and Automatic Program Generation*, 1993 | src/specialize.scm, docs/SPECIALIZE.md |
| Processors that steal threads from each other | work stealing: Blumofe, Leiserson: *Scheduling Multithreaded Computations by Work Stealing*, FOCS 1994 | runtime/c/scheduler.c |
| Flonums inside of tagged words | Melançon, Serrano, Feeley: *Float Self-Tagging*, 2025 | runtime/c/word.h, docs/VALUES.md |
| Hygiene | Flatt: *Binding as Sets of Scopes*, POPL 2016. Some names of syntactic forms are Racket's | src/scopes.scm, docs/EXPANDER.md |
| Continuations that become jumps | `block` and `return-from` of Common Lisp; CMUCL (its internals manual, *ICR representation of non-local exits*) keeps local exits apart from the others, which alone need code at run time | src/lower.scm, docs/IR.md |
| Exits: continuations that only go down | Bigloo's `bind-exit` (its manual: valid only in its dynamic extent) and `block` of Common Lisp, where the programmer promises what our compiler finds; Steele, *RABBIT: A Compiler for Scheme*, 1978, for the question whether all uses of a procedure are known | src/downward.scm, runtime/c/control.c |
| Lists built from the front: tail recursion modulo cons | Friedman, Wise: *Unwinding Structured Recursions into Iterations*, 1975; Bour, Clément, Scherer: *Tail Modulo Cons*, 2021. What to do if the context is entered twice, copy it: Leijen, Lorenzen: *Tail Recursion Modulo Context*, POPL 2023 | src/forwards.scm |
| Leaves: the ways through a procedure that call nothing need no frame | Burger, Waddell, Dybvig: *Register Allocation Using Lazy Saves, Eager Restores, and Greedy Shuffling*, PLDI 1995, where registers are saved only on the ways that make a call | src/leaves.scm, docs/DIRECT.md |
| Pattern matching | the matrix algorithm: Wadler, in Peyton Jones, *The Implementation of Functional Programming Languages*, 1987 | lib/macros.scm |
| All schedules of threads | source sets: Abdulla, Aronis, Jonsson, Sagonas, POPL 2014; bounds: Musuvathi, Qadeer, PLDI 2007, and Coons, Musuvathi, McKinley, OOPSLA 2013 | lib/explore.scm, docs/REPLAY.md |
| Regular expressions in linear time | all threads of the automaton at once: Thompson, *Regular Expression Search Algorithm*, CACM 1968; the best first, with their groups: Rob Pike's matcher, as Russ Cox describes it | lib/regexp.scm, docs/REGEXP.md |
| Libraries lib/srfi | the interfaces are those of the SRFI documents and their authors, srfi.schemers.org; the code is ours. `vector-unfold!` of SRFI 133 does as Chibi Scheme where the text is silent | lib/srfi |
| Tests of ranges once before a loop | Rajiv Gupta, *Optimizing array bound checks using flow analysis*, ACM LOPLAS 1993; loops without tests between two with them: Java's HotSpot compiler | src/counted.scm |
| Both ways of an `if` in a loop, then a choice | J. R. Allen, Kennedy, Porterfield, Warren, *Conversion of Control Dependence to Data Dependence*, POPL 1983 | src/counted.scm |
| Sums side by side, only if the program permits it | that a compiler may do this only with permission: `reduction` of OpenMP, `-fassociative-math` of GCC | src/counted.scm, src/declare.scm |
| Code for newer processors in the same program, chosen when it runs | function multiversioning: `target_clones` of GCC | src/counted.scm, runtime/c/vm.h |
| Jump threading | Mueller, Whalley, *Avoiding Conditional Branches by Code Replication*, PLDI 1995; GCC and LLVM do it | src/thread.scm |
| Expressions about whole vectors | array languages, from APL, Kenneth Iverson, 1962; that such an expression is one loop: loop fusion, and the expression templates of C++, Todd Veldhuizen, 1995 | lib/tower/vectors.sld |
| Vectors of raw doubles, and raw doubles in records | the interface: SRFI 160, John Cowan and Shiro Kawai; the idea: Gambit's `f64vector` and flonum fields of structures (Marc Feeley and others), read and not copied | lib/srfi/160/f64.sld, src/places.scm, docs/FLONUMS.md |
| Which thread runs next | that a thread which was waiting goes before one that computes, until it has used up its time slice: the `boost` of Gambit's threads, Marc Feeley, `lib/_thread.scm`, read and not copied, and SRFI 21, *Real-time multithreading support*, 2001, by the same author; ours are three classes instead of numbers. One queue for the threads whose time slice is over: as the scheduler of Go does (Dmitry Vyukov and others, `runtime/proc.go`, from memory). | runtime/c/scheduler.c, docs/THREADS.md |
| Threads with time limits, mutexes that are abandoned, priorities | the interfaces and what they promise: SRFI 18 and SRFI 21, Marc Feeley, 2001; base priority, boost and quantum, and what a thread inherits: his `lib/_thread.scm` in Gambit, read and not copied; priority inheritance: Lui Sha, Ragunathan Rajkumar, John Lehoczky, *Priority Inheritance Protocols*, 1990 | lib/priorities.scm, lib/srfi/18.sld, lib/srfi/21.sld, runtime/c/scheduler.c |
| `,apropos` of the REPL | the idea: `apropos` of Gambit (Marc Feeley and others) | src/apropos.scm |
| Tests of threads: is there an order that explains this history? | linearizability: Maurice Herlihy, Jeannette Wing, TOPLAS 1990; the search: Wing, Gong, *Testing and Verifying Concurrent Objects*, 1993; to remember the states seen: Gavin Lowe, *Testing for Linearizability*, 2017; the stack without locks: R. Kent Treiber, 1986 | tests/smp |
| Random numbers for `select` | George Marsaglia, *Xorshift RNGs*, 2003 | runtime/c/system.c |
| A mailbox for each thread | `thread-send` and `thread-receive` of Gambit (Marc Feeley), after Erlang (Joe Armstrong and others) and Termite (Guillaume Germain, 2006) | lib/threads.scm |
| `(time e)`, a form that measures | Gambit (Marc Feeley) and Chez Scheme (R. Kent Dybvig) have it; what ours reports is what Gambit does |
| Line editing in the REPL | its keys and what they do: GNU Readline (Brian Fox, Chet Ramey) and Emacs; how little a terminal needs for it: linenoise (Salvatore Sanfilippo), known from its description; nothing copied | src/editor.scm |
| `,bench`: many rounds, the fastest and the mean | `timeit` of Python (Tim Peters) and `@btime` of BenchmarkTools.jl (Jarrett Revels) | lib/debug.scm | lib/macros.scm, lib/debug.scm |
| Control-flow graphs: placing blocks in layers | Sugiyama, Tagawa, Toda: *Methods for Visual Understanding of Hierarchical System Structures*, IEEE Transactions on Systems, Man, and Cybernetics 11(2), 1981; each layer by "pool adjacent violators": Ayer, Brunk, Ewing, Reid, Silverman: *An Empirical Distribution Function for Sampling with Incomplete Information*, 1955 | src/cfg.html |
| ... and their text | DOT, the language of Graphviz (Emden Gansner, Stephen North and others, AT&T Bell Laboratories); its look for loops and edges that go back guided ours. Nothing copied | src/cfg.scm |
| Declarations and promises | `(declare ...)`, its declarations and their scopes: Gambit (Marc Feeley), from its manual; `assume`: SRFI 145, Marc Nieper-Wißkirchen; `the`: Common Lisp, and that such a promise is tested in safe code and believed in other code: SBCL (from memory). Nothing copied | src/declare.scm, docs/HINTS.md |
| Arrays, so far only a judgement | SRFI 231, *Intervals and Generalized Arrays*, Bradley J. Lucier, 2022, and its implementation in Gambit by the same author; read, nothing copied | docs/ARRAYS.md |
| One back end for all targets, so far only a design | the idea, that the target chooses representations, and polls that return to a trampoline: the universal back end of Gambit, Marc Feeley, Eric Thivierge and others, `gsc/_t-univ-*.scm`, read and not copied; frames saved while functions return: Greg Pettyjohn, John Clements, Joe Marshall, Shriram Krishnamurthi, Matthias Felleisen, *Continuations from Generalized Stack Inspection*, 2005 | docs/UNIVERSAL-BACKEND.md |
| Hash tables that keep the order of insertion, and the table of identities in `lib/r7rs/data.scm` | the layout of Python's dictionaries, Raymond Hettinger's idea; Fibonacci hashing: Knuth, *The Art of Computer Programming*, volume 3, 6.4. Gambit's tables (`lib/mem.c`), too, get their order back at the first use after a collection; we measured against them | lib/hash.scm, lib/srfi/69.sld |
| Division of large integers | Burnikel, Ziegler, 1998, lib/digits.scm; by a constant: Möller, Granlund, 2011; by hand: Knuth, *The Art of Computer Programming*, volume 2, 4.3.1, algorithm D | lib/digit-loops.scm |
| Multiplication modulo a prime | Montgomery, 1985; Shoup's quotient and Harvey, 2014 | lib/digit-transforms.scm |
| Greatest common divisor of two words | J. Stein, 1967; Knuth, volume 2, 4.5.2, algorithm B | lib/digit-loops.scm |
| Square root of large integers | Zimmermann: *Karatsuba square root*, 1999 | lib/integers.scm |
| The name of a symbol as a constant string, not copied | Chez Scheme's `symbol->string` returns it, too (tried with 10.4.1) | lib/r7rs/strings.scm |
| Hash codes of texts, 8 bytes at a time | a multiplication, then the high half brought down, as in MurmurHash, Austin Appleby | lib/r7rs/strings.scm |
| Elementary functions, correctly rounded: two flonums as one number, small tables and short series | sums and products without loss: Møller, 1965; Knuth, TAOCP 2; Dekker, *A floating-point technique for extending the available precision*, 1971, with Veltkamp's splitting. Tables: Tang, *Table-driven implementation of the exponential* (1989) *and the logarithm function* (1990), TOMS; Gal, Bachelis, TOMS 1991. The code, coefficients and tables are ours | lib/elementary.scm |
| Reduction of angles | Cody, Waite: *Software Manual for the Elementary Functions*, 1980; Payne, Hanek: *Radian Reduction for Trigonometric Functions*, SIGNUM 1983. The split of pi/2 in pieces of 33 bits is the one of fdlibm (`pio2_1`, `pio2_2`, `pio2_3`, `pio2_3t` in `e_rem_pio2.c`), Sun Microsystems 1993 | lib/elementary.scm |

## Studied, with an influence on what we build or do not build

| source | what we took from it |
|---|---|
| Gambit (Marc Feeley and others) | we compare with it, and check that it can run our compiler with the same result (`make check-gambit`). Its compiler, read from the user's own copy, is also our largest test program (`tests/gambit-compiler`): nothing of it is in this repository |
| Gerbil 0.19 (vyzo and contributors), and the Gambit in it (Marc Feeley and others; with the changes of the Gerbil project) | programs in Gerbil, translated by its own compiler, are a test (`make check-gerbil`, `tests/gerbil`); its runtime, expander and compiler are read from the user's own copy, and compile themselves (`make check-gerbil-bootstrap`, docs/GERBIL.md); nothing of it is in this repository. The interface of `lib/gambit/gambit.sld`, names, order of arguments, numbers of subtypes and printed forms, is Gambit's, learned from its manual, `lib/_kernel.scm`, `lib/_nonstd.scm`, `lib/_io.scm` and `include/gambit.h.in`; the definitions are ours. `gambit-types.scm` lists the types of Gambit's structures and their fields, as Gambit itself printed them. The hash of symbols is FNV-1a (Glenn Fowler, Landon Curt Noll, Kiem-Phong Vo; public domain), as Gambit's; `equal?` on circular structures follows Adams and Dybvig, 2008 |
| Gerbil benchmarks (vyzo and contributors, https://git.cons.io/mighty-gerbils/gerbil-benchmarks, GPL 3) | 19 of ecraven's programs rewritten with types: `tools/r7rs-benchmarks` can run them from the user's own copy, nothing of it is in this repository. How that tool turns a program into one for Gerbil follows their `bench.ss` |
| Gerbil's benchmark of web servers, in the same repository, and gxhttpd (vyzo and contributors), a part of Gerbil 0.19 | the choice of workloads of `bench/http`: files of three sizes and a calculator, a connection for each request or kept ones, 1 and 4 workers, larger heaps for gxhttpd, Go and Node beside it. Read, nothing copied: servers, controls, load generator and `run.py` are ours. gxhttpd is measured from the user's own copy |
| ab (Apache) and wrk (Will Glozer) | a closed loop, each connection waiting for its answer, as in `bench/http/load.c`; from memory, nothing copied |
| nginx (Igor Sysoev and others) and Apache httpd | closing gently after an error, reading for a while what the client still sends (`lingering_close`): `socket-close-gently` in `bench/http/sockets.scm`; from their manuals |
| Go's modules (Russ Cox: *Minimal Version Selection*, 2018) and Rust's Cargo | the model of docs/PROJECTS.md, and its commands |
| Chez Scheme (R. Kent Dybvig and others) | the measure for calls and returns: docs/FASTER.md counts our instructions beside its. A procedure tests for space only on the ways that need it, as seen in the code that version 10.4.1 generates: `place-tests` in src/backend-c.scm. One test covers all frames of usual size of a procedure (M. Flatt and R. K. Dybvig, Compiler and Runtime Support for Continuation Marks, PLDI 2020): `credit` in the same file |
| Caml and OCaml (Xavier Leroy and others); Simon Marlow and Simon Peyton Jones, Making a Fast Curry: Push/Enter vs. Eval/Apply for Higher-order Languages (ICFP 2004) | the closure holds the number of its arguments, and the caller compares it with its own, instead of the procedure that is called: `TAKES` in runtime/c/word.h, `CALL_n` in runtime/c/vm.h. Known from the literature, not from their code |
| Siskind: *Flow-Directed Lightweight Closure Conversion* and the compiler Stalin, 1999; Shivers: *Control-Flow Analysis in Scheme*, PLDI 1988 | types that flow through a whole program: src/places.scm, in their simplest form, one type for each place (docs/TYPES.md) |
| Bacon, Sweeney: *Fast Static Analysis of C++ Virtual Function Calls*, OOPSLA 1996 | kinds of objects that no code of the program makes, whose tests are false: src/kinds.scm, docs/TYPES.md |
| Wegman, Zadeck: *Constant Propagation with Conditional Branches*, 1991; Tarjan: *Depth-First Search and Linear Graph Algorithms*, 1972 | facts and rewriting in one walk, here also through an inlined body; which procedures call themselves through others: src/inline.scm |
| Melançon, Feeley, Serrano: *Static Basic Block Versioning*, ECOOP 2024; Chevalier-Boisvert, Feeley, ECOOP 2015 | docs/FASTER.md: what versions by types can give |
| Farvardin, Reppy: *From Folklore to Fact*, PLDI 2020 | the return jump is not what makes calls slow |
| Flatt, Dybvig: *Compiler and Runtime Support for Continuation Marks*, PLDI 2020 | one-shot continuations that are found when they are returned to: why ours cannot be joined to the stack again, docs/RUNTIME.md |
| Sivaramakrishnan and others: *Retrofitting Effect Handlers onto OCaml*, PLDI 2021 | no stack test in small leaf functions: ours leave it out on ways that take no space and just return, `place-tests` in src/backend-c.scm |
| Gerbil Scheme, https://cons.io, by Dimitris Vyzovitis and others | read for ideas (docs/ROADMAP.md, *Ideas from Gerbil*); profiles of its compiler and of its benchmarks (gerbil-benchmarks) led to the table of dynamic bindings, the policy for small heaps, and clauses for rest parameters |
| Bélanger, Feeley: *A Scheme Foreign Function Interface to JavaScript Based on an Infix Extension*, 2021, and *A Foreign Function Interface between Gambit Scheme and CPython*, 2022 | foreign code by a switch of the reader, in the spirit of quasiquotation; a macro decides the meaning; splices are parameters of a function made once (docs/INFIX.md) |
| Gambit's reader of infix syntax (Marc Feeley and others; `lib/_io.scm`, `lib/_six`) | compared by size with ours (docs/INFIX.md) |
| DeVito, Hegarty, Aiken, Hanrahan, Vitek: *Terra: A Multi-Stage Language for High-Performance Computing*, PLDI 2013 | a typed low-level language inside of a dynamic one (docs/INFIX.md) |
| `inline-c` for Haskell (Francesco Mazzoli and others, about 2015; from memory) | types written at the result and at each spliced value (docs/INFIX.md) |
| Bigloo's `pragma` (Manuel Serrano); CHICKEN's `#> ... <#` (Felix Winkelmann; from memory) | C text in the middle of Scheme (docs/INFIX.md) |
| Keep, Hearn, Dybvig: *Optimizing closures in O(0) time*, Scheme Workshop 2012 | which free variables deserve a closure; ours only decides between lifting and a closure (`worth-a-closure`, src/lower.scm) |
| The names of what src/lower.scm does: contification, lambda lifting, flat closures, assignment conversion, A-normal form | Steele 1978, Cardelli 1984, Johnsson 1985, Kranz and others 1986, Dybvig 1987, Flanagan and others 1993, Fluet and Weeks 2001, Kennedy 2007 (from memory): docs/PIPELINE.md, *In the literature* |
| Chez Scheme (Dybvig and others) and Gambit (Feeley and others) | frames keep the closure instead of what it has captured; ours only if all of that is still needed (src/live.scm) |
| A review of Tower by Astra, 27 December 2026 | what the profiler does not show (docs/DEBUGGING.md), the door as the example for leaves (docs/DIRECT.md), the test for interruptions in the C (tests/compiler/polls.py) |
| GCC's manual, "Options That Control Optimization"; Gambit's INSTALL.txt (Feeley) | -O1 for large generated C: ours only for the compiler itself (docs/COMPILE-TIME.md) |
| Kirisame, Shenoy, Panchekha: *Optimal Heap Limits for Reducing Browser Memory Use*, 2022 (that the root is that of the live data times the rate of allocation: from memory) | the space between two collections, runtime/c/heap.c and docs/RUNTIME.md; that it grows slowly is ours |
| Gambit's `gsc` and its files `.o1` (Feeley and others) | `load` for machine code, docs/EXTENSIONS.md |
| Park, Miller: *Random Number Generators: Good Ones Are Hard to Find*, CACM 1988 (from memory) | `random-integer` of the stand-in for Gambit, tests/gerbil |
| ecraven's r7rs-benchmarks; Chibi Scheme's tests of R7RS (Alex Shinn) | measured and tested with; not part of this repository |
| Dybvig, Hieb: *A New Approach to Procedures with Variable Arity*, Lisp and Symbolic Computation 1990 (from memory) | that a list of arguments is not needed if it is only taken apart or handed on: src/clauses.scm |
| Peyton Jones, Launchbury: *Unboxed values as first class citizens*, FPCA 1991; Leroy: *Unboxed objects and polymorphic typing*, POPL 1992 (both from memory) | that a function can take and return raw numbers, beside a general version with words: src/doubles.scm. Ours is a guess that may be wrong, and stops |
| two tests of `letrec` with `call/cc` in `tests/r7rs/4-rules.scm`, tests of macros in `4.3-macros.scm` | Alan Bawden and Al Petrofsky, comp.lang.scheme |

docs/FASTER.md lists more papers, with what each of them says.

## To be completed

This page was begun on 25 December 2026 from the names that the sources mention. An idea that came from somewhere and is not named in the code is missing
here, too. Whoever wrote a part adds what it owes. On 26 December the user missed Feeley and Lapalme; a search for other
classic techniques found the collector, printing of flonums, quasiquotation, patterns, specialization and work stealing.
