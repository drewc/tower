;;; no-eval.scm -- what a program compiled with --no-eval has in place of eval.scm: the same names, and errors.
;;;
;;; There are still environments to be had, so that a program may make one when it starts; only to use one is an error.

(define (%no-eval who x) (r7:error (string-append who ": the program was compiled with --no-eval, it cannot evaluate") x))
(define (r7:eval x environment) (%no-eval "eval" x))
(define (r7:load path . environment) (%no-eval "load" path))
(define %no-environment 'no-environment)
(define (r7:environment . sets) %no-environment)
(define (r7:interaction-environment) %no-environment)
(define (r7:scheme-report-environment version) %no-environment)
(define (r7:null-environment version) %no-environment)
