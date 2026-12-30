# The core language

**Language: core.** Not Scheme, though it looks like it: [which language?](LANGUAGES.md)

This is the **core language**: the small, strict, dynamically typed Lisp in which the
compiler, the run-time library and the R7RS layer are written. It is Scheme-like, with
deliberate simplifications (strings are bytes, overflow is an error, macros are not
hygienic). For Scheme proper, R7RS-small, see [LANGUAGES.md](LANGUAGES.md). This document is the contract between the C seed interpreter, the
compiler, the evaluator and the libraries.

## Syntax

Scheme data syntax: lists, dotted pairs, `#(vectors)`, `"strings"` (escapes
`\n \t \r \\ \" \0 \xHH;`), characters (`#\a #\space #\newline #\tab #\return
#\nul #\xHH`), `#t #f`, integers, `#x` hex integers, decimal flonums (`1.5
-.5 1e10 +inf.0 -inf.0 +nan.0`), quote/quasiquote/unquote/unquote-splicing
shorthands. Comments: `;`, `#;datum`, nested `#| |#`. `[ ]` are the same as
`( )`. Symbols are case sensitive and end at whitespace or one of `()[]";'`.
Between bars a symbol can have any characters, `|a b|`, with the escapes of strings and `\|`; `write` puts them where they are needed. The seed interpreter does not read them.

## Data

| type | notes |
|------|-------|
| fixnum | 61-bit signed. Overflow is an **error**, never a wrong answer. No bignums. |
| flonum | IEEE double |
| char | a code point |
| string | a mutable sequence of **bytes** (UTF-8 by convention); also serves as byte vector |
| symbol, pair, `()`, `#t #f`, vector, procedure, record | |
| void, eof | `(void)`, `(eof-object)` |

Only `#f` is false.

## Core forms (built into every implementation)

    (quote d)  (if c a [b])  (set! x e)  (lambda params body...)  (begin e...)
    (let ((x e)...) body...)  (let name ((x e)...) body...)  (letrec ((x e)...) body...)
    (define x e)  (define (f . params) body...)
    (define-macro (name . params) body...)     ; top level only
    (include "file")                           ; top level only, relative to the including file
    (include-library "regexp")                 ; top level only: a part of the library that not everybody needs, see REGEXP.md
    (include-string "file")                    ; an expression: the contents of the file when we compile, a string
    (use "file" [name...])  (export name...)  (module-name name)     ; top level only, see MODULES.md

- `params` is a list, dotted list or symbol (rest arguments).
- `(define ...)` at the start of a body behaves like `letrec*`. `letrec` is `letrec*`.
- `(if #f #f)`, `set!` and `define` return void.
- **Evaluation order is defined**: operator, then operands, left to right; let bindings in order.
- Tail calls are proper. Recursion depth is limited only by memory; when that is used up, there is an error that can be handled
  (kind `memory`, see RUNTIME.md).
- A macro is a procedure from the unevaluated operands to a new form.
  Unhygienic; use `(gensym)`. The result is expanded again. A local variable
  shadows a macro or core form of the same name.
- `begin` at top level splices, so macros can expand to several definitions.

`(specialized e)`, `(as-known e)`, `(as-unknown e)`, `(as-named name e)` have the value of `e`; the compiler evaluates `e` in
advance as far as it can. A file whose first line is `#lang name` is written in the language that `name.scm` defines. See SPECIALIZE.md.

Everything else (`cond case and or when unless let* do quasiquote
define-record while assert match`...) is a macro in `lib/macros.scm`, written
using only the core forms above.

`(define-record point x y)` defines `make-point point? point-x point-y
set-point-x! set-point-y!`.

A procedure that does something else for each number of arguments:

    (define area
      (case-lambda
        ((side) (* side side))
        ((a b) (* a b))
        ((a b . more) (error "too many sides:" (append (list a b) more)))))

