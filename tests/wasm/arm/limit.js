// limit.js: from how many parameters on does a return_call crash an engine? node limit.js            tries the shapes and prints the first that fails
//                                                                          node limit.js case c n t   one case: caller with c, callee with n parameters of type t
// A module: caller(i32 i32, then c of t) does return_call callee(i32 i32, then n of t); callee returns its first i32.
const TYPES = { i64: 0x7e, i32: 0x7f, f64: 0x7c };
function build(c, n, t) {
    const uint = x => { const o = []; do { let b = x & 127; x >>>= 7; if (x) b |= 128; o.push(b); } while (x); return o; };
    const vector = l => [...uint(l.length), ...l.flat()];
    const section = (id, body) => [id, ...uint(body.length), ...body];
    const type = k => [0x60, ...vector([0x7f, 0x7f, ...Array(k).fill(TYPES[t])].map(x => [x])), 1, 0x7f];
    const zero = t === "i64" ? [0x42, 0] : t === "i32" ? [0x41, 0] : [0x44, 0, 0, 0, 0, 0, 0, 0, 0];
    const body = code => { const b = [0, ...code, 0x0b]; return [...uint(b.length), ...b]; };
    const zeros = k => Array(k).fill(zero).flat();
    return new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0,
        ...section(1, vector([type(n), type(c), [0x60, 0, 1, 0x7f]])),
        ...section(3, vector([[0], [1], [2]])),
        ...section(7, vector([[1, 0x66, 0, 2]])),
        ...section(10, vector([
            body([0x20, 0]),                                                   // callee
            body([0x20, 0, 0x20, 1, ...zeros(n), 0x12, 0]),                    // caller: return_call callee
            body([0x41, 7, 0x41, 0, ...zeros(c), 0x10, 1])]))]);               // f
}
async function one(c, n, t) {
    const { instance } = await WebAssembly.instantiate(build(c, n, t));
    let r = 0;
    for (let i = 0; i < 3; i++) r = instance.exports.f();
    if (r !== 7) throw new Error("wrong result " + r);
}
if (typeof module === "object") {
    module.exports = { build, one };
    if (require.main === module) {
        const [mode, c, n, t] = process.argv.slice(2);
        if (mode === "case") one(+c, +n, t);
        else {
            const { spawnSync } = require("child_process");
            const works = (c, n, t) => spawnSync(process.execPath, [__filename, "case", c, n, t], { stdio: "ignore", timeout: 60000 }).status === 0;
            console.log(process.version, "V8", process.versions.v8, process.arch, process.platform);
            for (const t of ["i64", "i32", "f64"]) for (const c of [0, 8, 16, 32, 64, 128]) {
                let first = null;
                for (let n = 0; n <= 1000 && first === null; n += n < 100 ? 1 : 25) if (!works(c, n, t)) first = n;
                console.log(`${t} caller ${c}: ` + (first === null ? "all callees to 600 work" : `fails from ${first} parameters of the callee (besides two i32)`));
                if (first !== null) {                           // and above it: does it stay broken?
                    const some = [first + 1, first + 8, first + 33, 600, 1000].map(n => `${n}:${works(c, n, t) ? "ok" : "crash"}`);
                    console.log("    " + some.join(" "));
                }
            }
        }
    }
}
