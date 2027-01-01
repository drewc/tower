;; Procedures that also have a direct version (docs/DIRECT.md), in all the situations
;; where it has to stop, and segments go on: deep recursion, errors, flonums, a full
;; heap, other threads. Prints nothing but the last line if good.

(define (size-argument default)
  (let ((args (command-line))) (if (null? args) default (string->number (car args)))))

(define failures 0)
(define (check name got wanted)
  (if (not (equal? got wanted))
      (begin (set! failures (+ failures 1)) (write (list name 'got got 'wanted wanted)) (newline))))
(define (message thunk) (try thunk condition->string))

;; ---- Tail calls between direct functions of different arity: millions of them take no stack of C.
(define (ping n a b) (if (= n 0) (+ a b) (pong (- n 1) (+ a 1))))
(define (pong n a) (if (= n 0) a (ping (- n 1) a 0)))
(define (tree-of-pings n long) (if (< n 2) (ping long 0 0) (+ (tree-of-pings (- n 1) long) (tree-of-pings (- n 2) long))))
(check 'ping-pong (tree-of-pings 3 (string->number "10000000")) 15000000)

;; ---- Numbers: fixnums, flonums, those that need a box, overflow, errors. Known only at run time.
(define numbers (map string->number '("0" "20" "20." "1e300" "1152921504606846975")))
(define zero (car numbers))
(define huge (list-ref numbers 3))
(define greatest (list-ref numbers 4))

(define (fib n) (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))
(check 'fib (map fib (list 20 20. 21)) '(6765 6765. 10946))
(check 'fib-error (message (lambda () (fib 'a))) "<: not both numbers: a 2")

(define (ack m n)
  (cond ((= m 0) (+ n 1)) ((= n 0) (ack (- m 1) 1)) (else (ack (- m 1) (ack m (- n 1))))))
(check 'ack (list (ack 2 9) (ack 2. 9) (ack 2 9.) (ack 3 6)) '(21 21 21 509))

