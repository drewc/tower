;; The longest of all Collatz sequences that start below n, on all cores: a thread for each part, and the scheduler does the rest.
(import (scheme base) (scheme write) (tower threads) (tower declare))
(declare (fixnum))                       ; an error if a number gets larger

(define (steps n)
  (let loop ((n n) (k 0))
    (cond ((= n 1) k)
          ((even? n) (loop (quotient n 2) (+ k 1)))
          (else (loop (+ (* 3 n) 1) (+ k 1))))))

(define (longest from to)
  (do ((n from (+ n 1)) (most 0 (max most (steps n)))) ((= n to) most)))

(define (parts size n)
  (if (>= size n) '() (cons (future (longest (- n size) n)) (parts size (- n size)))))

(display (apply max (map touch (parts 5000 6000001))))
(newline)
