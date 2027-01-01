# Side modules: a program in WebAssembly loads more of itself

**A design of 29 December 2026. Built so far: steps 1 to 3 of *Order* (but `js` bodies in a module), for programs in R7RS (and `--gambit`).**

    tower-r7rs --wasm --with-modules program.scm -o program.wasm            # modules can be loaded into it
    tower-r7rs --wasm --base program.wasm module.scm -o module.wasm        # a module for it
    (import (only (tower core) %load-module))
    (for-each (lambda (run) (run)) (%load-module (string->utf8 "module.wasm")))

Today all is one file. A Gerbil program that uses HTML carries 51 modules of `:std`, on every page, whether it needs them or not. The aim:

    base.wasm            Tower's runtime, the library (gambit), Gerbil's runtime. Nothing of :std
    std/io/bio/reader.wasm, std/text/markup/html.wasm ...      one for each module, fetched when it is imported, and only once
    app.wasm             the program, a side module like the others

## What they share

| | who owns it | how a side module gets it |
|:--|:--|:--|
| memory, function table (export `funcref`) | the program, which exports them | imports |
| `limit`, `argc` and the other globals of the runtime | the program | imports of mutable globals |
| functions of the runtime (`$pause`, `$call-other`, `make-vector` ...) | the program, which exports all | imports; only those that it calls |
| static data | each module | the loader asks the program for a place (`$place`), and passes the address as imported globals |
| slots of the table | each module | `grow`; the first one is an imported global |
| symbols | the program's symbol table | the module's data has symbols of its own; `_load` looks each name up (`$link-symbol`) and takes the one that is there, else its own becomes the one for all. As `runtime/c/module.c` does. The address is kept in a global of the module |
| variables, so also the procedures of other modules and of the program | the symbol, as everywhere | a load from the symbol, and a call that knows nothing |

So a module does not depend on the addresses of any other, and is the same file for every program with the same interface: it can be compiled once, and cached by its hash.

A module that exports nothing to JavaScript but `_load` returns from it the closure of its top-level forms; the program calls that. So loading needs no
entry point of its own into the program.

**What an address that is not known when compiling costs.** Measured in node 22: a load through an imported immutable global, or through a
mutable global of one's own, takes the same time as one from a constant address (0.53 ns). A direct call of a function of another instance takes about
1 ns more than one of the own instance (which V8 could inline here).

**What a call through a variable costs.** `fib 32` in a module, a program in one file, both in node: direct 46 to 50 ms, through a variable 84 ms in one file
and 100 ms in a module. A loop that calls a small procedure through a variable: 11 ns a turn in one file, 15 ns into another instance.

## What a module may assume

The library is the program's, and the program keeps all of it: a module's compiler reads the same library and may inline its procedures. Those it does
not inline it calls as imports of the program (`entry:NAME`), if neither the program nor the module assigns them: a direct call, and WebAssembly checks that both
sides take as many arguments. All else of the program and of other modules is a variable, and so the program may change it. Direct calls are into the library and
inside of a module only.

## Which pairs fit, and names

A module's compiler reads the interface in the program (`--base program.wasm`, a custom section) and writes its hash into the module; the loader refuses a module
with another one. The hash is of the compiler and Tower's library, the globals and functions of the runtime, the program's libraries, the variables that it assigns
and the names that it defines. A library that a module imports must be in the program, the same.

