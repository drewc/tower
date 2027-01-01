#!/usr/bin/env python3
"""Differential fuzzer for the compiler: random programs, compiled and run by the seed.

    fuzz.py [--first N] [--count N] [--batch N] [--jobs N] [--modes plain,gc,asan]
            [--build DIR] [--no-reduce] [--records] [--direct] [--arithmetic] [--control] [--against ...]
    fuzz.py --show N            print case N as a program
    fuzz.py --specialized ...   the same with the body of the test inside of (specialized ...);
                                --no-callcc: leave out programs that use call/cc, for then
                                the partial evaluator dares more

--direct: other programs, for direct functions, see direct.py.
--records: others about fields, parameters and globals that have one type, or almost, see records.py.
--arithmetic: others for the modes of R7RS and of exact numbers, see arithmetic.py.
--control: others for the modes of R7RS, see control.py.
--against evaluator, or a directory with another version of the system, built: compare R7RS programs with that instead
of Gambit. The directory's bin/tower compiles them with the same options.
R7RS programs, see r7rs.py, are compared with Gambit (or if there is no gsi, with the
evaluator, or for r7rs-eval with tower run): r7rs compiles them with the options of gc, r7rs-plain with -O1, r7rs-run
uses tower run, and r7rs-eval the evaluator, through the REPL: no C compiler here either.
exact and exact-run are core programs with (exact-numbers); the same as R7RS programs are run by Gambit.

Case N always is the same program. As the C compiler is the slow part, a batch
of cases makes one program, in which each case prints "test N" and its outcome.
When outcomes differ, the case is reduced (parts are removed for as long as the
difference stays) and written to DIR/failure-N.scm.

Modes: plain is -O1; gc is -O0, for speed, and has tiny blocks, hence many collections, and checks the
whole heap around each one; asan has the sanitizers of GCC, also with tiny blocks.
In the REPL: module loads the definitions and compiles them with ,compile;
module-gc does it in a REPL that itself is compiled with the options of gc; eval
only loads them, so that the evaluator runs them. No C compiler: many more cases.
residual, with --specialized: the evaluator runs what the partial evaluator has left.
wasm, wasm-stops-n, r7rs-wasm, r7rs-wasm-stops: compiled to WebAssembly, in node.
Divided over several files, see modules.py: whole compiles them at once, separate
with tower -s and the options of gc, run with tower run.
"""
import argparse, os, re, shutil, sys, threading
from concurrent.futures import ThreadPoolExecutor

from arithmetic import ArithmeticGenerator, as_ours
from control import ControlGenerator
from direct import DirectGenerator
from records import RecordGenerator
from generate import Generator, size, text
from limited import run, stop_all_on_signals
from modules import defined, names, translate, write_modules
from r7rs import ExactGenerator, R7RSGenerator
os.environ['TOWER_LANGUAGE'] = 'core'      # of files without imports

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
MODES = {'plain': '', 'gc': '-DCHECK_HEAP -DBLOCK_BYTES=32768',
         'asan': '-g -fsanitize=address,undefined -DBLOCK_BYTES=32768'}
