;; r = a x + b y for whole vectors, and the dot product of r and x; again and again.
(import (scheme base) (scheme write) (srfi 160 f64) (tower vectors))

(define (combine! r a x b y) (each! r (x y) (+ (* a x) (* b y))))
(define (dot x y) (sum (x y) (* x y)))   ; in any order, says `sum'

(define (ramp n step)
  (let ((v (make-f64vector n)))
    (do ((i 0 (+ i 1))) ((= i n) v)
      (f64vector-set! v i (* step (inexact i))))))

(define (main n rounds)
  (let ((x (ramp n 0.001)) (y (ramp n -0.0005)) (r (make-f64vector n)))
    (do ((k 0 (+ k 1))
         (a 0.5 (begin (combine! r a x 0.25 y) (/ (dot r x) (dot x x)))))
        ((= k rounds) (display (round (* 1e6 a))) (newline)))))

(main 1000 60000)
