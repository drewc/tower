// smoke.mjs package folder OUT [expected.sha256]: link() of the package on the tutorial app, from Scheme that is ready: folder/modules, and as the
// library folder/std and folder/runtime. No Gerbil and no native tool. Prints the sha256 of each file that it makes, writes them to OUT/sha256, and
// fails if they are not those of expected.sha256: the same input gives the same bytes on every system and engine.
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { pathToFileURL } from "node:url";

const [pkg, folder, out, expected] = process.argv.slice(2);
const { link } = await import(pathToFileURL(path.resolve(pkg, "index.js")).href);
const scheme = file => fs.existsSync(file) ? fs.readFileSync(file, "utf8") : null;
const library = id => id.startsWith("std/") ? scheme(path.join(folder, id + ".scm"))
    : id.startsWith("gerbil/runtime/") ? scheme(path.join(folder, "runtime", id.slice("gerbil/runtime/".length) + ".scm")) : null;
const modules = {};
for (const name of fs.readdirSync(path.join(folder, "modules"))) modules[name.slice(0, -".scm".length)] = scheme(path.join(folder, "modules", name));
const start = performance.now();
const result = await link({ modules, entries: ["element", "counter", "todo", "sync"], library });
console.log(`link: ${((performance.now() - start) / 1000).toFixed(1)} s, ${process.platform}, ${process.versions.bun ? "bun " + process.versions.bun : "node " + process.version}`);
if (result.errors.length) { console.log(result.errors); process.exit(1); }
fs.mkdirSync(out, { recursive: true });
const sums = result.files.map(f => {
    fs.writeFileSync(path.join(out, f.fileName), f.source);
    return `${crypto.createHash("sha256").update(f.source).digest("hex")}  ${f.fileName}  ${f.source.length}`;
}).join("\n") + "\n";
process.stdout.write(sums);
fs.writeFileSync(path.join(out, "sha256"), sums);
if (expected && fs.readFileSync(expected, "utf8") !== sums) { console.log("FAILED: not the bytes that Linux made"); process.exit(1); }
process.exit(0);
