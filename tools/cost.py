#!/usr/bin/env python3
"""What a change to Tower's C costs: C lines and bytes, machine code, instructions, compile time and memory.

    tools/cost.py                         measure this tree: bench/*.scm and bench/real/*.scm
    tools/cost.py --tower DIR             measure another tree (only read there; its bin/tower must be built)
    tools/cost.py --large FILE.scm        also the C lines and bytes of a large program, with --gambit (30 s, 160 MB)
    tools/cost.py --json OUT              also write the measurements to OUT
    tools/cost.py fib json                only these programs
    tools/cost.py --compare A.json B.json before, after, ratio; the worst first; instructions over 1.005 are marked

Per program: C lines and bytes of `bin/tower -c`, less those of `(display 1)` built the same way (the library); the size
of .text of the executable; instructions of a run with TOWER_CORES=1, the least of two runs; CPU seconds and the largest
RSS of a normal build with an empty TOWER_CACHE. Bytes are those of the counted lines, without trailing blanks, with a
newline each; comments and blank lines are not counted. bench/*.scm are built with --core and run with the size of bench/bench.toml (`time`), as
bench/run.py does; bench/real/*.scm are built as they are and run without arguments, as bench/real/run.py does.
At most four processes at once, all under nice 10. What it makes is in $TMPDIR/tower-cost and is deleted.
Environment (OPT, CFLAGS, TOWER_GC) is passed on to bin/tower and recorded in the JSON.
"""

import argparse
import concurrent.futures
import datetime
import hashlib
import json
import os
import queue
import shutil
import subprocess
import sys
import tempfile
import tomllib

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SCRATCH = os.path.join(tempfile.gettempdir(), "tower-cost")
EXCLUDED = {   # bench/*.scm not measured, and why
    "live-data": "a garbage collector benchmark with 300 MB of data at its default size (bench/collectors.py)",
    "threads": "prints times from the clock; its output and its work depend on the machine",
}
RATIO_MARK = 1.005
METRICS = [("c_lines", "C lines"), ("c_bytes", "C bytes"), ("text", ".text bytes"), ("instructions", "instructions"),
           ("compile_cpu", "compile CPU s"), ("compile_rss", "compile max KB")]

# Prints one line on stderr: the instructions of the program and its threads, in user mode,
# on a performance core (the counter counts only there on this hybrid CPU).
COUNT_C = r"""
#define _GNU_SOURCE
#include <linux/perf_event.h>
#include <sys/syscall.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <sys/resource.h>
#include <sched.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
static int fds[2];
static void open_counter(pid_t pid, unsigned long long config, int i) {
    struct perf_event_attr attr;
    memset(&attr, 0, sizeof attr);
    attr.size = sizeof attr; attr.type = PERF_TYPE_HARDWARE; attr.config = config;
    attr.disabled = 1; attr.inherit = 1; attr.exclude_kernel = 1; attr.exclude_hv = 1;
    fds[i] = (int)syscall(__NR_perf_event_open, &attr, pid, -1, -1, 0);
    if (fds[i] < 0) { perror("perf_event_open"); exit(2); }
}
int main(int argc, char **argv) {
    if (argc < 2) return 2;
    int go[2];
    if (pipe(go) < 0) return 2;
    pid_t pid = fork();
    if (pid == 0) {
        char c; cpu_set_t set; int cpu = getenv("COUNT_CPU") ? atoi(getenv("COUNT_CPU")) : 0;
        CPU_ZERO(&set); CPU_SET(cpu, &set);
        if (sched_setaffinity(0, sizeof set, &set) < 0) _exit(2);
        close(go[1]);
        while (read(go[0], &c, 1) < 0 && errno == EINTR) ;
        execvp(argv[1], argv + 1);
        _exit(127);
    }
    close(go[0]);
    open_counter(pid, PERF_COUNT_HW_INSTRUCTIONS, 0);
    open_counter(pid, PERF_COUNT_HW_CPU_CYCLES, 1);
    ioctl(fds[0], PERF_EVENT_IOC_ENABLE, 0); ioctl(fds[1], PERF_EVENT_IOC_ENABLE, 0);
    if (write(go[1], "g", 1) != 1) return 2;
    close(go[1]);
    int status = 0;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) ;
    unsigned long long ins = 0, cyc = 0, v;
    if (read(fds[0], &v, sizeof v) == sizeof v) ins = v;
    if (read(fds[1], &v, sizeof v) == sizeof v) cyc = v;
    struct rusage ru;
    getrusage(RUSAGE_CHILDREN, &ru);
    fprintf(stderr, "%llu %llu %.4f\n", ins, cyc, ru.ru_utime.tv_sec + ru.ru_utime.tv_usec / 1e6);
    return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}
"""


