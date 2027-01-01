// The runtime of the JavaScript back end (src/backend-js.scm, runtime/js/AGENTS.md). The compiler copies this file, without
// the lines that are only a comment, in front of the code that it generates. Keep comments on lines of their own.
//
// A Scheme procedure is a function without parameters that returns the next one to run. Its arguments are in a0..a7 and in
// X from 8 on; a value that is returned, in $v. $S is the stack: what a call has saved, then the function to return to.
//
// The compiler writes this file and the program inside a function, $program($given), so that a page can run it more than once.
// It runs as it is in node and Deno: node prog.js argument ...    deno run -A prog.js argument ...
// In a page or a worker, <script src="prog.js"> only defines a function, as runtime/wasm/tower.js does:
//
//     const { status, files } = await tower({ args: ["argument"], write: (fd, bytes) => ... })
//
// All can be left out: args; input: a string or bytes, the standard input; write: gets what the program writes to its standard
// output, 1, and error output, 2, by default lines for the console; files: a Map or an object, from absolute paths to strings or
// bytes, all that the program finds; directory: the current one, "/". What it has written is in the Map `files' of the result.
// The page waits while the program computes: a long one belongs in a worker.
"use strict";
// What is outside the language is the host's: args, fs (what we use of node:fs), path(bytes), terminal(fd), exit(status), and
// in a page done(), when main has returned.
if (!$given && !(typeof process === "object" && (typeof require === "function" || !!process.getBuiltinModule))) {
  globalThis.tower = (options = {}) => new Promise((ended, failed) => {
    try { $program($pageHost(options, ended)); } catch (e) { failed(e); }
  });
  return;
}
// In a module, as Deno takes a script to be, there is no require.
function $nodeHost() {
  const load = typeof require === "function" ? require : name => process.getBuiltinModule(name);
  const { Buffer } = load("buffer");
  return {
    args: process.argv.slice(2), fs: load("fs"), path: b => Buffer.from(b),
    terminal: fd => load("tty").isatty(fd), exit: status => process.exit(status), done: () => {},
  };
}
// Files are in memory: each is { data, size }, and data may be longer. An exit is thrown, to leave the program.
function $pageHost(options, ended) {
  const encoder = new TextEncoder(), decoder = new TextDecoder();
  const encode = x => typeof x === "string" ? encoder.encode(x) : new Uint8Array(x);
  const failure = code => Object.assign(new Error(code), { code });
  const whole = path => "/" + path.split("/").reduce((l, x) => { if (x === "..") l.pop(); else if (x && x !== ".") l.push(x); return l; }, []).join("/");
  const above = path => path.slice(0, path.lastIndexOf("/")) || "/";
  const files = new Map(), directories = new Set(["/"]), open = new Map();
  const parents = path => { for (let d = path; !directories.has(d); d = above(d)) directories.add(d); };
  for (const [path, x] of options.files instanceof Map ? options.files : Object.entries(options.files || {})) {
    const p = whole(path), data = encode(x);
    files.set(p, { data, size: data.length });
    parents(above(p));
  }
  const directory = whole(options.directory || "/");
  parents(directory);
  const input = encode(options.input || "");
  let taken = 0;
  // Without write, whole lines go to the console.
  const lines = { 1: [], 2: [] };
  const print = fd => { (fd === 2 ? console.error : console.log)(decoder.decode(new Uint8Array(lines[fd]))); lines[fd] = []; };
  const write = options.write || ((fd, bytes) => { for (const b of bytes) if (b === 10) print(fd); else lines[fd].push(b); });
  const give = (bytes, at, n, from, size) => {
    const part = from.subarray(at, Math.min(size, at + n));
    bytes.set(part);
    return part.length;
  };
  const opened = fd => { const f = open.get(fd); if (!f) throw failure("EBADF"); return f; };
  let next = 2;
  const fs = {
    openSync(name, flags) {
      const text = decoder.decode(name), p = whole(text.startsWith("/") ? text : directory + "/" + text);
      let file = files.get(p);
      if (directories.has(p)) { if (flags !== "r") throw failure("EISDIR"); }
      else if (!file) {
        if (flags === "r" || !text || !directories.has(above(p))) throw failure("ENOENT");
        files.set(p, file = { data: new Uint8Array(0), size: 0 });
      } else if (flags === "w") { file.data = new Uint8Array(0); file.size = 0; }
      open.set(++next, { file, at: 0, append: flags === "a", writable: flags !== "r" });
      return next;
    },
    readSync(fd, bytes, start, n) {
      const into = bytes.subarray(start, start + n);
      if (fd === 0) { const got = give(into, taken, n, input, input.length); taken += got; return got; }
      const f = opened(fd);
      if (!f.file) throw failure("EISDIR");
      const got = give(into, f.at, n, f.file.data, f.file.size);
      f.at += got;
      return got;
    },
    writeSync(fd, bytes, start = 0, n = bytes.length - start) {
      const part = bytes.slice(start, start + n);
      if (fd === 1 || fd === 2) { write(fd, part); return n; }
      const f = opened(fd);
      if (!f.writable) throw failure("EBADF");
      const file = f.file, at = f.append ? file.size : f.at, end = at + n;
      if (end > file.data.length) { const more = new Uint8Array(2 * end); more.set(file.data.subarray(0, file.size)); file.data = more; }
      file.data.set(part, at);
      file.size = Math.max(file.size, end);
      f.at = end;
      return n;
    },
    closeSync(fd) { if (fd > 2 && !open.delete(fd)) throw failure("EBADF"); },
  };
  const end = status => {
    for (const fd of [1, 2]) if (lines[fd].length) print(fd);
    ended({ status, files: new Map(Array.from(files, ([p, f]) => [p, f.data.slice(0, f.size)])) });
  };
  return {
    args: options.args || [], fs, path: b => b, terminal: () => false,
    exit: status => { throw { exited: status }; }, done: () => end(0), ended: end,
  };
}
const $host = $given || $nodeHost();
const $fs = $host.fs;
var a0, a1, a2, a3, a4, a5, a6, a7, $v, $self, $argc = 0, $dyn, $thread = false, $S = [];
const X = [];
const $get = i => i < 8 ? [a0, a1, a2, a3, a4, a5, a6, a7][i] : X[i];
const $set = (i, x) => {
  switch (i) {
    case 0: a0 = x; break; case 1: a1 = x; break; case 2: a2 = x; break; case 3: a3 = x; break;
    case 4: a4 = x; break; case 5: a5 = x; break; case 6: a6 = x; break; case 7: a7 = x; break;
    default: X[i] = x;
  }
};

