# Exact numbers of any size

**Language: core**, where these numbers are an option. Scheme programs always have them, without `(exact-numbers)`, by the same code: [which language?](LANGUAGES.md)

Fixnums have 61 bits, and overflow is an error, never a wrong answer. A file, program or module, that starts with

    (exact-numbers)

gets more: where a fixnum would overflow, computation goes on with an integer of any size, and `/` on integers gives
an exact ratio.

    (exact-numbers)
    (define (fact n) (if (= n 0) 1 (* n (fact (- n 1)))))
    (print (fact 25) " " (/ (fact 20) (fact 22)) " " (+ 1/3 1/6))      ; 15511210043330985984000000 1/462 1/2

Programs without this form are compiled to the same C as before. R7RS programs, which must have such numbers, use the
same library.

## Which numbers does a program have?

There are three worlds. Which one a text is in, its file says:

| | core | core, `(exact-numbers)` | R7RS |
|---|---|---|---|
| chosen by | nothing | this form, first in the file | an `(import ...)`, or `--r7rs` |
| holds for | the file, program or module | the file, program or module | the whole program |
| `(* 10000000000 1000000000)` | error: fixnum overflow | 10000000000000000000 | 10000000000000000000 |
| `(/ 1 3)` | 0.3333333333333333 | 1/3 | 1/3 |
| `(quote 1/3)` | a symbol | a number | a number |
| in the REPL | as it starts | after typing the form, for what is typed from then on | `tower --r7rs` |
| executable, fib | 457 KB | 859 KB | 1179 KB |
| compiling it, processor time | 9 s | 18 s | 28 s |
| running fib, relative | 1 | 1.0 | 1.9 |
| running a loop with flonums, relative | 1 | 1.0 | 1.0 |

The last lines: `(fib 38)` and bench/mandelbrot, the same text in the three worlds, on a busy machine; minimum of 5 runs for
fib, median of 8 for the loop. Other programs with flonums take 0.8 to 1.6 times as long with exact numbers as in the core:
[FLONUM-LOOPS.md](FLONUM-LOOPS.md).

In the REPL, definitions made before the form keep their arithmetic until they are typed again.

## Where it belongs

**The core language keeps its fixnums; the rest is an option of a file.** That is what is implemented, and what we
recommend. The reasons against giving it to every program:

- *Size.* Any `+` could need the whole library, so every program would contain it: 360 KB of machine code, as much as
  all of a small program now. This would hold for the compiler, too, and for the seed: it would need large integers in C.
- *Types.* Now "the sum of two fixnums is a fixnum, or an error", and one test tells all about the numbers in a loop.
  If the sum can be something else, each result has to be tested again.
- *Code.* An error needs no code after it. A call that returns needs a segment to return to, for each operation. In
  bench/ the library adds 20 500 lines of C to each program; the programs proper grow by up to 3300, but nbody, all
  formulas, by 7200, and sha256 by 7600.
- Hashing, checksums and the compiler itself want words, not integers. They use `wrap+` and friends, which stay as
  they are, in all programs.

What the other choices would change:

- **For everybody**: `(exact-numbers)` becomes the default, and a form `(fixnums-only)` gives what we have now; the
  compiler, and perhaps bench/, would use it. In the code, only the default of `%exact-syntax?` for a new file changes
  (`start-unit!` in `src/modules.scm`, and the main program). All programs would have the costs above, and those measured below.
- **Only in R7RS programs**: remove `src/exact.scm` but for the hooks, and the form (`src/arithmetic.scm` stays). `lib/exact.scm` stays, as R7RS needs it.

The form must come first because it changes how the rest is read: without it, `1/3` is a symbol.

### Modules

Each file chooses for its own arithmetic: that of the text written in it, also where another module inlines it. Any file can
keep, compare, print and pass on any object. So a program with fixnums can use a module that computes with large integers; if
it adds 1 to such an integer itself, that is an error. *Rejected*: the main program decides for all. Then a module would be
compiled twice, and its author could not know what `+` does.

- The library is the one with exact numbers if any file of the program wants them. `tower` compiles two
  libraries, each when first needed, and links the smaller one if it can.
- What is *read* at run time by `read` is up to the main program; `string->number` belongs to the file, like `+`.
- An exported integer that is no fixnum, or a ratio, stays one object, found through its variable. Fixnums are
  copied, and folded with others: if that overflows, by the rule of the file where the `+` is.
- Macros compute with the core's numbers while they run, everywhere. Constants in their expansions can be of any size.

## How it works

`lib/exact.scm` defines a procedure `exact:x` for each name `x` with another meaning: `exact:+`, `exact:quotient`,
`exact:sqrt`... After the program is expanded, `src/exact.scm` replaces the global names, unless the program defines
them itself. `(+ a b)` becomes

    (if (%sum-fits? a b) (%wrap+ a b)          ; both are fixnums, and so is the sum
        (if (and (flonum? a) (flonum? b)) (+ a b)
            (%exact+ a b)))

