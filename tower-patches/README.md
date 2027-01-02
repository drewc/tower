# Our changes to Tower

[Tower](https://github.com/belmarca/tower) is a Scheme system by Marc-André Bélanger. This fork is to Gerbil what
[our fork of Gambit](https://git.cons.io/mighty-gerbils/gambit) is: it carries what Gerbil needs before upstream has it, and Gerbil
pins a commit of it. The table tracks what is submitted to Tower and what we maintain here.

For Gerbil v0.19.1, Tower is the default bootstrap. Gernel, the shared Gerbil kernel, is the primary back end for the platforms
it supports, and Tower is the back end for what Tower supports and Gernel does not. Gambit stays a choice beside them.

| Branch | What it is |
|---|---|
| `main` | upstream's `main`, unchanged |
| `gerbil-patches` | our staging for Tower's release: upstream and all that Gerbil needs; this is what Gerbil pins |

## Upstream pull requests

Our fork comes first: `gerbil-patches` has what every open pull request to
[belmarca/tower](https://github.com/belmarca/tower/pulls) proposes, so nothing of ours waits for upstream. It has all of upstream's
`main` (`5e064c3d`), too. It lives at [mighty-gerbils/tower](https://git.cons.io/mighty-gerbils/tower), which GitHub's
`drewc/tower` mirrors for builds and pull requests.

| PR | What | State | Next |
|---|---|---|---|
| [#1](https://github.com/belmarca/tower/pull/1) | Tower as Gerbil's bootstrap: all of `gerbil-patches` | draft, follows our branch | upstream asked (2026-12-29) to split it: the parts below |
| [#5](https://github.com/belmarca/tower/pull/5) | JavaScript as a host: `(js "...")` | open, conflicts with `main` | upstream's review |
| [#7](https://github.com/belmarca/tower/pull/7) | a JavaScript back end, a prototype | draft, conflicts | upstream cleans up its retargetable back ends first (2026-12-31) |
| [#10](https://github.com/belmarca/tower/pull/10) | the next collection waits for 4 times the static data | open, conflicts | upstream is considering another fix, in the collector (2026-12-31) |
| [#11](https://github.com/belmarca/tower/pull/11) | clang 18, ARM64 Linux | draft, conflicts | |
| [#12](https://github.com/belmarca/tower/pull/12) | what `std/ffi` needs of the C interface | draft, conflicts, behind our branch | upstream's `main` has no C interface: ours is the one to bring there |
| [#13](https://github.com/belmarca/tower/pull/13) | native modules | draft, conflicts | |
| [#14](https://github.com/belmarca/tower/pull/14) | smaller WebAssembly programs for web apps | draft, conflicts | |
| [#15](https://github.com/belmarca/tower/pull/15) | compilers without `musttail` | draft, merges cleanly | |
| [#16](https://github.com/belmarca/tower/pull/16) | Gambit mode in WebAssembly: files, `system-version`, the reader | draft, conflicts | |
| [#17](https://github.com/belmarca/tower/pull/17) | tables and thread groups made at their first use | draft, conflicts | |
| [#18](https://github.com/belmarca/tower/pull/18) | the small flonum printer | open, merges cleanly | upstream's review |

Merged upstream: [#2](https://github.com/belmarca/tower/pull/2), [#3](https://github.com/belmarca/tower/pull/3),
[#4](https://github.com/belmarca/tower/pull/4), [#6](https://github.com/belmarca/tower/pull/6),
[#8](https://github.com/belmarca/tower/pull/8) and [#9](https://github.com/belmarca/tower/pull/9). The states are those of 2027-01-01.

## Changes

| Change | Where | Upstream |
|---|---|---|
| Correctly rounded `exp`, `log`, `expt`, `sin`, `cos`, `tan`, `asin`, `acos`, `atan` and `sqrt`, without libm; native Gambit mode uses C's libm, as Gambit does (`lib/gambit/gambit-libm.scm`) | `lib/elementary.scm` | [#2](https://github.com/belmarca/tower/pull/2), merged on 2026-12-29 |
| A back end for WebAssembly that needs nothing but a JavaScript engine: `--wasm` | `src/backend-wasm.scm`, `src/wasm.scm`, `src/wasm-runtime.scm`, `runtime/wasm/tower.js` | [#3](https://github.com/belmarca/tower/pull/3), merged on 2026-12-29 |
| `eval` finds what a library passes on under another name, and what comes from `(tower core)` | `src/r7rs-compile.scm` | [#4](https://github.com/belmarca/tower/pull/4), merged |
| JavaScript as a host: `(js "...")` bodies of `define-host`, promises, callbacks, `(tower js)` | `src/host-js.scm`, `docs/HOST-JS.md` | [#5](https://github.com/belmarca/tower/pull/5), open |
| [Gambit mode](#gambit-mode): `--gambit` compiles Scheme written for Gambit, such as what `gxc` writes | `lib/gambit/gambit.sld`, `lib/gambit/gambit-*.scm` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| Gambit's threads are Tower's own green threads, on one processor or several | `lib/threads.scm`, `lib/gambit/gambit-threads.scm` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| `(declare (not interrupts-enabled))`: no other thread runs meanwhile, in both back ends | `src/` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| In a page, the event loop has a turn after 8 ms of computing, so the page is painted meanwhile | `src/wasm-runtime.scm`, `runtime/wasm/tower.js`, `docs/THREADS.md` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| `make install PREFIX=...`, into a prefix that can be moved: what Gerbil's `--enable-targets=wasm` runs | `Makefile`, `tools/install-commands`, `tests/install` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| [Smaller programs](#smaller-programs): `--small`, `--no-eval`, `--no-function-names`, `--short-backtraces`, `--keep` | `src/` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| `--cold NAMES`: a second WebAssembly file with the procedures that a recording didn't see, loaded when one is called | `src/`, `runtime/wasm/tower.js`, `docs/SIDE-MODULES.md` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| `--small`: a resumed loop loads the captured variables again that only the code behind it uses | `src/backend-c.scm`, `tests/compiler/resumed.scm` | [#8](https://github.com/belmarca/tower/pull/8), merged |
| A loop's temporary variables are declared also where its parameters are declared already; gcc rejected `std/text/rx` | `src/backend-c.scm`, `tests/compiler/regressions.scm` | [#8](https://github.com/belmarca/tower/pull/8), merged |
| Gambit mode under node: IPv4 addresses of a name come first, as in Gambit | `lib/gambit/gambit-js.scm` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| Gambit's error messages and exceptions where ours differed, the writing of cycles, `##vector-index?` | `lib/gambit/`, `src/` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| WebAssembly: no function takes more than 26 parameters (V8 on arm64 ends the process otherwise) | `src/wasm.scm` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| `--backtraces full\|separate\|none`: where the descriptions of procedures are | `src/`, `lib/debug*.scm`, `runtime/wasm/tower.js` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| WebAssembly: a breath no longer leaves the program's wish to leave set, which lost a wakeup | `src/wasm-runtime.scm`, `tests/gerbil/js-wish.scm` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| A program that waits for what cannot come ends with status 70, also while JavaScript holds its procedures | `runtime/wasm/tower.js`, `lib/js.scm`, `tests/wasm/js-stuck.scm` | [#5](https://github.com/belmarca/tower/pull/5), open |
| C: the arguments of a jump and of `%trap` are read before the heap pointer (wrong results with clang) | `runtime/c/vm.h`, `tests/compiler/order.py` | [#6](https://github.com/belmarca/tower/pull/6), merged |
| C: a compare-and-swap whose answer is unused is still made; a table filled by several threads no longer loops for ever | `src/`, `lib/srfi/69.sld`, `lib/r7rs/data.scm` | [#9](https://github.com/belmarca/tower/pull/9), merged |
| The next collection waits for 4 times the size of the static data: much faster with large programs | `runtime/c/heap.c` | [#10](https://github.com/belmarca/tower/pull/10), open |
| Builds with clang 18 or later, and on ARM64 Linux | `Makefile`, `bin/tower`, `runtime/c/vm.h`, `src/direct.scm` | [#11](https://github.com/belmarca/tower/pull/11), draft |
| A C compiler without `musttail` (GCC 14 and older) builds Tower: segments and direct functions return to a loop instead of tail-calling each other; `-std=gnu23` or `-std=gnu2x`; GCC 11 or later, clang 13 or later (`TOWER_TRAMPOLINE`, `TOWER_NO_MUSTTAIL=1` to force) | `runtime/c/vm.h`, `runtime/c/control.c`, `runtime/c/host.c`, `runtime/c/system.c`, `runtime/c/scheduler.c`, `runtime/c/module.c`, `runtime/c/heap.c`, `Makefile`, `bin/tower`, `src/run.scm`, `src/direct-c.scm`, `tools/count-checks`, `tools/count-checks.h`, `README.md`, `docs/DIRECT.md` | [#15](https://github.com/belmarca/tower/pull/15), draft |
| Native modules: `--loadable-module` compiles a shared object that a program built `--with-modules` loads, in R7RS and Gambit mode; in Gambit mode also an object to link into an executable | `lib/modules-native.scm`, `src/r7rs-compile.scm`, `src/run.scm`, `runtime/c/module.c`, `bin/tower`, `docs/MODULES.md` | [#13](https://github.com/belmarca/tower/pull/13), draft |
| A back end for JavaScript, a prototype: `build/tower-compiler --library lib/ --js` writes a script for node, Deno or a page. The core language only: no R7RS, so no `--gambit --js`; no threads; `tower` has no `--js` yet | `src/backend-js.scm`, `runtime/js/`, `lib/js-integers.scm` | [#7](https://github.com/belmarca/tower/pull/7), draft |
| Gambit mode: what `std/ffi` and other modules of Gerbil need of Gambit's C interface and reader: foreign objects asked about from C and given other tags, pointer types written out in `c-lambda`, `c-lambda` names that don't meet between modules compiled each by itself, `(. x)`, `~~lib/_gambit#.scm` | `lib/gambit/gambit-c.scm`, `lib/gambit/gambit-more.scm`, `src/r7rs.scm`, `lib/r7rs/read.scm`, `tests/gambit-mode` | [#12](https://github.com/belmarca/tower/pull/12), draft |
| `--level small` and `--level balanced` for a program sent to a browser: `--small`, no function names, backtraces in a file of their own, `+ - * /` and comparisons on what is no two fixnums by runtime functions in the library, `--no-eval` when nothing evaluates; `--eval` and `--function-names` override | `src/`, `src/backend-wasm.scm`, `src/wasm-cold.scm`, `docs/BACKENDS.md` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| `--files NAMES`: a program in files for pages, each loaded before it is needed; with `--cold`, page files | `src/wasm-cold.scm`, `runtime/wasm/tower.js`, `docs/SIDE-MODULES.md` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| `--lazy-eval`: the evaluator and what it needs in the second file, loaded at the first `eval` | `src/lazy-eval.scm`, `lib/r7rs/eval-lazy.scm`, `docs/SIDE-MODULES.md` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| `--hashed-names`: one digest of a build in the names of its files; `--path-map OLD=NEW`: no directory of the machine that built a file in its names | `src/`, `src/wasm-cold.scm`, `docs/BACKENDS.md` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| `--snapshot`: a program saved where it asks and started from there; checkpoints (`runtime/wasm/snapshot.mjs`) | `src/driver.scm`, `src/wasm-pack.scm`, `runtime/wasm/snapshot.mjs`, `tests/wasm/` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| The compiler as WebAssembly in one process: `runtime/wasm/compiler.mjs` builds programs in node or a page, with every file in memory | `runtime/wasm/compiler.mjs`, `tests/wasm/compiler.mjs` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| `--cold`: a list's names without the numbers that gxc and the compiler make; `-name` lines and `-PREFIX/*` lines; a stale list says how many of its names the program no longer has | `src/wasm-cold.scm`, `docs/SIDE-MODULES.md` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| `(gambit)`: operations on vectors of numbers, `vector-set`, `vector-inc!`, bit operations; the C macros of f64vectors that `std/number/flonum` writes; `##read`, `f64vector-swap!`, `##continuation-return` | `lib/gambit/gambit-vectors.scm`, `lib/gambit/gambit-c.scm`, `lib/gambit/gambit-read.scm` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| A continuation made inside a JavaScript callback can be called inside it; one made outside is refused; `guard`, `dynamic-wind` and `exit` inside a callback | `src/wasm-runtime.scm`, `lib/js.scm`, `runtime/wasm/tower.js`, `docs/HOST-JS.md` | [#5](https://github.com/belmarca/tower/pull/5), open |
| Many texts of one shape are one `define-host` (`define-host-constant`, `js-function`): they cost nothing in the program | `src/host-js.scm`, `docs/HOST-JS.md` | [#5](https://github.com/belmarca/tower/pull/5), open |
| An uncaught record or `(gambit)` structure is printed with the name of its type | `lib/gambit/`, `lib/errors.scm` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| Gambit mode in JavaScript: TCP ports (node's `net`, which Bun and Deno have too), the ports of child processes, process ids | `lib/gambit/gambit-js.scm`, `lib/gambit/gambit-more.scm`, `runtime/wasm/tower.js` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| C interface: `long long`, headers with include guards declared by several modules, Tower's own `_gambit#.scm` (ported from Gambit's, which keeps its notice) | `lib/gambit/gambit-c.scm`, `lib/gambit/_gambit#.scm`, `lib/gambit/_gambit-syntax#.scm` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| Gambit mode: `namespace` as far as `std/ffi` needs it: a listed name can also be called with its prefix | `lib/gambit/gambit-syntax.sld`, `docs/R7RS.md` | [#1](https://github.com/belmarca/tower/pull/1), draft |
| A small flonum printer in the core (`lib/decimals.scm`): Schubfach with a constant powers-of-ten table; printing fixnums and flonums in `--whole` R7RS programs without eval no longer keeps the exact/bignum tower | `lib/decimals.scm`, `lib/layout.scm`, `lib/numbers.scm`, `lib/output.scm`, `lib/r7rs/`, `tools/wide-powers.py`, `src/compile.scm` | [#18](https://github.com/belmarca/tower/pull/18), open |

#1 shows the Gambit mode and what goes with it in one diff; what is left of it when the others are merged will be split, too.

When you add a change, commit it with its tests, and add it to this table. When upstream merges one, write that here: the next
merge of upstream may conflict with our version, and then upstream's is the one to keep.

## How the branch moves

- Changes come in as pull requests here, or as merges from the branches of the upstream pull requests.
- `main` follows upstream and is merged into `gerbil-patches`. The branch is never rebased or force-pushed: Gerbil's history pins
  commits of it.
- Gerbil moves its pin in a commit of its own, after its tests have passed with the new one.
- What upstream could use goes there in pull requests that stand alone, without anything that only Gerbil needs. Upstream reviews
  them on their own terms, so the version that lands can differ from ours.

## Gambit mode

`tower --gambit program.scm` compiles Scheme for Gambit as it is: its syntax, `##` primitives, `c-lambda`, ports, threads, tables,
structures, exceptions and `eval`. Gerbil 0.19, unchanged, builds itself and its library with it. The names are defined by Tower's
library `(gambit)`, which has no code of Gambit's.

`make check-gambit-same` and `make check-gambit-mode` ask Tower what a real Gambit has been asked, and compare the answers.
`docs/GERBIL.md` lists what differs, and how to run Gerbil's own tests.

The less Gerbil asks of Gambit's names, the smaller this can be. Primitives that Gerbil's core provides by itself need nothing here.

## Smaller programs

A web page loads the whole program before it starts. With `--small --no-eval --no-function-names --short-backtraces`, WebAssembly
files leave out what the program can't reach, and prefer little code to fast code where it doesn't run often. `docs/GERBIL.md` has
the sizes.

## Testing

From the root of a checkout, with a C compiler and make; `check-wasm` needs node, too:

    make -j2
    make check              # Tower itself
    make check-wasm         # the same programs in WebAssembly
    make check-gambit-mode  # Gambit mode
    make check-gambit-same  # the answers of a real Gambit

`tests/gerbil/webapp/test.sh` builds the web app of Gerbil's tutorial and uses it in a browser. It needs a built checkout of Gerbil.
