# Extensions: machine code for a running program

`load` can read more than Scheme. A program compiled as an *extension* is machine code in a shared object, and a program that is
running already loads it as if it were source, only without compiling or interpreting anything:

```sh
tower main.scm --extensible -o main     # a program that can load extensions
tower --extension more.scm              # makes more.so
./main                                  # calls (load "more.so")
```

`tower run` and the REPL can load them, too. It is for plugins, for the libraries of a language that is implemented in Tower (Gerbil's
2,600 module files are extensions of its compiler: [GERBIL.md](GERBIL.md)), and for all that would take too long as source.

## What it sees

An extension is a program of R7RS, with its imports:

```scheme
(import (scheme base) (scheme write) (shop stock))
(add! (make-item "pen" (* rate 3)))
(define (greet) "from an extension")
```

- **Libraries are those of the program**, with their state: if `main` imports `(shop stock)`, too, there is one stock. If it does not, they must
  be in the program already for another reason; nothing is loaded behind your back. The compiler sees their source, so calls of their
  procedures are as fast as in the program, small ones are inlined, and arguments are checked against what they really take.
- **Other names are global variables** of the program, as for `eval` in the interaction environment: `rate` above is one of `main.scm`. If nobody has defined such a
  name by the time it is used, that is an error then: `unbound variable: rate`.
- **What it defines is visible** to all that is loaded or evaluated later, and to `eval`. A second definition of a name replaces the first one.
- To load the same file again runs it again.

One thing is refused when it is loaded: `set!` of a variable of the program that the program itself never changes. The compiler has treated that one as a constant,
and may have put its value where the name was. `eval` can redefine it for what comes later ([LANGUAGE.md](LANGUAGE.md)); an extension says so instead of doing half of it.

## What it costs

A module of 3 KB of Scheme takes 0.3 s to compile and has 25 KB. What nobody uses is not in it: helper procedures that were inlined, and strings and constants that
only these had. A definition at top level always stays, as others may want it.

`--extensible` keeps all procedures of the program's libraries, and their names, since nobody knows what an extension will call. So such a program is larger, and
some calls inside it are not as direct as they could be. Without the option `load` of machine code says that a symbol is missing.

## How it works

`compile-r7rs-extension` (src/r7rs-compile.scm) reads the libraries, so that it knows their procedures, macros and record types, but compiles only the program
itself. What refers to a library is an ordinary reference to a symbol of C, which the dynamic linker finds in the program: therefore `-rdynamic`. Global
variables without a definition are looked up by name when the extension is loaded. Its constants have names made of a hash of their contents, so that two extensions do not
take each other's.

`load` knows machine code by its first byte: 127, as in each ELF file, which no text begins with. `%load-module` (runtime/c/module.c) opens it, puts its
symbols, procedures and constants where the collector finds them, and gives its host types their own range of numbers; `%run-extension` (lib/r7rs/environments.scm) then
runs its definitions and expressions in order. A path without a slash gets `./`, as the system would look for it elsewhere otherwise.

Extensions belong to the Tower and to the version of the libraries they were compiled with. Nothing checks that yet: compile them again after a change.

Gambit has had the same for long, with `gsc` and files `.o1`, `.o2`..., and that is where the idea to give `load` both is from.

Tests: `make check-extensions`.