The existing passes do the rest: a test whose outcome is known from the types disappears. After `%sum-fits?` both
are known to be fixnums.

The library's own procedures (`length`, `vector-ref`...) go on using fixnums. A few of them meet the new objects:
printing, `eqv?`, hashing, reading, `describe`. For these the core has procedures that know nothing, such as
`(%same-number? a b)`, always `#f`; in an exact program `exact:%same-number?` takes its place. So the core pays nothing,
and does not refer to the numbers. Code compiled separately calls these hooks and never inlines them, since it does not
know which library it will be linked to. That is the only cost for modules without exact numbers: a call when `eqv?`
compares two objects that are not identical.

The compiler contains the exact library, for `tower run` and the REPL. There, evaluating `(exact-numbers)` switches it
on for what is typed from then on.

**Less code after rare calls** (`src/backend-c.scm`). After a call the program continues in another segment, which
contained all that follows in the procedure: for n operations in a row, n segments with n, n - 1, n - 2... operations.
Now a segment reached only by returning from exact arithmetic does its own operation, and then jumps. That took 7200 of
14200 additional lines from nbody. It holds for R7RS programs as well.

## Representation

| kind | object | fields |
|---|---|---|
| 18, 19 | integer that is no fixnum: positive, negative | digits of the absolute value in base 2^60, the least significant first |
| 7 | ratio | `[numerator][denominator]`, reduced, the denominator at least 2 |

Every number has one representation: no digit is 0 at the top, and what fits in a fixnum is a fixnum. Digits are stored
as fixnums. That costs 3 bits of 64, and in exchange all of the arithmetic is written in Tower; reading a digit is
reading a word. Kinds from 16 on are not scanned by the collector. What the loops do with them in between, on words, is their business.

Sign and magnitude, rather than two's complement, since multiplication and division, where the time goes, want
magnitudes. The bitwise operations convert, with carries, in the same pass that computes the result.

*Rejected*: 64-bit digits (every look at a digit would need a low-level procedure, also where it does not matter how long that takes: it
would save 6% of the digits, 12% of the products); 30-bit digits (four times as many products); lists of digits, as before in R7RS programs.

### Loops on words

The inner loops are [low-level procedures](LOWLEVEL.md), in `lib/digit-loops.scm`: one step for everybody else, without frames. For numbers of 2
to 10 digits this matters more than the algorithm: a sum used to be nine calls of ordinary procedures, some with seven arguments, around a loop of some
ns; now `%integer+` tests what it has, takes space, and calls one or two C functions, and so do products and divisions. Steps are kept below some
10 µs: longer loops are divided by an ordinary procedure around them.

A digit d is the word 8 d in memory, and nothing is shifted to compute with it. 8 a times 2 b is 16 a b: so the *high word* of the product is the carry, and
the low one, shifted by one bit and without its last three, is the digit to store. One product costs 1.2 ns with a row
at a time. Rows of four digits need one carry, one load and one store for four products (0.85 ns each); two rows are used for what is left.

Division by hand looks at the first two digits of the divisor as they would be if it had been shifted to have its highest bit set, and
so at three of the dividend, but shifts neither. The quotient is written where the dividend becomes 0. `quotient` and `remainder` then copy the
part they need, and no pair is made for both.

`%new-digits` takes space for digits without clearing it (`%make-digits` clears it); with CHECK_HEAP there is rubbish in it.
`%sum-fits?`, `%difference-fits?`, `%product-fits?` tell if both operands are fixnums and the result is one, too.

## Algorithms

`lib/digits.scm`: natural numbers as ranges of digits, without any check. `lib/integers.scm`: signed integers.
`lib/exact.scm`: ratios, flonums, and the names. Thresholds are in digits, measured by `tests/numbers/tune.scm`.

- **Multiplication**: by hand, four digits at a time; from 48 (squares: 64) Karatsuba; from 700 transforms (`lib/digit-transforms.scm`). These are
  number-theoretic: modulo three primes of 58 bits, with Shoup's multiplication and Harvey's lazy reduction, sizes
  2^k and 3 2^(k-1), and the Chinese remainder theorem at the end. As a word has room for 64 times the prime, the way there reduces
  nothing at all up to 2048 digits, and the way back one of four numbers. They are exact: no rounding error to be
  analysed, as there would be with flonums. The primes have roots of unity of order 2^40, so no number that fits in
  memory is too large. Toom-3 was not written: it would only serve between some 200 and 700 digits, and win little there.
