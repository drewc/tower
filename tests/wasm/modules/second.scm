;;; A module of tests/wasm/modules.scm that uses another one, modules/side.scm
(import (scheme base) (scheme write))
(define constant '(second "text" a))                                    ; the same name as in side.scm: it takes its place
(define (symbols-check)
  (let ((mine '(zeta alpha #(epsilon delta))))
    (display (list (map side-kind (list (car mine) (cadr mine) (vector-ref (car (cddr mine)) 0) (car words) (string->symbol "zeta")))
                   (eq? (car mine) (vector-ref (car (cdr (cdr (cdr side-words)))) 1))
                   (eq? (vector-ref (car (cddr mine)) 1) (car (vector-ref (car (cddr words)) 1)))
                   (case (car mine) ((zeta) 'yes) (else 'no)) (map kind-of mine)))
    (newline)))
(define (second-check)
  (churn 1000000)
  (display (list (side-procedure 1) (side-square 12) constant (eq? (car (cddr constant)) 'a) state))
  (newline))
