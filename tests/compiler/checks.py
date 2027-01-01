#!/usr/bin/env python3
"""The loops of these procedures have exactly these tests in C, and no other: what docs/CHECKS.md promises."""
import os, re, subprocess, sys, tempfile

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '../..')
# ADD, SUB: are both fixnums, and does the result fit? _OVERFLOWS: does it fit? HEADER_COUNT_FIX: is the index good?
TESTS = r'\b(?:(?:DIRECT_)?ADD|SUB|MUL|INDEX_OK|IS_[A-Z]+|BOTH_[A-Z]+|HEADER_COUNT_FIX|FIX_[A-Z]+_OVERFLOWS|UNBOUND)\b'
CORE = [
    ('sum', '(define (sum v) (let loop ((i 0) (s 0)) (if (< i (vector-length v)) (loop (+ i 1) (+ s (vector-ref v i))) s)))', ['ADD']),
    ('until', '(define (until v) (let ((n (vector-length v))) (do ((i 0 (+ i 1)) (s 0 (+ s (vector-ref v i)))) ((= i n) s))))', ['ADD']),
    ('down', '(define (down v) (let loop ((i (- (vector-length v) 1)) (s 0)) (if (< i 0) s (loop (- i 1) (+ s (vector-ref v i))))))', ['ADD']),
    ('fill', '(define (fill v x) (let ((n (vector-length v))) (do ((i 0 (+ i 1))) ((>= i n) v) (vector-set! v i x))))', []),
    ('bytes', '(define (bytes s) (let ((n (string-length s))) (let loop ((i 0) (h 0)) (if (< i n) (loop (+ i 1) (bitwise-xor (shift-left h 1) (byte-ref s i))) h))))', []),
    # n may be more than the length, and i + 2 more than n: these tests are needed.
    ('part', '(define (part v n) (let loop ((i 0) (s 0)) (if (< i n) (loop (+ i 1) (bitwise-xor s (vector-ref v i))) s)))', ['FIX_ADD_OVERFLOWS', 'HEADER_COUNT_FIX', 'BOTH_FIXNUMS']),
    ('twos', '(define (twos v) (let ((n (vector-length v))) (do ((i 0 (+ i 2)) (x 0 (vector-ref v i))) ((= i n) x))))', ['FIX_ADD_OVERFLOWS', 'HEADER_COUNT_FIX']),
    ('ten', "(define (ten x) (do ((i 0 (+ i 1)) (s '() (cons x s))) ((= i 10) s)))", []),
    ('changes', '(define (changes v) (let loop ((i 0) (v v)) (if (< i (vector-length v)) (loop (+ i 1) (vector-ref v i)) i)))', ['IS_VECTOR']),
]
R7RS = [
    ('fill', '(define (fill v x) (do ((i 0 (+ i 1))) ((= i (vector-length v)) v) (vector-set! v i x)))', ['IS_VECTOR']),
    # The sum may be any number, but neither the counter nor the index needs a test.
    ('sum', '(define (sum v) (let loop ((i 0) (s 0)) (if (< i (vector-length v)) (loop (+ i 1) (+ s (vector-ref v i))) s)))',
     ['IS_VECTOR', 'BOTH_FIXNUMS', 'FIX_ADD_OVERFLOWS', 'IS_FLONUM', 'IS_FLONUM']),
    ('ten', "(define (ten x) (do ((i 0 (+ i 1)) (s '() (cons x s))) ((= i 10) s)))", []),
    # `inexact' gives a flonum, so all of the loop is about flonums.
    ('escape', '(define (escape x) (let ((c (inexact x))) (let loop ((z c) (n 0)) (if (= n 64) z (loop (+ (* z z) c) (+ n 1))))))', []),
]

FAST = {'part': ['BOTH_FIXNUMS'], 'twos': [], 'sum': ['DIRECT_ADD'], 'until': ['DIRECT_ADD'], 'down': ['DIRECT_ADD'], 'fill': [], 'bytes': []}
FAST_R7RS = {'fill': [], 'sum': ['BOTH_FIXNUMS', 'FIX_ADD_OVERFLOWS']}

def loops(c, name, compiler):                             # the segment that starts with the loop: what is done in each turn
    found = re.findall(r'^SEGMENT\(f_(?:main_+)?' + name + r'(?:_\d+)?_(?:loop|do)_\d+\) \{\n(.*?)^\}', c, flags=re.M | re.S)
    if not found: return 'no such loop'
    # Before some loops are the rounds that need fewer tests (src/counted.scm): FAST says which they still have.
    fast = re.search(r'^ +\w+_fast: \{\n(.*?)^    \}\n', found[-1], flags=re.M | re.S)
    if fast: found[-1] = found[-1].replace(fast[0], '')
    in_fast = re.findall(TESTS, re.search(r'for \(word round.*?^        \}\n', fast[1], flags=re.M | re.S)[0]) if fast else None
    if in_fast != (FAST if compiler == 'tower-compiler' else FAST_R7RS).get(name): return f'fast rounds with {in_fast}'
    tests = re.findall(TESTS, found[-1])
    if re.search(r'^ +\w+_4:;', found[-1], flags=re.M):       # a tiny loop: its body four times, see emit-rounds
        one = tests[:len(tests) // 4]
        return one if tests == one * 4 else tests
    return tests


wrong = 0
with tempfile.TemporaryDirectory() as directory:
    for compiler, start, programs in (('tower-compiler', '', CORE), ('tower-r7rs', '(import (scheme base) (scheme write))\n', R7RS)):
        source = directory + '/' + compiler
        with open(source + '.scm', 'w') as f:
            # 1.5, as a program without flonums needs fewer tests: docs/TYPES.md, "Kinds that nobody makes".
            f.write(start + '\n'.join(text for _, text, _ in programs) + '\n(write (list 1.5 ' + ' '.join(name for name, *_ in programs) + '))\n')
        subprocess.run([f'{ROOT}/build/{compiler}', source + '.scm', '--library', ROOT + '/lib/', '-o', source + '.c'], check=True, timeout=300)
        with open(source + '.c') as f:
            c = f.read()
        for name, _, wanted in programs:
            tests = loops(c, name, compiler)
            if '--show' in sys.argv or tests != wanted:
                print(f'{compiler} {name}: {tests}' + ('' if tests == wanted else f', wanted {wanted}'))
            wrong += tests != wanted
print(f'checks: {len(CORE) + len(R7RS)} loops' + (f', {wrong} FAILED' if wrong else ''))
sys.exit(wrong > 0)
