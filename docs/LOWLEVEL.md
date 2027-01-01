# The low level

**Language: core** only. [Which language?](LANGUAGES.md)

Below the language with pairs, closures and a collector there is a smaller one: untagged machine words, addresses,
loads and stores. It has the same syntax, the same macros and the same compiler. Nothing in it allocates, collects,
checks a type or fails. Parts of the runtime can be written in it once, instead of once for each host.

This is a prototype. Strings (`lib/low.scm`), UTF-8, characters, tokens and short numbers in the buffers of ports for R7RS
(`lib/r7rs/utf-8.scm`, `lib/r7rs/buffers.scm`), the shortest digits of flonums (`lib/decimals.scm`), the inner loops of large integers
(`lib/digit-loops.scm`, `lib/digit-transforms.scm`) and a small virtual machine (`examples/vm.scm`) use it.

## In one example

```scheme
(define-primitive (%hash-bytes (p word) (n word)) word
  (let ((h 5381))
    (for (i 0 n) (set! h (* (bitwise-xor h (load-byte (+ p i))) #x9E3779B97F4A7C5)))
    (set! h (bitwise-and h #xFFFFFFFFFFFFFFF))
    (bitwise-xor h (shift-right h 30))))

(define-primitive (%string-hash (s value)) value
  (word->fixnum (%hash-bytes (string-object-bytes s) (string-object-length s))))

(define (string-hash s) (if (string? s) (%string-hash s) (%trap 'string-hash s #f)))
```

The first procedure works on words: `p` is an address. The second connects the two worlds: it takes a value and
returns one. The third is ordinary code, and checks what the others trust. This is the C code of the first:

```c
inline word p_hash_bytes(word p, word n)
{
    word h = 5381;
    word i = 0;
  loop:
    if ((sword)i < (sword)n) {
        h = (h ^ BYTE_AT_ADDRESS(p + i)) * 712544676207699909LL;
        i = i + 1;
        goto loop;
    }
    h = h & 1152921504606846975LL;
    return h ^ ((sword)h >> 30);
}
```

(tidied: the real one has numbers that make names unique, some more braces, and an `else` that leaves the loop).

## One form

    (define-primitive (name (parameter type) ...) result body ...)

defines **a new primitive**: an operation like `car`, except that its definition is written in the language and not
in a table of the back end. This is the whole idea, and the rules follow from it:

- It is one step for the rest of the system. It cannot be interrupted, and no collection happens while it runs, so
  addresses of objects are good until it returns, and not longer.
- So it cannot allocate, and cannot call ordinary procedures. It can call low-level procedures defined before it, and
  itself. Work that takes long is done in portions: `run-steps!` in `examples/vm.scm` returns after some number of
  steps, and an ordinary loop calls it again.
- It does not check its arguments. The ordinary procedure around it does. Policy is above, mechanism below.
  This includes `double`: it must be given a flonum, not `3`.
- Ordinary code can use it if all its types are `value` or `double`: it is called without a frame or a test, and is
  inlined by the C compiler. As a value (`(map f l)`) it is a procedure like any other. Primitives with words in their
  signature are only for other low-level procedures.

A body has the core forms: `let`, `if`, `begin`, `set!`, named `let`, local procedures if they are loops, called
from one place, or small, and all macros that expand to these (`cond case and or let* do while`). There are no closures and no
global variables. Recursion uses the stack of the host, and tail calls of other procedures are not guaranteed: loops
are named `let`s.

## Types

| type | what it is | literals |
|---|---|---|
| `word` | 64 bits. Addresses and bytes are words too | `5` `-1` `#xFF` |
| `wide` | 128 bits, without a sign: the product of two words | |
| `double` | a floating point number | `1.5` |
| `value` | a tagged value, that the rest of the system understands | `#t` `()` `#\a` `"text"` `'(1 2)` `'name` |
| `void` | nothing; only as a result | |

The result of a test, such as `(< a b)`, is a value, `#t` or `#f`.

The language around has no types, and gets none. They are written in one place, the head of `define-primitive`.
Inside, each type follows from the text in one pass from top to bottom: literals and parameters have one, and so does
the result of each operation. A `let` variable has the type of its value, a loop variable that of its first value.
Nothing is solved or guessed. The only surprise is that a literal `5` is a word and not the fixnum 5, which is
`(word->fixnum 5)`.

What an operator means depends on the types of its operands, by a table (`low-operations` in `src/low.scm`). `+` on
two words is a machine addition, on two doubles that of doubles, and on a value there is none:

    define-primitive: no such operation: (+ value word), in (f (x value))

