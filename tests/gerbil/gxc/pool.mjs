// Gerbil modules compiled by several of gxc as WebAssembly (build.sh) at once: a module when all that it imports is made. What is written is the
// same, byte for byte, as with one worker (gxc-start.scm: names do not depend on what a worker has done before). node and bun.
//
//     node pool.mjs [-j N] DIR CACHE file.ss ...         DIR: what build.sh made; the modules go to CACHE/out
//
// Each worker is the resident compiler (../web/gxc-driver.ss), started from the checkpoint. It writes a module beside, in a directory of this build,
// and each file is then renamed into CACHE/out, the interface last: what is there is whole, whatever stops a build, and builds at the same time do
// not harm each other. CACHE/made says of which texts a module was made, its own and those of all that it imports.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import crypto from "node:crypto";
import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const scheme = text => JSON.stringify(text);
const digest = (...parts) => { const h = crypto.createHash("sha256"); for (const p of parts) h.update(p).update("\0"); return h.digest("hex"); };
const most = 3;                                     // more bring nothing: the imports of a library are mostly a chain
const perWorker = 1.5e9;                            // of memory: a worker that has compiled a library has about this much

// ---- what a file imports, as its text says: enough to order the work; what it really imports is asked after it is made
export function imports(text, file, std, included = []) {
    const tokens = text.match(/"(?:\\.|[^"\\])*"|;[^\n]*|#\|[\s\S]*?\|#|#\\.|[()\[\]{}]|[^\s()\[\]{}"';]+/g) || [];
    const stack = [[]];
    for (const t of tokens) {
        if (t[0] === ";" || t.startsWith("#|") || t.startsWith("#\\")) continue;
        if ("([{".includes(t)) stack.push([]);
        else if (")]}".includes(t)) { if (stack.length > 1) { const x = stack.pop(); stack.at(-1).push(x); } }
        else stack.at(-1).push(t);
    }
    const found = new Set(), add = p => { if (fs.existsSync(p) && p !== file) found.add(p); };
    const relative = s => add(path.resolve(path.dirname(file), s.replace(/\.ss$/, "") + ".ss"));
    const spec = x => {
        if (typeof x === "string") {
            if (x.startsWith(":std/")) add(path.join(std, x.slice(5) + ".ss"));
            else if (x.startsWith('"')) relative(x.slice(1, -1));
            else if (x.startsWith("./") || x.startsWith("../")) relative(x);
            return;
        }
        const head = typeof x[0] === "string" ? x[0] : null;
        if (head === "group-in") return group(x[1], x.slice(2));
        const rest = ["only-in", "except-out", "except-in", "rename-in", "prefix-in"].includes(head) ? x.slice(1, 2) : head === "phi:" ? x.slice(2) : head ? x.slice(1) : x;
        rest.forEach(spec);
    };
    const group = (base, parts) => { for (const s of parts) if (typeof s === "string") spec(base + "/" + s); else group(base + "/" + s[0], s.slice(1)); };
    // included: files whose text is part of this one, as (include "x.scm") and (include-js "x.js") say
    const otherTarget = c => Array.isArray(c) && c[0] === "," && c[1]?.[0] === "compilation-target?" && c[1][1] === "C";
    const walk = forms => { for (const f of forms) if (Array.isArray(f) && f.length) {
        if (otherTarget(f)) continue;
        if (f[0] === "import") f.slice(1).forEach(spec);
        else if ((f[0] === "include" || f[0] === "include-js") && typeof f[1] === "string" && f[1][0] === '"') included.push(path.resolve(path.dirname(file), f[1].slice(1, -1)));
        else walk(f);
    } };
    walk(stack[0]);
    return [...found];
}

