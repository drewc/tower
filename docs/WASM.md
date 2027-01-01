# Scheme in WebAssembly: what we know

For whoever works on Tower's WebAssembly target next, person or agent; and for anybody who wants to make a Scheme (or another language with
tail calls, `call/cc`, a garbage collector and threads) run in WebAssembly without help from other tools. It says how things are, why, what went
wrong on the way, and how to find out what is wrong now.

What a user wants to know is in [BACKENDS.md](BACKENDS.md#webassembly). If this file and the code disagree, the code is right: correct this file.

Contents

1. [The rules](#1-the-rules)
2. [The map](#2-the-map)
3. [Decisions, and what we did not do](#3-decisions-and-what-we-did-not-do)
4. [Values](#4-values)
5. [Memory](#5-memory)
6. [Code: segments, frames and tail calls](#6-code-segments-frames-and-tail-calls)
7. [The test for space](#7-the-test-for-space)
8. [Procedure calls](#8-procedure-calls)
9. [The garbage collector](#9-the-garbage-collector)
10. [Continuations and exits](#10-continuations-and-exits)
11. [Threads](#11-threads)
12. [Numbers](#12-numbers)
13. [Strings and symbols](#13-strings-and-symbols)
14. [Errors, backtraces, debuggers](#14-errors-backtraces-debuggers)
15. [The assembler and the binary format](#15-the-assembler-and-the-binary-format)
16. [The system: WASI](#16-the-system-wasi)
17. [The loader, `tower.js`](#17-the-loader-towerjs)
18. [Calling JavaScript, and promises](#18-calling-javascript-and-promises)
19. [Browsers](#19-browsers)
20. [`eval`, whole programs, and what gets lost](#20-eval-whole-programs-and-what-gets-lost)
21. [Speed and size](#21-speed-and-size)
22. [Mistakes we made](#22-mistakes-we-made)
23. [How to test](#23-how-to-test)
24. [How to debug](#24-how-to-debug)
25. [Recipes](#25-recipes)
26. [What is missing, and ideas](#26-what-is-missing-and-ideas)
27. [If you start from nothing](#27-if-you-start-from-nothing)

---

## 1. The rules

Break one of these and something fails far away from what you have changed.

1. **No external tool.** The compiler writes the bytes of the module. No clang, binaryen, wabt or linker, not even for tests that must run. A JavaScript engine is
   all that is needed, and the compiler can compile itself there. (Using such a tool to look at our output is fine.)
2. **No Scheme value lives only in a WebAssembly local across something that may collect.** The collector sees memory and a few named globals, never locals or the engine's stack.
3. **The test for space comes before any effect** of a function. If it fails, the function starts again from its beginning.
4. **Every call between segments is a tail call** (`return_call`, `return_call_indirect`). The engine's stack does not grow with the program's.
   Direct functions call each other with plain `call`, but [only so deep](#direct-functions), never what is not one, and they stop before anything collects or suspends. Besides them only leaf helpers of the runtime and low-level procedures are called with plain `call`, and they never collect, never suspend, and never call Scheme.
5. **A frame starts with a return address, with tag `100`; nothing else on the stack has this tag.** That is how frames are told apart.
6. **The program imports only `wasi_snapshot_preview1`**, unless it has `js` bodies. (A side module or a cold file imports from its program, too.) The older way to JavaScript, `%javascript`, is a second meaning of `path_readlink`, not a new import: such a module
   still runs where there is no JavaScript.
7. **The same words as in C.** If a representation changes, it changes in `runtime/c/word.h`, in `docs/VALUES.md` and here. A program must print the same with both targets; the tests compare them.
8. **In `tower.js`, every address that comes from WebAssembly needs `>>> 0`.** An `i32` arrives as a signed number. Above 2 GB it is negative.
9. **`memory.buffer` changes when memory grows.** Never keep a `DataView` or `Uint8Array` on it across anything that may run the program.
10. **What the runtime does not have fails when it is called, with a message, not when it is compiled.** The library mentions more than any program uses.

## 2. The map

| | |
|:--|:--|
| `src/wasm.scm` | the assembler: from trees (S-expressions) to the bytes of a module. 365 lines, knows nothing about Scheme |
| `src/backend-wasm.scm` | the code generator: from the IR ([IR.md](IR.md)) to such trees |
| `src/direct-wasm.scm` | the printer for [direct functions](#direct-functions); what they are, `src/direct.scm` decides for all back ends |
| `src/wasm-runtime.scm` | the runtime, written as trees: start, memory, collector's frame, objects, symbols, continuations, threads, system calls, inspection |
| `src/wasm-module.scm`, `src/wasm-cold.scm` | side modules (`--with-modules`, `--base`) and the second file of a program (`--cold`): [SIDE-MODULES.md](SIDE-MODULES.md) |
| `lib/collector.scm` | the inner loop of the collector, in low-level Tower ([LOWLEVEL.md](LOWLEVEL.md)) |
| `lib/threads.scm`, `lib/low.scm`, `lib/digit-loops.scm` | shared with C: channels and mutexes; hashing and symbol lookup; loops over digits of large integers |
| `runtime/wasm/tower.js` | the loader: WASI, the bridge to JavaScript, a host for each engine, and what `prog.js` needs |
| `src/host-js.scm`, `lib/js.scm` | `js` bodies of `define-host` (section 17) |
| `tests/wasm/` | programs, `run.sh`, `page.js`, which runs a program in node as a page would, and `browser.py`, which makes a browser look like any other engine |
| `lib/gambit/gambit-js.scm` | what a real user of `%javascript` looks like |

Shared with the C target, and worth reading before you change anything: `src/live.scm` (what a call must save), `src/lower.scm`, `src/image.scm` (static data as an array of
words), `src/blocks.scm` (the frames), `src/checks.scm` (what operations test), and `src/segments.scm`: `place-tests`, `segment-cost`, what closures say about their arguments.

`runtime-procedures` in `src/prims.scm` lists what a runtime must provide. `docs/BACKENDS.md` says what any target needs.

The way through the compiler for `--wasm`: `src/driver.scm` sets `wasm?` and `host-target`; `src/compile.scm` adds `lib/collector.scm` and keeps four low-level procedures that
the runtime calls by name (`%hash-bytes %find-symbol %copy-reachable! %copy-symbol-values!`); `wasm-generate` does the rest.

    build/tower-compiler prog.scm --library lib/ --wasm -o prog.wasm        # the core language
    build/tower-r7rs     prog.scm --library lib/ --wasm -o prog.wasm        # R7RS
    bin/tower --wasm prog.scm                                               # which of the two, it finds out itself
    node runtime/wasm/tower.js prog.wasm argument ...

## 3. Decisions, and what we did not do

**Linear memory with our own collector, not WasmGC.** The engine's collector would save us the collector, and cost us: values that are one 64-bit word (WasmGC has 31-bit
integers without a box; our fixnums have 61 bits, and most doubles need no box); continuations that are a copy of a piece of stack; one layout for both targets, so that
static data, `lib/low.scm`, descriptions for debuggers and the tests are shared. This is reasoning, not a measurement: nobody here has built the other one.

**Our own stack in linear memory, not the engine's.** The engine's stack cannot be read, copied, or searched for roots. With our own, `call/cc`, threads, deep recursion, exact
roots and backtraces are all easy, and each for the same reason: the stack is data. The price is loads and stores around calls that are not tail calls,
where no [direct function](#direct-functions) avoids them.

**`return_call` between segments.** This is what makes the last point possible. The proposal is in V8 (node, deno, Chromium), SpiderMonkey (Firefox, gjs) and JavaScriptCore. Before it
existed one needed a trampoline: return to a loop, which calls the next function through a table. We never had one. If you must support an engine without tail calls, that is the way, and
it will be slow.

**No exception handling, no stack switching, no threads of WebAssembly.** Exits, continuations and green threads are all made of our own stack. The fewer proposals one
needs, the more engines work. We need: tail calls, bulk memory (`memory.copy`, `memory.fill`), functions with two results (for direct functions), and nothing else beyond the first version.

**WASI preview 1 for the system, but the loader is ours.** WASI is a small and frozen interface, and other systems know it. We do not rely on an engine's own
implementation of it, as they differ, some engines have none, and we want more: `/proc/self/environ`, the real path of a file, promises.

**`i32` addresses, `i64` values.** 4 GB at most. A pointer is an address with a tag in the low bits and zeros above, so `i32.wrap_i64` gives an address without any masking, and
the tag is corrected by the constant offset of the load (see below). memory64 would remove the limit, and make every access slower in engines that use guard pages for 32 bits.

**The runtime is written in S-expressions, inside of the compiler.** Not in the text format, not in C, not in JavaScript. So only the functions that a program needs are written into it, and
macros of the host language (quasiquote) serve as macros of the assembler: `(space-for bytes)`, `(return-word x)`, `(trap 'car x y)`. And no other parser is needed.

**What can be written in low-level Tower, is**: the collector's loop, hashing, digits. This code is typed words with loads and stores; the C target uses the same, and it can be tested there.

## 4. Values

One 64-bit word each, as in [VALUES.md](VALUES.md):

| low 3 bits | |
|:--|:--|
| `000` | fixnum, 61 bits, shifted left by 3 |
| `001` | pair: address + 1, `[car][cdr]`, no header |
| `010` | object: address + 2, `[header][field]...` |
| `011` `110` `111` | a double in the word |
| `100` | a return address, only in frames |
| `101` | constants: `#f` is `0x05`, `#t` `0x15`, `()` `0x25`, void `0x35`, eof `0x45`, unbound `0x55`; moved `0x65` (collector only); characters `code << 8 | 0x85`; headers `0x0D` |

A header is `count << 16 | kind << 8 | 0x0D`. So:

- **The kind byte is at address + 1, that is word - 1.** One `i32.load8_u` tests a type.
- **`header >> 13` is the length as a fixnum.** Bounds checks need no untagging: `(i64.lt_u index length)` on two fixnums, once it is known that the index is one.
- **An index as a fixnum is 8 times itself: the offset in bytes of a word.** `(vector-ref v i)` is `(i64.load 6 (i32.wrap_i64 (i64.add v i)))`: 6 is 8 for the header less 2 for the tag. No shift.
- **Offsets eat the tag.** `cdr` is `(i64.load 7 (i32.wrap_i64 x))`. For `car` the offset would be -1, and offsets have no sign: so there it is `(i32.sub (i32.wrap_i64 x) (i 1))` with offset 0. The same for headers. That is a
  real instruction; if you design a layout for WebAssembly alone, choose tags so that the most frequent field has an offset of 0 or more.

**Doubles in the word** ("float self-tagging"): `w = rotl(bits, 4) + 3`. In 2^-255 .. 2^257, and for zero, the three low bits are then 3, 6 or 7. The test in one operation: bit `w & 31` of
`0xC8C8C8C8`; as `i32.shr_u` takes its amount modulo 32, it is `(i32.and (i32.shr_u (i -926365496) (i32.wrap_i64 w)) (i 1))`. Others, infinities and NaN too, get a box (kind 17).
WebAssembly has `i64.rotl` and `i64.reinterpret_f64`, so encoding is three instructions.

**Code addresses do not exist in WebAssembly.** A function that is to be called indirectly gets a *slot* in a table (`wasm-slot-of`). In a closure stands `8 * slot`, which looks like a fixnum to the
collector. In a frame stands `8 * slot + 4`, with tag `100`. `(slot-in w)` = `w >> 3` serves both. Slot 0 is none, so that a mistake traps.

Only functions whose address is taken get a slot; direct calls name the function. This keeps the table small and lets the engine inline.

## 5. Memory

         0   scratch space for system calls (16 iovec, 24 results, 32, 40 paths, 48 ...)
      1024   `roots': where $collect puts the values of globals
      2048   tables of the scheduler: woken, others, sleepers, waiters, subscriptions, each [address][bytes][first][count]
      2128   `left': 1 if the program has only returned to let JavaScript go on, 2 if only for a breath (section 18)
      2132   to 2175: the JavaScript bridge's
      2176   table of side modules (docs/SIDE-MODULES.md), [address][bytes][first][count]; only with --with-modules
      4096   `more': arguments of calls that do not pass them as parameters; 8 MB of addresses, touched only as far as used
    wasm-base static data: words of the image, then all symbols, then descriptions for debuggers, then the code table
    data-end  the symbol table, spaces, and between them what never moves

**A space** holds heap and stack: the heap grows up from the bottom (`hp`), the stack grows down from the top (`sp`), and memory is full when they meet:

    space | heap ->  hp      sp  <- stack | high ... held back | space + size

One test serves both. A program with much recursion and little data has as much stack as one likes, and the other way round. There are two spaces of the same size (semispaces).

- **Address space that nobody has touched costs nothing**: a new page of WebAssembly memory is zero and is only there once written. So we reserve 8 MB for `more` without a second thought.
- **Memory only grows.** `memory.grow` has no opposite. So what one has outgrown must be used again: see the collector.
- `memory.grow` returns -1 on failure, and it does fail: near 4 GB, or earlier if the host says so. It must lead to an error that the program can handle.
- **`hp` and `sp` are parameters** of every function, not globals. As parameters they live in registers of the engine; globals are memory. Every call passes them on. Only the runtime's
  slow paths look at globals (`limit`, `high`, `space`...).
- `held back`, a 32nd of the first space, is the room for the handler of the error that memory is full. A program that has caught this error must be able to do something.

## 6. Code: segments, frames and tail calls

A Scheme procedure becomes several functions, **segments**. `src/cut.scm` makes them, for all back ends: what each finds in its frame, where it tests, and who goes where. See them with `tower --to segments`; [LOWER-IR](LOWER-IR.md) describes them.
The back end writes each as a function (`wasm-write-segment!`):

- its **entry**, with signature `(sp hp self argument ...)`, that is `iiL` and one `L` (i64) for each argument;
- one for **each place that a call returns to**, `(sp hp value)`;
- one for each **loop or join point that is reached from another segment**, `(sp hp parameter ...)`, doubles as `f64`. The other variables that it needs are pushed before the jump, at the places where they are in the frames of calls: mostly they are there already.

A call that is not in tail position:

1. subtracts from `sp`, and stores a frame `[slot of the return function, tag 100][live variable]...`;
2. does `return_call` to the callee, with the new `sp`.

What the frame that was just popped had at the same place is not stored again (`in-place?`), and what a segment does not use is not loaded.

A return is `(return_call_indirect "iiL>" sp hp value slot)` where the slot is read from the top of the stack. The return function loads its variables from the frame, pops it and goes on. No segment ever returns while
the program runs; helpers and direct functions do. `_start` returns only when the program ends or leaves.

**What this costs and what it buys.** Each non-tail call is a store of a frame, an indirect call, and loads. Engines are good at direct calls on their own stack, and only [direct functions](#direct-functions) use that: without them `fib` was 8 times slower than
C (see [Speed](#21-speed-and-size)). In return, the program's stack is a plain array.

**Loops** within a segment are real `loop`s with locals, and as fast as WebAssembly is. A loop whose body makes a non-tail call that then jumps back must be a function of its own (`loops-after-call?`), since nobody can jump into
the middle of another function. In C the segment behind the call has a copy of the loop instead, which a `goto` reaches from everywhere; WebAssembly has no `goto`, so there are no copies here (`gotos?` in src/cut.scm). A copy that only goes back to itself would be possible.

**Joins.** `(join j (params) after body)` becomes `(block j body...) after...`: a jump is `br`, and falls out of the block into `after`. If what follows is in another segment, `after` is a jump there. If nothing in this segment gets to `after`, there is no block.

**Parameters in parallel.** A `goto` assigns all variables of a loop as if at once: `wasm-assign-all!` uses temporary locals only if a variable is read after it was written. The classical bug is `(loop b a)`.

**Doubles.** A variable that is always a double is an `f64` local, `flonum-var?`. In frames it is a word, so it may need a box: this allocation must be in the cost for the space test.

**After the last instruction there is an `unreachable`** (`wasm-define-function!` puts it there). All our code ends by a jump, but the validator wants a function's end to have the right stack: an unreachable end fits any type.

### Direct functions

A recursive procedure that calls only known ones is written a second time, as an ordinary function with ordinary calls that can stop at any time and leave its frames on our stack: the idea, and what it keeps, is in [DIRECT.md](DIRECT.md).
What is decided there is the same for C; `src/direct-wasm.scm` only prints it. The first segment of the procedure is then a function that tries the direct one (`wasm-write-direct-entry!`), and the segment itself is called `fib slow`.

    room [end of the heap] [closure] argument ... -> [end of the heap] value

- **`room`**, an `i32`, says how many bytes for frames are left. Each call passes on what its frame would have taken, and below 0 the function stops. A frame that must be written after all has its place at `floor + room`, so each function knows it without asking anybody.
- **The end of the heap** goes in and comes back only where something allocates (`allocating?`). This is the only use that we make of functions with two results.
- **To stop** is to return the word 4, a return address without a function, which is no value. Before that the function writes a frame that starts its segment again (one function for each signature, `stop iiLL>`), or that returns the value of the last call to the segment
  behind it (`$stop-returning`). Each caller sees the 4, writes its frame, and returns 4, too. The entry goes on at the top of our stack, `stopped-sp`.
- **What stops**: no room, no heap, an alarm for threads (then `lacks` is 1), and any operand that needs more than the short way. In the second case the entry does not try again for 1000 calls (a global `pause fib` for each procedure).
- **The clock.** In a program with threads, the test for room also moves `limit` by 16 bytes, as segments do, and stops when it has passed what was free at the entry (`ceiling`).
- **Heads.** V8 13.6 does not inline functions of a module without WasmGC, so the printer does it: the short way out of a callee is written in the place of the call, with variables of the caller, and only the rest is a function.

**How deep?** Who overflows the engine's stack is dead: there is no handler. And nobody tells us how much there is: 984 KB in node, less elsewhere. So a target says how much direct functions may use at most (`host-stack` in `src/target.scm`): 262144 bytes.
A frame of the engine has at most 192 bytes and 8 for each local, we assume; the compiler takes the worst relation between that and our frame, over all functions that can be reached from an entry, and gives the entry so much less room (`wasm-direct-bytes`).
Deeper recursion stops, and its next call starts again with an engine's stack that is empty. Measured with `--stack-size`: `tests/wasm/deep.scm`, eight shapes of recursion, needs less than 160 KB with V8's compiler that does not optimize, and less than 60 KB
with the other; these numbers include what node itself takes, which does not start with 40. With an allowance of 1 MB it still passes in node and gjs, with 2 MB both overflow. In Firefox, in a page and in a worker, it passes, too.

**What pays.** In C only recursion that branches is worth it. Here a segment costs more, so any recursion gets a direct function (`direct-recursion`): to add up a list takes half the time if it has 10 to 300 elements. With 1000 it takes a third *more*, as each time the
recursion comes to the end of its room, and all frames are written after all; with a million it is 7% more. Of the twelve programs of `bench/real` none changes by more than the noise of 3%, whichever way it is.

## 7. The test for space

The one idea that makes everything else simple, taken over from the C target.

At its start a function knows how many words its straight code may allocate (`segment-cost`: heap and stack together). It compares `sp - hp` with a limit. If there is enough, it runs and allocates by just moving `hp`, without any further
test. If not:

- **nothing has happened yet**, all it has are its parameters;
- they are pushed as a frame that *calls this same function again with them* (`wasm-retry-function`, one pair of functions for each signature: one saves, `restart` calls again);
- `$pause` collects, or switches threads, and then returns into the top frame like to any other.

So there is one place where a collection can happen, all live values are in memory, no stack maps are needed, no safepoints, no shadow stack, no registration of roots.

Details that matter:

- **A reserve.** `limit` is above zero by 8448 bytes (`wasm-reserve`). Functions that need no more than 240 words (`free-space`) compare with `limit` alone; those that need nothing do not test at all. The reserve also has room for a list of the rest arguments
  of any call that a program can contain (255).
- **Compare signed** (`i32.lt_s`). `sp - hp - bytes` can be negative, and then unsigned it is huge: "plenty of room".
- **Loops that allocate test in each turn**. If there is not enough, they jump to the function for this loop, which makes the same test and collects.
- **A function that is returned to often needs no test**, as the frame that it pops gives back what it takes: `credit` in [LOWER-IR](LOWER-IR.md).
- **The test is also the clock.** With threads, `limit` is set higher than needed, as an alarm: after each quarter of a megabyte a test fails "in vain", and `$pause` looks at the time. In a program that can start threads, each test also moves the limit by 16 bytes (`wasm-emit-tick!`), so
  that a loop that allocates nothing gives way after 16384 turns. Programs without threads (`threaded?` is false) do not pay.
- **A runtime function that allocates has the same duty**: `(space-for bytes)` first, before any effect, with its parameters as they were. `wasm-allocate-object` begins with it. If you need two allocations, ask for the sum.
- **Something that has an effect and must wait** (a `%read` whose file is not ready) uses `start-over`: it goes the same way as a failed test, but `$pause` gets a negative number, which means "wait for this file".

Errors here do not show at once. They need a collection at the wrong moment. The tests with a tiny first space or many allocations are there for that.

## 8. Procedure calls

Three ways, the first that fits:

1. **Known procedure**: `(return_call f sp hp self args...)`. No test at all; `self` is `#f` if it needs no closure.
2. **Unknown, up to 6 arguments** (`max-taken`): the kind byte of a closure says how many arguments its code takes exactly: `(n + 1) << 5 | 1`. *One comparison of one byte* tests "is a procedure" and "takes n". Then `return_call_indirect` with the typed signature.
3. **All else**: arguments go to memory at `more`, their number to the global `argc`, and `$call-other` sorts it out: a rest parameter, a `case-lambda`, a wrong number, no procedure at all.

`return_call_indirect` checks the signature when it runs. A mismatch is a trap of the engine, `indirect call signature mismatch` or `null function or function signature mismatch`: this always is a bug of the compiler, never of the program. The kind byte and the signature of the
function in the slot must say the same: `wasm-closure-code-slot` chooses the typed entry if the kind says how many arguments, and the *general function*, which reads `more`, if not.

The *general function* of a procedure (`wasm-general-function`) is made only if somebody needs its address. It compares `argc` for each clause and jumps to the entry. So a procedure with a typed entry never looks at `argc`.

**`case-lambda`** has an entry for each clause, and shares one closure: `[code for the usual number][clauses][code for any other]`. See `src/clauses.scm`.

**`apply`** spreads its list into `more`. The limit is a million arguments, since `more` has this many places; more is an error, not a crash. The list may be circular: count with an end.

`argc` and `more` are global state. Nothing may run between storing them and the callee's reading them that uses them as well. `$retry-general` saves them in the frame if the test for space fails just then.

## 9. The garbage collector

Copying, after Cheney (1970). `$collect` in `wasm-runtime.scm` moves the stack and decides about sizes; `%copy-reachable!` in `lib/collector.scm` is the loop, some 30 lines.

1. Copy the stack, `memory.copy`, to the top of the other space. Words in it are found by their tag; no map of the frame is needed, as each word says what it is.
2. Look at the roots: globals (`dynamic`, `thread`), which are stored to `roots` first, as the collector can only read memory; the stack; the static data; the scheduler's tables; the value of each symbol.
3. Go through what has been copied until the end is reached. The copied objects are the queue.

An object that has moved leaves its new address in its first word, `address << 8 | 0x65`: no header and no value looks like that. For a pair that is the car.

- **A walk through memory needs to know where raw data are.** Objects of kind 16 and above (strings, digits, doubles) have a header with bit 12 set; the loop sees such a header and jumps over the object. Everything else is words, one by one. So a string's bytes are never taken for pointers.
- **A header is never a first-class value**, so while scanning, meeting one means that an object begins.
- **Symbols never move.** They are in a place of their own (`$place`), so hash tables and code can keep their addresses; the collector looks only at their values. They are never freed.
- **Static data are roots as a whole.** Some 90 KB for the smallest program less its descriptions, 3 MB for the compiler less its own, in each collection. That could be better: a write barrier or a list of what can change.
- **Descriptions for debuggers stand behind the other data**, where the collector does not look.

**How large.** If more than 3/8 of a space is alive after a collection, the next one shall be three times as large as what is alive, at least twice as large as this one. Then a collection costs about as much as filling the rest. The largest space is `0x7FE00000`.

**Growing in place.** The new spaces should not leave the old ones behind as a hole: if nothing is behind them, memory is extended, and the *lower* space's address is kept, with the new upper space beyond. If it cannot be extended, two new ones are made and the old place serves `$place`. Before this, a program that grew
step by step had wasted as much as it used, and came above 2 GB long before it needed to.

**If there is no memory**: collect; ask for more; ask for all that is left, if that is an eighth more than before; and then raise an error that the program can catch, with the stack moved down by `held back` so that the handler has room. Only if there is no room even for that, the program ends with `fatal: out of memory`.

**The order in `$collect`** is delicate: `high`, `spare`, `space` and `size` change while old addresses are still in use. Read it with a sheet of paper.

What we do not have: generations. For the C target there is one ([GENERATIONS.md](GENERATIONS.md)); it needs a write barrier. Large objects are copied like small ones.

## 10. Continuations and exits

`call/cc` costs the same however deep the stack is, and returning costs what is returned into.

- **Capture** (`$capture`): the stack is turned into an object *where it is*. A header (kind 5) goes on top, `high` moves down to it, and the stack goes on below, with one frame `$underflow` that says where to continue. Nothing is copied. The next collection moves this object into the heap like any other: `high` separates what is still stack.
- **Underflow**: a return into this frame copies some whole frames, some 256 bytes of them, back onto the stack and goes on. A deep recursion with a captured continuation is not copied twice.
- **Resume** (`continue`): forget the stack, push `$underflow` for the continuation, return.
- `dynamic-wind`: a global `dynamic` is a list with the dynamic state; a continuation remembers its own. The fast path only looks whether there is no `wind` in between (`$only-bindings`); all else is the library's business.

**Exits** (`guard`, `call/ec` and the like) need no capture: a *mark* is pushed as a frame, and leaving cuts the stack above this mark. `$cut` finds the mark in the usual case at a known distance from `high`, else by searching, also in captured pieces. If the mark is gone, that is an error: "the call that this continuation leaves has ended".

**Thread stacks are continuations**: a thread that waits is a captured continuation in a field of its object. That is all there is to a thread.

`open-end`: a list that is built from the front has an unfinished last pair, whose cdr is a constant with a number. The number changes with each capture, so that code which returns twice into such a construction finds out that it must copy (`src/forwards.scm`). Each new way to capture has to change it.

## 11. Threads

Green threads on one processor; [lib/threads.scm](../lib/threads.scm) is the same as in C. The scheduler is in `wasm-runtime.scm`.

- Threads are switched **only in `$pause`** (a failed test) and where a thread waits. Between two tests a thread is alone, so the runtime needs no locks, and compare-and-swap is a compare and a store.
- Two rings of ready threads: `woken` (what they waited for has happened) and `others`. The first go first, but each 64th turn it is the others' turn, so that nobody starves.
- `sleepers` is sorted by time, the first to wake is the last entry, so taking it is cheap. `waiters` are pairs of file and thread.
- A turn is 10 ms if others are ready, 1 ms if somebody was woken. Time is only looked at when the alarm goes off: `clock_time_get` is a call out of WebAssembly, and slow.
- **All tables grow through `$enlarge`, are in memory that never moves, and are roots.** An entry that is taken out is set to 0, or the garbage stays alive.
- `leaving` counts reasons why this thread must not be switched away from right now: `%hold!` and `%let-go!`. A test that failed meanwhile is noted in bit 0 and made up for afterwards.
- **Deadlock**: nobody is ready, nobody sleeps, nobody waits for a file: an error that says so, not a program that hangs.

**Waiting for the world.** `poll_oneoff` with all files and the next time. In a JavaScript engine that is a problem: nothing else happens while WebAssembly runs. See [promises](#18-calling-javascript-and-promises).

Real parallelism would need shared memory, atomics, workers, a collector that stops all of them, and pages with the right headers in browsers. We do not have it, and Gerbil's library turned out to assume one processor anyway.

## 12. Numbers

**Fixnums, 61 bits, with a check for overflow:**

- `+`: `r = a + b`, overflow if `((a ^ r) & (b ^ r)) < 0`. `-`: `((a ^ b) & (a ^ r)) < 0`. WebAssembly has no flags; this is the best there is.
- `*`: with one factor untagged. There is no high half of a product, so: if both factors fit in 32 bits, it cannot overflow (one test on both, by adding `2^31` and looking at the upper bits). Else `$product-overflows` divides back. Mind `-1 * most-negative`: `i64.div_s` traps on it.
- **`i64.div_s` and `i64.rem_s` trap on zero, and `div_s` on the most negative number by -1.** A trap of WebAssembly ends the program, no handler sees it. Test before.
- **`i64.trunc_f64_s` traps** for NaN and what does not fit. Compare the double first; a comparison with NaN is false, so write the test such that "false" means "not possible".
- Shifts are modulo 64 (or 32), without a trap: a shift by 64 is a shift by 0. For 128-bit shifts test bit 6 of the amount.

**Doubles**: `f64.add` etc. are what one wants. There is no `sin`, `exp` or `log`: those are in the library, in Tower. `f64.min` and `f64.max` differ from C for NaN and -0.

**Large integers**: digits of 60 bits, one per word, as fixnums. The loops are in `lib/digit-loops.scm` with a type `wide` of 128 bits, which here is two locals. `wide*` is four multiplications of halves; adding has the carry as `(i64.lt_u sum operand)`. Quotient of a wide by a word is a function that does it the long way. In C this is
`unsigned __int128`.

**Ratios and complex numbers** are the library's.

Numbers as text, reading and printing of doubles too, are all in Tower (`lib/digits.scm`): no `printf`, no `Number.toString`. So output is the same with all engines.

## 13. Strings and symbols

- A string is bytes, UTF-8 for whoever wants characters; its header counts bytes, and it is padded with zeros to 8. `memory.copy` and `memory.fill` for all bulk work.
- **In the core language a character above 127 in a string literal or `integer->char` makes two bytes.** For raw bytes use `(make-string 1 k)` and `byte-ref`.
- Symbols are in a table with open addressing, at most half full, `%find-symbol` in `lib/low.scm`. At the start the static ones are put in: the table is made when the program starts, not when it is compiled.
- A symbol's value is in the symbol. Global variables of compiled code are such values, at addresses that are known when compiling: `(i64.load 0 (i address))`. A constant address is the cheapest load there is.

## 14. Errors, backtraces, debuggers

A failed check jumps to `$trap` with *who, operation, a, b*: `who` is a constant that names a place in the source. It is not a string but the index of a description with the byte `0xB5`, as the address of the descriptions is known only at the end of the compilation. `%trap`, in the library, makes a condition of it and calls the handler.

**Backtraces** are made from our stack: the code table has two numbers for each slot, the address of a description (procedure, file, line) and that of the names of the variables in the frame. So a backtrace is `lib/debug.scm` walking the frames through `%stack-frame`, and the same text as with C. The frames of `restart` functions are not
places in the program, and are translated to the function that they restart.

Tail calls leave no trace. The evaluator leaves a note (`$note-caller`), one for any number of tail calls in a row.

**Never let a program end by a trap of WebAssembly** if the program can cause it: such a trap has no handler, runs no `dynamic-wind`, flushes no output. Whoever sees `RuntimeError: unreachable`, `integer divide by zero`, `memory access out of bounds` has found a bug in the compiler or the runtime.

Status 70 is ours for "ended by an error".

**The `name` section** (section 0, "name") costs 6 to 8 percent of size, and gives real names in the engine's profiler and in its stack traces. We write it, unless
`--no-function-names` asks for a module to be sent to people: 2 of 16 MB for a Gerbil application. Our own backtraces do not use it.

Programs are a quarter larger with descriptions, and not slower.

## 15. The assembler and the binary format

`src/wasm.scm` takes trees with operands inside: `(i64.add (local.get 3) (l 1))`. Writing them is a walk: operands first, then the operation. That is all an assembler for a stack machine has to do; a few hundred lines suffice. What to know:

- **Sections in order** 1 types, 2 imports, 3 functions, 4 table, 5 memory, 6 globals, 7 exports, 9 elements, 10 code, 11 data, and 0 for names at the end. A section is an id, its size, its content. So collect the content first.
- **LEB128, two kinds.** Unsigned for indices, sizes and offsets. *Signed* for `i32.const` and `i64.const`: 64 as unsigned is one byte, as signed that is -64. The most frequent mistake in such an assembler; the engine only says that the module is invalid, or worse, it is valid.
- **`i32.const` for addresses above 2 GB** must be written as the negative number.
- **Types are a list without duplicates**, by signature. A signature is a string here, `"iiL>L"`, and thus a key.
- **Blocks have the type "nothing"** (`0x40`) with us, and values go through locals. Only `choose` (an `if` with a value) has a type. This makes everything simpler, and engines turn locals into registers in any case.
- **`br` counts the enclosing blocks**, and each `if` is one, too. `wasm-label-depth` does it; labels are any objects, compared with `eq?`. An `if` pushes `#f`.
- **Locals** are declared in groups `(count type)`; we write each alone, one byte more. All start as zero.
- **`select` evaluates both operands**: only for trees without effects and without traps. `choose` evaluates one.
- **A tree may be written several times** if it has no effects: `wasm-word-of` returns such trees, and `(kind? w k)` uses `w` twice. For anything that is not a local or a constant use `wasm-in-local`. Doing this wrong does not break the program, it makes it slow.
- `memory.copy` handles overlap. Its operands are target, source, number.
- `return_call` is `0x12`, `return_call_indirect` `0x13` (18 and 19 in the table). `memory.copy` is `0xFC 10 0 0`, `memory.fill` `0xFC 11 0`.
- Alignment in a load is a hint, as a power of two. It never traps. Say the truth.
- Loads at an offset are computed with 33 bits: base and offset do not wrap around. A "negative" base with an offset is out of bounds, not at the top. This is why `car` subtracts.

**Functions refer to each other**, so an index is given when a function is first mentioned (`wasm-new-function`), and its code is written later (`wasm-later!`). The list of what remains is worked off until it is empty. As closures in the static data can be the only ones that mention a function, data and code are repeated until there is nothing new.

**Write the module in the same order each time**: tables that are traversed in an order that depends on addresses give another module each time. The test that the compiler, compiled by itself, writes the *same bytes* finds this at once, and nearly everything else, too.

## 16. The system: WASI

We import 20 functions: `fd_write fd_read proc_exit args_sizes_get args_get clock_time_get poll_oneoff path_open fd_close fd_fdstat_get fd_prestat_get fd_prestat_dir_name path_unlink_file path_remove_directory path_create_directory
path_symlink path_rename path_filestat_get path_readlink fd_readdir`.

- **Errors have WASI's own numbers**, not those of Linux. Programs and messages know Linux. `wasm-linux-errors` is the table. The text of each message is in the runtime.
- **There is no current directory and no root.** Paths are relative to a directory that is already open (a *preopen*), and one finds these by asking `fd_prestat_get` for 3, 4, 5... until it fails. We look for "/" and ".". A path that begins with `/` goes to the first, without the slash; and "/" itself is ".".
- `path_open` wants rights, flags and look-up flags; most hosts ignore most of the rights. The loader uses one of them to tell reading from writing.
- `fd_read` and `fd_write` take a list of buffers; one is enough. **They may do less than one asked for.** `fd_write` too.
- `poll_oneoff` is the only way to sleep.
- There are no processes, no signals, no `mmap`, no sockets worth the name in preview 1. An operation that is missing returns -38, "Function not implemented", which the library knows.
- The environment is read from `/proc/self/environ`, as on Linux: the loader makes this file. So the library did not need to change.

## 17. The loader, `tower.js`

One file without dependencies that works everywhere. Each engine has a *host*: a few functions (`args`, `environment`, `read`, `write`, `exit`, `sleep`, files). The rest is shared.

| | |
|:--|:--|
| node, deno | `process.getBuiltinModule("node:fs")`: works in scripts and modules, and deno has it, too |
| gjs (SpiderMonkey) | GLib and Gio; prints only whole lines; needs its main loop for promises |
| jsc, the shell | whole files, no directories, no input, no environment, status always 3 for a failure |
| browsers | files in memory, output to a function, never sleeps |

What we learned here:

- **Numbers from WebAssembly are signed.** `p >>> 0` before any use as an address. With less than 2 GB everything works without it; that is why it was wrong for so long, and twice. There is a test for it now (`tests/wasm/javascript.scm`, at the end).
- **Make views anew each time**: `memory.buffer` is detached when memory grows. A `DataView` is cheap.
- **`i64` is `BigInt`** at the border. `setBigUint64` needs a `BigInt`, `Number(...)` to calculate.
- **`TextDecoder` is not everywhere** (shells). `decodeURIComponent(escape(...))` is, and throws for bytes that are not UTF-8: fall back to the bytes.
- **There is no `poll` in JavaScript.** We cannot ask whether a file has input. A file on the disk is always ready. For all others we wait 2 ms, claim it is ready, and the program tries: `EAGAIN` makes it wait again. Applying the 2 ms to files on the disk as well cost a third to two thirds of all time while
  loading modules: measure waiting, not only computing.
- **Standard input in node**: if it is a pipe or a terminal, open `/dev/stdin` again with `O_NONBLOCK`. Changing the original would change it for the shell that has started us. A file must not be opened again: it would start at the beginning.
- **To sleep without a turn of the event loop**: `Atomics.wait` on a private `SharedArrayBuffer`. Allowed in node and in workers, not on a page.
- `process.exit` ends node at once, also in the middle of a pipe's output, unless output is written with `writeSync`. We do that.
- After `exit` the code of the program must not go on: the host throws. So nothing in the loader may catch everything.
- Of the engine's stack at most a quarter of a megabyte is used, by [direct functions](#direct-functions): a recursion a million deep and a loop of 100 million tail calls need no `--stack-size`. (The tests of Gerbil's library are run with this option of node; Scheme does not need it.)

### `js` bodies

`src/host-js.scm` turns `define-host` with a `js` body into checks and conversions in Scheme around a primitive `%js:N`, whose template is one `call` of an import. The imports come after those of WASI, from the module `js:HASH`, and the compiler
writes `prog.js`, which exports `module` (that name) and as default a function: given `rt` (from the loader: read a string, check a result, keep an answer), it returns the imports, one wrapper per body. What we learned:

- **What goes across**: numbers as f64, the 64-bit ones as i64 (BigInt), `bool` and characters as i32, a string or bytes as address and length. A string or bytes comes back in three steps: the call returns a number, then `length`, then
  `take` into a string of that size. Making the string may switch threads; the number keeps answers apart.
- **An exception must not pass through WebAssembly.** The wrapper catches it, keeps it and sets the word at 2132 (`raised`). The program looks there right after the call, and takes the message **in the same segment** (`%js-error` as an argument of
  `%js-failure`, whose result is raised). It first did so later, after a test for space: another thread then found the flag set, and raised the wrong error.
- **A result nobody uses** would leave the call out: templates of imports are dropped, not skipped.
- **Objects** are records whose address is a slot in the loader's table. Our table from slot to record, at `handles`, is one the collector does not look at; `$js-sweep` follows the forwarding words after copying, and tells the loader
  what has died. The record for a result is allocated *before* the call, and `$js-adopt` stores it in the same segment: so no thread and no collection can come between, and no count of hand-outs is needed.
- **A collection can be asked for** by failing the next test for space (`alarm`), with the global `crowded`. Setting `limit` to the largest number does not work: threaded code adds to it.
- **A promise** is waited for as a file is: `wait-for-input` of `0x1000000 + number`, and `poll_oneoff` of the loader knows those. While one is pending the program must *leave* also in node, not sleep: nothing is settled while WebAssembly
  runs. A settled promise cancels the timer of a program that has left for a sleeper. gjs needs a main loop for that (`host.loop`). The answer is fetched by a second import, `Nw`, which converts it as for any call.
- None of this is in a program without `js` bodies: `$pause`, `$collect` and the globals are as before.

## 18. Calling JavaScript, and promises

`(%javascript request buffers)` for libraries ([BACKENDS.md](BACKENDS.md#webassembly)). A request is a string: code to compile, a function to call, arguments. The encoding has one letter for each kind of value; the loader decodes, calls, encodes the answer.

**Copy, do not share.** Values are written as bytes and read again. An object of JavaScript stays there, in a `Map`, and Scheme has its number. This is slow for many small calls and simple, and the collector may move things as it likes. `buffers` is the exception: bytes in our memory, changed in place, valid only during the call. A short one, up to 1024 bytes, is a copy, written back after the call: programs keep addresses (std/os/socket.js does), and a view of our memory is soon something else.

In node, a name with both kinds of address has the IPv4 one first, as with Gambit. Child processes (`lib/gambit/gambit-js.scm`) are node's `child_process` behind promises; `node:child_process` is only asked for when the first is wanted.

**Two steps for an answer**: its size is not known before. The first call returns its number and size; then the program makes a string and fetches it. *Between the two another thread can run* and ask something itself. We had one place for "the last answer", and thread B got what was meant for A: about one run in four of one of Gerbil's network tests
failed. Now answers have numbers. General rule: **no state in the host between two calls of the program**.

**Promises.** While WebAssembly runs, JavaScript's event loop stands still: no promise is ever settled, no timer runs. The usual remedies are rewriting the program so that its stack can be unwound (Asyncify), or a new feature of engines (JSPI, stack switching). *We need neither, since our stack is in memory*:

1. A call that returns a promise answers with a number; a thread waits for it as for a file (descriptor `2^24 + n`).
2. If all threads wait, `$schedule` calls `poll_oneoff`. The loader answers 6 (`EAGAIN`), which means: *leave*.
3. The scheduler has no stack at this point, only `hp`, which it keeps in a global. It just `return`s: `_start` ends. In memory, `left` is 1, so the loader knows that this is not the end.
4. The event loop turns. When a promise is settled or a time is up, the loader calls `_resume`, which continues in `$schedule`.

Ten lines in the runtime, because of rules 2 and 4. If the program is busy, it leaves now and then as well (a *breath*, after 8 ms: `wasm-breath`), or promises would starve and a page would not be painted.

`turns.needed`: programs that never saw a promise sleep in place, which is faster. In browsers it is always set.

- If nothing is left that could ever happen, node ends silently, as if all were well. `beforeExit` catches that and says "the program waits for JavaScript, which has nothing left to do".
- `setTimeout(f, 0)` waits 1 to 4 ms. `setImmediate`, where there is one, does not.

## 19. Browsers

    const { status, files } = await tower("prog.wasm", { args, environment, files, input, write, directory });

- **A module must be compiled asynchronously**: `WebAssembly.compile`, `WebAssembly.instantiate`. On a page, Chromium refuses `new WebAssembly.Module` above some size, which has changed over the years; the compiler has 10.5 MB. (In a worker it is allowed.)
- **A page cannot sleep** (`Atomics.wait` throws). As the program leaves whenever all its threads wait, it does not have to.
- **It still blocks while it computes.** For more than a moment use a worker: `importScripts("tower.js")` defines the same function.
- Files are a `Map` in memory, with directories. `localStorage`, OPFS or a server can be put behind the same interface (`simpleFiles`: read, status, write, list, unlink, rmdir, mkdir, rename, real).
- Output is a function that gets bytes, and the end of a piece may be in the middle of a character: use one `TextDecoder` with `{ stream: true }` for each descriptor.
- No special headers of the server are needed, as we have no shared memory.

**Testing with a real browser needs no driver**: `tests/wasm/browser.py` is a small HTTP server that starts `chromium --headless=new` or `firefox --headless` with a page that runs the program and sends back output, files and status. Learned on the way: Chromium hangs before its first request if it waits for the desktop's keyring
(`--password-store=basic`); both want a profile directory of their own; end the whole process group, or children go on writing into the profile that you delete; Firefox hangs up connections when it ends, which must not count as output of the program.

## 20. `eval`, whole programs, and what gets lost

With C, a program is linked with the library and has all of it. Here there is no linker: a program is compiled as a whole with only what it uses. **Whatever is found by name at run time must be kept explicitly**, and what is forgotten shows only in WebAssembly:

- `eval` can ask for any global of the libraries that the program imports, also for names that these pass on from others (`standard-globals` in `src/r7rs-compile.scm`). `(srfi 151)` exports `exact:bit-count` as `bit-count`; its own definitions were kept, this one was not.
- Procedures for operations that are otherwise inlined: `car` as a value.
- `symbol-value` with a computed name: all symbols of the program go into the image.
- Procedures that the runtime calls by name: the list in `src/compile.scm`.

How to look for such things: take all names that should exist, ask each program for each of them, and compare the two lists. For Gerbil: 2047 names, one difference, and that was the bug.

`eval` itself is the evaluator of the library, not a compiler to WebAssembly. Compiling at run time would be possible: write a module, and instantiate it with the same memory and table. That needs an exported table that can grow, and JavaScript.

## 21. Speed and size

Seconds of processor time in node 24 (V8 13.6), without and with [direct functions](#direct-functions), run in turn, the least of 5 (`closures`: of 3); 2026-12-31, on a machine that did other things as well, so differences below 5% say nothing. C with `gcc -O2` is from 28 December,
one run each, good for the order of magnitude:

| | C | node, before | node | |
|:--|--:|--:|--:|:--|
| `mandelbrot 2000` | 0.99 | 1.48 | 1.48 | loops over doubles in locals |
| `sha256 200` | 0.14 | 0.32 | 0.31 | loops over fixnums and bytes; includes the start |
| `nqueens 12` | 0.23 | 0.65 | 0.51 | |
| the compiler compiles itself | 2.3 | 6.8 | 6.3 | includes compiling 11 MB of WebAssembly |
| `binary-trees 20` | 3.0 | 7.8 | 3.8 | allocation and collector |
| `closures 3000000` | 4.3 | 24.5 | 25.3 | unknown calls: `return_call_indirect` |
| `fib 40` | 0.33 | 3.2 | 0.82 | calls that are not tail calls. gcc also inlines the recursion |
| `ack 11` | | 1.05 | 1.15 | recursion so deep that direct functions stop again and again; 9 more runs: 5% slower |

`quicksort` takes 0.7 of the time, `word-count`, `list-ops` and `bytecode` are as they were. The twelve programs of `bench/real` are the same within the noise: 1.006 on average, from 0.97 to 1.06. Most of what they call are procedures that are not known, or not recursive. The modules are 1 to 2.5% larger, the compiler 0.7%.

- **Loops are good, calls are expensive.** What helps most is what the compiler does before the back end: inlining, known calls, loops in one segment, doubles without boxes.
- The smallest program has about 310 KB, the compiler 11 MB. (28 December: 330 KB, of which 210 were code, 96 data with descriptions, 22 names; with gzip 84 KB, and the compiler 2.1 MB.)
- Engines compile lazily or in two stages; a program that runs for less than a second is mostly running slow code. Measure long enough.
- An `i32.wrap_i64` costs nothing on x86-64. An indirect call costs a bounds check and a comparison of the signature.
- Look at a profile before you believe anything: `node --cpu-prof`. In one test of 89 seconds, 18 were sleep in our loader, and 24 were scrypt, which is JavaScript of Gerbil's library and not ours at all.

## 22. Mistakes we made

Most can be made again.

| What one sees | What it was |
|:--|:--|
| `RangeError: Offset is outside the bounds of the DataView`, only in large programs | a signed address: `>>> 0` was missing |
| a test fails one time in four, with impossible values | two threads, one place for answers in the loader |
| memory grows to several times what is alive | outgrown spaces were never used again |
| everything takes three times as long, processor idle | 2 ms of sleep before each read of a file on the disk |
| `Unbound variable: bit-count`, only in WebAssembly | not kept for `eval` |
| strings with bytes above 127 are too long | `integer->char` makes UTF-8 |
| output is cut off in gjs | without a main loop it ends while promises wait |
| `takes 2 arguments (a b), got 2` | not WebAssembly: a clause of a `case-lambda` that returned another one was lost (`src/clauses.scm`) |

What the design makes likely, so think of it first:

| What one would see | What it would be |
|:--|:--|
| works with 1000 elements, fails with 100000 | an allocation without `wasm-space-for`, which the reserve hides as long as it is small |
| `indirect call signature mismatch` | the closure's kind byte and the function in its slot do not agree |
| a value is replaced by another after some time | a root that is missing in `wasm-root-globals`, or an effect before the test for space |

And in the way of working:

- **We believed a comparison that compared different things.** Gambit's build of Gerbil was older than the sources. Check what a reference was made from, and make the script check it.
- **A script of our own had hidden an error** by trying again what had failed. The real script then failed. Run what others will run.
- **"It passes now"** after a change of timing says nothing. Say what the cause was, and show that the old code fails the new test.
- **Tests at the limit of their time** look like races. Measure how long the case takes on its own; if it is 9.9 of 10 seconds, it is not a race.
- A test that leaves processes behind slows down all later ones: look for them when things become slow for no reason.

## 23. How to test

    make                                                    # first: build/tower-compiler, build/tower-r7rs
    tests/wasm/run.sh                                       # node; a minute. Compares output and status with the C target, then: does the compiler make itself?
    tests/wasm/run.sh "deno run -A" gjs                     # other engines
    tests/wasm/run.sh "tests/wasm/browser.py chromium" "tests/wasm/browser.py -w firefox"        # -w: in a worker
    make check-wasm                                         # the first of these, without what takes long; part of make check
    make check-wasm.all                                     # all of it; part of make check-long
    LOADER=mine.js tests/wasm/run.sh                        # with another loader
    ENGINE=node STD=1 GERBIL=../gerbil tests/gerbil/bootstrap.sh       # half an hour: Gerbil compiles itself and its library in WebAssembly

What each finds:

- **The compiler by itself, the same bytes.** Millions of objects, deep recursion, much `case-lambda`. If something is wrong with calls, closures or the collector, this fails. Do it first.
- **The same output as with C.** Not a file with expected output, which one would adapt.
- **Direct functions that stop everywhere.** With `TOWER_STOPS=n` in the environment of the compiler, each nth test fails that can stop one. `run.sh` does that with `tests/compiler/direct.scm`, with `deep.scm` (recursion of eight shapes, a million deep, and errors, exits and continuations down
  there), and with programs of the fuzzer, whose modes `wasm`, `wasm-stops-n` and `r7rs-wasm-stops` need no C compiler: `tests/compiler/fuzz/fuzz.py --direct --modes wasm-stops-3` runs 1000 programs in a minute.
- `collector.scm`, `threads.scm` (also as in a page), `memory.scm` (more memory than there is), `backtraces.scm`, `javascript.scm` (bridge, promises, answers of several threads, addresses above 2 GB), `eval.scm`, `numbers.scm`, `host.scm`, `files.scm`.
- **Gerbil**: 500 files of its compiler and 3853 of its library, byte for byte the same as natively; and the tests of its library, with sockets, TLS and SQLite of JavaScript ([GERBIL.md](GERBIL.md)). It found what no small test has found.

Test in more than one engine. V8 and SpiderMonkey agree about WebAssembly itself; they differ in all that is around it.

A new test must fail without the change. Try it: `git stash push FILE`, build, run, `git stash pop`.

## 24. How to debug

**The module is invalid.** The engine names the function and an offset: `Compiling function #1234:"loop 17" failed: ... @+0x3f21`. The name is ours (names section), so look at the procedure of that name with `--ir`. Usual causes: a value left on the stack (an operation with a result used as a statement: `drop`), `i32` where `i64` is wanted, a signature that does
not fit, a wrong count of arguments. `wasm-objdump -d` or `wasm2wat`, if you have them, show the rest; they are not needed for anything else.

**A trap.** The engine's stack trace shows only the current segment, `_start`, and between them direct functions if we are in one: all else is tail calls. Our own stack has the rest. From the loader: `sp` is not visible, but one can add a `call` to an imported function, or `(call $fatal-string (constant "here\n"))`, in the tree.

**Wrong results after a while.** Suspect the collector. Make the first space tiny (`wasm-first-space` in `wasm-runtime.scm`: `#x20000` works, 128 KB), so that it collects much more often. No build is needed for that: copy `src/` and `lib/`, change the copy, let `build/tower-compiler` compile its `src/main.scm` with `--wasm`, and run this compiler in node. If the failure comes earlier or moves, it is a value that was not in memory when a collection happened, or an effect before a test. Then halve the program.

**Different from C.** Compile with both and compare the output of `--ir`: it is the same but for the collector. So the difference is in the back end or the runtime. Try `tests/lib` first, they are small.

**It hangs.** Print in `poll_oneoff` what is asked for: number of files and clocks, and the time. Mostly it waits for a promise of which nobody has told it.

**It is slow.**

    node --cpu-prof --cpu-prof-dir=prof runtime/wasm/tower.js prog.wasm      # names are Scheme's, thanks to the names section

Sort by self time, and *count `sleep` and `(idle)`, too*. Divide the time into pieces of a few seconds: a phase that only sleeps is obvious then.

**It depends on the moment.** Run it eight times at once, and alone. Failing only at once: a time limit, or a race. Then write down the order of events in the loader, where all calls to the world go through.

## 25. Recipes

**A new operation** of the IR (a primitive that is inlined): a line in `wasm-define-templates!`: `(name result tree)`. `$1` is an operand as a word, `%1` as a double; result `w` word, `d` double, `t` test, `n` nothing. What it tests before is said once for all back ends, in [src/checks.scm](../src/checks.scm); a test that is new needs a line in `wasm-define-templates!`, too.
`tests/wasm/operations.scm` looks for operations that this back end does not know. No loop, no allocation: that is what the runtime is for.

**A new procedure of the runtime**: an entry in `wasm-make-runtime`,

    (procedure (name a b) ((x L) (k i))               ; parameters are words; variables with their types
      ,(unless-ok (kind? 'a 16) (trap 'name 'a 'b))    ; checks
      ,(space-for '(i 64))                             ; then the test, before any effect
      ... ,(return-word 'x))

and, if it is new for C too, a line in `runtime-procedures` (`src/prims.scm`). It ends with `wasm-return-word` or `return_call`, never with a plain `return`. `(segment $name ...)` is something that is returned to: push it with `wasm-push-frame`.

**A new helper** `($name ((p i)) "i" ((k i)) ...)`: called with `call`, ends with `(return ...)`. It must not collect or call Scheme.

**A new kind of object**: the next free number; 16 or more if the collector must not look inside. Then `%words-behind` if its count is not in words, `docs/VALUES.md`, `runtime/c/word.h`, and `write` in the library.

**A new import**: don't. If it must be: `wasm-system-calls`, `tower.js`, and the comment on top of it. Other systems will refuse the module.

**A new engine**: a function that returns a host in `tower.js`, a line where the host is chosen, and exceptions in `run.sh` with the reason. For all without node's `fs`, `simpleFiles` suffices.

**A new global of the runtime**: `wasm-runtime-globals`. If it holds a Scheme value that can point to the heap, also `wasm-root-globals`. If it is forgotten there, it works until the first collection.

## 26. What is missing, and ideas

Missing, and said so at run time: other programs, signals, sockets (but by way of JavaScript), C, processors. Modules can be loaded when a program runs, if it was built `--with-modules`: [SIDE-MODULES.md](SIDE-MODULES.md).

Ideas, roughly by what they would bring. None has been tried, but for a part of 4.

1. **Leaves**: known procedures that cannot collect, capture or switch, called with a plain call from a segment. For C this exists (`src/leaves.scm`, docs/DIRECT.md).
2. **Static data only as roots if they can change.** Each collection goes through all of them.
3. **Generations**, with the write barrier that the C target has.
4. **Smaller programs**: a finer choice of what the library brings along. Descriptions and names are options already: `--small`, `--no-eval`, `--no-function-names`, `--short-backtraces`, `--backtraces` ([BACKENDS.md](BACKENDS.md#webassembly)), `--cold` ([SIDE-MODULES.md](SIDE-MODULES.md)).
5. **Compile at run time**: `eval` to a new module on the same memory and table.
6. **Several workers** with shared memory: the scheduler of the C target knows several processors. The collector would have to stop them.
7. **SIMD** for copying and comparing strings: `memory.copy` does most of it already.

## 27. If you start from nothing

The order that worked, each step with a test that runs in an engine:

1. **The assembler**, with a module that adds two numbers. Then LEB128 with -1, 63, 64, 127, 128, 2^31, 2^63.
2. **Values**, and one procedure with a loop over fixnums. Decide the words now: they are in everything that follows.
3. **Static data**: the image as an array of words; constants, symbols, closures without variables.
4. **Segments and frames.** `fib`, then a recursion a million deep, then a loop of a hundred million tail calls. If that works, the design is right.
5. **The test for space**, at first ending the program. Then the two spaces and Cheney's loop. Then a tiny first space, and all tests again.
6. **Unknown calls**, `apply`, rest parameters, wrong numbers of arguments.
7. **Errors** that the program can handle, through the library. From here on, the library's own tests can run.
8. **`call/cc`**, exits, `dynamic-wind`.
9. **Files, arguments, clock.** Now the compiler can run in the engine: **compile it with itself and compare the bytes.** From then on every change has a test with a million cases.
10. **Threads**: capture is there already, so it is a queue and a clock.
11. **Large integers, doubles as text**: in your own language, if it has 128-bit words or halves of 32 bits.
12. **Backtraces.** Do this earlier than you think: each later step is easier with them.
13. **JavaScript and promises**, browsers.

And three pieces of advice, if there is room for only three:

- **Put the stack in memory.** Continuations, threads, exact roots, deep recursion, backtraces and promises are then a few lines each.
- **Test for space before anything happens, and start again.** Then the collector has no enemies.
- **Compare with something**: another target, another engine, yourself.

**Procedures that JavaScript holds.** The program keeps a table of them at `procedures`, which the collector moves like any root and then tells the loader (`moved`), since the loader knows a procedure by its address.

- *During a call*: a body with `calls-back` is started by a runtime procedure, not an import, as it must publish `sp` and `hp`; JavaScript then enters by the export `_back`, and `$back-end` returns. While `depth` is not 0 the runtime
  refuses what would lose the frames under us: a thread switch, a wait, a jump below `base`, calling a full continuation from outside this callback (each carries the number of its callback).
- *Later*: the loader queues the call and wakes the program, whose thread `%js-pump` waits for it as for a file.
- *The end*: `then-exit` calls `%js-linger` before `exit` in programs with such parameters. An earlier attempt let `main` return and the loader decide; the implicit `(exit 0)` ended the program first.
- A variable in `tower.js` must not be called `events`: `poll_oneoff` has a parameter of that name, and shadowed the queue of calls. It looked like a program that just ends.
- *What we got wrong*, found by review and by `tests/wasm/js-events.scm`: a queued call must hold the function, or it is collected while it waits. `set!` of a library procedure inside the library does not reach the program's calls, which
  are compiled to the procedure itself: the program assigns `host-release!`. A runtime operation that returns a word is dropped when nobody uses it: one with an effect must return nothing. And a thread that is alone in being ready must
  still go through `$schedule` when the loader asks for a turn, or nothing that waits for JavaScript ever happens.
