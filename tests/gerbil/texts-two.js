// texts-two.js loader.js program.wasm: the program twice at once in one engine, each as a page runs it, so that each leaves while its threads wait and the
// other runs in between. The loader is evaluated once, as in a page.
const fs = require("node:fs"), vm = require("node:vm"), { pathToFileURL } = require("node:url");
const [loader, program] = process.argv.slice(2);
const page = vm.createContext({ document: {}, console, setTimeout, clearTimeout, performance, TextEncoder, TextDecoder, WebAssembly });
vm.runInContext(fs.readFileSync(loader, "utf8"), page);
// The bodies are imported here, and find the program by a global of the page: in a real page both are one.
Object.defineProperty(globalThis, "tower$text", { get: () => page.tower$text });
import(pathToFileURL(program.replace(/\.wasm$/, "") + ".js").href).then(async js => {
    const module = new WebAssembly.Module(fs.readFileSync(program));
    const run = name => {
        let out = "";
        return page.tower(module, { args: [name], js, write: (fd, bytes) => { out += Buffer.from(bytes).toString(); } }).then(done => out + "status " + done.status);
    };
    for (const out of await Promise.all([run("one"), run("two")])) console.log(out);
}).catch(e => { console.error(String(e)); process.exitCode = 70; });