def performance_cpus():
    """The CPUs of the performance cores (the counter counts only on them); the only CPUs of a machine without hybrid cores."""
    try:
        with open("/sys/devices/cpu_core/cpus") as f:
            spec = f.read().strip()
    except OSError:
        return [0]
    cpus = []
    for part in spec.split(","):
        lo, _, hi = part.partition("-")
        cpus.extend(range(int(lo), int(hi or lo) + 1))
    return cpus


def log(text):
    print(text, file=sys.stderr, flush=True)


def c_code(text):
    """The lines of C that are neither blank nor comments, without their comments (/* */ and //, not in strings)."""
    kept, in_comment = [], False
    for line in text.split("\n"):
        code, i, n = [], 0, len(line)
        while i < n:
            if in_comment:
                j = line.find("*/", i)
                if j < 0:
                    break
                in_comment, i = False, j + 2
            elif line.startswith("/*", i):
                in_comment, i = True, i + 2
            elif line.startswith("//", i):
                break
            elif line[i] in "\"'":
                j = i + 1
                while j < n and line[j] != line[i]:
                    j += 2 if line[j] == "\\" else 1
                code.append(line[i:j + 1])
                i = j + 1
            else:
                code.append(line[i])
                i += 1
        s = "".join(code).rstrip()
        if s.strip():
            kept.append(s)
    return kept


def c_counts(lines):
    return len(lines), sum(len(s) + 1 for s in lines)


# A fresh process per command: its RUSAGE_CHILDREN are those of the command and what it waited for, and nothing of the
# commands that came before (wait4 of this script reports the largest of all of them, which made every build 142 MB).
HELPER = """
import resource, subprocess, sys
log, timeout = sys.argv[1], int(sys.argv[2])
with open(log, 'wb') as out:
    try:
        code = subprocess.call(sys.argv[3:], stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT, timeout=timeout)
    except subprocess.TimeoutExpired:
        code = -9
usage = resource.getrusage(resource.RUSAGE_CHILDREN)
print(code, usage.ru_utime + usage.ru_stime, usage.ru_maxrss)
"""


def timed(argv, cwd, env, log_path, timeout=1800):
    """Run argv under nice 10. Returns (exit status, CPU seconds, largest RSS in KB), of it and what it waited for."""
    done = subprocess.run([sys.executable, "-I", "-c", HELPER, log_path, str(timeout), "nice", "-n", "10", *argv],
                          cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, text=True, check=True)
    code, cpu, rss = done.stdout.split()
    return int(code), float(cpu), int(rss)


def fail(what, log_path):
    detail = ""
    if os.path.exists(log_path):
        with open(log_path, "rb") as f:
            detail = f.read()[-1500:].decode("utf-8", "replace")
    raise SystemExit(f"cost: {what}\n{detail}")


def env_for(cache, tmp):
    # JOBS=1: one C compiler at a time, so that the four processes of this script are the only ones; the CPU and the
    # largest RSS of each child are the same whatever JOBS is.
    return dict(os.environ, TOWER_CACHE=cache, TMPDIR=tmp, JOBS="1", TOWER_CORES="1")


def mode_flags(mode):
    return [f"--{mode}"] if mode else []


