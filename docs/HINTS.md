# Declarations and promises

**Language: Tower Scheme and core.** In Scheme it is the extension `(tower declare)`: programs without imports have it, others import it. Pure R7RS (`--r7rs`) does not. [Which language?](LANGUAGES.md)

A program can say what the compiler could not find out. The *declarations* are those of Gambit; the *promises* are SRFI 145 and Common Lisp's `the`.
All of it is resolved by the front ends (src/declare.scm): later passes see other operations, and promises as ordinary tests, which
are dropped at the very end. The study from which this came is in the history of the branch `hints`.

    (import (scheme base) (tower declare))

    (define (dot a b n)
      (declare (not safe) (fixnum + = <))
      (assume (fixnum? n))
      (let loop ((i 0) (sum 0.0))
        (if (= i n) sum
            (loop (+ i 1)
                  (let () (declare (flonum)) (+ sum (* (vector-ref a i) (vector-ref b i))))))))

**A false promise in code without tests can do anything, as in C**: read outside of a vector, change another object, crash. `tower --safe prog.scm -o prog`
(also `run`, `profile`, `record`) makes all tests in spite of all declarations: run the test suite like that first.
A procedure that a library exports and that was compiled with `(not safe)` is as dangerous as one in C, for all who call it.

## Where

- In the core language always. In R7RS from `(tower declare)`, which exports `declare`, `assume`, `the`, `unchecked`, `fixnum?` and `flonum?`; in the REPL and in files that
  import nothing, these names are there. A program that defines one of them itself means its own.
- `(declare D ...)` holds from there to the end of the body in which it stands, and in all that is written inside. At top level, or among the forms of a library, it holds for
  what follows there. The inner and the later declaration win. In the core language it stands at the start of a body, before the definitions; in R7RS anywhere among them.
- It is about *text*, not about what is called: the library, other procedures, and code from macros of a library keep their tests. (What a macro inserts from its use or its template is text
  of the place where it is inserted, and so a macro can also insert a `declare`.)
- `eval`, the REPL and the debugger accept everything and always test. So does what runs while macros expand.

## Declarations

| | |
|---|---|
| `(safe)`, `(not safe)` | see below; safe at the start |
| `(fixnum)`, `(flonum)`, `(generic)`, `(fixnum + -)` ... | which arithmetic: for all operations or only these |
| `(any-order)`, `(any-order +)`, `(any-order *)`, `(not any-order)` | sums and products of flonums here may be computed in any order: see below |
| `(inline)`, `(not inline)` | may the procedures *defined* in this scope be inlined? A local procedure that is only called in one place becomes a part of it all the same |
| `(inlining-limit n)` | in percent, as in Gambit; 370 is our usual measure, 0 inlines nothing but what is free |
| `(interrupts-enabled)`, `(not interrupts-enabled)` | may other threads get in? See below; they may at the start |
| `standard-bindings`, `extended-bindings`, `block`, `separate`, `run-time-bindings`, `constant-fold`, `lambda-lift`, `debug`, `proper-tail-calls`, `poll-on-return`, `mostly-fixnum` and the other declarations of Gambit, and `(not ...)` of them | accepted and without effect: we see by ourselves what is redefined, calls in tail position are always proper |
| anything else | a warning |

### `(not interrupts-enabled)`

As in Gambit, for the procedures and loops *written* in the scope: they never give up the processor to another thread, and what waits for the thread (the end of its time
slice, a signal, `thread-interrupt!`) waits until it is in other code. Garbage is still collected, on all processors. Not covered: a procedure that is called and written elsewhere
(also one of the library, as arithmetic on large numbers), and the forms of a `let` body that is not itself in a procedure under the declaration, though the loops in it are.
Such a procedure is not inlined. A loop that waits there for another thread of its processor never ends.

### What `(not safe)` leaves out

- **types and indices** in `car` ... `cddddr`, `set-car!`, `vector-ref`, `vector-set!`, `vector-length`, the same of bytevectors, of `(srfi 160 f64)` and of the strings of the core;
  `char->integer`, `char=?` and the like with two operands; in records, for accessors and modifiers of types *defined* in this scope;
- **what is called**: is it a procedure?
- **unbound variables**;
- **promises**: `assume` and `the`, below;
- in the core language, **overflow** of `+ - *`, and the types in `quotient`, `remainder` and the bitwise operations. In R7RS programs `+` gets no fixnum but a larger number if the sum is large: that is no error and stays;
- with `(fixnum)` or `(flonum)`, all tests of these operations.

What stays, because without it the *system* breaks, or because it costs nothing:

