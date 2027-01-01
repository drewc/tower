;;; js-input.scm: in a page, with clicks that come by the browser's input pipeline (js-input.js): the callbacks of two listeners run in order,
;;; and a long chain of callbacks leaves input its turns. Between two listeners of such an event the browser runs microtasks, so the first
;;; callback may run before a later listener of JavaScript does; only the order of the callbacks is checked.
(define-syntax function (syntax-rules () ((_ code) (##host-function-memoized (##inline-host-expression "/*host-function*/@1@" code)))))
(define (note x) ((function '#&"((_1) => (globalThis.turnsLog.push(_1), 0))") x))
(define clicked-once
  (function '#&"(async (_1, _2) => {
     globalThis.turnsLog = [];
     for (const f of [_1, _2]) document.body.addEventListener('click', f, { once: true });
     await new Promise(r => document.body.addEventListener('click', r, { once: true }));
     await new Promise(r => setTimeout(r, 20));
     return globalThis.turnsLog.join(' '); })"))
(display "one click: ")
(display (clicked-once (lambda (event) (note "first")) (lambda (event) (note "second"))))
(newline)
(define starve
  (function '#&"(async (_1) => {
     let clicks = 0, worst = 0, calls = 0;
     const count = e => { clicks++; worst = Math.max(worst, performance.now() - e.timeStamp); };
     document.body.addEventListener('mousedown', count);
     // a second at least; how many clicks the driver sends in one depends on the machine, so then until there are 20, ten seconds at most
     const start = Date.now(), going = () => Date.now() - start < 1000 || (clicks < 20 && Date.now() - start < 10000);
     while (going()) { await _1(); calls++; }
     document.body.removeEventListener('mousedown', count);
     return (clicks >= 20 && worst < 100 && calls > 1000 ? 'input served' : 'starved: ' + clicks + ' clicks, ' + worst + ' ms, ' + calls + ' calls'); })"))
(display (starve (lambda () 0))) (newline)
(exit 0)
