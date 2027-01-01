// hunt-page.js loader.js program.wasm argument...   For hunt.py: as page.js, on a network that is slow and out of order. Each fetch takes 0 to
// $HUNT_DELAY ms, as $HUNT_SEED says, and the first $HUNT_FAIL fetches of files of the program (not the program) fail.
const fs = require("node:fs"), vm = require("node:vm"), { pathToFileURL } = require("node:url");
const [loader, program, ...args] = process.argv.slice(2);
let state = Number(process.env.HUNT_SEED || 1) >>> 0 || 1;
const random = () => { state ^= state << 13; state >>>= 0; state ^= state >>> 17; state ^= state << 5; state >>>= 0; return state / 4294967296; };
let failures = Number(process.env.HUNT_FAIL || 0);
const delay = Number(process.env.HUNT_DELAY || 0);
const fetch = path => new Promise(done => setTimeout(done, random() * delay)).then(() => failures-- > 0 ? Promise.reject(new Error("the connection is lost"))
    : fs.promises.readFile(path).then(b => ({ ok: true, arrayBuffer: () => b }), () => ({ ok: false, status: 404, statusText: "Not Found" })));
const page = vm.createContext({ document: {}, console, setTimeout, clearTimeout, performance, TextEncoder, TextDecoder, WebAssembly, URL, fetch, gc: globalThis.gc });
vm.runInContext(fs.readFileSync(loader, "utf8"), page);
globalThis.towerObjects = () => page.towerObjects();
const stem = program.replace(/\.wasm$/, ""), bodies = stem + ".js";
(fs.existsSync(bodies) ? import(pathToFileURL(bodies).href) : Promise.resolve())
    .then(js => page.tower(new WebAssembly.Module(fs.readFileSync(program)), { args, js, stem, cold: stem + ".cold.wasm", debug: stem + ".debug", write: (fd, bytes) => fs.writeSync(fd, bytes) }))
    .then(done => { process.exitCode = done.status; }, e => { console.error(String(e)); process.exitCode = 70; });
