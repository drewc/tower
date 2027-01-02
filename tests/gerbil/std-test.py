#!/usr/bin/env python3
"""std-test.py [-j jobs] [-t seconds] [-s i/n] target directory gerbil [test ...]: runs the tests of Gerbil's library, target C or js, with this Gerbil; each in a process
and with a /tmp of its own, as many have names there. -s i/n: only the i-th of n shards, every n-th test of the list, so that slow ones spread. `directory' has src/std, the compiled library (lib-C/lib or lib-js/lib) and installed/, the home of Gerbil, see bootstrap.sh; what a test
said is in directory/tests-target/. Fails if a test fails twice, the second time alone, that std-test.txt does not name."""
import collections
import os
import re
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor

here = os.path.dirname(os.path.abspath(__file__))
args, jobs, limit, shard = sys.argv[1:], max(1, (os.cpu_count() or 2) // 2), 120, None
while args and args[0] in ("-j", "-t", "-s"):
    if args[0] == "-j":
        jobs = int(args[1])
    elif args[0] == "-t":
        limit = int(args[1])
    else:
        shard = tuple(map(int, args[1].split("/")))
        assert len(shard) == 2 and 1 <= shard[0] <= shard[1], "-s i/n"
    del args[:2]
target, directory, gerbil = args[0], os.path.abspath(args[1]), os.path.abspath(args[2])
std, out = directory + "/src/std", directory + "/tests-" + target
skip, known, slow = [], {}, {}          # test: reason; test: seconds
for line in open(here + "/std-test.txt"):
    f = line.split("#")[0].split(None, 3)
    if f and f[0] in (target, "both"):
        if f[1] == "skip":
            skip.append(f[2])
        elif f[1] == "slow":
            slow[f[2]] = int(f[3])
        else:
            known[f[2]] = f[3]
skipped = re.compile("(?:%s)\\Z" % "|".join(skip))
everything = sorted(os.path.relpath(os.path.join(d, f), std)[:-3] for d, _, fs in os.walk(std) for f in fs if f.endswith("-test.ss"))
selected = args[3:] or [t for t in everything if not skipped.match(t)]
tests = selected[shard[0] - 1::shard[1]] if shard else selected
os.makedirs(out, exist_ok=True)
# A new name space with our own /tmp; and no rights that others do not have, as some tests ask for that.
PRIVATE = 'mount --bind "$PRIVATE" /tmp && ulimit -f 2097152 && exec setpriv --ambient-caps -all --inh-caps -all "$@"'


def run(test):
    with tempfile.TemporaryDirectory(prefix="std-test.") as private:
        env = dict(os.environ, TARGET=target, STD=std, TEST=test, PRIVATE=private, TMPDIR="/tmp", GERBIL_HOME=directory + ("/installed" if target == "C" else "/installed-js"), GERBIL_GSC="true", GERBIL_PATH=directory + "/home",
                   GERBIL_LOADPATH=":".join([directory + "/lib-" + target + "/lib", directory + "/output1/lib", directory + "/src"]))
        env["PATH"] = env["GERBIL_HOME"] + "/bin:" + env["PATH"]
        if target == "js":      # the library for JavaScript: a process may use Gerbil's own modules there for C and for js (expander/module.ss)
            env["GERBIL_BUILD_PREFIX"] = directory + "/lib-js"
        start, seconds = time.time(), max(limit, slow.get(test, 0))
        command = ["unshare", "-c", "--keep-caps", "-m", "sh", "-c", PRIVATE, "sh", "timeout", "-k", "5", str(seconds), gerbil, here + "/std-test.ss"]
        with open(out + "/" + test.replace("/", "_"), "wb+") as log:
            status = subprocess.run(command, cwd=std, env=env, stdin=subprocess.DEVNULL, stdout=log, stderr=log).returncode
            log.seek(0)
            text = log.read(2000000).decode(errors="replace")
    cases = len(re.findall("^CASE-OK", text, re.M))
    result = "none" if status == 3 else "ok" if status == 0 and cases else "FAIL"
    why = ""
    if result == "FAIL":
        m = re.search(r"Unbound variable: \S+|procedure is not there:\s*--- irritants: \S+|\*\*\* ERROR.*(?:\n.*){0,2}|ERROR.*", text)
        why = "timeout" if status in (124, 137) else " ".join((m[0] if m else text[-150:]).split())[:150]
    return test, result, cases, time.time() - start, why


results = list(ThreadPoolExecutor(jobs).map(run, tests))
# Some tests give themselves a few seconds, which is not enough next to others: so what has failed runs again, alone.
results = [run(r[0]) if r[1] == "FAIL" and r[0] not in known and jobs > 1 else r for r in results]
with open(out + "/RESULT" + ("" if not shard else "-%d-of-%d" % shard), "w") as f:
    for r in results:
        print("%s\t%s\t%d\t%.1f\t%s" % r, file=f)
bad = [(r[0], r[4]) for r in results if r[1] == "FAIL" and r[0] not in known]
better = [r[0] for r in results if r[1] == "ok" and r[0] in known]
count = collections.Counter(r[1] for r in results)
print("%d of %d tests passed, %d cases; %d failed that are known to; not run: %d" % (
    count["ok"], count["ok"] + count["FAIL"], sum(r[2] for r in results), count["FAIL"] - len(bad), len(everything) - len(selected)))
for test, why in bad:
    print("FAILED: %s: %s" % (test, why))
for test in better:
    print("passes now, so take it out of std-test.txt: " + test)
sys.exit(1 if bad else 0)
