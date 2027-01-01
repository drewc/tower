// Windows names for gxc as WebAssembly. Gerbil and Gambit in it know only names that start with "/", and split GERBIL_LOADPATH at ":", so
// D:\a\lib would be three wrong names. In the compiler it is /@D/a/lib; the files of its process are given that name back, D:\a\lib.
// Elsewhere all this changes nothing. lib: path, or path.win32 in a test.
"use strict";
const nodePath = require("node:path");
const INSIDE = /^\/@([A-Za-z])(?=\/|$)/;

// what the compiler is told of the file p
function inside(p, lib = nodePath) {
    if (lib.sep === "/") return p;
    return lib.resolve(p).replace(/^([A-Za-z]):[\\/]*/, "/@$1/").replaceAll("\\", "/").replace(/(?<=^\/@[A-Za-z])\/$/, "");
}
// the file that the compiler's name p means
function outside(p, lib = nodePath) {
    if (lib.sep === "/" || !INSIDE.test(p)) return p;
    return lib.normalize(p.replace(INSIDE, "$1:").replace(/^([A-Za-z]:)$/, "$1/"));
}
// a message of the compiler, with the names as the user knows them
const message = (text, lib = nodePath) => lib.sep === "/" ? text : text.replace(/\/@([A-Za-z])(?=\/)/g, "$1:");

// A drive of Windows with short names gives device~0~types.scm the second name DEVICE~1.SCM, and device~1.scm, the next section of std/os/device,
// then means that file: writing the one takes the other away, with no error. So before a file of that form is made, deleted or renamed onto: if its
// name is only the second one of another, that other is put aside while we take the name, and gets a new second name when it comes back.
function ownName(fs, file, lib = nodePath) {
    const base = lib.basename(file);
    if (!/^[^.~]{1,6}~\d\.[^.]{1,3}$/.test(base) || !fs.existsSync(file)) return;
    if (fs.readdirSync(lib.dirname(file)).some(n => n.toLowerCase() === base.toLowerCase())) return;
    const owner = fs.realpathSync.native(file), aside = lib.join(lib.dirname(owner), `aside.${process.pid}`);
    fs.renameSync(owner, aside);
    try { fs.writeFileSync(file, ""); } finally { fs.renameSync(aside, owner); }
}
// openSync's flags that make or empty a file
const writes = (flags, c) => typeof flags === "number" ? (flags & (c.O_CREAT | c.O_TRUNC)) !== 0 : /[wa]/.test(flags ?? "r");
function keepNames(fs, lib) {
    const plain = { ...fs }, own = file => typeof file === "string" && ownName(plain, file, lib);
    const { openSync, unlinkSync, renameSync } = plain;
    fs.openSync = (file, flags, ...rest) => { if (writes(flags, fs.constants)) own(file); return openSync(file, flags, ...rest); };
    fs.unlinkSync = file => { own(file); return unlinkSync(file); };
    fs.renameSync = (from, to) => { own(to); return renameSync(from, to); };
    return fs;
}

// every function of fs, and of fs.promises, takes the compiler's names. What gives a file's true name gives the compiler's, but only when it
// was asked with one: node asks with the names of Windows, to find its own modules, and must get those.
function mapFs(fs, lib) {
    const gives = /^(realpath|readlink|native)/;
    const wrap = (f, name) => {
        const wrapped = function (...args) {
            let ours = false;
            const result = f.apply(this, args.map(a => typeof a === "string" && INSIDE.test(a) ? (ours = true, outside(a, lib)) : a));
            return ours && gives.test(name) && typeof result === "string" ? inside(result, lib) : result;
        };
        for (const key of Object.keys(f)) wrapped[key] = typeof f[key] === "function" ? wrap(f[key], key) : f[key];
        return wrapped;
    };
    for (const object of [fs, fs.promises])
        for (const key of Object.keys(object || {}))
            if (typeof object[key] === "function" && /^[a-z]/.test(key)) object[key] = wrap(object[key], key);
    return fs;
}

module.exports = { inside, outside, message, mapFs, ownName, keepNames };

// as --require of the compiler's process
if (process.platform === "win32" && process.env.TOWER_GXC_PATHS) {
    mapFs(keepNames(require("node:fs"), nodePath), nodePath);
    require("node:module").syncBuiltinESMExports();
}
