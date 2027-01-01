# Roadmap

Status: `[ ]` to do, `[~]` in progress, `[x]` done.

## 1. Self-hosting core
- [x] Specifications: VALUES, LANGUAGE, IR, LIBRARY
- [x] C seed interpreter, which runs the compiler from source
- [x] Standard library
- [x] Front end: expand, optimize, lower, improve
- [x] C back end and runtime: allocation, GC, call/cc in constant time, system calls
- [x] Driver, Makefile, bootstrap to a fixed point; the same bytes when hosted by Gambit
- [~] Performance of compiled code (docs/PERFORMANCE.md)

## 2. Threads and multiple cores (docs/RUNTIME.md)
- [x] A region per processor, one test for space, preemption and collection
- [x] Green threads: spawn, yield, join, sleep, mutexes, waiting rooms, channels
- [x] All cores, with work stealing; futures, parallel map; deadlock detection
- [x] Stress tests, tiny heaps, address and thread sanitizers, `bench/threads.scm`
- [x] Parallel GC
- [x] `select` over several channels, with timeouts
- [x] Input and output that suspends the green thread and not the processor (epoll)
- [x] Remove the timers of finished `select`s from the sleepers, rather than let them expire
- [x] All schedules of small programs, checked one by one: `tower explore`, `make check-schedules` (docs/REPLAY.md)
- [x] `tower record`, `replay`, `debug --replay` and `explore` for R7RS programs too, and `,step` `,next` `,break file:line` line by line (26 December)
- [ ] The same for the queues of the processors, their sleep, and the order of stores in memory
- [ ] Mutexes that spin a little when their owner is running
- [x] A second `thread-raise!` cannot make a thread skip its clean-up: it is kept until that is done; `with-cleanup`
- [x] Replay is complete for now (26 December, the user: wind it down): what exists stays, and stays tested. Later, if ever: executables, results of
  `define-host` procedures, several processors (REPLAY.md, section 3)
- [x] What are the named threads doing? Also shown when there is a deadlock
- [x] Interrupt a thread, raise an error in it, end it (`thread-interrupt!`, `thread-raise!`); control-C
      and deadlocks reach the main thread while it waits

## 3. Introspection
- [x] Backtraces with variable values, `describe`, source and position of procedures
- [x] REPL (`bin/tower` alone), nested levels on error, expressions in the context of any
      frame, continue with a replacement value
- [x] Backtraces show interpreted procedures wherever the error is, with all variables; tail calls stay proper
- [x] The same for native programs: `tower debug prog.scm` starts the REPL when it fails
- [x] Interrupt a running program (control-C), look at the variables of the loop it is in, go on
- [x] A sampling profiler, `tower profile prog.scm`, with the same mechanism
- [x] The profiler by line, as stacks for flame graphs, and in the REPL (`,profile`)
- [x] The debugger for R7RS programs
- [ ] Lines in R7RS programs: breakpoints and steps (`,break file:12`, `,next`); the profiler knows the lines of procedures and loops, not of calls
- [x] Trace and advise procedures (`,trace name`, `advise`)
- [x] Breakpoints at procedures and lines, going on step by step (`,break`, `,step`, `,next`)
- [x] Native compilation inside the REPL (`,compile`): shared objects loaded into the running system
- [~] ... done automatically, in the background, for procedures that are used a lot
- [x] `tower run prog.scm`: compile only the program, load it next to the compiled library (0.1 s for a small one)
- [x] Modules: compile files separately, with the same mechanism (docs/MODULES.md); executables with a library compiled once
- [x] Look at what the compiler makes of a procedure, from the REPL: `,ir name`, `,c name`

## 4. Host interface (FFI)
- [x] Call host code, not "C code": a neutral signature plus one body per target (HOST.md), for example
      `(define-host (hypot (x double) (y double)) double (c "hypot"))`; a JS target would add `(js "Math.hypot")`
- [x] Inline host code, host types (opaque handles), structures, callbacks from the host
- [ ] Callbacks from OS threads that a library made; more processors when many block; host code in R7RS programs

## 5. R7RS-small (docs/R7RS.md)
- [x] A front end of its own with hygienic macros and libraries, and all the standard libraries
      but `(scheme complex)`; large integers and ratios
- [x] Compliance test suite, section by section, with known deviations counted
- [x] Threads for R7RS programs: `(tower threads)`
- [x] Fast integers of any size, also for core programs that start with `(exact-numbers)` (NUMBERS.md)
- [x] Flonum arithmetic in line, and in registers where possible
- [x] A REPL, with the commands of the core's: `tower --r7rs`
- [x] Compile the run-time library once, not with each program: `tower -s`; the test suite uses it with `tower run`
- [ ] Compile `define-library` files separately, as modules. Idea: do not write their hygienic macros to the interface,
      but expand an imported library again from its source, which gives exports, macros and what can be inlined; only
      optimizing and generating code happens once. The commands in src/run.scm need the front end as a parameter.
- [ ] `,m` in the R7RS REPL: show which names a macro has introduced; now a new `tmp` and the user's look the same
- [ ] Backtraces of R7RS programs: start at the first frame of the program, as for arithmetic (`%ratio` is ours)

## 6. Quality
- [~] Benchmarks against C (and Gambit), results in `bench/RESULTS.md`
- [~] Fuzzing: reader, compiler against interpreter, modules, GC stress (all done); next: R7RS programs, against Gambit,
      and macros against their expansion by hand
- [x] README, and a tutorial whose examples are run by a test (docs/TUTORIAL.md)
- [x] How to add a back end: BACKENDS.md
- [x] A checker for the IR (src/ir-check.scm), always on

## Experiments to try
- [x] Generational GC: works and is measured, not merged (question 9). Marking old objects in place, against the longest pauses: a plan
      with measurements says no: short pauses make other programs 10 to 15% slower, and the memory cannot be promised
      (branch `generations`, docs/GENERATIONS.md and docs/MARKING.md there)
