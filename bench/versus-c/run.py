#!/usr/bin/env python3
"""Tower against C: the programs of this directory, in pairs, about a minute.

    bench/versus-c/run.py [NAME ...] [--runs N] [--tower DIRECTORY]

Compiles each program (C with gcc -O2, and with -O3 -march=native, both without fused multiplications, which round differently; ours with tower), compares the outputs, and prints the least time of several
runs by turns, in milliseconds of processor time (cores.scm: of a clock), and ours in relation to C -O2. See docs/VERSUS-C.md."""
import argparse, os, pathlib, resource, subprocess, sys, tempfile, time

here = pathlib.Path(__file__).resolve().parent
parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
parser.add_argument("names", nargs="*")
parser.add_argument("--runs", type=int, default=9)
parser.add_argument("--tower", type=pathlib.Path, action="append", help="a tree with a built compiler; several: compare them")
arguments = parser.parse_args()
towers = arguments.tower or [here.parent.parent]
names = arguments.names or sorted(p.stem for p in here.glob("*.scm"))


def measure(command):
    before, start = resource.getrusage(resource.RUSAGE_CHILDREN), time.perf_counter()
    output = subprocess.run(command, stdout=subprocess.PIPE, check=True, timeout=60).stdout
    elapsed, after = time.perf_counter() - start, resource.getrusage(resource.RUSAGE_CHILDREN)
    return output, elapsed, after.ru_utime + after.ru_stime - before.ru_utime - before.ru_stime


with tempfile.TemporaryDirectory() as directory:
    commands = {}
    for name in names:
        c = ["gcc", "-std=gnu23", "-Wall", "-Wextra", "-ffp-contract=off", str(here / f"{name}.c"), "-lm", "-o"]
        builds = [("O2", ["-O2"]), ("O3 native", ["-O3", "-march=native"])]
        commands[name] = []
        for label, options in builds:
            out = f"{directory}/{name}-{label.replace(' ', '-')}"
            subprocess.run(c[:1] + options + c[1:] + [out], check=True)
            commands[name].append(out)
        for i, tower in enumerate(towers):
            out = f"{directory}/{name}-tower{i}"
            subprocess.run([str(tower / "bin/tower"), str(here / f"{name}.scm"), "-o", out], check=True)
            commands[name].append(out)
    least = {(name, i): float("inf") for name in names for i in range(len(commands[name]))}
    wrong = 0
    for run in range(arguments.runs):
        for name in names:
            expected = None
            for i, command in enumerate(commands[name]):
                output, elapsed, processor = measure([command])
                expected = expected or output
                if output != expected:
                    print(f"{name}: {command} prints {output!r}, not {expected!r}", file=sys.stderr)
                    wrong = 1
                least[name, i] = min(least[name, i], elapsed if name == "cores" else processor)

labels = ["C -O2", "C -O3 native"] + (["Tower"] if len(towers) == 1 else [f"Tower {t.name}" for t in towers])
print(f"| ms | {' | '.join(labels)} |{' to -O2 | to -O3 |' * len(towers)}")
print("|---|" + "--:|" * (len(labels) + 2 * len(towers)))
products = [[1.0, 1.0] for _ in towers]
for name in names:
    row = [least[name, i] for i in range(len(labels))]
    ratios = []
    for i in range(len(towers)):
        for k in (0, 1):
            ratios.append(row[2 + i] / row[k])
            products[i][k] *= ratios[-1]
    print(f"| {name} | {' | '.join(f'{1000 * t:.0f}' for t in row)} | {' | '.join(f'{r:.2f}' for r in ratios)} |")
print("| geometric mean |" + " |" * len(labels) + "".join(f" {p ** (1 / len(names)):.2f} |" for pair in products for p in pair))
print(f"load {os.getloadavg()[0]:.1f}")
sys.exit(wrong)
