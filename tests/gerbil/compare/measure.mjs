// measure.mjs record directory names          the names of the procedures that run when the app in `directory' starts and each thing is done once
// measure.mjs site directory [--rounds n] [--browser chromium|firefox] [--json file] [--max-load n]
//                                             what build.sh has made: bytes, time to the first element and until usable (also on a slow
//                                             network and processor, chromium only), each operation, and memory
import http from "node:http";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import zlib from "node:zlib";
import { spawn } from "node:child_process";

const sleep = ms => new Promise(done => setTimeout(done, ms));
// 4G, as we take it: 9 Mbit/s down, 1.5 up, 85 ms there and back; and a processor four times slower
const slowNetwork = { offline: false, latency: 85, downloadThroughput: 9e6 / 8, uploadThroughput: 1.5e6 / 8 }, slowProcessor = 4;

// ---- the server: brotli, as a site would send it
const packed = new Map();
const br = file => { let b = packed.get(file); if (!b) packed.set(file, b = zlib.brotliCompressSync(fs.readFileSync(file), { params: { [zlib.constants.BROTLI_PARAM_QUALITY]: 11 } })); return b; };
const types = { ".html": "text/html", ".js": "text/javascript", ".wasm": "application/wasm" };
let served = [];
function serve(root) {
    // all compressed before a browser asks: compression must not count in a time
    for (const f of fs.readdirSync(root, { recursive: true })) if (fs.statSync(path.join(root, f)).isFile()) br(path.join(root, f));
    const server = http.createServer((request, response) => {
        const name = decodeURIComponent(request.url.split("?")[0]);
        const file = path.join(root, name.endsWith("/") ? name + "index.html" : name);
        if (!file.startsWith(root) || !fs.existsSync(file) || !fs.statSync(file).isFile()) { response.writeHead(404); return response.end(); }
        const body = br(file);
        served.push({ name, raw: fs.statSync(file).size, br: body.length });
        response.writeHead(200, { "Content-Type": types[path.extname(file)] || "application/octet-stream", "Content-Encoding": "br", "Content-Length": body.length, "Cache-Control": "max-age=60" });
        response.end(body);
    });
    return new Promise(done => server.listen(0, "127.0.0.1", () => done({ url: "http://127.0.0.1:" + server.address().port + "/", close: () => server.close() })));
}

