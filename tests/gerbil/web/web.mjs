#!/usr/bin/env node
// gerbil web, a prototype, in JavaScript alone: no Gerbil, gxc, gsc or C compiler on the machine.
//
//     node web.mjs new FOLDER
//     node web.mjs preview [project] [-o dist] [--port N] [--host H]
//     node web.mjs build [project] [-o dist] [--gxc DIR | --no-gxc] [--runtime DIR --std DIR]
//     node web.mjs serve [project] [--port 8080] [--host 127.0.0.1] [--sealed] [--gxc DIR | --no-gxc] [--runtime DIR --std DIR]
//
// The project is a folder with index.html; its <script type="module" src="X"> is the app. What X imports of .ss files are the modules that the app
// starts with; its other imports stay JavaScript. gxc as WebAssembly compiles the modules when the package gerbil-gxc is installed, else
// gerbil-scheme does (gerbil-loader's compile, with its cache); link() of
// @mighty-gerbils/tower makes WebAssembly, and dist gets what a page needs. --runtime and --std: the sources of Gerbil's runtime (bootstrap) and std,
// until gerbil-scheme ships their Scheme. serve: the same, then over http on this machine; a file that is saved is built again and the page reloads, and
// an error of the build is shown in the terminal and on the page. serve makes
// an open build, to be fast: a base once, then only the changed modules anew (--sealed: as build does). A bundler's user has Vite and gerbil-loader instead.
import fs from "node:fs";
import path from "node:path";
import http from "node:http";
import net from "node:net";
import os from "node:os";
import crypto from "node:crypto";
import zlib from "node:zlib";
import { promisify } from "node:util";
import { createRequire } from "node:module";
import { pathToFileURL } from "node:url";

const usage = () => {
    console.error(`usage: gerbil-web new FOLDER
       gerbil-web serve [project] [--port N] [--host H] [--gxc DIR | --no-gxc]
       gerbil-web build [project] [-o dist] [--cold-list FILE] [--cold-record] [--trace-waits] [--gxc DIR | --no-gxc]
       gerbil-web preview [project] [-o dist] [--port N] [--host H]
and, where Gerbil's sources are not in the package: --runtime DIR --std DIR`);
    process.exit(2);
};


// Where a package of the project is, as node finds it from there
function findPackage(project, name) {
    // as the project finds it; else as we do, where the package manager keeps what gerbil-web depends on to itself
    for (const from of [path.join(project, "package.json"), import.meta.filename])
        for (const root of createRequire(from).resolve.paths(name) || [])
            if (fs.existsSync(path.join(root, name, "package.json"))) return path.join(root, name);
}
function packageOf(project, name) {
    const found = findPackage(project, name);
    if (found) return found;
    throw new Error(`gerbil web: ${name} is not installed: npm install -D ${name}`);
}
async function load(project, name, file) {
    const dir = packageOf(project, name);
    return { dir, module: await import(pathToFileURL(path.join(dir, file)).href) };
}

// Is file, every link in its path followed, the folder dir or in it?
function inside(dir, file) {
    const to = path.relative(fs.realpathSync(dir), fs.realpathSync(file));
    return to !== ".." && !to.startsWith(".." + path.sep) && !path.isAbsolute(to);
}
// The files of public/, which go to dist as they are: [name there, file]. A link that leads out of public/, or public/ out of the project, is left
// out, and leftOut hears of it: what is published or served is what is in that folder.
function publicFiles(project, leftOut = () => {}) {
    const root = path.join(project, "public"), found = [], seen = new Set();
    const walk = (dir, prefix) => {
        for (const name of fs.readdirSync(dir).sort()) {
            const file = path.join(dir, name), stat = fs.statSync(file, { throwIfNoEntry: false });
            if (!stat) continue;
            if (!inside(root, file)) { leftOut(file); continue; }
            if (stat.isFile()) found.push([prefix + name, file]);
            else if (stat.isDirectory() && !seen.has(fs.realpathSync(file))) { seen.add(fs.realpathSync(file)); walk(file, prefix + name + "/"); }
        }
    };
    if (fs.existsSync(root)) {
        if (inside(project, root)) walk(root, "");
        else leftOut(root);
    }
    return found;
}

