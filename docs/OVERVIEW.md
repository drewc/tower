# How Tower works, and why it is interesting

This part is for reading at leisure. It assumes that you know how Scheme systems are built. The details are in `docs/`; the file is named at the end of each section.

## The idea in one page

Tower is a tower of languages, each written in the one below it:

```
  your own language        #lang, or an interpreter that is compiled away
  R7RS Scheme              hygienic macros, libraries, exact numbers, SRFIs
  the core language        a small strict Lisp; compiler and library are written in it
  the low level            machine words, addresses, loads and stores; same syntax and macros
  C                        readable, made of a small set of explained macros
```

All levels share one syntax, one reader, one compiler. Macros work at all of them. What a high level needs from a low one can be written in the same file.

Four decisions give the system its character:

1. **One test for everything.** A single comparison detects a full heap, a full stack, the end of a time slice, a request from another thread, and control-C.
2. **The stack is an object waiting to happen.** Capturing a continuation copies nothing, at any depth. Threads, deep recursion and precise garbage collection follow from the same mechanism.
3. **Fast paths that may give up.** Recursive procedures are ordinary C functions. When anything unusual happens, they stop, and slower general code goes on from exactly there.
4. **The program can always be looked at.** Optimized code still has backtraces with variables, and an error opens a REPL inside the failed computation.

## The core language

The core has few forms: `quote`, `if`, `set!`, `lambda`, `begin`, `let`, `letrec`, `define`, `define-macro`, and a few for files and modules. All else is a macro in `lib/macros.scm`: `cond`, `case`, `do`, `while`, `match`, `define-record`.

```scheme
(define-record point x y)            ; make-point point? point-x set-point-x! ...

(define area                         ; one procedure for each number of arguments
  (case-lambda
    ((side) (* side side))
    ((a b)  (* a b))))

(define (simplify e)
  (match e
    (('+ 0 x) (simplify x))
    (('* 1 x) (simplify x))
    ((op a b) (list op (simplify a) (simplify b)))
    (_ e)))
```

It differs from Scheme where a compiler's own language should be simple and strict:

- Evaluation order is defined: from left to right.
- Fixnum overflow is an error, never a wrong answer. A file that begins with `(exact-numbers)` has integers of any size and ratios instead; R7RS programs always have them.
- Strings are bytes.
- Its macros are procedures on plain lists, not hygienic. Hygiene comes one level up.
- Recursion is limited only by memory. Running out is an error that can be handled.

The compiler, with the REPL, is about 19,900 lines of this language. *(LANGUAGE.md)*

## Values: one word each

Every value is a 64-bit word. The low three bits say what it is:

| Low bits | Meaning |
|:---|:---|
| `000` | fixnum, 61 bits |
| `001` | pair: the address of car and cdr, without a header |
| `010` | other object: the address of a header and fields |
| `011` `110` `111` | **flonum, in the word itself** |
| `100` | address of code |
| `101` | constants: `#f`, `()`, characters, headers |

Most flonums need no memory. This is *Float Self-Tagging*, by Melançon, Serrano and Feeley (2025). The top three bits of the exponent of nearly every double in practice are `011`, `100` or `000`. We rotate the word by four and add 3, and those bits *become* the tag:

```
  encode:  w    = rotl(bits, 4) + 3        good if the low bits are 3, 6 or 7
  decode:  bits = rotr(w - 3, 4)
```

Zero and all magnitudes from 2^−255^ to 2^257^ fit into the word. Only the others are allocated.

A small trick that pays everywhere: in the header of an object, the count sits so that `header >> 13` *is* the tagged fixnum. An index check needs no untagging. *(VALUES.md)*

## One region, one test

Each processor has a region of 1 MB. Objects grow from the bottom, the stack from the top:

```
  low        hp ->                <- sp          high
   [ objects  |        free        |  stack frames ]
```

At the start of a segment of code that needs space there is one comparison: `sp - hp < reserve`. It fails if the heap is full, or the stack is. Whoever wants the attention of the processor sets `reserve` to a huge number, and then it fails too: that is how time slices end, how another processor asks for a collection, and how control-C arrives.

So nothing can happen to a program at any other place. Between two tests, code may hold untagged pointers and half-initialized objects, without telling anybody. There are no safe points to describe and no stack maps.

This test is also the largest cost of the design: tests for space are about 10% of the instructions of our real programs. Two changes in progress attack it. One places the test only on the ways through a procedure that need it. The other makes reading `reserve` cheaper for the C compiler.

