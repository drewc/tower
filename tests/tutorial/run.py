#!/usr/bin/env python3
"""Run the examples of docs/TUTORIAL.md, docs/REPL.md, docs/LANGUAGES.md, docs/COMPILER-LIBRARY.md and docs/VECTORS.md, and compare what they print with the text.

    run.py [NAME.md]           check all, or this one
    run.py --show NAME.md      print the text with what the examples really print

The blocks of the text, by the word after the three quotes:

    scheme NAME       a file, written to a temporary directory where all else runs
    sh                commands after "$ ", each followed by what it prints
    repl              what one sees in the REPL: what follows a prompt is typed, ^C is
                      control-C. All blocks are one session, until the program ends
    repl COMMAND      a new session, with another program that has our prompt

In the expected output, "..." stands for anything: any number of lines, if it is alone
on its line. Times, and the numbers of the compiler's variables, are not compared."""

import os, pty, re, select, shutil, signal, subprocess, sys, tempfile, time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TEXTS = ["TUTORIAL.md", "REPL.md", "LANGUAGES.md", "COMPILER-LIBRARY.md", "VECTORS.md"]
FOR_USERS = "COMPILER-LIBRARY COMPLEX DEBUGGING HINTS HOST LANGUAGE LIBRARY LOWLEVEL MODULES NUMBERS PROJECTS R7RS REGEXP REPL REPLAY SPECIALIZE TUTORIAL VECTORS"      # each says in its third line which language it is about
PROMPT = re.compile(r"(?:^|\n)(\d*> )$")
INPUT = re.compile(r"(\d*> )(.*)")
LIMIT = 300                                       # seconds; much, for busy machines


