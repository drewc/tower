#!/usr/bin/env python3
"""run.py: does Tower, with --gambit, read source text and treat its special objects and lambda lists as Gambit does?
read.scm asks about how Gambit reads (##names, keywords, #! objects, characters, strings, comments, numbers,
labels, vectors) and lambda.scm about #!optional, #!rest and #!key, values.scm about several values, c.scm about C (with cpart.scm; Gambit compiles these),
interrupts.scm about (declare (not interrupts-enabled)), which Gambit compiles, too. Gambit's answers are in the .txt files,
so Gambit is not needed; a question that Gambit refuses (a syntax error stops the whole file) is not in these files.
vectors.scm asks the vectors of other numbers than bytes and flonums, sharp.scm about _gambit#.scm.
Each question file is put in a temporary directory with program.scm (the Gambit library is that of lib/gambit/),
and the programs are compiled by Tower --gambit at the same time, with OPT=-O0.
Accepted differences are in known.txt, as "read N answer" or "lambda N answer": the answer of ours for question N that differs from Gambit's and is accepted.
A difference that is not there is a failure, and so is one that is there and gone. Several seconds.
  run.py                           TOWER: another bin/tower (default ../../bin/tower)
  run.py --wasm                    in WebAssembly, with ENGINE (default node)
  GAMBIT=directory run.py --ask    asks the Gambit there, with bin/gsc, and writes read.txt and lambda.txt: after a change"""
import contextlib
import os
import re
import resource
import shutil
import subprocess
import sys
import tempfile

here = os.path.dirname(os.path.abspath(__file__))
root = os.path.abspath(here + "/../..")
resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
programs = ("read", "lambda", "values", "c", "vectors", "interrupts", "sharp")
wasm = "--wasm" in sys.argv
if wasm:
    programs = tuple(p for p in programs if p != "c")     # there is no C
scratch = tempfile.gettempdir()
os.makedirs(scratch, exist_ok=True)


def answers_of(text):                        # "N answer" lines: number: answer. Lines starting with ; are comments
    out = {}
    for line in text.split("\n"):
        m = re.match(r"^(\d+) (.*)$", line)
        if m:
            out[int(m[1])] = m[2].rstrip()
    return out


def ask(gambit):
    for name in programs:
        with tempfile.TemporaryDirectory(prefix="gambit-mode.", dir=scratch) as tmp:
            open(tmp + "/" + name + ".scm", "w").write(open(here + "/" + name + ".scm").read())
            gsc = [gambit + "/bin/gsc", "-:i8,f8,-8,~~=" + gambit]
            if name in ("c", "interrupts"):  # C and declarations are not for the interpreter: an executable that does the same
                parts = [name + ".scm"]
                if name == "c":
                    shutil.copy(here + "/cpart.scm", tmp)
                    parts.insert(0, "cpart.scm")
                subprocess.run(gsc + ["-exe", "-o", "asked"] + parts, cwd=tmp, stdin=subprocess.DEVNULL, check=True, timeout=300)
                gsc = [tmp + "/asked"]
            else:
                gsc += ["-i", name + ".scm"]
            p = subprocess.run(gsc, cwd=tmp, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300)
            if p.returncode:
                sys.exit("run.py: Gambit stopped on %s.scm, exit %d: %s" % (name, p.returncode, p.stdout[-2000:].decode(errors="replace")))
            out = answers_of(p.stdout.decode(errors="replace"))
        with open(here + "/" + name + ".txt", "w") as f:
            print(";; What Gambit answers to %s.scm. Written by run.py --ask" % name, file=f)
            for n in sorted(out):
                print("%d %s" % (n, out[n]), file=f)
        print("wrote %s.txt: %d answers" % (name, len(out)))


def source_line(name, n):
    for line in open(here + "/" + name + ".scm"):
        if re.match(r"^\(show %d " % n, line):
            return line.strip()
    return "?"


