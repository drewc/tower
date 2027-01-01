#!/usr/bin/env python3
"""Each declaration holds exactly in its scope: these procedures have exactly these tests in C, as docs/HINTS.md says."""
import os, re, subprocess, sys, tempfile

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '../..')
TESTS = r'\b(?:ADD|SUB|MUL|DIV|INDEX_OK|IS_[A-Z]+|BOTH_[A-Z]+|HEADER_COUNT_FIX|TO_DOUBLE|BYTE_OK|FIX_[A-Z]+_OVERFLOWS|QUOTIENT_OVERFLOWS|SHIFT_OK|UNBOUND|TAKES)\b'
C, V, I = ['IS_PAIR'], ['IS_VECTOR', 'INDEX_OK'], ['TAKES']
SUM = ['BOTH_FIXNUMS', 'FIX_ADD_OVERFLOWS']                 # of fixnums, with tests
# (what it shows, program, {procedure: tests}); in both languages. The procedures are not called: so they stay as they are.
BOTH = [
    ('top level: for what follows', '''
     (define (before x) (car x)) (declare (not safe)) (define (after x) (car x))
     (declare (safe)) (define (again x) (car x))''', {'before': C, 'after': [], 'again': C}),
    ('a body, and what is in it', '''
     (define (in-body x) (declare (not safe)) (let ((y (car x))) (cons y (cdr x))))
     (define (next x) (cdr x))
     (define (part x y) (cons (let () (declare (not safe)) (car x)) (car y)))
     (define (inner x y) (declare (not safe)) (cons (let () (declare (safe)) (car x)) (car y)))
     (define (operand x f) (vector-ref x (let () (declare (not safe)) (car f))))''',
     {'in_body': [], 'next': C, 'part': C, 'inner': C, 'operand': V}),
    ('definitions in a body', '''
     (define (local x) (define (f y) (declare (not safe)) (car y)) (cons (f x) (cdr x)))
     (define (late x) (let () (define a (car x)) (declare (not safe)) (cons a (cdr x))))''', {'local': [], 'late': None}),
    ('a macro inserts it', None, {'fast': [], 'slow': C}),
    ('unchecked', '(define (f x y) (cons (unchecked (car x)) (car y)))', {'f': C}),
    ('data', '''(declare (not safe))
     (define (get v i) (vector-ref v i)) (define (put v i x) (vector-set! v i x)) (define (size v) (vector-length v))
     (define (code c) (char->integer c)) (define (letter n) (integer->char n)) (define (put-car p x) (set-car! p x))''',
     {'get': [], 'put': [], 'size': [], 'code': [], 'letter': [], 'put_car': []}),
    ('what is called', '''
     (define (safe-call f x) (cons (f x) x)) (define (safe-tail f x) (f x))
     (declare (not safe)) (define (call f x) (cons (f x) x)) (define (tail f x) (f x))
     (define (mixed f g x) (let () (declare (safe)) (f (g x))))''', {'safe_call': I, 'safe_tail': I, 'call': [], 'tail': [], 'mixed': I}),
    ('fixnums', '''(declare (not safe) (fixnum))
     (define (plus a b) (+ a b 1)) (define (minus a) (- a)) (define (times a b) (* a b)) (define (between a b c) (< a b c))
     (define (part a b) (quotient a b)) (define (rest a b) (remainder a b))
     (declare (safe)) (define (tested a b) (+ a b)) (declare (generic)) (define (any a b) (< a b))''',
     {'plus': [], 'minus': [], 'times': [], 'between': [], 'part': [], 'rest': [], 'tested': SUM}),
    ('only some operations', '''(declare (not safe) (fixnum +) (flonum *))
     (define (plus a b) (+ a b)) (define (times a b) (* a b)) (define (minus a b) (- a b))''', {'plus': [], 'times': [], 'minus': None}),
    ('the inner one wins', '''(declare (not safe) (fixnum))
     (define (outer a b) (cons (let () (declare (flonum)) (+ a b)) (+ a b)))''', {'outer': []}),
    ('flonums', '''(declare (not safe) (flonum))
     (define (norm x y) (+ (* x x) (* y y) 1)) (define (less a b) (< a b)) (define (get v i) (* 2. (vector-ref v i)))
     (declare (safe)) (define (tested a b) (* a b))''', {'norm': [], 'less': [], 'get': [], 'tested': ['IS_FLONUM', 'IS_FLONUM']}),
    ('assume', '''
     (define (tested x) (assume (pair? x)) (car x)) (define (tested-the x) (car (the pair? x)))
     (declare (not safe)) (define (believed x y) (assume (pair? x)) (let () (declare (safe)) (cons (car x) (car y))))
     (define (index v i) (assume (fixnum? i) (vector? v) (< -1 i (vector-length v))) (let () (declare (safe)) (vector-ref v i)))
     (define (value x) (car (the pair? x)))
     (define (visible x f) (assume (f x)) (cons x x))''',
     {'tested': C, 'tested_the': C, 'believed': C, 'index': [], 'value': [], 'visible': []}),
    ('Gambit\'s others change nothing', '''
     (declare (standard-bindings) (extended-bindings car) (block) (separate) (not run-time-bindings) (interrupts-enabled) (not debug)
              (not proper-tail-calls) (allocation-limit 100) (mostly-fixnum) (not lambda-lift))
     (define (f x) (car x))''', {'f': C}),
]
CORE = [
    ('a macro inserts it', '''(define-macro (careless . body) `(let () (declare (not safe)) ,@body))
     (define (fast x) (careless (car x))) (define (slow x) (careless x x) (car x))''', {'fast': [], 'slow': C}),
    # No sum is too large; but (+ 1 0.5) is no error, so the operands may need tests.
    ('numbers', '''(declare (not safe))
     (define (total v n) (assume (fixnum? n)) (let loop ((i 0) (s 0)) (if (= i n) s (loop (+ i 1) (+ s (bitwise-and i 7))))))
     (define (area v n) (assume (fixnum? n)) (let loop ((i 0) (s 1.5)) (if (< i n) (loop (+ i 1) (+ s (the flonum? (vector-ref v i)))) s)))
     (define (half n) (quotient n 2)) (define (mask n) (bitwise-and n 255))''', {'total': [], 'area': [], 'half': [], 'mask': []}),
    ('bytes', '(declare (not safe)) (define (get s i) (byte-ref s i)) (define (put s i x) (byte-set! s i x))', {'get': [], 'put': []}),
    ('a record', '''(define-record point x y) (declare (not safe)) (define-record place x y)
     (define some (list (make-point 1 2) (make-place 1 2))) (define (safe p) (point-x p)) (define (unsafe p) (place-x p))''', {'safe': ['IS_RECORD'], 'unsafe': []}),
    ('its own', '(define (declare x) (car x)) (define (f x) (declare x)) (define (assume x) (cdr x)) (define (g x) (assume x))', {'f': C, 'g': C}),
]
R7RS = [
    ('a macro inserts it', '''(define-syntax careless (syntax-rules () ((_ body ...) (let () (declare (not safe)) body ...))))
     (define (fast x) (careless (car x))) (define (slow x) (careless x x) (car x))''', {'fast': [], 'slow': C}),
    ('strings', '''(declare (not safe)) (define (get s i) (bytevector-u8-ref s i)) (define (put s i x) (bytevector-u8-set! s i x))
     (define (letter s i) (string-ref s i)) (define (same a b) (char=? a b)) (define (third l) (caddr l))''',
     {'get': [], 'put': [], 'letter': ['IS_STRING'], 'same': [], 'third': []}),
    ('a record', '''(define-record-type point (make-point x y) point? (x point-x) (y point-y set-y!))
     (declare (not safe)) (define-record-type place (make-place x y) place? (x place-x) (y place-y place-y!))
     (define some (list (make-point 1 2) (make-place 1 2))) (define (safe p) (point-x p)) (define (unsafe p) (place-x p))''', {'safe': ['IS_RECORD'], 'unsafe': []}),
    ('a library is safe', '''(define (f x) (car x))''', {'f': C, 'in_library': C, 'fast_in_library': []}),
    ('its own', '(define (declare x) (car x)) (define (f x) (declare x)) (define (assume x) (cdr x)) (define (g x) (assume x))', {'f': C, 'g': C}),
]
LIBRARY = '''(define-library (own) (export in-library fast-in-library) (import (scheme base) (tower declare))
  (begin (define (in-library x) (car x)) (define (fast-in-library x) (declare (not safe)) (car x))))\n'''


