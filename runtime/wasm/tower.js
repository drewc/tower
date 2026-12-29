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
// The program asks for some functions of WASI, preview 1. They are here, so nothing but the engine is needed. For each engine there is a host:
//
//     args  environment()  sleep(milliseconds)  exit(status)  load(path)  directory: the current one, or "" if we cannot know
//     read(fd, bytes)  write(fd, bytes)       of the standard files: how many
//     terminal(fd)
//     module, failed(error)                   in a browser: the program, compiled; and what to do if it cannot go on. There, nobody can sleep
//     files: what node:fs has, as far as we use it; or simpleFiles, made of a few operations with whole files
(function start(given) {
    "use strict";
    const G = globalThis;
    const fromUtf8 = bytes => decodeURIComponent(escape(Array.from(bytes, b => String.fromCharCode(b)).join("")));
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
        // Where a name has addresses of both kinds, IPv4 comes first, as with Gambit: many programs listen there only, and who asks takes the first.
        const dns = process.getBuiltinModule("node:dns");
        if (dns && dns.setDefaultResultOrder) dns.setDefaultResultOrder("ipv4first");
        return {
            args: process.argv.slice(2), directory: process.cwd(), files: fs,
            environment: () => process.env,
            sleep: ms => { Atomics.wait(pause, 0, 0, ms); },
            exit: status => process.exit(status),
            load: path => fs.readFileSync(path),
            read: (fd, bytes) => { if (input === null) input = openInput(); return fs.readSync(input, bytes, 0, bytes.length, null); },
            write: (fd, bytes) => fs.writeSync(fd, bytes, 0, bytes.length),
            terminal: fd => process.getBuiltinModule("node:tty").isatty(fd),
            idle: f => process.on("beforeExit", f),             // when nothing is left that could happen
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
            load: contents, read: () => 0, write: lines.write, terminal: () => false,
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
            args: ["program.wasm"].concat(options.args || []), directory, module, failed,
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
        };
    }

    const isGjs = typeof imports === "object" && !!imports.gi, isNode = typeof process === "object" && !!process.getBuiltinModule;
    if (!given && !isGjs && !isNode && (typeof document === "object" || typeof importScripts === "function")) {
        G.tower = async (program, options = {}) => {
            const module = program instanceof WebAssembly.Module ? program
                : await WebAssembly.compile(typeof program === "string" || program instanceof URL ? await (await fetch(program)).arrayBuffer() : program);
            return new Promise((ended, failed) => start(browserHost(module, options, ended, failed)));
        };
        return;
    }
    const host = given ? given : isGjs ? gjsHost() : isNode ? nodeHost(process) : shellHost();
    const fs = host.files || wholeFiles(host.simpleFiles), C = fs.constants;
    const exit = status => { if (fs.flushAll) fs.flushAll(); host.exit(status); throw new Error("exit " + status); };

    // ---- WASI
    const errors = { EACCES: 2, EAGAIN: 6, EBADF: 8, EBUSY: 10, EEXIST: 20, EFBIG: 22, EINVAL: 28, EIO: 29, EISDIR: 31, ELOOP: 32, EMFILE: 33, EMLINK: 34, ENAMETOOLONG: 37,
                     ENFILE: 41, ENODEV: 43, ENOENT: 44, ENOMEM: 48, ENOSPC: 51, ENOSYS: 52, ENOTDIR: 54, ENOTEMPTY: 55, ENXIO: 60, EPERM: 63, EPIPE: 64, EROFS: 69,
                     ESPIPE: 70, ETXTBSY: 74, EXDEV: 75, ERR_INVALID_ARG_VALUE: 28 };
    const denoErrors = { NotFound: 44, AlreadyExists: 20, PermissionDenied: 2, NotCapable: 2, NotADirectory: 54, IsADirectory: 31, WouldBlock: 6, BrokenPipe: 64, BadResource: 8 };
    const errorNumber = e => { const n = errors[e.code] || denoErrors[e.name]; if (n) return n; if (e.code || e.errno) return 29; throw e; };
    const guarded = f => (...l) => { try { return f(...l) || 0; } catch (e) { return errorNumber(e); } };

    let memory;
    const view = () => new DataView(memory.buffer), bytesAt = (p, n) => new Uint8Array(memory.buffer, p >>> 0, n >>> 0);          // numbers come as signed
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
    class Text { constructor(kind, text) { this.kind = kind; this.text = text; } }       // s: string, y: symbol, k: keyword, c: character
    class Foreign { constructor(val) { this.val = val; this.id = 0; } }
    class Bytes { constructor(elems) { this.elems = elems; } }                            // where they are in our memory, until the call is over
    class List { constructor(items) { this.items = items; } }
    class Other { constructor(id) { this.id = id; } }
    const NULL = new List([]), ABSENT = new Other(-1);
    const compiled = [], objects = new Map(), raw = new WeakMap();
    const answers = new Map();                    // by number, until they are fetched: other threads may ask before that
    let lastAnswer = 0, lastObject = 0;
    const gambitErrors = { EPERM: 1, ENOENT: 2, EINTR: 4, EIO: 5, EBADF: 9, EACCES: 13, EEXIST: 17, ENOTDIR: 20, EISDIR: 21, EINVAL: 22, ENOSPC: 28, EAGAIN: 35, ENOTEMPTY: 66 };
    const toHost = x =>
        typeof x === "number" || typeof x === "boolean" || x === undefined ? x : x === ABSENT ? null : typeof x === "bigint" ? Number(x)
        : x instanceof Flonum || x instanceof Foreign ? x.val : x instanceof Text ? x.text : x instanceof Bytes ? x.elems
        : x instanceof List ? x.items.map(toHost) : Array.isArray(x) ? x.map(toHost) : x;
    const small = x => x >= -536870912 && x <= 536870911;
    const fromHost = x => {
        switch (typeof x) {
            case "undefined": case "boolean": case "function": return x;
            case "number": return (x | 0) === x && small(x) && !Object.is(x, -0) ? x : new Flonum(x);
            case "bigint": return small(x) ? Number(x) : x;
            case "string": return new Text("s", x);
        }
        if (x === null) return ABSENT;
        if (Array.isArray(x)) return x.map(fromHost);
        if (x instanceof Uint8Array) return new Bytes(x);
        return [Flonum, Text, Foreign, Bytes, List, Other].some(c => x instanceof c) ? x : new Foreign(x);
    };
    const interned = kind => new Proxy({}, {
        get: (t, name) => new Text(kind, name), getOwnPropertyDescriptor: (t, name) => ({ value: new Text(kind, name), configurable: true, enumerable: true }),
    });
    const names = {
        scm2host: toHost, host2scm: fromHost, foreign2host: x => x.val, host2foreign: x => new Foreign(x), Flonum, Foreign, os_fs: fs,
        os_encode_error: e => { const n = gambitErrors[e.code]; if (n === undefined && e.code === undefined) throw e; return -(n || 8888); },
        symbol_table: interned("y"), keyword_table: interned("k"),
    };
    const compile = (code, statement) => {
        const used = [], unknown = [], text = code.replace(/@([^@]*)@/g, (all, name) => {
            if (name === "") return "@";
            if (/^[0-9]+$/.test(name)) return "$a[" + (name - 1) + "]";
            if (name === "elems" || name === "slots") return name;
            if (!(name in names)) unknown.push(name);
            else if (!used.includes(name)) used.push(name);
            return "$" + name;
        });
        // Code for Gambit's own machine: a module of Gerbil may have some that nobody uses. So its value is a function that fails.
        if (unknown.length) return () => new Foreign(() => { throw new Error("not in this runtime: @" + unknown[0] + "@"); });
        const f = new Function("$a", ...used.map(n => "$" + n), statement ? text : "return (" + text + "\n);");
        return a => f(a, ...used.map(n => names[n]));
    };
    function decode(bytes, buffers) {
        const v = new DataView(bytes.buffer, bytes.byteOffset, bytes.length);
        let at = 0;
        const size = () => { at += 4; return v.getInt32(at - 4, true); };
        const word = () => { const n = size(); at += n; return fromUtf8(bytes.subarray(at - n, at)); };
        const many = () => Array.from({ length: size() }, value);
        function value() {
            const kind = String.fromCharCode(bytes[at++]);
            switch (kind) {
                case "i": return size();
                case "n": return BigInt(word());
                case "d": { const s = word(); return new Flonum(s === "+inf.0" ? Infinity : s === "-inf.0" ? -Infinity : s === "+nan.0" ? NaN : Number(s)); }
                case "s": case "y": case "k": case "c": return new Text(kind, word());
                case "b": return buffers(size());
                case "t": return true;
                case "f": return false;
                case "v": return undefined;
                case "a": return ABSENT;
                case "0": return NULL;
                case "(": return new List(many());
                case "#": return many();
                case "o": { const x = objects.get(size()); return x; }
                default: return new Other(size());
            }
        }
        return value();
    }
    function encode(x) {
        const out = [], number = n => out.push(n & 255, n >> 8 & 255, n >> 16 & 255, n >> 24 & 255);
        const put = (kind, bytes) => { out.push(kind.charCodeAt(0)); number(bytes.length); for (const b of bytes) out.push(b); };
        const object = (kind, x) => { const id = ++lastObject; objects.set(id, x); out.push(kind.charCodeAt(0)); number(id); return id; };
        const value = x => {
            if (x === undefined) out.push(118);
            else if (x === true || x === false) out.push(x ? 116 : 102);
            else if (typeof x === "number") { out.push(105); number(x); }
            else if (typeof x === "bigint") put("n", utf8(String(x)));
            else if (x instanceof Flonum) put("d", utf8(x.val === Infinity ? "+inf.0" : x.val === -Infinity ? "-inf.0" : x.val !== x.val ? "+nan.0" : Object.is(x.val, -0) ? "-0.0" : String(x.val)));
            else if (x instanceof Text) put(x.kind, utf8(x.text));
            else if (x instanceof Bytes) put("b", x.elems);
            else if (typeof x === "function") object("p", x);
            else if (x instanceof Foreign) { if (x.id) { out.push(111); number(x.id); } else x.id = object("o", x); }
            else if (x === NULL) out.push(48);
            else if (x === ABSENT) out.push(97);
            else if (x instanceof List || Array.isArray(x)) { const l = x.items || x; out.push(x.items ? 40 : 35); number(l.length); l.forEach(value); }
            else if (x instanceof Other) { out.push(63); number(x.id); }
            else if (raw.has(x)) { out.push(111); number(raw.get(x)); }                    // an object that Gambit's machine would pass on as it is
            else raw.set(x, object("o", x));
        };
        value(x);
        return Uint8Array.from(out);
    }
    // Promises. While the program runs, nothing else does, and none is ever settled. So when all its threads wait, we ask it to leave (`poll_oneoff' below, and
    // $schedule in src/wasm-runtime.scm); it goes on by _resume. A thread waits for a promise as for input: the file descriptor is `promised' + its number.
    class Promised { constructor(id) { this.id = id; this.done = false; this.failed = false; this.value = undefined; } }
    const promised = 1 << 24, promises = new Map(), LEFT = 2128, LEAVE = 6;
    const turns = { needed: !!host.failed, last: 0, just: false, wait: 0, settled: null };        // needed: from the first promise on, or always
    let lastPromise = 0;
    const expect = promise => {
        const p = new Promised(lastPromise = lastPromise % (promised - 1) + 1), settle = failed => value => { p.done = true; p.failed = failed; p.value = value; if (turns.settled) turns.settled(); };
        promises.set(p.id, p);
        turns.needed = true;
        promise.then(settle(false), settle(true));
        return p;
    };
    const soon = G.setImmediate || (f => setTimeout(f, 0));
    // Run the program until it ends, or leaves
    const run = enter => {
        if (!host.failed) return turn(enter);
        try { turn(enter); } catch (e) { host.failed(e); }              // also when it has ended, which nobody hears any more
    };
    const turn = enter => {
        enter();
        if (!view().getUint32(LEFT, true)) return exit(0);
        let timer = null, over = false;
        const again = () => { if (over) return; over = true; turns.settled = null; if (timer !== null) clearTimeout(timer); soon(() => { turns.last = Date.now(); turns.just = true; run(resume); }); };
        turns.settled = again;
        if (turns.wait <= 0) again(); else if (turns.wait < Infinity) timer = setTimeout(again, Math.min(turns.wait, 2147483647));
    };

    // A request: #(code statement? argument ...), for new code, whose number is then the answer; or #(number argument ...); or #(function argument ...);
    // or #(#f number), for what a promise has become. The result is the number of the answer, and its size is in the first 4 bytes of the request then. To fetch it,
    // ask without buffers, with this number at the beginning of a string of that size, or of 4 bytes.
    function javascript(p, n, buffers, asked) {
        p >>>= 0;
        if (!asked) {
            const to = bytesAt(p, n), id = view().getUint32(p, true);
            to.set(answers.get(id));
            answers.delete(id);
            return id;
        }
        // A program may keep a short bytevector, such as an address: it gets a copy, and what it has written into it meanwhile is put back.
        const copies = new Map();
        const buffer = i => {
            const w = view().getUint32((buffers + 6 + 8 * i) >>> 0, true), size = view().getUint32(w, true);
            if (size > 1024) return new Bytes(bytesAt(w + 6, size));
            if (!copies.has(w)) copies.set(w, bytesAt(w + 6, size).slice());
            return new Bytes(copies.get(w));
        };
        let result, answer;
        try {
            const [what, ...l] = decode(bytesAt(p, n).slice(), buffer);
            if (what instanceof Text) result = compiled.push(compile(what.text, l[0])) - 1;
            else if (typeof what === "number") result = compiled[what](l);
            else if (what === false) {
                result = promises.get(l[0]);
                if (result.done) {
                    promises.delete(l[0]);
                    if (result.failed) throw result.value;
                    result = fromHost(result.value);
                }
            }
            else {
                result = what(...l.map(toHost));
                result = result && typeof result.then === "function" ? expect(result) : fromHost(result);
            }
            answer = result instanceof Promised ? Uint8Array.from([119, result.id & 255, result.id >> 8 & 255, result.id >> 16 & 255, 0]) : encode(result);
        } catch (e) {
            const message = utf8(String(e && e.message || e));
            answer = Uint8Array.from([33, message.length & 255, message.length >> 8 & 255, message.length >> 16 & 255, 0, ...message]);
        }
        for (const [w, copy] of copies) bytesAt(w + 6, copy.length).set(copy);
        view().setUint32(p, answer.length, true);
        answers.set(lastAnswer = lastAnswer % 1073741823 + 1, answer);
        return lastAnswer;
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
        fd_write: transfer((fd, bytes) => { const f = file(fd); return f.standard ? host.write(fd, bytes) : fs.writeSync(f.real, bytes, 0, bytes.length); }),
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
            put64(result + 32, s.size);
            put64(result + 48, BigInt(Math.max(0, Math.round(s.mtimeMs * 1000))) * 1000n);
        }),
        // More than WASI says: where any file is, without symbolic links. And we are /proc/self/exe.
        path_readlink: guarded((directory, p, n, buffer, size, result) => {
            if (directory === -1) { put32(result, javascript(p, n, buffer, size)); return; }
            const path = pathAt(directory, p, n), real = utf8(fs.realpathSync(path === "/proc/self/exe" ? host.args[0] : path));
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
            let time = Infinity, ready = [], ms;
            for (let i = 0; i < count; i++) {
                const s = asked + 48 * i, fd = v.getUint32(s + 16, true);
                if (!v.getUint8(s + 8)) { const ms = Number(v.getBigUint64(s + 24, true)) / 1e6; clocks.push([s, ms]); time = Math.min(time, ms); }
                else if (fd < promised) (onDisk(files.get(fd)) ? ready : slow).push(s);
                else if (!promises.has(fd - promised) || promises.get(fd - promised).done) ready.push(s);
            }
            if (turns.needed) {
                const just = turns.just;
                turns.just = false;
                if (just) ready = ready.concat(slow);
                turns.wait = ready.length ? 0 : slow.length ? Math.min(time, 2) : time;
                if (turns.wait > 0 || !just && Date.now() - turns.last > 10) return LEAVE;       // if it is busy, we have a turn now and then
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
    let resume;
    const begin = instance => { memory = instance.exports.memory; resume = instance.exports._resume; run(instance.exports._start); };
    if (host.module) {
        WebAssembly.instantiate(host.module, { wasi_snapshot_preview1: system }).then(begin).catch(host.failed);
        return;
    }
    if (host.idle) host.idle(() => { if (turns.settled) { host.write(2, utf8("error: the program waits for JavaScript, which has nothing left to do\n")); exit(70); } });
    begin(new WebAssembly.Instance(new WebAssembly.Module(host.load(host.args[0])), { wasi_snapshot_preview1: system }));
    if (host.loop) host.loop();
})();
