#!/usr/bin/env python3
"""Compile and run the programs of this directory with Tower, Gambit and Chez Scheme.

    bench/real/run.py [name ...]
        --system S,S    of tower, tower-whole (with --whole), gambit, chez, count (Tower with tools/count-blocks: millions of
                        instructions, of the program with the library and of the runtime in C); default tower.
                        count-whole: that with --whole, to measure what src/kinds.scm does
                        generational, count-generational: the same with the other garbage collector, docs/GENERATIONS.md
        --runs N        the least CPU time of so many runs, by turns with the other systems (1)
        --small         small inputs: a test, not a measurement. The systems are compared with each other, not with expected/
        --compare       at the end one table: seconds without the start, our ratio to the faster of the others, memory
        --keep          leave what was built in build/real

Every run must print what is in expected/NAME.txt; exit status 1 if one does not. The time of an empty program is measured, too,
and subtracted in the table of --compare. For Gambit support/gambit.scm and support/lists.scm take the place of the imports;
for Chez there are libraries in support/chez. GSC is Gambit's compiler; CHEZ and SCHEMEHEAPDIRS as Chez needs them.
"""
import argparse, os, re, resource, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
SUPPORT = HERE + '/support'
GSC = os.environ.get('GSC', '/usr/local/Gambit/current/bin/gsc')
CHEZ = [os.environ.get('CHEZ', 'chez'), '--libdirs', SUPPORT + '/chez:' + SUPPORT]


# How --small calls the programs: what the last lines become.
SMALL = {'diff': [('20000 50', '400 50'), ('10000 10', '200 10'), ('5000 3', '100 3'), ('300 1)', '20 1)')],
         'events': [('(simulate 80000 doctors)', '(simulate 500 doctors)')],
         'infer': [('(main 1500 150000)', '(main 3 500)')], 'json': [('(main 3000 6)', '(main 60 4)')],
         'kdtree': [('(main 20000 2 3000)', '(main 400 2 30)'), ('(main 12000 3 2500)', '(main 400 3 30)')],
         'markdown': [('(main 1500 6)', '(main 30 2)')],
         'minilang': [('(main 6)', '(main 1)'), ('(fib 23)', '(fib 12)'), ('(< k 150)', '(< k 5)'), ('(sieve 12000)', '(sieve 300)'),
                      ('(< i 4000)', '(< i 60)')],
         'pratt': [('(main 250)', '(main 4)')], 'query': [('(main 60 14)', '(main 3 2)')],
         'rsa': [("'(128 256 512 768 1024 1280)", "'(128 160)"), ('(random-prime 300)', '(random-prime 150)'), ('(expt 2 155)', '(expt 2 80)'),
                 ('(random-prime 32)', '(random-prime 16)'), ('(random-prime 40)', '(random-prime 18)')],
         'sheet': [('(main 2500 100)', '(main 40 5)')],
         'squeeze': [('(make-words 600) 1200000', '(make-words 100) 4000'), ('(make-noise 100000)', '(make-noise 1000)'),
                     ('(make-bytevector 20000 65)', '(make-bytevector 500 65)')]}


def read(path):
    with open(path, encoding='utf-8') as f:
        return f.read()


def run(command, dir, seconds, env={}):
    """(status, output, CPU seconds, peak memory in MB)"""
    def limits():
        resource.setrlimit(resource.RLIMIT_CPU, (seconds, seconds + 2))
        resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
        resource.setrlimit(resource.RLIMIT_FSIZE, (1 << 28, 1 << 28))
    with open(dir + '/printed', 'wb') as out:   # /usr/bin/time: the memory of Python, which starts it, does not count
        p = subprocess.Popen(['/usr/bin/time', '-q', '-f', '%M', '-o', dir + '/peak', *command], cwd=dir, stdin=subprocess.DEVNULL,
                             stdout=out, stderr=subprocess.STDOUT, preexec_fn=limits, env={**os.environ, 'TOWER_CORES': '1', **env})
        _, status, usage = os.wait4(p.pid, 0)
        p.returncode = 0
    with open(dir + '/printed', 'rb') as f:
        text = f.read(1 << 20).decode('utf-8', 'replace')
    return os.waitstatus_to_exitcode(status), text, usage.ru_utime + usage.ru_stime, int(read(dir + '/peak').split()[-1]) / 1024


