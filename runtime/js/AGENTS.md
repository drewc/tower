# The JavaScript back end: a prototype

    build/tower-compiler prog.scm --library lib/ --js -o prog.js
    node prog.js argument ...

`src/backend-js.scm` writes a script; `tower.js`, without its comment lines, stands at the start of it. The compiler
reads that file from beside its library. Only `build/tower-compiler`, for the core language, can do this: `bin/tower` has no `--js` yet, and
`build/tower-r7rs --js` stops at `lib/r7rs/utf-8.scm`. General rules for this fork: [tower-patches/AGENTS.md](../../tower-patches/AGENTS.md).

**Where this goes.** Gerbil's unit tests must pass through this back end, too, before Gerbil v0.19.1. The JavaScript is to be Tower's own output, never
that of Gambit's JavaScript back end. That needs `--gambit --js`, and so R7RS and threads first.

**Names and licenses.** Global names in `src/backend-js.scm` begin with `js-`; names in the script with `$`, or `R_` for
procedures of the runtime, but for the registers `a0`..`a7` and `X`. Parts of Gambit's JavaScript
runtime may be ported: keep their notices and mark them `Apache-2.0 OR LGPL-2.1-only`. There are none so far.

**Hosts.** The same script runs in node, in Deno (`deno run -A prog.js`), and in pages and workers, where it only defines
`tower(options)`, with the interface of `runtime/wasm/tower.js` (see the top of `tower.js`; files are in memory; no
environment). The compiler puts all inside `function $program($given)`, so that each call of `tower` starts anew.
`tests/wasm/browser.py -j chromium prog.js argument ...` runs a program in a page, with `-w` in a worker.

**Control.** A procedure is a JavaScript function without parameters that returns the next one to run. Arguments are
in `a0`..`a7` and then in `X`; the value of a return in `$v`. `$S` is our stack: a call pushes what `src/live.scm`
says it needs, then the function that takes them. So a function is written for each place a call returns to. A join or
loop is a label, unless a `goto` reaches it from another function (one that a call returns to); then it is a function
of its own, and the goto pushes what it needs.

**Errors.** An operation that fails throws; `$run` calls `%trap` on top of the stack as it is.

**Values.** A fixnum has 61 bits: a number up to 2^53 - 1 in size, a BigInt beyond, always the number if it can be.
A flonum is a box, `$F`. A variable that `src/improve.scm` holds as a double always has a raw number: in locals, parameters,
registers and frames; it gets a box where it is used as a word. So the back end reads such variables through `js-atom`
(a word) or `js-raw` (a double), never by their names alone: a raw number that got out as a word would be a fixnum. The
flonum fields of a record are raw too, in an array of their own, `e`. A string of the core language is a `Uint8Array`; a character an object, one
for each code point.

**Exact numbers** (`(exact-numbers)`, `lib/exact.scm`). A large integer, beyond 61 bits, is a BigInt too: `$isfix` tells
them apart by their size, and a ratio is a `$Q`. So for `--js` the compiler takes `lib/js-integers.scm` in the place of
`lib/digits.scm` and `lib/integers.scm`, and the operations on whole numbers are procedures of the runtime, done by the
engine; `src/driver.scm` lists them, and `src/kinds.scm` knows which of them may make a large integer. `%digit-ref`
still gives digits in base 2^60, so hashes are those of C. Tested by `tests/numbers/calculator.scm` against Python:

    build/tower-compiler tests/numbers/calculator.scm --library lib/ --js -o calc.js
    printf '#!/bin/sh\nexec node %s "$@"\n' "$PWD/calc.js" >calc && chmod +x calc && python3 tests/numbers/compare.py ./calc 1 600

`tests/numbers/numbers.scm` passes without its three forms that need threads.

**What 61 bits cost** (2026-12-30, node 22 on a busy machine, fastest of three; `bench/js/variants.js` patches the runtime
of a compiled script to try the other ways):

| | as now | 61 bits, bit operations on numbers without BigInt | 53 bits, never a BigInt | wasm | C |
|---|---|---|---|---|---|
| `bench/sha256.scm 150` | 25.1 s | 8.9 s | 7.4 s | 0.17 s | 0.09 s |
| `bench/js/string-table.scm` | 0.37 s | as now | 0.31 s | 0.12 s | 0.03 s |

`bench/js/large.js`, the factorial of 3000 and its square, 20 times: the BigInt of JavaScript 74 ms, digits in base 2^60
(BigInts) 2.1 s, digits in base 2^24 (numbers) 7.6 s. So large integers are BigInts, not digits, whatever the fixnums are,
and 61 bits stay: most of what sha256 loses is in how the runtime does `bitwise-and` and the like, not in the size.

**Low-level procedures** that use only numbers (`lib/elementary.scm`) become plain functions; a word of a fixnum is 8 times
its value, as in C. The descriptions that `procedure-name` and `procedure-parameters` read are on the functions; frames
are not described, so a backtrace shows none.

**Tests.** `tests/lib/run.sh tools/compile-and-run-js`: all pass but `test-files`, which starts other programs
(`%start-program`). The job `js` of `.github/workflows/try.yml` accepts this one failure, for this reason only: when it is mended, change the job.

**Missing**. A program says so when it needs one ("not in the runtime for JavaScript yet", status 70), but for R7RS and `--gambit`, which do not compile:
starting other programs, directories, signals, threads, complex numbers, R7RS (its libraries have 65 low-level procedures, in
`lib/r7rs/utf-8.scm`, `strings.scm`, `buffers.scm`, `data.scm` and `decimals.scm`, and it needs threads), modules, host code, the REPL and
`eval` of modules, the debugger's view of frames and names, `lib/low.scm` for anything but `string=?`, `string-hash`,
`string-copy!` and `%find-byte`.

**Differences from C.** `eq?` of two equal large integers is `#t` (BigInts compare by value), so `case` matches them. An
integer of more bits than the engine allows is the error "out of memory"; C computes larger ones.
