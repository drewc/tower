# From source to machine code: the pipeline

What happens to a program, in which order, and why in this order. The first part describes the compiler as it is on 29 December 2026; *Where we want to go*, at the end, is a plan.
Details are in [IR.md](IR.md), [TYPES.md](TYPES.md), [DIRECT.md](DIRECT.md); the plan for the lower half is in [LOWER-IR.md](LOWER-IR.md).

    source text
      | read                                   lib/read.scm
      v
    forms
      | expand: macros, names, libraries       src/expand.scm (core), src/r7rs.scm (Scheme)
      v
    CORE, a tree: 15 or so forms               docs/LANGUAGE.md
      | optimize: inline, fold, drop           src/optimize.scm        whole program, on demand from the main program
      | specialize, if asked                   src/specialize.scm
      | clauses, downward, forwards            src/clauses.scm, src/downward.scm, src/forwards.scm
      v
      | lower: closures, loops, joins          src/lower.scm
      v
    IR, a tree in which each result has a name docs/IR.md
      | clean                                  src/improve.scm
      | places: types of the whole program     src/places.scm          repeated until nothing changes
      | specialize-types, sweep                src/improve.scm, src/facts.scm
      | check                                  src/ir-check.scm        always; a mistake stops the compiler
      v
      | leaves, direct, counted, segments      src/backend-c.scm and its neighbours
      v
    C text
      | gcc -O2                                nearly all of the time is spent here
      v
    machine code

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

    (proc %main/sum-of-4 (l.3963) #f 0
      (if (null? l.3963)
          (return '0)
          (let x.3964 (car l.3963)
            (let t.8920 (* x.3964 x.3964)
              (let t.8921 (%cdr l.3963)
                (call v.8922 (known %main/sum-of-4) (t.8921)
                  (let t.8923 (+ t.8920 v.8922) (return t.8923))))))))

What has happened, and who did it:

| Seen in the IR | Because of |
|:--|:--|
| the named `let` is a `loop`, not a closure | lower |
| `%car` instead of `car`: after `(pair? l)`, no test is needed | specialize-types |
| in `sum-of`, `f` is gone: a copy of the procedure knows `(lambda (x) (* x x))` | optimize |
| there `car` still tests, as `l` is only known not to be `()`; `%cdr` after it does not | specialize-types |
| the copy calls itself as `known`: no test that it is a procedure, or of the number of arguments | optimize, lower |

**C** for the second one. A call ends a segment; what comes after it is another one, which finds its variables in a frame:

    SEGMENT(f__mainOVERsum_of_4) {
        word l_1 = a1;
        if (l_1 == NIL) {
            RETURN(FIX(0));
        } else {
            POLL(f__mainOVERsum_of_4, 1);
            if (UNLIKELY(!(IS_PAIR(l_1)))) TRAP(...);
            word x_1 = CAR(l_1);
            word t_1; MUL(t_1, x_1, x_1, TRAP(...));
            word t_2 = CDR(l_1);
            FRAME(1, f__mainOVERsum_of_4_r1); SAVED(1) = t_1;
            JUMP1(f__mainOVERsum_of_4, UNUSED, t_2);
        }
    }
    SEGMENT(f__mainOVERsum_of_4_r1) {
        word v_1 = a1;
        UNTESTED_RETURN(2);
        word t_1 = (SAVED(1));
        POP_FRAME(1);
        word t_3; ADD(t_3, t_1, v_1, TRAP(...));
        RETURN(t_3);
    }

The two lines of the loop of `sum-list` are in the C **three times**: in a C function for calls from which nothing can go wrong, in the segment of the procedure, and in one for the loop, where it goes on
after an interruption. The compiler itself, 27,000 lines of Scheme with its library, is 1.23 million lines of C, 45 for one; a million of them are code, the rest tables.

## Why this order

1. **What costs little and removes much comes first.** The optimizer starts at the main program and visits only what is used, so what nobody calls is never looked at by a later pass. It folds constants while it walks,
   so a branch that cannot be taken is dropped before anything in it is analyzed.
2. **Inlining before types**, as a copy in its place knows more about its arguments. The price: what only the types tell comes too late for the inliner. See below.
3. **Types of the whole program after all rewriting of core**, as they cost most: they need a fixed point.
4. **Each level is left once.** Nothing goes back from the IR to core, or from C to the IR.

## How to look at it, today

| What | Compiler | REPL |
|:--|:--|:--|
| after macros | - | `,expand (when a b)` |
| IR | `build/tower-r7rs f.scm --library lib/ --ir` | `,ir name` |
| graph of control flow | `tower cfg f.scm` | `,cfg name` |
| C, C without macros, assembly | `-o f.c` | `,c name`, `,cpp name`, `,asm name` |
| what the partial evaluator did | `--explain` | `,explain name` |

The IR is written as data with nothing left out, and can be read again: [IR.md](IR.md#written-and-read) has an example that uses it. But a program cannot ask the compiler for it, nor give it a changed one yet.

## Where we want to go

The user of this section is somebody who writes a pass, a linter, or a compiler for another language in Tower.

### Two IRs, no more

**Core** is the language in which programs come in, a tree, and what an `ast` module will give you. The **IR** is what is optimized. The [lower one](LOWER-IR.md) replaces what the C back end does by itself today.
So there are core, which is a language and not an IR, and two IRs. A pass goes from one of these to the same one or to the next one, and each has a grammar, a printer, a reader and a checker.

### A program can get them

    (import (scheme base) (scheme write) (tower compiler))                ; planned, not built

    (define program (compile-to 'ir "example.scm"))                       ; or 'core, 'blocks
    ;; Which procedures still call something unknown?
    (for-each (lambda (p)
                (ir-for-each (lambda (node)
                               (if (and (call? node) (not (known-call? node)))
                                   (begin (write (list (procedure-name p) (call-operator node))) (newline))))
                             (procedure-body p)))
              (program-procedures program))

    ;; A pass of one's own: x * 2 -> x + x
    (define (double-by-adding node)
      (if (and (operation? node '*) (equal? (operand node 1) ''2)) (make-operation '+ (operand node 0) (operand node 0)) node))
    (compile-file "example.scm" "example" `((after types ,(lambda (program) (ir-map double-by-adding program)))))

1. **Data in, data out.** *Done for the IR of today (src/ir-data.scm).* `(ir->data x)` and `(data->ir x)` are inverses, so any program that can handle lists can handle an IR, in a file, too. A test does this with the compiler itself: written, read, and compiled, it must give the same C.
2. **Constructors and accessors** for programs in Tower, so that a change of the representation does not break them.
3. **The checker runs after a foreign pass**, so that a mistake is an error message with the name of the pass, not a crash of the program compiled.

For this the compiler has to lose its global variables: `(tower compiler)` compiles in a context of its own, as many as you like.

### Attributes instead of fields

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
Tools can ask for attributes as well, and the printer can show them: `--ir types,live`.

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

Step 4 is missing today, and we have measured what that costs: places.scm finds the procedure for half of the unknown calls in `conform`, but saves only 3% of the instructions, because nothing is inlined after that.

**A rule for all passes:** each one can be left out by an option, the program must still be right, and `tools/` can say what each saves in instructions and costs in time. A pass that saves nothing is removed.