- space on the heap and depth of the stack, and interrupts: threads, collector and tail calls stay right;
- the number of arguments. One look at the header of the closure says both whether it takes that many and where to go for one with optional arguments, clauses or for a continuation, which are correct calls; only the test that it is an object at all is left out. Where the compiler knows the procedure, there is no test anyway;
- in `string-ref` of R7RS, which of its two forms the string has: bytes, or a vector of characters;
- all that the library does: `length`, `map`, `string-append` ...

### Numbers

| in the scope of | `(not safe)` | `(safe)` |
|---|---|---|
| `(fixnum)` | the arithmetic of the machine on 62 bits: `+ - *` wrap around; to divide by 0 stops the program | operands and result are tested: fixnums, or an error |
| `(flonum)` | raw doubles; the operands are believed to be flonums | operands are tested |
| `(generic)` | numbers of any kind | numbers of any kind |

They change `+ - * = < > <= >= abs min max square zero? positive? negative?`; `(fixnum)` also `quotient remainder modulo`, `floor-` and `truncate-quotient` and `-remainder`, `even? odd?`, bitwise operations;
`(flonum)` also `/ sqrt floor ceiling truncate round exp log sin cos tan asin acos atan expt`, and the result of `inexact`. An exact constant in the scope of `(flonum)` is converted. The square root of a negative flonum is a nan there, not a complex number.
`(fixnum)` at the top of a file is wrong as soon as one `+` in it adds flonums; name the operations, or use inner scopes.

### (any-order)

The sum of flonums depends on the order, so a loop that adds one element after the other has to do just that, one at a time. If the last digits do not matter, say so:

    (define (dot x y)
      (declare (any-order))
      (do ((i 0 (+ i 1)) (s 0.0 (+ s (* (f64vector-ref x i) (f64vector-ref y i)))))
          ((= i (f64vector-length x)) s)))

Then a counted loop (src/counted.scm) computes 16 sums side by side, with the vector instructions of the processor, and adds them at the end: three times as fast for the dot product of vectors of 1000 elements (24 ms, not 75, for 100000 of them). Nothing else changes: this is no `(not safe)`,
all tests are made, and fixnums and exact numbers are computed as always. It has an effect only if all that the loop computes from one round to the next are such sums and products, and variables that grow by the same in each round;
if the program looks at a partial sum, or stores something, the order is kept. Declared or not, the same program gives the same result on all processors.
`sum` of `(tower vectors)`, [VECTORS.md](VECTORS.md), has this declaration inside.

### (inlining-limit n) before a procedure that takes a procedure

`(declare (inlining-limit 1000))` before `(define (merge-sort v less?) ...)`: each call with a known procedure, as in `(merge-sort v by-x)`, gets a version of its own, in which `by-x` is part of the loop. Like a template of C++, and as large.
The declaration is about procedures *defined* in its scope, so it stands before the definition and not inside.

## Promises

    (assume e ... ["message" irritant ...])    ; each e is true
    (the p e)                                  ; the value of e, for which (p value) is true
    (unchecked body ...)                       ; (let () (declare (not safe)) body ...)

In safe code, `assume` and `the` test, and it is an error if they fail. In unsafe code they are believed. In both, the compiler learns from them: types, records, and that an index is good.
In unsafe code it also learns from the operations: after `(vector-ref v i)`, `v` is a vector and `i` one of its indices.

    (assume (vector? v) (fixnum? i) (< -1 i (vector-length v)))
    (the flonum? (vector-ref v i))

- Say `(fixnum? i)` before `(< i n)`: a comparison of any numbers teaches little.
- If the test calls a procedure that is not inlined, nothing is learned; in unsafe code, the test is not made then, nor in any other case.
  So whether an `e` with effects is evaluated depends on the scope: do not write such ones.

## What it gives

Programs of ecraven's r7rs-benchmarks, 27 December 2026, with one line at the top. Instructions of the program with the library, relative to the same program without the line
(tools/r7rs-benchmarks `--declare`, `--system count`):

| | puzzle | fft | simplex | quicksort | matrix | nqueens |
|---|--:|--:|--:|--:|--:|--:|
| `(not safe)` | 0.41 | 0.85 | 0.70 | 0.86 | 0.86 | 0.93 |
| `(not safe) (fixnum)` | 0.39 | - | - | - | 0.75 | 0.53 |

Seconds, a tenth of the usual iterations, the least of 9 runs by turns, on a busy machine (load 12 on 16 processors): differences below some 15% say nothing. Gambit has the same line, Chez Scheme `(optimize-level 3)`:

| | puzzle | fft | simplex | quicksort | matrix | nqueens |
|---|--:|--:|--:|--:|--:|--:|
| Tower | 0.16 | 0.029 | 0.11 | 0.34 | 0.14 | 0.61 |
| Tower `(not safe)` | 0.08 | 0.032 | 0.09 | 0.44 | 0.13 | 0.56 |
| Tower `(not safe) (fixnum)` | 0.12 | - | - | - | 0.11 | 0.52 |
| Gambit | 0.35 | 0.11 | 0.22 | 0.50 | 0.24 | 0.85 |
| Gambit `(not safe)` | 0.23 | 0.09 | 0.15 | 0.46 | crashes | 0.73 |
| Gambit `(not safe) (fixnum)` | 0.18 | - | - | - | crashes | 0.61 |
| Chez, level 2 | 0.23 | 0.41 | 0.30 | 0.49 | 0.16 | 0.62 |
| Chez, level 3 | 0.16 | 0.42 | 0.24 | 0.49 | 0.12 | 0.57 |

Fewer instructions are not always less time. quicksort `(not safe)` is no faster than with tests, in one series of 25 runs 12% slower; and puzzle with `(fixnum)` is 20 to 27% slower than without, though
its loops are then nearly those of C. Other alignment of the code changes neither. The reason is not known; the prediction of branches is a guess.

`-`: `(fixnum)` would be wrong there, as `+` also adds flonums. Programs of bench/, in the core language, seconds of CPU, least of 9:

| | matmul 400 | sha256 150 | sieve 20000000 | fannkuch 10 |
|---|--:|--:|--:|--:|
| C, gcc -O2 | 0.065 | 0.056 | 0.135 | 0.26 |
| as it is | 0.15 | 0.13 | 0.19 | 0.35 |
| `(not safe)` | 0.12 | 0.11 | 0.14 | 0.37 |
| `(not safe) (fixnum)`; matmul: `(the flonum? ...)` at two reads | 0.13 | 0.12 | 0.11 | 0.33 |
| instructions of the last, relative to the program as it is | 0.62 | 0.63 | 0.33 | 0.69 |

What is still in the loops that C would not have:

1. **Flonums in general vectors.** A read is a test and three operations, as most flonums are encoded in the word and the rest are objects; a store encodes. `(srfi 160 f64)` has none of this.
2. **Which kind of number?** `(not safe)` alone leaves the choice between fixnum, flonum and large number in each `+` and `<` of an R7RS program: half of nqueens. `(fixnum)` or `assume` takes it out.
3. **The poll**: a compare with memory and a branch in each round.
4. **Variables read again in each round**: globals, and boxes of variables that are assigned and captured. GCC cannot keep them in registers across a store into a vector.
5. **Frames around calls of unknown procedures**: in quicksort, whose loops call a procedure that they get as an argument, each turn loads all live variables from the frame and stores them again.
6. One bit of each fixnum operation: indices are multiplied by 8 in advance, but bytes need a shift.

## How

`(vector-ref v i)` in an unsafe scope is the operation `%element`; `(+ a b)` with `(fixnum)` is `%wrap+`. `(assume e)` is `(if e void (%trap ...))` with a mark that says it is a promise; all passes treat it as the test that it looks like, src/ir-check.scm
finds in it the reason why a value may be a raw double, and only then `believed` (end of src/improve.scm) takes the promises out, with what was computed only for them. `(the flonum? e)` leaves `(%promised-flonum e)`. So `tower --ir` shows the promises, and the C does not.
A call of an unknown procedure has the form `(unchecked f)` in place of `f`.

Loops with rounds without tests (src/counted.scm) compute before them what is the same in all rounds. In unsafe code it need not be
right to compute it at all, if the program first looks at an element: so the kind of the operand is tested there, once, or the operation stays where it is (tests/compiler/early.scm).

Thousands of small scopes, as Gerbil's compiler writes them, cost nothing: a scope is a variable of the front end, and `(let () ...)` around one expression disappears.

## Rejected

- *Checking less in the library*: 6% in one of five programs of the study.
- *`(not interrupts-enabled)`*: a loop without polls stops all threads and the collector. What a poll costs is in CHECKS.md.
- *Types of parameters and results in the language*: `assume` at the start of a body says the same.
- *Learning in the core language that both operands of `+` have one type*: `(+ 1 0.5)` is no error there. It was built, was wrong, and was removed.

## Credits

`declare`, its declarations and their scopes: Gambit (Marc Feeley), from its manual, "Declarations"; nothing copied. `assume`: SRFI 145 (Marc Nieper-Wißkirchen). `the`: Common Lisp. That a promise is tested in safe code and believed in other code: Common Lisp too, as SBCL does it.
