# The library

**Language: core.** Scheme programs have the procedures of the report instead, and the extension `(tower threads)` for what is said here about threads: [which language?](LANGUAGES.md)

Ordinary code of the language, in `lib/`. `(include "lib/all.scm")` brings in everything; the compiler drops what a
program does not use. Names starting with `%` are internal.

| file | contents | needs |
|------|----------|-------|
| `macros.scm` | derived forms, `match`, `gensym`, `not eqv? equal?` | primitives only |
| `base.scm` | lists, vectors, numbers, characters, strings, symbols, `sort` | macros |
| `dynamic.scm` | dynamic binding, parameters | base |
| `errors.scm` | conditions, handlers, `%trap` | dynamic, output |
| `hash.scm` | hash tables | base |
| `numbers.scm` | numbers to and from text, `sin exp`... | base |
| `layout.scm` | `define-layout`, how strings and symbols look in memory | macros |
| `decimals.scm` | the shortest digits of fixnums and flonums, written into a string | layout, numbers |
| `output.scm` | output ports, `display write print` | numbers, errors |
| `input.scm`, `reader.scm` | input ports, `read` | output |
| `files.scm` | files, directories, the environment, other programs | input |
| `eval.scm` | `eval-core`; not in `all.scm` | all |
| `low.scm` | strings in memory; `for` for low-level procedures ([LOWLEVEL.md](LOWLEVEL.md)); only for the compiler | macros, layout |
| `exact.scm`, `integers.scm`, `digits.scm` | integers of any size and ratios, for files that start with `(exact-numbers)`: see NUMBERS.md; not in `all.scm` | all |
| `regexp.scm` | regular expressions, for files that say `(include-library "regexp")`: see [REGEXP.md](REGEXP.md) | all |

Tests: `tests/lib/run.sh [-f] ["command that runs a program"]`. `-f` runs many more random cases.

Notation: `[x]` is optional. "Error" means that `error` or `%trap` is called; see Errors.

