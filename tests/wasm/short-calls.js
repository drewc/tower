// short-calls.js file.wasm ...: fails if the code of one has a number written longer than it need be, as a call's was before it was patched:
// 0x80 0x80 0x80 0x00 is three bytes too long.
const fs = require("fs");
for (const file of process.argv.slice(2)) {
    const b = fs.readFileSync(file);
    let i = 8, found = 0;
    const leb = () => { let n = 0, s = 0, c; do { c = b[i++]; n += (c & 127) * 2 ** s; s += 7; } while (c & 128); return n; };
    while (i < b.length) {
        const kind = b[i++], size = leb();
        if (kind === 10) found += b.subarray(i, i + size).includes(Buffer.from([0x80, 0x80, 0x80, 0x00])) ? 1 : 0;
        i += size;
    }
    if (found) { console.error(file + ": a number of five bytes where fewer would do"); process.exit(1); }
}