// Values. A fixnum is a number, or a BigInt where a number is not exact: always the number if it can be, so that === is eq?.
class $P { constructor(a, d) { this.a = a; this.d = d; } }
class $F { constructor(v) { this.v = v; } }
class $Ch { constructor(c) { this.c = c; } }
class $Sy { constructor(n) { this.n = n; this.h = undefined; this.v = undefined; } }
class $R { constructor(f, e) { this.f = f; this.e = e; } }
class $B { constructor(v) { this.v = v; } }
// code, the number of arguments it takes (-1: it looks itself), the code for any number, captured values, description
class $C { constructor(c, n, g, e) { this.c = c; this.n = n; this.g = g; this.e = e; } }
const $nil = { $: "()" }, $void = { $: "void" }, $eof = { $: "eof" };
// The special objects, one for each number (lib/output.scm): the same number is the same object, so that === is eq?.
class $Sp { constructor(n) { this.n = n; } }
const $specials = new Map();
const $special = n => { let s = $specials.get(n); if (s === undefined) $specials.set(n, s = new $Sp(n)); return s; };
// The mark of a list whose end is still open (src/forwards.scm): a new one after each capture of the stack, so that a continuation
// entered again does not write into a list that was returned.
let $open = { $: "open" };
$dyn = $nil;

// Errors of operations: thrown, and the loop at the end calls %trap on top of the stack as it is. %trap does not return.
class $T { constructor(op, a, b) { this.op = op; this.a = a; this.b = b; } }
const $trap = (op, a = false, b = false) => { throw new $T(op, a, b); };
const $missing = what => { $fs.writeSync(2, new TextEncoder().encode("fatal: not in the runtime for JavaScript yet: " + what + "\n")); $host.exit(70); };

// Bytes and symbols.
const $str = s => { const b = new Uint8Array(s.length); for (let i = 0; i < s.length; i++) b[i] = s.charCodeAt(i); return b; };
// A character for each byte, a piece at a time: an argument for each. (TextDecoder's "latin1" is another encoding.)
const $latin1 = b => { let s = ""; for (let i = 0; i < b.length; i += 4096) s += String.fromCharCode.apply(null, b.subarray(i, i + 4096)); return s; };
const $symbols = new Map();
const $sym = name => { let s = $symbols.get(name); if (s === undefined) $symbols.set(name, s = new $Sy($str(name))); return s; };
const $intern = b => { const name = $latin1(b); let s = $symbols.get(name); if (s === undefined) $symbols.set(name, s = new $Sy(b.slice())); return s; };
const $chars = [];
const $ch = c => $chars[c] || ($chars[c] = new $Ch(c));
const $list = (...xs) => { let l = xs.pop(); while (xs.length) l = new $P(xs.pop(), l); return l; };

