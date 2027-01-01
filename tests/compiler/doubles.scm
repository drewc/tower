;; Doubles as parameters and results of direct functions and leaves (src/doubles.scm), and all that makes the guess wrong: fixnums where flonums are
;; meant, flonums that need a box, nan with any bits, errors, stops with doubles in frames, effects before and after. Prints nothing but the last line if good.

(define failures 0)
(define (same? a b)                      ; bit by bit
  (cond ((and (flonum? a) (flonum? b)) (and (= (flonum-high a) (flonum-high b)) (= (flonum-low a) (flonum-low b))))
        ((and (pair? a) (pair? b)) (and (same? (car a) (car b)) (same? (cdr a) (cdr b))))
        (else (equal? a b))))
(define (check name got wanted)
  (if (not (same? got wanted))
      (begin (set! failures (+ failures 1)) (write (list name 'got got 'wanted wanted)) (newline))))
(define (message thunk) (try thunk condition->string))

;; Known only at run time.
(define inputs (map string->number '("1." "-0." "1e300" "1e-300" "2.5" "0.")))
(define one (list-ref inputs 0))
(define minus-zero (list-ref inputs 1))
(define huge (list-ref inputs 2))
(define tiny (list-ref inputs 3))
(define zero (list-ref inputs 5))
(define infinite (/ one zero))
(define nan (- infinite infinite))
(define strange (make-flonum 2146959360 (string->number "12345")))         ; nans with other bits
(define negative (make-flonum 4294443008 (string->number "77")))
(define specials (list minus-zero infinite (- infinite) nan strange negative huge tiny 2.5))

;; ---- A recursion that is a tree, with doubles in and out, and in frames
(define (fibfp n) (if (< n 2.) n (+ (fibfp (- n 1.)) (fibfp (- n 2.)))))
(check 'fibfp (map fibfp (list 20. 20 1 1. 2)) '(6765. 6765. 1 1. 1.))
(check 'fibfp-error (message (lambda () (fibfp 'a))) "<: not both numbers: a 2.0")
(define (leaves x d) (if (= d 0) x (let ((a (leaves x (- d 1))) (b (leaves x (- d 1)))) (if (= d 1) a (if (= d 3) b a)))))
(define (tree x y d)                     ; y and a wait in frames, whatever their bits are
  (if (= d 0) (* x 1.)
      (let* ((a (tree y x (- d 1))) (b (tree x y (- d 1)))) (if (< d 0) (+ a b y) (if (= 0 (remainder d 2)) a (* 1. b))))))
