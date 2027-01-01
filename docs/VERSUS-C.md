# Tower against C

Twelve small programs, each in Tower and in C: `bench/versus-c/`. The Tower programs are written to be short and clear, the C programs as a good C programmer would write them without tricks. Both do the same with the same algorithm, and
print the same, which is checked. (chain prints fewer digits than it has, as the last ones depend on the order of a sum.) All are safe Tower: every index, type and overflow is tested, no `(declare (not safe))` anywhere.

    bench/versus-c/run.py                    # all, about a minute; or: run.py sieve chain --runs 15

| ms | C -O2 | C -O3 native | Tower | to -O2 | to -O3 |
|---|--:|--:|--:|--:|--:|
| chain | 88 | 82 | 33 | 0.37 | 0.40 |
| cores | 75 | 83 | 153 | 2.04 | 1.85 |
| generic | 77 | 77 | 86 | 1.12 | 1.12 |
| mandelbrot | 41 | 40 | 41 | 1.00 | 1.02 |
| matmul | 23 | 16 | 18 | 0.78 | 1.10 |
| nbody | 37 | 36 | 54 | 1.46 | 1.51 |
| numbers | 74 | 73 | 104 | 1.42 | 1.42 |
| quicksort | 100 | 117 | 119 | 1.18 | 1.02 |
| sieve | 25 | 26 | 29 | 1.16 | 1.10 |
| stencil | 37 | 28 | 36 | 0.96 | 1.29 |
| table | 22 | 23 | 33 | 1.47 | 1.47 |
| trees | 147 | 147 | 31 | 0.21 | 0.21 |
| geometric mean | | | | 0.95 | 0.99 |

Milliseconds of processor time (`cores`: of a clock on the wall), the least of 15 runs by turns; below 1 we are faster. AMD Ryzen 7 PRO 6850U, gcc 16.2, 31 December 2026; the machine was busy with other work (load 7 of 16 threads), and single runs varied by half.

- **Flags.** C: `gcc -O2`, and `gcc -O3 -march=native`, which only runs on processors like this one. Ours: what `tower prog.scm -o prog` does, `gcc -O3` for the program and `-O2` for the library, for any x86-64. Both C programs also have `-ffp-contract=off`:
  else `-march=native` rounds a product and a sum together, and the results differ.
- **Without trees and chain**, whose wins have reasons of their own (below), the geometric mean of the other ten is 1.22 times `-O2`. Three of these ten are as fast as `-O2` or faster: matmul, stencil and mandelbrot.
- **Before the work described here**, the same programs but chain, which needs the new library, measured by turns with the new compiler: 1.25 in the geometric mean, now 1.06. Sieve 2.7, now 1.2; table 2.2, now 1.5; stencil 1.28, now 0.98; matmul 1.18, now 0.81; cores 2.2, now 1.8.
  The others changed by less than the noise, which is large: generic was 1.03 before and 1.41 after in that run, 1.19 and 1.24 in the next, and executes exactly the same instructions with both compilers.

## Where a win is not one of the compiler alone

- **trees** is allocation: `malloc` and `free` for each node in C, a pointer that moves on in Tower, and a collector that only copies what lives. A C programmer who cared would write an arena: about 10 ms, a third of our time (measured with a changed copy of trees.c).
- **chain** has `(sum (x y) (* x y))`, which allows any order. C may not change the order, and so cannot use vectors for the sum. With `-O3 -march=native -ffast-math` C needs 25 ms, less than our 33.
  That flag is for the whole file, and also says that there is no nan.
- **generic**: `(declare (inlining-limit 1000))` makes a version of the sort for each order, as a template of C++ would be. The C program calls a function by its pointer, as `qsort` does.
- **matmul**, **stencil**: vectors of 256 bits against the 128 of `-O2`. With `-march=native` C has them, too, and is a little faster: it needs no tests before the loops.

## Losses

- **nbody** (1.46; since then `attract!` is a leaf, see the end of this page): the types of both records are tested in each call. C has the bodies in one array, not behind pointers.
- **numbers** (1.42): each digit is `(+ (* 10 n) digit)`, with two tests for overflow, and one whether another thread wants to run. C would give a wrong sum of large numbers; ours is right for any.
- **table** (1.47): the elements of a vector can be anything, so `(+ (vector-ref counts i) 1)` tests that it is a fixnum, and keeps a way to larger numbers, which is why `count!` is a call with a frame.
- **quicksort** (1.18): the elements are tested to be fixnums in each comparison.
- **cores** (2.0): overflow is tested three times in each round. On one thread alone it is about 1.3; with 16 threads on 8 cores, two share one, and the tests cost more.

