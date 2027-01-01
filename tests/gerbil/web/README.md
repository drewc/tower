# The link step of a Gerbil web app

`link.ss` is a library in Gerbil. It takes the Scheme that gxc made for the target js and gives what `tower` needs. It reads no folders and runs
no programs. It does what `../modules.py` does and writes the same bytes (`test.sh`).

    (link-program modules: m roots: ids)

- `modules`: a table, or a procedure, from a module's path ("app/main", "app/main~0", "std/js") to its Scheme text, (text . file), or #f. Only
  phase 0: no code for macros. The loader file "a/b" says which parts `(load-module "a/b~0")` there are. Only what is reached is asked for.
- `roots`: the modules that the app starts with. Also `std-roots:`, `runtime:`, `files?:`, `merge:`, `locate:` (see the source).

It returns one value, an alist, which `link->json` writes as JSON:

- `program`: the Scheme text for `tower --gambit --wasm`. A module given with a file is an `(include ...)`, else its text is there. A module given
  as text alone is included as `modules/id.scm`, which `includes` names; never is its text put into the program as it is.
- `files`: with `files?:`, the list for `tower --files`, else #f.
- `manifest`: module id to the names of the page files that its import needs. `manifest->json` writes the bytes that `modules.py` writes.
- `imports`: the `import-js` of the app, in source order: `module`, `from`, `names` ("*" or a list), `file` (the page file it is in; none: the first), `dynamic` (a
  `(js-import "./x.js")` of a file, which runs later: relative to the module that wrote it).
- `warnings`, `errors`: `module`, `importer`, `message`. With errors there is no program.

The same input gives the same bytes, whatever the order in a table.

## In JavaScript

`npm/` is the package `@mighty-gerbils/tower` (not published): `await link({ modules, entries, library })` gives `{ files, manifest, preload,
imports, warnings, errors }`, each file `{ fileName, source, kind }` with a digest in its name. `modules` is path to Scheme text; `library`, a
directory with `id.scm` or `id.scm.br` or a function, gives the rest: Gerbil's runtime and std. It runs link.ss as WebAssembly (`wasm.sh`) and
Tower's compiler as WebAssembly: no native tools. `GERBIL=directory npm/build.sh` fills `npm/dist`, with the `--cold` list made from that Gerbil's runtime; `npm/test.mjs` is the tutorial's app through it, `npm/test-imports.mjs` page files, `import-js` and a library of `.br` files. A page starts
the program with `tower(wasm, { js, imports })`: `js` is what the `.js` file exports, `imports` is `{ "module id": { from: module } }` for the
`import-js` of `imports`, the module as `import(from)` gives it; for a `dynamic` one a function `() => import(...)`, which is called when the
program gets there.

Not yet: page files whose `import-js` come from a function, the address of the `.wasm` apart from that of the `.js`, the command `gerbil web`.

## A new web app (a prototype: `gerbil-web` is not published)

You need node 22 or later, or bun. No Gerbil, no C compiler.

```sh
npm create gerbil-web my-app
cd my-app
npm install
npm run dev
```

Open the address that it prints, `http://127.0.0.1:8080/`. The first start compiles for some tens of seconds. Then change `src/app.ss` and save:
the page reloads with the change in a few seconds, and an error of the build is shown on the page and in the terminal.

- `index.html` is the page. It has one `<script type="module" src="./src/main.js">`.
- `src/main.js` only imports: each `.ss` file is a module that the app starts with, the rest is JavaScript.
- `src/app.ss` is Gerbil. `(import :std/js)` gives JavaScript: `\x` in infix syntax is the Gerbil `x`, `(js! "..." a)` runs JavaScript.
- `public/`, if there is one, is copied as it is.

Once the page is quiet `serve` loads the compiler, so that the first save costs what later ones do. `npm run dev` does not make what `build` makes. It builds an open base once (Gerbil's runtime and std, about 9 MB, only ever on this machine) and each module of the app beside it, so
that a saved file is compiled alone: about 1 s from the save to the page, which reloads. A change that could make another module stale changes that module's compiled text, and it is compiled
too; a change under the base makes all anew; what the open build refuses (a module's definition of a name the base has) is built sealed, as by `serve --sealed`. What `serve` shows must be
what a clean `build` shows: `test-serve-edits.mjs` makes random edits and compares.

`npm run build` writes `dist/`, and `npm run preview` shows it here: put it on any server that sends `.wasm` as `application/wasm`. `serve --port N` changes the port, `--host H` lets
other machines in (by default only this one). If you use Vite already, stay with it and `gerbil-loader`.

## How it is made

`create/` is `create-gerbil-web`, a few KB that only write the files of `create/template/`; `gerbil-web new` is the same. `web.mjs` is `build`, `serve` and `preview`: gerbil-scheme compiles (through gerbil-loader, with its cache), `link()` makes the WebAssembly, and
nothing native runs. `GERBIL=directory sh cli/pack.sh OUT` packs `gerbil-web` for a try; it carries the Scheme sources of Gerbil's runtime and std
until gerbil-scheme ships them (`--runtime`, `--std` name others). `test-web.mjs`, `test-serve.mjs`, `test-serve-safety.mjs` and
`test-serve-edits.mjs` start what it made in Chromium.

gxc as WebAssembly (`gxc.mjs`, `gxc-driver.ss`) compiles the modules when its image is there: `--gxc DIR`, else `GERBIL_WEB_GXC`, else the package
`gerbil-gxc` of the project. Then gerbil-scheme, gambit-scheme and gerbil-loader are not loaded, and need not be installed. With none of these, or with
`--no-gxc`, gerbil-scheme's compiler in JavaScript compiles them. The image is made by `../gxc/build.sh` from a built Gerbil; nothing of it is
published. Both ways give the same code but for generated numbers and line layout. It does not yet build with a Gerbil that has `gerbil/compiler/js`
(newer than 72a47718a): that reads Gambit's own library as std/js is compiled.

An error in a source file is shown as file:line:column, the line with a mark under the column, then the message, in the terminal and on the page. Lines
and columns count from 1, the column in characters. The places are those of gerbil-scheme's LOCATE (its branch scheme-error-location): the JavaScript way
needs a gerbil-scheme with that branch; `tests/gerbil/gxc/build.sh` puts the same code into the image when the Gerbil it is given has it, and until then
gxc-driver.ss finds places with its own, which has none for a relative import of a file that is not there or a name from a macro's template. With gxc as
WebAssembly an error raised while expanding has no place, and a form that is not closed is said to be where the file ends, not where the form starts.
`test-errors.mjs` tries it; with `TEST_ERRORS_ALL` set it asserts the places that only LOCATE finds.

## The two files of an app's own

A build splits the program in two by a list of what runs at the start; ours is that of the tutorial's app. An app can record its own, with `link()` (`coldRecord`,
`coldList`) or `gerbil-web build`: build with `--cold-record`, open the app, use what it does at its start, and take the list from the console,
`copy(towerColdList())`, into a file; then build with `--cold-list` that file. The first file then has what the list names and what the start of our own
app ran. A development build says what a start waits for with `--trace-waits` (the names make it larger); `serve` makes one file, where nothing waits.
