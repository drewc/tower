// js-input.js tower.js program [browser]: program.wasm and program.js in a page of a browser without a window (browser.js), which is clicked
// now and again by the browser's input pipeline. Prints what the program writes; status 0 if it ends.
const http = require("http"), fs = require("fs"), { open } = require(__dirname + "/browser.js");
const [loader, program, browser = "chromium"] = process.argv.slice(2);
const page = `<!doctype html><meta charset="utf-8"><body style="height: 100vh; margin: 0"><script src="/tower.js"></script><script type="module">
const report = line => fetch("/report", { method: "POST", body: line });
let last = Promise.resolve();
try {
    const js = await import("/p.js");
    await tower("/p.wasm", { js, write: (fd, bytes) => { const s = new TextDecoder().decode(bytes); last = last.then(() => report(s)); } });
    await last; await report("done");
} catch (e) { await report("FAILED: " + (e && e.stack || e)); }
</script>`;
const files = { "/tower.js": [loader, "text/javascript"], "/p.wasm": [program + ".wasm", "application/wasm"], "/p.js": [program + ".js", "text/javascript"] };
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
            if (body === "done") end(0);
            else { process.stdout.write(body); if (body.startsWith("FAILED")) end(1); }
        });
        return;
    }
    const file = files[request.url];
    if (request.url !== "/" && !file) { response.writeHead(404); return response.end(); }
    response.writeHead(200, { "Content-Type": file ? file[1] : "text/html" });
    response.end(file ? fs.readFileSync(file[0]) : page);
});
server.listen(0, "127.0.0.1", async () => {
    setTimeout(() => { console.log("FAILED: the page did not end in 60 s"); end(1); }, 60000);
    try { close = await open(browser, "http://127.0.0.1:" + server.address().port + "/", { clicks: true }); }
    catch (e) { console.log("FAILED: " + e.message); end(1); }
    if (over && close) await close();
});