## Continuations: nothing is copied

To capture the current continuation, we write a header just below the stack, *where the stack is*, and go on below that:

```
  before:  [ free             | frame | frame | frame ]
                              sp                    high

  after:   [ free | underflow | header, state | frame | frame | frame ]
                  sp
```

The stack has become a heap object by being given a header. The *underflow frame* points to it. When the program returns into that frame, some frames are copied back: first a little, then twice as much each time, up to 32 words at once. A deep stack takes few steps, and two generators that take turns copy only what they use.

What this one mechanism gives:

- `call/cc` in constant time, at any depth.
- Deep recursion: when stack and heap meet, capture the stack and go on in a new region.
- Green threads: a thread that is not running *is* a continuation.
- A precise collector: at a collection all stacks are captured, and then there are only objects.

With today's change (in its last tests), many continuations are not made at all. In

```scheme
(call/cc
  (lambda (return)
    (for-each (lambda (x) (if (negative? x) (return x))) l)
    #f))
```

`return` only leaves. If, after inlining, all its calls are in the same procedure, `(return x)` becomes a jump. The compiler first assumes that this works. Once it knows which procedure each call ends up in, it checks; if it was wrong for some continuation, it analyzes the procedure again and keeps that one. Continuations that leave through several procedures come next: a mark on the stack instead of a capture. *(RUNTIME.md)*

## From Scheme to C

*The whole way, with the reasons for its order: [PIPELINE.md](PIPELINE.md).*

The passes: read, expand, optimize, specialize if asked, lower to an intermediate language, improve, check, write C. The intermediate language is deliberately small. Every operand is a variable or a constant, and evaluation order is the order of the text. A checker verifies it after the passes, including that each procedure tests for space where it must. A back end is then a walk over a tree.

Here is a real example, as the compiler writes it today:

```scheme
(define (count-leaves t)
  (if (pair? t) (+ (count-leaves (car t)) (count-leaves (cdr t))) 1))
```

```c
inline word d_count_leaves(word *sp, word t_1) {
    if (IS_PAIR(t_1)) {
        word t_2 = CAR(t_1);
        if (!STACK_LEFT) goto stop1;
        word v_1 = d_count_leaves(sp - 2, t_2);
        if (UNLIKELY(v_1 == STOPPED)) {
            LATE_FRAME(1, f_count_leaves_r1); SAVED(1) = t_1; return STOPPED; }
        word t_3 = CDR(t_1);
        word v_2 = d_count_leaves(sp - 2, t_3);
        if (UNLIKELY(v_2 == STOPPED)) {
            LATE_FRAME(1, f_count_leaves_r2); SAVED(1) = v_1; return STOPPED; }
        word t_4; FIX_OP(t_4, v_1, v_2, FIX_ADD_OVERFLOWS, goto stop3);
        return t_4;
      stop3:
        STOP_RETURNING(v_2, f_count_leaves_r2, 1, v_1);
    }
    return FIX(1);
  stop1:
    STOP_AT(f_count_leaves_slow, NOTHING, 1, t_1);
}
```

(Only the line breaks are mine.)

This is the *direct* version: a C function that calls itself on the C stack, so gcc can inline several levels of the recursion. It knows nothing of continuations, threads or collections. If there is no space, somebody interrupts, or an operand is not a fixnum, it writes the frame that the general code would have pushed and returns `STOPPED`. Each caller sees that, adds its own frame, and returns `STOPPED` too. When the last one has returned, our own stack looks as if the C functions had never existed, and the general version continues.

The general version consists of *segments*: C functions without a C frame, which pass everything in registers and end in a guaranteed tail call. A Scheme loop becomes a C loop:

```c
sum_list_1_entered:
    if (l_2 == NIL) { RETURN(acc_2); }
    if (UNLIKELY(!(IS_PAIR(l_2)))) TRAP(...);
    word t_1 = CDR(l_2);
    word t_2 = CAR(l_2);
    word t_3; ADD(t_3, acc_2, t_2, TRAP(...));
    l_2 = t_1;
    acc_2 = t_3;
    goto sum_list_1;
```

(Shortened: the operands of `TRAP` say what failed, and with which values.) *(IR.md, DIRECT.md)*

## Optimizations that matter

