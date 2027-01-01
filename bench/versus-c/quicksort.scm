;; Sort a vector of fixnums in place.
(import (scheme base) (scheme write))

(define (sort! v low high)
  (if (< low high)
      (let ((pivot (vector-ref v (quotient (+ low high) 2))))
        (let loop ((i low) (j high))
          (cond ((< (vector-ref v i) pivot) (loop (+ i 1) j))
                ((> (vector-ref v j) pivot) (loop i (- j 1)))
                ((< i j)
                 (let ((x (vector-ref v i)))
                   (vector-set! v i (vector-ref v j))
                   (vector-set! v j x)
                   (loop (+ i 1) (- j 1))))
                (else
                 (sort! v low (if (= i j) (- i 1) j))
                 (sort! v (if (= i j) (+ i 1) i) high)))))))

(define (random-vector n)
  (let ((v (make-vector n)))
    (do ((i 0 (+ i 1)) (x 42 (remainder (* x 16807) 2147483647))) ((= i n) v)
      (vector-set! v i x))))

(define (checksum v)                     ; depends on the order
  (do ((i 0 (+ i 1))
       (sum 0 (remainder (+ (* sum 31) (vector-ref v i)) 1000000007)))
      ((= i (vector-length v)) sum)))

(let ((v (random-vector 1500000)))
  (sort! v 0 (- (vector-length v) 1))
  (display (checksum v))
  (newline))
