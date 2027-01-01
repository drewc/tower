;;; common.scm -- for the programs of this directory: checks, random numbers for each thread, atomic counters.

(define scale (if (pair? (command-line)) (string->number (car (command-line))) 1))
(define failures 0)
(define (check name got wanted)
  (if (equal? got wanted)
      (begin (print "ok " name) (flush-output))
      (begin (set! failures (+ failures 1))
             (print "FAILED " name)
             (write-limited (list 'got got 'wanted wanted) stdout 6 60)
             (newline) (flush-output))))
(define (finish-checks what) (print what (if (= failures 0) ": done" ": FAILED")) (exit (if (= failures 0) 0 1)))
(define (times n f) (let loop ((i 0)) (if (< i n) (begin (f i) (loop (+ i 1))))))
(define (sum l) (fold-left + 0 l))
(define (all-of n f) (map thread-join (map (lambda (i) (spawn (lambda () (f i)))) (iota n))))     ; at once: the list of the values

;; (random n) with a state of its own for each thread: (new-random seed) -> (lambda (n) ...)
(define (new-random seed)
  (let ((x (+ 1 (remainder (* (+ seed 7) 48271) 2147483646))))
    (lambda (n) (set! x (remainder (* x 48271) 2147483647)) (remainder (quotient x 1024) n))))

;; A number that threads add to without a mutex. (%record-cas! is for programs; %record-word-cas! only for the library: see src/prims.scm.)
(define-record cell value)
(define (add! c n) (let ((v (cell-value c))) (if (%record-cas! c 1 v (+ v n)) v (add! c n))))
(define (cell-max! c n) (let ((v (cell-value c))) (if (not (or (>= v n) (%record-cas! c 1 v n))) (cell-max! c n))))

;; Some work that the compiler does not remove.
(define (work n) (if (= n 0) 0 (+ 1 (work (- n 1)))))
;; Turn in a loop, without the scheduler, until c holds n. It is stopped at the end of its time slice, as all are. (add! c 0) reads what
;; is there now; a plain loop may see it only when it is interrupted, up to 5 ms later: tests/threads/seeing.scm.
(define (spin-until c n) (let loop () (if (not (= (add! c 0) n)) (loop))))
