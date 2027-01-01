;; One merge sort for any order: points by x, by y, and by their distance from the origin.
(import (scheme base) (scheme write) (tower declare))

(define-record-type point (make-point x y) point? (x x) (y y))

(declare (inlining-limit 1000))          ; so each order gets a version of its own
(define (merge-sort v less?)
  (let ((n (vector-length v)))
    (let pass ((from (vector-copy v)) (to (make-vector n)) (width 1))
      (define (merge! low middle high)
        (let loop ((i low) (j middle) (k low))
          (cond ((= k high))
                ((and (< i middle) (or (= j high) (not (less? (vector-ref from j) (vector-ref from i)))))
                 (vector-set! to k (vector-ref from i))
                 (loop (+ i 1) j (+ k 1)))
                (else
                 (vector-set! to k (vector-ref from j))
                 (loop i (+ j 1) (+ k 1))))))
      (if (>= width n) from
          (do ((low 0 (+ low width width)))
              ((>= low n) (pass to from (* 2 width)))
            (merge! low (min n (+ low width)) (min n (+ low width width))))))))

(define (distance p) (+ (* (x p) (x p)) (* (y p) (y p))))

(define (by-x a b) (< (x a) (x b)))
(define (by-y a b) (< (y a) (y b)))
(define (by-distance a b) (< (distance a) (distance b)))

(define (random-points n)
  (define seed 42)
  (define (random) (set! seed (remainder (* seed 16807) 2147483647)) (- (remainder seed 20001) 10000))
  (let ((v (make-vector n)))
    (do ((i 0 (+ i 1))) ((= i n) v)
      (let* ((a (random)) (b (random))) (vector-set! v i (make-point a b))))))

(define (show v)                         ; a number that depends on the order
  (do ((i 0 (+ i 1))
       (sum 0 (remainder (+ (* sum 31) (* 3 (x (vector-ref v i))) (y (vector-ref v i)) 100000) 1000000007)))
      ((= i (vector-length v)) (display sum) (newline))))

(let ((points (random-points 200000)))
  (show (merge-sort points by-x))
  (show (merge-sort points by-y))
  (show (merge-sort points by-distance)))
