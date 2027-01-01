;; Time and the outside world: many sleepers at once, limits that end while the thing comes, and programs of the system whose end is an
;; input like any other. All these wake threads from a processor that watches, not from one that runs threads: other paths than in parking.scm.
(include "common.scm")

(define (micro n) (/ (exact->inexact n) 1000000))        ; microseconds: this language has no fractions
(define (nanoseconds seconds) (inexact->exact (floor (* seconds 1000000000))))

;; Never early, and nobody is forgotten. (How late is no question of right or wrong, and depends on what else the machine does.)
(define (naps threads n)
  (all-of threads (lambda (i)
    (let ((random (new-random i)))
      (let loop ((k 0) (early 0))
        (if (= k n) early
            (let* ((t (micro (random 3000))) (start (%clock)))
              (sleep t)
              (loop (+ k 1) (if (< (- (%clock) start) (nanoseconds t)) (+ early 1) early)))))))))
(check "sleepers, never early" (sum (naps 300 (* 5 scale))) 0)

;; What is received with a limit is not lost: each number comes out once, or is still in the channel. And #f does not come early.
(define (limits senders receivers n)
  (let ((c (new-channel 1)) (sent (make-cell 0)) (got (make-cell 0)) (early (make-cell 0)) (over (make-cell 0)))
    (let ((rs (map (lambda (i)
                     (spawn (lambda ()
                       (let ((random (new-random (+ 100 i))))
                         (let loop ()
                           (let* ((t (micro (random 400))) (start (%clock)) (x (channel-receive! c t #f)))
                             (if x (begin (add! got x) (loop))
                                 (begin
                                   (if (< (- (%clock) start) (nanoseconds t)) (add! early 1))
                                   (if (= (add! over 0) senders)
                                       (let rest () (let ((x (channel-receive! c 0 #f))) (if x (begin (add! got x) (rest)))))
                                       (loop))))))))))
                   (iota receivers))))
      (all-of senders (lambda (i)
        (let ((random (new-random i)))
          (times n (lambda (k)
            (let ((x (+ 1 (random 1000))))
              (if (= 0 (random 8)) (sleep (micro (random 300))))
              (if (channel-send! c x (micro (random 200))) (add! sent x)))))
          (add! over 1))))
      (for-each thread-join rs)
      (list (- (add! sent 0) (add! got 0)) (add! early 0)))))
(check "limits: nothing lost, nothing twice, not early" (limits 8 8 (* 200 scale)) '(0 0))

;; A mutex with a limit: whoever gives up does not have it, whoever has it is alone.
(define (alone threads n)
  (let ((m (new-mutex)) (inside (make-cell 0)) (most (make-cell 0)))
    (all-of threads (lambda (i)
      (let ((random (new-random i)))
        (times n (lambda (k)
          (if (mutex-lock! m (micro (random 100)))
              (begin (cell-max! most (+ 1 (add! inside 1))) (work (random 300)) (if (= 0 (random 10)) (thread-yield)) (add! inside -1) (mutex-unlock! m))))))))
    (list (add! inside 0) (add! most 0) (mutex-lock! m 0))))
(check "a mutex with limits" (alone 12 (* 300 scale)) '(0 1 #t))

;; Programs that end at the same time, while others compute and sleep: each thread has the end of its own.
(define (programs threads n)
  (all-of threads (lambda (i)
    (let loop ((k 0) (wrong 0))
      (if (= k n) wrong
          (let ((status (remainder (+ (* 7 i) k) 100)))
            (loop (+ k 1) (if (equal? (run-program "sh" "-c" (string-append "exit " (number->string status))) status) wrong (+ wrong 1)))))))))
(let ((others (map (lambda (i) (spawn (lambda () (times 200 (lambda (k) (work 2000) (if (= i 0) (sleep (micro 100)) (thread-yield))))))) (iota 4))))
  (check "programs of the system" (sum (programs 16 (* 3 scale))) 0)
  (for-each thread-join others))
(finish-checks "timers")
