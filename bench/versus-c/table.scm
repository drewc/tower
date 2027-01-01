;; A hash table with numbers as keys, open addressing: how often does each number occur?
(import (scheme base) (scheme write))

(define size 262144)                     ; a power of 2

(define (count! keys counts key)
  (let probe ((i (remainder (* key 40503) size)))
    (let ((found (vector-ref keys i)))
      (cond ((eqv? found key) (vector-set! counts i (+ (vector-ref counts i) 1)))
            ((not found) (vector-set! keys i key) (vector-set! counts i 1))
            (else (probe (remainder (+ i 1) size)))))))

(let ((keys (make-vector size #f)) (counts (make-vector size 0)))
  (do ((k 0 (+ k 1)) (x 42 (remainder (* x 16807) 2147483647))) ((= k 5000000))
    (count! keys counts (remainder x 150001)))
  (do ((i 0 (+ i 1))
       (different 0 (if (vector-ref keys i) (+ different 1) different))
       (most 0 (max most (vector-ref counts i))))
      ((= i size) (display (list different most)) (newline))))