// A build reads files and writes dist. What it read and wrote is noted with one digest, so that a build with nothing changed does nothing: the
// digest of all that was read, of this file and of the versions of the packages, without loading any of them.
function digestOf(project, options, files) {
    const hash = crypto.createHash("sha256");
    const add = (name, bytes) => hash.update(`${name}\0${bytes === null ? "-" : bytes.length}\0`).update(bytes ?? "");
    const read = file => { try { return fs.readFileSync(file); } catch { return null; } };
    add("options", JSON.stringify([options, process.env.GERBIL_LOADPATH ?? ""]));
    add("web.mjs", read(new URL(import.meta.url)));
    for (const name of options.gxc ? ["@mighty-gerbils/tower"] : ["gerbil-scheme", "gerbil-loader", "@mighty-gerbils/tower"])
        add(name, read(path.join(packageOf(project, name), "package.json")));
    // a package in work keeps its version: its two programs by size and time
    for (const file of ["dist/compiler.wasm", "dist/link/link.wasm"]) {
        const stat = fs.statSync(path.join(packageOf(project, "@mighty-gerbils/tower"), file));
        add(file, `${stat.size} ${stat.mtimeMs}`);
    }
    if (options.gxc) {
        const stat = fs.statSync(path.join(options.gxc, "gxc.wasm"));
        add("gxc.wasm", `${stat.size} ${stat.mtimeMs}`);
        for (const name of ["gxc.mjs", "gxc-driver.ss", "gxc-paths.cjs"]) add(name, read(path.join(import.meta.dirname, name)));
    }
    for (const [name, file] of publicFiles(project)) add("public/" + name, read(file));
    for (const file of files) add(file, read(file));
    return hash.digest("hex");
}
const noteOf = (project, dist) =>
    path.join(project, "node_modules/.cache/gerbil-web", crypto.createHash("sha256").update(dist).digest("hex").slice(0, 16) + ".json");
const readNote = file => { try { return JSON.parse(fs.readFileSync(file, "utf8")); } catch { return {}; } };
const unchanged = (dist, note, digest) => note.digest === digest && note.written.every(([name, size]) => {
    try { return fs.statSync(path.join(dist, name)).size === size; } catch { return false; }
});