(check 'specials (map (lambda (x) (tree x x 6)) specials) (map (lambda (x) (* x 1.)) specials))
(check 'words (map (lambda (x) (leaves x 5)) (cons 'a (cons 7 specials))) (cons 'a (cons 7 specials)))
(check 'fixnums (list (tree 3 4. 5) (tree 3. 4 5) (tree 3 4 4)) (list 3. 3. 3.))

;; A test for a fixnum, and calls that pass one where flonums are meant.
(define (asks x n) (if (fixnum? x) (+ x 1) (if (= n 0) (* x 1.) (+ (asks (* x 1.) (- n 1)) (asks (- x 1.) (- n 1))))))
(check 'asks (list (asks 1. 3) (asks 1 3)) '(-4. 2))
;; The same where x is a double in the function, as it computes with x before the test, and the way for fixnums does not need the word.
(define (asks-later x n)
  (let ((y (* x 2.)))
    (if (fixnum? x) (- y 100.) (if (= n 0) y (+ (asks-later y (- n 1)) (asks-later (- x 1.) (- n 1)))))))
(check 'asks-later (list (asks-later 1. 0) (asks-later 1. 1) (asks-later 1. 3) (asks-later 1 3)) '(2. 4. 16. -98.))
(define (passes x n) (if (= n 0) (* x 1.) (+ (passes (* x 1.) (- n 1)) (passes n (- n 1)))))
(check 'passes (list (passes 1. 1) (passes 1. 2) (passes .5 3)) '(2. 5. 11.5))

;; Deep: it stops for want of space, with a double in each frame, and each may need a box.
(define (sum-up x n) (if (= n 0) (* x 0.) (let ((rest (sum-up (+ x 1.) (- n 1)))) (if (= n -1) (sum-up x 0) (+ rest x)))))
(define (far x n) (if (= n 0) 1. (let ((a (far x (- n 1)))) (if (= n -1) (far x 0) (if (< x 0.) x a)))))
(define (check-deep n)
  (check 'deep (sum-up 1. n) (/ (* 1. n (+ n 1)) 2.))
  (check 'deep-huge (far huge n) 1.)
  (check 'deep-nan (list (far strange n) (far infinite n) (far (- infinite) n)) (list 1. 1. (- infinite))))

;; ---- Results: some are no flonums; some are needed as words
(define (mixed x n) (if (< x 0.) 'negative (if (= n 0) (* x 2.) (let ((a (mixed (- x 1.) (- n 1))) (b (mixed (+ x 1.) (- n 1)))) (if (symbol? a) b a)))))
(check 'mixed (list (mixed 1. 0) (mixed 1. 3) (mixed -1. 3) (mixed 5. 3)) '(2. 0. negative 4.))
(define (half x n) (if (= n 0) (/ x 2.) (+ (half (* x .5) (- n 1)) (half (* x .5) (- n 1)))))
(define (collect x n)                    ; allocates, and calls what returns doubles
  (if (= n 0) (list (half x 2)) (cons (half x 1) (append (collect (+ x 1.) (- n 1)) (collect (- x 1.) (- n 1))))))
(check 'collect (collect 4. 2) '(2. 2.5 3. 2. 1.5 2. 1.))
(check 'collect-huge (map (lambda (x) (length (collect x 3))) (list huge nan minus-zero)) '(15 15 15))
(check 'collect-bits (collect infinite 1) (list infinite infinite infinite))
(check 'collect-negative (collect (* 1e10 huge -1.) 0) (list (/ (* 1e10 huge -1.) 2.)))
(define (tail-of x n) (if (> n 5) (half x n) (if (= n 0) 'end (begin (half x 1) (tail-of (+ x 1.) (- n 1))))))
(check 'last-calls (list (tail-of 64. 6) (tail-of 1. 3)) '(32. end))
(define (ping x n) (if (<= n 0) (+ x 0.) (if (= n 7) (+ (ping x 0) (ping x 1)) (pong (+ x 1.) (- n 1)))))
(define (pong x n) (if (<= n 0) (- x) (if (= n 8) (+ (pong x 0) (pong x 1)) (ping (* x 1.) (- n 1)))))
(check 'ping (list (ping 0. 6) (ping 1. 3000001) (ping .5 1)) (list 3. 0. -1.5))

;; ---- Allocation in the same function that returns a double
(define (spread x n)
  (if (= n 0) (* x 1.)
      (let* ((v (vector x n)) (a (spread (+ x 1.) (- n 1))) (l (cons a v)) (b (spread (- x 1.) (- n 1))))
        (* .5 (+ (car l) b (- (vector-ref (cdr l) 1) n))))))
(check 'spread (map (lambda (x) (spread x 8)) (list 1. huge infinite)) (list 1. huge infinite))

;; ---- Effects happen once
(define counter (vector 0))
(define (count! x d)
  (if (= d 0) (* x 1.)
      (let ((a (count! x (- d 1))))
        (vector-set! counter 0 (+ 1 (vector-ref counter 0)))
        (let ((b (count! (+ a 1.) (- d 1))))
          (vector-set! counter 0 (+ 1 (vector-ref counter 0)))
          (* b 1.)))))
(define (check-count x d)
  (vector-set! counter 0 0)
  (let ((r (count! x d))) (list r (vector-ref counter 0))))
(check 'effects (map (lambda (x) (check-count x 5)) (list 0. huge minus-zero 3)) (list '(31. 62) (list huge 62) '(31. 62) '(34. 62)))
(check 'effects-nan (map (lambda (x) (cadr (check-count x 5))) (list infinite nan)) '(62 62))

;; A result that nobody needs, before something that stops: there is no box for it.
(define places (vector 0 'x 0))
(define (unneeded x n i)
  (if (< n 1) (* x 2.)
      (begin (unneeded (+ x 1.) (- n 1) i) (unneeded (* x 3.) (- n 2) i)
             (vector-set! places i (+ 1 (vector-ref places i)))
             (unneeded (- x 1.) (- n 1) i))))
(check 'unneeded (map (lambda (x) (vector-set! places 0 0) (list (unneeded x 5 0) (vector-ref places 0))) (list 7. huge)) (list '(4. 49) (list (* 2. huge) 49)))
(check 'unneeded-error (map (lambda (i) (string? (message (lambda () (unneeded huge 3 i))))) '(1 3 a)) '(#t #t #t))

;; ---- Leaves
(define-record point x y name)
(define points (map (lambda (x) (make-point x (* 2. x) 'p)) (list 1. 2. huge infinite minus-zero)))
(define (norm x y)                       ; enough to be no candidate for inlining
  (let* ((a (if (< x 0.) (- x) x)) (b (if (< y 0.) (- y) y)) (m (if (< a b) b a)) (k (if (< a b) a b)))
    (if (= m 0.) 0. (let ((q (/ k m))) (let ((r (+ 1. (* q q)))) (* m (- (* r .5) (/ -.5 r)) (if (< r 1.5) 1. (+ 1. (* .001 (- r 1.5))))))))))
(define (sum-norms v n) (let loop ((i 0) (s 0.)) (if (< i n) (loop (+ i 1) (+ s (norm (vector-ref v i) (* 1. i)))) s)))
(define (norms v n) (let loop ((i 0) (l '())) (if (< i n) (loop (+ i 1) (cons (norm (vector-ref v i) (vector-ref v (- n i 1))) l)) l)))
(define plain (vector 1. 2. 3. 4.))
(define wrong (vector 1. 2 3. 4.))
(check 'norms (list (length (norms plain 4)) (norms wrong 4)) (list 4 (norms plain 4)))
(check 'norms-sum (sum-norms wrong 4) (sum-norms plain 4))
(check 'norms-error (message (lambda () (sum-norms (vector 1. 'x) 2))) "<: not both numbers: x 0.0")
(check 'norms-bits (norms (vector infinite nan huge minus-zero) 1) (list (norm infinite infinite)))
(check 'norms-huge (norms (vector (* 1e8 huge) 0.) 2) (list (* 1e8 huge) (* 1e8 huge)))
(define (push! p dx dy t)                ; reads and changes, and returns a double, which may need a box: once
  (let* ((x (+ (point-x p) (* dx t))) (y (+ (point-y p) (* dy t))) (u (* x .5)) (w (* y .25)) (d (+ (* u u) (* w w))) (e (if (< d 1.) d (/ 1. d))))
    (set-point-x! p x) (set-point-y! p y)
    (if (< e 0.) (- e) (* t (if (< d 1e10) 1. e) (+ 1. (* d 0.))))))
(define (push-all! l t n) (let loop ((k 0) (s 0.) (all '())) (if (< k n) (let ((r (push! (car l) 1. 2. t))) (loop (+ k 1) (+ s r) (cons r all))) (list s (length all) (point-x (car l))))))
(check 'push (push-all! points one 1000) '(1000. 1000 1001.))
(check 'push-mixed (push-all! (cdr points) (vector-ref wrong 0) 10) '(10. 10 12.))
(define far-away (make-point 0. 0. 'q))
(define (push-far! t n) (let loop ((k 0) (l '())) (if (< k n) (loop (+ k 1) (cons (push! far-away 1. 1. t) l)) l)))
(let ((l (push-far! huge 5)))            ; each result is a nan
  (check 'push-once (list (length l) (point-x far-away)) (list 5 (* 5. huge)))
  (check 'push-nan (map (lambda (x) (= x x)) l) '(#f #f #f #f #f)))
(define (same-bits x y) (if (< x y) (if (< y 0.) (* y 1.) x) (if (< y x) (let ((z (- x y))) (if (< z 1e-3) y x)) x)))
(define (through l) (let loop ((l l) (r '())) (if (pair? l) (loop (cdr l) (cons (same-bits (car l) (car l)) (cons (same-bits (car l) 1.) r))) (reverse r))))
(check 'bits (through specials) (append-map (lambda (x) (list (same-bits x 1.) x)) specials))

;; ---- Loops in which a double goes from call to call; threads and collections in between
(define (simpson f a b fa fm fb whole d)
  (let* ((m (* .5 (+ a b))) (l (* .5 (+ a m))) (r (* .5 (+ m b))) (fl (curve l)) (fr (curve r)) (h (/ (- b a) 12.))
         (left (* h (+ fa (* 4. fl) fm))) (right (* h (+ fm (* 4. fr) fb))) (delta (- (+ left right) whole)))
    (if (or (= d 0) (< (* delta delta) 1e-20)) (+ left right)
        (+ (simpson f a m fa fl fm left (- d 1)) (simpson f m b fm fr fb right (- d 1))))))
(define (curve x) (/ 1. (+ 1. (* x x))))
(define (area a b d) (simpson 0 a b (curve a) (curve (* .5 (+ a b))) (curve b) 0. d))
(check 'simpson (< 3.14159 (* 4. (area 0. 1. 12)) 3.1416) #t)
(define (small x n) (if (= n 0) (* x .5) (let ((a (small x (- n 1))) (b (small (+ x 1.) (- n 1)))) (- (+ a b) a))))
(define (check-threads k)
  (let* ((work (lambda (x) (lambda () (let loop ((i 0) (s 0.) (l '())) (if (< i k) (loop (+ i 1) (+ s (small x 6)) (cons (small x 3) l)) (list s (length l)))))))
         (threads (map (lambda (x) (spawn (work x))) (list 1. 2. huge infinite))))
    (check 'threads (map thread-join threads)
           (list (list (* k 3.5) k) (list (* k 4.) k) (list (let loop ((i 0) (s 0.)) (if (< i k) (loop (+ i 1) (+ s (* .5 huge))) s)) k) (list nan k)))))

(let ((size (let ((args (command-line))) (if (null? args) 100000 (string->number (car args))))))
  (check-deep 10) (check-deep 1000) (check-deep size)
  (check-threads (quotient size 100)))
(if (= failures 0) (begin (write-string "doubles: all good") (newline)) (exit 1))
