# Two garbage collectors

There are two, and a program has the one that it was compiled for:

    tower prog.scm -o prog                      the copying collector: everything that is alive, each time
    tower --gc=generational prog.scm -o prog    the generational collector: mostly only what is new
    tower run --gc=generational prog.scm        also debug, profile, and the REPL: tower --gc=generational
    TOWER_GC=generational                       the same for all that is started from here: tests, projects, scripts

Both are parallel and stop the program ([RUNTIME.md](RUNTIME.md), "Collection"). They are the same file, `runtime/c/heap.c`, and
share nearly all of it.

| | copying | generational |
|---|---|---|
| looks at | all that is alive | what is new, and old objects that have been changed; now and then at all |
| a store of a pointer into an object | the store | the store and one more: a mark in a table |
| typical pause | grows with what is alive | grows with what is new and alive |
| longest pause | the same | the same: when everything is collected |
| memory at the peak | up to three times what is alive, and the copy | mostly less |
| `tower record`, `replay`, `explore` | yes | refused |

Which one for what, with measurements: at the end.

## How it works

**A generation is a set of blocks.** Each block has a flag, `old`. Processors allocate in new blocks, the collector copies into old ones.
Most collections condemn only the new blocks: what is reachable in them is copied, or, if it is large, its blocks become
old; then they are freed. A pointer into a block that is not condemned is left alone. That is the only
difference between the two kinds of collection.

**One collection is enough to be old.** So after a collection nothing is new. No old object points to a new one, and what was remembered about that can
be forgotten.

**A store marks a card.** Old objects can point to new ones only if somebody has changed them. Memory is divided into cards of 512 bytes, and `STORE`
in `vm.h` sets the byte that stands for the card, if what is stored is a pointer, without asking where:

    bt value, $(pointer tags);  jnc done;  shr $9, place;  and $(2^27 - 1), place;  movb $1, card(place)

The table is static, so its address is a constant, and the system gives memory only to the parts in use. Constants of the program are outside of the
heap. They share the byte of some card there, which does no harm.

**Any card can be read from its start.** The collector does not know where the first object of a card begins, and need not: every word says what it is, except raw data.
So strings, digits of large integers and boxes of flonums are copied to the other end of the block:

    [ objects with pointers  ->  |   free   |  <-  strings and other raw data ]

What remains are raw doubles in records ([FLONUMS.md](FLONUMS.md)). They are inside of an object with pointers, and a card can start among
them. When the collector scans the copy of such a record, it notes in a second table, for each card that starts there, how many words to skip.

**Blocks are filled over several collections.** A worker goes on with the block that it was copying into, else each collection would leave one for each
processor that is nearly empty.

**Several processors.** A mark is a byte of its own, written with one instruction: two processors that mark at the same time, also neighbouring cards,
do not disturb each other. So there is one table, not a list for each processor. No mark is lost to the collector either: it
runs only when all processors have stopped at a space test, and there is none between a store and its mark. The workers take the blocks one by one, and what they
find in marked cards they share like everything else.

## What needs no mark

- *Objects that are being filled*: they are new, as nothing can be collected in between. That includes closures that refer to each other, and are completed
  after all of them have been made (`closure-set!`): the compiler puts that directly behind the allocation, without a space test.
- *Global variables*: every collection looks at all of them, `STORE_ROOT`. The values of symbols that `make-symbol` has made are in the
  heap, so `set-symbol-value!` marks.
- *What is no pointer into the heap*: constants, and what the compiler knows to be a fixnum, a character or a boolean (`store-template` in src/backend-c.scm). Most stores of
  numerical programs are of this kind. GCC finds some more: sums, `(eq? a b)`. For what nobody knows, the program tests it: that costs less than the mark. If the compiler knows that
  it is a pointer (a pair, a vector, a string), it leaves out the test: `STORE_POINTER`. A flonum that is held as a double needs a mark only if it needs a box.
- *Raw doubles* in records and f64vectors.
- *The end of a list that a loop builds from its front* (src/forwards.scm), as `map` does. Each turn makes a pair and stores it into the one before, which is new: a collection in between leaves the
  C function, and the loop begins again. So the only pair that may be old is the one the loop begins with. It gets its mark before the loop, and the stores in the loop have none
  (`new-in-each-turn` in src/backend-c.scm).
- *Stacks.* A captured stack never changes: frames are copied out of it. So a deep stack is copied once, however long the program stays down there.

Everything else marks: pairs, vectors, records, `RECORD_CAS`, also in loops that the compiler makes from `do` (src/counted.scm), and in leaves and direct
functions, which are made of the same operations. `(declare (not safe))` leaves out tests, never marks. In low-level code, `store-value!` marks and `store!` does not:
`define-layout` takes the first for fields of type `value` ([LOWLEVEL.md](LOWLEVEL.md)). In C, change objects with `STORE`.

