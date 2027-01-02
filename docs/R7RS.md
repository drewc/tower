# R7RS-small on top of the core

**Language: R7RS**, and the extensions that make it Tower Scheme: the sections whose names begin with *(tower*. For an overview see [which language?](LANGUAGES.md)

The core language differs from Scheme on purpose: strings are bytes, overflow is an
error, macros are not hygienic, there are no libraries. R7RS is another language,
built on the core. The core knows nothing of it and pays nothing for it.

    bin/tower prog.scm -o prog          # without imports, all the standard libraries and most extensions are there
    bin/tower --r7rs prog.scm -o prog   # pure R7RS: no extensions, and without the one deviation that makes programs faster, see *Deviations*
    bin/tower --core prog.scm -o prog   # not R7RS: a program in the core language
    bin/tower run prog.scm arg ...      # compile and run at once (0.3 s)
    bin/tower                           # the REPL, with all the standard libraries
    bin/tower debug prog.scm arg ...    # an error starts the REPL, inside the failed computation
    tests/r7rs/run.sh [-v] [section...] # the tests, by section of the report; also `make check-r7rs`
    tests/r7rs/run.sh --whole           # each compiled with its library, as by `tower --whole`; also `make check-r7rs-whole`, part of `make check-long`

## What is written in what

| | written in | compiled by |
|---|---|---|
| the compiler for the core, `build/tower-compiler` | the core | **itself**; the first time, it is run by `seed/seed.c` |
| the library, `lib/` | the core | the same |
| the front end for R7RS, some 2600 lines; with the passes of the compiler above, `build/tower-r7rs` | the core | the same |
| your programs | R7RS, or the core with `--core` | the one or the other |

So **the core is self-hosting, and R7RS is not**: the compiler for R7RS cannot compile itself, as its source is not R7RS. In Gambit or Chez, who
extends the compiler writes the language that it compiles (with extensions of its own). Here one has to learn the core first
([LANGUAGE](LANGUAGE.md)): strings are bytes, macros are not hygienic, integers that get too large are an error. That is the price. What it
buys: the bootstrap needs only a small interpreter, without libraries, hygiene or bignums, and nothing of the front end can break it. Programs do not
notice, and extensions of *Scheme* need none of this: libraries, macros and `(tower syntax)` are written in R7RS. The owner knows and accepts it (26 December 2026).

## How it works

    src/scopes.scm          identifiers, scopes, bindings
    src/patterns.scm        patterns and templates of macros
    src/r7rs.scm            the front end: libraries, forms -> core language
    src/phases.scm          (tower syntax): syntax-case, code that runs while we expand
    src/r7rs-syntax.scm     derived forms that are syntax-rules macros, mostly as in the report
    src/r7rs-names.scm      what each standard library exports
    src/r7rs-compile.scm    puts the front end before the passes of src/compile.scm
    src/r7rs-repl.scm       the REPL and the debugger: src/repl.scm with other procedures for some parts
    src/r7rs-main.scm       the compiler as a program: build/tower-r7rs
    lib/r7rs/               the run-time library, written in the core language
    src/r7rs-host.scm       (tower host): the forms of src/host.scm, with the names and strings of R7RS
    lib/srfi/               the SRFIs, as R7RS libraries
    runtime/c/r7rs.c        three small system calls

**Two front ends, one compiler.** `src/r7rs.scm` takes the place of `src/expand.scm`
and gives the same core language, so all later passes are shared. It is in a compiler
of its own, `build/tower-r7rs`; `build/tower-compiler`, which bootstraps, does not
contain it.

**Names.** A global of the program is `main:x`, one of the library `(a b)` is `(a b)x`,
a standard procedure is `r7:x`, or the core's own `x` where both agree (`car`, `map`...).
These are the names in the C code and, without `main:`, in backtraces. So nothing can clash, and libraries
cost nothing at run time: imports only exist in the compiler. What a program does not
use of its libraries is not compiled into it, whether they are ours or its own; what the body of a library
does stays, with all it uses. (In the debugger and the REPL everything stays.)

**Hygiene** is by sets of scopes (Flatt, *Binding as Sets of Scopes*; [EXPANDER](EXPANDER.md)). Each binding form makes a scope for what it
encloses, each expansion of a macro one for the names that it inserts. A name means the binding whose scopes are the largest subset
of its own. So nothing is captured by accident, and literals such as `else` are recognized by meaning, not by spelling.

**Numbers.** Integers of any size, ratios and flonums are those of `lib/exact.scm` ([NUMBERS](NUMBERS.md)), and arithmetic is
compiled as in files with `(exact-numbers)`, by the same code (`src/arithmetic.scm`): `+ - * / = < > <= >= quotient remainder`
test for two fixnums whose result is one, then for two flonums, and call a procedure for all else. `sqrt` and `inexact` have
the case of a flonum in line. The compiler follows the types from there: a sum that starts as a flonum stays in a
register ([FLONUM-LOOPS](FLONUM-LOOPS.md)), and procedures like fib become direct functions ([DIRECT](DIRECT.md)).

| | core, s | R7RS, s | R7RS before, s | instructions, now/before | machine code, now/before |
|---|--:|--:|--:|--:|--:|
| spectral-norm | 0.28 | 0.42 | 1.45 | 0.31 | 1.04 |
| fib | 0.28 | 0.28 | 0.84 | 0.34 | 1.03 |
| word-count | 0.18 | 0.32 | 0.34 | 0.66 | 0.92 |
| bytecode | 0.73 | 0.70 | 0.97 | 0.74 | 0.97 |
| nbody | 0.51 | 0.42 | 0.48 | 0.84 | 1.09 |
| matmul | 0.21 | 0.33 | 0.35 | 0.89 | 1.01 |
| mandelbrot | 0.80 | 0.80 | 0.74 | 1.00 | 0.97 |

Seconds of CPU time, the best of seven or nine interleaved runs on a busy machine; "before", `src/r7rs.scm` had its own expansion of
arithmetic; the compiler is 111 lines shorter without it. Instructions were counted one by one on small problems, without the start. Of the other programs in `bench/`,
quicksort needs 0.81 of the instructions, ack 0.73, list-ops 0.68, binary-trees 0.67, nqueens 0.64, and closures, fannkuch and sieve 0.93 to 0.97.
mandelbrot does not execute more than before. Its difference comes from where the code is placed: aligned in four ways, both versions
take between 0.33 and 0.35 s on a smaller problem.

`eval` uses the same expansion, so the evaluator (`lib/eval.scm`) has the operations that it needs. There, fib of 30 takes 0.44 s instead of 0.79.

**Complex numbers** (`lib/r7rs/complex.scm`) have two real parts, each exact or inexact by itself: `1+2.5i` stays that. If both are flonums, they are two raw
doubles in an object, and the compiler computes with them in line and in registers: [COMPLEX.md](COMPLEX.md). The others are records.
If the imaginary part is an exact 0, the number is an ordinary real one; `1.0+0.0i` is complex. Real arithmetic does not know of
them: `%exact+` and the others ask for integers, ratios and flonums, and what would be the error "not both numbers" is given to
`%complex-arithmetic`, a variable that the first complex number sets (or the start of the program, if the compiler makes some itself). So an executable has the arithmetic only if the program uses
something that can make a complex number: `sqrt`, `log`, `asin`, `acos`, `expt`, `string->number`, `read`, or `(scheme complex)`.

The compiler takes `(+ x y)` for a flonum if `x` is one. That is false if `y` is complex, so in `src/improve.scm` there are three
cases: files of the core have no complex numbers; an R7RS program that asks for them is compiled without this rule; in others the
result of the call for unusual operands is tested, which costs nothing where the operands are flonums (see *Deviations*).
`(sqrt x)` in line has to see whether `x` is negative: three instructions, or none if `x` is a sum of squares and all types are known.

What it costs, in instructions of the numerical programs, against the compiler before complex numbers:

| | without `(scheme complex)` | with it |
|---|--:|--:|
| spectral-norm | 0.87 | 1.19 |
| nbody | 1.01 | 1.21 |
| matmul | 1.00 | 1.26 |
| mandelbrot | 1.00 | 1.84 |

(spectral-norm gains by another change that was made on the way, [FLONUM-LOOPS](FLONUM-LOOPS.md).)

And in the size of executables (machine code, constants and tables for unwinding; main at ce36050, and with complex numbers):

| | usual | `--whole` |
|---|--:|--:|
| prints a string | 465 KB → 476 KB, + 11 | 478 → 489, + 11 |
| fib, which reads its argument with `string->number` | 492 → 544, + 53 | 497 → 534, + 36 |

Every program with `write` or `display` pays the 11 KB: to write a symbol, it must know whether the name could be read as a number.
Where the 36 KB of fib are:

| | KB |
|---|--:|
| reading and writing the text of complex numbers | 9.2 |
| `+ - * / =`, `exact`, `eqv?`... of them | 7.9 |
| `sin` and `cos`, and what makes `1@2` a number with them | 7.4 |
| other procedures, which these call | 4.4 |
| tables for unwinding, code that the C compiler moved out of line, alignment | 7.4 |

In the usual executable, some 12 KB more are procedures that have nothing to do with it: the library is linked in pieces of
neighbours, and their borders have moved. The code for complex numbers is all calls already; `cold`, by which GCC makes procedures
small, saves only 2 KB.

**Strings** are records pointing to the characters: a byte string if all of them are
below 256, otherwise a vector of characters. So `string-ref` and `string-set!` take
constant time, and ordinary text is compact. `string-set!` converts to the second kind
when it must. Input, output, symbols and file names are UTF-8. **Bytevectors** are the
core's strings. The string that `symbol->string` returns shares the characters with the symbol, so it costs no copy; to change
it is an error that is reported (`string-set!: this string is constant:`). Literals can be changed, although programs must not.

**Control.** `call/cc` is the core's (constant time) plus the list of active
`dynamic-wind`s, part of the dynamic state with handlers and parameters. Escaping
runs the thunks between the two states, each in the dynamic state of its own
`dynamic-wind`. Multiple values are a record, except for exactly one.
Mostly a continuation gets one value, in the dynamic state in which it was made: then the
runtime goes there without our help (`%call/cc-or`).

**Circular data.** `equal?`, `write` and `display` first count the steps that a simple
traversal takes: so they always terminate, and small data costs nothing extra. If there are
too many, `equal?` goes on where it is, and from there remembers some of the objects it has compared, not all (Adams and
Dybvig 2008): for a list of a million, a table of all would cost far more than the comparison. After it has met 32 large parts
again, it remembers all that follows, as in a graph with much sharing it would else compare the same parts many times.
`write` and `display` start again with a table of the objects seen. They take turns,
10000 steps, then a table of 100 objects, then ten times as much of each: a long list needs no large table,
and a small cycle not many steps.

**`eval`, `load`, environments.** Programs that use them contain `lib/r7rs/eval.scm`,
which is the same front end followed by the core's evaluator. Errors in syntax are
then ordinary error objects. With `tower run` they use the front end that is in the compiler
already, after it has forgotten the program: `(provide-eval)` in `src/r7rs-compile.scm`.
So `eval` costs nothing there, while an executable with it takes some 10 s more to compile.
The program tells `eval` what it consists of (`what-we-contain`): what its libraries export, the forms that define their macros and its own, and
the names of its globals, all of which it keeps (`kept-names`). No body is expanded again, unless a transformer calls procedures of a library.

**`--no-eval`.** For a program that mentions `eval` but never needs it, as Gerbil's runtime does: it gets `lib/r7rs/no-eval.scm` in place of the
evaluator, so no front end, no source texts, and no names of what nothing calls. `environment` and `interaction-environment` still return something;
`eval` and `load` raise an error that says why. Macros are expanded by the compiler as ever. In code, `(cond-expand (no-eval ...))`.
What the program does not mention is left out, its own definitions too. `--keep file`, with one name on each line, names what must stay all the same, and can be found by name
when the program runs: full names, as `main:x` for the program's `x`. A name that is not there stops the build.
In WebAssembly, a global variable that the program assigns and never names otherwise then has no name when it runs, which makes a large
program 5% smaller after brotli (not with `--with-modules` or `--cold`, where files meet by name). `--keep` names those that must be found.

**Threads.** The library `(tower threads)` gives programs the threads of the core: see
below. All else in the run-time library is made for several threads: output of one
call to `write` stays together, and `eval` expands for one thread at a time.

**Constants** containing strings or cycles are made when the program
starts, in WebAssembly and in Gambit mode by calls and not by reading them as text, so a program that reads nothing needs no reader; others are static data.

## Messages about mistakes

A message names the procedure that the program called, never one of ours, and shows the operand:

    (string-ref "abc" 3)      string-ref: not an index of: "abc" 3
    (string-append "a" 'b)    string-append: not a string: b
    (point-x 5)               point-x: not of type point: 5
    (display 1)               unbound variable, as (import (scheme write)) is missing: display

`lib/r7rs/operands.scm` has the macros for this. `(%chars t 'string-append)` is the field of the text `t`, or else calls
`(%trap number t 'string-append)`, where the number stands for "not a string". So a check costs what it did without a name, and
the names and texts cost a program no data of their own; the message is made in `lib/errors.scm`, when it is needed.
The last kind is a warning of the compiler too, and it knows the names of all libraries that come with us, SRFIs included.
`tests/r7rs/6.11-messages.scm` has about 160 mistakes with their messages.

Known gaps: `(square 'a)` complains about `*`, `(- 'a)` shows `0 a`, `append` shows the rest of an improper list and not all
of it, and backtraces show our names of library procedures, as `r7:thread-join`.

## (tower threads)

Threads are cheap and run on all cores ([RUNTIME.md](RUNTIME.md)). The names are those of the
core's library, described in [LIBRARY.md](LIBRARY.md). Programs without imports have them, others import them:

    (import (scheme base) (scheme write) (tower threads))

    (spawn thunk [name])  (thread-join t [seconds [otherwise]])  (current-thread)  (thread-yield)  (sleep seconds)
    (thread? x)  (thread-name t)  (thread-interrupt! t f)  (thread-raise! t x)  (thread-terminate! t)
    (future e ...)  (touch t)  (parallel e ...)  (parallel-map f list ...)
    (new-mutex)  (mutex-lock! m [seconds])  (mutex-unlock! m)  (with-mutex m e ...)  (mutex? x)
    (new-waiting-room)  (wait-in! room m [seconds])  (notify-one! room)  (notify-all! room)
    (new-channel [capacity])  (channel-send! c x [seconds])  (channel-receive! c [seconds [otherwise]])  (channel-close! c)
    (channel-for-each f c)  (channel? x)
    (thread-send t x)  (thread-receive [seconds [otherwise]])        ; each thread has a mailbox
    (select ((receive x c) e ...) ((send c x) e ...) ((timeout seconds) e ...) (else e ...))

Who runs when, what is promised about fairness, latency and time limits, and priorities: [THREADS.md](THREADS.md).

What is particular to R7RS programs (`lib/r7rs/threads.scm`):

- With `seconds`, an operation gives up after that time, and returns #f, or `otherwise`; `mutex-lock!`, `wait-in!` and `channel-send!` return #t if they
  have not. 0 means: only if it need not wait.
- `thread-terminate!` ends a thread as an exception does that nobody handles, but it is not reported, and no handler of the thread sees it. Its
  `dynamic-wind`s are left. #f if it had ended.

- A thread inherits the parameters of its parent, and with them the current ports, but
  neither its exception handlers nor its `dynamic-wind`s.
- An exception that a thread does not handle leaves the `dynamic-wind`s the thread is in, is
  reported on its `current-error-port`, and ends it. `thread-join` raises the same object
  in the thread that waits.
- `thread-raise!` raises any object in another thread, as `raise-continuable` does there: a
  handler that returns lets the thread go on with what it was doing. Without a handler, the
  thread leaves its `dynamic-wind`s and ends, as above.
- Threads may write to the same port: what one call writes stays together, and nothing gets lost. Threads that read from
  the same port need a mutex: without one, characters may be read twice or not at all, but no memory is damaged. An operation
  under way in one thread while another closes the port is done as if before or after that, or fails; what is written
  then never goes to another file.
- If all threads wait for each other, that is an exception of the main thread, at the place
  where it waits: an error object, which `guard` can catch. As long as a thread sleeps
  there is no deadlock, not even if it was made to leave its `sleep`: that time has to pass.
- `before` and `after` of `dynamic-wind` run whole, and `after` runs if `before` has, however many exceptions other threads
  send with `thread-raise!`. One that comes meanwhile is kept, and raised when that is done; of several, the last. So the usual
  `(dynamic-wind (lambda () (mutex-lock! m)) thunk (lambda () (mutex-unlock! m)))` is safe, but a thread that waits in there
  cannot be ended by `thread-raise!` before it has the mutex; `with-mutex` is safe, and can be.
- `with-mutex` unlocks, and `wait-in!` has the mutex again when an exception leaves it, under the same conditions.
- What is not protected: the handler of `with-exception-handler`, and the clauses of `guard`. The next exception can end them
  anywhere. So clean up in `dynamic-wind`, and not in a clause that raises again. A mutex locked by
  `mutex-lock!` alone stays locked, also if the thread had just been given it and did not know yet.
- A thread that cleans up still does at once what `thread-interrupt!` asks for; only exceptions of that are kept. If its
  clean-up waits forever, that is a deadlock, as above.
- `with-mutex` is a `dynamic-wind`: the mutex is unlocked however the body is left, and
  locked again if a continuation enters it again.
- `exit` ends the program from any thread. It runs what that thread's `dynamic-wind`s
  promised, not those of others.
- `receive`, `send`, `timeout` and `else` in `select` are recognized by their spelling, so a
  variable may be called `timeout`. A list of clauses can have one `timeout`.
- A continuation belongs to the thread that made it. Calling it in another one, that
  thread goes on with a copy of the first one's work; this is hardly ever useful.
- Two threads that force the same promise at the same time may both compute it. Pairs,
  strings and vectors that several threads change need a mutex.

## (tower syntax)

Macros that are procedures, hygienic, at any phase; the design is in [EXPANDER](EXPANDER.md). Programs that do not import this library
have only `syntax-rules`, and pay nothing.

    (import (scheme base) (tower syntax))

    (define-syntax swap!
      (lambda (stx)
        (syntax-case stx ()
          ((_ a b) (and (identifier? #'a) (identifier? #'b))
           #'(let ((tmp a)) (set! a b) (set! b tmp))))))

    (define-for-syntax (twice x) (list x x))              ; a procedure for macros
    (define-macro (inc! x) `(set! ,x (+ ,x 1)))           ; without hygiene

- As in R6RS: `syntax-case syntax with-syntax quasisyntax unsyntax unsyntax-splicing syntax->datum datum->syntax identifier? free-identifier=?
  bound-identifier=? generate-temporaries make-variable-transformer syntax-violation`, and `` #' #` #, #,@ `` for the reader. A macro that is a procedure can also be used
  as an identifier.
- As in Racket: `begin-for-syntax define-for-syntax syntax-local-value local-expand syntax->list syntax-source`. `(local-expand stx stop ...)` expands macros at the head of a
  form only. `(syntax-source stx)` is `(file . line)`, or `#f`.
- `define-macro` and `gensym`.
- `(import (for-syntax (my helpers)))` imports a library for transformers only: it runs in the compiler, and is not part of the program. `(for-syntax (for-syntax ...))` is for
  the transformers of transformers. Without any `for-syntax`, transformers can use all that is imported for the program; a library then has variables of its own at each phase.
- The variables of the program itself have no values yet when a transformer runs: use `define-for-syntax`.
- Transformers are run by the evaluator of the REPL, not compiled. There are no syntax objects at run time, except in `eval`: a procedure of the program that uses `syntax`, or one of these procedures but `gensym`, fails with a message when it is called. In a library that is imported `for-syntax`, it works.

## (tower syntax): cond-expand for one target

A requirement of `cond-expand`, in a program or in `define-library`, can be `,expression`, as in Gerbil. It is computed while the program is
expanded, one phase up, and the clause holds if the value is not `#f`. Clauses are tried in order; after the first that holds nothing is
computed, and what is not chosen is never looked at.

```scheme
(cond-expand
  (,(compilation-target? js) (define (where) "a JavaScript engine"))
  (,(compilation-target? C) (define (where) "C"))
  (else (syntax-error "unknown compilation target")))
```

Any expression will do, also inside `and`, `or` and `not`, with the helpers of `define-for-syntax` and `begin-for-syntax`.
`(compilation-target? name)` needs no import, unless the program defines that name itself for syntax. Compiling to C, the target is `C`; to
WebAssembly, both `js`, as js code works there, and `wasm`. `(current-compilation-target)` is `C` or `js`. In `eval` they tell where it runs.

Gambit's `(compilation-target t ...)` is there too, for its sources: true if one of the names is a target of the compiled code. A list,
`(compilation-target (C))` or `(compilation-target (_))` for any, asks whether the code is interpreted: by `eval`, or while expanding.
`(features)` does not name targets. With `--r7rs` both forms are errors.

## (tower js)

JavaScript that is known only when the program runs, for programs compiled to WebAssembly: `js-global js-ref js-set! js-call js-function js-procedure js-await`. See [HOST-JS.md](HOST-JS.md#tower-js).

## SRFIs

    (import (scheme base) (scheme write) (srfi 1) (srfi 69))
    (define ages (make-hash-table equal?))
    (for-each (lambda (name age) (hash-table-set! ages name age)) '("Ada" "Alan") '(36 41))
    (write (fold + 0 (hash-table-values ages)))             ; 77

| SRFI | |
|--:|---|
| 1 | lists. Some of the `!` procedures reuse the pairs, others do the same as those without `!`: use what they return. |
| 8 | `receive` |
| 2 | `and-let*` |
| 18 | threads, mutexes that know their owner, condition variables, all with time limits: see [THREADS.md](THREADS.md) |
| 21 | the same with priorities and priority inheritance |
| 26 | `cut`, `cute` |
| 28 | `format` with `~a ~s ~% ~~` |
| 69 | hash tables, see below |
| 132 | sorting: a stable merge sort for all; `vector-select!` and the medians take O(n) on average |
| 133 | vectors |
| 151 | bitwise operations on integers of any size |
| 152 | strings |
| 160 | only `(srfi 160 f64)`: vectors of raw doubles, see [FLONUMS.md](FLONUMS.md). No comparator, and no literals `#f64(...)`, though they are printed like that. As the other types are missing, `(features)` does not say `srfi-160`; ask for `(library (srfi 160 f64))` |
| 6, 9, 11, 16, 23, 39 | string ports, `define-record-type`, `let-values`, `case-lambda`, `error`, parameters: parts of R7RS, there for programs that import them by number |

`(features)` has their names, `srfi-1`..., and `(cond-expand ((library (srfi 1)) ...))` works too.

They are files, `lib/srfi/N.sld`, written in R7RS after the text of each SRFI. A library that the compiler does not contain is looked for next
to the program, then there; so a program's own `srfi/1.sld` is used instead of ours. As only what is used gets compiled, a program that
imports none pays nothing. An executable that calls `eval` finds the libraries next to it, but not the installed ones; with `tower run`
it finds both.

**Hash tables.** Tables keep the order of insertion, so `hash-table-walk` and the others give the same order in each run. Any equivalence can be the first argument of
`make-hash-table`; `eq?`, `eqv?`, `equal?`, `=`, `string=?` and `string-ci=?` have a hash function. For others give one as the second
argument, a procedure of one argument that returns an exact integer: without it, that of `equal?` is used, and keys that are equivalent but not
`equal?` may not be found.

- Numbers are found as the equivalence says: with `eqv?` and `equal?`, 2 and 2.0 are different keys, so are 0.0 and -0.0, and +nan.0 finds itself.
- Keys of `equal?` may be circular or very large. Their hash code depends on 255 of their nodes at most.
- **Do not change a key while it is in a table** with `equal?` or `string=?`: then it may not be found, by the old value or the new one. `eq?` and
  `eqv?` tables do not mind.
- **Where speed counts, use fixnums, symbols or strings as keys.** Pairs, vectors, records and procedures in `eq?` and `eqv?` tables have nothing to
  hash but their address, and each garbage collection moves everything. So the first search for such a key after a collection makes a new index
  for the whole table: some 85 instructions for each key in it. In 100,000 entries, finding such a key takes 1.5 times the instructions of
  Gambit's tables and adding one 2.3 times. Strings and lists take about half to two thirds of Gambit's, fixnums and symbols 0.8 times for finding and up to
  1.3 times for adding. A collector with generations would change this.
- Several threads may look things up at once. One that changes a table must be alone with it: use a mutex. Without, answers may
  be wrong.
- There are no weak keys: what is in a table stays alive. (The collector would need a list of the tables with such keys, and after marking or copying a pass over their
  entries that deletes those whose keys were not reached, repeated until nothing more is reached if the values are only to live with their keys.)

## (tower core)

    (import (only (tower core) string-hash shift-left))

gives names of the core, as they are: **strings are bytes there**, what R7RS calls bytevectors.
It works only with `only`, which may be inside `prefix` or `rename`; without it nothing is imported. This is for libraries that need
something R7RS does not have, like ours. Its names may change.

## (tower declare)

`declare`, as in Gambit: `(declare (not safe))`, `(declare (fixnum + -))` and so on, for the rest of the body or file; and `assume`, `the`, `unchecked`, `fixnum?`, `flonum?`: [HINTS.md](HINTS.md).
The REPL and files without imports have these names. With `tower --safe`, all tests are made.

## (tower vectors)

Expressions about whole vectors of flonums, those of `(srfi 160 f64)`. In them the name of a vector stands for its element:

    (each (x y) (+ (* a x) y))       ; a new vector: a x + y for all elements x, y in the same place
    (each! r (x y) (+ (* a x) y))    ; the same into r, which may be x or y
    (sum (x y) (* x y))              ; the dot product, summed in any order

All rules, more examples, and what is fast: [VECTORS](VECTORS.md). It has to be imported.

## (tower time)

`(time e)`: the value of `e`; on standard error, how long it took, by the clock on the wall and of all processors, garbage collections, bytes allocated, and page faults. The REPL and files without imports have it.

## (tower schedules)

`check-schedules` runs a procedure under all schedules of its threads, and reports the first one that goes wrong. Only with `tower explore prog.scm`; see
[REPLAY](REPLAY.md), and `tests/schedules/scheme.scm` for an example.

## (tower host)

Calls of C, and from C, as [HOST.md](HOST.md) describes them:

    (import (scheme base) (tower host))

    (host-declare (c "#include <math.h>"))
    (define-host (hypot (x double) (y double)) double (c "hypot"))
    (define-host (read-some (fd int) (to buffer)) ssize (c "read(fd, to, to_length)"))

It exports `define-host`, `define-host-constant`, `define-host-type`, `define-host-struct`, `define-for-host`, `host-declare`, `host-link`,
`host-value?`, `host-address`, `host-release!`, `host-released?`. The differences:

- `bytes` and `buffer` are bytevectors.
- `string` is a string of R7RS, converted to UTF-8 and back for each call. Where time matters, use `bytes`.
- What the forms define are names like others: a library exports them, or not, and macros can make them.
  But the names of host types, the declarations, and the names of `define-for-host` in C, are those of the whole program.
- The C compiler runs when the program is compiled. So the forms are at the top level of programs and libraries or in bodies, at the REPL and
  in `tower run`, but not in what `eval` and `load` get, nor in `begin-for-syntax`.

## Programs written for Gambit

`tower --gambit prog.scm` reads the program, and what it includes, as Gambit reads them; library files are read as usual. Only reading is
Gambit's: `##car` is a symbol like any other, and its macros and lambda lists are not there.

- A token that ends in `:` is a keyword, also `|a b|:`; `|a:|` is a symbol. Keywords are not symbols: `%keyword?`, `%string->keyword` and
  `%keyword->string` of `(tower core)`. `write` shows them as `a:`.
- `#!eof`, `#!void`, `#!optional`, `#!rest`, `#!key`, `#!unbound` and the other special objects are data.
- Gambit's names of characters and escapes in strings, `#<<END` strings, `#f64(...)` and the other vectors of numbers, and `[a b]` as `(|[...]| a b)`.
- Not there: boxes, `{...}`, and `read` at run time reads R7RS.

A program without imports imports `(gambit)` and `(gambit-syntax)` with R7RS: ours, in `lib/gambit/`, which `--gambit` finds by itself, unless the
program comes with libraries of these names;
so the Scheme that Gerbil writes for Gambit is compiled as it is, one `include` per file. In every program read this way:

- A definition of an imported name makes a new variable for the whole program, which has the imported value until then. A name defined twice is assigned
  the second time.
- A procedure that is defined once is there from the beginning, so that it can be used before its definition.
- In a file that says `(declare (not safe))`, `for-each` is `##for-each`, which ends at anything that is not a pair. Other declarations of safety change nothing.
- `c-declare`, `c-lambda`, `c-define-type`, `c-initialize` and `##c-code` of `(gambit-syntax)` are Gambit's interface to C, see *C in Gerbil programs* in docs/GERBIL.md.
  A file that has them is a module of its own: its static functions and macros do not clash with those of others.
- Gambit's `namespace` is there only as far as `std/ffi` needs: a listed name can also be called with the prefix before it. Definitions keep their short names, so two modules can't each have their own, and the forms without names or with new names change nothing. `eval` does not know the prefixed names, nor other macros that a macro made.

## (tower specialize)

`specialize`, `specialized`, `as-known`, `as-unknown` and `as-named` of [SPECIALIZE.md](SPECIALIZE.md), so that code can be shared with programs in the
core language. Here they only have their plain meaning: nothing is evaluated in advance, and the compiler says so once.

## The REPL and the debugger

**Libraries that change.** `(import (m))` once more loads `(m)` again if its file, or one that it includes, has changed, together with all libraries that import it, as they may use its
macros; the REPL says which. Procedures defined at the prompt, compiled or not, and threads that run call the new procedures from then on. Variables of these libraries start anew. What holds a
procedure itself, such as a list or a handler that was installed, keeps the old one. After a mistake in the file the old library goes on; mend it and import again.

They are those of the core (`,help` lists the commands), with what depends on the
language replaced: reading, expanding, writing. What is typed is at the top level of the
program, after its imports: its definitions, macros and libraries are there, those of the
file with `tower debug`, and more can be imported at any time.

    1> error: +: not both numbers: "five" 6
      0 in %exact+ (lib/exact.scm:83)
      1 in sum (prog.scm:6): v = 6, operand = "five"
      2 in report (prog.scm:7)
    1> ,f 1
    1> (list "it is" operand)
    ("it is" "five")
    1> (import (only (stack) items))

- Expressions see the variables of the selected frame that the compiled code still needs. The
  value of an inner expression that waits for the others is called `operand`.
- `,trace` and `,break` take names as the program knows them, also of imported procedures. With `tower debug`
  they see all calls in the program and its libraries, as do new definitions typed there.
- `,break prog.scm:12`, `,next` and `,step` go line by line, as in the core, also through what a macro has made. `,expand form` steps through the
  expander itself. In a recorded run (`tower debug --replay`) one can step backwards as well.
- Definitions, `import` and `define-library` typed at an error level are global, as at level 0.
- `,return` lets `raise` and `error` return, which in R7RS they never do by themselves.
- `,q` leaves the failed computation as an escape does: the third argument of its `dynamic-wind`s is called.
- Names of the program are shown and typed as they are written, `sum`; those of libraries are shown in
  full, `(stack)push`.
- `(interaction-environment)` is the top level in the REPL; in `tower debug` it is as in a compiled
  program (see *Deviations*).

## Tests

`tests/r7rs/` has a program for each section of the report, and two kinds that follow its text:

- `2-7-examples.scm` has every example of chapters 2 to 7, with the value that the report gives.
- `2-rules.scm`, `4-rules.scm`, `4.3-rules.scm`, `5-rules.scm`, `6.2-rules.scm`, `6.4-rules.scm` and `6.10-rules.scm` go through the text sentence by sentence: what "must" be so, where
  "an error is signaled", each optional argument, each type that is accepted, what each library exports. The comments quote the report. A rule about which the report says only "it is an error" is there if we
  report the error.

`ways.sh` runs these once more in other ways: given to `eval` form by form, by `load`; typed into the REPL; and with `--r7rs`. The answers must be the same as those of the compiled program. `endings.sh` tests exit statuses and messages about mistakes. `reading/` reads random texts, and `writing/` writes random data; Python knows what must come out. Known
deviations are marked in the programs, and counted; `-v` shows them.

They run with `tower run`, where the library is compiled already, as a part of
`build/tower-r7rs`. To make an executable of each took 478 s of processor time, most of
it for compiling the library again and again; now it is 122 s. Executables are
made of the programs `tower-*`, which contain threads and the evaluator, and of three endings; `run.sh -x`
makes them of all.

The expected values are ours, from reading the report. To check them, we ran the
programs with Gambit 4.9.7 and Guile 3.0.11 (`run.sh -w`), in copies without the
forms for which these reject or never end a whole program: `include` within an expression,
`...` as a literal, `(library ...)` for a missing library, `#(#\a)`, and handlers that
return from an error.

- Both agree with every value in 6.2 (numbers), 6.3 to 6.5, 6.8, 6.9 and 6.10.
- In the other programs that ran, some 30 values differ. As we read the report, these
  are deviations of the others. For example Gambit has no feature `r7rs`,
  and Guile writes `|a b|` as `#{a b}#` and does not run `dynamic-wind`'s thunks again when
  `guard` raises again.
- **Not confirmed by another implementation**: section 5 as a whole and `endings.sh`, which
  ran only here. Of 4.3, 6.11 and 6.12, only Guile ran most.

**Chibi-Scheme's suite** for R7RS, unchanged, runs with `make check-chibi CHIBI=directory`; the directory contains Chibi's sources,
of which nothing is in this repository. 1308 tests pass and 13 fail. These ask for more than the report:

- 10 want `1s2`, `1f2`, `1d2`, `1l2` to be 100.0. By 6.2.5, implementations *may* accept these exponent markers; the
  syntax in 7.1.1 has only `e`.
- 2 want `number->string` to give one of a few spellings, like `1.7976931348623157e+308`. We write
  `1.7976931348623157e308`. 6.2.7 requires that reading gives the same number again, with as few digits as possible.
- 1 wants the symbol `+NaN.0abc` to be written as `|+NaN.0abc|`. By 7.1.1 it is an identifier (an explicit sign, a sign subsequent,
  subsequents); only what is a number, like `+i` or `+nan.0`, needs the bars.

Arithmetic was also compared with Python's, once, on 35,000 random operations on integers
of up to 300 bits, ratios and flonums: no differences. Complex numbers are compared with those of Python by `make check-numbers`
(`tests/numbers/complex.py`); Gambit gives the same answers to these questions, also on the cuts of `asin`, `acos` and `atan`.

## Deviations

Things the report requires, or that a program may expect, and that are different here.

- **A complex number and a flonum**, unless the program is compiled with `tower --r7rs`: `+ - * /` of them may be an error, "+: a complex number where the
  compiler expected a flonum; import (scheme complex), or use tower --r7rs, to allow this". This happens where the compiler knows that one operand is a flonum, as in `(+ 1.0 (sqrt -2))`,
  or in a loop that starts with `0.0`; that variable is kept as a C double. The result is never wrong. It cannot happen in a program that mentions complex numbers in any way: imports
  `(scheme complex)`, itself or in a library, has a complex constant, or uses `make-rectangular` or `make-polar`. Nor in `eval`
  and the REPL. **`--r7rs` means: conform to the letter**, and is as if every program had asked for them (mandelbrot then takes 1.8 times the instructions). The owner chose
  the faster one as the default; Gambit has such a choice as well, `gsi -:r7rs`.

Allowed by the report, but maybe surprising:

- **`(interaction-environment)` in a compiled program is its top level** (6.12 leaves it to the implementation): the standard
  libraries, what the program imports and defines, macros and records included, and what was evaluated there. `load` uses it too. **What the program never
  assigns is constant** for the compiler, which writes such values into the code, inlines the procedures, and concludes types from them. So a definition by `eval` cannot change them for the program. It
  makes a new variable of that name for `eval` and `load`, which starts with the program's value; the compiled code, and what `eval` has made before, keep the old one:

      (define x 2)                     ; never assigned in the program
      (define (get-x) x)
      (define top (interaction-environment))
      (eval '(define x (+ x 1)) top)
      (eval 'x top)                    ; => 3
      (get-x)                          ; => 2
      (eval '(get-x) top)              ; => 2

  It is the same with a definition of an imported name, as `car`. If the program has a `(set! x ...)` anywhere, there is only one variable, and both see each change: that is the way to let a running program be patched. An assignment
  by `eval` to a constant, without a definition, is an error that says so. Under `tower debug` nothing is constant: there a definition replaces what the program has. What `environment` returns is immutable: definitions, `import` and assignments are errors there. Libraries that the program
  contains exist once, also for `environment`; others are loaded from their files.
- `write` puts bars around symbols with characters beyond ASCII, as in `|λ|`: 6.13.3 requires it.
- A name that a macro inserts in a top-level definition is renamed there too: the
  definition is only visible to code from the same expansion. Many implementations are
  less strict. Pass the name to the macro.
- Definitions may come after expressions in a body, which then behaves like `letrec*`.
- Defining an imported name replaces it in the entire program, also before the
  definition.
- These errors are not reported: assigning to a variable imported from a library of
  one's own, importing two things under the same name (the last one counts), changing a
  literal constant.
- `(current-jiffy)` counts nanoseconds. `(current-second)` is the time of POSIX, which does not count leap seconds; 6.14 speaks of TAI, but does not ask for accuracy.
- `(number->string 1e21)` is `"1.0e21"`: 6.2.7 wants a decimal point in the text of each inexact number in radix 10, also when there is an exponent.
- After `#!fold-case`, `|Abc|` is `abc` too: 2.1 speaks of all identifiers.
- `letrec` computes the values of all variables before it sets any; `letrec*`, and definitions in a body, do that one after the other. Only a continuation captured in a value, and called later, shows the difference.
- `eval`, `load` and the REPL expand one form after the other. In a program, all definitions at top level are known before anything else is expanded, so a macro may be defined after a procedure that uses it. But if
  the program itself changes what a name is, from syntax to a variable or the other way round, what stands before the change means the old one:

      (define-syntax m (syntax-rules () ((_) 'macro)))
      (define a (m))
      (define (m) 'procedure)          ; 5.3.1: a new variable
      (list a (m))                     ; => (macro procedure)

- `exit` with an integer gives the operating system its last 8 bits; but 256, whose last bits say "success", becomes 1.
- Some errors that the report leaves open ("it is an error") are not found: `length` of a circular list does not end; `(integer->char #xD800)` gives an object that is no character of Unicode;
  procedures with optional arguments, such as `string-copy`, `make-vector` and `atan`, mostly ignore those after the last one they know.

## Not done yet

- Compiling libraries (`define-library`) separately. `bin/tower` compiles the run-time library only once, which is most of what
  gcc sees (0.9 MB of C for a program that prints a line), but a program and its libraries are compiled together.
  Programs lose little speed by that, as library procedures are still inlined (`--whole` / usual, CPU s, best of 15): mandelbrot
  0.147 / 0.144, fib 0.441 / 0.502, nbody 0.191 / 0.201, matmul 0.054 / 0.047. Differences of this size
  also come from the placement of the code alone (docs/PERFORMANCE.md).
