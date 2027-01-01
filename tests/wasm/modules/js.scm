;;; js bodies of a module (../modules-js.scm): a type, a text, procedures of other signatures than the program's, a promise, and what the
;;; program's bodies are given by it.
(import (scheme base) (scheme write) (tower host) (tower threads) (srfi 18))
(define-host-type pair-box (js "Map"))
(define-host (make-map (s string)) pair-box (js "new Map([[1, s]])"))
(define-host (map-value (m pair-box)) string (js "m.get(1)"))
(define-host (times (a int) (b int)) int (js "a * b"))
(define-host-constant triple-it (js-function (x)) (js "3 * x"))
(define-host (apply-strings (f (function (string) string)) (s string)) string calls-back (js "f(s) + '?'"))
(define-host (sync-sum (f (function (int int) int sync))) int calls-back (js "f(20, 22)"))
(define-host (soon (s string)) (promise string) (js "Promise.resolve(s + '!')"))

(show 'module (times 6 7) (map-value (make-map "m")) (run-text triple-it 5) (apply-strings (lambda (s) (string-append s s)) "x")
      (sync-sum +) (soon "later"))
(show 'module-on-base (add 10 20) (box-value (make-box 9)) (run-text double-it 8) (call-it (lambda (x) (program-procedure x)) 3)
      (join (lambda (a b) (string-append a "-" b))))
(keep (lambda (n) (times n n)))
(show 'thread (thread-join! (thread-start! (make-thread (lambda () (times (call-kept 3) 2))))))

(show 'shadowed (boolean=? #t #t))

;; Objects of a type of the module are released by the collector, with the module's own text for it
(define-host-type thing (js "Object") (release (js "globalThis.things = (globalThis.things || 0) + 1")))
(define-host (make-thing) thing (js "({})"))
(define-host (things-released) int (js "globalThis.things || 0"))
(define (churn n) (let loop ((i 0) (l '())) (if (< i n) (loop (+ i 1) (if (= 0 (remainder i 1000)) '() (cons (make-vector 4 i) l))) (length l))))
(do ((i 0 (+ i 1))) ((= i 100)) (make-thing))
(churn 2000000)
(show 'released (> (things-released) 0))
;; A procedure of the module, called from an event when the program waits, and a value of JavaScript through both
(define-host (soon-call (f (function (js) void))) void (js "setTimeout(() => f({ n: 5 }), 1);"))
(define-host (field (x js) (name string)) int (js "x[name]"))
(define-host (pause) (promise int) (js "new Promise(done => setTimeout(() => done(1), 20))"))
(define seen 0)
(soon-call (lambda (x) (set! seen (field x "n"))))
(pause)
(show 'event seen)