// ---- browsers: pages that start empty, run a script before each document, and evaluate
async function socket(url, event) {
    const ws = new WebSocket(url), waiting = new Map();
    let last = 0;
    await new Promise((done, failed) => { ws.onopen = done; ws.onerror = () => failed(new Error("no connection")); });
    ws.onmessage = m => {
        const x = JSON.parse(m.data), w = waiting.get(x.id);
        if (w) { waiting.delete(x.id); if (x.error) w.failed(new Error(JSON.stringify(x.error) + (x.message || ""))); else w.done(x.result); }
        else if (event) event(x);
    };
    return (method, params = {}, more = {}) => new Promise((done, failed) => { waiting.set(++last, { done, failed }); ws.send(JSON.stringify({ id: last, method, params, ...more })); });
}
async function until(f) {
    for (let i = 0; i < 300; i++) { try { const x = await f(); if (x) return x; } catch (e) { /* not yet */ } await sleep(100); }
    throw new Error("the browser did not come up");
}
async function launch(browser) {
    const profile = fs.mkdtempSync(path.join(os.tmpdir(), "compare."));
    const firefox = browser.startsWith("firefox");
    if (firefox) fs.writeFileSync(path.join(profile, "user.js"), 'user_pref("browser.shell.checkDefaultBrowser", false);\nuser_pref("datareporting.policy.dataSubmissionEnabled", false);\n');
    const child = spawn(browser, firefox ? ["--headless", "--no-remote", "--profile", profile, "--remote-debugging-port=0", "about:blank"]
        : [...(process.getuid() === 0 ? ["--no-sandbox"] : []), "--headless=new", "--disable-gpu", "--no-first-run", "--password-store=basic", "--disable-background-networking",
           "--disable-dev-shm-usage", "--remote-debugging-port=0", "--user-data-dir=" + profile, "about:blank"], { detached: true, stdio: "ignore" });
    const end = async () => { try { process.kill(-child.pid, "SIGKILL"); } catch (e) { /* it has ended */ } await sleep(300); fs.rmSync(profile, { recursive: true, force: true, maxRetries: 10 }); };
    if (firefox) {
        const port = await until(() => JSON.parse(fs.readFileSync(path.join(profile, "WebDriverBiDiServer.json"), "utf8")).ws_port);
        const send = await socket("ws://127.0.0.1:" + port + "/session");
        await send("session.new", { capabilities: {} });
        return { end, async page(before) {
            const { userContext } = await send("browser.createUserContext");
            const { context } = await send("browsingContext.create", { type: "tab", userContext });
            await send("script.addPreloadScript", { functionDeclaration: "() => {" + before + "}", contexts: [context] });
            const evaluate = async expression => {
                const r = await send("script.evaluate", { expression: "(async () => JSON.stringify(await (" + expression + ")))()", target: { context }, awaitPromise: true });
                if (r.type === "exception") throw new Error(r.exceptionDetails.text);
                return r.result.value === undefined ? undefined : JSON.parse(r.result.value);
            };
            return { evaluate, goto: url => send("browsingContext.navigate", { context, url, wait: "complete" }), slow: null, collect: async () => {}, heap: async () => null,
                close: () => send("browser.removeUserContext", { userContext }) };
        } };
    }
    const port = await until(() => fs.readFileSync(path.join(profile, "DevToolsActivePort"), "utf8").split("\n")[0]);
    const version = await until(async () => (await fetch("http://127.0.0.1:" + port + "/json/version")).json());
    const send = await socket(version.webSocketDebuggerUrl);
    return { end, async page(before) {
        const { browserContextId } = await send("Target.createBrowserContext");
        const { targetId } = await send("Target.createTarget", { url: "about:blank", browserContextId });
        const { sessionId } = await send("Target.attachToTarget", { targetId, flatten: true });
        const s = (method, params) => send(method, params, { sessionId });
        await s("Page.enable");
        await s("Page.addScriptToEvaluateOnNewDocument", { source: before });
        const evaluate = async expression => {
            const r = await s("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true });
            if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception && r.exceptionDetails.exception.description || r.exceptionDetails.text);
            return r.result.value;
        };
        return { evaluate, goto: url => s("Page.navigate", { url }),
            slow: async () => { await s("Network.enable"); await s("Network.emulateNetworkConditions", slowNetwork); await s("Emulation.setCPUThrottlingRate", { rate: slowProcessor }); },
            collect: () => s("HeapProfiler.collectGarbage"), heap: async () => (await s("Runtime.getHeapUsage")).usedSize,
            close: () => send("Target.disposeBrowserContext", { browserContextId }) };
    } };
}

