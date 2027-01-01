;;; Flonums that are held as doubles, and where they become words again: loops, calls, closures, records, traps.
(include "check.scm")

;; Values that nothing is known of at compile time: globals that are set.
(define one 1.) (set! one 1.)
(define zero 0.) (set! zero 0.)
(define five 5) (set! five 5)
(define minus-five -5) (set! minus-five -5)
(define nil 0) (set! nil 0)
(define big 1000000000000) (set! big 1000000000000)
(define huge 9007199254740993) (set! huge 9007199254740993)
(define sym 'a) (set! sym 'a)

(define (flonum-only? x) (and (flonum? x) (not (fixnum? x))))

;; Loops.
(define (swap n)
  (let loop ((i 0) (a one) (b 2.))
    (if (= i n) (list a b) (loop (+ i 1) (+ b 0.) (+ a 0.)))))
(check (swap 3) '(2. 1.))
(check (swap 4) '(1. 2.))

(define (clash n)                       ; a flonum variable goes to a parameter that is a word, in the same jump
  (let loop ((i 0) (w #f) (a one))
    (if (= i n) (list w a) (loop (+ i 1) a (+ a 1.)))))
(check (clash 3) '(3. 4.))

(define (double-it x) (* x 2.))
(define (across n)                      ; live across a call inside a loop
  (let loop ((i 0) (a one) (s 0.))
    (if (= i n) s (let ((d (double-it a))) (loop (+ i 1) (+ a 1.) (+ s (+ d a)))))))
(check (across 3) 18.)

(define (again)
  (let* ((k #f) (count 0) (results '()))
    (let ((a (+ one 0.5)))
      (let ((v (call/cc (lambda (c) (set! k c) 1.))))
        (set! results (cons (+ a v) results))))
    (set! count (+ count 1))
    (if (< count 3) (k (fixnum->flonum count)) (reverse results))))
(check (again) '(2.5 2.5 3.5))

;; Ways out: the whole number 3. must stay a flonum.
(define three (lambda () (+ one 2.)))
(define escaped #f)
(define (identity x) x)
(define (escapes)
  (let ((x (+ one 2.)))
    (let ((v (make-vector 2 0)))
      (vector-set! v 0 x)
      (set! escaped x)
      (list (car (cons x 1)) (vector-ref v 0) ((lambda () x)) escaped (apply identity (list x)) (identity x)
            (vector-ref (vector x) 0) (three)))))
(check (map flonum-only? (escapes)) '(#t #t #t #t #t #t #t #t))
(check (escapes) '(3. 3. 3. 3. 3. 3. 3. 3.))

;; Flonums from fixnums.
(check (+ (* five minus-five) 0.5) -24.5)
(check (flonum-only? (* (* nil minus-five) 1.)) #t)
(check (eqv? (+ (* nil minus-five) zero) 0.) #t)
(check-error (+ (* big big) 0.5) "overflow")
(check (+ (/ (+ five 1) 3) 0.) 2.)
(check (flonum-only? (+ (/ (+ five 1) 3) 0.)) #t)
(check (+ (/ 1 (- five 2)) 0.) (/ 1. 3.))
(check (+ huge 0.) 9007199254740992.)

;; Signs of zero, NaN, infinities.
(define nan (/ zero zero))
(define inf (/ one zero))
(check (eqv? (- zero) -0.) #t)
(check (eqv? (- zero) 0.) #f)
(check (/ one (- zero)) (/ -1. zero))
(check (= nan nan) #f)
(check (eqv? nan nan) #t)
(check (let ((x (* nan one))) (list (= x x) (eqv? x x))) '(#f #t))     ; eq? of NaN differs: a box in C
(check (let ((x (+ one 0.))) (list (eq? x x) (eq? x 1.) (eq? x one))) '(#t #t #t))
(check (< (- inf) zero inf) #t)
(check (list (if (* zero one) 1 2) (if (* nan one) 1 2)) '(1 1))

;; Errors, the same as from C.
(check-error (+ (+ one 0.5) sym) "+")
(check-error (< sym (+ one 0.5)) "<")
(check-error (flsqrt 4) "flsqrt")
(check-error (f64vector-set! (make-f64vector 2 0.) 0 1) "f64vector-set!")
(check (flsqrt (+ one 3.)) 2.)
(check (flonum->fixnum (* one 7.5)) 7)
(check (let ((x (+ one 0.))) (list (flonum-high x) (flonum-low x))) '(1072693248 0))

;; Vectors and records.
(define (vectors n)
  (let ((v (make-f64vector n 0.)))
    (do ((i 0 (+ i 1))) ((= i n)) (f64vector-set! v i (fixnum->flonum i)))
    (let loop ((i 0) (s 0.))
      (if (= i n) (list s (f64vector-ref v 2)) (loop (+ i 1) (+ s (f64vector-ref v i)))))))
(check (vectors 4) '(6. 2.))

(define-record ball name x y count)
(define (roll n)
  (let ((b (make-ball "b" (+ one 0.) 2. 0)))
    (do ((i 0 (+ i 1))) ((= i n))
      (set-ball-x! b (+ (ball-x b) (ball-y b)))
      (set-ball-y! b (* (ball-y b) 1.))
      (set-ball-count! b (+ (ball-count b) 1)))
    b))
(check (let ((b (roll 3))) (list (ball-name b) (ball-x b) (ball-y b) (ball-count b))) '("b" 7. 2. 3))
(check (map flonum-only? (let ((b (roll 0))) (list (ball-x b) (ball-y b)))) '(#t #t))
(write (roll 2)) (newline)

;; A fixnum beyond 2^53 against a flonum: both as doubles, as in C.
(define big-fixnum 9007199254740993) (set! big-fixnum 9007199254740993)
(define big-flonum 9007199254740992.) (set! big-flonum 9007199254740992.)
(check (list (= big-fixnum big-flonum) (> big-fixnum big-flonum) (= big-flonum big-fixnum)) '(#t #f #t))

;; A continuation entered again inside a recursion that builds a list: the list returned before stays as it was.
(define (my-map f l) (if (null? l) '() (cons (f (car l)) (my-map f (cdr l)))))
(define again #f)
(define returned #f)
(define (twice)
  (let ((l (my-map (lambda (x) (call/cc (lambda (c) (if (= x 2) (set! again c)) x))) '(1 2 3))))
    (if returned
        (list returned l)
        (begin (set! returned l) (set-car! l 'changed) (again 20)))))
(check (twice) '((changed 2 3) (1 20 3)))

(finish)