// ---- Fixnums of 61 bits.
const $MAX = 9007199254740991, $LOW = -(1n << 60n), $HIGH = (1n << 60n) - 1n;
const $isfix = a => typeof a === "number" || typeof a === "bigint" && a >= $LOW && a <= $HIGH;
const $norm = r => r <= 9007199254740991n && r >= -9007199254740991n ? Number(r) : r;
const $check = (r, a, b) => r < $LOW || r > $HIGH ? $trap("overflow", a, b) : $norm(r);
const $big = x => typeof x === "bigint" ? x : BigInt(x);
const $num = a => typeof a === "number" ? a : a instanceof $F ? a.v : Number(a);
const $isnum = a => $isfix(a) || a instanceof $F;

// Generic arithmetic: the usual case here, all others in the slow one.
const $add = (a, b) => { if (typeof a === "number" && typeof b === "number") { const r = a + b; if (r <= $MAX && r >= -$MAX) return r; } return $arith("+", a, b); };
const $sub = (a, b) => { if (typeof a === "number" && typeof b === "number") { const r = a - b; if (r <= $MAX && r >= -$MAX) return r; } return $arith("-", a, b); };
const $mul = (a, b) => { if (typeof a === "number" && typeof b === "number") { const r = a * b; if (r <= $MAX && r >= -$MAX) return r + 0; } return $arith("*", a, b); };
const $neg = (m, b) => $isfix(b) ? $check(-$big(b), b, false) : b instanceof $F ? new $F(-b.v) : $trap("-", b, false);
const $arith = (op, a, b) => {
  if (a instanceof $F && b instanceof $F) return new $F(op === "+" ? a.v + b.v : op === "-" ? a.v - b.v : op === "*" ? a.v * b.v : a.v / b.v);
  if (!$isnum(a) || !$isnum(b)) $trap(op, a, b);
  if (a instanceof $F || b instanceof $F) { const x = $num(a), y = $num(b); return new $F(op === "+" ? x + y : op === "-" ? x - y : op === "*" ? x * y : x / y); }
  const x = $big(a), y = $big(b);
  return $check(op === "+" ? x + y : op === "-" ? x - y : x * y, a, b);
};
const $div = (a, b) => {
  if ($isfix(a) && $isfix(b)) {
    if (b === 0) $trap("/", a, b);
    const x = $big(a), y = $big(b);
    return x % y === 0n ? $check(x / y, a, b) : new $F(Number(a) / Number(b));
  }
  return $arith("/", a, b);
};
// Arithmetic on doubles. $nd: the other operand of a double, a word, as a double; $dadd ...: of two words.
const $nd = (op, w, d, first) => typeof w === "number" ? w : w instanceof $F ? w.v : typeof w === "bigint" ? Number(w)
  : first ? $trap(op, w, new $F(d)) : $trap(op, new $F(d), w);
const $dadd = (a, b) => a instanceof $F && b instanceof $F ? a.v + b.v : $num($add(a, b));
const $dsub = (a, b) => a instanceof $F && b instanceof $F ? a.v - b.v : $num($sub(a, b));
const $dmul = (a, b) => a instanceof $F && b instanceof $F ? a.v * b.v : $num($mul(a, b));
const $ddiv = (a, b) => a instanceof $F && b instanceof $F ? a.v / b.v : $num($div(a, b));
const $eqfl = (w, d) => w instanceof $F && Object.is(w.v, d);
// Comparisons: JavaScript compares a number with a BigInt exactly; with a flonum, both are doubles, as in C.
const $cmp = (op, a, b) => { if (!$isnum(a) || !$isnum(b)) $trap(op, a, b); if (a instanceof $F || b instanceof $F) return [$num(a), $num(b)]; return [a, b]; };
const $eq = (a, b) => { if (typeof a === "number" && typeof b === "number") return a === b; const [x, y] = $cmp("=", a, b); return x == y; };
const $lt = (a, b) => { if (typeof a === "number" && typeof b === "number") return a < b; const [x, y] = $cmp("<", a, b); return x < y; };
const $gt = (a, b) => { if (typeof a === "number" && typeof b === "number") return a > b; const [x, y] = $cmp(">", a, b); return x > y; };
const $le = (a, b) => { if (typeof a === "number" && typeof b === "number") return a <= b; const [x, y] = $cmp("<=", a, b); return x <= y; };
const $ge = (a, b) => { if (typeof a === "number" && typeof b === "number") return a >= b; const [x, y] = $cmp(">=", a, b); return x >= y; };