// The files that a JavaScript file imports, by the text of its import lines
const IMPORTS = /^[ \t]*import\s+(?:[\w*{}\s,$]+?\s+from\s+)?(["'])([^"'\n]+)\1[ \t]*;?[ \t]*\r?$/gm;
const relative = name => name.startsWith("./") || name.startsWith("../");

function appOf(project) {
    const page = fs.readFileSync(path.join(project, "index.html"), "utf8");
    const tag = /<script\b[^>]*\btype=["']module["'][^>]*\bsrc=["']([^"']+)["'][^>]*>\s*<\/script>/.exec(page);
    if (!tag) throw new Error('gerbil web: index.html has no <script type="module" src="...">');
    const script = path.join(project, tag[1]), text = fs.readFileSync(script, "utf8");
    const entries = [], others = [];
    let rest = text;
    for (const m of text.matchAll(IMPORTS)) {
        const name = m[2];
        if (name.endsWith(".ss")) entries.push(path.resolve(path.dirname(script), name));
        else others.push(relative(name) ? path.resolve(path.dirname(script), name) : name);
        rest = rest.replace(m[0], "");
    }
    if (rest.replace(/\/\/[^\n]*|\/\*[\s\S]*?\*\//g, "").trim())
        throw new Error(`gerbil web: ${tag[1]} may only import, and comment: the prototype writes its own script`);
    return { page, tag: tag[0], script, entries, others };
}

// The compiler of a module to Gerbil's Scheme: gxc as WebAssembly (gxc.mjs), of --gxc DIR or the package gerbil-gxc; else gerbil-scheme's, through
// gerbil-loader
const gxcs = new Map();
async function compilerOf(project, options) {
    if (!options.gxc) {
        const loader = await load(project, "gerbil-loader", "dist/compile.js");
        return file => loader.module.compile(file, { target: "wasm" });
    }
    if (!gxcs.has(project)) {
        const { createGxc } = await import("./gxc.mjs");
        gxcs.set(project, createGxc({ dir: options.gxc, std: options.std, cache: process.env.GERBIL_WEB_GXC_CACHE || path.join(project, "node_modules/.cache/gerbil-web/gxc") }));
    }
    const gxc = gxcs.get(project);
    return file => gxc.compile(file);
}

// An error as the terminal and the page show it. One that says where it is (file, line, column, from 1, the column in characters: gxc.mjs, and
// gerbil-scheme from its branch scheme-error-location): the place first, the line with a mark under the column, then what is wrong. Else its text.
function describe(e) {
    if (!(e.file && e.line)) return e.message;
    // of the compiler's report, what says what is wrong: not its head, the place again, or the backtrace
    const what = e.message.split("\n--- continuation backtrace")[0].split("\n").filter(l => l.trim() && !/\*\*\* ERROR IN /.test(l) && !/\.ss: *$/.test(l))
        .map(l => l.replace(/^--- /, "")).join("\n");
    let line;
    try { line = fs.readFileSync(e.file, "utf8").split(/\r\n|\n|\r/)[e.line - 1]; } catch { /* not a file of this machine */ }
    const shown = path.relative(process.cwd(), e.file);
    const at = `${shown && !shown.startsWith("..") ? shown : e.file}:${e.line}:${e.column}: error`;
    if (line === undefined || !line.trim()) return `${at}\n${what}`;
    // tabs stay tabs under the line, so that the mark is under its column whatever their width
    const under = Array.from(line).slice(0, e.column - 1).map(c => c === "\t" ? "\t" : " ").join("");
    return `${at}\n  ${line}\n  ${under}^\n${what}`;
}

// What it read is added to read, which keeps it when the build fails, too. serving: no sizes, and nothing is noted.
async function build(project, dist, options, read = new Set(), serving = false, open = undefined) {
    const times = {};
    let last = performance.now();
    const began = last, clock = Date.now(), noted = noteOf(project, dist), note = readNote(noted);
    if (!serving && note.files && unchanged(dist, note, digestOf(project, options, note.files))) {
        console.log(`nothing changed: ${dist} is as it was (${((performance.now() - began) / 1000).toFixed(2)} s)`);
        return;
    }
    read.add(path.join(project, "index.html"));
    // the compiler and std take long the first time: say that something happens
    if (!fs.existsSync(path.join(project, "node_modules/.cache", options.gxc ? "gerbil-web/gxc" : "gerbil-loader")))
        console.log("gerbil web: compiling; the first build of a project takes some tens of seconds");
    const took = name => { const now = performance.now(); times[name] = (times[name] || 0) + now - last; last = now; };
    const compile = await compilerOf(project, options), tower = await load(project, "@mighty-gerbils/tower", "index.js");
    took("start");

    // The app's modules, and those that they import
    const app = appOf(project), modules = {}, names = new Map(), ids = new Map(), queue = [...app.entries], seen = new Set();
    read.add(app.script);
    while (queue.length) {
        const file = queue.shift();
        if (seen.has(file)) continue;
        seen.add(file);
        const compiled = await compile(file);
        for (const source of [file, ...compiled.dependencies]) read.add(source);
        Object.assign(modules, compiled.scheme);
        names.set(compiled.id, file);
        ids.set(file, compiled.id);          // two names of one file have one id
        for (const other of compiled.dependencies) if (other.endsWith(".ss") && fs.existsSync(other) && !(options.gxc && inside(options.std, other))) queue.push(other);
    }
    const entries = app.entries.map(file => ids.get(file));
    took("compile the modules");

    // Gerbil's own Scheme: its runtime as it lies there, and a module of std compiled when it is first asked for
    const std = new Map();
    const library = async id => {
        if (id.startsWith("gerbil/runtime/")) {
            const file = path.join(options.runtime, id.slice("gerbil/runtime/".length) + ".scm");
            read.add(file);
            return fs.existsSync(file) ? fs.readFileSync(file, "utf8") : null;
        }
        if (!id.startsWith("std/")) return null;
        if (!std.has(id)) {
            const file = path.join(options.std, id.slice("std/".length).split("~")[0] + ".ss");
            if (!fs.existsSync(file)) return null;
            const compiled = await compile(file);
            for (const source of [file, ...compiled.dependencies]) read.add(source);
            for (const [name, text] of Object.entries(compiled.scheme)) std.set(name, text);
        }
        return std.get(id) ?? null;
    };
    if (options.coldList) read.add(options.coldList);
    const result = await tower.module.link({ modules, entries, library, split: !serving, open, coldList: options.coldList,
        coldRecord: options.coldRecord, functionNames: options.traceWaits });
    // warnings: those of the app's modules; those of Gerbil's and our own libraries are not the app's to mend
    for (const w of result.warnings)
        if (w.module === null || names.has(w.module))
            console.error(`gerbil web: ${names.has(w.module) ? names.get(w.module) + ": " : ""}warning: ${w.message}`);
    if (result.errors.length)
        throw new Error(result.errors.map(e => `gerbil web: ${names.get(e.module) ?? e.module}: ${e.message}`).join("\n"));
    last = performance.now();
    Object.assign(times, { "compile std": result.timings.collect, "link": result.timings.link, "compile to WebAssembly": result.timings.compile });

    // dist
    fs.rmSync(dist, { recursive: true, force: true });
    fs.mkdirSync(dist, { recursive: true });
    const write = (name, bytes) => { fs.mkdirSync(path.dirname(path.join(dist, name)), { recursive: true }); fs.writeFileSync(path.join(dist, name), bytes); };
    for (const [name, file] of publicFiles(project, file => console.error(`gerbil web: warning: ${file} leads out of public/: left out`)))
        write(name, fs.readFileSync(file));
    for (const f of result.files) write(f.fileName, f.source);
    write("tower.js", fs.readFileSync(path.join(tower.dir, "dist/tower.js")));

    // A JavaScript file of the project, with what it imports, at the same place in dist; the address of it there
    const copied = new Set();
    const copy = file => {
        const name = path.relative(project, file).split(path.sep).join("/");
        if (name.startsWith("..") || !inside(project, file)) throw new Error(`gerbil web: ${file} is not in the project`);
        if (!copied.has(file)) {
            copied.add(file);
            const bytes = fs.readFileSync(file);
            read.add(file);
            write(name, bytes);
            if (/\.m?js$/.test(file)) for (const m of bytes.toString().matchAll(IMPORTS)) if (relative(m[2])) copy(path.resolve(path.dirname(file), m[2]));
        }
        return "./" + name;
    };
    const bare = new Set();
    const address = name => path.isAbsolute(name) ? copy(name) : (bare.add(name), name);
    const imports = app.others.map(name => `import ${JSON.stringify(address(name))};\n`);
    // import-js and js-import of the modules: from the folder of the module that asks
    const given = [];
    result.imports.forEach((i, n) => {
        const from = relative(i.from) ? path.resolve(path.dirname(names.get(i.module)), i.from) : i.from;
        const key = `(imports[${JSON.stringify(i.module)}] ||= {})[${JSON.stringify(i.from)}]`;
        if (i.dynamic) given.push(`${key} ||= () => import(${JSON.stringify(address(from))});\n`);
        else { imports.push(`import * as m${n} from ${JSON.stringify(address(from))};\n`); given.push(`${key} = m${n};\n`); }
    });
    const script = result.script;
    write("main.js", `// Written by gerbil web: the JavaScript of the app, then the program
${imports.join("")}import * as js from ${JSON.stringify("./" + script)};
const imports = {};
${given.join("")}${options.traceWaits && !serving ? `// --trace-waits
const coldTrace = (what, name) => { if (what === "wait") console.warn("gerbil web: waited for the second file, for " + name); };
` : ""}await tower(new URL(${JSON.stringify("./" + result.preload[0])}, import.meta.url).href, { js, imports${options.traceWaits && !serving ? ", coldTrace" : ""} });
`);
    write("index.html", app.page.replace(app.tag, () => `<script src="./tower.js"></script><script type="module" src="./main.js"></script>`));
    took("write dist");
    if (serving) return { times, compiled: result.compiled, sealed: result.sealed };

    console.log(`${dist} written in ${((performance.now() - began) / 1000).toFixed(1)} s`);

    // What a server would send: brotli at quality 9, of the files that changed; all files at once
    const compressed = promisify(zlib.brotliCompress), known = note.sizes ?? {}, sizesNow = {};
    const later = name => name.endsWith(".cold.wasm") || name.endsWith(".debug") || /\.wasm$/.test(name) && name !== result.preload[0];
    const listed = fs.readdirSync(dist, { recursive: true }).filter(n => fs.statSync(path.join(dist, n)).isFile()).sort();
    const sizes = await Promise.all(listed.map(async name => {
        const bytes = fs.readFileSync(path.join(dist, name)), key = crypto.createHash("sha256").update(bytes).digest("hex");
        sizesNow[key] = known[key] ?? (await compressed(bytes, { params: { [zlib.constants.BROTLI_PARAM_QUALITY]: 9 } })).length;
        return { name, raw: bytes.length, br: sizesNow[key] };
    }));
    const files = [...read].sort();
    fs.mkdirSync(path.dirname(noted), { recursive: true });
    // A file that was saved while we built may not be what was compiled: then the next build does it all
    const saved = files.some(file => (fs.statSync(file, { throwIfNoEntry: false })?.mtimeMs ?? 0) > clock);
    fs.writeFileSync(noted, JSON.stringify({ files, digest: saved ? null : digestOf(project, options, files), written: sizes.map(f => [f.name, f.raw]), sizes: sizesNow }));
    took("compress, for the sizes");
    const n = x => x.toLocaleString("en-US");
    let first = 0;
    for (const { name, raw, br } of sizes) {
        const when = later(name) ? "later" : "first";
        if (when === "first") first += br;
        console.log(`${(dist + "/" + name).padEnd(40)} ${n(raw).padStart(11)} ${n(br).padStart(9)} br   ${when}`);
    }
    for (const name of bare) console.log(`not found here, for an import map or a bundler: ${name}`);
    const total = Object.values(times).reduce((a, b) => a + b, 0);
    console.log(`first load ${n(Math.round(first / 1000))} KB br, built in ${(total / 1000).toFixed(1)} s`);
    console.log("  " + Object.entries(times).map(([k, v]) => `${k} ${(v / 1000).toFixed(2)}`).join(", "));
}

// What a page of serve runs besides the app: it reloads after a build, and shows the errors of one that failed
const RELOAD = `<script>
new EventSource("/@gerbil-web").onmessage = event => {
    const error = JSON.parse(event.data);
    if (error === null) return location.reload();
    const show = document.getElementById("gerbil-web-error") || document.body.appendChild(document.createElement("pre"));
    show.id = "gerbil-web-error";
    show.style.cssText = "position:fixed;inset:0;margin:0;padding:1em;overflow:auto;z-index:2147483647;background:#200;color:#fdd;white-space:pre-wrap";
    show.textContent = error;
};
</script>`;
const TYPES = { ".html": "text/html", ".js": "text/javascript", ".mjs": "text/javascript", ".wasm": "application/wasm", ".json": "application/json",
                ".css": "text/css", ".svg": "image/svg+xml", ".png": "image/png", ".jpg": "image/jpeg", ".ico": "image/x-icon", ".txt": "text/plain" };

// serve makes no cold file: the page is on this machine, and the compiler has less to do.
// The files of a folder, by the address of each. A link is no file of it.
const folderFiles = dir => new Map(fs.readdirSync(dir, { recursive: true }).filter(name => fs.lstatSync(path.join(dir, name)).isFile())
    .map(name => ["/" + name.split(path.sep).join("/"), fs.readFileSync(path.join(dir, name))]));

// Answers over http with files(), a map as of folderFiles: this machine only, unless --host says otherwise; the next port if that one is taken.
// live, for serve: the pages that want to hear of builds, and the error of the last one.
async function answer(port, host, files, live) {
    // Only requests that name this server: a page of another site whose name points here (DNS rebinding) sends its own name, and gets nothing.
    // Where all addresses are served, any address as a number, and the machine's name.
    const everywhere = host === "0.0.0.0" || host === "::";
    const names = new Set(["localhost", "127.0.0.1", "[::1]", (net.isIPv6(host) ? `[${host}]` : host).toLowerCase(),
        ...(everywhere ? [os.hostname().toLowerCase()] : [])]);
    const ours = asked => {
        const m = /^(\[[^\]]*\]|[^:\[\]]*)(?::(\d+))?$/.exec(asked ?? "");
        if (!m || Number(m[2] ?? 80) !== server.address().port) return false;
        const name = m[1].toLowerCase();
        return names.has(name) || everywhere && net.isIP(name.replace(/^\[|\]$/g, "")) > 0;
    };
    const server = http.createServer((request, response) => {
        if (!ours(request.headers.host)) { response.writeHead(403).end("not this server's name"); return; }
        live?.asked?.();
        let url, asked;
        try { url = new URL(request.url, "http://localhost"); asked = decodeURIComponent(url.pathname); }
        catch { response.writeHead(400).end("bad address"); return; }
        if (live && url.pathname === "/@gerbil-web") {
            response.writeHead(200, { "content-type": "text/event-stream", "cache-control": "no-store" });
            response.write("retry: 500\n\n");
            live.pages.add(response);
            if (live.error !== null) response.write(`data: ${JSON.stringify(live.error)}\n\n`);
            request.on("close", () => live.pages.delete(response));
            return;
        }
        // only what is in files(), by its name there: no path of the request is looked up in the file system
        const name = asked === "/" ? "/index.html" : asked;
        let body = files().get(name);
        if (live && name === "/index.html")
            body = Buffer.from((body ?? "<!doctype html><body></body>").toString().replace(/<\/body>|$/, at => RELOAD + at));
        if (body === undefined) { response.writeHead(404).end("not found"); return; }
        response.writeHead(200, { "content-type": TYPES[path.extname(name)] ?? "application/octet-stream", "cache-control": "no-store" });
        response.end(body);
    });
    await new Promise((resolve, reject) => {
        let tries = 0;
        server.on("error", e => e.code === "EADDRINUSE" && ++tries < 20 ? server.listen(++port, host) : reject(e));
        server.on("listening", resolve);
        server.listen(port, host);
    });
    const at = everywhere ? "127.0.0.1" : net.isIPv6(host) ? `[${host}]` : host;
    console.log(`http://${at}:${server.address().port}/`);
}

// What build wrote to dist, as a server would give it, to see it before it goes to one
async function preview(dist, port, host) {
    if (!fs.existsSync(path.join(dist, "index.html"))) throw new Error(`gerbil web: there is no index.html in ${dist}: build first`);
    const files = folderFiles(dist);
    await answer(port, host, () => files);
    await new Promise(() => {});
}

// The page is served from memory, so that a request never meets a build half written: after a failed one, what the last good one made
async function serve(project, options, port, host) {
    // A first build that found all in the cache has not loaded gxc, and the first save would wait some seconds for it: so a small module is compiled
    // once the page has what it asks for and has been quiet for a second, or after five if none asks. A save that comes before waits.
    let warming, warmed = false;
    const warm = async () => {
        if (warmed) return;
        warmed = true;
        try {
            await compilerOf(project, options);
            const dir = path.join(made, "../warm");
            fs.mkdirSync(dir, { recursive: true });
            fs.writeFileSync(path.join(dir, "warm.ss"), `(import :std/js)\n(export)\n(def (warm) (js-call (js-global "window") 'focus))\n`);
            if (options.gxc) await gxcs.get(project).warm();
            else await (await load(project, "gerbil-loader", "dist/compile.js")).module.compile(path.join(dir, "warm.ss"), { target: "wasm", cache: false });
        } catch (e) { console.error(`gerbil web: the compiler is loaded at the first change: ${e.message}`); }
        console.log(live.error === null ? "ready for a change" : "not ready: the build failed; it is made again at the next save");
    };
    const asked = wait => { if (!warmed) { clearTimeout(warming); warming = setTimeout(warm, wait); } };
    const open = options.sealed ? undefined : {};        // what the open build keeps: see link()
    const made = path.join(project, "node_modules/.cache/gerbil-web/serve"), live = { pages: new Set(), error: null }, read = new Set();
    let files = new Map(), seen;
    const tell = () => { for (const page of live.pages) page.write(`data: ${JSON.stringify(live.error)}\n\n`); };
    // Each file that the last builds read, and those of public/, with its time and size
    const state = () => {
        const list = [...read, ...publicFiles(project).map(([, file]) => file)];
        return new Map(list.map(file => {
            const stat = fs.statSync(file, { throwIfNoEntry: false });
            return [file, stat ? `${stat.mtimeMs} ${stat.size}` : ""];
        }));
    };
    // A save is heard of at once where fs.watch works on the folders of those files; the look every 200 ms finds it where it does not (a network
    // folder, a system out of watches)
    const watched = new Map();
    let wake = () => {};
    const watch = () => {
        for (const dir of new Set([...seen.keys()].map(file => path.dirname(file)))) {
            if (watched.has(dir)) continue;
            try { watched.set(dir, fs.watch(dir, () => wake()).on("error", () => {})); } catch { /* the look finds it */ }
        }
    };
    const change = () => new Promise(resolve => {
        const timer = setTimeout(resolve, 200);
        wake = () => { clearTimeout(timer); setTimeout(resolve, 10); };        // a moment for the rest of the save
    });
    const again = async () => {
        const began = performance.now(), clock = Date.now();
        try {
            const { times, compiled, sealed } = await build(project, made, options, read, true, open);
            files = folderFiles(made);
            live.error = null;
            if (sealed) console.log(`built sealed, so each save compiles all of it: ${sealed}`);
            console.log(`built in ${((performance.now() - began) / 1000).toFixed(1)} s${compiled ? ` (compiled: ${compiled.join(" ") || "nothing"})` : ""}: ` +
                Object.entries(times).filter(([, v]) => v >= 50).map(([k, v]) => `${k} ${(v / 1000).toFixed(2)}`).join(", "));
        } catch (e) {
            live.error = describe(e);
            console.error(live.error);
        }
        seen = state();
        // saved while we built: once more
        for (const [file, at] of seen) if (parseFloat(at) > clock) seen.set(file, "?");
        tell();
    };
    await again();
    await answer(port, host, () => files, live);
    live.asked = () => asked(1000);
    asked(5000);
    for (;;) {
        watch();
        await change();
        const now = state();
        const changed = [...now].filter(([file, at]) => seen.get(file) !== at).map(([file]) => file);
        const gone = [...seen.keys()].filter(file => !now.has(file));
        if (!changed.length && !gone.length) continue;
        console.log(`changed: ${[...changed, ...gone].map(file => path.relative(project, file)).join(", ")}`);
        await again();
    }
}

const args = process.argv.slice(2), options = {};
let command, project = ".", dist, port = 8080, host = "127.0.0.1";
for (let i = 0; i < args.length; i++) {
    if (args[i] === "-o") dist = args[++i];
    else if (args[i] === "--port") port = Number(args[++i]);
    else if (args[i] === "--host") host = args[++i];
    else if (args[i] === "--sealed") options.sealed = true;
    else if (args[i] === "--cold-list") options.coldList = path.resolve(args[++i]);
    else if (args[i] === "--cold-record") options.coldRecord = true;
    else if (args[i] === "--trace-waits") options.traceWaits = true;
    else if (args[i] === "--gxc") options.gxc = path.resolve(args[++i]);
    else if (args[i] === "--no-gxc") options.noGxc = true;
    else if (args[i] === "--runtime" || args[i] === "--std") options[args[i].slice(2)] = path.resolve(args[++i]);
    else if (!command) command = args[i];
    else project = args[i];
}
if (command === "new") {
    if (project === ".") usage();
    // beside us in Tower's tree, else the package
    const own = new URL("./create/create.mjs", import.meta.url);
    const { create } = await import(fs.existsSync(own) ? own.href : "create-gerbil-web");
    try { create(path.resolve(project)); } catch (e) { console.error(e.message); process.exit(1); }
    process.exit(0);
}
if (command === "preview") {
    project = path.resolve(project);
    try { await preview(path.resolve(project, dist ?? "dist"), port, host); } catch (e) { console.error(e.message); process.exit(1); }
}
// gxc as WebAssembly compiles the modules when its image is there: --gxc DIR, else GERBIL_WEB_GXC, else the package gerbil-gxc. --no-gxc: never
if (options.noGxc) delete options.gxc;
else if (!options.gxc && (command === "build" || command === "serve")) {
    const image = process.env.GERBIL_WEB_GXC || findPackage(path.resolve(project), "gerbil-gxc");
    if (image) options.gxc = path.resolve(image);
    else console.log("gerbil web: gerbil-gxc is not installed: compiling with gerbil-scheme, as --no-gxc does");
}
// gxc's image carries the sources of std and of the runtime
if (options.gxc) {
    options.std ||= path.join(options.gxc, "std");
    options.runtime ||= path.join(options.gxc, "runtime");
}
// the sources that the package carries
for (const name of ["runtime", "std"])
    if (!options[name] && fs.existsSync(path.join(import.meta.dirname, name, name === "std" ? "js.ss" : "mop~0.scm")))
        options[name] = path.join(import.meta.dirname, name);
if (command !== "build" && command !== "serve" || !options.runtime || !options.std) usage();
project = path.resolve(project);
if (!fs.existsSync(path.join(project, "index.html"))) { console.error(`gerbil web: there is no index.html in ${project}`); process.exit(1); }
process.chdir(project);                 // the compiler keeps its cache in the node_modules of the folder that we are in
try {
    if (command === "serve") await serve(project, options, port, host);
    else await build(project, path.resolve(dist ?? "dist"), options);
} catch (e) { console.error(describe(e)); process.exit(1); }
process.exit(0);
