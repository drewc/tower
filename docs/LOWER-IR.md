# A lower intermediate representation: design

A proposal of 28 December 2026. Nothing of it is built. It says what we have, what a second IR would be for, which choices there are, what others chose,
and what we suggest. The IR of today is in [IR.md](IR.md).

## What we have

    source -> core, a tree -> [optimize] -> IR, a tree -> [types, places] -> C as text
                                                                               `- segments, frames, tests for space, places of variables, copies

The upper half is what one draws on a blackboard: a tree, facts about its nodes from a dataflow analysis, and rewriting by these facts. It stays.

The lower half is one step. `src/backend-c.scm` decides how a procedure is cut at its calls, what a frame holds, where space is tested, what is copied, and
writes C while it does so. So these decisions cannot be printed, checked, or improved by another pass, and a second back end has to make them again.
And 42% of the lines in the compiler's own segments are also in an earlier segment of the same procedure ([COMPILE-TIME.md](COMPILE-TIME.md)):
what follows a call is written once for each way that leads there. Nobody can remove that later, as after this step there is only text.

## What it would be

    IR, a tree -> [cut] -> blocks -> [share, clean] -> C
                                                   `-> WebAssembly
                                                   `-> machine code without gcc, for quick builds, if we ever want it

A procedure is a list of **blocks**. A block has a name, parameters, simple operations, and one end: jump, branch, call, return. A small example, as it might be printed:

    (procedure sum-list (frame 2)
      (block start ((l word) (acc word))
        (branch (pair? l) (more l acc) (done acc)))
      (block more ((l word) (acc word))
        (let x word (load l car))
        (save 0 l) (save 1 acc)
        (call f (x) next))                       ; `next' is where it returns to
      (block next ((r word))
        (let l word (restore 0)) ...

What is explicit here and is not today: frames (`save`, `restore`), where a call returns to, tests for space, and what kind of machine word each value is.

## The choices

### 1. Tree or graph of blocks?

Two traditions describe the same thing. Compilers for functional languages have used continuation-passing style (CPS; Steele's Rabbit, 1978) or A-normal form
(Flanagan and others, 1993): a tree in which each result has a name. Compilers for C and Java use static single assignment (SSA; Cytron and others, 1991): a graph of blocks in
which each variable is set once. Kelsey (1995) and Appel ("SSA is functional programming", 1998) showed that they correspond: a block with parameters is a local function that is only called
in tail position. Our `join` and `loop` are just that (GHC has them, too: Maurer and others, "Compiling without continuations", 2017).

So there is no change of theory, only of form. A tree is good for following a path and for knowing what holds there: our type analysis. A graph is good for sharing: two ways may
lead to the same block, and blocks can be compared, merged, and put in any order. **Suggestion: keep the tree above, blocks with parameters below.** Block parameters rather than SSA's phi functions; Cranelift,
MLIR and Swift chose them as well, since they need no special cases.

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

The WebAssembly back end of Drew Crampsie (a pull request, not merged) shows what belongs into the lower IR, as it had to write it again: walking the tail expressions; cutting into segments with the live variables as parameters;
frames; parallel assignment; loops that leave to a segment of their own; the kinds of calls; the tests and the meaning of some 150 operations; arithmetic with overflow; boxing of doubles; the layout of objects. What only the C back end has, it would get too: returns that need
no test for space, counted loops, rare segments.

## Against a Rube Goldberg machine

1. Each IR can be printed, read back, and changed by a program ([PIPELINE.md](PIPELINE.md)), and has a checker that runs in every compilation.
2. A pass does one thing, says in one sentence what holds after it, and never depends on being run twice.
3. A pass that does not pay goes out again, with a note of what was measured. (Two or three possible procedures at a call: compared, called directly, measured, removed on 28 December.)
4. The new step replaces code. If `backend-c.scm` is not shorter afterwards, it has failed.

## Steps

0. **Read back** *(done)*: `data->ir`, the inverse of what `--ir` prints, tested with the compiler itself.
1. **Cut**: `backend-c.scm` first makes blocks and then writes them. The C stays the same, byte for byte, so this can be trusted. A checker, `--blocks` to print them.
2. **Frames**: save once, load late. The first step that must make programs faster.
3. **Share and copy**: with the rule of choice 3. The aim is much less C: the compiler has 45 lines of C for one of Scheme, and a loop of two lines can be there three times.
   Measured by the size of C for Gerbil's compiler (6 MB of Scheme, 145 MB of C today), the time of gcc, and the instructions of bench/.
4. **WebAssembly** from the same blocks.

## Which procedure is it?

`src/places.scm` now knows for variables, fields and globals which procedures they may hold (Shivers' 0-CFA, 1988, with sets of four at most). If there is one, the call is that of a known procedure.
That halves the number of unknown calls in the source of `conform`, but saves only 3% of its instructions, 2% in `matrix`, 0 to 1% in others: a known call saves some twenty instructions,
while *inlining* it can save everything around it, and inlining has already happened when we find out. So the next step there is about order, not about a better analysis: the facts have to come before the inliner.
