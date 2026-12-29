#!/usr/bin/env python3
"""wrong.py: calls the public procedures of the Gambit stand-in with wrong arguments, and says which call makes the process
die (signal, exit code, memory error), or not return within 2 seconds. Such a call should raise an error, as Gambit's does.

The names are the export list of tests/gerbil/gambit.sld, without macros, without the names that gambit-missing.scm only says
are missing, and without the names left out below. Names with ## check nothing in Gambit either: they are only called with --internal,
to see what happens. What may crash or not return is in KNOWN, with the reason; anything else is a failure. The program (generated here, in the scratch directory) calls every
procedure with 0 to 4 arguments: 0 arguments once, 1 argument with each of 20 values, 2 arguments with each of the 400 pairs,
3 and 4 arguments with 300 choices each, made by a fixed arithmetic sequence (so the same on every run). The values are made afresh by each call (a quoted list would be shared, and append! changes it).
Each call is preceded
by a line "index procedure value-numbers", flushed; each call runs inside a guard (an error is fine) with the current output and
input ports replaced by string ports (so nothing reaches stdout or stdin). When the process dies or a call does not return
within 2 seconds, the driver notes the call that was last announced, and goes on with the next one, in a new process.
At most --jobs processes run at a time (6 by default); each has its own empty scratch directory, stdin /dev/null,
no core file, and a limit on data memory (RLIMIT_DATA: not RLIMIT_AS, which Tower's address reservation needs).

Left out, with the reason (LEFT_OUT: patterns, and the names listed by hand):
  files, directories, paths: they create, write, delete or rename files; file-exists? is kept (it only reads)
  processes, shells, commands, exec, spawn, fork, system, run: they run programs
  exit, abort, halt, quit, emergency: they end the process
  sleep, join, wait, receive, timeout, terminate, interrupt, lock: they block or change other threads
  signals, kill, alarm: they send signals
  network: tcp, socket, udp, host, server, client, http, url, address: they open connections
  eval, load, compile, include, interpret, repl: they run code, and the repl reads standard input
  continuation: calling one with wrong arguments may jump out of the loop
  gambit-missing.scm names: procedures that only say they are not there
  macros: they are not procedures (found by the compiler, and listed in the output)
  #!optional and the other #! objects: not procedures
Reading is kept: with the input port replaced by an empty string port, reading from standard input is not possible.
"""
import glob, os, re, resource, select, shutil, signal, subprocess, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(HERE + "/../../..")
STAND = ROOT + "/tests/gerbil"
SCRATCH = tempfile.mkdtemp(prefix="wrong.")
PER_PROC = 1021                       # calls per procedure: 1 + 20 + 400 + 300 + 300
ENDLESS = 2.0                         # seconds without a new call announced: endless

# The values, in the order of wrong-val: text as written in the program, and the same text for the report.
VALUES = ["5", "-1", "1.5", "(expt 10 40)", "'a", '(string-copy "abc")', "#\\a", "#t", "'()", "(list 1 2)", "(cons 1 2)", "(vector 1 2)",
          "(u8vector 1 2)", "(lambda (x) x)", "(make-table)", '(open-input-string "abc")', "(make-wrong-point 1)",
          "(make-mutex)", "(make-thread (lambda () 1))", "(void)"]

DEVICE = "reads a field without a test, for std/os/device.ss; a macro in Gambit"
KNOWN = {"read-all": "with a reader that reads nothing it goes on for ever, as Gambit's",
         "macro-raw-device-port-id": DEVICE, "macro-raw-device-port-type": DEVICE, "macro-raw-device-port-specific": DEVICE,
         "macro-raw-device-port-rdevice-condvar": DEVICE, "macro-raw-device-port-wdevice-condvar": DEVICE}

