;; Processors that go to sleep and are woken. A wake-up that is lost costs nothing but time in a program that has other things
;; to do, and in the real runtime the ticker finds what was overlooked, a millisecond later. So a program that merely ends proves nothing: run.sh
;; compiles the runtime with -DNO_SECOND_LOOK, where the ticker does not do that. Then this hangs if a single wake-up is lost.
(include "common.scm")

;; Two that wait for each other, again and again, a varying time apart: so each time one processor is just going to sleep.
(define (volley n pause)
  (let ((there (new-channel)) (back (new-channel)) (random (new-random n)))
    (let ((t (spawn (lambda () (times n (lambda (i) (channel-send! back (+ 1 (channel-receive! there)))))))))
      (let loop ((i 0) (x 0))
        (if (= i n) (begin (thread-join t) x)
            (begin (work (random pause)) (channel-send! there x) (loop (+ i 1) (channel-receive! back))))))))
(for-each (lambda (pause) (check (string-append "volley, up to " (number->string pause) " calls apart") (volley (* 4000 scale) pause) (* 4000 scale)))
          '(1 100 1000 10000))
(check "many volleys" (all-of 12 (lambda (i) (volley (* 1000 scale) (* 200 (+ i 1))))) (map (lambda (i) (* 1000 scale)) (iota 12)))

;; One wakes a thread and then computes: another processor has to do the rest, as this one does not wait.
(define (hand-out n)
  (let loop ((i 0) (done 0))
    (if (= i n) done
        (let* ((here (make-cell 0)) (t (spawn (lambda () (add! here 1) i))))
          (spin-until here 1)
          (loop (+ i 1) (if (= (thread-join t) i) (+ done 1) done))))))
(check "who computes does not run it" (hand-out (* 500 scale)) (* 500 scale))

;; As many as there are processors, and more, that go to sleep at the same time and are all woken by one.
(define (rounds threads n)
  (let ((m (new-mutex)) (room (new-waiting-room)) (here 0) (round 0) (wrong (make-cell 0)))
    (all-of threads
      (lambda (t)
        (times n (lambda (i)
          (with-mutex m
            (set! here (+ here 1))
            (if (= here threads)
                (begin (set! here 0) (set! round (+ round 1)) (notify-all! room))
                (let loop () (if (= round i) (begin (wait-in! room m) (loop)))))
            (if (not (or (= round (+ i 1)) (= round (+ i 2)))) (add! wrong 1)))))))         ; the next round may be over, not more: we are missing there
    (list round (cell-value wrong))))
(for-each (lambda (threads) (check (string-append (number->string threads) " threads meet") (rounds threads (* 300 scale)) (list (* 300 scale) 0)))
          '(2 3 17 100))

;; A tree: each thread starts two, and waits for them: nearly all processors look for work while there is little.
(define (tree d) (if (= d 0) 1 (let ((a (spawn (lambda () (tree (- d 1))))) (b (spawn (lambda () (tree (- d 1)))))) (+ (thread-join a) (thread-join b)))))
(times (* 30 scale) (lambda (i) (if (not (= (tree 8) 256)) (check "tree" 'wrong 256))))
(check "tree" 'done 'done)

;; Sleepers: the processor that watches the clock must be told of one that wakes up earlier.
(define (sleepers n)
  (all-of n (lambda (i) (let ((random (new-random i)))
                          (let loop ((j 0) (early 0))
                            (if (= j 5) early
                                (let* ((ns (* 1000 (+ 1 (random 3000)))) (start (%clock)))
                                  (sleep (/ ns 1e9))
                                  (loop (+ j 1) (if (< (- (%clock) start) ns) (+ early 1) early)))))))))
(check "sleepers: none early" (sum (sleepers (* 200 scale))) 0)
;; Another processor sleeps in the system until the later one is to wake up. It has to be told of the earlier one. This one is kept until the other sleeps.
(if (>= (%core-count) 2)
  (check "a later sleeper, then an earlier one"
    (let* ((sleeps (make-cell 0)) (late (begin (%hold!) (spawn (lambda () (add! sleeps 1) (sleep .3) 'late)))))
      (spin-until sleeps 1)
      (let ((start (%clock))) (let loop () (if (< (- (%clock) start) 2000000) (loop))))
      (%let-go!)
      (let ((start (%clock)))
        (sleep .01)
        (let ((soon? (< (- (%clock) start) 200000000))) (list soon? (thread-join late)))))
    '(#t late)))
;; Whoever takes something out of a full channel lets a sender in that waits, also one that waits in a `select'. Nobody receives again before the sender
;; has gone on: if it is forgotten, this is a deadlock.
(check "a sender that waits in select is let in"
  (sum (all-of 4 (lambda (k)
    (let ((c (new-channel 2)) (random (new-random k)))
      (let loop ((i 0) (n 0))
        (if (= i (* 100 scale)) n
            (begin
              (channel-send! c 1) (channel-send! c 2)
              (let ((t (spawn (lambda () (select ((send c 3) 3))))))
                (if (= 0 (random 2)) (thread-yield) (work (random 3000)))
                (let* ((a (channel-receive! c)) (sent (thread-join t)) (b (channel-receive! c)) (d (channel-receive! c)))
                  (loop (+ i 1) (if (equal? (list a sent b d) '(1 3 2 3)) (+ n 1) n)))))))))))
  (* 400 scale))
(finish-checks "parking")