- **What a test has shown is remembered.** After `(pair? x)`, or after a `car` that did not fail, nobody tests `x` again on that way. The example above shows it: one test, then `CAR` and `CDR` without any.
- **Peeling.** The first turn of a small inner loop is copied before it. Its checks of things that do not change serve all other turns. No analysis has to find them. The inner loop of a matrix product went from 57 to 36 instructions.
- **Flonums in registers.** `sum` in a loop is a C `double`. If a value may be a fixnum but is used only as a double, nobody can tell the difference, so it is converted at once.
- **Copies for known procedures.** When `(map f l)` has a known `f`, the call gets its own copy of the loop, with `f` inlined. The library is written plainly and needs no special versions.
- **Small procedures that call nothing are inlined more eagerly than others**, since most of a call's cost is what surrounds it: the frame, saved variables, forgotten types.
- **Clauses by number of arguments.** A call of a `case-lambda` goes straight to the clause that fits. Nobody makes a list of arguments.

What we do not have: whole-program types, versions of basic blocks, a JIT. In our measurements type tests in the program's own code are not where larger programs lose most. Two thirds of their instructions are in the library and the runtime. *(PERFORMANCE.md, FASTER.md)*

## The garbage collector

It copies what is alive to fresh blocks, with all processors that were running threads helping. An object is claimed by copying it first, then replacing its first word by compare-and-swap. Large objects stay where they are. Each word says itself whether it is a pointer, so the collector needs only the size of an object.

Three things make copying fast:

- **Lists stay in order.** After a pair comes the pair in its cdr, so programs find the next pair beside the last one, and so does the next collection.
- **Objects are requested before they are needed.** The address of an object still to be copied waits in a queue of eight while the processor fetches the object.
- **Work is divided only when somebody has none.** Every 64 words a worker looks whether another is hungry.

The collector is written so that its cost follows from allocation: the next collection comes when twice as much has been allocated as was alive.

What it costs today: 8% of the instructions of our real programs, 28% in the JSON program, which makes many small objects that live. An experiment with generations is finished: 4% less time on 12 real programs, but fannkuch, which writes a lot, takes 17% more, because each store into an object that may be old needs a test. So I recommend against it for now. *(RUNTIME.md)*

## Threads

A green thread starts and is waited for in about 100 ns, and a hundred thousand of them are no problem. They run on all cores. C knows four operations: save this thread, make one ready, run another, sleep. Mutexes, condition variables, channels and futures are written in the language, with one more primitive: compare-and-swap on a field of a record.

The state of a channel or mutex is one field that holds immutable data. A change computes the new state, then swaps it in. A thread is saved *before* it puts itself on a list of waiting threads, so there is no window in which a wake-up is lost.

**Races are found, not awaited.** `tower explore` runs a small concurrent program under all schedules of its threads, and shows the first that goes wrong:

```
  BAD SCHEDULE, found in run 8: wrong result: 1
    main:      reads count: 0        (work, count.scm:4)
    thread 1:  reads count: 0        (work, count.scm:4)
               sets count: 0 -> 1    (work, count.scm:4)
    main:      sets count: 1         (count.scm:4)
```

(Shortened.) We use it on our own scheduler and thread library. And `tower record` writes a small log of a run, with its threads; `tower replay` repeats it exactly, also in the debugger, where one can go *backwards*, to the place where a variable got its value. *(REPLAY.md)*

## Macros with sets of scopes

R7RS programs are expanded with Matthew Flatt's *Binding as Sets of Scopes*. An identifier is a symbol with a set of scopes. Each binding form makes a new scope and adds it to everything inside. A reference means the binding whose set is the largest subset of its own.

Macros are procedures, hygienic by default, and can break hygiene on purpose:

```scheme
(define-syntax while                       ; `break' is meant to be captured
  (lambda (stx)
    (syntax-case stx ()
      ((k test e ...)
       (with-syntax ((break (datum->syntax #'k 'break)))
         #'(call/cc (lambda (break)
             (let loop () (when test e ... (loop))))))))))
