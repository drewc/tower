// What one compiler in memory (runtime/wasm/compiler.mjs) makes, one program after another and with mistakes between, is what tower-r7rs writes to disk.
//     make check-compiler-wasm
import fs from "node:fs";
import { spawnSync } from "node:child_process";
import { createCompiler, readLibrary } from "../../runtime/wasm/compiler.mjs";

const root = new URL("../..", import.meta.url).pathname, native = root + "build/tower-r7rs", tmp = fs.mkdtempSync(root + "build/compiler.") + "/";
process.on("exit", () => fs.rmSync(tmp, { recursive: true, force: true }));
const libraryFiles = await readLibrary(root + "lib");
for (const [name, x] of Object.entries(libraryFiles)) {             // as the compiler in memory has them
    const path = tmp + "work/" + (name.startsWith("./") ? "" : "lib/") + name;
    fs.mkdirSync(path.replace(/[^/]*$/, ""), { recursive: true }); fs.writeFileSync(path, x);
}
const dir = tmp + "work/";
const run = args => {
    const r = spawnSync(native, args, { cwd: dir });
    return { status: r.status, said: String(r.stderr) };
};
const kept = new Set(["lib", "src", "build", ...Object.keys(libraryFiles).filter(n => n.startsWith("./")).map(n => n.slice(2))]);
const names = () => fs.readdirSync(dir).filter(f => !kept.has(f));
const clear = () => { for (const f of names()) fs.rmSync(dir + f); };

const programs = {
    hello: '(import (scheme base) (scheme write))\n(display "hello")\n',
    gambit: '(define (f a) (string-append "hello " a))\n(display (map f (cdr (command-line))))\n(display (##fx+ 1 2))\n',
    evaluates: "(display (eval (read (open-input-string \"(+ 1 2)\"))))\n",
    split: "(define (rare n) (if (= n 0) '() (cons n (rare (- n 1)))))\n(define (main) (if (null? (cdr (command-line))) (display 1) (display (rare 3))))\n(main)\n",
    "js-page-files": fs.readFileSync(root + "tests/gerbil/js-page-files.scm", "utf8"),
};
const broken = { syntax: "(define (f x)\n  (g x\n", macro: "(define-syntax m (syntax-rules () ((_ a) a)))\n(m 1 2)\n" };
const pages = fs.readFileSync(root + "tests/gerbil/js-page-files.files", "utf8");

// the names of the procedures that run, for --cold
fs.writeFileSync(dir + "split.scm", programs.split);
if (run(["split.scm", "--gambit", "--wasm", "--library", "lib/", "--cold-record", "-o", "record.wasm"]).status !== 0) throw new Error("--cold-record failed");
spawnSync(process.execPath, [root + "runtime/wasm/tower.js", "record.wasm"], { cwd: dir, env: { ...process.env, TOWER_PROFILE: "seen" } });
const seen = fs.readFileSync(dir + "seen", "utf8");
clear();

// a base, for modules
fs.writeFileSync(dir + "base.scm", "(write 1)\n");
const built = run(["base.scm", "--gambit", "--wasm", "--with-modules", "--library", "lib/", "-o", "base.wasm"]);
if (built.status !== 0) throw new Error("the base does not compile: " + built.said.slice(-500));
const base = fs.readFileSync(dir + "base.wasm");
clear();

const compilerWasm = fs.readFileSync(process.argv[2]);
let count = 0, bad = 0;
for (const options of [{ gambit: true }, { gambit: true, level: "small", hashedNames: true }, { gambit: true, base }]) {
    const compiler = await createCompiler({ compilerWasm, libraryFiles, options, base: options.base });
    const switches = ["--gambit", "--wasm", "--library", "lib/", ...(options.base ? ["--base", "base.wasm"] : []),
                      ...(options.level ? ["--level", options.level] : []), ...(options.hashedNames ? ["--hashed-names"] : [])];
    const list = options.base ? ["hello", "gambit", "syntax", "hello", "macro", "gambit"]
        : [...Object.keys(programs), "syntax", "hello", "macro", "gambit", "hello"];
    for (const name of list) {
        const text = programs[name] || broken[name];
        const how = name === "split" ? { coldList: "seen", files: { seen } } : name === "js-page-files" ? { fileList: "pages", files: { pages } } : {};
        const made = await compiler.compile(text, { name, ...how });
        clear();
        if (options.base) fs.writeFileSync(dir + "base.wasm", base);
        fs.writeFileSync(dir + name + ".scm", text);
        for (const [n, x] of Object.entries(how.files || {})) fs.writeFileSync(dir + n, x);
        const inputs = new Set(names());
        const n = run([name + ".scm", ...switches, ...(how.coldList ? ["--cold", how.coldList] : []), ...(how.fileList ? ["--files", how.fileList] : []), "-o", name + ".wasm"]);
        const written = names().filter(f => !inputs.has(f)).sort(), mine = Object.keys(made.files).sort();
        const same = broken[name] ? !made.ok && n.status !== 0 && made.diagnostics.some(d => d.severity === "error" && d.line && n.said.includes(d.message))
            : made.ok && n.status === 0 && String(written) === String(mine) && written.every(f => Buffer.from(made.files[f]).equals(fs.readFileSync(dir + f)));
        count++;
        if (!same) {
            bad++;
            console.log("FAILED", name, JSON.stringify({ ...options, base: !!options.base }), "\n  native", n.status, String(written), n.said.slice(-300),
                        "\n  in memory", made.ok, String(mine), JSON.stringify(made.diagnostics).slice(0, 300));
        }
    }
    compiler.close();
}
console.log(bad ? "The compiler in memory: FAILED, " + bad + " of " + count : "The compiler in memory: ok, " + count + " programs as tower-r7rs writes them");
process.exitCode = bad ? 1 : 0;
