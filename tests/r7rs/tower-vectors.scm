;; (tower vectors), and (declare (any-order)): sums side by side, src/counted.scm. All sums here are exact in any order, or it does not matter: nan.
(import (scheme base) (scheme inexact) (scheme write) (srfi 160 f64) (tower vectors) (tower declare) (tower threads) (check))

(define (numbers n from by) (f64vector-unfold (lambda (i seed) (values (/ (inexact (- (modulo (* (+ i from) by) 101) 50)) 8.0) seed)) n 0))
(define (elements v) (f64vector->list v))
(define (add l) (let loop ((l l) (s 0.0)) (if (null? l) s (loop (cdr l) (+ s (car l))))))
(define (fails? f) (call/cc (lambda (k) (with-exception-handler (lambda (e) (k #t)) (lambda () (f) #f)))))
(define sizes '(0 1 2 3 15 16 17 31 32 33 100 1023 1024 1025 1039 1040 1041 5000))

(for-each
 (lambda (n)
   (let* ((x (numbers n 1 37)) (y (numbers n 5 29)) (lx (elements x)) (ly (elements y)) (a 1.5) (b (list 2)))
     (check (elements (each (x y) (+ (* a x) y))) => (map (lambda (x y) (+ (* 1.5 x) y)) lx ly))
     (check (elements (each (x) (* (car b) x))) => (map (lambda (x) (* 2 x)) lx))        ; an exact number, and in memory
     (check (elements (each ((p x) (q (each (y) (* y y)))) (if (< p q) p q))) => (map (lambda (p q) (min p (* q q))) lx ly))
     (check (sum (x) x) => (add lx))
     (check (sum (x y) (* x y)) => (add (map * lx ly)))
     (check (sum ((p x) (q x)) (if (< p 0.0) (- q) q)) => (add (map abs lx)))
     (check (elements x) => lx)
     (let ((z (f64vector-copy x))) (check (eq? z (each! z (z y) (- z y))) => #t) (check (elements z) => (map - lx ly)))
     (let ((z (f64vector-copy x))) (each! z ((p z) (q z)) (* p q)) (check (elements z) => (map * lx lx)))
     (check (fails? (lambda () (each (x (y (numbers (+ n 1) 0 1))) (+ x y)))) => #t)
     (check (fails? (lambda () (sum (x (y (numbers (+ n 1) 0 1))) (+ x y)))) => #t)
     (check (fails? (lambda () (each! (make-f64vector (+ n 1)) (x) x))) => #t)))
 sizes)
(check (fails? (lambda () (each ((x (vector 1. 2.))) x))) => #t)
(check (fails? (lambda () (each ((x (f64vector 1. 2.))) 'a))) => #t)

;; Loops with the declaration, and the same without it.
(define-syntax both
  (syntax-rules ()
    ((_ (v ...) (d ...) (arg ...) body)
     (let ((with (lambda (v ...) (declare d ...) body)) (without (lambda (v ...) body)))
       (check (with arg ...) => (without arg ...))))))
(define (ones n) (let ((v (make-f64vector n 1.0))) (do ((i 0 (+ i 1))) ((= i n) v) (f64vector-set! v i (case (modulo i 9) ((0) 2.0) ((3) 0.5) ((5) -1.0) ((7) -1.0) (else 1.0))))))
(for-each
 (lambda (n)
   (let ((x (numbers n 1 37)) (y (numbers n 5 29)) (o (ones n)))
     (both (x) ((any-order)) (x) (do ((i 0 (+ i 1)) (s 0.0 (+ s (f64vector-ref x i)))) ((= i (f64vector-length x)) s)))
     (both (x) ((any-order)) (x) (do ((i 0 (+ i 1)) (s 0 (+ s (f64vector-ref x i)))) ((= i (f64vector-length x)) s)))          ; starts with an exact 0
     (both (x) ((any-order +)) (x) (do ((i 0 (+ i 1)) (s 10.0 (- s (f64vector-ref x i)))) ((= i (f64vector-length x)) s)))
     (both (x y) ((any-order)) (x y) (do ((i 0 (+ i 1)) (s 1.0 (+ s (f64vector-ref x i) (* 2.0 (f64vector-ref y i)) 1.0))) ((= i (f64vector-length x)) s)))
     (both (o) ((any-order *)) (o) (do ((i 0 (+ i 1)) (p 3.0 (* p (f64vector-ref o i)))) ((= i (f64vector-length o)) p)))
     (both (o) ((any-order *)) (o) (do ((i 0 (+ i 1)) (p 3.0 (* p (f64vector-ref o i))) (s 0.0 (+ s (f64vector-ref o i)))) ((= i (f64vector-length o)) (list p s))))
     (both (o) ((any-order)) (o) (do ((i 0 (+ i 1)) (p 3.0 (* p (f64vector-ref o i))) (s 0.0 (+ s (f64vector-ref o i)))) ((= i (f64vector-length o)) (list p s))))
     (both (x) ((any-order)) (x) (do ((i 0 (+ i 1)) (s 0.0 (if (< (f64vector-ref x i) 1.0) (+ s (f64vector-ref x i)) s))) ((= i (f64vector-length x)) s)))
     (both (x) ((any-order)) (x) (do ((i 0 (+ i 1)) (s 0.0 (+ s (f64vector-ref x i))) (most -1e9 (if (< most s) s most))) ((= i (f64vector-length x)) (list s most))))     ; the order is seen
     (both (x) ((any-order)) (x) (do ((i 0 (+ i 1)) (s 0.0 (- (f64vector-ref x i) s))) ((= i (f64vector-length x)) s)))         ; no sum
     (both (x) ((any-order)) (x) (do ((i 0 (+ i 1)) (s 0.0 (+ (* 0.5 s) (f64vector-ref x i)))) ((or (= i 40) (= i (f64vector-length x))) s)))
     (both (x) ((any-order)) (x) (do ((i 0 (+ i 1)) (s 0.0 (+ s s (f64vector-ref x i)))) ((or (= i 30) (= i (f64vector-length x))) s)))
     (both (x) ((any-order)) (x) (do ((i 0 (+ i 1)) (s 0.0 (* 2.0 (+ s (f64vector-ref x i))))) ((or (= i 30) (= i (f64vector-length x))) s)))
     (both (x) ((any-order)) (x) (do ((i (- (f64vector-length x) 1) (- i 3)) (k 0 (+ k 1)) (s 0.0 (+ s (f64vector-ref x i)))) ((< i 0) (list k s))))
     (both (x) ((any-order)) ((f64vector-copy x)) (do ((i 0 (+ i 1)) (s 0.0 (+ s (f64vector-ref x i)))) ((= i (f64vector-length x)) (list s x)) (f64vector-set! x i 1.0)))
     (both (l) ((any-order)) ((elements x)) (let loop ((l l) (s 0.0)) (if (null? l) s (loop (cdr l) (+ s (car l))))))
     (both (v) ((any-order)) ((f64vector->vector x)) (do ((i 0 (+ i 1)) (s 0.0 (+ s (vector-ref v i)))) ((= i (vector-length v)) s)))
     (both (n) ((any-order)) (n) (do ((i 0 (+ i 1)) (s 0 (+ s i))) ((= i n) s)))
     (both (n) ((any-order)) (n) (do ((i 0 (+ i 1)) (p 1 (* p (+ i 1)))) ((or (= i 30) (= i n)) p)))))
 sizes)
;; -0. and what is no number
(define (total v s) (declare (any-order)) (do ((i 0 (+ i 1)) (s s (+ s (f64vector-ref v i)))) ((= i (f64vector-length v)) s)))
(for-each
 (lambda (n)
   (check (total (make-f64vector n -0.0) -0.0) => -0.0)
   (check (total (make-f64vector n -0.0) 0.0) => 0.0)
   (let ((v (make-f64vector (+ n 1) 1.0)))
     (f64vector-set! v (quotient n 2) +inf.0) (check (total v 0.0) => +inf.0)
     (f64vector-set! v n -inf.0) (check (nan? (total v 0.0)) => #t)
     (f64vector-set! v n +nan.0) (check (nan? (total v 0.0)) => #t)))
 (cdr sizes))
(define (one-by-one v) (do ((i 0 (+ i 1)) (s 0.0 (+ s (f64vector-ref v i)))) ((= i (f64vector-length v)) s)))
(check (one-by-one (f64vector-unfold (lambda (i seed) (values (if (= i 0) 1e16 1.0) seed)) 5000 0)) => 1e16)      ; not declared: as written

;; Two threads, and long vectors: each lets the other one run.
(let* ((x (make-f64vector 300000 1.0)) (stop #f)
       (t (spawn (lambda () (let again ((n 0)) (if stop n (begin (sum (x) (* x x)) (each! x (x) (+ x 0.0)) (again (+ n 1)))))))))
  (sleep 0.02) (set! stop #t)
  (check (> (thread-join t) 0) => #t))
(finish)