The first clause that fits is taken; if none does, that is the usual error, and says what each takes: `wrong number of
arguments: #<procedure area shapes.scm:2> takes 1 argument (side), or at least 2 arguments (a b . more), got 0`. (It leaves out
`(a b)`, which the last clause covers.) For
`(procedure-parameters area)` the answer is a list of the parameters of each clause, `((side) (a b) (a b . more))`. At top level
each clause is compiled as a procedure of its own. A call that shows how many arguments there are goes directly to
its clause, which can be inlined; no list is made. All others, as with `apply`, or after an assignment to `area`, call the value of
the variable, which looks at the number and goes to the clause: that makes a list only for a clause with a rest parameter.

`(declare (not safe) (fixnum + -) ...)`, `(assume e ...)`, `(the p e)` and `(unchecked body ...)` say what the compiler may rely on: [HINTS.md](HINTS.md). `declare` stands at the start of a body or at top level.

## Primitives

**Inline primitives** (level A: a compiler emits code for them; the seed
implements them in C). All check their arguments. They may be called with
exactly the number of arguments shown, and are also first-class values.

    cons car cdr set-car! set-cdr!
    eq? pair? null? fixnum? flonum? char? symbol? string? vector? procedure? record?
    + - * /                      (2 args; see n-ary note) fixnum or flonum, mixed -> flonum
    = < > <= >=                  (2 args) fixnum or flonum
    quotient remainder           fixnums, truncating
    bitwise-and bitwise-or bitwise-xor    (2 args) fixnums
    shift-left shift-right       (x n), 0 <= n <= 60; left drops high bits (wraps), right is arithmetic
    wrap+ wrap- wrap*            fixnums, result wraps modulo 2^61 (signed): for hashing
    fixnum->flonum flonum->fixnum(truncates; error if it does not fit) flsqrt flfloor
    flonum-high flonum-low       the top/bottom 32 bits of a double, as fixnums
    make-flonum                  (high low) inverse
    char->integer integer->char
    %special? %special %special-number    objects that are only themselves, one for each number from 0: #!optional and others of Gambit, see lib/output.scm. UNCHECKED
    string-length byte-ref byte-set!      (s i) (s i byte)
    vector-length vector-ref vector-set!
    f64vector? f64vector-length f64vector-ref f64vector-set!      vectors of raw doubles, for flonums only; (make-f64vector n x)
    vector                       any number of arguments
    symbol-value set-symbol-value!   (sym) (sym v) global variable by name; reading unbound is an error
    symbol-bound?
    symbol-name                  -> string, do not mutate
    symbol-hash                  -> fixnum, string-hash of the name
    %record                      (type field ...) allocate, any number of fields
    %record? %record-ref %record-set!   (r type) (r i) (r i v) i=0 is the type; fields start at 1; ref/set are UNCHECKED
    void eof-object              no arguments
    %dynamic  %set-dynamic!      () (v)  one word of dynamic state (error handlers, parameters). Each thread has its
                                 own; call/cc captures it and invoking the continuation restores it. Initially ()
    %blame!  %note-caller!       (x)  for debuggers, no effect on the program: see lib/eval.scm
    %line                        (x)  the same: where the call that follows is, see src/expand.scm

`/` on two fixnums gives a fixnum if exact, otherwise a flonum. Division of
fixnums by zero is an error, and so is `(/ -1152921504606846976 -1)`, an overflow; flonum division follows IEEE.

A file whose first form is `(exact-numbers)` has integers of any size and ratios
instead of overflow: see NUMBERS.md.

n-ary use: `(+ a b c)`, `(- a)`, `(< a b c)`, `(bitwise-or a b c)`, etc. are
accepted *in operator position*; the expander rewrites them to nested binary
operations. The seed must accept them too. As first-class values `+ - * = < > <= >=`
are variadic procedures (the compiler adds wrappers like `(define (+ . xs)
...)` to the library, in the seed they are native).

**Procedures on strings** (in C in the seed; in the compiled system in `lib/low.scm`, on top of
primitives written in the language itself, see [LOWLEVEL.md](LOWLEVEL.md)):

    string=? (a b)         string-hash (s) see below
    string-copy! (dst dst-start src src-start count)    memmove semantics, bounds checked
    %find-byte (s byte start end)    position of the first such byte from start up to end, or #f;
                                     0 <= start and end <= length, but end may be before start