## Macros

    (cond (test e ...) (test => f) (test) ... [(else e ...)])      (case e ((datum ...) e ...) ... [(else e ...)])
    (and e ...) (or e ...) (when test e ...) (unless test e ...)
    (let* ((x e) ...) body ...)   (do ((x init [step]) ...) (test e ...) body ...)   (while test body ...)
    `(quasiquote ,template ,@with-vectors)        (assert e)
    (parameterize ((p v) ...) body ...)
    (let-values (((x y) e) ((z . rest) e) ...) body ...)   let*-values

    (define-record point x y)

defines `make-point point? point-x point-y set-point-x! set-point-y!`, and `%type:point`, the descriptor
`(%record #f 'point '(x y))`. Accessors check the type.

    (match e (pattern body ...) ...)

| pattern | matches |
|---------|---------|
| `_` `else` | anything |
| `x` | anything, bound to `x` |
| `1 1.5 "s" #\c #t ()` | that constant |
| `'datum` | something `equal?` to datum |
| `(p1 p2 ...)` `(p1 . p2)` | a list, a pair |
| `(? pred p ...)` | a value for which `(pred value)` is true, and that matches every `p` |

Clauses are tried in order. When a body starts with `(when test)` and the test, in which the pattern's variables are
visible, is false, matching goes on with the next clause. No clause: error. Tests common to neighbouring clauses are
done once.

**Hygiene.** There is none: do not shadow core forms, or `cons`, `car`, `cdr`, `eq?`, `pair?`... with local variables around a
macro. Procedures of the library, such as `list`, `append`, `error` and `equal?`, are safe to use as local variables. At top
level a program can define any of these names, see [LANGUAGE.md](LANGUAGE.md). `(%library name)` in an expansion of your own is
the library's variable `name`, whatever the program calls so.

`(gensym [prefix])`: a new uninterned symbol. `not eqv? equal?`. `eqv?` distinguishes `0.` from `-0.` and finds nan the
same as itself. `equal?` looks into pairs, vectors and strings, not records.

## Lists

    list length append reverse append-reverse list-copy list? iota (n [start])
    list-tail list-ref list-head (l k) last-pair last         caar ... cdddr cadddr cddddr
    memq memv member (x l)   assq assv assoc (x alist)   delete (x l)   delete-duplicates (l)
    map for-each (f l ...)   append-map filter remove (f l)
    fold-left (f acc l): (f acc x)      fold-right (f acc l): (f x acc)
    find list-index any every (pred l)
    sort (l less?)          stable; a new list

`map` calls `f` on the elements in order. With several lists, the shortest decides.

`(specialize f a ...)`: a procedure `p`, such that `(p b ...)` is `(f a ... b ...)`. If the program of an interpreter is among
the `a`, the compiler makes a compiled program of it; `(define-language name (read r) (run i))` is based on that. See
SPECIALIZE.md.

Something that is not a list is an error where the procedure comes to its end: `(map car 5)` is "map: not a list: 5", and
`(for-each print '(1 . 2))` prints 1 first. With several lists, the rest of a longer one is not looked at. The
procedures that search (`memq`, `assq`, `find`, `any`, ...) do not check: `(memq 'a 5)` is `#f`. `(list-copy 5)` is 5, as in R7RS.

## Multiple values

    (values x ...)                    returns them all to call-with-values, let-values or let*-values
    (call-with-values producer f)     (f x ...)

`(values x)` is `x`. Another number of values is one object, for those who expect a single value.

## Vectors

    list->vector vector->list vector-fill! (v x) vector-copy subvector (v start end)
    vector-grow (v n)       a copy, padded with #f
    vector-append (a b) vector-copy! (to at from start count) vector-map vector-for-each (f v)
    vector-sort! (v less?)

## Numbers

    number? integer? zero? positive? negative? even? odd? nan? infinite?
    abs min max modulo gcd expt sqrt      floor ceiling round truncate (a flonum gives a flonum)
    exact->inexact inexact->exact (error if not an integer)
    exp log sin cos tan atan (y [x])
    number->string (n [radix])   string->number (s [radix])

- Flonums are written with the fewest digits that read back as the same number, and read with correct rounding. Always
  with a point or an exponent: `100.0`, `1.0e21`, `1.0e-7`, `+inf.0`, `+nan.0`. A radix is
  from 2 to 36, anything else is an error, and so is a flonum in another radix than 10. With `(exact-numbers)` and in R7RS
  programs that gives the exact value, `(number->string 1.5 2)` is `"#i11/10"`, which `string->number` reads.
- `string->number` gives `#f` if `s` is not a number, and an overflow error for integers that are not fixnums.
- `exp log sin cos atan` were within 1 ulp of the C library in tests with `|x| < 10^5` for `sin` and `cos`, whose
  precision degrades for large arguments (beyond 10^6 or so). `expt` with a fractional exponent: relative error up to
  1e-13 when the result is huge.
- `min` and `max` return one of their arguments: `(min 1 2.)` is `1`.
- In a file that starts with `(exact-numbers)`, integers have any size, `/` gives exact ratios, all these
  follow R7RS, and there are more of them: see [NUMBERS](NUMBERS.md).

## Characters, strings, symbols

Characters are code points, strings are bytes. `string-ref` and `string-set!` deal in **bytes**, seen as characters 0 to
255. Procedures that convert between strings and sequences of characters (`string->list`, `list->string`, `string`,
`read-char`, `write-char`) decode and encode UTF-8. A byte that is not part of valid UTF-8 decodes as the character of
the same number. On ASCII text it all comes to the same. Beware of mixing the two: `(write-char (string-ref s i))` encodes
a byte above 127 once more; there, use `write-byte`, or `string->list` first.

    char=? char<? char-numeric? char-alphabetic? char-whitespace? char-upper-case? char-lower-case?   (ASCII)
    char-upcase char-downcase
    string (c ...) string-ref string-set! substring (s start end) string-copy string->list list->string
    string-append (s ...) string-append* (list)   string-join (list separator)   string-split (s separator)
    string-index (s char [start]) string-search (s part [start])     position or #f
    string-replace (s old new)      all occurrences of the string `old'
    string-upcase string-downcase   only ASCII letters change
    string-trim (s)         without white space (ASCII) at both ends
    string-prefix? string-suffix? (part s)   string<?
    symbol->string symbol<? symbol-append (symbol-or-string ...)

`string-index` takes an ASCII character, `string-split` one or a string. For patterns there are regular expressions:
[REGEXP.md](REGEXP.md). The text of a file, put into the program when it is
compiled: `(include-string "file")`, see [LANGUAGE.md](LANGUAGE.md).

## Hash tables

Keys are symbols, fixnums, characters, flonums, strings, booleans, `()` and lists of those, compared with `equal?`.
Records, vectors and procedures cannot be keys: error. **Iteration is in order of insertion**; setting an existing key
does not move it.

    (make-table) (table? x) (table-count t) (table-copy t) (table-clear! t)
    (table-ref t key default) (table-has? t key)
    (table-set! t key value) (table-update! t key f default) (table-delete! t key)
    (table-for-each f t)                  (f key value); f may delete keys
    (table-keys t) (table-values t) (table->list t) (list->table alist)

## Errors

    (error message irritant ...)          signal a condition of kind `error'
    (raise x)                             signal any object
    (with-handler handler thunk)          (handler c) runs at the point of the error; if it returns, `raise' and
                                          `error' do too; if a primitive failed, that is another error
    (try thunk handler)                   the value of (thunk), or if it signals c, of (handler c), after unwinding
    (with-cleanup thunk f)                the value of (thunk); before that, or before an error goes on, call (f):
                                          once and whole, even if other threads send errors meanwhile
    (condition->string c)                 one line of bounded size
    (check-arg pred x who)                x, or an error on behalf of the symbol `who'

A condition is a record with `condition-kind`, `condition-message` (a string) and `condition-irritants` (a list). The
kind is `error`, `read` (syntax error), `file` (the system refused something), `overflow`, `unbound`, `call`, `arity`, or
the name of the primitive or accessor that got bad arguments.

`with-cleanup` is about values and errors: who jumps out of `thunk` with `call/cc` does not call `f`. An error sent by another
thread may come just before `thunk` begins, and `f` is called then too: so take in `thunk` what `f` gives back, and look in `f` whether it is there.

While a handler runs, only those outside of it are in force. A condition that nobody handles goes to `(%uncaught c)`,
which prints it on stderr and exits with status 70. It is a global variable, and can be set.

## Dynamic binding

    (make-parameter value [converter])    (p) gives the value; parameterize binds it

Handlers, parameters and the current output are bindings `(key . value)` in the list `(%dynamic)`. Hence they are per
thread, and right after jumps with `call/cc`.

`(%dynamic-binding key)` is the innermost of these pairs with this key, or `#f`. To read a parameter does not mean to walk through the list each time: every processor has a
table of 64 places with what it found last, by key and state (`DYNAMIC_BINDING` in runtime/c/vm.h). A state is never changed, only replaced by another, so what the table says stays
right until a collection moves the objects, which empties it. If there are only a few bindings more than last time, the walk ends where the last one began.

## Output

The port is always optional and defaults to `(current-output)`, initially `stdout`.

    (display x [port]) (write x [port]) (newline [port])
    (write-string s [port]) (write-char c [port]) (write-byte b [port])
    (print x ...)                         display each on the current output, then newline
    (write-limited x port depth length)   show what is deeper or longer as ...; safe on circular data
    stdout stderr (current-output) (with-output-to port thunk) (with-output-to-string thunk)
    (open-output-string) (get-output-string port)
    (open-output-file path) (open-output-executable path) (close-port port) (flush-output [port])
    (call-with-output-file path f)        the value of (f port); then closes the port
    (exit [status])                       flush all ports, then exit

Files and `stdout` are buffered: 4 KB for an input file at first, up to 64 when it turns out to be large; and `read-bytevector` puts large pieces directly where they
shall be. `stdout` is flushed by each operation if it is a terminal, `stderr` always. All ports
that are still open are flushed when the program ends: by itself, with `exit`, or because of an error that nobody handles.
Not if a signal ends it, or `%exit`. If an error leaves the procedure given to `call-with-output-file`, the file stays open
until then. What one call writes stays together, also if
several threads write to one port. A thread started inside `with-output-to-string` writes to that string too, but only
what it has written before the end is there: join it first.
Input ports are not locked: threads that share one must see to it themselves.

`write` output reads back as equal data, except for symbols that contain delimiters or look like numbers, uninterned
symbols, procedures and records. Records are shown as `#<point x: 1 y: 2>`, with limits on what is inside, since they are
often circular. `write` on a circular list does not end.

## Input

The port is optional and defaults to `stdin`.

    (read-char [port]) (peek-char [port]) (read-byte [port]) (peek-byte [port])
    (read-line [port])                    without the newline
    (read-all [port])                     the rest, as a string
    (read [port])                         a datum
    (read-with-positions port note)       same, and calls (note pair line) for each pair read
    (read-from-string s)                  list of all the data in s
    (open-input-file path) (open-input-string s) (close-port port)
    (call-with-input-file path f)         the value of (f port); then closes the port
    (read-file path) (write-file path s)

All but `read-all` and `read-from-string` return an eof object at the end. The line of a pair is that where its car starts;
for the first pair of a list, that of the parenthesis.

Syntax errors have kind `read` and a message `file:line:column: ...`; columns count bytes, from 1. In strings `\xHH;` is a
byte up to `ff`, and from `100` on the UTF-8 encoding of a character.

## Files and other programs

    (file-exists? path)
    (file-type path) (file-size path)     file, directory or other; bytes
    (file-time path)                      of the last change: seconds since 1970, a flonum
    (rename-file from to)                 replaces `to' in one step
    (delete-file path) (delete-directory path)      the directory must be empty
    (make-directory path)                 error if it exists
    (make-directories path)               with those above it, unless they exist
    (list-directory path)                 the names in it, sorted
    (list-files directory [keep?])        all files below it, relative to it, sorted; without the files and
                                          directories for which (keep? path) is false
    (path-join directory path)            "a" "b/c" -> "a/b/c"; an absolute path stays as it is
    (path-directory path) (path-file path)          "a/b/c" -> "a/b" and "c"; "c" -> "." and "c"

    (environment-variable name)           its value, or #f
    (program-directory)                   where the executable is; with `tower run', where the source is
    (command-line)                        the arguments, a list of strings
    (run-program name argument ...)       run it, with our input and output; returns its exit status
    (program-output name argument ...)    returns a list: the exit status, and what it has written

`file-type`, `file-size` and `file-time` are `#f` if there is no such file. Symbolic links are followed.

All that the system refuses is an error of kind `file`, which says what, where and why; so do the procedures that open,
read and write files. Its irritants are the path, and the reason as a list of words, which are symbols:

    > (rename-file "a" "b")
    error: cannot rename file: "a" (No such file or directory)

Programs are looked up in `PATH`, and get the arguments as they are: no shell is involved, so nothing has to be quoted.
If a signal ends the program, the status is 128 + the signal. That it fails is no error here, look at the status; an
error is that it cannot be started. Other threads go on while one waits for a program.

    (match (program-output "git" "rev-parse" "HEAD")
      ((0 commit) (string-trim commit))
      (_ "unknown"))

## Evaluator

`(eval-core x)`: the value of a core language expression, as produced by `src/expand.scm`. Local variables are records,
one for each binding. Procedures made by it are ordinary procedures, with proper tail calls. Backtraces show all their variables, also
those of `let`, internal definitions, and the procedures around them. When a procedure of the library was called in tail
position, the caller is shown too (only the last one, if there were several such calls in a row: this takes no more
space than one).

## Threads

Green threads, spread over all cores. How they work: [RUNTIME.md](RUNTIME.md).

    (spawn f [name])           start a thread that calls (f); returns the thread
    (thread-join t)            wait for its end; its value, or raise what it raised
    (current-thread)  (thread-yield)  (sleep seconds)
    (future expression)        macro: compute it in another thread
    (touch f)                  its value, waiting if needed
    (parallel e ...)           macro: evaluate all at the same time; list of the values
    (parallel-map f l)

    (new-mutex)  (mutex-lock! m [seconds])  (mutex-unlock! m)
    (mutex-owner m)            the thread that holds it, or #f
    (with-mutex m body ...)    macro; unlocks also if body raises
    (new-waiting-room)         a condition variable
    (wait-in! room mutex [seconds])  (notify-one! room)  (notify-all! room)

    (new-channel [capacity])   without capacity, a sender waits for a receiver
    (channel-send! c x [seconds])  (channel-receive! c [seconds [otherwise]])
    (channel-close! c)         receivers get the end-of-file object after the last value
    (channel-for-each f c)

    (select                    macro: do the first of these that is possible
      ((receive x c) e ...)
      ((send c value) e ...)
      ((timeout seconds) e ...)     when nothing was possible for so long
      (else e ...))                 when nothing is possible now

    (wait-for-input fd [seconds])   let others run until there is something to read;
    (wait-for-output fd [seconds])  for host code: ports do this by themselves

    (thread-interrupt! t f)    make t call (f) now, whatever it is doing, then go on; #f if it has ended
    (thread-raise! t x)        raise x in t: ends it, unless it handles x; #f if it has ended. If t is cleaning up, after that

    (show-threads)             what the threads with a name are doing, with their frames; also if they are cleaning up
    (named-threads)  (thread-frames t)

`wait-for-input` returns `#f` if so many seconds have passed, else `#t`: then try to read. Rarely, there is nothing
after all, so wait again if the system says so (`EAGAIN`), as `retry` in `examples/http.scm` does. Try first, and wait only if that fails: nothing
asks the system again whether there is something, and if there is, the thread still lets others have a turn.

An error that ends a thread is reported at once, with a backtrace, and `thread-join` raises it again. In threads made by
`parallel` and `parallel-map` it is not reported, but only raised again: it can be handled there, and if it is not, the
backtrace starts with the frames of the thread.

A program ends when its main thread does. If all threads wait for each other, the
main thread gets an error of kind `deadlock`, at the place where it waits, after a report
of what each other thread with a name is waiting for. `TOWER_CORES=n` limits the number of
cores used.

    (check-schedules f option value ...)   call (f) under all schedules of its threads, up to a limit

For small programs run by `bin/tower explore`: shows the first schedule that gives a wrong result, an error or
a deadlock, step by step. See [REPLAY.md](REPLAY.md).

An interruption can come at any moment, like a signal in C, also on top of another one:
`f` should not take a mutex that `t` may be holding. (Printing is safe: a thread that is writing to a port finishes
that first.) What is guaranteed if `f` raises an error, or for `thread-raise!`:

- `with-mutex` releases the mutex if it has it, `wait-in!` has it again when the error leaves it, and
  `with-cleanup` calls its `f`, once and whole, if `thunk` has begun: however many errors come, and whenever.
  An error that comes during such a clean-up is kept, and raised when that is done, in place of the one before; of several,
  the last. So a thread whose clean-up takes long, or waits, cannot be ended by `thread-raise!` until then.
- All else gets through to a thread that cleans up: what `thread-interrupt!` calls runs at once, only its errors are
  kept, and a deadlock is reported, which gives the clean-up up. A jump out of it with `call/cc` does, too.
- Operations of this section are done for the other threads completely or not at all: nobody is left
  waiting because the thread that was about to wake it has been ended.
- An error that nobody handles ends its thread, once, and never the program, even if others follow.

What is not: a value or notification that was on its way to `t` itself is lost. After `mutex-lock!` alone, to unlock is
up to you. And the handler of a `try` is code like any other: the next error can end it anywhere, even before its first
step. So do not clean up there and raise again, but use `with-cleanup`.

## Looking inside

    (backtrace)                show where we are, with the values of variables
    (describe x)               show what is known about any object
    (at-exit f)                call f when the program ends or calls exit
    (pretty-print x [port])    write x on several lines if it is wide, laid out like code
    (procedure-name f)  (procedure-parameters f)  (procedure-position f)
    (procedure-source f)       for evaluated procedures, or programs compiled with --source
    (procedure-captured f)     ((name . value) ...): the variables it closed over
    (continuation-frames k)    list of frames, for a k made by call/cc
    (frame-name f)  (frame-position f)  (frame-variables f)

    (trace f ...)              show calls and results from now on; returns the names of all traced procedures
    (untrace f ...)            stop it; for all without arguments
    (advise f g)               calls (f x ...) become (g next x ...), where next is what f was; g can look at
                               arguments and result, change them, call next or not
    (unadvise f)               undo that. There can be several, the last one gets the call first

    > (define (fact n) (if (= n 0) 1 (* n (fact (- n 1)))))
    > (trace 'fact)
    > (fact 2)
    (fact 2)
    | (fact 1)
    | | (fact 0)
    | | = 1
    | = 1
    = 2
    > (advise 'fact (lambda (fact n) (if (< n 0) (error "negative:" n) (fact n))))

`f` is the name of a global procedure, or its value. Each thread has an indentation of its own, and
if it is not the main thread, its name or a number in front. A traced procedure does not make
proper tail calls, since its result has yet to be shown; one with advice does, if `g` does.

Which calls are seen, and what can be done with the REPL and `tower debug`: [DEBUGGING.md](DEBUGGING.md).

A frame shows the variables that are still needed after the call returns: the
others are gone, in compiled code. All this information is in tables that running
programs never touch, so it costs nothing until it is asked for.
