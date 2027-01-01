;;; The cold file and a call from JavaScript (--cold): a procedure that JavaScript calls during a call cannot wait. If the file can be had at once
;;; it is loaded; else the call raises an error that names the procedure, and the program goes on. The length of the argument is the number:
;;; recorded with "r", which does not come to the cold procedures.
(define-host (call-it (f (function (int) int)) (n int)) int calls-back (js "f(n)"))

(define (warm x) (+ x 1))
(define (cold-one x) (let loop ((i 0) (a 0)) (if (< i x) (loop (+ i 1) (+ a 10)) a)))
(define (cold-two x) (let loop ((i 0) (a 0)) (if (< i x) (loop (+ i 1) (+ a 100)) a)))
(define (pick x) (if (> x 5) (cold-one x) (warm x)))

(define (show x) (write x) (newline))
;; The procedure that JavaScript gets and the one that catches are in the profile; what they call may not be.
(define (through-javascript n)
  (try (lambda () (call-it (lambda (n) (pick n)) n)) condition->string))

(define n (string-length (car (command-line))))
(show (through-javascript n))           ; with 8, cold-one is the first that is needed of the second file
(if (> n 5) (show (cold-two 3)))        ; outside a call we can wait
(show (through-javascript n))
(exit 0)
