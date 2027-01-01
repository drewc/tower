# Arrays: what we could build

A proposal of 26 December 2026, after the user's question about numpy, JAX, BLAS, LAPACK and array languages. Built so far: vectors of raw doubles
(`lib/srfi/160/f64.sld`, branch `types`) and the experiment below.

## What an experiment says

`bench/arrays`, on a busy machine (8 cores, load 15), least of several runs; numpy 2.4.6 with OpenBLAS 0.3.34. The low-level procedures were written by hand.

| | numpy | plain loop in Tower | low-level procedure | the same, `-O3 -march=native` |
|---|--:|--:|--:|--:|
| r = a\*b + 2.5\*c - a, 10 000 elements, µs | 26 | 34 | 14 | 5 |
| 1 000 000 elements, µs | 9186 | 2135 | 1321 | 1434 (memory is the limit) |
| product of 512 x 512, ms | 10.4 | 185 | 68 | 29 |
| the same with `dgemm`, one core, ms | | | 8.3 | |

- **Whole expressions beat numpy**, which makes an array for each intermediate result.
- **BLAS cannot be beaten by simple loops**, and calling it costs nothing: host code gets the address of the raw doubles (type `any`, HOST.md), and the
  collector does not move them during a call that does not let other threads run.
- **Our plain loops were 2 to 6 times slower than they need be.** Since 27 December, the compiler makes the tests of up to 1024 rounds at once
  (src/counted.scm), and gcc vectorizes the rest. The plain loops then need 7 us, 1.3 ms and 45 ms; with `-O3 -march=native` 4 us, 0.9 ms and 19 ms.

`examples/blas` wraps four routines of BLAS and LAPACK in an R7RS library of 46 lines: `dot`, `axpy!`, `matrix*`, `solve`. For 500 x 500 on one core, by turns
with numpy: product 8.7 and 8.5 ms, a system of equations 5.8 and 5.8 ms.

## So, in this order

1. **Counted loops as fast as low-level procedures**, for all programs: done for vectors of doubles. Next: loops that count down, or have an `if`,
   and sums: gcc may not change the order of additions of doubles, so a dot product is not
   vectorized, and 10,000 elements need 11 us. A program would have to say that any order will do, as numpy's sums and BLAS suppose.
2. **`(tower blas)` and `(tower lapack)`**: the calls themselves, about 30 to begin with, more made from their signatures by a macro. The names of the libraries
   differ between systems: that is a job for `project.scm`.
3. **An array type**: data, shape, offset, steps; slices, transposition and broadcasting copy nothing. SRFI 231 (Bradley Lucier) has thought this through
   for Scheme, down to lazy arrays; start from its names. Elements: f64, f32, integers, any value.
4. **Notation**, as macros that become one loop nest:

       (array ((i m) (j n)) (sum ((k l)) (* (A i k) (B k j))))       ; indices: Einstein; Tensor Comprehensions
       (each (+ (* a b) c))                                          ; whole arrays, one loop
       ((rank 1 mean) table)                                         ; each row: rank, from APL (Iverson) and J (Iverson, Hui)

   The compiler knows the expression, so it can choose the order of the loops, use BLAS where a product is one, and give parts to several processors.
5. **Derivatives**, as JAX has them: backward through such an expression, as a transformation of its source. Its loops have no side effects but one,
   which makes this much simpler than for all of Scheme.
6. GPUs: a back end of its own. Not now.

Futhark (Troels Henriksen and others) and Dex (Paszke and others, 2021) show how far fusion and index notation go in a compiler.

## Is SRFI 231 what we need?

27 December 2026, from reading the document (Bradley Lucier, 2022) and his implementation in Gambit (`lib/srfi/231/generalized-arrays.scm`, 5226 lines). Nothing was built or
measured. The need: something like numpy or JAX, very expressive, and as fast as plain loops over raw doubles. **It is a good base, and not the whole.**

**What fits**

- *Views without copying*: `array-extract`, `array-permute`, `array-reverse`, `array-sample`, `array-translate`, `array-curry`, `array-tile`, all cases of `specialized-array-share`: any
  affine map of indices. That is a start and one step for each axis, as in numpy. `specialized-array-reshape` copies only if it must, and says so.