# In these, direct functions stop at each place where they can, now and then: see STOP_EVERY in runtime/c/vm.h.
MODES |= {f'stops-{n}': MODES['gc'] + f' -DSTOP_EVERY={n}' for n in (1, 2, 3, 7, 31)} | {'r7rs-stops': MODES['gc'] + ' -DSTOP_EVERY=5'}
# In blocks of 32768 bytes direct functions with doubles never run: they want space for boxes, too (TRY_DIRECT_BOXING).
MODES |= {'wide': '-DCHECK_HEAP -DBLOCK_BYTES=131072'}
MODES |= {f'wide-stops-{n}': MODES['wide'] + f' -DSTOP_EVERY={n}' for n in (1, 2, 3, 7, 31)}
# WebAssembly, in node; wasm-stops-n: the same stops there.
MODES |= {'wasm': '', 'r7rs-wasm': '', 'r7rs-wasm-stops': ''} | {f'wasm-stops-{n}': '' for n in (1, 2, 3, 7, 31)}
MODES |= {'whole': '', 'separate': MODES['gc'], 'run': ''}
FILE_MODES = ('whole', 'separate', 'run')
MODES |= {'r7rs': MODES['gc'], 'r7rs-plain': '', 'r7rs-run': '', 'r7rs-eval': '', 'r7rs-separate': MODES['gc'], 'r7rs-asan': MODES['asan']}
R7RS_MODES = ('r7rs', 'r7rs-plain', 'r7rs-run', 'r7rs-eval', 'r7rs-separate', 'r7rs-asan', 'r7rs-stops', 'r7rs-wasm', 'r7rs-wasm-stops')
ARCHIVE_MODES = ('separate', 'r7rs-separate', 'r7rs-asan')      # without --whole, the library compiled only once
MODES |= {'exact': MODES['gc'], 'exact-run': ''}
EXACT_MODES = ('exact', 'exact-run')
RUN_MODES = ('run', 'r7rs-run', 'exact-run')
GAMBIT = shutil.which('gsi')
REPL_MODES = ('module', 'module-gc', 'eval')
NOT_COMPILED = REPL_MODES + RUN_MODES + ('residual', 'r7rs-eval')     # not by us, before they run
TIMEOUT = 60
# Megabytes for each process that we start, with its children. A compiled program gives up
# when 3/8 of its limit (TOWER_MEMORY) are alive: it must be able to keep what the seed can.
MEMORY, COMPILED_MEMORY, COMPILER_MEMORY = 300, 900, 1500
HEADER = f'(include "{ROOT}/lib/all.scm")\n(include "{HERE}/prelude.scm")\n'

THREADS = '(import (tower threads) '


def without_threads(source):
    return source.replace(THREADS, '(import ', 1).replace('\n\n', '\n(define (spawn f) (f))\n(define (thread-join x) x)\n', 1)


# The seed has no threads, hence not this either.
SEED_ONLY = '''(define (%record-cas! r i old new)
  (if (eq? (%record-ref r i) old) (begin (%record-set! r i new) #t) #f))
'''

def program(cases, run=True, mode='', control=False):
    """cases: pairs (number, forms)."""
    header, r7rs = HEADER, mode in R7RS_MODES
    if r7rs:
        read = lambda name: open(f'{HERE}/{name}.scm').read()
        header = read('prelude-r7rs') + '(newline)\n'
        if control:
            header = header.replace('(import ', THREADS, 1) + read('prelude-control')
    elif mode in EXACT_MODES:
        header = f'(exact-numbers)\n(include "{ROOT}/lib/all.scm")\n(include "{HERE}/prelude-exact.scm")\n'
    return header + ''.join(
        '\n' + ''.join(text(form, number) + '\n' for form in forms)
        + (f'(run-test {number} test.{number})\n' if run else '')
        for number, forms in cases) + ('(display "the end\\n")\n' if r7rs else '')


def case(number, mode, options):
    """The program with this number; None if it is not wanted."""
    generator = R7RSGenerator if mode in R7RS_MODES else ExactGenerator if mode in EXACT_MODES else DirectGenerator if options.direct else RecordGenerator if options.records else Generator
    if options.control:
        generator = ControlGenerator
    forms = (ArithmeticGenerator(number, mode in EXACT_MODES) if options.arithmetic else generator(number)).case()
    if options.no_callcc and re.search(r'call/cc|\(generator ', ' '.join(text(f, number) for f in forms)):
        return None
    if options.specialized and mode not in R7RS_MODES:
        name, header, *body = forms[-1]
        forms[-1] = [name, header, ['specialized', ['let', [], *body]]]
    return forms


class Broken(Exception):
    """No outcome at all: the program does not compile, or it does not start."""


