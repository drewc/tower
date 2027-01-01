// js-page-ahead.js tower.js program [browser]: program.wasm, program.js and the program's other files in a page of a browser without a window (browser.js). Before the
// program starts, the page asks ahead for the files of the module "two" (tower.preload). Prints what the program writes and what was asked for: a cold
// file that is asked for while a file of a module is still on its way is one too soon (the server holds each back a little, to see that).
const http = require("http"), fs = require("fs"), { open } = require(__dirname + "/browser.js");
const [loader, program, browser = "chromium"] = process.argv.slice(2);
const page = `<!doctype html><meta charset="utf-8"><script src="/tower.js"></script><script type="module">
const report = line => fetch("/report", { method: "POST", body: line });
let last = Promise.resolve();
try {
    const ahead = tower.preload(["two"]);
    await tower("/p.wasm", { js: import("/p.js"), manifest: { modules: { two: ["two", "shared"] } }, measure: read => globalThis.measured = read, write: (fd, bytes) => { const s = new TextDecoder().decode(bytes); last = last.then(() => report(s)); } });
    await ahead; await last;
    await new Promise(r => setTimeout(r, 2500));                       // the cold files come after the page has painted, or after 2 s
    const m = globalThis.measured();
    await report(m.collections > 0 && m.live > 0 && m.live < m.space && m.space < m.memory ? "measured: yes\\n" : "measured: " + JSON.stringify(m) + "\\n");
    await report("done");
} catch (e) { await report("FAILED: " + (e && e.stack || e)); }
</script>`;
const asked = new Set();
const soon = [];
let pending = 0;                                   // files of modules that are on their way
let close = null, over = false;
const end = async status => {
    if (over) return;
    over = true;
    if (close) await close();
    process.exit(status);
};
const server = http.createServer((request, response) => {
    if (request.method === "POST") {
        let body = "";
        request.on("data", d => body += d).on("end", () => {
            response.end();
            if (body === "done") {
                console.log("asked for two ahead: " + (asked.has("/p.two.cold.wasm") ? "yes" : "no"));
                console.log("cold files asked for while a file was on its way: " + (soon.join(" ") || "none"));
                console.log("cold files of one and shared asked for: " + (["/p.one.cold.wasm", "/p.shared.cold.wasm"].every(u => asked.has(u)) ? "yes" : "no"));
                end(0);
            } else { process.stdout.write(body); if (body.startsWith("FAILED")) end(1); }
        });
        return;
    }
    const url = request.url, file = url === "/tower.js" ? loader : /^\/p[.\w-]*\.(wasm|js)$/.test(url) && program + url.slice(2);
    if (url !== "/" && !(file && fs.existsSync(file))) { response.writeHead(404); return response.end(); }
    const send = () => {
        response.writeHead(200, { "Content-Type": url === "/" ? "text/html" : url.endsWith(".wasm") ? "application/wasm" : "text/javascript" });
        response.end(url === "/" ? page : fs.readFileSync(file));
    };
    asked.add(url);
    if (/\.cold\.wasm$/.test(url) && pending) soon.push(url.slice(1));
    if (!/^\/p\.(one|two|shared)\.wasm$/.test(url)) return send();
    pending++;
    setTimeout(() => { pending--; send(); }, 300);
});
server.listen(0, "127.0.0.1", async () => {
    setTimeout(() => { console.log("FAILED: the page did not end in 60 s"); end(1); }, 60000);
    try { close = await open(browser, "http://127.0.0.1:" + server.address().port + "/"); }
    catch (e) { console.log("FAILED: " + e.message); end(1); }
    if (over && close) await close();
});