LEFT_OUT_PATTERNS = [
    (r"file|director|dir|path|delete|rename|create|touch|chmod|chown|unlink|mkdir|rmdir|(^|-)copy-", "files, directories, paths"),
    (r"process|shell|command|exec|spawn|fork|system|run|child", "runs programs or commands"),
    (r"exit|abort|halt|quit|emergency", "ends the process"),
    (r"sleep|join|wait|receive|mailbox|timeout|terminate|interrupt|(^|-)lock", "blocks, or changes other threads"),
    (r"signal|kill|alarm", "sends signals"),
    (r"tcp|socket|udp|host|server|client|http|url|address|network", "opens network connections"),
    (r"eval|load|compile|include|interpret|repl", "runs code, or reads standard input"),
    (r"continuation", "calling one with wrong arguments may jump out of the loop"),
]
LEFT_OUT_NAMES = {
    "file-exists?": None,            # kept: it only reads
}
MACROS = ["define-values", "let-values", "let*-values", "define", "lambda", "declare", "include", "namespace", "define-structure",
          "define-type", "define-cond-expand-feature", "define-type-of-thread", "with-keywords", "case-lambda", "cond-expand", "define-macro",
          "let", "let*", "letrec", "letrec*", "do", "cond", "case", "and", "or", "when", "unless", "quasiquote", "delay", "delay-force",
          "make-promise-set", "parameterize", "guard", "syntax-rules", "define-record-type", "define-library", "import", "begin", "if", "set!", "quote"]


def bare(name):
    return name.strip("|")


def exports():
    """The export list of gambit.sld: names as written there (with bars), renamed ones by their exported name."""
    src = open(STAND + "/gambit.sld").read()
    i = src.index("(export")
    depth, j = 0, i
    while True:
        c = src[j]
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                break
        j += 1
    body = re.sub(r";[^\n]*", "", src[i + len("(export"):j])
    toks = re.findall(r"\|[^|]*\||[^\s()]+|[()]", body)
    stack = [[]]
    for t in toks:
        if t == "(":
            stack.append([])
        elif t == ")":
            x = stack.pop()
            stack[-1].append(x)
        else:
            stack[-1].append(t)
    names = []

    def walk(x):
        if isinstance(x, list):
            if x and x[0] == "rename":
                names.append(x[2])
            else:
                for y in x:
                    walk(y)
        else:
            names.append(x)
    for x in stack[0]:
        walk(x)
    return names


def missing_names():
    text = open(STAND + "/gambit-missing.scm").read()
    return set(m.group(1) for m in re.finditer(r"\((\|[^|]*\||[^\s()]+) \1\)", text))


def left_out(names):
    """Returns (names to test, {name: reason}) for the list of names."""
    missing = missing_names()
    keep, out = [], {}
    for n in names:
        b = bare(n)
        reason = None
        if b.startswith("#!"):
            reason = "a special object (#!optional and the like), not a procedure"
        elif n in missing:
            reason = "gambit-missing.scm: only says it is not there"
        elif b in MACROS:
            reason = "macro"
        elif b in LEFT_OUT_NAMES and LEFT_OUT_NAMES[b] is None:
            reason = None
        else:
            for pat, why in LEFT_OUT_PATTERNS:
                if re.search(pat, b):
                    reason = why
                    break
        if reason:
            out[n] = reason
        else:
            keep.append(n)
    return keep, out


def program(names, header):
    """The Scheme program: names of procedures, values, the loop. The range comes from WRONG_LO and WRONG_HI."""
    cases = "\n".join("    ((%d) %s)" % (i, v) for i, v in enumerate(VALUES))
    return """;; wrong.scm: generated by wrong.py. Calls each procedure with wrong arguments; see wrong.py.
%s
(define-record-type wrong-point (make-wrong-point x) wrong-point? (x wrong-point-x))
(define wrong-out (current-output-port))
(define (wrong-val i)
  (case i
%s
    (else 0)))
(define (wrong-random k n arity)
  (let loop ((j 0) (s (+ (* k 7919) (* n 104729) arity)) (acc '()))
    (if (= j arity)
        (reverse acc)
        (let ((s2 (modulo (+ (* s 16807) 12345) 2147483647)))
          (loop (+ j 1) s2 (cons (modulo (quotient s2 7) 20) acc))))))
(define (wrong-indices o k)
  (cond ((= o 0) '())
        ((<= o 20) (list (- o 1)))
        ((<= o 420) (list (quotient (- o 21) 20) (remainder (- o 21) 20)))
        ((<= o 720) (wrong-random k (- o 421) 3))
        (else (wrong-random k (- o 721) 4))))
(define wrong-procs
  (vector %s))
(define (wrong-run lo hi)
  (do ((i lo (+ i 1)))
      ((>= i hi))
    (let* ((k (quotient i %d))
           (idx (wrong-indices (remainder i %d) k)))
      (write-string (string-append "@W " (number->string i) " " (number->string k)
                                   (apply string-append (map (lambda (x) (string-append " " (number->string x))) idx))
                                   "\\n")
                    wrong-out)
      (flush-output-port wrong-out)
      (guard (e (#t #f))
        (parameterize ((current-output-port (open-output-string)) (current-input-port (open-input-string "")))
          (apply (vector-ref wrong-procs k) (map wrong-val idx))))))
  (write-string "@W done\\n" wrong-out)
  (flush-output-port wrong-out))
(wrong-run (string->number (get-environment-variable "WRONG_LO")) (string->number (get-environment-variable "WRONG_HI")))
""" % (header, cases, " ".join(names), PER_PROC, PER_PROC)


