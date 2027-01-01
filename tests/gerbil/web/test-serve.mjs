// test-serve.mjs project runtime std [chromium]: `web.mjs serve' of the tutorial's app in a chromium without a window. A file is saved while the page
// is open: how long until the page shows it; then a file with an error, which the page must show, and mended again; then a module that defines a name
// that the base under the open build has, which serve must build sealed, and say why. The project is left as it was.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawn, spawnSync } from "node:child_process";

const [project, runtime, std, browser = "chromium"] = process.argv.slice(2);
const source = path.join(project, "src/todo.ss"), original = fs.readFileSync(source, "utf8");
const other = path.join(project, "src/element.ss"), otherOriginal = fs.readFileSync(other, "utf8");
const profile = fs.mkdtempSync(path.join(os.tmpdir(), "serve."));
const children = [];
// ends a program with all that it started
const stop = child => {
    if (process.platform === "win32") spawnSync("taskkill", ["/T", "/F", "/PID", String(child.pid)], { stdio: "ignore" });
    else try { process.kill(-child.pid, "SIGKILL"); } catch (e) { /* it has ended */ }
};
const start = (command, args) => {
    const child = spawn(command, args, { detached: true, stdio: ["ignore", "pipe", "pipe"] });
    children.push(child);
    return child;
};
const line = (child, pattern) => new Promise((resolve, reject) => {
    let said = "";
    const hear = data => { said += data; const m = pattern.exec(said); if (m) resolve(m); };
    child.stdout.on("data", hear); child.stderr.on("data", hear);
    child.on("exit", status => reject(new Error(`ended with ${status}: ${said}`)));
});
const pause = ms => new Promise(resolve => setTimeout(resolve, ms));

async function run() {
    let began = performance.now();
    const server = start(process.execPath, [path.join(import.meta.dirname, "web.mjs"), "serve", project, "--port", "8517",
        "--runtime", runtime, "--std", std]);
    let said = "";
    server.stdout.on("data", data => { said += data; process.stdout.write("serve: " + data); });
    const [address] = await line(server, /http:\/\/127\.0\.0\.1:\d+\//);
    console.log(`ready after ${((performance.now() - began) / 1000).toFixed(1)} s`);
    const chromium = start(browser, ["--headless=new", "--disable-gpu", ...(process.env.CI ? ["--no-sandbox"] : []), "--no-first-run", "--password-store=basic", "--disable-background-networking",
        "--user-data-dir=" + profile, "--remote-debugging-port=0", address]);
    const [, port] = await line(chromium, /DevTools listening on ws:\/\/127\.0\.0\.1:(\d+)/);
    let page;
    while (!(page = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).find(t => t.type === "page" && t.url === address))) await pause(50);
    const socket = new WebSocket(page.webSocketDebuggerUrl), waiting = new Map();
    await new Promise(resolve => socket.addEventListener("open", resolve));
    socket.addEventListener("message", event => { const m = JSON.parse(event.data); waiting.get(m.id)?.(m.result); });
    let id = 0;
    const value = expression => new Promise(resolve => {
        waiting.set(++id, result => resolve(result?.result?.value));
        socket.send(JSON.stringify({ id, method: "Runtime.evaluate", params: { expression, returnByValue: true } }));
    });
    const until = async (what, expression) => {
        const from = performance.now();
        while (!await value(expression)) {
            // a first build that failed shows its error instead of the app: no use in waiting for it
            if (what === "the app" && await value("!!document.getElementById('gerbil-web-error')")) throw new Error("the build failed: " + said.slice(-2000));
            if (performance.now() - from > 60000) throw new Error("the page never showed " + what);
            await pause(20);
        }
    };
    await until("the app", "/ to do$/.test(document.title)");
    // the first save costs what later ones do once serve has loaded the compiler, which it does when the page is quiet
    const from = performance.now();
    while (!said.includes("ready for a change")) {
        if (performance.now() - from > 60000) throw new Error("serve never said that it is ready for a change");
        await pause(50);
    }
    const saved = async (what, text, expression) => {
        began = performance.now();
        fs.writeFileSync(source, text);
        await until(what, expression);
        console.log(`save to ${what}: ${((performance.now() - began) / 1000).toFixed(2)} s`);
    };
    for (const n of [1, 2, 3])
        await saved(`page shown (${n})`, original.replace("} to do`", `} to do${"!".repeat(n)}\``), `document.title.endsWith(" to do${"!".repeat(n)}")`);
    await saved("the error on the page", original + "\n(def (broken) (no-such-thing\n", "!!document.getElementById('gerbil-web-error')");
    console.log((await value("document.getElementById('gerbil-web-error').textContent")).split("\n").slice(0, 3).join("\n"));
    await saved("the page again, mended", original, "!document.getElementById('gerbil-web-error') && / to do$/.test(document.title)");

    if (said.includes("built sealed")) throw new Error("serve built sealed before anything asked for it");
    // display* is the runtime's: an open base has it, and takes no other from a module
    fs.writeFileSync(other, otherOriginal + "\n(begin-foreign (define (display* . xs) (for-each display xs)))\n");
    await saved("the page, built sealed", original.replace("} to do`", "} to do, sealed`"), "document.title.endsWith(' to do, sealed') && !document.getElementById('gerbil-web-error')");
    if (!/built sealed, .*display\*/.test(said)) throw new Error("serve did not say that it built sealed for display*");
    await value("document.querySelector('todo-counter').shadowRoot.querySelector('button').click()");
    await until("a click of the sealed page", "document.querySelector('todo-counter').shadowRoot.querySelector('button').textContent === 'clicked 1 times'");
}

let status = 0;
try { await run(); }
catch (e) { console.log("FAILED: " + e.message); status = 1; }
finally {
    fs.writeFileSync(source, original);
    fs.writeFileSync(other, otherOriginal);
    for (const child of children) stop(child);
    await pause(200);
    fs.rmSync(profile, { recursive: true, force: true, maxRetries: 10 });
}
process.exit(status);