def outcomes(command, timeout=TIMEOUT, memory=MEMORY, input=None, flags='', r7rs=False):
    """Run a program to its end, starting again after each case that kills it, or that
    has to be stopped. {number: outcome}. input: from the first case to run, what it reads.
    A program knows the first case from its argument, or in R7RS from FIRST_TEST."""
    results, start, slow = {}, 0, 0
    env = {**os.environ, 'TOWER_MEMORY': str(memory), 'CFLAGS': '-O1 ' + flags, 'JOBS': '1', 'ASAN_OPTIONS': 'detect_leaks=0', 'UBSAN_OPTIONS': 'halt_on_error=1'}
    while True:
        status, out, err = run(command + ([] if input or r7rs else [str(start)]), timeout, memory, input(start) if input else b'', {**env, 'FIRST_TEST': str(start)})
        ended = out.find(b'\nthe end\n')          # only in the REPL, which says more after it
        parts = re.split(rb'^test (\d+)\n', out if ended < 0 else out[:ended + 1], flags=re.M)
        for number, outcome in zip(parts[1::2], parts[2::2]):
            results[int(number)] = outcome.decode('utf-8', 'replace')
        if status == 0:
            return results
        if len(parts) < 3:                      # nothing ran: a problem of the whole program
            raise Broken(f'status {status}: ' + (err or out).decode('utf-8', 'replace')[-2000:])
        last = int(parts[-2])
        results[last] = 'STOPPED: ' + status if isinstance(status, str) else \
            f'DIED, status {status}: ' + err.decode('utf-8', 'replace')[:1500]
        start = last + 1
        slow += status == 'timeout'
        if slow > 3:
            return results


def without_bars(outcome):
    """R7RS (6.13.3) wants bars around symbols that are not all ASCII; Gambit writes them only where the reader needs them."""
    return re.sub(r'\|([^|\s]*[^\x00-\x7f|\s][^|\s]*)\|', r'\1', outcome)


def kind_of_problem(message):
    """The first line of a message of the compiler, without names and numbers."""
    lines = [l for l in message.split('\n') if 'rror' in l] or [message]
    return re.sub(r'\S*\d\S*|\(proc .*|%main', '', lines[0][lines[0].index('rror') if 'rror' in lines[0] else 0:])


