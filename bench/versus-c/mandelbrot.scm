;; How many points of a grid stay near the origin for 200 rounds of z = z^2 + c?
(import (scheme base) (scheme write))

(define (stays? cx cy)
  (let loop ((x 0.0) (y 0.0) (k 0))
    (or (= k 200)
        (let ((xx (* x x)) (yy (* y y)))
          (and (<= (+ xx yy) 4.0)
               (loop (+ (- xx yy) cx) (+ (* 2.0 x y) cy) (+ k 1)))))))

(define (count n)
  (let ((step (/ 3.0 (inexact n))))
    (do ((i 0 (+ i 1))
         (total 0 (do ((j 0 (+ j 1))
                       (sum total (if (stays? (- (* step (inexact j)) 2.0) (- (* step (inexact i)) 1.5)) (+ sum 1) sum)))
                      ((= j n) sum))))
        ((= i n) total))))

(display (count 700))
(newline)
