#!/usr/bin/env python3
"""test.py OUTPUT [JOBS [NAME...]] : Gerbil's own tests, each file in a process of its own with the gxtest that is first in PATH.

OUTPUT/src has the sources. What each file prints goes to OUTPUT/tests/, a line for each to OUTPUT/tests.txt: ok, failed or time. NAME: only files
with this in their path. Status 1 if there is a failure that tests/gerbil/failures.txt does not name: those fail with Gambit as well, or need what is not here."""
import concurrent.futures, os, signal, subprocess, sys, time

out = os.path.abspath(sys.argv[1]); jobs = int(sys.argv[2]) if len(sys.argv) > 2 else 8; names = sys.argv[3:]
limit = float(os.environ.get('LIMIT', 120)); src = os.path.join(out, 'src'); logs = os.path.join(out, 'tests'); home = os.path.join(out, 'home')
os.makedirs(logs, exist_ok=True); os.makedirs(home, exist_ok=True)
known = {}
expected = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'failures.txt')
if os.path.exists(expected):
    for line in open(expected):
        if line.strip() and line[0] != '#': name, _, why = line.strip().partition(' '); known[name] = why
files = sorted(os.path.relpath(os.path.join(d, f), src) for part in ('gerbil', 'std', 'lang', 'tools') for d, _, fs in os.walk(os.path.join(src, part)) for f in fs if f.endswith('-test.ss'))
files = [f for f in files if not names or any(n in f for n in names)]
env = dict(os.environ, HOME=home)

def run(f):
    start = time.time(); log = os.path.join(logs, f.replace('/', '__')); d, name = os.path.split(f)
    with open(log, 'w') as to:
        p = subprocess.Popen(['gxtest', name], cwd=os.path.join(src, d), env=env, stdin=subprocess.DEVNULL, stdout=to, stderr=subprocess.STDOUT, start_new_session=True)
        try: result = 'ok' if p.wait(limit) == 0 else 'failed'
        except subprocess.TimeoutExpired: result = 'time'
        try: os.killpg(p.pid, signal.SIGKILL)              # what it has started, too
        except ProcessLookupError: pass
        p.wait()
    return f, result, time.time() - start

start = time.time()
with concurrent.futures.ThreadPoolExecutor(jobs) as pool: results = list(pool.map(run, files))
with open(os.path.join(out, 'tests.txt'), 'w') as to: to.writelines('%s %s\n' % (f, r) for f, r, _ in results)
bad = [(f, r) for f, r, _ in results if r != 'ok']; new = [(f, r) for f, r in bad if f not in known]
print('%d files, %d ok, %d fail as expected, %d others; %.0f s, %.0f s in all processes' % (len(files), len(files) - len(bad), len(bad) - len(new), len(new), time.time() - start, sum(t for _, _, t in results)))
for f, r in new: print(r, f)
for f, r, _ in results:
    if r == 'ok' and f in known: print('now ok:', f)
sys.exit(1 if new else 0)
