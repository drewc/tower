;;; The static data that only cold code leads to is in the cold file (--cold, docs/SIDE-MODULES.md). With an argument all procedures run,
;;; else few, for the recording. Collections before the cold file is there and after, with its constants in use.
(import (scheme base) (scheme write) (scheme process-context) (scheme cxr))

(define (show x) (write x) (newline))
(define (churn)
  (let loop ((i 0) (keep '()))
    (if (< i 300000)
        (loop (+ i 1) (if (= 0 (remainder i 1000)) (cons (make-vector 16 i) keep) keep))
        (length keep))))

;; constants of every kind, in procedures that the recording may not see
(define (constants)
  (list "a string that only cold code has" '(quoted (list 1.5e300 123456789012345678901234567890 #\x "in a list" #t))
        '#(1 2 #(3 "in a vector")) 'a-symbol-of-cold-code 3.25 -7/3 #u8(1 2 3 250)))
(define (same-symbol?) (eq? (string->symbol "a-symbol-of-cold-code") (list-ref (constants) 3)))
(define (nested) (lambda (n) (cons '(a constant of a closure "of cold code") n)))
;; held by data of the program, so its caller does not know it
(define (twice x) (* 2 x))
(define (rest . l) (cons 'rest-of-cold l))
(define (clauses n) (case n ((0) "zero from a clause") ((1) '(one)) (else 'more)))
(define table (vector twice rest clauses constants))
(define (through-table)
  (list ((vector-ref table 0) 21) ((vector-ref table 1) 1 2) (apply (vector-ref table 1) '(3 4)) (map (vector-ref table 2) '(0 1 2))))
;; each only from another cold one
(define (chain-end) '(the end of a chain "of cold procedures"))
(define (chain-middle) (map (lambda (f) (f)) (list chain-end)))
(define (chain) (chain-middle))

(define (all)
  (show (churn))                      ; nothing of the second file is there yet, if nothing above needed it
  (show (through-table))
  (define kept (constants))
  (define closure ((nested) 5))
  (show (churn))
  (show kept)
  (show closure)
  (show (same-symbol?))
  (show (chain))
  (show (churn))
  (show (equal? kept (constants)))
  (show (eq? (car kept) (car (constants)))))

(show (churn))
(if (> (length (command-line)) 1) (all))
(show 'done)
