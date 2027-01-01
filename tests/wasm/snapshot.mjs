// runtime/wasm/snapshot.mjs: a program that goes on from a checkpoint does what it does from its start, and a cache that is not as it should be
// means an ordinary start. Also: nothing has come into tower.js that a checkpoint does not know of.
//     node tests/wasm/snapshot.mjs [snapshot.wasm]
// Without an argument the program, snapshot.scm, is compiled by build/tower-r7rs; a machine that has no such compiler is given what another made.
import fs from "node:fs";
import { spawn, spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../..", import.meta.url)), snapshot = root + "runtime/wasm/snapshot.mjs";
fs.mkdirSync(root + "build", { recursive: true });
const tmp = fs.mkdtempSync(root + "build/snapshot.") + "/", cache = tmp + "cache";
process.on("exit", () => fs.rmSync(tmp, { recursive: true, force: true }));
let failures = 0;
const check = (ok, what, more) => { if (!ok) { failures++; console.error("FAILED: " + what + (more ? "\n" + more : "")); } };

// ---- what tower.js keeps: `holds' looks at the first list before a checkpoint is taken, a new process makes the others anew
const held = "files functions incoming calls sources objects answers loaded fetched slots parts promises ids dropped held thrown".split(" ");
const anew = ("memory bridge allowed called frame running ended exports seen symbols keywords raws compiled referred lastAnswer lastObject stored frames free lastStored refs lastPromise checkpoint " +
    "channel queue began idle probing timer over copies given result answer program ours debugWanted debugThere colds partsComing asking done coldNested manifest name i instance total used v slow " +
    "clocks time ready ms pending heap s hostValues last pending types releases resume imported special typed gambitErrors names unknown at all out turns f system place list places").split(" ");
const declared = new Set();
const loader = fs.readFileSync(root + "runtime/wasm/tower.js", "utf8").split("\n");
for (const line of loader.slice(loader.findIndex(l => /^    let memory;/.test(l)))) {
    const m = /^(?:    |        )(let|const) (.*)$/.exec(line);
    if (!m) continue;
    // the declarations of a line, at depth 0
    const parts = [""];
    let depth = 0, quote = "";
    for (let i = 0; i < m[2].length; i++) {
        const c = m[2][i];
        if (quote) { if (c === "\\") i++; else if (c === quote) quote = ""; continue; }
        if (c === '"' || c === "'" || c === "`") quote = c;
        else if ("([{".includes(c)) depth++;
        else if (")]}".includes(c)) depth--;
        else if (c === "/" && m[2][i + 1] === "/") break;
        if (depth === 0 && (c === "," || c === ";")) { if (c === ";") break; parts.push(""); } else parts[parts.length - 1] += c;
    }
    for (const part of parts) {
        const d = /^\s*(\w+)\s*(?:=\s*(.*))?$/.exec(part);
        if (d && (m[1] === "let" || /^(new (Map|Set|WeakMap|WeakSet)\b|\[|\{)/.test(d[2] || ""))) declared.add(d[1]);
    }
}
const unknown = [...declared].filter(n => !held.includes(n) && !anew.includes(n));
check(!unknown.length, "state of tower.js that tests/wasm/snapshot.mjs does not know, is it to be in `holds' there? " + unknown.join(" "));

// ---- the program
if (process.argv[2]) for (const x of [".wasm", ".js"]) {          // .js: the JavaScript of the program, if it has some
    const made = process.argv[2].replace(/\.wasm$/, "") + x;
    if (fs.existsSync(made)) fs.copyFileSync(made, tmp + "p" + x);
} else {
    fs.copyFileSync(root + "tests/wasm/snapshot.scm", tmp + "p.scm");
    const build = spawnSync(root + "build/tower-r7rs", ["--snapshot", "--gambit", "p.scm", "--library", root + "lib/", "--wasm", "-o", "p.wasm"], { cwd: tmp });
    if (build.status !== 0) { console.error("tower-r7rs --snapshot failed\n" + build.stderr); process.exit(1); }
}
for (const d of ["one", "two"]) fs.mkdirSync(tmp + d);
const data = text => { for (const d of ["one", "two"]) fs.writeFileSync(tmp + d + "/data", text + "\n"); };
data("first");

let logs = 0;
const command = ({ dir = "one", args = [], env = {}, into = cache }) => {
    const log = tmp + "log" + logs++;
    return [process.execPath, [snapshot, into, tmp + "p.wasm", ...args], { cwd: tmp + dir, env: { ...process.env, PWD: tmp + dir, SNAP_VALUE: "", TOWER_SNAPSHOT_LOG: log, ...env } }, log];
};
const said = out => Object.fromEntries(String(out).trim().split("\n").map(l => [l.slice(0, l.indexOf(" ")), l.slice(l.indexOf(" ") + 1)]));
const run = options => {
    const [node, args, more, log] = command(options), r = spawnSync(node, args, { ...more, timeout: 60000 });
    check(r.status === 0, "status " + r.status, String(r.stderr));
    return { ...said(r.stdout), log: fs.existsSync(log) ? fs.readFileSync(log, "utf8") : "" };
};
const saved = () => fs.readdirSync(cache).filter(f => f.endsWith(".snapshot")).map(f => cache + "/" + f);
const restored = r => !/^(none yet|not used)/.test(r.log);

const first = run({ args: ["x"], env: { SNAP_VALUE: "a" } });
check(first.went === "1" && /^none yet\nsaved /.test(first.log), "the first run saves", first.log);
check(first.env === "a" && first.args === "(x)" && first.data === "first" && first.dir === "one" && first.real === "#t", "the first run", JSON.stringify(first));
Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 1100);
const second = run({ dir: "two", args: ["y", "z"], env: { SNAP_VALUE: "b" } });
check(restored(second) && second.went === "1", "the second run is restored", second.log);
check(second.env === "b", "the environment is that of the new process", second.env);
check(second.dir === "two", "the current directory is that of the new process", second.dir);
check(second.args === "(y z)", "the arguments are those of the new process", second.args);
check(second.real === "#t", "real-time starts again");
check(+second.now > +first.now && Math.abs(+second.now - Date.now() / 1000) < 30, "the time is the time", first.now + " " + second.now);
check(second.random === first.random, "the default random source is as at a start");
check(second.randomized !== first.randomized, "a randomized source has a new seed");
check(second.data === "first", "what was read is there");

// ---- a cache that is not as it should be
data("changed");
let r = run({});
check(!restored(r) && /not used: changed/.test(r.log) && r.data === "changed", "a file that has changed", r.log);
const spoil = (what, how) => {
    const [file] = saved();
    fs.writeFileSync(file, how(fs.readFileSync(file)));
    const r = run({});
    check(/not used/.test(r.log) && r.data === "changed" && r.went === "1", what, r.log);
};
spoil("a short file", b => b.subarray(0, b.length >> 1));
spoil("an empty file", () => Buffer.alloc(0));
spoil("a byte that is wrong", b => (b[b.length - 9] ^= 1, b));
spoil("something else", () => Buffer.from("not a checkpoint at all, but long enough"));
fs.writeFileSync(tmp + "occupied", "");
r = run({ into: tmp + "occupied" });
check(/not saved/.test(r.log) && r.data === "changed", "nowhere to save", r.log);
run({});
fs.writeFileSync(tmp + "one/early", "new\n");
r = run({});
check(!restored(r) && /changed, new/.test(r.log) && r.early === "new", "a file that was looked for and is there now", r.log + " " + r.early);
r = run({});
check(restored(r) && r.early === "new", "and then saved with it", r.log);
fs.unlinkSync(tmp + "one/early");
r = run({});
check(!restored(r) && r.early === "none", "a file that has gone", r.log + " " + r.early);

// ---- what cannot be saved
r = run({ env: { SNAP_HOLD: "1", TOWER_SNAPSHOT_KEY: "hold" } });
check(/not taken, JavaScript holds: files/.test(r.log) && r.data === "changed", "an open file", r.log);
r = run({ env: { SNAP_THREAD: "1", TOWER_SNAPSHOT_KEY: "thread" } });
check(r.went === "-1" && !/saved/.test(r.log), "a thread that waits", r.went + " " + r.log);

// ---- several at once, with nothing saved yet
fs.rmSync(cache, { recursive: true });
const all = await Promise.all([1, 2, 3, 4].map(n => new Promise(done => {
    const [node, args, more] = command({ args: ["n" + n] });
    const child = spawn(node, args, more);
    let out = "";
    child.stdout.on("data", d => out += d);
    child.on("close", status => done({ n, status, ...said(out) }));
})));
for (const a of all) check(a.status === 0 && a.args === "(n" + a.n + ")" && a.data === "changed", "one of several at once", JSON.stringify(a));
r = run({});
check(restored(r) && r.data === "changed", "after several at once", r.log);
check(fs.readdirSync(cache).length === 1, "one file is left", fs.readdirSync(cache).join(" "));

if (failures) process.exit(1);
console.log("checkpoints: as from the start");
