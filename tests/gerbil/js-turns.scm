;;; js-turns.scm: when procedures that JavaScript calls get to run. Callbacks run in the order of their calls, after the JavaScript that called
;;; them has returned, and a long chain of them leaves timers their turns. known-texts.sh runs it.
(declare (extended-bindings))
(define-syntax function (syntax-rules () ((_ code) (##host-function-memoized (##inline-host-expression "/*host-function*/@1@" code)))))
(define (note x) ((function '#&"((_1) => (globalThis.turnsLog.push(_1), 0))") x))
(define (first . event) (note "first"))
(define (second . event) (note "second"))
(define twice
  (function '#&"((_1, _2) => { globalThis.turnsLog = []; _1(); _2(); globalThis.turnsLog.push('called'); return 0; })"))
(define dispatched
  (function '#&"((_1, _2) => { globalThis.turnsLog = []; const t = new EventTarget(); t.addEventListener('e', _1); t.addEventListener('e', _2); t.dispatchEvent(new Event('e')); globalThis.turnsLog.push('dispatched'); return 0; })"))
(define logged (function '#&"(() => globalThis.turnsLog.join(' '))"))
(define (order start)
  (start first second)
  (thread-sleep! .02)
  (display (logged)) (newline))
(order twice)
(order dispatched)
(define starve
  (function '#&"(async (_1) => {
     let ticks = 0, calls = 0;
     const timer = setInterval(() => ticks++, 10), start = Date.now();
     while (Date.now() - start < 500) { await _1(); calls++; }
     clearInterval(timer);
     return (ticks >= 10 && calls > 100 ? 'timers ran' : 'starved: ' + ticks + ' ticks, ' + calls + ' calls'); })"))
(display (starve (lambda () 0))) (newline)
