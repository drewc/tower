// gerbil web's modules compiled by gxc as WebAssembly instead of gerbil-scheme's compiler in JavaScript: a trial, behind --gxc DIR. DIR has
// gxc.wasm and gxc.js (Gerbil's expander and compiler as one program that starts from a checkpoint), Tower's tower.js and snapshot.mjs, and lib/,
// the compiled core of Gerbil (lib/gerbil). std is compiled from its sources as it is imported. One process stays and is asked for what is needed:
// gxc-driver.ss reads the requests. What it made is kept in cache, and a module is compiled again only when its text or that of one that it imports
// has changed: then a start with nothing changed does not start the compiler at all.
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { spawn } from "node:child_process";
import { pathToFileURL } from "node:url";
import paths from "./gxc-paths.cjs";

const scheme = text => JSON.stringify(text);        // a text as a Scheme string
const named = file => scheme(paths.inside(file));     // a file name as the compiler knows it (gxc-paths.cjs)
const digest = (...parts) => { const hash = crypto.createHash("sha256"); for (const p of parts) hash.update(p).update("\0"); return hash.digest("hex"); };

// the phase of the code in the file of this name, as gxc names them: that of macros is after 0, and so are the types of a phase (foo~0~types)
function phaseOf(name) {
    const parts = name.split("~").slice(1), types = /^types(-\d+)?$/.test(parts.at(-1)) && /^\d+$/.test(parts.at(-2));
    const phase = parts.filter(part => /^\d+$/.test(part)).pop();
    return phase === undefined ? 0 : Number(phase) + (types ? 1 : 0);
}

