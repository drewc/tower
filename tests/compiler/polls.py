#!/usr/bin/env python3
"""Does everything that runs forever ask for interruptions? In the C that is really generated: the check of the IR (check-tests in
src/ir-check.scm) sees where tests are, but not that backend-c.scm leaves out the first one of a loop, repeats the body of a tiny loop between
two of them, and that counted.scm makes many rounds without. (After a review by Astra, December 2026, who asked for this test.)

1. In each function of C: no way from a label back to it that has no test.
2. Between two tests, the space of one round is not taken twice: a round that allocates is not repeated.
3. Counted rounds stop at FAST_ROUNDS.

Not seen: calls (each segment tests, or its callee does: check-tests), and low-level procedures, which are one step for the rest of the system.

    polls.py [FILE.c ...]     these files; without any, small programs, large ones, and mistakes that must be found"""
import os, re, subprocess, sys, tempfile

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '../..')
POLL = re.compile(r'\b(NO_INTERRUPT|SPACE_FOR|POLL\w*|STACK_LEFT|HEAP_LEFT)\b')
LABEL = re.compile(r'\s*(\w+):(?!:)')
GOTO = re.compile(r'\bgoto (\w+);')


def allocating():
    """The macros of vm.h that move hp, or use one that does."""
    text = open(os.path.join(ROOT, 'runtime/c/vm.h')).read().replace('\\\n', ' ')
    macros = dict(re.findall(r'^#\s*define (\w+)\([^)]*\)(.*)$', text, re.M))
    found = {m for m, b in macros.items() if re.search(r'\bhp\s*(\+=|=[^=])', b)}
    while True:
        more = {m for m, b in macros.items() if m not in found and re.search(r'\b(' + '|'.join(found) + r')\(', b)}
        if not more: return found
        found |= more


SPACE = re.compile(r'\b(' + '|'.join(sorted(allocating())) + r')\(')


def functions(text):
    """(name, lines) of each; ours start in the first column and end with a } there."""
    name, lines = None, []
    for line in text.split('\n'):
        if name is None:
            m = re.match(r'(?:SEGMENT\((\w+)\)|[a-z][\w ]*?\b(\w+)\(.*\)) \{$', line)
            if m: name, lines = m[1] or m[2], []
        elif line.startswith('}'):
            yield name, lines
            name = None
        else: lines.append(line)


def check(text):
    """(mistakes, functions, labels)"""
    wrong, count, labels = [], 0, 0
    for name, lines in functions(text):
        if name.startswith('p_'): continue       # low-level procedures (docs/LOWLEVEL.md) cannot be interrupted, and are not meant to be
        count += 1
        free = {}                              # label -> labels that can be reached from it without a test
        here, blocks = set(), []               # the labels from which one gets here without a test; those before each open block, and its kind
        for line in lines:
            s = line.strip()
            m = LABEL.match(line)
            if m and m[1] != 'default' and not s.startswith('case '):
                for l in here: free[l].add(m[1])
                here = {m[1]}
                free.setdefault(m[1], set())
                labels += 1
                s = s[len(m[1]) + 1:].strip()
            if s.startswith('}'):
                if not blocks:
                    wrong.append(f'{name}: blocks that this test does not understand')
                    break
                kind, before = blocks.pop()
                if s.endswith('{'):            # } else {   or   } else if (...) {
                    if s != '} else {': wrong.append(f'{name}: this test does not know: {s}')
                    blocks.append(('else', here))
                    here = set(before)
                elif kind != 'block': here = here | before     # the block may have been skipped, or it is the other way of an else
                continue
            tested = POLL.search(s)
            for g in GOTO.finditer(s):
                if not (tested and tested.start() < g.start()):
                    for l in here: free[l].add(g[1])
            if tested and re.match(r'if \(!|POLL', s): here = set()
            if s.endswith('{'): blocks.append(('block' if s == '{' else 'if', set(here)))
            elif re.match(r'(goto|return|RETURN\w*|JUMP\w*|TAIL\w*)\b', s): here = set()
        if blocks: wrong.append(f'{name}: blocks that this test does not understand')
        state = {}
        def visit(l):
            state[l] = 1
            for n in sorted(free.get(l, ())):
                if state.get(n) == 1: wrong.append(f'{name}: no test on a way from {n} back to it')
                elif n not in state: visit(n)
            state[l] = 2
        for l in free:
            if l not in state: visit(l)
        rounds = [i for i, line in enumerate(lines) if re.match(r'\s*\w+_\d+_[234]:;$', line)]
        for i in rounds:
            loop = re.match(r'\s*(\w+_\d+)_[234]:;$', lines[i])[1]
            start = i
            while start and not re.match(rf'\s*{loop}(_entered)?:', lines[start]): start -= 1
            if SPACE.search('\n'.join(lines[start:i])): wrong.append(f'{name}: space is taken in a round that is repeated')
    return wrong, count, labels


