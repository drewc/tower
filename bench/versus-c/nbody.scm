;; Seven bodies that attract each other.
(import (scheme base) (scheme inexact) (scheme write))

(define-record-type body (make-body x y z u v w mass) body?
  (x x set-x!) (y y set-y!) (z z set-z!)
  (u u set-u!) (v v set-v!) (w w set-w!)
  (mass mass))

(define (attract! a b dt)
  (let* ((dx (- (x a) (x b))) (dy (- (y a) (y b))) (dz (- (z a) (z b)))
         (d2 (+ (* dx dx) (* dy dy) (* dz dz)))
         (pull (/ dt (* d2 (sqrt d2))))
         (pa (* pull (mass a))) (pb (* pull (mass b))))
    (set-u! a (- (u a) (* dx pb))) (set-v! a (- (v a) (* dy pb))) (set-w! a (- (w a) (* dz pb)))
    (set-u! b (+ (u b) (* dx pa))) (set-v! b (+ (v b) (* dy pa))) (set-w! b (+ (w b) (* dz pa)))))

(define (move! b dt)
  (set-x! b (+ (x b) (* dt (u b))))
  (set-y! b (+ (y b) (* dt (v b))))
  (set-z! b (+ (z b) (* dt (w b)))))

(define (step! bodies dt)
  (let ((n (vector-length bodies)))
    (do ((i 0 (+ i 1))) ((= i n))
      (do ((j (+ i 1) (+ j 1))) ((= j n))
        (attract! (vector-ref bodies i) (vector-ref bodies j) dt)))
    (vector-for-each (lambda (b) (move! b dt)) bodies)))

(define (planet k)                       ; the first one is the sun
  (let ((r (inexact (* k k))))
    (make-body r (* 0.1 r) (* 0.01 r) 0.0 (if (= k 0) 0.0 (/ 6.0 (inexact k))) 0.0 (if (= k 0) 40.0 0.001))))

(let ((bodies (vector-map planet #(0 1 2 3 4 5 6))))
  (do ((k 0 (+ k 1))) ((= k 400000)) (step! bodies 0.001))
  (vector-for-each (lambda (b) (display (round (* 1e6 (x b)))) (newline)) bodies))
