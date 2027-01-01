// node variants.js program.js 61|53: rewrite functions in the runtime of a script of --js, to see what a representation costs.
//   61: fixnums of 61 bits as now, but bit operations without BigInt where the values are numbers (the hash stays: V8 does
//       its BigInt.asIntN arithmetic in machine words)
//   53: fixnums of 53 bits: never a BigInt
"use strict";
const fs = require("fs");
const [file, variant] = process.argv.slice(2);
let text = fs.readFileSync(file, "latin1");
const replace = (name, code) => {      // the statement "const name = ...;": up to the ; that is outside of all braces
  let i = text.indexOf("\nconst " + name + " = "), depth = 0;
  if (i < 0) throw new Error("no " + name);
  const start = ++i;
  for (; depth || text[i] !== ";"; i++) if (text[i] === "{" || text[i] === "(") depth++; else if (text[i] === "}" || text[i] === ")") depth--;
  text = text.slice(0, start) + code + text.slice(i + 1);
};
// Bit operations on numbers that are exact, in two halves of 32 bits. A result can be -2^53, which has to be a BigInt for 61.
const bit = (name, op, long, wide) => replace(name,
  `const ${name} = (a, b) => { if (typeof a === "number" && typeof b === "number") { if ((a | 0) === a && (b | 0) === b) return a ${op} b;
  const r = (Math.floor(a / 4294967296) ${op} Math.floor(b / 4294967296)) * 4294967296 + ((a ${op} b) >>> 0);
  return ${wide ? "r >= -$MAX ? r : BigInt(r)" : "r"}; } $two("${long}", a, b); return ${wide ? `$norm($big(a) ${op} $big(b))` : "0"}; };`);
for (const [name, op, long] of [["$and", "&", "bitwise-and"], ["$ior", "|", "bitwise-or"], ["$xor", "^", "bitwise-xor"]]) bit(name, op, long, variant === "61");
if (variant === "61") {
  // a * 2^n is exact as a double, so a BigInt is made from it without a shift of BigInts.
  replace("$shl", `const $shl = (a, n) => { $count("shift-left", a, n);
  if (typeof a === "number") { const r = a * $pow2[n]; if (r <= $MAX && r >= -$MAX) return r; if (r < 1152921504606846976 && r >= -1152921504606846976) return BigInt(r); }
  return $norm(BigInt.asIntN(61, $big(a) << BigInt(n))); };`);
} else {
  replace("$isfix", `const $isfix = a => typeof a === "number";`);
  replace("$shl", `const $shl = (a, n) => { $count("shift-left", a, n); let r = a * $pow2[n];
  if (r <= $MAX && r >= -$MAX) return r;
  r %= 18014398509481984 / 2; return r >= 4503599627370496 ? r - 9007199254740992 : r < -4503599627370496 ? r + 9007199254740992 : r; };`);
  // A hash of 52 bits from two of 32: another function, so tables have another order.
  replace("$hashbytes", `const $hashbytes = b => {
  let h = 5381, g = 52711;
  for (let i = 0; i < b.length; i++) { h = Math.imul(h ^ b[i], 0x9E3779B1); g = Math.imul(g ^ b[i], 0x5F356495); }
  return ((h ^ (h >>> 15)) >>> 12) * 4294967296 + ((g ^ (g >>> 16)) >>> 0);
};`);
}
process.stdout.write(Buffer.from(text, "latin1"));
