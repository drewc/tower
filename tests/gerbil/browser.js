// browser.js: opens a page in a browser without a window, for the tests of pages. As a program: node browser.js browser url; it stays until killed.
// As a module: open(browser, url, { clicks }) -> a function that ends the browser. With clicks, the page is clicked again and again, some 10 ms apart, by the browser's own
// input pipeline. browser: chromium (or a path to it), firefox (or a path), safari (macOS: safaridriver), webkit (Playwright's, found in the directory
// $PLAYWRIGHT, where it was installed).
const fs = require("fs"), os = require("os"), path = require("path"), { spawn } = require("child_process");
const sleep = ms => new Promise(r => setTimeout(r, ms));
const until = async (what, f) => {
    for (let i = 0; i < 600; i++) { try { const x = await f(); if (x) return x; } catch (e) { /* not there yet */ } await sleep(50); }
    throw new Error("the browser did not " + what);
};
// A connection that takes commands: { method, params } -> result
async function protocol(address) {
    const socket = await until("answer", () => new Promise(resolve => {
        const s = new WebSocket(address);
        s.addEventListener("open", () => resolve(s));
        s.addEventListener("error", () => resolve(null));
    }));
    let id = 0;
    const waiting = new Map();
    socket.addEventListener("message", ({ data }) => { const m = JSON.parse(data); waiting.get(m.id)?.(m); waiting.delete(m.id); });
    return (method, params = {}) => new Promise(resolve => { waiting.set(++id, resolve); socket.send(JSON.stringify({ id, method, params })); });
}
const click = [{ type: "pointerMove", x: 50, y: 50, duration: 0 }, { type: "pointerDown", button: 0 }, { type: "pointerUp", button: 0 }];
const mouse = { type: "pointer", id: "mouse", actions: click };

function repeat(f) {
    let over = false;
    (async () => { while (!over) { try { await f(); } catch (e) { /* the page or the browser has ended */ } await sleep(10); } })();
    return () => { over = true; };
}

async function open(browser, url, { clicks = false } = {}) {
    const profile = fs.mkdtempSync(path.join(os.tmpdir(), "browser."));
    let child = null, stop = () => {}, shut = async () => {};
    const end = async () => {
        stop();
        try { await Promise.race([shut(), sleep(3000)]); } catch (e) { /* it has ended */ }
        if (child) try { process.kill(-child.pid, "SIGKILL"); } catch (e) { /* it has ended */ }
        await sleep(200);
        fs.rmSync(profile, { recursive: true, force: true, maxRetries: 10 });
    };
    const start = (program, args) => { child = spawn(program, args, { detached: true, stdio: "ignore" }); child.on("error", e => console.log("FAILED: " + e.message)); };
    const name = path.basename(browser);
    if (name === "webkit") {
        const { webkit } = require(path.join(path.resolve(process.env.PLAYWRIGHT || "."), "node_modules", "playwright"));
        const b = await webkit.launch();
        shut = () => b.close();
        const page = await b.newPage();
        page.on("pageerror", e => console.error("page: " + e.message));
        await page.goto(url);
        if (clicks) stop = repeat(() => page.mouse.click(50, 50));
    } else if (name === "safari") {
        const port = 4400 + Math.floor(Math.random() * 500), base = "http://127.0.0.1:" + port;
        start("safaridriver", ["-p", String(port)]);
        const call = async (method, to, body) => {
            const r = await (await fetch(base + to, { method, ...(body && { body: JSON.stringify(body), headers: { "Content-Type": "application/json" } }) })).json();
            if (r.value && r.value.error) throw new Error("safaridriver: " + r.value.message);
            return r.value;
        };
        await until("start its driver", () => call("GET", "/status"));
        const session = "/session/" + (await call("POST", "/session", { capabilities: { alwaysMatch: { browserName: "safari" } } })).sessionId;
        shut = () => call("DELETE", session);
        await call("POST", session + "/url", { url });
        if (clicks) stop = repeat(() => call("POST", session + "/actions", { actions: [{ ...mouse, parameters: { pointerType: "mouse" } }] }));
    } else if (name.startsWith("firefox")) {
        // It says in a file which port it took
        fs.writeFileSync(path.join(profile, "user.js"), 'user_pref("browser.shell.checkDefaultBrowser", false);\nuser_pref("datareporting.policy.dataSubmissionEnabled", false);\n');
        start(browser, ["--headless", "--no-remote", "--profile", profile, "--remote-debugging-port=0", "about:blank"]);
        const port = await until("say its port", () => JSON.parse(fs.readFileSync(path.join(profile, "WebDriverBiDiServer.json"), "utf8")).ws_port);
        const send = await protocol("ws://127.0.0.1:" + port + "/session");
        await send("session.new", { capabilities: {} });
        const context = (await send("browsingContext.getTree")).result.contexts[0].context;
        shut = () => send("browser.close");
        await send("browsingContext.navigate", { context, url, wait: "none" });
        if (clicks) stop = repeat(() => send("input.performActions", { context, actions: [mouse] }));
    } else {
        // As root, as in a container on a runner, Chromium starts only without its sandbox
        start(browser, [...(process.getuid && process.getuid() === 0 ? ["--no-sandbox"] : []), "--headless=new", "--disable-gpu", "--no-first-run", "--password-store=basic", "--disable-background-networking",
            "--disable-dev-shm-usage", "--remote-debugging-port=0", "--user-data-dir=" + profile, clicks ? "about:blank" : url]);
        if (clicks) {
            const port = await until("say its port", () => fs.readFileSync(path.join(profile, "DevToolsActivePort"), "utf8").split("\n")[0]);
            const target = await until("show a page", async () => (await (await fetch("http://127.0.0.1:" + port + "/json/list")).json()).find(t => t.type === "page"));
            const send = await protocol(target.webSocketDebuggerUrl);
            await send("Page.navigate", { url });
            const press = type => send("Input.dispatchMouseEvent", { type, x: 50, y: 50, button: "left", clickCount: 1 });
            stop = repeat(() => { press("mousePressed"); return press("mouseReleased"); });
        }
    }
    return end;
}
module.exports = { open };
if (require.main === module) {
    const [browser, url] = process.argv.slice(2);
    let end = null;
    for (const signal of ["SIGTERM", "SIGINT", "SIGHUP"]) process.on(signal, async () => { if (end) await end(); process.exit(0); });
    setInterval(() => {}, 1000);
    open(browser, url).then(f => { end = f; }, e => { console.log("FAILED: " + e.message); process.exit(1); });
}