def header():
    for line in open(ROOT + "/tests/gambit-mode/program.scm"):
        if line.startswith("(import "):
            return line.rstrip("\n")
    sys.exit("wrong.py: no import line in tests/gambit-mode/program.scm")


def compile_program(names, workdir, wasm):
    """Compiles, dropping names that the compiler refuses (macros, names it does not know); returns the names used."""
    for lib in glob.glob(STAND + "/gambit*.s*"):
        shutil.copy(lib, workdir)
    names = list(names)
    dropped = {}
    for _ in range(40):
        open(workdir + "/wrong.scm", "w").write(program(names, header()))
        env = dict(os.environ, OPT="-O0")
        if wasm:
            command = [ROOT + "/build/tower-r7rs", "--gambit", "wrong.scm", "--library", ROOT + "/lib/", "--wasm", "-o", "wrong.wasm"]
        else:
            command = [ROOT + "/bin/tower", "--gambit", "wrong.scm", "-o", "wrong"]
        p = subprocess.run(command, cwd=workdir, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if p.returncode == 0:
            return names, dropped
        text = p.stdout.decode(errors="replace")
        hit = [n for n in names if re.search(r"(?<![\w!?*<>=/+.-])" + re.escape(bare(n)) + r"(?![\w!?*<>=/+.-])", text)]
        if not hit:
            sys.exit("wrong.py: the compiler refused the program and names no name of the list:\n" + text[-3000:])
        for n in hit:
            dropped[n] = "compiler: " + text.strip().split("\n")[0][:120]
        names = [n for n in names if n not in hit]
    sys.exit("wrong.py: too many rounds of dropping names")


def run_shard(lo, hi, binary, wasm, names):
    """Runs the calls lo..hi-1 in processes of their own; returns (crashes, calls announced)."""
    d = tempfile.mkdtemp(prefix="shard.", dir=SCRATCH + "/run")       # an empty directory of its own
    crashes, announced = [], 0
    cur = lo
    while cur < hi:
        env = dict(os.environ, WRONG_LO=str(cur), WRONG_HI=str(hi))
        err = open(d + "/stderr.txt", "wb")
        command = (["node", ROOT + "/runtime/wasm/tower.js", binary] if wasm else [binary])
        p = subprocess.Popen(command, cwd=d, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=err, preexec_fn=limits)
        fd = p.stdout.fileno()
        buf, last, last_line, done, state = b"", None, None, False, None
        while True:
            ready, _, _ = select.select([fd], [], [], ENDLESS)
            if not ready:
                state = "endless: no return in %g seconds" % ENDLESS
                break
            chunk = os.read(fd, 65536)
            if not chunk:
                break
            buf += chunk
            lines = buf.split(b"\n")
            buf = lines.pop()
            for ln in lines:                       # a call may print to stdout too: only the marked lines count
                at = ln.find(b"@W ")
                if at < 0:
                    continue
                ln = ln[at + 3:].rstrip(b"\r")
                if ln == b"done":
                    done = True
                else:
                    last, last_line = int(ln.split()[0]), ln.decode()
                    announced += 1
            if done:
                break
        if state:
            p.kill()
            p.wait()
        else:
            rc = p.wait(timeout=60)
            if rc == 0 and done:
                break                                                 # all of cur..hi-1 done
            if done:
                state = "exit %d after the last call" % rc
            elif rc < 0:
                state = "killed by signal %s" % signal.Signals(-rc).name
            else:
                state = "exit %d" % rc
        err.close()
        tail = open(d + "/stderr.txt", "rb").read()[-600:].decode(errors="replace").strip()
        if last is None:
            sys.exit("wrong.py: the program does not get to its first call: %s %s" % (state or "exit %s" % p.returncode, tail))
        at = last
        crashes.append((at, last_line if at == last else None, state, tail))
        cur = at + 1
    shutil.rmtree(d, ignore_errors=True)
    return crashes, announced


def limits():
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    resource.setrlimit(resource.RLIMIT_DATA, (LIMIT_DATA, LIMIT_DATA))


LIMIT_DATA = 160 * 1024 ** 3      # Tower reserves its heap as data: a smaller limit stops it at start (about 100 GB is the least it starts with)


def describe(line, names):
    """The procedure and the argument texts of a call, from its announcing line: index, procedure, value numbers."""
    if line is None:
        return "?", "?"
    _, k, *idx = line.split()
    return bare(names[int(k)]), " ".join(VALUES[int(x)] for x in idx)


def main():
    argv = sys.argv[1:]
    wasm = "--wasm" in argv
    jobs = int(argv[argv.index("--jobs") + 1]) if "--jobs" in argv else 6
    only = argv[argv.index("--only") + 1].split(",") if "--only" in argv else None
    os.makedirs(SCRATCH + "/run", exist_ok=True)
    everything = exports()
    plain = [n for n in everything if not bare(n).startswith("##")]
    dunder = [n for n in everything if bare(n).startswith("##")] if "--internal" in argv else []
    if only:
        plain = [n for n in plain if bare(n) in only]
        dunder = [n for n in dunder if bare(n) in only]
    plain, out1 = left_out(plain)
    dunder, out2 = left_out(dunder)
    workdir = tempfile.mkdtemp(prefix="build.", dir=SCRATCH)
    names, dropped = compile_program(plain + dunder, workdir, wasm)
    binary = workdir + ("/wrong.wasm" if wasm else "/wrong")
    total = len(names) * PER_PROC
    cut = [total * s // jobs for s in range(jobs + 1)]
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        results = list(pool.map(lambda s: run_shard(cut[s], cut[s + 1], binary, wasm, names), range(jobs)))
    crashes = sorted(c for r, _ in results for c in r)
    announced = sum(a for _, a in results)
    print("names: %d ordinary, %d ## names, %d left out (%d were macros or compiler refusals)" % (
        len(plain), len(dunder), len(out1) + len(out2), len(dropped)))
    print("calls: %d, announced: %d" % (total, announced))
    print("crashes and endless calls: %d" % len(crashes))
    by_name = {}
    for at, line, state, tail in crashes:
        n, args = describe(line, names)
        by_name.setdefault(n, []).append((at, args, state, tail))
    for n, rows in sorted(by_name.items()):                       # one line per procedure, its first call, and how many
        at, args, state, tail = rows[0]
        print("  %s: %d calls, first: call %d (%s): %s %s%s" % (n, len(rows), at, args, state, tail.replace("\n", " | ")[:160], " (known: %s)" % KNOWN[n] if n in KNOWN else ""))
    if "--all" in argv:
        for at, line, state, tail in crashes:
            n, args = describe(line, names)
            print("  call %d %s (%s): %s %s" % (at, n, args, state, tail.replace("\n", " | ")[:200]))
    if "--list" in argv:
        for n, why in sorted(list(out1.items()) + list(out2.items())):
            print("left out %s: %s" % (bare(n), why))
        for n, why in sorted(dropped.items()):
            print("dropped %s: %s" % (bare(n), why))
    new = sorted(n for n in by_name if n not in KNOWN and not n.startswith("##"))
    print("Wrong arguments: " + ("FAILED: " + " ".join(new) if new else "ok, %d calls of %d procedures" % (announced, len(names))))
    return 1 if new else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    finally:
        shutil.rmtree(SCRATCH, ignore_errors=True)