// ---- in the page
const inPage = `
window.__t = {};
new MutationObserver((_, o) => {
    const app = document.getElementById("app");
    if (app && app.firstChild && !__t.first) __t.first = performance.now();
    if (document.body && document.body.dataset.ready && !__t.ready) { __t.ready = performance.now(); __t.files = performance.getEntriesByType("resource").map(e => new URL(e.name).pathname); o.disconnect(); }
}).observe(document, { subtree: true, childList: true, attributes: true });
// For the recording of --cold: the program's instance, and the names of its procedures
const keep = (module, instance) => { if (instance.exports["wasm-profile"]) window.__p = [module, instance.exports]; };
const Instance = WebAssembly.Instance, instantiate = WebAssembly.instantiate;
WebAssembly.Instance = function (m, i) { const x = new Instance(m, i); keep(m, x); return x; };
WebAssembly.instantiate = async (m, i) => { const r = await instantiate(m, i); keep(m instanceof WebAssembly.Module ? m : r.module, r.instance || r); return r; };
window.__profile = () => {
    const [module, exports] = window.__p, names = WebAssembly.Module.customSections(module, "profile")[0];
    const seen = new Uint8Array(exports.memory.buffer, exports["wasm-profile"].value >>> 0);
    return new TextDecoder().decode(names).split("\\n").map((name, i) => name && seen[i] ? (seen[i] & 2 ? "!" : "") + name : "").filter(name => name).join("\\n") + "\\n";
};
// Do it, and say how long it was until the page shows it, style and layout done
window.__do = name => new Promise((done, failed) => {
    const body = document.getElementById("tbody"), rows = body.rows, n = rows.length, click = x => document.getElementById(x).click();
    const label = r => r.cells[1].textContent;
    let act, is;
    if (name === "create1k" || name === "create10k") { const want = name === "create1k" ? 1000 : 10000; act = () => click(want === 1000 ? "run" : "runlots"); is = () => rows.length === want; }
    else if (name === "append") { act = () => click("add"); is = () => rows.length === n + 1000; }
    else if (name === "update") { const r = rows[(n - 1) - (n - 1) % 10], want = label(r) + " !!!"; act = () => click("update"); is = () => label(r) === want; }
    else if (name === "select") { const r = rows[5]; act = () => r.cells[1].firstChild.click(); is = () => r.className === "danger"; }
    else if (name === "swap") { const a = rows[1], b = rows[998]; act = () => click("swaprows"); is = () => rows[1] === b && rows[998] === a; }
    else if (name === "remove") { const r = rows[3]; act = () => r.querySelector("span.remove").click(); is = () => !r.isConnected; }
    else if (name === "search" || name === "unsearch") {
        const text = name === "search" ? "red" : "", changes = [...rows].filter(r => r.hidden === label(r).includes(text));
        const last = changes[changes.length - 1], want = !label(last).includes(text), input = document.getElementById("search");
        act = () => { input.value = text; input.dispatchEvent(new Event("input", { bubbles: true })); }; is = () => last.hidden === want;
    } else if (name === "clear") { act = () => click("clear"); is = () => rows.length === 0; }
    const observer = new MutationObserver(() => { if (is()) { observer.disconnect(); document.body.offsetHeight; done(performance.now() - start); } });
    observer.observe(body, { subtree: true, childList: true, attributes: true, characterData: true });
    setTimeout(() => failed(new Error("never done: " + name)), 120000);
    const start = performance.now();
    act();
});
`;
const session = [["create1k"], ["update"], ["select"], ["swap"], ["remove"], ["search"], ["unsearch"], ["clear"],
                 ["create10k"], ["append"], ["update"], ["select"], ["swap"], ["remove"], ["search"], ["unsearch"], ["clear"]].map(x => x[0]);
const sized = session.map((name, i) => /^(create|append)/.test(name) ? name : name + (i < 8 ? " 1k" : " 11k"));

async function ready(page, url) {
    await page.goto(url);
    await until(() => page.evaluate("window.__t && __t.ready ? true : false"));
    return page.evaluate("__t");
}

async function record(directory, names) {
    const server = await serve(path.resolve(directory)), browser = await launch(process.env.BROWSER || "chromium");
    try {
        const page = await browser.page(inPage);
        await ready(page, server.url);
        for (const name of session) await page.evaluate(`__do("${name}")`);
        fs.writeFileSync(names, await page.evaluate("__profile()"));
    } finally { await browser.end(); server.close(); }
}

const median = l => { const s = [...l].sort((a, b) => a - b); return s.length % 2 ? s[(s.length - 1) / 2] : (s[s.length / 2 - 1] + s[s.length / 2]) / 2; };
const spread = l => `${median(l).toFixed(median(l) < 10 ? 2 : 0)} (${Math.min(...l).toFixed(0)}-${Math.max(...l).toFixed(0)})`;

