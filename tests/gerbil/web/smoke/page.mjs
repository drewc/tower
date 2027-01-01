// page.mjs package folder APP DIST: the page of the tutorial's app for test-web.mjs, as `web.mjs build' lays it out, without a Gerbil that runs: link()
// of the package on the Scheme that is ready (folder, as for smoke.mjs), with the index.html, src/shell.js and public/tips.json of APP, Gerbil's
// src/tutorial/webapp.
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";

const [pkg, folder, app, dist] = process.argv.slice(2);
const { link } = await import(pathToFileURL(path.resolve(pkg, "index.js")).href);
const scheme = file => fs.existsSync(file) ? fs.readFileSync(file, "utf8") : null;
const library = id => id.startsWith("std/") ? scheme(path.join(folder, id + ".scm"))
    : id.startsWith("gerbil/runtime/") ? scheme(path.join(folder, "runtime", id.slice("gerbil/runtime/".length) + ".scm")) : null;
const modules = {};
for (const name of fs.readdirSync(path.join(folder, "modules"))) modules[name.slice(0, -".scm".length)] = scheme(path.join(folder, "modules", name));
const result = await link({ modules, entries: ["element", "counter", "todo", "sync"], library });
if (result.errors.length) { console.log(result.errors); process.exit(1); }
fs.mkdirSync(path.join(dist, "src"), { recursive: true });
for (const f of result.files) fs.writeFileSync(path.join(dist, f.fileName), f.source);
const script = result.files.find(f => f.kind === "js").fileName;
fs.writeFileSync(path.join(dist, "main.js"), `import "./src/shell.js";
import * as js from "./${script}";
await tower(new URL("./${result.preload[0]}", import.meta.url).href, { js, imports: {} });
`);
const page = fs.readFileSync(path.join(app, "index.html"), "utf8"), tag = /<script type="module" src="[^"]*"><\/script>/;
if (!tag.test(page)) throw new Error("the page has no module script");
fs.writeFileSync(path.join(dist, "index.html"), page.replace(tag, '<script src="./tower.js"></script><script type="module" src="./main.js"></script>'));
for (const [from, to] of [["src/shell.js", "src/shell.js"], ["public/tips.json", "tips.json"]]) fs.copyFileSync(path.join(app, from), path.join(dist, to));
fs.copyFileSync(path.join(pkg, "dist/tower.js"), path.join(dist, "tower.js"));
process.exit(0);
