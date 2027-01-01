// test-serve-edits.mjs project runtime std [chromium [steps [seed]]]: after edits, `serve' must show what a clean build shows. Random edits of the
// tutorial's app are saved one after the other while `serve' runs: texts, numbers, a definition that comes and goes, a macro of element.ss that
// counter.ss uses, a file with an error. Every few steps, what the page shows is compared with the page of `build' of the same files with an empty
// cache. The project is left as it was.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import http from "node:http";
import { spawn, spawnSync } from "node:child_process";

const [project, runtime, std, browser = "chromium", steps = "8", seed = "1"] = process.argv.slice(2);
const names = ["element", "counter", "todo"], file = name => path.join(project, "src", name + ".ss");
const original = Object.fromEntries(names.map(name => [name, fs.readFileSync(file(name), "utf8")]));
const temp = fs.mkdtempSync(path.join(os.tmpdir(), "edits."));
const web = path.join(import.meta.dirname, "web.mjs"), sources = ["--runtime", runtime, "--std", std];

// The files as a function of a few numbers, 0 as they are
const state = { button: 0, count: 0, placeholder: 0, title: 0, text: 0, macro: 0, definition: 0, broken: 0 };
function files() {
    const s = state, replace = (text, old, by) => { if (!text.includes(old)) throw new Error("the app has no " + old); return text.replace(old, () => by); };
    let { element, counter, todo } = original;
    if (s.macro) {
        element = replace(element, "(export define-element", `(export shout define-element`) + `\n(defrules shout () ((_ s) (string-append s "${s.macro} ")))\n`;
        counter = replace(counter, `"clicked "`, `,(shout "clicked ")`);
    }
    if (s.text) element = replace(element, "((string? tree) [tree])", `((string? tree) [(string-append tree "${"·".repeat(s.text)}")])`);
    if (s.button) counter = replace(counter, `" times"`, `" times ${s.button}"`);
    if (s.count) counter = replace(counter, "'count 0)", `'count ${s.count})`);
    if (s.definition) counter = replace(replace(counter, "(def (render self)", `(def (label) "l${s.definition}")\n(def (render self)`), "`(button ", "`(button title: ,(label) ");
    if (s.placeholder) todo = replace(todo, `"Something to do"`, `"Something to do ${s.placeholder}"`);
    if (s.title) todo = replace(todo, "} to do`", `} to do ${s.title}\``);
    if (s.broken) todo += "\n(def (broken) (no-such-thing\n";
    return { element, counter, todo };
}

let random = Number(seed);
const below = n => (random = (random * 48271) % 2147483647) % n;
const children = [];
const stop = child => {
    if (process.platform === "win32") spawnSync("taskkill", ["/T", "/F", "/PID", String(child.pid)], { stdio: "ignore" });
    else try { process.kill(-child.pid, "SIGKILL"); } catch (e) { /* it has ended */ }
};
const start = (command, args, env) => {
    const child = spawn(command, args, { detached: true, stdio: ["ignore", "pipe", "pipe"], env: { ...process.env, ...env } });
    children.push(child);
    child.said = "";
    for (const stream of [child.stdout, child.stderr]) stream.on("data", data => child.said += data);
    return child;
};
const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
const until = async (what, test) => {
    const from = performance.now();
    for (;;) {
        const found = await test();
        if (found) return found;
        if (performance.now() - from > 90000) throw new Error("waited for " + what);
        await pause(50);
    }
};

// One chromium, driven over its debugging port
let port, id = 0;
async function open(address) {
    const target = await (await fetch(`http://127.0.0.1:${port}/json/new?${address}`, { method: "PUT" })).json();
    const socket = new WebSocket(target.webSocketDebuggerUrl), waiting = new Map();
    await new Promise(resolve => socket.addEventListener("open", resolve));
    socket.addEventListener("message", event => { const m = JSON.parse(event.data); waiting.get(m.id)?.(m.result); });
    const send = (method, params) => new Promise(resolve => { waiting.set(++id, resolve); socket.send(JSON.stringify({ id, method, params })); });
    return { send, value: async expression => (await send("Runtime.evaluate", { expression, returnByValue: true }))?.result?.value,
             close: () => fetch(`http://127.0.0.1:${port}/json/close/${target.id}`) };
}
// What the page shows once its elements and the tip are there: its title and the shadow trees, then after two clicks of the counter
const SHOWN = `(() => {
    const all = document.querySelectorAll("todo-counter, todo-list"), tip = document.querySelector("todo-list")?.shadowRoot?.querySelector(".tip");
    if (all.length < 2 || !tip || !document.querySelector("todo-counter").shadowRoot.querySelector("button")) return null;
    return document.title + "\\n" + [...all].map(e => e.shadowRoot.innerHTML).join("\\n"); })()`;
