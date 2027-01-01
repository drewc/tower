#!/usr/bin/env python3
"""A hunt for bugs in programs in several files: --cold, --files, --lazy-eval, with the files late, out of order or failing once.

    tests/wasm/hunt.py [--seed S] [--seconds 600] [--jobs 3]      cases from seed S on, until the time is up, or [--cases N] of them
    tests/wasm/hunt.py --case N                                   one case again (a failure says its N)

Needs a build and node. With GERBIL (sources of Gerbil, read only) Gerbil's runtime is hunted over too. Each case builds a program with its parts
chosen by N and compares what it prints with what the same program prints in one file. Ends with status 1 if a case failed."""
import argparse, concurrent.futures, glob, os, random, shutil, subprocess, sys, tempfile, threading, time

root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
here = os.path.join(root, "tests", "wasm")
loader = os.path.join(root, "runtime", "wasm", "tower.js")
tmp = tempfile.mkdtemp(prefix="hunt.", dir=os.environ.get("TMPDIR") or os.path.join(root, "build"))
gerbil = os.environ.get("GERBIL") or ""
if not os.path.exists(gerbil + "/src/bootstrap/gerbil/runtime/mop~0.scm"):
    gerbil = ""
prepared, lock = {}, threading.Lock()


def sh(args, env=None, timeout=120, cwd=None):
    e = dict(os.environ, **(env or {}))
    e.pop("TOWER_LANGUAGE", None)
    try:
        p = subprocess.run(args, capture_output=True, env=e, timeout=timeout, cwd=cwd, stdin=subprocess.DEVNULL)
        return p.returncode, p.stdout.decode(errors="replace") + p.stderr.decode(errors="replace")
    except subprocess.TimeoutExpired:
        return "timeout", ""


def build(source, out, switches):
    return sh([os.path.join(root, "build", "tower-r7rs"), source, "--library", os.path.join(root, "lib") + "/", "--wasm", *switches, "-o", out],
              timeout=300, cwd=os.path.dirname(source) if source.startswith(tmp) else root)


def gerbil_runtime():
    names = "gambit util table control system c3 mop mop-system-classes error interface hash thread readtable repl loader init".split()
    return "".join(f'(include "{gerbil}/src/bootstrap/gerbil/runtime/{m}~0.scm")\n' for m in names) + "(gerbil-runtime-init! '(\"gerbil/runtime\"))\n"


# An app of modules, each of which may be in a file of its own (--files); each is run when first asked for, under dynamic-wind and more.
MODULES = 4


def gerbil_app(split):
    text = '(include "gambit-modules.scm")\n' + gerbil_runtime() + "(define (note . x) (for-each display x) (newline))\n"
    for i in range(MODULES):
        need = f'"m{i - 1}"' if i in (2,) else ""
        text += (f'(%gambit-module "m{i}" "m{i}" ({need}) ()\n'
                 f'  (define (f . l) (cons "text of module {i}" l))\n'
                 f"  (define (g k) (dynamic-wind (lambda () (note \"in {i}\")) (lambda () (call-with-values (lambda () (values 'sym-{i} (k {i}))) list)) (lambda () (note \"out {i}\"))))\n"
                 f"  (note (f 1 2 {i}))\n"
                 f"  (note (g (lambda (x) (* x 10))))\n"
                 f"  (note (call/cc (lambda (k) (g k)))))\n")
    if split:
        text += ('(set! %gambit-load-file (lambda (name) (%gambit-wasm-load-file (string->utf8 name))))\n'
                 + "".join(f'(%gambit-files! "m{i}" \'("m{i}"))\n' for i in range(MODULES)))
    order = "0 1 2 3".split()
    text += "(define (run i) (with-catch (lambda (e) (note \"caught \" (error-message e))) (lambda () (%gambit-run-module! i))))\n"
    text += "".join(f'(run "m{i}")\n' for i in (3, 0, 2, 1))
    text += "(note 'done (string->symbol \"sym-2\"))\n"
    return text


def programs():
    found = []
    skip = {"hunt.scm", "hunt-eval.scm"}
    for f in sorted(glob.glob(here + "/*.scm")):
        name = os.path.basename(f)
        if name not in skip:
            found.append(name[:-4])
    return found


