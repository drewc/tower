// node measure.js tower.js work [browser [runs]]: how long the web app that build.sh has made (work/app.wasm, app.js) takes to show itself in a browser
// without a window (../browser.js), at the first visit and at two reloads. Times in ms, medians: the download of app.wasm; compileStreaming (which ends
// when the download has and the engine has compiled what it compiles ahead); instantiate; from there to the last element of the app; and from the
// navigation to that.
const http = require("http"), fs = require("fs"), path = require("path"), { open } = require(__dirname + "/../browser.js");
const [loader, work, browser = "chromium", runs = 5] = process.argv.slice(2);
const page = `<!doctype html><meta charset="utf-8"><body><todo-counter></todo-counter><todo-list></todo-list><script>
globalThis.gerbilDoc = { sheets: [new CSSStyleSheet()] };
const M = {};
for (const name of ["compileStreaming", "instantiate"]) {
    const f = WebAssembly[name];
    if (f) WebAssembly[name] = (...a) => { const t = performance.now(); return f(...a).then(r => { M[name] = performance.now() - t; M.from = performance.now(); return r; }); };
}
const attach = Element.prototype.attachShadow;
Element.prototype.attachShadow = function (options) {
    const root = attach.call(this, options);
    if (this.localName === "todo-list") new MutationObserver((l, observer) => {
        observer.disconnect();
        const now = performance.now(), e = performance.getEntriesByName(new URL("/app.wasm", location.href).href)[0];
        M.run = now - M.from; M.all = now; if (e) M.download = e.responseEnd - e.startTime; delete M.from;
        const visit = +(sessionStorage.getItem("visit") || 0);
        fetch("/report", { method: "POST", body: JSON.stringify({ visit, ...M }) })
            .then(() => { if (visit < 2) { sessionStorage.setItem("visit", visit + 1); setTimeout(() => location.reload(), 1000); } });
    }).observe(root, { childList: true, subtree: true });
    return root;
};
</script><script src="/tower.js"></script><script type="module">
tower("/app.wasm", { js: import("/app.js"), write() {} }).catch(e => fetch("/report", { method: "POST", body: JSON.stringify({ failed: String(e && e.stack || e) }) }));
</script>`;
const files = { "/tower.js": [loader, "text/javascript"], "/app.wasm": [path.join(work, "app.wasm"), "application/wasm"],
    "/app.cold.wasm": [path.join(work, "app.cold.wasm"), "application/wasm"], "/app.js": [path.join(work, "app.js"), "text/javascript"],
    "/tips.json": [path.join(work, "tips.json"), "application/json"] };
let heard = () => {};
const server = http.createServer((request, response) => {
    if (request.method === "POST") {
        let body = "";
        request.on("data", d => body += d).on("end", () => { response.end(); heard(JSON.parse(body)); });
        return;
    }
    if (request.url === "/") { response.writeHead(200, { "Content-Type": "text/html" }); return response.end(page); }
    const file = files[request.url];
    if (!file || !fs.existsSync(file[0])) { response.writeHead(404); return response.end(); }
    response.writeHead(200, { "Content-Type": file[1], "Cache-Control": "max-age=36000" });
    response.end(fs.readFileSync(file[0]));
});
server.listen(0, "127.0.0.1", async () => {
    const all = [[], [], []];
    for (let i = 0; i < +runs; i++) {
        let done, timer;
        const over = new Promise(resolve => { done = resolve; timer = setTimeout(() => resolve("the page said nothing for 60 s"), 60000); });
        heard = m => { if (m.failed) return done(m.failed); all[m.visit].push(m); if (m.visit === 2) done(); };
        const close = await open(browser, "http://127.0.0.1:" + server.address().port + "/");
        const failed = await over;
        clearTimeout(timer);
        await close();
        if (failed) { console.log("FAILED: " + failed); process.exit(1); }
    }
    const median = l => l.sort((a, b) => a - b)[l.length >> 1];
    all.forEach((visits, n) => {
        const of = key => { const l = visits.map(v => v[key]).filter(x => x !== undefined); return l.length ? median(l).toFixed(1) : "-"; };
        console.log(`${browser} visit ${n + 1}: download ${of("download")}, compileStreaming ${of("compileStreaming")}, instantiate ${of("instantiate")}, to the last element ${of("run")}, from the navigation ${of("all")} (${visits.length} runs)`);
    });
    server.close();
});