## Hints that these programs use

Few were needed. A program without any gets everything under "What the compiler does".

| hint | says | if it is wrong |
|---|---|---|
| `(declare (fixnum))` in cores | numbers here are small | an error, "not both fixnums": never a wrong number |
| `(sum (x y) e)`, or `(declare (any-order))` in a loop of one's own | the last digits of this sum do not matter | other last digits; and near the largest doubles, an infinity or nan where the usual order gives a number, or the other way round |
| `(declare (inlining-limit n))` before a definition | a version for each known argument is worth the space | the program is larger |
| `(each! r (x y) e)`, `(each (x y) e)` | one loop over whole vectors | an error if the lengths differ |

The first and third were there ([HINTS.md](HINTS.md)); `any-order` and `(tower vectors)` ([VECTORS.md](VECTORS.md)) are new. We tried `(declare (fixnum))` in numbers and table: about 10% less, not enough to give up large numbers.
What we did not need: a promise that two vectors are not the same. Vectors are whole objects, so two of them are the same or have nothing in common, and gcc's own test before the loop is cheap.

## What the compiler does

**Counted loops** (src/counted.scm). For up to 1024 rounds at a time, what each round would test is tested once before: the types of vectors, both ends of each index, that counters stay fixnums. If anything does not hold, the loop as it is runs, with all tests and all errors.
In between, other threads can run. That was there; new are:

- *An element chooses*: `(if (< x least) x least)`, `(if (vector-ref v i) (+ k 1) k)`. If both ways only compute, both are computed, and `c ? a : b` takes one: no jump, so gcc can make vectors. What only one way reads is tested as if both did.
- *Numbers that grow by little*: sums of bytes, or how often something was found. That 1024 rounds cannot leave the fixnums is one test before the loop.
- *Steps by a variable*: `(do ((k (* p p) (+ k p))) ...)`. That p is greater than 0 is tested before.
- *Indices of bytes* are also there as numbers of C. gcc did not see that bytes at `k >> 2` follow each other.
- *Vectors of 256 bits*: where gcc can make vectors, the rounds are also a function compiled for AVX2, called if the processor has it and there are 16 rounds or more. The program still runs on every x86-64. Without fused multiplications, so that all processors give the same results.
- *Sums in any order*: 16 side by side, which gcc turns into four vectors.

**Known values** (src/improve.scm, src/facts.scm, src/thread.scm):

- *Jump threading*: `(digit? (byte i))`, where `byte` gives 32 at the end of the text. That way no longer goes through the test for digits. More than the jump is saved: behind the test it is known now that i is not at the end, so i stays a small number.
- *Remainders in loops*: with `(loop (remainder (* x 16807) 2147483647))`, x is less than 2147483647, so the product is a fixnum, and so on.
- `eqv?` and `equal?` with a fixnum, symbol, character or boolean are `eq?`.
- *Powers of 2*: `(remainder n 8)` of what is not negative is a mask, `(quotient n 2)` a shift, also of any n after `(even? n)`.

None of these knows about a program here. The twelve programs of bench/real execute between 1.2% fewer and 0.05% more instructions than before; of the 16 small ones, sieve 69% fewer, sha256 1% fewer, word-count 0.8% more, as the tests before a loop over six letters cost more than they save; the others as before.

## What is left

- Doubles as arguments and results are there since 31 December (DIRECT.md). For nbody that was less than expected: what helped was that `attract!` has become a leaf (169 to 141 ms, C 99, on a busy machine; the table above is older).
  The rest is in the types of the records, tested in each call, and the pointers.
- A loop with an exit that depends on an element (a search) is still tested in each round. It was tried once: most such loops end after a few rounds, and the tests before them were in vain.
- Vectors of fixnums, `(srfi 160 s64)` or so: general vectors are written with atomic stores, for other threads, and gcc makes no vectors of these.
- AVX-512, and ARM, whose usual vectors have 128 bits: there the plain rounds are all there is.
