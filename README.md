# Tower

(A working name.) A Scheme system, R7RS-small, that compiles to readable C, built from nothing but a C compiler. Three names occur in what follows:

- **Tower Scheme**: standard Scheme, R7RS-small, with our extensions: threads, declarations, C and more. That is what `tower` compiles, and what its REPL reads.
- **Pure R7RS**: the standard and nothing else, with `--r7rs`.
- **The core**: a smaller language with other rules, in which the system itself is written, with `--core`. Its compiler compiles itself, and
  also the front end for R7RS ([what is written in what](docs/R7RS.md#what-is-written-in-what)).

How they differ, and what works in which: [LANGUAGES](docs/LANGUAGES.md).

    $ make -j8                    # 2300 lines of C interpret the compiler, which compiles itself
    $ make quick                  # after a change in src/, lib/ or runtime/: some ten seconds, but nothing is proved
    $ bin/tower                   # read, evaluate, print: Tower Scheme; or --r7rs, --core, here and below
    $ bin/tower run prog.scm      # compile and run, at once
    $ bin/tower prog.scm -o prog  # a native program, compiling only what has changed
    $ bin/tower --whole prog.scm -o prog     # all at once, a slow build: for calls between modules in inner loops
    $ bin/tower --wasm prog.scm              # prog.wasm, for node and browsers: docs/BACKENDS.md
    $ make check                  # the tests for every day, about a minute
    $ make check-long             # all others: for each night, and really big changes

A program compiled without `--whole` is as fast: those in `bench/` execute the same number of instructions, within 0.1%, also with exact
numbers and as R7RS programs. Calls between modules cost more ([when to use `--whole`](docs/MODULES.md#what-it-costs)).

`make install PREFIX=directory` copies the compiler there: `bin/tower`, `bin/tower-r7rs`, the compiler for Scheme by itself, and all else in
`lib/tower`, with the loader for WebAssembly in `lib/tower/runtime/wasm/tower.js`. The directory can be moved or copied as a whole. It takes a C
compiler and make, also from a copy of these sources inside of another project. The C libraries that executables are linked with are compiled
there when first needed: in a directory that cannot be written, `TOWER_CACHE` says where. What needs this Makefile is not installed:
recording and replaying, and the generational collector for programs that load code.

New here? Take the [tour](docs/TUTORIAL.md), twenty minutes.

The build takes some 400 seconds of processor time, nearly all of them in gcc. It starts as many C
compilers at once as there are cores, whatever `-j` says; `JOBS=4 make` limits it. The tests take
much longer, about an hour of processor time.

While you work on the compiler, use `make quick`: some 30 seconds of processor time after a small change, as the last good compiler makes the new
one and gcc compiles only what differs ([how](docs/COMPILE-TIME.md#the-development-loop)). Before you commit, use `make`: the seed must write the same C, and the compiler must reproduce itself.
If `make quick` fails though the sources are right, say `make fresh`: then all starts from the seed.

`make check` is for every day: some of each of the suites, about a minute. `make check-long` runs all the rest: random programs, sanitizers, the heap checked at
each collection, the larger programs. It is for each night, before benchmarks, and for really big changes; if it finds something, `git bisect`
finds the commit. Both use as many processes as there are processors, and say at the end what took longest. The large suites consist of
parts, and each is a target, so one can repeat what matters: `make check-cli`, or `make check-compiler.ranges`; `tests/part compiler` lists them, and those
that are long with `--long`.

- **Bootstraps from source.** `seed/seed.c`, a simple interpreter, runs the compiler
  on its own source. The result compiles itself again, and must produce the same
  bytes. No binary or generated code is in the repository.
  `make reproduce` checks that every C compiler you have leads to the same bytes, in any directory.
- **Fast programs.** Procedures become C functions that tail-call each other with
  everything in registers; floating point values that do not escape are plain
  doubles. Seventeen small programs take 1.6 times as long as C, compiled with `gcc -O2`, on average
  (from 0.2 to 7 times): [results](bench/RESULTS.md), and [what they mean](bench/README.md). In ecraven's r7rs-benchmarks,
  it is on average the fastest of four systems on our machine, before Chez, Gambit and Bigloo: [table](bench/ECRAVEN.md).
- **Readable C.** The generated code is written with a small set of macros,
  explained in [runtime/c/word.h](runtime/c/word.h) and `vm.h`. See for yourself:
  `bin/tower -c prog.scm -o prog.c`.
- **Green threads on all cores.** Starting one and waiting for its end takes about 100 ns; a hundred
  thousand at once are no problem. Channels, mutexes, futures. From the library `(tower threads)`.
- **Nothing is hidden.** Backtraces show the variables of optimized code. After an
  error, the REPL runs inside the failed computation: look at any frame, evaluate
  expressions there, or return a value and let it go on. The same for native programs:
  `bin/tower debug prog.scm`. There, control-C stops any loop, and shows its variables.
  Traces, breakpoints, going on line by line: [DEBUGGING](docs/DEBUGGING.md). From a macro to the C and the
  machine code of a procedure, with an example for each command: [REPL](docs/REPL.md).
- **Races are found, not awaited.** `bin/tower explore prog.scm` runs a small concurrent program
  under all schedules of its threads, and shows the first that goes wrong, step by step.
- **Control-flow graphs.** `,cfg name` in the REPL and `bin/tower cfg prog.scm` show the blocks of compiled procedures, the frames of their calls, their
  loops, and who calls whom, as a page to explore in the browser, or as DOT. [docs/REPL.md](docs/REPL.md#the-control-flow-graph)
- **Going back in time.** `bin/tower record prog.scm` writes a small log of the run, with threads; `bin/tower replay
  prog.replay` repeats it exactly, and in `bin/tower debug --replay prog.replay`, `,back` goes back, and `,when x` goes to
  where x got its value. [docs/REPLAY.md](docs/REPLAY.md)
- **A profiler that costs next to nothing.** `bin/tower profile prog.scm` samples the stack and shows where the time goes,
  by procedure and by line; `-o file` is for flame graphs. To keep calls visible, one optimization is off in the program:
  short calls that need no frame ([leaves](docs/DIRECT.md#leaves)). `,profile expression` in the REPL.
- **Native code in the REPL.** `,compile` turns what you have defined into machine
  code in a fraction of a second, and loads it into the running system; `,compile fib` does so for one procedure, and `,asm fib` shows it.
- **Code that changes while it runs.** Change a file and say `(import (library))` again, or in the core `(use "file.scm")`: the running
  program, all its threads included, calls the new procedures.
- **Modules without build files** (core language). Files that `(use "other.scm")` are compiled together, for the fastest code, or
  separately, when they have changed; small procedures are inlined in either case ([docs/MODULES.md](docs/MODULES.md)).
- **Write an interpreter, get a compiler** (core language only, so far). `(specialize run '(if0 x 1 (* x (self (- x 1)))))`: the interpreter `run` is
  evaluated away when your program is compiled, and what remains is a factorial. In our examples this is about as fast
  as the same program written by hand ([the tour](docs/TUTORIAL.md#11-an-interpreter-that-disappears), [docs/SPECIALIZE.md](docs/SPECIALIZE.md)).
- **First-class continuations in constant time**, recursion limited by memory only,
  and a parallel garbage collector.
- **Standard Scheme.** All of R7RS-small, with hygienic macros and libraries ([docs/R7RS.md](docs/R7RS.md)).

## An example

In Tower Scheme: `bin/tower run primes.scm`. All of it is standard but the threads.

```scheme
(import (scheme base) (scheme write) (srfi 1) (tower threads))

(define (prime? n)
  (let loop ((d 2))
    (cond ((> (* d d) n) (> n 1))
          ((= (remainder n d) 0) #f)
          (else (loop (+ d 1))))))

(define (count-primes from to)
  (let loop ((n from) (count 0))
    (cond ((>= n to) count)
          ((prime? n) (loop (+ n 1) (+ count 1)))
          (else (loop (+ n 1) count)))))

;; One green thread for each range, on as many cores as there are.
(display (apply + (parallel-map (lambda (i) (count-primes (* i 50000) (* (+ i 1) 50000)))
                                (iota 40))))
(newline)
```

## Where things are

| | |
|---|---|
| `seed/`      | the interpreter in C that starts everything |
| `src/`       | the compiler: `expand`, `optimize`, `lower`, `improve`, `low`, `live`, `blocks`, `segments`, `backend-c`, `direct`, `leaves`, `backend-wasm`; partial evaluation (`specialize`); modules; the REPL; graphs (`cfg`) |
| `lib/`       | the library, in the core language; `lib/srfi/`: libraries in R7RS |
| `runtime/c/` | memory, continuations, threads, system calls |
| `tests/`     | tests and fuzzers for each part |
| `examples/`  | programs that use C libraries: sorting, compression, a web server; `site`: Markdown to web pages, three modules; a virtual machine from one table; `languages`: interpreters that disappear |
| `bench/`     | programs in both languages and in C |
| `docs/`      | see below |

## Documentation

**First**: [LANGUAGES](docs/LANGUAGES.md): Tower Scheme, pure R7RS and the core: what is what, and what works in which.
Then [TUTORIAL](docs/TUTORIAL.md), a tour from the REPL to the bootstrap, whose parts say which language they are in.

For programs in Scheme:

- [R7RS](docs/R7RS.md): how standard Scheme is built on the core, what deviates; the extensions, `(tower threads)` and others
- [HINTS](docs/HINTS.md): declarations and promises, `(tower declare)`
- [VECTORS](docs/VECTORS.md): `(tower vectors)`, expressions about whole vectors of flonums
- [VERSUS-C](docs/VERSUS-C.md): twelve small programs in Tower and in C, their times, and what the compiler does for them
- [COMPLEX](docs/COMPLEX.md): fast complex numbers
- [PROJECTS](docs/PROJECTS.md): `tower new`, `build`, `test`; libraries of a project, and projects that use others

For all languages:

- [REPL](docs/REPL.md): its commands, from a macro to the machine code; [DEBUGGING](docs/DEBUGGING.md): looking at running programs
- [HOST](docs/HOST.md): calling C, and being called by it
- [GERBIL](docs/GERBIL.md): Gerbil, a language on top of Gambit, builds itself on Tower; its HTTP server on several cores, against Gambit's
- [THREADS](docs/THREADS.md): who runs when, what is promised; time limits, priorities, SRFI 18 and 21, and Gambit
- [REPLAY](docs/REPLAY.md): repeating a run; checking concurrent programs under all schedules

For programs in the core language:

- [LANGUAGE](docs/LANGUAGE.md): syntax, core forms, primitives, errors; [LIBRARY](docs/LIBRARY.md): its procedures
- [MODULES](docs/MODULES.md): programs in several files, compiled together or separately
- [EXTENSIONS](docs/EXTENSIONS.md): machine code that a running program loads
- [NUMBERS](docs/NUMBERS.md): integers of any size and ratios, which are an option there
- [REGEXP](docs/REGEXP.md): regular expressions, in linear time, compiled if they are constants
- [SPECIALIZE](docs/SPECIALIZE.md): compilers from interpreters: partial evaluation, `define-language`, `#lang`
- [LOWLEVEL](docs/LOWLEVEL.md): words, addresses and memory

How Tower works:

- [VALUES](docs/VALUES.md): how data is represented; [RUNTIME](docs/RUNTIME.md): stack, continuations, collector, threads
- [GENERATIONS](docs/GENERATIONS.md): the two garbage collectors, and which one is good for what
- [COMPILER-LIBRARY](docs/COMPILER-LIBRARY.md): the compiler for programs: linters, passes of your own, compilers for other languages
- [PIPELINE](docs/PIPELINE.md): from source to machine code, with an example, and why in this order; [LOWER-IR](docs/LOWER-IR.md): frames, sharing, and the design of a second IR
- [IR](docs/IR.md): what the compiler gives to a back end; [BACKENDS](docs/BACKENDS.md): adding a target; [UNIVERSAL-BACKEND](docs/UNIVERSAL-BACKEND.md): a design, one back end for all; [DIRECT](docs/DIRECT.md): fast calls
- [HOST-JS](docs/HOST-JS.md): calling JavaScript, from programs for WebAssembly
- [FLONUM-LOOPS](docs/FLONUM-LOOPS.md): how programs compute with flonums, and what it costs; [EXPANDER](docs/EXPANDER.md): hygiene
- [PERFORMANCE](docs/PERFORMANCE.md): what was tried to make programs faster, and what it brought
- [REPORT-2026-12-30](docs/REPORT-2026-12-30.md): Gerbil's HTTP server on Tower and on Gambit; [REPORT-2026-12-29](docs/REPORT-2026-12-29.md): the latest measurements against Chez, Gambit and Bigloo, and what changed; [REPORT-2026-12-27](docs/REPORT-2026-12-27.md) also has C
- [ARRAYS](docs/ARRAYS.md): a proposal for numerical code, with first measurements against numpy
- [CREDITS](docs/CREDITS.md): whose ideas and code are in it
- [ROADMAP](docs/ROADMAP.md), [WORKLOG](docs/WORKLOG.md): what is next, what happened

## Requirements

Linux on x86-64, a C compiler with C2x: GCC 11 or later (`musttail` and `preserve_none` from 15), or clang 13 or later (`make CC=clang`); make, and awk (any).
Programs that call often run slower with clang, and before 20 executables are also about three times as large. Where the compiler has no `musttail` (GCC 14 and
older), the segments jump through a trampoline loop instead of a tail call: it builds, and it is correct, but call-heavy programs run 2 to 4 times slower
(loops little); GCC 15 or clang 18 or later is recommended. `TOWER_NO_MUSTTAIL=1` builds that way anywhere, to test it. The C compiler (`CC`, else gcc) is also needed to
*use* the system: `tower run`, `,compile` and host code call it. `,asm` also needs `objdump`.

Executables need nothing of Tower where they run, and no gcc unless they compile code themselves: only glibc. How new it must be depends on
the one they were made with: made with glibc 2.43, they need 2.38. So compile on the oldest system that is to run them. 2.36 is the
least, for the compact form in which GNU ld (2.38 or later; an older one warns and does without) writes the addresses in them, which
makes them a quarter to a third smaller; `LDFLAGS=-Wl,-z,nopack-relative-relocs` turns it off, and if `LDFLAGS` chooses another linker, it is not used.

The tests and benchmarks need Python 3.11 and the sanitizers of GCC (packages `libasan` and
`libtsan`, where they are not part of gcc). Some tests are only done if zlib is there. For
`make check-gambit`, Gambit. `make check-gsc GAMBIT=directory` compiles Gambit's own compiler, 33,000 lines, and compares the C that it writes.
`make check-gerbil-bootstrap GERBIL=directory` compiles Gerbil with itself, to a fixed point, with Tower in place of Gambit: docs/GERBIL.md.

## License

Copyright (c) 2026 Marc-André Bélanger (belmarca).

Dual licensed, like Gambit and Gerbil: under the [Apache License 2.0](LICENSE-APACHE-2.0.txt) or the [GNU LGPL 2.1](LICENSE-LGPL-2.1.txt) or
any later version, at your option. See [COPYRIGHT](COPYRIGHT), and [CREDITS](docs/CREDITS.md) for the ideas of others.