class Fuzzer:
    def __init__(self, options):
        self.options = options
        self.lock = threading.Lock()
        self.dir = os.path.abspath(options.build)
        os.makedirs(self.dir, exist_ok=True)

    def program(self, cases, **more):
        return program(cases, control=self.options.control, **more)

    def compile(self, source, binary, mode, root=ROOT):
        env = {**os.environ, 'CFLAGS': MODES[mode], 'OPT': '-O1' if mode in ('plain', 'asan', 'r7rs-asan') else '-O0', 'JOBS': '1'}
        if 'stops' in mode:                     # C reads the number from STOP_EVERY, when the program is compiled
            env['TOWER_STOPS'] = mode.split('-')[-1] if mode.startswith('wasm') else '5'
        options = ['--wasm'] if 'wasm' in mode else [] if mode in ARCHIVE_MODES else ['--whole']
        status, out, err = run([root + '/bin/tower', *options, source, '-o', binary], 900, COMPILER_MEMORY, env=env)
        errors = [l for l in (out + err).decode('utf-8', 'replace').split('\n') if not l.startswith('warning: ')]
        if isinstance(status, str):
            errors.append('error: compilation stopped: ' + status)
        return None if status == 0 else '\n'.join(errors)[-2000:]

    def checked_system(self):
        """The compiler, with its REPL, compiled with the options of mode gc."""
        path, source = self.dir + '/tower-compiler-gc', ROOT + '/build/stage2.c'
        with self.lock:
            if not os.path.exists(path) or os.path.getmtime(path) < os.path.getmtime(ROOT + '/build/tower-compiler'):
                env = {**os.environ, 'CFLAGS': MODES['gc'], 'OPT': '-O1', 'JOBS': str(self.options.jobs), 'LDFLAGS': '-rdynamic'}
                status, _, err = run([ROOT + '/bin/tower', source, '-o', path], 900, 2 * COMPILER_MEMORY, env=env)
                if status != 0:
                    raise Broken(f'the checked compiler: {status}: ' + err.decode('utf-8', 'replace')[-2000:])
        return path

    def evaluator(self):
        """Specializes a program and evaluates the rest: tests/specialize/evaluate.scm."""
        path = self.dir + '/evaluate'
        sources = [ROOT + '/src/specialize.scm', ROOT + '/src/expand.scm', ROOT + '/src/optimize.scm', ROOT + '/tests/specialize/evaluate.scm']
        with self.lock:
            if not os.path.exists(path) or os.path.getmtime(path) < max(map(os.path.getmtime, sources)):
                env = {**os.environ, 'OPT': '-O1', 'JOBS': str(self.options.jobs)}
                status, _, err = run([ROOT + '/bin/tower', sources[-1], '-o', path], 900, 2 * COMPILER_MEMORY, env=env)
                if status != 0:
                    raise SystemExit(f'the evaluator: {status}: ' + err.decode('utf-8', 'replace')[-2000:])
        return path

    def in_repl(self, cases, path, mode, timeout):
        """The outcomes of the cases when their definitions are loaded into the REPL."""
        with open(path + '-definitions.scm', 'w') as f:
            f.write(self.program(cases, run=False))
        def input(start):
            with open(path + '-run.scm', 'w') as f:
                f.write(f'(set! first-test {start})\n(newline)\n'
                        + ''.join(f'(run-test {n} test.{n})\n' for n, _ in cases) + '(display "the end\\n")\n')
            return (f',load "{path}-definitions.scm"\n' + (',compile\n' if mode != 'eval' else '')
                    + f',load "{path}-run.scm"\n').encode()
        system, flags = ROOT + '/build/tower-compiler', ''
        if mode == 'module-gc':
            system, flags = self.checked_system(), MODES['gc']
        return outcomes([system, '--library', ROOT + '/lib/', '--repl'], timeout, COMPILER_MEMORY, input, flags)

    def r7rs_eval(self, path, timeout):
        command = [ROOT + '/build/tower-r7rs', '--library', ROOT + '/lib/', '--repl']
        return outcomes(command, timeout, COMPILER_MEMORY, lambda start: f',load "{path}.scm"\n'.encode())

    def differences(self, cases, name, mode, timeout=None):
        """[(number, seed's outcome, compiled outcome)], or raises Broken."""
        path = f'{self.dir}/{name}'
        with open(path + '.scm', 'w') as f:
            f.write(self.program(cases, mode=mode))
        source, table = write_modules(cases, path + '-files') if mode in FILE_MODES else (path + '.scm', {})
        if mode not in NOT_COMPILED:
            problem = self.compile(source, path, mode)
            if problem is not None:
                raise Broken(problem)
        timeout = timeout or self.options.timeout
        numbered = mode in R7RS_MODES + EXACT_MODES
        if self.options.control and GAMBIT:
            with open(path + '-r7rs.scm', 'w') as f:
                f.write(without_threads(self.program(cases, mode=mode)))
        if mode in EXACT_MODES or self.options.arithmetic and GAMBIT:
            with open(path + '-r7rs.scm', 'w') as f:
                f.write(as_ours(self.program(cases, mode='r7rs')) if self.options.arithmetic and GAMBIT else self.program(cases, mode='r7rs'))
            expected = outcomes([GAMBIT, '-:r7rs', path + '-r7rs.scm'], timeout, r7rs=True) if GAMBIT else self.r7rs_eval(path + '-r7rs', timeout)
        elif mode in R7RS_MODES:
            if self.options.against == 'evaluator':
                expected = self.r7rs_eval(path, timeout)
            elif self.options.against:
                problem = self.compile(source, path + '-other', mode, os.path.abspath(self.options.against))
                if problem is not None:
                    raise Broken('the other version: ' + problem)
                expected = outcomes([path + '-other'], 2 * timeout, COMPILED_MEMORY, r7rs=True)
                os.remove(path + '-other')
            elif GAMBIT:
                expected = outcomes([GAMBIT, '-:r7rs', path + ('-r7rs.scm' if self.options.arithmetic or self.options.control else '.scm')], timeout, r7rs=True)
            elif mode != 'r7rs-eval':
                expected = self.r7rs_eval(path, timeout)
            else:
                expected = outcomes([ROOT + '/bin/tower', 'run', path + '.scm'], 15 * timeout, COMPILER_MEMORY, flags='-O0', r7rs=True)
        else:
            with open(path + '.seed.scm', 'w') as f:
                f.write((SEED_ONLY if self.options.records else '') + self.program(cases, mode=mode))
            expected = outcomes([ROOT + '/build/seed', path + '.seed.scm'], timeout)
        if mode == 'r7rs-eval':
            got = self.r7rs_eval(path, timeout)
        elif mode == 'residual':
            got = outcomes([self.evaluator(), ROOT + '/lib/', path + '.scm'], 2 * timeout, COMPILER_MEMORY)
        elif mode in REPL_MODES:
            got = self.in_repl(cases, path, mode, 3 * timeout)
        elif mode in RUN_MODES:                 # with compilation; -O0 wins over -O1
            got = outcomes([ROOT + '/bin/tower', 'run', source], 15 * timeout, COMPILER_MEMORY, flags='-O0', r7rs=numbered)
        elif 'wasm' in mode:
            got = outcomes(['node', ROOT + '/runtime/wasm/tower.js', path], 2 * timeout, COMPILED_MEMORY, r7rs=numbered)
        else:
            got = outcomes([path], 2 * timeout, COMPILED_MEMORY, r7rs=numbered)
        different, self.skipped = [], 0
        for number, _ in cases:
            a, b = expected.get(number), translate(got.get(number, 'MISSING'), table)
            if a is None or a.startswith('STOPPED') or 'out of memory' in a:
                continue                        # too big a program
            if numbered and GAMBIT and not self.options.against and a.startswith('DIED, status -'):
                continue                        # by a signal: Gambit does this now and then when it ends
            if '#<procedure> got ' in a:        # the seed does not know the names and parameters of primitives
                b = re.sub(r'#<procedure \S+( [^>]*)?> takes [^"]*?, got ', '#<procedure> got ', b)
            if numbered:
                a, b = without_bars(a), without_bars(b)
            if a != b or '\nMACRO ' in '\n' + b:   # by hand and by the macro, see macros.py
                different.append((number, a, b))
        for suffix in ['', '.c', '.scm', '.seed.scm', '-definitions.scm', '-run.scm', '-r7rs.scm']:
            if os.path.exists(path + suffix) and not different:
                os.remove(path + suffix)
        if not different:
            shutil.rmtree(path + '-files', ignore_errors=True)
        return different

    def batch(self, first, count, mode):
        cases = [(n, c) for n in range(first, first + count) if (c := case(n, mode, self.options)) is not None]
        if not cases:
            return []
        name = f'batch-{first}-{mode}'
        try:
            return [(n, mode, a, b) for n, a, b in self.differences(cases, name, mode)]
        except Broken as e:
            if count == 1:
                return [(first, mode, 'a program', 'DOES NOT COMPILE: ' + str(e))]
            half = count // 2
            return self.batch(first, half, mode) + self.batch(first + half, count - half, mode)

    # ---- Reduction

    def reduce(self, number, mode, problem=None):
        """The smallest forms found that still give a difference (or, when compiling, the
        same problem). Each step tries many candidates at once, as cases of one program."""
        best = case(number, mode, self.options)
        for step in range(60):
            candidates = sorted(smaller(best), key=size)
            if mode in FILE_MODES + ('residual',):    # an unbound variable would be called by another name
                candidates = [c for c in candidates if set().union(*map(names, c)) <= set(map(defined, c))]
            seen, unique = set(), []
            for c in candidates:
                key = repr(c)
                if key not in seen:
                    seen.add(key)
                    unique.append(c)
            found = None
            for i in range(0, len(unique), 150):
                find = self.first_rejected if problem and mode not in NOT_COMPILED else self.first_different
                found = find(unique[i:i + 150], f'reduce-{number}-{mode}', mode, *([problem] if find == self.first_rejected else []))
                if found:
                    break
            if not found:
                break
            best = found
        return best

    def first_different(self, candidates, name, mode):
        cases = list(enumerate(candidates))
        try:
            bad = {n for n, _, _ in self.differences(cases, name, mode, 10)}
            return next((c for n, c in cases if n in bad), None)
        except Broken:                          # some candidate does not compile
            if len(candidates) == 1:
                return None
            half = len(candidates) // 2
            return (self.first_different(candidates[:half], name, mode)
                    or self.first_different(candidates[half:], name, mode))

    def first_rejected(self, candidates, name, mode, problem):
        for c in candidates:
            path = f'{self.dir}/{name}.scm'
            with open(path, 'w') as f:
                f.write(self.program([(0, c)], mode=mode))
            source = write_modules([(0, c)], path + '-files')[0] if mode in FILE_MODES else path
            only_c = ['-s'] if mode == 'separate' else ['-c']
            status, out, err = run([ROOT + '/bin/tower', *only_c, source, '-o', path + '.c'], 60, COMPILER_MEMORY, env={**os.environ, 'OPT': '-O0'})
            if status and kind_of_problem((out + err).decode('utf-8', 'replace')) == problem:
                return c


