#!/usr/bin/env python3
"""Does the fuzzer find bugs? Plant some in a copy of the system and see.

    planted.py                  all of them; takes some hours
    planted.py name...          these
    planted.py --list           what they are

Each is planted in a scratch copy of the working tree, in build/planted/, whose
compiler is then built by the good one, and fuzzed, mostly in mode gc (or by ranges.py), until
something shows: 30 programs, 90 more, then 360 more. A bug that is not caught means that
the programs lack something: extend generate.py. After a change of generate.py,
run this again, and put the results into README.md.

    planted.py --check          is the text that each replaces in its file, exactly once? (Also with --list, and in
                                make check.) If not, find the place where the same mistake could be made now.
"""
import collections, os, re, shutil, sys

from fuzz import COMPILER_MEMORY, ROOT
from limited import run, stop_all_on_signals
os.environ['TOWER_LANGUAGE'] = 'core'      # of files without imports

JOBS = os.environ.get('JOBS', '2')
BUGS = [    # name, what goes wrong, file, text, its replacement, mode if not gc, changes
    ('parallel-assignment', 'variables of a loop that are exchanged are assigned one after the other', 'src/backend-c.scm',
     '(if clash?\n', '(if #f\n'),
    ('test-facts', 'what a test shows is believed in its other branch too', 'src/improve.scm',
     '(undo-to! mark)\n                  (if (pair? s) (learn-from-test! s #f))', '(if (pair? s) (learn-from-test! s #f))'),
    ('loop-types', 'variables of a loop keep the types of their first values', 'src/improve.scm',
     '(if (every-pair? same-fact? found types)', '(if #t'),
    ('join-facts', 'what the last path to a join has shown is believed for all', 'src/improve.scm',
     '(if (cadr info) (common-facts (cadr info) facts) facts)', 'facts'),
    ('quotient-type', 'the quotient of two fixnums is thought to be a fixnum', 'src/improve.scm',
     "(not fix-op) (done 'num s)", "(not fix-op) (done 'fix s)"),
    # Ranges: ranges.py finds these, not the programs of generate.py.
    ('range-last-index', 'an index may be the length', 'src/facts.scm',
     '(less? i (length-variable v))', '(not-greater? i (length-variable v))', 'ranges'),
    ('range-first-index', 'an index may be less than 0', 'src/facts.scm',
     '(and (at-least? i 0)\n', '(and #t\n', 'ranges'),
    ('range-sum', 'n + 1 is less than x if n is', 'src/facts.scm',
     "((= most 1) (make-range low high '() (below x)))", "((= most 1) (make-range low high (below x) '()))", 'ranges'),
    ('range-widening', 'a loop never goes further than in its first two turns', 'src/facts.scm',
     '((and h (<= h greatest-length)) (next h))', '(h (caddr old))', 'ranges'),
    ('range-turns', 'what is known about variables of this turn of a loop is believed in the next one', 'src/facts.scm',
     '(define (before? x) (<', '(define (before? x) (<= 0', 'ranges'),
    ('range-overflow', 'a sum with something that is not negative fits', 'src/facts.scm',
     '(or (and ha hb) (at-most? a 0)', '(or (and ha hb) (at-least? a 0)', 'ranges'),
    # Lists that are built from the front, and clauses: tests/compiler/lists.scm and clauses.scm must find these.
    ('list-shared', 'a list that is being built is changed though a continuation has captured it', 'src/backend-c.scm',
     '"CDR($1) == vm.open_end"', '"((void)$1, 1)"', 'lists'),
    ('list-not-closed', 'nobody notices that call/cc has captured a list that is being built', 'runtime/c/control.c',
     'NEXT_OPEN_END();', '', 'lists'),
    ('clause-variables', 'a clause of a closure reads the words before its variables', 'src/backend-c.scm',
     '(if clause? 2 0)', '0', 'clauses'),
    ('clause-for-the-rest', 'numbers of arguments that have no clause of their own are thought to be wrong', 'src/clauses.scm',
     '(else (reverse (cons (list params #t body) found)))', '(else (reverse found))', 'clauses'),
    # Procedures in place of a call in the IR: tests/compiler/in-place.scm must find these.
    ('in-place-captured', 'an inlined body takes the first captured variable of its closure for all', 'src/improve.scm',
     '(list-ref (captured-values self) (cadr x))', '(car (captured-values self))', 'in-place'),
    ('in-place-branches', 'a result #f of an inlined body goes to the wrong branch of the test after the call', 'src/inline.scm',
     "((equal? a ''#f) (list 'goto no))", "((equal? a ''#f) (list 'goto yes))", 'in-place'),
    ('closure-cycles', 'closures that contain each other are left incomplete', 'src/lower.scm',
     '((memq (car frees) later)\n', '((and #f (memq (car frees) later))\n'),
    ('parameter-cells', 'assigned parameters of procedures that are not loops, but call themselves in tail position, get no cell', 'src/lower.scm',
     '(if (assigned? p)\n                         (let ((raw', '(if (and (assigned? p) (not (fn-recursive current-fn)))\n                         (let ((raw'),
    ('lifted-variables', 'assigned variables that a local procedure needs are not passed on', 'src/lower.scm',
     '(for-each (lambda (v) (capture! v f)) (fn-frees g))',
     '(for-each (lambda (v) (if (not (assigned? v)) (capture! v f))) (fn-frees g))'),
    ('live-variables', 'what is live after a join is forgotten before it', 'src/live.scm',
     '(if (memq j live-out) (union la (without j live-out)) live-out)', '(without j live-out)'),
    ('dropped-effects', 'operations are dropped with their effects', 'src/optimize.scm',
     '(op-droppable? (cadr x))', '#t'),
    ('assigned-procedure', 'a local procedure called once is inlined though it is assigned', 'src/optimize.scm',
     '(= (var-sets v) 0) (> (var-refs v) 0)', '(> (var-refs v) 0)'),
    ('loop-parameters', 'every parameter of a recursive procedure is thought to stay the same', 'src/optimize.scm',
     '(every (lambda (args) (eq? p (cdr (assq p (map cons params args))))) calls)', '#t'),
    ('specialized-assigned', 'a parameter that is assigned is thought to stay the same', 'src/optimize.scm',
     '(= (var-sets p) 0)\n', '#t\n'),
    ('early-reads', 'globals are used before their definition has run', 'src/optimize.scm',
     '(begin (find-early-reads! program) (map', '(begin #f (map'),
    ('boxes', 'the space test forgets the boxes of doubles', 'src/segments.scm',
     '(if (and (var? a) (flonum-var? a)) (+ n 2) n)', 'n'),
    ('loop-boxes', 'a loop has no space test if all it uses are boxes for its own variables', 'src/segments.scm',
     '(and target (boxes-for? (cdr target) (cddr t)))', '#f'),
    ('stack-frames', 'a stack that comes back from the heap is cut in the middle of a frame', 'runtime/c/control.c',
     'while (to < end && TAG_OF(*to) != TAG_CODE) to++;', ''),
    ('restart-arguments', 'arguments after the third are lost when a procedure waits for a collection', 'runtime/c/control.c',
     '*(i < REGISTER_ARGS ? &r[i] : &vm.more[i - REGISTER_ARGS]) = SAVED(4 + i);', 'if (i < REGISTER_ARGS) r[i] = SAVED(4 + i);'),
    ('unused-self', 'the register of the closure is saved when a procedure waits for a collection, though nobody has set it', 'runtime/c/control.c',
     'vm.retry_count & WITH_SELF ? self : NOTHING', 'self'),
    ('lost-self', 'the closure is not saved when a procedure that reads it waits for a collection', 'src/backend-c.scm',
     '(if closure? " | WITH_SELF" "")', '""'),
    ('slow-untested', 'slow arithmetic makes no space test, though its caller has made none either', 'src/backend-c.scm',
     "(request-entry! params tested first?)", '(request-entry! params tested (and first? (not (string-prefix? "f__exact" name))))', 'exact'),
    ('lost-test', 'the test before a frame, behind the way that just returns, is lost', 'src/cut.scm',
     "(list 'do (list '%space extra-space) rest)", 'rest'),
    ('lost-credit', 'what a segment that is returned to has taken does not count for the next one', 'src/cut.scm',
     '(min frame credit)', 'frame'),
    ('module-names', 'variables of different modules with one name are the same', 'src/modules.scm',
     '(if this-unit (symbol-append this-unit "#" name) name)', 'name', 'separate'),
    ('imported-names', 'an imported name wins over the definition of the module itself', 'src/modules.scm',
     '(table-delete! imports n) (table-set! imports n (global-of n))',
     '(table-delete! imports n) (if (not (table-ref imports n #f)) (table-set! imports n (global-of n)))', 'separate'),
    ('interface-variables', 'different variables of one name become one, in what other modules inline', 'src/modules.scm',
     '(number->string (table-count names))', '"0"', 'separate'),
    ('interface-assigned', 'interfaces give the first value of variables that are assigned', 'src/modules.scm',
     '(not (global-fixed? g))', '#f', 'separate'),
    # Types of places and raw doubles in records, found with --records
    ('stored-by-setter', 'what a setter stores does not change the type of a field', 'src/places.scm',
     "((%record-set!) (store-field! (type-of (cadr s)) (caddr s) (cadddr s)))", "((%record-set!) #f)", 'records'),
    ('stored-by-cas', 'what compare and swap stores does not change the type of a field', 'src/places.scm',
     "(cond (p (add-to-place! p 'any))", '(cond (p #f)', 'records'),
    ('stored-by-allocation', 'the first values of the fields do not count', 'src/places.scm',
     '(if t (for-each (lambda (p a) (add-to-place! p (fact-of a))) (layout-fields t) (cddr s)))', '#f', 'records'),
    ('stored-blindly', 'a store into a record of unknown type changes the type of no field', 'src/places.scm',
     '((not (and (var? type) (pair? i))) (forget-fields!))', '(#f #f)', 'records'),
    ('escaping-parameters', 'only calls by name count for a procedure that is used as a value', 'src/places.scm',
     "(for-each (lambda (p) (add-to-place! p 'any)) (notes-params k))", '#f', 'records'),
    ('other-arguments', 'only the first call of a procedure counts', 'src/places.scm',
     '(begin (reach! label) (for-each (lambda (p a) (add-to-place! p (fact-of a))) (notes-params k) args))',
     '(begin (if (not (notes-reached? k)) (for-each (lambda (p a) (add-to-place! p (fact-of a))) (notes-params k) args)) (reach! label))', 'records'),
    ('stale-readers', 'a procedure is not looked at again when the type of a place that it reads has changed', 'src/places.scm',
     '(for-each wake! (slot-readers p))))))', '#f))))', 'records'),
    ('forgotten-globals', 'an assignment does not change the type of a global variable', 'src/places.scm',
     '(if p (add-to-place! p (fact-of (caddr s))))', "(if (and p (eq? (slot-fact p) 'none)) (add-to-place! p (fact-of (caddr s))))", 'records'),
    ('raw-place', 'words after a raw double in the declaration are looked for where they would be without it', 'src/places.scm',
     '(remove (lambda (x) x) (cons #f (list-head raw (- (cadr i) 1))))', '(cons #f (list-head raw (- (cadr i) 1)))', 'records'),
    ('raw-doubles-scanned', 'the collector takes raw doubles in records for values', 'runtime/c/heap.c',
     '            p += OBJECT_WORDS(v);\n            continue;', '            p += HEADER_KIND(v) == KIND_FLONUM ? 1 : OBJECT_WORDS(v);\n            continue;', 'records'),
    # Of direct functions, and so found with --direct:
    ('late-frame', 'a direct function that stops does not leave its frame if there is nothing to save in it', 'src/direct-c.scm',
     '"LATE_FRAME(" n ", " back ");")', '(if (> n 0) (string-append "LATE_FRAME(" (number->string n) ", " back ");") ""))', 'direct'),
    ('late-variable', 'a direct function that stops saves only the first variable in its frame', 'src/direct-c.scm',
     '(emit-saved "SAVED" (map atom-c frame))', '(emit-saved "SAVED" (if (pair? frame) (list (atom-c (car frame))) (quote ())))', 'direct'),
    # Of doubles in them: two in five of these programs have mostly flonums.
    ('double-untested', 'what a call passes as a double is not tested, it may be a fixnum', 'src/doubles.scm',
     '(filter (lambda (a) (not (double-atom? a))) (arguments-passed signatures f args #t))', "'()", 'direct'),
    ('double-stopped', 'each nan that a direct function returns is taken for a stop', 'runtime/c/vm.h',
     '(UNLIKELY((d) != (d)) && vm.stopped && (vm.stopped = 0, 1))', '(UNLIKELY((d) != (d)) && (vm.stopped = 0, 1))', 'direct'),
    ('double-boxes-lost', 'the boxes that a direct function makes when it stops are not kept', 'src/direct-c.scm',
     '(if (allocating? direct-label) "" "vm.hp = hp; ")', '""', 'direct'),
    ('double-dead-way', 'a test for a fixnum is thought to say yes for a double', 'src/doubles.scm',
     "%flcomplex? %index?) (and (double? (cadr c)) 'no))", "%flcomplex? %index?) (and (double? (cadr c)) 'yes))", 'direct'),
    ('effects-twice', 'a direct function may stop after an effect, which then happens twice', 'src/direct.scm',
     '(if (and dirty (first-may-stop?))', '(if (and #f (first-may-stop?))', 'direct'),
    ('calls-twice', 'a direct function that stops after a join repeats the calls before it', 'src/direct.scm',
     "(if called? (list 'stopping (stop-at-label j params) next) next)", 'next', 'direct'),
    ('direct-space', 'a direct function asks for the space of one word, whatever it allocates', 'src/direct-c.scm',
     '"    if (!HEAP_LEFT(" (cadr s) "))', '"    if (!HEAP_LEFT(" 1 "))', 'direct'),
    ('returned-value', 'the value of the last call is lost when a direct function stops', 'runtime/c/control.c',
     'sp[0] = CODE(rt_return_again);\n    SAVED(1) = value;', 'sp[0] = CODE(rt_return_again);\n    SAVED(1) = NIL;', 'direct'),
    # The same in WebAssembly
    ('wasm-late-variable', 'a direct function in WebAssembly that stops saves only the first variable in its frame', 'src/direct-wasm.scm',
     'to (map (lambda (v) (wasm-saved-word v words)) frame))\n         (wasm-direct-result! wasm-stopped))',
     'to (map (lambda (v) (wasm-saved-word (car frame) words)) frame))\n         (wasm-direct-result! wasm-stopped))', 'wasm-direct'),
    ('wasm-shared-frames', 'the frames of a direct function and of one that is written in the place of its call are at one place', 'src/direct-wasm.scm',
     '(set! wasm-room-used size)', '(set! wasm-room-used 0)', 'wasm-direct'),
    ('wasm-returned-value', 'the value of the last call is lost when a direct function in WebAssembly stops', 'src/direct-wasm.scm',
     '(call $stop-returning ,sp ,returned)', '(call $stop-returning ,sp (l 37))', 'wasm-direct'),
    # Leaves: hunted with tests/compiler/leaves.scm. Random programs rarely show these: 2 of 480 the first, none of 480 the second.
    ('leaf-effects-twice', 'a leaf may stop after an effect, which then happens twice', 'src/leaves.scm',
     '(and (not dirty) (or rare?', '(and #t (or rare?', 'leaves'),
    ('leaf-calls-twice', 'a leaf may stop after a call of another one with an effect', 'src/leaves.scm',
     '(walk (list-ref t 4) (or dirty (leaf-facts-effect? l))', '(walk (list-ref t 4) dirty', 'leaves'),
    ('leaf-loops', 'a leaf may have a loop with an effect, and stop there for an interrupt', 'src/leaves.scm',
     '(not dirty) (not (changes? body))', '(not dirty)', 'leaves'),
    ('leaf-boxes', 'a leaf may stop after an effect when a double needs a box', 'src/leaves.scm',
     '(not (and dirty (> (boxes atoms) 0)))', '#t', 'leaves'),
    ('leaf-space', 'a space test may follow a leaf with an effect, which then happens twice', 'src/leaves.scm',
     "(if (or (leaf-facts-effect? leaf) (leaf-facts-loops? leaf)) '%leaf! '%leaf)", "'%leaf", 'leaves'),
    ('leaf-results', 'where a leaf has stopped, the value of the usual call is lost', 'src/cut.scm',
     "(list-head (cadr code) 1)", "'(#f)", 'leaves'),
    # Loops that are copied behind a call: hunted with tests/compiler/calls.scm
    ('copied-loops', 'the copy of a loop, with a call in each turn, never looks for interrupts', 'src/backend-c.scm',
     '(if (segment-interrupts? s) (emit-interrupt-test))', '(if #f (emit-interrupt-test))', 'calls'),
    ('copied-space', 'the copy of a loop never tests for space', 'src/cut.scm',
     '(and (= (segment-heap body) 0) (<= cost usual-frame) (or (not credit)', '(or #t (= (segment-heap body) 0) (<= cost usual-frame) (or (not credit)', 'calls'),
    ('copied-untested', 'the copy of a loop or join makes no test of its own, whatever the first test of the segment has allowed for', 'src/cut.scm',
     '(<= (+ space-used cost usual-frame) free-space)', '#t', 'calls-checked'),
    ('called-before', 'a variable that is bound in the loop is thought to hold a procedure in the next turn, as in the last', 'src/cut.scm',
     '(filter (lambda (f) (memq f (label-info l))) known)', 'known', 'calls'),
    ('macro-scope', 'what a local macro inserts means the global variable, not the one around the macro', 'src/patterns.scm',
     "(vector 'insert (make-stx t (kept set)))",
     "(vector 'insert (make-stx t (let oldest ((s (kept set))) (if (or (null? s) (null? (scopes-others s))) s (oldest (scopes-others s))))))", 'r7rs-eval'),
    ('macro-literals', 'literals of macros are recognized by spelling', 'src/patterns.scm',
     "(same-identifier? (vector-ref p 1) '() x set)", '(eq? (bare (vector-ref p 1)) x)', 'r7rs-eval'),
    ('lost-carry', 'the sum of two fixnums that is none has only one digit', 'lib/digit-loops.scm',
     '(store! (+ r 8) (* (unsigned-shift-right n 60) 8))', '(store! (+ r 8) 0)', 'r7rs-eval'),
    ('wind-order', 'a jump into several dynamic-winds enters the inner ones first', 'lib/r7rs/control.scm',
     '(%enter-winds! (cdr l) shared)\n    (%clean-up (vector-ref (car l) 2) (vector-ref (car l) 0) (%inside l))',
     '(%clean-up (vector-ref (car l) 2) (vector-ref (car l) 0) (%inside l))\n    (%enter-winds! (cdr l) shared)', 'r7rs-eval'),
    ('wind-state', 'the ends of dynamic-wind see the parameters of the place that is left', 'lib/r7rs/control.scm',
     '(%clean-up outside (vector-ref (car l) 1) outside)', '(%clean-up (%dynamic) (vector-ref (car l) 1) outside)', 'r7rs-eval'),
    # Separate compilation: hunted with tests/modules/projects.py
    ('stale-users', 'a module is not compiled again when the interface of one that it uses has changed', 'src/run.scm',
     '(equal? (unit-hash (unit-at u)) (cdr u))', '(unit-at u)', 'projects'),
    ('stale-includes', 'an interface does not record which files were included', 'src/modules.scm',
     '(cond (this-unit (note! (path-in-module path)))', '(cond ((and this-unit (string=? path-being-read "")) (note! (path-in-module path)))', 'projects'),
    ('stale-headers', 'an interface does not record the headers', 'src/run.scm',
     "(cdr h) #f)) headers))", "(cdr h) #f)) '()))", 'projects'),
    ('same-names', 'what is compiled with other options has the same name', 'src/run.scm',       # the interface has them, too: only builds at the same time show this
     '(if (string=? command (command-with "gcc" "-O3" ""))', '(if #t', 'variants'),
    ('linked-later', 'linked is what is there by now, not what was compiled or checked', 'src/run.scm',
     '(define (our-copy file) (table-ref object-copies file file))', '(define (our-copy file) file)', 'variants'),
    ('stale-objects', 'the object may be another than the one the interface was written for', 'src/run.scm',
     '(if object (hash-and-copy! (module-file path object) (module-file path object)) (last (car made)))',
     '(begin (if object (hash-and-copy! (module-file path object) (module-file path object))) (last (car made)))', 'projects'),
    ('stale-lines', 'that lines have moved does not count as a change', 'src/modules.scm',
     '(lambda (pair line) (write line out) (write-char #\\space out))', '(lambda (pair line) #f)', 'projects'),
    ('stale-constants', 'an interface gives the first value of a variable that its module assigns', 'src/modules.scm',
     '(cond ((not (global-fixed? g))\n', '(cond ((and (not (global-fixed? g)) (not (small-constant? e)))\n', 'projects'),
    ('stale-helpers', 'an interface leaves out what a macro needs when it runs', 'src/modules.scm',
     "(set! found (cons (cons (cadr x) core) found))\n                  (visit core)", "(visit core)", 'projects'),
    # Parts of a module and executables that are kept
    ('part-text', 'a part is taken for the one from last time if its text has the same length', 'src/backend-c.scm',
     '(content-hash (string-append (prologue-c) text))', '(string-length text)', 'projects', 'number,number,number,number'),
    ('part-order', 'the objects of parts are kept under the names of others', 'src/run.scm',
     '(reverse part-hashes)', 'part-hashes', 'projects', 'add,remove,number,body'),
    ('part-headers', 'a part that reads a header of the program is kept', 'src/run.scm',
     '(clean (filter (lambda (p) (null? (used-by p))) new))', '(clean new)', 'projects', 'header,header,header'),
    ('part-options', 'parts are kept when the options of the C compiler change', 'src/run.scm',
     '(c-compiler-version) compiler hash all)', '(c-compiler-version) hash all)', 'parts'),
    ('places', 'the names of constants stay where they were when others are added', 'src/backend-c.scm',
     '(place-is (cdr e) (array-c array) (car e))', '(place-is (cdr e) (array-c array) (min 1500 (car e)))', 'projects', 'add,remove,number,body'),
    ('link-objects', 'an executable is kept when a module has changed', 'src/run.scm',
     '(map hash-of objects)', "'()", 'projects', 'number,number,body,number'),
    ('link-output', 'an executable is kept when somebody has replaced it', 'src/run.scm',
     '(cons (try (lambda () (hash-of output)) (lambda (c) #f)) key)', '(cons #t key)', 'projects', 'nothing,nothing,nothing,nothing'),
    # Parts of a whole program that TOWER_STORE keeps
    ('kept-options', 'the objects kept for make do not depend on the options of the C compiler', 'bin/tower',
     'echo "${CC:-gcc} $options"; ', '', 'parts'),
    # Exact numbers and flonums: hunted with --arithmetic
    ('sum-overflow', 'the sum of two fixnums is thought to be one', 'src/arithmetic.scm',
     '(+ %exact+ %sum-fits? %wrap+ +)', '(+ %exact+ #f %wrap+ +)', 'arithmetic'),
    ('swapped-operands', 'the procedure for the rare cases gets its operands in the wrong order', 'src/arithmetic.scm',
     "(call (list 'call (list 'global slow) a b))", "(call (list 'call (list 'global slow) b a))", 'arithmetic'),
    ('ratio-not-reduced', 'a quotient keeps its common divisors', 'lib/exact.scm',
     '(let* ((g (%integer-gcd a b)) (g (if', '(let* ((g 1) (g (if', 'arithmetic'),
    # Messages: hunted with mistakes.py, one program at a time
    ('not-in-the-program', 'a call with a wrong number of arguments is all that mentions a procedure of the library: it is not there', 'src/lower.scm',
     '(fn-source current-fn)))\n                   (call-value op args k)',
     "(fn-source current-fn)))\n                   (lower-atoms args (lambda (atoms) (call (list 'proc (global-name g)) atoms k)))", 'mistakes'),
    ('silent-assignment', 'an assignment defines the variable', 'src/compile.scm',
     "(eq? (car x) 'set-global!) (known? (resolve (cadr x))))", "(eq? (car x) 'set-global!))", 'mistakes'),
    ('no-place', 'a macro that fails does not say where it was used', 'src/expand.scm',
     "'(read syntax interrupt memory deadlock)", "'(read error unbound call arity car cdr syntax interrupt memory deadlock)", 'mistakes'),
]


