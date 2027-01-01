# A tour

**Language: each part says which.** Most are in Tower Scheme, what `tower` gives you; 9 and 11 are in the core language, in which the system is written. [Which language?](LANGUAGES.md)

Twenty minutes, for somebody who knows Scheme and wants to see what is different here, and
what is inside. Everything below was run: `make check-tutorial` runs it again and compares.
In the transcripts, `...` stands for output that was left out or differs from run to run.
Times, and the numbers in names like `x.123`, will be different for you.

1. [The REPL, and errors](#1-the-repl-and-errors)
2. [The language](#2-the-language)
3. [What the compiler makes of it](#3-what-the-compiler-makes-of-it)
4. [Continuations, and deep recursion](#4-continuations-and-deep-recursion)
5. [Threads](#5-threads)
6. [C](#6-c)
7. [Programs: run, debug, profile](#7-programs-run-debug-profile)
8. [Modules](#8-modules)
9. [The core language](#9-the-core-language)
10. [Macros that are procedures](#10-macros-that-are-procedures)
11. [An interpreter that disappears](#11-an-interpreter-that-disappears)
12. [The bootstrap](#12-the-bootstrap)

Build it first, with `make -j8`. Below, `tower` is `bin/tower`; put it in your path, or make a link to it.

## 1. The REPL, and errors

*Language: Tower Scheme.*

Start `tower`. (`tower --core` is the REPL of the core language: see [part 9](#9-the-core-language).)

```repl tower
> (define (sum l) (if (null? l) 0 (+ (car l) (sum (cdr l)))))
> (sum '(1 2 3))
6
> (define (average l)
    (let ((s (sum l)))
      (/ s (length l))))
> (average '(1 2 x 4))
error: +: not both numbers: x 4
  0 in %exact+ (lib/exact.scm:...)
  1 in sum (typed:...): l = (x 4), operand = 4
  2 in sum (typed:...): l = (2 x 4), operand = 2
  3 in sum (typed:...): l = (1 2 x 4), operand = 1
  4 in average (typed:...): l = (1 2 x 4)
```

The number in the prompt says that we are *inside* the computation that failed. Its stack is
still there: the lines after the message are frames, innermost first, with their variables. Expressions typed
now can use the variables of a frame, the innermost one or another selected with `,f`. `,b` shows the frames again.

```repl
1> ,f 3
  3 in sum (typed:...): l = (1 2 x 4), operand = 1
1> (length l)
4
1> (map number? l)
(#t #t #f #t)
1> ,q
```

`,q` leaves the level. An error signaled by `error` can also be answered: `,return` gives a
value to the caller of `error`, and the program goes on.

```repl
> (* 2 (error "I need a number, not" 'x))
error: I need a number, not x
1> ,return 21
42
```

`,trace` shows the calls of a procedure, and what they return.

```repl
> ,trace sum
traced: (sum)
> (average '(4 5 6))
(sum (4 5 6))
| (sum (5 6))
| | (sum (6))
| | | (sum ())
| | | = 0
| | = 6
| = 11
= 15
5
> ,untrace
traced: ()
```

`,break` stops at them, and so before anything went wrong. From there, `,step` goes to the next
expression, `,next` to the next line, and `,go` lets the program run on.

```repl
> ,break average
breakpoints: (average)
> (average '(4 5 6))
stopped at a call of average
  0 in average (typed:...): l = (4 5 6)
1> ,next
stopped at typed:..., before (let ((s ...)) (/ s (length l)))
  0 in average (typed:...): l = (4 5 6)
1> ,next
stopped at typed:..., before (/ s (length l))
  0 in average (typed:...): l = (4 5 6), s = 15
1> s
15
1> ,go
5
> ,unbreak
breakpoints: ()
```

Procedures typed at the prompt are interpreted. `,compile` makes machine code of them all, `,compile fib` only of `fib`, with gcc
([section 3](#3-what-the-compiler-makes-of-it)). Control-C is an error like the others, but one from
which one can go on, with `,go`. Here is a loop that never ends:

```repl
> (define (spin i) (spin (+ i 1)))
> ,compile
compiled 3 procedures in 896 ms
> (spin 0)
^C
error: interrupted; ,go to go on
  0 in spin (typed:...): i = ...
1> (quotient i i)
1
1> ,q
```

## 2. The language

*Language: Tower Scheme; this part uses only what is in R7RS.*

It is Scheme as R7RS-small defines it, all of it: exact integers of any size and ratios, strings of characters, hygienic macros, libraries. The REPL, and a program
without any `import`, have all the standard libraries and most of our [extensions](LANGUAGES.md#the-extensions). `tower --r7rs` has the standard and nothing else.

```repl
> (* 10000000000 1000000000)
10000000000000000000
> (list (/ 6 3) (/ 1 3) (inexact 1/3) (sqrt -4))
(2 1/3 0.3333333333333333 +2i)
> (string-length "été")
3
> (define-record-type point (make-point x y) point? (x point-x) (y point-y))
> (define p (make-point 3 4))
> p
#<point x: 3 y: 4>
> (point-x '(3 4))
error: point-x: not of type point: (3 4)
  0 in point-x: r = (3 4)
1> ,q
> (define-syntax swap! (syntax-rules () ((_ a b) (let ((tmp a)) (set! a b) (set! b tmp)))))
> (define tmp 1)
> (define other 2)
> (swap! tmp other)
> (list tmp other)
(2 1)
> ,expand (swap! tmp other)
1. swap!, defined at typed:...
(swap! tmp other)
=>
(let ((tmp tmp)) (set! tmp other) (set! other tmp))
```

`,d` describes any object, and `,s` shows the source of a procedure.

```repl
> (define (mean . l) (/ (apply + l) (length l)))
> (mean 1 2 1/2)
7/6
> ,d mean
procedure mean l, from typed:...
(lambda l (/ (apply + l) (length l)))
> ,d p
record point
  x = 3
  y = 4
```

What differs from the report is listed in [R7RS.md](R7RS.md#deviations).

## 3. What the compiler makes of it

*Language: Tower Scheme.*

What we type is evaluated by an interpreter. `,compile` turns all procedures defined so far
into machine code, and replaces them in the running system.

```repl
> (define (fib n) (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))
> ,time (fib 27)
(fib 27)
    55.9 ms real time
    55.5 ms cpu time (55.5 ms user, 0 ns system)
    no collections
    20339888 bytes allocated
    0 minor and 0 major page faults
196418
> ,compile
compiled ... procedures in 810 ms
> ,time (fib 27)
(fib 27)
    4.17 ms real time
    4.05 ms cpu time (4.08 ms user, 0 ns system)
    no collections
    16 bytes allocated
    0 minor and 0 major page faults
196418
```

In between, there is an intermediate language, small enough to be described in
[a few pages](IR.md), and C. Both can be looked at:

```repl
> (define (last-of l) (if (null? (cdr l)) (car l) (last-of (cdr l))))
> ,ir last-of
(proc main:last-of (l.11617) #f 0
  (loop last-of.11621 (l.272) (l.11617)
    (let t.11622 (cdr l.272)
    (if (null? t.11622)
        (let t.11623 (%car l.272) (return t.11623))
        (let t.11624 (%cdr l.272) (goto last-of.11621 t.11624))))))
> ,c last-of
/* (main:last-of l) */

SEGMENT(f_main__last_of) {
    word l_1 = a1;
    word l_2 = l_1;
    goto last_of_1_entered;
  last_of_1:
    if (!NO_INTERRUPT) {
        JUMP1(f_main__last_of_last_of_1, UNUSED, l_2);
    }
  last_of_1_entered:
    {
        if (UNLIKELY(!(IS_PAIR(l_2)))) TRAP(OBJECT_IN(k_main__last_of_1), SHARED_SYM(cdr), l_2, FALSE);
        word t_1 = CDR(l_2);
        if (t_1 == NIL) {
            word t_2 = CAR(l_2);
            RETURN(t_2);
        }
        word t_3 = CDR(l_2);
        l_2 = t_3;
        goto last_of_1_2;
    }
...
```

The call of `last-of` at the end has become a loop, which gcc sees four times in a row: what comes next is known better where it is written out. `main:` stands for the
program, as other libraries may have a `last-of`, too. `SEGMENT`, `TRAP`, `JUMP1` and the others are explained at the start of `runtime/c/vm.h`: a procedure is
one or several C functions, *segments*, that jump to each other with the stack pointer, the heap pointer and the arguments in registers. `NO_INTERRUPT`, in each
round of a loop, is a single comparison, for all of: is the time slice of the thread over, does another processor want to collect, was control-C typed? Where memory is
needed, the same comparison also says whether there is any. After such an interruption, the loop goes on in the other segment. `TRAP` reports an error;
`k_main__last_of_1` is the name of a constant, here the description of the procedure for the message.

With arithmetic, there is much more to see: `(+ a b)` in Scheme may be a sum of small integers, of large ones, ratios, floating-point or complex numbers. The
frequent cases are done in line, the others in the library. What the compiler can prove, or what one [declares](HINTS.md), is left out.

How fast is this? Seventeen small programs in the core language take, on average, 1.3 times as long as the same in C with `gcc -O2`, which
checks neither types nor bounds nor overflow. [The table](../bench/RESULTS.md), and [what to keep in
mind](../bench/README.md#fairness-and-what-to-keep-in-mind).

## 4. Continuations, and deep recursion

*Language: Tower Scheme.*

`call/cc` takes constant time, whatever the depth of the stack. So a generator can be made
of it:

```repl
> (define (make-generator walk)
    (define return #f)
    (define (next) (walk yield) (return (eof-object)))
    (define (yield x) (call/cc (lambda (k) (set! next (lambda () (k #f))) (return x))))
    (lambda () (call/cc (lambda (k) (set! return k) (next)))))
> (define (walk-tree tree)
    (lambda (yield)
      (let walk ((t tree))
        (cond ((pair? t) (walk (car t)) (walk (cdr t)))
              ((not (null? t)) (yield t))))))
> (define leaf (make-generator (walk-tree '((1 2) (3 (4))))))
> (list (leaf) (leaf) (leaf) (leaf) (leaf))
(1 2 3 4 #<eof>)
```

There is no stack to overflow. When it does not fit in its block, it goes to the heap, where the
collector takes care of it:

```repl
> (define (count n) (if (= n 0) 0 (+ 1 (count (- n 1)))))
> (count 5000000)
5000000
```

And when it does not fit there either, that is an error like others. A program gets half of the
memory of the machine, or as many MB as the environment variable `TOWER_MEMORY` says: with 1000, one does not wait long.

```repl
> (define (count-badly n) (+ 1 (count-badly (- n 1))))
> (guard (e (#t (error-object-message e))) (count-badly 1))
"out of memory"
```

## 5. Threads

*Language: Tower Scheme.*

`spawn` starts a green thread, which runs on any core. They are cheap: to
start one and wait for its end takes about 100 ns, to send a message and get an answer about 200
([figures](../bench/README.md#threads)). Threads talk through channels.

```repl
> (import (srfi 1))
> (define c (new-channel))
> (define producer (spawn (lambda () (for-each (lambda (i) (channel-send! c (* i i))) (iota 5)) (channel-close! c)) 'producer))
> (channel-for-each (lambda (x) (write x) (newline)) c)
0
1
4
9
16
> (thread-join (spawn (lambda () (+ 1 2))))
3
> (parallel (* 1 2) (* 3 4))
(2 12)
> (length (parallel-map (lambda (i) (spawn (lambda () i))) (iota 100000)))
100000
```

`select` waits for several things at once:

```repl
> (define quiet (new-channel))
> (select ((receive x quiet) (list 'got x)) ((timeout 0.1) 'nothing-came))
nothing-came
```

An error in a thread is raised again by `thread-join`. If all threads wait for each other, that is
an error too, where the main thread waits; and one sees who waits for whom, with their frames:

```repl
> (define left (new-mutex))
> (define right (new-mutex))
> (define (take-both a b) (with-mutex a (sleep 0.5) (with-mutex b 'done)))
> (let ((ann (spawn (lambda () (take-both left right)) 'ann))
        (bob (spawn (lambda () (take-both right left)) 'bob)))
    (thread-join ann))
thread ann waits for a mutex held by thread bob:
  0 in %lock-later! (lib/threads.scm:...): m = #<mutex held by bob>
...
  4 in take-both (typed:...): a = #<mutex held by ann>, b = #<mutex held by bob>
...
thread bob waits for a mutex held by thread ann:
  0 in %lock-later! (lib/threads.scm:...): m = #<mutex held by ann>
...
  4 in take-both (typed:...): a = #<mutex held by bob>, b = #<mutex held by ann>
...
error: deadlock: all threads are waiting for each other
...
1> ,q
```

## 6. C

*Language: Tower Scheme.*

`define-host` makes a procedure of a C function, an expression, or some statements. Arguments
and results are checked and converted. It works in the REPL too, where it takes as long as gcc
takes.

```repl
> (host-declare (c "#include <math.h>" "#include <stdlib.h>"))
> (define-host (hypot (x double) (y double)) double (c "hypot"))
> (hypot 3 4)
5.0
> (hypot 3 "4")
error: hypot: y is not of type double: "4"
  0 in native%host:hypot
  1 in hypot (typed:...): x = 3, y = "4"
1> ,q
> (define-host (count-byte (s bytes) (b uint8)) size
    (c "size_t n = 0;"
       "for (size_t i = 0; i < s_length; i++) n += s[i] == b;"
       "return n;"))
> (count-byte (string->utf8 "banana") 97)
3
```

C can call us. Here `qsort` calls a closure, which could do anything: escape, signal an error,
wait for another thread.

```repl
> (define-host (sort-bytes! (s buffer) (compare (function ((ref uint8) (ref uint8)) int))) void
    (c "qsort(s, s_length, 1, (int (*)(const void *, const void *))compare);"))
> (define text (string->utf8 "the quick brown fox"))
> (sort-bytes! text -)
> (utf8->string text)
"   bcefhiknooqrtuwx"
> ,q
```

Types with a release function, structures, callbacks, blocking calls: [HOST.md](HOST.md).

## 7. Programs: run, debug, profile

*Language: Tower Scheme.*

Put this in a file `words.scm`. It counts the words of a line, and has a mistake.

```scheme words.scm
(import (scheme base) (scheme write) (scheme file) (scheme process-context) (srfi 1) (srfi 69) (srfi 132) (srfi 152))

(define (count-words text)
  (let ((t (make-hash-table)))
    (for-each (lambda (w) (hash-table-update!/default t w (lambda (n) (+ n 1)) 0))
              (string-split text " "))
    t))

(define (longest words)
  (fold (lambda (w best) (if (> (string-length w) (string-length best)) w best))
        (car words) (cdr words)))

(define (show . l) (for-each display l) (newline))
(define (report path)
  (let ((t (count-words (call-with-input-file path read-line))))
    (show (hash-table-size t) " words, the longest is " (longest (hash-table-keys t)))
    (show "most frequent: " (caar (list-sort (lambda (a b) (> a b)) (hash-table->alist t))))))

(report (cadr (command-line)))
```

`tower run` compiles it, loads it, and runs it; the library is compiled already, so that is quick.

```sh
$ echo "the cat and the dog and the bird" >input
$ tower run words.scm input
5 words, the longest is bird
error: >: not both numbers: ("cat" . 1) ("the" . 3)
  0 in %order (lib/exact.scm:...)
  1 in %exact> (lib/exact.scm:...)
  2 in lambda (words.scm:17): a = ("cat" . 1), b = ("the" . 3)
  3 in sort (lib/srfi/132.sld:...): ...
  4 in (srfi 132)list-stable-sort (lib/srfi/132.sld:...): ...
  5 in report (words.scm:14)
  6 in %main: _ = "most frequent: "
```

The backtrace is that of optimized machine code: some procedures are inlined, and have
no frame, and only variables that are still needed are there. `tower debug` starts the REPL instead of ending. It is the one of section 1, so the
variables of the program can be used:

```repl tower debug words.scm input
5 words, the longest is bird
error: >: not both numbers: ("cat" . 1) ("the" . 3)
  0 in %order (lib/exact.scm:...)
  1 in %exact> (lib/exact.scm:...)
  2 in lambda (words.scm:17): a = ("cat" . 1), b = ("the" . 3)
  3 in sort (lib/srfi/132.sld:...): ...
  4 in (srfi 132)list-stable-sort (lib/srfi/132.sld:...): ...
  5 in report (words.scm:14): _ = "most frequent: "
  6 in %main
1> ,q
```

`sort` compares pairs, so it should be `(> (cdr a) (cdr b))`. Correct it, and make a
program that needs nothing of all this, not even a library of ours:

```sh
$ sed -i 's/(> a b)/(> (cdr a) (cdr b))/' words.scm
$ tower words.scm -o words
...
$ ./words input
5 words, the longest is bird
most frequent: the
$ tower words.scm -c | wc -l    # the C code
...
```

To stop somewhere before it goes wrong, say so at the start: `-b` with a procedure or a line, `-t` with a
procedure to trace. Lines are run by the interpreter, and only in the procedure where you ask for them; the rest
of the program remains compiled.

```repl tower debug -b words.scm:11 -t longest words.scm input
(longest ("the" "cat" "and" "dog" "bird"))
stopped at words.scm:11, before (car words)
  0 in longest (words.scm:9): words = ("the" "cat" "and" "dog" "bird")
1> ,b
  0 in longest (words.scm:9): words = ("the" "cat" "and" "dog" "bird")
  1 in report (words.scm:14): ...
  2 in %main
1> words
("the" "cat" "and" "dog" "bird")
1> ,unbreak
breakpoints: ()
1> ,go
= "bird"
5 words, the longest is bird
most frequent: the
```

More of this in [DEBUGGING.md](DEBUGGING.md): advice, stepping, threads, and which calls are not seen.

The profiler looks at the stack at regular intervals, at the next `POLL`. The program is the
same as without it, and as fast.

```scheme slow.scm
(import (scheme base) (scheme write) (srfi 1))
(define (prime? n) (let loop ((d 2)) (cond ((> (* d d) n) #t) ((= (remainder n d) 0) #f) (else (loop (+ d 1))))))
(define (primes-below n) (filter prime? (iota (- n 2) 2)))
(define (digits n) (map (lambda (c) (- (char->integer c) 48)) (string->list (number->string n))))
(display (apply + (append-map digits (primes-below 3000000))))
(newline)
```

```sh
$ tower profile slow.scm
6142234

... samples

    own    all  procedure
   85.0%   85.0%  prime? (slow.scm:2)
...
    2.0%   92.0%  primes-below (slow.scm:3)
...

    own    all  line
   85.0%   85.0%  slow.scm:2: (define (prime? n) (let loop ((d 2)) (cond ((> (* d d) n)...
...
```

`own` is the time in the procedure itself, `all` includes what it calls. There are 250 samples
in a second on many systems, so a program should run for a second or more. `-o stacks` writes them for flame graphs.

## 8. Modules

*Language: Tower Scheme.*

A library is a file of its own, found by its name: `(rpn stack)` is `rpn/stack.sld`, next to the program.

```sh
$ mkdir -p rpn
```

```scheme rpn/stack.sld
(define-library (rpn stack)
  (export new-stack push! pop!)
  (import (scheme base))
  (begin
    (define-record-type stack (make-stack items) stack? (items stack-items set-stack-items!))
    (define (new-stack) (make-stack '()))
    (define (push! s x) (set-stack-items! s (cons x (stack-items s))))
    (define (pop! s)
      (let ((l (stack-items s)))
        (set-stack-items! s (cdr l))
        (car l)))))
```

```scheme calculate.scm
(import (scheme base) (scheme write) (scheme process-context) (rpn stack))
(define (apply-operator op a b)
  (case op ((+) (+ a b)) ((-) (- a b)) ((*) (* a b)) ((/) (/ a b)) (else (error "unknown operator" op))))
(define (calculate tokens)
  (let ((s (new-stack)))
    (for-each (lambda (token)
                (push! s (or (string->number token)
                             (let* ((b (pop! s)) (a (pop! s))) (apply-operator (string->symbol token) a b)))))
              tokens)
    (pop! s)))
(display (calculate (cdr (command-line))))
(newline)
```

```sh
$ tower run calculate.scm 3 4 + 5 /
7/5
$ tower calculate.scm -o calculate
$ ./calculate 1 2 -
-1
```

The library that comes with Tower is compiled only once. A program and its own libraries are compiled together, so a call of `push!` costs no more than if it
were in the program, and may be inlined. The linker takes from ours what is needed: this executable has 1 MB. `tower --whole` compiles that part of our library with
the program, too: that takes many times as long, and is for programs whose inner loops call it.

In the REPL one imports in the same way. What a library does not export is not visible:

```repl tower
> (import (rpn stack))
> (define s (new-stack))
> (push! s 'something)
> s
#<stack items: ...>
> (pop! s)
something
> (stack-items s)
error: unbound variable: stack-items
1> ,q
> ,q
```

Projects with several programs and libraries, and those of others: [PROJECTS.md](PROJECTS.md). The core language has modules of another kind, which are compiled
separately: [MODULES.md](MODULES.md).

## 9. The core language

*Language: core.*

Tower is written in it: the compiler, the library, the REPL, and the front end for R7RS. Programs for it are run with `tower run --core`, and `tower --core` is its REPL, with
the same commands. It is a small Scheme: lexical scope, proper tail calls, `call/cc`, only `#f` is false. What is different, on purpose:

```repl core
> (* 1000000000 1000000000)
1000000000000000000
> (* 10000000000 1000000000)
error: fixnum overflow: 10000000000 1000000000
1> ,q
> (list (/ 6 3) (/ 1 3) (exact->inexact 7))
(2 0.3333333333333333 7.0)
> (string-length "été")
5
> (string->list "été")
(#\xe9 #\t #\xe9)
```

Fixnums have 61 bits, and overflow is an error: never a wrong answer, and never a bignum.
A file that starts with `(exact-numbers)` has integers of any size and ratios instead, for what is written
in it; typed here, the form holds for what is typed after it. What that costs is in [NUMBERS.md](NUMBERS.md).
Strings are sequences of bytes, UTF-8 by convention. Operands are evaluated from left to right.
There are records, pattern matching, and hash tables that remember the order of insertion:

```repl
> (define-record point x y)
> (define p (make-point 3 4))
> p
#<point x: 3 y: 4>
> (point-x '(3 4))
error: point-x: bad argument: (3 4)
  0 in point-x (typed:...): r = (3 4)
1> ,q
> (define (simplify e)
    (match e
      (('+ 0 x) (simplify x))
      (('* 1 x) (simplify x))
      ((op a b) (list op (simplify a) (simplify b)))
      (_ e)))
> (simplify '(+ (* 1 a) (+ 0 b)))
(+ a b)
> (define t (make-table))
> (for-each (lambda (w) (table-update! t w (lambda (n) (+ n 1)) 0)) '(to be or not to be))
> (table->list t)
((to . 2) (be . 2) (or . 1) (not . 1))
```

Macros are procedures from forms to forms. They are not hygienic; `,m` shows one expansion.

```repl
> (define-macro (swap! a b) (let ((t (gensym))) `(let ((,t ,a)) (set! ,a ,b) (set! ,b ,t))))
> ,m (swap! x y)
(let ((g... x)) (set! x y) (set! y g...))
```

`,d` describes any object, and `,s` shows the source of a procedure. All of the library is in
[LIBRARY.md](LIBRARY.md), the language in [LANGUAGE.md](LANGUAGE.md).

```repl
> ,d simplify
procedure simplify (e), from typed:...
(lambda (e) (match e (('+ 0 x) (simplify x)) (('* 1 x) (simplify x)) ((op a b) (list op (simplify a) (simplify b))) (_ e)))
> ,d p
record point
  x = 3
  y = 4
> ,q
```

## 10. Macros that are procedures

*Language: Tower Scheme, with the extension `(tower syntax)`.*

The macros of the report are rules, and rules cannot say what is wrong. Here is a loop, first with one:

```repl tower
> (define-syntax for
    (syntax-rules (in) ((_ x in l body ...) (for-each (lambda (x) body ...) l))))
> (for x in '(1 2 3) (write (* x x)) (newline))
1
4
9
> (for 5 in '(1 2 3) (newline))
error: typed:4: bad syntax: (lambda (5) (newline))
```

The user of `for` has written no `lambda`. With `(tower syntax)` a macro can be a procedure, from the form to another one.
`syntax-case` has the patterns of `syntax-rules`, but what follows a pattern is an expression. `#'` makes a form from a
template. In between, anything can be computed:

```repl
> (import (tower syntax))
> (define-for-syntax (check-name x)
    (if (not (identifier? x)) (syntax-violation 'for "expected a name, not" x)))
> (define-syntax for
    (lambda (stx)
      (syntax-case stx (in)
        ((_ x in l body ...)
         (begin
           (check-name #'x)
           #'(for-each (lambda (x) body ...) l)))
        (_ (syntax-violation 'for "expected (for name in list body ...), not" stx)))))
> (for 5 in '(1 2 3) (newline))
error: typed:16: for: expected a name, not 5
> (for x '(1 2 3) (newline))
error: typed:17: for: expected (for name in list body ...), not (for x '(1 2 3) (newline))
```

The macro runs while the program is expanded, when the program's own procedures do not exist yet. So its helper is
defined with `define-for-syntax`. In a compiled program there is nothing left of either.

`,expand` shows what macros make of a form, step by step. This one uses `for`:

```repl
> (define-syntax for-pairs
    (syntax-rules ()
      ((_ x y l body ...) (for p in l (let ((x (car p)) (y (cdr p))) body ...)))))
> ,expand (for-pairs p q '((1 . 2)) (write (+ p q)))
1. for-pairs, defined at typed:18
(for-pairs p q '((1 . 2)) (write (+ p q)))
=>
(for p.1 in.1 '((1 . 2)) (let ((p (car p.1)) (q (cdr p.1))) (write (+ p q))))
2. for, defined at typed:8
(for p.1 in.1 '((1 . 2)) (let ((p (car p.1)) (q (cdr p.1))) (write (+ p q))))
=>
(for-each (lambda (p.1) (let ((p (car p.1)) (q (cdr p.1))) (write (+ p q))))
          '((1 . 2)))
> ,q
```

There are two variables called `p` here. The one with `.1` was inserted by the first step, the other is ours, and they do
not get into each other's way: that is hygiene. How it works is in [EXPANDER.md](EXPANDER.md), and all that
`(tower syntax)` has in [R7RS.md](R7RS.md#tower-syntax).

## 11. An interpreter that disappears

*Language: core.*

An interpreter for a small language is quickly written. This one is for arithmetic with one
variable, `x`, and calls of the program itself:

```scheme arith.scm
(define (run program x)
  (let eval ((e program))
    (match e
      ('x x)
      (('+ a b) (+ (eval a) (eval b)))
      (('- a b) (- (eval a) (eval b)))
      (('* a b) (* (eval a) (eval b)))
      (('if0 a b c) (if (= (eval a) 0) (eval b) (eval c)))
      (('self a) (run program (eval a)))
      (_ e))))

(define factorial (specialize run '(if0 x 1 (* x (self (- x 1))))))
(print (factorial 10))
```

`(specialize run program)` is a procedure that takes the other arguments of `run`. As the program is known,
the compiler can do all that depends on it only, in advance. `--explain` shows what is left:

```sh
$ tower --core arith.scm -o arith --explain
specialized in factorial: ... steps, ... versions, 0 restarts; ... operations left
(define (run~1 x) (if (= x 0) 1 (* x (run~1 (- x 1)))))
(define (factorial x) (run~1 x))
$ ./arith
3628800
```

No `match`, no list, no `eval`: you have written an interpreter, and got a compiler. It works in the REPL too,
where `,compile` does it:

```repl
> (define (power n x) (if (= n 0) 1 (* x (power (- n 1) x))))
> (define cube (specialize power 3))
> (cube 5)
125
> ,compile
compiled 2 procedures in 340 ms
> (cube 5)
125
```

The library's regular expressions are made like this. A pattern that is a constant becomes a loop over the bytes of the
text; one that is known only when the program runs is interpreted, by the same code ([REGEXP.md](REGEXP.md)):

```scheme dates.scm
(include-library "regexp")
(define date (regexp "(\\d+)-(\\d+)"))
(define text "from 12-24 to 12-26")
(print (regexp-matches date text))
(print (regexp-replace date text (lambda (m) (string-append (match-text m 2) "." (match-text m 1) "."))))
```

```sh
$ tower run --core dates.scm
(#(from 12-24 to 12-26 5 10 5 7 8 10) #(from 12-24 to 12-26 14 19 14 16 17 19))
from 24.12. to 26.12.
```

`examples/languages/` has larger ones, among them regular expressions, and a functional language in which one can write whole
files (`#lang small`). [SPECIALIZE.md](SPECIALIZE.md) says when this is worth it, how it works, and where it ends.

## 12. The bootstrap

The repository contains no generated code. `make` compiles `seed/seed.c`, an interpreter for the core
language, which runs the compiler, from source, on itself. This gives `build/stage1.c`. From such C,
gcc makes a compiler, which compiles itself again: `build/stage2.c` must be the same, byte for byte,
or `make` stops.

One can go through it by hand, here for a small program: first the seed, then the compiler itself.
`$TOWER` is the directory of the repository.

```sh
$ cd "$TOWER" && echo '(print (map (lambda (x) (* x x)) (iota 5)))' >build/squares.scm
$ cd "$TOWER" && build/seed src/main.scm build/squares.scm --library lib/ -o build/squares-1.c
$ cd "$TOWER" && build/tower-compiler build/squares.scm --library lib/ -o build/squares-2.c
$ cd "$TOWER" && cmp build/squares-1.c build/squares-2.c && bin/tower build/squares-2.c -o build/squares && build/squares
(0 1 4 9 16)
```

To change the compiler, edit `src/`, and say `make quick`: the last good compiler makes the new one, and gcc compiles only the parts
that have changed, some ten seconds ([how](COMPILE-TIME.md#the-development-loop)). Before you give it to others, say `make`, which starts from the seed, as do `make check` and `make reproduce`. The passes are, in this order, `expand`,
`optimize`, `lower`, `improve` and `backend-c`; `src/compile.scm` puts them together. `--ir` stops
before the last one:

```sh
$ cd "$TOWER" && build/tower-compiler build/squares.scm --library lib/ --ir | head -c 300
(program () ...
(proc %main () #f 0 (let .t.9221 (%record '#f '%pieces '(head end first)) (do ...
```

From here: [IR.md](IR.md), [RUNTIME.md](RUNTIME.md) on the stack, the collector and the threads,
and [VALUES.md](VALUES.md) on how a word says what it is.

