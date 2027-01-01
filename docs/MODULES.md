# Modules

**Language: core.** `(use ...)` and `(export ...)` are not Scheme. Scheme programs have `define-library` and `import`; their libraries are compiled with the program: [which language?](LANGUAGES.md)

A module is a file that says what it exports. Another file uses it:

    ;; shapes.scm                                  ;; main.scm
    (export area make-square with-square)          (use "shapes.scm")
    (define-record square side)                    (print (area (make-square 3)))
    (define (area s) (* (side s) (side s)))
    (define (side s) (square-side s))
    (define-macro (with-square s . body)
      `(let ((it (make-square ,s))) ,@body))

    $ tower main.scm -o main            # each module by itself, if it has changed; the library only once
    $ tower run main.scm                # the same modules, loaded into a process that has the library
    $ tower --whole main.scm -o main    # the whole program at once: a slow build, see What it costs

## The language

- `(export name ...)`: at top level, any number of times, variables and macros. A file without it is not a module:
  `include` it. `(export)` is a module used for its effects.
- `(module-name name)`: at the start of the file. Without it, the module has the name of its file, without extension.
- `(use "file" [name ...])`: at top level. The path is relative to the file, as with `include`. With names, only
  these are imported.
- Modules run before the file that uses them, once, in the order of the first `use`. They cannot use each other in
  circles.
- A file's own definitions win over imported names, and those over the library's. Importing one name from two modules
  is an error: say which names you want.
- A variable can be assigned from outside only if its module assigns it too. Others are constants, and may have been
  inlined.

**Full names.** The variable `side` of `shapes.scm` is really the global variable `shapes#side`, whether it is
exported or not. So modules cannot disturb each other, nor the library, and there is nothing to know about linking.
`export` and `use` only introduce short names. The full name can be written anywhere the module is loaded: in a
macro, in the REPL. It follows that two modules of a program cannot have the same name. For `a/util.scm` and `b/util.scm`, one says
`(module-name b-util)`; the error message tells you so.

**Macros** are exported like variables, and are as unhygienic as ever: what the expansion mentions is looked up where
the macro is used, except that names which the module defines or exports mean the module's, exported or not, whatever
the user defines, before or after:

    (define-macro (double-side s) `(* 2 (side ,s)))         ; side is that of shapes.scm

The compiler looks for these names in the quoted parts of the macro, and of the procedures that it calls. For a name that the macro
makes there is `own-name`: `(own-name side)` is the full name, `shapes#side`, whatever the module is called.

Only what looks like a **keyword** is left alone: a name that the macro compares with something, with `eq?`, `case`, `match`, `memq`,
`assq`..., or has in a variable. This macro may use the module's `circle`, and still finds the word in its operands:

    (define-macro (draw what . l) (case what ((circle) `(circle ,@l)) (else `(polygon ,what ,@l))))
    (draw circle 5)                                                     ; (shapes#circle 5)

This is a guess, and there is a way out if it is wrong. If a macro does not find its keyword, say because a procedure of
another file compares it, then compare it in the macro: `(if (eq? what 'circle) ...)`. If a user passes a variable `circle`
of their own to `draw`, and just its name, it is taken for the module's; with `(,(own-name circle) ,@l)` in the macro, the word `circle` is only a keyword, and else what the user wrote.

While it runs, a macro can call the procedures of its own module and of the library, but not those of other modules, which are not there
yet; `include` those. What the file that uses the macro defines makes no difference: if that has a `map` of its own, the macro
still calls the library's.

A definition of the user wins over an imported macro of that name, from there on (see [LANGUAGE.md](LANGUAGE.md)).

**Low-level procedures** ([LOWLEVEL.md](LOWLEVEL.md)) are exported like variables. Others get the whole definition, as
of a macro.

**Exact numbers** ([NUMBERS.md](NUMBERS.md)): a module that starts with `(exact-numbers)` computes with integers of any size,
whatever the files do that use it, and they can use its results. In interfaces, numbers have the syntax of such files; a constant that
would be misread, like a symbol `1/2`, is written in another way.

**Host code** ([HOST.md](HOST.md)): host types are known in their own module only; other modules can pass the values
around. Compiled separately, each module is a C file of its own. In the whole program they share one, and with it all
names of C: do not define a C function `helper` in two modules.

The program means the same in all three modes, but for this, and for one thing: a program that assigns a variable of
the *library*, like `(set! condition->string ...)`, changes what the library itself calls, and what other modules call, only
if all is compiled together (`tower --whole`). The compiler warns. (`%uncaught`, which is there to be replaced, always works. `tower
debug` can trace and stop in all procedures: there, all calls look at the variable.)

A main program with `(hide-program)` at the start of a line is always compiled as a whole. The form says which variables code that
the program evaluates may see: those before it, but not those after it. When modules are linked, all of them can be found by name.
A program that must be whole for another reason can use the form for that.

## What is recorded

For `shapes.scm` the compiler writes, in the directory `.tower` next to it:

    shapes.c           the code, for people
    shapes.o           the same, compiled
    shapes.interface   what other modules need to know
    shapes.parts/      the parts of which shapes.o consists, for the next time

For the main program, `main.scm`, there are three files `main.run*` from `tower run`, the last of them the shared object with all
modules in it, and the files `main.main*` from `tower main.scm`. So a program that has not changed starts without compiling anything,
not even the library's macros are read. (Always compiled again are main programs with host code or C options of
their own, those with warnings, so that you see them again, and R7RS programs with a macro that may read files when it is expanded.)

All that is for the usual way: Tower Scheme, `gcc -O3` and no other options. What is made in another way is in a directory of its own below `.tower`, as `variant` in
src/run.scm says: `core/` or `strict/` (pure R7RS) for another language, `safe/` for code with all tests (`--safe`, the REPL, the debugger), `generational/` for the other
collector, and `options-HASH/` for other options of the C compiler, from `OPT`, `CFLAGS`, `CC` or the command line:

    .tower/shapes.o                                      tower main.scm
    .tower/options-748219354126035621/shapes.o           OPT=-O0 tower main.scm
    .tower/core/options-748219354126035621/shapes.o      OPT=-O0 tower --core main.scm

So one can go to and fro between two ways, and nothing is compiled again; and builds at the same time do not take each other's files. When new options
come, the directories of others for which nothing was made for a week are deleted.

`.tower` is only a memory of earlier work: it can be deleted at any time, and what another version of Tower has left there is
ignored. It does not belong into version control.

If the environment variable `TOWER_CACHE` names a directory, everything goes there instead, for sources in places that
cannot be written. (So does the compiled library, if Tower's own `build/` cannot be written.) The file names then contain a hash of the source: `shapes-123456789.o`. Files are written elsewhere
and then renamed, so several compilers can work on the same modules: at worst they do the same work twice.
Before an object is linked, another compiler may have replaced it, as somebody has saved the source in between. So a compiler links copies of its own
(`hash-and-copy!` in src/run.scm), of the bytes that it has compared with the hash in the interface: what it links is always what it has compiled or checked. (tests/modules/variants.sh.)
In the cache, nothing is ever deleted there; you may delete all of it, or whatever has not been used for long, whenever no compiler is running.

The interface is text, a few S-expressions: the *exports*, the *macros* with the procedures they call, already
expanded, the *primitives* made with `define-primitive`, and *items*: the module's definitions in the core language (`src/expand.scm`), as the optimizer left them,
but only as far as this is of use to others:

    (define shapes#area (lambda area (0:s) #f (prim * ...) #f))      small enough to be inlined: all of it
    (define shapes#draw (lambda draw (0:s 1:port) #f (global shapes#draw) #f))     otherwise its parameters. A body
                                                      that mentions itself is never inlined
    (define shapes#unit '1)                           a constant
    (define shapes#table (prim void))                 has a value, which never changes
    (set-global! shapes#count (prim void))            somebody assigns it

To compile a file that uses `shapes.scm`, these items are given to the optimizer *as if they were part of the
library*: this is what `tower run` has always done with the library itself. It inlines, specializes and checks numbers of
arguments, knowing nothing about modules. Procedures of the library that were not inlined are called directly, as in a whole
program: the name of a procedure in C depends on its symbol alone, and no two symbols have the same one (`procedure-c-name`
in `src/backend-c.scm`: `list->vector` is `f_list_GTvector`, `%list` is `f__list`), and the linker does the rest. Other variables are global variables, found through their symbols when the module is linked
(`runtime/c/module.c`): each access loads the address of the symbol first. The main program of an executable
does without that for its own variables: its symbols are linked first, so they are the ones that all others get.
(Except for names that occur in the library. The compiler knows them all, and makes sure of it when it compiles the library.)

An object is position independent and knows nothing of who uses it, so one serves both for executables (linked) and for
`tower run` and the REPL (in a shared object). An executable starts with the library and the runtime, compiled once
for each set of C options, when first needed, into `build/*.a`; its modules are linked to it when it starts, by the code
that links a module to a running system.

## When is a module compiled again?

The first line of an interface says what the module was made from: the version of the compiler (a hash of the compiler,
library and runtime, made by `make`), the C compiler and its options, a hash of each source file, of each file it takes in with
`include-string` and of each C header (those of the system excepted), and a hash of the interface of each module it uses. If one
of them is not what it was, it is compiled again. Times do not matter, except that of the C compiler's own program: that tells us of a new
version. The line also has a hash of the object, and is written last:
an object and an interface that two compilers have left there at the same time are not taken for a pair. The records of main
programs are of the same kind.

Comments and blanks may change, as long as everything stays on its line. For this there is a second hash of each file with Scheme, of the
data that the reader makes of it and their lines; it is needed only if the first one differs. (With `TOWER_CACHE`, whose
file names depend on the text, a new comment does cost a compilation.)

So a change that others cannot see, in the body of a larger procedure, recompiles one module and the main program. If the
interface changes, those that use the module follow, and so on.

**Only the parts that differ.** We write all of `shapes.c` again, which takes little time; but `gcc` gets it in parts, of about 10 to 30 KB (docs/PERFORMANCE.md),
several at once if there are processors for it (`JOBS`). Each part is compiled to an object of its own, whose name in `shapes.parts/` is a hash of all that
`gcc` makes it from: the part itself, the version, the options. If an object of that name is there already, it is used. Then the
linker joins them to `shapes.o`. So lines inserted above cost one part, that with the data, and a new body two, sometimes three. Main programs and the shared
objects of `tower run` are made in the same way. But if the main program of `tower run` is a single part and there is no `TOWER_STORE`, one command makes the shared object from the C, and no part is kept ([COMPILE-TIME.md](COMPILE-TIME.md#tower-run-after-an-edit)). A part that reads a C header of yours is always compiled, as its text does not say what is in the header.
A module with host code is a single part: `gcc` should inline the C functions, and only one part can have them.

**Side by side.** Before a program is compiled, `compile-modules-ahead!` (src/run.scm) reads which modules it uses, and which these use, and
compiles what is out of date in levels: first the modules that use no others, then those that use only these, and so on; those of one level at the
same time, with as many processes as there are processors (`JOBS=n`: n). Eight modules of 60 procedures that do not use each other: 14 s instead
of 27, on a busy machine with 16 processors. This only prepares: afterwards each `use` asks again whether its module is up to date, as always.

**The executable** is kept, too: `main.main.linked` says what it was linked from, with which options, and has a hash of the file itself. If all
that is still so, there is nothing to do. (With libraries of yours, `-l` or files among the options, it is linked each time, as they may have changed.)

There is no build file: whoever needs a module checks it, after the modules it uses, and has it compiled by another
process running the same compiler. That makes output reproducible without further effort: the compiler always starts from the
same state. Paths are relative to the module, so the same sources give the same bytes, in any directory and order.

## Introspection

Nothing is special. Descriptions of procedures and frames are found by code address, in the program or in one of its
modules. Procedures have their short names and positions like `shapes.scm:5`, relative to the directory of the
module. Separately compiled modules and main programs also contain the source of procedures, which `describe` shows, and for the profiler the line of each call. Traces,
breakpoints and profiles: [DEBUGGING.md](DEBUGGING.md).

## In the REPL

`(use "shapes.scm")` compiles the module if necessary and loads it. If a file has changed, saying it again loads the
new version, together with the modules that must follow; variables of a module that is loaded again start anew.

`(define (area s) ...)` defines a variable of the REPL, and what is typed from now on uses that. The module does not notice.
To replace the procedure of the module, `(define (shapes#area s) ...)`. The rule is the same as for definitions compiled
with `,compile`: *what was compiled together may keep using the old one*, because it calls it directly. So the other procedures of
`shapes.scm` do. Other modules use the new one, unless it was so small that it was inlined there. The REPL says so. For
your own definitions, `,compile` again brings all up to date, and `,compile area` that one and those compiled before that call it; for modules, change the file and use it again.

## Modules loaded into a program that runs

For R7RS and `--gambit` programs: a module is compiled by itself into a shared object, and a program that runs links it in. Neither needs the
other's source. (The same in WebAssembly: [SIDE-MODULES.md](SIDE-MODULES.md).)

    $ tower --with-modules main.scm -o main           # modules can be loaded into it
    $ tower --loadable-module part.scm -o part.so     # against Tower's library alone; part.scm may import libraries
    $ tower --native-abi                              # the hash both carry

In the program, `(load "part.so")` of `(gambit)`, or `%import-modules` of `(tower core)` with a list of paths. A shared object is known by
its first bytes, and is never read as Scheme. `--gambit`, `--cc-option X` and `--ld-option Y` go with both commands; further `.c` and `.o`
files after the source are linked in. (`--base main.scm` is accepted and makes no difference: a module fits any program.)

**What is shared.** Global variables, by name: the module reads, assigns and defines those of the program and of other modules. So in a
program built `--with-modules`, and in a module, no value of an own variable is put into the code, and calls of own procedures look at the
variable; in an ordinary program they do not. Libraries of both (record types, macros, variables) are one: the program has all of its own.

**What is checked**, before the module changes anything:

- The hash: compiler, runtime and Tower's library, C compiler and machine, collector. Both must be equal. It is read from the file before
  it is opened.
- What the module relied on: that the program has each of its libraries, with the same source; that the program assigns no variable of a
  library that may be in the module's code; and that they define no name both.

A module that is refused, or lacks a shared library of C, leaves the program as it was, and can be loaded later: the file corrected, or the
library installed. An error of its top level is raised as itself; what it did until then stays. Two threads that ask for a module run it
once. Nothing is unloaded.

Limits: ELF only. A module that assigns a variable of a *library* does not change what the program and other modules have compiled in.
`(declare (block))` is not looked at: a program with modules loses its direct calls all the same.

## What it costs

**Building.** CPU time, the minimum of 2 interleaved builds (Ryzen 6850U, gcc 16, `-O2`, much other work on the machine), before and
after modules were divided into parts.
`examples/site` has a main program of 35 lines and two modules; the largest, `markdown.scm`, has 308 lines.

| | undivided | runs of gcc | in parts | runs of gcc |
|---|--:|--:|--:|--:|
| `tower fib.scm`, from nothing | 0.69 s | 2 | 0.76 s | 2 |
| ... nothing changed | 0.18 s | 1 | 0.03 s | 0 |
| ... `--whole` | 13.1 s | 7 | 12.6 s | 7 |
| `tower site.scm`, from nothing | 9.1 s | 4 | 10.5 s | 29 |
| ... nothing changed | 0.19 s | 1 | 0.04 s | 0 |
| ... a line with a comment inserted at the top of `markdown.scm` | 6.1 s | 3 | 0.97 s | 2 |
| ... a procedure of `markdown.scm` changed | 6.1 to 7.0 s | 3 | 1.3 to 1.6 s | 3 or 4 |
| ... a new procedure there, and a call of it | 7.4 s | 3 | 1.6 s | 4 |
| ... a procedure of `pages.scm` changed | 3.1 s | 3 | 1.1 s | 3 |
| ... a procedure of the main program changed | 0.81 s | 2 | 0.44 s | 2 |
| `tower run site.scm`, nothing changed | 0.02 s | 0 | 0.02 s | 0 |
| ... a procedure of `markdown.scm` changed | 7.0 s | 2 | 1.1 to 1.5 s | 3 or 4 |

The last run of gcc links. From nothing it is more work, but several parts are compiled at once: with 16 processors `site` is there after 2.4 s, not
6.8 (one build, on a busy machine).

`make` compiles the
library, which takes 40 to 50 s, if its C has changed; for other C options, or exact numbers, that happens when they are first used.

**Size.** An executable contains what it needs of the library ([RUNTIME.md](RUNTIME.md), What gets into an executable): `fib` has 447 KB,
and 445 with `--whole`; `nbody` 507 and 493; fib as an R7RS program, with exact numbers, 903 and 839. A program that looks up variables by names that it computes, or uses `eval-core`, contains
all of the library: 1.5 MB.

**Speed.** Next to nothing, and `--whole` is not needed for it. Instructions of the programs in `bench/` on small problems, counted
one by one, with the library compiled separately, divided by those of the whole program, without the start:

| core language, 16 programs | 1.000 to 1.001 |
|---|---|
| with `(exact-numbers)`, 16 programs | 1.0000 |
| R7RS, 15 programs | 0.998 to 1.0004 |

(The R7RS programs are translations of the others; sha256 is missing, as R7RS has no bitwise operations.) At first, one was at 1.054: word-count,
which calls `assoc`. The procedures of `lib/r7rs/` were not among those that a module calls directly; now they are. The start of such an
executable takes longer: 0.7 ms with exact numbers, 1.1 ms in R7RS (medians of 300 runs of fib, on a busy machine).
Library procedures are inlined as in a whole program, or called at a known address. What remains is the garbage collector, as each
collection also looks at the constants of the library that are in the executable: 0.4% more, when that was still the whole library, for a
program that does little else than allocate.
CPU times at full size show no difference that stays: on a busy machine, nbody was at 1.36 and nqueens at 0.78 in one series, and at 1.05 and
0.98 in the next, longer one; the inner loop of nbody is the same, instruction by instruction. Where code is placed also
moves small programs ([PERFORMANCE.md](PERFORMANCE.md)).

Calls *between modules* do cost something. One that is not inlined loads a global variable, checks that it is a procedure, and passes the
number of arguments, instead of jumping to a known address. A program made for this, whose inner loops call small recursive
procedures of another module and give a closure to one that loops, took 1.18 times as long as the whole program (measured
when modules were new).

**When to use `--whole`:**

- for the last percent, if inner loops call procedures of other modules that are not inlined: measure both;
- if an interpreter in another module is to be specialized ([SPECIALIZE.md](SPECIALIZE.md));
- if the program assigns procedures of the library, and the library itself is to use the new ones.

Where they run, both kinds of executables need the same: see Requirements in the [README](../README.md).
