# Expressions about whole vectors: (tower vectors)

**Language: Tower Scheme**, compiled or at the REPL. The library has to be imported.

    (import (scheme base) (srfi 160 f64) (tower vectors))

| | |
|:--|:--|
| `(each (x y) e)` | a new vector, with the value of `e` for each place |
| `(each! r (x y) e)` | the same, stored into the vector `r`; its value is `r` |
| `(sum (x y) e)` | the sum of `e` over all places, added in any order |

Inside of `e`, the name of a vector stands for its element. So `(each (x y) (+ (* a x) y))` is a x + y, as one writes it on paper. Everything else, like `a`, means what it always means.
The vectors are those of `(srfi 160 f64)`: `f64vector`, `make-f64vector`, `f64vector-ref` and so on, whose elements are flonums.

Why not `f64vector-map`? However long the expression is, this is *one* loop, without a vector or a call for each step in between, and the C compiler can use the vector instructions of the processor for it.

## Examples

```scheme vectors.scm
(import (scheme base) (scheme inexact) (scheme write) (srfi 160 f64) (tower vectors))

(define (show x) (write x) (newline))
(define x (f64vector 1. 2. 3. 4.))
(define y (f64vector 10. 20. 30. 40.))

(show (each (x y) (+ (* 2. x) y)))       ; a new vector
(show (each (x) (if (< x 2.5) 0. x)))    ; an element can choose
(show (sum (x y) (* x y)))               ; the dot product
(show (sqrt (sum (x) (* x x))))          ; the length of x

(define (mean v) (/ (sum (v) v) (inexact (f64vector-length v))))
(define (variance v)
  (let ((m (mean v)))                    ; once, before the loop
    (/ (sum (v) (square (- v m))) (inexact (f64vector-length v)))))
(show (variance x))

(each! y (x y) (- y x))                  ; y itself changes: nothing is allocated
(show y)
```

```sh
$ tower run vectors.scm
#f64(12.0 24.0 36.0 48.0)
#f64(0.0 0.0 3.0 4.0)
300.0
5.477225575051661
1.25
#f64(9.0 18.0 27.0 36.0)
```

## Names for vectors

A vector without a name of its own gets one: write `(name expression)` in place of a name. The expression is evaluated once, before the loop. This also gives one vector two names, or takes a field of a record.

```scheme names.scm
(import (scheme base) (scheme write) (srfi 160 f64) (tower vectors))

(define-record-type particles (make-particles positions speeds) particles?
  (positions positions) (speeds speeds))

(define (move! p dt)
  (each! (positions p) ((x (positions p)) (v (speeds p))) (+ x (* dt v))))

(write (move! (make-particles (f64vector 0. 1.) (f64vector 2. -2.)) 0.5))
(newline)
```

```sh
$ tower run names.scm
#f64(1.0 0.0)
```

## Rules

- **At least one vector**, and all of the same length, `r` included. If not, it is an error before anything is stored.
- **`r` may be one of the vectors.** Each place is read before it is written, and no place depends on another one.
- **`e` of `each` and `each!` must give a flonum.** An exact number is an error: write `1.`, not `1`. `sum` takes exact numbers, too. The sum of empty vectors is `0.0`.
- **There is no index**, and no way to a neighbour. For these write a loop with `do`; it gets the same treatment by the compiler ([VERSUS-C](VERSUS-C.md#what-the-compiler-does)).
- **It is safe.** Lengths and types are tested once, before the rounds; a very long loop still lets other threads run. No declaration is needed.

```scheme lengths.scm
(import (scheme base) (scheme write) (srfi 160 f64) (tower vectors))
(define x (f64vector 1. 2.))
(define y (f64vector 1. 2. 3.))
(write (guard (e (#t (error-object-message e))) (sum (x y) (* x y))))
(newline)
```

```sh
$ tower run lengths.scm
"vectors of different lengths"
```

## The order of a sum

Sums of flonums depend on the order: each addition is rounded. `sum` promises none, so that 16 sums can be computed side by side and added at the end. The last digits can differ from those of a loop that adds one element after the other, and near the largest flonums
one order may overflow where the other does not. The same program gives the same digits each time, on every processor. If the usual order matters, write the loop with `do`; if a loop of your own may use any order, say `(declare (any-order))` ([HINTS](HINTS.md#any-order)).

## What is fast

Vector instructions are used if all that `e` does is among these: `+ - * /` on flonums, `sqrt`, `square`, comparisons, and `if` between values that are only computed. Then a second copy of the loop is compiled for AVX2, four flonums at a time, which is chosen when the program runs, if the processor has it and there
are 16 elements or more. The program still runs on every x86-64. There are no fused multiplications (FMA), so that all processors give the same digits.

`abs`, `min`, `max`, `floor` and functions like `exp` are correct, but computed one element at a time. For two flonums, `(if (< x y) x y)` does what `min` does, but for nan and the sign of zero, and is a vector instruction.

To see what became of a loop: in the C (`tower prog.scm -c`), functions marked `WIDE` are the copies for AVX2.

## How it is made

Fifty lines of `syntax-rules`, [lib/tower/vectors.sld](../lib/tower/vectors.sld), which write the loop that one would write by hand. All the work is done by passes that every loop goes through: src/counted.scm. So you can write forms of your own in the same way, for a product, a maximum, or two results at once.
