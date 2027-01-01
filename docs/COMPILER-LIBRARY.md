# The compiler as a library

**Language: Tower Scheme**, for programs run with `tower run` or `tower debug`, and in the REPL; not for executables yet, and not for the core language.

A program can ask the compiler for what it makes of a program, look at it, change it, and have the result compiled. For linters, passes of your own, and compilers for other languages.

    (import (tower compiler))      ; from source to a stage, to C, to an executable
    (import (tower ast))           ; the nodes of the core language, a tree
    (import (tower ir))            ; the nodes of the intermediate representation, where each result has a name

There are two representations, and four *stages* where one can stop:

| Stage | What there is | Nodes |
|:--|:--|:--|
| `core` | after macros and libraries: 14 kinds of nodes ([LANGUAGE](LANGUAGE.md)) | `(tower ast)` |
| `optimized` | the same language after inlining and folding; what is not used is gone | `(tower ast)` |
| `lowered` | the IR ([IR](IR.md)), as it is first made | `(tower ir)` |
| `ir` | the IR after all improvements: what the C is written from | `(tower ir)` |

`tower --to STAGE prog.scm` prints it, `-o file` writes it. `tower --to segments` shows what the back end makes of the last one, for reading only: [LOWER-IR](LOWER-IR.md). All examples on this page are run by `make check-tutorial`.

## Looking at the IR of a procedure

```scheme sums.scm
(import (scheme base) (scheme write))
(define (sum-list l)
  (let loop ((l l) (sum 0))
    (if (pair? l) (loop (cdr l) (+ sum (car l))) sum)))
(define (double x) (* x 2))
(write (sum-list (map double '(1 2 3))))
(newline)
```

```scheme show.scm
(import (scheme base) (scheme write) (tower compiler) (tower ir))
(define program (compile-to 'lowered "sums.scm"))
(for-each (lambda (p) (write (ir-procedure-label p)) (newline)) (program-procedures program))

;; Whom does it call that it does not know?
(ir-for-each (lambda (node)
               (if (and (ir-call? node) (not (ir-known? (ir-call-operator node))))
                   (begin (write (ir->data (ir-call-operator node))) (newline))))
             program)
(write (ir->data (ir-procedure-body (program-procedure program 'main:double))))
(newline)
```

```sh
$ tower run show.scm
%main
main:sum-list
main:double
(if (%product-fits? x.11687 '2) (let .t.13586 (%wrap* x.11687 '2) (return .t.13586)) (tail (known %exact*) (x.11687 '2)))
```

`compile-to` returns a *program*: a value that remembers its stage and what remains to be done. `program-procedures` is a list of nodes for the last two stages, `program-procedure` one of them, `program-items` one for the first two: definitions, and expressions.
A node can be taken apart with the accessors, and `ir->data` and `ast->data` make plain lists, to print or to `match`; variables are then symbols like `x.12`.

## A linter

Core is small, so a rule about programs is a few lines. This one finds a test that is a constant, and variables that are bound and never used.

```scheme lint.scm
(import (scheme base) (scheme write) (scheme process-context) (tower compiler) (tower ast))
(define (complain what where) (display what) (display " in ") (display where) (newline))

(define (uses variable node)
  (let ((n 0))
    (ast-for-each (lambda (x) (if (eq? x variable) (set! n (+ n 1)))) node)
    n))

(define (lint name node)
  (ast-for-each
   (lambda (x)
     (cond ((and (ast-if? x) (ast-constant? (ast-if-test x)))
            (complain "the test is a constant" name))
           ((ast-lambda? x)
            (for-each (lambda (v)
                        (if (= (uses v (ast-lambda-body x)) 0)
                            (complain (string-append "unused parameter " (symbol->string (variable-name v))) name)))
                      (ast-lambda-parameters x)))))
   node))

(for-each (lambda (x)
            (if (ast-definition? x) (lint (ast-definition-name x) (ast-definition-value x)) (lint "the main program" x)))
          (program-items (compile-to 'core (cadr (command-line)))))
```

