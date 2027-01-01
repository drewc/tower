# A lower intermediate representation

A design of 28 December 2026: what we have, what a second IR would be for, which choices there are, what others chose, and what we suggest. The IR of today is in [IR.md](IR.md).

**Built** (29 December): the cut, which makes segments out of a procedure, as data, with a printed form and a checker; frames in which variables keep their place; code that is shared unless a copy has a reason.
**Planned**: types of the machine.

## The cut: segments as data

C has no tail calls that we could rely on for everything, and its stack is not ours to look at. So a procedure becomes several C functions, its *segments*: one for its start, one for each place where a call returns to, and one for each loop or
join that another segment goes to. `src/cut.scm` makes them, `src/segment-data.scm` prints and checks them, and a back end writes them. Look at them with `tower --to segments prog.scm`. For

    (define (sum-of f l) (let loop ((l l) (sum 0)) (if (null? l) sum (loop (cdr l) (%fx+ sum (f (car l)))))))

there are two (as `src/cut.scm` makes them, with line breaks added; what is printed has gone through `src/settle.scm`, next section):

    (segments sum-of
      ((start entry) (f.1 l.2) (frame) (space 0)
        (loop loop.3 (l.4 sum.5) (l.2 '0)
          (if (null? l.4) (return sum.5)
            (let t.6 (cdr l.4)
              (let t.7 (%car l.4)
                (call v.8 f.1 (t.7) r1 (frame sum.5 t.6 f.1)))))
          (no-test) ()))
      ((r1 return) (v.8) (frame sum.5 t.6 f.1) (credit 1)
        (let t.9 (%fx+ sum.5 v.8) (goto loop.3 t.6 t.9))
        (copy loop.3 (l.4 sum.5) (no-test)
          (if (null? l.4) (return sum.5)
            (let t.6 (cdr l.4)
              (let t.7 (%car l.4)
                (call v.8 f.1 (t.7) r1 (frame sum.5 t.6 f.1))))))))

A segment has a name and a kind, its parameters, the frame that it finds on the stack, its test, its code, and copies of labels that a `goto` in it reaches. The code is a tail expression as in the IR ([IR.md](IR.md)), but everything is decided:

| Form | |
|:--|:--|
| `(call x F args SEGMENT (frame ...))` | where the call returns to, and what is saved: `-` for a place that nobody needs, `(closure x ...)` for variables that are taken out of the closure again |
| `(jump SEGMENT a ...)` | to a join or loop in another segment. What that one has in its frame is pushed |
| `(goto label a ...)` | only within the segment |
| `(join j (p ...) after body)` | `after` may be a `jump`, or `(nowhere)`: only what comes behind a call gets there |
| `(loop l (p ...) (a ...) body POLL HOME)` | POLL: with what each further turn begins, `((space n) SEGMENT)`, `((interrupts) SEGMENT)` or `(no-test)`. The segment is where the loop goes on after it had to wait; HOME, with `--small`, one that waits and comes back here |
| `(do (%space n) T)` | the test of a procedure, only on the way that needs it |

The test of a segment is `(space n)`: are there n words beyond the reserve, and has nobody interrupted? Or `(interrupts)`, only the second question; `(credit n)`: no test, as the frame that it pops, or a test before it, covers the n words that it takes; `(no-test)`: it takes none.

In the example the loop has no segment of its own: it calls something in each turn, so what goes round is `r1`. It returns to itself, and finds `f` where it was: only `sum` and `t.6` are stored again. Each turn calls a procedure,
and a procedure tests, so the loop need not.

### Settled: nothing left to decide

`cut.scm` decides what depends on other segments. A second pass over them, `src/settle.scm`, works out what follows from that, so that no back end has to: until 31 December 2026 C and WebAssembly each did it for themselves
([UNIVERSAL-BACKEND.md](UNIVERSAL-BACKEND.md)). `tower --to segments` prints the result. For

    (define (sum v i n) (if (= i n) 0 (+ (vector-ref v i) (sum v (+ i 1) n))))

called with a vector and fixnums, it is

    ((start entry) (v.1 i.2 n.3) (frame) (no-test)
      (if (%fx= i.2 n.3) (return '0)
        (do (%space 0)
          (do (%check ((%index-in? i.2 v.1)) vector-ref v.1 i.2)
            (let t.4 (%vector-ref v.1 i.2)
              (let t.5 (%wrap+ i.2 '1)
                (call v.6 (known sum) (v.1 t.5 n.3) r1 (frame t.4))))))))
    ((r1 return) (v.6) (frame t.4) (credit 2)
      (let t.7 (+ t.4 v.6) (return t.7)))

| What was open | How it stands there now |
|:--|:--|
| Which tests does an operation make, and how is a failure reported? | `(do (%check (test ...) blame a b) T)`: if one of the tests fails, an error of the operation `blame`, with the operands a and b. `blame` is `(test name name)` if there are two ways to fail (`quotient`: by zero, or an overflow). The operation behind it tests nothing. Which operation makes which tests is in `src/checks.scm` only |
| What of a frame is in its place already? | `(frame (there x) y)`: only y is stored. Calls, jumps and polls have it |
| What do the arguments of a poll look like? | `((space 4) (jump SEGMENT (frame ...) a ...))`, as any other jump |
| Is that a procedure? | `(unchecked f)` if a call before it has shown it |
| Who is to blame, in which line? | with each form, but not printed. `%blame!` and `%line` are gone |
| How many copies of a tiny loop's body share a test? Can rounds be counted before? | `(rounds 4)`, `(fast)` at the end of `loop` |

Two things that a back end asks for while it writes are shared procedures: `moves-for` (in which order the arguments of a `goto` are assigned, and whether they need temporaries), and `tests-of`.
Arithmetic like `+` stays one operation: it has several ways, not a test and then some work.

What a pass wants to know about the target stands in `src/target.scm`, as data: may a `goto` go anywhere, is the collector ours, and so on. No pass asks for a target by name.

**This is no third language.** The IR is one tree for a procedure; segments are several, of the same nodes, which refer to each other. So all that knows the IR can read them. They are for back ends, and may change at any time: whoever writes a pass works on the stage `ir`.

**The checker** runs in each compilation (its time is lost in the noise): a variable is known where it is used, whoever goes to a segment brings its frame and the right number of arguments, a `goto` stays in its segment, and there is no way around without a test for interrupts.

**What it gave at once.** The C is byte for byte what it was (300 programs, tests and the compiler itself; one loop is now seen to be tiny, as another loop in it is only a jump). `backend-c.scm` went from 2,128 lines to 1,530: 300 are in `segments.scm`, the decisions in `cut.scm`. Both back ends write from the same segments.
And the first look at the printed form showed segments that were there twice: two ways to the same call, with different credit, give two segments, but mostly the difference does not matter in the end. `share-variants` compares them, and keeps one: 3 to 10% of the segments' size in bench/real, 1.9% of all C,
at no cost at run time. gcc had to find that out by itself.

## What is built: frames and sharing

### A variable keeps its place

`place-in-frames!` in src/blocks.scm gives each variable that is needed after several calls one place on the stack, from the first of these calls to the last. The place is counted from the bottom of the frame, so frames of
one procedure can differ in size. Example:

    (define (three f x y) (let* ((a (f x)) (b (f y))) (list a b x y)))

The frame of the first call holds `f`, `x` and `y`, that of the second `a`, `x` and `y`. `x` and `y` are where they were; `a` goes to the place of `f`, which is not needed any more. In the C of the segment between them:

    FRAME(3, f_three_r2); SAVED(1) = a_1;

There were three stores before. What a segment does not use, it does not load either. A place whose variable is not needed any more, and that no other can use, gets a fixnum (`hole`), as the collector would keep the old value alive.
If more than half of a frame were holes, it is laid out anew.

### Jumps between segments use the same places

A segment that goes on at a join or loop in another segment passes the parameters in registers, as before. Its other variables do not go into registers and `vm.more` any more: they are pushed, without a return address, in the places that they have in
the frames of calls. Often nothing at all has to be stored, as here behind a call in a loop of quicksort:

    RARE_PUSH(4);
    JUMP2(f_quicksort_partition_1, UNUSED, t_4, t_5);

The collector never sees these words alone. Only a test for space or interrupts at the start of the other segment can stop there, and `rt_retry` (runtime/c/control.c) then puts the parameters and its own return address on top: that is one ordinary frame.

### Share, and copy with a reason

What follows a join, and the body of a loop, exist once as a segment that all others jump to. There are copies

- **where a procedure starts, and inside of loops**: what follows a join is in its place. There a copy knows something, types above all, and gcc sees the usual way in one piece;
- **of little code**: up to 15 operations behind a join, 30 for a loop (`little` in src/segments.scm, `little-loop` in src/cut.scm), since a jump, a test and the loads cost more;
- **of loops that call nothing**: they are always entered directly. To enter them by a jump made spectral-norm 10.6% and diff 9.0% slower;
- **behind leaves** (docs/DIRECT.md), where the segment behind the usual call is rare and only jumps.

A loop that contains another one enters it by a `goto`, also where the inner one is a copy behind a call: nbody lost 0.9% by a jump there.

A copy needs a test for space of its own only if the first test of the segment has not allowed for it. That test is for all ways through the segment, plus 32 words, and 240 words are free anyway; so most copies need none. (deriv: +1.7% became +0.2%.) And
a loop that allocates only on the way out, like one that ends with `(list a b)`, looks in each turn for interrupts only.

Nothing else is copied, so the C for a procedure is proportional to its length, and there is no limit any more after which the same code would be compiled in another way.

### `--small`: nearly everything once

A copy that is worth its place in a program that runs for an hour is not worth it in one that is compiled again every minute. Tower's compilers are such programs: gcc needed a hundred times as long for them as they need for themselves.
So `make` compiles them with `--small`, as it does with -O1, and `tower prog.scm -o prog --small` does it for any program (not for its modules and the library). What is different is one procedure, `compact!` in src/backend-c.scm:

- a join is copied only if it has at most 3 operations, a loop with calls never; leaves are tried where at most 10 operations are behind them, 18 in loops; a tiny loop is there once, not four times;
- a segment does not count on credit from the one before it: it tests for space itself, so there is one for all that jump to it;
- **a loop that is interrupted goes on where it was.** Here is how. A loop has a test in each turn, for space or for other threads. When it fails, all variables go to the stack, the runtime does what is to be done, and then the loop
  must go on; but a function of C can only be entered at its start. So there was a second function with the same loop *and all that follows it*, only for this. Now that function is

      SEGMENT(f_loop_1) {
          POLL_POPPED(f_loop_1, 2, 0, 0);          // the same test: now it is true
          RESUME(f, 1);
      }

  `RESUME` enters `f`, where the loop is, with a value of `hp` that makes the first test of `f` fail:

      SEGMENT(f) {
          word n_1 = a1;                           // finds something harmless
          POLL(f, 1, RESUMED_AT(1, loop_1_resumed));
          ...
          goto loop_1_entered;
        loop_1_resumed:
          i_1 = a1; l_1 = a2; n_1 = PUSHED(1); POP(1);
        loop_1:
          if (!SPACE_FOR(0)) { ... JUMP2(f_loop_1, UNUSED, i_1, l_1); }

  Only when a test has failed `f` asks whether it is resumed, so the usual way has not one instruction more. If there is no test at the start of `f`, or a double in a register, the loop has its own segment, as before.

Why not for all programs? Because gcc knows less about a loop with a second entrance: what it has found out before the loop (that `n` is a fixnum) does not hold if one can come from elsewhere. fft needed 27% more instructions, primes 19%, spectral-norm and simplex 9%.

### C without `else`

Each tail expression ends by going somewhere. So the C has no `else`, an arm of one line is on one line, and whoever comes last before a join falls into it:

    if (c1) { RETURN(FIX(1)); }
    POLL(f_fact, 1);

gcc does not care, but there is much less to read.

### What it gave

| | before | now | |
|---|--:|--:|--:|
| C of the compiler with its library, lines | 1,231,592 | 880,933 | -28% |
| the same, MB | 48.8 | 33.1 | -32% |
| gcc -O1 for it, s of processor time | 251 | 182 | -27% |
| its machine code, MB | 7.58 | 5.33 | -30% |
| instructions of 59 programs (bench/, bench/real, ecraven's), mean | | | -1.1% |

gcc's time and the machine code are extrapolated from each 20th part of the C, both versions measured one after the other on a busy machine. Instructions are counted (tools/count-blocks), so the load does not matter. The best: earley -12.5%, maze -8.4%,
fannkuch -5.9%, simplex and matrix -3.7%. The worst: wc +3.1%, ecraven's quicksort +3.0%, nbody +1.8%, deriv +1.7%, json +1.2%, bench/quicksort +1.0%; the others at most +0.6%.
In wc the loop ran in a copy behind a call. It has more than 30 operations, so it now runs in its own segment, and there gcc needs two instructions more for each character, for the same C. In ecraven's quicksort the C of the hot
loop is the same but for the order of two words in a frame; by the counts, gcc inlined the loop into the segment behind the call before, and does not now. nbody, deriv and json were not looked into.

**CPU time is as before**, as far as a busy machine can tell: the mean of 17 programs (bench/real and five of bench/, the least of 20 runs by turns) is 1.00 of the old one, single programs from 0.97 to 1.08.
Where there seemed to be a difference, tools/compare-times (8 placements) shows none: sheet 0.997 +- 3.9%, diff 1.030 +- 4.0%, json and infer with 20% and 10% of noise.

That is less than the aim of this design, half the C. With fewer copies there would be: 771,000 lines if loops are always entered by a jump and only 3 operations are copied. But then the 59 programs need 0.8% more instructions instead of 1.1% fewer.

**Second step, the same day.** Instructions are those of 52 programs, against the state before all this:

| | before all this | first step | now | now, `--small` |
|---|--:|--:|--:|--:|
| C of the compiler, lines | 1,231,000 | 860,000 | 864,965 | **621,996** |
| the same, MB | 48.8 | 31.6 | 32.1 | 23.7 |
| gcc -O1 for it, s of processor time | 164, 167 | 134, 135 | about as the first step | **99, 100** |
| its machine code, MB | 7.4 | 5.3 | 5.5 | 4.0 |
| instructions, mean | | -1.08% | -1.16% | +2.67% |

The compiler's sources have grown meanwhile, by this step and by the work of others, so the last two columns are for a little more Scheme. gcc's time is extrapolated from each 9th part, all versions within one minute, there and back, at a load of 5 to 9. (The 251 and 182 s above
were taken in another way on a busier machine: compare only within a table.) So: 40% less of gcc's time than before all this, 26% less than after the first step. The compiler made with `--small` needs 0 to 6% more time for its own sources (least of 6 and of 12 runs by turns).

With `--small`, the 52 programs were counted after a merge of the IR's new inlining, with which the mean is -2.24% without `--small`. So `--small` costs about 5% of instructions; the most for fft (+27% against the
state before all this), primes (+19%), destruc (+12%), triangl (+11%).

Better by instructions: deriv (+0.2% instead of +1.7%), nbody (+0.9%, was +1.8%), earley (-14.3%, was -12.5%). Worse: matrix (-3.1%, was -3.6%). As before: wc +3.1%, ecraven's quicksort +3.0%, json and bench/quicksort +1.0%.
quicksort is gcc's choice: it puts the function `downloop` into the segment behind its call, or not, though the C differs in the order of two words of a frame. In wc the machine code of the loop has more moves to and from memory, for the same C; how to
avoid that we do not know. json was not looked into.

### What did not pay

Instructions, against the version before all this. These were tried on the way, so not all of them on top of the same version: compare within a line.

| | |
|---|---|
| Loops that call nothing are shared, too | spectral-norm +10.6%, diff +9.0%, kdtree +4.5% |
| No loop is copied behind a call | triangl +9.7%, mean of 13 programs +2.6% instead of +0.8% |
| No limit for copies | mean of 13 programs +1.7%: wc +9.3%, and earley loses what it had won |
| What follows a join in a loop is shared | earley from -3.7% to +2.5% |
| A limit for repeated operations (1000 for a procedure) on top of these rules | 62 lines of C less in the whole compiler |
| Interrupted loops go on where they were (see `--small`), in all programs | fft +27%, primes +19%, spectral-norm +9.5%, simplex +9%, mandelbrot +6% |
| With `--small`, leaves not `inline` | gcc's time as before, within the noise; without `--small` it was 8% less |
| The direct function and the usual one share the segments behind calls that look the same | 2.6% of the lines are in segments that exist twice; this removed 175 lines of 618,000, so it went out again |
| The variable on top of a frame moves into a hole | against the version without it: quicksort -0.2%, deriv +0.7%, matrix +0.8% |

Counted, and not built, as there is too little to win (29 December):

- **Allocate only on the ways that need it** (sinking; as in *partial dead code elimination*, J. Knoop, O. Rüthing, B. Steffen, 1994). An object that is made before an `if` and used in one arm only: 4 places in 92 programs.
- **Dividing segments behind calls once more.** They are 35% of the compiler's C, some 16 lines each; entries of procedures 22%, descriptions and constants 20%, joins 8%, loops 4%, leaves 4%. There is no one large part left to halve.

One detail did pay, 1.2% in the mean of 13 programs: a segment first pops its frame and then tests. Then `sp` is the same in this test and in that of a loop in the segment, and gcc needs one register less.

## What we have

    source -> core, a tree -> [optimize] -> IR, a tree -> [types, places] -> [cut] -> segments -> C
                                                                                             `-> WebAssembly
                                                                                             `-> machine code without gcc, for quick builds, if we ever want it

The upper half is what one draws on a blackboard: a tree, facts about its nodes from a dataflow analysis, and rewriting by these facts. It stays.
Until 29 December the lower half was one step: the back end decided how a procedure is cut at its calls, where space is tested and what is copied while it wrote the C. So these decisions could not be printed, checked, or improved by another pass, and a second back end had to make them again.

## The choices

### 1. Tree or graph of blocks?

Two traditions describe the same thing. Compilers for functional languages have used continuation-passing style (CPS; Steele's Rabbit, 1978) or A-normal form
(Flanagan and others, 1993): a tree in which each result has a name. Compilers for C and Java use static single assignment (SSA; Cytron and others, 1991): a graph of blocks in
which each variable is set once. Kelsey (1995) and Appel ("SSA is functional programming", 1998) showed that they correspond: a block with parameters is a local function that is only called
in tail position. Our `join` and `loop` are just that (GHC has them, too: Maurer and others, "Compiling without continuations", 2017).

So there is no change of theory, only of form. A tree is good for following a path and for knowing what holds there: our type analysis. A graph is good for sharing: two ways may
lead to the same block, and blocks can be compared, merged, and put in any order. We had planned a graph of blocks below the tree. **What we built is in between**: a graph of segments, whose code stays a tree. The segments are what is shared, compared and merged; inside of one, gcc and the
engines for WebAssembly make their own graph anyway, and the tree already says which way leads where. Labels have parameters rather than SSA's phi functions; Cranelift, MLIR and Swift chose that as well, since it needs no special cases.

Not suggested: a "sea of nodes" (Click and Paleczny, 1995), in which operations float freely between blocks. It finds more, but is hard to read and to debug; V8 has left it.

### 2. Which types?

Not those of Scheme, which are used up by then, but what a machine has: `word` (a tagged value, which the collector must see), `raw` (64 bits that it must not see), `double`, `condition`.
Then a checker can prove, for each program, that the collector finds every value and no garbage. Today that is a convention. Our low-level procedures ([LOWLEVEL.md](LOWLEVEL.md)) have such types already.

A Hindley-Milner language could be put on top of all this: its checker proves types, which then are facts for the upper IR. It does not belong down here.

### 3. When to copy and when to share?

This decides about size and speed. A copy is worth its place if more is known in it: after `(if (pair? x) ...)` one copy needs no test. If the same is known, it is waste. Today we copy first, without asking.

- **Share first, copy with a reason.** Cut the procedure so that each block exists once. Then copy a block for one of the ways to it if a test in it can be left out there.
- **Copy first, then merge what is the same.** Simpler, and nothing gets slower: compare blocks after the types have been used, and make equal ones into one (Alpern, Wegman and Zadeck, 1988, for values;
  "tail merging" or "cross-jumping" for code). But we would still produce all the copies, and copies with other variables or facts do not look the same.

**Decided on 29 December: programs must be faster afterwards, not only smaller.** So we do not trade speed for size. gcc uses what it learns from its own copies, too: when we only limited their number, one program needed 4.4% more instructions
([PERFORMANCE.md](PERFORMANCE.md), *Long procedures*). It lost what a copy knew. The lower IR can do better than both, since it sees *why* a copy is good:

- **A copy with a reason is made on purpose**: for the way on which a test can be left out, or a double stays without a box. Today that is left to chance, and ends at a limit.
- **What is certain in all copies is shared**: errors, slow arithmetic, what comes after a call and knows nothing.
- **What gcc cannot do, as it does not know our stack**: save a variable once, before the first of several calls, and not before each; load it only on the way that needs it; keep it in a register across a call that does not touch it;
  test for space once for a whole region of blocks; put the rare blocks elsewhere, so that the others are close together in the cache.
- **Calls that the analysis has resolved are inlined** ([PIPELINE.md](PIPELINE.md), *The order, then*).

A step that makes a program of bench/ slower is not finished.

### 4. How many levels?

Chez Scheme has some fifty small passes and a formal language between each two of them (Sarkar, Waddell, Dybvig: "A nanopass infrastructure for compiler education", 2004; Keep and Dybvig, 2013). LLVM has one language for nearly everything. Two is
the least that solves our problem. **Suggestion: two, and no third without a proof that it is needed.**

### 5. Which one is for other languages?

The upper one. Whoever compiles JavaScript or ML to Tower wants closures, tail calls, continuations and a collector as given, not frames. Core is its readable form. The lower one is for our back ends and may change at any time.

## What two back ends do twice

The WebAssembly back end of Drew Crampsie ([WASM.md](WASM.md)) shows what belongs into the lower IR, as it had to write it again: walking the tail expressions; cutting into segments with the live variables as parameters;
frames; parallel assignment; loops that leave to a segment of their own; the kinds of calls; the tests and the meaning of some 150 operations; arithmetic with overflow; boxing of doubles; the layout of objects. What only the C back end has, it would get too: returns that need
no test for space, counted loops, rare segments.

### Done: what an operation tests

What `vector-ref` tests before it reads stood in our sources four times, and a fifth time in the WebAssembly back end: as C, as types for the optimizer, as C for counted loops, and for the checker. If two of them disagree, the compiler relies on something that nobody has tested.
Now it stands once, as data, in [src/checks.scm](../src/checks.scm):

```scheme
(vector-ref ((vector? 1) (%index-of? 2 1)) %vector-ref %element)
```

The first operand is a vector, and the second an index of it. `%vector-ref` is for a vector that is known to be one, `%element` for an index that is known to be good, too. The tests are operations that we have anyway, and some 12 more. From this line
come the types that the optimizer knows afterwards, the variant that it takes, the C, and the WebAssembly. A back end says how to do each test, not each operation.

## Against a Rube Goldberg machine

1. Each IR can be printed, read back, and changed by a program ([PIPELINE.md](PIPELINE.md)), and has a checker that runs in every compilation.
2. A pass does one thing, says in one sentence what holds after it, and never depends on being run twice.
3. A pass that does not pay goes out again, with a note of what was measured. (Two or three possible procedures at a call: compared, called directly, measured, removed on 28 December.)
4. The new step replaces code. If `backend-c.scm` is not shorter afterwards, it has failed.

## Steps

0. **Read back** *(done)*: `data->ir`, the inverse of what `--ir` prints, tested with the compiler itself.
1. **Operations as data**: what they test *(done, src/checks.scm)*. What they *do* stays in a table of each back end (`op-templates`, `wasm-templates`): one line for each operation, in the words of the target. A common description would be a third language, which both would have to translate, for the same number of lines: decided against it.
1. **Cut** *(done, src/cut.scm)*: first segments, then C. We had put this off, as we thought it needed all that the writer knows. It did not: what is decided late depends only on what comes earlier in the text (how much space has been used, what has been copied), and so on nothing that is C. One walk in the same order decides the same.
2. **Frames** *(done)*: save once, load late.
3. **Share and copy** *(done)*: with the rule of choice 3, before the cut; and after it, equal segments become one.
4. **WebAssembly** from the same segments *(done)*. It got what only C had: returns that need no test, frames that stay in place, loads only of what is used. Its files are 3 to 5% smaller, `fib`, `sha256`, `quicksort` and `word-count` take 10 to 15% less time in node with the start, others the same.
   What it cannot have, for want of a `goto`: copies of loops behind a call.

## Which procedure is it?

`src/places.scm` now knows for variables, fields and globals which procedures they may hold (Shivers' 0-CFA, 1988, with sets of four at most). If there is one, the call is that of a known procedure.
That halves the number of unknown calls in the source of `conform`, but saves only 3% of its instructions, 2% in `matrix`, 0 to 1% in others: a known call saves some twenty instructions,
while *inlining* it can save everything around it. So the facts have to come before the inliner, and now they do: src/inline.scm inlines in the same walk over the IR that uses them ([PIPELINE](PIPELINE.md), and what it gave in [PERFORMANCE](PERFORMANCE.md#inlining-in-the-ir)).
