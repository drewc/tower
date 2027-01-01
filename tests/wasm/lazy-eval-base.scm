;;; A program that loads modules and evaluates, built with --lazy-eval: the module in modules/evaluates.scm calls eval too. The argument is
;;; the directory of the module.
(import (scheme base) (scheme write) (scheme process-context) (scheme eval) (scheme repl) (only (scheme char) char-upcase)
        (only (tower core) %load-module))
(define shared 'base)
(set! shared 'base-set)
(define (shared-procedure x) (+ x 100))
(define (base-show x) (write x) (newline))
(base-show (eval '(+ 40 2) (interaction-environment)))
(for-each (lambda (run) (run)) (%load-module (string->utf8 (string-append (cadr (command-line)) "/evaluates.wasm"))))
(base-show shared)
(base-show (eval '(list (module-procedure 2) from-module shared) (interaction-environment)))
