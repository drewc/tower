# The WebAssembly back end

    bin/tower --wasm prog.scm                              # writes prog.wasm, and prog.js if the program has `js` bodies
    node runtime/wasm/tower.js prog.wasm argument ...

This is the way in. The guide is [docs/WASM.md](../../docs/WASM.md): how things are, why, what went wrong, how to debug. (Until 29 December
2026 the guide was this file; upstream moved it.) Read its sections 1, *The rules*, and 2, *The map*, before you change anything, and 22 to 25 when something fails.
If a text and the code disagree, the code is right: correct the text. General rules for this fork: [tower-patches/AGENTS.md](../../tower-patches/AGENTS.md).

| | |
|:--|:--|
| `src/cut.scm` | cuts procedures into segments, for C and WebAssembly alike |
| `src/backend-wasm.scm` | the code generator, from segments to trees of instructions |
| `src/wasm-runtime.scm` | the runtime, written as such trees |
| `src/wasm.scm` | the writer (assembler), from trees to the bytes of a module |
| `src/wasm-module.scm`, `src/wasm-cold.scm` | side modules, and the second file of `--cold`: [docs/SIDE-MODULES.md](../../docs/SIDE-MODULES.md) |
| `src/host-js.scm`, `lib/js.scm` | `js` bodies of `define-host`: [docs/HOST-JS.md](../../docs/HOST-JS.md) |
| `lib/collector.scm` | the inner loop of the garbage collector |
| `runtime/wasm/tower.js` | the loader: WASI and the bridge to JavaScript, for node, Deno, gjs, jsc and browsers. One file without dependencies |

What breaks most easily:

- No Scheme value may be only in a WebAssembly local where a collection can happen; the test for space comes before any effect.
- Every call between Scheme procedures is a tail call.
- In `tower.js`, an address from WebAssembly needs `>>> 0`, and no view of `memory.buffer` outlives a call into the program.
- A function has at most 26 parameters (`wasm-max-parameters`): beyond that, V8 on arm64 ends the process. `src/wasm.scm` puts the others in memory.
- A new global that can hold a Scheme value belongs in `wasm-root-globals`, too.
- Global names begin with `wasm-`, those of the bridge with `js-` or `%js-`.

Tests, after `make`; they need node:

    make check-wasm             # quick: the same output as by way of C
    make check-wasm.all         # all, and the compiler compiles itself to the same bytes
    make check-gambit-mode      # Gambit mode, in WebAssembly too

**A change is coming.** The release line `gerbil-app` has much that is not here: a `--cold` that writes several files, packed code, evaluation that is loaded when
it is needed, snapshots (`src/wasm-pack.scm`, `src/lazy-eval.scm`, `runtime/wasm/snapshot.mjs`, `runtime/wasm/compiler.mjs`). It is being ported into `gerbil-patches` (branch `gerbil-try-port`, not published yet), and that may change the internals of the writer, the runtime and `tower.js`. Before a larger change in these files, look at `gerbil-app`, and ask whoever does the port; after the port,
check this file and the guide again. `gerbil-app` has the old guide under this file's name: in the merge keep this file, and put what is new there into `docs/WASM.md`.
