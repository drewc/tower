#!/usr/bin/env python3
"""The C for a long procedure must be proportional to its length: programs write such code, if not people.
Characters are counted, not seconds, so the result is always the same. And it must be right: a program with all
of these procedures, compiled, prints the same as with the seed, which interprets it.

    sizes.py           with 125 and 250 forms of each kind
    sizes.py --table   sizes and CPU seconds for 10 to 1000

And ordinary programs must not become larger without anybody noticing: some sizes are compared with those in
sizes.expected, with 5% of room. If they are larger for a good reason:

    sizes.py --renew   write the sizes of today to that file; say why in the commit
"""
import os, resource, subprocess, sys, tempfile
os.environ['TOWER_LANGUAGE'] = 'core'      # of files without imports

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '../..')
COMPILER = os.environ.get('TOWER_COMPILER', ROOT + '/build/tower-compiler')
START = '(define m 0)\n(define (note k) (if (> k 1000000) (note (- k 1)) (set! m (+ m k))))\n'

# Forms in the body of a procedure of x. Where a call is only made if x is just {i}, much is done after it without another
# call: so it gets to where the C does not repeat what follows, but jumps.
FORMS = {
    'cond': '(cond ((= x {i}) (note 5)) ((> x 300) (note 7)) (else (note 1)))',
    'when': '(when (= x {i}) (note {i}))',
    'assert': '(assert (not (= x {i}))) (set! m (+ m x))',
    'if': '(if (> x {i}) (set! m (+ m 1)) (set! m (- m x)))',            # calls nothing
    'let': '(let ((y (if (= x {i}) (note x) {i}))) (if (eq? y 3) (note 3)))',
    'loop': '(do ((i 0 (+ i 1))) ((= i 2)) (when (> x i) (note {i})) (note 2))',
    'match': "(match (if (> x {i}) '(a 1) '(b)) (('a n) (note n)) (('b) (note 2)))"}


def procedure(kind, n):
    if kind == 'clauses':                   # one cond
        return '(define (clauses x)\n(cond ' + '\n'.join(f'((= x {i}) (note {i}) (note 1))' for i in range(n)) + '\n(else (note 9))))\n'
    if kind == 'quoted':
        return "(define (quoted x) (note (length '(" + ' '.join(f'({i} "s{i}" a{i % 50})' for i in range(20 * n)) + '))))\n'
    form, _, around = kind.partition(' ')
    start, end = AROUND[around]
    return (f'(define ({name_of(kind)} x)\n{start}' + '\n'.join(FORMS[form].replace('{i}', str(i)) for i in range(n)) + end + ')\n')


# The body of a loop; the same after a call, so that the loop does not start in the first C function; without calls, there, too.
AROUND = {
    '': ('', ''),
    'in-loop': ('(let loop ((j 0)) (when (< j 3)\n', '\n(loop (+ j 1))))'),
    'after-call': ('(note x) (let loop ((j 0)) (when (< j 3)\n', '\n(loop (+ j 1))))')}
# How many forms of a kind the program has that is compiled. gcc needs most of the time, so there are more only of those that go on behind
# calls: enough that what follows a join is too long to be copied (`little' in src/segments.scm).
MANY = {'assert': 18, 'let': 18, 'when': 28, 'when in-loop': 28, 'when after-call': 28}
FEW = 5
KINDS = [*FORMS, 'cond in-loop', 'when in-loop', 'when after-call', 'if after-call', 'clauses', 'quoted']


def name_of(kind):
    return kind if kind in ('clauses', 'quoted') else 'long-' + kind.replace(' ', '-')


def call(kind):
    name = name_of(kind)
    return ''.join(f'(with-handler (lambda (c) 0) (lambda () ({name} {x}))) (print m)\n' for x in (0, *range(7, 29, 3), 400))


def compiled(text, directory):
    """Characters of C, CPU seconds."""
    with open(directory + '/long.scm', 'w') as f:
        f.write(text)
    before = resource.getrusage(resource.RUSAGE_CHILDREN).ru_utime
    subprocess.run([COMPILER, directory + '/long.scm', '--library', ROOT + '/lib/', '-o', directory + '/long.c'], check=True, timeout=300)
    return os.path.getsize(directory + '/long.c'), resource.getrusage(resource.RUSAGE_CHILDREN).ru_utime - before


EXPECTED = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'sizes.expected')


