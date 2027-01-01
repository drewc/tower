#!/usr/bin/env python3
"""Which procedures of in-place.scm are a part of their only caller (src/inline.scm), and which are not?"""
import os, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.realpath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
GONE = 'sign small-one? test-only no-result calls-last fails-inside second-of minus tangle/down-2 comes-back area'.split()
# Used as values, too: then these are there, but nobody calls them.
NOT_CALLED = 'first-or-nothing item-at chosen/f-1'.split()
# With a loop, in a cycle, or declared so: they are called.
CALLED = 'sum-to deeper'.split()

# The same procedure twice, each behind a field; only one may be copied.
DECLARED = """
(define-record holder f)
(define-record keeper g)
(define (goes-in x) (if (pair? x) (car x) (if (null? x) 'none (car x))))
(define holding (make-holder goes-in))
(declare (not inline))
(define (stays-out x) (if (pair? x) (car x) (if (null? x) 'none (car x))))
(define keeping (make-keeper stays-out))
(write (map (lambda (x) (list ((holder-f holding) x) ((keeper-g keeping) x))) '((1) () (2))))
(write (list goes-in stays-out))
"""


def ir_of(path):
    return subprocess.run([ROOT + '/build/tower-compiler', path, '--library', ROOT + '/lib/', '--ir'],
                          env={**os.environ, 'TOWER_LANGUAGE': 'core'}, stdout=subprocess.PIPE, text=True, check=True, timeout=300).stdout


ir = ir_of(HERE + '/in-place.scm')
there = {line.split()[1] for line in ir.splitlines() if line.startswith('(proc ')}
called = lambda name: f'(known {name})' in ir or f'(known {name} ' in ir
wrong = ([f'{name}: still there' for name in GONE if name in there] + [f'{name}: gone' for name in NOT_CALLED + CALLED if name not in there]
         + [f'{name}: still called' for name in GONE + NOT_CALLED if called(name)] + [f'{name}: not called' for name in CALLED if not called(name)])
with tempfile.TemporaryDirectory() as directory:
    with open(directory + '/declared.scm', 'w') as f:
        f.write(DECLARED)
    ir = ir_of(directory + '/declared.scm')
if called('goes-in') or not called('stays-out'):
    wrong.append('(declare (not inline)) does not decide')
print('in-place:', ', '.join(wrong) if wrong else f'{len(GONE)} procedures gone, {len(NOT_CALLED)} not called, {len(CALLED)} called')
sys.exit(bool(wrong))
