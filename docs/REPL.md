# What the REPL shows

**Language: all**, with the same commands; the examples are in Tower Scheme, as `tower` starts it. [Which language?](LANGUAGES.md)

The commands of the REPL, each with an example: from a macro to the machine code, and into a running program. Every example here is run by `make check`
(`tests/tutorial/run.py`), so what you see is what it prints. `...` stands for lines left out.

| | |
|---|---|
| [type](#typing) and edit | arrows, tab, control-R ... |
| [compile](#compile-all-or-one-procedure) all, or one procedure | `,compile` `,compile name ...` |
| [measure](#measure) | `,time e` `(time e)` `,bench e` `,profile e` |
| [see what becomes of it](#from-scheme-to-machine-code) | `,ir name` `,c name` `,cpp name` `,asm name` |
| [see how control flows](#the-control-flow-graph), in the browser | `,cfg name` |
| [expand macros](#macros-step-by-step), once or step by step | `,m e` `,expand e` |
| [go step by step](#step-by-step-through-an-expression) | `,step e` `,step` `,next` `,go` |
| [stop, look, go on](#breakpoints-and-errors) | `,break` `,b` `,f n` `,return e` `,trace` |
| [look at values](#any-value) | `,d e` `,s name` |
| [find names](#which-names-are-there), and see what is in a library | `,apropos text` `,lib (srfi 1)` `,lib` |
| [change code that runs](#change-code-that-runs) | `(import (m))`, in the core language `(use "m.scm")` |
| [assembly](#assembly) of your own | `define-host` |

## Typing

At a terminal, an expression is edited as a whole, however many lines it has. Return ends it when it is complete, and else starts the next line, indented. The
parenthesis at the cursor and its partner are shown. The keys are those of GNU Readline and Emacs:

| | |
|---|---|
| left, right; home, end or control-A, control-E | move; with control or alt, or alt-B and alt-F, by words |
| up, down or control-P, control-N | to another line, and from the first or last one to older and newer expressions |
| tab | complete a name, a command, or a file in a string; if there are several, show them |
| control-R | search the history while you type; again: an older one; control-G: leave it |
| control-K, control-U, control-W, alt-D | delete to the end of the line, to its start, the word before, the word after |
| control-Y; control-_ | insert what was deleted; undo |
| alt-Return | a new line, though the expression is complete |
| control-L; control-C; control-D | clear the screen; forget what was typed; leave, if nothing is typed |

The REPL takes the whole window; what was there before can be scrolled back to. The last row is the modeline and stays there, also while a program runs; everything else scrolls above it:

     ♜ Tower 0.1.0 6393cfe  Tower Scheme  heap 17 MB | 3 collections, 1.52 ms

First the version, and the commit that Tower was built from, with a `+` if there were other changes. Then the [language](LANGUAGES.md), blue for Tower Scheme, green for pure R7RS (`--r7rs`) and yellow for the core (`--core`), or the
name of the one that `,in` has started; after an error, the level that we are in, which `,q` leaves; the memory in use, in blocks of 1 MB, and garbage collections so far, with the time they took.
These are brought up to date at each prompt. In a narrow terminal the last parts are left out. `,help` shows the commands.

Long texts are shown apart, in `less`, so that they do not fill the session: `,ir`, `,c`, `,cpp`, `,asm`, `,explain`, `,expand` and `,help`. `TOWER_PAGER` names another program, which gets a file, like
`fib.c`: with `TOWER_PAGER="vim -R"`, the C has colours; with `TOWER_PAGER=cat`, it stays in the session. Without a terminal, as in the examples here, everything is simply printed.

The history is kept in `~/.tower_history`, which only you can read; `TOWER_HISTORY` names another file. `TOWER_EDITOR=no` turns the editor off; without a terminal, or with
`TERM=dumb` as in Emacs, it is off.

## Compile all, or one procedure

What you type is evaluated by an interpreter. `,compile fib` makes machine code of `fib`; `,compile` of all that you have defined, and so these can call each other directly.

```repl tower
> (define (fib n) (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))
> (define (twice n) (* 2 (fib n)))
> (time (fib 20))
(fib 20)
    5.76 ms real time
    5.79 ms cpu time (3.54 ms user, 2.26 ms system)
    1 collection, 4.25 ms
    2802000 bytes allocated
    9 minor and 0 major page faults
6765
> ,compile fib
compiled 1 procedure in 356 ms
> (time (fib 20))
(fib 20)
    23.8 us real time
    32.3 us cpu time (28.0 us user, 13.0 us system)
    no collections
    16 bytes allocated
    0 minor and 0 major page faults
6765
> ,compile twice
compiled 1 procedure in 152 ms
> (twice 10)
110
```

If you define a compiled procedure again, those compiled before may still call the old one, or contain it. The REPL says so. `,compile fib` compiles these again, too:

```repl
> (define (fib n) 100)
note: other compiled procedures may still use the old fib; ,compile again to update them
> (twice 10)
200
> ,compile fib
compiled 2 procedures in 137 ms
> (twice 10)
200
```

## Measure

`(time e)` is an expression with the value of `e`, for any place in a program (from `(tower time)`, if a program has imports). It writes to standard error. `,time e` is the same as a command.

```repl
> (define (squares n) (if (= n 0) '() (cons (* n n) (squares (- n 1)))))
> ,time (length (squares 1000))
(length (squares 1000))
    95.9 us real time
    97.3 us cpu time (92.0 us user, 14.0 us system)
    no collections
    176080 bytes allocated
    0 minor and 0 major page faults
1000
> (+ 1 (time (apply + (squares 1000))))
(apply + (squares 1000))
    108 us real time
    111 us cpu time (103 us user, 15.0 us system)
    no collections
    216240 bytes allocated
    1 minor and 0 major page faults
333833501
```

The first run of anything is slow: neither the code nor the data are in the caches of the processor. So a single run of a few microseconds says little. `,bench e`
evaluates `e` for about a second. Here is what `,compile` brings:

```repl
> (define (fib n) (let loop ((n n) (a 0) (b 1)) (if (= n 0) a (loop (- n 1) b (+ a b)))))
note: other compiled procedures may still use the old fib; ,compile again to update them
> ,bench (fib 80)
    10.0 us per run, 8.95 us in the fastest of 25 rounds; 102400 runs
    15576 bytes per run; 24 collections
23416728348467685
> ,compile fib
compiled 2 procedures in 695 ms
> ,bench (fib 80)
    137.6 ns per run, 70.0 ns in the fastest of 15 rounds; 7864320 runs
    16 bytes per run; 2 collections
23416728348467685
```

`,profile e` says where the time goes, by procedure and by line: [DEBUGGING.md](DEBUGGING.md#profiles).

## From Scheme to machine code

```repl
> (define (count l) (if (pair? l) (+ 1 (count (cdr l))) 0))
> ,ir count
(proc main:count (l.56396) #f 0
  (if (pair? l.56396)
      (let t.69539 (%cdr l.56396)
      (call v.69540 (known main:count) (t.69539)
      (if (%sum-fits? '1 v.69540)
          (let t.69541 (%wrap+ '1 v.69540) (return t.69541))
          (let t.69542 (%global %exact+)
          (join others.69698 ()
            (call result.69699 t.69542 ('1 v.69540) (return result.69699))
            (if (%flcomplex? v.69540)
                (let part.69701 (%flreal v.69540)
                (let part.69702 (%flimag v.69540)
                (let part.69703 (%fl+ '1.0 part.69701)
                (let part.69704 (%fl+ '0.0 part.69702)
                (let result.69700 (%flcomplex part.69703 part.69704)
                (return result.69700))))))
                (goto others.69698)))))))
      (return '0)))
```

This is the intermediate language, [IR.md](IR.md). `.1` are numbers of variables. The C is made for readers, too; the names in capitals are macros, explained in `runtime/c/vm.h`:

```repl
> ,c count
/* (main:count l) */

SEGMENT(f_main__count) {
    word l_1 = a1;
    if (IS_PAIR(l_1)) {
        POLL(f_main__count, 1);
        word t_1 = CDR(l_1);
        FRAME(0, f_main__count_r1);
        JUMP1(f_main__count, UNUSED, t_1);
    }
    RETURN(FIX(0));
}

SEGMENT(f_main__count_r1) {
    word v_1 = a1;
    POP_FRAME(0);
    POLL_RETURN_POPPED(0, 1);
    if (BOTH_FIXNUMS(FIX(1), v_1) && !FIX_ADD_OVERFLOWS(FIX(1), v_1, &(word){0})) {
        word t_2 = FIX(1) + v_1;
        RETURN(t_2);
    }
    word t_3 = SHARED_GLOBAL(exactplus);
    if (IS_COMPLEX(v_1)) {
        double part_1 = complex_part(v_1, 1);
        double part_2 = complex_part(v_1, 2);
        double part_3 = 1.0 + part_1;
        double part_4 = 0.0 + part_2;
        word result_1; OBJECT(result_1, KIND_COMPLEX, 2); INIT(result_1, 0, double_to_bits(part_3)); INIT(result_1, 1, double_to_bits(part_4));
        RETURN(result_1);
    }
    FRAME(1, f_main__count_r2); SAVED(1) = v_1;
    if (LIKELY(TAKES(t_3, 2))) JUMP2(CODE_OF(t_3), t_3, FIX(1), v_1);
    CALL_2(t_3, FIX(1), v_1);
}

SEGMENT(f_main__count_r2) {
    word result_2 = a1;
    POP_FRAME(1);
    RETURN(result_2);
}
```

`,cpp` shows what the C compiler gets, with these macros expanded. The long lines of the expansion are broken, nothing else is changed:

```repl
> ,cpp count
/* (main:count l) */
__attribute__((preserve_none, aligned(16))) word f_main__count(word *sp, word *hp, word self, word a1, word a2, word a3) {
    word l_1 = a1;
    if ((((word)((uint32_t)(l_1) - (uint32_t)(((word)1))) & ((word)7)) == 0)) {
        do {
            if (!__builtin_expect(!!((sword)((word)((char *)sp - (char *)hp)) >= (sword)((*(volatile word *)&vm.reserve) + (0) * sizeof(word))), 1)) {
                sp -= (0);
                vm.retry_segment = (word)(uintptr_t)(f_main__count);
                vm.retry_count = (1) | (word)(0) << 16;
                __attribute__((musttail)) return rt_retry(sp, hp, self, a1, a2, a3);
            }
        } while (0);
        word t_1 = (((word *)(uintptr_t)((l_1) - (((word)1))))[1]);
...
```

And what GCC makes of it, with its options for programs (`objdump` of the GNU binutils shows it):

```repl
> ,asm count
...
00000000000039d0 <f_main__count>:
    39d0:	lea    -0x1(%r15),%eax
    39d4:	test   $0x7,%al
    39d6:	jne    3a3c <f_main__count+0x6c>
    39d8:	mov    %r12,%rax
    39db:	mov    0x0(%rip),%rcx        # 39e2 <f_main__count+0x12>
			39de: R_X86_64_GOTTPOFF	vm-0x4
    39e2:	lea    0x0(%rip),%r8        # 39e9 <f_main__count+0x19>
			39e5: R_X86_64_PC32	f_main__count_r1
    39e9:	sub    %r13,%rax
    39ec:	jmp    3a09 <f_main__count+0x39>
    39ee:	xchg   %ax,%ax
    39f0:	mov    0x7(%r15),%r15
    39f4:	sub    $0x8,%r12
    39f8:	sub    $0x8,%rax
    39fc:	mov    %r8,(%r12)
    3a00:	lea    -0x1(%r15),%edx
    3a04:	and    $0x7,%edx
    3a07:	jne    3a30 <f_main__count+0x60>
    3a09:	cmp    %rax,%fs:(%rcx)
    3a0d:	jle    39f0 <f_main__count+0x20>
    3a0f:	lea    0x0(%rip),%rax        # 3a16 <f_main__count+0x46>
			3a12: R_X86_64_PC32	f_main__count-0x4
    3a16:	movq   $0x1,%fs:0x7d38(%rcx)
    3a22:	mov    %rax,%fs:0x7d30(%rcx)
    3a2a:	jmp    *0x0(%rip)        # 3a30 <f_main__count+0x60>
			3a2c: R_X86_64_GOTPCRELX	rt_retry-0x4
    3a30:	lea    0x0(%rip),%rax        # 3a37 <f_main__count+0x67>
			3a33: R_X86_64_PC32	f_main__count_r1-0x4
    3a37:	xor    %r15d,%r15d
    3a3a:	jmp    *%rax
    3a3c:	mov    (%r12),%rax
    3a40:	sub    $0x4,%rax
    3a44:	jmp    3a37 <f_main__count+0x67>
    3a46:	cs nopw 0x0(%rax,%rax,1)
...
> ,q
```

### Procedures of the library

All of these, and `,s` and `,cfg`, also show what comes with Tower, and what you have imported. For the library's own procedures, another process compiles the library again, which takes
less than a second; your session does not change. This is the code that programs are linked with. `,asm` shows the machine code that is running here.
(`,c` shows first the version of `cadr` for direct functions, left out here, then its leaf, then its segment: [DIRECT.md](DIRECT.md).)

```repl tower
> ,ir cadr
(proc r7:cadr (x.9835) #f 0
  (if (pair? x.9835)
      (let t.44563 (%cdr x.9835)
      (if (pair? t.44563)
          (let t.44562 (%car t.44563) (return t.44562))
          (tail (known %trap) ('15 x.9835 'cadr))))
      (tail (known %trap) ('15 x.9835 'cadr))))
> ,c cadr
...
/* (r7:cadr x) */
inline word l_r7__cadr(word x_1) {
    if (IS_PAIR(x_1)) {
        word t_1 = CDR(x_1);
        if (IS_PAIR(t_1)) {
            word t_2 = CAR(t_1);
            return t_2;
        }
        return STOPPED;
    }
    return STOPPED;
}

/* (r7:cadr x) */

extern DIRECT word d_r7_cadr(word room, word x_1);

SEGMENT(f_r7__cadr) {
    word x_1 = a1;
    if (IS_PAIR(x_1)) {
        word t_1 = CDR(x_1);
        if (IS_PAIR(t_1)) {
            word t_2 = CAR(t_1);
            RETURN(t_2);
        }
        TRAP(OBJECT_IN(k_r7__cadr_1), FIX(15), x_1, SYM(cadr_2));
    }
    TRAP(OBJECT_IN(k_r7__cadr_1), FIX(15), x_1, SYM(cadr_2));
}

extern word l_r7__cadr(word x_1);


> ,s car
car is a primitive, which the compiler knows: in C, CAR($1), after the test IS_PAIR($1), where $1 is the first argument
> (import (srfi 1))
> ,s last
(lambda (l) (car (last-pair l)))
> ,ir last
(proc |(srfi 1)last| (l.1179) #f 0
  (call v.15850 (known |(srfi 1)last-pair|) (l.1179)
  (let t.15851 (car v.15850) (return t.15851))))
> ,q
```

## The control-flow graph

`,cfg count` compiles `count`, writes a page to a file, says where it is, and opens it in the browser: the one that `BROWSER` names, or else `xdg-open`. `,cfg count "count.dot"` or
`"count.html"` writes only this file; `,cfg` alone shows all that you have defined, and who calls whom. The command `tower cfg` does the same for a program:

```scheme count.scm
(define (count l)
  (if (pair? l)
      (+ 1 (count (cdr l)))
      0))
(display (count '(a b c)))
```

```sh
$ tower cfg count.scm count -o count.html
$ tower cfg count.scm count -o count.dot
$ cat count.dot
digraph "main:count" {
  graph [label="(main:count l)   count.scm:1\l", labelloc=t, labeljust=l, fontname=monospace, fontsize=11];
  node [shape=box, fontname=monospace, fontsize=10];
  edge [fontname=monospace, fontsize=9];
  subgraph "cluster main:count" {
    label="(main:count l)   count.scm:1\l";
    "main:count 0" [class=entry, penwidth=2, label="0 entry (l)\lif (pair? l)\l"];
    "main:count 1" [class=block, label="1\lt.1 = (%cdr l)\lcall main:count (t.1)   ; line 3\lframe: return point\l"];
    "main:count 2" [class=return, style=rounded, label="2 return point\lv = value returned\lif (%sum-fits? 1 v)\l"];
    "main:count 3" [class=block, label="3\lt.2 = (%wrap+ 1 v)\lreturn t.2\l"];
    "main:count 4" [class=block, label="4\lcall %exact+ (1 v)\lframe: return point, v\l"];
    "main:count 5" [class=return, style=rounded, label="5 return point\lresult = value returned\lreturn result\l"];
    "main:count 6" [class=block, label="6\lreturn 0\l"];
  }
  "main:count 0" -> "main:count 1" [class=true, label="true"];
  "main:count 0" -> "main:count 6" [class=false, label="false"];
  "main:count 1" -> "main:count 2" [class=return, style=dashed, label="returns"];
  "main:count 2" -> "main:count 3" [class=true, label="true"];
  "main:count 2" -> "main:count 4" [class=false, label="false"];
  "main:count 4" -> "main:count 5" [class=return, style=dashed, label="returns"];
}
```

This is DOT, the language of Graphviz, which you need not have: the page draws the same text by itself. How to read it:

- **A block** is code that runs from its first line to its last. The code is that of the intermediate language ([IR.md](IR.md)), but variables have a number only if there are several of the
  same name, and `(a b) := (x y)` assigns the parameters of a loop or a join, all at once. Behind a semicolon stand the line of a call and, for code that was inlined, the procedure that it is `from`.
- **A call ends a segment.** It pushes a frame, and `frame:` says what is in it: the return point and the variables that are still needed. A dashed edge leads to the *return point*, which is
  another segment, another function in the C code ([RUNTIME.md](RUNTIME.md)). That C may make the whole call on its own stack, by a direct function or a leaf ([DIRECT.md](DIRECT.md)), is not shown: these are second versions of the same code.
- **A loop** has a header, and a heavy edge comes back to it for each `next round`. A tail call of the procedure itself comes back to its entry.
- **Closures** and local procedures are graphs of their own beside it; a dotted edge says where a closure is made.
- **A trap** is an error that the compiler has made a test for. Operations without `%`, as `(car x)`, can fail as well, and have no edge for that.
- `unknown` is a call whose procedure is known only when it runs.

In the page: drag to move, turn the wheel for the size, click a block to see where one comes from and goes to, type `/` to search in names and code, and `f` to see all. For a whole program there is first the
graph of calls; a double click there shows the procedure. The graphs show the program as an executable gets it, so what has been inlined everywhere, or is never called, is missing; `--all` keeps it, for a
file that is only a part of a program, for example.

Pages are placed in a new directory in `/tmp` (or `TMPDIR`), and we do not remove them: the browser may want to read them again.

*Rejected*: to compute the places of the blocks in the compiler. The page knows how wide its letters are, places a graph only when somebody looks at it (the compiler itself has 1700), and a procedure of
680 blocks takes 50 ms. And a second format for the page: it reads the DOT text that you can also have, so both always say the same.

## Macros, step by step

`,m` expands the macro call at the head once. `,expand` goes on until there is none, inside as well, and says where each macro was defined:

```repl tower
> (define-syntax swap! (syntax-rules () ((_ a b) (let ((t a)) (set! a b) (set! b t)))))
> ,m (swap! x y)
(let ((t x)) (set! x y) (set! y t))
> ,expand (let loop ((i 0)) (unless (= i 3) (swap! t u) (loop (+ i 1))))
1. unless
(unless (= i 3) (swap! t u) (loop (+ i 1)))
=>
(if (= i 3) (if #f #f) (begin (swap! t u) (loop (+ i 1))))
2. swap!, defined at typed:1
(swap! t u)
=>
(let ((t.2 t)) (set! t u) (set! u t.2))
> ,q
```

In the second one, `t.2` is not the `t` of the program: the macro is hygienic.

## Step by step through an expression

`,step e` evaluates `e` and stops at the first call of a procedure of yours. Then `,step` goes to the next
expression, however small, into calls, too; `,next` to the next line, past calls; `,go` goes on to the end. We always stop *before* the expression that is shown; only when a call
returns, there is a stop after it, with its value. At each stop you are in the REPL, inside of the program: variables have their values, and any expression works.

```scheme shapes.scm
(define (area w h)
  (* w h))
(define (total l)
  (if (null? l)
      0
      (let ((a (area (car l) 2)))
        (+ a (total (cdr l))))))
```

```repl tower
> ,load "shapes.scm"
> ,step (total '(3 4))
stopped at a call of total
  0 in total (shapes.scm:3): l = (3 4)
1> ,step
stopped at shapes.scm:4, before (if (null? l) 0 (let (...) (+ a ...)))
  0 in total (shapes.scm:3): l = (3 4)
1> ,next
stopped at shapes.scm:6, before (let ((a ...)) (+ a (total ...)))
  0 in total (shapes.scm:3): l = (3 4)
1> l
(3 4)
1> ,step
stopped at shapes.scm:6, before (area (car l) 2)
  0 in total (shapes.scm:3): l = (3 4)
1> ,step
stopped at shapes.scm:6, before (car l)
  0 in total (shapes.scm:3): l = (3 4)
1> ,step
stopped at a call of area
  0 in area (shapes.scm:1): w = 3, h = 2
1> (* 10 w)
30
1> ,next
stopped at shapes.scm:2, before (* w h)
  0 in area (shapes.scm:1): w = 3, h = 2
1> ,next
stopped after the call of area, which returns 6
  0 in total (shapes.scm:3): l = (3 4)
1> ,b
  0 in total (shapes.scm:3): l = (3 4)
1> ,go
14
> ,q
```

## Breakpoints and errors

```repl tower
> ,load "shapes.scm"
> ,break area
breakpoints: (area)
> (total '(3 4))
stopped at a call of area
  0 in area (shapes.scm:1): w = 3, h = 2
1> w
3
1> ,return 100
stopped at a call of area
  0 in area (shapes.scm:1): w = 4, h = 2
1> ,unbreak
breakpoints: ()
1> ,go
108
> ,trace area
traced: (area)
> (total '(3 4))
(area 3 2)
= 6
(area 4 2)
= 8
14
> ,untrace
traced: ()
> (total '(3 x))
error: *: not both numbers: x 2
  0 in %exact* (lib/exact.scm:99)
  1 in area (shapes.scm:1): w = x, h = 2, operand = 2
  2 in total (shapes.scm:3): l = (x)
  3 in total (shapes.scm:3): l = (3 x), a = 6, operand = 6
1> ,f 2
  2 in total (shapes.scm:3): l = (x)
1> (car l)
x
1> ,q
> ,q
```

`,return` lets the call at which we stopped, or a call of `error`, have this value. More, also for compiled programs and by lines of files: [DEBUGGING.md](DEBUGGING.md).

## Any value

```repl tower
> (define-record-type point (make-point x y) point? (x point-x) (y point-y))
> ,d (make-point 1 "two")
record point
  x = 1
  y = "two"
> (define (adder n) (lambda (x) (+ x n)))
> ,d (adder 5)
procedure without a name (x), from typed:3
  n = 5
(lambda (x) (+ x n))
> ,s adder
(lambda (n) (lambda (x) (+ x n)))
> ,q
```

## Which names are there?

`,lib` with the name of a library says what it exports, with the parameters of procedures. The library need not be imported: it is read and its macros are expanded, but nothing of it runs,
and your session does not change. `,lib` alone lists the libraries: the standard ones and ours, SRFIs, and those in files next to you or in your project.

```repl tower
> ,lib (srfi 8)
(srfi 8), lib/srfi/8.sld: 1 name, not imported

syntax:
  receive
> ,lib (scheme inexact)
(scheme inexact): 12 names, imported

procedures:
  (acos x)
  (asin x)
  (atan y . x)
  (cos z)
  (exp z)
  (finite? x)
  (infinite? x)
  (log x . base)
  (nan? x)
  (sin z)
  (sqrt x)
  (tan z)
> ,lib (only (srfi 1) fold iota cons*)
(only (srfi 1) fold iota cons*), lib/srfi/1.sld: 3 names, not imported

procedures:
  (cons* x y)
  (cons* x y z)
  (cons* x . l)
  (fold f acc l . more)
  (iota n . options)
```

`,apropos` finds the names that contain a text: those that can be used now, and those of libraries that would have to be imported. The idea is Gambit's `apropos`.

```repl
> ,apropos fold
(scheme char):
  char-foldcase, string-foldcase

Not imported:
(srfi 1):
  fold, fold-right, pair-fold, pair-fold-right, unfold, unfold-right
(srfi 69):
  hash-table-fold
(srfi 133):
  vector-fold, vector-fold-right, vector-unfold, vector-unfold!, 
  vector-unfold-right, vector-unfold-right!
(srfi 151):
  bitwise-fold, bitwise-unfold
(srfi 152):
  string-fold, string-fold-right, string-unfold, string-unfold-right
(srfi 160 f64):
  f64vector-fold, f64vector-fold-right, f64vector-unfold, f64vector-unfold!, 
  f64vector-unfold-right, f64vector-unfold-right!
> (import (srfi 1))
> (define (fold-twice f l) (fold f (fold f 0 l) l))
> ,apropos fold
defined here:
  fold-twice
(scheme char):
  char-foldcase, string-foldcase
(srfi 1):
  fold, fold-right, pair-fold, pair-fold-right, unfold, unfold-right

Not imported:
(srfi 69):
  hash-table-fold
(srfi 133):
  vector-fold, vector-fold-right, vector-unfold, vector-unfold!, 
  vector-unfold-right, vector-unfold-right!
(srfi 151):
  bitwise-fold, bitwise-unfold
(srfi 152):
  string-fold, string-fold-right, string-unfold, string-unfold-right
(srfi 160 f64):
  f64vector-fold, f64vector-fold-right, f64vector-unfold, f64vector-unfold!, 
  f64vector-unfold-right, f64vector-unfold-right!
```

If you have a name already that a library also has, `,lib` says so: `(import ...)` would give it another meaning.

```repl
> (define (vector-count v) (vector-length v))
> ,lib (only (srfi 133) vector-count vector-index)
(only (srfi 133) vector-count vector-index), lib/srfi/133.sld: 2 names, not imported

procedures:
  (vector-count ok? v . more)
  (vector-index ok? v . more)

of these, the names that mean something else here now, until you import them:
  vector-count
> ,q
```

In the core language `,apropos` looks at the library and what you have defined, and `,lib "file.scm"` shows what a module exports.

## Change code that runs

A library, in a file next to us:

```scheme greeting.sld
(define-library (greeting)
  (export greet)
  (import (scheme base))
  (begin (define (greet name) (string-append "Hello, " name))))
```

```repl tower
> (import (greeting))
> (define (welcome name) (string-append (greet name) "!"))
> ,compile welcome
compiled 1 procedure in 132 ms
> (welcome "Ada")
"Hello, Ada!"
```

Now the file changes, as if by your editor:

```scheme greeting.sld
(define-library (greeting)
  (export greet)
  (import (scheme base))
  (begin (define (greet name) (string-append "Good evening, " name))))
```

Import it again:

```repl
> (import (greeting))
loaded again: ((greeting))
> (welcome "Ada")
"Good evening, Ada!"
> ,q
```

Libraries that import a changed one are loaded again with it, and threads that run call the new procedures: [R7RS.md](R7RS.md#the-repl-and-the-debugger). In the core language, `(use "file.scm")` does it: [MODULES.md](MODULES.md#in-the-repl).

## Assembly

There is no back end of our own for machine code; but host code is C, and there `asm` is allowed. The procedure is compiled at once. [HOST.md](HOST.md) says what the types mean.

```repl tower
> (import (tower host))
> (define-host (popcount (n int64)) int64
    (c "long r;"
       "asm(\"popcnt %1, %0\" : \"=r\"(r) : \"r\"(n) : \"cc\");"
       "return r;"))
> (map popcount '(1 255 1023))
(1 8 10)
> ,q
```
