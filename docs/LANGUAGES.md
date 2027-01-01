# Which language?

Tower has three. The first is the usual one; the other two are there for those who want exactly them.

| | what it is | how to get it |
|---|---|---|
| **Tower Scheme** | standard Scheme, all of R7RS-small, and our extensions: threads, declarations, C, macros that are procedures ... | `tower` |
| **pure R7RS** | the standard, to the letter, and nothing else | `tower --r7rs` |
| **core** | another, smaller language, in which Tower itself is written. Like Scheme, but *not* Scheme | `tower --core` |

The options are the same everywhere: `tower --r7rs` is a REPL, `tower run --r7rs prog.scm` runs a program, `tower --r7rs prog.scm -o prog` compiles it. (`TOWER_LANGUAGE`
can name another default: `tower`, `r7rs` or `core`; then `--tower` asks for ours.) The last line of the REPL says which one it reads: `Tower Scheme`, blue; `R7RS`,
green; `core language`, yellow.

If you write programs, you want Tower Scheme. A program in pure R7RS is also one in Tower Scheme, with one exception (below); `--r7rs` tells you whether it would run
elsewhere. The core is for people who work on Tower, or who want what only the core has so far (last table).

## The same text, two languages

```scheme which.scm
(display (list (/ 1 2) (string-length "é")))
(newline)
```

```sh
$ tower run which.scm
(1/2 1)
$ tower run --core which.scm
(0.5 2)
```

| | Tower Scheme, R7RS | core |
|---|---|---|
| `(/ 1 2)` | `1/2` | `0.5` |
| integers | of any size | 61 bits; more is an error, unless the file starts with `(exact-numbers)` |
| complex numbers | yes | no: `(sqrt -4)` is `+nan.0` |
| strings | characters | bytes, in UTF-8 |
| macros | `define-syntax`, hygienic | `define-macro`, not hygienic |
| records | `define-record-type` | `define-record` |
| several files | `define-library`, `import` | `(export ...)`, `(use "file.scm")` |
| printing | `display`, `write`, `newline` | these, and `print` |
| hash tables | from a library: `(srfi 69)` | always there |

## The extensions

| | gives | without an import? | |
|---|---|---|---|
| `(tower threads)` | green threads on all cores, channels, mailboxes, mutexes, futures; time limits | yes | [R7RS](R7RS.md#tower-threads), [THREADS](THREADS.md) |
| `(tower declare)` | `(declare (not safe))`, `assume`, `the` | yes | [HINTS](HINTS.md) |
| `(tower syntax)` | macros that are procedures: `syntax-case`, `define-macro` and more | yes | [R7RS](R7RS.md#tower-syntax) |
| `(tower host)` | C in the program, and calls from C | yes | [HOST](HOST.md) |
| `(tower vectors)` | `each`, `each!`, `sum`: expressions about whole vectors of flonums | no | [VECTORS](VECTORS.md) |
| `(tower time)` | `(time e)` | yes | [REPL](REPL.md#measure) |
| `(tower schedules)` | checks under all schedules, with `tower explore` | no | [REPLAY](REPLAY.md) |
| `(tower specialize)` | the names only: nothing is specialized in Scheme programs yet | no | [SPECIALIZE](SPECIALIZE.md) |
| `(only (tower core) name ...)` | single procedures of the core, with its strings of bytes; they may change | no | [R7RS](R7RS.md#tower-core) |

A program without any `import`, like the REPL, has the standard libraries and the extensions that say "yes":

```scheme sum.scm
(define half (future (apply + (vector->list (make-vector 1000 1)))))
(display (+ 1000 (touch half)))
(newline)
```

```sh
$ tower run sum.scm
2000
```

A program may give these names a meaning of its own: `(define (future x) ...)` counts, in all of the program. A program with an `import` has exactly what it imports, as the
report says; so there one writes `(import (scheme base) (tower threads))`. The SRFIs that we have, `(srfi 1)` and others, are [common property](R7RS.md#srfis) of many Schemes; they
always have to be imported.

## Pure R7RS

With `--r7rs`, there are no extensions: without an import only the standard libraries, and `(import (tower ...))` is an error. `(cond-expand ((library (tower threads)) ...))` says that there
is no such library, so a program can use threads where it finds them and still be portable.

The option also takes back the one place where the default is not what the report says, for speed. There the compiler may assume that `sqrt` and others do not give a complex
number where the program computes with inexact numbers. If one does, that is an error with a message that says what to do, never a wrong result:

```scheme root.scm
(display (+ 1.0 (sqrt -4)))
(newline)
```

```sh
$ tower run --r7rs root.scm
1.0+2i
```

Without `--r7rs`, the same program stops with "a complex number where the compiler expected a flonum"; it does not if it imports `(scheme complex)`. All that differs from
the report is in [R7RS](R7RS.md#deviations).

## What works in which language

| | Tower Scheme, R7RS | core |
|---|---|---|
| `tower run`, executables, `debug`, `profile`, `record`, `cfg`; the REPL with all its commands | yes | yes |
| projects, `tower new`, `add`, `publish` | yes | no |
| modules that are compiled separately, and side by side | no: a program's libraries are compiled with it | yes: `(use "file.scm")` |
| `specialize`: interpreters that disappear | **not yet** | yes |
| `regexp`: regular expressions | **not yet** | yes |
| low-level procedures, on words and memory | no | yes |

## Which document is about which?

Each one for users says so in its first lines. The others describe the system, whose compiler and run-time library are the same for all three.
