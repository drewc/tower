// Run a program that Tower has compiled to WebAssembly, in any JavaScript engine with tail calls in WebAssembly:
//
//     node runtime/wasm/tower.js program.wasm argument ...        also: deno run -A, gjs, jsc (jsc tower.js -- program.wasm argument ...)
//
// In a page or a worker, <script src="tower.js"> only defines a function, and a program does not stop the page while it waits (but while it computes):
//
//     const { status, files } = await tower("program.wasm", { args: ["argument"], write: (fd, bytes) => ... })
//
// The program: an address, its bytes, or a WebAssembly.Module. All else can be left out: args; environment: an object; input: a string or bytes;
// write: gets what the program writes to its standard output, 1, and error output, 2, by default lines for the console; files: a Map or an object, from
// absolute paths to strings or bytes, all that the program finds. What it has written is in the Map `files' of the result. If it fails in WebAssembly, so does the promise.
//
// A program with js bodies (docs/HOST-JS.md) is two files, program.wasm and program.js. Here the second is found next to the first; a page imports it
// and passes it: import * as js from "./program.js", then tower("program.wasm", { js }).
// A body's import() of a bare name, a package or an address, is in program.js as written, so a bundler sees it, and finds the module from there; a
// relative one is found from this file. { imports: { "module id": { "name": what import(name) would give } } } gives them instead.
// A split program (--cold) is two, program.wasm and program.cold.wasm. A page asks for the second one at low priority once the program has started
// and the page has had a turn to paint, at once if a procedure of it is called; { coldLazy: true } only then. { coldTrace: (what, name) => ... } is told "fetch",
// "wait", with the name of the procedure that made the program wait for it, and "ready".
// The program's file, when tower() gets its address, and such a file, or one of a page or a module, is asked for again, twice, if the network fails or the server answers 408, 429, 500, 502, 503 or 504;
// { retries: n } says how often, 0 for never. So that the first file comes while this script does,
// a page puts <link rel="preload" href="program.wasm" as="fetch" crossorigin> in its head; the same for the second, with fetchpriority="low",
// where the server sends the more important one first.
//
// A program in several files (tests/gerbil/modules.py --files): beside program.wasm are program.NAME.wasm, with what only some of its modules
// need. The program loads them when it first imports such a module. { preload: ["module id", ...] } loads theirs ahead, as program.files.json says
// ({ manifest: that object or its address }); what cannot be had then is loaded, or is an error, at the import.
// Later in a page, as when a pointer rests on a link, tower.preload(["module id", ...]) does the same and runs nothing. The cold file of a file
// (--cold) is asked for in the
// same way: when the files that are wanted are here.
//
// The program asks for some functions of WASI, preview 1. They are here, so nothing but the engine is needed. For each engine there is a host:
//
//     args  environment()  sleep(milliseconds)  exit(status)  load(path)  directory: the current one, or "" if we cannot know
//     read(fd, bytes)  write(fd, bytes)       of the standard files: how many
//     bodies(path, version)                   a promise for what prog.js exports, or the .js of a module: see below. version: of a module's file,
//                                             so that a new one under the old name is not taken for the old one
//     bodiesNow(path)                         optional, the same at once, for a module that was not fetched first
//     terminal(fd)
//     module, failed(error)                   in a browser: the program, compiled; and what to do if it cannot go on. There, nobody can sleep
//     files: what node:fs has, as far as we use it; or simpleFiles, made of a few operations with whole files
(function start(given) {
    "use strict";
    const G = globalThis;
    const utf8Decoder = G.TextDecoder ? new TextDecoder("utf-8", { ignoreBOM: true }) : null;
    // Most strings are short and ASCII: those are made here, which costs less than a call of the decoder
    const fromUtf8 = bytes => {
        const n = bytes.length;
        if (n < 16 || !utf8Decoder) {
            let s = "", i = 0;
            for (; i < n && bytes[i] < 128; i++) s += String.fromCharCode(bytes[i]);
            if (i === n) return s;
        }
        if (utf8Decoder) return utf8Decoder.decode(bytes);
        return decodeURIComponent(escape(Array.from(bytes, b => String.fromCharCode(b)).join("")));
    };
    const utf8 = s => Uint8Array.from(unescape(encodeURIComponent(s)), c => c.charCodeAt(0));
    const text = bytes => { let s = ""; for (const c of bytes) s += String.fromCharCode(c); try { return decodeURIComponent(escape(s)); } catch (e) { return s; } };
    const failure = code => Object.assign(new Error(code), { code });

    // ---- Hosts
    function nodeHost(process) {                    // Deno has the modules of node, too
        const fs = process.getBuiltinModule("node:fs"), C = fs.constants;
        let input = null;
        // Input from a pipe or a terminal must not make all threads wait: so we open it a second time, for us alone.
        const openInput = () => {
            try {
                const s = fs.fstatSync(0);
                if (s.isFIFO() || s.isCharacterDevice()) return fs.openSync("/dev/stdin", C.O_RDONLY | C.O_NONBLOCK);
            } catch (e) { /* then the usual way */ }
            return 0;
        };
        const pause = new Int32Array(new SharedArrayBuffer(4));
        return {
            args: process.argv.slice(2), directory: process.cwd(), files: fs,
            environment: () => process.env,
            sleep: ms => { Atomics.wait(pause, 0, 0, ms); },
            exit: status => process.exit(status),
            load: path => fs.readFileSync(path),
            fetch: path => fs.promises.readFile(path),
            modulePath: path => path.startsWith("/") ? path : process.getBuiltinModule("node:path").resolve(process.argv[2], "..", path),
            bodies: (path, version) => import(process.getBuiltinModule("node:url").pathToFileURL(path).href + (version ? "?" + version : "")),
            bodiesNow: path => process.getBuiltinModule("node:module").createRequire(path)(path),
            read: (fd, bytes) => { if (input === null) input = openInput(); return fs.readSync(input, bytes, 0, bytes.length, null); },
            write: (fd, bytes) => fs.writeSync(fd, bytes, 0, bytes.length),
            terminal: fd => process.getBuiltinModule("node:tty").isatty(fd),
            idle: f => process.on("beforeExit", f),             // when nothing is left that could happen
            checkpoint: G.towerCheckpoint,                      // see snapshot.mjs
        };
    }

    // For engines that only print lines
    function linePrinter(out, err) {
        const lines = { 1: [], 2: [] }, print = { 1: out, 2: err };
        return {
            write(fd, bytes) {
                let start = 0;
                for (let i = 0; i < bytes.length; i++)
                    if (bytes[i] === 10) { print[fd](text(lines[fd].concat(Array.from(bytes.subarray(start, i))))); lines[fd] = []; start = i + 1; }
                for (let i = start; i < bytes.length; i++) lines[fd].push(bytes[i]);
                return bytes.length;
            },
            flush() { for (const fd of [1, 2]) if (lines[fd].length) print[fd](text(lines[fd])); },
        };
    }

    function gjsHost() {
        const { GLib, Gio } = imports.gi, lines = linePrinter(print, printerr);
        const codes = { NOT_FOUND: "ENOENT", EXISTS: "EEXIST", IS_DIRECTORY: "EISDIR", NOT_DIRECTORY: "ENOTDIR", NOT_EMPTY: "ENOTEMPTY",
                        PERMISSION_DENIED: "EACCES", NO_SPACE: "ENOSPC", READ_ONLY: "EROFS", FILENAME_TOO_LONG: "ENAMETOOLONG", INVALID_FILENAME: "EINVAL" };
        const attempt = f => path => {
            try { return f(path, Gio.File.new_for_path(path)); } catch (e) {
                for (const k in codes) if (e.matches && e.matches(Gio.IOErrorEnum, Gio.IOErrorEnum[k])) throw failure(codes[k]);
                throw e.code && typeof e.code === "string" ? e : failure("EIO");
            }
        };
        let Unix = Gio;
        try { Unix = imports.gi.GioUnix; } catch (e) { /* an older version */ }
        let input = null;
        const none = Gio.FileCreateFlags.NONE;
        const status = attempt((path, file) => {
            const i = file.query_info("standard::type,standard::size,time::modified,time::modified-usec", Gio.FileQueryInfoFlags.NONE, null), type = i.get_file_type();
            return { type: type === Gio.FileType.REGULAR ? 4 : type === Gio.FileType.DIRECTORY ? 3 : 2, size: i.get_size(),
                     time: i.get_attribute_uint64("time::modified") * 1e6 + i.get_attribute_uint32("time::modified-usec") };
        });
        const type = path => { try { return status(path).type; } catch (e) { return 0; } };
        return {
            args: ARGV, directory: GLib.get_current_dir(),
            environment: () => Object.fromEntries(GLib.listenv().map(k => [k, GLib.getenv(k)])),
            sleep: ms => GLib.usleep(Math.ceil(ms * 1000)),
            exit: status => { lines.flush(); imports.system.exit(status); },
            loop: () => new GLib.MainLoop(null, false).run(),   // promises and timers wait for this
            load: path => GLib.file_get_contents(path)[1],
            bodies: (path, version) => import(Gio.File.new_for_path(path).get_uri() + (version ? "?" + version : "")),
            read(fd, bytes) {
                if (!input) input = new Unix.InputStream({ fd: 0, close_fd: false });
                const b = input.read_bytes(bytes.length, null).toArray();
                bytes.set(b);
                return b.length;
            },
            write: lines.write, terminal: () => false,
            simpleFiles: {
                status,
                read: attempt((path, file) => file.load_contents(null)[1]),
                write: (path, bytes) => attempt((path, file) => {
                    if (bytes.length) file.replace_contents(bytes, null, false, none, null); else file.replace(null, false, none, null).close(null);
                })(path),
                list: attempt((path, file) => {
                    const e = file.enumerate_children("standard::name,standard::type", Gio.FileQueryInfoFlags.NONE, null), names = [];
                    for (let i; (i = e.next_file(null));) names.push(i.get_name());
                    return names;
                }),
                unlink: attempt((path, file) => { if (type(path) === 3) throw failure("EISDIR"); file.delete(null); }),
                rmdir: attempt((path, file) => { if (type(path) !== 3) throw failure(type(path) ? "ENOTDIR" : "ENOENT"); file.delete(null); }),
                mkdir: attempt((path, file) => { file.make_directory(null); }),
                rename: (from, to) => attempt((from, file) => {
                    file.move(Gio.File.new_for_path(to), Gio.FileCopyFlags.OVERWRITE | Gio.FileCopyFlags.NOFOLLOW_SYMLINKS, null, null);
                })(from),
                real: attempt((path, file) => { status(path); return file.get_path(); }),
            },
        };
    }

    function shellHost() {                          // jsc: it can read whole files, and write them, but tells us nothing else
        const lines = linePrinter(G.print, G.printErr || G.print), no = () => { throw failure("ENOSYS"); };
        const contents = path => { try { return new Uint8Array(readFile(path, "binary")); } catch (e) { throw failure("ENOENT"); } };
        return {
            args: Array.from(G.arguments || []), directory: "",
            environment: () => ({}),
            sleep: ms => sleepSeconds(ms / 1000),
            // Its quit takes no status, but an error at the end makes one: 3.
            exit: status => { lines.flush(); if (status) throw new Error("the program ends with status " + status); quit(); },
            load: contents, bodies: path => import(path.startsWith("/") ? path : "./" + path), read: () => 0, write: lines.write, terminal: () => false,
            simpleFiles: {
                read: contents, status: path => ({ type: 4, size: contents(path).length, time: 0 }),
                write: (path, bytes) => { if (!G.writeFile) no(); try { writeFile(path, bytes); } catch (e) { throw failure("EACCES"); } },
                list: no, unlink: no, rmdir: no, mkdir: no, rename: no, real: path => { contents(path); return path; },
            },
        };
    }

    function browserHost(module, options, ended, failed) {          // files are in memory
        const encode = x => typeof x === "string" ? new TextEncoder().encode(x) : new Uint8Array(x);
        const lines = linePrinter(s => console.log(s), s => console.error(s)), write = options.write;
        const whole = path => "/" + path.split("/").reduce((l, x) => { if (x === "..") l.pop(); else if (x && x !== ".") l.push(x); return l; }, []).join("/");
        const files = new Map(), directories = new Set(["/"]), times = new Map(), input = encode(options.input || "");
        const above = path => path.slice(0, path.lastIndexOf("/")) || "/";
        const inside = path => Array.from(files.keys()).concat(Array.from(directories)).filter(x => x !== "/" && above(x) === path);
        const put = (path, bytes) => { files.set(path, bytes); times.set(path, Date.now()); };
        const find = path => { path = whole(path); if (!files.has(path)) throw failure(directories.has(path) ? "EISDIR" : "ENOENT"); return path; };
        const place = path => { path = whole(path); if (!directories.has(above(path))) throw failure("ENOENT"); return path; };       // for something new
        for (const [path, x] of options.files instanceof Map ? options.files : Object.entries(options.files || {})) {
            const p = whole(path);
            put(p, encode(x));
            for (let d = above(p); !directories.has(d); d = above(d)) directories.add(d);
        }
        const directory = whole(options.directory || "/");
        for (let d = directory; !directories.has(d); d = above(d)) directories.add(d);
        let at = 0;
        return {
            args: ["program.wasm"].concat(options.args || []), directory, module, failed, cold: options.cold, coldLazy: options.coldLazy, coldTrace: options.coldTrace, debug: options.debug,
            preload: options.preload, manifest: options.manifest, stem: options.stem, imports: options.imports, ahead: options.ahead, measure: options.measure,
            compile: options.compile && ((path, now) => files.has(whole(path)) ? WebAssembly.compile(files.get(whole(path)))
                : options.compile(options.base ? new URL(path, options.base) : path, now ? {} : { priority: "low" }, options.retries)),
            // Side modules: from `files', else from the network, beside the program
            load: path => files.get(find(path)),
            // For what cannot wait (fileWait): the network, while everything stands still. A page may not have it as bytes, so as text, a character each
            // aside: a fetch of it is under way, which the browser's cache may make us wait for, while that waits for us to read it: so another address
            now: (path, aside) => {
                if (files.has(whole(path))) return files.get(whole(path));
                const x = new G.XMLHttpRequest();
                const url = String(options.base ? new URL(path, options.base) : path);
                x.open("GET", aside ? url + (url.includes("?") ? "&" : "?") + "sync=1" : url, false);
                if (G.document) x.overrideMimeType("text/plain; charset=x-user-defined"); else x.responseType = "arraybuffer";
                x.send();
                if (x.status !== 200) throw new Error(x.status + " " + x.statusText);
                if (!G.document) return x.response;
                const s = x.responseText, b = new Uint8Array(s.length);
                for (let i = 0; i < b.length; i++) b[i] = s.charCodeAt(i);
                return b;
            },
            fetch: async path => {
                if (files.has(whole(path))) return files.get(whole(path));
                const url = options.base ? new URL(path, options.base) : path;
                return retried(options.retries, async () => bytesOf(await answered(G.fetch(url))));
            },
            // Without a version: the program's, which the page imports and passes. A module's is a script file beside the module, as all of a page are
            bodies: (path, version) => {
                if (!version)
                    return options.js ? Promise.resolve(options.js) : Promise.reject(new Error("the program has js bodies: pass what program.js exports as the option js"));
                // Beside the module as fetch finds it: import() would take a relative name from this file instead
                const at = options.base || G.document && G.document.baseURI || G.location && G.location.href;
                return at ? script(new URL(path, at).href + "?" + version, options.retries) : import(path);
            },
            environment: () => options.environment || {},
            exit: status => { if (!write) lines.flush(); ended({ status, files }); },
            read: (fd, bytes) => { const part = input.subarray(at, at + bytes.length); bytes.set(part); at += part.length; return part.length; },
            write: write ? (fd, bytes) => { write(fd, bytes.slice()); return bytes.length; } : lines.write,
            terminal: () => false,
            simpleFiles: {
                read: path => files.get(find(path)),
                status(path) {
                    const p = whole(path);
                    return directories.has(p) ? { type: 3, size: 0, time: 0 } : { type: 4, size: files.get(find(p)).length, time: times.get(p) * 1000 };
                },
                write(path, bytes) { const p = place(path); if (directories.has(p)) throw failure("EISDIR"); put(p, bytes); },
                list(path) { const p = whole(path); if (!directories.has(p)) throw failure(files.has(p) ? "ENOTDIR" : "ENOENT"); return inside(p).map(x => x.slice(x.lastIndexOf("/") + 1)); },
                unlink(path) { files.delete(find(path)); },
                setTimes(path, atime, mtime) { const p = find(path), toMs = t => typeof t === "number" ? t * 1000 : t && typeof t.getTime === "function" ? t.getTime() : Date.now(); times.set(p, toMs(mtime)); },
                rmdir(path) {
                    const p = whole(path);
                    if (!directories.has(p)) throw failure(files.has(p) ? "ENOTDIR" : "ENOENT");
                    if (p === "/" || inside(p).length) throw failure("ENOTEMPTY");
                    directories.delete(p);
                },
                mkdir(path) { const p = place(path); if (directories.has(p) || files.has(p)) throw failure("EEXIST"); directories.add(p); },
                rename(path, to) {
                    const p = whole(path), q = place(to);
                    if (p === q) return;
                    if (directories.has(p)) {
                        if (q.startsWith(p + "/")) throw failure("EINVAL");
                        if (files.has(q)) throw failure("ENOTDIR");
                        if (inside(q).length) throw failure("ENOTEMPTY");
                        for (const d of Array.from(directories)) if (d === p || d.startsWith(p + "/")) { directories.delete(d); directories.add(q + d.slice(p.length)); }
                        for (const f of Array.from(files.keys())) if (f.startsWith(p + "/")) { put(q + f.slice(p.length), files.get(f)); files.delete(f); }
                    } else {
                        const bytes = files.get(find(p));
                        if (directories.has(q)) throw failure("EISDIR");
                        files.delete(p);
                        put(q, bytes);
                    }
                },
                real: path => { const p = whole(path); return directories.has(p) ? p : find(p); },
            },
        };
    }

    // The part of node:fs that we use, for a host that only knows whole files. They are written when they are closed.
    function wholeFiles(simple) {
        const open = new Map();
        let next = 100;
        return {
            constants: { O_RDONLY: 0, O_WRONLY: 1, O_CREAT: 64, O_EXCL: 128, O_TRUNC: 512, O_APPEND: 1024, O_DIRECTORY: 65536 },
            openSync(path, flags) {
                let bytes = new Uint8Array(0), directory = false;
                if (flags & 128) { let there = true; try { simple.status(path); } catch (e) { there = false; } if (there) throw failure("EEXIST"); }
                if (!(flags & 512))
                    try { directory = simple.status(path).type === 3; if (!directory) bytes = simple.read(path); } catch (e) { if (!(flags & 64)) throw e; }
                if (flags & 1) { if (directory) throw failure("EISDIR"); simple.write(path, bytes); }           // so that errors come now
                open.set(++next, { path, bytes, size: bytes.length, at: 0, written: false, directory });
                return next;
            },
            readSync(fd, bytes) {
                const f = open.get(fd);
                if (f.directory) throw failure("EISDIR");
                const part = f.bytes.subarray(f.at, Math.min(f.size, f.at + bytes.length));
                bytes.set(part);
                f.at += part.length;
                return part.length;
            },
            writeSync(fd, bytes) {
                const f = open.get(fd), size = f.size + bytes.length;
                if (size > f.bytes.length) { const more = new Uint8Array(2 * size); more.set(f.bytes.subarray(0, f.size)); f.bytes = more; }
                f.bytes.set(bytes, f.size);
                f.size = size;
                f.written = true;
                return bytes.length;
            },
            closeSync(fd) { const f = open.get(fd); open.delete(fd); if (f.written) simple.write(f.path, f.bytes.slice(0, f.size)); },
            flushAll() { for (const fd of Array.from(open.keys())) try { this.closeSync(fd); } catch (e) { /* the program is over */ } },
            statSync(path) {
                const s = simple.status(path);
                return { size: s.size, mtimeMs: s.time / 1000, isFile: () => s.type === 4, isDirectory: () => s.type === 3, isCharacterDevice: () => false };
            },
            readdirSync: simple.list, unlinkSync: simple.unlink, rmdirSync: simple.rmdir, mkdirSync: simple.mkdir, renameSync: simple.rename, realpathSync: simple.real,
            utimesSync(path, atime, mtime) { if (!simple.setTimes) throw failure("ENOSYS"); simple.setTimes(path, atime, mtime); },
        };
    }

    const isGjs = typeof imports === "object" && !!imports.gi, isNode = typeof process === "object" && !!process.getBuiltinModule;
    // In a page, the program's file, and one that it asks for later, a cold one, one of a page or a module, is asked for again if the network fails or the server
    // says it cannot just now: twice, after 0.3 and 1 s (the option retries). Not after 404 and the like, nor if what came does not compile.
    // Who waits for the file shares the promise, and so the attempts.
    const passing = e => { const error = e && typeof e === "object" ? e : new Error(String(e)); error.passing = true; throw error; };
    const answered = async coming => {
        const answer = await coming.catch(passing);
        if (answer.ok !== false) return answer;
        const error = new Error(answer.status + " " + answer.statusText);
        error.passing = [408, 429, 500, 502, 503, 504].includes(answer.status);
        throw error;
    };
    const bytesOf = async answer => { try { return await answer.arrayBuffer(); } catch (e) { return passing(e); } };
    const retried = (times = 2, attempt, done = 0) => attempt(done).catch(error => {
        if (done >= times || !error.passing) throw error;
        return new Promise(go => setTimeout(go, done ? 1000 : 300)).then(() => retried(times, attempt, done + 1));
    });
    // import() does not say why it failed, so every failure to load is tried again, but not one of a file that does not compile, nor of one that
    // has begun to run (towerBodiesRan, src/host-js.scm). Another address, as a browser may remember a failure. What is loaded is kept: the file
    // that came at a later attempt is not run again for whoever asks for the first address.
    const scripts = new Map();
    const script = (url, retries) => {
        let loading = scripts.get(url);
        if (!loading) {
            loading = retried(retries, tries => {
                const address = tries ? url + "&retry=" + tries : url;
                return import(address).catch(e => { if (e && e.name === "SyntaxError" || G.towerBodiesRan && G.towerBodiesRan.has(address)) throw e; return passing(e); });
            });
            scripts.set(url, loading);
            loading.catch(() => scripts.delete(url));
        }
        return loading;
    };
    // towerEmbed: whoever loads us, in any engine, wants the function, as a page does (compiler.mjs)
    if (!given && (G.towerEmbed || !isGjs && !isNode && (typeof document === "object" || typeof importScripts === "function"))) {
        // A page may be without URL, and need none: only an address as one is asked about it
        const address = x => typeof x === "string" || typeof URL === "function" && x instanceof URL;
        // Compiled while it comes, and the browser may keep the code for the next visit; for that the server says application/wasm
        const compile = (url, init, retries) => retried(retries, async () => {
            const coming = G.fetch(url, init), answer = await answered(coming);
            if (WebAssembly.compileStreaming && answer.headers && answer.headers.get("Content-Type") === "application/wasm")
                return WebAssembly.compileStreaming(coming).catch(e => { if (e.name === "CompileError") throw e; return passing(e); });
            return WebAssembly.compile(await bytesOf(answer));
        });
        // tower.preload(["module id", ...]): a page asks for the files of an import before it is made, as when a pointer rests on a link. It
        // fetches, compiles and instantiates them, and runs nothing. Before a program has started, it waits for the first.
        const ahead = [], asked = [];
        const later = preload => { ahead.push(preload); for (const [ids, done] of asked.splice(0)) done(preload(ids)); };
        G.tower = async (program, options = {}) => {
            const module = program instanceof WebAssembly.Module ? program
                : address(program) ? await compile(program, undefined, options.retries) : await WebAssembly.compile(program);
            // Where its modules are: beside it, if we have its address
            const base = options.base || address(program) && G.location && new URL(program, G.location.href);
            // The other files of a split program are beside it: with a base (its address), the last part of its name is enough
            let stem = options.stem || address(program) && String(program).replace(/[?#].*$/, "").replace(/\.wasm$/, "");
            if (stem && base && !options.base) stem = stem.slice(stem.lastIndexOf("/") + 1);
            const cold = options.cold || stem && stem + ".cold.wasm";
            const debug = options.debug || stem && stem + ".debug";
            return new Promise((ended, failed) => start(browserHost(module, { ...options, compile, ahead: later, ...(base && { base }), ...(cold && { cold }), ...(stem && { stem }), ...(debug && { debug }) }, ended, failed)));
        };
        G.tower.preload = ids => ahead.length ? Promise.all(ahead.map(preload => preload(ids))) : new Promise(done => asked.push([ids, done]));
        return;
    }
    const host = given ? given : isGjs ? gjsHost() : isNode ? nodeHost(process) : shellHost();
    const fs = host.files || wholeFiles(host.simpleFiles), C = fs.constants;
    // The last file of the program that could not be loaded, until something is written to the error output: a program whose start-up fails
    // for want of it may have no printer yet, and would end without a word.
    let unsaid = null;
    const exit = status => { if (status === 70 && unsaid) { host.write(2, utf8("tower: " + unsaid + "\n")); unsaid = null; }
        ended = true; if (fs.flushAll) fs.flushAll(); host.exit(status); throw Object.assign(new Error("exit " + status), { towerExit: true }); };

    // ---- WASI
    const errors = { EACCES: 2, EAGAIN: 6, EBADF: 8, EBUSY: 10, EEXIST: 20, EFBIG: 22, EINVAL: 28, EIO: 29, EISDIR: 31, ELOOP: 32, EMFILE: 33, EMLINK: 34, ENAMETOOLONG: 37,
                     ENFILE: 41, ENODEV: 43, ENOENT: 44, ENOMEM: 48, ENOSPC: 51, ENOSYS: 52, ENOTDIR: 54, ENOTEMPTY: 55, ENXIO: 60, EPERM: 63, EPIPE: 64, EROFS: 69,
                     ESPIPE: 70, ETXTBSY: 74, EXDEV: 75, ERR_INVALID_ARG_VALUE: 28 };
    const denoErrors = { NotFound: 44, AlreadyExists: 20, PermissionDenied: 2, NotCapable: 2, NotADirectory: 54, IsADirectory: 31, WouldBlock: 6, BrokenPipe: 64, BadResource: 8 };
    const errorNumber = e => { const n = errors[e.code] || denoErrors[e.name]; if (n) return n; if (e.code || e.errno) return 29; throw e; };
    const guarded = f => (...l) => { try { return f(...l) || 0; } catch (e) { return errorNumber(e); } };

    let memory;
    const EVENTS = 0x2000000;            // the descriptor on which a program waits for calls of its procedures from JavaScript
    // Procedures of the program that JavaScript holds, and calls of them. allowed: during how many bodies may they be called right now
    const functions = new Map(), incoming = [], calls = new Map();
    let allowed = 0, called = 0, frame = 0, running = false, ended = false, exports = null;
    // One view of the memory until it grows, not one for each word that is read or written
    let seen = null;
    const view = () => { const buffer = memory.buffer; return seen !== null && seen.buffer === buffer ? seen : seen = new DataView(buffer); };
    const bytesAt = (p, n) => new Uint8Array(memory.buffer, p >>> 0, n >>> 0);          // numbers come as signed
    const put32 = (p, n) => view().setUint32(p >>> 0, n, true), put64 = (p, n) => view().setBigUint64(p >>> 0, BigInt(n), true);

    // Our file descriptors: 3 is the current directory, 4 the root, to which paths are relative. The others have `real', a number of the host; or `bytes'.
    const files = new Map([[0, { standard: true }], [1, { standard: true }], [2, { standard: true }], [3, { path: host.directory, name: "." }], [4, { path: "/", name: "/" }]]);
    const file = fd => { const f = files.get(fd); if (!f) throw failure("EBADF"); return f; };
    const add = f => { let fd = 5; while (files.has(fd)) fd++; files.set(fd, f); return fd; };
    // No host can tell us whether there is input yet. A file on the disk always has it, or its end; for others we wait a little, and try.
    const onDisk = f => f && !f.standard && (f.disk ??= !f.real || !fs.fstatSync || fs.fstatSync(f.real).isFile());
    const pathAt = (fd, p, n) => {
        const path = text(bytesAt(p, n)), above = file(fd).path;
        return above === "" || path.startsWith("/") ? path : (above.endsWith("/") ? above : above + "/") + path;
    };
    // As on Linux, but on all systems
    const strings = l => utf8(l.map(s => s + "\0").join(""));
    const special = {
        "/proc/self/environ": () => strings(Object.entries(host.environment()).map(([k, v]) => k + "=" + v)),
        "/proc/self/cmdline": () => strings(host.args),
    };

    // ---- JavaScript for programs: `%javascript'. The code is written for Gambit's JavaScript: @1@ is the first argument, @name@ something of the runtime.
    // Arguments and results have a letter each, and then: a number of 4 bytes; or so many bytes of text; or so many values.
    class Flonum { constructor(val) { this.val = val; } }
    // `a' of a foreign object and `codes' of a string are what texts call them in Gambit's machine
    // What is given to a text without scm2host is shaped as Gambit's heap looks to JavaScript, as far as texts look: a pair { a, b } with null for '(),
    // strings, symbols and keywords (their name is `a', the same object for the same name), a character, a vector as an array, a procedure as a function,
    // a foreign object with `a', and any other value of ours as an object of its own. scm2host makes of these what a host has.
    class Text { constructor(kind, text) { this.kind = kind; this.text = text; } toString() { return this.text; } get a() { return this.text; }
        get codes() { return Array.from(this.text, c => c.codePointAt(0)); } }         // s: string, y: symbol, k: keyword
    class ScmString extends Text {}
    class ScmSymbol extends Text {}
    class ScmKeyword extends Text {}
    const symbols = new Map(), keywords = new Map();
    const interned1 = (table, type, kind, s) => { let x = table.get(s); if (!x) table.set(s, x = new type(kind, s)); return x; };
    const textOf = (kind, s) => kind === "s" ? new ScmString(kind, s) : kind === "y" ? interned1(symbols, ScmSymbol, kind, s)
        : kind === "k" ? interned1(keywords, ScmKeyword, kind, s) : new Text(kind, s);
    class Pair { constructor(a, b) { this.a = a; this.b = b; } }
    class ScmChar { constructor(code) { this.code = code; } }
    class Scm { constructor(val) { this.val = val; } }                                    // a value of the program that has no shape here
    class Foreign { constructor(val) { this.val = val; this.id = 0; } get a() { return this.val; } }
    // The bytes of a bytevector: an array of JavaScript's own, never a view of our memory, which the collector moves. It may be kept.
    class Bytes { constructor(elems) { this.elems = elems; } }
    // What JavaScript writes to an array of a call goes back into the vector of the program that it stands for. A bytevector is put back by memory when
    // the call returns. Any other is watched: { at: its place among the vectors of the call, now: the bytes of the array, was: what the program has,
    // width: of an element }. Only what has been written is told, so a call that writes nothing costs a comparison.
    const watched = (at, array, was, width) => ({ at, now: new Uint8Array(array.buffer, array.byteOffset, array.byteLength), was, width });
    const held = new WeakMap();                   // of a promise: those of the call that gave it, until it settles
    // The first byte from i on that differs, four at a time
    const differs = (a, b, i) => {
        if (i === 0 && G.Buffer && Buffer.compare(a, b) === 0) return a.length;       // node compares all of it at once
        while (i & 3 && i < a.length && a[i] === b[i]) i++;
        if (!(i & 3) && !(b.byteOffset & 3)) {
            const x = new Int32Array(a.buffer, a.byteOffset, a.length >>> 2), y = new Int32Array(b.buffer, b.byteOffset, x.length);
            let k = i >>> 2;
            while (k < x.length && x[k] === y[k]) k++;
            i = k * 4;
        }
        while (i < a.length && a[i] === b[i]) i++;
        return i;
    };
    // The elements that differ, as `u' place start length bytes, for what reads the answer; after this the program has them
    const changes = (list, out = []) => {
        const number = n => out.push(n & 255, n >> 8 & 255, n >> 16 & 255, n >>> 24);
        for (const { at, now, was, width } of list)
            for (let i = differs(now, was, 0); i < now.length; i = differs(now, was, i)) {
                i -= i % width;
                let j = i + width;
                const changed = () => { for (let k = j; k < j + width; k++) if (now[k] !== was[k]) return true; return false; };
                while (j < now.length && changed()) j += width;
                out.push(117); number(at); number(i); number(j - i);
                for (; i < j; i++) out.push(was[i] = now[i]);
            }
        return out;
    };
    class SchemeRef { constructor(n) { this.n = n; } }                                    // a value of Scheme that JavaScript only passes on
    class Failure { constructor(text) { this.text = text; } }
    class Thrown { constructor(error) { this.error = error; } }
    // An object that a text returns as it is, without host2scm, is that object to @1@ again. The program has it as this, one per object: a
    // foreign object (host2scm) of the same one is another value, the object itself.
    class Raw { constructor(val) { this.val = val; } }
    const raws = new WeakMap(), raw = x => { let r = raws.get(x); if (!r) raws.set(x, r = new Raw(x)); return r; };
    const unraw = x => x instanceof Raw ? x.val : x;
    // Typed arrays that are vectors of numbers in the program, by the program's number for their kind, as Gambit has them: none of 64 bits.
    // Uint8Array is its bytevector (Bytes).
    const typed = { 20: G.Int8Array, 22: G.Int16Array, 23: G.Uint16Array, 24: G.Int32Array, 25: G.Uint32Array, 26: G.Float32Array, 29: G.Float64Array };
    const kindOf = x => ArrayBuffer.isView(x) && Object.keys(typed).find(k => typed[k] && x instanceof typed[k]);
    const ABSENT = Object.freeze({ absent: true });
    const compiled = [], sources = [], objects = new Map();                 // objects: on their way, from here to the program or back
    const answers = new Map();                    // by number, until they are fetched: other threads may ask before that
    let referred;                                 // values of the program that the answer being made speaks of: held until it is fetched
    let lastAnswer = 0, lastObject = 0;
    const gambitErrors = { EPERM: 1, ENOENT: 2, EINTR: 4, EIO: 5, EBADF: 9, EACCES: 13, EEXIST: 17, ENOTDIR: 20, EISDIR: 21, EINVAL: 22, ENOSPC: 28, EAGAIN: 35, ENOTEMPTY: 66 };
    const toHost = x =>
        typeof x === "number" || typeof x === "boolean" || x === undefined ? x : x === ABSENT ? null : typeof x === "bigint" ? Number(x)
        : x instanceof Flonum || x instanceof Foreign || x instanceof Raw ? x.val : x instanceof Text ? x.text : x instanceof Bytes ? x.elems
        : x === null ? [] : x instanceof Pair ? arrayOf(x) : x instanceof ScmChar ? x.code : x instanceof Scm ? x.val : Array.isArray(x) ? x.map(toHost) : x;
    const arrayOf = p => { const a = []; for (; p instanceof Pair; p = p.b) a.push(toHost(p.a)); if (p !== null) a.push(toHost(p)); return a; };
    const small = x => x >= -536870912 && x <= 536870911;
    const fromHost = x => {
        switch (typeof x) {
            case "undefined": case "boolean": case "function": return x;
            case "number": return (x | 0) === x && small(x) && !Object.is(x, -0) ? x : new Flonum(x);
            case "bigint": return small(x) ? Number(x) : x;
            case "string": return textOf("s", x);
        }
        if (x === null) return ABSENT;
        if (Array.isArray(x)) return x.map(fromHost);
        if (x instanceof Uint8Array) return new Bytes(x);
        if (kindOf(x)) return x;
        return [Flonum, Text, Foreign, Bytes, Pair, ScmChar, Scm].some(c => x instanceof c) || x === ABSENT ? x : new Foreign(x);
    };
    const interned = kind => new Proxy({}, {
        get: (t, name) => textOf(kind, name), getOwnPropertyDescriptor: (t, name) => ({ value: textOf(kind, name), configurable: true, enumerable: true }),
    });
    const names = {
        scm2host: toHost, host2scm: fromHost, foreign2host: x => x.val, host2foreign: x => new Foreign(x), Flonum, Foreign, os_fs: fs,
        os_encode_error: e => { const n = gambitErrors[e.code]; if (n === undefined && e.code === undefined) throw e; return -(n || 8888); },
        symbol_table: interned("y"), keyword_table: interned("k"), Pair, ScmString, ScmSymbol, ScmKeyword,
    };
    const compile = (code, statement) => {
        // A declaration (2): run among the globals, so that what it declares is there for every text
        if (statement === 2) return () => void (0, eval)(code.replace(/@([^@]*)@/g, (all, name) => name === "" ? "@" : "globalThis.tower$text.names." + name));
        const used = [], unknown = [], text = code.replace(/@([^@]*)@/g, (all, name) => {
            if (name === "") return "@";
            if (/^[0-9]+$/.test(name)) return "$a[" + (name - 1) + "]";
            if (name === "elems" || name === "slots" || name === "codes") return name;
            if (!(name in names)) unknown.push(name);
            else if (!used.includes(name)) used.push(name);
            return "$" + name;
        });
        // Code for Gambit's own machine: a module of Gerbil may have some that nobody uses. So its value is a function that fails.
        if (unknown.length) return () => new Foreign(() => { throw new Error("not in this runtime: @" + unknown[0] + "@"); });
        const f = new Function("$a", ...used.map(n => "$" + n), statement ? text : "return (" + text + "\n);");
        return a => f(a, ...used.map(n => names[n]));
    };
    function decode(bytes, buffers, list) {
        let at = 0, place = 0;
        const size = () => { at += 4; return bytes[at - 4] | bytes[at - 3] << 8 | bytes[at - 2] << 16 | bytes[at - 1] << 24; };
        // The texts of one request are cut from one string of its bytes, made when the first is asked for, instead of each decoded by itself:
        // a third less for a request of ten short texts. A text with a byte above 127, or of a long request, is decoded as before.
        let all;
        const word = () => {
            const n = size(), from = at; at += n;
            if (bytes.length <= 4096) {
                let bits = 0;
                for (let i = from; i < at; i++) bits |= bytes[i];
                if (bits < 128) return (all === undefined ? all = String.fromCharCode.apply(null, bytes) : all).substring(from, at);
            }
            return fromUtf8(bytes.subarray(from, at));
        };
        const many = () => { const n = size(), a = new Array(n); for (let i = 0; i < n; i++) a[i] = value(); return a; };
        function value() {
            const kind = String.fromCharCode(bytes[at++]);
            switch (kind) {
                case "i": return size();
                case "n": return BigInt(word());
                case "d": { const s = word(); return new Flonum(s === "+inf.0" ? Infinity : s === "-inf.0" ? -Infinity : s === "+nan.0" ? NaN : Number(s)); }
                case "s": case "y": case "k": case "c": return textOf(kind, word());
                case "h": return new ScmChar(size());
                case ".": { const items = many(); let l = value(); for (let i = items.length - 1; i >= 0; i--) l = new Pair(items[i], l); return l; }
                case "b": return buffers(size(), place++);
                case "t": return true;
                case "f": return false;
                case "v": return undefined;
                case "a": return ABSENT;
                case "0": return null;
                case "(": {                                        // the pairs, first to last
                    const n = size();
                    if (n === 0) return null;
                    const first = new Pair(value(), null);
                    for (let i = 1, last = first; i < n; i++) last = last.b = new Pair(value(), null);
                    return first;
                }
                case "#": return many();
                case "T": {
                    const k = size(), n = size(), x = new typed[k](bytes.slice((at += n) - n, at).buffer);
                    list.push(watched(place++, x, bytes.slice(at - n, at), x.BYTES_PER_ELEMENT));
                    return x;
                }
                case "o": return unraw(objects.get(size()));
                case "g": { const n = size(), x = objects.get(n); objects.delete(n); return unraw(x); }     // given for this request only
                case "F": { const n = size(), x = objects.get(n); objects.delete(n); return x.val; }     // a procedure: the function
                case "S": return new Scm(texts.ref(size()));
                default: throw new Error("a request that means nothing");
            }
        }
        return value();
    }
    function encode(x) {
        const out = [], number = n => out.push(n & 255, n >> 8 & 255, n >> 16 & 255, n >> 24 & 255);
        const put = (kind, bytes) => { out.push(kind.charCodeAt(0)); number(bytes.length); for (const b of bytes) out.push(b); };
        const object = (kind, x) => { const id = ++lastObject; objects.set(id, x); out.push(kind.charCodeAt(0)); number(id); };
        const ours = x => x instanceof SchemeRef ? x.n : typeof x === "function" && x.towerSerial;
        const value = x => {
            if (x === undefined) out.push(118);
            else if (x === true || x === false) out.push(x ? 116 : 102);
            else if (typeof x === "number") { out.push(105); number(x); }
            else if (typeof x === "bigint") put("n", utf8(String(x)));
            else if (x instanceof Flonum) put("d", utf8(x.val === Infinity ? "+inf.0" : x.val === -Infinity ? "-inf.0" : x.val !== x.val ? "+nan.0" : Object.is(x.val, -0) ? "-0.0" : String(x.val)));
            else if (x instanceof Text) put(x.kind, utf8(x.text));
            else if (x instanceof Bytes) put("b", x.elems);
            else if (kindOf(x)) { out.push(84); number(+kindOf(x)); number(x.byteLength); for (const b of new Uint8Array(x.buffer, x.byteOffset, x.byteLength)) out.push(b); }
            else if (ours(x)) { referred.push(x); out.push(113); number(ours(x)); }
            else if (typeof x === "function") object("p", raw(x));
            // foreign(x) of a value that was only passed on is that value; of a procedure it stays foreign, and its `a' is the procedure
            else if (x instanceof Foreign) { if (x.val instanceof SchemeRef) value(x.val); else object("o", x); }
            else if (x === null) out.push(48);
            else if (x instanceof Pair) { const l = []; let p = x; for (; p instanceof Pair; p = p.b) l.push(p.a); out.push(p === null ? 40 : 46); number(l.length); l.forEach(value); if (p !== null) value(p); }
            else if (x instanceof ScmChar) put("c", utf8(String.fromCodePoint(x.code)));
            else if (x instanceof Scm) value(x.val);
            else if (x === ABSENT) out.push(97);
            else if (Array.isArray(x)) { out.push(35); number(x.length); x.forEach(value); }
            else object("o", raw(x));
        };
        value(x);
        return Uint8Array.from(out);
    }
    // Texts that the compiler has put into prog.js, instead of being compiled here: lib/gambit/gambit-inline.scm. Their arguments come one by one, by bodies of
    // define-host, so these find us by a name of the whole engine, which each program sets when it enters. A call has a frame of its own for its arguments
    // and its result, under a number: threads may switch while the arguments are given, and a text may run another one. An argument that is not simple is
    // sent as a request before, #(#t 0 value), and waits under a number; a result that is not simple is fetched by #(#t 1 number).
    const texts = (() => {
        // Frames are used again: their arguments are not, as a text may keep them
        const stored = new Map(), frames = [null], free = [];
        let lastStored = 0;
        const next = (map, n) => { do n = (n + 1) % 0x40000000 || 1; while (map.has(n)); return n; };
        const keep = x => { stored.set(lastStored = next(stored, lastStored), x); return lastStored; };
        const done = id => { const f = frames[id], x = f.result; f.args = f.result = null; free.push(id); return x; };
        const pending = new Map();                            // of a stored argument, or the result of `apply': what is watched in it
        const put = (f, x) => {
            if (f.copies) for (const [w, copy] of f.copies) bytesAt(w, copy.length).set(copy);
            if (f.list) {
                const out = changes(f.list);
                if (out.length) f.changes = out;
            }
            if ((f.copies || f.list) && x && typeof x.then === "function") {
                x = new Promise((done, failed) => x.then(done, failed));
                const list = f.list || [];
                if (f.copies) f.kept.forEach((copy, k) => list.push(watched(f.places + k, copy, copy.slice(), 1)));
                held.set(x, list);
            }
            f.result = x;
        };
        // The vectors of a stored argument, after those that the frame has
        const move = (f, h) => {
            const list = pending.get(h);
            if (!list) return;
            pending.delete(h);
            if (!f.list) f.list = [];
            for (const w of list) f.list.push(Object.assign(w, { at: f.places + w.at }));
            f.places += list.places;
        };
        const arg = (id, x) => { frames[id].args.push(x); };
        const refs = new Map(), dropped = [];                 // n -> a WeakRef of what JavaScript holds for it
        const registry = G.FinalizationRegistry && new FinalizationRegistry(n => { const r = refs.get(n); if (r && !r.deref()) { refs.delete(n); dropped.push(n); } });
        const holding = (n, make) => {
            let x = refs.get(n) && refs.get(n).deref();
            if (!x) { x = make(); refs.set(n, G.WeakRef ? new WeakRef(x) : { deref: () => x }); if (registry) registry.register(x, n); }
            return x;
        };
        return {
            names, keep, put, arg, pending,
            argStored: (id, h) => { const x = stored.get(h); stored.delete(h); move(frames[id], h); arg(id, x); },
            changes: id => { const out = frames[id].changes; frames[id].changes = null; return out; },
            foreign: x => new Foreign(x),
            // Objects to and from `js' values of the program. A Foreign wraps what a slot of the bridge cannot hold by itself
            taken: n => { const x = objects.get(n); objects.delete(n); return x instanceof Foreign && x.val !== null && (typeof x.val === "object" || typeof x.val === "function") ? x.val : x; },
            give: x => { objects.set(++lastObject, x instanceof Foreign || x instanceof Raw ? x : new Foreign(x)); return lastObject; },
            // What JavaScript holds of the program, by number: each made once, and told when it is dropped
            ref: n => holding(n, () => new SchemeRef(n)),
            wrap: (f, sync, n) => {
                const call = args => { const box = { args, failed: false, result: undefined, error: undefined }; return [box, f(box)]; };
                const end = box => { if (box.failed) throw box.error; return box.result; };
                // An ordinary procedure runs later, also if the call is made at once, and the function gives a promise; (js-sync procedure) runs now
                if (sync) return (...args) => end(call(args)[0]);
                return holding(n, () => Object.assign((...args) => Promise.resolve().then(() => { const [box, done] = call(args); return Promise.resolve(done).then(() => end(box)); }), { towerSerial: n }));
            },
            // A number may have gone to JavaScript again since: then it is not dropped
            dropped: () => { while (dropped.length) { const n = dropped.pop(); if (!refs.has(n)) return n; } return 0; },
            apply: h => {
                const [f, ...l] = stored.get(h); stored.delete(h);
                const list = pending.get(h);
                pending.delete(h);
                let r, n;
                try { r = (f instanceof Foreign ? f.val : f)(...l.map(toHost)); r = r && typeof r.then === "function" ? r : fromHost(r); }
                catch (e) { r = new Thrown(e); }
                n = keep(r);
                if (list) pending.set(n, list);
                return r && typeof r.then === "function" ? -n : n;
            },
            called: (f, x) => { if (x && typeof x.then === "function") { f.then = true; put(f, x); } else put(f, fromHost(x)); },
            // For a text with import(: the module is found from here, not from prog.js. "gerbil:id" is a module of the program, which the
            // program runs when it is first imported; it sets `modules' for that (%gambit-modules, lib/gambit/gambit-syntax.sld).
            // A bare name comes with `own', the import() that prog.js has for it. What the option `imports' gives for a name is taken instead
            import: (name, own) => {
                if (!name.startsWith("gerbil:")) {
                    for (const names of Object.values(host.imports || {}))
                        if (Object.prototype.hasOwnProperty.call(names, name)) return Promise.resolve(names[name]);
                    return own ? own() : import(name);
                }
                // A file that a module imports when it runs, where a link step left it to the option `imports': "gerbil:file/module id|./x.js"
                if (name.startsWith("gerbil:file/")) {
                    const bar = name.indexOf("|"), module = name.slice(12, bar), from = name.slice(bar + 1), given = host.imports && host.imports[module];
                    if (!given || !Object.prototype.hasOwnProperty.call(given, from))
                        return Promise.reject(new Error("module " + module + ": the option imports has nothing for " + JSON.stringify(from)));
                    return Promise.resolve(typeof given[from] === "function" ? given[from]() : given[from]);
                }
                const id = name.slice(7);
                return texts.modules ? texts.modules(id) : Promise.reject(new Error("no module " + id + " in this program"));
            },
            modules: null,
            stored: h => { const x = stored.get(h); stored.delete(h); pending.delete(h); return x; },
            open: () => {
                const id = free.length ? free.pop() : frames.push({ args: null, copies: null, result: null }) - 1, f = frames[id];
                f.args = [];
                f.copies = f.kept = f.list = f.changes = null;
                f.places = 0;
                return id;
            },
            string: (id, s) => arg(id, textOf("s", s)),
            object: (id, x) => arg(id, x instanceof Raw ? x.val : x instanceof Foreign ? x : new Foreign(x)),
            // At the address p, n bytes, for argument i: a copy, the same one for the same bytevector, which is put back when the text returns
            bytes: (id, i, p, n) => {
                const f = frames[id];
                if (!f.copies) { f.copies = new Map(); f.kept = []; }
                if (!f.copies.has(p)) f.copies.set(p, bytesAt(p, n).slice());
                f.args[i] = new Bytes(f.copies.get(p));
                f.kept.push(f.copies.get(p));
            },
            frame: id => frames[id],
            fail: (f, e) => put(f, new Failure(String(e))),
            kind: id => {
                if (frames[id].changes) return 9;                  // first what has been written: #(#t 3 id)
                const r = frames[id].result;
                if (frames[id].then) { frames[id].then = false; return 8; }
                const k = typeof r === "number" ? 1 : r instanceof Flonum ? 2 : r === true ? 3 : r === false ? 4 : r === undefined ? 5
                    : r instanceof Text && r.kind === "s" ? 6 : r instanceof Failure ? 7 : 0;
                if (k >= 3 && k <= 5) done(id);
                return k;
            },
            int: id => done(id) | 0,
            double: id => done(id).val,
            text: id => done(id).text,
            result: id => keep(done(id)),
        };
    })();
    // What an import-js asks for, where a link step left it to whoever starts the program: the option `imports`, { "module id": { from: the module } },
    // the module as import(from) would give it
    G.tower$imports = (module, from) => {
        const names = host.imports && host.imports[module];
        if (names && Object.prototype.hasOwnProperty.call(names, from)) return names[from];
        throw new Error("module " + module + ": the option imports has nothing for " + JSON.stringify(from));
    };
    // Promises. While the program runs, nothing else does, and none is ever settled. So when all its threads wait, we ask it to leave (`poll_oneoff' below, and
    // $schedule in src/wasm-runtime.scm); it goes on by _resume. A thread waits for a promise as for input: the file descriptor is `promised' + its number.
    class Promised { constructor(id) { this.id = id; this.done = false; this.failed = false; this.value = undefined; } }
    const promised = 1 << 24, promises = new Map(), LEFT = 2128, LEAVE = 6;
    const turns = { needed: !!host.failed, last: 0, just: false, wait: 0, settled: null };        // needed: from the first promise on, or always
    let lastPromise = 0;
    const another = () => {
        do lastPromise = lastPromise % (promised - 1) + 1; while (promises.has(lastPromise));          // after a wrap, an old one may still be waiting
        const p = new Promised(lastPromise);
        promises.set(p.id, p);
        return p;
    };
    const settledAlready = value => Object.assign(another(), { done: true, value });
    // Something has happened: if the program has left to wait, it goes on
    const wake = () => { if (turns.settled && !ended) turns.settled(); };
    const expect = promise => {
        const p = another(), settle = failed => value => { p.done = true; p.failed = failed; p.value = value; if (failed) p.error = value; wake(); };
        turns.needed = true;
        promise.then(settle(false), settle(true));
        return p;
    };
    // ---- Checkpoints (snapshot.mjs): the memory and the globals of a program that has left to be saved, from which another process goes on.
    // What is in JavaScript is not saved, so there must be nothing: each of these is as in a new process, or no checkpoint is taken.
    // tests/wasm/snapshot.mjs checks that every table, list and counter of this file is here or among those that a new process makes anew.
    let checkpoint = false;
    const holds = () => [
        ["files", files.size > 5], ["functions", functions.size], ["incoming", incoming.length], ["calls", calls.size], ["declarations", sources.some(s => s[1] === 2)],
        ["objects", objects.size], ["answers", answers.size], ["loaded", loaded.size], ["fetched", fetched.size],
        ["slots", slots], ["parts", parts !== undefined], ["promises", promises.size], ["host values", hostValues()],
    ].filter(x => x[1]).map(x => x[0]);
    const saved = () => ({ memory: new Uint8Array(exports.memory.buffer), texts: sources,
        globals: Object.entries(exports).filter(([name]) => name[0] === "=").map(([name, g]) => [name, String(g.value)]) });
    // Instead of its start, a program goes on where another one was saved
    const restore = (module, instance, state) => {
        program = { module, exports: instance.exports }; exports = instance.exports;
        memory = exports.memory; resume = exports._resume; record(module); holdTurns();
        const begins = memory.buffer.byteLength, pages = (state.size - begins) / 65536;
        if (pages > 0) memory.grow(pages);
        const m = new Uint8Array(memory.buffer);
        m.fill(0, 0, begins);                       // where the module has put its static data and the saved program had nothing
        state.read(m);
        // The program holds the numbers of the texts of JavaScript that it has had compiled: compiled again, in the same order
        for (const [t, statement] of state.texts) { sources.push([t, statement]); compiled.push(compile(t, statement)); }
        for (const [name, value] of state.globals) exports[name].value = typeof exports[name].value === "bigint" ? BigInt(value) : Number(value);
        run(resume);
    };
    // A turn of the event loop. A timer of 0 would be clamped to milliseconds in a page; a message is not.
    const soon = G.setImmediate || (!G.MessageChannel ? f => setTimeout(f, 0) : (() => {
        let channel = null;
        const queue = [];
        return f => {
            if (!channel) { channel = new MessageChannel(); channel.port1.onmessage = () => queue.shift()(); }
            queue.push(f);
            channel.port2.postMessage(0);
        };
    })());
    // Since when the program has run on without a turn of the event loop between: `idle' once the probe that we send when it leaves to wait
    // has come back, so whatever wakes it after that starts a new run.
    let began = 0, idle = false, probing = false;
    // Only a page has something to draw: there a handler gets its turn after this long, in nanoseconds
    const holdTurns = () => { if (G.document && exports["long-breath"]) exports["long-breath"].value = 100000000n; };
    // Milliseconds without a turn that a handler of the page gets while it holds the turns back; else 0
    const longAfter = () => exports.held && exports.held.value !== 5n ? Number(exports["long-breath"].value) / 1e6 : 0;
    const probe = () => { probing = false; idle = true; };
    // Run the program until it ends, or leaves
    const run = enter => {
        if (ended) return;                                  // a program that has ended is not entered again
        if (!host.failed) return turn(enter);
        try { turn(enter); } catch (e) { if (!e.towerExit) ended = true; host.failed(e); }              // also when it has ended, which nobody hears any more
    };
    // The texts of prog.js find the program that runs by the name tower$text: each entry sets it, and puts back what was there
    const enterWith = enter => {
        const was = G.tower$text;
        G.tower$text = texts;
        if (!("foreign" in G)) G.foreign = texts.foreign;           // Gambit's global function
        try { enter(); } finally { G.tower$text = was; }
    };
    const turn = enter => {
        turns.wait = Infinity;
        running = true;
        try { enterWith(enter); } finally { running = false; }
        if (!view().getUint32(LEFT, true)) return exit(0);
        // It has asked to be saved (%wasm-checkpoint): nothing is on the stack of the engine now
        if (checkpoint) {
            checkpoint = false;
            const held = holds();
            host.checkpoint.take(held.length ? null : saved(), held);
            return soon(() => run(resume));
        }
        // 2: a breath. It has run for long, and only lets the page be painted, input and timers come. What the program waits for, and when it
        // had its last turn, stay as they are: what has come in during the turn is treated as at any other time.
        if (view().getUint32(LEFT, true) === 2) return soon(() => { began = Date.now(); run(resume); });
        idle = false;
        if (turns.wait > 0 && !probing) { probing = true; soon(probe); }
        let timer = null, over = false;
        const enterAgain = () => { turns.last = Date.now(); turns.just = true; run(resume); };
        const again = woken => {
            if (over) return;
            over = true; turns.settled = null;
            if (timer !== null) clearTimeout(timer);
            // What it waited for has happened: it goes on as soon as JavaScript returns, which costs less than a turn of the event loop. Timers
            // and input need such turns, so a run that has gone on for a few milliseconds takes one.
            if (idle) { idle = false; began = Date.now(); }
            if (woken && G.queueMicrotask && Date.now() - began < 4) G.queueMicrotask(enterAgain);
            else soon(() => { began = Date.now(); enterAgain(); });
        };
        turns.settled = () => again(true);
        if (turns.wait <= 0) again(); else if (turns.wait < Infinity) timer = setTimeout(() => again(), Math.min(turns.wait, 2147483647));
    };

    // A request: #(code statement? argument ...), for new code, whose number is then the answer; or #(number argument ...); or #(function argument ...);
    // or #(#f number), for what a promise has become. The result is the number of the answer, and its size is in the first 4 bytes of the request then. To fetch it,
    // ask without buffers, with this number at the beginning of a string of that size, or of 4 bytes.
    function javascript(p, n, buffers, asked) {
        p >>>= 0;
        if (!asked) {
            const to = bytesAt(p, n), id = view().getUint32(p, true);
            to.set(answers.get(id).bytes);
            answers.delete(id);
            return id;
        }
        // A bytevector of the request is a copy, the same one for the same bytevector, which is put back when the request is done
        let copies = null;
        const list = [], places = [];                 // the vectors of the request: the number vectors, and the places of the bytevectors
        const buffer = (i, place) => {
            const w = view().getUint32((buffers + 6 + 8 * i) >>> 0, true), size = view().getUint32(w, true);
            if (!copies) copies = new Map();
            if (!copies.has(w)) copies.set(w, bytesAt(w + 6, size).slice());
            places.push(place, copies.get(w));
            return new Bytes(copies.get(w));
        };
        const all = () => {                           // and the bytevectors among them, watched too
            for (let k = 0; k < places.length; k += 2) list.push(watched(places[k], places[k + 1], places[k + 1].slice(), 1));
            places.length = 0;
            return list;
        };
        const awaited = (promise, kept) => {          // a promise that the program waits for, with what is watched for it
            const p = expect(promise);
            p.kept = held.get(promise) || kept;
            return p;
        };
        let result, answer, out = [];
        referred = [];
        try {
            const l = decode(bytesAt(p, n).slice(), buffer, list), what = l.shift();
            if (what === true) {
                if (l[0] === 0) {
                    result = texts.keep(l[1]);
                    if (list.length || places.length) {       // for when it has been an argument
                        const count = list.length + places.length / 2;
                        texts.pending.set(result, Object.assign(all(), { places: count }));
                    }
                }
                else if (l[0] === 3) out = texts.changes(l[1]);
                else {
                    const kept = texts.pending.get(l[1]);
                    result = texts.stored(l[1]);
                    if (kept) out = changes(kept);
                    if (result instanceof Thrown) throw result.error;
                    if (l[0] === 2) result = awaited(result, kept);       // a promise that is waited for
                }
            }
            else if (what instanceof Text) { sources.push([what.text, l[0]]); result = compiled.push(compile(what.text, l[0])) - 1; }
            else if (typeof what === "number") {
                try { result = compiled[what](l); }
                finally { if (list.length) out = changes(list); }
            }
            else if (what === false) {
                result = promises.get(l[0]);
                if (result.done) {
                    if (result.kept) out = changes(result.kept);       // written since the call returned
                    promises.delete(l[0]);
                    if (result.failed) throw result.value;
                    result = fromHost(result.value);
                }
            }
            else {
                try { result = (what instanceof Foreign ? what.val : what)(...l.map(toHost)); }
                finally { if (list.length) out = changes(list); }
                if (result && typeof result.then === "function") {
                    const vectors = list.length || places.length ? all() : null;
                    result = awaited(vectors ? new Promise((done, failed) => result.then(done, failed)) : result, vectors);
                }
                else result = fromHost(result);
            }
            answer = result instanceof Promised ? Uint8Array.from([119, result.id & 255, result.id >> 8 & 255, result.id >> 16 & 255, 0]) : encode(result);
        } catch (e) {
            const message = utf8(String(e));                  // with the name of the error, as in Gambit
            answer = Uint8Array.from([33, message.length & 255, message.length >> 8 & 255, message.length >> 16 & 255, 0, ...message]);
        }
        if (copies) for (const [w, copy] of copies) bytesAt(w + 6, copy.length).set(copy);
        if (out.length) { const rest = answer; answer = new Uint8Array(out.length + rest.length); answer.set(out); answer.set(rest, out.length); }
        view().setUint32(p, answer.length, true);
        answers.set(lastAnswer = lastAnswer % 1073741823 + 1, { bytes: answer, referred });
        return lastAnswer;
    }

    // Side modules (docs/SIDE-MODULES.md): (%load-module path) in src/wasm-runtime.scm. The answer goes to `buffer': the closure that runs
    // the module, 8 bytes, or why it cannot be loaded; the result is the length of that text, or 0.
    let program;                                    // { module, exports }
    const loaded = new Set();                       // paths: a module is loaded once
    const about = module => { const [s] = WebAssembly.Module.customSections(module, "tower"); return s ? text(new Uint8Array(s)) : ""; };
    // (%fetch-module path): the number of a promise while the file comes, 0 once it is here. A failure is kept until %load-module tells it.
    const modulePath = path => host.modulePath ? host.modulePath(path) : path;     // relative names are beside the program, as in a page
    const fetched = new Map();                      // path -> { id } while it comes, then { module } or { error }
    function fetchModule(p, n) {
        const path = text(bytesAt(p, n));
        if (loaded.has(path)) return 0;
        let f = fetched.get(path);
        if (f) return f.id;
        fetched.set(path, f = { id: 0 });
        const coming = expect(Promise.resolve()
            .then(() => (host.fetch || host.load)(modulePath(path)))
            .then(bytes => WebAssembly.compile(bytes))
            // Instantiated here: a page refuses to do that at once for more than 8 MB. What it needs of the program is at hand while the program waits.
            .then(async module => {
                const name = moduleBodies(module);       // its own js bodies come with it
                const bodies = name && await host.bodies(jsOfModule(path), name.slice(3));
                f.instance = await WebAssembly.instantiate(module, moduleImports(module, bodies));
            })
            .catch(error => { f.error = error; })
            .then(() => { f.id = 0; promises.delete(coming.id); }));           // whoever waits finds no such promise, and goes on
        return f.id = coming.id;
    }
    // The program's section is read once: it names all that the program defines, and is long. Slots are taken many at a time: a table that grows is copied.
    let ours, free = 0, slots = 0;
    const interfaceOf = () => ours === undefined ? ours = /^\(tower-base (-?\d+) /.exec(about(program.module)) : ours;
    const takeSlots = n => {
        if (n > slots) { slots = Math.max(n, 65536); free = program.exports.funcref.grow(slots); }
        const first = free;
        free += n;
        slots -= n;
        return first;
    };
    // A program that is split is several files: program.wasm, the cold file of --cold, and with modules.py --files one file, maybe with a cold one
    // of its own, for what only some modules need. The section "files" of program.wasm lists them, a line "INDEX NAME [after NAME ...]" each, INDEX
    // from 1; NAME is in program.NAME.wasm, and those after `after' must be there before it. Without the section there is the cold file, index 0.
    // Each has the imports of the program and what it exports. A stub asks for its file (-4, -5), %wasm-load-file asks by name (-7): if it can be
    // had at once it is loaded, else the thread waits, while it comes. A failure is told once, and the next one who asks fetches again.
    let parts;                                     // index or name -> { index, name, after, there, coming: { id, idle, error, done } }
    const part = key => {
        if (!parts) {
            parts = new Map();
            const [s] = WebAssembly.Module.customSections(program.module, "files");
            for (const line of s ? text(new Uint8Array(s)).split("\n") : []) {
                const [index, name, , ...after] = line.split(" ");
                if (!name) continue;
                const f = { index: Number(index), name, after, there: false };
                parts.set(name, f); parts.set(Number(index), f);
            }
            parts.set(0, parts.get("cold") || { name: "cold", after: [], there: false });
            parts.set("cold", parts.get(0));
            if (!s) parts.set(1, parts.get(0));    // --cold without --files: stubs ask for file 1, and there is no list
        }
        let f = parts.get(key);
        // A name that the list lacks, where there is one: a file of which nothing is hot has only its cold one, or nothing at all
        if (!f) parts.set(key, f = { name: String(key), after: [], there: typeof key === "string" && parts.has(1) });
        return f;
    };
    let debugWanted, debugThere = false;           // as for a file of the program: the descriptions (--debug-file)
    // The files say what build they are: the digest, and in the first "name" if the others have it in their names (--cold-digest-name)
    const build = module => { const [s] = WebAssembly.Module.customSections(module, "cold"); return s ? text(new Uint8Array(s)).split(" ") : [""]; };
    const otherBuild = new Error("it is of another build than the program");
    const filePath = f => {                                                        // as the program was named to us
        const path = f.name === "cold" && host.cold || (host.stem || host.args[0].replace(/\.wasm$/, "")) + "." + f.name + ".wasm";
        const [digest, named] = build(program.module);
        return named ? path.replace(/\.wasm$/, "." + digest + ".wasm") : path;
    };
    const what = f => f.name === "cold" ? "the cold part of the program" : "the file " + f.name + " of the program";
    const coldLater = G.process && G.process.env && G.process.env.TOWER_COLD_ASYNC;    // for tests: as if it could not be had at once
    const fileImports = module => {
        if (build(module)[0] !== build(program.module)[0]) throw otherBuild;
        return Object.assign({}, imported, { main: exports });
    };
    // A page: the cold file of a file that is there comes while the program runs
    // Nothing needs a cold file to draw: a page asks for it when the other files that are wanted are here and it has had a turn to paint, so that it
    // does not take the line from those, or from what the page itself fetches. A call of a cold procedure asks for it at once (fileWait).
    const colds = new Set();
    let partsComing = 0, asking = false;                 // files on their way that are not cold ones; whether the turn after the next paint is asked for
    const coldsSoon = () => {
        if (asking || partsComing) return;
        asking = true;
        let done = false;
        // Two at a time: a call that waits for one that is not asked for yet then gets it at once, not behind all the others
        const next = () => {
            const key = colds.values().next().value;
            if (key === undefined || partsComing) return;
            colds.delete(key);
            fileLater(key).then(next, next);
        };
        const go = () => {
            if (done) return;
            done = true; asking = false;
            next(); next();
        };
        const idle = () => G.requestIdleCallback ? G.requestIdleCallback(go, { timeout: 1000 }) : setTimeout(go, 0);
        if (G.requestAnimationFrame) G.requestAnimationFrame(idle); else setTimeout(idle, 0);
        setTimeout(go, 2000);                      // a page that is not shown paints nothing
    };
    const coldWanted = key => { colds.add(key); coldsSoon(); };
    const coldToo = f => { const c = f.name + ".cold"; if (host.compile && !host.coldLazy && parts.has(c)) coldWanted(c); };
    // At once: only where the file is here, and small enough for the engine (a page may refuse more than 8 MB); else it is waited for.
    function fileNow(key, must) {
        const f = part(key);
        if (f.there) return 1;
        // must: somebody cannot wait. A file that has come and is compiled is only instantiated
        const of = f.name.endsWith(".cold") && parts.get(f.name.slice(0, -5));
        if (coldLater || !f.after.every(name => fileNow(name, must)) || of && !fileNow(of.name, must)) return 0;
        try {
            const module = f.coming && f.coming.module || new WebAssembly.Module(must ? host.now(filePath(f), !!f.coming) : host.load(filePath(f)));
            new WebAssembly.Instance(module, fileImports(module));
        } catch (e) {
            f.why = e;
            if (e === otherBuild) f.coming = { id: 0, error: e, done: Promise.resolve() };
            return 0;
        }
        f.there = true;
        if (f.coming && f.coming.came) f.coming.came();           // who waits for it need not wait for the fetch
        coldToo(f);
        return 1;
    }
    // Fetch it, in a promise that nobody waits for if `idle'. A failure then is nobody's error: the next one who asks tries again.
    function fileFetch(f, idle) {
        const c = f.coming = { id: 0, idle };
        const trace = f.name === "cold" ? undefined : f.name;
        if (host.coldTrace) host.coldTrace("fetch", trace);
        const first = f.after.map(name => fileLater(name, idle)), path = () => filePath(f);
        // A cold file that is wanted before its file is there is instantiated after it: the file's stubs would take its procedures' slots
        const of = f.name.endsWith(".cold") && parts.get(f.name.slice(0, -5));
        if (of && !of.there) first.push(fileLater(of.name, idle));
        const bytes = Promise.resolve()
            .then(() => host.compile ? host.compile(path(), !idle) : Promise.resolve((host.fetch || host.load)(path())).then(b => WebAssembly.compile(b)))
            .then(module => c.module = module);
        // Instantiated here and at once: one that was under way could write the file's data again, over what the program has changed since it
        // was loaded for somebody who could not wait (fileNow)
        const whole = Promise.all([bytes, ...first]).then(([module]) => f.there || new WebAssembly.Instance(module, fileImports(module)));
        c.done = Promise.race([new Promise(came => c.came = came), whole])
            .then(() => { f.there = true; if (host.coldTrace) host.coldTrace("ready", trace); coldToo(f); },
                  error => {
                      c.error = error; if (c.idle && f.coming === c) f.coming = undefined;
                      if (!c.idle) unsaid = what(f) + " could not be loaded: " + messageOf(error);
                  });
        const coming = expect(c.done.then(() => { promises.delete(coming.id); }));
        c.id = coming.id;
        if (f.name !== "cold" && !f.name.endsWith(".cold")) { partsComing++; c.done.then(() => { if (!--partsComing && colds.size) coldsSoon(); }); }
        return c.id;
    }
    // A promise that it is there, for preload and the "after" of others; its error is that of the fetch
    function fileLater(key, idle = true) {
        const f = part(key);
        if (f.there) { coldToo(f); return Promise.resolve(); }
        if (!f.coming || f.coming.error) fileFetch(f, idle);
        const c = f.coming, done = c.done.then(() => { if (!f.there) throw c.error; });
        done.catch(() => {});
        return done;
    }
    // %wasm-load-file (-7): 0, it is there; the number of its promise; or -1, it cannot be had, -2, of another build
    function fileByName(name) {
        const f = part(name);
        if (f.there) { coldToo(f); return 0; }
        const c = f.coming;
        if (c && c.error) { f.coming = undefined; return c.error === otherBuild ? -2 : -1; }
        if (!c) return fileFetch(f, false);
        c.idle = false;
        return c.id;
    }
    // A stub waits (-5): 0, it is there; else the number of its promise; or -1, it cannot be had, -2, of another build. A failure is told once,
    // and the next call fetches again. reporting: wanted while the error that says so is reported: then we end here. cannotWait: during a call
    // from JavaScript, only -2 or not. stub: the index of the file times 2^24, and the slot. So 8 bits for the index: of more than 255 numbered
    // files (--files, and --cold gives each a second number) one past that would be taken for another.
    let coldNested = 0;
    function fileWait(reporting, cannotWait, stub) {
        const f = part(stub >>> 24), slot = stub & 0xffffff;
        if (f.there) return 0;
        if (host.coldTrace && !reporting) host.coldTrace("wait", slotName(slot));
        const error = f.coming && f.coming.error;
        if (!reporting) coldNested = 0;
        // During a call from JavaScript the program never ends here: the error goes to the caller. (coldNested: unless reporting it comes back
        // here again and again, which means that what reports is not there.)
        if (reporting && (cannotWait ? ++coldNested > 100 : error)) {
            host.write(2, utf8("tower: " + (error === otherBuild ? what(f).replace(" of the program", "") + " is of another build than the program"
                : what(f) + " cannot be loaded" + (error ? ": " + messageOf(error) : "")) + "\n"));
            exit(70);
        }
        if (error && (!cannotWait || error === otherBuild)) { f.coming = undefined; return error === otherBuild ? -2 : -1; }
        if (cannotWait) {
            // A page: better that it stands still while the file comes than that the program does not do what was asked of it
            let name = slotName(slot);         // before its file fills the slot
            if (!WebAssembly.Module.customSections(program.module, "name").length) name += " (the build's .slots file names it)";
            if (host.now && fileNow(f.name, true)) {
                console.warn("tower: a call from JavaScript needed " + name + " before " + what(f) + " was there, which was loaded " +
                    "synchronously: record it in the list of --cold");
                return 0;
            }
            if (f.coming && f.coming.error === otherBuild) return -2;
            host.write(2, utf8("tower: a call from JavaScript, which cannot wait, needs " + name + " of " +
                (f.name === "cold" ? "the second file" : "the file " + f.name) + ", which is not there yet" + (f.why ? ": " + messageOf(f.why) : "") + "\n"));
            return 1;
        }
        if (f.coming) f.coming.idle = false;                        // somebody waits for it now
        return f.coming ? f.coming.id : fileFetch(f, false);
    }
    // { preload: [module ids] }: nobody waits for these, and an error here is nobody's: the import tries again, and tells
    let manifest;
    function preload(ids) {
        if (!manifest) manifest = host.manifest;
        if (!manifest || typeof manifest !== "object" || typeof URL === "function" && manifest instanceof URL)
            manifest = Promise.resolve((host.fetch || host.load)(manifest || (host.stem || host.args[0].replace(/\.wasm$/, "")) + ".files.json"))
                .then(bytes => JSON.parse(utf8Decoder ? utf8Decoder.decode(bytes) : fromUtf8(new Uint8Array(bytes))));
        return Promise.resolve(manifest).then(m => Promise.all(ids.flatMap(id => m.modules[id] || []).map(name => fileLater(name)))).then(() => {}, () => { manifest = undefined; });
    }
    // What backtraces need, in a file of its own (--debug-file): fetched when first wanted, and written where the program expects it. The section
    // "debug" of the program says which build and where. 0: there; -1: it cannot be had (a failure is told once); else its promise. canWait: not
    // during a call from JavaScript.
    function debugLoad(canWait) {
        if (debugThere) return 0;
        const [section] = WebAssembly.Module.customSections(program.module, "debug");
        if (!section) return -1;
        const [digest, address] = text(new Uint8Array(section)).split(" "), head = utf8("tower-debug " + digest + "\n");
        const path = host.debug || host.args[0].replace(/\.wasm$/, "") + ".debug";
        const put = file => {
            const b = new Uint8Array(file.buffer || file, file.byteOffset || 0, file.byteLength);
            if (!head.every((c, i) => b[i] === c)) throw new Error("another build");
            bytesAt(Number(address), b.length - head.length).set(b.subarray(head.length));
            debugThere = true;
        };
        try { put(host.load(path)); return 0; } catch (e) { /* then it is fetched */ }
        if (debugWanted && debugWanted.error) { debugWanted = undefined; return -1; }
        if (!canWait || !host.fetch) return -1;
        if (debugWanted) return debugWanted.id;
        const c = debugWanted = { id: 0 };
        const coming = expect(Promise.resolve().then(() => host.fetch(path)).then(put)
            .catch(error => { c.error = error || true; }).then(() => { promises.delete(coming.id); }));
        return c.id = coming.id;
    }
    // The name of the procedure whose stub is in a slot: a function's own `name' is its number in the module, and the section "name" says the rest.
    function coldName(slot, buffer, size) {
        const bytes = utf8(slotName(slot)).subarray(0, size);
        bytesAt(buffer, bytes.length).set(bytes);
        return bytes.length;
    }
    function slotName(slot) {
        let name = "the procedure in slot " + slot;
        const section = WebAssembly.Module.customSections(program.module, "name")[0];
        const wanted = Number(exports.funcref.get(slot).name);
        if (section) {
            const b = new Uint8Array(section);
            let i = 0;
            const number = () => { let r = 0, s = 0, c; do { c = b[i++]; r |= (c & 127) << s; s += 7; } while (c & 128); return r >>> 0; };
            while (i < b.length) {
                const id = b[i++], end = number() + i;
                if (id === 1)
                    for (let left = number(); left > 0; left--) {
                        const index = number(), length = number();
                        if (index === wanted) { name = text(b.subarray(i, i + length)); break; }
                        i += length;
                    }
                i = end;
            }
        }
        return name;
    }
    // What a module is instantiated with: a place for its data and slots for its functions, both of the sizes that it names. Those of a module that does
    // not fit this program are not looked for.
    const jsOfModule = path => modulePath(path).replace(/\.wasm$/, "") + ".js";
    // The name of the .js of a module, or nothing: it says in its section that it has one
    const moduleBodies = module => (/^\(tower-module -?\d+ \d+ \d+ "(js:[0-9a-f]+)"\)/.exec(about(module)) || [])[1];
    // bodies: what the module's .js exports, if it has js bodies
    function moduleImports(module, bodies) {
        const wanted = interfaceOf();
        if (!wanted) throw new Error("this program was not made for modules: see --with-modules");
        const sizes = /^\(tower-module (-?\d+) (\d+) (\d+)[ )]/.exec(about(module));
        if (!sizes || sizes[1] !== wanted[1]) throw new Error("not a module for this program");
        const data = program.exports.$place(Number(sizes[2])) >>> 0, table = takeSlots(Number(sizes[3]));
        const name = moduleBodies(module);
        return { ...imported, base: program.exports, ...(name && { [name]: importsOfBodies(name, bodies) }),
            module: { "data-base": data, data64: BigInt(data), "table-base": table, code64: BigInt(8 * table) } };
    }
    function loadModule(p, n, buffer, size) {
        const path = text(bytesAt(p, n));
        let instance;
        if (loaded.has(path)) { view().setBigInt64(buffer >>> 0, 0n, true); return 0; }
        try {
            const f = fetched.get(path);
            if (f && !f.id) fetched.delete(path);
            if (f && f.error) throw f.error;
            instance = f && f.instance;
            if (!instance) {                        // not fetched in a promise: it is read and instantiated at once
                const module = new WebAssembly.Module(host.load(modulePath(path)));
                let bodies;
                const name = moduleBodies(module);
                if (name) {
                    if (!host.bodiesNow) throw new Error("it has js bodies, which cannot be loaded at once here: import it with %import-modules");
                    bodies = host.bodiesNow(jsOfModule(path));
                }
                instance = new WebAssembly.Instance(module, moduleImports(module, bodies));
            }
        } catch (e) {
            const message = utf8(path + ": " + String(e && (e.code || e.message) || e)).subarray(0, size);
            bytesAt(buffer, message.length).set(message);
            return message.length;
        }
        loaded.add(path);                           // before it runs: modules may load each other
        const run = instance.exports._load();
        view().setBigInt64(buffer >>> 0, run, true);
        return 0;
    }

    const transfer = f => guarded((fd, vectors, count, result) => {
        let total = 0;
        for (let i = 0; i < count; i++) {
            const v = view(), at = (vectors >>> 0) + 8 * i, n = v.getUint32(at + 4, true);
            const done = f(fd, bytesAt(v.getUint32(at, true), n));
            total += done;
            if (done < n) break;
        }
        put32(result, total);
    });
    const encoded = host.args.map(a => utf8(a + "\0"));
    const system = {
        fd_write: transfer((fd, bytes) => { if (fd === 2) unsaid = null; const f = file(fd); return f.standard ? host.write(fd, bytes) : fs.writeSync(f.real, bytes, 0, bytes.length); }),
        fd_read: transfer((fd, bytes) => {
            const f = file(fd);
            if (f.standard)
                try { return host.read(fd, bytes); } catch (e) { if (e.code === "EOF") return 0; throw e; }
            if (f.bytes) { const part = f.bytes.subarray(f.at, f.at + bytes.length); bytes.set(part); f.at += part.length; return part.length; }
            return fs.readSync(f.real, bytes, 0, bytes.length, null);
        }),
        fd_close: guarded(fd => { const f = file(fd); files.delete(fd); if (f.real !== undefined) fs.closeSync(f.real); }),
        fd_fdstat_get: guarded((fd, result) => {
            const f = file(fd);
            bytesAt(result, 24).fill(0);
            view().setUint8(result >>> 0, f.standard ? (host.terminal(fd) ? 2 : 0) : f.path !== undefined ? 3 : 4);
        }),
        fd_prestat_get: guarded((fd, result) => { const f = file(fd); if (!f.name) throw failure("EBADF"); put32(result, 0); put32(result + 4, f.name.length); }),
        fd_prestat_dir_name: guarded((fd, p, n) => { bytesAt(p, n).set(utf8(file(fd).name).subarray(0, n)); }),
        path_open: guarded((directory, look, p, n, how, rights, inherited, flags, result) => {
            const path = pathAt(directory, p, n);
            if (special[path]) { put32(result, add({ bytes: special[path](), at: 0 })); return; }
            if (how & 2) {
                if (!fs.statSync(path).isDirectory()) throw failure("ENOTDIR");
                const names = [".", ".."].concat(fs.readdirSync(path));
                put32(result, add({ path, names }));
                return;
            }
            const mode = (rights & 64n ? C.O_WRONLY : C.O_RDONLY) | (how & 1 ? C.O_CREAT : 0) | (how & 8 ? C.O_TRUNC : 0) | (flags & 1 ? C.O_APPEND : 0);
            put32(result, add({ real: fs.openSync(path, mode, 0o666) }));
        }),
        path_unlink_file: guarded((directory, p, n) => { fs.unlinkSync(pathAt(directory, p, n)); }),
        path_remove_directory: guarded((directory, p, n) => { fs.rmdirSync(pathAt(directory, p, n)); }),
        path_create_directory: guarded((directory, p, n) => { fs.mkdirSync(pathAt(directory, p, n)); }),
        path_symlink: guarded((text, size, directory, p, n) => {
            if (!fs.symlinkSync) throw failure("ENOSYS");
            fs.symlinkSync(fromUtf8(bytesAt(text, size)), pathAt(directory, p, n));
        }),
        path_rename: guarded((directory, p, n, other, to, bytes) => { fs.renameSync(pathAt(directory, p, n), pathAt(other, to, bytes)); }),
        path_filestat_get: guarded((directory, look, p, n, result) => {
            const path = pathAt(directory, p, n), s = special[path] ? null : (look & 1 || !fs.lstatSync ? fs.statSync : fs.lstatSync)(path);
            bytesAt(result, 64).fill(0);
            view().setUint8((result >>> 0) + 16, !s || s.isFile() ? 4 : s.isDirectory() ? 3 : s.isSymbolicLink && s.isSymbolicLink() ? 7 : s.isCharacterDevice() ? 2
                : s.isSocket && s.isSocket() ? 6 : 0);
            if (!s) return;
            put64(result, s.dev || 0);
            put64(result + 8, s.ino || 0);
            put64(result + 24, s.nlink || 0);
            put64(result + 32, s.size);
            put64(result + 40, BigInt(Math.max(0, Math.round((s.atimeMs || 0) * 1000))) * 1000n);
            put64(result + 48, BigInt(Math.max(0, Math.round(s.mtimeMs * 1000))) * 1000n);
            put64(result + 56, BigInt(Math.max(0, Math.round((s.ctimeMs || 0) * 1000))) * 1000n);
        }),
        path_filestat_set_times: guarded((directory, look, p, n, atim, mtim, flags) => {
            const path = pathAt(directory, p, n), now = Date.now() / 1000;
            if (!fs.utimesSync) throw failure("ENOSYS");
            fs.utimesSync(path, (flags & 1) ? Number(atim) / 1e9 : (flags & 2) ? now : 0,
                                (flags & 4) ? Number(mtim) / 1e9 : (flags & 8) ? now : 0);
        }),
        // More than WASI says: where any file is, without symbolic links. And we are /proc/self/exe.
        path_readlink: guarded((directory, p, n, buffer, size, result) => {
            if (directory === -1) { put32(result, javascript(p, n, buffer, size)); return; }
            if (directory === -2) { put32(result, loadModule(p, n, buffer, size)); return; }
            if (directory === -3) { put32(result, fetchModule(p, n)); return; }
            if (directory === -4) { put32(result, fileNow(p >>> 0)); return; }
            if (directory === -5) { put32(result, fileWait(p !== 0, n !== 0, buffer >>> 0)); return; }
            if (directory === -6) { put32(result, coldName(p & 0xffffff, buffer, size)); return; }
            if (directory === -7) { put32(result, fileByName(text(bytesAt(p, n)))); return; }
            if (directory === -8) { put32(result, debugLoad(p !== 0)); return; }
            if (directory === -9) {                 // (%wasm-checkpoint): 1 if the program is to return and be saved
                checkpoint = !!(host.checkpoint && host.checkpoint.take);
                put32(result, checkpoint ? 1 : 0);
                return;
            }
            const path = pathAt(directory, p, n), at = path === "/proc/self/exe" ? host.args[0] : path;
            if (fs.statSync) fs.statSync(at);           // as realpath(3) in C: a part that is not there is an error (node resolves past it)
            const real = utf8(fs.realpathSync(at));
            if (real.length > size) throw failure("ENAMETOOLONG");
            bytesAt(buffer, size).set(real);
            put32(result, real.length);
        }),
        fd_readdir: guarded((fd, buffer, size, cookie, result) => {
            const names = file(fd).names, out = bytesAt(buffer, size);
            let used = 0;
            if (!names) throw failure("ENOTDIR");
            for (let i = Number(cookie); i < names.length && used < size; i++) {
                const name = utf8(names[i]), entry = new Uint8Array(24 + name.length), v = new DataView(entry.buffer);
                v.setBigUint64(0, BigInt(i + 1), true);
                v.setUint32(16, name.length, true);
                entry.set(name, 24);
                out.set(entry.subarray(0, size - used), used);
                used += Math.min(entry.length, size - used);
            }
            put32(result, used);
        }),
        proc_exit: exit,
        args_sizes_get(count, size) { put32(count, encoded.length); put32(size, encoded.reduce((n, a) => n + a.length, 0)); return 0; },
        args_get(pointers, at) {
            encoded.forEach((a, i) => { put32(pointers + 4 * i, at); bytesAt(at, a.length).set(a); at += a.length; });
            return 0;
        },
        clock_time_get(which, precision, result) {
            put64(result, Math.round((which === 0 || !G.performance ? Date.now() : performance.now()) * 1e6));
            return 0;
        },
        // Wait for a time, or for files. We cannot ask whether a file is ready, so all are, after a moment: whoever finds nothing there waits again.
        poll_oneoff(asked, events, count, result) {
            asked >>>= 0; events >>>= 0;
            const v = view(), slow = [], clocks = [];
            let time = Infinity, ready = [], ms, pending = false;
            for (let i = 0; i < count; i++) {
                const s = asked + 48 * i, fd = v.getUint32(s + 16, true);
                if (!v.getUint8(s + 8)) { const ms = Number(v.getBigUint64(s + 24, true)) / 1e6; clocks.push([s, ms]); time = Math.min(time, ms); }
                else if (fd === EVENTS) {
                    if (incoming.length || !functions.size) ready.push(s); else pending = true;
                } else if (fd < promised) (onDisk(files.get(fd)) ? ready : slow).push(s);
                else if (!promises.has(fd - promised) || promises.get(fd - promised).done) ready.push(s);
            }
            // While a call from JavaScript may come we cannot sleep: it comes only when the program has left
            if (turns.needed || pending) {
                const just = turns.just;
                turns.just = false;
                if (just) ready = ready.concat(slow);
                turns.wait = ready.length ? 0 : slow.length ? Math.min(time, 2) : time;
                // If it is busy, we have a turn now and then. Not while it runs what an event started, until that waits: then
                // after longAfter() as its own breaths do, see $breath-due in src/wasm-runtime.scm
                const after = longAfter(), since = after ? Math.max(turns.last, began) : turns.last;
                if (turns.wait > 0 || !just && Date.now() - since > (after || 10)) return LEAVE;
                ms = 0;
            } else {
                ms = ready.length ? 0 : slow.length ? Math.min(time, 2) : time;
                if (ms > 0) host.sleep(ms);
                ready = ready.concat(slow);
            }
            for (const c of clocks) if (c[1] <= ms) ready.push(c[0]);
            ready.forEach((s, i) => {
                const e = events + 32 * i, key = v.getBigUint64(s, true), type = v.getUint8(s + 8);
                bytesAt(e, 32).fill(0);
                v.setBigUint64(e, key, true);
                v.setUint8(e + 10, type);
            });
            put32(result, ready.length);
            return 0;
        },
    };
    // ---- js bodies
    // What program.js needs of us, to read and to answer in the memory of the program. No body ever sees that memory: it moves. See src/host-js.scm.
    const RAISED = 2132;                            // the program looks here after a call
    const decoder = G.TextDecoder ? new TextDecoder("utf-8", { ignoreBOM: true }) : null, encoder = G.TextEncoder ? new TextEncoder() : null;
    const encodeText = s => encoder ? encoder.encode(s) : utf8(s);
    const shown = x => { try { return typeof x === "string" ? JSON.stringify(x) : String(x); } catch (e) { return typeof x; } };
    const messageOf = e => { try { return e && typeof e.message === "string" ? e.message : String(e); } catch (x) { return "something without a message was thrown"; } };
    // Short strings of ASCII, the usual case, are copied byte by byte: that is several times faster than TextDecoder and TextEncoder, and a new view costs as much.
    let heap = new Uint8Array(0);
    const all = () => heap.buffer === memory.buffer ? heap : heap = new Uint8Array(memory.buffer);
    const readString = (p, n) => {
        if (n < 0) return null;
        if (n <= 32) {
            const m = all();
            let s = "", i = p >>>= 0;
            for (const end = p + n; i < end && m[i] < 128; i++) s += String.fromCharCode(m[i]);
            if (i === p + n) return s;
        }
        return decoder ? decoder.decode(bytesAt(p, n)) : text(bytesAt(p, n));
    };
    const ascii = s => { if (s.length > 32) return false; for (let i = 0; i < s.length; i++) if (s.charCodeAt(i) > 127) return false; return true; };
    let hostValues = () => 0;
    const jsRuntime = () => {
        const answers = new Map();                  // strings and bytes on their way to the program: a string of ASCII, or bytes
        let last = 0, thrown, pending = "";
        // The next number from 1 below `end' that is not in use: after a wrap, an old one may still be waiting
        const next = (map, n, end) => { do n = (n + 1) % end || 1; while (map.has(n)); return n; };
        const keep = x => { answers.set(last = next(answers, last, 0x40000000), x); return last; };
        const keepText = s => keep(ascii(s) ? s : encodeText(s));
        let held = 0;
        // Procedures: number -> { ref: to the function, kind, address }. The same procedure has the same number as long as it is held.
        const ids = new Map(), dropped = [];
        const forget = id => {
            const f = functions.get(id);
            functions.delete(id);
            if (f) ids.delete(f.key);
            if (!functions.size) wake();
        };
        const registry = G.FinalizationRegistry ? new FinalizationRegistry(id => {
            const f = functions.get(id);
            if (f && f.ref && !f.ref.deref()) { forget(id); dropped.push(id); }
        }) : null;
        // The record of a call holds the function until the call is over: so it is not collected while the call waits
        const make = (id, result, sync) => { const self = (...args) => {
            const f = functions.get(id);
            if (!f) throw new Error("this procedure of Scheme has been released");
            if (sync && ended) throw new Error("the program of this procedure of Scheme has ended");
            if (running && !allowed) throw new Error("a procedure of Scheme is called while the program runs: its define-host needs the flag calls-back");
            const n = called = called % 0x40000000 + 1, c = { args, self, value: undefined, error: null };
            calls.set(n, c);
            if (running) {
                const outer = frame, may = allowed;
                frame = n;
                allowed = 0;                    // the procedure's own calls say for themselves
                try { enterWith(() => exports._back(id)); } finally { frame = outer; allowed = may; calls.delete(n); }
                if (c.error) throw c.error;
                return c.value;
            }
            if (sync) {                         // the program has returned: we enter it, and it answers before anything else runs
                running = true;
                frame = n;
                try { enterWith(() => exports._sync(id)); }
                catch (e) { if (!e.towerExit) { ended = true; if (host.failed) host.failed(e); } throw e; }
                finally { running = false; frame = 0; allowed = 0; calls.delete(n); wake(); }      // wake: it may have made threads ready
                if (c.error) throw c.error;
                return c.value;
            }
            const promise = result ? new Promise((done, failed) => { c.done = done; c.failed = failed; }) : undefined;
            c.event = true;
            incoming.push({ id, n });
            wake();
            return promise;
        }; return self; };
        const keyed = (address, kind) => kind * 4294967296 + address;       // a number: after each collection all are made again
        // Objects that the program holds: it knows the number of their slot, 0 being null. The same object of the same type has the same slot.
        const objects = [null], types = [], free = [], slots = [], releases = [];
        // A Map takes -0 and 0 for one key
        const minusZero = Symbol("-0"), keyOf = x => Object.is(x, -0) ? minusZero : x;
        const fill = (x, type) => {
            const n = free.length ? free.pop() : objects.length;
            objects[n] = x;
            types[n] = type;
            return n;
        };
        G.towerObjects = () => objects.length - 1 - free.length;        // how many slots are in use: for tests and debugging
        G.towerFunctions = () => functions.size;
        // For a checkpoint: nothing that JavaScript holds for the program
        hostValues = () => ids.size + (objects.length - 1 - free.length) + answers.size + held + dropped.length + (thrown === undefined ? 0 : 1);
        const wrong = (type, x) => Object.assign(new TypeError("the result is not of type " + type + ": " + shown(x)), { ours: true });
        const none = x => x === null || x === undefined;
        const largest = 1n << 60n;                  // fixnums are of 61 bits
        return {
            rt: {
                texts: {},                          // of define-host-constant, in a program that loads modules: the files add theirs
                string: readString,
                object: n => objects[n],
                function: (id, result, sync) => {
                    if (!id) return null;
                    const f = functions.get(id);
                    let g = f.ref && f.ref.deref();
                    if (!g) {
                        g = make(id, result, sync);
                        f.ref = G.WeakRef ? new WeakRef(g) : { deref: () => g };
                        if (registry) registry.register(g, id);
                    }
                    return g;
                },
                during: f => { allowed++; try { return f(); } finally { allowed--; } },
                answered: (value, buffers) => { const p = settledAlready(value); p.buffers = buffers; return p.id; },
                argument: i => calls.get(frame).args[i],
                result: (n, x) => {
                    const c = calls.get(n);
                    c.value = x;
                    if (c.done) c.done(x);
                    if (c.event) calls.delete(n);
                },
                // The same promises as those of %javascript, below: one table and one row of numbers
                promise: (x, buffers) => { const p = expect(Promise.resolve(x)); p.buffers = buffers; return p.id; },
                settled: n => { const p = promises.get(n); promises.delete(n); return p; },
                release: (type, f) => { releases[type] = f; },
                keep: (x, type, isOne, maybe, name) => {
                    if (none(x)) { if (maybe) return 0; if (type) throw wrong(name, x); }
                    else if (isOne && !isOne(x)) throw wrong(name, x);
                    const known = slots[type] || (slots[type] = new Map());
                    let n = known.get(keyOf(x));
                    if (n === undefined) known.set(keyOf(x), n = fill(x, type));
                    return n;
                },
                bytes: (p, n) => n < 0 ? null : bytesAt(p, n).slice(),
                back: (bytes, p) => { if (bytes) bytesAt(p, bytes.length).set(bytes); },
                fail: e => { if (e && e.towerExit) throw e; thrown = e; view().setUint32(RAISED, 1, true); },
                double: x => { if (typeof x !== "number") throw wrong("double", x); return x; },
                int: (x, low, high, type) => {
                    if (!Number.isSafeInteger(x) || low !== null && x < low || high !== null && x > high) throw wrong(type, x);
                    return x;
                },
                big: (x, low, high, type) => {
                    if (typeof x !== "bigint" || low !== null && x < 0n) throw wrong(type, x);
                    if (x >= largest || x < -largest) throw Object.assign(new RangeError("the result does not fit in a fixnum: " + x), { ours: true });
                    return x;
                },
                bool: x => { if (typeof x !== "boolean") throw wrong("bool", x); return x ? 1 : 0; },
                char: (x, high) => {
                    const c = typeof x === "string" && x.length ? x.codePointAt(0) : -1;
                    if (c < 0 || c > high || x.length !== (c > 0xFFFF ? 2 : 1)) throw wrong(high > 255 ? "char32" : "char", x);
                    return c;
                },
                keepString: (x, maybe) => {
                    if (maybe && none(x)) return 0;
                    if (typeof x !== "string") throw wrong("string", x);
                    return keepText(x);
                },
                keepBytes: (x, maybe) => {
                    if (maybe && none(x)) return 0;
                    if (!ArrayBuffer.isView(x) || x.BYTES_PER_ELEMENT !== 1) throw wrong("bytes", x);
                    return keep(new Uint8Array(x.buffer, x.byteOffset, x.byteLength).slice());
                },
            },
            imports: {
                procedure: (address, kind) => {
                    const key = keyed(address >>> 0, kind);
                    let id = ids.get(key);
                    if (id === undefined) {
                        while (functions.has(++held) || !held) held %= 0x100000;
                        functions.set(id = held, { key, kind, ref: null });
                        ids.set(key, id);
                    }
                    return id;
                },
                // The collector has moved the procedures: where each is now, we read from the program's table of them
                moved: (place, bytes) => {
                    ids.clear();
                    for (const [id, f] of functions) {
                        f.key = keyed(view().getUint32((place >>> 0) + 16 * id, true), f.kind);
                        ids.set(f.key, id);
                    }
                },
                forget: address => { for (const [id, f] of functions) if (f.key % 4294967296 === address >>> 0) { forget(id); return id; } return 0; },
                dropped: () => dropped.pop() || 0,
                frame: () => frame,
                event: () => {
                    for (let e; e = incoming.shift();) {
                        if (functions.has(e.id)) { frame = e.n; return e.id; }
                        const c = calls.get(e.n);              // released while it waited
                        calls.delete(e.n);
                        if (c.failed) c.failed(new Error("this procedure of Scheme has been released"));
                    }
                    return functions.size ? 0 : -1;
                },
                threw: (n, p, length) => {
                    const c = calls.get(frame);
                    c.error = Object.assign(new Error(readString(p >>> 0, length)), { towerCondition: n });
                },
                rejected: (n, p, length) => {
                    const c = calls.get(n);
                    calls.delete(n);
                    if (!c || !c.failed) return 0;
                    c.failed(new Error(readString(p >>> 0, length)));
                    return 1;
                },
                own: slot => { const e = objects[slot]; return e && e.towerCondition || 0; },
                settled: n => { const p = promises.get(n); return !p || p.done ? 1 : 0; },
                length: number => answers.get(number).length,
                take: (number, p) => {
                    const x = answers.get(number), m = all();
                    answers.delete(number);
                    p >>>= 0;
                    if (typeof x === "string") for (let i = 0; i < x.length; i++) m[p + i] = x.charCodeAt(i);
                    else m.set(x, p);
                },
                // A slot of its own, which is not among `slots': nobody else can know it before the program does
                error: () => {
                    const e = thrown;
                    thrown = undefined;
                    view().setUint32(RAISED, 0, true);
                    if (e && e.ours) { pending = messageOf(e); return 0; }          // we have found it: there is nothing of theirs to hold
                    return fill(e, -1);
                },
                message: n => keepText(n ? messageOf(objects[n]) : pending),
                drop: n => {
                    const x = objects[n], type = types[n];
                    if (type >= 0) slots[type].delete(keyOf(x));
                    objects[n] = undefined;
                    free.push(n);
                    // Not to be thrown through the collector, which is what calls us
                    if (releases[type]) try { releases[type](x); } catch (e) { console.error(e); }
                },
            },
        };
    };
    // The name of the module from which the program imports its bodies, or nothing
    const bodiesNamed = module => { const i = WebAssembly.Module.imports(module).find(i => i.module.startsWith("js:")); return i && i.module; };
    const beside = () => host.args[0].replace(/\.wasm$/, "") + ".js";
    let bridge;                                     // jsRuntime(), one for the program and its modules: their objects and procedures are the same
    const importsOfBodies = (name, bodies) => {
        if (bodies.module !== name) throw new Error("its .js does not belong to it: compile it again, and use both files");
        bridge ||= jsRuntime();
        return { ...bridge.imports, ...bodies.default(bridge.rt) };
    };
    // A promise for the imports of the program
    const importsFor = module => {
        const name = bodiesNamed(module);
        if (!name) return null;
        return host.bodies(host.module ? "" : beside()).catch(e => {
            throw new Error("the program has js bodies, which cannot be loaded: " + messageOf(e));
        }).then(bodies => {
            if (bodies.module !== name)
                throw new Error((host.module ? "the option js" : beside()) + " does not belong to this program: compile it again, and use both files");
            return { wasi_snapshot_preview1: system, [name]: importsOfBodies(name, bodies) };
        });
    };
    let resume;
    // --cold-record: which procedures have run, written at the end to $TOWER_PROFILE, for --cold
    const record = module => {
        const names = WebAssembly.Module.customSections(module, "profile")[0], file = G.process && G.process.env && G.process.env.TOWER_PROFILE;
        if (!names) return;
        // the list of the procedures that have run by now
        const ran = () => {
            const seen = new Uint8Array(exports.memory.buffer, exports["wasm-profile"].value >>> 0);
            // "!name": it ran during a call from JavaScript, which cannot wait for a second file
            const list = new TextDecoder().decode(names).split("\n").map((name, i) => name && seen[i] ? (seen[i] & 2 ? "!" : "") + name : "").filter(name => name);
            return list.join("\n") + "\n";
        };
        // a page has no file: it, or its user in the console, asks
        if (!file) { if (!G.process) G.towerColdList = ran; return; }
        process.on("exit", () => process.getBuiltinModule("node:fs").writeFileSync(file, ran()));
    };
    let imported;                                  // what the program imports, for the cold file
    const begin = (module, instance) => {
        program = { module, exports: instance.exports }; exports = instance.exports;
        memory = exports.memory; resume = exports._resume; record(module); holdTurns();
        // A page: the second file of a split program comes while the program runs, so that it is there, or on its way, when it is needed
        const has = name => WebAssembly.Module.customSections(module, name).length;
        if (host.compile && !host.coldLazy && has("cold") && (!has("files") || part("cold").index)) coldWanted("cold");
        if (host.preload && host.preload.length) preload(host.preload);
        if (host.ahead && has("files")) host.ahead(preload);
        // For who measures: how much memory there is now, how often it has been collected, the bytes alive after the last collection, the size of a space
        if (host.measure) host.measure(() => ({ memory: memory.buffer.byteLength, collections: exports["wasm-collections"].value,
            live: exports["wasm-live"].value >>> 0, space: exports["wasm-space"].value >>> 0 }));
        run(exports._start);
    };
    if (host.module) {
        (importsFor(host.module) || Promise.resolve({ wasi_snapshot_preview1: system }))
            .then(all => WebAssembly.instantiate(host.module, imported = all)).then(instance => begin(host.module, instance)).catch(host.failed);
        return;
    }
    // Nothing is left that could happen. A program that only waits for calls of procedures that JavaScript holds ends then; one that waits for a promise is stuck
    if (host.idle) host.idle(() => {
        if (!turns.settled) return;
        // Only the program's end may wait like this: before it, somebody waits for what cannot come any more, and 0 would hide that
        if (functions.size && exports.lingers.value && !Array.from(promises.values()).some(p => !p.done)) exit(0);
        host.write(2, utf8("error: the program waits for JavaScript, which has nothing left to do\n"));
        exit(70);
    });
    const main = new WebAssembly.Module(host.load(host.args[0])), later = importsFor(main);
    const state = host.checkpoint && host.checkpoint.restore;
    const instantiate = all => (state ? i => restore(main, i, state) : i => begin(main, i))(new WebAssembly.Instance(main, imported = all));
    if (!later) instantiate({ wasi_snapshot_preview1: system });
    else later.then(instantiate, e => { host.write(2, utf8("tower: " + messageOf(e) + "\n")); host.exit(70); });
    if (host.loop) host.loop();
})();
