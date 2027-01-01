;;; eval in a file of its own (--lazy-eval), first used in a call from JavaScript: where the file can be had at once it is loaded then;
;;; where not (TOWER_COLD_ASYNC), the call of eval raises an error that can be caught, and the next call outside one loads it.
(import (scheme base) (scheme write) (scheme eval) (scheme repl) (tower host))

(define-host (call-it (f (function (int) int)) (n int)) int calls-back (js "f(n)"))
;; Bodies that the program itself never runs: evaluated code does
(define-host (shout (s string)) string (js "s.toUpperCase()"))
(define-host (apply-to (f (function (string) string)) (s string)) string calls-back (js "f(s) + '?'"))
(define-host (later (n int)) (promise int) (js "Promise.resolve(n + 1)"))
(define (show x) (write x) (newline))
(define (ev x) (eval x (interaction-environment)))
(define (try thunk) (guard (e (#t (if (error-object? e) (error-object-message e) e))) (thunk)))

(show (try (lambda () (call-it (lambda (n) (ev (list '* n n))) 3))))
(show (ev '(+ 1 2)))
(show (call-it (lambda (n) (ev (list '* n n))) 3))
(show (ev '(shout "from evaluated code")))
(show (ev '(apply-to (lambda (s) (string-append (shout s) "!")) "a callback")))
(show (ev '(later 41)))
