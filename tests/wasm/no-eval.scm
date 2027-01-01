;; --no-eval (docs/R7RS.md): environments can be had, and whoever uses one gets an error. With --short-backtraces, the backtrace has no variables.
(import (scheme base) (scheme write) (scheme eval) (scheme load) (scheme repl))
(define environments (list (environment '(scheme base)) (interaction-environment)))
(define (try thunk)
  (guard (c ((error-object? c) (display (error-object-message c)) (for-each (lambda (x) (display " ") (write x)) (error-object-irritants c)) (newline)))
    (thunk)))
(try (lambda () (eval '(+ 1 2) (car environments))))
(try (lambda () (load "nowhere.scm")))
(cond-expand (no-eval (display "no-eval\n")) (else (display "with eval\n")))
(display "end\n")
(define (unused) 1)                      ; kept only because of no-eval.keep
(define (ask name) (let ((result (eval name (cadr environments)))) (list result)))
(define (twice name) (list (ask name) name))
(display (twice 'x))
