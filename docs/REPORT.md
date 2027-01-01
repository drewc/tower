---
title: "Tower: where we are"
subtitle: "Report for the owner"
date: "25 December 2026, afternoon"
---

## In short

Tower is a self-hosting Scheme compiler that writes readable C. It started on 24 December at 02:29; since then there have been about 1450 commits. It has 13,900 lines of compiler, 10,900 of library and 7,400 of C runtime.

- **On ecraven's benchmarks we are the fastest of the four systems we measured**, ahead of Chez, Gambit and Bigloo: 1.09 times the fastest system on average, Chez 1.68.
- **On 12 larger programs we are the fastest as well.** We need 0.80 of the time of the faster of Chez and Gambit. On the morning of the 25th we were about level with Chez.
- **Continuations got much cheaper.** Leaving a loop early with `call/cc` takes less than a quarter of the instructions it takes in Chez, and a `guard` that catches nothing 40%.
- **Everything is in `main`**, and passed the full check.

## How fast are we?

### ecraven's benchmarks

Measured on the afternoon of the 25th on a quiet machine, one processor, without start-up time. For each program we divide a system's time by that of the fastest system, then take the mean. 1.00 would mean "the fastest everywhere".

| System | Mean ratio to the fastest | Fastest in | Programs right |
|:---|---:|---:|---:|
| **Tower** | **1.09** | 34 | 56 |
| Chez 10.4.1 | 1.68 | 9 | 57 |
| Gambit 4.9.7-86 | 1.81 | 4 | 55 |
| Bigloo | 1.98 | 10 | 51 |

- Over the 49 programs that all four get right, the means are 1.09, 1.72, 1.79 and 1.93.
- Many programs are short here. Where the fastest system needs at least 0.05 s, 44 programs, the means are 1.12, 1.42, 1.54 and 1.68. That is the more careful comparison.
- This morning we had 1.23, over the 53 programs that were right both times. About 15% of the time is gone since then; the rest of the difference in seconds is the quieter machine, which helped the others as well.
- We are furthest behind in parsing (2.15), mbrotZ (1.82, complex numbers), conform (1.67), quicksort (1.61) and graphs (1.50). `earley` does not fit into the 1200 MB that we allowed ourselves and Gambit.

### Twelve real programs

These are programs of the size and kind that people write. CPU seconds, the least of 5 runs, the systems by turns on a quiet machine. The last column divides our time by that of the faster of the other two.

| Program | Tower | Gambit | Chez | Ratio |
|:---|---:|---:|---:|---:|
| diff | **0.24** | 0.29 | 0.21 | 1.15 |
| rsa | **0.27** | 0.45 | 0.25 | 1.06 |
| markdown | **0.28** | 0.70 | 0.32 | 0.88 |
| pratt | **0.34** | 0.86 | 0.38 | 0.88 |
| events | **0.20** | 0.36 | 0.24 | 0.86 |
| minilang | **0.32** | 0.59 | 0.38 | 0.84 |
| squeeze | **0.18** | 0.68 | 0.22 | 0.79 |
| json | **0.21** | 0.65 | 0.28 | 0.76 |
| query | **0.25** | 0.53 | 0.33 | 0.76 |
| infer | **0.25** | 0.63 | 0.34 | 0.75 |
| kdtree | **0.20** | 0.29 | 0.27 | 0.73 |
| sheet | **0.14** | 0.61 | 0.34 | 0.41 |

On average we need **0.80 of the time of the faster of the other two**, and 0.44 of the time of Gambit. Chez is ahead in 2 of the 12. Without `sheet`, where we win by most, the average is 0.85.

The first version of this report said 1.31, for a slightly older version and measured on a busier machine. Measured again by turns with the current one, the version of that morning was already about level with Chez.

What to keep in mind:

- We looked at where these programs spend their time, and that is how we found what to improve: short strings, ports, string tables, inlining. The changes are in the library and the compiler and help any program. No program was changed for this, and nothing recognizes them. But they are no longer programs that nobody has looked at.
- Chez runs at `optimize-level` 2 with its own hash tables, Gambit with the declarations of ecraven's benchmarks. Procedures of SRFI 1 that they lack come from us, written as in our library.

### 29% fewer instructions in one day

Instructions of the real programs, in percent less than in `main` on the morning of the 25th: 53,861 million together then, 44,308 at noon, 38,274 now.

