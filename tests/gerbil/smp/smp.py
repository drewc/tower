#!/usr/bin/env python3
"""smp.py [test ...]: compiles smp.scm with Tower's --gambit and the Gambit stand-in, and runs its tests with TOWER_CORES=1, 2 and 4.
A test that does not print "ok" within a minute fails. make check-gambit-smp runs all of them."""
import os, shutil, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(HERE + "/../../..")
TESTS = ["cas", "locks", "mailbox", "dispatch", "shared", "stand-in", "quiet"]

with tempfile.TemporaryDirectory(prefix="smp.") as work:
    for f in [HERE + "/smp.scm"]:
        shutil.copy(f, work)
    c = subprocess.run([ROOT + "/bin/tower", "--gambit", "smp.scm", "-o", "smp"], cwd=work, capture_output=True, text=True)
    if c.returncode:
        sys.exit("smp.py: FAILED: tower\n" + (c.stdout + c.stderr)[-3000:])
    failed = 0
    for test in sys.argv[1:] or TESTS:
        for cores in (1, 2, 4):
            start = time.time()
            try:
                r = subprocess.run([work + "/smp", test], cwd=work, capture_output=True, text=True, errors="replace", timeout=60,
                                   env=dict(os.environ, TOWER_CORES=str(cores)), stdin=subprocess.DEVNULL)
                result = "ok" if r.returncode == 0 and r.stdout == "ok\n" else "exit %d %s" % (r.returncode, (r.stdout + r.stderr)[:600])
            except subprocess.TimeoutExpired:
                result = "no end after 60 s"
            failed += result != "ok"
            print("%-9s TOWER_CORES=%d %5.1f s  %s" % (test, cores, time.time() - start, result), flush=True)
    print("smp: %s" % ("FAILED: %d" % failed if failed else "ok"))
    sys.exit(1 if failed else 0)