# ---- Smaller programs -----------------------------------------------------------------

def subexpressions(form):
    """Paths to the places in a form that hold expressions."""
    if isinstance(form, str) or not form:
        return []
    head = form[0]
    if head in ('quote', 'quasiquote', 'cond-expand', 'syntax-rules', 'let-syntax', 'letrec-syntax'):
        return []                               # (the two versions of a macro use must stay the same)
    if head == 'lambda':
        return [(i,) for i in range(2, len(form))]
    if head == 'define':
        return [(i,) for i in range(2, len(form))]
    if head == 'set!':
        return [(2,)]
    if head in ('let', 'let*', 'letrec', 'parameterize'):
        at = 2 if isinstance(form[1], str) else 1
        return [(at, i, 1) for i in range(len(form[at]))] + [(i,) for i in range(at + 1, len(form))]
    if head == 'cond':
        return [(i, j) for i in range(1, len(form)) for j in range(len(form[i])) if form[i][j] not in ('else', '=>')]
    if head == 'guard':
        return [(1, i, j) for i in range(1, len(form[1])) for j in range(len(form[1][i])) if form[1][i][j] not in ('else', '=>')] + [(i,) for i in range(2, len(form))]
    if head in ('let-values', 'let*-values'):
        return [(1, i, 1) for i in range(len(form[1]))] + [(i,) for i in range(2, len(form))]
    if head in ('case', 'match'):
        return [(1,)] + [(i, j) for i in range(2, len(form)) for j in range(1, len(form[i]))
                         if not (isinstance(form[i][j], list) and form[i][j][:1] == ['when'] and j == 1)]
    return [(i,) for i in range(0 if isinstance(head, list) else 1, len(form))]