def tests_of(c, name):                          # in all segments of the procedure, without those for space and what is in line for bignums
    found = re.findall(r'^SEGMENT\(f_(?:main_+|U28ownU29)?' + name + r'\) \{\n(.*?)^\}', c, flags=re.M | re.S)
    if not found: return 'no such procedure'
    return re.findall(TESTS, found[-1])


def compile_(compiler, text, directory, *options):
    with open(directory + '/p.scm', 'w') as f: f.write(text)
    p = subprocess.run([f'{ROOT}/build/{compiler}', directory + '/p.scm', '--library', ROOT + '/lib/', *options, '-o', directory + '/p.c'],
                       timeout=300, capture_output=True, text=True)
    if p.returncode: sys.exit(p.stderr)
    with open(directory + '/p.c') as f: return f.read(), p.stderr


def said_by(p):                                  # whoever comes first compiles the library, and is told
    return re.sub(r'^tower: compiling the library.*once\n', '', p.stderr, flags=re.M)


wrong = 0
def expect(ok, *what):
    global wrong
    if not ok: wrong += 1; print(*what)

with tempfile.TemporaryDirectory() as directory:
    for compiler, own in (('tower-compiler', CORE), ('tower-r7rs', R7RS)):
        for what, text, wanted in [b for b in BOTH if b[1]] + own:
            keep = '\n(define kept (list ' + ' '.join(n.replace('_', '-') for n in wanted) + '))\n(set! kept (cons kept kept))\n(write (vector-length (vector kept)))\n'
            if 'its own' in what: start = ''
            elif compiler == 'tower-r7rs': start = LIBRARY + '(import (scheme base) (scheme write) (scheme cxr) (tower declare) (own))\n'
            else: start = ''
            c, said = compile_(compiler, start + text + keep, directory)
            expect(not said, compiler, what, 'says', said)
            for name, tests in wanted.items():
                got = tests_of(c, name)
                expect(tests is None or got == tests, f'{compiler}: {what}: {name} has the tests {got}, not {tests}')
        # What a loop starts with is promised in its first round, and so in front of it.
        c, said = compile_(compiler, ('(import (scheme base) (tower declare))\n' if compiler == 'tower-r7rs' else '') + '''(define (f from to) (declare (not safe) (flonum))
            (let loop ((x from) (s 0.)) (if (< x to) (loop (+ x 1) (+ s x)) s)))\n(define k (list f)) (set! k (cons k k))\n''', directory)
        expect(re.search(r'double x_1 = flonum_1;', c), compiler, 'the variable of a loop is no double')
        # With --safe, or in the REPL, all are there; and what is no declaration is told.
        c, said = compile_(compiler, '(declare (not safe))\n(define (f x) (car x))\n(define k (list f)) (set! k (cons k k))\n(write (null? k))\n', directory, '--safe')
        expect(tests_of(c, 'f') == C, compiler, '--safe leaves', tests_of(c, 'f'))
        if compiler == 'tower-compiler':
            text = '''(define (f a b x v) (list (+ a b 1) (- a b) (* a x) (* x b) (< a b 3) (= x x) (>= a b)
                         (let loop ((i 0) (s 0.5)) (if (< i (vector-length v)) (loop (+ i 1) (+ s (vector-ref v i))) s))
                         (let loop ((i 5) (l '())) (if (= i a) l (loop (- i 1) (cons (* i x) l))))))
                      (define (g a b) (list (quotient b a) (remainder b a) (bitwise-xor a b) (bitwise-or a b) (bitwise-and a b)))
                      (write (f 2 7 2 (vector 1.5 2))) (write (f 2. 7 2. (vector 1 2.5))) (write (g 2 -7))'''
            shown = []
            for start in ('', '(declare (not safe))'):
                with open(directory + '/r.scm', 'w') as f: f.write(start + text)
                p = subprocess.run([ROOT + '/bin/tower', '--core', directory + '/r.scm', '-o', directory + '/r'], capture_output=True, text=True)
                shown.append(said_by(p) + subprocess.run([directory + '/r'], capture_output=True, text=True).stdout)
            expect(shown[0] == shown[1] and '(-3 -1 ' in shown[0], 'numbers without tests differ:', *shown)
        c, said = compile_(compiler, '(declare (not sofe))\n(write 1)\n', directory)
        expect('unknown declaration' in said and '(not sofe)' in said, compiler, 'does not know (not sofe), and says', said)

