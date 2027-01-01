;; Tests for space and interrupts that are made only on the ways that need them (place-tests in src/segments.scm):
;; does whatever runs forever still make some, and does a procedure start again as if nothing had happened?
(define (check what x expected)
  (if (not (equal? x expected)) (begin (print "WRONG: " what ": " x " instead of " expected "\n") (exit 1))))

;; A way that just returns; the other one pushes a frame.
(define (last-one l) (if (pair? (cdr l)) (let ((r (last-one (cdr l)))) (car (cons r l))) (car l)))
;; Deep: the stack ends often, each time behind the first branch.
(define (count-down n) (if (= n 0) 0 (+ 1 (count-down (- n 1)))))
(check "deep recursion" (count-down 1000000) 1000000)
(check "last" (last-one (iota 100000)) 99999)

;; Arguments beyond the registers must be there still when it starts again.
(define (many a b c d e f g) (if (= a 0) (list a b c d e f g) (let ((r (many (- a 1) b c d e f (+ g 1)))) (if (null? r) '() r))))
(check "many arguments" (many 300000 1 2 3 4 5 6) '(0 1 2 3 4 5 300006))

;; Something has changed before space is needed: the test must come before that, or it would be done twice.
(define done 0)
(define (once! n) (set! done (+ done 1)) (if (= n 0) '() (cons n n)))
(define (all n) (if (= n 0) 'ok (begin (once! n) (all (- n 1)))))
(check "all" (all 1000000) 'ok)
(check "each effect once" done 1000000)

;; The same if only one of two ways that meet has changed something, before both need space.
(set! done 0)
(define (once-if-odd! n) (let ((v (if (odd? n) (begin (set! done (+ done 1)) 'odd) 'even))) (if (eq? n -1) v (cons v n))))
(define (all-odd n) (if (= n 0) 'ok (begin (once-if-odd! n) (all-odd (- n 1)))))
(check "all-odd" (all-odd 1000000) 'ok)
(check "each effect on one way once" done 500000)

;; A claim changes something, though it is written as a condition: space is needed after it, and if the procedure started
;; again there, it would find its own claim and take it for that of somebody else. (So `select' waited forever.)
(define-record claim owner)
(define claim-and-cons! #f)             ; assigned, and so never inlined
(set! claim-and-cons! (lambda (c n) (if (%record-cas! c 1 #f n) (cons n n) #f)))
(define (claims n) (cond ((= n 0) 'ok) ((claim-and-cons! (make-claim #f) n) (claims (- n 1))) (else (list 'claimed-twice n))))
(check "claims" (claims 1000000) 'ok)

;; Ways that only decide something, then space behind the place where they meet.
(define (decided a b n) (if (or (and a (> n 3)) (and b (< n 9))) (cons n n) n))
(define (sum-decided n s) (if (= n 0) s (let ((x (decided (odd? n) (even? n) n))) (sum-decided (- n 1) (+ s (if (pair? x) (car x) 1))))))
(check "decided" (sum-decided 1000000 0) 250000500014)

;; Both must be interrupted from outside, though they take no space, or take only frames and never end.
(define (ends-when-interrupted what thunk)
  (let* ((running #f) (started #f) (t (spawn (lambda () (try (lambda () (set! running #t) (thunk)) (lambda (e) (list 'stopped e)))))))
    (thread-join (spawn (lambda () (set! started #t))))        ; others get their turn
    (while (not running) (thread-yield))                       ; before, nobody would catch it
    (check (string-append what ": another thread") started #t)
    (thread-interrupt! t (lambda () (raise 'enough)))
    (check what (thread-join t) '(stopped enough))))
;; tail calls between procedures
(define (ping n) (if (= n -1) 'never (pong n)))
(define (pong n) (if (= n -2) 'never (ping n)))
(ends-when-interrupted "tail calls" (lambda () (ping 0)))
;; recursion that allocates nothing; half of the calls just return, without a test
(define (both n) (if (= n 0) 0 (+ (both (- n 1)) (both (- n 1)))))
(ends-when-interrupted "recursion" (lambda () (both 1000)))
;; Segments that are returned to make no test if they take no more on the heap than their credit (cut.scm). Here the
;; first one behind the recursion pushes a larger frame than it pops, and the second takes all of that on the heap: if it
;; counted on that, the space would shrink with each return, and nobody would test.
(define seven (vector 1 2 3 4 5 6 7))
(define same #f)
(set! same (lambda (x) x))
(define (build n bottom)
  (if (= n 0) (bottom)
      (let ((rest (build (- n 1) bottom)))
        (let ((a (vector-ref seven 0)) (b (vector-ref seven 1)) (c (vector-ref seven 2)) (d (vector-ref seven 3))
              (e (vector-ref seven 4)) (f (vector-ref seven 5)) (g (vector-ref seven 6)))
          (let ((m (same n)))
            (cons (vector (if (eq? d e) f a) b (if (eq? f g) d c) m) rest))))))
(define (sum-built l s) (if (pair? l) (sum-built (cdr l) (+ s (vector-ref (car l) 0) (vector-ref (car l) 3))) s))
(check "credit" (sum-built (build 300000 (lambda () '())) 0) 45000450000)
;; The same frames, each time copied back from a continuation.
(define again #f)
(define turns 0)
(let ((s (sum-built (build 100000 (lambda () (call/cc (lambda (k) (set! again k) '())))) 0)))
  (check "credit, frames of a continuation" s 5000150000)
  (set! turns (+ turns 1))
  (if (< turns 5) (again '())))
(check "turns" turns 5)
;; Many calls one after the other, with frames of all sizes, each time from the bottom of a deep recursion.
(define (row n)
  (if (= n 0) 0
      (let* ((r (row (- n 1))) (a (same 1)) (b (same 2)) (c (same 3)) (d (same 4)) (e (same 5)) (p (cons a b)) (f (same 6)) (q (cons e f)))
        (same r)
        (+ r (- (+ a b c d e f) 20) (- (car p) (cdr p)) (- (cdr q) (car q))))))
(check "frames in turn" (row 300000) 300000)
(print "lazy tests: ok\n")
