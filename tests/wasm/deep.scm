;; Recursion that is not in tail position, much deeper than the engine's stack: direct functions (src/direct-wasm.scm) must stop in time, whatever
;; their frames look like, and go on as segments. Then what can happen down there: errors, exits, continuations that come back, collections.
(define (size-argument default) (let ((a (command-line))) (if (pair? a) (string->number (car a)) default)))
(define n (size-argument 1000000))
(define (show name x) (display name) (display ": ") (write x) (newline))

(define (small n) (if (= n 0) 0 (begin (small (- n 1)) n)))          ; the smallest frame
(define (count-up n) (let loop ((i n) (l '())) (if (= i 0) l (loop (- i 1) (cons i l)))))
(define (sum l) (if (pair? l) (+ (car l) (sum (cdr l))) 0))
(define (copy l) (if (pair? l) (cons (car l) (copy (cdr l))) '()))
;; Many variables, most of them not in the frame: the engine's frame is large, and ours is not.
(define (wide n a b c d e f)
  (if (= n 0) (+ a b)
      (let* ((g (+ a n)) (h (bitwise-xor b g)) (i (+ c h)) (j (bitwise-and i 65535)) (k (+ d j)) (l (bitwise-xor k e)) (m (+ f l)))
        (let ((r (wide (- n 1) (bitwise-and g 255) (bitwise-and h 255) (bitwise-and i 255) (bitwise-and k 255) (bitwise-and l 255) (bitwise-and m 255))))
          (if (> r 1000000) (- r 1000000) (+ r 1))))))
;; Many variables that are.
(define (kept n a b c d e f)
  (if (= n 0) (+ a b)
      (let* ((g (+ a 1)) (h (+ b 2)) (r (kept (- n 1) b c d e f a)))
        (bitwise-and (+ (+ (+ r g) (+ h c)) (+ (+ d e) f)) 1048575))))
;; Two that call each other, with frames of different sizes
(define (even n a) (if (= n 0) a (let ((r (odd (- n 1) (+ a 1)))) (if (> n 5) r (+ r n)))))
(define (odd n a) (if (= n 0) (- 0 a) (let ((b (* 2 (bitwise-and a 7)))) (let ((r (even (- n 1) a))) (bitwise-and (+ r (+ a b)) 1048575)))))
(define (leaning n) (if (= n 0) '() (let ((l (leaning (- n 1)))) (cons l (small (bitwise-and n 3))))))
(define (height t) (if (pair? t) (+ 1 (max (height (car t)) (height (cdr t)))) 0))
(define (halves x n) (if (= n 0) x (/ (+ 1. (halves x (- n 1))) 2.)))        ; doubles

(define (shapes n)
  (list (small n) (sum (count-up n)) (length (copy (count-up n))) (wide n 1 2 3 4 5 6) (kept n 1 2 3 4 5 6) (even n 0) (height (leaning n)) (halves 3. n)))
(let again ((i 200)) (if (> i 0) (begin (shapes 100) (again (- i 1)))))      ; the engine should have optimized some of it
(show "shapes" (shapes n))
(show "again" (equal? (shapes n) (shapes n)))

;; Down there
(define (down n f) (if (= n 0) (f) (+ 1 (down (- n 1) f))))
(show "exit" (call/cc (lambda (k) (down n (lambda () (k 'out))))))
(show "error" (call/cc (lambda (k) (with-handler (lambda (e) (k (list (condition-message e) (condition-irritants e)))) (lambda () (down n (lambda () (car 5))))))))
(define (down-to-error n x) (if (= n 0) (vector-ref x 7) (+ 1 (down-to-error (- n 1) x))))
(show "error inside" (call/cc (lambda (k) (with-handler (lambda (e) (k (list (condition-message e) (condition-irritants e)))) (lambda () (down-to-error n (vector 1 2)))))))
(define later #f)
(define turns 0)
(let ((r (down (quotient n 10) (lambda () (call/cc (lambda (k) (set! later k) 0))))))
  (set! turns (+ turns 1))
  (show "came back" r)
  (if (< turns 4) (later turns)))
(define (down-and-up n k) (if (= n 0) (call/cc k) (let ((r (down-and-up (- n 1) k))) (if (pair? r) (cons n '()) (+ r 1)))))
(show "inside" (list (down-and-up 1000 (lambda (k) 5)) (down-and-up 1000 (lambda (k) (k 6))) (down-and-up n (lambda (k) (k '(1))))))
;; Integers that become large on the way up
(define (doubled n) (if (= n 0) 1 (let ((r (doubled (- n 1)))) (if (> r 1000000000000000) (- r 999999999999999) (+ r r)))))
(show "doubled" (doubled n))
