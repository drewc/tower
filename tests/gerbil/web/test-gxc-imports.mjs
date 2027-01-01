// test-gxc-imports.mjs DIR: gxc as WebAssembly (the image in DIR) compiles a module that imports several that are not compiled yet, two of which
// import the same one: each is compiled after what it imports, and every request gets its own reply. It hung, or took one reply for another.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createGxc } from "./gxc.mjs";

const dir = path.resolve(process.argv[2]), work = fs.mkdtempSync(path.join(os.tmpdir(), "imports."));
const module = (name, imports, body) => fs.writeFileSync(path.join(work, name + ".ss"),
    `(import ${imports.map(i => `"${i}"`).join(" ")})\n(export ${name})\n(def (${name}) ${body})\n`);
module("low", [], "1");
module("left", ["low"], "(+ (low) 1)");
module("right", ["low"], "(+ (low) 2)");
module("other", ["left"], "(left)");
module("top", ["left", "right", "other"], "(+ (left) (right) (other))");
const gxc = createGxc({ dir, std: path.join(dir, "std"), cache: path.join(work, "cache") });
const late = setTimeout(() => { console.log("FAILED: no answer in 600 s"); process.exit(1); }, 600000);
let status = 0;
try {
    const made = await gxc.compile(path.join(work, "top.ss"));
    const names = made.dependencies.map(f => path.basename(f, ".ss")).sort().join(" ");
    if (names !== "left low other right") throw new Error("it compiled " + names);
    if (!Object.keys(made.scheme).length) throw new Error("no Scheme of top");
    console.log("ok: a module of several imports");
} catch (e) { console.log("FAILED: " + e.message); status = 1; }
clearTimeout(late);
gxc.close();
fs.rmSync(work, { recursive: true, force: true, maxRetries: 10 });
process.exit(status);