export function createGxc({ dir, std, cache }) {
    dir = path.resolve(dir);
    const out = path.join(cache, "out"), noted = path.join(cache, "modules.json");
    const image = digest(`${fs.statSync(path.join(dir, "gxc.wasm")).size} ${fs.statSync(path.join(dir, "gxc.wasm")).mtimeMs}`, ...["gxc-driver.ss", "gxc-paths.cjs"].map(name => fs.readFileSync(path.join(import.meta.dirname, name))));
    fs.mkdirSync(out, { recursive: true });
    fs.mkdirSync(path.join(cache, "warm/out"), { recursive: true });
    fs.writeFileSync(path.join(cache, "warm/w.ss"), "(export)\n(def (w x) x)\n");
    let kept;                   // file -> { id, imports, key }
    try { const note = JSON.parse(fs.readFileSync(noted, "utf8")); if (note.image === image) kept = note.modules; } catch (e) { /* none yet */ }
    kept ||= {};
    let child, waiting, talk = "", errors = "";
    const textImports = import(pathToFileURL(path.join(dir, "pool.mjs")).href).then(pool => pool.imports);

    function start() {
        const warm = path.join(cache, "warm");
        const names = "gxc#compile-module gx#import-module gx#current-compilation-target gx#current-expander-compiling?";
        fs.writeFileSync(path.join(warm, "warm.ss"), `(extern namespace: #f ${names})\n` +
            `(parameterize ((gx#current-compilation-target 'js) (gx#current-expander-compiling? #t)) (gx#import-module ${named(path.join(warm, "w.ss"))} #t)\n` +
            `  (gxc#compile-module ${named(path.join(warm, "w.ss"))} [output-dir: ${named(path.join(warm, "out"))} target: 'js keep-scm: #t generate-ssxi: #t invoke-gsc: #f optimize: #t]))\n`);
        const load = [out, path.join(dir, "lib"), path.dirname(path.resolve(std)), ...(process.env.GERBIL_LOADPATH || "").split(path.delimiter)];
        const env = { ...process.env, GERBIL_PATH: paths.inside(path.join(cache, "home")), GERBIL_HOME: paths.inside(dir), GERBIL_GSC: "true",
            TOWER_GXC_WARM: paths.inside(path.join(warm, "warm.ss")), GERBIL_LOADPATH: load.filter(Boolean).map(at => paths.inside(at)).join(":"), TOWER_GXC_PATHS: "1", TOWER_GXC_CWD: paths.inside(process.cwd()) };
        const flags = process.versions.bun ? [] : ["--stack-size=50000"];
        child = spawn(process.execPath, [...flags, "--require", path.join(dir, "std-test-locks.js"),
            "--require", path.join(import.meta.dirname, "gxc-paths.cjs"), path.join(dir, "snapshot.mjs"), path.join(cache, "snapshot"),
            path.join(dir, "gxc.wasm"), paths.inside(path.join(import.meta.dirname, "gxc-driver.ss"))], { env, stdio: ["pipe", "pipe", "pipe"] });
        const self = child;
        child.stderr.on("data", data => errors = (errors + data).slice(-4000));
        child.stdout.setEncoding("utf8").on("data", data => {
            talk += data;
            for (let end; (end = talk.indexOf("\n")) >= 0; talk = talk.slice(end + 1)) {
                const line = talk.slice(0, end);
                if (line.startsWith("@")) { waiting?.resolve(line.slice(1)); waiting = null; }
                else if (line) errors = (errors + line + "\n").slice(-4000);
            }
        });
        child.on("exit", status => {
            if (child !== self) return;
            child = null;
            waiting?.reject(new Error(paths.message(`gxc ended with status ${status}: ${errors}`)));
            waiting = null;
        });
        // it keeps node running only while it is asked something
        for (const handle of [child, child.stdin, child.stdout, child.stderr]) handle.unref?.();
    }

    // one request at a time, as the replies have nothing that says whose they are (visit() asks for the imports of a module all at once)
    let asked = Promise.resolve();
    function ask(request) {
        const reply = asked.then(() => askNow(request));
        asked = reply.catch(() => {});
        return reply;
    }
    // the reply is (ok strings) or (error "text")
    async function askNow(request) {
        if (!child) start();
        child.ref();
        child.stdout.ref?.();
        errors = "";
        try {
            const reply = await new Promise((resolve, reject) => { waiting = { resolve, reject }; child.stdin.write(request + "\n"); });
            const strings = (reply.match(/"(?:\\.|[^"\\])*"/g) || []).map(s => JSON.parse(s.replace(/\\x([0-9a-f]+);/gi, (m, h) => "\\u" + h.padStart(4, "0"))));
            if (!reply.startsWith("ok")) {
                const [text, file, line, column] = strings;
                throw Object.assign(new Error(paths.message(`${text ?? reply}\n${errors}`.trim())), file && { file: paths.outside(file), line: Number(line), column: Number(column) });
            }
            return strings;
        } finally {
            child?.unref();
            child?.stdout.unref?.();
        }
    }

    // One name for one file, the first that it had: a folder behind a link (macOS's /var is /private/var) gives the text's imports one and the
    // expander's another, and the module would be compiled, and listed, under both
    const names = new Map();
    const oneName = file => {
        if (!fs.existsSync(file)) return file;
        const true_ = fs.realpathSync(file), first = names.get(true_);
        // (a first name that was a link may since lead elsewhere)
        if (first === undefined || !fs.existsSync(first) || fs.realpathSync(first) !== true_) names.set(true_, file);
        return names.get(true_);
    };
    const info = async file => {
        const [id, ...imports] = await ask(`(info ${named(file)} #t)`);
        return { id, imports: imports.map(f => paths.outside(f)).filter(f => f.endsWith(".ss") && fs.existsSync(f)).map(oneName) };
    };
    const made = id => {
        const at = path.join(out, path.dirname(id)), base = path.basename(id);
        return fs.existsSync(at) ? fs.readdirSync(at).filter(n => n === base + ".scm" || n.startsWith(base + "~") && n.endsWith(".scm"))
            .map(n => [path.join(path.dirname(id), n.slice(0, -4)).replaceAll("\\", "/"), path.join(at, n)]) : [];
    };

    // file and all that it imports, compiled in the order of the imports; seen: file -> { id, key }
    async function visit(file, seen) {
        if (seen.has(file)) return seen.get(file);
        seen.set(file, { key: "a circle" });
        const text = fs.readFileSync(file);
        // one after the other: a module is compiled after all that it imports, or gxc has no types of theirs. (All at once, a module that two import
        // was "a circle" to the second, which did not wait for it.)
        const keyOf = async imports => {
            const keys = [];
            for (const f of imports) keys.push(fs.existsSync(f) ? (await visit(f, seen)).key : "gone");
            return digest(text, ...keys);
        };
        const old = kept[file];
        let { id, imports } = old || {};
        imports = imports?.map(oneName);
        let key = old && await keyOf(imports);
        if (!old || key !== old.key || !made(id).length) {
            try {
                // what it imports is made before the expander reads it: else it reads that from its source, for good, and has no types of it. What the
                // text says (pool.mjs reads it) comes first; what only the expander finds is made then, and the module read again.
                let before = new Set((await textImports)(text.toString(), file, path.resolve(std), []).map(oneName));
                for (;;) {
                    await keyOf([...before]);
                    // expanded anew: this process may have read it, as it was, for a module that imports it
                    ({ id, imports } = await info(file));
                    const missed = imports.filter(f => !before.has(f) && !seen.has(f));
                    if (!missed.length) break;
                    for (const f of missed) before.add(f);
                }
                key = await keyOf(imports);
                await ask(`(compile ${named(file)} ${named(out)})`);
            } catch (e) { if (!e.named) { e.message = `${file}: ${e.message}`; e.named = true; } delete kept[file]; throw e; }
            kept[file] = { id, imports, key };
        }
        const found = { id, key, imports };
        seen.set(file, found);
        return found;
    }

    let last = Promise.resolve();
    async function compileNow(file) {
        const seen = new Map();
        const { id } = await visit(file, seen);
        fs.writeFileSync(noted, JSON.stringify({ image, modules: kept }));
        // only the code that runs: that of later phases is for the expander
        const code = Object.fromEntries(made(id).filter(([name]) => phaseOf(name) === 0).map(([name, at]) => [name, fs.readFileSync(at, "utf8")]));
        return { id, dependencies: [...seen.keys()].filter(f => f !== file), scheme: code };
    }
    return {
        compile(file) { const next = last.then(() => compileNow(oneName(path.resolve(file)))); last = next.catch(() => {}); return next; },
        // starts the compiler, for a later compile not to wait for it
        // and reads the app's modules, which is most of the work of the first compile after a start that found all made
        warm() {
            last = last.then(async () => {
                for (const file of [path.join(cache, "warm/w.ss"), ...Object.keys(kept)])
                    if (fs.existsSync(file)) await ask(`(info ${named(file)} #f)`);
            }).catch(() => {});
            return last;
        },
        close() { child?.kill(); child = null; },
    };
}