```

With the new treatment of continuations, such a `break` can become a plain jump. This is the point of the whole system: the macro is written for its meaning, and the compiler removes what it costs.

Our version differs from Racket's in one way that keeps it small and fast. What the reader gives stays plain pairs and symbols, and a syntax object says "add these scopes to all that is in here". Adding a scope to a form of any size is one step. A program without macros makes no syntax objects at all. Code of phase 1 runs in the compiler, what expands that code is phase 2, and so on without a limit. *(EXPANDER.md)*

## Write an interpreter, get a compiler

If a program for an interpreter is known at compile time, the interpreter can be evaluated away. This is partial evaluation; the first Futamura projection, built into the compiler.

```scheme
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
```

The compiler shows what is left of it:

```scheme
(define (run~1 x) (if (= x 0) 1 (* x (run~1 (- x 1)))))
```

No `match`, no list, no `eval`. The recursion of the interpreted program has become a recursive procedure. CPU seconds of some interpreters of one or two pages:

| | Interpreted | Specialized | By hand, Tower | By hand, C |
|:---|---:|---:|---:|---:|
| regular expressions | 1.378 | 0.238 | 0.349 | 0.080 |
| a stack machine | 4.432 | 0.244 | 0.164 | 0.071 |
| brainfuck | 0.769 | 0.079 | 0.080 | 0.010 |
| small functional language | 27.305 | 0.085 | 0.090 | 0.620 |

(The C version of the last one allocates with `malloc`, which is why it is slow.) A file that begins with `#lang name` is written in the language that `name.scm` defines. So a new language is a page of `match`, and its programs are compiled.

For an expressive system this may be the most important part. It works in the core language only; R7RS programs do not have it yet. *(SPECIALIZE.md)*

## The low level

Below pairs and closures there is a language of machine words, with the same syntax and macros:

```scheme
(define-primitive (%hash-bytes (p word) (n word)) word
  (let ((h 5381))
    (for (i 0 n)
      (set! h (* (bitwise-xor h (load-byte (+ p i))) #x9E3779B97F4A7C5)))
    (set! h (bitwise-and h #xFFFFFFFFFFFFFFF))
    (bitwise-xor h (shift-right h 30))))
```

This defines a *new primitive*, an operation like `car`. It cannot allocate or be interrupted, so addresses stay good while it runs. It checks nothing; the ordinary procedure around it does. UTF-8, ports, and the shortest digits of flonums are written this way.

It is one answer to your question on manual memory and unsafe code: the means exist, but only in small pieces with a clear border. What is missing is the convenient part, records in memory that you manage yourself, and infix notation. *(LOWLEVEL.md)*

## Looking inside

```
> (define (root x) (if (< x 0) (error "negative:" x) (sqrt x)))
> (define (half-root x) (/ (root x) 2.0))
> (half-root -9)
error: negative: -9
  0 in root (typed:1): x = -9
  1 in half-root (typed:2): x = -9
1> x
-9
1> ,return 3.0
1.5
```

After an error the REPL is *inside* the failed computation. Expressions can use the variables of any frame, and `,return` lets a call of `error` return a value, with which the program goes on. The same works for native programs. `,compile` turns what you have typed into machine code in a fraction of a second. The profiler shows time by procedure and line in the same code that runs without it. *(DEBUGGING.md)*

## Starting from nothing

The repository contains no binary and no generated code. `seed/seed.c`, a simple interpreter of about 2,300 lines of C, runs the compiler on its own source. The result compiles itself again and must give the same bytes. `make reproduce` checks that every C compiler on the machine leads to the same bytes, in any directory.

And Gambit can run our compiler and must write the same C as well. Two unrelated systems agree on 24 MB of output. For somebody to hide something in it, as in Ken Thompson's *Reflections on Trusting Trust*, both would have to contain the same trick. David A. Wheeler calls this diverse double-compiling.

## Where it is weak

An honest list, as of today:

- Of our twelve larger programs, Chez still runs two faster: the one that compares texts, and the one with large integers.
- A call with its return costs 13 instructions; Chez needs 10. Closures called through a variable are slow.
- `nbody` takes 7 times as long as in C, since records hold their flonums as tagged words. A branch with raw fields exists.
- Generators through captured continuations: 4702 instructions against 4146 in Chez.
- Building the whole system takes some 400 seconds of processor time, nearly all of it in gcc.
- There is one target, C with gcc. The design allows others, and none is being built, as you decided.

## If you want to read further

`docs/TUTORIAL.md` is a tour of twenty minutes. Then `RUNTIME.md`, for the ideas above in full, and `FASTER.md`, on the ways to remove type checks, with the literature. The papers worth taking along: *Float Self-Tagging* (Melançon, Serrano, Feeley 2025); *Binding as Sets of Scopes* (Flatt 2016); *Compiler and Runtime Support for Continuation Marks* (Flatt, Dybvig 2020); *Static Basic Block Versioning* (Melançon, Feeley, Serrano 2024); *From Folklore to Fact* (Farvardin, Reppy 2020), which compares ways to implement stacks and continuations.
