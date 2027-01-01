// link({ modules, entries, library }): a Gerbil web app from the Scheme that gxc made for the target js, to WebAssembly. Two programs in WebAssembly do
// it, with the text handed over here: link.wasm (../link.ss) and Tower's compiler (dist/compiler.wasm). No native tools.
import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import zlib from "node:zlib";
import { createRequire } from "node:module";
import { pathToFileURL } from "node:url";

const dist = path.join(import.meta.dirname, "dist"), at = (...p) => path.join(dist, ...p);
const require = createRequire(import.meta.url);
const load = (...p) => import(pathToFileURL(at(...p)).href);      // a path of Windows is not an address

const runtime = ["gambit", "util", "table", "control", "system", "c3", "mop", "mop-system-classes", "error", "interface", "hash", "thread",
                 "readtable", "repl", "loader", "init"].map(m => "gerbil/runtime/" + m + "~0");

// A library: a directory with id.scm or id.scm.br, or a function (id) => text | null | Promise
function reader(library) {
    if (typeof library === "function") return async id => (await library(id)) ?? null;
    if (!library) return async () => null;
    return async id => {
        const file = path.join(library, id + ".scm");
        if (fs.existsSync(file)) return fs.readFileSync(file, "utf8");
        if (fs.existsSync(file + ".br")) return zlib.brotliDecompressSync(fs.readFileSync(file + ".br")).toString("utf8");
        return null;
    };
}

