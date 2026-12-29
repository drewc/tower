# What gcc does all that time

A build costs some hundreds of seconds of processor time, nearly all of it in gcc. This page says why, what was tried, and what helped (27 December 2026, gcc 16.2, x86-64;
processor time, least of several runs by turns, on a machine with other work; without ccache).

**In short:** our C is not slow to compile. gcc -O2 makes about 25 to 30 KB of machine code in a second, from ours and from C that people wrote. We give it much: the compiler is 26,000 lines
of Scheme and becomes 945,000 lines of C, 37 MB. The headers and macros cost nearly nothing. So only two things help: less code, or fewer passes. gcc's passes earn their time in programs
and in the library, but not in the compiler itself.

## Where the time goes

| file | lines | machine code, KB | only syntax, s | -O0 | -O1 | -O2 | KB in a second, -O2 |
|---|--:|--:|--:|--:|--:|--:|--:|
| part 59 of the compiler | 4065 | 27.7 | 0.06 | 0.25 | 0.62 | 1.09 | 25 |
| part 130 of the compiler | 6563 | 40.8 | 0.08 | 0.38 | 0.87 | 1.49 | 27 |
| seed/seed.c, written by hand | 2366 | 44.7 | 0.05 | 0.21 | 0.66 | 1.42 | 31 |
| runtime/c/heap.c, by hand | 970 | 12.6 | 0.08 | 0.16 | 0.28 | 0.46 | 27 |
| `_num.c` of Gambit, generated | 118,474 | 759 | 1.9 | | 15.7 | 31.5 | 24 |

- **Reading** (headers, macros, declarations, syntax) is 5% of -O2. vm.h alone takes 0.01 s for each part, so a precompiled header could save 1% at most. Half of the lines of a part
  are declarations; they cost next to nothing.
- **The passes** have a flat profile (`-ftime-report`): value ranges 6%, dominators 6%, registers 3%, and some fifty others with 1 to 3% each. None is unusually slow on our C.
- **Part 0**, the tables of data, is all reading: 119,000 lines in 5 s for the compiler, 2% of its time.
- **Nothing is far from linear**, as parts are small. The exception is known: all code at top level is one procedure; the 145,000 lines of Gerbil's took 81 s, 1800 lines
  in a second instead of some 4000.
- A small R7RS program with `--whole` takes 20 s, as 75,000 lines of the library come with it; -O1 12 s, -O0 5 s. Linked with the compiled library it takes 0.2 s in gcc, and as much to link.

**Why so much C?** A segment has all the code that can be reached from where it starts, up to the next calls. So what follows a call exists in several segments: 42% of the lines in segments of
the compiler are also in an earlier segment of the same procedure (25% in a small program with the library). That is on purpose, and measured: gcc compiles each copy knowing what
has happened before (docs/PERFORMANCE.md, "Long procedures"; docs/DIRECT.md, "Leaves").

## Memory

gcc's memory goes with the tables of data, not with the code. For Gerbil's core (155 MB of C as a program's module, 236 parts; gcc 16.2, peak
RSS of one process, the same at -O0 to -O2 within 15%): the part with the tables needed **3.3 GB**, the part with all top-level code 0.75 GB,
every other one less than 0.2 GB. The compiler itself needs 1.9 GB, and keeps it while gcc runs.

A word of the tables was `((word)(uintptr_t)&data0[i] + TAG_PAIR)`. For an array of a million, gcc needs for each such word 2.3 KB; for
`(word)&data0[i] + 1` 1.6 KB, for `(word)data0 + 9` 1.4 KB, for a constant with a cast like `((word)0x25)` 0.9 KB, for a number 0.1 to
0.4 KB, and for an address without any cast, `.p = &data0_B[9]` in a union with `const char *p`, 0.7 KB. So the tables are written like that
(`cell` in vm.h): 1.5 GB, and at -O0 18 s of processor time instead of 22. A function declared by a type (`extern segment_type f`) needs a third
of the memory of one declared with its parameters. Not done: the tables as `asm` (0.2 KB a word, and hardly any time, but only for ELF).

## What was tried

| | gcc's time | run time |
|---|--:|---|
| **The segments behind leaves that stop only in rare cases are rare**: no copies of loops and joins | C of the compiler -7% | the same: at most 0.1% more or fewer instructions in the 12 programs of bench/real and 10 of bench/ |
| **The compiler itself with -O1** | 241 to 137 s, with the line above | the compiler is as fast: 1.35 s for itself, before 1.38 |
| The library with -O1 | -42% | **1.8% more instructions**, json and rsa 6%: no |
| Without `gcse`, `tree-pre`, `thread-jumps` and passes between procedures (`ipa-*`) | about -14%, a guess from the single ones | **12% more instructions**, diff 35%: no |
| Without one pass: `tree-vrp`, `tree-dominator-opts`, `thread-jumps`, `schedule-insns2`, `ipa-*` | -9, -5, -4, -4, -3% | not measured one by one; after the line above, not worth it |
| Options on the command line instead of `#pragma GCC optimize` in vm.h | 0 | |
| Rare segments marked `cold` | 0 | |
| Rare segments with `optimize("O1")` | -5 to -9%, on a busy machine | not measured; gcc's manual wants this attribute for debugging only |
| Rare segments left out: the most that could be won there | -16%, on a busy machine | |
| All traps left out, and with them the tests: the most that could be won there | -19% | wrong programs |

The compiler's 241 and 137 s are from 14 of its parts, by the size of the C. clang was not installed, and not tried. Linking takes 0.2 s: a faster linker would not be noticed.

gcc's manual recommends -O1 "for large machine-generated code", as a balance of compile time and memory ("Options That Control Optimization"), and Gambit compiles its C with -O1, as that
"often generates better code" from it (INSTALL.txt). For us -O1 is right for the compiler, not for the library.

## What could still help

1. **Tests.** gcc's time there is mostly the library, compiled again for each set of options, and programs with `--whole`. Where a test asks whether the result is right, and
   not whether -O2 is, `OPT=-O0` takes a quarter of the time of -O2, `-O1` 60%. Compiling the same library once for all parts of a suite helps more than any option.
2. **Code at top level** as several procedures, for very large programs: the only thing that is worse than linear.
3. **The compiler twice.** build/tower-r7rs contains the whole of build/tower-compiler. 65% of the text of the segments is the same, but only 30 of 190 parts, because names of variables and constants
   have numbers that depend on the rest of the program. If they did not, up to half of one compiler need not be compiled: some 60 s (a guess). Not small.
4. Not recommended: fewer copies in hot code, or fewer passes for programs. Both cost run time.

## Open

No times of programs were measured, only instructions; the compiler is the exception. Not tried: clang, the options one by one at run time, and where exactly the suites of `make check` spend
gcc's time. The numbers for rare segments with `optimize("O1")` and for those left out were taken while the machine was busy, from two to four parts, and are good to some 5%.
