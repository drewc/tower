# One back end for all targets

**A design, of 31 December 2026. Steps 1 to 4 are built** (the same day; [at the end](#built)). The sections before describe what was found then. See also [BACKENDS.md](BACKENDS.md), [LOWER-IR.md](LOWER-IR.md).

The aim is Gambit's: one description of what a program does, and as little as possible written for each target. If two back ends decide
the same thing in two places, sooner or later they decide it differently.

## In short

1. The *segments* stay the common form. A target does not get another IR; it gets segments in which nothing is left to decide.
2. A target is described by data: ten properties. Shared passes ask for a property, never for the name of a target.
3. What a primitive tests, computes and blames is defined once. A target says how it does the simple steps.
4. JavaScript does not break this. It needs a trampoline only between segments, and our segments already know how to go back to the
   runtime and to be called again. But segments with a trampoline are slow for ordinary calls (4 times, below), so for JavaScript the
   *direct functions*, then an extra of the C back end, must become a common pass. (They are now, step 5.)

## What is shared today, and what is not

| | lines | |
|---|---|---|
| `live`, `blocks`, `cut`, `segments`, `segment-data`, `image`, `checks` | 1360 | shared by C and WebAssembly |
| `direct`, `leaves`, `counted` | 912 | only C; they decide and write C in the same procedures (since then `direct` is shared, step 5 below) |
| `backend-c` | 1534 | |
| `backend-wasm`, `wasm` | 1106 | |
| the runtime: `runtime/c`; `wasm-runtime` | about 9000; 1248 | the same protocols, written twice |

The large decisions are shared: where a procedure is cut, what a frame holds and where, where space is tested. These are not:

- **The walk.** Both back ends go through the same dozen forms and work out the same things: which slots of a frame hold their value already,
  which moves of a `goto` need a temporary, who is to blame for an error, which argument registers are used.
- **Primitives.** The C table has 188 operations but only 132 different lines, as `car` and `%car` differ only in a test that `checks.scm`
  describes. The WebAssembly table repeats all that, and so does the one for JavaScript in Drew Crampsie's pull request 7.
- **Errors.** That a failed `%vector-ref` is reported as `vector-ref`, and a division by zero not as an overflow, stands in `backend-c.scm` (`blame-c`) and again in `backend-wasm.scm` (`wasm-blamed-operation`).
- **Tests for a target by name**: `wasm?` in `host.scm`, `compile.scm`, `driver.scm`. Pull requests 5 and 7 add more. With N targets each of them becomes a `case`.
- **The protocol for space and interruptions.** It exists twice, and in December the second one had an error that the first did not:
  a program could wait forever (`wasm-ticks`, 30 December). This is the divergence that we want to exclude, and it has already happened.

## The layers

    source ... IR                        as today: knows no target
      |  direct, leaves, counted         which procedures get a second version?     asks the target
      |  cut                             segments                                   asks the target
      |  settle              (new)       segments with nothing left to decide       asks the target
      |  check-segments                  the checker, for all targets
      v
    a printer for each target            C | WebAssembly | JavaScript | ...
    a runtime for each target            its small part, and one that is common

`settle` is a pass from segments to segments, so there are still two IRs. Afterwards these are explicit, in the same notation:

| form | what it replaces |
|---|---|
| `(check test op a b)` | the back end's knowledge of tests, and of the name under which a failure is reported |
| `(push (slot . value) ...)`, `(pop n)` | working out what is in its place already (`values-for`, `wasm-values-for`) |
| `(goto label (p . value) ...)`, in an order that works, with temporaries | `assign-parallel`, `wasm-assign-all!` |
| `(poll n SEGMENT)` | `POLL_...`, `wasm-emit-space-test` and `wasm-emit-tick!` |
| only operations without tests | both halves of the tables |

For example, `(let x (vector-ref v i) T)`:

    before    (let x (vector-ref v i) T)
    after     (do (check (vector? v) vector-ref v i)
                (do (check (%index-of? i v) vector-ref v i)
                  (let x (%element v i) T)))

A printer then has about 15 forms, most of them one line. `tower --to segments` shows the result, the checker checks it, and programs can
change it, as every IR. **The rule for a printer: if it computes something about the program, that belongs in a pass.**

We could instead have one shared walk that calls 30 procedures of the target. That is less work now. But then the decisions are hidden in the order of calls;
nobody can print, check or test them.

## A target, as data

    (define-target js
      (values objects)            ; words | objects: have we memory, or things of the host?
      (fixnum-bits 54)            ; 61 with words
      (jump trampoline)           ; musttail | return-call | trampoline
      (labels structured)         ; anywhere | structured: today's `gotos?' in cut.scm
      (host-stack 1000)           ; calls that direct functions may nest; 0: no direct functions
      (registers 6)               ; arguments that a jump passes
      (interrupts counted)        ; signal | counted: does a flag tell us, or do we count?
      (processors one)            ; one | many
      (unboxed-frames yes)        ; may a frame hold a raw double? Yes if no collector of ours reads it
      (host-code javascript))     ; the tag of bodies in define-host

| | C | C without `musttail` | WebAssembly | JavaScript | x86-64, later |
|---|---|---|---|---|---|
| values | words | words | words | objects | words |
| fixnum-bits | 61 | 61 | 61 | 54 | 61 |
| jump | musttail | trampoline | return-call | trampoline | a jump |
| labels | anywhere | anywhere | structured | structured | anywhere |
| interrupts | signal | signal | counted | counted | signal |
| processors | many | many | one | one | many |

The second column is no exercise: it is what old compilers and some machines need, and it lets us test the trampoline with the C target, its
debugger and its whole test suite, before there is any JavaScript.

If a pass needs a question that is not here, a property is added and every target answers it. The name of the target is for the driver, which chooses printer and runtime.

## JavaScript: is this where segments end?

What JavaScript lacks is a jump from one function to another. Within a segment, joins and loops are labelled blocks and `continue`.

**The trampoline is a protocol that we have.** Any segment can refuse to run *before anything has happened*: it gives itself and its
arguments to the runtime, which collects, or lets another thread run, and then calls it again (`rt_retry`, `$pause`). "The stack of the host is
too deep" is a third reason to do so. In JavaScript a test then is `if (--fuel < 0) return stop(segment, ...)`, and the same counter is the clock for
threads. So `poll` needs no new form, only another meaning of its number: words where we have memory, jumps where we do not. `cut.scm` would
count these with the same credits. Whether this is precise enough at places it leaves untested is to be checked first.

**What it costs.** `bench/js/jumps.js` has the ways to write it, by hand; node 24, the best of five, on this machine:

| | fib(32) | 30 million jumps |
|---|---|---|
| plain JavaScript, with neither deep recursion nor `call/cc` | 19 ms | |
| segments, back to the trampoline for each jump | 82 ms | 125 ms |
| segments, back for one jump in 100 | 98 ms | 29 ms |
| the same, arguments passed as parameters, not in global variables | | 25 ms |
| **direct functions that can stop** | **22 ms** | |
| for comparison, our WebAssembly today | 27 ms | 6 ms |

- Tail calls are fine: with a counter they cost no more than both procedures in one function with a `switch` (27 ms).
- Calls that return are not: 4 times slower, whatever we do to the trampoline, because the engine cannot see that a call returns.
- Direct functions repair that. They are ordinary functions of the host, with ordinary calls; if one must stop, each function
  that waits leaves the frame that its segment would have pushed, and the segments go on ([DIRECT.md](DIRECT.md)).

These are two tiny programs in one engine, and nothing in them ever had to stop. In gjs (Firefox's engine) all was about 30 to 70 times slower, which I have not looked into; there
the direct function was near plain JavaScript, too (683 and 556 ms), and segments were 5 to 10 times slower than that.

So the answer to "do segments reach their limit in JavaScript?" is: not as a *meaning*, but as the *fast way*, yes. Segments say what is right,
always: deep recursion, `call/cc`, threads, proper tail calls. A second version of a procedure, in the host's own calls, makes it fast and may give up at any
time. On C this is an improvement for some procedures. On JavaScript it has to be the normal case, so more must be allowed in it than today:
loops with calls, calls of unknown procedures, effects before a stop. For the last, a stop must go to the segment *behind* the last call instead of starting
the current one again; that is the one hard part of this design.

**Other limits.** Numbers: a JavaScript number is exact to 2^53, so its fixnums end there and larger integers are bignums, which no correct R7RS program can
notice; only the core's `%fx+` traps earlier. Pull request 7 keeps 61 bits, partly in `BigInt`, and SHA-256 takes 25 s instead of 0.2; operations on 32 bits need a fast case in any design.
Doubles need a box where a value can be anything, as with C. The low-level language has no memory there: the 167 such procedures in `lib/` need another way. About half are the
digits of bignums (`digit-loops.scm`, `digit-transforms.scm`; `digits.scm` and `integers.scm` rely on digits of 60 bits, too): there the host's `BigInt` takes the place of our whole library. The others,
mostly strings, the buffers of ports and digits of flonums, need a version for objects, as the seed has for `lib/low.scm`.

## Primitives

Each has one entry, for all targets:

    (define-operation (%element v i) (types vector fix) -> value
      (load (+ v i 6)))                  ; 6: a header of 8 bytes, less the tag of v

The body is in the low-level language that we have ([LOWLEVEL.md](LOWLEVEL.md)), and it is the *definition*. The tests come from `checks.scm`, as now. A target with words needs
only the thirty operations of the low-level language to be complete. Beyond that:

- **A target may have a line of its own** for an operation: `ELEMENT_AT($1, $2)` for C, so that the C stays readable. It is a better way to say the same, not another meaning.
- **A target with objects** writes its own lines for what looks into objects (pairs, vectors, strings, records, symbols, cells, closures), and takes the rest.
- **One table of cases tests both**: each operation with the operands where it matters (0, -1, the largest fixnum, an index one too far), the same expected answers on every target. A new
  target has something to pass on its first day.

## The runtime

What must be written for each target: memory, or none; the entry and the trampoline; files and time; numbers in the format of the host. What need not be:

- capturing a continuation, returning into one, exits, dynamic bindings, `apply`, wrong numbers of arguments: segments that a program could have written. They can be in the core language with a few
  operations on the stack (`stack-top`, `frame-at`, `cut-stack`), as the collector for WebAssembly already is (`lib/collector.scm`);
- a scheduler for one processor, for WebAssembly and JavaScript.

The scheduler and the collector of the C target stay as they are: many processors are a different problem, and they are fast. I would move the rest only where it costs no time.

## Will programs get slower?

They must not, and most of it can be proved without a benchmark: a step that only moves a decision must give **the same C and the same WebAssembly, byte for byte**,
for the compiler, the library and all of `bench/`. If the output changes, the change is looked at and measured. Compilation gets one more pass over segments, and printers get shorter; that is to be measured, too.

## The order

Each step is useful by itself, and we can stop after any of them.

| | step | how we know that it is right |
|---|---|---|
| 1 | targets as data; `wasm?` and `gotos?` disappear | same bytes |
| 2 | `check` explicit, with the names for errors; one table for tested and untested operations | same bytes |
| 3 | `settle`: push, pop, moves, polls | same bytes, or each difference explained |
| 4 | the table of cases for primitives, on C and WebAssembly | it passes |
| 5 | direct functions and leaves: decide in a pass, print in the printer; WebAssembly gets them | C: same bytes. WebAssembly: `fib` and others faster |
| 6 | C with a trampoline | the whole suite, with this option |
| 7 | JavaScript: a printer, and the runtime of pull request 7 for values and numbers | the suite; against WebAssembly in time |
| 8 | the common part of the runtime | the suite; `call/cc` and threads not slower |

1 to 4 are the universal back end. They should come before any third target is merged, as each makes them more expensive. 5 is where existing programs gain.

## What it takes from Gambit, and what not

Gambit's universal back end (`gsc/_t-univ-*.scm`, Marc Feeley, Eric Thivierge and others) translates the instructions of one virtual machine, the GVM, to JavaScript, Python, Ruby, PHP, Java and Go. We take from
it the idea itself, that the representation of each type is a *choice of the target* that others can ask for, and the trampoline with a counter of polls.

Two things are different. Its instructions work on numbered registers and stack slots; our segments keep variables, with types, so a printer can use variables of the host and raw doubles. And in its
19,891 lines, the target is asked for by name in 287 places (`case (target-name`). That is an honest way to have six targets, but it is what the rule about properties is meant to avoid. We will not avoid it completely.

## Risks

- **Properties that are names in disguise**: if only JavaScript ever answers `objects`, then it is a test for JavaScript. A good check would be WebAssembly with the engine's own collector: objects, but with real tail calls.
- **C becomes less readable** if each test is a line of its own. The printer may join a `check` with the operation behind it, as now.
- **Two versions of every procedure** make JavaScript programs larger, where size matters most.
- **Step 5 for effects** may turn out to be hard. Without it JavaScript is correct, but slow for much ordinary code.

## Decided

By the owner, on 31 December: fixnums may be smaller on some targets; every target passes the tests of the core and of R7RS; JavaScript is an exploration, to show that it works. The questions were:

1. **May fixnums be smaller on some targets?** I suggest yes, 54 bits for JavaScript. The alternative is `BigInt` in ordinary arithmetic.
2. **Must every target pass all tests, or may one be partial?** I suggest: all of the core and R7RS; what the host cannot do (processes, signals) says so when it is used, as in WebAssembly.
3. **What is JavaScript for, if WebAssembly already runs in browsers and nearly as fast or faster?** Small programs, objects of the page without a table between, the host's collector. If these are not wanted, steps 1 to 6 are still right, and 7 can wait.

## Built

**1, targets as data**: `src/target.scm`. A target answers a few questions, those that a pass asks today, and the compiler refuses one that leaves one out or answers what nobody asks. `wasm?`, `gotos?` and `host-target` are gone.

**2, explicit tests**: `(%check (test ...) blame a b)`, made from `src/checks.scm`. One table there says under which name a failure is reported. An operation with a test and the same without one share their line in a back end's table: 23 lines less for C.

**3, `src/settle.scm`**, 100 lines: tests, stores, polls as jumps, who is to blame, copies of tiny loops, for both back ends. The forms are in [LOWER-IR.md](LOWER-IR.md#settled-nothing-left-to-decide). Differences from the design above: a `goto` keeps its
arguments, and the printer asks a shared procedure for the order of moves, as in low-level procedures these are expressions of C; and what a frame pushes stands in the `call`, not in a form of its own, so that the C has one macro for both.

**4, the table of cases**: [tests/targets](../tests/targets/README.md), 204,666 cases, with answers that Python computes from the documents. It found two errors in the WebAssembly back end and one that all targets had (the magnitude of 0+nan i), and it says which
properties an answer depends on. Open for a target with small fixnums: `wrap+` is defined modulo 2^61 only, and `symbol-hash` has 60 bits.

**5, direct functions**: `src/direct.scm` decides, `src/direct-c.scm` and `src/direct-wasm.scm` print, 190 and 330 lines. Two questions more for a target: `host-stack` (C: the runtime finds out; WebAssembly: 262144 bytes; `none`: no direct functions) and `direct-recursion` (must it branch to be worth it?). The first is in bytes and not a
number of calls, as the design above had it: a function with 40 variables takes many times the stack of a small one, and the compiler knows which is which. The C is byte for byte the same as before for 126 programs, among them the compiler and the R7RS one. `fib` in WebAssembly takes a third of the time ([WASM.md](WASM.md#21-speed-and-size)).
Leaves are still only for C. So are doubles as arguments and results of direct functions ([DIRECT.md](DIRECT.md#doubles-as-arguments-and-results)): the question is `doubles-in-calls`, and WebAssembly says no.

**How 1 to 3 were proved.** The old and the new compiler made C and WebAssembly from 53 programs, among them the compiler itself and both libraries. No output is byte for byte the same in C, for two reasons that were looked at: a segment made a description of itself for debuggers even if
nothing in it can fail, and now only if one is needed, so there are fewer of them, with other numbers; and 30 variables in the library were loaded from a frame and never used. Without the numbers, all else is identical. In WebAssembly only the second changes anything, and in two of the outputs.

## Sources

- Marc Feeley and others: Gambit, `gsc/_t-univ-1.scm` to `_t-univ-4.scm`, read and not copied.
- Eric Thivierge, Marc Feeley: [*Efficient compilation of tail calls and continuations to JavaScript*](https://www.schemeworkshop.org/2012/papers/thivierge-feeley-paper-sfp12.pdf), Scheme Workshop 2012, pages 47 to 57. Only its beginning read so far; to be read before step 7.
- Greg Pettyjohn, John Clements, Joe Marshall, Shriram Krishnamurthi, Matthias Felleisen: [*Continuations from Generalized Stack Inspection*](https://cs.brown.edu/people/sk/Publications/Papers/Published/pcmkf-cont-from-gen-stack-insp/), ICFP 2005, pages 216 to 227: functions that save their
  frames while they return, on a host whose stack one cannot see. Our direct functions do this.
- Drew Crampsie: pull request 7, a back end for JavaScript; its timings, and what it had to decide by itself, are where much of this comes from.