The check is local, about 80 lines in `src/low.scm`, and the same pass is run again by `ir-check` on the finished code:
then there must be nothing to complain about and nothing to change. In ordinary procedures `ir-check` refuses every
operation on words. So a raw word cannot get into a frame, a closure or a heap object, except by `word->value` or
`store!`, which are the promises that somebody makes by hand.

## Operations

| operation | C | x86-64 | JavaScript |
|---|---|---|---|
| `+ - *` | the same, wrapping | `add sub imul` | `BigInt.asIntN(64, a + b)`, or two halves |
| `quotient remainder` (signed; not by 0, nor -2^63 by -1, which stops the machine or not, as it likes) | `/ %` | `idiv` | the same on BigInt |
| `bitwise-and bitwise-or bitwise-xor` | `& \| ^` | `and or xor` | the same |
| `shift-left shift-right unsigned-shift-right` (by 0 to 63) | `<< >>` | `shl sar shr` | the same, with `asUintN` |
| `= < > <= >=` (signed), `unsigned<` | the same, with casts | `cmp`, `jl` or `jb` | the same, with `asUintN` |
| `(load p) (store! p x)` | `*(word *)p` | `mov` | `memory.getBigInt64(p, true)`: a DataView |
| `(store-value! p x)`: `store!` of what may be a pointer into the heap, `(value->word v)` | the same; with [the generational collector](GENERATIONS.md) also a mark, if it is a pointer | `mov`; `bt`, `shr and movb` | the same |
| `(load-byte p) (store-byte! p x)` | `*(unsigned char *)p` | `movzx`, `mov` | `bytes[p]` |
| `(load-double p) (store-double! p x)` | `*(double *)p` | `movsd` | `memory.getFloat64(p, true)` |
| `(copy-bytes! to from n)` (may overlap) | `memmove` | `rep movsb`, or a loop | `bytes.copyWithin` |
| `(value->word v) (word->value w)` | nothing | nothing | see below |
| `(word->double w) (double->word x)` (truncates; it must fit) | casts | `cvtsi2sd cvttsd2si` | `Number`, `BigInt(Math.trunc(x))` |
| `+ - * / = < > <= >= flsqrt flfloor` on doubles | the same | `addsd`... | the same |
| `(eq? a b)` on values | `==` | `cmp` | `===` |
| `(count-leading-zeros w) (count-trailing-zeros w)` (not of 0) | `__builtin_clzll`, `__builtin_ctzll` | `bsr bsf` | `Math.clz32` of the halves |
| `(wide* a b) (word->wide a)`: of words without a sign | a product or cast to `unsigned __int128` | `mul`; `xor` | BigInt |
| `+ -` on wide and wide or word, `<` on wide, `shift-left unsigned-shift-right` of a wide (by 0 to 127) | the same | `add adc`, `sub sbb`, `shld shrd` | BigInt, `asUintN(128, x)` |
| `(low-word x) (high-word x)` | casts | nothing | `asIntN(64, x)`, `x >> 64n` |
| `(quotient x w)` of a wide and a word; the result must fit in a word | `/` | `div` | BigInt |

There is no operation that is about C, and none that a machine lacks. C sees plain functions, static in effect, that
the C compiler inlines; an assembler would see registers and labels, as the code is already in the form of the
[IR](IR.md): `let`, `if`, `join`, `loop`, `goto`, with atoms as operands.

A target whose values are not words in memory, as JavaScript with its own objects would be, can do everything but
`value->word` and `word->value`. There, the part of `lib/low.scm` about strings makes no sense: strings are then the
business of its runtime. That is the limit of "once for all hosts": *once for all hosts with memory*. WebAssembly is
one.

## Abstractions are macros

`for` in `lib/low.scm` and `define-layout` in `lib/layout.scm` are two, and they are ordinary macros:

```scheme
(for (i from to [step]) body ...)

(define-layout (symbol-object value 2)          ; what a value with tag 2 points to
  (header word) (value value) (name value) (hash word))
```

A layout describes words in memory. This one defines `symbol-object-hash`, `set-symbol-object-hash!` and so on, as
low-level procedures: `(symbol-object-hash s)` becomes one load. `(define-layout (name word 0) ...)` describes what is
at an address. A field of type `address`, the last, is where the rest begins.

**A machine from one table.** `examples/vm.scm` describes a stack machine with twelve instructions, each in one line:

```scheme
(define-vm run-steps! instructions
  (load      (i)  (-- x)     "push variable i"           (load (+ variables (* 8 i))))
  (add       ()   (a b -- c) "c = a + b"                 (+ a b))
  (jump      (to) (--)       "go on at address `to`"     (set! pc (+ code to)))
  ...)
```

A macro of some 25 lines makes the interpreter from it, a low-level procedure that becomes one C function. The operands
and the stack effect are not comments: they generate the loads, the stores, and the movement of `pc` and `sp`. The
assembler, the disassembler and the manual (`vm manual`) read the same table.

## In modules

Low-level procedures belong to a module ([MODULES.md](MODULES.md)) like variables and macros. `(export popcount)` exports
one, others stay private, and two modules can use the same name for different ones: the primitive is really called
`bits#popcount`. The same goes for the accessors of a layout.

Others need the definition itself, as with a macro, since it becomes part of their code. So the interface of a module
contains its low-level procedures, in the core language, and each C file has its own copy of those it uses, as an `inline`
function. The price is also that of a macro: changing the body of one recompiles the modules that use this module.

In a file with `(exact-numbers)` ([NUMBERS.md](NUMBERS.md)), `+` in a low-level procedure is still that of words.

## How it relates to `define-host`

[`define-host`](HOST.md) is for what belongs to somebody else: a body in the language of the host, whose arguments
are checked and converted. `define-primitive` is for what is ours: a body in our language, and nothing is converted.
A program that wants to be fast on every target uses the second, one that wants zlib uses the first. They meet in two
places: both add an operation to the table of primitives, and both are native code that the REPL has to compile
(it does so when the definition is entered).

## The runtime and the seed

*The C runtime can call low-level procedures.* `%hash-bytes` and `%find-symbol` are in every compiled program, and
`runtime/c/system.c` calls them as `p_hash_bytes` and `p_find_symbol`: the same arrangement as for `%trap`, which the
runtime also takes from the library.

*The seed does not know about any of this*: it skips the form. It has to run the compiler, and the compiler contains no
low-level code: it only translates it. `string=?`, `string-hash`, `string-copy!` and `%find-byte` are part of the contract
in [LANGUAGE.md](LANGUAGE.md); the seed implements them in C, Gambit in Scheme, and the compiled system in `lib/low.scm`,
which only the compiler loads. This works as long as low-level code implements what the seed also has. If the *compiler*
is to use a low-level procedure of its own, the seed needs an interpreter for words. In C that would be simple, some 100
lines (an estimate), as everything is a word and the types can be ignored except for `double`.

## Measurements

Nanoseconds per operation, including the loop around it, against the same system with these procedures in C. The least
of 12 interleaved runs of 15 rounds each, on a machine that others used too.

| | in C | low level |
|---|--:|--:|
| `string-hash`, 8 bytes | 11.0 | 10.3 |
| `string-hash`, 200 bytes | 218 | 211 |
| `string=?`, equal, 8 bytes | 9.6 | 9.4 |
| `string=?`, equal, 200 bytes | 20.1 | 20.8 |
| `string=?`, different, 8 bytes | 9.2 | 10.5 |
| `string-copy!`, 8 bytes | 12.3 | 13.5 |
| `string-copy!`, 200 bytes | 14.3 | 16.2 |
| `string->symbol`, known, 8 bytes | 29.1 | 31.2 |

Between 6% faster and 15% slower. Single numbers mean less than that: in an earlier series the hash of 200 bytes was 13%
slower instead of 3% faster, and `string-copy!` of 200 bytes 1% slower instead of 14%.

The machine of `examples/vm.scm`, on the Collatz sequences up to 300000 (processor time):

| | seconds |
|---|--:|
| the machine as a `switch` in C, written by hand | 2.2 |
| `examples/vm.scm` | 2.4 |
| `bench/bytecode.scm`: a similar machine in the ordinary language, with vectors and all checks | 3.1 |

GCC makes one jump table of each of the first two.

Searching bytes and converting UTF-8, in MB/s, against ordinary code that does the same without lists. Texts of 0.6 to 1
MB; the best of 20 interleaved runs, on a busy machine: numbers of the same code differed by up to a third, in some
rows by more.

