// test.mjs GERBIL work DIST: the tutorial's web app, from the Scheme that gxc made (work, as ../../webapp/build.sh fills it) through link(), written to
// DIST under names without the digest, where ../../webapp/page.py finds it. Says the time and the peak memory of link().
import fs from "node:fs";
import path from "node:path";
import { link } from "./index.js";

const [gerbil, work, dist] = process.argv.slice(2);
const modules = {};
const add = prefix => {
    for (const e of fs.readdirSync(path.join(work, "out", prefix), { withFileTypes: true }))
        if (e.isDirectory()) add(prefix + e.name + "/");
        else if (e.name.endsWith(".scm")) modules[prefix + e.name.slice(0, -4)] = fs.readFileSync(path.join(work, "out", prefix, e.name), "utf8");
};
add("");
const library = id => {
    const file = id.startsWith("gerbil/runtime/") ? path.join(gerbil, "src/bootstrap", id + ".scm") : path.join(work, "std/lib", id + ".scm");
    return fs.existsSync(file) ? fs.readFileSync(file, "utf8") : null;
};
const start = performance.now();
const result = await link({ modules, entries: ["element", "counter", "todo", "sync"], library });
const seconds = (performance.now() - start) / 1000;
for (const w of result.warnings) console.log("warning:", w.module, w.message);
if (result.errors.length) { console.log(result.errors); process.exit(1); }
fs.mkdirSync(dist, { recursive: true });
for (const f of result.files) fs.writeFileSync(path.join(dist, f.fileName.replace(/^app\.[0-9a-f]+/, "app")), f.source);
fs.copyFileSync(path.join(gerbil, "src/tutorial/webapp/public/tips.json"), path.join(dist, "tips.json"));
for (const f of result.files) console.log(f.kind, f.fileName, f.source.length);
console.log(`link: ${seconds.toFixed(1)} s, peak ${Math.round(process.resourceUsage().maxRSS / 1024)} MB`);
process.exit(0);
