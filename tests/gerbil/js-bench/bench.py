#!/usr/bin/env python3
"""bench.py <tower-root> <upstream-bench.js> <ours-program.wasm> <output.json>
Runs each benchmark of bench.scm on both sides, one side after the other, in node, on this machine:
  upstream: node <upstream-bench.js> <name> <n>      ours: node <tower-root>/runtime/wasm/tower.js <program.wasm> <name> <n>
Per operation: the wall time of a run with 2n repetitions minus one with n, over n, the minimum of 5 such pairs.
Start-up is therefore left out. n is multiplied by 4 until a run of n takes 0.2 s more than start-up (at most 1e9).
The printed result of each name must be the same on both sides (checked at n = 3)."""
import json, os, re, subprocess, sys, time, statistics

tower, up_js, ours_wasm, out_json = sys.argv[1:5]
here = os.path.dirname(os.path.abspath(__file__))
names = re.findall(r'^   \(cons "([^"]*)"', open(os.path.join(here, "bench.scm")).read(), re.M)
TOWER_JS = os.path.join(tower, "runtime", "wasm", "tower.js")
TIMEOUT = 300

def cmd(side, name, n):
    return ["node", up_js, name, str(n)] if side == "upstream" else ["node", TOWER_JS, ours_wasm, name, str(n)]

def run(side, name, n):
    t = time.perf_counter()
    try:
        p = subprocess.run(cmd(side, name, n), capture_output=True, text=True, timeout=TIMEOUT)
    except subprocess.TimeoutExpired:
        return None, None, "timeout"
    dt = time.perf_counter() - t
    if p.returncode != 0:
        return dt, None, (p.stderr or p.stdout)[-300:]
    lines = p.stdout.strip().splitlines()
    return dt, (lines[-1] if lines else ""), None

res = {"startup": {}, "bench": {}}
for side in ("upstream", "ours"):
    ts = [run(side, "empty", 0)[0] for _ in range(5)]
    res["startup"][side] = min(t for t in ts if t is not None)
    print(side, "start-up", round(res["startup"][side], 3), "s", flush=True)

for name in names:
    entry = {}
    for side in ("upstream", "ours"):
        _, out3, err = run(side, name, 3)
        entry[side + "_result"] = out3
        if err:
            entry[side + "_error"] = err
    entry["same_result"] = entry.get("upstream_result") == entry.get("ours_result") and not entry.get("upstream_error") and not entry.get("ours_error")
    for side in ("upstream", "ours"):
        if side + "_error" in entry:
            entry[side + "_ns"] = None
            continue
        n = 1000
        while True:
            dt, _, err = run(side, name, n)
            if err or dt is None:
                n = None
                break
            if dt - res["startup"][side] >= 0.2 or n >= 1_000_000_000:
                break
            n *= 4
        if n is None:
            entry[side + "_error"] = err or "calibration failed"
            entry[side + "_ns"] = None
            continue
        per = []
        for _ in range(5):
            t1 = run(side, name, n)[0]
            t2 = run(side, name, 2 * n)[0]
            if t1 is None or t2 is None:
                break
            per.append((t2 - t1) / n)
        entry[side + "_ns"] = min(per) * 1e9 if per and min(per) > 0 else None
        entry[side + "_n"] = n
    res["bench"][name] = entry
    print(name, entry.get("upstream_ns"), entry.get("ours_ns"), entry["same_result"], flush=True)

res["versions"] = {"node": subprocess.run(["node", "--version"], capture_output=True, text=True).stdout.strip()}
json.dump(res, open(out_json, "w"), indent=1)
