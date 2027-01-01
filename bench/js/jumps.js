// What a jump and a call cost in JavaScript, in the ways that a back end could write them: docs/UNIVERSAL-BACKEND.md. Written by hand.  node bench/js/jumps.js
"use strict";
// fib(32), and 30 million jumps between two procedures, written as a back end could write them.
const out = typeof print === "function" ? print : console.log, now = () => Date.now();
const time = (name, f, want) => { let best = 1e9; for (let k = 0; k < 5; k++) { const t = now(), r = f(); best = Math.min(best, now() - t); if (r !== want) throw new Error(name + " " + r); } out(name.padEnd(58) + String(best).padStart(6) + " ms"); };
const isfix = x => typeof x === "number";
const FIB = 2178309, N = 32, J = 30000000;
// 1. plain JavaScript, with our tests for fixnums: what cannot be beaten
function p(n) { if (isfix(n) && n < 2) return n; return p(n - 1) + p(n - 2); }
time("fib: plain JavaScript (no deep recursion, no call/cc)", () => p(N), FIB);
// 2. segments, a trampoline for each jump: registers and value in globals, our own stack (as PR 7)
var a0, v, S = [];
const run = f => { S = [null]; while (f) f = f(); return v; };
function t() { const n = a0; if (n < 2) { v = n; return S.pop(); } S.push(n, t1); a0 = n - 1; return t; }
function t1() { const n = S.pop(), x = v; S.push(x, t2); a0 = n - 2; return t; }
function t2() { const x = S.pop(); v = x + v; return S.pop(); }
time("fib: segments, trampoline for each jump", () => { a0 = N; return run(t); }, FIB);
// 3. the same, but the stack is a preallocated array with an index
var M = new Array(1 << 16).fill(0), sp = 0;
const run3 = f => { sp = 0; M[sp++] = null; while (f) f = f(); return v; };
function q() { const n = a0; if (n < 2) { v = n; return M[--sp]; } M[sp++] = n; M[sp++] = q1; a0 = n - 1; return q; }
function q1() { const n = M[--sp], x = v; M[sp++] = x; M[sp++] = q2; a0 = n - 2; return q; }
function q2() { const x = M[--sp]; v = x + v; return M[--sp]; }
time("fib: the same, stack with an index", () => { a0 = N; return run3(q); }, FIB);
// 4. jumps are calls, and only every 100th goes back to the trampoline
var fuel = 0;
const run4 = f => { S = [null]; while (f) { fuel = 100; f = f(); } return v; };
const go = f => f && --fuel > 0 ? f() : f;
function g() { const n = a0; if (n < 2) { v = n; return go(S.pop()); } S.push(n, g1); a0 = n - 1; return --fuel > 0 ? g() : g; }
function g1() { const n = S.pop(), x = v; S.push(x, g2); a0 = n - 2; return --fuel > 0 ? g() : g; }
function g2() { const x = S.pop(); v = x + v; return go(S.pop()); }
time("fib: segments, trampoline every 100 jumps", () => { a0 = N; return run4(g); }, FIB);
// 5. direct functions, as src/direct.scm makes for C: ordinary calls that can stop; while they return, each leaves the frame of its segment
const STOP = { stop: 1 }; let depth = 0, stops = 0, frames = [];
function d(n) {
  if (n < 2) return n;
  if (--depth < 0) { depth++; stops++; frames = []; frames.push(n, q); return STOP; }
  const x = d(n - 1); if (x === STOP) { frames.push(n, q1); return STOP; }
  const y = d(n - 2); if (y === STOP) { frames.push(x, q2); return STOP; }
  depth++; return x + y;
}
time("fib: direct function that can stop (depth 1000)", () => { depth = 1000; return d(N); }, FIB);
// Jumps: even? and odd?, tail calls between two procedures
function e0() { const n = a0; if (n === 0) { v = 1; return S.pop(); } a0 = n - 1; return o0; }
function o0() { const n = a0; if (n === 0) { v = 0; return S.pop(); } a0 = n - 1; return e0; }
time("30 M jumps: trampoline for each", () => { a0 = J; return run(e0); }, 1);
function e4() { const n = a0; if (n === 0) { v = 1; return go(S.pop()); } a0 = n - 1; return --fuel > 0 ? o4() : o4; }
function o4() { const n = a0; if (n === 0) { v = 0; return go(S.pop()); } a0 = n - 1; return --fuel > 0 ? e4() : e4; }
time("30 M jumps: trampoline every 100", () => { a0 = J; return run4(e4); }, 1);
// arguments as parameters, not in globals: the jump carries them; only the one that stops writes them down
let next = null;
const run6 = () => { while (next) { const f = next; next = null; fuel = 100; const r = f(a0); if (!next) return r; } };
function e6(n) { if (n === 0) return 1; if (--fuel > 0) return o6(n - 1); a0 = n - 1; next = o6; return 0; }
function o6(n) { if (n === 0) return 0; if (--fuel > 0) return e6(n - 1); a0 = n - 1; next = e6; return 0; }
time("30 M jumps: every 100, arguments as parameters", () => { a0 = J; next = e6; return run6(); }, 1);
// both in one function: a loop with a switch
function sw(n) { let k = 0; for (;;) switch (k) { case 0: if (n === 0) return 1; n--; k = 1; continue; case 1: if (n === 0) return 0; n--; k = 0; continue; } }
time("30 M jumps: both procedures in one function, a switch", () => sw(J), 1);