| Program | Noon | Now | Program | Noon | Now |
|:---|---:|---:|:---|---:|---:|
| markdown | 32 | 39 | json | 19 | 25 |
| pratt | 15 | 39 | squeeze | 7 | 24 |
| query | 27 | 37 | minilang | 1 | 19 |
| sheet | 22 | 34 | diff | 12 | 18 |
| kdtree | 12 | 32 | events | 6 | 11 |
| infer | 15 | 25 | rsa | 0 | 2 |

Noon: short strings and printing. Afternoon: better inlining, ports, string tables, comparisons of three numbers in line, fewer tests for space, cheaper returns.

## Continuations

You asked for calls and continuations first. We compared 23 kinds of control flow with Chez and Gambit, in instructions:

| | Before | Now | Chez | Gambit |
|:---|---:|---:|---:|---:|
| Leave a loop early with `call/cc` | 420 | **120** | 552 | 643 |
| The same loop, never left early | 415 | **158** | 585 | 570 |
| Leave through `dynamic-wind` | 886 | **378** | 556 | 1135 |
| Capture a continuation | 246 | **162** | 216 | 396 |
| Call a captured continuation | 291 | **208** | 216 | 505 |
| `guard`, nothing raised | 432 | **214** | 546 | 485 |
| `guard`, something raised and caught | – | **484** | 1362 | 671 |
| Generator of 8 values | 6378 | **4702** | 4146 | 10203 |

We need fewer instructions than Gambit in all 23, and fewer than Chez in 18. Chez is ahead in generators (by 12%), in exits through a procedure that the compiler does not know (12%), in captures at each level of a recursion (4%), and in plain loops written by hand.

If a continuation is only used to leave the procedure in which it was made, the compiler makes a jump of it and no continuation exists. This happens ahead of time, in ordinary R7RS programs, without hints. A kept continuation is now one object instead of three.

A `guard` no longer makes a continuation either: it marks its place on the stack, and an exception cuts the stack there.

**Calls.** A call with its return takes 13 instructions; it was 18, and Chez needs 10. A procedure that is returned to no longer tests for space if the frame it pops gives back enough. Calls and returns were 24 to 51% of the instructions of real programs.

## How we know that it works

- **R7RS:** of Chibi Scheme's tests, 1308 pass and 13 fail. We also have our own tests, by section of the report.
- **Fixed point:** the compiler compiles itself, and the result compiles itself to the same C, byte for byte.
- **The same compiler run by Gambit** writes the same C. Gambit only runs our program there, so the C is ours and so is its speed. An independent system confirms that ours runs the compiler rightly.
- **Planted errors:** we put known mistakes into the compiler and check that the tests find them.
- **Threads** are tested on several cores with small heaps, sanitizers, and systematic exploration of schedules.

The checks earned their keep on the 25th. None of these three new faults reached `main`:

- A change that removes tests for space and interrupts made threads miss a wake-up. An operation was wrongly listed as having no effect. The compiler now rejects such an entry.
- An exit out of a C function that had called back into Scheme did not find its mark on the stack.
- Reading a short substring could race with another thread that changed the string.

They also found an old one, which was in `main`: the collector kept what frames refer to that the program had already returned from. One regular expression held 115 MB instead of 11. Repaired, except for very deep stacks and those of waiting threads.

**One gap:** a mistake planted in the new rule for returns was not found by 480 random programs. The test written for that rule does find it.

## State of the work

| Work | Status |
|:---|:---|
| Expander with sets of scopes, SRFIs, cheaper loops and printing, errors with line numbers | in `main` |
| 15% round, R7RS error messages, unused constants left out, cleaning up after failed builds | passed every check, in `main` since noon |
| Continuations, and exits as marks on the stack for `guard` | in `main` |
| Fewer tests for space and interrupts, also after returns | in `main` |
| Better inlining, cheaper strings, ports and tables, tables for gdb no longer loaded | in `main` |
| Cheaper reading of the interrupt flag | works, but gains only 0.2% in real programs, and a loop that waits for memory written by C could hang: left out |
| Comparisons of three numbers in line (kdtree −19%), host code from R7RS | in `main` |
| Faster rebuilds: 34 s of processor time after a small edit, not 280 | in `main` |

## Your ideas

**Unsafe programs and hints.** We measured the most that they can give, by telling gcc that no test in the program's own code ever fails. Time, today = 1:

| puzzle | array1 | fft | simplex | most others |
|---:|---:|---:|---:|---:|
| 0.53 | 0.72 | 0.82 | 0.85 | 0.86 to 1.0 |

Now also measured: promises in the source, such as `(assume (vector? v))`. Instructions of the program's own code, today = 1:

| | Promises tested | Promises trusted | Raw doubles, tested | Raw doubles, trusted |
|:---|---:|---:|---:|---:|
| puzzle | 1.05 | 0.32 | – | – |
| fft | 0.95 | 0.70 | 0.48 | 0.28 |
| simplex | 0.90 | 0.53 | 0.76 | 0.42 |
| kdtree | 1.20 | 0.87 | 1.23 | 0.94 |
| diff | 0.95 | 0.72 | – | – |

Promises that are tested hardly help: the compiler finds most of them itself. Trusted ones do help. The best safe gain is vectors of raw doubles, except for programs with many tiny vectors, such as kdtree. The table is from before the afternoon: since then `(<= a b c)` becomes two comparisons, which alone took kdtree to 0.83, and that is in `main`. Nothing else of this is built. The proposal is `docs/HINTS.md` on the branch `hints`.

**Generations as a build option.** Possible, but I recommend against it for now. On 12 real programs they save 4% of the time; programs that write a lot get slower (fannkuch by 17%). Collecting small heaps less often, after 32 MB instead of 16, already gives nearly half of the collector's gain: 25% less collector time and 2.5% less total time on 8 real programs. Its price: earley takes 11% longer and 26% more memory, list-ops 33% more memory. That change is on the branch `collector`; its tests are not complete. Generations would pay for programs with hundreds of MB of permanent data, or that need short pauses.

**Arenas.** I recommend against them. Reusing warm memory gained nothing measurable, so the most an arena can save is the collector's time, about 7.5% over 8 real programs and 17% in json. The price is a check at every store, or a promise that no older object points into the arena. Blocks of raw memory for numbers and bytes, managed by hand, already work at the low level. What is missing is a typed block with checked access.

**Ahead of time instead of a JIT.** Counted in four of the real programs: the most that each way of removing type tests could save, in percent of the program's instructions. Nothing is built.

| | diff | markdown | pratt | query | Code size |
|:---|---:|---:|---:|---:|:---|
| **Types over the whole program** | 6.8 | 7.0 | 4.2 | 4.5 | smaller |
| Two entries for each procedure | 1.5 | 6.3 | 1.1 | 1.4 | larger |
| Two versions of loops and joins | 7.4 | 0.5 | 0.4 | 0.4 | larger |
| Always the same type, but nothing proves it | 6.9 | 12.2 | 13.6 | 9.5 | larger |

I recommend types over the whole program: they help in all four, make the code smaller, and decide nothing at run time. My favourite, two entries, pays in only one program of four. The last row is what a JIT could reach before it pays for its guards, or a promise in the source for nothing. Your idea of a statically typed part of R7RS would find little to work on: procedures in which every test can be proved run only 4 to 14% of the instructions.

**C in infix notation.** A design with prototypes, not built: `docs/INFIX.md`. It takes the syntax of Bélanger and Feeley's interfaces from Gambit to JavaScript and Python, where a backslash leaves Scheme and a backquote returns to it. New is that the text is C, compiled with the program, and that the border has types. A string of code still works everywhere.

```scheme
(define (hypotenuse a b) \c:double{ sqrt(`a:double * `a + `b:double * `b) })
```

## Questions for you

1. **Hints:** is this order right? Vectors of doubles, `assume` with a trusting build, then unchecked code. I would do the first in any case, since it is safe.
2. **Type checks:** build the analysis of types over the whole program? Modules compiled separately, `eval` and the REPL would keep their tests.
3. **Generations:** decided on 26 December: no; the branch is kept. Still open: take the 32 MB limit, with its price?
4. **R7RS as the default:** decided on 26 December, and done. `--core` is for the core language.
5. **Arenas:** drop them, and build typed blocks of raw memory instead?
6. **C in infix notation:** is the syntax in `docs/INFIX.md` what you want?

## What we owe to others

Among others: sets of scopes (Matthew Flatt), equality of shared data (Adams and Dybvig), the layout of hash tables (Python; Raymond Hettinger), Fibonacci hashing (Knuth), regular expressions (Thompson, Pike), tests by Chibi Scheme (Alex Shinn), the r7rs-benchmarks kept by ecraven, and lessons from Gambit and Chez. The full list is in `docs/CREDITS.md`.

## A bug in Gambit

With Gambit 4.9.7-86, `gsc -exe` compiles this program wrongly, while `gsi` runs it correctly. It may interest Marc Feeley.

```scheme
(define (g l) (values (list 1) l))
(define (f x) (let-values (((a b) (g x))) (cons a b)))
(display (f 2))
```