const $two = (op, a, b) => { if (!$isfix(a) || !$isfix(b)) $trap(op, a, b); };
// r + 0 turns -0, which JavaScript has for 0 * -5 and the like, into 0.
const $quot = (a, b) => {
  $two("quotient", a, b); if (b === 0) $trap("quotient", a, b);
  if (typeof a === "number" && typeof b === "number") return (a - a % b) / b + 0;
  const r = $big(a) / $big(b); return r > $HIGH ? $trap("overflow", a, b) : $norm(r);
};
const $rem = (a, b) => {
  $two("remainder", a, b); if (b === 0) $trap("remainder", a, b);
  return typeof a === "number" && typeof b === "number" ? a % b + 0 : $norm($big(a) % $big(b));
};
const $int32 = a => typeof a === "number" && (a | 0) === a;
const $and = (a, b) => { if ($int32(a) && $int32(b)) return a & b; $two("bitwise-and", a, b); return $norm($big(a) & $big(b)); };
const $ior = (a, b) => { if ($int32(a) && $int32(b)) return a | b; $two("bitwise-or", a, b); return $norm($big(a) | $big(b)); };
const $xor = (a, b) => { if ($int32(a) && $int32(b)) return a ^ b; $two("bitwise-xor", a, b); return $norm($big(a) ^ $big(b)); };
const $count = (op, a, n) => { if (!$isfix(a) || typeof n !== "number" || n < 0 || n > 60) $trap(op, a, n); };
const $pow2 = []; for (let i = 0; i <= 60; i++) $pow2.push(2 ** i);
const $shl = (a, n) => {
  $count("shift-left", a, n);
  if (typeof a === "number") { const r = a * $pow2[n]; if (r <= $MAX && r >= -$MAX) return r; }
  return $norm(BigInt.asIntN(61, $big(a) << BigInt(n)));
};
const $shr = (a, n) => { $count("shift-right", a, n); return typeof a === "number" ? Math.floor(a / $pow2[n]) + 0 : $norm(a >> BigInt(n)); };
const $wadd = (a, b) => { if (typeof a === "number" && typeof b === "number") { const r = a + b; if (r <= $MAX && r >= -$MAX) return r; } $two("wrap+", a, b); return $norm(BigInt.asIntN(61, $big(a) + $big(b))); };
const $wsub = (a, b) => { if (typeof a === "number" && typeof b === "number") { const r = a - b; if (r <= $MAX && r >= -$MAX) return r; } $two("wrap-", a, b); return $norm(BigInt.asIntN(61, $big(a) - $big(b))); };
const $wmul = (a, b) => { if (typeof a === "number" && typeof b === "number") { const r = a * b; if (r <= $MAX && r >= -$MAX) return r + 0; } $two("wrap*", a, b); return $norm(BigInt.asIntN(61, $big(a) * $big(b))); };
const $fits = r => r >= $LOW && r <= $HIGH;
const $sumfits = (a, b) => $isfix(a) && $isfix(b) && (typeof a === "number" && typeof b === "number" || $fits($big(a) + $big(b)));
const $difffits = (a, b) => $isfix(a) && $isfix(b) && (typeof a === "number" && typeof b === "number" || $fits($big(a) - $big(b)));
const $prodfits = (a, b) => $isfix(a) && $isfix(b) && $fits($big(a) * $big(b));
const $index = (i, n) => typeof i === "number" && i >= 0 && i < n;