- **Division**: by a digit, with its inverse (Möller and Granlund); by hand; above some 2500 products recursive, down to 50 digits (Burnikel and Ziegler);
  from 4000 with an inverse found by Newton's method, or from 1000 if the divisor is used many times.
- **Text**: divide by 10^(18 2^k), whose inverses are computed once; up to 10 digits, 18 decimal digits at a time.
  Reading is the same the other way round, from 40 digits on. In radix 2, 4, 8, 16 and 32 a digit is a whole number of characters.
- **gcd**: Lehmer's, with cofactors of 30 bits. It is quadratic. Of two fixnums: Stein's, with shifts and differences.
- **Square root**: Zimmermann's, one division of half the size; up to 120 bits by the root of a flonum and one step of Newton's method. **Powers**: squaring, with factors 2 taken out before.
- **Modular powers** (`expt-mod`): windows of up to 5 bits, with Montgomery's reduction if the modulus is odd and
  below 150 digits; otherwise division by a prepared divisor. *They are not for secrets*: time depends on the data.
- **Ratios**: sums and products with the small divisors of Knuth, 4.5.1.
- **To flonums** all conversions are correctly rounded, also to subnormal numbers. Comparisons of an exact number with a flonum
  are exact, so `=` stays transitive. An integer up to 2^53 is compared as a flonum, since it is one: 93 instructions
  with the call, where making the other one an exact number first took 900 to 2500.

## What programs see

The names of LIBRARY.md with the meaning that R7RS gives them: `quotient` takes integers of any size, `sqrt` of a
square is exact, `inexact->exact` gives a ratio, `max` with a flonum is a flonum. And new ones:

    exact inexact exact? inexact? rational? exact-integer?      numerator denominator rationalize
    lcm square floor-quotient                exact-integer-sqrt (n) -> (s . n - s^2)
    expt-mod (a n m)                         asin acos finite?
    bitwise-not arithmetic-shift (n s)       integer-length bit-count bit-set? (i n)       in two's complement, of any length

- `wrap+ wrap- wrap* shift-left shift-right` remain operations on words, and `fixnum?` tells what is one.
- Lengths and indices are fixnums. An index that is not one is an error, like any bad index.
- `string->number` and the reader know `1/3`, and `string->number` also `#e1.5` and `#xff`.
- `expt` with an exponent beyond the fixnums is an error, except for the bases 0, 1 and -1.

## Flonum functions

`exp log sin cos tan asin acos atan expt sqrt` give the flonum next to the true value (lib/elementary.scm; no libm, so that
WebAssembly computes the same). A value is computed as a sum of two flonums with an error of some 2^-68, and rounded once;
only a value closer than that to the middle between two flonums can get the other one, and we know of one in 100000 random
arguments. `log` and `sqrt` of an exact number are rounded from that number, not from the flonum next to it.
`expt` with a fixnum as exponent uses all its bits, also above 2^53.

This needs each product to be rounded by itself. A C compiler may fuse it with a sum (`-march=native`, `-ffp-contract=fast`,
or any gcc for ARM), so the low-level procedures of the library hide their products from it (`ROUNDED` in runtime/c/vm.h),
whatever `CFLAGS` says. The code of programs is not touched: there gcc may fuse, and a loop over flonums gains from it.

## Tests

`tests/numbers/elementary.scm` has some thousand arguments, hard ones and random ones, with the correctly rounded results.
`tests/numbers/elementary.py` computes them and the tables of lib/elementary.scm from integers, and the bounds that its comments state;
`make check` compares. In `make check-long` the program runs a second time, with fused multiply-add allowed.

`tests/numbers/run.sh`, part of `make check` (what takes minutes: of `make check-long`). `compare.py` asks for some 41000 results on random numbers and compares them
with Python's integers and fractions: sizes around each threshold, values around powers of 2 and 2^60, digits like 2^60 - 1 and
2^59, dividends next to a multiple of the divisor, long runs of zeros and ones, conversions half way between two flonums. An R7RS program answers the same questions, but for those about
bits. `numbers.scm` tests what is described above, and laws of arithmetic, on many threads at once. The first and the last also with
collections all the time, and the last with sanitizers. `run.sh -f` takes more numbers, and divides some of 30000 digits.

## Measurements

On a Ryzen 7 PRO 6850U, always with much else running (load 20 to 50): differences below some 20 % mean nothing here.
Minimum of several runs, interleaved.

**Files without the form** pay nothing. The C of the 17 programs in bench/ is the same as before, but for numbers of
lines and variables. Before the last merge, seven of
them were run step by step: the same number of instructions, to the last one. The executable is larger by at most 1 KB,
two procedures of the runtime.

**The programs of bench/ with the form**, though none needs it; processor time relative to that without:

| | |
|---|---|
| fib 1.0, nqueens 1.0, binary-trees 1.0, word-count 0.9, quicksort 1.1, sieve 1.1 | fixnums |
| ack 1.6 | fixnums; it has the same direct function, but GCC makes less of it. Not examined |
| sha256 2.6 | bitwise operations. Not examined |
| fannkuch 1.2, list-ops 1.1, closures 1.0, bytecode 1.0 | fixnums; measured before direct functions (DIRECT.md) |
| nbody 0.8, matmul 1.6, spectral-norm 1.1, mandelbrot 1.0 | flonums; measured later, see [FLONUM-LOOPS.md](FLONUM-LOOPS.md) |

The executable is about twice as large (fib: 457 KB, then 859), compiling takes 1.7 to 2.2 times the processor time, and some
100 000 instructions more run at the start. With `tower -s`, a program is compiled in 0.6 s, as the library is compiled once.

**Small sizes**, ns for one operation in an R7RS program, with the loop around it; the least of 5 to 9 runs by turns, at a load of 12 (2 digits: 30, so all
systems take about twice as long as alone). *Before* is the version with loops in ordinary code:

| | digits | before | now | Gambit | Chez |
|---|--:|--:|--:|--:|--:|
| a + b | 2 | 77 | 57 | 143 | 77 |
|  | 10 | 57 | 34 | 89 | 55 |
|  | 100 | 232 | 112 | 242 | 313 |
| a b | 2 | 106 | 71 | 176 | 122 |
|  | 10 | 262 | 184 | 588 | 540 |
|  | 100 | 13.6 µs | 8955 | 41.7 µs | 49.8 µs |
| quotient, 2n by n | 2 | 434 | 145 | 699 | 194 |
|  | 10 | 799 | 434 | 1853 | 750 |
|  | 100 | 28.4 µs | 17.5 µs | 101.5 µs | 62.1 µs |
| modulo, 2n by n | 2 | 441 | 130 | 592 | 220 |
|  | 10 | 789 | 427 | 1812 | 787 |
|  | 100 | 27.5 µs | 17.7 µs | 99.3 µs | 62.4 µs |
| quotient by a fixnum | 2 | 246 | 54 | 184 | 66 |
|  | 10 | 200 | 89 | 276 | 124 |
|  | 100 | 1020 | 870 | 1735 | 1314 |
| gcd | 2 | 801 | 306 | 1603 | 1346 |
|  | 10 | 4040 | 4086 | 48.0 µs | 27.4 µs |
|  | 100 | 117.7 µs | 108.9 µs | 1344.7 µs | 2969.5 µs |
| exact-integer-sqrt | 2 | 946 | 129 | 853 | 591 |
|  | 10 | 2410 | 1143 | 3394 | 1696 |
|  | 100 | 11.8 µs | 6305 | 21.6 µs | 18.9 µs |
| number->string | 2 | 1184 | 305 | 1699 | 2062 |
|  | 10 | 2516 | 1012 | 5335 | 4489 |
|  | 100 | 42.0 µs | 21.1 µs | 107.6 µs | 101.7 µs |
| string->number | 2 | 1875 | 871 | 986 | 2900 |
|  | 10 | 4765 | 2062 | 2638 | 15.2 µs |
|  | 100 | 56.6 µs | 26.5 µs | 50.2 µs | 961.4 µs |
| a a modulo b | 2 | 624 | 179 | 855 | 370 |
|  | 10 | 1113 | 552 | 2331 | 1385 |
|  | 100 | 37.8 µs | 24.4 µs | 133.3 µs | 114.2 µs |

**Large numbers**, milliseconds (`tests/numbers/bench/`), measured before the loops on words:

| | Tower | Python 3.14 | Gambit | GMP, from C |
|---|--:|--:|--:|--:|
| 20000!, one factor after the other | 173 | 131 | 201 | 44 |
| 100000!, by halves | 86 | 256 | 157 | 27 |
| to decimal, 456574 digits | 193 | 266 | 369 | 44 |
| and back | 102 | 272 | 90 | 22 |
| fibonacci(10 million) | 314 | 3295 | 258 | 105 |
| to decimal, 2 million digits | 1223 | | 1433 | 370 |
| 3000 digits of pi, one by one | 525 | 320 | 532 | 76 |
| ten powers modulo 2048 bits | 153 | 311 | 878 | 44 |
| three powers modulo 4096 bits | 253 | 700 | 1822 | 97 |

In Gambit, the modular power is a loop in the test, with `modulo`. Python was not asked for 2 million decimal digits.

## Open

- gcd of huge numbers (half-gcd): ratios with more than some 10000 digits are slow.
- Products and divisions run to the end on one processor. They let other threads run in between, as all loops do.
- Printing computes the transforms of the powers and their inverses again for each division. Keeping them should
  save about a third of the time for huge numbers: a guess.
- The seed does not know large integers. A program that needs them is not run by it.