def get(form, path):
    for i in path:
        form = form[i]
    return form


def put(form, path, new):
    if not path:
        return new
    copy = list(form)
    copy[path[0]] = put(form[path[0]], path[1:], new)
    return copy


def all_paths(form):
    for p in subexpressions(form):
        yield p
        for q in all_paths(get(form, p)):
            yield p + q


def without_one(form):
    """The form with one of its parts deleted, where that leaves a valid form."""
    if isinstance(form, str) or not form or form[0] in ('quote', 'quasiquote', 'cond-expand'):
        return
    head = form[0]
    def drop(i):
        return form[:i] + form[i + 1:]
    if head in ('let', 'let*', 'letrec', 'parameterize'):
        at = 2 if isinstance(form[1], str) else 1
        if at == 1:
            for i in range(len(form[1])):
                yield put(form, (1,), form[1][:i] + form[1][i + 1:])
        else:                                   # a named let: the calls lose an argument too
            for i in range(len(form[2])):
                yield drop_argument(put(form, (2,), form[2][:i] + form[2][i + 1:]), form[1], i)
        first = at + 1
    elif head in ('lambda', 'define'):
        first = 2
    elif head == 'begin':
        first = 1
    elif head in ('cond', 'and', 'or', 'list', 'vector', 'string-append', '+', '*'):
        for i in range(1, len(form)):
            if len(form) > 2:
                yield drop(i)
        return
    elif head in ('case', 'match'):
        for i in range(2, len(form) - 1):
            yield drop(i)
        return
    else:
        return
    for i in range(first, len(form) - 1):
        yield drop(i)