// ---- Exact numbers (lib/exact.scm, lib/js-integers.scm). A large integer, one beyond 61 bits, is a BigInt: so are the
// fixnums beyond 2^53, and all of them go through the same operations. The caller has checked that they are integers.
class $Q { constructor(n, d) { this.n = n; this.d = d; } }
const $isbig = a => typeof a === "bigint" && (a < $LOW || a > $HIGH);
const $abs = a => a < 0 ? -a : a;
// Bits needed for a BigInt that is not negative.
const $length = x => { if (x === 0n) return 0; const h = x.toString(16); return 4 * h.length - Math.clz32(parseInt(h[0], 16)) + 28; };
const $bits = a => $length($big(a < 0 ? -1n - $big(a) : a));
// Digits of the absolute value in base 2^60, as lib/digits.scm has them: hashes are the same as in C.
const $digits = a => Math.ceil($length($big($abs(a))) / 60);
const $digit = (a, i) => $norm(BigInt.asUintN(60, $big($abs(a)) >> BigInt(60 * i)));
function R__25integer_2b() { if (typeof a0 === "number" && typeof a1 === "number") { const r = a0 + a1; if (r <= $MAX && r >= -$MAX) return $ret(r); } return $ret($norm($big(a0) + $big(a1))); }
function R__25integer_() { if (typeof a0 === "number" && typeof a1 === "number") { const r = a0 - a1; if (r <= $MAX && r >= -$MAX) return $ret(r); } return $ret($norm($big(a0) - $big(a1))); }
function R__25integer_2a() { if (typeof a0 === "number" && typeof a1 === "number") { const r = a0 * a1; if (r <= $MAX && r >= -$MAX) return $ret(r + 0); } return $ret($norm($big(a0) * $big(a1))); }
function R__25integer_quotient() { return $ret(typeof a0 === "number" && typeof a1 === "number" ? (a0 - a0 % a1) / a1 + 0 : $norm($big(a0) / $big(a1))); }
function R__25integer_remainder() { return $ret(typeof a0 === "number" && typeof a1 === "number" ? a0 % a1 + 0 : $norm($big(a0) % $big(a1))); }
function R__25compare_integers() { return $ret(a0 < a1 ? -1 : a0 > a1 ? 1 : 0); }
function R__25integer_gcd() {
  let a = $abs(a0), b = $abs(a1);
  if (typeof a === "number" && typeof b === "number") { while (b !== 0) [a, b] = [b, a % b]; return $ret(a); }
  a = $big(a); b = $big(b); while (b !== 0n) [a, b] = [b, a % b]; return $ret($norm(a));
}
// floor(n 2^s)
function R__25integer_shift() {
  if (a1 === 0 || a0 === 0) return $ret(a0);
  return $ret($norm(a1 > 0 ? $big(a0) << BigInt(a1) : $big(a0) >> -BigInt(a1)));
}
function R__25integer_bits() {
  const x = $big(a1), y = $big(a2);
  return $ret($norm(a0 === $sym("and") ? x & y : a0 === $sym("or") ? x | y : x ^ y));
}
// Of ones if a0 >= 0, of zeros if it is negative.
function R__25bit_count() { let n = 0; for (const c of $big(a0 < 0 ? -1n - $big(a0) : a0).toString(2)) if (c === "1") n++; return $ret(n); }
function R__25integer_length() { return $ret($bits(a0)); }
function R__25digit_bits() { return $ret($bits(a0)); }
function R__25trailing_zeros() { const x = $big(a0); return $ret($length(x & -x) - 1); }
function R__25integer_power() { return $ret($norm($big(a0) ** $big(a1))); }
// The greatest s with s s <= n: Newton's method, from the root of the upper half of the bits.
const $root = n => {
  if (n < 4503599627370496n) return BigInt(Math.floor(Math.sqrt(Number(n))));
  const k = BigInt($length(n) >> 2);
  let x = ($root(n >> 2n * k) + 1n) << k;
  for (let y; (y = (x + n / x) >> 1n) < x; ) x = y;
  return x;
};
function R__25integer_sqrt() { const n = $big(a0), s = $root(n); return $ret(new $P($norm(s), $norm(n - s * s))); }
// a^n modulo m, not negative, for n >= 0 and m > 0.
function R__25power_modulo() {
  const m = $big(a2); let b = $big(a0) % m, n = $big(a1), r = 1n % m;
  if (b < 0n) b += m;
  for (; n > 0n; n >>= 1n, b = b * b % m) if (n & 1n) r = r * b % m;
  return $ret($norm(r));
}
function R__25integer__3estring() { return $ret($str(a0.toString(a1))); }
// The natural number written in a0 from a1 to a2, in radix a3; all characters are digits.
function R__25text__3einteger() {
  const s = $latin1(a0.subarray(a1, a2)), prefix = { 2: "0b", 8: "0o", 16: "0x" }[a3];
  if (a3 === 10 || prefix) return $ret($norm(BigInt((prefix || "") + s)));
  let r = 0n;
  for (let i = 0; i < s.length; i += 8) { const t = s.slice(i, i + 8); r = r * BigInt(a3 ** t.length) + BigInt(parseInt(t, a3)); }
  return $ret($norm(r));
}

// ---- Flonums.
const $needfl = (a, op) => a instanceof $F ? a : $trap("%need-flonum", a, op);
const $fl = (op, a) => a instanceof $F ? a.v : $trap(op, a);
const $tofl = a => $isfix(a) ? Number(a) : $trap("fixnum->flonum", a);
const $tofix = a => {
  if (!(a >= -1152921504606846976 && a < 1152921504606846976)) $trap("flonum->fixnum", new $F(a));
  const r = Math.trunc(a) + 0; return r <= $MAX && r >= -$MAX ? r : BigInt(r);
};
const $dv = new DataView(new ArrayBuffer(8));
const $high = x => { $dv.setFloat64(0, x); return $dv.getUint32(0); };
const $low = x => { $dv.setFloat64(0, x); return $dv.getUint32(4); };
const $mkfl = (h, l) => { $two("make-flonum", h, l); $dv.setUint32(0, Number($big(h) & 0xffffffffn)); $dv.setUint32(4, Number($big(l) & 0xffffffffn)); return $dv.getFloat64(0); };