A module's definitions are variables for all, as with `load`. Where the program defines a name that a library also has, a module means the
program's by it. A symbol in a constant of the module is the program's symbol of that name. A module may not define a
name that the program defines, unless it has a `#` (Gerbil's full names say whose they are): the compiler refuses. Two modules that define the same name share the
variable; nothing checks that yet. Loading a file a second time does nothing.

A thread that waits for a file waits as for a promise of JavaScript. A file that cannot be fetched is an error of who asked, and the next one tries again. A
thread that asks while another one runs the module's top level waits for that. A thread that only calls `thread-yield!` keeps promises from being settled, with
or without modules; one that waits or sleeps does not.

## js bodies in a module

A module may have `define-host` and the rest of `(tower host)`, with the meaning that they have in one file. Its JavaScript is a file beside it,
`NAME.js` beside `NAME.wasm`, which the loader loads as a script file (never by `eval` or `new Function`, so a page with a CSP works); the module's
section `tower-module` names it, with a hash of its contents as its version. The program and all its modules share one bridge: values of JavaScript,
types, texts and callbacks of one are those of all, so texts and types have numbers from their contents and not from their order. A program built with
`--with-modules` has the whole bridge, with or without js bodies of its own. Where a module is loaded at once (`%load-module`), the engine must be able
to load a script file at once (node: yes; a page: no, use `%import-modules`).

## What the collector must know

The static data of a side module are roots, as those of the base are. The runtime keeps a table of them, `[address][bytes]`, and goes through it where it now goes through its own. Descriptions for backtraces stay outside of it. Each module
brings its own table of code, for backtraces and `$note` of functions; to find a function, the runtime looks for the module whose slots contain it.

## Loading

1. The program imports a module: `(load-module "std/text/markup/html")` in what Gerbil's compiler writes. (Not yet: today it is `(%import-modules (list file ...))` of `(tower core)`, lib/modules.scm.)
2. If it is there already, nothing happens. If not, the loader fetches the file *and those it imports, which the build has written into a list*, all at once. The thread waits as for a promise; others run.
3. Each is instantiated, in the order of imports: place for data, slots, symbols, roots. Then its top-level forms run, as those of any program.
4. A module's top level registers it with Gerbil; Gerbil's own loader is not needed.

In a synchronous call from JavaScript nothing can wait: importing there is an error that says so. `tower --wasm --modules` can preload a list.

## What must hold

- **Direct calls inside of a module only.** A module that is loaded later can give a variable a new value, so no code may assume what a variable of another module holds. The base's own procedures are the exception, if they are in its list of constants.
- **The base and the modules belong together**: same version of the runtime, same options. The base has a hash of its interface; a module names the one it was compiled for, and is refused if they differ.
- **The base keeps what modules may ask for.** Without a list that is everything the library exports. A build that knows all modules gives the union of what they name (`--keep`), and the rest goes. Something missing is an error of the
  build, not of the running program.

How it is built: a module says in its section `needs` which names of the library its code mentions, after all passes (they add calls of their own); a
few of them may not be used. The files are built twice: the modules against a whole base, then the base with `--keep` and the union of the sections,
then the modules again. A base made with `--keep` writes the list into its interface, and a module that needs a name outside it does not compile.
In the benchmark (a Gerbil app of ours, 293 names, its 70 modules), with the switches that take out `eval`, names and backtraces, the base goes from 9.97 MB
(1.19 MB with brotli) to 6.18 MB (0.77 MB); without the switches from 15.17 MB (1.96 MB) to 14.46 MB (1.86 MB), because `eval` keeps the library.
- No memory for a module is given back. What is loaded stays.

## eval in a file of the build

    tower-r7rs --wasm --lazy-eval program.scm -o program.wasm     # also with --files or --cold; writes program.eval.wasm

The first file is compiled as with `--no-eval`; `eval`, `load`, the reader, the expander and the environments, with all that only they can reach, are one more file of
the same build, `program.eval.wasm`, loaded when one of them is first called. So static literals work as always. A call in a synchronous call from JavaScript,
where the file cannot be had at once, raises an error; so does a missing file, and the next call asks again.

`eval` sees what it sees when all is in one file: all of the libraries the program is made of, and the program's own variables. What it has of its own are copies
of procedures that the program only calls directly. It may not assign a variable that the program never does (an error that names it), and a definition of such
a name makes a new variable for `eval`: the compiled code goes on with the old one. Gambit differs: it lets `set!` change any global, and a definition by `eval`
reaches compiled code unless that was compiled with `(declare (block))`.
One more: in one file, a procedure of the program can be there for `eval` already before the program has come to its definition; with `--lazy-eval` it is unbound
until then, as a variable is.

## Literals

A program for WebAssembly has its strings and keywords in static data: nothing is made at the start. Not so a program that loads modules
(`--with-modules`) and not its modules: they need the types of strings and keywords as variables, so there the literals are
made at the start, and the compiler says so. To have both is still to be done: the program would export those types to modules by name.

## Order

1. A program and one side module by hand: memory, table, globals, data, symbols, one procedure called each way, an error in it with a backtrace, many collections while its constants are in use.
2. The compiler writes a module: `tower --wasm --module FILE --base base.wasm`; the base writes its interface.
3. Threads wait for a file that is fetched; lists of imports; node and the browser.
4. Gerbil: base with its runtime, each `:std` module by itself, `load-module`. The benchmark as the test: the same output, sizes, times.
5. The union of names, `--keep`.
6. **On demand**: the reader, the evaluator and Gerbil's expander as a second set of files, loaded only when used.

## Minimal transfer: nothing unused, and nothing maybe used but unknown; both on demand

The rule for the program and for each module (Drew, 29 December):

| | where it is |
|:--|:--|
| known to be used | in the file that loads |
| maybe used: reachable, but never seen to run, or reachable only by name, as from `eval` | not in it: a small body in its place, which loads the rest and calls again |
| never reachable | not in the first file either, but findable on demand by name, as evaluated code may ask for it |

This makes one mechanism of steps 5 and 6. Calls into other files go through variables anyway, so a variable can hold a stub until its piece is loaded; reader,
evaluator, expander and the rest of a module are all such pieces. `--keep` then names what must be in the first file, and a missing name is no error if a piece on
demand has it. What tells used from maybe is a coverage profile, a list of names; without one, all that is reachable counts as used. Never stubs: threads,
the scheduler, the paths of errors. A module's initialisation stays whole.

**Step 6, the second set of files.** (a) The reader (`read`, `##read`, `string->object`); (b) Tower's evaluator, what `--no-eval` leaves out, with the names and
tables that it needs; (c) Gerbil's expander, and the macro files (`~1`, `~types`, `.ssi`) of the modules that evaluated code imports, each when asked for, cached
by path and kind.

- Seamless: the program calls `eval`, `read`, `load` or Gerbil's `import` as ever. The program's file has these names with a small body that loads the file, which
  gives the variables their values, and calls again. The thread waits as for a promise; others run. Two at once load it once. `--no-eval` stays for who wants none.
- What `eval` needs of the program itself (names of variables, libraries, source texts; 2.7 MB in the application measured) comes with the files on demand, made by
  the same build. A name that the build has dropped from the program's file is in them, too.
- In a synchronous call from JavaScript nothing can wait: an error that says what to do, and a way to load ahead (`(load-expander!)`, or a list in the loader's options).
- A file that cannot be fetched is an error where the call was; the next call tries again.
- Test: a program that never evaluates fetches none of it (the test counts the files); one that does answers as the program in one file does.

Which files of Gerbil a module is made of, when it runs: `foo~0` or `foo` is code; `foo~1`, `~2`, `foo~bar~1` and `foo~0~types` are for the expander only, as `.ssi`
and `.ssxi` are. What a module needs are the `(load-module "X")` forms of its code at phase 0 only; a module with only macros needs no file.

## The balance: load time and fast actions

Transfers and loads are as small as they can be, **as long as loading on demand does not hurt the use** (Drew, 29 December). For a web application:

- **No waterfalls.** When something is asked for, it and all that it needs are fetched at once, from the lists of imports: one round trip.
- **Not too many small files.** Pieces that are always used together are one file: the build groups them, by the graph of imports and by the profile if there is
  one. To measure: many small files against few grouped ones, in bytes after brotli and in the time to start.
- **Load ahead.** `(preload-module ...)` fetches and compiles but runs nothing, with low priority, so that a program can do it when the page is drawn, when it is
  idle or when the pointer is over a link. Never by itself for everything.
- **Compile while it comes** (`WebAssembly.compileStreaming`), and let the engine keep the compiled code: a file has a stable address, its name has its hash, and
  the server gives it the type `application/wasm`. A second visit does not compile again.
- What runs in an event handler or while the page is drawn is no stub: the profile has it.

Numbers to give: the bytes and files before the first form of the program runs, and the time to it; the delay of the first use of a piece on demand, split into
fetch, compile, instantiate and run; also with a simulated network (40 ms there and back, 20 Mbit/s), as node on a local disk hides the cost.

## Split by use (design, not built)

Measured on the application with one file for each module (node, local disk, the benchmark): more bytes, a later start and a slower run than one
file. Calls into another file go through a variable and nothing is inlined across files; and the program must keep every name of the library. So one file per
module is not the default for an application in production, whose modules we know when we build it.

**What a web application is** (Gerbil's tutorial of web applications, and `gerbil-loader`): JavaScript that imports `.ss` files, compiled by a plugin of the
bundler. `import './counter.ss'` is there from the start; `import('./editor.ss')` is a part for later, and that is where the program says itself where to split.
Exports are JavaScript names; a procedure that JavaScript calls returns a promise, a value is there directly. The plugin is a later step; the output is planned
so that one can produce it:

| file | holds | compiled |
|:--|:--|:--|
| the main one | the runtime, what is used of the library, and all that the static imports reach | as one program: direct calls and inlining across modules, trimmed |
| one for each `import()` | what only it uses | a side module of the main file, with the list of all that it needs |
| shared parts | what several `import()` use | in the main file, or one common file |
| reader, evaluator, expander | see step 6 | on demand |

Without a plugin, or with a profile (a list of names), the files for later are grouped by the graph of imports and by what the profile shows to be used together.
One file for each module stays for development, and for code that is loaded at run time and shared by applications.

What it needs, in this order:

1. The build takes a list of the modules of the main file; else all, which is the one file of today.
2. The names that the other files ask for are kept in the main one, and nothing else (`--keep`): the build reads them from those files before it makes the main one.
3. Where JavaScript or the profile may ask early, the main file holds a stub, which fetches the file and calls again (*Minimal transfer*).
4. `(preload-module ...)`.

What the main file can drop or load later, besides (measured on the branch gambit-size on the trimmed base of Gerbil's runtime, raw / brotli): Gambit's
reader with the infix syntax, about 400 KB / 38 KB, reached only by the variable `datum-reader`; its table of macros and the texts of its errors, within 47 KB /
8 KB; in Gerbil's runtime the read table (about 58 KB of procedures, made at start) and the loader (about 18 KB). Gerbil's expander is not in the base at all.

To pass before this is used: with 40 ms there and back and 20 Mbit/s, the first load of the benchmark takes fewer bytes than the one trimmed file, starts
no later, and open+render is within 5 % of it. A second benchmark is the application of the tutorial, small and public: with Gambit's JavaScript, untrimmed, one
file of 7,166,053 bytes, 936 KB after brotli. It needs procedures as JavaScript functions, which are being built; until then only the sizes of its modules compare.

## The cold file (--cold)

One program in two files. `--cold-record` makes a program that notes which procedures run (`TOWER_PROFILE=names node tower.js p.wasm ...`);
`--cold names` puts the others in `p.cold.wasm`, loaded when the first of them is called: a stub in the first file stands in their slot. A thread
that cannot load it at once waits, and the others run. A line `-name` makes a procedure cold though it ran. A list of such lines alone says what is cold, and everything else is hot: what a library knows of all programs that are built on it. `tests/gerbil/cold-runtime.txt` is one for Gerbil's runtime and our (gambit): what a program of two lines does not call (`GERBIL=directory make gerbil-cold-list` writes it anew). A web app's start runs more of the runtime; `cold-runtime-web.txt` is the list for it. A list's names have none of the numbers that gxc and the compiler make, so another build of the program keeps them; `name 2/5 file.scm` is the second of five procedures of one name from that file. Where the program has another number of them, the one of the list may be any of those as far from its place as the numbers differ, and these are all taken as it says; the build says so. A list of before has no file: it is read too. Names of the list that the program does
not have mean that it is stale: the build says how many of how many, with the first of them, goes on with the others, and is an error only if
it has none of them.

A build removes the files that the build before left beside its first file and that it does not write itself, those that carry that build's digest, and
warns of files of older builds of the same name. It touches no other file.

A big constant table of the top level that nothing assigns, say one of `lib/r7rs/unicode.scm` or a vector of yours, would stay in the first file, as the top level gives the variable its value. With `--cold` and `--no-eval` the compiler makes it a procedure that is not inlined, named as the variable, unless the list says that it is read at a start: then the data go to the second file unless something of the first one needs them. Reading such a table costs a call, so float functions in two files are up to 30% slower; one file and the C back end are as before.

The first file has what its own procedures lead to. A procedure of the second file has a stub only if something in the first one calls it or
holds its slot; the second file fills the other slots when it comes, and its "any arguments" function goes with the procedure. Static data that
only the second file's code leads to is in its data segment, at the address it has anyway: nobody can see it before the file is there. The symbols
all stay in the first file (`string->symbol` must find them), and so do the descriptions of all procedures and what they refer to: a later step.

Both files carry a digest of the two, so that a second file of another build is refused ("the cold part is of another build"): an open or cached
page would else link a new second file to an old first. With `--cold-digest-name` the second is `p.cold.DIGEST.wasm`, so a deploy can keep both
and caches can keep them for ever (the option `cold` of tower.js is the name without the digest). In a page, the program (when `tower` gets its address), a cold file, a file of `--files` or a
module that the network or the server cannot give just now (no answer, a body that breaks off, or status 408, 429, 500, 502, 503 or 504) is asked for
again twice, after about 0.3 and 1 s; all who wait for it share the attempts. The option `retries` of tower.js says how often, 0 for never. Not asked
for again: another status, such as 404, and a file that arrives but does not compile. The script file of a module's js bodies is asked for again in the same way; `import()` does
not say why it failed, so after every failure to load, though not for a file that does not compile or one that has begun to run, and with
`&retry=N` added to its address, as a browser may remember a failure. A fetch that has failed is an error that can be caught,
and a later call fetches again; wanted while that very error is being reported or handled, and failing again, it ends the program with 70. A fetch that
nobody waits for yet and that fails is nobody's error.

Code that runs for long belongs in the first file, so in the profile: from the second file it is some 9% slower (127.6 against 117.5 ms a pass in
node, rendering rich text; it calls the first file across two instances, and copies of small functions do not help). So record twice, the start and
then what the user does first, and split by both (the two lists, sorted and made unique). A small app that starts with a list and renders a note when
it is opened, chromium with 40 ms and 20 Mbit/s, brotli, medians of 7, the second file fetched at idle in the split rows (an earlier loader):

| | to first render | first render | first open |
|:--|--:|--:|--:|
| one file | 1,052 KB | 724 ms | 779 ms |
| split, recorded: the start | 696 KB | 567 ms | 831 ms |
| split, recorded: the start and an open | 855 KB | 637 ms | 766 ms |

**eval on demand.** A program built without `--no-eval`, split by a profile of a run that never evaluates, has the evaluator in the second file, and
`eval` works as ever. What it costs today is in the first file: names, texts and data of the library. The small app above, brotli: 1,649 KB first
against 681 with `--no-eval` (second 961 against 442), start 107 against 77 ms in node, 101 against 82 MB; in chromium as above, first render 1,039
against 573 ms, the first `eval` 534 ms (45 ms when the second file had been fetched at idle), the next under 1 ms. Chromium refuses to compile more than 8 MB at once in a page,
so there a call from JavaScript that cannot wait needs such a second file to be compiled already.

To deploy: build with `--cold-digest-name`; leave the second files of earlier builds on the server for a while, as open and cached pages still ask
for them; serve `.wasm` files as `application/wasm`, which `compileStreaming` needs, compressed with brotli; keep the second file cached for ever, and
have the first one checked on each visit (its name stays).

Never cold: the runtime, low-level procedures, what dispatches on the number of arguments, raising errors, and everything that the wait for the
file refers to. A procedure that JavaScript calls during a call cannot wait. The file is then loaded at once: in node, or where it has been
compiled, without anybody noticing. In a page that does not have it yet, tower.js gets it with a synchronous `XMLHttpRequest`, and says so in the
console with the name of the procedure. **The page stands still for as long as the network takes**, and a synchronous request of a page can have no
time limit: record that procedure (below). A file that is on its way is asked for a second time, with `?sync=1` added to its address, as the
browser's cache would let the second request wait for the first, which cannot go on while the page stands still; so the server must ignore the
query, as servers of static files do. If the file cannot be had at once (404, no network, a `Permissions-Policy` without `sync-xhr`), the call
raises an error that names the procedure. A build without function names (`--level small`, `--no-function-names`) says only its slot; the
build writes `NAME.slots` beside `NAME.wasm`, not for the server, with a line "slot name" for each. Not tested: this in a worker, with the program's
files on another origin, under a `Permissions-Policy` without `sync-xhr`, and in Safari. So the glue of each define-host that calls back, and what takes an
error out of it, are not cold either: for tests/wasm/js-callbacks.scm that is 57 KB of the first file (7 KB with brotli). What the procedures
call that JavaScript is given, only the profile can tell.

Three things may be cold all the same, with what only they lead to (`wasm-may-wait` in src/wasm-cold.scm):

- The report of a deadlock, which shows every thread. It is written when nothing runs, so it waits for the file; if that cannot be had, the
  program ends and says that the file cannot be loaded.
- The report of an error that ends a thread, which runs in that thread and can wait.
- `condition->string`, the text of an error for JavaScript. If a sync function fails while the file is not there, the `Error` of JavaScript has a
  short text made in the first file: the message, and of the irritants the strings, symbols, fixnums and booleans; others only by their type,
  as `#<vector>`, and a character that is not ASCII in a string of an R7RS program as `?`. The full text is written to the console (standard error) once the file has come, at the next time that the program runs;
  once for each short text. The condition itself is kept as always: a handler that gets it later prints it in full.

The top level of the program is not a call that cannot wait either: what it calls may be cold.

So `--cold-record` notes which procedures run during a call from JavaScript (`!name` in the profile): those are never cold, even against a `-name`.
A handler runs only when something fails, so no recording sees it: with a `!` procedure the lambdas lexically in it stay too (not those of `%main`), and so does the
error path as a whole, `raise`, `with-exception-catcher` and the handlers, what they call and the lambdas in all of these. Record the clicks and other events whose handlers are `sync`. One that was not recorded and finds the second file not there makes the page stand still
while the file is fetched, or raises an error in its caller if it cannot be had, so the event's own action still happens; the console says which
procedure was needed, and the program goes on. What raises and reports
errors is never cold.

A list of what ran cannot name a procedure of the library that came, or was renamed, after its recording; one that runs at every start would make
each start wait for the second file. So the procedures of the library which ran at the start of the tutorial's web app (`lib/cold-starts.txt`) are not cold
either, where such a list names none of their name. `tests/gerbil/cold-list.sh` writes that file anew at each release, from the start that
`tests/gerbil/web-start.sh record` records in a browser; `web-start.sh check` fails if the app's start waits.

In a page: tower.js compiles an address with `compileStreaming` (so the server says `application/wasm`), a page preloads the first file with
`<link rel="preload" href="app.wasm" as="fetch" crossorigin>`.

**From which size on it pays.** What `--cold` saves at the start is the bytes that leave the first file, at the speed of the line, and their
compilation on a slow processor. The web app of Gerbil's tutorial at `--level small`, 338 KB with brotli in one file: split, 265 KB first and 109 KB cold
(36 KB more in all), content 13 ms sooner on a 50 Mbit/s line (138 against 151 ms) and 2 to 10 ms sooner without a line or with a processor four times
slower. So for a program of some hundred KB compressed it is not worth a recording and a second file; it is for one whose first file loses some MB.

**When the second file is fetched.** At low priority, once the page has the first one and every other file of the program that is wanted, and has had
a turn to paint (`requestAnimationFrame`, then an idle callback; after 2 s where nothing is painted); at once when a procedure of it is called
(`coldLazy: true`: only then). A call from JavaScript that cannot wait and needs a cold procedure before then fetches it itself (above). The measurements below were made with
an earlier loader, which fetched it as soon as the page had the first one: Chromium with 40 ms and 20 Mbit/s over HTTP/1.1, medians of 5 (the small app; its second file is needed at the start in the second row):

| ms to first render | one file | when needed, or at idle | with the first file | after the first file |
|:--|--:|--:|--:|--:|
| needs only the first file | 813 | 658 | 822 | 643 |
| needs the second at the start | 1,339 | 1,508 | 1,417 | 1,416 |

So it is not fetched along with the first file: over HTTP/1.1 the two then share the line, and a page that needs only the first one gains nothing.
A server that sends by priority may do better with a preload with `fetchpriority="low"` (not measured). A page that needs both at its start stays a
round trip and the stubs' bytes behind one file, so record what every page does first. `coldTrace` says which procedure made a page wait.
The measurements below were made with the second file fetched at idle. The benchmark as a page, chromium with 40 ms and 20 Mbit/s, brotli, medians of 7: one file 1,053,240
bytes to the first render, 1,182 ms, second visit 448 ms; split 854,554 bytes, 1,100 ms, 440 ms; the first action that needs the second file 168 ms
without the idle fetch and 4 ms with it (3 ms in one file). The corpus is synthetic.

## Files by use (--files)

`--files list` puts what only some modules need into files of their own beside the program: program.NAME.wasm. It is still one program with one
digest, and calls are inlined across the files as within one. The list has lines `file NAME [after NAME ...]` and `unit ID NAME`. In the source,
`(%gambit-unit "ID" form)` says which module `form` belongs to (tests/gerbil/modules.py will write it); every procedure made lexically in it is of
that unit. A procedure of a unit without a line, and everything outside units, stays in the first file. So do symbols, keywords, and what two files
both refer to. A call into a file that is not there loads it at once if it can, else the thread waits; `(%wasm-load-file bytes)` asks for one by name.
With `--cold` the cold procedures of a file go into NAME.cold.
A limit: the loader has 8 bits for the number of a file that is waited for, so there should be no more than 255 files, cold ones counted.

In a page a file's cold one is asked for in the same way as the program's (above): not with the files that are wanted, but after them. `tower.preload(["module id", ...])` asks for the
files of an import before it is made, as when a pointer rests on a link: it reads PROGRAM.files.json, fetches, compiles and instantiates them, and runs
nothing. `{ coldTrace: (what, name) => ... }` says which procedure made the program wait for a cold file.

**Measuring memory.** `tower(url, { measure: read => ... })` calls its function once, when the program starts, with a function that returns
`{ memory, collections, live, space }` whenever it is called: the bytes of the memory, how often the program has been collected, the bytes alive after
the last collection (0 before the first) and the size of one of the two spaces. `(##gc)` in the program collects at once. The memory holds, from its
start: 8 MB for arguments of calls with very many of them, the static data of the files, and the two spaces; what no one has touched takes address room
only.

## What the JavaScript bridge needs (with step 3)

A module may have `js` bodies of its own (its own `.js` file): the loader has one table of objects and promises for all, and imports functions for each module. The
runtime parts of the bridge (its globals and `_back`) are in the program whenever it is built for modules, whether it has `js` bodies or not.
