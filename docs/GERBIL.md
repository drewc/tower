# Gerbil on Tower

[Gerbil](https://cons.io) is a language on top of Gambit: its runtime, its expander and its compiler `gxc` are written in Gerbil, and
`gxc` writes Scheme for Gambit. Here Tower takes the place of Gambit, and Gerbil 0.19 is not changed. Two tests do this:

| | |
|:--|:--|
| `make check-gerbil-bootstrap` | Gerbil builds itself, on Tower, to a fixed point. No Gambit is needed. (`tests/gerbil/bootstrap.sh`) |
| `make check-gerbil` | five programs in Gerbil, translated by a `gxc` that Gambit has made, and compiled by Tower: the same results. (`tests/gerbil/run.sh`) |

## The bootstrap

    git clone https://github.com/belmarca/tower && cd tower && make
    git clone --branch v0.19 https://github.com/mighty-gerbils/gerbil ../gerbil
    make check-gerbil-bootstrap GERBIL=../gerbil

It wants what Tower wants (Linux on x86-64 and gcc 15 or later: *Requirements* in README.md), Python 3.11, 3 GB of memory and some five minutes. Gerbil's directory is only
read. `tests/gerbil/bootstrap.sh directory` keeps all that it makes in this directory.

A compiler written in its own language needs an earlier version of itself. Gerbil brings one along, as Scheme: `src/bootstrap/`.

1. Tower compiles this Scheme: **the first Gerbil**.
2. The first Gerbil runs the first stage of Gerbil's own build: its scripts `src/build/build-builtin-ssxi.ss` and `src/build/build1.ss`, as they are.
   They compile the 65 modules of runtime, expander and compiler from their sources, to 500 files: **the first output**.
3. Tower compiles the first output: **the second Gerbil**. It does the same again, and finds only the first output, nothing that came with Gerbil.
   **The second output is the first one, byte for byte.**

If Gambit has built Gerbil in the same directory (`./configure && make`), from the sources that are there now, then step 2 also compares: Gambit's build leaves the same 500 files. They contain
the same data. (Not the same bytes: line breaks differ, and so do some numbers in generated names, presumably since Gambit evaluates arguments in another order.
`tests/gerbil/same.py` demands that these names correspond one to one.) Without this comparison one would only know that Tower's Gerbil agrees with itself.

Where the build calls Gambit's `gsc` to make machine code, `true` stands in for it.
With `ENGINE=node` the first Gerbil also runs as WebAssembly ([BACKENDS.md](BACKENDS.md)), and must make the same files there.

## The library

With `STD=1` the second Gerbil also compiles Gerbil's library, `std/`: the 578 modules that its `build-spec.ss` names, to 3853 files, 3271 of them in `lib/std`.
With `ENGINE=node` the Gerbil in WebAssembly does the same, and must make the same files. Modules are compiled in the order of their dependencies
(`tests/gerbil/order.py`), 50 in a process: a Gerbil that has compiled all of them holds more than the 4 GB that WebAssembly can address.

    make check-gerbil-bootstrap GERBIL=../gerbil STD=1 ENGINE=node

Gambit's build of the same sources has the same data in these files, if each module is compiled in a process of its own:

    python3 -I tests/gerbil/same.py -common -tables ../gerbil/build/lib/std directory/lib/std

This is not part of the test. In one process, what Gerbil has loaded for one module changes how it optimizes the next: with more known about a procedure, a
check disappears. `-tables` ignores the order in which the contents of tables are written, which depends on the numbers in generated names.

Gerbil's tools are not part of this, nor is loading machine code into a running Gerbil: a program that Tower makes is complete, and loads Scheme.

## C in Gerbil programs

`c-lambda`, `c-declare`, `c-define-type`, `c-initialize` and `##c-code` are Gambit's interface to C. With `tower --gambit` they are macros, of `tests/gerbil/gambit-c.scm`, that
expand to the interface of Tower ([HOST.md](HOST.md)):

```scheme
(def-C-lambda SSL_new (SSL_CTX*) SSL*)                              ; std/net/ssl/libssl.ss, and what comes out:
(define-host-type |SSL*| (c "SSL*") (release (c "ffi_release_SSL")))
(define-host (|std/net/ssl/libssl#SSL_new| (___arg1 (maybe |SSL_CTX*|))) (maybe |SSL*|) (c "return SSL_new(___arg1);"))
```

`tests/gerbil/gambit-c.scm` has the macros of Gambit that C code uses (`___BODY_AS`, `___FIX`...), for the values of Tower. Some differences remain visible in the translation:

- An integer of 64 bits crosses as two halves, since a fixnum has 61; a list of strings as their bytes, in one string.
- All modules come into one file of C. So static functions and macros with the same name in two modules get different ones: every file that has C is a module.
- `eval` and `load` have no C compiler: procedures in C that they meet can only be called in the compiled program.
- What C may keep after a call is the same as with Gambit: nothing, unless it is a pointer to memory of C.

A module with C has to be in the program when Tower makes it: `tests/gerbil/link.py library module...` prints the files that a module needs, in order.
Everything else in the library can be loaded as Scheme at run time.
A module with C that is loaded so instead has no C: its procedures fail when called, and the constants that it asks of C with `def-C-const` are 0, without
a message. These are `std/encoding/zlib`, `std/net/ssl/libssl`, `authority` and `error-test-support`, `std/crypto/libcrypto`, `std/db/sqlite-driver`, and
`std/os/error`, `file`, `fcntl`, `flock`, `inotify`, `kqueue`, `signal`, `signalfd`, `socket` and `sockopt`; the sizes of C structs of `std/ffi` are 0, too.
So such a module must be in the program: `bootstrap.sh` puts all of them into `gerbil3` and `gxrun`, but for `std/debug/heap`, which has no constants.

Sockets, pipes and files of `std/os` are Gambit's *raw devices*: descriptors that the library reads and writes by itself, and for which Gambit only waits. Here that is
`wait-for-input`. Processes are waited for in the same way, by a `pidfd` of Linux.

**One processor.** Gerbil's library takes for granted that two threads never run at the same time, and that they share what OpenSSL keeps for each thread of the
system. So a Gerbil on Tower uses one processor, unless `TOWER_CORES` says otherwise.

## The tests of the library

    make check-gerbil-bootstrap GERBIL=../gerbil TESTS=1 ENGINE=node

runs the tests that Gerbil has for `std/`, each in a process of its own: natively, in a Gerbil that has the modules with C inside (it needs libsqlite3, libssl, libcrypto
and libz); and in WebAssembly, on the library compiled for Gerbil's target `js`, whose code calls JavaScript where the other calls C. That is how Gerbil runs them in
JavaScript with Gambit, too. `tests/gerbil/std-test.txt` names the tests that fail, with the reason.

| | files of tests | pass | cases that pass | fail |
|:--|--:|--:|--:|--:|
| native, with C | 250 | 240 | 3046 | 10 |
| WebAssembly, node 22 | 228 | 190 | 2745 | 38 |

Natively, what fails wants Gambit itself: its REPL, its heap, its infix syntax, or `gxc` for machine code; and two tests want half a character (a surrogate) in a string.
In WebAssembly, 26 of the 38 are tests that Gerbil's own list for JavaScript expects to fail: most want processes, or write-ahead logs in SQLite. The other
twelve are the five that fail natively, too, and seven more, for instance as they call OpenSSL in C. Four files natively, and 29 in WebAssembly, are left out: they are about Gerbil's build, want a database server, or need C.

## How it works

`tower --gambit` compiles the Scheme files as they are, one `include` per file (*Programs written for Gambit* in docs/R7RS.md), and `gambit.sld` is a library with what they want from Gambit: some
1200 names, whose interface is Gambit's and whose definitions are ours. A procedure of Gambit that we do not have says so when it is called.

Do they do what Gambit's do? `make check-gambit-same` asks 3528 questions, also what a wrong argument gives, and compares with the answers of Gambit, which are kept
in `tests/gerbil/same/gambit.txt`: 3342 are the same. The others are in `known.txt`, each with a reason; most are the same kind of error in other words.
Another difference is a failure. After a change of the questions, `GAMBIT=directory tests/gerbil/same/same.py --ask` asks Gambit again.
`make check-gambit-mode` does the same for the reader and for lambda lists: `tests/gambit-mode/run.py` compiles the questions with Tower's `--gambit` and compares them with Gambit's answers, which are kept beside them.
Differences are in `tests/gambit-mode/known.txt`, each with a reason, and those marked TODO are gaps of ours that a Gerbil program could notice.

At run time Gerbil's expander reads Scheme and evaluates it: transformers, and the 270 files of its core. This is Tower's own `eval`.
A compiled program that uses `eval` keeps its top level for that, see *eval* in docs/R7RS.md. Expanding and compiling 65 modules takes 80 s with
a Gerbil that gcc has not optimized (`OPT=-O0`, the default of the test, as this compiles in 35 s rather than two minutes).

## What it found

In Tower:

- `eval` in a compiled program did not see the program, loaded libraries a second time, and silently changed variables that the compiler had taken as constant.
- A program with C code (`define-host`) was one file for gcc, whatever its size: 145 MB here. Large ones are now divided (docs/HOST.md).
- gcc keeps the expansion of each macro, for its messages: 40% of its memory with our tables. `-ftrack-macro-expansion=0`.
- `%element` says that its operand is a vector. There was no way to write a word of any record without saying anything about it: `%set-record-word!`.
- Two host procedures `X_new` and `X_new_id` got the same name in C.
- The C is too long: 24 times as long as the Scheme. Next (docs/ROADMAP.md).

In our stand-in for Gambit, the instructive ones:

- **The hash of a symbol is part of Gambit's interface.** Gerbil's `case` makes tables from it when it compiles, so they are only right if they are used with
  the same hash: FNV-1a of the characters.
- A module is known by its path. `path-normalize` has to give one path to each file; else `mop.ss` is loaded six times, with six different types `:port`.
- `equal?` compares structures by their fields, and has to end on circular ones, as types of Gerbil are.
- `(read-line port #f)` reads all that is left. Ours took no notice of the `#f`: C files that Gerbil includes were cut off after their first line, and nothing said so.
  Only the comparison with Gambit found it.
- `#lang` is not a symbol. Gerbil finds out that a file begins with it because Gambit's reader fails there, at position 0.
- `(open-output-file (list path: x create: #t))` must fail if there is a file, and `permissions:` must be obeyed: the library's key store refuses a file that others can read.
- An `s64vector` is filled by C. It has to be 64-bit integers in memory, and not a vector of our numbers.
- A host value looked like a structure to `write`: the type of its type is `#t`, and not a type.
- The fields of Gambit's own structures, threads and ports for instance, are copied into what Gerbil's compiler writes.
