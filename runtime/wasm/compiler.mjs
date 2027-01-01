// Tower's compiler as WebAssembly, to compile many programs in one process. Every file is in memory, none on disk.
//
//     const compiler = await createCompiler({ compilerWasm, libraryFiles, base, options })
//     const { ok, files, diagnostics, log } = await compiler.compile(schemeText, { name: "app", files: { "cold.txt": "..." } })
//     compiler.close()
//
// compilerWasm: the bytes, or a WebAssembly.Module, of src/r7rs-main.scm compiled with --wasm --core. libraryFiles: an object or a Map from names
// relative to Tower's lib/ to strings or bytes; a name that begins "./" is of a file beside each program: those of (gambit), and what it includes. base: the bytes of the program that each result is a module for
// (--base). A program that uses eval needs the compiler's own sources, "../src/*.scm": readLibrary takes them along, and "../build/version", for a base. options: { gambit, level, hashedNames, args: more switches of the compiler }; the same for every call. Of a call: name, files (other
// inputs, by name), coldList and fileList (the names of those for --cold and --files), args.
//
// The result's files are what the compiler wrote, by name: app.wasm, app.js, and so on. diagnostics: { file, line, column, message, severity },
// the first three only where known; log: all that the compiler said. Each call gets a fresh instance of one compiled module, so what comes out
// does not depend on what was compiled before, also after an error. One call runs at a time; for more at once, make more compilers.

async function towerRunner() {
    const before = globalThis.tower;
    globalThis.towerEmbed = true;
    try {
        await import("./tower.js");
        const run = globalThis.tower;
        if (run === before) throw new Error("tower.js was loaded before compiler.mjs, as something else");
        return run;
    } finally { delete globalThis.towerEmbed; if (before === undefined) delete globalThis.tower; else globalThis.tower = before; }
}
let runner;

export function diagnosticsOf(log) {
    const found = [];
    let open;                                   // a message that ends with ":" goes on in the indented lines after it
    for (const line of log.split("\n")) {
        if (open && line.startsWith("  ")) { open.message += "\n" + line; continue; }
        open = undefined;
        const at = /^(?:(error|warning): )?([^\s:][^:]*):(\d+)(?::(\d+))?: (?:(error|warning): )?(.*)$/.exec(line);
        const plain = !at && /^(error|warning): (.*)$/.exec(line);
        if (at && (at[1] || at[5]))
            found.push({ file: at[2], line: Number(at[3]), ...(at[4] && { column: Number(at[4]) }), message: at[6], severity: at[1] || at[5] });
        else if (plain) {
            found.push({ message: plain[2], severity: plain[1] });
            if (plain[2].endsWith(":")) open = found.at(-1);
        }
    }
    return found;
}

export async function createCompiler({ compilerWasm, libraryFiles, base, options = {} }) {
    const run = await (runner ||= towerRunner());
    let module = compilerWasm instanceof WebAssembly.Module ? compilerWasm : await WebAssembly.compile(compilerWasm);
    const entries = x => x instanceof Map ? Array.from(x) : Object.entries(x || {});
    // names as the files of tower.js have them: no "..", or what was read would look as if it had been written
    const at = name => { const to = []; for (const p of name.split("/")) if (p === "..") to.pop(); else if (p && p !== ".") to.push(p); return "/" + to.join("/"); };
    let fixed = new Map(entries(libraryFiles).map(([name, x]) => [at((name.startsWith("./") ? "/work/" : "/work/lib/") + name), x]));
    if (base) fixed.set("/work/base.wasm", base);
    const switches = [...(options.gambit ? ["--gambit"] : []), "--wasm", "--library", "lib/", ...(base ? ["--base", "base.wasm"] : []),
                      ...(options.level ? ["--level", options.level] : []), ...(options.hashedNames ? ["--hashed-names"] : []), ...(options.args || [])];

    async function one(text, { name = "program", files, coldList, fileList, args = [] } = {}) {
        if (!module) throw new Error("this compiler is closed");
        const inputs = new Map(fixed);
        for (const [n, x] of entries(files)) inputs.set(at(n.startsWith("/") ? n : "/work/" + n), x);      // as an include names it
        inputs.set(at("/work/" + name + ".scm"), text);
        const said = [], decoder = new TextDecoder();
        let status, failure;
        try {
            const result = await run(module, {
                args: [name + ".scm", ...switches, ...(coldList ? ["--cold", coldList] : []), ...(fileList ? ["--files", fileList] : []), ...args, "-o", name + ".wasm"],
                directory: "/work", files: inputs, write: (fd, bytes) => said.push(decoder.decode(bytes, { stream: true })),
            });
            status = result.status;
            const made = {};
            for (const [path, bytes] of result.files) if (!inputs.has(path) && path.startsWith("/work/")) made[path.slice(6)] = bytes;
            if (status === 0) { const log = said.join(""); return { ok: true, files: made, diagnostics: diagnosticsOf(log), log }; }
        } catch (e) { failure = e; }
        const log = said.join(""), diagnostics = diagnosticsOf(log);
        if (!diagnostics.some(d => d.severity === "error"))
            diagnostics.push({ message: failure ? "the compiler failed: " + (failure.message || failure) : "the compiler ended with status " + status, severity: "error" });
        return { ok: false, files: {}, diagnostics, log };
    }
    let last = Promise.resolve();
    return {
        compile(text, how) { const next = last.then(() => one(text, how)); last = next.catch(() => {}); return next; },
        close() { module = null; fixed = null; },
    };
}

// For node, as libraryFiles: all files of Tower's lib/, and those of the other directories whose names match, to be beside the program.
export async function readLibrary(directory, ...more) {
    const fs = await import("node:fs"), files = {};
    const add = (dir, prefix) => {
        for (const e of fs.readdirSync(dir + "/" + prefix, { withFileTypes: true }))
            if (e.isDirectory()) add(dir, prefix + e.name + "/");
            else files[prefix + e.name] = fs.readFileSync(dir + "/" + prefix + e.name);
    };
    add(directory, "");
    for (const e of fs.readdirSync(directory + "/../src")) if (e.endsWith(".scm")) files["../src/" + e] = fs.readFileSync(directory + "/../src/" + e);
    files["../build/version"] = fs.readFileSync(directory + "/../build/version");     // what a base and its modules are known by
    for (const [dir, match] of more)
        for (const n of fs.readdirSync(dir)) if (match.test(n)) files["./" + n] = fs.readFileSync(dir + "/" + n);
    return files;
}