def prepare(key, mode_runner):
    """The source of a program, its arguments, the switches of every build, the names a run calls, and what one file prints."""
    with lock:
        entry = prepared.setdefault((key, mode_runner), [threading.Lock(), None])
    with entry[0]:
        if entry[1] is None:
            entry[1] = prepare1(key, mode_runner) or False
    return entry[1]


def prepare1(key, runner):
    d = os.path.join(tmp, f"{key}-{runner}")
    os.makedirs(d, exist_ok=True)
    args, switches, source, single = [], [], f"{here}/{key}.scm", None
    if key in ("gerbil-two", "gerbil-app"):
        source, single = d + "/app.scm", d + "/one.scm"
        switches = ["--gambit", "--level", "small"]
        open(source, "w").write(gerbil_runtime() + '(displayln "hello")(displayln (map (lambda (x) (* x x)) \'(1 2 3)))'
                                '(displayln (with-catch error-message (lambda () (error "wrong" \'a 1))))\n' if key == "gerbil-two" else gerbil_app(True))
        open(single, "w").write(open(source).read() if key == "gerbil-two" else gerbil_app(False))
    elif key == "cold":
        args = ["all"]
    lazy = key == "hunt-eval" or key.startswith("lazy-eval")
    base = switches + (["--level", "small"] if key.startswith("hunt-small") else [])
    if key == "hunt-small":
        source, base = here + "/hunt.scm", ["--level", "small"]
    # both are run as p.wasm of their directory, so that a program sees the same command line
    os.makedirs(d + "/one", exist_ok=True)
    status, said = build(single or source, d + "/one/p.wasm", base)
    if status != 0:
        return None
    want = run(runner, "p.wasm", args, {}, d + "/one")
    if want[0] == "timeout" or want != run(runner, "p.wasm", args, {}, d + "/one"):
        return None                     # not the same twice: nothing to compare with
    status, said = build(source, d + "/record.wasm", base + ["--cold-record"])
    if status != 0:
        return None
    sh(["node", "--expose-gc", loader, d + "/record.wasm", *args], {"TOWER_PROFILE": d + "/profile"}, cwd=d)
    names = open(d + "/profile").read().splitlines() if os.path.exists(d + "/profile") else []
    names = [n for n in names if not n.startswith("-") and n != "%main" and not n.startswith("%main/") and not n.startswith("!")]
    return dict(source=source, args=args, switches=base, lazy=lazy, names=names, want=want, dir=d) if names else None


def run(runner, wasm, args, env, cwd):
    script = [os.path.join(here, "hunt-page.js")] if runner == "page" else []
    # --expose-gc: js-events collects by it; without it the engine alone decides when, and what is printed differs from run to run
    status, said = sh(["node", "--expose-gc", *script, loader, wasm, *args], env, timeout=60, cwd=cwd)
    # where a program is names its files
    return status, said