# Loops whose rounds without tests compute in advance only what is certain to be right: early.scm.
with tempfile.TemporaryDirectory() as directory:
    with open(directory + '/early.scm', 'w') as f:
        f.write('(import (scheme base) (scheme write) (tower declare))\n' + open(os.path.dirname(os.path.abspath(__file__)) + '/early.scm').read())
    shown = []
    # If this is the first R7RS program since the runtime was changed, bin/tower makes the library and says so: not in what we compare.
    subprocess.run([ROOT + '/bin/tower', directory + '/early.scm', '-o', directory + '/early'], capture_output=True)
    for option in ([], ['--safe']):
        p = subprocess.run([ROOT + '/bin/tower', *option, directory + '/early.scm', '-o', directory + '/early'], capture_output=True, text=True)
        q = subprocess.run([directory + '/early'], capture_output=True, text=True)
        shown.append((q.returncode, said_by(p) + q.stdout + q.stderr))
    line = '(1 2 3 2 14 2 9 3 2 3.0 4999)\n'
    expect(shown[0] == (0, shown[1][1]) and shown[0][1].endswith(line), 'early.scm:', *shown)
    subprocess.run([ROOT + '/bin/tower', '-c', directory + '/early.scm', '-o', directory + '/early.c'], capture_output=True)
    fast = len(re.findall(r'^ +loop_\d+_fast: \{', open(directory + '/early.c').read(), flags=re.M))
    expect(fast >= 9, 'early.scm: only', fast, 'loops have rounds without tests')
sys.exit(wrong > 0)
