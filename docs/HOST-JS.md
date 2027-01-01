# JavaScript as a host

**Language: Tower Scheme and core.** For programs compiled to WebAssembly, which run inside a JavaScript engine. All of it works: values, objects, promises, procedures, errors, and the library `(tower js)`.

Tower already has an interface to the language of its host: [HOST.md](HOST.md). A body is tagged with its target, `(c "hypot")`, and nothing else in the forms is about C. So JavaScript gets no interface of its own. It gets a tag, `js`,
and what we know about types and errors stays true.

## What works

```scheme
(import (scheme base) (scheme write) (tower host))
(define-host (hypot (x double) (y double)) double (c "hypot") (js "Math.hypot"))        ; one signature, a body for each target
(define-host (shout (s string)) string (js "s.toUpperCase() + '!'"))                     ; an expression
(define-host (fill! (b buffer) (v uint8)) void (js "b.fill(v);"))                        ; statements
(define-host-constant pi double (js "Math.PI"))
(write (list (hypot 3 4) (shout "hi") pi))                                               ; (5.0 "HI!" 3.141592653589793)
```

    bin/tower --wasm prog.scm            # prog.wasm and prog.js
    node runtime/wasm/tower.js prog.wasm

**Two targets in one file.** Tags, as above, give one procedure two bodies. Where more differs, `cond-expand` chooses whole forms, and what is
not chosen is never looked at ([R7RS.md](R7RS.md#tower-syntax-cond-expand-for-one-target)):

```scheme
(cond-expand
  (,(compilation-target? js)
   (define-host (alert! (s string)) void (js "alert")))
  (,(compilation-target? C)
   (define (alert! s) (write-string s (current-error-port)))))
```

**The body** is read like this. A dotted name is applied to the parameters: so `(js "Date.now")` with none is a call, too. One that begins with a parameter, like `s.length`, is an expression, as in C the name of a parameter is that parameter. A text with `;` or the word `return` is statements. All else is an expression. The text of a constant is an expression.
In expressions and statements the parameters are variables of the same names, which must be names in JavaScript. A `(wasm "...")` body, if there is one, is preferred: it needs no JavaScript.

| Type | In JavaScript | |
|:--|:--|:--|
| `int unsigned int8` ... `uint32`, `size ssize` | number | an argument is checked before the call, as for C; a result must be a whole number in range |
| `long int64 uint64` | BigInt | a result must fit in a fixnum |
| `double float` | number | |
| `bool` | boolean | `#f` is `false`, all else `true`; a result must be a boolean |
| `char char32` | string of one character | |
| `string` | string | copied, from and to UTF-8; may hold `#\nul` |
| `bytes` | `Uint8Array` | **a copy**, for as long as JavaScript wants it |
| `buffer` | `Uint8Array` | a copy, copied back when the call is over, also if it threw |
| `(maybe string)`, `(maybe bytes)` | T or `null`; a result may be `undefined` | `#f` |
| a type of `define-host-type` | the object | opaque to us; see below |
| `js` | anything | an object to us, too: a number as well as a `Date`; `(maybe js)` gives `#f` for `null` and `undefined` |
| `void` | | only for results |

**Objects.**

```scheme
(define-host-type element (js "HTMLElement") (release (js "remove")))      ; class, and what to do at the end: both may be left out
(define-host (element-by-id (id string)) (maybe element) (js "document.getElementById(id)"))
(define-host (set-text! (e element) (text string)) void (js "e.textContent = text;"))
```

`element?` is true of them. If the class is one, a result is checked with `instanceof`. For us an object is a number, and a slot in a table of the loader. The same object of the same type is the same value, so `eq?` works. When our collector
finds that nobody has it any more, the slot is emptied, and the `release` of the type runs; it must not be async, and an exception in it is only printed. Many new objects start a collection, so that the dead ones do not stay.
`(host-release! x)` does it now. A cycle through both sides is never found, as with all pairs of collectors.

**JavaScript never gets a view of our memory.** The collector moves objects, and memory can grow, which detaches all views.

**Waiting.** A result of type `(promise T)` makes the *thread* wait, not the program, and the body is an `async` function:

```scheme
(define-host (fetch-text (url string)) (promise string)
  (js "const r = await fetch(url);"
      "if (!r.ok) throw new Error(url + ': ' + r.status);"
      "return r.text();"))
(parallel (fetch-text "a.txt") (fetch-text "b.txt"))       ; both at once
```

So there is no `async` in Scheme, and no function has a colour. A rejected promise is an error like any other. A `buffer` is copied back when the promise is settled; a thread that has been terminated by then gets nothing back. While threads
wait and others are ready, the program lets JavaScript have a turn about every 10 ms. A promise that is never settled keeps its thread waiting, and the program running.

**Procedures of ours.** A parameter `(function (T ...) R)` takes a procedure, and gives JavaScript a function; `(maybe (function ...))` takes `#f` for `null`.

```scheme
(define-host (sort3 (a int) (b int) (c int) (less (function (int int) int))) string calls-back
  (js "[a, b, c].sort(less).join(' ')"))
(define-host (on-click! (e element) (f (function () void))) void (js "e.addEventListener('click', f);"))
```

The same procedure gives the same function, so `removeEventListener` works. It is kept until JavaScript drops the function (`FinalizationRegistry`), or `(host-release! f)`. The types `T` and `R` are those of the table without `buffer`,
`promise` and `function`.

- **During a call**, as by `array.sort(f)`: the procedure runs at once, on top of the call. The `define-host` needs the flag `calls-back`, as for C; without it the function throws in JavaScript.
  That is so also for a handler that the body sets off without meaning to call it, as `el.click()` or `focus()` do: a page reports the exception and goes on, and the handler has not run. Inside, no thread switch happens (`thread-yield` returns at once; output, and input that is there, are no waiting), so waiting (`sleep`,
  a channel, a promise) is the error "would block in a synchronous call"; leaving by a continuation made outside is one, too, and so is calling a continuation that was made outside this call of the procedure. Those made inside work as anywhere. An error that is not handled inside is thrown in JavaScript; if it comes out of the call, it is raised
  again in Scheme as it was.
- **Later**, as by an event or a timer: a new thread runs the procedure, which may wait; JavaScript gets a promise of the result if it is not `void`, and the promise is rejected by an error.

A program that has given JavaScript a procedure does not end when its last form is done, but goes on while JavaScript holds one, until `(exit)`. (In node, when nothing can call anymore, it ends then.) Only after the last form: if nothing is left to happen while the program itself still waits (for a mutex, a channel, a thread), the error is "the program waits for JavaScript, which has nothing left to do" and the status 70, not 0.

**At once: `(function (T ...) R sync)`.** An event handler that calls `preventDefault`, a getter, a comparator that is kept, the render function of a framework: they are called when the program is not in a call, and the caller cannot
take a promise. With `sync` after the result type, the function answers at once then, too:

```scheme
(define-host (on-submit! (e element) (f (function (element) void sync))) void (js "e.addEventListener('submit', f);"))
(on-submit! form (lambda (event) (prevent-default! event)))
```

When JavaScript has its turn, the program has saved its threads and returned, so nothing of ours is on the stack: the loader enters it, and the procedure runs in a thread of its own, with the parameters of the program. The rules are those of a call:
no other thread runs, threads that it makes or wakes run at the next turn, an error that it does not handle is thrown in JavaScript, and waiting is an error, "would block in a synchronous call", also for a mutex that a waiting thread holds.
Output and files that are ready are no waiting. It may call bodies with `calls-back`, which may call back. During a call, a `sync` function is as any other: a body without `calls-back` cannot call it. After the end of the program it throws.
Without `sync` nothing changes. The two are different functions, also for one procedure. For C, where a callback is always at once, `sync` says nothing.

**Errors.** An exception is an error in Scheme at the place of the call, with the procedure's name and the message: `boom: bang`. `(js-error-object e)`, of `(tower host)`, is what was thrown, a `js` object. A result of the wrong type is an error, too.

**Many texts of one shape.** `(define-host-constant n (js-function (x ...)) (js "..."))` writes the body as a function of these names into
a table `tower$texts` of `prog.js`, and `n` is its number there. One `define-host` then runs them all, and each text costs nothing in
`prog.wasm`. The same text is one function.

```scheme
(define-host-constant greet (js-function (name)) (js "console.log('hello ' + name)"))
(define-host (run1 (n int) (name string)) void (js "tower$texts[n](name);"))
(run1 greet "you")
```

**Two files.** The compiler writes the bodies as ordinary functions into `prog.js`, next to `prog.wasm`; no `new Function`, which many pages forbid (Content-Security-Policy). `prog.wasm` imports them with the types of their parameters, from a module
whose name holds a hash of `prog.js`, so two files that do not belong together are refused at once. A program without `js` bodies writes no `.js`, imports nothing new, and still runs where there is no JavaScript. In node, deno and gjs the loader
finds `prog.js` next to `prog.wasm`. A page imports it and passes it:

```js
import * as js from "./prog.js";
const { status } = await tower("prog.wasm", { js });
```

The option `js` may be a promise, and then the two files are fetched at once instead of one after the other: `tower("prog.wasm", { js: import("./prog.js") })`.
A page can ask for them sooner still, before `tower.js` has come: `<link rel=preload href=prog.wasm as=fetch crossorigin>` and `<link rel=modulepreload href=prog.js>`.
The server must say `application/wasm`, else the program is compiled only when all of it is there, and it should compress the file: most of the time to the start of a
large program is its transfer.

## `(tower js)`

A second layer, written with the first: for code that is known only when the program runs, a REPL, or exploring.

```scheme
(import (tower js))
(define document (js-global "document"))
(js-ref document "title")                       ; => "My page"
(js-set! document "title" "Tower")
(js-call document "querySelector" "h1")         ; => #<js object>, or #f for null
(define add (js-function "(a, b) => a + b"))    ; from text: the page must allow that
(add 1 2)                                       ; => 3
(define clicked (js-procedure (lambda (event) (display "click"))))
(js-call button "addEventListener" "click" clicked)     ; ... and later removeEventListener with the same
(js-await (js-call (js-global "globalThis") "fetch" "a.txt"))
```

Values are converted by what they are, at each call:

| To JavaScript | From JavaScript |
|:--|:--|
| string, character, symbol: a string | a string |
| exact integer: a number, or a BigInt if a number cannot hold it; another real: a number | a number, as an exact integer if it is a whole number that a number holds exactly; a BigInt, if it is a fixnum |
| boolean; unspecified: `undefined` | a boolean; `null` and `undefined`: `#f` |
| bytevector: a `Uint8Array`, a copy | |
| list, vector: an array | arrays and all other objects: `js` objects |
| procedure: a function, as `js-procedure` makes; a `js` object: itself | a function: a `js` object |

A conversion costs a call into JavaScript for each value, more for each element of a list. Where the code is known, a `define-host` with types is many times faster.

## Open

- Several values at once, as for a structure: arrays and plain objects as lists, or `define-host-struct`, whose `js` body would give `{ x, y }`?
- Does `prog.js` contain the loader, so that one `import` is enough for a page?