(define (sum n last) (if (= n 0) last (+ n (sum (- n 1) last))))
(define (total n) (quotient (* n (+ n 1)) 2))
(define (check-sums n)
  (check 'sum (sum n 0) (total n))
  (check 'sum-flonum (sum n .5) (+ (total n) .5))        ; stops on the way back, each time
  (check 'sum-box (sum n huge) huge)
  (check 'sum-overflow (message (lambda () (sum n greatest))) (message (lambda () (+ 1 greatest))))
  (check 'sum-error (message (lambda () (sum n 'x))) (message (lambda () (+ 1 (car '(x)))))))
(define (product n x) (if (= n 0) x (* 1.5 (product (- n 1) x))))
(check 'product (list (product 3 2) (product 900 1.) (< 1e300 (product 100 huge))) (list 6.75 (product 900 1) #t))
(define (halves n) (if (<= n 1) n (+ 1 (halves (/ n 2)))))
(define (divide-by l) (if (pair? l) (/ (divide-by (cdr l)) (car l)) 1000))
(check 'divide (list (halves 1024) (halves 24) (divide-by '(5 4)) (divide-by '(3. 16)) (message (lambda () (divide-by '(1 0 2)))))
       (list 11 5.75 50 (/ 62.5 3) (message (lambda () (/ 500 zero)))))

;; ---- Lists: allocation, errors far down
(define (count-up n) (let loop ((i n) (l '())) (if (= i 0) l (loop (- i 1) (cons i l)))))
(define (add-one l) (if (null? l) '() (cons (+ 1 (car l)) (add-one (cdr l)))))
(define (tag l) (if (pair? l) (let ((r (tag (cdr l)))) (vector (car l) r)) l))
(define (untag v) (if (vector? v) (cons (vector-ref v 0) (untag (vector-ref v 1))) v))
(define (check-lists n)
  (let ((l (count-up n)))
    (check 'add-one (fold-left + 0 (add-one l)) (+ n (total n)))
    (check 'untag (equal? (untag (tag l)) l) #t)
    (check 'improper (message (lambda () (add-one (append l 'end)))) (message (lambda () (car zero-or-end))))))
(define zero-or-end 'end)

(define (make-tree d) (if (= d 0) '() (cons (make-tree (- d 1)) (make-tree (- d 1)))))
(define (nodes t) (if (pair? t) (+ 1 (nodes (car t)) (nodes (cdr t))) 0))
(define (check-trees d times) (if (> times 0) (begin (check 'tree (nodes (make-tree d)) (- (shift-left 1 d) 1)) (check-trees d (- times 1)))))

;; What is written behind the last way into a join must not be the code for stopping: there the effect was made twice.
(define counted (vector 0))
(define (count-nested l n)
  (if (pair? l)
      (let ((x (if (eq? n 'a) 0
                   (let ((v (vector-ref (car (count-nested (cdr l) n)) 0)))
                     (vector-set! counted 0 (+ 1 (vector-ref counted 0)))
                     v))))
        (cons (vector x n) (count-nested (cdr l) x)))
      (cons (vector n) l)))
(check 'join (list (length (count-nested (count-up 4) 7)) (vector-ref counted 0)) '(5 15))

;; ---- Effects must happen once. A flonum in the vector stops the function between two of them.
(define (increase! v i)
  (if (< i (vector-length v))
      (let ((after (increase! v (+ i 1))) (x (+ 1 (vector-ref v i))))
        (vector-set! v i x)
        after)
      i))
(define (visits! v i)                    ; before the call
  (if (fixnum? i)
      (let ((next (if (= i 0) #f (- i 1))))
        (vector-set! v i (cons 'visited (vector-ref v i)))
        (visits! v next)
        i)
      0))
(define (check-effects n)
  (let ((v (make-vector n 0)) (w (make-vector n '())))
    (let loop ((i 3)) (if (< i n) (begin (vector-set! v i 0.5) (loop (+ i 17)))))
    (check 'length (increase! v 0) n)
    (increase! v 0)
    (check 'increased (let loop ((i 0) (good 0)) (if (< i n) (loop (+ i 1) (if (= (vector-ref v i) (if (and (> i 2) (= (remainder (- i 3) 17) 0)) 2.5 2)) (+ good 1) good)) good)) n)
    (visits! w (- n 1))
    (check 'visited-once (let loop ((i 0) (good 0)) (if (< i n) (loop (+ i 1) (if (equal? (vector-ref w i) '(visited)) (+ good 1) good)) good)) n)))

;; ---- Control: loops and joins around calls, tail calls, free variables, unused results, many arguments
(define (partitions n greatest)          ; a loop with a call inside
  (if (= n 0) 1
      (let loop ((k (if (< n greatest) n greatest)) (count 0))
        (if (= k 0) count (loop (- k 1) (+ count (partitions (- n k) k)))))))
(check 'partitions (map (lambda (n) (partitions n n)) '(1 5 10 30)) '(1 7 42 5604))
(define (collatz n)                      ; calls in a test; code after a join
  (let* ((next (if (= (remainder n 2) 0) (quotient n 2) (+ (* 3 n) 1)))
         (rest (if (= n 1) 0 (collatz next)))
         (more (if (> rest 10) (- rest 10) (if (= n 1) 0 (nodes '((a) b))))))
    (vector more)
    (if (= n 1) 0 (+ rest 1))))
(check 'collatz (map collatz '(1 6 27)) '(0 8 111))
(define (even-steps n) (if (= n 0) (nested 0) (odd-steps (- n 1))))
(define (odd-steps n) (if (= n 0) 'odd (even-steps (- n 1))))
(define (nested n) (if (= n 0) 'even (begin (even-steps n) (list (nested (- n 1))))))
(check 'tail-calls (list (even-steps 3000000) (even-steps 3000001) (nested 3)) '(even odd (((even)))))
(define (many a b c d e) (if (= a 0) (list a b c d e) (cons (many (- a 1) c d e b) a)))
(check 'many (many 2 'b 'c 'd 'e) '(((0 d e b c) . 1) . 2))
(define (with-free a b)
  (define (walk l) (if (pair? l) (cons (+ a (car l)) (walk (cdr l))) (list b (walk-again a))))
  (define (walk-again n) (if (= n 0) (list a) (cons b (walk-again (- n 1)))))
  (list walk (walk '(1 2 3))))
(check 'free (cadr (with-free 2 'b)) '(3 4 5 b (b b 2)))
(check 'free-closure ((car (with-free 1 'c)) '(1 2.5)) '(2 3.5 c (c 1)))

;; ---- Continuations: the stack below may come from functions that stopped
(define (walk-with k l) (if (pair? l) (+ (car l) (walk-with k (cdr l))) (if k (k 'out) 0)))
(check 'escape (call/cc (lambda (k) (sum 10 0) (walk-with k (count-up 5000)))) 'out)
(define resume #f)
(define times 0)
(let ((x (sum 2000 (call/cc (lambda (k) (set! resume k) 0)))))
  (set! times (+ times 1))
  (check 'again x (+ (total 2000) (- times 1)))
  (if (< times 4) (resume times)))

;; ---- More space at once than the reserve of 1024 words: the test must ask for it
(define-macro (wide n x) (cons 'vector (map (lambda (i) x) (iota n))))
(define (wide-tree d i) (if (= d 0) (wide 1100 i) (cons (wide-tree (- d 1) i) (wide-tree (- d 1) (+ i 1)))))
(define (sum-wide t)
  (if (pair? t) (+ (sum-wide (car t)) (sum-wide (cdr t))) (+ (vector-ref t 0) (vector-ref t 1099))))

;; A double that is there between an effect and what may stop behind it: found by the fuzzer (--direct, number 1148), the compiler gave up here.
(define place (vector 0 0 0))
(define (doubles-behind-effects n a b)
  (if (< n 1) (let ((x 1e300)) (if (pair? x) (car x) x))
      (- (doubles-behind-effects (- n 1) (* (let ((x (doubles-behind-effects (- n 2) b a))) (vector-set! place 1 x) (- 10 .5)) 1) (let ((x (+ (+ n a) 1))) (if (pair? x) (car x) x)))
         (let ((x (+ n b))) (if (pair? x) (car x) x)))))

;; ---- Threads: a long computation lets others run; so does a loop that calls
(define (count-calls n) (if (= n 0) 1 (+ (count-calls (- n 1)) (count-calls (- n 1)))))
(define flag (vector #f))
(define (small n) (if (= n 0) 0 (+ 1 (small (- n 1)))))
(define (wait-for flag n) (if (vector-ref flag 0) n (begin (small 0) (wait-for flag (small 1)))))
(define (check-threads n)
  (let* ((order '())
         (long (spawn (lambda () (let ((x (count-calls n))) (set! order (cons 'long order)) x))))
         (short (spawn (lambda () (set! order (cons 'short order)))))
         (waiting (spawn (lambda () (wait-for flag 0))))
         (setting (spawn (lambda () (vector-set! flag 0 #t)))))
    (check 'long (thread-join long) (shift-left 1 n))
    (check 'waited (<= 0 (thread-join waiting) 1) #t)
    (thread-join short)
    (check 'order order '(long short))
    (check 'parallel (map thread-join (map (lambda (i) (spawn (lambda () (check-trees 12 5) (sum 3000 i)))) (iota 20)))
           (map (lambda (i) (+ (total 3000) i)) (iota 20)))))

;; A function that is split: its rest gets a double that its head has computed. This was once passed as an integer in C.
(define (double-for-rest x n)
  (let ((y (* x 2.)))
    (if (fixnum? x) (- y 100.) (if (= n 0) y (+ (double-for-rest y (- n 1)) (double-for-rest (- x 1.) (- n 1)))))))
(define (double-in-closure k)
  (define (h x n) (let ((y (* x 1.5))) (if (= n 0) (+ y k) (begin (h y (- n 1)) (h (- y 1.) (- n 1))))))
  h)

(for-each (lambda (n) (check-sums n) (check-lists n) (check-effects n)) '(1 10 500 1000 5000))
(let ((n (size-argument 200000))) (check-sums n) (check-lists n) (check-effects n))
(check-trees 16 10)
(check 'double-for-rest (list (double-for-rest 1. 3) (double-for-rest 1 3) ((double-in-closure 10.) 1. 4)) '(16. -98. 5.40625))
(check 'doubles-behind-effects (doubles-behind-effects 5 1e300 2) -7.)
(check 'wide (sum-wide (wide-tree 8 1)) 2560)
(check-threads 26)
(display (if (= failures 0) "direct: all good" "direct: FAILURES"))
(newline)
(exit (if (= failures 0) 0 1))
