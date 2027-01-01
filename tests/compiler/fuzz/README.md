# Compiler fuzzer

Random programs, run in several ways that must agree: by the seed (the
interpreter in C, which shares no code with the compiler), compiled, and in the
REPL.

    make fuzz                           2000 programs, starting with number 10000
    make fuzz FIRST=100000 COUNT=5000   others
    tests/compiler/fuzz/fuzz.py --help
    tests/compiler/fuzz/fuzz.py --first 153 --count 1 --modes gc     one, reduced if it fails
    tests/compiler/fuzz/fuzz.py --show 153                           print it

A number always gives the same program, until `generate.py` changes. `make
check-compiler` runs numbers 0 to 119, after `../regressions.scm`, where the
programs that once failed are kept. When you fix a bug, add it there, reduced.

| File | |
|---|---|
| `generate.py` | makes a program from a number |
| `direct.py` | another one, `--direct`: procedures whose recursion is a tree, and what makes direct functions stop (docs/DIRECT.md). In the programs of `generate.py` there are almost none |
| `prelude.scm` | what these programs use: bounded printing, step limit, runner |
| `fuzz.py` | compiles and runs them in batches, compares, reduces |
| `everyday.py` | the part of the generator for what people write |
| `r7rs.py`, `macros.py`, `prelude-r7rs.scm` | programs in R7RS, see below |
| `arithmetic.py` | another generator, `--arithmetic`, for the modes r7rs* and exact*: exact numbers and flonums mixed, near the limits of fixnums, and errors in the middle. Gambit is given our rules where R7RS leaves them open, so these are not tested |
| `control.py`, `prelude-control.scm` | another generator, `--control`, for the modes r7rs*: continuations that leave loops, are passed on, kept and called again, with dynamic-wind, guard, handlers, parameters, deep recursion and threads (in Gambit the bodies of the threads run one after the other). `--against evaluator`, or a directory with another version of the system, compares with that instead of Gambit |
| `coverage.py`, `constructs.scm` | list the constructs that people write and random programs do not contain |
| `modules.py` | divides a program over several files |
| `mistakes.py` | small programs with one mistake each, run one by one: `tower run`, executables and the REPL must say the same, with the line of the mistake, and never show our own frames. 20 of them are in `tests/cli/run.sh` |
| `limited.py` | runs a program with limits of time, memory and output |
| `planted.py` | plants known bugs in a copy of the system, to see if they are found |

## Modes

| Mode | The program is | Finds |
|---|---|---|
| `plain` | compiled, `-O1` | wrong code |
| `gc` | the same, `-O0`, with blocks of 32 KB, `CHECK_HEAP` | values the collector does not see; segments that take more space than they tested for |
| `asan` | the same, with the sanitizers of GCC | accesses outside of objects, undefined C |
| `module` | loaded in the REPL, then `,compile` | the same for `compile-definitions` and the module loader |
| `module-gc` | the same, in a REPL compiled like `gc` | constants and code of modules that the collector does not see |
| `whole` | divided into modules, all compiled at once, `-O0` | names of modules |
| `separate` | the same, by `tower -s`, with the options of `gc` | what interfaces say; modules that the collector does not see |
| `run` | the same, by `tower run` | loading |
| `eval` | loaded in the REPL | wrong results of the evaluator; no C compiler, thousands of programs a minute |
| `residual` | with `--specialized`: evaluated after partial evaluation, by `tests/specialize/evaluate.scm` | wrong results of `src/specialize.scm`, without a C compiler |
| `r7rs-eval` | in R7RS, loaded in its REPL | the front end, macros, the library, the evaluator; 2000 programs a minute |
| `r7rs`, `r7rs-plain`, `r7rs-run` | the same, compiled with the options of `gc`, with `-O1`, by `tower run` | wrong code for what R7RS programs do |
| `r7rs-separate`, `r7rs-asan` | the same, by `tower -s`, with the options of `gc` and `asan`. The library is compiled only once, so this is many times faster than `r7rs` | the same |
| `stops-1`, `-2`, `-3`, `-7`, `-31`; `r7rs-stops` | as `gc` and `r7rs`, and every nth test that can stop a direct function does (docs/DIRECT.md); use them with `--direct` | effects made twice, and values lost, where a direct function turns into segments |
| `wasm`; `wasm-stops-1`, `-2`, `-3`, `-7`, `-31`; `r7rs-wasm`, `r7rs-wasm-stops` | compiled to WebAssembly, run by node; the same stops there. No C compiler: about as fast as `eval` | wrong code of src/backend-wasm.scm and src/direct-wasm.scm |

