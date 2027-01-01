;; --files (docs/SIDE-MODULES.md): the units p1 and p2 are in files of their own, with what only they use; the same output as in one file.
(import (scheme base) (scheme char) (scheme write) (scheme process-context) (only (tower core) %gambit-unit))
(define (shared x) (* x 2))                       ; used by both pages: first file
(define (twice-named n) (string->symbol n))
(%gambit-unit "p1"
  (define (inline-me s) (string-append "page-one-literal " s)))
(define (page-one x) (list (inline-me "a") (shared x)))   ; not in a unit: takes the literal along
(%gambit-unit "p1" (define (one x) (list "only-one-xyzzy" 'k1 '(quoted one) (shared x))))
(%gambit-unit "p2" (define (two x) (let ((s (string-copy "only-two-plugh"))) (string-set! s 0 #\λ) (list s 'k2 (shared x)))))
(%gambit-unit "p2" (define (loop2 n a) (if (= n 0) a (loop2 (- n 1) (+ a 1)))))
(define (show x) (write x) (newline))
(define thunks (list (%gambit-unit "p1" (lambda () (show (one 2))))
                     (%gambit-unit "p2" (lambda () (show (two 3)) (show (loop2 1000 0))))
                     (%gambit-unit "p1" (lambda () (show (one 4))))))
(show (page-one 1))
(for-each (lambda (t) (t)) thunks)
(define (fails-here how-many) (car how-many))     ; with an argument: an error, whose backtrace names it
(if (pair? (cdr (command-line))) (fails-here 5))
