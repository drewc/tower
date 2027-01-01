// test-gxc-order.mjs DIR: what gxc as WebAssembly (the image in DIR) makes of a module does not depend on what its one process compiled before. The
// same modules are compiled in one process in two orders, and each in a process of its own; every file that gxc wrote must be the same, byte for byte.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createGxc } from "./gxc.mjs";

const dir = path.resolve(process.argv[2]), root = fs.mkdtempSync(path.join(os.tmpdir(), "order.")), source = path.join(root, "src");
fs.mkdirSync(source);
// what one module's compile could leave for the next: classes and interfaces, methods on a class of the runtime, macros, procedures whose types
// and effects are inferred, and std modules with the same
const sources = {
    "base": `(export #t)\n(defclass Point (x y) transparent: #t)\n(defrules twice () ((_ e) (let (v e) (+ v v))))\n(def (norm p) (+ (Point-x p) (Point-y p)))\n`,
    "methods": `(import "base")\n(export #t)\n(defmethod {describe Point} (lambda (self) (number->string (norm self))))\n(defmethod {describe :string} (lambda (self) self))\n(def (show x) {describe x})\n`,
    "shapes": `(import "base")\n(export #t)\n(defclass (Circle Point) (r))\n(interface Shape (area) => :number)\n(defmethod {area Circle} (lambda (self) (* 3 (Circle-r self) (Circle-r self))))\n(def (total (shapes : :list)) (foldl (lambda (s sum) (+ sum (Shape-area s))) 0 shapes))\n`,
    "loop": `(import "base")\n(export #t)\n(def (sum n) (let lp ((i 0) (s 0)) (if (< i n) (lp (+ i 1) (+ s (twice i))) s)))\n(def (apply-all fs x) (map (lambda (f) (f x)) fs))\n`,
    "json": `(import :std/encoding/json)\n(export #t)\n(def (round-trip s) (json->string (string->json s)))\n`,
};
for (const [name, text] of Object.entries(sources)) fs.writeFileSync(path.join(source, name + ".ss"), text);
const names = Object.keys(sources);
// every file in a folder, by its path in it
const files = at => !fs.existsSync(at) ? [] : fs.readdirSync(at, { recursive: true }).filter(n => fs.statSync(path.join(at, n)).isFile()).sort();
async function run(label, order) {
    const cache = path.join(root, label), gxc = createGxc({ dir, std: path.join(dir, "std"), cache });
    for (const name of order) await gxc.compile(path.join(source, name + ".ss"));
    gxc.close();
    return path.join(cache, "out");
}
let status = 0;
try {
    const forth = await run("forth", names), back = await run("back", [...names].reverse()), alone = [];
    for (const name of names) alone.push(await run("alone-" + name, [name]));
    const differ = (a, b, what, all) => {
        for (const file of all)
            if (!fs.existsSync(path.join(b, file)) || !fs.readFileSync(path.join(a, file)).equals(fs.readFileSync(path.join(b, file)))) {
                console.log(`FAILED: ${what}: ${file} differs`);
                status = 1;
            }
    };
    if (files(forth).join() !== files(back).join()) { console.log("FAILED: the two orders wrote other files"); status = 1; }
    differ(forth, back, "forth and back", files(forth));
    for (const [i, at] of alone.entries()) differ(at, forth, `${names[i]} alone and after others`, files(at));
    if (!status) console.log(`ok: ${files(forth).length} files are the same in two orders and alone`);
} catch (e) { console.log("FAILED: " + e.message.slice(0, 2000)); status = 1; }
if (!process.env.KEEP) fs.rmSync(root, { recursive: true, force: true, maxRetries: 10 });
else console.log(root);
process.exit(status);
