// test-imports.mjs GERBIL work OUT [chromium]: the app of ../../webapp/imports through link(), in a page of chromium: two pages that are imported when
// asked for, in page files of their own, and import-js of files of the app, of one inside a page, and of a package (work/imports/main.ss ends with
// (say "file" (js-get (js-import "./dyn.js") 'a)) and (import-js (default: tiny) "tiny-pkg") (say "package" tiny), and pages/one.ss with
// (say "file of a page" (js-get (js-import "./dyn.js") 'a)): the same words, another file). The library is a directory of .scm.br files. OUT/dist gets the app, OUT/kept what the
// compiler was given. Prints "ok" if the page writes what ../../webapp/imports.out has.
import fs from "node:fs";
import path from "node:path";
import http from "node:http";
import zlib from "node:zlib";
import { spawn } from "node:child_process";
import { link } from "./index.js";

const [gerbil, work, out, browser = "chromium"] = process.argv.slice(2);
const dist = path.join(out, "dist"), library = path.join(out, "library"), here = import.meta.dirname;
fs.rmSync(out, { recursive: true, force: true });
const scm = (directory, prefix, found = {}) => {
    for (const e of fs.readdirSync(path.join(directory, prefix), { withFileTypes: true }))
        if (e.isDirectory()) scm(directory, prefix + e.name + "/", found);
        else if (e.name.endsWith(".scm")) found[prefix + e.name.slice(0, -4)] = fs.readFileSync(path.join(directory, prefix, e.name), "utf8");
    return found;
};
const runtime = scm(path.join(gerbil, "src/bootstrap"), "gerbil/runtime/"), std = scm(path.join(work, "std/lib"), "std/");
for (const [id, text] of Object.entries({ ...runtime, ...std })) {
    if (!id.startsWith("gerbil/") && !/^std\/js(~0)?$/.test(id)) continue;
    fs.mkdirSync(path.dirname(path.join(library, id)), { recursive: true });
    fs.writeFileSync(path.join(library, id + ".scm.br"), zlib.brotliCompressSync(text));
}
const modules = scm(path.join(work, "out"), "app/");
const start = performance.now();
const result = await link({ modules, entries: ["app/main"], library, keep: path.join(out, "kept") });
console.log(`link: ${((performance.now() - start) / 1000).toFixed(1)} s`);
for (const w of result.warnings) console.log("warning:", w.module, w.message);
if (result.errors.length) { console.log(result.errors); process.exit(1); }
fs.mkdirSync(dist, { recursive: true });
for (const f of result.files) fs.writeFileSync(path.join(dist, f.fileName), f.source);
for (const i of result.imports) console.log(i.dynamic ? "js-import" : "import-js", i.module, i.from, i.fileName);

// What a bundler would do: import what each module asks for, the files of the app from its sources (the package app is work/imports)
const url = i => i.from.startsWith(".") ? "/src/" + path.posix.join(path.posix.dirname(i.module.slice("app/".length)), i.from) : "/pkg/" + i.from + ".js";
// an import-js is there from the start; a js-import of a file (dynamic) is a function, which the program calls when it gets there
const fixed = result.imports.filter(i => !i.dynamic), later = result.imports.filter(i => i.dynamic);
const given = i => `(imports[${JSON.stringify(i.module)}] ||= {})[${JSON.stringify(i.from)}]`;
const imports = fixed.map((i, n) => `import * as m${n} from "${url(i)}";\n`).join("") + "const imports = {};\n"
    + later.map(i => `${given(i)} = () => import("${url(i)}");\n`).join("") + fixed.map((i, n) => `${given(i)} = m${n};\n`).join("")
    + "export default imports;\n";
const js = result.files.find(f => f.kind === "js").fileName;
const page = `// what the program writes goes to the server, line by line
const report = line => fetch("/report", { method: "POST", body: line });
let last = Promise.resolve(), text = "";
const said = line => { last = last.then(() => report(line)); };
document.addEventListener("securitypolicyviolation", e => said("FAILED: the policy forbids " + e.violatedDirective));
try {
    const js = await import("/${js}"), imports = (await import("/imports.js")).default;
    await tower("/${result.preload[0]}", { js, imports, write: (fd, bytes) => {
        text += new TextDecoder().decode(bytes);
        for (let at; (at = text.indexOf("\\n")) >= 0; text = text.slice(at + 1)) said(text.slice(0, at));
    } });
} catch (e) { said("FAILED: " + (e && e.stack || e)); }
`;
const made = {
    "/": `<!doctype html><meta charset="utf-8"><title>link</title><body><script src="/tower.js"></script><script type="module" src="/page.js"></script>`,
    "/page.js": page, "/imports.js": imports, "/pkg/tiny-pkg.js": `export default "from-a-package";\n`,
};
const file = name => name === "/tower.js" ? path.join(here, "dist/tower.js") : name.startsWith("/src/") ? path.join(work, "imports", name.slice(5)) : path.join(dist, name);
const type = name => name === "/" ? "text/html" : name.endsWith(".js") ? "text/javascript" : name.endsWith(".wasm") ? "application/wasm" : "application/octet-stream";
// after what the modules of the app write, the lines that the added ends of main.ss and pages/one.ss write
const expected = fs.readFileSync(path.join(here, "../../webapp/imports.out"), "utf8").replace(/^one runs .*\n/m, "$&file of a page from-pages \n")
    + "file from-the-app \npackage from-a-package \n";
const said = [], asked = [];
let child, over = false;
const end = ok => {
    if (over) return;
    over = true;
    try { process.kill(-child.pid, "SIGKILL"); } catch (e) { /* it has ended */ }
    const got = said.join("\n") + "\n";
    console.log("fetched:", asked.filter(n => n.endsWith(".wasm")).join(" "));
    console.log(ok && got === expected ? "import-js, page files and a library of .br files, in chromium: ok" : "FAILED:\n" + got);
    setTimeout(() => { fs.rmSync(path.join(out, "profile"), { recursive: true, force: true, maxRetries: 10 }); process.exit(ok && got === expected ? 0 : 1); }, 200);
};
const server = http.createServer((request, response) => {
    if (request.method === "POST") {
        let body = "";
        request.on("data", d => body += d).on("end", () => {
            response.end();
            said.push(body);
            if (body.startsWith("package") || body.startsWith("FAILED")) end(!body.startsWith("FAILED"));
        });
        return;
    }
    const name = request.url;
    asked.push(name);
    if (!(name in made) && !fs.existsSync(file(name))) { console.log("404:", name); response.writeHead(404); return response.end(); }
    response.writeHead(200, { "Content-Type": type(name), "Content-Security-Policy": "script-src 'self' 'wasm-unsafe-eval'" });
    response.end(name in made ? made[name] : fs.readFileSync(file(name)));
});
server.listen(0, "127.0.0.1", () => {
    child = spawn(browser, ["--headless=new", "--disable-gpu", "--no-first-run", "--password-store=basic", "--disable-background-networking",
        "--user-data-dir=" + path.join(out, "profile"), "http://127.0.0.1:" + server.address().port + "/"], { detached: true, stdio: "ignore" });
    setTimeout(() => { console.log("FAILED: the page said no more for 60 s"); end(false); }, 60000);
});
