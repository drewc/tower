;; Procedures with captured variables that call something unknown and then themselves: for the segment behind the call they are loops
;; (`know-self!' in src/cut.scm), if they call themselves with their own closure. To be run with -DCHECK_HEAP and small blocks.

(define rounds (let ((args (command-line))) (if (null? args) 100000 (string->number (car args)))))
(define (check what a b) (if (not (equal? a b)) (begin (print "FAILED: " what ": " a ", wanted " b) (exit 1))))
(define (opaque f) (vector-ref (vector f f) 0))
(define less? (opaque (lambda (a b) (< a b))))
(define pair (opaque (lambda (a b) (list a b))))                    ; allocates

;; Two loops of quicksort's kind: the usual case.
(define (count-up v limit)
  (define (up i) (let ((i (+ i 1))) (if (and (< i (vector-length v)) (less? (vector-ref v i) limit)) (up i) i)))
  (up -1))
(define (iota* n) (let loop ((i (- n 1)) (l '())) (if (< i 0) l (loop (- i 1) (cons i l)))))
(define numbers (list->vector (iota* 1000)))
(check "count-up" (map (lambda (limit) (count-up numbers limit)) '(0 1 17 999 5000)) '(0 1 17 999 1000))

;; Not itself, but another closure of the same procedure: that one has other variables.
(define (make-stepper step other)
  (define (go n sum) (if (< n 1) (list step sum) (if (less? n 3) ((opaque other) n sum) (go (- n 1) (+ sum step)))))
  go)
(define ones (make-stepper 1 (lambda (n sum) (list 'end n sum))))
(define tens (make-stepper 10 (lambda (n sum) (ones n sum))))
(check "steppers" (list (ones 10 0) (tens 10 0)) '((end 2 8) (end 2 80)))
(define (twice step)
  (define (go n sum next) (let ((sum (car (pair (+ sum step) n)))) (cond ((< n 1) (list step sum)) (next (next (- n 1) sum #f)) (else (go (- n 1) sum #f)))))
  go)
(check "another closure of the same procedure" ((twice 1) 6 0 (twice 100)) '(100 601))

;; It takes space in each round, more than the frame that it pops; many captured variables; a frame that changes its size.
(define (collect a b c d e f)
  (define (go n l) (if (= n 0) l (let ((p (pair n a))) (if (less? (car p) 5) (go (- n 1) (cons (list b c d e f p) l)) (go (- n 1) (cons p l))))))
  go)
(define collected ((collect 1 2 3 4 5 6) rounds '()))
(check "collect" (list (length collected) (car collected) (list-ref collected 4) (list-ref collected (- rounds 1)))
       (list rounds '(2 3 4 5 6 (1 1)) '(5 1) (list rounds 1)))

;; Flonums, in variables of C and captured; the join gets one of two kinds of number.
(define (halve limit scale)
  (define (go x n) (let* ((y (* x scale)) (z (if (less? y 1.) (+ y 1.) y))) (if (less? limit z) (go z (+ n 1)) (list n z))))
  go)
(check "flonums" ((halve 3. .5) 1000. 0) '(8 1.953125))

;; Its own variable is changed, by itself and from outside.
(define (counter)
  (define n 0)
  (define (go k) (set! n (+ n 1)) (if (less? k 1) n (go (- k (car (pair 1 n))))))
  go)
(define c (counter))
(check "a variable that changes" (let* ((a (c 10)) (b (c 10))) (list a b)) '(11 22))

;; A continuation from the middle of the loop, entered again.
(define saved #f)
(define (sum-with k0)
  (define (go n sum) (let ((m (call/cc (lambda (k) (if (= n k0) (set! saved k)) (car (pair n 0)))))) (if (less? n 1) sum (go (- n 1) (+ sum m)))))
  go)
(define entered 0)
(define result ((sum-with 5) 10 0))
(set! entered (+ entered 1))
(if (< entered 4) (saved (* 1000 entered)))
(check "entered again" (list entered result) '(4 3050))

;; Deep below other calls, and until somebody interrupts.
(define (deep n) (if (= n 0) (count-up numbers 700) (+ 1 (deep (- n 1)))))
(check "deep" (deep rounds) (+ rounds 700))
(define (spin limit) (define (go i) (if (less? i limit) (go (+ i 1)) i)) (go 0))
(check "long" (map thread-join (map (lambda (i) (spawn (lambda () (spin (* 100 rounds))))) '(1 2 3))) (list (* 100 rounds) (* 100 rounds) (* 100 rounds)))
(print "procedures that call themselves behind a call: ok")