class Session:
    """A program with a prompt, on a terminal."""

    def __init__(self, command, directory):
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            os.chdir(directory)
            os.environ["TERM"] = "dumb"
            os.execvp("sh", ["sh", "-c", "exec " + command])
        self.ended = False
        self.start = self.read()

    def read(self):
        """What it prints until the next prompt, or its end, included."""
        text, end = "", time.time() + LIMIT
        while time.time() < end:
            if not select.select([self.fd], [], [], 1)[0]:
                continue
            try:
                data = os.read(self.fd, 65536)
            except OSError:
                data = b""
            text += data.decode(errors="replace").replace("\r\n", "\n")
            self.ended = not data
            if self.ended or PROMPT.search(text):
                return text
        raise SystemExit(f"no prompt after {LIMIT} s: {text!r}")

    def send(self, line, complete):
        """Type a line. If the input is complete, wait for the answer."""
        if line == "^C":
            time.sleep(1)
            os.write(self.fd, b"\x03")
        else:
            os.write(self.fd, line.encode() + b"\n")
        return self.read().replace("^C", "^C\n", 1 if line == "^C" else 0) if complete else ""

    def close(self):
        try:
            os.kill(self.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        os.waitpid(self.pid, 0)
        os.close(self.fd)


def depth(line):
    """How many parentheses does a line leave open? (No strings or characters with parentheses, please.)"""
    return line.count("(") - line.count(")")


def run_session(session, lines):
    """Type what the text says. Returns what one would see, as lines."""
    seen = session.start
    session.start = ""
    i = 0
    while i < len(lines):
        m = INPUT.match(lines[i])
        i += 1
        if not m:
            continue
        typed, open_ = [m[2]], depth(m[2])
        while open_ > 0 and lines[i] != "^C":     # the rest of the expression
            typed.append(lines[i])
            open_ += depth(lines[i])
            i += 1
        interrupt = i < len(lines) and lines[i] == "^C"
        for n, line in enumerate(typed):
            seen += session.send(line, n == len(typed) - 1 and not interrupt)
        if interrupt:
            seen += session.send("^C", True)
            i += 1
    m = PROMPT.search(seen)
    if m:                                         # the prompt belongs to the next block
        seen, session.start = seen[:m.start(1)], m[1]
    return seen.strip("\n").split("\n")


def run_commands(lines, directory, environment):
    seen = []
    for line in lines:
        if line.startswith("$ "):
            done = subprocess.run(line[2:].split("   #")[0], shell=True, cwd=directory, env=environment, timeout=LIMIT,
                                  stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            seen += [line] + done.stdout.decode(errors="replace").rstrip("\n").split("\n")
            if seen[-1] == "":
                seen.pop()
    return seen


# Numbers of variables (x.123 in the IR, x_123 in C) and of constants; times and percentages
VARYING = re.compile(r"(?<=[A-Za-z][._])\d+|(?<=OBJECT_AT\()\d+|\d+(?= ms$| microseconds)| *\d+\.\d%|\d+\.\d{3} ms.*")


REPORT = re.compile(r"    .*(real time|cpu time|collection|bytes allocated|page faults| per run)")     # of ,time and ,bench


CODE = re.compile(r"[0-9a-f]{16} <|\s+[0-9a-f]+:\s")            # of ,asm: it is GCC's


def without_numbers(line):
    m = REPORT.match(line)
    return m[1] if m else VARYING.sub("N", line)


def same(expected, seen):
    """Is this what the text says?"""
    expected, seen = ([without_numbers(line) for line in lines if not CODE.match(line)] for lines in (expected, seen))
    pattern = ""
    for line in expected:
        if line.strip() == "...":
            pattern += r"(?:.*\n)*?"
        else:
            pattern += r"[^\n]*".join(map(re.escape, line.rstrip().split("..."))) + r"[ ]*\n"
    return re.fullmatch(pattern, "\n".join(seen) + "\n") is not None


def check(name, show):
    """The number of failures"""
    os.environ["TOWER_MEMORY"] = "1000"             # section 4 uses it all
    environment = dict(os.environ, PATH=f"{ROOT}/bin:{os.environ['PATH']}")
    environment["TOWER"] = str(ROOT)
    os.environ["PATH"] = environment["PATH"]
    repls = {"": f"{ROOT}/build/tower-compiler --library {ROOT}/lib/ --repl",      # without rlwrap
             "core": f"{ROOT}/build/tower-compiler --library {ROOT}/lib/ --repl",
             "tower": f"{ROOT}/build/tower-r7rs --library {ROOT}/lib/ --repl"}
    directory = tempfile.mkdtemp()
    session, blocks, failures, skip = None, 0, 0, False
    text = (ROOT / "docs" / name).read_text().split("\n")
    try:
        i = 0
        while i < len(text):
            if show:
                print(text[i])
            m = re.fullmatch(r"```(\w+) ?(.*)", text[i])
            i += 1
            if not m:
                continue
            start = i
            while text[i] != "```":
                i += 1
            kind, argument, lines = m[1], m[2], text[start:i]
            seen = lines
            if kind == "scheme" and argument:
                Path(directory, argument).write_text("\n".join(lines) + "\n")
            elif kind == "sh":
                seen = run_commands(lines, directory, environment)
            elif kind == "repl" and skip and not argument:     # it depends on what failed
                skip = "> ,q" not in lines
                continue
            elif kind == "repl":
                skip = False
                if argument and session:
                    raise SystemExit(f"line {start}: the session before has not ended")
                if not session:
                    session = Session(repls.get(argument, argument), directory)
                seen = run_session(session, lines)
                if session.ended:
                    session.close()
                    session = None
            else:
                raise SystemExit(f"line {start}: a block of an unknown kind: {kind}")
            if show:
                print("\n".join(seen))
                continue
            blocks += 1
            if not same(lines, seen):
                failures += 1
                print(f"FAILED: docs/{name}, line {start + 1}: the text says", *lines, "but we saw", *seen, sep="\n    ")
                if session:
                    session.close()
                    session, skip = None, True
    finally:
        if session:
            session.close()
        shutil.rmtree(directory)
    if not show:
        print(f"{name}: {blocks} blocks, {failures} failures")
    return failures


names = [a for a in sys.argv[1:] if a != "--show"] or TEXTS
for name in FOR_USERS.split():
    if not (ROOT / "docs" / f"{name}.md").read_text().split("\n")[2].startswith("**Language: "):
        sys.exit(f"FAILED: docs/{name}.md does not say in its third line which language it is about: see docs/LANGUAGES.md")
sys.exit(sum([check(name, "--show" in sys.argv) for name in names]) > 0)