```scheme careless.scm
(import (scheme base) (scheme write))
(define (area width height depth) (* width height))
(define (sign x) (if #t (if (< x 0) -1 1) 0))
(write (* (sign -3) (area 2 3 4)))
```

```sh
$ tower run lint.scm careless.scm
unused parameter depth in main:area
the test is a constant in main:sign
```

The names of global variables say where they are from: `main:area` is of the main program, `(my library)area` of a library, `r7:write` of ours.

## A pass of your own

A pass is a procedure from a program to a program of the same stage. `(after STAGE procedure ...)` puts it there. This one replaces `x * 2` by `x + x`, in the IR:

```scheme adding.scm
(import (scheme base) (scheme write) (tower compiler) (tower ir))
(define changed 0)
(define (add-instead node)
  (if (and (ir-operation? node) (eq? (ir-operation-name node) '%wrap*)
           (equal? (ir->data (cadr (ir-operation-operands node))) ''2))
      (let ((x (car (ir-operation-operands node))))
        (set! changed (+ changed 1))
        (make-ir-operation '%wrap+ x x))
      node))
(define (double-by-adding program) (ir-map add-instead program))

(compile-file "sums.scm" "sums" `(after ir ,double-by-adding))
(display changed) (display " changed") (newline)
```

```sh
$ tower run adding.scm
2 changed
$ ./sums
12
```

`ir-map` calls the procedure for each node, those inside of it first, and puts what it returns in its place. (`%wrap*` is the multiplication after a test that the product is small enough. [IR.md](IR.md) has all operations.)

**The checker runs after each pass**, so a mistake is a message here, and no crash of the program compiled:

```scheme wrong.scm
(import (scheme base) (tower compiler) (tower ast))
(define (forgets-to-bind program)
  (program-with-items program (cons (new-variable 'x) (program-items program))))
(compile-file "sums.scm" "sums" `(after core ,forgets-to-bind))
```

```sh
$ tower run wrong.scm 2>&1 | head -1
error: the pass forgets-to-bind, after core: not the core language: a variable is used where it is not bound: x.11689
```

It finds variables that are not bound where they are used, unknown operations and labels, wrong numbers of operands. It does not find a wrong type: `(%car x)`, where `x` may be no pair, is a promise in the IR.

Between two stages the compiler does not run. So a pass may do anything: print, raise an error, or compile something else.

## A compiler for another language

No Scheme source is needed. Here is a language of formulas, `area = w * h`, and `? area` to print one; its compiler has a parser of 20 lines, and makes core.

```scheme formulas.scm
(import (scheme base) (scheme char) (scheme file) (scheme process-context) (tower compiler) (tower ast))

;; ---- Text -> tokens: numbers, and symbols
(define (tokens line)
  (let loop ((l (string->list line)) (word '()) (found '()))
    (define (words) (if (null? word) found (let ((s (list->string (reverse word)))) (cons (or (string->number s) (string->symbol s)) found))))
    (cond ((null? l) (reverse (words)))
          ((char-whitespace? (car l)) (loop (cdr l) '() (words)))
          ((memv (car l) '(#\+ #\- #\* #\/ #\( #\) #\= #\?)) (loop (cdr l) '() (cons (string->symbol (string (car l))) (words))))
          (else (loop (cdr l) (cons (car l) word) found)))))

;; ---- Tokens -> core
(define (global name) (make-ast-global (string->symbol (string-append "formula:" (symbol->string name)))))
(define (call-scheme library name . operands)      ; an exported procedure of a library
  (apply make-ast-call (make-ast-global (library-global library name)) operands))

(define rest '())
(define (next!) (let ((t (car rest))) (set! rest (cdr rest)) t))
(define (next? . l) (and (pair? rest) (memq (car rest) l)))
(define (operand)
  (let ((t (next!)))
    (cond ((number? t) (make-ast-constant t))
          ((eq? t '|(|) (let ((x (sum))) (next!) x))
          (else (global t)))))
(define (left-to-right part . operators)
  (let loop ((x (part)))
    (if (apply next? operators) (let ((o (next!))) (loop (call-scheme '(scheme base) o x (part)))) x)))
(define (product) (left-to-right operand '* '/))
(define (sum) (left-to-right product '+ '-))

(define (statement line)                           ; -> a list of items
  (set! rest (tokens line))
  (cond ((null? rest) '())
        ((next? '?) (next!) (list (call-scheme '(scheme write) 'display (sum)) (call-scheme '(scheme base) 'newline)))
        (else (let ((name (next!))) (next!) (list (make-ast-definition (ast-global-name (global name)) (sum)))))))

(define (parse file)
  (call-with-input-file file
    (lambda (port)
      (let loop ((items '()))
        (let ((line (read-line port)))
          (if (eof-object? line) items (loop (append items (statement line)))))))))

(compile-file (make-program 'core (parse (cadr (command-line)))) (list-ref (command-line) 2))
```

```scheme box.txt
width = 3
height = width + 1
area = width * height
? area
? (area - 2) / 4
```

```sh
$ tower run formulas.scm box.txt box
$ ./box
12
5/2
```

`library-global` says what the variable is called that a library exports. A front end that wants procedures makes `(make-ast-lambda name parameters rest? body)`, with parameters from `(new-variable 'x)`; a variable itself is the node that uses it.
Tail calls, closures, big numbers, garbage collection and backtraces are those of Scheme.

`(make-program 'ir procedures)` starts from the IR instead. There all is explicit, so it is more work; one procedure is `%main`, and ends the program with a tail call:

```scheme answer.scm
(import (scheme base) (scheme write) (tower compiler) (tower ir))
(define f (new-variable 'f))
(define leave (new-variable 'exit))
(define main
  (make-ir-procedure '%main '() #f 0
    (make-ir-let f (make-ir-global (library-global '(scheme write) 'write))
      (make-ir-call #f f (list ''42)
        (make-ir-let leave (make-ir-global 'exit)
          (make-ir-tail-call leave (list ''0)))))))
(write (ir->data main)) (newline)
(compile-file (make-program 'ir (list main)) "answer")
```

```sh
$ tower run answer.scm
(proc %main () #f 0 (let f.13555 (global r7:write) (call #f f.13555 ('42) (let exit.13556 (global exit) (tail exit.13556 ('0))))) (#f))
$ ./answer && echo
42
```

A call of a variable tests that it is a procedure, and passes the number of arguments. `(known label)` does not: it goes straight to the code, so what a rest parameter gets has to be made into a list. And a procedure with
clauses for different numbers of arguments, as `exit` is one, can only be called by its value; or one calls the clause, as the compiler does: `(known exit:clause2)`.

## All procedures

**`(tower compiler)`**

| | |
|:--|:--|
| `(compile-to stage source pass ...)` | the program at this stage; with `c` as the stage, a string: the C, for the library compiled separately |
| `(compile-file source target pass ...)` | an executable. An error if there is no C compiler |
| `(program? x)`, `(program-stage p)` | |
| `(program-items p)`, `(program-with-items p items)` | at `core` and `optimized`: the list of definitions and expressions; the same program with others |
| `(program-procedures p)`, `(program-procedure p label)`, `(program-with-procedures p procedures)` | at `lowered` and `ir` |
| `(make-program stage parts)` | a program without source, from items or procedures |
| `(write-program p [port])`, `(read-program stage file)` | as text, that of `tower --to`; `core` and `ir` can be read again |
| `(library-global library name)` | the global variable, a symbol, that one of our libraries exports |

A *source* is the name of a file, a list of forms (with an `import`, like a file), or a program, which goes on from its stage. The same program can go on several times: it is not changed.
A *pass* is `(after stage procedure ...)`.

**`(tower ast)`** and **`(tower ir)`**. For each kind of node there are a constructor, a predicate, and an accessor for each part: `make-ast-if`, `ast-if?`, `ast-if-test`. *Rest* is all remaining operands: arguments of the constructor, a list for the accessor.

| `(tower ast)` | Parts | As data |
|:--|:--|:--|
| `constant` | `value` | `(quote value)` |
| `global` | `name` | `(global name)` |
| `set-local` | `variable`, `value` | `(set-local! variable value)` |
| `set-global` | `name`, `value` | `(set-global! name value)` |
| `if` | `test`, `then`, `else` | `(if test then else)` |
| `begin` | `expressions` (rest) | `(begin expressions ...)` |
| `let` | `bindings`, `body` | `(let bindings body)` |
| `letrec` | `bindings`, `body` | `(letrec bindings body)` |
| `lambda` | `name`, `parameters`, `rest?`, `body`, `source` (optional) | `(lambda name parameters rest? body source)` |
| `operation` | `name`, `operands` (rest) | `(prim name operands ...)` |
| `call` | `operator`, `operands` (rest) | `(call operator operands ...)` |
| `specialized` | `expression` | `(specialized expression)` |
| `hint` | `kind`, `expressions` (rest) | `(hint kind expressions ...)` |
| `definition` | `name`, `value` | `(define name value)` |

| `(tower ir)` | Parts | As data |
|:--|:--|:--|
| `constant` | `value` | `(quote value)` |
| `static-closure` | `label` | `(proc label)` |
| `global` | `name` | `(global name)` |
| `set-global` | `name`, `value` | `(set-global! name value)` |
| `captured` | `index` | `(free index)` |
| `closure` | `label`, `values` (rest) | `(closure label values ...)` |
| `closure-set` | `closure`, `index`, `value` | `(closure-set! closure index value)` |
| `known` | `label`, `closure` (rest) | `(known label closure ...)` |
| `unchecked` | `procedure` | `(unchecked procedure)` |
| `let` | `variable`, `value`, `body` | `(let variable value body)` |
| `do` | `operation`, `body` | `(do operation body)` |
| `call` | `variable`, `operator`, `operands`, `body` | `(call variable operator operands body)` |
| `tail-call` | `operator`, `operands` | `(tail operator operands)` |
| `return` | `value` | `(return value)` |
| `if` | `test`, `then`, `else` | `(if test then else)` |
| `join` | `label`, `parameters`, `after`, `body` | `(join label parameters after body)` |
| `loop` | `label`, `parameters`, `initial`, `body` | `(loop label parameters initial body)` |
| `goto` | `label`, `operands` (rest) | `(goto label operands ...)` |
| `procedure` | `label`, `parameters`, `rest?`, `captured`, `body`, `description` (optional) | `(proc label parameters rest? captured body description)` |
| `operation` | `name`, `operands` (rest) | `(name operands ...)` |

And for both: `(ast-map f x)`, `(ast-for-each f x)`, `(ast->data x)`, where `x` is a node or a program; `ir-map`, `ir-for-each`, `ir->data`; `(new-variable name)`, `variable?`, `variable-name`; `(data->ast data)`; `(new-label name)`, `label?`, `label-name`.
`ast-for-each` starts with a node and goes on to those inside of it; variables are nodes where they are used, not where they are bound.
`make-ast-constant` takes a string, too, and makes the expression that builds it: a static constant of the core language is bytes, not text.

## How it is built

- **One description of each grammar**, in src/nodes.scm. Constructors, predicates, accessors, maps, the printer and the reader and checker of core follow from it. The passes of the compiler itself take lists apart with `match`.
- **Several compilations in one process** do not disturb each other: the same input gives the same bytes, whatever was compiled before. The state of the compiler is in some 300 global variables and tables, and this has not changed; but
  each compilation brings its own values for them, which are put in place when it starts or goes on, and taken away when it stops (src/state.scm). Nobody registers a variable: a macro finds, in the sources of the compiler, those that are assigned.
  The compiler itself is not slower for that.
- **One at a time:** a compilation in one thread waits until that of another has stopped. During a pass, others may run.
- **Not yet:** in executables, which would have to contain the compiler ([ROADMAP](ROADMAP.md)); and programs in the core language.
