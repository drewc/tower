# What each primitive must give, on every target

One table of cases for the primitives of `src/prims.scm` and the operations of the low level (`src/low.scm`): 0, -1, the largest fixnum, an index one too far,
-0., a nan, a flonum that needs a box, a wrong type, and what each gives, or which error. A new back end has something to pass on its first day.

    tests/targets/run.sh                    on C, WebAssembly (node), and C with the generational collector
    tests/part targets wasm                 one of them: c, wasm or generational; ENGINE="deno run -A" for another engine
    make check-targets                      the first two, part of `make check`; the third is in `make check-long`

| | |
|---|---|
| `cases.py` | reads the table, has the operands, writes the program, compares what it prints; `--forgotten` proves that no primitive is missing, and that each that tests something was seen to fail; `--arrived`, that the compiler has not replaced them all before a back end sees them |
| `table.py` | the table, and at its end the primitives that are not in it, with the reason |
| `words.py` | the part on words and memory, for targets that have these |
| `harness.scm` | what runs the cases and prints results, as the bits of flonums. It knows no answers |

The answers are computed in Python, from [LANGUAGE.md](../../docs/LANGUAGE.md), [LOWLEVEL.md](../../docs/LOWLEVEL.md) and `src/checks.scm`, with exact integers and the
doubles of the machine. They must never come from what a back end prints: if a case fails, find out who is right.

## Forms

The compiler folds constants, specializes, and keeps flonums in registers. So the cases run in several forms: operands that it cannot know, read from data; a flonum as a word, and as
a double; a test as a value, and as the condition of a branch, also negated (which is not the opposite test: nans). Arithmetic also with the types known. For what programs write, there are
blocks with one operand, or both, as constants in the code. Arithmetic and some others also run in a direct function (DIRECT.md).
If a form gives something else than the first, that is printed behind it: `is #t | branch if not: #f`.

## A case more, or a new primitive

    each("%fxnegate", "value", negation, pairs([-1], INTEGERS))       # operation, kind, what it must give, the operands

A new line in `src/prims.scm` makes the test fail until the table has it, or `excused` says why not.

## Another target

    cases.py fixnum-bits=54 words=no --program cases.scm        then compile it, run it, and
    cases.py fixnum-bits=54 words=no --check output

Cases depend on properties of the target, never on its name. `fixnum-bits` changes the operands (the largest fixnum and its neighbours) and the answers (overflow; `wrap+` is
modulo 2^`fixnum-bits`, which LANGUAGE.md says only for 61). `words=no` leaves out the low level, the digits of large integers, and `symbol-hash`, whose 60 bits need not fit.

## What has no answer, so no case

`quotient` and `remainder` of the low level for -2^63 by -1, and by 0; `count-leading-zeros` of 0; `double->word` of what does not fit; which nan it is.