- [x] `,trace` and `,break` of library procedures see calls from code that `,compile` made; for modules there is a note (question 14)
- [x] After a change in a large module, compile only the parts of its C that differ, and link only if something has changed (docs/MODULES.md): a procedure
      of a 308-line module 1.3 to 1.6 s of CPU instead of 6 to 7, nothing changed 0.04 s instead of 0.19. From nothing a module costs gcc 16% more CPU, but several
      parts are compiled at once
- [x] **Separate compilation is the default**, `--whole` for one small executable. `fib` from nothing: 0.58 s of CPU instead of 10.8 (`gsc -exe`: 1.39)
- [~] **Why `hello` has 812 KB** (R7RS, 25 December; savings computed from the graph of references, not measured). Most of it is arithmetic: products and quotients of large integers 118 KB, flonums to and
      from text 78, integers 59; unwinding tables 75; tables of Unicode 54, which only the library's start-up code mentions, to store them in their variables. Being done: static data in pieces *and* library variables with constant values set as those of procedures are, so that the linker can drop both (at most -54 KB; pieces alone gave 2.5); whether a name could be a
      number, from its spelling alone (-67). Being tried: unwinding tables in a section that is not loaded (-75 in a stripped file; without any, gdb loses the stack of some programs). *Later*: whoever makes a type keeps its printer, up to 395 of the 812 KB together with the first two; but a maker that
      we forget would give a wrong message at the worst moment
- [~] Smaller executables without `--whole` (1.4 MB; whole 0.44): the linker takes only the procedures of the library that are needed (branch
      `small`; the prototype makes fib as small as `--whole`, 446 KB, for 0.025 s more in the linker)
- [ ] `,trace` in the REPL does not see calls from modules to the library: objects of their own for it, about 15 lines, but a second compilation
- [x] A file saved while `tower -s` compiles it is no longer taken for up to date.
- [x] Memory that ends again after an error is an error again, at every limit, and near the end a program gets slower only within bounds.
- [x] Allocate more before the first collections when much is alive (`MINIMUM_BLOCKS`): half of the gain, for one number (branch `nursery`)
- [x] Partial evaluation: compilers from interpreters (docs/SPECIALIZE.md)
- [ ] ... of interpreters in a module compiled separately; in R7RS programs (`(tower specialize)` has the forms, without the effect)
- [~] Threads that move between processes; heap images (branch mobile)
- [x] All schedules of a threaded program, up to a number of switches; replay, and step backwards (docs/REPLAY.md).
      It has found three bugs in `thread-interrupt!` that no stress test showed
- [~] Types of fields and parameters over a whole program (branch field-types: done, to be decided)
- [x] Cheaper calls and returns: direct functions (docs/DIRECT.md): `fib` takes 1.9 times as long as in C instead of 4.4
- [x] Exact and R7RS programs compiled separately are as fast as with `--whole` too (within 0.2%, MODULES.md)
- [ ] Counters: a variable that starts small and changes by 1 stays a fixnum, so its sums need no call. C changed by hand gained 18% in
      spectral-norm and 5 to 20% in matmul, both with exact numbers
- [x] One expansion of arithmetic for files with exact numbers and R7RS programs (`src/arithmetic.scm`): fib and spectral-norm in R7RS
      take a third of the instructions (R7RS.md)
- [ ] Direct functions that call closures, and those with flonums in C doubles (DIRECT.md, "Open")
- [x] Exact integers without limit in the core language, for files that begin with `(exact-numbers)` (NUMBERS.md)
- [x] A low level in the same syntax: words, addresses, memory layouts (`define-primitive`, docs/LOWLEVEL.md), for
      programs and the library; strings and symbols use it. The collector stays in C

## The direction since 24 December, 23:15: a real Scheme

Decided by the owner: R7RS-small conformance comes first, and the core language is the layer beneath it.
- [x] Chibi's R7RS suite, unchanged, with `make check-chibi`: 1308 pass, 13 fail that ask for more than the report (docs/R7RS.md)
- [x] The report sentence by sentence, chapters 2 to 7, as programs that run compiled, with `load`, in the REPL and with `--r7rs`: `tests/r7rs/*-rules.scm`, `ways.sh`
- [x] Powers that are not integers, and `exp`, `log`, `sin` ... correctly rounded, without libm (Drew Crampsie, lib/elementary.scm), 29 December
- [ ] Integer powers of flonums from 4 up take longer than plain products (x^4 15 ns instead of 9), for an exact result. Those from 41 to 255 no longer go by the logarithm if x is near enough to 1: 45 to 61 ns instead of 95. Faster ways for the small ones?
- [ ] tests/compiler/fuzz/constructs.scm (for coverage.py) does not compile any more: it includes the compiler's files, and ten are missing. It should import `(tower compiler)`, which did not exist then
- [ ] `(integer->char #xD800)` should be an error, as no string can hold it: the test is in the primitive (src/backend-c.scm)
- [x] Complex numbers and `(scheme complex)`; programs without them pay nothing in time (nbody 0.6%), 11 to 53 KB in size
- [~] ecraven's r7rs-benchmarks: right results first, times when the machine is quiet
- [x] An expander with sets of scopes (Flatt 2016): syntax objects with source lines, `syntax-case`, phases, a macro stepper. If
      possible one expander for both languages (branch `expander`, design first)
- [~] Classes, generic functions and a meta-object protocol: designed and measured with prototypes (docs/OBJECTS.md on branch `objects`), waits for the
      work on performance. Single inheritance, multiple dispatch with a cache, a protocol for choosing and combining methods; a generic call takes 98
      instructions where a `cond` by hand takes 57
- [ ] Which language does a file without `import` have, and the REPL? Now: the core language. See question 17

## The main goal since 24 December, 23:40: run-time performance

