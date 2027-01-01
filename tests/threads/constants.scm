;; Constants of the program that are changed: quoted lists and vectors, which are outside of the heap. A collection looks only at the pages of them that
;; somebody has written (heap.c, `struct constants`), and the copying collector protects the others: so there are quiet times here, in which they are
;; protected, and then several threads write to the same pages at once. What each place should hold is known. The argument scales the amount of work (1).

(define scale (if (pair? (command-line)) (string->number (car (command-line))) 1))
(define threads 6)
(define-macro (constant-vector n) `(quote ,(make-vector n 0)))
(define-macro (constant-list n) `(quote ,(iota n)))
(define size 6000)
(define v (constant-vector 6000))        ; 12 pages, and each thread has places in all of them
(define l (constant-list 3000))
(define pairs (let ((p (make-vector (length l) #f))) (let loop ((l l) (i 0)) (if (pair? l) (begin (vector-set! p i l) (loop (cdr l) (+ i 1))) p))))

(define (allocate n) (let loop ((i 0) (l '())) (if (< i n) (loop (+ i 1) (if (= 0 (remainder i 100)) '() (cons (vector i i) l))) l)))
(define (collections n) (let ((end (+ (%gc-count) n))) (let loop () (if (< (%gc-count) end) (begin (allocate 10000) (loop))))))
(define (new-value thread i) (list thread (vector i (number->string i))))
(define (good? x thread i) (and (pair? x) (eq? (car x) thread) (eq? (vector-ref (cadr x) 0) i) (equal? (vector-ref (cadr x) 1) (number->string i))))
(define (each-place thread step f) (let loop ((i thread)) (if (< i size) (begin (f i) (loop (+ i (* threads step)))))))
(define (all-threads f) (if (not (every (lambda (x) x) (parallel-map (lambda (t) (f t) #t) (iota threads)))) (error "a thread has failed")))
(define (wrong what i x) (print "FAILED: " what " " i ": " x) (exit 1))

;; step: how many of the places are written; everything between them stays a fixnum
(define (round step)
  (all-threads (lambda (t)
    (each-place t step (lambda (i)
      (vector-set! v i (new-value t i))
      (if (< i (vector-length pairs)) (set-car! (vector-ref pairs i) (new-value t i)))))
    (allocate 1000)
    (each-place t step (lambda (i) (if (not (good? (vector-ref v i) t i)) (wrong "vector" i (vector-ref v i)))))))
  (collections 3)                        ; nobody else knows these objects
  (all-threads (lambda (t)
    (each-place t step (lambda (i)
      (if (not (good? (vector-ref v i) t i)) (wrong "vector, later" i (vector-ref v i)))
      (if (< i (vector-length pairs)) (begin (if (not (good? (car (vector-ref pairs i)) t i)) (wrong "list" i (car (vector-ref pairs i))))
                                             (set-car! (vector-ref pairs i) i)))
      (vector-set! v i 0)))))
  (if (not (equal? l (iota (vector-length pairs)))) (wrong "the list" 0 l))
  (collections 36))                      ; now they are quiet

(collections 2)
(do ((i 0 (+ i 1))) ((= i scale)) (for-each round '(1 7 97 500)))
;; An object that only a constant refers to, and that gets old there; then the constant refers to something newer.
(define kept '(kept #f))
(do ((i 0 (+ i 1))) ((= i 30))
  (if (= 0 (remainder i 10)) (set-car! (cdr kept) (new-value 'kept i)))
  (collections 1)
  (if (not (good? (cadr kept) 'kept (* 10 (quotient i 10)))) (wrong "the last" i kept)))
(set-cdr! kept (list (new-value 'kept 0)))
(collections 2)
(if (not (good? (cadr kept) 'kept 0)) (wrong "a new end of a quoted list" 0 kept))
(print "ok: constants that are changed")
