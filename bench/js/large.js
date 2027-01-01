// Large integers, outside the compiler: the factorial of 3000 and the square of the result, 20 times, with the digits of
// lib/digits.scm (base 2^60, each a BigInt as a fixnum of 61 bits would be), with digits of 24 bits in numbers (what 53
// bits allow without BigInt: the product and the carry stay exact), and with the BigInt of JavaScript.
"use strict";
const fact = (mul, small) => { let x = small(1); for (let i = 2; i <= 3000; i++) x = mul(x, small(i)); return x; };
const school = (base, split) => (a, b) => {
  const r = new Array(a.length + b.length).fill(base - base);
  for (let j = 0; j < b.length; j++) {
    let c = base - base;
    for (let i = 0; i < a.length; i++) { const t = a[i] * b[j] + r[i + j] + c; r[i + j] = t % base; c = split(t - r[i + j], base); }
    r[j + a.length] = c;
  }
  while (r.length > 1 && !r[r.length - 1]) r.pop();
  return r;
};
const time = (name, mul, small) => {
  const s = performance.now(); let x;
  for (let k = 0; k < 20; k++) { x = fact(mul, small); mul(x, x); }
  console.log(name, Math.round(performance.now() - s), "ms");
};
time("base 2^60, BigInt digits", school(1n << 60n, (t, b) => t / b), i => [BigInt(i)]);
time("base 2^24, number digits", school(16777216, (t, b) => t / b), i => [i]);
time("BigInt of JavaScript    ", (a, b) => a * b, i => BigInt(i));
