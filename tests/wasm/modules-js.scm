;;; js bodies in a program that loads modules, and in the modules (modules/js.scm): each has its own file of JavaScript beside its .wasm, and they
;;; work as in one file. The argument is the directory of the modules.
(import (scheme base) (scheme write) (scheme process-context) (tower host) (tower threads) (srfi 18) (only (tower core) %import-modules))
(define (show . l) (for-each (lambda (x) (write x) (display " ")) l) (newline))

(define-host-type box (js "Array") (release (js "globalThis.released = (globalThis.released || 0) + 1")))
(define-host (make-box (n int)) box (js "[n]"))
(define-host (box-value (b box)) int (js "b[0]"))
(define-host (add (a int) (b int)) int (js "a + b"))
(define-host-constant double-it (js-function (x)) (js "2 * x"))
(define-host (run-text (n int) (x int)) int (js "tower$texts[n](x)"))
(define-host (call-it (f (function (int) int)) (n int)) int calls-back (js "f(n)"))
(define-host (join (f (function (string string) string))) string calls-back (js "f('a', 'b')"))
(define-host (keep (f (function (int) int))) void (js "globalThis.kept = f;"))
(define-host (call-kept (n int)) int calls-back (js "globalThis.kept(n)"))
(define-host (later (n int)) (promise int) (js "Promise.resolve(n + 1)"))
(define (program-procedure x) (* x 100))
(define (boolean=? . x) 'the-programs)       ; a name of the library: the modules mean this one too

(show 'base (add 1 2) (box-value (make-box 7)) (run-text double-it 21) (call-it (lambda (x) (+ x 1)) 1)
      (join (lambda (a b) (string-append a b))) (later 1))
(%import-modules (list (string->utf8 (string-append (cadr (command-line)) "/js.wasm"))))
(show 'base-again (add 3 4) (box-value (make-box 8)) (run-text double-it 5) (call-it (lambda (x) (+ x 2)) 1)
      (join (lambda (a b) (string-append b a))) (later 2) (call-kept 4))
(define-host (message-of (f (function (js) void sync))) string calls-back (js "return (() => { try { f(1); return 'no error'; } catch (e) { return e.message.replace(/ #<js address: \\d+>/, ''); } })()"))
(show 'error-base (message-of (lambda (x) (error "no" x 'base))))
(%import-modules (list (string->utf8 (string-append (cadr (command-line)) "/js-error.wasm"))))
