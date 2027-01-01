// js-import-names.js tower.js program.wasm: the program as a page runs it, with the option `imports' for one of its names, which is then taken instead.
const fs = require("node:fs"), vm = require("node:vm"), { pathToFileURL } = require("node:url");
const [loader, program] = process.argv.slice(2);
const page = vm.createContext({ document: {}, console, setTimeout, clearTimeout, performance, TextEncoder, TextDecoder, WebAssembly });
vm.runInContext(fs.readFileSync(loader, "utf8"), page);
Object.defineProperty(globalThis, "tower$text", { get: () => page.tower$text });
import(pathToFileURL(program.replace(/\.wasm$/, "") + ".js").href).then(async js => {
    let out = "";
    await page.tower(new WebAssembly.Module(fs.readFileSync(program)),
        { js, imports: { "app/main": { "tower-test-bare": { word: "given" } } }, write: (fd, bytes) => { out += Buffer.from(bytes).toString(); } });
    process.stdout.write(out);
}).catch(e => { console.error(String(e)); process.exitCode = 70; });