def c_size(tower, cwd, source, mode, cache, tmp, out_name):
    """(lines, bytes) of the C that bin/tower -c writes for source; the file is removed."""
    code, _, _ = timed([tower, *mode_flags(mode), source, "-c", "-o", out_name], cwd, env_for(cache, tmp),
                       os.path.join(cwd, out_name + ".log"))
    shutil.rmtree(cache, ignore_errors=True)
    if code:
        fail(f"{source}: bin/tower -c failed", os.path.join(cwd, out_name + ".log"))
    with open(os.path.join(cwd, out_name), encoding="latin-1") as f:
        lines = c_code(f.read())
    os.remove(os.path.join(cwd, out_name))
    return c_counts(lines)


def build(tower, work, name, mode, tmp):
    """A normal build with an empty cache: (CPU seconds, largest RSS in KB)."""
    d = os.path.join(work, name)
    cache = os.path.join(work, "cache-b-" + name)
    code, cpu, rss = timed([tower, *mode_flags(mode), f"{name}.scm", "-o", name], d, env_for(cache, tmp),
                           os.path.join(d, "build.log"))
    shutil.rmtree(cache, ignore_errors=True)
    if code or not os.path.exists(os.path.join(d, name)):
        fail(f"{name}: build failed", os.path.join(d, "build.log"))
    return cpu, rss


def text_size(path):
    out = subprocess.run(["size", "-A", path], stdout=subprocess.PIPE, check=True, text=True).stdout
    for line in out.splitlines():
        parts = line.split()
        if parts and parts[0] == ".text":
            return int(parts[1])
    raise SystemExit(f"cost: no .text in {path}")


def instructions(work, count, name, args, expected, cpu):
    """Two runs with TOWER_CORES=1: (the least instructions, both runs, the least user seconds, output ok, sha1 of the output)."""
    d = os.path.join(work, name)
    runs, output = [], b""
    for _ in range(2):
        done = subprocess.run(["nice", "-n", "10", count, f"./{name}", *args], cwd=d, stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=900,
                              env=dict(os.environ, TOWER_CORES="1", COUNT_CPU=str(cpu)))
        last = done.stderr.decode("utf-8", "replace").strip().splitlines()[-1:]
        if done.returncode or not last:
            raise SystemExit(f"cost: {name}: run failed with {done.returncode}\n"
                             f"{done.stderr.decode('utf-8', 'replace')[-1000:]}")
        ins, _, user = last[0].split()
        runs.append(int(ins))
        output = done.stdout
    ok = None if expected is None else output.decode("utf-8", "replace") == expected
    return min(runs), runs, float(user), ok, hashlib.sha1(output).hexdigest()


def select(names):
    """name -> {src, mode, args}: bench/*.scm with --core and the size of bench/bench.toml's `time`; bench/real/*.scm as they are."""
    bench = os.path.join(ROOT, "bench")
    with open(os.path.join(bench, "bench.toml"), "rb") as f:
        sizes = tomllib.load(f).get("programs", {})
    programs = {}
    for f in sorted(os.listdir(bench)):
        if f.endswith(".scm") and f[:-4] not in EXCLUDED:
            size = sizes.get(f[:-4], {}).get("time")
            programs[f[:-4]] = {"src": os.path.join(bench, f), "mode": "core", "args": [str(size)] if size else []}
    for f in sorted(os.listdir(os.path.join(bench, "real"))):
        if f.endswith(".scm"):
            programs[f[:-4]] = {"src": os.path.join(bench, "real", f), "mode": "", "args": []}
    if names:
        missing = [n for n in names if n not in programs]
        if missing:
            raise SystemExit(f"cost: no program {', '.join(missing)}; there are {' '.join(programs)}")
        programs = {n: programs[n] for n in names}
    return programs


