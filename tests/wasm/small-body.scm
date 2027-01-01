;; What small.scm and small-c.scm run.
(define (show . l) (for-each (lambda (x) (write x) (display " ")) l) (newline))
;; optional arguments
(define (opt a . rest)
  (let ((b (if (pair? rest) (car rest) 10)) (c (if (and (pair? rest) (pair? (cdr rest))) (cadr rest) 100)))
    (+ a b c)))
(show (opt 1) (opt 1 2) (opt 1 2 3) (apply opt '(1 2 3 4)))
(define several (case-lambda ((a) (list a)) ((a b) (list b a)) ((a . r) (cons a r))))
(show (several 1) (several 1 2) (several 1 2 3))
;; numbers that may be flonums, outside of loops and inside of them
(define (mix a b) (* (+ a b) (- a b)))
(show (mix 3 2) (mix 3.5 2) (mix 1/2 1/3) (mix 100000000000 1.5))
(define (norm v)
  (let loop ((i 0) (s 0))
    (if (= i (vector-length v)) (sqrt s) (loop (+ i 1) (+ s (* (vector-ref v i) (vector-ref v i)))))))
(show (norm (vector 3 4)) (norm (vector 1.5 2 2.5)) (norm (vector)))
;; a loop whose first round would be made apart
(define (sum v) (let loop ((i 0) (s 0)) (if (< i (bytevector-length v)) (loop (+ i 1) (+ s (bytevector-u8-ref v i))) s)))
(show (sum (make-bytevector 1000 7)) (sum (bytevector)))
(show (guard (c ((error-object? c) (error-object-message c))) (norm 5)))
