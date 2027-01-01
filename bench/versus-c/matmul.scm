;; The product of two square matrices, stored row by row.
(import (scheme base) (scheme write) (srfi 160 f64))

(define (matrix n f)
  (let ((m (make-f64vector (* n n))))
    (do ((i 0 (+ i 1))) ((= i n) m)
      (do ((j 0 (+ j 1))) ((= j n))
        (f64vector-set! m (+ (* i n) j) (f i j))))))

(define (matmul a b n)
  (let ((c (make-f64vector (* n n))))
    (do ((i 0 (+ i 1))) ((= i n) c)
      (do ((k 0 (+ k 1))) ((= k n))
        (let ((x (f64vector-ref a (+ (* i n) k))) (row (* i n)) (other (* k n)))
          (do ((j 0 (+ j 1))) ((= j n))
            (f64vector-set! c (+ row j)
              (+ (f64vector-ref c (+ row j)) (* x (f64vector-ref b (+ other j)))))))))))

(define (trace m n)
  (do ((i 0 (+ i 1)) (sum 0.0 (+ sum (f64vector-ref m (* i (+ n 1)))))) ((= i n) sum)))

(let* ((n 500)
       (a (matrix n (lambda (i j) (/ 1.0 (inexact (+ i j 1))))))
       (b (matrix n (lambda (i j) (inexact (- i j))))))
  (display (round (* 1e6 (trace (matmul a b n) n))))
  (newline))