**Constants need marks**, too. A collection looks at each page of 4 KB of them that has one, takes the mark away, and notes if something there refers to the heap: if so, a collection of
everything looks at the page again, else none does. (A constant may share its mark with a card of an old block. Then the mark stays until that card is scanned, a little later.) See "Constants" in
[RUNTIME.md](RUNTIME.md#collection).

## When everything is collected

New objects are collected when four times as much has been allocated as was found alive the last time, within the same bounds as for the other collector. How much can be allocated until everything
is collected is what the other collector would allow (2 times what is alive, more if that is little: [RUNTIME.md](RUNTIME.md#collection)), and at least two rounds of new objects. When there is no room for a round of new objects any more,
the next collection is of everything. So it is

- when most new objects survive the first collection, but die soon after. To collect them costs what survives, and brings the next collection of everything nearer; if that is more than
  what a collection of everything costs for as much allocation, the next one is of everything (`plan_generations`), and only after one more the collector tries again with new objects only.
  But if they stay, as while a program builds something large, that would only find it alive again, and take the memory and the pauses of the other collector. The last collection of
  everything tells which it is: was more than half of what had got old since the one before dead?
- when an allocation finds no room, before that is an error, and always near the limit of memory: only a collection of everything can tell what is alive;
- sometimes if there are values of C that are to be released ([HOST.md](HOST.md)), as they may hold much more than our memory: after four times what is allowed in all has been allocated.

The pieces of old stacks that have been returned to are left out only then (`without_old_frames`).

## Nothing gets mixed

Code for one collector must not run with the other: without marks, objects would disappear. The generated C starts with `#define GENERATIONAL 1`; from that,
`bin/tower` knows which runtime it needs. The linker refuses to put together
what does not fit, in both directions, also without `bin/tower`: the main procedure and the modules have other names in C (`f__main` in vm.h, module.c). An object in `TOWER_STORE` has a
name that says for which collector it is, as the C of most parts is the same for both. A running program that loads a
module compiled for the other one says so. Compiled modules of both kinds can be there at the same time (`.tower/` and `.tower/generational/`, see [MODULES.md](MODULES.md#what-is-recorded)), and each has its own
archive of the library. The REPL and `tower run` load code into the compiler itself. So there are compilers that run with the generational collector,
`build/tower-compiler-generational` and `build/tower-r7rs-generational`; `bin/tower` has them made when they are first needed. They write the same C.

Recording and replaying have only the copying collector: `tower record --gc=generational` says so.

## How it is tested

`tests/generational/run.sh` runs the suites of the other collector, as they are, in a copy of our tree where everything is for this one; `make check` those with threads, `make check-long` all. With `-DCHECK_HEAP`
each collection first verifies for every word of every old object that its card is marked if it points to something new, and for every constant that refers to the heap that the collection will look at it. A store that the compiler gives no mark is verified at once.
`tests/threads/old.scm` changes old objects of all kinds, in every way there is, in several threads, and knows what each must hold; `tests/threads/constants.scm` does it with constants, for both collectors; `tests/generational/lists.scm` has collections in the middle
of loops that build lists (with the marks before the loops taken out of its C, it stops at once).

## Measurements

31 December 2026, on a machine with 16 cores that others were using (load 6 to 8): so this is processor time, the least of 3 runs by turns (5 for the first three rows), with TOWER_CORES=1 and TOWER_MEMORY=1400. Single
programs differ by 10% and more only because of what else runs, and where their code lies (`ack` never collects, and has 2.25 → 2.03). `bench/collectors.py` makes such tables; "copying → generational" in each column.

| | time, s | collector, s | copied, MB | median pause, ms | longest pause, ms | memory, MB |
|---|--:|--:|--:|--:|--:|--:|
| 100 MB of data that stay, a record replaced in every 16th step | 1.14 → 0.96 | 0.19 → 0.13 | 306 → 257 | 26 → 2 | 95 → 40 | 432 → 234 |
| 300 MB, the same | 1.82 → 1.19 | 0.53 → 0.25 | 814 → 481 | 50 → 6 | 279 → 48 | 852 → 388 |
| 300 MB, one replaced in every 1000th step | 1.37 → 1.13 | 0.39 → 0.19 | 814 → 444 | 47 → 6 | 169 → 50 | 853 → 352 |
| ecraven's set, 58 programs, all rounds | 60.4 → 60.4 | 4.7 → 5.5 | 35391 → 16316 | | | |
| bench/real, 12 programs | 2.6 → 2.6 | 0.2 → 0.1 | 700 → 173 | | | |

(The first three: `bench/live-data.scm` with 500 or 1500, 3000, and 16 or 1000.) Geometric means of the ratios of time: 0.98 in ecraven's set, 0.99 in bench/real. Of the 50 programs that take more than 0.3 s, 37 differ by 5% at most.

*Where it wins*: graphs 1.42 → 0.90 s, gcbench 0.56 → 0.37 s: data that stay, or much that dies at once.

*Where it loses*: mperm 2.40 → 3.35 s, 6519 → 10947 MB copied; paraffins 1.12 → 1.27 s; dynamic 1.12 → 1.24 s. What gets old there dies later, and is found dead only by a collection of everything. And array1 1.97 → 2.24 s:
large vectors that are new are looked at from the first to the last word in each collection, and there are twice as many collections.

*What the marks cost*: nothing in most programs. The worst are loops that do little else than store into vectors, if the compiler cannot know that what they store is no pointer. Instructions of the program, without the collector (`tools/count-blocks`):
fannkuch 19% more, bytecode 5.3%, quicksort 5.5%, list-ops 1.6%. Until 30 December each such store had a mark, whatever it stored: fannkuch had 25%, the next two 9%.

*Lists that loops build from the front* had a mark for each pair. That was the greatest loss of all: `live-data.scm` 1500 4000 16 took 1.75 s, where the copying collector had 1.19 s, and nearly nothing of the difference was in the collector. With one mark before the loop it is 1.17 s. Why four
instructions of some twenty cost so much is not known; a guess is that they keep the processor from waiting for several parts of the memory at once.

*What it does not do*: bound the longest pause. A collection of everything stops the program as long as the other collector does; it is only rare (3 of 26, 38 and 36 above), and when it comes early, as here, there is less to copy. paraffins has 75 → 99 ms. Against that only
marking a bit at a time would help.

*Programs with little data* (less than 60 MB) need up to 22 MB more memory, the median is 11.

Not measured this time: several processors, the compiler itself (27 December: 2.76 → 2.65 s, 301 → 215 MB of heap), and 1000 MB of data that stay.

### What was tried for objects that live a little longer

31 December 2026. 13 programs (rows) that spend 20 ms or more in the collector: six of ecraven's with a tenth of the rounds, list-ops, three of bench/real, `live-data.scm` with 500 and 1500 thousand records. One processor, the least
of 3 by turns, load 5 to 7 of 16. Collector: processor time. Memory and longest pause: `live-data 1500 3000 1000`, 300 MB that stay (the least of 2).

| | collector, ms | copied, MB | gcbench, ms | list-ops, ms | memory, MB | longest pause, ms |
|---|--:|--:|--:|--:|--:|--:|
| copying | 2057 | 5911 | 293 | 63 | 850 | 155 |
| always new objects only, until there is no room | 2198 | 5179 | 222 | 96 | 349 | 42 |
| everything next, whenever most survive | 1950 | 4225 | 143 | 57 | 737 | 128 |
| **the same, if there is evidence that they die later** | 2021 | 4609 | 156 | 55 | 349 | 41 |
| that, and rounds of new objects twice as long | 1728 | 4089 | 121 | 40 | 471 | 75 |

The third looks better than the fourth if one adds up times; but it takes away what this collector is for. Rounds twice as long are the faster choice, for longer pauses and more memory (and events of bench/real takes 7% more time,
0.172 → 0.184 s). It is one factor, in `collect`.

*A second chance for each object*, that is, blocks of a third kind for what has survived once, has not been built. What it could save at most has been measured: at each collection a copy of the process collected everything, and counted how much
of what the last round had made old was still alive. Dead was, one round later: list-ops 96%, gcbench 81%, nboyer 38%, events 31%, earley 29%, json 12%, sheet 9%, sboyer 5%, live-data 3%, graphs 2%, paraffins nothing. (query and dynamic 100%, but they collect little.) What is not dead
would be copied twice. So it would help the first two, which the evidence helps as well, and cost something in all where data stay. It needs marks that are kept for pointers from old objects to those that wait, and two places to copy to, in the loop where the
collector spends its time. The rounds of twice the length are the cheap form of it.

## Which one for what

- **Generational**: programs with 50 MB or more of data that stay, and all that go on and answer somebody: servers, editors, a REPL with much loaded, games. They take less time, have shorter pauses, but for a rare one, and need about half of the memory.
- **Copying**: programs that build large things and throw them away soon, again and again, as mperm does; programs with little data, where nothing is gained and some MB are lost; and whatever is to be recorded or replayed, which only it can do. It is the default.

In sum over all programs none is faster any more. So speed does not decide which one should be the default; what speaks for the copying one is that its worst case is known (all that is alive, each time), and that it can record.
