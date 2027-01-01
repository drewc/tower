// test-serve-safety.mjs project runtime std: who `web.mjs serve' answers, and with what. The project's public/ gets links for the time of the test.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import http from "node:http";
import { spawn, spawnSync } from "node:child_process";

const [project, runtime, std] = process.argv.slice(2);
const open = path.resolve(project, "public"), outside = fs.mkdtempSync(path.join(os.tmpdir(), "outside."));
const added = ["linked-out", "linked-dir", "linked-in"].map(name => path.join(open, name));
let child, failed = 0;
const check = (what, ok) => { console.log(`${ok ? "ok" : "FAILED"}: ${what}`); if (!ok) failed++; };

const web = path.join(import.meta.dirname, "web.mjs");
const serve = (...more) => start("serve", project, "--port", "8541", "--runtime", runtime, "--std", std, ...more);
const start = (...args) => new Promise((resolve, reject) => {
    child = spawn(process.execPath, [web, ...args], { stdio: ["ignore", "pipe", "pipe"] });
    let said = "";
    const hear = data => { said += data; const m = /http:\/\/[^\s]*:(\d+)\//.exec(said); if (m) resolve({ port: Number(m[1]), said }); };
    child.stdout.on("data", hear); child.stderr.on("data", hear);
    child.on("exit", status => reject(new Error(`gerbil web ended with ${status}: ${said}`)));
});
const stop = () => new Promise(resolve => { child.removeAllListeners("exit"); child.on("exit", resolve); child.kill("SIGKILL"); });
// the status of GET asked, sent as it is, with the Host header; 0 where nothing answers
const get = (port, asked, header = `127.0.0.1:${port}`, address = "127.0.0.1") => new Promise(resolve => {
    const request = http.request({ host: address, port, path: asked, headers: { host: header }, timeout: 3000 }, response => {
        response.resume();
        resolve(response.statusCode);
    });
    request.on("error", () => resolve(0));
    request.on("timeout", () => request.destroy());
    request.end();
});

try {
    fs.writeFileSync(path.join(outside, "secret.txt"), "not for the page\n");
    fs.symlinkSync(path.join(outside, "secret.txt"), added[0], "file");
    fs.symlinkSync(outside, added[1], "junction");
    fs.symlinkSync(path.join(open, "tips.json"), added[2], "file");

    let { port, said } = await serve();
    check("the app's files are served", await get(port, "/") === 200 && await get(port, "/tips.json") === 200);
    const others = Object.values(os.networkInterfaces()).flat().filter(i => i.family === "IPv4" && !i.internal).map(i => i.address);
    for (const address of others)
        check("by default only this machine is answered, not its address in the network", await get(port, "/", `${address}:${port}`, address) === 0);
    if (!others.length) console.log("no network here: listening on this machine only is not checked");
    check("localhost is this server's name", await get(port, "/", `localhost:${port}`) === 200);
    for (const header of [`evil.example:${port}`, "evil.example", `127.0.0.1.evil.example:${port}`, "127.0.0.1:1"])
        check(`Host ${header} is refused`, await get(port, "/", header) === 403);
    for (const asked of ["/../package.json", "/%2e%2e/package.json", "/%2e%2e%2fpackage.json", "/..%5cpackage.json", "/src/todo.ss"])
        check(`${asked} is not served`, await get(port, asked) === 404);
    check("a bad address does not end the server", await get(port, "/%") === 400 && await get(port, "/") === 200);
    check("a link out of public/ is left out", await get(port, "/linked-out") === 404 && await get(port, "/linked-dir/secret.txt") === 404);
    check("and is said", said.includes("leads out of public/"));
    check("a link within public/ is served", await get(port, "/linked-in") === 200);
    await stop();

    // preview: the same server over what build wrote
    const built = spawnSync(process.execPath, [web, "build", project, "-o", path.join(outside, "dist"), "--runtime", runtime, "--std", std]);
    check("build for preview", built.status === 0);
    fs.symlinkSync(path.join(outside, "secret.txt"), path.join(outside, "dist", "linked"), "file");
    ({ port } = await start("preview", project, "-o", path.join(outside, "dist"), "--port", "8542"));
    check("preview serves dist", await get(port, "/") === 200 && await get(port, "/tips.json") === 200);
    check("preview refuses other names", await get(port, "/", `evil.example:${port}`) === 403);
    check("preview serves no link and nothing outside", await get(port, "/linked") === 404 && await get(port, "/%2e%2e%2fsecret.txt") === 404);
    await stop();

    ({ port } = await serve("--host", "0.0.0.0"));
    for (const address of others)
        check("--host 0.0.0.0 answers the network", await get(port, "/", `${address}:${port}`, address) === 200);
    check("--host 0.0.0.0 still refuses other names", await get(port, "/", `evil.example:${port}`) === 403);
    await stop();
} catch (e) {
    check(e.message, false);
} finally {
    child?.kill("SIGKILL");
    for (const file of added) fs.rmSync(file, { force: true, recursive: false });
    fs.rmSync(outside, { recursive: true, force: true });
}
process.exit(failed ? 1 : 0);
