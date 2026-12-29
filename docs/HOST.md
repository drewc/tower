# Host code

**Language: Tower Scheme and core.** The examples are in the core language. In Scheme it is the extension `(tower host)`: programs without imports have it, others import it, with [small differences](R7RS.md#tower-host). [Which language?](LANGUAGES.md)

A program can call code written in the language of its *host*, and be called by it. For the C target
that is C: libraries, the operating system, or a few lines written in place. Nothing in the interface is
about C, except the text of the bodies, which is tagged with the name of the target. (To write fast code on bytes and
words that is for all targets, and in our own language, see [LOWLEVEL.md](LOWLEVEL.md).)

1. [Tutorial](#tutorial)
2. [Reference](#reference)
3. [Callbacks: the rules](#callbacks-the-rules)
4. [How it works](#how-it-works)
5. [Another target](#another-target)
6. [Why it is like this](#why-it-is-like-this)

## Tutorial

### Calling a function

```scheme
(host-declare (c "#include <math.h>"))
(define-host (hypot (x double) (y double)) double (c "hypot"))

(hypot 3 4)      ; => 5.0
(hypot 'a 4)     ; error: hypot: x is not of type double: a
```

`hypot` is now an ordinary procedure: it can be passed to `map`, and its arguments are checked. When its arguments
are known to be flonums, a call costs what it costs in C.

The body can also be an expression that uses the parameters by name, or statements:

```scheme
(define-host (cube (x double)) double (c "x * x * x"))

(define-host (count-byte (s bytes) (b uint8)) size
  (c "size_t n = 0;"
     "for (size_t i = 0; i < s_length; i++) n += s[i] == b;"
     "return n;"))

(define-host-constant page-size int (c "getpagesize()"))
```

Several strings are several lines. If the C compiler finds a mistake, it reports the line of the Scheme file.

### Strings and memory

A `string` is a C string, valid during the call. `bytes` is a pointer and a length, `s` and `s_length` above.
`buffer` is the same for memory that C writes to:

```scheme
(define-host (read-some (fd int) (to buffer)) ssize (c "read(fd, to, to_length)"))
```

Results of type `string` are copied. If C has allocated the result for us, `(owned string)` releases it after that.
If it may be null, `(maybe string)` gives `#f`:

```scheme
(define-host (getenv (name string)) (maybe string) (c "getenv"))
```

### Objects of the host

```scheme
(define-host-type file (c "FILE *") (release (c "fclose")))
(define-host (open-file (path string) (mode string)) (maybe file) (c "fopen"))
(define-host (get-byte (f file)) int (c "fgetc"))
```

`open-file` gives an opaque value for which `file?` is true. When nothing refers to it anymore, the garbage
collector has `fclose` called. `(host-release! f)` does it now. After that, `(get-byte f)` is an error, not a
crash.

A structure is a type with fields:

```scheme
(host-declare (c "struct point { double x, y; };"))
(define-host-struct point (c "struct point") (x double) (y double))

(define p (make-point 1. 2.))
(set-point-x! p 5.)
(point-x p)     ; => 5.0
```

### Being called

A parameter of type `function` takes a procedure, and gives C a pointer to a function:

```scheme
(define-host (qsort! (v buffer) (n size) (compare (function ((ref double) (ref double)) int))) void
  (c "qsort(v, n, sizeof(double), (int (*)(const void *, const void *))compare);"))
```

`(ref double)` says that C passes a pointer to a double, and that we want the double. The procedure can do
anything: allocate, signal an error, escape through a continuation, wait for another thread.

For libraries that keep a function pointer, define a procedure with a name in C:

```scheme
(define-for-host (on-event (code int)) int (c "on_event")
  (print "event " code)
  0)

(define-host (run-events (l event-loop)) void calls-back
  (c "set_handler(l, on_event); run(l);"))
```

`calls-back` says that during this call C may call us. It is implied by a parameter of type `function`.

`at-load` says of a call without parameters that it is made while its module is loaded, as a constant is asked for. Where there is no C compiler,
as in what `eval` expands, it gives 0; every other call of C is an error there.

### Waiting

During a host call, this processor (one of the OS threads that run green threads) does nothing else, and a
collection has to wait for the call to return. That is right for calls that take microseconds. For those that take
longer, say so:

```scheme
(define-host (compress (from bytes) (to buffer)) int blocking (c "..."))
```

Now others can collect garbage meanwhile. The processor is still occupied. To wait for thousands of sockets, use
non-blocking calls and `(wait-for-input fd)`, as `examples/http.scm` does. If another thread may be waiting for
`fd`, close it with `(%close fd)`, which wakes that thread up; `close` in C does not.

`(wait-for-input fd seconds)` gives up after that time, with the result `#f`; but not if the input is there by then and only nobody
had time to look. `bench/http/sockets.scm` shows how to use all this for sockets: accept, receive, send and send a file, with time limits.

### Libraries

```scheme
(host-link (c "-lz"))
```

`bin/tower` also passes on `-l -L -I -D` and files `.o .a .so`.

### Crashes

A wrong pointer in C can end the whole program. Then it says where that was, as far as it can know:

```
error: segmentation fault, in or after the host procedure poke (prog.scm:3)
```

This is the last host procedure that this processor has called. If that one has returned, it may still be the one to
blame, for having written where it should not. What was printed before is written, also to files that are open, unless
another thread is using the port, or may be moving things: a `blocking` call does not stop the others. The exit
status and the core dump are those of the crash. So with `gdb` or a sanitizer, you see what you would see
without us. A program that has a handler of its own for the signal, installed by its C code, keeps that.

### In the REPL

All of this can be typed at the REPL. It takes a moment, as the C compiler runs:

```
> (define-host (getpid) int (c "getpid"))
> (getpid)
48213
```

If C code has a mistake, its definitions are forgotten; correct them and go on. A type or a procedure with a C name can
be defined again. Each input, or file loaded with `,load`, is compiled on its own, so `static` variables of C are only
shared between definitions of one file.

Complete programs: `examples/sort.scm`, `examples/gzip.scm`, `examples/http.scm`.

## Reference

### Forms

They are definitions, for the top level or a body. A *body* is `(target "text" ...)`; there may be several, for
different targets. Without one for the current target, the program does not compile.

    (define-host (name (parameter type) ...) result-type flag ... body ...)       flags: blocking calls-back at-load
    (define-host-constant name type body ...)                                     evaluated once, here
    (define-host-type name body ... [(release body ...)])                         defines name?
    (define-host-struct name body ... (field type [body ...]) ...)                make-name name? name-field set-name-field!
    (define-for-host (name (parameter type) ...) result-type [(if-escape value)] body  e ...)
    (host-declare body ...)                                                       includes, types, functions...
    (host-link body ...)                                                          options for the linker

The text of a function in C is

- one name: a function (or macro) to call with the parameters. If it is the name of a parameter, that parameter;
- without `;`: an expression;
- with `;`: statements, that `return` the result if there is one.

So the value of a variable `count` is `(c "(count)")`. Constants are always expressions. In C, names of parameters
have `_` for each character that cannot be in a name: `max-size` is `max_size`.

In `define-host-struct`, a field is `it->field` unless a body gives another expression, as in `(is-on bool (c
"it->flags.on"))` or shorter `(is-on bool (c "flags.on"))`. Fields are numbers, `bool`, characters or pointers; the
latter may be null, and are borrowed: the structure does not keep them alive.

### Types

| type | in C | value |
|---|---|---|
| `int unsigned long size ssize` | the same, `size_t`, `ssize_t` | fixnum, in the range of the type |
| `int8 int16 int32 int64 uint8 uint16 uint32 uint64` | `int8_t`... | |
| `double float` | the same | any number; results are flonums |
| `bool` | `bool` | `#f` is false, all else true |
| `char` | `unsigned char` | character up to `#\xFF` |
| `char32` | `uint32_t` | character |
| `string` | `const char *` | string without `#\nul` |
| `bytes` | `const unsigned char *x`, `size_t x_length` | string |
| `buffer` | `unsigned char *x`, `size_t x_length` | string, which C may change; only for parameters |
| `pointer` | `void *` | any host value |
| *name* | the type given to `define-host-type` | a value of this type |
| `(function (type ...) type [(if-escape v)])` | pointer to a function | procedure; only for parameters |
| `(ref type)` | `const` pointer to a number, `bool` or `char` | what it points to; only for parameters of callbacks |
| `any` | `word` | anything, as it is: see VALUES.md and `runtime/c/word.h` |
| `void` | `void` | only for results |
| `(list (name type) ...)` | each `name` is a pointer to where the result goes | list; only for results |

A body with a result `bytes` returns `(struct host_bytes){ address, length }`.

Qualifiers:

| | |
|---|---|
| `(maybe T)` | `#f` for the null pointer. Without it, a null result is an error, and `#f` is not accepted |
| `(owned string)` `(owned bytes)` | result: call `free` after copying it |
| `(borrowed T)` | result of a type with `release`: it belongs to somebody else, never release it |
| `(consumed T)` | parameter of a type with `release`: C takes it over. The value is as if released |

### Errors

Wrong arguments, null results, and integers that do not fit in 61 bits signal a condition like that of any
primitive: its kind is the name of the procedure, and `condition->string` gives, for example, `read-some: fd is not
of type int: "x"`.

### Host values

    (host-value? x)       of any host type
    (host-address x)      a fixnum; 0 if released
    (host-release! x)     release it now; nothing if that is done already. Error if its type has no release
    (host-released? x)

Release functions run on any processor, after a collection, or by `host-release!`. They must be quick and cannot
call back. A program that ends does not release what is left. The collector does not know how large host objects
are, so do not count on it when they are large or few: release them yourself.

A value can be released by one thread while another passes it to C. As with `free` in C, that is for the program to
avoid.

### Things to know

- *Pointers into strings* are valid during the call only. To give C memory that stays, allocate it in C
  (`examples/gzip.scm`).
- *`errno`* must be read in the same body: before the next call, anything may run, on another OS thread. Bodies are
  compiled with `-fno-math-errno`.
- *Data for callbacks.* Many libraries pass a `void *` of yours to callbacks. Do not make it an address of a value,
  which moves. Either let the procedure be a closure, or keep a table and pass the index.
- `any` is refused in calls that block or call back, because the value may move during the call. In others, do not
  keep it.
- R7RS programs `(import (tower host))`, see [R7RS.md](R7RS.md#tower-host). What differs there: strings are converted, and
  `bytes` are bytevectors.
- Macros run in the compiler, so they cannot call host functions of the program. The seed interpreter does not know
  these forms.
- `CFLAGS=... bin/tower` adds options. `bin/tower -g` checks host code too, with the address and undefined
  behaviour sanitizers.

### Costs

Nanoseconds for each turn of a loop that makes the call, the best of several runs on a busy machine: good for
comparison only. The last column is the same with Gambit's `c-lambda` and `c-define`.

| | in C | here | Gambit |
|---|---|---|---|
| empty loop | | 0.6 | |
| function that adds two doubles, arguments known to be flonums | 1.5 | 2.2 | 14 |
| the same, arguments of unknown type | | 5.7 | |
| `hypot`, arguments known to be flonums | 19 | 19 | 25 |
| `int` to `int` | 1.5 | 2.0 | 12 |
| `strlen` of 12 bytes | | 11 | 36 |
| 12 bytes in, string out | | 23 | |
| `blocking` | | 33 | |
| call that can call back, but does not | | 18 | |
| each callback | | 19 | 96 |
| call, and escape from its callback | | 68 | |
| call whose callback waits, so that other threads run | | 680 | |

**Large programs.** The compiler divides a program into parts that gcc compiles side by side. Host code is in one of them, and gcc inlines calls of
it only there. So a program with host code stays one part up to 300,000 characters of C, which is some 10,000 lines of Scheme; a larger one is divided, and calls
of host functions from other parts are then calls, not inlined. The text of `(c "expression")` is a function, too.

## Callbacks: the rules

During a callback the C stack holds the host function that called us, which knows nothing about continuations,
threads or a collector that moves things. These rules follow.

1. **When.** C may call us only during a call declared `calls-back` (or that has a `function` parameter), and from
   the OS thread that made the call. A pointer to an argument is valid only until the call returns. If the same
   function is called recursively, the pointer means the procedure of the innermost call. Procedures made by
   `define-for-host` can be called during any call that is declared so.

   *Breaking this rule ends the program*, with a message that says who and why (`fatal: ...`, status 70): there is
   nobody to whom an error could be reported.

2. **Moving.** Nothing to do. C never sees an address that changes: strings that could move are copied for the
   call, and a `buffer` is copied back at the end, also if the call is abandoned. A callback sees the old contents
   of a buffer that C is working on.

3. **Leaving.** A callback can be left through a continuation captured outside, and by an error caught outside.
   This abandons the host function, as `longjmp` does: memory it has allocated is lost, locks it has taken stay
   locked. Fine for `qsort`. For a library with state to restore, say what to return to it instead:

   ```scheme
   (define-host (each-row (db sqlite) (query string) (f (function (row) int (if-escape 1)))) int (c "..."))
   ```

   Now the function pointer returns 1 to C, which can stop in good order; all further callbacks return 1 at once;
   when the host function returns, its result is dropped, and we go where we wanted to go.

   A C++ exception must not leave a callback: catch it in the C++ code that Scheme calls. Otherwise the program ends (`terminate called ...`).

4. **Coming back.** A continuation captured inside a callback can be used, any number of times, until the callback
   returns. Then the C stack it belongs to is gone, and using it is an error: `the callback this continuation
   belongs to has ended`.

5. **Errors.** Handlers run at the point of the error, inside the callback, as everywhere. `try` outside leaves it:
   rule 3. A result of the wrong type is an error of the procedure `define-host` made.

6. **Threads.** A callback can wait: for a mutex, a channel, a file, `sleep`. Other threads go on meanwhile, on
   another C stack, in any order. The thread itself goes on only on the OS thread it was on, as C libraries expect.
   A callback is never interrupted because its time is up, so a long computation in a callback keeps one processor.
   A thread that waits forever inside a callback is never collected.

7. **Depth.** There can be 1000 calls that call back inside each other. Beyond that, the error `too many host calls
   inside of each other`. Recursion that does not go through C is not limited.

## How it works

The target independent part is `src/host.scm`: it parses the forms, checks the types, and notes in a few lists what
the back end needs. The forms are macros. `(define-host (f (x int)) int (c "g"))` becomes

```scheme
(define (f x) (%host:f x))
```

where `%host:f` is a new primitive, or a new runtime procedure. The rest of the compiler treats it like all others:
`f` is inlined, results have types, results known to be flonums stay in registers.

`src/host-c.scm` generates for each function a C function `c_f`, whose parameters have neutral types so that it
does not depend on `word.h`, and in which the text of the program is compiled with nothing visible but
`runtime/c/host.h`, whose names all start with `host`.

**Direct calls.** If a function does not block or call back, and does not return a string, its call is an
expression in the middle of a segment: check, convert, call, convert. Nothing can happen in between: no collection,
no other thread on this processor. So arguments need no protection.

**Other calls** are segments of their own, `h_f`, which call an ordinary C function, `call_h_f`. That one makes a
`struct host_call` on the C stack (`runtime/c/hostcall.h`), linked in a list that starts at the processor. Its
arguments are roots of the collector. If the call blocks, the processor counts as stopped until the end of the
call.

**Callbacks.** A segment is a C function that ends by jumping to the next one. So a callback pushes a frame that
returns to `rt_callback_end`, and calls the code of the procedure as a C function: when the frame is returned to,
`rt_callback_end` just returns.

The callback has a number, its *level*, and continuations remember the level they were captured at. A continuation
of another level cannot be entered at once: the C frames in between must go. `rt_continue` leaves a note in the
`host_call`, and returns to C, as if the callback were over. There, the generated function finds the note, and
either returns the `if-escape` value, or does a `longjmp` to `call_h_f`. That returns to its segment, which starts
again with `rt_continue`, one level further out.

**Crashes.** Before each call, the name of the procedure is stored in the processor (`vm.calling`), one instruction. The
handler of the signals runs on a stack of its own, as that of C may be what is used up. It only calls `write`, first
for the message. Then it reads the buffers of the ports, which nobody can move: a collection waits for all processors that are not in a `blocking`
call. During the handler the signal is blocked; so if memory is in such a state that this crashes too, the system ends the program.

**Waiting in a callback.** The host call is *parked*: the processor switches to another C stack (`swapcontext`),
made when first needed, and runs other threads there. When the thread is made ready, it goes to a list of that
processor, instead of a queue from which others could take it; when its turn comes, the processor switches back.

**Release.** The collector looks at the table of values to be released when it is done. Those that were not reached
are taken out, and the processor that started the collection calls their release functions, after the others have
gone on.

**The REPL** evaluates programs without a back end. For each new operation `%host:f`, it compiles a procedure that
does just that, loads it as a module (`runtime/c/module.c`), and tells the evaluator that this is how to do
`%host:f`. The rest of the program is evaluated as always.

**Modules.** Host types and procedures called by C have numbers, which are small constants in the C code. A module
compiled separately starts from 0, and learns when it is linked where its numbers begin (`runtime/c/module.c`).

**Building.** The options of `host-link` are in a comment on the second line of the C file, where `bin/tower` finds
them.

The tests (`make check-host`) run with a heap check at every collection and 30 times smaller blocks; in `make check-long`, also with
the address and thread sanitizers.

## Another target

*WebAssembly* has no other language to write bodies in. There the body of a procedure or constant is one expression in the core language, with the
operations of the compiler, and the parameters as variables:

```scheme
(define-host (rename (from string) (to string)) int (c "rename(from, to)") (wasm "(%change-files 3 from to)"))
```

Strings are converted, as bytes; that an argument has its type shows only when the expression uses it. A declaration has the body `(wasm "")`, as there is nothing to
declare. Types, structures and procedures for the host are not possible: an error says so.

A back end for JavaScript would provide, in `src/host-js.scm`:

- `host-target`, the tag: `js`. Then `(js "Math.hypot")` is chosen instead of `(c "hypot")`;
- `(host-struct-forms name text fields)`: what `define-host-struct` stands for. For JavaScript, `make-point` could
  give `{ x, y }`;
- code for the operations `%host:...`, that `find-host-function` tells from others: name, parameters, types, text.
  The conversions are its own: a `double` is a number, a `string` would be decoded, `bytes` a `Uint8Array`,
  `function` a JavaScript function;
- `%host-set-type` and `%host-set-export`, which tell the runtime about type descriptors and about procedures the
  host can call;
- something for `host-links`: imports.

What the types *accept* is the same everywhere: `int8` is -128 to 127 also where there is no such type. A program
has one signature and several bodies:

```scheme
(define-host (now) double (c "...") (js "Date.now() / 1000"))
```

Declarations and constants with only a `c` body do not compile for another target: better than code that is
silently missing. `blocking` can be ignored where there is a single processor. Rules 3 and 6 are the difficult ones
for a target with its own stack; it can refuse what it cannot do, with an error.

## Why it is like this

*Compared with Gambit's `c-lambda` and `c-define`*, which were the reference:

- parameters have names, which appear in error messages and in the text (instead of `___arg1`); statements `return`
  (instead of `___return(...)`);
- a call is as fast as a call in C, because it is not a procedure call of its own but an operation known to the
  compiler;
- `string` refuses `#\nul`, and null is an error, unless one says `maybe`. In Gambit the choice is among a number
  of types, `char-string`, `nonnull-char-string`...;
- a procedure can be passed directly, closures included. `c-define` makes only procedures with a C name; for
  libraries that need such a name there is `define-for-host`;
- `bytes` and `buffer` pass memory with its length, with no need for still objects or macros to find the address of
  the body;
- the type of a parameter or result says who owns it (`owned`, `borrowed`, `consumed`), and host values do not
  survive their release.

*Decisions that could have been different:*

- **Escapes return through C** instead of only jumping. `longjmp` alone would be simpler, but most libraries are
  not written for it. With `if-escape`, the author of the binding decides, who knows the library.
- **Callbacks can wait**, each on its own C stack. The first version ran other threads on top of the same stack.
  That was simpler, but a thread could only go on after all those above it, so correct programs could end in a
  deadlock. Forbidding to wait would mean that a callback cannot use a mutex, nor print, one day.
- **`blocking` is explicit.** Doing it for all calls would cost 30 ns for each. Guessing is not possible.
- **Fatal errors** for callbacks at the wrong time, instead of undefined behaviour or a mechanism that would queue
  them. The latter could be added for OS threads made by libraries (audio, for example).
- **Copies.** Strings shorter than 128 KB may move, so calls that block or call back copy them. Not copying would
  need objects that can be pinned, which the collector does not have, on purpose.
