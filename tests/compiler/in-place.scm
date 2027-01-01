;; Procedures whose body takes the place of a call in the IR (src/inline.scm): those that are called once, and small ones that only the analysis of
;; the whole program finds behind a variable or field. Whatever becomes of them, the program does the same. Prints nothing but the last line if good.
;; An argument says how many turns the loops make, which need constant space.

(include "../../lib/all.scm")
(define turns (let ((l (command-line))) (if (pair? l) (string->number (car l)) 1000)))
(define failures 0)
(define (check name got wanted)
  (if (not (equal? got wanted))
      (begin (set! failures (+ failures 1))
             (write (list name 'got got 'wanted wanted))
             (newline))))
(define (message thunk) (try thunk (lambda (c) (condition->string c))))
(define trace '())
(define (note! x) (set! trace (cons x trace)) x)
(define (traced thunk) (set! trace '()) (let ((x (thunk))) (list x (reverse trace))))

;; Too large to be inlined earlier, and called at one place: with several results, in all positions. Each has an effect.
(define-macro (define-large head body) `(define ,head (note! 'a) (note! 'b) (note! 'c) (note! 'd) (note! 'e) (note! 'f) (note! 'g) ,body))
;; Who calls one of them is itself called several times and has a loop, so that there is one copy of the call.
(define-macro (define-caller head body) `(define ,head (do ((i 0 (+ i 1))) ((= i 1) ,body))))
(define-large (sign x) (cond ((< x 0) 'negative) ((= x 0) (note! 'zero)) (else 'positive)))
(define-large (small-one? x) (if (< x 0) (note! #f) (if (< x 10) (note! #t) (pair? (cons x x)))))
(define-large (test-only x) (if (note! (> x 5)) (pair? x) #f))
(define-large (no-result x) (if (> x 5) (note! 'large) (note! 'small)))
(define-large (calls-last x) (if (> x 5) (length (iota x)) (list-tail '(1 2 3) x)))
(define-large (sum-to n) (let loop ((i 0) (acc 0)) (if (= i n) acc (if (= i 100) (list i acc) (loop (+ i 1) (+ acc i))))))
(define head '(a b c d e f g))
(define-caller (sign-of x) (list x (sign x) (note! 'after)))
(check 'value (map (lambda (x) (traced (lambda () (sign-of x)))) '(-1 0 1))
       `(((-1 negative after) (,@head after)) ((0 zero after) (,@head zero after)) ((1 positive after) (,@head after))))
(define-caller (say-small x) (if (small-one? x) (note! 'yes) (note! 'no)))
(check 'test (map (lambda (x) (traced (lambda () (say-small x)))) '(-1 1 10))
       `((no (,@head #f no)) (yes (,@head #t yes)) (yes (,@head yes))))
(define-caller (one-or-two x) (if (test-only x) 1 2))
(check 'other-test (map (lambda (x) (traced (lambda () (one-or-two x)))) '(1 9)) `((2 (,@head #f)) (2 (,@head #t))))
(define-caller (same x) (begin (no-result x) x))
(check 'unused (map (lambda (x) (traced (lambda () (same x)))) '(1 9)) `((1 (,@head small)) (9 (,@head large))))
(define-caller (last-call x) (list (calls-last x)))
(check 'calls-last (map last-call '(2 7)) '(((3)) (7)))
(define-caller (sums n) (list (sum-to n)))
(check 'loop-inside (map sums '(0 5 200)) '((0) (10) ((100 4950))))

;; Errors name the operation and the operands, and what follows the call is not done.
(define-large (fails-inside v i) (vector-ref v i))
(define-large (second-of l) (car (cdr l)))
(check 'errors (list (message (lambda () (list (fails-inside (vector 1 2) 2)))) (message (lambda () (+ 1 (second-of '(1))))))
       (list (message (lambda () (vector-ref (vector 1 2) 2))) (message (lambda () (car '())))))

;; Order: the operands first, all of them.
(define-large (minus a b) (- a b))
(check 'order (traced (lambda () (* 2 (minus (note! 10) (note! 4))))) `(12 (10 4 ,@head)))

;; Found by the analysis only: in a field, in a global that is assigned, and behind a variable of a loop.
(define-record holder f)
(define (first-or-nothing x) (if (pair? x) (car x) (if (null? x) 'nothing (car x))))
(define holding (make-holder first-or-nothing))
(define later #f)
(set! later (lambda (x) (if (fixnum? x) (+ x 1) (list x))))
(check 'field (list ((holder-f holding) '(1 2)) ((holder-f holding) '()) (message (lambda () (list ((holder-f holding) 7)))))
       (list 1 'nothing (message (lambda () (car 7)))))
(check 'global (list (later 1) (later 'a) (if (later 1) 'yes 'no)) '(2 (a) yes))
(check 'same (list (eq? (holder-f holding) first-or-nothing) (eq? later later)) '(#t #t))

;; Captured variables, also when there are many closures of one lambda, and when they refer to each other.
(define (adders l) (map (lambda (n) (lambda (x) (note! n) (+ x n))) l))
(check 'closures (map (lambda (f) (f 10)) (adders '(1 2 3))) '(11 12 13))
(define (counts n)
  (let* ((count 0) (f (lambda (x) (note! x) (note! x) (note! x) (note! x) (note! x) (note! x) (note! x) (note! x) (set! count (+ count x)) count)))
    (let loop ((i 0) (last #f)) (if (= i n) (list last count f) (loop (+ i 1) (f i))))))
(check 'assigned (list-head (counts 5) 2) '(10 10))
;; Two variables, in an order; few operations, but too much text for the optimizer of core. Used as a value, too, so that there is a closure.
(define (chosen a b l)
  (let ((f (lambda (x) (cond ((eq? x 1) a) ((eq? x 2) b) ((eq? x 3) (quote (three things here))) ((eq? x 4) b) (else a)))))
    (list (f (car l)) (f (cadr l)) (f (car (cddr l))) (begin (set! kept-one f) 'kept))))
(define kept-one #f)
(check 'chosen (list (chosen 'a 'b '(1 2 4)) (chosen "a" "b" '(4 5 3))) '((a b b kept) ("b" "a" (three things here) kept)))
(check 'kept (map kept-one '(1 2 3 4 5)) '("a" "b" (three things here) "b" "a"))
(define (tangle n)
  (define (up x) (note! x) (note! x) (note! x) (note! x) (note! x) (note! x) (if (> x n) (list x n) (down (+ x 2))))
  (define (down x) (note! x) (note! x) (note! x) (note! x) (note! x) (note! x) (if (> x n) (list n x) (up (- x 1))))
  (list up (up 0)))
(check 'tangled (cadr (tangle 5)) '(5 6))

;; What follows a call may run twice.
(define again #f)
(define-large (comes-back x) (call/cc (lambda (k) (set! again k) x)))
(define rounds 0)
(define (twice) (let* ((a (note! 'before)) (x (comes-back 1)) (y (+ x 1))) (set! rounds (+ rounds 1)) (if (< rounds 3) (again (* y 10)) (list a x y rounds))))
(check 'twice (twice) '(before 210 211 3))

;; Constant space, however the loop goes through procedures that are called once; and recursion through one is as deep as before.
(define (ping n acc) (if (= n 0) acc (pong n (if (> acc 1000) 0 acc))))
(define-large (pong n acc) (begin (set! trace '()) (if (= (remainder n 3) 0) (ping (- n 1) (+ acc 1)) (ping (- n 1) acc))))
(check 'space (fixnum? (ping turns 0)) #t)
(define (deep n) (if (= n 0) 0 (+ 1 (deeper n))))
(define-large (deeper n) (begin (set! trace '()) (deep (- n 1))))
(check 'deep (deep (min turns 100000)) (min turns 100000))

;; One of two calls that look the same is in a loop that is gone through several times while types are found.
(define (item-at v i) (if (vector? v) (vector-ref v i) (string-ref v i)))
(define getter #f)
(set! getter item-at)
(define (gather v n) (let outer ((k 0) (all '())) (if (= k 3) all (outer (+ k 1) (let loop ((i 0) (l all)) (if (= i n) l (loop (+ i 1) (cons (getter v i) l))))))))
(check 'loops (list (gather '#(1 2) 2) (gather "ab" 1) (message (lambda () (gather '#(1 2) 3))))
       (list '(2 1 2 1 2 1) '(#\a #\a #\a) (message (lambda () (vector-ref '#(1 2) 2)))))
;; Flonums, which may be raw in there, and words outside.
(define-large (area r) (if (< r 0.) 0 (* 3. (* r r))))
(define-caller (areas r) (let ((a (area r))) (list a (+ a 1))))
(check 'flonums (map areas '(-1. 2.)) '((0 1) (12. 13.)))

(write (if (= failures 0) 'in-place-ok (list failures 'failures)))
(newline)
(if (> failures 0) (exit 1))
