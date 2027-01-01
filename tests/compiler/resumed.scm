;; Loops that are interrupted, by a full heap or since it is another thread's turn, with what they need in all the places there are: registers,
;; vm.more, frames that are still in place, closures, C doubles. With --small they go on in the segment that they had to leave: see `home-of!` in
;; src/cut.scm. Threads do the same at the same time and compare. Prints nothing but the last line if good.

(define (size-argument default)
  (let ((args (command-line))) (if (null? args) default (string->number (car args)))))
(define turns (size-argument 100000))
(define failures 0)
(define (check name got wanted)
  (if (not (equal? got wanted))
      (begin (set! failures (+ failures 1)) (write (list name 'got got 'wanted wanted)) (newline))))

(define other 'other)
(define (opaque x) (if (eq? other 'never) (list (opaque x)) x))      ; a call that nobody inlines, and which returns x

;; At the start of a procedure. Seven that change, so four are not in registers.
(define (seven n) (let loop ((i 0) (a 1) (b 2) (c 3) (d 4) (e 5) (f 6)) (if (= i n) (list a b c d e f) (loop (+ i 1) b c d e f a))))
;; It allocates, and needs others that do not change.
(define (pairs n x y) (let loop ((i 0) (l '())) (if (= i n) (list x y (length l) l) (loop (+ i 1) (cons (if (even? i) x y) l)))))
;; Captured variables, one of which changes.
(define (counter start) (let ((sum start)) (lambda (n x) (let loop ((i 0)) (if (< i n) (begin (set! sum (+ sum x)) (loop (+ i 1))) (list sum start x))))))
;; Doubles that change, and one that does not.
(define (doubles n step) (let ((step (* 1.0 step)) (half (/ step 2.0))) (let loop ((i 0) (s 0.0) (p 1.0)) (if (= i n) (list s p half) (loop (+ i 1) (+ s step) (- p))))))
;; Captured variables that are used only behind a loop, with no call in between: a segment that goes on in the loop must load them again.
(define (captured x step)
  (let ((half (/ step 2.0)))
    (lambda (l) (let ((m (map (lambda (e) (cons e e)) (reverse l)))) (list x (* half 2.0) (car (car m)) (length m))))))
;; Behind calls: what they find in their frame stays there, but for what a loop changes.
(define (behind n a b)
  (let* ((c (opaque (list a))) (d (opaque (list b))))
    (let loop ((i 0) (s 0)) (if (< i n) (loop (+ i 1) (+ s i))
      (let* ((e (opaque (list s a))) (l (let again ((i 0) (l '())) (if (< i n) (again (+ i 1) (cons i l)) l))))
        (list a b c d e (length l) (opaque s) a b c d))))))
;; One inside of the other, with and without calls; an inner one that does nothing at all; two after another.
(define (nested n f)
  (let outer ((i 0) (s 0))
    (if (= i n) s
        (let ((k (opaque (remainder i 7))))
          (let inner ((j k) (s s)) (if (= j 5) (outer (+ i 1) s) (inner (if (> j 5) (- j 1) (+ j 1)) (+ s (f (+ i j))))))))))
(define (nested-tight n x)
  (let outer ((i 0) (s 0))
    (if (= i n) (list x s)
        (let inner ((j 0) (s s)) (if (= j 20) (outer (+ i 1) (+ s 1)) (inner (+ j 1) (+ s j)))))))
(define (two n x) (let ((l (let loop ((i 0) (l '())) (if (= i n) l (loop (+ i 1) (cons i l)))))) (let loop ((l l) (s 0)) (if (pair? l) (loop (cdr l) (+ s (car l))) (list x s)))))
;; Counted ones, in vectors: src/counted.scm.
(define (filled n x) (let ((v (make-vector n 0))) (let loop ((i 0)) (if (< i n) (begin (vector-set! v i (+ i x)) (loop (+ i 1))))) (let loop ((i 0) (s 0)) (if (< i n) (loop (+ i 1) (+ s (vector-ref v i))) (list x s)))))

(define (triangle n) (quotient (* n (- n 1)) 2))
(define (all round)
  (define n (+ turns (remainder round 13)))
  (define x (list round))
  (check 'seven (seven n) (let ((l '(1 2 3 4 5 6)) (k (remainder n 6))) (append (list-tail l k) (list-head l k))))
  (let ((p (pairs n x round))) (check 'pairs (list (car p) (cadr p) (caddr p)) (list x round n))
    (check 'pairs-all (every (lambda (y) (or (eq? y x) (eq? y round))) (cadddr p)) #t))
  (let ((c (counter round))) (c n 1) (check 'counter (c n 2) (list (+ round (* 3 n)) round 2)))
  (check 'doubles (doubles n 3) (list (* 3.0 n) (if (even? n) 1.0 -1.0) 1.5))
  (let ((f (opaque (captured x (* 1.0 n)))) (l (iota n)))  ; often enough that the heap is full during the loop, at least once
    (let again ((k 0)) (if (< k 30) (begin (check 'captured (f l) (list x (* 1.0 n) (- n 1) n)) (again (+ k 1))))))
  (check 'behind (behind n x round) (let ((s (triangle n))) (list x round (list x) (list round) (list s x) n s x round (list x) (list round))))
  (check 'nested (nested n (lambda (i) (if (< i 0) x 1))) (let loop ((i 0) (s 0)) (if (= i n) s (loop (+ i 1) (+ s (let ((k (remainder i 7))) (if (> k 5) (- k 5) (- 5 k))))))))
  (check 'nested-tight (nested-tight n x) (list x (* n 191)))
  (check 'two (two n x) (list x (triangle n)))
  (check 'filled (filled n round) (list round (+ (triangle n) (* n round)))))

(all 0)
(for-each thread-join (map (lambda (t) (spawn (lambda () (let loop ((round (* 100 t))) (if (< (remainder round 100) 12) (begin (all round) (loop (+ round 1)))))))) (iota 8)))
(print (if (= failures 0) "resumed: all good" "resumed: FAILED"))
(exit (if (= failures 0) 0 1))