async function measure(directory, options) {
    const root = path.resolve(directory), forms = ["javascript", "tower", "tower-small", "gerbil-js"].filter(f => fs.existsSync(path.join(root, f)));
    const server = await serve(root), browser = await launch(options.browser);
    const got = Object.fromEntries(forms.map(f => [f, { load: [], slow: [], ops: sized.map(() => []), memory: {}, first: null, soon: null, all: null, dom: [] }]));
    const loads = [];
    let random = 7;
    const shuffle = l => { const x = [...l]; for (let i = x.length - 1; i > 0; i--) { random = (random * 75 + 74) % 65537; const j = random % (i + 1); [x[i], x[j]] = [x[j], x[i]]; } return x; };
    try {
        for (let round = 0; round < options.rounds; round++) {
            while (os.loadavg()[0] >= options.maxLoad) await sleep(5000);
            loads.push(os.loadavg()[0]);
            for (const form of shuffle(forms)) {
                const g = got[form], url = server.url + form + "/";
                let page = await browser.page(inPage);
                served = [];
                const start = await ready(page, url);
                g.load.push(start);
                await sleep(1500);                              // a cold file that is asked for when the page is drawn
                const first = served.filter(f => f.name.endsWith("/") || start.files.includes(f.name)), soon = [...served];
                for (let i = 0; i < session.length; i++) {
                    await page.collect();
                    g.ops[i].push(await page.evaluate(`__do("${session[i]}")`));
                    if (round === 0 && ["create1k", "update", "swap", "remove", "search", "append"].includes(session[i]))
                        g.dom.push(await page.evaluate(`document.getElementById("app").innerHTML.replace(/ (class|hidden)=""/g, " $1")`));
                    if (["create1k", "create10k 1k", "create10k", "clear 11k", "clear 1k"].includes(sized[i])) {
                        await page.collect();
                        (g.memory[sized[i]] ||= []).push([await page.heap(), await page.evaluate("window.towerMeasure ? towerMeasure().memory : 0")]);
                    }
                }
                g.first = first; g.soon = soon; g.all = [...served];
                await page.close();
                if (page.slow) {
                    page = await browser.page(inPage);
                    await page.slow();
                    g.slow.push(await ready(page, url));
                    await page.close();
                }
            }
            console.error("round " + (round + 1) + " of " + options.rounds + ", load " + loads.at(-1).toFixed(1));
        }
    } finally { await browser.end(); server.close(); }
    if (options.json) fs.writeFileSync(options.json, JSON.stringify({ browser: options.browser, loads, got: Object.fromEntries(forms.map(f => [f, { ...got[f], dom: undefined }])) }));
    const table = (title, rows) => { console.log("\n" + title + "\n| | " + forms.join(" | ") + " |\n|" + "---|".repeat(forms.length + 1)); for (const [name, cell] of rows) console.log("| " + name + " | " + forms.map(f => cell(got[f])).join(" | ") + " |"); };
    const sum = l => [l.reduce((a, f) => a + f.raw, 0), l.reduce((a, f) => a + f.br, 0)];
    const kb = ([raw, brotli]) => `${(raw / 1024).toFixed(0)} / ${(brotli / 1024).toFixed(0)}`;
    console.log(`${options.browser}, ${options.rounds} rounds, load ${Math.min(...loads).toFixed(1)} to ${Math.max(...loads).toFixed(1)} on ${os.cpus().length} processors; medians (least-most), ms`);
    console.log("same DOM in all forms: " + (forms.every(f => String(got[f].dom) === String(got[forms[0]].dom)) ? "yes" : "NO, differs: " + forms.filter(f => String(got[f].dom) !== String(got[forms[0]].dom)).join(" ")));
    table("Bytes, KiB raw / br", [["there when usable", g => kb(sum(g.first))], ["asked for within 1.5 s after", g => kb(sum(g.soon.filter(f => !g.first.includes(f))))], ["in all", g => kb(sum(g.all))], ["files asked for, in all", g => g.all.length]]);
    table("Start, ms", [["first element", g => spread(g.load.map(t => t.first))], ["usable", g => spread(g.load.map(t => t.ready))],
        ...(got[forms[0]].slow.length ? [["first element, slow", g => spread(g.slow.map(t => t.first))], ["usable, slow", g => spread(g.slow.map(t => t.ready))]] : [])]);
    table("Operations, ms", sized.map((name, i) => [name, g => spread(g.ops[i])]));
    if (got[forms[0]].memory["create1k"][0][0] !== null)
        table("Memory, MiB: JavaScript heap + WebAssembly memory", Object.keys(got[forms[0]].memory).map(name => [name, g => (median(g.memory[name].map(m => m[0])) / 1048576).toFixed(1) + " + " + (median(g.memory[name].map(m => m[1])) / 1048576).toFixed(1)]));
}

const [mode, directory, ...rest] = process.argv.slice(2);
if (mode === "record") await record(directory, rest[0]);
else {
    const options = { rounds: 10, browser: "chromium", maxLoad: 8 };
    for (let i = 0; i < rest.length; i += 2) options[{ "--rounds": "rounds", "--browser": "browser", "--json": "json", "--max-load": "maxLoad" }[rest[i]]] = /^--(rounds|max-load)$/.test(rest[i]) ? Number(rest[i + 1]) : rest[i + 1];
    await measure(directory, options);
}
process.exit(0);