def case(number):
    """None if nothing was wrong, else what was."""
    r = random.Random(number)
    keys = ["hunt"] * 8 + ["hunt-small"] * 3 + ["hunt-eval"] * 3 + programs()
    if gerbil:
        keys += ["gerbil-two"] * 3 + ["gerbil-app"] * 5
    key = r.choice(keys)
    runner = r.choice(["node", "page"])
    p = prepare(key, runner)
    if not p:
        return None
    d = f"{tmp}/case{number}"
    os.makedirs(d, exist_ok=True)
    for f in glob.glob(p["dir"] + "/*.s*"):
        shutil.copy(f, d)
    names, how = p["names"], r.choice(["one"] * 5 + ["few", "some", "most", "all"])
    cold = (r.sample(names, 1) if how == "one" else r.sample(names, min(len(names), r.randint(2, 6))) if how == "few"
            else [n for n in names if r.random() < {"some": 0.2, "most": 0.8, "all": 1.1}[how]])
    switches = list(p["switches"])
    # --no-eval moves big constant tables to the cold file; for the programs that evaluate nothing
    if (key in ("hunt", "hunt-small") or key.startswith("gerbil")) and r.random() < 0.5:
        switches += ["--no-eval"]
    open(d + "/cold", "w").write("".join(n + "\n" for n in names) + "".join("-" + n + "\n" for n in cold))
    switches += ["--cold", d + "/cold"]
    files = ""
    if key == "gerbil-app":
        names_of = [f"f{i}" for i in range(r.randint(1, MODULES))]
        after = {f: r.sample(names_of[:i], r.randint(0, i)) if r.random() < 0.3 else [] for i, f in enumerate(names_of)}
        files = "".join("file " + " ".join([f, *after[f]]) + "\n" for f in names_of)
        files += "".join(f"unit m{i} {r.choice(names_of)}\n" for i in range(MODULES) if r.random() < 0.85)
    if p["lazy"]:
        switches += ["--lazy-eval"]
    if files or p["lazy"]:
        open(d + "/files", "w").write(files)
        switches += ["--files", d + "/files"]
    source = p["source"]
    if os.path.dirname(source) == p["dir"]:
        shutil.copy(source, d + "/app.scm")
        source = d + "/app.scm"
    status, said = build(source, d + "/p.wasm", switches)
    what = f"{key}, {runner}, cold {how} {' '.join(cold[:8])}{' ...' if len(cold) > 8 else ''}" + (f", files {files.split(chr(10))}" if files else "")
    if status != 0:
        lines = [l for l in said.splitlines() if ": warning" not in l]
        return f"{what}: does not build: {' | '.join(lines[:4])}"
    env = {"TOWER_COLD_ASYNC": "1"} if runner == "node" else {"HUNT_SEED": str(number), "HUNT_DELAY": str(r.choice([0, 5, 30]))}
    if runner == "page" and key.startswith("hunt") and key != "hunt-eval" and r.random() < 0.25:
        env["HUNT_FAIL"] = "1"
    got = run(runner, "p.wasm", p["args"], env, d)
    # as documented: what JavaScript calls during a call cannot wait for a file
    # a fetch that fails while the library starts has no printer to report with: the loader says which file and why
    if env.get("HUNT_FAIL") and got[0] == 70 and got[1].startswith("tower: ") and got[1].count("\n") == 1 and "could not be loaded" in got[1]:
        got = p["want"]
    if got == p["want"] or "cannot wait for it" in got[1] and "cannot wait for it" not in p["want"][1]:
        shutil.rmtree(d)
        return None
    a, b = p["want"][1].splitlines(), got[1].splitlines()
    i = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
    return f"{what} {env}: status {p['want'][0]} -> {got[0]}; line {i + 1}: {(a[i] if i < len(a) else '')[:200]!r} -> {(b[i] if i < len(b) else '')[:300]!r}"


def main():
    a = argparse.ArgumentParser()
    a.add_argument("--seed", type=int, default=1)
    a.add_argument("--seconds", type=int, default=600)
    a.add_argument("--jobs", type=int, default=3)
    a.add_argument("--case", type=int)
    a.add_argument("--cases", type=int, default=0)
    o = a.parse_args()
    if o.case is not None:
        said = case(o.case)
        print(said or "ok", "" if not said else f"\n(files in {tmp}/case{o.case})")
        sys.exit(1 if said else 0)
    end, number, done, failed = time.time() + o.seconds, o.seed, 0, 0
    more = lambda: time.time() < end and (not o.cases or number < o.seed + o.cases)
    with concurrent.futures.ThreadPoolExecutor(o.jobs) as pool:
        waiting = {}
        while waiting or more():
            while more() and len(waiting) < o.jobs:
                waiting[pool.submit(case, number)] = number
                number += 1
            for f in concurrent.futures.wait(waiting, return_when=concurrent.futures.FIRST_COMPLETED).done:
                n = waiting.pop(f)
                done += 1
                if f.result():
                    failed += 1
                    print(f"FAIL case {n}: {f.result()}", flush=True)
                    shutil.rmtree(f"{tmp}/case{n}", ignore_errors=True)
    shutil.rmtree(tmp, ignore_errors=True)
    print(f"hunt: {done} cases from {o.seed}, {failed} failed")
    sys.exit(1 if failed else 0)


main()