def build(name, tmp):                           # the questions as qNAME.scm, the program as pNAME.scm
    shutil.copy(here + "/" + name + ".scm", tmp + "/q" + name + ".scm")
    if name == "c":                          # Gambit has linked the other module; here it is included
        shutil.copy(here + "/cpart.scm", tmp)
        shutil.copy(here + "/c.scm", tmp)
        open(tmp + "/qc.scm", "w").write('(include "cpart.scm")\n(include "c.scm")\n')
    text = open(here + "/program.scm").read().replace('"QUESTIONS"', '"q%s.scm"' % name)
    open(tmp + "/p" + name + ".scm", "w").write(text)


def check(tower):
    known = {}                                      # (program, number): accepted answer of ours
    if os.path.exists(here + "/known.txt"):
        for line in open(here + "/known.txt"):
            m = re.match(r"^(read|lambda|values|c|vectors|interrupts|sharp) (\d+) (.*?)(?: ; .*)?$", line.rstrip("\n"))
            if m:
                known[m[1], int(m[2])] = m[3]
    total, bad, accepted, lines = 0, 0, 0, []
    with contextlib.ExitStack() as stack, contextlib.ExitStack() as procs_stack:
        dirs, procs = {}, {}
        for name in programs:
            tmp = stack.enter_context(tempfile.TemporaryDirectory(prefix="gambit-mode.", dir=scratch))
            build(name, tmp)
            dirs[name] = tmp
        try:
            for name in programs:                   # all compiled at the same time
                env = dict(os.environ, OPT="-O0")
                command = [root + "/build/tower-r7rs", "--gambit", "p" + name + ".scm", "--library", root + "/lib/", "--wasm", "-o", "program.wasm"] if wasm else [tower, "--gambit", "p" + name + ".scm", "-o", "program"]
                procs[name] = subprocess.Popen(command, cwd=dirs[name], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        except OSError as e:
            for p in procs.values():
                p.kill()
            return ["Gambit mode: FAILED, tower could not run: %s" % e], 1
        ours = {}
        try:
            for name in programs:
                try:
                    out, _ = procs[name].communicate(timeout=600)
                except subprocess.TimeoutExpired:
                    return ["p%s.scm: tower --gambit timed out" % name, "Gambit mode: FAILED, tower --gambit could not compile p%s.scm" % name], 1
                if procs[name].returncode:
                    tail = out[-2000:].decode(errors="replace")
                    return ["%s.scm: tower --gambit: %s" % (name, tail), "Gambit mode: FAILED, tower --gambit could not compile %s.scm" % name], 1
                try:
                    r = subprocess.run([os.environ.get("ENGINE", "node"), root + "/runtime/wasm/tower.js", "program.wasm"] if wasm else ["./program"], cwd=dirs[name], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300)
                    ours[name] = answers_of(r.stdout.decode(errors="replace"))
                except (OSError, subprocess.TimeoutExpired) as e:
                    ours[name] = {}
                    lines.append("%s.scm: the program did not run: %s" % (name, e))
        finally:
            for p in procs.values():
                if p.poll() is None:
                    p.kill()
    for name in programs:
        gambit = answers_of(open(here + "/" + name + ".txt").read())
        total += len(gambit)
        for n in sorted(gambit):
            ans = ours[name].get(n, "(no answer)")
            if ans == gambit[n]:
                if (name, n) in known:                      # accepted before, and now the same as Gambit
                    bad += 1
                    lines.append("%s.scm %d: known difference is gone: %s" % (name, n, source_line(name, n)))
                continue
            if known.get((name, n)) == ans:
                accepted += 1
                continue
            bad += 1
            lines.append("%s.scm %d: %s" % (name, n, source_line(name, n)))
            lines.append("    Gambit: %s" % gambit[n])
            lines.append("    ours:   %s" % ans)
    if bad:
        lines.append("Gambit mode: FAILED, %d of %d differ" % (bad, total))
        return lines, 1
    return ["Gambit mode%s: ok, %d answers, %d known differences" % (", WebAssembly" if wasm else "", total, accepted)], 0


if "--ask" in sys.argv:
    if not os.environ.get("GAMBIT"):
        sys.exit("run.py: GAMBIT=directory is needed for --ask")
    ask(os.environ["GAMBIT"])
else:
    tower = os.environ.get("TOWER", root + "/bin/tower")
    out, status = check(tower)
    print("\n".join(out))
    sys.exit(status)
