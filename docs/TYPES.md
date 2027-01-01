# Types over the whole program

src/improve.scm follows each path through a procedure and drops the tests that cannot fail. What it knows ends with the procedure: a parameter, the
result of a call, a captured or global variable and a field of a record could be anything. src/places.scm finds the types of these **places**.

## How

The type of a place is the join of the types of all that is ever stored there: `fix` with a range, `flo`, `pair`, a certain type of records and
so on, one step up from there `num` or `record`, and in the end `any`.

1. Suppose that nothing is stored anywhere, and that only `%main` runs.
2. Go through this code with improve.scm itself, which tells what it sees being stored and called. What tests have shown on the way there counts, too.
3. If the type of a place has changed, go again through all procedures that read it. Types only go up, ranges in few steps, so this ends.

At the end, what we supposed is what we found, for all code that can run. Then improve.scm goes through the program once more and uses it.
Procedures that were never reached are dropped, as all their calls were inlined, or nobody calls them; but not if there is host code in them, since
the C compiler has to say what is wrong with it.

What is stored counts at all times: nothing depends on an order. So threads, assignments, errors, and continuations that are
entered again change nothing.

**After something that does not return** (`raise`, `error`, `exit`, a failed test) nothing is known to follow, so `(if (not (pair? x)) (error ...))` proves
that `x` is a pair, everywhere after it. The code there is replaced by a trap that mentions the variables it
needed, so that they stay in the backtrace. Procedures of the program that never return are treated as if they did, for the same reason.

**Which procedure is it?** Where a type would be `closure`, we keep the labels of the procedures that the place may hold, four at most (src/facts.scm, `targets`). If there is
only one, its call is that of a known procedure, also through a field, a global that is assigned, or a captured variable: no test that it is a procedure, no number of arguments,
and the type of its result. That is 0-CFA (Shivers 1988) in a small form: the parameters of a procedure that is used as a value can still be anything. It
saves 3% of the instructions in ecraven's `conform`, 2% in `matrix`, 0 to 1% in five others: calls are cheaper. Small procedures found in this way are also inlined, in the last walk
([PIPELINE.md](PIPELINE.md), *Inlining where the facts have named the procedure*).

Parameters of a procedure that is used as a value stay unknown even if all of its callers are known. Doing better would gain almost nothing: with the types that these parameters would have if no unknown
caller existed (wrong in general, but a bound), `conform` executes as many instructions as before, and `matrix` 1.6% less.

## Which code we must see

All that can store something in the place. The unit is the program with its libraries (`define-library`), which are compiled together, also when Tower's own library is
compiled separately, as `tower prog.scm -o prog` does. That library knows no name of the program; it gets values:

With `--whole`, Tower's library is part of the program: its places have types, too, and a procedure of it that nobody can reach is dropped. (Until 29 December 2026 its places were `any` there as well.)

| | what happens |
|---|---|
| a procedure that is used as a value | its parameters are `any`; its result still counts |
| the descriptor of a record type that is used as a value, or a store into a record of unknown type | all fields of the type, or of all types, are `any` |
| names that others know: what a module defines, all definitions of a program with modules | `any` |
| a program that looks up variables by names that it computes: `eval`, `symbol-value` | the same |
| the REPL, `tower debug`, `tower record`, `tower explore` | nothing is looked for: code comes later, or someone changes variables |

## Kinds that nobody makes

`(write 'hello)` needs the printer, and the printer can print flonums, ratios, large integers, hash tables and whatever else there is. Why should a program contain that which makes none of these?
With `--whole` the search asks one more question: which **kinds of objects** can there be? The kinds are flonums, integers beyond fixnums, ratios, complex numbers, vectors of
doubles, and each type of records (src/kinds.scm).

1. Suppose that there are none.
2. An operation that makes one, a constant that is or contains one, and a call of the runtime that returns one add their kind, if the code can run. A constant that is the value of a global variable
   counts once some code reads the variable.
3. As long as nobody makes a flonum, `(flonum? x)` is false for all `x`, and what is behind it cannot run. When the kind appears, the procedures that have asked are looked at again.

So in this program, `(flonum? x)` is false, and the digits of flonums, with their tables of powers, are gone:

    (import (scheme base) (scheme write))
    (write 'hello)

Arithmetic that is not known to stay among fixnums can make a large integer, and `/` a ratio or a flonum; so `(write (* n n))` brings the printing of large integers with it, but not that of flonums.
Where no flonum exists, the sum of two numbers that may be anything is tested for fixnums and large integers only.

It matters that we begin with *nothing*: `exact->inexact` makes flonums, but is called by code that has met one, `r7:sqrt` or the printer of flonums themselves. If we began with *everything* and took away what has no maker,
they would keep each other.

The library must not hide what it stores. It changes fields of its own records by their numbers (`%record-word-cas!`), and the scheduler, in C, stores some fields of a thread (`stored-by-c` in src/places.scm): the first
version did not count these, and `mutex-lock!` waited for ever, as `(pair? (mutex-state m))` was "known" to be false.

It is not asked where code can come later or is not seen: `tower run`, the REPL, `eval`, the separately compiled library, modules, programs with host code, and all that exports names, such as the compiler itself.
Procedures in C that the program declares, and `load`, make everything exist.

The idea is that of D. F. Bacon and P. F. Sweeney, *Fast static analysis of C++ virtual function calls*, 1996 (rapid type analysis: a virtual call can only go to classes of which the program makes objects); here it is part of a search
that also follows types, so an object that would only be made behind a test that fails is not made.

## What else it is used for

- A field that holds nothing but flonums is a raw double in the record, if all code that reads or changes it knows the type:
  [FLONUMS.md](FLONUMS.md). One read of a field of a record of unknown type, anywhere in the program, and there are none.
- A loop without calls that computes with a parameter, captured variable, global or result that is a flonum gets it as a double, decoded once before the loop
  (`doubles-before-loops` in src/improve.scm).

## Why to believe it

- Whatever is said to be a flonum is proved again by src/ir-check.scm, in each compilation, since C code that takes something else for a
  double would compute nonsense: all arguments, results, captured variables and globals that are stored in such a place.
- With `TOWER_CHECK_TYPES` in the environment, the compiled program tests all types that places.scm claims where it reads them, and stops with `%claim` if
  one is wrong. The suites run with it; so do random programs with records in which one kind of store, once in a while, stores something else
  (`fuzz.py --records`); planted errors show that they notice (`planted.py`).

