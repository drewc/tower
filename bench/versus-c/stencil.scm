;; Heat spreads over a plate: each point becomes the mean of itself and its four neighbours.
(import (scheme base) (scheme write) (srfi 160 f64))

(define (spread! new old n)
  (do ((i 1 (+ i 1))) ((= i (- n 1)))
    (let ((row (* i n)))
      (do ((j 1 (+ j 1))) ((= j (- n 1)))
        (let ((at (+ row j)))
          (f64vector-set! new at
            (* 0.2 (+ (f64vector-ref old at)
                      (f64vector-ref old (- at 1)) (f64vector-ref old (+ at 1))
                      (f64vector-ref old (- at n)) (f64vector-ref old (+ at n))))))))))

(define (plate n)                        ; hot on one side
  (let ((p (make-f64vector (* n n) 0.0)))
    (do ((i 0 (+ i 1))) ((= i n) p) (f64vector-set! p i 100.0))))

(let* ((n 256) (a (plate n)) (b (plate n)))
  (do ((k 0 (+ k 1))) ((= k 800)) (spread! b a n) (spread! a b n))
  (display (round (* 1e6 (f64vector-ref a (+ (* 10 n) 100)))))
  (newline))