// ---- Data.
const $car = x => x instanceof $P ? x.a : $trap("car", x);
const $cdr = x => x instanceof $P ? x.d : $trap("cdr", x);
const $setcar = (x, y) => { if (!(x instanceof $P)) $trap("set-car!", x, y); x.a = y; };
const $setcdr = (x, y) => { if (!(x instanceof $P)) $trap("set-cdr!", x, y); x.d = y; };
const $isstr = s => s instanceof Uint8Array;
const $chi = c => c instanceof $Ch ? c.c : $trap("char->integer", c);
const $ich = n => typeof n === "number" && n >= 0 && n <= 0x10FFFF ? $ch(n) : $trap("integer->char", n);
const $slen = s => $isstr(s) ? s.length : $trap("string-length", s);
const $bref = (s, i) => $isstr(s) && $index(i, s.length) ? s[i] : $trap("byte-ref", s, i);
const $bset = (s, i, b) => { if (!($isstr(s) && $index(i, s.length) && $index(b, 256))) $trap("byte-set!", s, i); s[i] = b; };
const $vlen = v => Array.isArray(v) ? v.length : $trap("vector-length", v);
const $vref = (v, i) => Array.isArray(v) && $index(i, v.length) ? v[i] : $trap("vector-ref", v, i);
const $vset = (v, i, x) => { if (!(Array.isArray(v) && $index(i, v.length))) $trap("vector-set!", v, i); v[i] = x; };
const $isfv = v => v instanceof Float64Array;
const $flen = v => $isfv(v) ? v.length : $trap("f64vector-length", v);
const $fref = (v, i) => $isfv(v) && $index(i, v.length) ? v[i] : $trap("f64vector-ref", v, i);
const $fset = (v, i, x) => { if (!($isfv(v) && $index(i, v.length) && x instanceof $F)) $trap("f64vector-set!", v, i); v[i] = x.v; };
const $fstore = (v, i, x) => { if (!($isfv(v) && $index(i, v.length))) $trap("f64vector-set!", v, i); v[i] = x; };
const $needsym = (op, s) => s instanceof $Sy ? s : $trap(op, s);
const $glob = s => s.v === undefined ? $trap("unbound", s) : s.v;
const $symval = s => $needsym("symbol-value", s).v === undefined ? $trap("unbound", s) : s.v;
const $setsym = (s, x) => { $needsym("set-symbol-value!", s).v = x; };
const $bound = s => $needsym("symbol-bound?", s).v !== undefined;
const $symname = s => $needsym("symbol-name", s).n;
const $hashbytes = b => {
  let h = 5381n;
  for (let i = 0; i < b.length; i++) h = BigInt.asIntN(61, (h ^ BigInt(b[i])) * 0x9E3779B97F4A7C5n);
  h &= 0xFFFFFFFFFFFFFFFn;
  return $norm(h ^ (h >> 30n));
};
const $symhash = s => { $needsym("symbol-hash", s); return s.h === undefined ? s.h = $hashbytes(s.n) : s.h; };
const $isrec = (r, t) => r instanceof $R && r.f[0] === t;
const $binding = key => { for (let l = $dyn; l instanceof $P; l = l.d) if (l.a.a === key) return l.a; return false; };
const $cas = (r, i, old, x) => r.f[i] === old ? (r.f[i] = x, true) : false;

// ---- Calls.
const $call = (f, n) => { if (!(f instanceof $C)) $trap("call", f, n); $self = f; $argc = n; return f.n === n ? f.c : f.g; };
const $arity = () => $trap("arity", $self, $argc);
// The arguments from n on, as a list, become argument n.
const $rest = n => { let l = $nil; for (let i = $argc - 1; i >= n; i--) l = new $P($get(i), l); $set(n, l); };
const $ret = x => { $v = x; return $S.pop(); };

