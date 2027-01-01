// node parameters.js file.wasm...: no function that the file defines has more than 26 parameters (wasm-max-parameters, src/wasm.scm): V8 12.4 on
// arm64 ends the process on a tail call of one that has many more than its caller. Says the most, and fails above 26.
const fs = require("fs");
let worst = 0;
for (const file of process.argv.slice(2)) {
    const b = fs.readFileSync(file);
    let i = 8;
    const u = () => { let r = 0, s = 0, c; do { c = b[i++]; r += (c & 127) * 2 ** s; s += 7; } while (c & 128); return r; };
    const name = () => { const n = u(); i += n; };
    let types = [], defined = [], imported = [];
    while (i < b.length) {
        const id = b[i++], size = u(), end = i + size;
        if (id === 1) for (let n = u(); n; n--) { i++; const p = u(); i += p; const r = u(); i += r; types.push(p); }
        if (id === 2) for (let n = u(); n; n--) {
            name(); name();
            const kind = b[i++];
            if (kind === 0) imported.push(u());
            else if (kind === 3) i += 2;
            else { if (kind === 1) i++; const flags = b[i++]; u(); if (flags & 1) u(); }
        }
        if (id === 3) for (let n = u(); n; n--) defined.push(u());
        i = end;
    }
    for (const t of defined) worst = Math.max(worst, types[t]);
}
console.log("most parameters: " + worst);
process.exit(worst > 26 ? 1 : 0);
