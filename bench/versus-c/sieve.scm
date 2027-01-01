;; The primes below n: cross out all multiples.
(import (scheme base) (scheme write))

(define (primes n)
  (let ((prime? (make-bytevector n 1)))
    (do ((p 2 (+ p 1))) ((> (* p p) n))
      (if (= (bytevector-u8-ref prime? p) 1)
          (do ((k (* p p) (+ k p))) ((>= k n)) (bytevector-u8-set! prime? k 0))))
    (do ((k 2 (+ k 1))
         (count 0 (+ count (bytevector-u8-ref prime? k))))
        ((= k n) count))))

(do ((k 0 (+ k 1))) ((= k 100)) (primes 200000))
(display (primes 10000000))
(newline)