Decided by the owner: the fastest Scheme on ecraven's r7rs-benchmarks, by general optimizations and never by tuning for them. Both languages stay, the core and R7RS.
Fast builds still count, as far as the development loop needs them. The expander and the objects stay small.
- [~] **ecraven's programs** ([bench/ECRAVEN.md](../bench/ECRAVEN.md), `tools/r7rs-benchmarks`), 53 of 54 right within 1200 MB. Mean ratio to the fastest system of each program, 1 would be always the
      first: **ours 1.22, Chez 1.60, Gambit 1.70, Bigloo 1.82** (main dd0d705, 25 December in the morning, quiet machine; 1.37, 1.48, 1.61, 1.74 the night before on a busy one). First in 25 programs, Chez and
      Bigloo in 12 each, Gambit in 5. Behind the fastest: sum1 3.5, read1 2.5 (branch `read`), browse 2.5 (`symbol->string`), parsing 2.3 (branch `shared-cells`), fibc 2.0, ctak 1.9 (call/cc), equal 2.0
      (large data, branch `library-speed`), quicksort 1.7, conform 1.7 (unknown calls), graphs 1.65, gcbench 1.5 (collector; the new rule for the growth of the heap is not in yet), wc 1.6
- [x] The study of what would make programs faster: docs/FASTER.md, with an ordered list of 11 points in section 6
- [~] **Cheaper calls and returns** (branch `cheap-calls`): a call of an unknown procedure takes 60 instructions, 47 in Gambit, 23 in Chez. Three changes for every program: 3 to 7% of the instructions
- [x] **call/cc** (branch `callcc`, merged): the usual case of an R7RS continuation in the runtime, and only the frames that are needed are copied back: ctak 0.20 to 0.14 s, two stacks that take turns 0.73 to 0.17
- [ ] Assigned variables of local procedures that share state (a lexer, say) in one object, not in a cell each: parsing passes up to 8 cells at each call,
      0.79 of the time if done by hand; simplex, too (proposal first, branch `shared-cells`)
- [~] The placement of code: how much of each time is chance, and which options of gcc help all programs (branch `placement`)
- [x] **The collector**: copying in line, following the cdr, fetching ahead: nboyer, earley, mperm and the compiler need 0.74 to 0.78 of the time, at the same
      peak of memory; memory is given back little by little (list-ops 0.63)
- [~] Generations, brought up to date for question 9: 68 to 98% of what is copied has been copied before (branch `collector`)
- [-] **Base cases before registers are saved** (branch `entry`, 59743a1, works, NOT merged): tak takes 0.46 of the time, but of all programs only tak gains, for 100 lines:
      that would be work for a benchmark, not for programs. Splitting other recursions, too, made fib 12% better, but binary-trees 6% and primes 5% worse (instructions)
- [~] The address of the thread's state is loaded again and again: cheaper with `-ftls-model=local-exec` for code that can only be in an executable. Tried: primes -5% instructions, ack and fib -2%
- [~] **A fast R7RS library** (branch `library-speed`): the three furthest behind lose their time in ours: characters in and out, `equal?`, `symbol->string`
      First: comparing a flonum with an exact integer made a ratio, with shifts and a gcd: (< .3 1) takes about 200 ns and (< 1e-9 0) 600, where 10 are enough.
      Measured, 151 operations, instructions of ours: read-char 351, write-char 294, symbol->string 371, read-line of 49 characters 1445, read-string of 50 23,551, `read` of a
      list of 10 21,509, write of a symbol 10,924, flonum < fixnum 943. Order: numbers; characters and bytes; equal? and its relatives; strings; write and read
- [x] **No useless checks**, step 1 (src/facts.scm): in a loop over a vector, we test in every turn that it is a vector, three times that the index is a fixnum, and the
      index again after `(< i (vector-length v))`. One pass that carries facts along each path. Absorbs `counters`
- [~] Library procedures that take any number of operands built a list of them, also for two. `case-lambda` is a form of the core now, each clause a procedure of its own (in main);
      the library uses it on branch `variadic`: map with 2 lists 733 -> 154 instructions, for-each 133 -> 31, min 58 -> 4, `<` as a value 376 -> 67
- [x] Chez Scheme 10.4.1 and Bigloo 4.7b, built in a scratch folder with the owner's consent, to compare on this machine
- [~] A study (branch `faster`): what Stalin, Chez, Gambit and Bigloo do that we do not; basic block versioning; what the smallest useful JIT would be here
- [ ] **Open, to be decided by the owner; nothing is built before:** remove type checks ahead of time by abstract evaluation (as basic block
      versioning does), at run time from profiles (a JIT), or ahead of time with the profile of an earlier run? `facts` counts how many of
      the checks executed each could remove, `faster` compares the rest. `facts` itself only drops what is proved inside a procedure, which all three need
      **First count, bench/ (core language, 16 programs, tests in our C before gcc removes any, mean):** 35% repeat something known in the same procedure (13% surely,
      the rest is the same value under another name); 25% are overflow and index tests, questions of values and not of types; 16% follow from types through the
      whole program (ahead of time); 5% only from the types of the input (run time); 4% between these two; 0.4% see several types; 16% are polls and space. So
      here 60% need neither, types across calls add 16 to 19%, run time alone 5 to 8%. ecraven's programs are being counted: they decide more than these
      **ecraven's programs (53, R7RS, before step 1; 24 of them only the first 12 s): another picture.** 23% repeat something known in the procedure (13.5% surely); 12% follow from
      types through the whole program; **23% see one type in the whole run, which that analysis cannot prove** (4% in bench/), often what comes out of a list; 4% see several types;
      9.5% are overflow and index; 28% polls and space; hardly any (0.1%) depend on the types of the input. So 39% are about types, and the largest part of these is what versions by
      types (BBV) or profiles (a JIT) are made for. The count cannot say which of the two would get more of it
      **The study's answer (docs/FASTER.md), for the owner to judge:** if no test ever failed, seven of ecraven's programs would execute 6 to 20% fewer
      instructions of their own code, 14 to 27% also without slow arithmetic. **Not an upper bound:** an eighth, `puzzle` (loops over vectors), would execute 61% fewer; whether
      this is real or an effect of the method is being looked at. Time gains less (static BBV: about 10% in its paper, with 2 versions as with 20). It
      recommends ahead of time, in steps: facts inside a procedure; two versions of a join or loop for all types, some 100 lines; types of parameters and results
      inside a module; stop when a step gives less than 3%. No JIT and no profiles, unless more than 20% of the tests of ecraven's programs depend on input only
      **Waits for the owner's decision:** a second body `usual` of a procedure in the IR, which holds until a rare call (big integers and the like) has returned, and a way back
      into the loop after it. That is versioning with a limit of two, so it is designed (docs/CHECKS.md on branch `facts`) and measured by hand, but not built.
      Facts inside a procedure (step 1) are being built, as every choice needs them