def plant(bug):
    """A copy of the system with the bug, ready to run. Returns its path, or what happened."""
    name, _, file, old, new, *mode = bug
    copy = f'{ROOT}/build/planted/{name}'
    shutil.rmtree(copy, ignore_errors=True)
    for part in ('bin', 'lib', 'runtime', 'src', 'tests/compiler/fuzz'):
        shutil.copytree(f'{ROOT}/{part}', f'{copy}/{part}', ignore=shutil.ignore_patterns('__pycache__'))
    for test in ('leaves', 'calls', 'lists', 'clauses', 'in-place'):
        shutil.copy(f'{ROOT}/tests/compiler/{test}.scm', copy + '/tests/compiler')
    os.makedirs(copy + '/build')
    shutil.copy(ROOT + '/build/seed', copy + '/build')
    with open(copy + '/build/version', 'w') as f:
        f.write(name + '\n')                    # of the compiler, for its modules
    with open(f'{copy}/{file}') as f:
        source = f.read()
    if source.count(old) != 1:
        return None, 'cannot be planted: the text to replace is not there (once)'
    with open(f'{copy}/{file}', 'w') as f:
        f.write(source.replace(old, new))

    def command(*c):
        os.chdir(copy)
        return run(c, 3600, COMPILER_MEMORY, env={**os.environ, 'OPT': '-O1', 'JOBS': JOBS, 'LDFLAGS': '-rdynamic'})
    if mode in (['r7rs-eval'], ['arithmetic']):      # not in the compiler itself, or it does not matter there
        for built in ('tower-compiler', 'runtime.a'):
            shutil.copy(f'{ROOT}/build/{built}', copy + '/build')
        status, out, err = command('bin/tower', 'src/r7rs-main.scm', '-o', 'build/tower-r7rs')
        return copy, None if status == 0 else f'cannot be planted: {status}: ' + (out + err).decode('utf-8', 'replace')[-300:]
    status, out, err = command('build/seed', 'src/main.scm', 'src/main.scm', '--library', 'lib/', '-o', 'build/self.c')
    if status != 0 and b'cannot write' in out + err:         # is another planted.py at work here?
        return None, 'cannot be planted: ' + (out + err).decode('utf-8', 'replace')[-300:]
    if status != 0:
        return None, 'caught: the compiler does not compile itself: ' + (out + err).decode('utf-8', 'replace').split('\n')[0][:100]
    for c in ([ROOT + '/build/tower-compiler', '--small', 'src/main.scm', '--library', 'lib/', '-o', 'build/compiler.c'],
              ['bin/tower', 'build/compiler.c', '-o', 'build/tower-compiler']):
        status, out, err = command(*c)
        if status != 0:
            return None, f'cannot be planted: {status}: ' + (out + err).decode('utf-8', 'replace')[-300:]
    return copy, None