// ---- one worker
function worker({ dir, std, cache, driver }) {
    let child, waiting, talk = "", errors = "";
    const warm = path.join(cache, "warm"), out = path.join(cache, "out");      // the checkpoint reads warm.ss: the same place each time
    const start = () => {
        fs.mkdirSync(path.join(warm, "out"), { recursive: true });
        const write = (name, text) => { const file = path.join(warm, name), temporary = file + "." + process.pid; if (!fs.existsSync(file) || fs.readFileSync(file, "utf8") !== text) { fs.writeFileSync(temporary, text); place(temporary, file); } };
        write("w.ss", "(export)\n(def (w x) x)\n");
        const names = "gxc#compile-module gx#import-module gx#current-compilation-target gx#current-expander-compiling?";
        write("warm.ss", `(extern namespace: #f ${names})\n` +
            `(parameterize ((gx#current-compilation-target 'js) (gx#current-expander-compiling? #t)) (gx#import-module ${scheme(path.join(warm, "w.ss"))} #t)\n` +
            `  (gxc#compile-module ${scheme(path.join(warm, "w.ss"))} [output-dir: ${scheme(path.join(warm, "out"))} target: 'js keep-scm: #t generate-ssxi: #t invoke-gsc: #f optimize: #t]))\n`);
        const env = { ...process.env, GERBIL_PATH: path.join(cache, "home"), GERBIL_HOME: dir, GERBIL_GSC: "true", TOWER_GXC_WARM: path.join(warm, "warm.ss"),
            GERBIL_LOADPATH: [out, path.join(dir, "lib"), path.dirname(std), process.env.GERBIL_LOADPATH].filter(Boolean).join(path.delimiter === ";" ? ";" : ":") };
        const flags = process.versions.bun ? [] : ["--stack-size=50000"], locks = path.join(dir, "std-test-locks.js");
        child = spawn(process.execPath, [...flags, ...(fs.existsSync(locks) ? ["--require", locks] : []), path.join(dir, "snapshot.mjs"), path.join(cache, "snapshot"),
            path.join(dir, "gxc.wasm"), driver], { env, stdio: ["pipe", "pipe", "pipe"] });
        const self = child;
        child.stdin.on("error", () => {});
        child.stderr.on("data", data => errors = (errors + data).slice(-4000));
        child.stdout.setEncoding("utf8").on("data", data => {
            talk += data;
            for (let end; (end = talk.indexOf("\n")) >= 0; talk = talk.slice(end + 1)) {
                const line = talk.slice(0, end);
                if (line.startsWith("@")) { waiting?.resolve(line.slice(1)); waiting = null; }
                else if (line) errors = (errors + line + "\n").slice(-4000);
            }
        });
        child.on("exit", (status, signal) => {
            if (child !== self) return;
            child = null; talk = "";
            waiting?.reject(Object.assign(new Error(`the compiler ended with ${signal || "status " + status}: ${errors}`), { died: true }));
            waiting = null;
        });
    };
    return {
        // the reply is (ok strings) or (error "text")
        async ask(request) {
            if (!child) start();
            errors = "";
            const reply = await new Promise((resolve, reject) => { waiting = { resolve, reject }; child.stdin.write(request + "\n"); });
            const strings = (reply.match(/"(?:\\.|[^"\\])*"/g) || []).map(s => JSON.parse(s.replace(/\\x([0-9a-f]+);/gi, (m, h) => "\\u" + h.padStart(4, "0"))));
            if (!reply.startsWith("ok")) throw new Error(`${strings[0] ?? reply}\n${errors}`.trim());
            return strings;
        },
        stop() { if (child) { child.stdin.end(); child = null; } },
    };
}

// ---- files
const filesUnder = dir => fs.existsSync(dir) ? fs.readdirSync(dir, { withFileTypes: true }).flatMap(e => e.isDirectory() ? filesUnder(path.join(dir, e.name)) : [path.join(dir, e.name)]) : [];
// a file takes the place of another in one step. Where the system refuses that while the other is open (Windows), the same bytes may stay
function place(from, to) {
    for (let tries = 0; ; tries++) {
        try { fs.renameSync(from, to); return; }
        catch (e) {
            if (fs.existsSync(to) && fs.readFileSync(to).equals(fs.readFileSync(from))) { fs.unlinkSync(from); return; }
            if (tries === 50 || !["EPERM", "EACCES", "EBUSY"].includes(e.code)) throw e;
            Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 20);
        }
    }
}

