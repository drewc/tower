# The intermediate representation

The front end turns a whole program into one S-expression in this language;
back ends turn it into code (into C, today; see BACKENDS.md). It is deliberately small: a
back end is a tree walk. It can be written (`--ir`), read again
([below](#written-and-read)), and is checked by `src/ir-check.scm`. The way from source to machine code is in [PIPELINE.md](PIPELINE.md).

In memory, variables are `var` records and join/loop labels are `label` records
(see `src/expand.scm`, `src/lower.scm`); they are printed as `x.12`. Both have an
`info` field that the running back end may use freely. A record may appear in
several procedures, but means something only within one, so process one
procedure at a time. Procedure labels are symbols.

All variables are unique within a procedure. All calls are explicit,
all operands are atoms, and evaluation order is the order of the text.

    program := (program statics low ... proc ...)    the procedure labelled `main` is the entry point
    statics := (static ...)                  globals that must hold a value from the start:
    static  := (g . label)                   the closure (proc label)
             | (g . (quote d))               a constant; only in the library, where it is there only if g is used
    proc    := (proc label (param ...) rest? nfree T info)
    info    := (name source-params free-names source flo-vars)
    low     := (low name ((param type) ...) type T)       a low-level procedure: see the end

- `label` is a unique symbol. A global procedure `foo` that is never assigned
  has label `foo`.
- `rest?` is `#t` if the last param receives a list of the extra arguments.
- `nfree` is the number of captured variables; the body reads them with `(free i)`.
- `flo-vars` lists variables proven to always hold a flonum, so that a back end can
  keep them as raw doubles in registers. It also lists some results of `+ - * /`
  that may be fixnums: those whose every use converts them to a double anyway
  (flonum operations, or arithmetic with another operand known to be a flonum). A
  back end that keeps `flo-vars` as doubles converts those at once; one that
  ignores the list is right too.
- `name` is a symbol or #f, `source-params` and `free-names` lists of symbols for
  humans, `source` the original form or #f.

### Atoms

    A := x                 a variable
       | (quote d)         a constant (any datum)
       | (proc label)      the closure of a procedure with nfree = 0 (static, no allocation)

### Simple operations: no control flow, compute one value

    S := A
       | (free i)                       captured variable i of the current closure
       | (self)                         the current closure
       | (global g)                     value of a global, traps ('unbound) if unbound
       | (%global g)                    same, known to be bound
       | (set-global! g A)              result unused
       | (closure label A ...)          allocate a closure capturing the values
       | (closure-set! A i A)           patch captured variable i (recursive closures)
       | (cell A) | (cell-ref A) | (cell-set! A A)    boxes for assigned captured variables; unchecked
       | (op A ...)                     a primitive, see below

### Tail expressions: a procedure body is one of these

    T := (let x S T)                    bind x to the value of S
       | (do S T)                       evaluate S for effect
       | (call x F (A ...) T)           non-tail call, bind result to x, continue with T
       | (tail F (A ...))               tail call
       | (return A)
       | (if C T T)
       | (join j (x ...) T1 T2)         run T2, in which (goto j A ...) binds x... and runs T1
       | (loop l (x ...) (A ...) T)     bind x... and run T, in which (goto l A ...) starts over
       | (goto j A ...)

    F := A                              unknown procedure: check it is one, pass the argument count
       | (unchecked A)                  the same, but it is a procedure: after (declare (not safe)), HINTS.md
       | (known label)                  direct call; nfree = 0. Argument count already checked, and
                                        rest arguments already consed: exactly one A per param.
                                        In a module, `%trap` is the program's
       | (known label A)                direct call with closure A (callee has nfree > 0)

    C := A                              true unless #f
       | (op A ...)                     a primitive marked `test` below

`goto j` may occur anywhere inside T2 (or the loop body), including after
calls. All gotos are in tail position by construction. Variables in scope at the `join`
are in scope in T1. Parallel assignment semantics for goto arguments.

The binder in `let`/`call` may be `#f` if the value is unused.

**Continuations that are jumps.** In `(call/cc (lambda (return) (for-each (lambda (x) (if (p x) (return x))) l) #f))`, once
`for-each` has become a loop, `return` is only called, and by the procedure in which the `call/cc` is. Then
lowering makes no continuation: the body of the receiver is a part of the procedure, and `(return x)` is `x` delivered to where the value of the
`call/cc` goes, a `goto` to a join, or a `return` (so `(return (f x))` is a tail call). Nothing of this is seen in the IR but the joins. If the body itself changes the
dynamic state, as an inlined `parameterize` does, the state before it is kept in a variable and the jump restores it, in R7RS by the library's
`%go-to`, which runs the `after` of a `dynamic-wind`. Which procedure a call is in is only known when all local procedures have been
decided; so `analyze` in `src/lower.scm` first supposes that all is well, and if one call turns out to be elsewhere, or `return` is used as a value, analyzes
the procedure again with that continuation kept. Rejected: a pass of its own before lowering, which would have to decide by itself what becomes a loop; and doing it in the optimizer,
as the core language has no `goto`. It would need loops that return a flag. The idea is that of `block` and `return-from` in Common Lisp, whose compilers make local exits jumps;
there the programmer says that the exit is one, here the compiler finds out.

**Origins.** `let`, `do`, `if`, `call` and `tail` can have more elements at the end, for error messages only: if their
operation (or call) comes from a procedure of the program that has been inlined, that procedure, then the one into which
it was inlined, and so on. The optimizer of core and src/inline.scm inline; both write it. All passes keep this tail. The operation itself does not know: two that differ only in their
origin are the same. A back end can ignore it; ours for C gives `TRAP`, and the table of frames, the description
`#(description outer)` instead of that of the procedure, see `origin-data` in `src/backend-c.scm`.

## Primitives in the IR

Those of LANGUAGE.md level A, with exactly the listed number of arguments
(arithmetic is always binary; `vector` and `%record` take any number), plus the
variants below. `src/prims.scm` is the authoritative table. What each one tests before it does its
work, and which variant leaves out which test, is in `src/checks.scm`, as data.

`(- x)` is `(%negate '-1 x)`: a multiplication, as `(- 0 x)` is wrong if x is `0.`, but
its errors are those of `(- x)`.

**Type-specialized** (operand types proven; the only remaining check is the one noted):

    %car %cdr %set-car! %set-cdr!
    %fx+ %fx- %fx* %fxnegate      (overflow)
    %fx-sum-fits? %fx-difference-fits? %fx-product-fits?      test: does the result fit?
    %fxquotient %fxremainder      (the divisor is known to be greater than 0)
    %fx= %fx< %fx> %fx<= %fx>=    test
    %fxand %fxor %fxxor %wrap+ %wrap- %wrap*
    %shift-left %shift-right      (the count is a constant from 0 to 60)
    %fl+ %fl- %fl* %fl/ %flsqrt %flfloor %fixnum->flonum      result flonum
    %fl= %fl< %fl> %fl<= %fl>=    test
    %root?                        (root a), where root is (%flsqrt a): is it no nan? Test, true if a is known not to be negative
    %need-flonum                  (a op): a itself, or an error of op if it is no flonum
    %vector-ref %vector-set!      (vector and fixnum known; bounds)
    %byte-ref %byte-set!          (string and fixnum index known; bounds, and byte must be a fixnum 0..255)
    %element %set-element! %byte  the same, and the index is known to be good: no test
    %vector-length %string-length %f64vector-length
    %f64vector-ref %f64vector-set! %f64-element %set-f64-element!     the same for vectors of raw doubles; what is stored is a flonum
    %f64vector-store!             (v i x) only x is known: to be a flonum
    %flonum                       (x) x, held as a double
    %promised-flonum              (x) the same, but only the program says that x is a flonum

**After `(declare (not safe))`** (HINTS.md) the front ends make some of these at once: `%car`, `%element`, `%set-byte!`, `%wrap+`, `%fl+`. What `improve` then learns from such an operation
is that its operands were right. `%char->integer` and `%integer->char` belong to them, too; `%any+ %any- %any*`, which are those of the core language without overflow, exist only until types are known.

**Promises.** `(if C T (tail (known %trap) ('"a promise was not kept:" 'who '#f)))` is a test for all passes, and for src/ir-check.scm. After that, and before C is made, `believed` (src/improve.scm) puts T in
its place.

**Raw doubles in records** (FLONUMS.md, made by src/places.scm only; unchecked; `i` counts the words of the record):

    %record-with-flonums          ('n type A ... D ...) the last n operands are flonums, stored as raw doubles
    %record-ref-flonum %record-set-flonum!      (r i) (r i D)      a D is needed as a double only, and must be proven to be a flonum
    %record-word                  (r i) as %record-ref, for the library: any record, and a field that is no raw double
    %set-record-word!             (r i v) stores there. Neither tells the compiler anything about r, unlike %element, which says that it is a vector
    %record-word-cas!             (r i old new) as %record-cas!, for the library: a record of one of its own types

**Complex numbers** with two flonums as parts (COMPLEX.md, made by src/complex.scm; unchecked; D is needed as a double only, and must be proven to be a flonum):

    %flcomplex?                   (x) test
    %flcomplex                    (D D) a new one, from its real and imaginary part
    %flreal %flimag               (z) its parts
    %flquotient-real %flquotient-imag      (D D D D) the parts of (x + yi) / (u + vi)
    %flmagnitude                  (D D)

**Large integers** (NUMBERS.md; unchecked):

    %index?                       (i n), where n is a length, a fixnum that is not negative: test, is i a fixnum from 0 to n-1?
    %sum-fits? %difference-fits? %product-fits?      test: two fixnums (anything else: no), and the result is one
    %digit-count %digit-ref %digit-set! %negative-bignum?      of a large integer
    %ratio %numerator %denominator

`eq? pair? null? fixnum? ... = < > <= >= %record? symbol-bound?` are tests. In a value
context a test gives `#t`/`#f`.

**Host calls.** `(%host:name A ...)` calls a function that the program declares with `define-host` (HOST.md), if that
is as simple as an operation. The front end adds these to the table of primitives as it meets the declarations;
`find-host-function` (`src/host.scm`) gives the types and the text. Operands are of any type, and checked by the
operation. Those for parameters of type `double` or `float` are only used as doubles. Other host calls are calls of
runtime procedures, `(known %host:name)`.

`(%tail-apply f l)` and other names that are not primitives of level A or B do not appear as operations.

## Low-level procedures

`(low name ((param type) ...) result T)` is the definition of an operation, `(name A ...)`, that the program made
with `define-primitive` ([LOWLEVEL.md](LOWLEVEL.md)). Each stands behind those that it calls. In the body T:

- Variables are words, doubles or values: `var-type`. A `(quote n)` with a fixnum n is a word, with a flonum a double.
  A join parameter of type `mixed` is never used.
- There is no `call`, `tail`, `closure`, `global` or anything else that needs the stack, the heap or an interrupt.
- `(cell A)` is just a variable that is assigned.
- The operations are those of the table `low-operations` in `src/low.scm`, for example `%word+`, `%word<` (test), `load`,
  and other low-level procedures. They have the flag `low` in the table of primitives, and ordinary procedures cannot
  contain them, except for low-level procedures without words in their signature.

## Written and read

`--ir` writes one datum in each line, with nothing left out: `(ir->data program)` and `(data->ir data)` in `src/ir-data.scm` are inverses. `make check` compiles the compiler itself by way of
this text (`TOWER_IR_AGAIN=1`) and wants the same C, byte for byte. The first line is

    (program statics (constant ...) (description ...))

and each other one a `(proc ...)` or `(low ...)`. The differences to what is in memory:

    x.12  .t.12          a variable or label: name and number, unique in a procedure. With a dot in front: a temporary variable of the compiler
    (shared n)           constant n of the first line, a pair or vector that occurs more than once, but is one object
    (coded d)            a constant that `write` cannot write, or that contains one: in d, #(void), #(eof) and #(complex x y) are these, and a vector is #(vector ...)
    (at (n line) ...)    after a let, do, if, call or tail: its origin. n is the number of a description in the first line, of an inlined procedure
    (loop (l line) ...)  a label that knows its line
    (proc ... (fix x.12 ...) (bool ...) ...)    only with --gc=generational, and not at the stage `lowered`: variables that hold no pointer, by type, as a store of these needs no mark, and pairs, strings and vectors, as a store of these needs no test
    |(check)passed|      a name with characters that names in core do not have, as those of variables in R7RS libraries

A low-level procedure is written to be looked at; the reader takes the one that the compiler has. The original source of a procedure (`--source`) is not written, only where it is.

Any program that handles lists can work with this. Which operations does a program contain, and how many of each?

```scheme
(define (read-all) (let ((x (read))) (if (eof-object? x) '() (cons x (read-all)))))
(define counts (make-table))
(define (visit t)
  (match t
    (('let _ (op . _) rest . _) (table-update! counts op (lambda (n) (+ n 1)) 0) (visit rest))
    (((or 'let 'do) . l) (visit (list-ref t (if (eq? (car t) 'let) 3 2))))
    (('if _ a b . _) (visit a) (visit b))
    (('call _ _ _ rest . _) (visit rest))
    (('join _ _ after body) (visit after) (visit body))
    (('loop _ _ _ body) (visit body))
    (_ #f)))
(for-each (lambda (p) (if (eq? (car p) 'proc) (visit (list-ref p 5)))) (cdr (read-all)))
(table-for-each (lambda (op n) (if (> n 20) (print op " " n))) counts)
```

    $ build/tower-compiler prog.scm --library lib/ --ir | bin/tower --core run count.scm

A program can change it and have the result compiled, also what it has read from a file: `(tower ir)`, [COMPILER-LIBRARY.md](COMPILER-LIBRARY.md).

## Duties of a back end

- **Runtime procedures** (level B in LANGUAGE.md: `make-vector`, `call/cc`, `%write`...) are provided by the
  target's runtime, as procedures with fixed labels, called like any other: `(known make-vector)`. The table is
  `runtime-procedures` in `src/prims.scm`.
- **Known names.** `%trap` (3 args) is an ordinary procedure of the program, tail called when a check fails, after
  pushing the live variables as a frame so that they can be inspected.
- **Space and interrupts.** Before a procedure pushes a frame, allocates, enters a loop or makes a tail call, and at every turn of a loop but the first, it makes the test
  described in VALUES.md (rule 4). It does so only on the ways that need it: `place-tests` in src/segments.scm puts `(do (%test) T)` into the body, and a way that takes no space
  and just returns has none. Since the procedure may start again there, nothing before it may allocate or have an effect; if something does, the test comes before that.
  `check-tests` in src/ir-check.scm proves both of each procedure, always: nothing has happened before a test, and whatever runs forever makes tests. (A frame for a call of slow arithmetic may do without: `segment-cost` in src/segments.scm. What follows a call tests only if it takes more on the heap than its credit: `credit` there; only -DCHECK_HEAP checks this.) If it fails, all live values go to the stack as a *retry frame*, and the runtime
  is entered; when it returns into the retry frame, the procedure or loop starts again with those values. A stretch
  of code between two tests must use less than half the reserve (1056 words).
- **Frames.** A frame is `return address, saved words...`, from the lowest address up.
  All words are tagged; only return addresses have tag 100.
- **Arguments.** How arguments are passed is the back end's business; at least 255 must be supported.
- **Debug information.** From the code address of a closure or frame, the runtime can find the `info` of its procedure
  and the names of the saved variables.

Liveness, needed by all of this, is computed once for every back end by `src/live.scm`.

The back end for C adds three operations of its own, `%leaf`, `%leaf!` and `%stopped?` (src/leaves.scm; "Leaves" in DIRECT.md): it calls a procedure as a function of C first, and
makes the call above only if that stops. No other back end meets them.
