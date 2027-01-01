// test-gxc-paths.mjs: the names that gxc as WebAssembly is given on Windows (gxc-paths.cjs), tried with path.win32 on any system.
import assert from "node:assert/strict";
import path from "node:path";
import paths from "./gxc-paths.cjs";

const win = path.win32, names = ["D:\\a\\tower\\project\\std\\js.ss", "C:\\Users\\x y\\AppData\\Local\\Temp\\order.1\\src\\base.ss", "D:\\"];
for (const name of names) {
    const told = paths.inside(name, win);
    assert.ok(told.startsWith("/@") && !told.includes(":") && !told.includes("\\"), told);
    assert.equal(paths.outside(told, win), name);
}
assert.equal(paths.inside("d:/a/lib", win), "/@d/a/lib");
// the load path, as Gerbil splits it
const load = names.slice(0, 2).map(n => paths.inside(n, win)).join(":");
assert.deepEqual(load.split(":").map(n => paths.outside(n, win)), names.slice(0, 2));
// what the compiler makes of those names is a file's name, too
assert.equal(paths.outside(paths.inside("D:\\a\\lib", win) + "/gerbil/core.ssi", win), "D:\\a\\lib\\gerbil\\core.ssi");
assert.equal(paths.message("/@D/a/x.ss:3: bad", win), "D:/a/x.ss:3: bad");
// the files of the compiler's process
const asked = [], fs = { statSync: (...a) => asked.push(a), renameSync: (...a) => asked.push(a), realpathSync: Object.assign(p => p, { native: p => p }), promises: { readFile: p => asked.push([p]) } };
paths.mapFs(fs, win);
fs.statSync("/@D/a/b", { bigint: false });
fs.renameSync("/@D/a", "/@C/b");
fs.promises.readFile("/@D/c");
assert.deepEqual(asked, [["D:\\a\\b", { bigint: false }], ["D:\\a", "C:\\b"], ["D:\\c"]]);
assert.equal(fs.realpathSync("/@D/a/b"), "/@D/a/b");
assert.equal(fs.realpathSync.native("/@D/a/b"), "/@D/a/b");
// node's own calls, with the names of Windows, get those back: else it looks for D:\\@D\\a\\snapshot.mjs
for (const f of [fs.realpathSync, fs.realpathSync.native]) assert.equal(f("D:\\a\\gxc\\snapshot.mjs"), "D:\\a\\gxc\\snapshot.mjs");
// a name that is only the short one of another file: that file is put aside while the name is taken
const done = [], disk = { existsSync: () => true, readdirSync: () => ["device~0~types.scm"], realpathSync: { native: () => "C:\\o\\device~0~types.scm" },
    renameSync: (a, b) => done.push(["rename", win.basename(a), win.basename(b)]), writeFileSync: f => done.push(["write", win.basename(f)]) };
paths.ownName(disk, "C:\\o\\device~1.scm", win);
assert.deepEqual(done, [["rename", "device~0~types.scm", `aside.${process.pid}`], ["write", "device~1.scm"], ["rename", `aside.${process.pid}`, "device~0~types.scm"]]);
done.length = 0;
for (const name of ["C:\\o\\device~0~types.scm", "C:\\o\\device.scm", "C:\\o\\DEVICE~0~TYPES.SCM"]) paths.ownName(disk, name, win);
paths.ownName({ ...disk, readdirSync: () => ["Device~1.scm"] }, "C:\\o\\device~1.scm", win);
assert.deepEqual(done, []);
// nothing of this where names are as the compiler knows them
for (const f of [paths.inside, paths.outside, paths.message]) assert.equal(f("/home/x:y/@D/a", path.posix), "/home/x:y/@D/a");
console.log("ok: Windows names for gxc");