With `--specialized`, the body of each program is inside of `(specialized ...)`, in any of these modes (docs/SPECIALIZE.md).
`--no-callcc` leaves out programs with `call/cc`: without it, the partial evaluator dares more.

What is compared: the value of each program or its error (kind, message and
irritants), and the values it logged on the way, in order. Flonums are compared
bit by bit.

Each program that is started has limits of time, memory (300 MB; compiled
programs 900 MB, the C compiler 1.5 GB) and output (1 MB), see `limited.py`: a program that is compiled wrongly
may do anything. `test_limits.py` tests that. With 3 jobs, count on less than 2 GB.

## What the programs contain

- Closures: over assigned variables, made in loops, that contain each other, returned
  and stored in data. Calls to known, unknown and first-class procedures, with
  up to 7 parameters, rest parameters, `apply`, a wrong number of arguments.
- Named `let` in tail position or not, nested, with accumulators that change
  type, are exchanged, or are only moved.
- Loops without calls over vectors, strings and numbers: the ones that are
  peeled. Bounds that are right and wrong, elements of mixed types, stores,
  accumulators that begin as a fixnum and continue as a double.
- Global procedures with a procedure parameter, called with known and unknown
  ones: these are specialized, and their recursion becomes a loop.
- `if`, `and`, `or`, `cond`, `case` and `match` in all positions; type tests
  followed by operations that rely on them.
- Fixnums near the limits, doubles that need a box, infinities, NaN, `-0.`.
- `call/cc`: escapes, also out of loops and `for-each`; continuations called
  again, also to go back into a loop; generators. `try`, `with-handler` and
  `raise`, with some thirty ways to fail, in deep recursion and in loops.
- Facts that hold on one of the paths to a join only, then an operation that needs
  them. Local procedures and parameters that are assigned, also in recursion.
- Globals that several procedures read before their definition has run.
- In modules: up to three files for a program, with the same short names for
  different variables; imports with and without names; variables, also those with
  procedures, that another module assigns.
- `set!` of globals and parameters, records, `parameterize`, recursion to a
  depth of 9000, and enough garbage for many collections.

- What people write: procedures with several continuations, called from several
  places, one inside of the other; procedures that return procedures; operators
  that are expressions; quoted data; about a hundred procedures of the library.

`coverage.py` compares this with the programs of the project: which form occurs
where, how local procedures are used, which operations and globals are called,
before the optimizer and after it. It prints what random programs never contain,
most common first; `coverage.py pair` only the pairs of a form and the one around
it. Run it when a bug was found by an ordinary program and not by the fuzzer.

## R7RS

These programs are compared with Gambit (`gsi -:r7rs`). Without it, the evaluator and
compiled code are compared, which have the front end and the library in common.
They contain:

- Numbers: exact integers around the limits of fixnums and far beyond, ratios, flonums, all of them
  given to the same procedure, and loops whose variables change from one to the other.
- Control: `call/cc` with ways back into what was left, `dynamic-wind`, `guard`,
  `raise`, `raise-continuable`, handlers, `parameterize`, promises, several values, one
  inside of the other. A trace tells the order of events.
- Macros: ellipses, also nested; literals, recursion, definitions, `let-syntax`. We expand
  each use by hand, too, with a name of its own for each variable. In the version with the
  macro, names clash as much as they may: a variable of the program is called `if`, `=>`
  or like one that the macro binds. A line `MACRO` says that the two differ. Gambit, which is
  not hygienic, gets the expansion only.
- Data: strings beyond ASCII, characters, vectors, bytevectors, lists, records; also with wrong arguments.

The programs avoid what the report leaves open, as far as others differ from us there: the
order of evaluation of arguments, the sign of a zero, `(* 0 x)` for a flonum `x`, what
list procedures do with something else than a list, a handler that returns from `raise`.
Bars around symbols like `|λ|` are not compared: the report requires them, Gambit leaves them out. Where a program writes into
a string, `write-alike` of the prelude does it without them, after reading the symbol again.

## What they do not contain

- Threads, channels, ports, files, `define-macro`, `include`, `%` operations.
- Large procedures: a program has at most 1500 forms, more than 255 live
  variables or 30 arguments never happen.