def measure(tree, names, large, json_out):
    tower = os.path.join(tree, "bin", "tower")
    if not os.access(tower, os.X_OK):
        raise SystemExit(f"cost: no {tower}; run make in that tree")
    programs = select(names)
    os.makedirs(SCRATCH, exist_ok=True)
    tmp = os.path.join(SCRATCH, "tmp")
    os.makedirs(tmp, exist_ok=True)
    work = tempfile.mkdtemp(prefix="run-", dir=SCRATCH)
    try:
        with open(os.path.join(work, "count.c"), "w") as f:
            f.write(COUNT_C)
        count = os.path.join(work, "count")
        subprocess.run(["gcc", "-O2", "-o", count, os.path.join(work, "count.c")], check=True)
        # the library: (display 1), built in each mode that a program is built in
        baselines = {"display1": "", "display1-core": "core", "display1-gambit": "gambit"}
        builds = {n: {"src": None, "mode": m, "args": []} for n, m in baselines.items()}
        builds.update(programs)
        for name, p in builds.items():
            d = os.path.join(work, name)
            os.makedirs(d)
            text = "(display 1)\n" if p["src"] is None else open(p["src"], encoding="utf-8").read()
            with open(os.path.join(d, f"{name}.scm"), "w", encoding="utf-8") as f:
                f.write(text)
        results = {n: {} for n in builds}
        expected_of = {}
        for n, p in programs.items():
            path = os.path.join(ROOT, "bench", "real", "expected", f"{n}.txt")
            if p["mode"] == "" and os.path.exists(path):
                with open(path, encoding="utf-8") as f:
                    expected_of[n] = f.read()
        free_cpus = queue.Queue()
        for cpu in performance_cpus():
            free_cpus.put(cpu)
        large_counts = []

        def chain(n, p):
            """One program, or baseline: C size, normal build, .text, then instructions on a performance core."""
            r = results[n]
            r["c_lines_all"], r["c_bytes_all"] = c_size(tower, os.path.join(work, n), f"{n}.scm", p["mode"],
                                                        os.path.join(work, "cache-c-" + n), tmp, "x.c")
            r["compile_cpu"], r["compile_rss"] = build(tower, work, n, p["mode"], tmp)
            r["text"] = text_size(os.path.join(work, n, n))
            if n in programs:
                cpu = free_cpus.get()
                try:
                    ins, runs, user, ok, sha = instructions(work, count, n, p["args"], expected_of.get(n), cpu)
                finally:
                    free_cpus.put(cpu)
                r.update(instructions=ins, instruction_runs=runs, run_user=user, output_sha1=sha)
                if ok is not None:
                    r["output_ok"] = ok
                if max(runs) / min(runs) - 1 > 0.003:
                    log(f"cost: {n}: the two runs differ by {max(runs) / min(runs) - 1:.2%}")

        # at most four processes at once; each C size and each build has its own cache, which is deleted
        with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
            futures = [pool.submit(chain, n, p) for n, p in builds.items()]
            if large:
                futures.append(pool.submit(lambda: large_counts.append(c_size(
                    tower, os.path.join(work, "display1"), large, "gambit", os.path.join(work, "cache-large"), tmp, "x-large.c"))))
            for f in futures:
                f.result()
        for n, p in programs.items():
            base = {"": "display1", "core": "display1-core"}[p["mode"]]
            results[n]["c_lines"] = results[n]["c_lines_all"] - results[base]["c_lines_all"]
            results[n]["c_bytes"] = results[n]["c_bytes_all"] - results[base]["c_bytes_all"]
        large_result = {}
        if large_counts:
            base = results["display1-gambit"]
            large_result["large:" + os.path.splitext(os.path.basename(large))[0]] = {
                "c_lines": large_counts[0][0] - base["c_lines_all"], "c_bytes": large_counts[0][1] - base["c_bytes_all"],
                "c_lines_all": large_counts[0][0], "c_bytes_all": large_counts[0][1]}
    finally:
        shutil.rmtree(work, ignore_errors=True)
    meta = {"tree": os.path.realpath(tree), "when": datetime.datetime.now().isoformat(timespec="seconds"),
            "env": {k: os.environ[k] for k in ("OPT", "CFLAGS", "TOWER_GC") if k in os.environ}}
    head = subprocess.run(["git", "-C", tree, "rev-parse", "--short", "HEAD"], stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, text=True)
    if head.returncode == 0:
        meta["commit"] = head.stdout.strip()
    out = {"meta": meta, "programs": {n: results[n] for n in programs}, "large": large_result,
           "baselines": {n: results[n] for n in baselines}}
    show(out)
    if json_out:
        with open(json_out, "w") as f:
            json.dump(out, f, indent=1, sort_keys=True)
            f.write("\n")
    return out