def hunt_projects(copy, kinds):
    """kinds: of the changes that may show it. What fails must be right without the bug, or else we have found nothing."""
    def projects(tree, *which):
        status, out, err = run([ROOT + '/tests/modules/projects.py', '--tree', tree, '--build', copy + '/build/projects', *which,
                                '--quick', '--jobs', JOBS, '--no-reduce'] + (['--kinds', kinds] if kinds else []), 7200, 4 * COMPILER_MEMORY)
        if status not in (0, 1):
            sys.exit(f'the tester itself failed: {status}: ' + err.decode('utf-8', 'replace')[-300:])
        return re.findall(r'^project (\d+): (.*)', out.decode('utf-8', 'replace'), flags=re.M)
    done = 0
    for count in (3, 9, 36):
        found = projects(copy, '--first', str(done), '--count', str(count))
        done += count
        if found:
            numbers = [n for n, _ in found]
            without = projects(ROOT, '--only', ','.join(numbers))
            if without:
                return f'NOT CAUGHT: without the bug, there are mistakes too: {without}'
            what = collections.Counter(what for _, what in found)
            return f'caught: {len(found)} of {done} projects, numbers {", ".join(numbers)} (' + ', '.join(f'{k}: {n}' for k, n in what.items()) + ')'
    return f'NOT CAUGHT in {done} projects'