async function shown(page) {
    const before = await until("the elements", () => page.value(SHOWN));
    await page.value(`for (let i = 0; i < 2; i++) document.querySelector("todo-counter").shadowRoot.querySelector("button").click()`);
    await pause(300);
    return before + "\n--- two clicks\n" + await page.value(SHOWN);
}

async function clean(step) {
    const dist = path.join(temp, "dist" + step);
    const built = spawnSync(process.execPath, [web, "build", project, "-o", dist, ...sources],
        { env: { ...process.env, GERBIL_LOADER_CACHE: path.join(temp, "cache" + step), GERBIL_WEB_GXC_CACHE: path.join(temp, "gxc" + step) }, encoding: "utf8" });
    if (built.status !== 0) throw new Error("the clean build failed: " + built.stderr.slice(-2000));
    const types = { ".html": "text/html", ".js": "text/javascript", ".wasm": "application/wasm", ".json": "application/json" };
    const server = http.createServer((request, response) => {
        const name = request.url.split("?")[0], at = path.join(dist, name === "/" ? "index.html" : name);
        if (!fs.existsSync(at)) return response.writeHead(404).end();
        response.writeHead(200, { "content-type": types[path.extname(at)] ?? "application/octet-stream", "cache-control": "no-store" });
        response.end(fs.readFileSync(at));
    });
    await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
    // another port, so another origin: its localStorage is empty, as that of serve's page is made before it is looked at
    const page = await open(`http://127.0.0.1:${server.address().port}/`);
    const result = await shown(page);
    await page.close();
    server.close();
    return result;
}

let status = 0;
try {
    const server = start(process.execPath, [web, "serve", project, "--port", "8561", ...sources]);
    const address = (await until("serve", () => /http:\/\/127\.0\.0\.1:\d+\//.exec(server.said)))[0];
    const chromium = start(browser, ["--headless=new", "--disable-gpu", ...(process.env.CI ? ["--no-sandbox"] : []), "--no-first-run", "--password-store=basic", "--disable-background-networking",
        "--user-data-dir=" + path.join(temp, "profile"), "--remote-debugging-port=0", "about:blank"]);
    port = (await until("chromium", () => /DevTools listening on ws:\/\/127\.0\.0\.1:(\d+)/.exec(chromium.said)))[1];
    const page = await open(address);
    await until("the app", () => page.value(SHOWN));
    const builds = () => (server.said.match(/built in|ERROR|error/g) ?? []).length;
    const written = { ...original };
    const save = async () => {
        const made = files(), from = builds();
        let any = false;
        for (const name of names)
            if (made[name] !== written[name]) { fs.writeFileSync(file(name), written[name] = made[name]); any = true; }
        if (!any) return;
        await page.value("window.stale = true");
        await until("a build", () => builds() > from);
        await pause(100);
        if (!state.broken) await until("the reload", () => page.value("!window.stale && !document.getElementById('gerbil-web-error')"));
    };
    for (let step = 1; step <= Number(steps); step++) {
        // one number changes, to another value or back to 0; the first steps bring the macro, whose uses must follow it
        const keys = Object.keys(state).filter(key => key !== "broken");
        const key = step === 1 || step === 2 ? "macro" : keys[below(keys.length)];
        state[key] = state[key] && below(3) === 0 && step > 2 ? 0 : state[key] + 1 + below(3);
        if (step > 2 && below(5) === 0) { state.broken = 1; await save(); console.log(`step ${step}: an error`); state.broken = 0; }
        await save();
        console.log(`step ${step}: ${key} = ${state[key]}`);
        if (step % 4 === 0 || step === Number(steps) || step === 2) {
            await page.value("localStorage.clear(); window.stale = true; location.reload()");
            await until("the reload", () => page.value("!window.stale"));
            const served = await shown(page), built = await clean(step);
            // and the macro of element.ss is in what counter.ss shows: else both pages are of the files before it
            const same = served === built && (!state.macro || served.includes(`clicked ${state.macro} `));
            console.log(`${same ? "ok" : "FAILED"}: after step ${step}, serve shows what a clean build shows`);
            if (!same) { console.log("--- serve\n" + served.slice(0, 1500) + "\n--- clean\n" + built.slice(0, 1500)); status = 1; }
        }
    }
} catch (e) {
    console.log("FAILED: " + e.message);
    console.log(children[0]?.said.slice(-2000));
    status = 1;
} finally {
    for (const name of names) fs.writeFileSync(file(name), original[name]);
    for (const child of children) stop(child);
    await pause(300);
    fs.rmSync(temp, { recursive: true, force: true, maxRetries: 10 });
}
process.exit(status);
