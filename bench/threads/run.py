#!/usr/bin/env python3
"""What threads cost, how late they are, and how the processors are shared: see README.md.

    bench/threads/run.py [-n runs] [-s system,...] [-m measurement,...] [-c processors,...] [-o table.json]

Systems: tower, gambit, go, tower-18 (Tower with SRFI 18), and any other directory with a tower: name=directory; if the name ends with 18, with SRFI 18. Of the runs, the median counts; for costs, the least.
"""
import argparse, json, os, resource, subprocess, sys, tempfile
here = os.path.dirname(os.path.abspath(__file__))
root = os.path.dirname(os.path.dirname(here))

# measurement -> on how many processors
COSTS = {'create': (1, 4), 'yield': (1,), 'mutex': (1,), 'contended': (1, 4), 'hand-over': (1, 4), 'ping-pong': (1, 4),
         'many': (1, 4), 'million': (1,), 'running': (1, 4), 'herd': (1, 4), 'throng': (1, 4), 'deep': (1,), 'ring': (1, 4), 'mail': (1, 4), 'flood': (1,),
         'limits': (1, 4), 'naps': (1,), 'crowded': (1, 4), 'broadcast': (1, 4),
         'consumers': (1, 4), 'sleepers': (4,), 'memory': (1,), 'speed': (1, 2, 4, 8, 16), 'fork': (1, 4, 8)}
OTHERS = {'wake': (1, 4), 'answer': (1, 4), 'equal': (1, 2, 4), 'mixed': (1, 4), 'crowd': (1, 4)}

def build(system, directory):
    out = os.path.join(directory, system.split('=')[0])
    if system == 'gambit':
        subprocess.run(['gsc', '-exe', '-o', out, os.path.join(here, 'gambit.scm')], check=True)
    elif system == 'go':
        subprocess.run(['go', 'build', '-o', out, os.path.join(here, 'go.go')], check=True)
    else:
        name = 'tower-18.scm' if system.split('=')[0].endswith('18') else 'tower.scm'
        tower = os.path.join(system.split('=')[1] if '=' in system else root, 'bin/tower')
        subprocess.run([tower, os.path.join(here, name), '-o', out], check=True)
    return out

def measure(program, what, cores):
    before = resource.getrusage(resource.RUSAGE_CHILDREN)
    try:
        p = subprocess.run([program, what, str(cores)], env=dict(os.environ, TOWER_CORES=str(cores)), stdout=subprocess.PIPE, text=True, timeout=60)
    except subprocess.TimeoutExpired:
        return {what + ': no end in 60 s': (0, '')}
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    result = {}
    for line in p.stdout.splitlines():
        if line.count('|') != 2: continue
        name, value, unit = line.split('|')
        result[name] = (float(value), unit)
    if p.returncode: result[what + ': exit code'] = (p.returncode, '')
    if what in COSTS:                       # on all processors together: what those cost that look for something to do
        result[what + ', all of it, CPU time'] = (1000 * (after.ru_utime + after.ru_stime - before.ru_utime - before.ru_stime), 'ms')
    return result

def main():
    a = argparse.ArgumentParser()
    a.add_argument('-n', type=int, default=3)
    a.add_argument('-s', default='tower,gambit,go')
    a.add_argument('-m', default=','.join([*COSTS, *OTHERS]))
    a.add_argument('-o')
    a.add_argument('-c', help='on how many processors: 1,16 instead of what is usual for each')
    a = a.parse_args()
    systems, table = a.s.split(','), {}
    load = lambda: open('/proc/loadavg').read().split()[0]
    before = load()
    with tempfile.TemporaryDirectory(dir=os.environ.get('TMPDIR')) as directory:
        programs = {s.split('=')[0]: build(s, directory) for s in systems}
        for _ in range(a.n):
            for what in a.m.split(','):
                for cores in map(int, a.c.split(',')) if a.c else (COSTS | OTHERS)[what]:
                    for s, program in programs.items():
                        if s == 'gambit' and cores > 1: continue        # it has one processor
                        for name, (value, unit) in measure(program, what, cores).items():
                            table.setdefault((name, cores, unit, what in COSTS), {}).setdefault(s, []).append(value)
    print('| | processors | ' + ' | '.join(programs) + ' |\n|---|--:|' + '--:|' * len(programs))
    for (name, cores, unit, least), row in table.items():
        def cell(l):
            if not l: return ''
            x = min(l) if least else sorted(l)[len(l) // 2]
            return f'{x:.0f}' if abs(x) >= 100 else f'{x:.1f}'
        print(f'| {name}, {unit} | {cores} | ' + ' | '.join(cell(row.get(s)) for s in programs) + ' |')
    print('load before:', before, 'after:', load())
    if a.o: json.dump([[*k, v] for k, v in table.items()], open(a.o, 'w'), indent=0)

main()
