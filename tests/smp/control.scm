;; Continuations, dynamic-wind, exceptions and parameters, when threads give them to each other.
(import (scheme base) (scheme write) (scheme time) (scheme process-context) (scheme lazy) (tower threads))

(define scale (let ((l (cdr (command-line)))) (if (pair? l) (string->number (car l)) 1)))
(define failures 0)
(define (check name got wanted)
  (if (equal? got wanted) (begin (display "ok ") (display name))
      (begin (set! failures (+ failures 1)) (display "FAILED ") (display name) (display ": ") (write got) (display ", wanted ") (write wanted)))
  (newline) (flush-output-port))
(define (iota n) (let loop ((i (- n 1)) (l '())) (if (< i 0) l (loop (- i 1) (cons i l)))))
(define (work n) (if (= n 0) 0 (+ 1 (work (- n 1)))))
(define (times n f) (let loop ((i 0)) (if (< i n) (begin (f i) (loop (+ i 1))))))
(define (all-of n f) (map thread-join (map (lambda (i) (spawn (lambda () (f i)))) (iota n))))

;; A continuation captured by one thread, with a deep stack, and called by many others at the same time, several times each. Each of them goes
;; on with that stack, and ends with the value it gives: the frames must not be shared. The stack holds fresh objects, and there are collections.
(define (many-users depth users)
  (let ((k #f))
    (define (down n) (if (= n 0) (call/cc (lambda (c) (set! k c) 0)) (let ((l (list n))) (+ (down (- n 1)) (car l)))))
    (let ((first (thread-join (spawn (lambda () (down depth))))))
      ;; What comes after `down' in that thread is its end. Whoever calls k goes on there: so it ends itself, with the value of `down'.
      (cons first (map thread-join (map (lambda (i) (spawn (lambda () (k (+ i 1)) 'not-here))) (iota users)))))))
(let loop ((i 0))
  (if (= i (* 20 scale)) (check "a continuation used by many threads" 'done 'done)
      (let* ((depth (* 37 (+ i 1))) (s (quotient (* depth (+ depth 1)) 2)) (got (many-users depth 8)) (wanted (map (lambda (i) (+ s i)) (iota 9))))
        (if (equal? got wanted) (loop (+ i 1)) (check "a continuation used by many threads" got wanted)))))

;; The same inside one thunk, so that we see all values: a generator whose consumer is another thread each time.
(define (make-generator depth)
  (define return #f)
  (define (walk n) (if (= n 0) 0 (begin (call/cc (lambda (rest) (set! resume (lambda () (rest #f))) (return n))) (+ 1 (walk (- n 1))))))
  (define resume (lambda () (walk depth) (return 'end)))
  (lambda () (call/cc (lambda (r) (set! return r) (resume)))))
(define (pass-around depth threads)     ; the threads take turns, by channels in a ring
  (let* ((g (make-generator depth)) (posts (list->vector (map (lambda (i) (new-channel 1)) (iota threads)))) (result (new-channel 1)))
    (for-each (lambda (i)
                (spawn (lambda ()
                  (let loop ()
                    (let ((l (channel-receive! (vector-ref posts i))))
                      (if (not (eof-object? l))
                          (let ((x (g)))
                            (if (eq? x 'end) (channel-send! result l)
                                (begin (channel-send! (vector-ref posts (modulo (+ i 1) threads)) (cons x l)) (loop))))))))))
              (iota threads))
    (channel-send! (vector-ref posts 0) '())
    (let ((l (channel-receive! result))) (for-each channel-close! (vector->list posts)) l)))
(check "a generator that goes from thread to thread" (pass-around (* 300 scale) 5) (map (lambda (i) (+ i 1)) (iota (* 300 scale))))
(check "many generators" (all-of 10 (lambda (i) (length (pass-around (* 50 scale) (+ i 2))))) (map (lambda (i) (* 50 scale)) (iota 10)))

;; Parameters: each thread has its own bindings, those of its parent at the time it was started; and they stay when it moves.
(define p (make-parameter 0))
(define q (make-parameter 10 (lambda (x) (* x 2))))
(define (nested d expected)
  (if (not (equal? (p) expected)) (error "parameter" (p) expected))
  (if (= d 0) 1
      (let ((l (map (lambda (i) (parameterize ((p (+ (* 3 expected) i)) (q i))
                                  (spawn (lambda () (thread-yield)
                                                    (if (not (= (q) (* 2 i))) (error "q" (q) i))
                                                    (nested (- d 1) (+ (* 3 expected) i))))))
                    '(0 1 2))))
        (thread-yield)
        (if (not (equal? (p) expected)) (error "parameter after" (p) expected))
        (apply + (map thread-join l)))))
(check "parameters of a tree of threads" (nested 6 0) 729)
(check "outside they are as before" (list (p) (q)) '(0 20))
(check "bindings while others run"
  (all-of 20 (lambda (i) (let loop ((n (* 200 scale)) (bad 0))
                           (if (= n 0) bad
                               (parameterize ((p (cons i n)))
                                 (if (= 0 (modulo n 5)) (thread-yield) (work 20))
                                 (loop (- n 1) (if (equal? (p) (cons i n)) bad (+ bad 1))))))))
  (map (lambda (i) 0) (iota 20)))

;; An exception goes to whoever joins, with the object itself, and `after' of each dynamic-wind runs once, inside out, first.
(define (fails-inside depth object)
  (let ((trace '()))
    (define t (spawn (lambda ()
                (let down ((n depth))
                  (dynamic-wind (lambda () (set! trace (cons n trace)) (if (= 0 (modulo n 3)) (thread-yield)))
                                (lambda () (if (= n 0) (raise object) (down (- n 1))))
                                (lambda () (if (= 0 (modulo n 4)) (sleep 1e-6)) (set! trace (cons (- n) trace)))))) 'fails))
    (let ((got (guard (e (#t e)) (thread-join t)))) (list (eq? got object) trace))))
(define quiet (open-output-string))
(parameterize ((current-error-port quiet))
  (let ((wanted (append (reverse (map - (iota 6))) (iota 6))))
    (check "exceptions and dynamic-wind"
      (all-of 30 (lambda (i) (fails-inside 5 (list i)))) (map (lambda (i) (list #t wanted)) (iota 30)))))

;; Leave a dynamic-wind by a continuation, and enter it again, in a thread that has moved to another processor meanwhile.
(define (in-and-out n)
  (let ((ins 0) (outs 0) (k #f) (i 0))
    (dynamic-wind (lambda () (set! ins (+ ins 1)))
                  (lambda () (call/cc (lambda (c) (set! k c))) (thread-yield) (work 50))
                  (lambda () (set! outs (+ outs 1))))
    (set! i (+ i 1))
    (thread-yield)
    (if (< i n) (k #f))
    (list i ins outs)))
(check "in and out" (all-of 16 (lambda (i) (in-and-out (* 100 scale)))) (map (lambda (i) (let ((n (* 100 scale))) (list n n n))) (iota 16)))

;; A mutex is free after its holder has left in any way.
(let ((m (new-mutex)) (inside 0) (wrong 0))
  (all-of 12 (lambda (t)
    (times (* 200 scale) (lambda (i)
      (guard (e (#t #f))
        (call/cc (lambda (out)
          (with-mutex m
            (if (not (= inside 0)) (set! wrong (+ wrong 1)))
            (set! inside (+ inside 1))
            (if (= 0 (modulo i 7)) (thread-yield))
            (set! inside (- inside 1))
            (case (modulo (+ i t) 3) ((0) (raise 'out)) ((1) (out #f)) (else #f))))))))))
  (check "with-mutex, left in three ways" (list wrong inside (mutex-lock! m 0)) '(0 0 #t)))

;; A promise that several threads force has one value.
(check "promises"
  (let loop ((i 0))
    (if (= i (* 200 scale)) 'one
        (let* ((p (delay (begin (work 100) (list i)))) (l (all-of 4 (lambda (t) (force p)))))
          (if (let same ((l l)) (or (null? (cdr l)) (and (eq? (car l) (cadr l)) (same (cdr l))))) (loop (+ i 1)) (list 'several i)))))
  'one)
(display (if (= failures 0) "control: done" "control: FAILED")) (newline)
(exit (if (= failures 0) 0 1))