// The modules that link-program may ask for, a few more than it does: the parts of each, and what its import() of a .ss file may mean
async function collect(modules, entries, library) {
    const found = new Map(), seen = new Set(), queue = [...runtime, "std/js", ...entries];
    const read = reader(library);
    while (queue.length) {
        const id = queue.pop();
        if (seen.has(id)) continue;
        seen.add(id);
        const text = Object.hasOwn(modules, id) ? String(modules[id]) : await read(id);
        if (text === null) continue;
        found.set(id, text);
        for (const m of text.matchAll(/\(load-module "([^"]*)"\)/g)) queue.push(m[1]);
        for (const m of text.matchAll(/import\((?:\\"|')(\.\.?\/[^"'\\]*)\.ss/g)) {
            const name = path.posix.normalize(path.posix.join(path.posix.dirname(id), m[1]));
            queue.push(name, path.posix.basename(name));
        }
    }
    return found;
}

let linker, compiler;

async function loadLinker() {
    const before = globalThis.tower;
    globalThis.towerEmbed = true;
    try {
        require(at("link", "tower.js"));
        const run = globalThis.tower, module = await WebAssembly.compile(fs.readFileSync(at("link", "link.wasm")));
        return { run, module, js: await load("link", "link.mjs"), cold: fs.readFileSync(at("link", "link.cold.wasm")) };
    } finally { delete globalThis.towerEmbed; if (before === undefined) delete globalThis.tower; else globalThis.tower = before; }
}

async function runLinker(found, entries) {
    const { run, module, js, cold } = await (linker ||= loadLinker());
    const files = new Map([["/work/program.cold.wasm", cold]]), said = [], decoder = new TextDecoder(), errors = [];
    for (const [id, text] of found) files.set("/work/in/" + id + ".scm", text);
    const result = await run(module, {
        args: ["--json", "in", ...entries], directory: "/work", files, js, cold: "/work/program.cold.wasm",
        write: (fd, bytes) => (fd === 1 ? said : errors).push(decoder.decode(bytes, { stream: true })),
    });
    if (result.status !== 0) throw new Error("the link step failed: " + errors.join(""));
    return JSON.parse(said.join(""));
}

let parts;
async function compilerParts() {
    const { createCompiler, readLibrary } = await load("compiler.mjs");
    const libraryFiles = await readLibrary(at("lib"));
    for (const name of fs.readdirSync(at("work"))) libraryFiles["./" + name] = fs.readFileSync(at("work", name));
    const compilerWasm = await WebAssembly.compile(fs.readFileSync(at("compiler.wasm")));
    return more => createCompiler({ compilerWasm, libraryFiles, ...more });
}
async function loadCompiler() {
    return (await (parts ||= compilerParts()))({ options: { gambit: true, level: "small", hashedNames: true } });
}

// An open build, for a page on this machine that changes: a base, which is Gerbil's runtime and std and loads the app's modules, and each module
// compiled for it on its own. kept, an object of the caller's, holds what was made: only what has other text than the last time is compiled. A
// change of a module that another one's code depends on (a macro, what gxc inlines) changes the text that gxc makes of that one, so it is
// compiled, too; all else that could matter is in the base's text, and then all is made anew. null: this program cannot be built so.
const OPEN_IMPORTS = "(import (scheme base) (scheme char) (scheme cxr) (scheme file) (scheme process-context) (scheme case-lambda) (gambit) " +
    "(except (gambit-syntax) include) (only (tower core) %import-modules))\n";
const APP_INCLUDE = /^\(include "modules\/(?!gerbil\/|std\/)([^"]*)~0\.scm"\)$/;

async function compileOpen(linked, inputs, kept) {
    const base = [], modules = [];
    for (const line of linked.program.split("\n")) {
        const app = APP_INCLUDE.exec(line);
        // a part of a module: element~1 and the like are of macros and not here; a name with "-" for "/" must still be one module's
        if (app) modules.push({ id: app[1], name: "module-" + app[1].replaceAll("/", "-"), text: line + "\n", file: `modules/${app[1]}~0.scm` });
        else base.push(line);
    }
    if (!modules.length || new Set(modules.map(m => m.name)).size !== modules.length) return null;
    const load = `(%import-modules (list ${modules.map(m => `(string->utf8 "${m.name}.wasm")`).join(" ")}))\n`;
    const text = OPEN_IMPORTS + base.join("\n") + "\n" + load;
    const own = new Set(modules.map(m => m.file));
    const digest = (...all) => { const hash = crypto.createHash("sha256"); for (const x of all) hash.update(x).update("\0"); return hash.digest("hex"); };
    const baseKey = digest(text, ...Object.entries(inputs).filter(([name]) => !own.has(name)).flat());
    const create = await (parts ||= compilerParts()), said = [];
    const run = async (compiler, program, options) => {
        const made = await compiler.compile(program, options);
        if (!made.ok) throw Object.assign(new Error("the compiler refused it"), { diagnostics: made.diagnostics });
        said.push(...made.diagnostics);
        return made.files;
    };
    if (kept.baseKey !== baseKey) {
        const compiler = await create({ options: { gambit: true, level: "small" } });
        const files = await run(compiler, text, { name: "app", files: inputs, args: ["--with-modules"] });
        Object.assign(kept, { baseKey, base: files, compiler: await create({ base: files["app.wasm"], options: { gambit: true, level: "small" } }),
            modules: new Map() });
    }
    const compiled = [];
    for (const module of modules) {
        const key = digest(inputs[module.file]);
        if (kept.modules.get(module.name)?.key !== key) {
            const files = await run(kept.compiler, module.text, { name: module.name, files: { [module.file]: inputs[module.file] } });
            kept.modules.set(module.name, { key, files });
            compiled.push(module.id);
        }
    }
    const made = { ...kept.base };
    for (const module of modules) Object.assign(made, kept.modules.get(module.name).files);
    return { made, said, compiled };
}

// split: false makes no cold file: one file of what runs at the start and later, which compiles faster: for a page on this machine.
// keep: a directory that gets what the compiler is given, to compile it with native tools as well
// coldList: a file, or its text, of the procedures that the app runs, as a recording build of it says (below). With it the first file has what that
// list names and what the start of our own app ran (dist/hot.txt): "hot" is what either says ran. All else goes into the second file.
// coldRecord: true: a build that records. The page has globalThis.towerColdList(), which gives the list of what has run by then; node writes it to
// $TOWER_PROFILE at its end.
// functionNames: true: the procedures keep their names, so that the coldTrace option of tower() says which one a start waits for.
function coldOf(coldList) {
    if (coldList === undefined) return fs.readFileSync(at("cold.txt"));
    const text = typeof coldList === "string" && coldList.includes("\n") ? coldList : fs.readFileSync(coldList, "utf8");
    // the bare %main is the program itself
    const own = text.split(/\r?\n/).filter(line => line && line !== "%main" && line !== "!%main");
    return [...new Set([...own, ...fs.readFileSync(at("hot.txt"), "utf8").split("\n").filter(Boolean)])].join("\n") + "\n";
}
export async function link({ modules, entries, library, keep, split = true, open, coldList, coldRecord = false, functionNames = false }) {
    let last = performance.now();
    const timings = {}, took = name => { const now = performance.now(); timings[name] = now - last; last = now; };
    const found = await collect(modules, entries, library);
    took("collect");
    const linked = await runLinker(found, entries);
    took("link");
    const { warnings, errors } = linked, manifest = JSON.parse(linked.manifest);
    const nothing = { files: [], manifest, preload: [], imports: [], warnings, errors };
    if (errors.length) return nothing;
    const inputs = { "cold.txt": coldOf(coldList) };
    for (const { name, module } of linked.includes) inputs[name] = found.get(module);
    if (linked.files) inputs["app.files"] = linked.files;
    if (keep)
        for (const [name, text] of Object.entries({ "app.scm": linked.program, ...inputs })) {
            fs.mkdirSync(path.dirname(path.join(keep, name)), { recursive: true });
            fs.writeFileSync(path.join(keep, name), text);
        }
    // open: a program that imports files when they are asked for is not built so yet; and what the open build refuses, the sealed one is asked about
    // and it says why: sealed
    let opened = null, sealed;
    if (open && linked.files) sealed = "the program imports files when they are asked for";
    else if (open) {
        try {
            opened = await compileOpen(linked, inputs, open);
            if (!opened) sealed = "its modules cannot be told apart from what is under them";
        } catch (e) {
            if (!e.diagnostics) throw e;
            const error = e.diagnostics.find(d => d.severity === "error") ?? e.diagnostics[0];
            sealed = error ? String(error.message ?? error) : e.message;
        }
    }
    if (opened) {
        took("compile");
        const kind = name => name.endsWith(".js") ? "js" : name.endsWith(".wasm") ? "wasm" : "data";
        const files = Object.keys(opened.made).filter(name => !name.endsWith(".json")).sort()
            .map(name => ({ fileName: name, source: opened.made[name], kind: kind(name) }));
        return { files, manifest, preload: ["app.wasm"], script: "app.js", compiled: opened.compiled,
            imports: linked.imports.map(({ file, ...i }) => ({ ...i, fileName: "app.wasm" })), warnings, errors, timings };
    }
    const made = await (await (compiler ||= loadCompiler())).compile(linked.program,
        { name: "app", files: inputs, ...(split && !coldRecord && { coldList: "cold.txt" }), ...(linked.files && { fileList: "app.files" }),
            args: [...(coldRecord ? ["--cold-record"] : []), ...(functionNames ? ["--function-names"] : [])] });
    took("compile");
    const said = made.diagnostics.map(d => ({ module: d.file ?? null, importer: null, message: d.message, severity: d.severity }));
    if (!made.ok) return { ...nothing, errors: said.filter(d => d.severity === "error").map(({ severity, ...d }) => d) };
    const program = JSON.parse(new TextDecoder().decode(made.files["app.json"])).program, stem = program.slice(0, -".wasm".length);
    const kind = name => name.endsWith(".js") ? "js" : name.endsWith(".wasm") ? "wasm" : "data";
    const files = Object.keys(made.files).filter(name => name !== "app.json").sort()
        .map(name => ({ fileName: name, source: made.files[name], kind: kind(name) }));
    if (Object.keys(manifest.modules).length)
        files.push({ fileName: stem + ".files.json", source: new TextEncoder().encode(linked.manifest), kind: "data" });
    const has = name => name in made.files;
    return {
        files, manifest, preload: [program, stem + ".cold.wasm"].filter(has), script: stem + ".js", sealed,
        imports: linked.imports.map(({ file, ...i }) => ({ ...i, fileName: file === null ? program : stem + "." + file + ".wasm" })),
        warnings: [...warnings, ...said.filter(d => d.severity !== "error").map(({ severity, ...d }) => d)], errors, timings,
    };
}