def drop_argument(form, f, i):
    if isinstance(form, str) or form[:1] == ['quote']:
        return form
    form = [drop_argument(x, f, i) for x in form]
    return form[:i + 1] + form[i + 2:] if form[:1] == [f] and len(form) > i + 1 else form


def smaller(case):
    for i in range(len(case) - 1):              # a whole definition
        yield case[:i] + case[i + 1:]
    for i, form in enumerate(case):
        for path in [()] + list(all_paths(form)):
            here = get(form, path)
            for new in without_one(here):
                yield case[:i] + [put(form, path, new)] + case[i + 1:]
            if path and isinstance(here, list) and here:
                below = [get(here, p) for p in subexpressions(here)] if isinstance(here[0], str) and here[0] != 'define' else []
                for new in below + ['0', '#f', ['quote', []]]:
                    if size(new) < size(here):
                        yield case[:i] + [put(form, path, new)] + case[i + 1:]


# ---- Main ---------------------------------------------------------------------------------

def main():
    p = argparse.ArgumentParser()
    p.add_argument('--first', type=int, default=0)
    p.add_argument('--count', type=int, default=400)
    p.add_argument('--timeout', type=int, default=TIMEOUT, help='for a batch run by the seed, in seconds')
    p.add_argument('--batch', type=int, default=50)
    p.add_argument('--jobs', type=int, default=3)
    p.add_argument('--modes', default='plain,gc')
    p.add_argument('--build', default=ROOT + '/build/fuzz-compiler')
    p.add_argument('--no-reduce', action='store_true')
    p.add_argument('--show', type=int)
    p.add_argument('--specialized', action='store_true')
    p.add_argument('--no-callcc', action='store_true')
    p.add_argument('--direct', action='store_true')
    p.add_argument('--records', action='store_true')
    p.add_argument('--arithmetic', action='store_true')
    p.add_argument('--control', action='store_true')
    p.add_argument('--against')
    options = p.parse_args()
    if options.show is not None:
        mode = options.modes.split(',')[0]
        print(program([(options.show, case(options.show, mode, options))], mode=mode, control=options.control))
        return 0

    if options.no_callcc:                       # nor in what the programs use
        global HEADER
        with open(HERE + '/prelude.scm') as f:
            prelude = re.sub(r'\n;; A procedure that returns, one at a time.*?(?=\n;; ----)', '', f.read(), flags=re.S)
        HEADER = f'(include "{ROOT}/lib/all.scm")\n' + prelude

    stop_all_on_signals()
    fuzzer = Fuzzer(options)
    work = [(first, min(options.batch, options.first + options.count - first), mode)
            for first in range(options.first, options.first + options.count, options.batch)
            for mode in options.modes.split(',')]
    failures = {}
    with ThreadPoolExecutor(options.jobs) as pool:
        for found in pool.map(lambda w: fuzzer.batch(*w), work):
            for number, mode, a, b in found:
                if number not in failures:
                    failures[number] = (mode, a, b)
                    print(f'case {number} ({mode})\n  expected: {a[:300]!r}\n  compiled: {b[:300]!r}', flush=True)

        def reduce(item):
            number, (mode, a, b) = item
            forms = case(number, mode, options) if options.no_reduce else \
                fuzzer.reduce(number, mode, kind_of_problem(b) if 'NOT COMPILE' in b else None)
            path = f'{fuzzer.dir}/failure-{number}.scm'
            with open(path, 'w') as f:
                f.write(fuzzer.program([(number, forms)], mode=mode))
            if mode in FILE_MODES:
                write_modules([(number, forms)], f'{fuzzer.dir}/failure-{number}-files')
            return path, forms, number
        for path, forms, number in pool.map(reduce, list(failures.items())[:12]):
            print(f'\n{path}:\n' + '\n'.join(text(form, number) for form in forms), flush=True)
    print(f'compiler fuzzer: cases {options.first} to {options.first + options.count - 1}, '
          f'modes {options.modes}: {len(failures)} differences')
    return 1 if failures else 0


if __name__ == '__main__':
    sys.exit(main())