def hunt_ranges(copy):
    done = 0
    for count in (2, 6, 12):
        status, out, err = run([copy + '/tests/compiler/fuzz/ranges.py', '--first', str(done), '--count', str(count)], 7200, 4 * COMPILER_MEMORY)
        done += count
        if status not in (0, 1):
            return f'the tester itself failed: {status}: ' + err.decode('utf-8', 'replace')[-300:]
        found = re.search(r'(\d+) calls, .* (\d+) programs with differences', out.decode('utf-8', 'replace'))
        if found[2] != '0':
            return f'caught: {found[2]} of the last {count} programs of ranges.py, {done} in all'
    return f'NOT CAUGHT in {done} programs of ranges.py'


def hunt_mistakes(copy):
    done = 0
    for count in (20, 80, 300):
        status, out, err = run([copy + '/tests/compiler/fuzz/mistakes.py', '--first', str(done), '--count', str(count), '--modes', 'run,repl', '--jobs', JOBS], 7200, 4 * COMPILER_MEMORY)
        done += count
        if status not in (0, 1):
            return f'the tester itself failed: {status}: ' + err.decode('utf-8', 'replace')[-300:]
        found = re.findall(r'^==== (\d+):', out.decode('utf-8', 'replace'), flags=re.M)
        if found:
            return f'caught: {len(found)} of {done} programs, the first is number {found[0]}'
    return f'NOT CAUGHT in {done} programs'