def show(out):
    print(f"{'program':<22}{'C lines':>9}{'C bytes':>10}{'.text':>10}{'instructions':>16}{'compile s':>11}{'max KB':>10}")
    for n, v in sorted(out["programs"].items()) + sorted(out["large"].items()):
        print(f"{n:<22}{v.get('c_lines', ''):>9}{v.get('c_bytes', ''):>10}{v.get('text', ''):>10}"
              f"{v.get('instructions', ''):>16}{v.get('compile_cpu', ''):>11.2f}{v.get('compile_rss', ''):>10}"
              if 'compile_cpu' in v else f"{n:<22}{v.get('c_lines', ''):>9}{v.get('c_bytes', ''):>10}")
    for n, v in out["baselines"].items():
        print(f"({n}: C lines {v['c_lines_all']}, C bytes {v['c_bytes_all']}, .text {v['text']}, "
              f"compile {v['compile_cpu']:.2f} s)")
    bad = [n for n, v in out["programs"].items() if v.get("output_ok") is False]
    if bad:
        print("output differs from bench/real/expected: " + " ".join(bad))


def compare(a_path, b_path):
    with open(a_path) as f:
        a = json.load(f)
    with open(b_path) as f:
        b = json.load(f)
    parts = ("programs", "large", "baselines")
    ap = {k: v for part in parts for k, v in a.get(part, {}).items()}
    bp = {k: v for part in parts for k, v in b.get(part, {}).items()}
    print(f"before: {a['meta'].get('commit', '?')} {a['meta']['tree']}\nafter:  {b['meta'].get('commit', '?')} {b['meta']['tree']}")
    for n in sorted(set(ap) & set(bp)):
        if ap[n].get("output_sha1") != bp[n].get("output_sha1"):
            print(f"output differs: {n}")
    rows = []
    for n in sorted(set(ap) | set(bp)):
        for key, label in METRICS:
            x, y = ap.get(n, {}).get(key), bp.get(n, {}).get(key)
            if x is None and y is None:
                continue
            ratio = y / x if x and y is not None else None
            mark = "!" if key == "instructions" and ratio is not None and ratio > RATIO_MARK else ""
            rows.append((ratio, n, label, x, y, mark))
    rows.sort(key=lambda r: (r[0] is None, -(r[0] or 0), r[1], r[2]))
    print(f"{'program':<22}{'metric':<17}{'before':>16}{'after':>16}{'ratio':>9}")
    for ratio, n, label, x, y, mark in rows:
        fx = "-" if x is None else f"{x:,.2f}" if isinstance(x, float) else f"{x:,}"
        fy = "-" if y is None else f"{y:,.2f}" if isinstance(y, float) else f"{y:,}"
        print(f"{n:<22}{label:<17}{fx:>16}{fy:>16}{('-' if ratio is None else f'{ratio:.3f}'):>9} {mark}")
    print(f"'!': instructions with a ratio over {RATIO_MARK}")


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("names", nargs="*")
    p.add_argument("--tower", default=ROOT, help="the tree to measure (default: this one)")
    p.add_argument("--large", metavar="FILE.scm")
    p.add_argument("--json", metavar="OUT")
    p.add_argument("--compare", nargs=2, metavar=("A.json", "B.json"))
    o = p.parse_args()
    if o.compare:
        compare(*o.compare)
        return
    measure(os.path.abspath(o.tower), o.names, o.large and os.path.abspath(o.large), o.json)


if __name__ == "__main__":
    main()