export async function compile(files, { dir, cache, std, jobs, driver, log = () => {} }) {
    dir = path.resolve(dir); cache = path.resolve(cache); std = path.resolve(std || path.join(dir, "std"));
    driver = path.resolve(driver || [path.join(dir, "gxc-driver.ss"), path.join(here, "../web/gxc-driver.ss")].find(fs.existsSync));
    const out = path.join(cache, "out"), made = path.join(cache, "made"), staging = path.join(cache, "stage", process.pid + "-" + crypto.randomBytes(4).toString("hex"));
    for (const d of [out, made, staging]) fs.mkdirSync(d, { recursive: true });
    const wasm = fs.statSync(path.join(dir, "gxc.wasm")), image = digest(`${wasm.size} ${wasm.mtimeMs}`, fs.readFileSync(driver));

    const all = new Map();                          // file -> { file, needs, users, key, state }
    const visit = file => {
        let m = all.get(file);
        if (m) return m;
        const text = fs.readFileSync(file, "utf8");
        all.set(file, m = { file, text, needs: new Set(), users: new Set(), state: "waiting", tries: 0, key: null });
        const included = [];
        for (const f of imports(text, file, std, included)) { visit(f).users.add(m); m.needs.add(all.get(f)); }
        for (const f of included) if (fs.existsSync(f)) m.text += "\0" + f + "\0" + fs.readFileSync(f, "utf8");
        return m;
    };
    for (const f of files) visit(path.resolve(f));
    const keyOf = (m, above = new Set()) => {
        if (m.key) return m.key;
        if (above.has(m)) return "a circle";
        above.add(m);
        const key = digest(image, m.file, m.text, ...[...m.needs].map(n => keyOf(n, above)).sort());
        above.delete(m);
        return m.key = key;
    };
    const record = m => path.join(made, digest(m.file).slice(0, 32) + ".json");
    for (const m of all.values()) {
        keyOf(m);
        try {
            const r = JSON.parse(fs.readFileSync(record(m), "utf8"));
            if (r.key === m.key && r.files.every(f => fs.existsSync(path.join(out, f)))) m.state = "done";
        } catch (e) { /* not made */ }
    }
    // what has the longest way of others behind it comes first
    const weights = new Map(), weight = (m, above = new Set()) => {
        if (weights.has(m)) return weights.get(m);
        if (above.has(m)) return 0;
        above.add(m);
        const w = m.text.length + Math.max(0, ...[...m.users].map(u => weight(u, above)));
        above.delete(m); weights.set(m, w);
        return w;
    };

    const memory = process.availableMemory?.() || os.freemem();
    jobs ||= Math.max(1, Math.min(os.availableParallelism?.() || os.cpus().length, Math.floor(memory * 0.7 / perWorker), most));
    const failed = [], idle = [], workers = [];
    let running = 0, compiled = 0, spawned = 0;
    const snapshot = () => filesUnder(path.join(cache, "snapshot")).some(f => f.endsWith(".snapshot"));

    async function one(m, w, staged) {
        const before = new Set([...all.values()].filter(x => x.state === "done" || x.state === "failed").map(x => x.file));
        await w.ask(`(compile ${scheme(m.file)} ${scheme(staged)})`);
        // what it has really imported: a source that was not made before it, which the text did not show
        const [, ...found] = await w.ask(`(info ${scheme(m.file)} #f)`);
        const missed = found.filter(f => f.endsWith(".ss") && fs.existsSync(f) && !before.has(path.resolve(f))).map(f => visit(path.resolve(f))).filter(n => !m.needs.has(n));
        if (missed.length) { for (const n of missed) { m.needs.add(n); n.users.add(m); keyOf(n); } return false; }
        const files = filesUnder(staged).map(f => path.relative(staged, f)).sort((a, b) => a.endsWith(".ssi") - b.endsWith(".ssi"));
        for (const f of files) { fs.mkdirSync(path.dirname(path.join(out, f)), { recursive: true }); place(path.join(staged, f), path.join(out, f)); }
        const temporary = path.join(staging, "record" + compiled);
        fs.writeFileSync(temporary, JSON.stringify({ file: m.file, key: m.key, files }));
        place(temporary, record(m));
        return true;
    }

    await new Promise(resolve => {
        const next = () => {
            const waiting = [...all.values()].filter(m => m.state === "waiting");
            let ready = waiting.filter(m => [...m.needs].every(n => n.state === "done" || n.state === "failed"));
            // a circle in what the texts say (imports of another target) is broken where least is missing
            if (!ready.length && !running && waiting.length) ready = [waiting.sort((a, b) => a.needs.size - b.needs.size)[0]];
            ready.sort((a, b) => weight(b) - weight(a));
            // the first worker makes the checkpoint before the others start from it
            const now = snapshot() || compiled ? jobs : 1;
            while (ready.length && running < now) {
                const m = ready.shift(), w = idle.pop() || (spawned++, workers.push(worker({ dir, std, cache, driver })), workers.at(-1));
                const staged = path.join(staging, "job" + compiled + "-" + running + "-" + m.tries);
                fs.mkdirSync(staged, { recursive: true });
                m.state = "running"; running++;
                const started = performance.now();
                one(m, w, staged).then(whole => {
                    m.state = whole ? "done" : "waiting";
                    if (whole) { compiled++; log(m.file, performance.now() - started); }
                    idle.push(w);
                }, e => {
                    // a worker that died, or was killed: once more, with another one
                    if (e.died && !m.tries++) m.state = "waiting";
                    else { m.state = "failed"; failed.push({ file: m.file, error: e.message }); }
                    if (!e.died) idle.push(w);
                }).finally(() => { running--; fs.rmSync(staged, { recursive: true, force: true }); next(); });
            }
            if (!running && ![...all.values()].some(m => m.state === "waiting")) resolve();
        };
        next();
    });
    for (const w of workers) w.stop();
    fs.rmSync(staging, { recursive: true, force: true });
    return { modules: all.size, compiled, failed, jobs, workers: spawned, out };
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
    let args = process.argv.slice(2), jobs;
    if (args[0] === "-j") { jobs = +args[1]; args = args.slice(2); }
    const [dir, cache, ...files] = args;
    if (!files.length) { console.error("usage: node pool.mjs [-j N] DIR CACHE file.ss ..."); process.exit(1); }
    const started = performance.now();
    const result = await compile(files, { dir, cache, jobs, std: process.env.GXC_STD, log: process.env.GXC_POOL_LOG ? (f, ms) => console.log(`${Math.round(ms)} ${f}`) : undefined });
    for (const f of result.failed) console.error(`${f.file}: ${f.error.split("\n").slice(0, 4).join("\n")}`);
    console.log(`${result.compiled} of ${result.modules} modules compiled by ${result.workers} of at most ${result.jobs} workers in ${((performance.now() - started) / 1000).toFixed(1)} s`);
    process.exit(result.failed.length ? 1 : 0);
}