- [~] **Where the code happens to lie** (branch `placement`): the same code runs up to 21% slower at another address modulo 64 (lattice; fib 13, bytecode 9, nqueens 7,
      others 0 to 4). No place is good for all. `tools/compare-times` links each program for four places in two orders and says whether a difference is one; with
      a single executable, nothing below 10% is shown for one program. To do: an alignment that leaves nothing to chance; blocks that only end in rt_retry or
      rt_trap are 20% of the code, move them away; thread-local registers (`tls`, not merged) once more, measured in this way
- [~] **Real programs** ([bench/real](../bench/real/README.md)): 12 programs of 190 to 360 lines in the usual style, written without a thought of our compiler. **On them Chez is faster than we are, in 11 of 12**
      (geometric mean of ours / Chez 1.31 over 11; `sheet`, where we lead, is being measured again: a procedure that Chez and Gambit got from us was quadratic; main dd0d705, 25 December): diff 2.14, markdown 1.40, pratt 1.39, minilang 1.36, events 1.32, query 1.31, squeeze 1.31, kdtree
      1.25, json 1.12, infer 1.10, rsa 1.06. **So this table comes before ecraven's from now on.** First finds: `(<= a x b)` with three operands made a list (23% of diff; repaired on `variadic`);
      the variables of nested loops with a call go through memory four times per turn (up to 22% of the rest of diff; branch `loops-in-place`). The causes are being counted, over all programs
- [ ] **Calls and continuations first** (the owner, 25 December: "push the envelope"). What the literature says: native `ret` instead of a jump gives 2 to 7% on recursive programs, 1 to 2% on
      mixed ones (Farvardin, Reppy 2020), so the return jump is not our problem, and direct C functions for closures gave 4 to 14% by hand (DIRECT.md). What we do: space tests only where a frame is really
      pushed (`lazy-tests`); `call/cc` and `guard` that only escape compiled to jumps, and returning to a captured frame without a copy (`escapes`)
- [ ] **Doors: one body, two entries** (being counted, not built; question 19). Tests that a procedure surely makes on its parameters move to its start, and a caller that has proved them enters behind them. Chosen
      when compiling, so nothing is chosen at run time, and the code grows by tests, not by bodies. In diff, markdown and pratt 10, 17 and 11% of the executed tests ask what the other side of a call knew
- [~] **Only what makes programs run faster** (the owner, 25 December, 10:10): the size of executables does not matter for now, unless egregious. Active: `lazy-tests`, `library-speed` (with `r7rs-messages`), `quiet-poll`,
      `inlining`, `tags`, `escapes`, `hints`, `collector`. To be finished, as nearly done, and nothing begun after them: `places`,
      `data-pieces`, `unwind`, `expander` (cleaning up), `infix` step 1 (host code in R7RS programs). Paused: `tls`, `lines` step 2, infix notation, data as assembler
- [ ] **Hints to the compiler, and programs that promise to be right** (the owner, 25 December; branch `hints`, design first). *A promise about data*, `(assume (vector? v))` as in SRFI 145: in a checked build it is
      one test, after which the loop behind it needs none, so it is fast **and** safe; in a trusting build it is not tested at all. *A promise about code*, as Gambit's `(declare (not safe))`, for a body or a file. Same source,
      two builds: what the trusting one assumes, the checked one has tested. The most that unsafe code can give (time, FASTER.md): puzzle 0.53, array1 0.72, fft 0.82, simplex 0.85, others 0.86 to 1.0. More can
      only come from data without tags: vectors of doubles and words, records with raw fields. Standard Scheme programs stay fully safe
- [ ] **Arenas** (the same day): `(with-arena e)` allocates in blocks of its own, copies the value of e out, and gives the blocks back without looking at what is dead. What a store into an older object may do has to be
      decided. A copying collector does not look at what is dead either, so the gain is at most the collector's share: 8% of the instructions of our real programs, 28% in json. To be estimated before anything is built
