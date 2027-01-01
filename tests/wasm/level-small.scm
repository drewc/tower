;;; What --level small changes in the code: a function that is returned to tests for space only if the frame that it popped has not given
;;; back what it takes. run.sh compares with what the program prints without the level, and runs it with little memory, too.
(import (scheme base) (scheme write) (srfi 18))

(define (show . l) (for-each display l) (newline) (flush-output-port))

;; Procedures that return into more calls, which allocate and push again.
(define (pair-up a b) (cons a b))
(define (tree n)
  (if (= n 0) '()
      (let* ((left (tree (- n 1))) (right (tree (- n 1))))
        (pair-up left right))))
(define (size t) (if (pair? t) (+ 1 (size (car t)) (size (cdr t))) 0))
(define (chain n)                       ; what is returned to allocates more than its frame
  (if (= n 0) '()
      (let ((rest (chain (- n 1))))
        (list n (+ n 1) (+ n 2) (+ n 3) (+ n 4) (vector rest rest rest)))))
(define (depth x) (let loop ((x x) (n 0)) (if (pair? x) (loop (vector-ref (list-ref x 5) 0) (+ n 1)) n)))

(define kept (let loop ((i 0) (l '())) (if (= i 1000) l (loop (+ i 1) (cons i l)))))
(define (total l) (if (null? l) 0 (+ (car l) (total (cdr l)))))

(show (size (tree 16)))
(show (depth (chain 20000)))

;; Recursion to the end of memory: an error, and what there was before is as it was. run.sh gives it little memory.
(define (endless n) (let ((x (endless (+ n 1)))) (let ((y (pair-up x n))) (car y))))
(show (guard (e (#t "no more memory")) (if (endless 0) "returned")))
(show (total kept))
(show (size (tree 12)))

;; The interrupts of threads still come: the first one calls and returns without end, and the second must get its turn.
(define done #f)
(define (step x) (+ x 1))
(define (spin n) (if done (> n 0) (spin (step (step n)))))
(define other (thread-start! (make-thread (lambda () (set! done #t)))))
(show (spin 0))
(thread-join! other)
;; With the level, the library's arithmetic on what is not two fixnums is done by functions of the runtime (the program's own stays
;; inline): + as a value is the library's. The same results, the same errors. The huge and the tiny are flonums that are in a box.
(define numbers (vector 0 7 -3 2.5 -0.5 0. 1e300 -1e-300 +inf.0 +nan.0 123456789012345678901234567890 1/3 'no "none"))
(define (try f a b) (guard (e (#t "error")) (f a b)))
(define (row f i j)
  (if (< j (vector-length numbers))
      (begin (display (try f (vector-ref numbers i) (vector-ref numbers j))) (display " ") (row f i (+ j 1)))
      (newline)))
(define (rows f i) (if (< i (vector-length numbers)) (begin (row f i 0) (rows f (+ i 1)))))
(for-each (lambda (f) (rows f 0)) (list + - * / = < > <= >=))
(define times (vector-ref (vector *) 0))
(define (halves n) (if (= n 0) '() (cons (times n 0.5e300) (halves (- n 1)))))   ; boxes, and collections between them
(show (length (halves 100000)) " " (car (halves 3)))

(show "end")