- *Storage classes*: the body is any vector-like object, so f64vectors serve as they are; a class that an implementation lacks may be `#f`.
- *Lazy arrays*: `array-map` and `make-array` store nothing. Nested maps need no temporaries, by definition.
- *Bounds*: as views are affine, testing the corners once is enough for all elements. Overlap in `array-assign!` is undefined, which leaves us free.

**What does not**

- *No broadcasting*: `array-map` wants equal domains, and takes no scalars. *No elementwise arithmetic*: "this library does not", the document says, comparing itself with Racket's.
- *No reduction along an axis*: one combines `array-permute`, `array-curry`, `array-map` and `array-fold-left`, which makes a view for each row.
- *No linear algebra but `array-inner-product`*, whose result is lazy: each access computes a whole sum again. *No notation*.
- *Getters* take one argument for each index, so code for any dimension needs a case for each (Gambit's: up to 4 dimensions times 8 arrays for `array-map`), and lists beyond. Lower bounds
  other than 0 cost a subtraction for each axis, once before the loops.
- *Size*: 118 names, 26 of them for intervals and 29 for storage classes. numpy's users would miss `+` and find `interval-cartesian-product`.

**What its rules cost**

- *`call/cc`*: `array-copy` works as if through a list, so that a getter may be entered again. Gambit's really makes that list for a lazy array: a pair for each element, and a box or word for each
  double. `array-copy!` need not. We could skip the list where the compiler sees that the getter captures nothing.
- *Order*: lexicographical for `array-copy`, `array-assign!`, `array-for-each` and the folds. That forbids other loop orders if a getter has effects, and vectorized sums with `array-fold-left`.
  `array-reduce` may regroup, but not exchange, its operands: enough for several partial sums side by side.
- *Mutation*: `array-map` sees later changes of its arguments. So its result cannot be computed early or kept, unlike in JAX.
- *Errors*: `safe?` is `#f` at first, and a wrong index "is an error". Our getters would test the index all the same. A value that does not fit the class must be found when stored.

**What stands in the way of one vectorized loop nest**

| | who could remove it |
|---|---|
| dimension, class and steps are known only at run time | the library: one inner loop over the last axis, chosen once for f64 and step 1; other steps go through a small buffer |
| the getter is in a field of the array, so a call of it is unknown | macros, if maps are nested in the source; else the compiler would have to follow fields of a record just made |
| `array-map` with all its cases is larger than `specialize-limit` (80), so no version is made for a known procedure | the compiler: a mark for such procedures |
| (until 31 December 2026: src/counted.scm took only steps that are constants, and no `if` that depends on the elements) | done |
| effects in a getter fix the order | the compiler: "does this lambda only compute?" |

For an array in a variable, or from another procedure, neither macros nor inlining see the maps. Then the loop must be made where `array-map` is called, and work on pieces of rows. Notation has none
of these problems: a macro sees the whole expression.

**Verdict: our own small array type, with SRFI 231 as a library on top.** The type: body, class, start, and for each axis length and step; indices from 0; results are computed at once; arithmetic,
broadcasting, reductions along axes; the notation above as macros. What SRFI 231 calls a specialized array is this with lower bounds, so its views and names (`array-permute`, `array-extract`, `array-reverse`) can
be ours, and nothing is written twice. Lazy arrays, intervals, `call/cc` and order stay in the SRFI's library, where they cost others nothing.

| | lines of code, all guesses |
|---|--:|
| our type, views, broadcasting, elementwise operations and reductions | 400 |
| notation: `array`, `sum`, `each`, `rank` | 250 |
| in the compiler: steps, `if`, the mark, "only computes" | 100 |
| SRFI 231 on top, plain (its tests, 6954 lines under the MIT licence, would need adapting) | 1000 |
| *instead*, SRFI 231 as the array type: the same 1000, and 300 to 500 more for its fast paths, and then still broadcasting, axes and notation | 2000 |
| *instead*, only our own: the first three | 750 |

Start with the first three; the SRFI can wait until somebody needs it, as it changes nothing below it. None of this has to come before the benchmarks are won.
