;;; Side modules that are fetched while other threads run (docs/SIDE-MODULES.md). It is built as modules.scm is, and uses its modules.
(import (scheme base) (scheme write) (scheme process-context) (tower threads) (srfi 18) (only (tower core) %import-modules))

(define (file name) (string->utf8 (string-append (cadr (command-line)) "/" name ".wasm")))
(define (twice x) (* 2 x))
(define kept (list 'program "string" 1.5))
(define (churn n)
  (let loop ((i 0) (l '())) (if (< i n) (loop (+ i 1) (if (= (remainder i 1000) 0) '() (cons (make-vector 4 i) l))) (length l))))
(define (call-with f) (+ 1 (f 4)))
(define words '(alpha beta #(gamma (delta . alpha))))
(define (kind-of x) (case x ((alpha) 1) ((beta gamma) 2) (else 3)))
(define (say . l) (for-each display l) (newline))

;; Not there: an error, and the next one tries again
(define (try name)
  (guard (e (#t (say name ": refused")))
    (%import-modules (list (file name)))
    (say name ": imported")))

(define turns 0)
(define done #f)
(define counter (thread-start! (make-thread (lambda () (let loop () (if (not done) (begin (set! turns (+ turns 1)) (thread-sleep! 0.001) (loop))))))))

;; Two threads ask for the same modules at the same time: each module runs once
(define others
  (map (lambda (i) (thread-start! (make-thread (lambda () (%import-modules (list (file "side") (file "second"))) (side-procedure i)))))
       (list 1 2)))
(for-each thread-join! others)
(set! done #t)
(thread-join! counter)
(say "other threads ran: " (> turns 0))
(say (side-procedure 20))
(second-check)
(try "no-such-module")
(try "no-such-module")
(try "foreign")
(try "side")
