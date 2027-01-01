# From source to machine code: the pipeline

What happens to a program, in which order, and why in this order; and a list of all optimizations. This is the compiler as it is on 30 December 2026. Where something is only planned, it says so.
Details are in [IR.md](IR.md), [TYPES.md](TYPES.md), [DIRECT.md](DIRECT.md); the lower half is in [LOWER-IR.md](LOWER-IR.md).

    source text
      | read                                   lib/reader.scm
      v
    forms
      | expand: macros, names, libraries       src/expand.scm (core); src/r7rs.scm, src/scopes.scm
      |   declarations, arithmetic             src/declare.scm, src/arithmetic.scm
      v
    CORE, a tree: 15 or so forms               docs/LANGUAGE.md
      | specialize, if asked                   src/specialize.scm      core only
      | optimize: inline, fold, drop           src/optimize.scm        whole program, on demand
      | forwards, downward                     src/forwards.scm, src/downward.scm
      v
      | lower: closures, loops, joins          src/lower.scm, src/clauses.scm
      v
    IR, a tree in which each result has a name docs/IR.md
      | clean                                  src/improve.scm
      | places: types of the whole program     src/places.scm          repeated until nothing changes
      |   and the kinds of objects there are   src/kinds.scm           only with --whole
      | specialize-types, sweep                src/improve.scm, src/facts.scm, src/complex.scm
      |   and inline, in the same walk         src/inline.scm
      | check                                  src/ir-check.scm        always; a mistake stops the compiler
      v
      | leaves, direct: functions of the host  src/leaves.scm (only for C), src/direct.scm
      |   which of their values are doubles    src/doubles.scm         if the target has them (only C)
      | live, frames: what calls save          src/live.scm, src/blocks.scm
      | cut, share                             src/cut.scm, src/segments.scm
      | settle: tests, stores, who is to blame src/settle.scm, src/checks.scm
      | check                                  src/segment-data.scm    always, too
      v
    SEGMENTS, trees that refer to each other   docs/LOWER-IR.md
      | write                                  src/backend-c.scm, src/counted.scm, src/direct-c.scm
      |   or WebAssembly, and that is all     src/backend-wasm.scm, src/direct-wasm.scm
      v
    C text
      | gcc -O3; -O2 for the library           nearly all of the time is spent here
      v
    machine code

## In short

| Question | Answer |
|:----|:----------|
| Closure conversion? | Yes, in `lower`, for each local procedure by itself, and a closure is the last choice. |
| Contification (a procedure becomes a label)? | Yes, the first choice: all calls return to the same place. Loops come from this. |
| Lambda lifting? | Yes, the second choice: all calls are known, so the captured variables become parameters. Not if they are many and the calls frequent. |
| Flat closures? | Yes: code, then the *values* of the captured variables. No links to outer environments. |
| Assignment conversion? | Yes: each variable that is assigned becomes a cell on the heap. |
| CPS? SSA? | Neither by name. The IR is a tree in A-normal form with `join` and `loop`, whose parameters do what those of blocks do in SSA. |
| Where are continuations? | On our own stack, not in closures. `call/cc` that only leaves a loop is a jump. |
| Tail calls? | All, as `musttail` calls of C; a `goto` within a procedure. |
| Whole program? | Program and its files, yes. The library and other modules are compiled apart, unless `--whole` is given, but what is small in them is inlined. |
| Types? | Found by the compiler, never declared: along paths, and over the whole program (0-CFA with sets of at most four procedures). |
| At run time? | No JIT, no profile, no versions of code made while the program runs. |

## An example

    (define (sum-list l)
      (let loop ((l l) (acc 0))
        (if (pair? l) (loop (cdr l) (+ acc (car l))) acc)))
    (define (sum-of f l) (if (null? l) 0 (+ (f (car l)) (sum-of f (cdr l)))))
    (print (sum-list '(1 2 3)) " " (sum-of (lambda (x) (* x x)) '(1 2 3)))