- In R7RS: input and output except for string ports, `eval`, libraries, `syntax-rules` with another ellipsis.
- Hash tables (the seed runs all of the library as
  source, so an error in the library itself is never seen here).
- What the language leaves open, where the two do differ: `eq?` of flonums,
  changed literals, a `letrec` variable read before its value, continuations
  called from another top-level form.
- A program that takes more than 3000 steps of recursion, or that the seed cannot
  finish, says nothing: both stop, or it is skipped. Speed and memory use are not
  compared.

## Planted bugs

`planted.py` puts one bug at a time into a copy of the system, and runs up to 480 programs, in mode `gc` unless the table says
something else. `planted.py --list` says what each one is. Without a bug, the same
480 programs showed no difference. (macro-scope was tried before `r7rs.py` was last extended: the number may be
another now.) lost-carry has only sums of fixnums: that random programs carry out of the sum of two large integers is too rare, and
`tests/numbers/compare.py` finds that.

stack-frames, macro-scope, macro-literals, wind-order, wind-state and places have moved with the code since their numbers were
found, and have not been tried again.

| Bug | Found |
|---|---|
| parallel-assignment | 9 of 120, the first is number 31 |
| test-facts, lifted-variables | the compiler does not compile itself |
| loop-types | 6 of 30, the first is number 2 |
| join-facts | 3 of 30, the first is number 5 |
| quotient-type | 1 of 120, number 34 |
| closure-cycles | 2 of 30, the first is number 8 |
| parameter-cells | 7 of 30, the first is number 5 |
| live-variables, loop-parameters, stack-frames | all of 30 |
| dropped-effects | 23 of 30 |
| assigned-procedure | 9 of 30 |
| specialized-assigned | 4 of 30 |
| early-reads | 2 of 30, the first is number 4 |
| boxes | 2 of 30, the first is number 2 |
| loop-boxes | 1 of 30, number 2 |
| restart-arguments | 2 of 480, the first is number 185 |
| unused-self | 3 of 30, the first is number 2 |
| lost-self | 1 of 30, number 24 |
| slow-untested (`exact`) | 19 of 30, the first is number 0: they die before their first test, as the library starts |
| module-names (`separate`) | 25 of 30 |
| imported-names (`separate`) | 2 of 30, the first is number 0 |
| interface-variables (`separate`) | 2 of 30, the first is number 1 |
| interface-assigned (`separate`) | 21 of 30 |
| macro-scope (`r7rs-eval`) | all of 30 |
| lost-carry (`r7rs-eval`) | 3 of 30, the first is number 18 |
| macro-literals (`r7rs-eval`) | 1 of 30, number 12 |
| wind-order (`r7rs-eval`) | 5 of 120, the first is number 38 |
| wind-state (`r7rs-eval`) | 5 of 120, the first is number 32 |

With `--arithmetic`, and with `mistakes.py` (in `make check` it runs only 20 programs):

| Bug | Found |
|---|---|
| sum-overflow (`arithmetic`) | 4 of 30, the first is number 17 |
| swapped-operands (`arithmetic`) | 28 of 30 |
| ratio-not-reduced (`arithmetic`) | 9 of 30, the first is number 4 |
| not-in-the-program (`mistakes`) | 2 of 20, the first is number 1 |
| silent-assignment (`mistakes`) | 6 of 400, the first is number 157 |
| no-place (`mistakes`) | not tried yet |

Those called stale-* are in the separate compilation of modules. `../../modules/projects.py` hunts them, with random programs
of several modules that are changed step by step and built again: 12 projects of 8 changes, and 36 more if these find nothing.
What fails is built again without the bug: if it fails then too, nothing was found. Without a bug all were right.

| Bug | Found |
|---|---|
| stale-users | 2 of 12: 0, 6 |
| stale-includes | 2 of 12: 2, 10 |
| stale-headers | 7 of 48, the first is number 18 |
| stale-options | 2 of 12: 3, 5 (now other options are in another directory: same-names, below) |
| stale-objects | 1 of 12: 11 |
| stale-lines | 1 of 12: 3 |
| stale-constants | 2 of 12: 2, 9 |
| stale-helpers | 1 of 16, number 10, with an earlier version of the projects |

These were hunted before modules had several parts. The next ones are about those parts, and about executables that are kept.
Each names the changes that can show it, 3 or 4 for a project:

| Bug | Found |
|---|---|
| part-text | 3 of 3: another result |
| part-order | 3 of 3: does not build, or another result |
| part-headers | 3 of 3: another result, or another object than in a build from nothing |
| part-options | 2 of 3: another result |
| places | 3 of 3: another result |
| link-objects | 2 of 3: another result |
| link-output | not in 3 projects: by chance none of them replaced the executable by another. `../../modules/run.sh` catches it ("not linked: another file") |

And one is in the parts that `make` keeps: kept-options, which the test of the kept parts catches (`../../cli/parts.sh`).

## Planted bugs: direct functions

`planted.py` puts six bugs into direct functions (docs/DIRECT.md), one at a time, and runs up to 480 programs with `--direct`. Since 31 December each is also run in mode `stops-3`,
where every third test that can stop a direct function does:

| Bug | Found with `gc` alone | With `stops-3` |
|---|---|---|
| late-frame | 2 of 480, the first is number 271 | 4 of 120, number 53 |
| late-variable | 3 of 30, number 7 | 20 of 30, number 0 |
| effects-twice | 1 of 120, number 118 | 1 of 30, number 3: `check-direct` in src/direct.scm stops the compiler |
| calls-twice | 2 of 480, number 174 | 9 of 30, number 1: the same |
| direct-space | no: nothing goes wrong unless more than the reserve of 1024 words is allocated at once, and no program does. `wide-tree` in `../direct.scm` does | no |
| returned-value | 1 of 30, number 20 | 7 of 30, number 0 |

Four more are in what makes doubles of parameters and results (src/doubles.scm). They are run in the modes `wide` and `wide-stops-3`, too, with blocks of 131072 bytes: in those of `gc` such functions never
run, and then nobody finds double-untested (480 programs). With them:

| Bug | Found |
|---|---|
| double-untested | 11 of 30, number 8 |
| double-stopped | 2 of 30, number 24 |
| double-boxes-lost | 2 of 30, number 11 |
| double-dead-way | 1 of 120, number 53, since the programs with only arithmetic ask `fixnum?`, too; none of 120 before. `asks-later` in `../doubles.scm` finds it for certain |

Three more are in src/direct-wasm.scm, and run in the modes `wasm` and `wasm-stops-3`:

| Bug | Found |
|---|---|
| wasm-late-variable | 17 of 30, the first is number 0 |
| wasm-shared-frames | 22 of 30, number 0 |
| wasm-returned-value | 7 of 30, number 0 |

## Planted bugs: leaves

Six in src/leaves.scm and what it adds to src/backend-c.scm (docs/DIRECT.md). `planted.py` hunts them with `../leaves.scm`, not with random programs: of 480, 2 found
leaf-effects-twice, and none leaf-calls-twice. `../leaves.scm` finds all: five by a wrong answer or by not ending (leaf-space), and the C for leaf-results is refused by gcc.
At first it missed leaf-calls-twice, leaf-loops and leaf-boxes; their cases were added then.

Two in the inlining of the IR (src/inline.scm, docs/PIPELINE.md), hunted with `../in-place.scm` in the same way: in-place-captured and in-place-branches.

## Planted bugs: types of places, and raw doubles in records

Ten in src/places.scm (docs/TYPES.md, docs/FLONUMS.md) and the collector, each hunted with up to 480 programs of `--records`, which
check the types while they run (`TOWER_CHECK_TYPES`):

| Bug | Found |
|---|---|
| stored-by-setter | 9 of 30 |
| stored-by-cas | 14 of 30, 12 of them by src/ir-check.scm |
| stored-by-allocation | 29 of 30 |
| stored-blindly | 2 of 480, the first is number 166 |
| escaping-parameters | 30 of 30, by src/ir-check.scm |
| other-arguments | 30 of 30 |
| stale-readers | the compiler does not compile itself |
| forgotten-globals | 30 of 30 |
| raw-place | 14 of 30 |
| raw-doubles-scanned | no: hardly any double looks like a pointer. Those of `../../threads/records.scm` do, and it crashes |

At first none of these programs had a raw field, and nobody noticed until a planted bug was not found: a program that computes the name of a variable, or
uses `%record-cas!` like the library, has none, and one such case is enough for its whole batch. So computed names are now only in the
batches with `poke`. Programs 149 and 392 differ without any bug, in the text or order of errors, and do not count.