def today(directory):
    result = {}
    for name, path in (('fib', 'bench/fib.scm'), ('markdown', 'examples/site/markdown.scm')):
        subprocess.run([COMPILER, path, '--library', 'lib/', '-o', directory + '/program.c'], check=True, timeout=300, cwd=ROOT)
        result[name + ', C with the library'] = os.path.getsize(directory + '/program.c')
    # What a guard adds to an R7RS program: the library's part of it must not go into each.
    guards = []
    for n in 1, 41:
        with open(directory + '/guards.scm', 'w') as f:
            f.write('(import (scheme base) (scheme write))\n(define (f x) (if (= x 3) (raise x) (* x 2)))\n' + ''.join(
                f'(define (g{i} y) (guard (e ((symbol? e) (list e {i})) ((string? e) {i})) (f (+ y {i}))))\n(display (g{i} 9))\n' for i in range(n)))
        # The C has the name of the file, for each guard: so without a directory, whose length differs.
        subprocess.run([ROOT + '/build/tower-r7rs', 'guards.scm', '--library', os.path.abspath(ROOT) + '/lib/', '-o', 'program.c'],
                       check=True, timeout=300, cwd=directory)
        guards.append(os.path.getsize(directory + '/program.c'))
    result['a guard of R7RS, C'] = (guards[1] - guards[0]) // 40
    environment = {name: value for name, value in os.environ.items() if name not in ('OPT', 'CFLAGS')}
    subprocess.run([ROOT + '/bin/tower', ROOT + '/bench/fib.scm', '-o', directory + '/fib'], check=True, timeout=900, env=environment)
    result['fib, executable'] = os.path.getsize(directory + '/fib')
    return result


def compare(sizes):                      # the number of those that are too large
    with open(EXPECTED) as f:
        expected = {name: int(size) for name, size in (line.rsplit(': ', 1) for line in f)}
    too_large = 0
    for name, size in sizes.items():
        if size > 1.05 * expected[name]:
            too_large += 1
            print(f'{name}: {size} bytes, more than 5% above {expected[name]}. If there is a good reason: tests/compiler/sizes.py --renew')
        elif size < 0.95 * expected[name]:
            print(f'{name}: only {size} bytes instead of {expected[name]}. Keep it that way: tests/compiler/sizes.py --renew')
    return too_large


def main():
    failures = 0
    with tempfile.TemporaryDirectory() as directory:
        if sys.argv[1:] == ['--renew']:
            with open(EXPECTED, 'w') as f:
                f.writelines(f'{name}: {size}\n' for name, size in today(directory).items())
            return 0
        nothing = compiled(START + '(print m)', directory)[0]
        sizes = lambda kind, numbers: [compiled(START + procedure(kind, n) + call(kind), directory) for n in numbers]
        if sys.argv[1:] == ['--table']:
            for kind in KINDS:
                print(f'{kind:16}' + ''.join(f'{(size - nothing) / 1000:9.0f} KB {seconds:5.2f} s' for size, seconds in sizes(kind, (10, 20, 30, 125, 250, 500, 1000))), flush=True)
            return 0
        failures += compare(today(directory))
        for kind in KINDS:
            small, large = [size - nothing for size, _ in sizes(kind, (125, 250))]
            if large > 2.15 * small:
                failures += 1
                print(f'{kind}: {small} characters of C for 125, but {large} for 250')
        program = START + ''.join(procedure(kind, MANY.get(kind, FEW)) for kind in KINDS) + ''.join(call(kind) for kind in KINDS)
        for name, start in ('long', ''), ('interpreted', f'(include "{ROOT}/lib/all.scm")\n'):
            with open(f'{directory}/{name}.scm', 'w') as f:
                f.write(start + program)
        subprocess.run([ROOT + '/bin/tower', directory + '/long.scm', '-o', directory + '/long'], check=True, timeout=600,
                       env={**os.environ, 'OPT': '-O0'})
        got, expected = [subprocess.run(command, capture_output=True, text=True, timeout=300)
                         for command in ([directory + '/long'], [ROOT + '/build/seed', directory + '/interpreted.scm'])]
        if got.returncode or not got.stdout or (got.stdout, got.returncode) != (expected.stdout, expected.returncode):
            failures += 1
            print(f'compiled, it prints\n{got.stdout[-500:]}{got.stderr[-500:]}and with the seed\n{expected.stdout[-500:]}{expected.stderr[-500:]}')
    print(f'sizes: {failures} FAILED' if failures else 'sizes: in proportion')
    return 1 if failures else 0


if __name__ == '__main__':
    sys.exit(main())
