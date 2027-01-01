// node web-start.js tower.js name work: the web app of the tutorial (webapp/build.sh) in a browser without a window (browser.js, $BROWSER, chromium), from its
// start until it shows its two elements with their tip. The program is work/name.wasm, with name.js. Prints, one to a line: of a program built with
// --cold-record, the procedures that ran; of one built with --cold, "wait PROCEDURE" for each time the start waited for the second file, which here is
// fetched only when something needs it. Exit status 1 if the app does not show itself.
const http = require("http"), fs = require("fs"), path = require("path"), { open } = require(__dirname + "/browser.js");
const [loader, name, work] = process.argv.slice(2);
const page = `<!doctype html><meta charset="utf-8"><body><todo-counter></todo-counter><todo-list></todo-list><script>
globalThis.gerbilDoc = { sheets: [new CSSStyleSheet()] };
let program;
const instantiate = WebAssembly.instantiate;
WebAssembly.instantiate = (module, imports) => instantiate(module, imports).then(made => {
    if (module instanceof WebAssembly.Module && WebAssembly.Module.customSections(module, "profile").length) program = { module, exports: made.exports };
    return made;
});
</script><script src="/tower.js"></script><script type="module">
const said = [], printed = [], report = l => fetch("/report", { method: "POST", body: JSON.stringify(l) });
try {
    tower("/${name}.wasm", { js: import("/${name}.js"), write(fd, bytes) { if (fd === 2) printed.push(...bytes); }, coldLazy: true, coldTrace: (what, procedure) => { if (what === "wait") said.push("wait " + procedure); } })
        .catch(e => report({ failed: String(e && e.stack || e) }));
    const root = n => document.querySelector(n).shadowRoot;
    for (let i = 0; !(root("todo-counter")?.querySelector("button") && root("todo-list")?.querySelector("p.tip")); i++) {
        if (i > 2000) throw new Error("the app did not show itself");
        await new Promise(r => setTimeout(r, 10));
    }
    await new Promise(r => setTimeout(r, 500));
    if (program) {
        const names = new TextDecoder().decode(WebAssembly.Module.customSections(program.module, "profile")[0]).split("\\n");
        const seen = new Uint8Array(program.exports.memory.buffer, program.exports["wasm-profile"].value >>> 0);
        names.forEach((n, i) => { if (n && seen[i]) said.push((seen[i] & 2 ? "!" : "") + n); });
    }
    report({ said });
} catch (e) { report({ failed: String(e && e.stack || e) + "\\n" + new TextDecoder().decode(new Uint8Array(printed)).slice(0, 2000) }); }
</script>`;
const server = http.createServer((request, response) => {
    if (request.method === "POST") {
        let body = "";
        request.on("data", d => body += d).on("end", () => { response.end(); over(JSON.parse(body)); });
        return;
    }
    if (request.url === "/") { response.writeHead(200, { "Content-Type": "text/html" }); return response.end(page); }
    const file = request.url === "/tower.js" ? loader : path.join(work, path.basename(request.url));
    if (!fs.existsSync(file)) { response.writeHead(404); return response.end(); }
    response.writeHead(200, { "Content-Type": file.endsWith(".wasm") ? "application/wasm" : file.endsWith(".js") ? "text/javascript" : "application/json" });
    response.end(fs.readFileSync(file));
});
let over;
server.listen(0, "127.0.0.1", async () => {
    const answered = new Promise(resolve => { over = resolve; setTimeout(() => resolve({ failed: "the page said nothing for 60 s" }), 60000); });
    const close = await open(process.env.BROWSER || "chromium", "http://127.0.0.1:" + server.address().port + "/");
    const answer = await answered;
    await close();
    if (answer.failed) console.error("FAILED: " + answer.failed);
    else process.stdout.write(answer.said.map(l => l + "\n").join(""));
    process.exit(answer.failed ? 1 : 0);
});
