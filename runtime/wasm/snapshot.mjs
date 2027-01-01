// snapshot.mjs -- a program that was built with --snapshot starts from where an earlier run of it had come: its memory and globals, as the run saved them
// when it called (%wasm-checkpoint). For a program whose start is long and the same each time, as a compiler's. node and bun.
//
//     node snapshot.mjs DIRECTORY program.wasm argument ...
//
// DIRECTORY is a cache: made when there is nothing that fits, and anything unexpected there (missing, short, another digest, no room) means an ordinary
// start, said only to the file that TOWER_SNAPSHOT_LOG names. What fits: the same program, tower.js, format and engine, every file that the saved
// run had read, unchanged, and none where it had looked for one and found nothing (a new file earlier on a load path). TOWER_SNAPSHOT_KEY adds what else it depends on, as the environment variables that choose those files.
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { createRequire } from "node:module";

const format = 2, page = 65536;
const [directory, program, ...args] = process.argv.slice(2);
const require = createRequire(import.meta.url), loader = require.resolve("./tower.js");
const log = text => { const file = process.env.TOWER_SNAPSHOT_LOG; if (file) try { fs.appendFileSync(file, text + "\n"); } catch (e) { /* no log */ } };
const digest = (...parts) => { const h = crypto.createHash("sha256"); for (const p of parts) h.update(p); return h.digest("hex"); };

// The files that are read until the program is saved: what was in them then is what the memory holds. And the names that were not there
const read = new Set(), absent = new Set();
let watching = true;
const open = fs.openSync, exists = fs.existsSync;
const missed = (file, e) => { if (watching && typeof file !== "number" && (e === undefined || e.code === "ENOENT" || e.code === "ENOTDIR")) absent.add(path.resolve(String(file))); };
const watched = call => (file, ...rest) => {
    let result;
    try { result = call(file, ...rest); }
    catch (e) { missed(file, e); throw e; }
    if (result === undefined || result === false) missed(file);
    return result;
};
for (const name of ["statSync", "lstatSync", "existsSync", "accessSync"]) {
    const call = fs[name];
    fs[name] = name === "accessSync" ? (file, ...rest) => { try { call(file, ...rest); } catch (e) { missed(file, e); throw e; } } : watched(call);
}
fs.openSync = (file, flags, ...rest) => {
    let fd;
    try { fd = open(file, flags, ...rest); }
    catch (e) { missed(file, e); throw e; }
    if (watching && (flags === 0 || flags === "r" || flags === undefined)) read.add(path.resolve(String(file)));
    return fd;
};
const fileDigest = file => { try { return fs.statSync(file).isFile() ? digest(fs.readFileSync(file)) : null; } catch (e) { return null; } };

let key;
try {
    const bodies = program.replace(/\.wasm$/, "") + ".js";
    key = digest(fs.readFileSync(program), fs.existsSync(bodies) ? fs.readFileSync(bodies) : "", fs.readFileSync(loader), String(format), process.versions.node, process.versions.bun || "", process.arch,
        process.env.GERBIL_HOME || "", process.env.GERBIL_PATH || "", process.env.GERBIL_LOADPATH || "",      // where a Gerbil compiler's files are
        process.env.TOWER_SNAPSHOT_KEY || "").slice(0, 32);
} catch (e) { log("no key: " + e.message); }

// The file: the length of a line of JSON, that line, then the pages that hold something, and their digest is in the line
const restoreState = () => {
    const file = path.join(directory, key + ".snapshot");
    let fd;
    try {
        fd = open(file, "r");
        const full = (buffer, at) => { for (let n = 0; n < buffer.length;) { const k = fs.readSync(fd, buffer, n, buffer.length - n, at + n); if (!k) throw new Error("short"); n += k; } return buffer; };
        const length = full(Buffer.alloc(4), 0).readUInt32LE(0);
        if (length > 1 << 24) throw new Error("not a checkpoint");
        const head = JSON.parse(full(Buffer.alloc(length), 4).toString());
        if (head.format !== format || head.key !== key) throw new Error("another format or program");
        for (const [name, d] of head.files) if (fileDigest(name) !== d) throw new Error("changed: " + name);
        for (const name of head.absent) if (exists(name)) throw new Error("changed, new: " + name);
        const bytes = full(Buffer.alloc(head.bytes), 4 + length);
        if (digest(bytes) !== head.digest) throw new Error("another digest");
        fs.closeSync(fd);
        return { size: head.size, globals: head.globals, texts: head.texts,
            read: memory => { let at = 0; for (const [from, to] of head.ranges) { memory.set(bytes.subarray(at, at + (to - from) * page), from * page); at += (to - from) * page; } } };
    } catch (e) {
        if (fd !== undefined) try { fs.closeSync(fd); } catch (x) { /* gone */ }
        log((e.code === "ENOENT" ? "none yet" : "not used: " + e.message));
        return null;
    }
};

// Each is tens of megabytes: the newest three stay, and what an ended process had not finished goes after an hour
const prune = () => {
    try {
        const all = fs.readdirSync(directory).filter(f => /^[0-9a-f]{32}\..*(snapshot|tmp)$/.test(f)).map(f => [path.join(directory, f), fs.statSync(path.join(directory, f)).mtimeMs]);
        const old = [...all.filter(f => f[0].endsWith(".snapshot")).sort((a, b) => b[1] - a[1]).slice(3), ...all.filter(f => f[0].endsWith(".tmp") && Date.now() - f[1] > 36e5)];
        for (const [file] of old) fs.unlinkSync(file);
    } catch (e) { log("not pruned: " + e.message); }          // another process may have done it
};

const take = (state, held) => {
    watching = false;
    if (!state) { log("not taken, JavaScript holds: " + held.join(", ")); return; }
    const temporary = path.join(directory, key + "." + process.pid + "." + crypto.randomBytes(4).toString("hex") + ".tmp");
    try {
        const m = state.memory, ranges = [], zero = Buffer.alloc(page);
        for (let i = 0; i * page < m.length; i++)
            if (!zero.equals(m.subarray(i * page, (i + 1) * page))) {
                const last = ranges[ranges.length - 1];
                if (last && last[1] === i) last[1] = i + 1; else ranges.push([i, i + 1]);
            }
        const bytes = Buffer.concat(ranges.map(([from, to]) => m.subarray(from * page, to * page)));
        const files = [...read].map(f => [f, fileDigest(f)]).filter(f => f[1]);
        const missing = [...absent].filter(f => !exists(f));          // what the run has made since is its own
        const head = Buffer.from(JSON.stringify({ format, key, size: m.length, globals: state.globals, texts: state.texts, ranges, bytes: bytes.length, digest: digest(bytes), files, absent: missing }));
        const length = Buffer.alloc(4);
        length.writeUInt32LE(head.length);
        fs.mkdirSync(directory, { recursive: true });
        const fd = open(temporary, "wx");
        try { for (const part of [length, head, bytes]) fs.writeFileSync(fd, part); } finally { fs.closeSync(fd); }
        fs.renameSync(temporary, path.join(directory, key + ".snapshot"));
        log("saved " + bytes.length + " bytes, " + files.length + " files");
        prune();
    } catch (e) {
        log("not saved: " + e.message);
        try { fs.unlinkSync(temporary); } catch (x) { /* never made */ }
    }
};

if (key) {
    const state = restoreState();
    if (state) watching = false;
    globalThis.towerCheckpoint = state ? { restore: state } : { take };
}
process.argv.splice(2, process.argv.length - 2, program, ...args);
require(loader);
