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

It wants what Tower wants (Linux on x86-64 and gcc 11 or later, 15 recommended: *Requirements* in README.md), Python 3.11, 3 GB of memory and some five minutes. Gerbil's directory is only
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

`c-lambda`, `c-declare`, `c-define-type`, `c-initialize` and `##c-code` are Gambit's interface to C. With `tower --gambit` they are macros, of `lib/gambit/gambit-c.scm`, that
expand to the interface of Tower ([HOST.md](HOST.md)):

```scheme
(def-C-lambda SSL_new (SSL_CTX*) SSL*)                              ; std/net/ssl/libssl.ss, and what comes out:
(define-host-type |SSL*| (c "SSL*") (release (c "ffi_release_SSL")))
(define-host (|std/net/ssl/libssl#SSL_new| (___arg1 (maybe |SSL_CTX*|))) (maybe |SSL*|) (c "return SSL_new(___arg1);"))
```

`lib/gambit/gambit-c.scm` has the macros of Gambit that C code uses (`___BODY_AS`, `___FIX`...), for the values of Tower. Some differences remain visible in the translation:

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
| native, with C | 250 | 248 | 3073 | 2 |
| WebAssembly, node | 228 | 205 | 2781 | 23 |

Natively, what fails wants Gambit itself: its REPL, and the heap of its C runtime. In WebAssembly these two fail, too, and 16 that Gerbil's own list for JavaScript
expects to fail: most want write-ahead logs in SQLite, some processes or signals. The other five want something in C: OpenSSL, or shared memory. Four files natively, and 29 in WebAssembly, are left out: they are about Gerbil's build, want a database server, or need C.

## JavaScript in the library

In WebAssembly the library is the one for Gerbil's target `js`, and its sources have JavaScript in them as text: `(##inline-host-expression "... @1@ ..." x)`. A program that
is compiled has three kinds of these:

- **Texts that we know** and do ourselves (`lib/gambit/gambit-known.scm`): floats and doubles in bytes, a step of a hash and a few more. A call of a procedure, some 10 ns.
  Arguments that Gerbil does not give them go to JavaScript as before, so errors are its errors. A text that Gerbil changes is simply not known any more.
  One thing is not as JavaScript has it there: a symbol or keyword that nothing has made is `#f` to `##find-interned-symbol`, as in Gambit, and is not made.
- **Any other text** is a function in `prog.js`, one for each text, compiled with the program: no `new Function` when it runs, which many pages forbid. Some 130 ns a call.
  So such a program is two files, as with `js` bodies ([HOST-JS.md](HOST-JS.md)).
  An `import(` in such a text finds the module from `tower.js`, as when JavaScript compiles the text.
- Texts that are **made when the program runs**, those of modules that `eval` loads, and those that want insides of Gambit's JavaScript (`@stack@`) or have `await` (except a file of `include-js`, where it is in `async` functions) are
  compiled by JavaScript when they run, some microseconds a call.

**`:std/js`** works as with Gambit: `(js "...")` and `(js! "...")` are functions of `prog.js`; a procedure that goes to JavaScript is a function that gives a promise,
also deep in lists; `(js-sync p)` is one that runs at once. `(scheme x)` passes `x` as it is, and in JavaScript `foreign(x)` gives `x` as it is. An object of
JavaScript is a `js` value of `(tower host)`, the same object the same value, and the collector releases it. Functions are released as well, both ways: as
in Gambit, a function from JavaScript is a new procedure each time. Values are converted as Gambit does it: a character is its code, a vector of numbers
a typed array (not those of 64 bits, which pass as they are), and an error of JavaScript is raised with its name and message. A promise that such a
function returns is waited for. The limits:

- A `(js-sync p)` procedure cannot wait (sleep, join, a lock, input, a promise): that raises "would block in a synchronous call". It can be called at any
  time, also from an event while the program waits.
- It cannot be called during a call that has a bytevector among its arguments, which goes back into the bytevector when the call returns: the error says that a define-host needs the flag
  `calls-back`. Pass a copy made in JavaScript, or call the procedure afterwards.
- A program that JavaScript holds a procedure of does not end by itself.
- Under `eval`, and for functions with `await` or `...`, each call is some microseconds.
- A table is not made into an object of JavaScript, as Gambit does; it passes as it is.
- A bytevector (`u8vector`) and a vector of numbers (`s8vector` to `u32vector`, `f32vector`, `f64vector`), also inside lists and vectors, go to
  JavaScript as arrays of their own, never views of the program's memory, so JavaScript may keep them. What it writes during the call is in the vector
  when the call returns or raises; what it writes until a promise that the call gave has settled is there when the program goes on, element by element,
  so that what Scheme wrote elsewhere in it meanwhile stays. The copy of a bytevector costs some 7 us at 64 KB and 200 us at 1 MB. Gambit shares the
  memory instead, so we differ: what is written later, without such a promise, is lost, and each call gives a new array (one vector at two places of a
  call may be two arrays).