def build(system, name, source):
    dir = f'{ROOT}/build/real/{system}-{name}'
    shutil.rmtree(dir, ignore_errors=True)
    os.makedirs(dir)
    if system == 'gambit':
        source = read(SUPPORT + '/gambit.scm') + read(SUPPORT + '/lists.scm') + re.sub(r'^\(import .*\)$', '', source, flags=re.M)
        command = [GSC, '-exe', '-o', name, name + '.scm']
    elif system == 'chez':
        source = re.sub(r'\(srfi (\d+)\)', r'(srfi :\1)', source)
        # The libraries are compiled into this directory; wpo: the whole program at once, as Gambit's (block)
        with open(dir + '/build.ss', 'w') as f:
            f.write('(optimize-level 2) (generate-wpo-files #t) (compile-imported-libraries #t)'
                    f'(library-directories (map (lambda (d) (cons d "lib")) (list "{SUPPORT}/chez" "{SUPPORT}")))'
                    f'(source-directories (list "." "{SUPPORT}"))'
                    f'(compile-program "{name}.scm" "{name}.so") (compile-whole-program "{name}.wpo" "{name}")')
        command = [CHEZ[0], '--script', 'build.ss']
    else:
        command = [ROOT + ('/tools/count-blocks' if system.startswith('count') else '/bin/tower')] + ['--whole'] * system.endswith('whole') \
            + ['-o', name, name + '.scm']
    with open(f'{dir}/{name}.scm', 'w', encoding='utf-8') as f:
        f.write(source)
    status, text, seconds, _ = run(command, dir, 900, {'TOWER_GC': 'generational' if system.endswith('generational') else 'copying'})
    row = {'system': system, 'name': name, 'dir': dir, 'build': seconds, 'result': 'right'}
    if status != 0 or not os.path.exists(f'{dir}/{name}'):
        row['result'] = 'NOT BUILT: ' + text[-1500:]
    return row


def run_once(row, expected):
    if row['result'] != 'right':
        return
    command = [CHEZ[0], '--program', row['name']] if row['system'] == 'chez' else ['./' + row['name']]
    status, text, seconds, memory = run(command, row['dir'], 120)
    counted = re.search(r'^program (\d+), runtime (\d+)\n\d+\n', text, re.M)
    if counted:
        row['program'], row['runtime'] = int(counted[1]) / 1e6, int(counted[2]) / 1e6
        text = text[:counted.start()]
    else:
        row['run'], row['memory'] = min(seconds, row.get('run', seconds)), memory
    if status != 0:
        row['result'] = f'FAILED ({status}): ' + text[-1500:]
    elif expected is None:
        row['result'] = 'right'
        row['unchecked'] = True
    elif text != expected:
        row['result'] = f'WRONG, see {row["dir"]}/printed'
    return text if status == 0 else None


def compare(table, systems):
    others = [s for s in systems if s != systems[0] and not s.startswith('count')]
    shown = [systems[0]] + others
    start = {s: table['start'][s].get('run', 0) for s in shown}
    print('\n| program |' + ''.join(f' {s} s |' for s in shown) + ' ratio |' + ''.join(f' {s} MB |' for s in shown))
    print('|---|' + '--:|' * (2 * len(shown) + 1))
    product, n = 1, 0
    for name, rows in table.items():
        times = {s: rows[s]['run'] - (start[s] if name != 'start' else 0) for s in shown if 'run' in rows[s]}
        best = min((times[s] for s in others if s in times), default=None)
        ratio = times[shown[0]] / best if best and shown[0] in times and name != 'start' else None
        if ratio:
            product, n = product * ratio, n + 1
        print(f'| {name} |' + ''.join(f' {times[s]:.2f} |' if s in times else ' - |' for s in shown)
              + (f' {ratio:.2f} |' if ratio else ' |') + ''.join(f' {rows[s]["memory"]:.0f} |' if s in times else ' - |' for s in shown))
    if n:
        print(f'\ngeometric mean of the {n} ratios: {product ** (1 / n):.2f}')


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('names', nargs='*')
    p.add_argument('--system', default='tower')
    p.add_argument('--runs', type=int, default=1)
    p.add_argument('--small', action='store_true')
    p.add_argument('--compare', action='store_true')
    p.add_argument('--keep', action='store_true')
    o = p.parse_args()
    systems = o.system.split(',')
    names = o.names or sorted(f[:-4] for f in os.listdir(HERE) if f.endswith('.scm'))
    table, wrong = {}, 0
    for name in ['start'] * o.compare + names:
        source, expected = '(import (scheme base))\n', ''
        if name != 'start':
            source, wanted = read(f'{HERE}/{name}.scm'), f'{HERE}/expected/{name}.txt'
            expected = read(wanted) if os.path.exists(wanted) else None
            if o.small:
                expected = None
                for large, small in SMALL[name]:
                    if source.count(large) != 1:
                        sys.exit(f'{name}: {large} is not there once')
                    source = source.replace(large, small)
        rows = [build(s, name, source) for s in systems]
        table[name] = {r['system']: r for r in rows}
        for i in range(o.runs):                 # by turns, so that all see the same machine
            for r in rows:
                if i == 0 or not r['system'].startswith('count'):
                    text = run_once(r, expected)
                    if o.small and text is not None:
                        expected = expected or text     # the first system's is compared with those that follow
        for r in rows:
            wrong += r['result'] != 'right'
            show = lambda key, form: format(r[key], form) if key in r else ' ' * int(form.split('.')[0])
            print(f'{name:10}{r["system"]:18} build {show("build", "6.1f")} s  run {show("run", "6.2f")} s {show("memory", "6.1f")} MB'
                  f'{show("program", "9.0f")}{show("runtime", "8.0f")}  {r["result"]}{", not compared" if "unchecked" in r else ""}', flush=True)
            if not o.keep and r['result'] == 'right':
                shutil.rmtree(r['dir'], ignore_errors=True)
    if o.compare:
        compare(table, systems)
    sys.exit(1 if wrong else 0)


if __name__ == '__main__':
    main()