// ---- The procedures of the runtime: a table in src/prims.scm.
const $small = n => typeof n === "number" && n >= 0 && n < 4294967296;
function R_make_vector() { if (!$small(a0)) $trap("make-vector", a0, a1); return $ret(new Array(a0).fill(a1)); }
function R_make_f64vector() { if (!$small(a0) || !(a1 instanceof $F)) $trap("make-f64vector", a0, a1); return $ret(new Float64Array(a0).fill(a1.v)); }
function R__25make_record() { if (!$small(a1)) $trap("%make-record", a0, a1); const f = new Array(a1 + 1).fill(false); f[0] = a0; return $ret(new $R(f)); }
function R_make_string() { if (!$small(a0) || !$index(a1, 256)) $trap("make-string", a0, a1); return $ret(new Uint8Array(a0).fill(a1)); }
function R_substring() {
  if (!$isstr(a0)) $trap("substring", a0);
  if (!(typeof a1 === "number" && typeof a2 === "number" && 0 <= a1 && a1 <= a2 && a2 <= a0.length)) $trap("substring", a0, $list(a1, a2, $nil));
  return $ret(a0.slice(a1, a2));
}
function R__25string_append() {
  if (!$isstr(a0) || !$isstr(a1)) $trap("string-append", $isstr(a0) ? a1 : a0);
  const s = new Uint8Array(a0.length + a1.length); s.set(a0); s.set(a1, a0.length); return $ret(s);
}
function R_string__3esymbol() { if (!$isstr(a0)) $trap("string->symbol", a0); return $ret($intern(a0)); }
function R__25substring__3esymbol() {
  if (!$isstr(a0) || !(typeof a1 === "number" && typeof a2 === "number" && 0 <= a1 && a1 <= a2 && a2 <= a0.length)) $trap("%substring->symbol", a0, a1);
  return $ret($intern(a0.subarray(a1, a2)));
}
function R_make_symbol() { if (!$isstr(a0)) $trap("make-symbol", a0); return $ret(new $Sy(a0.slice())); }
function R_string_3d_3f() {
  if (!$isstr(a0) || !$isstr(a1)) $trap("string=?", a0, a1);
  let i = a0.length === a1.length ? 0 : -1;
  while (i >= 0 && i < a0.length && a0[i] === a1[i]) i++;
  return $ret(i === a0.length);
}
function R_string_hash() { if (!$isstr(a0)) $trap("string-hash", a0); return $ret($hashbytes(a0)); }
function R_string_copy_21() {
  const ok = (s, start) => $isstr(s) && typeof start === "number" && 0 <= start && a4 <= s.length - start;
  if (!(typeof a4 === "number" && 0 <= a4 && ok(a0, a1) && ok(a2, a3))) $trap("string-copy!", a0, a2);
  a0.set(a2.subarray(a3, a3 + a4), a1); return $ret($void);
}
function R__25find_byte() {
  if (!($isstr(a0) && $isfix(a1) && typeof a2 === "number" && 0 <= a2 && typeof a3 === "number" && a3 <= a0.length)) $trap("%find-byte", a0, a2);
  for (let i = a2; i < a3; i++) if (a0[i] === a1) return $ret(i);
  return $ret(false);
}

// (apply f list); and as a value, (apply f x ... list).
function $spread(f, args) {
  if (!(f instanceof $C)) $trap("call", f);
  for (let i = 0; i < args.length; i++) $set(i, args[i]);
  return $call(f, args.length);
}
function R_apply() {
  const f = a0, args = []; let l = a1;
  for (; l instanceof $P; l = l.d) args.push(l.a);
  if (l !== $nil) $trap("apply", f, a1);
  return $spread(f, args);
}
function $apply_general() {
  if ($argc < 2) $arity();
  const f = $get(0), args = [];
  for (let i = 1; i < $argc - 1; i++) args.push($get(i));
  const list = $get($argc - 1); let l = list;
  for (; l instanceof $P; l = l.d) args.push(l.a);
  if (l !== $nil) $trap("apply", f, list);
  return $spread(f, args);
}