**IR**, from `build/tower-compiler example.scm --library lib/ --ir`, with line breaks added and descriptions for error messages left out:

    (proc sum-list (l.3951) #f 0
      (loop loop.8873 (l.3953 acc.3954) (l.3951 '0)
        (if (pair? l.3953)
            (let t.8874 (%cdr l.3953)
              (let t.8875 (%car l.3953)
                (let t.8876 (+ acc.3954 t.8875)
                  (goto loop.8873 t.8874 t.8876))))
            (return acc.3954))))

    (proc %main/sum-of-1 (l.3963) #f 0
      (if (null? l.3963)
          (return '0)
          (let x.3964 (car l.3963)
            (let t.8920 (* x.3964 x.3964)
              (let t.8921 (%cdr l.3963)
                (call v.8922 (known %main/sum-of-1) (t.8921)
                  (let t.8923 (%fx+ t.8920 v.8922) (return t.8923))))))))

What has happened, and who did it:

| Seen in the IR | Because of |
|:--|:--|
| the named `let` is a `loop`, not a closure | lower |
| `%car` instead of `car`: after `(pair? l)`, no test is needed | specialize-types |
| in `sum-of`, `f` is gone: a copy of the procedure knows `(lambda (x) (* x x))` | optimize |
| there `car` still tests, as `l` is only known not to be `()`; `%cdr` after it does not | specialize-types |
| the copy calls itself as `known`: no test that it is a procedure, or of the number of arguments | optimize, lower |

**C** for the second one. A call ends a segment; what comes after it is another one, which finds its variables in a frame:

    SEGMENT(f__mainOVERsum_of_1) {
        word l_1 = a1;
        if (l_1 == NIL) { RETURN(FIX(0)); }
        POLL(f__mainOVERsum_of_1, 1);
        if (UNLIKELY(!(IS_PAIR(l_1)))) TRAP(...);
        word x_1 = CAR(l_1);
        word t_1; MUL(t_1, x_1, x_1, TRAP(...));
        word t_2 = CDR(l_1);
        FRAME(1, f__mainOVERsum_of_1_r1); SAVED(1) = t_1;
        JUMP1(f__mainOVERsum_of_1, UNUSED, t_2);
    }
    SEGMENT(f__mainOVERsum_of_1_r1) {
        word v_1 = a1;
        word t_1 = (SAVED(1));
        POP_FRAME(1);
        word t_3; FIX_OP(t_3, t_1, v_1, FIX_ADD_OVERFLOWS, TRAP(...));
        RETURN(t_3);
    }

`FIX_OP` instead of `ADD`: `(* x x)` traps if it is no fixnum, and so does the result of the call, so only the overflow is left to test.

The two lines of the loop of `sum-list` are in the C **three times**: in a C function for calls from which nothing can go wrong, in the segment of the procedure, and in one for the loop, where it goes on
after an interruption. The compilers themselves are built with `--small`, which writes such a loop once ([LOWER-IR](LOWER-IR.md)). The core compiler with its library is 705,000 lines of C, tables included.

## What becomes of a procedure

`lower` decides this once for each local procedure, in this order. The examples are programs in the core language (`tower --core`), and what the compiler makes of them, with the numbers behind the names and what is only for error messages left out.

### 1. A label: contification

If each call of a procedure returns to the same place, it needs no return address, so it is no procedure but a place to jump to. In the IR it is a `join`, or a `loop` if it calls itself:

    (define (sum-to n) (let loop ((i 0) (s 0)) (if (< i n) (loop (+ i 1) (+ s i)) s)))

    (proc sum-to (n)
      (loop loop (i s) ('0 '0)
        (if (< i n) (let t1 (%fx+ i '1) (let t2 (%fx+ s i) (goto loop t1 t2)))
            (return s))))

No call, no closure; `n` is just a variable of the same procedure. `decide-gotos!` starts by supposing this of every procedure that is only called, and takes it back until nothing changes. The IR has no loops
that jump into each other: of procedures that call each other in a circle, one is lifted instead. (Two small ones never get that far, as the optimizer puts one into the other: `even?` and `odd?` of the textbook are one loop.)

### 2. More parameters: lambda lifting

If all calls are known, but they return to different places, it stays a procedure. What it captures is given to it with each call:

    (define (tree-sum k t)
      (define (walk t) (if (pair? t) (+ (walk (car t)) (walk (cdr t))) (* k t)))
      (+ 1 (walk t)))

    (proc tree-sum/walk (t k)                                ; k has become a parameter
      (if (pair? t)
          (let t1 (%car t)
            (call v1 (known tree-sum/walk) (t1 k)
              (let t2 (%cdr t)
                (call v2 (known tree-sum/walk) (t2 k)
                  (let t3 (%fx+ v1 v2) (return t3))))))
          (let t4 (* k t) (return t4))))

`known` means: a jump to its code, without a test that it is a procedure or takes one argument. Nothing is allocated.

**The exception.** Three arguments travel in registers, the others through memory. A procedure with at least two captured variables, and at least two words too many for the registers, that is called in a loop or takes part in a recursion, gets a closure although all its calls are known
(`worth-a-closure`). It is made once, and each call passes one word. The calls stay known, so they still test nothing: `(call v (known many/walk self) (t))`.

### 3. A closure

What is left is used as a value: stored, returned, or given to somebody we do not know.

    (define (nested a) (lambda (b) (lambda (c) (list a b c))))

    (proc nested/lambda-1 (b) (let a (free 0)
      (let t (closure nested/lambda-2 a b) (return t))))     ; a is copied from one closure into the next

It is **flat**: `[code][a][b]`, the values themselves. So each captured variable is one load away, however deep the nesting, and a closure keeps alive only what it uses. The price is that variables are copied when a closure is made inside of another one.

- **Without captured variables** it is static data, `(proc constant-one/lambda-1)`: nothing is allocated, and two evaluations of the same `lambda` give the same object, which R7RS allows.
- **The header says how many arguments the code takes.** An unknown call compares one byte, `if (TAKES(f, 1))`, and jumps; only what fails this looks further ([VALUES.md](VALUES.md)).
- **Procedures of a `letrec` that refer to each other** are allocated together, and a reference to a later one is filled in afterwards by `closure-set!`.
- **Several clauses share one closure**, which holds an address for the usual number of arguments and one for all others.
- **Across a call**, a frame keeps the closure instead of the variables taken from it, if at least two of them, and all that were taken, are still needed; they are fetched again after the call. If one of them is dead by then, each is saved by itself: what it holds must not live on because of the closure (src/live.scm).

### Variables that are assigned

Closures copy values, so a variable that changes cannot be in one. Each variable with a `set!` lives in a cell, and what is copied is the cell:

    (define (counter) (let ((n 0)) (lambda () (set! n (+ n 1)) n)))

    (proc counter/lambda-1 ()
      (let n (free 0)
        (let t1 (cell-ref n)
          (let t2 (+ t1 '1)
            (do (cell-set! n t2) (let t3 (cell-ref n) (return t3)))))))

Captured or not makes no difference. In general that must be so: if a continuation is entered twice, both runs have copies of the frame, but R7RS wants them to share the variable. But where nothing in between can capture a continuation, the variable
could be a parameter of the loop, and that is **not done**: a sum in a loop with `(set! s (+ s i))` makes a cell, and its `+` tests what the named `let` above knows. Idiomatic Scheme rarely does this; translated programs do.

### Continuations

They are not closures: a call pushes a frame with its return address and the variables needed later, on a stack of our own. For `call/cc` there are three ways, from cheap to dear:

| | When | What it is |
|:--|:--|:--|
| `exit` in core | `k` is only called, and in the same procedure, once loops and local procedures are labels | a `goto`; there is no continuation (src/lower.scm) |
| `%exit-to` | `k` is only called while the `call/cc` waits, as far as known procedures can be followed | a mark on the stack, which the call of `k` cuts off (src/downward.scm) |
| capture | all else | the stack becomes an object where it is, in constant time ([RUNTIME.md](RUNTIME.md)) |

The usual search loop is the first kind; that `for-each` takes a procedure does not matter, as it has been specialized and inlined before:

    (define (first-neg l) (call/cc (lambda (k) (for-each (lambda (x) (if (< x 0) (k x))) l) #f)))

    (proc first-neg (l)
      (loop loop (l) (l)
        (if (pair? l)
            (let x (%car l) (if (< x '0) (return x) (let t (%cdr l) (goto loop t))))
            (if (null? l) (return '#f) (tail (known %trap) ('for-each l '#f))))))

### In the literature

These techniques are old and have names, under which one finds more. (References from memory; those that a source file is built on are in [CREDITS.md](CREDITS.md).)

| Here | Name | Where |
|:--|:--|:--|
| label | contification; "join points" | Fluet and Weeks, *Contification using dominators*, 2001; Kennedy, *Compiling with continuations, continued*, 2007; before them Steele, *RABBIT*, 1978 |
| more parameters | lambda lifting | Johnsson, 1985 |
| closure | flat closures, or display closures | Cardelli, *Compiling a functional language*, 1984; Dybvig's thesis, 1987 |
| closure rather than many parameters | | Keep, Hearn and Dybvig, *Optimizing closures in O(0) time*, 2012 |
| cell | assignment conversion | Kranz and others, *ORBIT*, 1986 |
| names for all results | A-normal form | Flanagan and others, *The essence of compiling with continuations*, 1993 |

## All optimizations

In the order in which they happen. "Limit" is what keeps them from making the program too large; an operation is a node of the tree.

### While core is made

| What | Effect | Limit | Where |
|:----|:---------|:-----|:----|
| Arithmetic in line | in programs with exact numbers, `(+ a b)` is a test for two fixnums whose sum is one, and else a call | | src/arithmetic.scm |
| Declarations and promises | `(declare (not safe))` leaves out tests; `(the type x)` and `assume` tell the types, tested in safe code | what the program says | src/declare.scm, [HINTS.md](HINTS.md) |
| Clauses of global procedures | optional arguments, `case-lambda` and rest parameters that are only taken apart: a procedure for each number of arguments, without a list | 100 operations | `split-clauses`, src/expand.scm |
| Partial evaluation | a procedure is run at compile time with the arguments that are known; an interpreter with its program becomes a compiled program | only where asked, and only in the core language | src/specialize.scm, [SPECIALIZE.md](SPECIALIZE.md) |

### In core: src/optimize.scm

| What | Effect | Limit |
|:----|:------------|:-----|
| Tree shaking | only what the main program needs is ever visited | not if names are computed at run time, as for `eval` |
| `letrec` untangled | plain values become `let`, so what is left binds only procedures, which can be labels or lifted | |
| Copy and constant propagation, folding | `(+ 1 2)` is 3; an `if` with a known test loses an arm | fixnums below 2^29 |
| Unused code dropped | bindings nobody mentions, if computing them has no effect | |
| Inlining: called once | the body of a local procedure moves to its only call, whatever its size (for global ones: *Inlining by facts*, below) | |
| Inlining: small | a copy for each call | 20 operations; 40 if it calls and allocates nothing; no loops, not recursive |
| Specialization for a procedure argument | `(map (lambda (x) ...) l)` gets a `map` of its own that has the body in its loop, like a C++ template | 80 operations, 4 deep |
| Recursion into loops | a global procedure that calls itself in tail position contains a loop; so does one that hands on an unchanging procedure argument, so that the row above applies | |
| Lambda moved to its use | a procedure mentioned once, as an argument, goes there, so that what is called sees it | not into a loop |
| Known clause, rest list at the call | a call with a known number of arguments goes to its clause; else the list is made by the caller | |
| Large constants | long lists of constant arguments are one vector; strings of a program come from one table | more than 50 constants |

### Core to core, before lowering

| What | Effect | Where |
|:----|:------------|:-----|
| Lists built from the front | `(cons (f x) (loop (cdr l)))` makes the pair first and fills its cdr in a loop: no frames (tail recursion modulo cons), and right even if `f` returns twice | src/forwards.scm, [DIRECT.md](DIRECT.md) |
| Exits | `call/cc` whose continuation only goes down is a mark on the stack | src/downward.scm |

### Lowering: src/lower.scm

| What | Effect |
|:----|:----------|
| Labels, lifting, flat and static closures, cells | see above |
| Continuations as jumps | see above |
| Clauses of local procedures | as for global ones, sharing one closure; none is made if all calls are known (src/clauses.scm, 200 operations) |
| Join points | what follows an `if` is there once, and `(if (if a b c) d e)` jumps to `d` or `e` without making a boolean |

### In the IR: src/improve.scm and its helpers

| What | Effect | Limit | Where |
|:----|:---------|:-----|:----|
| Jump threading | a jump with a constant to code that first tests it goes where the test leads | 30 operations copied | thread.scm |
| Clean | a join used once goes to its use; a loop that never repeats is no loop | | improve.scm |
| Peeling | the first turn of a loop over a fixed vector is separate, so its tests need not be repeated | 150 operations, innermost, no calls | improve.scm |
| Types along paths | after `(pair? l)`, `car` tests nothing; a decided test drops an arm, whose facts then do not count (conditional constant propagation) | | improve.scm, facts.scm |
| Ranges | `(< i n)` and `0 <= i` remove the test of an index and of an overflow; bounds may be variables, as the length of a vector | 8 variables each | facts.scm |
| Types over the program | of parameters, results, globals, captured variables, fields of records | | places.scm, [TYPES.md](TYPES.md) |
| Known procedures | which procedure a variable or field can hold; if there is one, the call is `known` | sets of 4 | places.scm |
| Inlining by facts | such a call gets the body in its place | called once: 200 operations; else 5; 400 for each caller | inline.scm |
| Versions for flonums | in programs with exact numbers, what follows a join gets a copy for "it is a flonum" | 400 operations | improve.scm, [FLONUM-LOOPS.md](FLONUM-LOOPS.md) |
| Raw doubles | flonums that are only computed with are C doubles, also as variables of loops, and unpacked before a loop | not across calls | improve.scm |
| Raw doubles in records | a field that only ever holds flonums is stored as a double | | places.scm, [FLONUMS.md](FLONUMS.md) |
| Complex numbers | two doubles instead of an object | both parts flonums | complex.scm, [COMPLEX.md](COMPLEX.md) |
| Sweep | operations whose result nobody needs are dropped | | improve.scm |
| Kinds nobody makes | without a bignum in the whole program, `(bignum? x)` is false, and what is behind it goes | only `--whole` | kinds.scm |

### From the IR to segments

| What | Effect | Limit | Where |
|:----|:---------|:-----|:----|
| Leaves | the ways through a procedure without call and allocation are also a C function, which gcc can inline; tried first | 150 operations | leaves.scm; C only |
| Direct functions | recursion like that of `fib` uses the stack of C, and can turn into segments at any moment, also behind effects; the short ways out are inlined | 30 operations, 8 parameters | direct.scm: decided as data; printed only as C |
| Doubles as arguments and results | direct functions and leaves pass and return flonums as C doubles, without words, tests and boxes | where all else in the function agrees | doubles.scm, [DIRECT.md](DIRECT.md); C only |
| Liveness | a call saves only what is needed later | | live.scm |
| Places in frames | what stays needed over several calls stays where it is, and is stored once | | blocks.scm |
| One test for space | heap, stack, time slice and collector are one comparison, only on the ways that need it, and not again if the test before covers it | | segments.scm, cut.scm |
| Copies | short code after a join, and loops behind a call, are repeated where a jump would cost more | 30 operations for a loop, 1000 for a procedure, 150 in the library | cut.scm |
| Equal segments merged | and with `--small` loops are written once: less C, but some programs are slower | | cut.scm |

### In the C, the linker and the runtime

| What | Effect | Where |
|:----|:------------|:-----|
| Tiny loops | the body is there four times, with one test for interrupts, as in `assq` | backend-c.scm; C only |
| Counted loops | the tests of a loop are made once for up to 1024 turns, so gcc sees a plain loop, and can use vector instructions on f64vectors and bytes; also as a function for AVX2, called where the processor has it ([VERSUS-C.md](VERSUS-C.md)) | counted.scm; C only |
| Registers | stack, heap, closure and three arguments are passed in registers from segment to segment (`preserve_none`) | runtime/c/vm.h |
| Static data | constants and closures without variables are in the executable, and need not be made when it starts | image.scm |
| Only what is used | the library is in some 750 pieces, and the linker drops those nobody needs | [RUNTIME.md](RUNTIME.md) |
| gcc | register allocation, instruction selection, scheduling, common subexpressions in a segment, vector instructions | |
| Flonums in the word | nearly all need no allocation | [VALUES.md](VALUES.md) |
| Collector | lists stay in order, objects are fetched ahead, large ones are not copied, the size of the heap follows what is alive | [RUNTIME.md](RUNTIME.md) |

### Many at once

    (define (mean-square v n)
      (let loop ((i 0) (s 0.0))
        (if (< i n) (let ((x (vector-ref v i))) (loop (+ i 1) (+ s (* x x)))) (/ s (exact->inexact n)))))

The C of its loop:

    for (word round = 0; round < rounds; round++) {
        word x_2 = ELEMENT_AT(v_1, i_2);
        word t_4 = i_2 + FIX(1);
        double t_5; DIRECT_MUL_DOUBLE(t_5, x_2, x_2, goto loop_2_entered);
        double t_6 = s_2 + t_5;
        i_2 = t_4;
        s_2 = t_6;
    }

`loop` is a label, and `s` a double. The only call in the program is `(mean-square (vector 1.0 2.0) 2)`, so types over the program say that `v` is a vector and `n` a fixnum. `i + 1` cannot overflow, as `i < n`.
The index, the end of the loop and interrupts are tested once for many turns. One test is left: whether an element of `v` is a flonum. An ordinary vector can hold anything; an `f64vector` has no such test.
If others could call `mean-square`, `n` would be tested once before the loop, and `v` in the first turn, which is separate for that reason (peeling).

## What is not done

| | Why |
|:----|:----------|
| Variables that are assigned, but could be parameters of a loop | open, see above. Found while this page was written; not measured how often it matters |
| The procedure given to `%exit-to` still gets a closure, though it is called at once | open; one small object for each such `call/cc` |
| Closures that share variables with each other, or leave out what is constant | open. In nine programs, their own code made at most one closure in 5900 instructions ([FASTER.md](FASTER.md)), so there is little to gain |
| Closures or other objects on the stack | a stack can be captured at any time, so nothing may point into it. Objects that do not leave their procedure are 1% of the allocations in the compiler, 3% in bench/real |
| Unknown calls through direct functions | measured by hand: 4 to 14% for a second version of many procedures ([DIRECT.md](DIRECT.md)) |
| A guess with two or three possible procedures, and a test | built, measured, and removed on 28 December ([LOWER-IR.md](LOWER-IR.md)) |
| Common subexpressions | gcc finds them within a segment. What it cannot see, across a call, is less than 1% of the operations ([PERFORMANCE.md](PERFORMANCE.md), *What the IR still repeats*) |
| Moving code out of loops | not by us, except tests, by peeling and counted loops; gcc does it within a segment |
| Allocation moved to the arm that needs it | counted: 4 places in 92 programs ([LOWER-IR.md](LOWER-IR.md)) |
| Inlining by the size of what is left after folding (as Chez Scheme does) | open; we look at the size before |
| Versions of blocks by type, JIT | [FASTER.md](FASTER.md); decided against for now |

More of what was tried and dropped, with numbers: [PERFORMANCE.md](PERFORMANCE.md) (*Dead ends*) and [LOWER-IR.md](LOWER-IR.md) (*What did not pay*).

## Why this order

1. **What costs little and removes much comes first.** The optimizer starts at the main program and visits only what is used, so what nobody calls is never looked at by a later pass. It folds constants while it walks,
   so a branch that cannot be taken is dropped before anything in it is analyzed.
2. **Inlining before types**, as a copy in its place knows more about its arguments. The price: what only the types tell comes too late for the inliner. See below.
3. **Types of the whole program after all rewriting of core**, as they cost most: they need a fixed point.
4. **Each level is left once.** Nothing goes back from the IR to core, or from C to the IR.

## How to look at it

| What | Compiler | REPL |
|:--|:--|:--|
| after macros | `tower --to core f.scm` | `,expand (when a b)` |
| core after inlining; the IR before and after improvement | `tower --to optimized`, `lowered`, `ir` | |
| segments: what the C is written from | `tower --to segments f.scm` | |
| IR | `build/tower-r7rs f.scm --library lib/ --ir` | `,ir name` |
| graph of control flow | `tower cfg f.scm` | `,cfg name` |
| C, C without macros, assembly | `-o f.c` | `,c name`, `,cpp name`, `,asm name` |
| what the partial evaluator did | `--explain` | `,explain name` |

After each stage one can stop, with `--to`, and a program can do the same, change what there is, and go on: see below.

## For other compilers and tools

The user of this section is somebody who writes a pass, a linter, or a compiler for another language in Tower.

### Two IRs, no more

**Core** is the language in which programs come in, a tree, and what an `ast` module will give you. The **IR** is what is optimized. For the back ends it is cut into [segments](LOWER-IR.md): the same nodes, but several trees that refer to each other.
So there are core, which is a language and not an IR, and two IRs. A pass goes from one of these to the same one or to the next one, and each has a grammar, a printer, a reader and a checker.

### A program can get them

Built, on 29 December 2026: `(tower compiler)`, `(tower ast)` for core, `(tower ir)`. [COMPILER-LIBRARY](COMPILER-LIBRARY.md) is the manual, with complete examples: a linter, a pass, a compiler for another language.

    (define (add-instead node)                                            ; x * 2 -> x + x
      (if (and (ir-operation? node) (eq? (ir-operation-name node) '%wrap*) (equal? (cadr (ir-operation-operands node)) ''2))
          (let ((x (car (ir-operation-operands node)))) (make-ir-operation '%wrap+ x x))
          node))
    (compile-file "example.scm" "example" `(after ir ,(lambda (program) (ir-map add-instead program))))

| Wanted | |
|:--|:--|
| Data in, data out: what is written can be read, and compiled | built for core and the IR; a test does it with the compiler itself |
| Constructors, predicates, accessors, so that a change of the representation does not break programs | built, from one description of each grammar: src/nodes.scm |
| The checker runs after a foreign pass, and names it | built. The IR is checked by src/ir-check.scm, core by `check-core` |
| Several compilations in one process | built, one at a time: src/state.scm |
| The same in executables; in programs in the core language | planned |
| The [lower IR](LOWER-IR.md) as data | it is data, is printed by `--to segments`, and checked in each compilation (src/segment-data.scm). Reading it back, and changing it from a program: planned |

The source goes through one procedure, `stage` in src/compile.scm, at each of the four places. Whoever sets it can stop there; for all others it calls what comes next, and costs nothing.

**The state of the compiler** is still in global variables. We have left it there, and exchange their values when another compilation goes on. What we did not do:

- *A context as an argument of each procedure*: some 300 variables and tables, longer code, and slower.
- *Procedures that reset the variables, registered in each file*: the first one forgotten is an error that shows itself only in the second compilation. And a program stopped at a stage could not go on after another one was compiled.
- *A process for each compilation*: nothing to exchange, but a pass could not have a side effect, or keep a node.

A macro finds the variables in the sources of the compiler, so nobody has to remember anything.

### Attributes instead of fields: planned

An attribute grammar (Knuth, 1968) says for each kind of node how its attributes follow from those of its neighbours. *Synthesized* ones come from below: which variables are needed here, does this allocate, can it fail, what does it cost.
*Inherited* ones come from above: what is known here (`l` is a pair), is this in tail position, whose code is it. We already compute all of these, each with a walk of its own, in improve.scm, live.scm, backend-c.scm (`segment-cost`, `boxes`, `place-tests`) and leaves.scm.
Loops make some of them depend on themselves; then one starts with the best guess and repeats until nothing changes (circular attribute grammars; Farrow, 1986), as places.scm does.

What we want from that is the discipline, not a generator of compilers:

    (define-attribute (allocates? node)                                   ; planned, not built
      ((let x s t) (or (allocating? s) (allocates? t)))
      ((if c a b)  (or (allocates? a) (allocates? b)))
      ((call . _)  #f)                                                    ; another segment pays for what follows
      ...)

An attribute has a name and one definition; it is computed when first asked for, and kept. **What a pass rewrites is a new node, which has no attributes yet.** This is what a tree with many annotations is dangerous for: a fact that was true before the last pass.
Tools could ask for attributes as well, and the printer can show them: `--ir types,live`.

### The order, then

The question "simple facts early, or strong facts late?" is known as the phase-ordering problem. Three answers:

| | | |
|:--|:--|:--|
| **Repeat all passes** until nothing changes | LLVM and GCC repeat some | simple, and slow: most of the work is done for nothing |
| **Do it together**: analysis and rewriting in one walk, so that each uses the other's results at once | Wegman and Zadeck, 1991; Click and Cooper, 1995 | what `specialize-types` does: a test that is decided removes a branch, whose facts then do not count |
| **Keep all versions** in one graph, choose at the end | equality saturation: Tate and others, 2009; egg, 2021 | strong for arithmetic, too heavy for whole programs |

We suggest the second, with one second round, only where the first has found something:

    1. drop what is not used, fold constants                    cheap, removes most
    2. inline what is small or called once                      cheap
    3. facts about the whole program                            expensive, once
    4. inline where facts have named the procedure              only these places
    5. facts again, for the procedures that 4 has changed
    6. lower

Built, with two differences: lowering comes before 3, as the facts are about the IR; and 4 and 5 are one walk, not two. That is the next section.

### Inlining where the facts have named the procedure

    (define-record shape area-of)
    (define (square-area x) (if (< x 0) 0 (* x x)))
    (define square (make-shape square-area))
    (define (total shape l) (if (null? l) 0 (+ ((shape-area-of shape) (car l)) (total shape (cdr l)))))

Which procedure `(shape-area-of shape)` is, only places.scm can say: all shapes of this program hold `square-area`. So the optimizer of core left the call, and we have in `total`

    (let t.9059 (car l.3985)
      (call v.9060 (known square-area) (t.9059)
        (let t.9061 (%cdr l.3985) ...)))

`specialize-types` walks through `total` for the last time and comes to this call. Now the body of `square-area` takes its place (src/inline.scm), and the walk goes on *in the body*,
knowing about `x` what it knows about `t.9059`:

    (let t.9059 (car l.3985)
      (join join.9710 (v.9060)
          (let t.9061 (%cdr l.3985) ...)
        (if (< t.9059 '0)
            (goto join.9710 '0)
            (let t.9711 (* t.9059 t.9059) (goto join.9710 t.9711)))))

- **One walk.** The body is the one from before its own types were known, so nothing is rewritten twice, and there is no second round of facts. They stay right: what is known here about the
  arguments is at least what is known about the parameters, which stand for all calls.
- **What holds after it:** a procedure that was called at one place, and has at most 200 operations, is a part of its caller; one of at most 5 is, too, wherever it is known. If nobody mentions a procedure any more, it is gone:
  `improve-what-is-used` goes from the main program to what is mentioned, and improves only that.
- **What stays the same:** the order of evaluation, as arguments are atoms already; tail calls, as a body in place of a tail call keeps its own; and what errors say, as each operation takes its origin with it ([IR.md](IR.md)).
  Backtraces can only gain frames: the body of a procedure that was called in tail position is now in the frame of its caller, and both are named.
- **What is not inlined:** a procedure that calls itself, directly or through others, unless there is one call from outside; one with a loop, but in tail position; one that never returns; one with several
  results and calls inside, where the call is no tail call: then the back end copies what follows. And nothing for which the program says `(declare (not inline))`; `(inlining-limit n)` counts here, too ([HINTS.md](HINTS.md)).
- **It is taken back** if the procedure could be a leaf before ([DIRECT.md](DIRECT.md)), and cannot be with the body in it.

What it saves, and what was not worth it, is in [PERFORMANCE.md](PERFORMANCE.md), *Inlining in the IR*.

**A rule for all passes:** the program must be right without it, and `tools/` can say what it saves in instructions and costs in time. A pass that saves nothing is removed. There is no option for each pass; what one can switch off
is inlining, `(declare (not inline))` and `(inlining-limit n)`, for a part of a program ([HINTS.md](HINTS.md)), and in the REPL and the debugger the passes that would hide procedures or frames are left out.