| | before | ordinary | low level |
|---|--:|--:|--:|
| `string-index`, far away | 515 | 563 | 7400 |
| `string-search`, first byte rare | 71 | 539 | 8200 |
| `string-search`, first byte common | 65 | 250 | 400 |
| `string-split` into lines of 50 bytes | 336 | 324 | 746 |
| `read-line`, lines of 50 bytes | 127 | 210 | 302 |
| `utf8->string`, ASCII | 438 | 417 | 976 |
| `utf8->string`, Latin-1 | 26 | 76 | 209 |
| `utf8->string`, characters above 255 | 33 | 67 | 115 |
| `string->utf8`, ASCII | 453 | 438 | 1033 |
| `string->utf8`, Latin-1 | 97 | 73 | 293 |
| `string->utf8`, characters above 255 | 110 | 105 | 143 |

Instructions per byte do not depend on what else the machine does. Counted for one operation on 1.4 to 2.4 KB of text,
before and now:

| | ASCII | Latin-1 | above 255 |
|---|--:|--:|--:|
| `utf8->string` | 24.2 → 10.2 | 260 → 23.7 | 172 → 39.5 |
| `string->utf8` | 24.2 → 7.2 | 126 → 16.3 | 86.9 → 39.3 |
| `read-line` (R7RS) | 95.9 → 38.3 | 282 → 49.3 | 236 → 57.6 |
| `read-line` (core) | 63.4 → 19.7 | 63.1 → 19.3 | 57.3 → 12.7 |
| `string-search`, first byte rare | 101 → 2.1 | 101 → 2.1 | 101 → 2.0 |
| `string-search`, first byte common | 103 → 14.1 | 102 → 11.8 | 101 → 4.6 |
| `string-split`, lines | 24.0 → 10.9 | 23.8 → 10.6 | 20.9 → 7.4 |
| `string-index`, far away | 16.3 → 2.1 | 16.3 → 2.1 | 16.2 → 1.9 |

Splitting at spaces gains little (1.1 to 1.2 times fewer), as its time goes into making the pieces; `read` and `read-byte`
gain nothing.

`%find-byte` only reads, within a range that is checked. `%utf8-decode!` and `%utf8-encode!` write, into a string of
the size that another pass has found: they are right as long as nothing changes the characters in between, so they get
a copy that no other thread can see.

## What is missing

- Global variables of the low level, and memory that belongs to it. It works on what it is given.
- Atomic operations, and orders of memory. Without them neither the scheduler nor the parallel collector can move.
- Words of 16 and 32 bits: a row each in the table, when something needs them. Constants of more than 61 bits.
- Calling host code from low-level code. One would allow a `define-host` function whose types are words.
- Calling back: low-level code cannot say "this needs a collection". It returns, with a value that says so.

## Conclusions

**What is gained.** The low level that was missing exists, in the same syntax, with one new form. Macros carry over
completely: loops, layouts and a table-driven interpreter are ordinary macros, and their C code reads like code
written by hand and runs like it. Programs get a way to write fast code on bytes
that is not C, and the REPL and the evaluator can call the result like any procedure.

**What it costs.** About 570 lines more in the compiler and library, and these concepts: a word, a type at the head of a
procedure, and the rule that low-level code is one step. They replace 40 lines of C. As a way to save lines in the
runtime this does not pay, and will not soon. (Some 80 lines only make the C code pretty, with expressions instead of a
variable for each operation.) And a new target has to provide the operations before it gains three procedures.

**Should the runtime move there?** Not as a whole, and not now. Its parts differ:

| part of `runtime/c/` | could it move? |
|---|---|
| strings, symbols, hashing, numbers of any kind | yes: pure work on memory. This is done, or already ordinary code |
| `inspect.c`: what does this frame contain? | yes, it reads tables; little is gained, as it is not about speed |
| the collector (`heap.c`) | only with global variables, atomic operations and OS threads in the low level. The heart, copying one object, would be a fair next experiment |
| `scheduler.c`, `control.c` | no: they are about the processor's registers, OS threads and the C stack, that is, about the host |
| system calls | no: that is what `define-host` is for |

The low level is worth having for what is *new*: byte-code interpreters, parsers, codecs, checksums, matrices; and as
the place where a second target with memory starts. Its value grows with the number of targets, and today there is
one. The type `wide` came with large integers: their products need the high word of a product, and carries that stay in registers
([NUMBERS.md](NUMBERS.md)). With it, 2 to 10 digits are added and multiplied in 55 to 70% of the time that ordinary code took.

**Decided.** It is a feature for programs too, with this warning: a mistake in low-level code corrupts memory, and
nothing else in the language can do that, except `define-host`. The compiler does not use it for itself, so the seed
does not have to learn words (some 100 lines of C, by our estimate). The collector stays in C.
