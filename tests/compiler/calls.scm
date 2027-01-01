;; Calls of procedures that the compiler does not know, and loops around them (docs/DIRECT.md, "Unknown calls"): each number of
;; arguments, right and wrong; things that are no procedures; and loops whose body is copied behind a call: variables that change places, frames
;; of all sizes, allocation, tail calls, continuations that are entered again, interrupts. Prints nothing but the last line if good.

(define turns (let ((args (command-line))) (if (null? args) 100000 (string->number (car args)))))
(define failures 0)
(define (check name got wanted)
  (if (not (equal? got wanted))
      (begin (set! failures (+ failures 1)) (write (list name 'got got 'wanted wanted)) (newline))))
(define (message thunk) (try thunk condition->string))
(define (ends? s end) (and (string? s) (string-suffix? end s)))

;; A place that anything can be in.
(define places (make-vector 40 #f))
(define (put! i x) (vector-set! places i x))
(define (get i) (vector-ref places i))

;; ---- The number of arguments: 0 to 8, for each kind of procedure -----------------------------------
(put! 0 (lambda () '()))
(put! 1 (lambda (a) (list a)))
(put! 2 (lambda (a b) (list a b)))
(put! 3 (lambda (a b c) (list a b c)))
(put! 4 (lambda (a b c d) (list a b c d)))
(put! 5 (lambda (a b c d e) (list a b c d e)))
(put! 6 (lambda (a b c d e f) (list a b c d e f)))
(put! 7 (lambda (a b c d e f g) (list a b c d e f g)))
(put! 8 (lambda (a b c d e f g h) (list a b c d e f g h)))
(put! 9 list)
(put! 10 (lambda (a b . more) (cons a (cons b more))))
(put! 11 (case-lambda (() '()) ((a b) (list a b)) ((a b c . more) (cons a (cons b (cons c more))))))
(put! 12 (case-lambda ((a . l) (cons a l)) ((a b) 'never)))              ; no clause of its own for any number
(put! 13 (let ((x (get 39))) (case-lambda (() (if x x '())) ((a) (list a)))))          ; with a free variable
(define (takes? i n)
  (cond ((< i 9) (= i n)) ((= i 9) #t) ((= i 10) (>= n 2)) ((= i 11) (not (= n 1))) ((= i 12) (>= n 1)) (else (<= n 1))))
(define (call-with f n)                  ; not in tail position
  (car (list (case n
               ((0) (f)) ((1) (f 1)) ((2) (f 1 2)) ((3) (f 1 2 3)) ((4) (f 1 2 3 4)) ((5) (f 1 2 3 4 5)) ((6) (f 1 2 3 4 5 6))
               ((7) (f 1 2 3 4 5 6 7)) (else (f 1 2 3 4 5 6 7 8))))))
(define (go-to f n)                      ; a tail call
  (case n
    ((0) (f)) ((1) (f 1)) ((2) (f 1 2)) ((3) (f 1 2 3)) ((4) (f 1 2 3 4)) ((5) (f 1 2 3 4 5)) ((6) (f 1 2 3 4 5 6))
    ((7) (f 1 2 3 4 5 6 7)) (else (f 1 2 3 4 5 6 7 8))))
(define (upto n) (map (lambda (i) (+ i 1)) (iota n)))
(for-each
  (lambda (way)
    (for-each
      (lambda (i)
        (for-each
          (lambda (n)
            (let ((got (message (lambda () (way (get i) n)))))
              (if (takes? i n)
                  (check (list 'arguments i n) got (upto n))
                  (check (list 'wrong i n) (and (string? got) (string-prefix? "wrong number of arguments: " got) (ends? got (string-append "got " (number->string n)))) #t))))
          (iota 9)))
      (iota 14)))
  (list call-with go-to (lambda (f n) (apply f (upto n)))))
;; What is no procedure
(for-each
  (lambda (x)
    (check (list 'no-procedure x) (map (lambda (way) (string? (message (lambda () (way x 1))))) (list call-with go-to)) '(#t #t)))
  (list 1 1.5 1e300 'a "a" '(1) '#(1 2) #f '() #\a))
;; Continuations are procedures, too, and of any number of arguments that is awaited.
(check 'continuation (call-with (get 1) (call/cc (lambda (k) (put! 20 k) (k 1)))) '(1))
(check 'continuation-tail (+ 1 (call/cc (lambda (k) (go-to k 1)))) 2)
(check 'procedures (map procedure? (map get (iota 14))) (map (lambda (i) #t) (iota 14)))

;; ---- Loops --------------------------------------------------------------------------------------------
(put! 21 (lambda (x) (+ x 1)))
(put! 22 (lambda (x y) (- x y)))
(put! 23 (lambda (x) (cons x '())))
(define (repeat f n) (let loop ((i 0) (x 0)) (if (< i n) (loop (+ i 1) (f x)) x)))
(check 'repeat (repeat (get 21) turns) turns)
(check 'repeat-none (repeat 'no-procedure 0) 0)
(check 'repeat-wrong (map (lambda (f) (string? (message (lambda () (repeat f 3))))) (list 'f (get 0) (get 2) (get 7))) '(#t #t #t #t))
;; Variables change places around the call; all are new in each turn.
(define (rotate f n) (let loop ((i 0) (a 1) (b 2) (c 3) (d 4)) (if (= i n) (list a b c d) (let ((x (f i))) (loop x b c d a)))))
(check 'rotate (map (lambda (n) (rotate (get 21) n)) '(0 1 2 3 4 5)) '((1 2 3 4) (2 3 4 1) (3 4 1 2) (4 1 2 3) (1 2 3 4) (2 3 4 1)))
;; The procedure itself is another one in the next turn, and at last none.
(define (in-turn fs x) (let loop ((f (car fs)) (l (cdr fs)) (x x)) (let ((y (f x))) (if (null? l) y (loop (car l) (cdr l) y)))))
(check 'in-turn (in-turn (list (get 21) (get 23) car (get 21)) 1) 3)
(check 'in-turn-wrong (map (lambda (l) (string? (message (lambda () (in-turn l 1))))) (list (list (get 21) 5) (list (get 21) (get 2)) (list (get 21) '(1)))) '(#t #t #t))
;; Two calls in a turn, joins between them, a loop within a loop
(define (zigzag f g n)
  (let loop ((i 0) (x 0) (l '()))
    (if (= i n) (list x (length l))
        (let ((y (if (even? i) (f x) (g x 2))))
          (if (> y 10) (loop (+ i 1) 0 (cons (f y) l)) (loop (+ i 1) y l))))))
(define (zigzag-known n)
  (let loop ((i 0) (x 0) (k 0)) (if (= i n) (list x k) (let ((y (if (even? i) (+ x 1) (- x 2)))) (if (> y 10) (loop (+ i 1) 0 (+ k 1)) (loop (+ i 1) y k))))))
(check 'zigzag (zigzag (get 21) (get 22) 1000) (zigzag-known 1000))
(check 'zigzag-up (zigzag (get 21) (lambda (x y) (+ x y)) 1000)
       (let loop ((i 0) (x 0) (k 0)) (if (= i 1000) (list x k) (let ((y (+ x (if (even? i) 1 2)))) (if (> y 10) (loop (+ i 1) 0 (+ k 1)) (loop (+ i 1) y k))))))
(define (table f n) (let rows ((i 0) (s 0)) (if (= i n) s (rows (+ i 1) (let cells ((j 0) (s s)) (if (= j i) (f s) (cells (+ j 1) (f s))))))))
(check 'table (table (get 21) 100) 5050)
;; It allocates, and the frame is large: all that is saved must be found by the collector.
(define (wide f n)
  (let loop ((i 0) (a '()) (b '()) (c '()) (d '()) (e '()) (g '()) (h '()) (k '()) (m '()))
    (if (= i n) (map length (list a b c d e g h k m))
        (loop (+ i 1) (f i) (cons i a) (append b a) c (cons d e) (cons i '()) g (f h) (cons k '())))))
(check 'wide (wide (get 23) 1000) '(1 2 3 3 1000 1 1 1 1))
;; It allocates before the call only, and nobody else makes a test: more than fits into a block.
(put! 28 (lambda (p) (if (pair? p) (cdr p) p)))                         ; it can only return, so it has no test
(define (pairs f n) (let loop ((i 0) (x 0)) (if (= i n) x (loop (+ i 1) (f (cons 1 x))))))
(check 'pairs (pairs (get 28) (* 200 turns)) 0)
(define (doubles f n) (let loop ((i 0) (x 0.5)) (if (= i n) x (loop (+ i 1) (* 1.5 (f (+ x 1e300)))))))
(check 'doubles (doubles (lambda (x) (- x 1e300)) 10) 0.0)
;; A return has a copy of the loop, and one of what follows it, which needs much space itself: only with -DCHECK_HEAP one can see whether somebody has asked for it.
(define-macro (vector-of n x) `(vector ,@(map (lambda (i) x) (iota n))))
(define (crowded f n x)
  (let ((last (let loop ((i 0) (v x))
                (let ((w (vector-of 200 v)))
                  (if (= i n) w (let ((r (f (vector-ref w 7)))) (loop (+ i 1) (vector-ref (vector-of 9 r) 8))))))))
    (let ((u (vector-of 1100 last))) (vector-ref (vector-ref u 1099) 199))))
(check 'crowded (let loop ((i 0) (s 0)) (if (= i 300) s (loop (+ i 1) (+ s (crowded (get 21) 5 i))))) 46350)
;; More variables than any frame of usual size has
(define-macro (many-variables n)
  (let ((names (map (lambda (i) (string->symbol (string-append "v" (number->string i)))) (iota n))))
    `(define (many f n)
       (let loop ((i 0) ,@(map (lambda (v) `(,v 0)) names))
         (if (= i n) (+ ,@names) (let ((x (f i))) (loop (+ i 1) ,@(cdr names) x)))))))
(many-variables 60)
(check 'many (many (get 21) 1000) (apply + (map (lambda (i) (- 1000 i)) (iota 60))))

;; ---- A procedure that calls itself, and then goes on by itself ------------------------------------------
(define (tree n) (if (= n 0) 1 (cons (tree (- n 1)) (tree (- n 1)))))
(define (walk f t) (if (pair? t) (begin (walk f (car t)) (walk f (cdr t))) (f t)))
(define sum 0)
(put! 24 (lambda (x) (set! sum (+ sum x))))
(walk (get 24) (tree 10))
(check 'walk sum 1024)
(check 'walk-wrong (string? (message (lambda () (walk (get 0) (tree 3))))) #t)
(define (walk-exchanged f a b n) (if (= n 0) (f (- a b)) (begin (walk-exchanged f b a (- n 1)) (walk-exchanged f b a (- n 1)))))
(set! sum 0)
(walk-exchanged (get 24) 5 3 4) (check 'exchanged-even sum 32)
(walk-exchanged (get 24) 5 3 3) (check 'exchanged-odd sum 16)
(define (long-list n) (let loop ((i 0) (l 0)) (if (= i n) l (loop (+ i 1) (cons 1 l)))))        ; it ends in 0
(set! sum 0)
(walk (get 24) (cons (long-list turns) 0)) (check 'walk-long (+ sum 0) turns)

;; ---- Tail calls need no space, continuations can be entered again, an interrupt comes through ----------
(put! 25 (lambda (f n) (if (= n 0) 'done (f f (- n 1)))))
(define (bounce f n) (let loop ((i 0)) (if (= i 3) (f f n) (begin (f f 0) (loop (+ i 1))))))
(check 'bounce (bounce (get 25) (* 10 turns)) 'done)
(define (again f n)                      ; the frame of a turn is entered again: it must still hold what it held then
  (let ((entered 0) (saved #f))
    (let ((r (let loop ((i 0) (l '()))
               (if (= i n) (reverse l) (let ((x (f (lambda (k) (if (= i 3) (set! saved k)) i)))) (loop (+ i 1) (cons x l)))))))
      (set! entered (+ entered 1))
      (if (< entered 4) (saved (* 100 entered)) (list entered r)))))
(check 'again (again (lambda (g) (call/cc g)) 6) '(4 (0 1 2 300 4 5)))
;; On one core, only an interrupt ends this loop; on several, a collection must be able to stop it. If it cannot, all of this hangs.
(define stop? #f)
(define started? #f)
(put! 26 (lambda (x) (set! started? #t) x))
(define (forever f) (let loop ((i 0) (x 0)) (if stop? (= x 1) (loop (+ i 1) (f 1)))))
(let ((t (spawn (lambda () (forever (get 26))))))
  (let wait () (if (not started?) (begin (thread-yield) (wait))))
  (do ((i 0 (+ i 1))) ((= i 400)) (put! 27 (make-vector 100000 i)))
  (set! stop? #t)
  (check 'others-run (thread-join t) #t))

(display (if (= failures 0) "calls: all good\n" "calls: FAILED\n"))
(if (> failures 0) (exit 1))