// Continuations. A frame is the saved values, then the function that takes them. An exit (%exit-to, lib/errors.scm) is only
// called while its call has not returned: below it on the stack is a mark, [k, $mark], and k cuts the stack there.
function $mark() { $S.pop(); return $S.pop(); }
const $exit = (state, depth, otherwise) => {
  const k = new $C(() => { $cut(k); $S.length = depth; return $ret(a0); }, 1, $arity, undefined);
  k.exit = { state, depth, otherwise };
  return k;
};
function $cut(k) {
  const x = k.exit;
  if (!($S[x.depth] === k && $S[x.depth + 1] === $mark)) $trap("exit-over", k);
  $S.length = x.depth + 2; $dyn = x.state;
}
const $continuation = () => {
  $open = { $: "open" };
  const stack = $S.slice(), state = $dyn;
  const k = new $C(() => { $S = stack.slice(); $dyn = state; return $ret(a0); }, 1, $arity, undefined);
  k.install = () => { $S = stack.slice(); $dyn = state; };
  return k;
};
function R_call_2fcc() { const f = a0; if (!(f instanceof $C)) $trap("call", f, 1); a0 = $continuation(); return $call(f, 1); }
function R__25exit_to() {
  const f = a0, otherwise = a1; if (!(f instanceof $C)) $trap("call", f, 1);
  const n = $S.length;
  let k = n >= 2 && $S[n - 1] === $mark ? $S[n - 2] : null;
  if (!(k && k.exit.state === $dyn && k.exit.otherwise === otherwise)) { k = $exit($dyn, n, otherwise); $S.push(k, $mark); }
  a0 = k; return $call(f, 1);
}
function R__25call_at() {
  const k = a0, f = a1;
  if (k.install) k.install(); else $cut(k);
  return $call(f, 0);
}
// What the debugger of lib/debug.scm asks. Of frames nothing is known here.
function R__25closure_parts() {
  if (!(a0 instanceof $C)) $trap("%closure-parts", a0);
  const info = a0.install ? $sym("continuation") : a0.g.i || a0.c.i || false;
  if (a0.install) return $ret([info, false]);    // no frames to show
  return $ret([info, ...(a0.e || []).map(x => x instanceof $B ? x.v : x)]);
}
function R__25stack_frame() { return $ret(false); }

// ---- The system.
const $errno = { ENOENT: "No such file or directory", EACCES: "Permission denied", EISDIR: "Is a directory", ENOTDIR: "Not a directory", EEXIST: "File exists", EBADF: "Bad file descriptor", EPIPE: "Broken pipe", ENOSPC: "No space left on device" };
const $errnum = { ENOENT: 2, EBADF: 9, EACCES: 13, EEXIST: 17, ENOTDIR: 20, EISDIR: 21, ENOSPC: 28, EPIPE: 32 };
const $sys = f => { for (;;) try { return f(); } catch (e) { if (e.code !== "EAGAIN") return -($errnum[e.code] || 5); } };
const $range = (s, i, n) => $isstr(s) && typeof i === "number" && typeof n === "number" && i >= 0 && n >= 0 && i + n <= s.length;
function R__25read() { if (typeof a0 !== "number" || !$range(a1, a2, a3)) $trap("%read", a0, a1); return $ret($sys(() => { try { return $fs.readSync(a0, a1, a2, a3, null); } catch (e) { if (e.code === "EOF") return 0; throw e; } })); }
function R__25write() { if (typeof a0 !== "number" || !$range(a1, a2, a3)) $trap("%write", a0, a1); return $ret($sys(() => $fs.writeSync(a0, a1, a2, a3))); }
function R__25open() {
  if (!$isstr(a0) || !$index(a1, 4)) $trap("%open", a0, a1);
  return $ret($sys(() => $fs.openSync($host.path(a0), ["r", "w", "w", "a"][a1], [438, 438, 511, 384][a1])));
}
function R__25close() { if (typeof a0 !== "number") $trap("%close", a0); const fd = a0; return $ret($sys(() => ($fs.closeSync(fd), 0))); }
function R__25error_text() {
  if (typeof a0 !== "number") $trap("%error-text", a0);
  const n = Math.abs(a0), code = Object.keys($errnum).find(c => $errnum[c] === n);
  return $ret($sym($errno[code] || "Error " + n));
}
function R__25exit() { $host.exit(Number(a0)); }
function R__25clock() { return $ret(Math.round(performance.now() * 1e6)); }
function R__25wall_clock() { return $ret($norm(BigInt(Date.now()) * 1000000n)); }
function R__25terminal_3f() { return $ret($host.terminal(a0)); }
function R__25gc_count() { return $ret(0); }
function R__25usage() { return $ret(0); }
function R_command_line() { const e = new TextEncoder(); return $ret($list(...$host.args.map(s => e.encode(s)), $nil)); }

// Run main, a procedure of no arguments. trap: that of %trap.
function $run(main, trap) {
  $S = [() => null];
  let f = main;
  for (;;) {
    try {
      while (f !== null) f = f();
      return $host.done();
    } catch (e) {
      if ($host.ended && e && e.exited !== undefined) return $host.ended(e.exited);
      if (e instanceof RangeError && /BigInt/.test(e.message)) e = new $T("memory", false, false);   // an integer of more bits than the engine allows
      if (!(e instanceof $T)) throw e;
      a0 = $sym(e.op); a1 = e.a; a2 = e.b; $argc = 3; f = trap;
    }
  }
}