- [x] **Generations as a build option**: `tower --gc=generational`, the owner's decision of 27 December (question 9). Both collectors are tested and compared: docs/GENERATIONS.md
- [~] **C and low-level code in infix, without strings** (`infix`; after Bélanger and Feeley's syntax for JavaScript and Python in Gambit). Designed (docs/INFIX.md there), being built: `\c:double{ sqrt(`x:double) }` for C,
      which we do not parse, only find its end; `\(h ^ x) * 5` for our own low-level language. First of all R7RS programs must be able to use host code at all: `(tower host)`
- [~] **What a call costs** (counted in the 12 real programs, branch `inlining`): calls and returns take **24 to 51% of all instructions** (pratt 51, query 49, infer 48, minilang 45). A known call with its
      return is 24 instructions, an unknown one 32, each saved value 4 more. Next: these 24 one by one, beside what Chez executes (`cheap-calls`). Everything that Chez puts in line and we do not
      is at most 5% on average, 9% in the best program: `map` with a lambda makes a closure and an unknown call for each element (733 instructions for 10, a loop by hand 342);
      a record access counts as 8 operations when we ask whether a procedure is small. Both are being repaired
- [~] **The same call takes 18 instructions here and 10 in Chez** (`prune` in infer, from both machine codes). Ours: test of the caller 5, frame 3, jump 1, test of the callee 5, return 3, pop 1; Chez:
      4, 3, 1, 0, 1, 1. In this order: (1) the test only on paths that need it, where a frame is pushed, something allocated or a tail call made (branch `lazy-tests`, at most
      3.2% on average, 4.9 in the best program); (2) the address of `vm` in a register or as local-exec
      (branch `tls`), at most 2.9%. A frame that stays over a return: at most 0.3 to 3.2%, not now. Rejected: return addresses without
      a tag. It works (`patchable_function_entry(4, 4)`), but saves 1.3% at most, for 2 to 3% more code, a linker script and an attribute that ties us to some C compilers
- [~] **The ranked list of what costs most in the 12 real programs** (branch `real`, docs/REAL.md to come; 53.9 G instructions: own code 35%, collector 8%, library and runtime the rest). What each could
      save at most: substring, string-append of short strings 5.2% (323 instructions for two characters, Chez 101); characters through string ports 4.2 (read-char 83, Chez 16);
      collector about 4 (small objects); a tag test with 3 instructions instead of 4: 3.3; equal? on strings 2.6; string->list and list->string 2.6; comparisons of three flonums 1.1.
      Type tests of records are 6.3% of all, some of them repeats after a join. Not worth work now: making closures, assq, hash tables, bignums
- [ ] **When is a version of a procedure for a known lambda worth it?** (`worth-specializing?` in optimize.scm.) Now: always, if its body has at most 80 nodes. So
      `%guard`, when it became shorter, was copied into each procedure with a guard: 4 KB of C for 12 to 50 of 500 to 1000 instructions. Better: only if the
      call is in a loop, or disappears; and count the uses. Measure on the compiler, Chibi's suite and ecraven's programs: size, gcc's time, instructions
- [ ] An R7RS `guard` takes 55 to 200 instructions more in the runtime than before 1bcb8a1 (486 without an error). Presumably the way in which frames come back
- [ ] The undefined-behaviour sanitizer once reported a null `struct processor` at scheduler.c:473; not seen again with -O0, -O1 or -O2, and `P` is `&vm` there
- [ ] A test hung once in more than 70 runs (threads, `races`, all cores, load 50; "nothing is left of a sleep"). Reading the code showed nothing. A program that is stopped
      by a time limit should first show the stacks of all its threads (tests; branch `lines`)
- [ ] One run of the compiler, of 30 equal ones, took 53.5 s of user time instead of 1.8 (`TOWER_CORES=1`, load 31; the result was right). 300 other runs did not. It has one thread only and no
      ticker then, and its tables do not hash addresses. Not explained; 200 runs with `tests/limited-run`, which shows where a program is, are under way
- [ ] `<`, `=`, `+` as values cost too much: `list-sort` with `<` takes 4253 instructions for each element, `vector-sort!` with a lambda 1430 (branch `variadic`,
      after case-lambda). Small procedures in inner loops should cost no more than macros: in the hash tables macros brought 188 down to 86
- [ ] Symbols as keys of hash tables: Gambit 0.37 s, ours 0.47 (bench/tables). Why? With strings and lists ours take a third of its time
- [ ] An object that is hashed by its address could keep a number of its own, so that no table has to be made again after a collection. What would it cost the others?
      Decide together with the generations (question 9): with them most objects stay where they are
- [ ] **What is next to the compiler but decides speed too** (asked for by the owner, 24 December, 23:58). To measure first, on ecraven's programs and
      bench/: the collector (branch `generations`: decide again with programs that allocate much; size of the young part against the caches; huge pages);
      layout of objects and frames; the R7RS library (strings, output, `equal?`, `assoc`, hash tables, bignums); placement and alignment of code (moves small programs by up to
      20%); gcc's profile feedback and options for each part; time to start; memory bandwidth with several processors
- [x] A development build: `make quick` after a change of one line takes some 15 s on a busy machine. One generation by the last good compiler, a store of
      objects by content, data in assembler ([COMPILE-TIME.md](COMPILE-TIME.md#the-development-loop)). `make` still proves that the seed gives the same C
- [ ] `make check` within a minute after a small change: choose tests by what they depend on, or first what fails most often. Not begun. Without that, the whole
      of it takes 217 s of processor time if little has changed, half a minute with 8 jobs
- [x] Line editing in the REPL: history, completion of names, brackets, expressions of several lines (docs/REPL.md)
- [x] SRFIs 1, 8, 69, 133, 132, 152, 26, 151, 28 and 2, in this order, at no cost for programs that do not import them; what a program does not use of
      any library is dropped (branch `srfi`)
- [x] string-hash gave many short names the same hash: 32000 symbols of one character took 3.6 s, now 0.02
- [~] Hash tables: keys of any kind, circular ones too, for R7RS (branch `srfi`, after
      reading Gambit's: bounded work for `equal?`, keys by address, weak tables)

## 7. What a newcomer missed

From writing a tutorial and a real program (examples/site) with nothing but the documentation. Thirteen kinds of
problems were fixed on the way; these remain, the most annoying first.
- [x] **Fast builds**, a goal of its own, without slower programs: separate compilation is the default. `fib` from nothing 0.6 s of CPU instead of 10.8.
      What is left is above: `small`, `lighter`, `passes`
- [x] Files and the system: directories, times, environment, other programs (lib/files.scm)
- [x] A file that is not closed keeps its data; `string-replace`, `let-values`, files as strings
- [~] Messages name the primitive, not the procedure called: `(string-upcase 5)` says string-length (branch `lines`)
- [ ] `(write-char (string-ref s i))` breaks text beyond ASCII, as strings are bytes: a decision about the language
- [ ] Tables that keep the hash of each key (branch `table-hash`, built, not fully checked): word-count with a million words 0.75 to
      0.65 s, nothing for the compiler, and entries take half as much memory again. Only if large tables of strings matter
- [x] `(set! conuter 5)`, defined nowhere, gets a warning; errors of modules and `include` have their line
- [~] Errors at run time in procedures that were inlined say only `0 in %main`; `tower debug` shows the lines (branch `lines`)
- [x] Names in macros of modules and of the library mean what they meant where the macro was written, whatever the program defines
- [~] **Defects of compile time:** the library's new procedures for messages (22% for small whole programs, above); a procedure with many `assert`s
      (667 in one body: 22 s)
- [x] Regular expressions in linear time, constant ones compiled to code (`(include-library "regexp")`, REGEXP.md)
- [ ] Regular expressions for R7RS programs; alternatives of words (1.4 times the instructions of glibc)
- [~] The code after each join point is repeated: 500 `cond`s in one body give 127 MB of C. Share it above some size, at no cost at run time
      (branch `lighter`)
- [x] gcc's time for loops that are copied: measured, not worth a change. In ordinary programs 0 to 4%, as loops inside loops are rare (18 of 726 in
      the compiler, none in the library); 20 to 35% of the 1 to 2 s of small numeric programs, but at a price at run time
- [~] Which passes of gcc does our C need? The same programs from less than all of -O2 (branch `passes`)
- [ ] `format`; optional and keyword arguments; records as keys of tables

## Questions for you

Nothing waits for these; each says what is the case until you decide.

1. **Types of record fields over the whole program** (branch `field-types`, 199 lines, tested before modules came): nbody takes
   39% less time, ack 18%, the other 14 programs the same. Not merged. I would leave it out unless records with
   floating-point numbers matter to you.
2. **Exact integers without limit** are a choice for each file, `(exact-numbers)`, and always there in R7RS (NUMBERS.md). As
   the default, programs with floating-point numbers would take 2 to 5 times as long, and executables would double. Agreed?
3. **Separate compilation by default.** Decided (13:44) and done; the size too: `fib` built the usual way has 0.45 MB, as the linker now drops
   what a program does not use of the library.
4. **`.tower/` next to the sources**, or one cache for each user? Now: next to the sources, or `TOWER_CACHE`.
5. **Exporting a record**: a short way to export all procedures of a `define-record`? And renaming on import?
   Now: list the names; full names like `shapes#area` always work.
6. **Host calls that block** (reading a disk, waiting in a library): spare processors for them (branch `blocking-pool`)?
   Now: such a call keeps its processor, the others go on.
7. **Host interface:** should `longjmp` over our frames be supported by default or on request; should `host-link` know
   pkg-config; may foreign OS threads call us back; are host values released when the program ends? See HOST.md.
8. **Chibi's test suite for R7RS.** Decided (23:15): yes, and ecraven's benchmarks. See above.
9. **Decided by the owner on 27 December 2026: both collectors, chosen when a program is built** (docs/GENERATIONS.md). Open: which one is the default? What follows is from before. Decided on 26 December 2026: no generations; the branch is kept. Generational collector (branch `generations`, some 200 lines in the runtime). Measured on 12 programs that allocate a lot, against the collector of 24 December (1.00): CPU time 0.84, time in the
   collector 0.52, longest pause 0.71, peak memory 0.83. But each store into an object that may be old gets a test: fannkuch 13% more instructions, fft 11%, bytecode 8%. On 25 December I took one line
   instead, collecting when twice as much has been allocated as was alive: CPU time 0.83, collector 0.65, longest pause 0.98, peak memory 1.07. So generations no longer win time; what
   they bring is memory and short pauses (with 300 MB alive, typical ones took 2 to 4 ms instead of 200; the longest stays long). Now: not merged. I would wait for a program that needs the short pauses
10. **The low level** (LOWLEVEL.md): it is a feature for all programs, though a mistake in it can corrupt memory, as only host code could
   before. The seed does not know it, so the compiler cannot use it for itself (some 100 lines of C would change that). The
   collector stays in C. Agreed?
11. **Flonum fields** (docs/FLONUMS.md on branch `raw-fields`): `(define-record body (flonum x y z))` stores these fields as raw doubles;
   storing anything else there is an error. The word is optional, and without it nothing changes. It is built and works: on a busy
   machine nbody went from 7.9 to 3.0 times C with this word as the only difference in the program (`bench/nbody-flonum.scm`), and
   from 6234 to 2344 instructions for a step. One word more for each such record. nbody as it is written gains nothing, as nothing is
   inferred. It is not merged before you decide. Is such an optional word welcome in the language?
12. **Memory of threaded programs on many cores.** Small heaps are collected less often now, which made binary-trees a quarter faster (0.42
    to 0.31 s) and 200000 waiting threads too (10.9 to 7.8 s). The price: with 16 busy cores `threads` takes 268 MB instead of 189, and the waiting
    threads 504 instead of 363. `USUAL_BLOCKS` in heap.c sets this. Acceptable, or should memory count more?
13. **Size of error messages.** `car: not a pair: 5` instead of `car: bad argument: 5`, and frames with names, cost every executable
    about 50 KB (`fib` 506 to 557 KB), also those that never fail. Compiling a small program as a whole takes our compiler about 22% more
    instructions since then (fib 244 to 298 million; its C grew from 611 to 826 KB), mostly from them: being looked at. Right for you, or an option that leaves the texts out?
14. **Tracing library procedures in modules.** Compiled modules jump straight to the library, which makes them faster; `,trace string-join`
    in the REPL does not see these calls then, and will say so; `tower debug -t string-join` sees them. The REPL could
    compile modules once more for itself instead (some 15 lines, a second object for each module). Is the note enough?
15. **Time of `make check`.** Decided: what takes minutes is in `make check-long`, for now and then; if it finds something, bisect. Aims: about one
    minute for `make check`, ten for `make check-long`. On 2026-12-27, `make check` took 7 minutes on a busy machine with 16 processors. Measured, without
    ccache, for 93 of its 95 pieces (not `host` and `r7rs`): 4700 s of processor time, 88% of it in gcc. 1300 s of this were the library, compiled
    several times, mostly because of the measurement (the library is found by the name of the compiler, and that was a new one); without them it is some 3350 s, 84% in
    gcc. So the tests themselves need some 540 s, about half a minute on 16 processors: one minute is possible only if gcc has much less to do. Postponed.
    (Since 29 December, `TOWER_STORE`: 217 s when little has changed.) Where to begin then: parts that start together and each compile the same library; `-O2` and `-O3` where a test does not need them;
    the runtime compiled again for each test program with special flags.
16. **Characters above ASCII in core strings.** Strings are bytes, so `(string-ref s i)` in "é" is a half of it, and `(write-char (string-ref s i))` writes
    wrong text without an error (R7RS programs are right). Proposal: bytes from 128 become characters of their own kind, as in Emacs, which
    are written as that one byte: copying is right then, and searching for ASCII stays fast; `(char->integer (string-ref s i))` on
    binary data would have to be `byte-ref`. Or leave it as it is, documented? Other ways cost more: an error for such bytes,
    counting code points (slow), no `string-ref` at all.
17. **R7RS as the default** for files without `import` and for the REPL: decided by the owner on 26 December 2026, and done. `--core` is for the core language.
18. **Phases of macros** (docs/EXPANDER.md on branch `expander`): a name without a meaning at phase n means what it means at phase n-1, so
    `(import (scheme base) (tower syntax))` is enough to write a transformer; `for-syntax` imports are possible. Or Racket's strict rule, where everything is imported
    for each phase? Being built: the first; it is one line.
19. **Type checks: ahead of time, or at run time?** In ecraven's programs 23% of the executed tests see one type only, but whole-program types cannot prove it: this
    part is what BBV and a JIT compete for (bench/: 4%). What there is to gain at all, in time (no test left, by whatever way): puzzle 47%, array1 28%, fft 18%,
    simplex 15%, conform 14%, most programs on lists and trees 0 to 11%. The study (docs/FASTER.md) recommends ahead of time, in steps, and no JIT: see "The main goal" above for the numbers.
    Being built now, as every choice needs it: facts proved inside one procedure. First times (busy machine): array1 0.64 and fft 0.81, as fast as without any test; puzzle 0.87 of 0.53,
    simplex 0.98 of 0.85, quicksort and matrix nothing yet. Waiting for you: a second body of a procedure for the usual case, a small form of BBV (two
    versions at most), and types of parameters and results inside a module. The first is designed, the second only sketched; neither is built.
20. (Not urgent.) **The processor's counters** (cache misses, wrong predictions) would make work on the collector and on memory less of a guess. They are closed here; opening them,
    `sudo sysctl kernel.perf_event_paranoid=1`, lowers a protection of the whole system until the next start. We manage without; tak, for which we first wanted them, is explained.

## Ideas from Gerbil

Read on 26 December 2026: the guide of Gerbil Scheme (https://cons.io), a language on top of Gambit. What fits here, in this order:
1. **Types at the door, a worker behind it.** `(def (f (s : :string)) ...)`: the public entry checks, the body that known callers reach does not. We
   have the two entries for direct functions already; branch `types` can use them for parameters that a person has declared.
2. **Interfaces.** `(interface Readable (reading) => :fixnum)`; an operation is looked up once for a type and then called directly, or known while compiling. It
   is the fast half of a meta-object protocol.
3. **A dotted name with a type**, `(using (m : Meter) m.value)`: short, and after one check at the top the accesses need none. A macro over records would do.
4. **Iteration that collects**: `(for/collect ((e (in-list l)) when (hit? e)) ...)`, a macro without closures.
Not taken: Gerbil publishes no measurements of these on the pages we read, so each needs its own proof of gain.

## The compiler as a library (agreed in principle 27 December; after the bootstrap of Gerbil, in this order)

Not Gambit's source objects, which wrap each subexpression: data stay plain, with their places beside them. gambit-eval.scm imitates those only for Gerbil.

- [ ] `read-syntax`: the default reader gives syntax objects of `(tower syntax)`, which know their places (`syntax-source`). No second kind of object for source
- [x] `data->ir`, the inverse of `--ir`
- [x] Variables keep their place in the frames of a procedure; what follows a join is shared, with copies for a reason: a third less C, faster programs (docs/LOWER-IR.md)
- [x] The compilers are compiled with `--small`: nearly everything once, half the C, 40% less time in gcc (docs/LOWER-IR.md), 29 December
- [x] What each operation tests, once and as data, for the optimizer, the checker and all back ends: src/checks.scm, 29 December
- [x] WebAssembly, for node and browsers, without any other tool (Drew Crampsie; docs/BACKENDS.md, docs/WASM.md), 29 December
- [ ] WebAssembly: JavaScript as host, with an interface of our own (docs/HOST-JS.md)
- [x] What both back ends decide in the same way is in a file of its own, src/segments.scm: 300 lines that were in the C back end, 29 December
- [x] The lower IR as data: `tower --to segments`, a line for each segment with its kind, frame, test, code and copies; checked in each compilation; equal ones are there once (docs/LOWER-IR.md), 29 December
- [ ] **Owner's decision: one compiler for core and R7RS instead of two.** Each change of the compiler is compiled twice today, as build/tower-compiler and build/tower-r7rs have most of their code in common. A probe with one program for both wrote 787,000 lines of C instead of 627,000 + 732,000 (42% less), and
      the same C for programs in both languages; only three names collided. The price: the REPL, `eval` and `tower run` for core live in the compiler, and would then be on top of the library with exact numbers and the names of R7RS, so they would need a wall between the two. The seed would go on with the part for core
- [x] The WebAssembly back end writes from the same segments: smaller and faster, 29 December
- [ ] WebAssembly: a copy of a loop behind a call that only goes back to itself needs no `goto`, only a `loop`
- [x] A procedure that calls something unknown and then itself, with captured variables: the segment behind the call has the loop, on purpose. gcc did it or not, by chance (docs/DIRECT.md)
- [ ] Loops in loops that call something: the segment behind the call has a copy of both, but the outer one enters the inner one by a jump to another segment. It could go to the copy, if a variable that is bound
      again is assigned and not declared once more (nbody: +2% now, and probably less than before then)
- [ ] A small loop is there four times (`rounds-per-test`), and all of that again in the segment that goes on after an interrupt. That one could enter the first, if it can pass the variables
- [ ] Some 5,000 places in the C of the compiler ask whether a global variable is bound, though it always is by then: that needs a proof in the upper IR
- [x] Core and the IR for programs, passes of one's own, compilers for other languages (docs/COMPILER-LIBRARY.md), 29 December
- [ ] The same in executables: they would contain the compiler, as some already contain `eval`. **Waits for the owner's decision**, as it is much code for few programs
- [ ] The same for programs in the core language, with their modules
- [ ] Attributes with one definition each (docs/PIPELINE.md)
- [x] Inlining again where the facts have named the procedure: src/inline.scm
- [ ] Now that the back end shares what follows a join: inline procedures with several results and calls inside, not in tail position, too (`procedure-to-inline`)
- [ ] The REPL's `,compile` through the procedures of `(tower compiler)`

## Modules and projects (docs/PROJECTS.md)

- [x] `project.scm`, `tower new`, `build`, `run`, `test`; projects that use others by path
- [x] Projects of others by git tag: `tower add`, `fetch`, `vendor`, `publish`, `project.sums` (the user agreed on 26 December)
- [ ] R7RS libraries compiled separately, for development builds; the release stays one program, so that calls between libraries cost nothing
- [ ] `tower build --static`; binaries of Tower itself: what to do about GCC 15, which it needs on the user's machine?

## Numerical code (docs/ARRAYS.md): very important to the user, 26 December

- [x] Counted loops over vectors of doubles: tests of the range before the loop, interruptions once in 1024 rounds; gcc vectorizes: src/counted.scm, 27 December
- [ ] The same for vectors of any values, and for loops that count down or have an `if`
- [ ] After the benchmarks (owner, 27 December): our own small array type, whole expressions and index notation as one loop nest; SRFI 231 as a library on top, later. Why: docs/ARRAYS.md
- [ ] `(tower blas)`, `(tower lapack)`: from examples/blas
- [ ] `c128vector` (SRFI 160): complex numbers in vectors without a type test each, together with our array type
- [ ] Benchmarks with Gerbil 0.19 beside us (`tools/r7rs-benchmarks --system tower,gerbil,gerbil-typed`): the 57 programs, and our own versions with declarations against the 19 that its authors wrote with types
- [ ] Large generated programs (found with Gerbil, 285,000 lines): all code at top level is one procedure, `%main` (145,000 lines of C, 81 s of gcc); part 0 holds all tables (1.5 GB of gcc, 3.3 before: docs/COMPILE-TIME.md), and the compiler keeps its 1.9 GB while gcc runs
- [ ] `(define g h)` where h comes from another module: calls of g are still unknown there (with `--whole` they are not)
- [x] Gerbil's expander and compiler on Tower: Gerbil builds itself, to a fixed point (docs/GERBIL.md), 28 December
- [x] Gerbil's HTTP server on Tower, on one core and several, against Gambit (docs/GERBIL.md, bench/gerbil-httpd), 30 December
- [ ] The rest of Gerbil's distribution: machine code for all modules, loaded by `gxi`; the library's own tests; `macro-character-port-...` for `std/parser/ebnf`
- [ ] The slowest 1% of the answers of that server: find out whether it is the collector
- [ ] The C is some 24 times as long as the Scheme (found with Gerbil: 6 MB, 145 MB): share paths that are now copied, shorter names, strings from a table
- [ ] Before any port to ARM: gcc fuses a multiplication and an addition there by default. The library's low-level procedures are safe (`ROUNDED`), but the flonum results of programs may differ between machines

## Ideas from Rust and Lean 4, for performance

- [x] What do our checks cost? With `TRAP` as unreachable, so that gcc deletes every check that can only end in an error, the twelve programs of bench/real
  execute 12.1% fewer instructions (12.9% without argument counts as well), but take only 6% less time (26 December, least of 9 runs by turns, on a
  busy machine; from 0.81 for infer to 1.08 for diff). So much, and no more, can proofs, types and ranges bring by removing checks. What they allow besides,
  raw numbers in records and variables, is not in this number.
- [x] Tiny loops: several steps for one test of interruptions. `assq` executes 40% of the instructions of Gambit's compiler (`make check-gsc`), 14 for each element, 3 of
  them for this test. In C, a list of 70: 1.83 ns for each element, 1.48 without the test, 1.53 with one test for 4 steps; without type checks 1.49,
  so those cost nothing. After the merge of `calls-3`, for all small loops that call nothing and allocate nothing.
- [ ] From Astra's review (27 December): leaves on and off with direct recursion as it is, and the reverse, on bench/real: median and range, size of the code, peak memory, how many
  leaves stop, for several orders of linking (placement alone can move a program by some percent)
- [ ] Also from it: live memory during a long lazy traversal, with the first collection at different depths (what captured stacks keep alive: docs/RUNTIME.md)
- [ ] Loops without intermediate lists: `map`, `filter`, `fold` and `vector-map` over each other's results become one loop (Rust's iterators)
- [ ] Specialized copies of procedures by the types of their arguments, not only by closures (Rust's generics); after the branch `types`
- [ ] Update in place of what nobody else holds (Ullrich, de Moura: *Counting Immutable Beans*, 2019; Lean 4), by analysis and not by counting. A
  continuation that is entered twice breaks it, so none may be captured in between

## Later (the design allows for it, the user asked not to build it yet)
- One back end for all targets: targets as data, segments in which nothing is left to decide, each primitive defined once: a design in
  UNIVERSAL-BACKEND.md, in eight steps. The first four before any third target.
- Other targets: JavaScript, x86-64 with our own assembler. The seam is docs/IR.md.