**Runtime procedures** (level B: in C):

    make-vector (n fill)   make-string (n byte)
    string->symbol (s) copies s    make-symbol (s) uninterned
    apply (f x ... list)   call/cc (f)     continuation is a 1-argument procedure
    %read  (fd string start count) -> bytes read, 0 at end, negative on error
    %write (fd string start count) -> bytes written, negative on error
    %open  (path mode)     mode 0 read, 1 write/create/truncate, 2 same + executable; -> fd or negative
    %close (fd)
    %exit (code)           immediately
    %clock ()              nanoseconds, monotonic, fixnum
    %terminal? (fd)        is it a terminal?
    command-line ()        list of strings: program arguments, without the program name

`string-hash`: FNV-1a with 32 bits: h = 2166136261; for each byte b: h = ((h xor b) * 16777619) mod 2^32. The result is
h mod 2^29, plus 2^29 if some byte is 128 or more. For a name in ASCII this is the hash of Gambit's symbols.

A call can have any number of arguments if the compiler knows the procedure;
through a variable, compiled programs accept 255. `apply` accepts a list of any length
if the procedure has a rest parameter (and at most 255 required ones).

**Library** (level C: ordinary code in `lib/`): lists, strings, hash tables,
output, reader, printer, errors...

## Errors: the trap contract

When a primitive fails, the implementation calls the global procedure `%trap`:

    (%trap op a b)      op is a symbol, a and b the operands (#f if absent)

| situation | call |
|---|---|
| primitive given bad arguments | `(%trap 'car 5 #f)`, `(%trap '+ 1 "x")`, `(%trap 'vector-ref v i)`, `(%trap 'vector-set! v i)` |
| fixnum overflow | `(%trap 'overflow a b)`, for `(- a)`: `(%trap 'overflow a #f)` |
| global that is unbound, or not yet defined | `(%trap 'unbound 'name #f)` |
| calling a non-procedure | `(%trap 'call f nargs)` |
| wrong argument count | `(%trap 'arity f nargs)` |

`%trap` must not return: a failed primitive has no other result. `%trap` is defined in
`lib/errors.scm` and gives the user-visible API:

    (error message irritant ...)            signal an error
    (with-handler handler thunk)            handler is called with a condition, at the point of the error,
                                            stack intact; if it returns, so does `error` (a primitive
                                            that failed cannot be resumed: then a second error is signaled)
    (try thunk handler)                     like with-handler, but handler's value is the value of `try`

If `%trap` itself is not defined yet, the seed prints the error and exits with status 70.

## Names

There is one global variable per name, with one exception. A program may define a
name that the library uses too: it then gets a variable of its own, and the
library's procedures are not disturbed. `set!` on a name the program does not
define changes the library's variable; if nobody defines it, the compiler and
the REPL warn, `unbound variable`, as it probably is a typing error, and there is
a new variable. Names starting with `%` belong to the
system; defining one replaces it (for example `%uncaught`, what to do with an error
that nobody handles).

Macros work in the order of the text. At top level as in bodies, **a definition wins over a macro of that name from there on**, whether the macro is from the
library, a module or the same file; and a `define-macro` wins over an earlier definition. So a program can have an `assert` of its own. What stands before the definition, also in
the bodies of procedures, has already been expanded with the macro. A later `use` does not take away what the file itself has defined.
The macros of the library and of modules are not disturbed by any definition, before or after their use: in what they expand to, names of the
library mean the library's, also those of procedures (`assert` calls the library's `error`), and names of the module the module's.
One limit: a macro of the library that looks in its operands for a name, as a keyword, does not find it if it is that of a macro or a primitive
that the program has redefined. For macros of modules see [MODULES.md](MODULES.md).
Core forms cannot be redefined.

Macros are not hygienic. A macro's expansion sees the names of the place where it is
used; use `gensym` for the variables it introduces.

## New primitives, and host code

`define-primitive` defines an operation on untagged words and memory, in the language itself: see
[LOWLEVEL.md](LOWLEVEL.md). Only compiled programs and the REPL have it, not the seed.

Compiled programs can call code of the host, C for the C target, and be called by it: `define-host` and
related forms, described in [HOST.md](HOST.md).