# Without any planted bug, these programs of --records differ, since the seed's errors have other irritants or another order.
KNOWN_RECORDS = {149, 392}

def hunt(copy, mode='gc', kinds=''):
    if mode == 'parts':
        status, out, err = run([ROOT + '/tests/cli/parts.sh', copy], 1800, COMPILER_MEMORY)
        return 'NOT CAUGHT' if status == 0 else 'caught by tests/cli/parts.sh: ' + '; '.join(re.findall('FAILED: (.*)', out.decode()))
    if mode == 'variants':
        status, out, err = run([ROOT + '/tests/modules/variants.sh', copy], 1800, COMPILER_MEMORY)
        return 'NOT CAUGHT' if status == 0 else 'caught by tests/modules/variants.sh: ' + '; '.join(re.findall('variants.sh, (.*): FAILED', out.decode())[:2])
    if mode in ('leaves', 'calls', 'lists', 'clauses', 'in-place', 'calls-checked'):
        env = {**os.environ, 'CFLAGS': '-DCHECK_HEAP -DBLOCK_BYTES=32768', 'OPT': '-O1'} if mode == 'calls-checked' else None
        mode = mode.replace('-checked', '')
        for command, seconds in (['bin/tower', '--whole', f'tests/compiler/{mode}.scm', '-o', f'build/{mode}'], 1800), ([f'build/{mode}', '5000'], 60):
            os.chdir(copy)
            status, out, err = run(command, seconds, COMPILER_MEMORY, env=env)
            if status != 0 and command[0] == 'bin/tower':
                return f'caught: {mode}.scm is not compiled: ' + (out + err).decode('utf-8', 'replace').strip().split('\n')[0][:150]
        return 'NOT CAUGHT' if status == 0 else f'caught by {mode}.scm: status {status}: ' + (out + err).decode('utf-8', 'replace').strip().split('\n')[0][:150]
    if mode == 'mistakes':
        return hunt_mistakes(copy)
    if mode == 'projects':
        return hunt_projects(copy, kinds)
    if mode == 'ranges':
        return hunt_ranges(copy)
    known = KNOWN_RECORDS if mode == 'records' else set()
    if mode == 'records':
        os.environ['TOWER_CHECK_TYPES'] = '1'       # programs check what places.scm says
    more = {'direct': ['--direct'], 'wasm-direct': ['--direct'], 'records': ['--records'], 'arithmetic': ['--arithmetic']}.get(mode, [])
    mode = {'direct': 'gc,stops-3,wide,wide-stops-3', 'wasm-direct': 'wasm,wasm-stops-3', 'records': 'gc', 'arithmetic': 'r7rs'}.get(mode, mode)
    done = 0
    for count in (30, 90, 360):
        status, out, err = run([copy + '/tests/compiler/fuzz/fuzz.py', '--first', str(done), '--count', str(count), '--batch', '10' if done == 0 else '30',
                                '--modes', mode, '--timeout', '10', '--jobs', JOBS, '--no-reduce'] + more, 7200, 4 * COMPILER_MEMORY)
        done += count
        if status not in (0, 1):
            return f'the fuzzer itself failed: {status}: ' + err.decode('utf-8', 'replace')[-300:]
        text = out.decode('utf-8', 'replace')
        found = sorted({int(n) for n in re.findall(r'^case (\d+)', text, flags=re.M)} - known)
        if found:
            kinds = collections.Counter(
                'died at once' if 'NOT COMPILE: status' in l else 'not compiled' if 'NOT COMPILE' in l else 'died' if 'DIED' in l else 'stopped' if 'STOPPED' in l else 'wrong'
                for l in text.split('\n') if l.startswith('  compiled:'))
            return f'caught: {len(found)} of {done} programs, the first is number {found[0]} (' + \
                ', '.join(f'{k}: {n}' for k, n in kinds.items()) + ')'
    return f'NOT CAUGHT in {done} programs'