def compiled(source, directory, *options):
    path = os.path.join(directory, 'p.scm')
    open(path, 'w').write(source)
    subprocess.run([f'{ROOT}/bin/tower', *options, '-c', path, '-o', path + '.c'], check=True, capture_output=True)
    return open(path + '.c').read()


def body(text, name):
    return next('\n'.join(lines) for n, lines in functions(text) if re.search(name + r'_\d+$', n))


def main():
    sys.setrecursionlimit(100000)
    if sys.argv[1:]:
        failed = 0
        for f in sys.argv[1:]:
            wrong, count, labels = check(open(f).read())
            print(f, count, 'functions,', labels, 'labels,', len(wrong), 'mistakes', *wrong[:10], sep='\n  ' if wrong else ' ')
            failed += len(wrong)
        sys.exit(failed > 0)
    failures = []
    def expect(what, ok):
        if not ok: failures.append(what)
    with tempfile.TemporaryDirectory() as d:
        tiny = compiled('(define (find-it x l) (let loop ((l l)) (if (pair? l) (if (eq? (car l) x) l (loop (cdr l))) #f)))\n'
                        "(define (copy-it l) (let loop ((l l) (r '())) (if (pair? l) (loop (cdr l) (cons (car l) r)) r)))\n"
                        '(define (fill-it v x) (let ((n (vector-length v))) (do ((i 0 (+ i 1))) ((>= i n) v) (vector-set! v i x))))\n'
                        "(define (hidden f) (vector-ref (vector f (command-line)) 0))         ; places.scm does not know what vectors hold\n"
                        "(set! find-it (hidden find-it)) (set! copy-it (hidden copy-it)) (set! fill-it (hidden fill-it))\n"
                        "(print (find-it 2 '(1 2)) (copy-it '(1 2)) (fill-it (make-vector 2 0) 1))\n", d, '--core')
        find, copy, fill = body(tiny, 'find_it'), body(tiny, 'copy_it'), body(tiny, 'fill_it')
        expect('a tiny loop has four rounds for a test', len(re.findall(r'_[234]:;', find)) == 3 and find.count('NO_INTERRUPT') == 1 and 'FAST_ROUNDS' not in find)
        expect('one that allocates has one, and asks for its space', not re.findall(r'_[234]:;', copy) and copy.count('SPACE_FOR') == 1)
        expect('counted rounds stop to ask', 'rounds == FAST_ROUNDS' in fill)
        wrong, *_ = check(tiny)
        failures += wrong
        # Mistakes that must be found
        without = tiny.replace(find, find.replace('NO_INTERRUPT', '1'))
        expect('a loop without a test is found', check(without)[0])
        one_arm = tiny.replace(find, find.replace('if (!NO_INTERRUPT) {', 'if (x_1 == NIL) {\n        if (!NO_INTERRUPT) {\n        }', 1))
        expect('a test on one of two ways is not enough', one_arm != tiny and check(one_arm)[0])
        greedy = tiny.replace(find, re.sub(r'(loop_1_entered:\n    \{)', r'\1\n CONS(x_, NIL, NIL);', find, count=1))
        expect('the macros that allocate are known', SPACE.search('CONS(') and SPACE.search('OBJECT(') and not SPACE.search('MAKE_CHAR('))
        expect('space taken in repeated rounds is found', greedy != tiny and check(greedy)[0])
    total = [0, 0]
    for f in ('build/stage1.c', 'build/tower-r7rs.c'):
        if os.path.exists(f'{ROOT}/{f}'):
            wrong, count, labels = check(open(f'{ROOT}/{f}').read())
            failures += [f'{f}: {w}' for w in wrong[:10]]
            total = [total[0] + count, total[1] + labels]
    for f in failures: print('FAILED: polls,', f)
    print(f'polls: {total[0]} functions, {total[1]} labels, {len(failures)} failures')
    sys.exit(len(failures) > 0)


main()