- The modules are compiled by `gxc` for its target `js`, with `std/js` and `six-expand` built for it (`tests/gerbil/webapp/build.sh`).
- `tower --gambit` reads `#&x`, which is in what `gxc` leaves.
**`(js-import "./x.ss")`** imports a module of the program. `tests/gerbil/modules.py` puts an app's modules into the program, with `gambit-modules.scm` of lib/gambit/
where they use `js-import` or `import-js`: it follows what they load and what
they `js-import`, so the build names only the first modules. A module that is reached only by `js-import` does nothing until its first import; then those it
needs run, then it, each once. The promise resolves when that is done. If a top level raises, every import of that module rejects with the error. A module
that was not compiled rejects with its name.

**`import-js`** is a static import. It needs the module's place among the sources, which `modules.py` knows: `tower` writes the declarations into
`program.imports.js`, beside `program.js`, which imports it, with paths from there to the source files. A `.js` file works in node and in a page as it is.
What needs a bundler in Gerbil's `js` target needs one here: a `?inline` style sheet, a virtual module or the name of a package. A bundler such as Vite
builds `program.js` and `program.imports.js` like any other files; `tower.js`, a plain script, and the `.wasm` file are copied beside them. Neither form
needs `eval` or `new Function`: a page with `script-src 'self' 'wasm-unsafe-eval'` runs them. A program without these forms has no such file.

**A file of JavaScript that imports modules** gets what they export, as with `gerbil-loader`: each name, also in camel case, a `default` export for an
export named `default`, and a procedure gives a promise; `import()` of a module works too. `modules.py` writes such a file, and those that import it,
again into `tower-js/`, which goes beside the program; it runs after the modules that it imports. A name of an npm package in it is looked for from
there, and `import.meta.url` is that of the copy. Macros and re-exported imports are left out.

**Packages elsewhere:** `modules.py` takes several source folders, `dir:dir:...`, each with its `gerbil.pkg`.

What differs from the `js` target: all modules are in the one `.wasm` file, also those not yet run; `js-import` gives no namespace object; its paths are
resolved by file and then by module id (the package of `gerbil.pkg` and the path); an `import(` of JavaScript in a text is still found from `tower.js`.

Gambit's forms for strings of JavaScript are there too: `##host-eval`, `##host-exec`, `##host-decl` (also without `##`) and the procedures behind them. A
string written in the program is part of `prog.js`, except that of a declaration, which is run when the program comes to it, as is a string made at run time:
a page whose policy forbids code from strings refuses those two.

`tests/gerbil/webapp/test.sh` compiles the web app of Gerbil's tutorial and uses it in a browser, and the app of `imports/`, which has both forms above.

`tests/gerbil/known-texts.sh` asks the old way and the new the same questions.

## How it works

`tower --gambit` compiles the Scheme files as they are, one `include` per file (*Programs written for Gambit* in docs/R7RS.md), and `lib/gambit/gambit.sld`, installed with the other libraries and found by `--gambit` itself, is a library with what they want from Gambit: some
1200 names, whose interface is Gambit's and whose definitions are ours. A procedure of Gambit that we do not have says so when it is called.

Do they do what Gambit's do? `make check-gambit-same` asks 4453 questions, also what a wrong argument gives, and compares with the answers of Gambit, which are kept
in `tests/gerbil/same/gambit.txt`: 4225 are the same. The others are in `known.txt`, each with a reason; most are the same kind of error in other words.
Another difference is a failure. After a change of the questions, `GAMBIT=directory tests/gerbil/same/same.py --ask` asks Gambit again.
`make check-gambit-mode` does the same for the reader and for lambda lists: `tests/gambit-mode/run.py` compiles the questions with Tower's `--gambit` and compares them with Gambit's answers, which are kept beside them.
Differences are in `tests/gambit-mode/known.txt`, each with a reason, and those marked TODO are gaps of ours that a Gerbil program could notice.

At run time Gerbil's expander reads Scheme and evaluates it: transformers, and the 270 files of its core. This is Tower's own `eval`.
A compiled program that uses `eval` keeps its top level for that, see *eval* in docs/R7RS.md. Expanding and compiling 65 modules takes 80 s with
a Gerbil that gcc has not optimized (`OPT=-O0`, the default of the test, as this compiles in 35 s rather than two minutes).

**Size.** A program that neither evaluates nor expands when it runs can be made much smaller: `--no-eval`, `--no-function-names` and `--short-backtraces`
(docs/BACKENDS.md, docs/R7RS.md), and `--small`, which makes fewer copies of code.
## How fast (29 December)

Gerbil 0.19 compiles its own core, 65 modules to 500 files; without gcc, one after the other on a quiet machine:

| Gerbil's compiler, compiled by | elapsed | user |
|:--|--:|--:|
| Gambit, as Gerbil's build does it | 70.5 s | 37.4 s |
| Gambit, with a heap of at least 1.5 GB (`GAMBOPT=m1500000`), the best of three settings | 58.5 s | 32.9 s |
| Tower in the morning, `-O2` | 32.4 s | 31.4 s |
| Tower with the innermost binding of a parameter remembered (docs/LIBRARY.md, *Dynamic binding*) | 23.5 s | 22.6 s |
| ... and the collector's new policy (docs/RUNTIME.md), and the stand-in keeping hashes of symbols | 20.9 s | 20.5 s |
| ... and clauses for procedures with rest parameters (docs/PERFORMANCE.md) | 20.2 s | 19.8 s |

Gerbil reads its parameters 180 million times there, on average 35 bindings deep, and 93% of the time in the same state as the last time. The typed R7RS benchmarks of Gerbil
(git.cons.io/mighty-gerbils/gerbil-benchmarks), translated by its compiler: with Tower, all 19 take 0.76 of the time that they take with Gambit, by the geometric mean (30 December; from
`mbrotZ` 0.16 and `matrix` 0.59 to `deriv` 0.83 and `ctak` 0.96). Three are slower: `tak` 1.05, `wc` 1.15, which reads character by character, and `ray` 1.19, whose structures have fields
declared as flonums: the analysis of our compiler does not follow the procedures that make Gerbil's structures, so each number is still tested.

## The library and the tools (29 December)

Not yet a test in this repository; done by hand with the same stand-in:

- The Gerbil that Tower has built compiles Gerbil's whole library (`std/`), its language packages and its tools from their sources to Scheme, one after the other in
  255 s; the Gerbil that Gambit has built needs 392 s. The contents are the same.
- Tower makes machine code of 2,591 of the 2,596 files that this gives. One of the five others is still open: `std/parser/ebnf` and its stream want
  procedures of Gambit's reader (`macro-character-port-...`) that the stand-in does not have.
- 37 of the 38 modules with C code (`c-lambda`, `c-declare`: sockets, epoll, OpenSSL, zlib ...) compile. `convert.py` turns their C into `define-host` (docs/HOST.md).
  `std/debug/heap` looks into Gambit's own heap and has no meaning here.
- A running Gerbil can load such machine code: as an extension of a program, docs/EXTENSIONS.md.

Open: machine code for all modules with today's Gerbil, loaded by `gxi`, and the library's own tests compared with those on Gambit.

## The HTTP server (30 December)

`bench/gerbil-httpd/server.ss` is a small server on Gerbil's own `std/net/httpd`, unchanged: with its actors, its sockets, its JSON. The same source is built by Gambit (one program from all
modules, the faster of its two ways) and by Tower. Requests per second, medians of 3 rounds of 1.5 s, 64 connections, each answer compared byte for byte, no errors.
Gambit's threads use one core, so for several there are as many processes that share the port (`SO_REUSEPORT`); Tower is one process with as many processors.

| cores | page | Tower | Gambit | Gambit, 256 MB heap |
|--:|:--|--:|--:|--:|
| 1 | `/hello`, connection kept | 55,500 | 55,300 | **56,200** |
| 1 | `/hello`, a connection for each request | **25,400** | 23,200 | 24,900 |
| 1 | `/json`, 100 records | **5,470** | 4,770 | 5,410 |
| 1 | `/file`, 16 KB | **27,500** | 20,500 | 21,800 |
| 4 | `/hello`, connection kept | **175,000** | 174,100 | 172,000 |
| 4 | `/hello`, a connection for each request | **74,100** | 64,000 | 69,700 |
| 4 | `/json` | **17,700** | 13,600 | 16,500 |
| 4 | `/file` | **83,600** | 64,000 | 68,000 |
| 1 | memory | 94 MB | **33 MB** | 425 MB |
| 4 | memory | 148 MB | **80 MB** | 1,684 MB |

Differences of a few percent are within the spread of the rounds: with `/hello` on kept connections all three are the same. **The slowest answers are in places slower with Tower**, 99th percentile, against Gambit and Gambit
with the large heap: `/hello` on one core 3.1 ms against 2.1 and 1.4, `/json` on four 9.2 against 7.1 and 6.6, `/file` on four 2.5 against 2.5 and 1.4; `/hello` on four 1.1 against 1.4 and 0.6. Part of it was the collector, which
stops all processors at once: when it no longer read all constants each time (docs/RUNTIME.md; with some smaller changes to the stand-in), 4.4 ms became 3.1 for `/hello` on one core, and 5.9 became 4.3 for `/file`.
With 16 processors and 200 connections, 800,000 answers in three mixes of pages were right to the last byte.

Clients and server were on one machine of 8 cores, on different ones. Its clock is slow (`hpet`: some 0.8 µs for each reading, one at a time for all cores), and Gerbil's server reads it three times for each request, with both systems.
Gambit's build as one program stops, as two modules of Gerbil define the same C function, `ffi_print_float`: the second, identical one was removed from the generated C, and the build finished by hand.

`TOWER_CORES` says how many processors: 1 is the default in programs from Gerbil. Its runtime and library are mostly ready for several (they lock with `##vector-cas!`), but `create-directory*` for instance is not.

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
