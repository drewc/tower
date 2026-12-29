#!/usr/bin/env python3
"""same.py: does our stand-in for Gambit (gambit.sld) answer the questions of cases.scm as Gambit does? Gambit's answers are in gambit.txt, so Gambit is not needed; those that
differ, and why that is accepted, in known.txt. A difference that is not there is a failure, and so is one that is there and gone. Ten seconds.
  same.py                          TOWER: another bin/tower
  GAMBIT=directory same.py --ask   asks the Gambit there, with bin/gsc, and writes gambit.txt: after a change of cases.scm
  same.py --show [text]            prints the differences, those with this text in the question"""
import os
import re
import resource
import subprocess
import sys
import tempfile

here = os.path.dirname(os.path.abspath(__file__))
root = os.path.abspath(here + "/../../..")
resource.setrlimit(resource.RLIMIT_CORE, (0, 0))


def same(s):                                # numbers of objects do not count, nor the word that introduces a backtrace
    return re.sub(r"#:g\d+", "#:gN", re.sub(r"(#<[^>\n]*?)#\d+", r"\1#N", re.sub(r"\n--- continuation backtrace:\s*$", "", s))).strip().replace("\n", " | ")


def answers(command, directory):            # number: (question, answer). After a crash, on with the next question
    out, first = {}, 1
    while True:
        p = subprocess.run(command(first), cwd=directory, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=100)
        last = 0
        for m in re.finditer(r"^(\d+) (.*?) => (.*?)(?=^\d+ .* => |\Z)", p.stdout.decode(errors="replace"), re.M | re.S):
            last = int(m[1])
            out[last] = (m[2], same(m[3]))
        if p.returncode == 0:
            return out
        if last < first:
            sys.exit("same.py: cannot go on after question %d: %s" % (first, p.stdout[-300:].decode(errors="replace")))
        out[last] = (out[last][0], "CRASH")
        first = last + 1


def lines(file):
    out = []
    for line in open(file):
        if line.strip() and line[0] != ";":
            out.append(tuple(line.rstrip("\n").split(" => ", 1)))
    return out


def numbered(l):                            # a question may be there twice
    seen, out = {}, {}
    for q, a in l:
        seen[q] = seen.get(q, 0) + 1
        out[q, seen[q]] = a
    return out


with tempfile.TemporaryDirectory(prefix="same.") as tmp:
    for f in ("cases.scm", "same.scm", "ours.scm"):
        open(tmp + "/" + f, "w").write(open(here + "/" + f).read())
    if "--ask" in sys.argv:
        gambit = os.environ["GAMBIT"]

        def ask(first):
            open(tmp + "/ask.scm", "w").write('(include "same.scm")\n(same#main "cases.scm" "%d")\n(exit 0)\n' % first)
            return [gambit + "/bin/gsc", "-:i8,f8,-8,~~=" + gambit, "-i", "ask.scm"]
        with open(here + "/gambit.txt", "w") as f:
            print(";; What Gambit answers to cases.scm. Written by same.py --ask", file=f)
            for _, (q, a) in sorted(answers(ask, tmp).items()):
                print(q + " => " + a, file=f)
    parts = here + "/.."
    for f in os.listdir(parts):
        if f.startswith("gambit") and f.endswith((".scm", ".sld")):
            open(tmp + "/" + f, "w").write(open(parts + "/" + f).read())
    open(tmp + "/program.scm", "w").write('(include "same.scm")\n(include "ours.scm")\n(##run-main (lambda () (apply start#main (cdr (command-line)))))\n')
    p = subprocess.run([os.environ.get("TOWER", root + "/bin/tower"), "--gambit", "program.scm", "-o", "program"], cwd=tmp, env=dict(os.environ, OPT="-O0"), stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if p.returncode:
        sys.exit("same.py: FAILED: tower: " + p.stdout[-2000:].decode())
    ours = numbered(a for _, a in sorted(answers(lambda first: ["./program", "cases.scm", str(first)], tmp).items()))
gambits, known = numbered(lines(here + "/gambit.txt")), numbered(lines(here + "/known.txt")) if os.path.exists(here + "/known.txt") else {}
differ = {k: a for k, a in ours.items() if gambits.get(k) != a}
if "--show" in sys.argv:
    text = (sys.argv + [""])[sys.argv.index("--show") + 1]
    for k, a in differ.items():
        if text in k[0]:
            print("%s\n    Gambit: %s\n    ours:   %s" % (k[0], gambits.get(k), a))
known = {k: a for k, a in known.items()}
new, gone = [k for k in differ if known.get(k) != differ[k]], [k for k in known if k not in differ]
missing = [k for k in gambits if k not in ours]
for k in new[:20]:
    print("another answer than Gambit's: %s\n    Gambit: %s\n    ours:   %s" % (k[0], gambits.get(k), differ[k]))
for k in gone[:20]:
    print("the same now, so take it out of known.txt: " + k[0])
print("As Gambit: %s, %d answers, %d the same, %d differ in a known way" % ("FAILED" if new or gone or missing else "ok", len(gambits), len(ours) - len(differ), len(differ) - len(new)))
sys.exit(1 if new or gone or missing else 0)
