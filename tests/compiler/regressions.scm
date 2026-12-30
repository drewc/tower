;; Programs that were once compiled wrongly. Each check prints nothing if good.
;; The seed can run this file too, and must agree.

(include "../../lib/all.scm")

(define failures 0)
(define (check name got wanted)
  (if (not (equal? got wanted))
      (begin (set! failures (+ failures 1))
             (write (list name 'got got 'wanted wanted))
             (newline))))

;; A local definition hides a macro of the same name.
(define-macro (twice x) (list '+ x x))
(define (hide) (define (twice x) (* x 10)) (twice 4))
(check 'local-definition-hides-macro (hide) 40)
(check 'macro-still-there (twice 4) 8)

;; Negation is not subtraction from 0.
(check 'negative-zero (number->string (- 0.)) "-0.0")
(check 'negative-zero-first-class (number->string (apply - '(0.))) "-0.0")

;; Closures that refer to each other, of which some do not exist yet when the
;; first is made.
(define (mutual n k)
  (letrec ((even (lambda (i) (if (= i 0) (list 'even n) (odd (- i 1)))))
           (odd (lambda (i) (if (= i 0) (list 'odd n) (even (- i 1))))))
    (let ((l (list even odd))) ((car l) k))))
(check 'mutual-closures (list (mutual 1 10) (mutual 2 7)) '((even 1) (odd 2)))

;; The smallest fixnum converts from a flonum.
(check 'smallest-fixnum (flonum->fixnum -1152921504606846976.) -1152921504606846976)

;; Doubles that need a box, in new objects
(define (in-new-objects x)
  (let ((y (* x 1e-100)) (z (* x 1e300)))
    (list (cons y z) (vector z y z) (lambda () y))))
(let ((l (in-new-objects 1.)))
  (check 'boxes-in-objects (list (car l) (cadr l) ((caddr l))) '((1e-100 . 1e300) #(1e300 1e-100 1e300) 1e-100)))

;; A procedure that is assigned but never used
(check 'assigned-not-used (letrec ((f (lambda (x) x))) (set! f #t) 'ok) 'ok)

;; What has been converted to a fixnum was a flonum (the IR checker did not know)
(define (convert-and-add x) (+ (flonum->fixnum x) x))
(check 'convert-and-add (map convert-and-add '(1.5 3.)) '(2.5 6.))

;; Globals read before their definition has run, whatever they are
(define (early-constant x) late-constant)
(define (early-dropped x) (begin late-list 'read))
(define (early-value x) late-list)
(define (early-alias x) late-alias)
(define (early-call x) (late-procedure x))
(define (early-mention x) (vector-length (vector late-procedure)))
(define (all-of-them) (map (lambda (f) (try (lambda () (f 1)) (lambda (c) (cons (condition-kind c) (condition-irritants c)))))
                           (list early-constant early-dropped early-value early-alias early-call early-mention)))
(define too-early (all-of-them))
(define late-constant 5)
(define late-list (list 1))
(define late-alias late-constant)
(define (late-procedure x) (if (> x 100) (late-procedure (- x 1)) (* 3 x)))
(check 'too-early too-early
       '((unbound late-constant) (unbound late-list) (unbound late-list) (unbound late-alias) (unbound late-procedure) (unbound late-procedure)))
(check 'in-time (all-of-them) '(5 read (1) 5 3 1))
;; A procedure that a definition has made is called too early, or not
(define (make-early-getter select) (lambda (x) (if (late-test? x) 'late (select x))))
(define (make-early-pair select) (cons 1 (lambda (x) (if (later-test? x) 'late (select x)))))
(define early-getter (make-early-getter car))
(define early-pair (make-early-pair car))
(define early-result (try (lambda () (early-getter '(1))) (lambda (c) (cons (condition-kind c) (condition-irritants c)))))
(define early-result-2 (try (lambda () ((cdr early-pair) '(1))) (lambda (c) (cons (condition-kind c) (condition-irritants c)))))
(define timely-getter (make-early-getter cadr))
(define (late-test? x) (eq? x late-constant))
(define (later-test? x) (eq? x late-list))
(check 'called-too-early (list early-result early-result-2 (early-getter '(1)) (timely-getter '(1 2)) (timely-getter 5) ((cdr early-pair) '(3)))
       '((unbound late-test?) (unbound later-test?) 1 2 late 3))

;; Shown to be a flonum on both ways to a join (the IR checker did not know)
(define (both-ways m test)
  (let ((v (if (test 1) (flfloor m) (flsqrt m))))
    (let loop ((x m) (i 0)) (if (< i 3) (loop (* x v) (+ i 1)) x))))
(check 'both-ways (list (both-ways 2.25 pair?) (both-ways 2.25 fixnum?)) '(7.59375 18.))

;; (- x) is neither (- 0 x) nor, in its errors, (* -1 x)
(define (failure thunk) (try thunk (lambda (c) (cons (condition-kind c) (condition-irritants c)))))
(define (hidden x) (vector-ref (vector x) 0))
(define (negate x) (- x))
(define (negate-fixnum x) (if (fixnum? x) (- x) #f))
(define (negate-as-double x) (+ 1.5 (- x)))
(define minus (vector-ref (vector -) 0))
(define smallest -1152921504606846976)
(check 'negate-zero (map (lambda (f) (/ 1. (f 0.))) (list negate minus (lambda (x) (- (* x 1.))) (lambda (x) (apply - (list x)))))
       '(-inf.0 -inf.0 -inf.0 -inf.0))
(check 'negate-values (list (negate 5) (negate -2.5) (minus 5) (minus -2.5) (negate-as-double 1) (negate-fixnum 7)) '(-5 2.5 -5 2.5 .5 -7))
(check 'negate-errors
       (map failure (list (lambda () (negate 'a)) (lambda () (minus 'a)) (lambda () (- 'a)) (lambda () (negate-as-double 'a))
                          (lambda () (negate smallest)) (lambda () (minus smallest)) (lambda () (negate-fixnum smallest))
                          (lambda () (* -1 (hidden 'a))) (lambda () (- 0 (hidden 'a)))))
       (list '(- a) '(- a) '(- a) '(- a) (list 'overflow smallest) (list 'overflow smallest) (list 'overflow smallest)
             '(* -1 a) '(- 0 a)))

;; Errors name the operation of the program, not the one with fewer checks
(define (fill-too-far! v)
  (let loop ((i 0)) (if (<= i (vector-length v)) (begin (vector-set! v i 7) (loop (+ i 1))))))
(define (fill-bytes-too-far! s)
  (let loop ((i 0)) (if (<= i (string-length s)) (begin (byte-set! s i 65) (loop (+ i 1))))))
(check 'names-in-errors (list (try (lambda () (fill-too-far! (vector 1 2 3))) condition-kind)
                              (try (lambda () (fill-bytes-too-far! (string-copy "abc"))) condition-kind))
       '(vector-set! byte-set!))

;; A flonum operation on another constant is an error when it runs, not before
(check 'flonum-constant (try (lambda () (flfloor -1)) condition-kind) 'flfloor)

;; apply accepts arguments before the list, as a value too.
(define (apply-first-class f) (list (f list 1 '(2)) (f list 1 2 3 4 5 '(6 7)) (f + '(1 2)) (f f list 1 '((2)))))
(check 'apply (apply-first-class apply) '((1 2) (1 2 3 4 5 6 7) 3 (1 2)))
(check 'apply-syntax (list (apply list 1 '(2)) (apply list 1 2 3 4 5 '(6 7))) '((1 2) (1 2 3 4 5 6 7)))

(check 'first-class-record (record? (apply %record (list 'type 1 2 3))) #t)

;; Arithmetic mixing fixnums, flonums in the word, and boxed ones, where the
;; compiler knows some of the types and keeps doubles unboxed.
(define (sum-products l)                 ; the product may be a fixnum, but is only used as a double
  (let loop ((l l) (sum 0.0))
    (if (null? l) sum (loop (cdr l) (+ sum (* (car (car l)) (cdr (car l))))))))
(check 'product-used-as-double (sum-products '((2 . 3) (0.5 . 4) (3 . 0.5) (1e300 . 1e-300))) 10.5)
(check 'boxed-sum (sum-products '((1e200 . 1e100) (1 . 1))) 1e300)
(define (trapped thunk) (try thunk (lambda (c) 'trapped)))

;; Lists too long to be passed as arguments: a rest parameter gets a copy.
(define (count-and-last . l) (cons (length l) (if (pair? l) (list-ref l (- (length l) 1)) #f)))
(define (some-required a b c d . l) (list a b c d (length l) (if (pair? l) (car l) #f)))
(check 'apply-lengths (map (lambda (n) (apply count-and-last (iota n))) '(0 254 255 256 257 511 512 767 768 100000))
       '((0 . #f) (254 . 253) (255 . 254) (256 . 255) (257 . 256) (511 . 510) (512 . 511) (767 . 766) (768 . 767)
         (100000 . 99999)))
(check 'apply-required (map (lambda (n) (apply some-required (iota n))) '(4 255 256 1000))
       '((0 1 2 3 0 #f) (0 1 2 3 251 4) (0 1 2 3 252 4) (0 1 2 3 996 4)))
(check 'apply-more-before (apply some-required 'a 'b (iota 1000)) '(a b 0 1 998 2))
(check 'apply-long-sum (apply + (iota 1000)) 499500)
(let* ((l (iota 1000)) (copy (apply list l)))
  (check 'apply-long-copies (begin (set-car! copy 'x) (set-car! (list-tail copy 500) 'x) (set-cdr! (list-tail copy 998) '())
                                   (list (equal? l (iota 1000)) (length copy)))
         '(#t 999)))
(check 'apply-long-fails
       (list (trapped (lambda () (apply (lambda (a b) a) (iota 1000))))
             (trapped (lambda () (apply list (append (iota 1000) 5))))
             (trapped (lambda () (apply 5 (iota 1000)))))
       '(trapped trapped trapped))
;; in a tail position, and with collections while the list is copied
(define (apply-loop n l) (if (= n 0) (length l) (apply (lambda l (apply-loop (- n 1) l)) l)))
(check 'apply-long-loop (apply-loop 30 (iota 3000)) 3000)

(check 'overflow-used-as-double
       (trapped (lambda () (sum-products (list (cons 1000000000000 1000000000000))))) 'trapped)
(check 'not-a-number (trapped (lambda () (sum-products '((1 . a))))) 'trapped)
(check 'exact-quotient-used-as-double ((lambda (a b) (+ 0.5 (/ a b))) 6 3) 2.5)
(define (compare x) (list (< x 1.5) (= x 2.0) (> 3.0 x)))
(check 'mixed-comparisons (map compare '(1 2 2.0 4)) '((#t #f #t) (#f #t #t) (#f #t #t) (#f #f #f)))

;; Record types are remembered along a path, but not confused.
(define-record cat name)
(define-record dog name)
(define (name-of x) (if (cat? x) (cat-name x) (dog-name x)))
(check 'record-types (list (name-of (make-cat 'tom)) (name-of (make-dog 'rex))) '(tom rex))
(check 'wrong-record (trapped (lambda () (name-of (vector 1 2)))) 'trapped)

;; Space tests. Each of these used more than the last test had made sure of. With
;; -DCHECK_HEAP that is an error each time, not only where memory runs out.

;; ... in a procedure that allocates nothing but its rest list
(define (dig . l) (if (pair? (car l)) (apply dig (car l)) (car l)))
(define (nest n l) (if (= n 0) l (nest (- n 1) (list l))))
(check 'rest-lists (dig (nest 100000 'bottom)) 'bottom)

;; ... in the body of a loop, and after a call
(define-macro (large-vector x) (cons 'vector (map (lambda (i) (if (even? i) x i)) (iota 1400))))
(define (in-loop n)
  (let loop ((i 0) (sum 0))
    (if (= i n) sum
        (let ((v (large-vector i))) (loop (+ i 1) (+ sum (vector-ref v (remainder i 1400))))))))
(check 'large-loop-body (in-loop 2000) 1579000)
(define (slow-identity x) (if (> x 1000000) (slow-identity (- x 1)) x))
(define (after-call x) (let ((x (slow-identity x))) (vector-ref (large-vector x) 1398)))
(check 'large-after-call
       (let loop ((i 0) (sum 0)) (if (= i 2000) sum (loop (+ i 1) (+ sum (after-call i)))))
       1999000)

;; ... for 300 variables that are live in a loop, and so passed to its segment
(define-macro (with-many-variables v inner)
  (let ((names (map (lambda (i) (gensym "v")) (iota 300))))
    (list 'let (map (lambda (name) (list name (list 'vector-ref v 0))) names)
          (list '+ inner (cons '+ names)))))
(define (many-live v)
  (with-many-variables v
    (let loop ((i 0) (sum 0)) (if (< i 1000) (loop (+ i 1) (+ sum (slow-identity i))) sum))))
(check 'many-live-variables (many-live (vector 2)) 500100)

;; ... for the boxes of flonums with extreme exponents
(define three (vector 0 0 0))
(define (box-while-returning n x)
  (if (= n 0) 0
      (let ((y (* x 1e-100)))
        (box-while-returning (- n 1) x)
        (vector-set! three 0 y) (vector-set! three 1 y) (vector-set! three 2 y)
        y)))
(for-each (lambda (n) (check 'boxed-flonums (box-while-returning n 1.) 1e-100)) (iota 200 5000))
;; Procedures specialized for a procedure they are given, and recursion made a loop.
(define (count-if ok? l n) (if (null? l) n (count-if ok? (cdr l) (if (ok? (car l)) (+ n 1) n))))
(check 'specialized-loop (let ((k 3)) (count-if (lambda (x) (< x k)) '(1 2 3 4 1) 0)) 3)
(define (transform f l) (if (null? l) '() (cons (f (car l)) (transform f (cdr l)))))
(check 'specialized-twice (list (transform (lambda (x) (* x x)) '(1 2 3)) (transform car '((a) (b)))) '((1 4 9) (a b)))
(check 'nested (transform (lambda (l) (transform (lambda (x) (+ x (length l))) l)) '((1) (2 3))) '((2) (4 5)))
(define (alternate f g l) (if (null? l) '() (cons (f (car l)) (alternate g f (cdr l)))))   ; f changes
(check 'changing-parameter (alternate - (lambda (x) (* x 10)) '(1 2 3)) '(-1 20 -3))
(define trace '())
(define (note x) (set! trace (cons x trace)) x)
(check 'map-order (begin (map (lambda (x y) (+ x y)) (list (note 1) (note 2)) (list (note 3) (note 4))) (reverse trace)) '(1 2 3 4))
(check 'several-lists (map cons '(1 2) '(3 4)) '((1 . 3) (2 . 4)))
(define (escaping f n) (if (= n 0) (list f) (escaping f (- n 1))))
(check 'procedure-kept ((car (escaping (lambda (x) (+ x 1)) 2)) 1) 2)
(define (find-first ok? v)              ; the first iteration of this loop is done separately
  (let loop ((i 0)) (cond ((= i (vector-length v)) #f) ((ok? (vector-ref v i)) i) (else (loop (+ i 1))))))
(check 'peeled (map (lambda (v) (find-first symbol? v)) (list (vector) (vector 'a) (vector 1 2 'b) (vector 1))) '(#f 0 2 #f))
(define (sum-from v i) (let loop ((i i) (sum 0)) (if (< i 3) (loop (+ i 1) (+ sum (vector-ref v i))) sum)))
(check 'peeled-bounds (list (sum-from (vector 1 2 3) 0) (trapped (lambda () (sum-from (vector 1 2) 0)))
                            (trapped (lambda () (sum-from (vector 1 2 3) -1)))) '(6 trapped trapped))

;; Leaf procedures are inlined; shifts by a constant and wrapping operations then lose their tests.
(define (rotate x n) (bitwise-and (bitwise-or (shift-right x n) (shift-left x (- 32 n))) #xffffffff))
(define (mix x y) (bitwise-xor (rotate x 7) (bitwise-xor (rotate y 18) (shift-right (wrap+ x y) 3))))
(check 'leaves (let loop ((i 0) (x 1) (y 2)) (if (= i 100) (list x y) (loop (+ i 1) (mix x y) (bitwise-and (wrap* x 31) #xffffffff))))
       '(2405897579 1284838772))
(define (shifts x) (list (shift-right x 0) (shift-right x 60) (shift-left x 0) (shift-left x 60) (shift-right (shift-left x 58) 58)))
(check 'shift-limits (map shifts '(1 -1 5)) '((1 0 1 -1152921504606846976 1) (-1 -1 -1 -1152921504606846976 -1) (5 0 5 -1152921504606846976 -3)))
(check 'bad-shifts
       (map trapped (list (lambda () (let ((x (car '(1)))) (+ x 0) (shift-left x 61))) (lambda () (let ((x (car '(1)))) (+ x 0) (shift-right x -1)))
                          (lambda () (rotate 'a 7)) (lambda () (rotate 1 33)) (lambda () (rotate 1.5 3))))
       '(trapped trapped trapped trapped trapped))

;; Flonum operations on constants that are not flonums: an error, but when running.
(check 'not-a-flonum (map trapped (list (lambda () (flsqrt 4)) (lambda () (+ 1.5 (flfloor -1))) (lambda () (flonum-high 'a))))
       '(trapped trapped trapped))
;; Tests whose result goes through a variable.
(define (first-or-tag l) (let ((p (pair? l)) (n (null? l))) (let ((r (if p (car l) (if n 'empty 'other)))) (list p n r))))
(check 'test-in-variable (map first-or-tag '((1 2) () 3)) '((#t #f 1) (#f #t empty) (#f #f other)))
(check 'negated-test (map (lambda (l) (cond ((not (pair? l)) l) ((not (fixnum? (car l))) 'no) (else (+ (car l) 1)))) '((1) (a) b)) '(2 no b))

(define (roots x n) (let ((a (* x x 1.5)) (k (remainder n 7))) (list (flsqrt a) (flfloor a) (+ (flfloor a) 0.5) (fixnum->flonum k))))
(check 'known-flonums (map (lambda (x) (roots x 9)) '(2.0 1e-170)) '((2.449489742783178 6.0 6.5 2.0) (0.0 0.0 0.5 2.0)))

;; That one procedure has read a global does not mean that it is bound in the next.
(define (read-first) (vector 1 not-yet 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16))
(define (read-second) (vector not-yet 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16))
(check 'unbound-twice (map trapped (list read-first read-second)) '(trapped trapped))
(define not-yet (list 1 2))
(check 'bound-later (list (vector-ref (read-first) 1) (vector-ref (read-second) 0)) '((1 2) (1 2)))

;; What an operation proves on one path to a join does not hold on the other. (Nothing
;; went wrong here yet, but random programs seldom show it.)
(define seen 0)
(define (see! x) (set! seen x))
(define joins
  (list (lambda (x c) (see! (if c (car x) 1)) (cdr x))
        (lambda (x c) (let ((w (if c (car x) 1))) (see! w) (cdr x)))
        (lambda (x c) (let ((w (if c 1 (car x)))) (see! w) (cdr x)))
        (lambda (x c) (if c (see! (cdr x)) (see! 1)) (car x))
        (lambda (x c) (if c (see! 1) (see! (cdr x))) (car x))
        (lambda (x c) (let ((w (if c (vector-length x) 1))) (see! w) (vector-ref x 0)))
        (lambda (x c) (let ((w (if c 1 (vector-length x)))) (see! w) (vector-ref x 0)))
        (lambda (x c) (let ((w (if c (string-length x) 1))) (see! w) (byte-ref x 0)))
        (lambda (x c) (let ((w (if c 1 (string-length x)))) (see! w) (byte-ref x 0)))))
(check 'facts-at-joins
       (map (lambda (x) (map (lambda (f) (list (trapped (lambda () (f x #f))) (trapped (lambda () (f x #t))))) joins)) (list 5 'a 1.5))
       (map (lambda (x) (map (lambda (f) '(trapped trapped)) joins)) '(1 2 3)))

;; A local procedure that is called once is not inlined when it is assigned.
(define (changing c)
  (let ((f (lambda (x) (list 'old x))))
    (if c (set! f (lambda (x) (list 'new x))))
    (f 1)))
(check 'assigned-procedure (map changing '(#t #f)) '((new 1) (old 1)))

;; Variables of a loop that are exchanged, rotated, or computed from each other.
(define (exchange a b n) (if (= n 0) (list a b) (exchange b a (- n 1))))
(define (rotate-three a b c n) (let loop ((a a) (b b) (c c) (n n)) (if (= n 0) (list a b c) (loop b c a (- n 1)))))
(define (fibonacci n) (let loop ((a 0.) (b 1.) (n n)) (if (= n 0) a (loop b (+ a b) (- n 1)))))
(check 'parallel-assignment (list (exchange 'x 'y 3) (rotate-three 1 2.5 'z 4) (fibonacci 10)) '((y x) (2.5 z 1) 55.))

;; A loop that allocates nothing but the boxes of the doubles it stores.
(define (store-products v x)
  (let ((x (+ x 0.5)))
    (let loop ((i 0))
      (if (< i (vector-length v))
          (let ((y (* x 1e-100))) (vector-set! v i y) (loop (+ i 1)))
          v))))
(check 'only-boxes (let ((v (store-products (make-vector 100000 0) 1.5)))
                     (let loop ((i 0)) (if (= i 100000) 'same (if (= (vector-ref v i) 2e-100) (loop (+ i 1)) i))))
       'same)

;; The box is made on the way back to the start of the loop, where a double
;; becomes the value of a parameter that is not always one; or of an inner loop.
(define (boxes-on-the-way-back n x)
  (let loop ((i 0) (a 1) (b x))
    (if (< i n) (if (flonum? b) (loop (+ i 1) (* b 1.) b) 'no) a)))
(define (boxes-on-the-way-in n x)
  (let outer ((i 0) (last 0))
    (if (< i n)
        (let inner ((j 0) (a (* x 1.)))
          (if (< j 1) (inner (+ j 1) (if (flonum? a) j a)) (outer (+ i 1) a)))
        last)))
(check 'boxes-on-the-way (list (boxes-on-the-way-back 3000000 1e300) (boxes-on-the-way-in 3000000 1e300)) '(1e300 0))

;; A parameter that calls pass on as it is, but that is assigned: each call has its own.
(define (passed-on f p n l)
  (if (= n 0)
      (map (lambda (g) (g)) l)
      (begin (set! p (f p)) (passed-on f p (- n 1) (cons (lambda () p) l)))))
(define (passed-on-and-back f p n)
  (if (= n 0) '() (let ((r (passed-on-and-back f p (- n 1)))) (set! p (f (+ p n))) (cons p r))))
(define (one-more x) (+ x 1))
(check 'passed-on (list (passed-on one-more 1 3 '()) (passed-on-and-back one-more 1 3)) '((4 3 2) (5 4 3)))

;; Assigned parameters of a local procedure with calls to itself in tail position, and others.
(define (assigned-parameters n)
  (let again ((n n) (x 1))
    (cond ((= n 0) (list x))
          ((= (remainder n 2) 0) (set! x (* x 10)) (again (- n 1) x))
          (else (set! x (+ x n)) (let ((r (again (- n 1) x))) (set! x (- x)) (cons x r))))))
(check 'assigned-parameters (map assigned-parameters '(4 5)) '((-13 -131 131) (-6 -63 -631 631)))

;; Two fixnums do not always have a quotient that is one.
(define (divided a b)
  (if (and (fixnum? a) (fixnum? b))
      (let ((q (/ a b))) (list (+ q 1) (* q q) (< q 4) (trapped (lambda () (bitwise-and q 1)))))
      'other))
(check 'divided (map (lambda (b) (divided 7 b)) '(1 2)) '((8 49 #f 1) (4.5 12.25 #t trapped)))

;; Closures that contain each other.
(define (members n)
  (letrec ((even (lambda (k) (if (= k 0) (list 'even n) ((car (list odd even)) (- k 1)))))
           (odd (lambda (k) (if (= k 0) (list 'odd n) ((car (list even odd)) (- k 1))))))
    (list even odd)))
(check 'closure-cycles (map (lambda (f) (f 5)) (members 'x)) '((odd x) (even x)))

;; The least fixnum divided by -1 is not a fixnum.
(define least-fixnum -1152921504606846976)
(define (division-errors a b)
  (map (lambda (divide) (try (lambda () (divide a b)) (lambda (c) (list (condition-kind c) (condition-irritants c)))))
       (list (lambda (a b) (/ a b)) (lambda (a b) (quotient a b)) (lambda (a b) (remainder a b)))))
(check 'least-fixnum (map (lambda (b) (division-errors least-fixnum b)) '(-1 0 1))
       (list (list (list 'overflow (list least-fixnum -1)) (list 'overflow (list least-fixnum -1)) 0)
             (list (list '/ (list least-fixnum 0)) (list 'quotient (list least-fixnum 0)) (list 'remainder (list least-fixnum 0)))
             (list least-fixnum least-fixnum 0)))
(check 'least-fixnum-constants (map trapped (list (lambda () (quotient -1152921504606846976 -1)) (lambda () (/ -1152921504606846976 -1))))
       '(trapped trapped))

;; Three local procedures that call each other in a circle, and are entered in several places:
;; not a loop. (The compiler used to look for pairs only, and did not end.)
(define (circle next)
  (letrec ((a (lambda (x) (if (next) (b (+ x 1)) (list 'a x))))
           (b (lambda (x) (if (next) (c (* x 2)) (list 'b x))))
           (c (lambda (x) (if (next) (a (- x 3)) (list 'c x)))))
    (if (next) (a 10) (if (next) (b 20) (c 30)))))
(define (answers . l) (lambda () (let ((x (car l))) (set! l (cdr l)) x)))
(check 'circle (list (circle (answers #t #t #t #t #t #f)) (circle (answers #f #t #t #f)) (circle (answers #f #f #t #t #f)))
       '((b 20) (c 40) (b 28)))
;; A continuation without a name that is called from two places, and becomes a label.
(define (split-name s k)
  (let ((i (string-index s #\#))) (if i (k (substring s 0 i) (substring s i (string-length s))) (k s ""))))
(define (name-splitter x) (lambda (s) (split-name s (lambda (a b) (string-append (string-append a x) b)))))
(check 'label-without-name (map (name-splitter "x") '("a#b" "c")) '("ax#b" "cx"))
;; Variables that could have the names in C of procedures, of a label or of a number.
(define (x-1 n) (if (= n 0) '() (cons n (x-1 (- n 1)))))
(define (%1 n) (if (= n 0) '(%1) (cons n (%1 (- n 1)))))
(define (names f-x new-x x 1+ %2 f)
  (let loop ((f-x f-x) (new-x new-x) (x x) (n 3))
    (if (= n 0) (list f-x new-x x 1+ %2 (f 1) (x-1 2) (%1 1)) (loop new-x x f-x (- n 1)))))
(define (tree-stop t)
  (if (pair? t) (+ (tree-stop (car t)) (tree-stop (cdr t)))
      (let stop ((i t) (sum 0)) (if (= i 0) sum (stop (- i 1) (+ sum 1))))))
(check 'names-in-c (list (names 'a 'b 'c 'd 'e list) (tree-stop '((1 . 2) . (3 . 4)))) '((a b c d e (1) (2 1) (1 %1)) 10))

;; A case-lambda that may be called before its definition: its clauses are no procedures of their own. The program was not linked.
(define (call-early) (defined-later 1))
(if (> failures 1000) (call-early))
(define defined-later (case-lambda ((a) (list 'one a)) ((a b) (list 'two a b)) ((a . r) (list 'more a r))))
(check 'case-lambda-early (list (call-early) (map defined-later '(1) '(2)) (apply defined-later '(1 2 3))) '((one 1) ((two 1 2)) (more 1 (2 3))))

;; From behind a call back into an outer loop, whose parameters change places: the copy of the body has them declared already, and the new
;; values that are needed for this were not declared, so gcc failed.
(define (not-inlined x) (if (eq? x 'never) (list (not-inlined x)) x))
(define (swapped n)
  (let outer ((j 0) (a 1) (b 2))
    (if (< j n)
        (let inner ((i 0)) (if (< i 3) (begin (not-inlined i) (inner (+ i 1))) (outer (+ j 1) b a)))
        (list a b))))
(check 'parameters-change-places (list (swapped 5) (swapped 10000)) '((2 1) (1 2)))

;; A flonum so large or small that it needs a box, computed as a C double and returned: the call read the heap pointer before the box
;; was made (clang), and the next object took its place.
(define (read-back s) (let* ((x (string->number s)) (after (list x x x))) (number->string x)))
(check 'boxed-flonums-returned (map read-back '("1e-90" "1e90" "1e300")) '("1.0e-90" "1.0e90" "1.0e300"))

(display (if (= failures 0) "regressions: all good" "regressions: FAILURES"))
(newline)
(exit (if (= failures 0) 0 1))