def misplaced():
    """The bugs that cannot be planted, as the code has changed: their text must be in the file exactly once."""
    texts = {}
    for name, _, file, old, *_ in BUGS:
        if file not in texts:
            with open(f'{ROOT}/{file}', encoding='utf-8') as f:
                texts[file] = f.read()
        if texts[file].count(old) != 1:
            yield f'{name}: the text to replace is {texts[file].count(old)} times in {file}, not once: ' + old.strip().split('\n')[0]


def main():
    if '--list' in sys.argv or '--check' in sys.argv:
        if '--list' in sys.argv:
            for name, what, file, *_ in BUGS:
                print(f'{name:22}{file:24}{what}')
        wrong = list(misplaced())
        for line in wrong:
            print('planted.py: ' + line, file=sys.stderr)
        return 1 if wrong else 0
    names = sys.argv[1:] or [b[0] for b in BUGS]
    unknown = set(names) - {b[0] for b in BUGS}
    if unknown:
        sys.exit('no such bug: ' + ' '.join(unknown))
    stop_all_on_signals()
    missed = 0
    for bug in BUGS:
        if bug[0] in names:
            copy, result = plant(bug)
            result = result or hunt(copy, *bug[5:])
            missed += not result.startswith('caught')
            print(f'{bug[0]:22}{result}', flush=True)
            os.chdir(ROOT)
            shutil.rmtree(f'{ROOT}/build/planted/{bug[0]}', ignore_errors=True)
    return 1 if missed else 0


if __name__ == '__main__':
    sys.exit(main())
