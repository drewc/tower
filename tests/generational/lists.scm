;; Lists that are built from their front, in loops that keep everything they need in variables (src/forwards.scm): such a loop marks the pair at the end
;; of the list once, when it is entered, and not at each store (`new-in-each-turn` in src/backend-c.scm). So here many collections come in the middle of
;; such loops, also in one around another, and the lists must be whole. With -DCHECK_HEAP, a mark that is missing is an error at once.
(define scale (if (pair? (command-line)) (string->number (car (command-line))) 1))
(define (check what l n f)
  (let loop ((l l) (i 0))
    (cond ((pair? l) (if (equal? (car l) (f i)) (loop (cdr l) (+ i 1)) (begin (print "FAILED: " what " at " i ": " (car l)) (exit 1))))
          ((not (= i n)) (print "FAILED: " what " has " i " elements, not " n) (exit 1)))))

(define (count i n) (if (= i n) '() (cons i (count (+ i 1) n))))                    ; nothing between two pairs
(define (vectors i n) (if (= i n) '() (cons (vector i (list i)) (vectors (+ i 1) n))))
(define (some i n) (cond ((= i n) '()) ((= 0 (remainder i 3)) (some (+ i 1) n)) (else (cons i (some (+ i 1) n)))))
(define (called f i n) (if (= i n) '() (cons (f i) (called f (+ i 1) n))))           ; a call in between, which may collect
(define (rows i n m)                     ; a list of lists: one such loop inside of another
  (if (= i n) '()
      (cons (let row ((j 0)) (if (= j m) '() (cons (+ i j) (row (+ j 1))))) (rows (+ i 1) n m))))
(define (two i n) (if (= i n) '() (cons i (cons (list i) (two (+ i 1) n)))))         ; two pairs in each turn
(define (flat i n m)                     ; the end of the list goes through an inner loop
  (if (= i n) '() (let inner ((j 0)) (if (= j m) (flat (+ i 1) n m) (cons (+ (* i m) j) (inner (+ j 1)))))))

(define (work thread)
  (do ((k 0 (+ k 1))) ((= k (* 4 scale)))
    (let ((n (+ 20000 (* 1000 thread) k)))
      (check "count" (count 0 n) n (lambda (i) i))
      (check "vectors" (vectors 0 n) n (lambda (i) (vector i (list i))))
      (check "some" (some 0 n) (- n (quotient (+ n 2) 3)) (lambda (i) (+ i 1 (quotient i 2))))
      (check "called" (called (lambda (i) (count 0 (remainder i 20))) 0 n) n (lambda (i) (iota (remainder i 20))))
      (check "map" (map (lambda (x) (* 2 x)) (count 0 n)) n (lambda (i) (* 2 i)))
      (check "rows" (rows 0 200 100) 200 (lambda (i) (iota 100 i)))
      (check "two" (two 0 n) (* 2 n) (lambda (i) (if (even? i) (quotient i 2) (list (quotient i 2)))))
      (check "flat" (flat 0 200 100) 20000 (lambda (i) i))))
  #t)
(work 0)
(if (every (lambda (x) x) (parallel-map work (iota 5 1))) (print "ok: lists built from the front"))
