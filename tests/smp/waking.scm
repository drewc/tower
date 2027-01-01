;; Is a processor woken when there is a thread for it? A thread that was overlooked stays in the queue of the processor that made it ready,
;; which runs it itself when it waits, or 5 ms later when its time slice is over. So a wake-up that is lost only costs time, and no result shows it.
;; Here whoever makes a thread ready keeps its processor (%hold!: no interruptions, no end of the time slice) until the other one has run. If nobody comes,
;; that is for ever: in the runtime with -DNO_SECOND_LOOK, where the ticker does not help. (With the ticker it is a millisecond.)
(include "common.scm")
(define cores (%core-count))
(define (held-until c n) (%hold!) (spin-until c n) (%let-go!))

;; One thread at a time, after a pause of 0 to some 30 microseconds: so the others are searching, or just going to sleep, or asleep.
(define (one-by-one n seed)
  (let ((ran (make-cell 0)) (go (new-channel)) (random (new-random seed)))
    (let ((t (spawn (lambda () (times n (lambda (i) (channel-receive! go) (add! ran 1)))))))
      (times n (lambda (i)
        (work (random (if (= 0 (remainder i 2)) 300 8000)))
        (%hold!) (channel-send! go i) (spin-until ran (+ i 1)) (%let-go!)))
      (thread-join t)
      (add! ran 0))))

;; Two at once, that meet: each keeps its processor until the other one is there. The second is ready while somebody searches already, and so
;; nobody is woken for it, but who finds the first has to wake another one.
(define (two-that-meet n seed)
  (let ((met (make-cell 0)) (random (new-random (+ 100 seed))))
    (times n (lambda (i)
      (let ((meet (lambda () (%hold!) (add! met 1) (let loop () (if (< (add! met 0) (* 2 (+ i 1))) (loop))) (%let-go!))))
        (work (random 3000))
        (%hold!)
        (let ((a (spawn meet)) (b (spawn meet)))
          (let loop () (if (< (add! met 0) (* 2 (+ i 1))) (loop)))
          (%let-go!)
          (thread-join a) (thread-join b)))))
    (add! met 0)))

;; In parts, each with a line of its own: who runs this can see that it goes on. While other programs want the same processors, each round takes until the
;; system runs the other thread, milliseconds instead of 20 microseconds; but if a wake-up is lost, there is no other line, ever.
(define (in-parts name f)
  (times 20 (lambda (i) (check (string-append name ", part " (number->string i)) (f i) #t))))
(if (>= cores 2) (in-parts "one thread at a time" (lambda (i) (= (one-by-one (* 15 scale) i) (* 15 scale)))))
(if (>= cores 3) (in-parts "two that meet" (lambda (i) (= (two-that-meet (* 10 scale) i) (* 20 scale)))))
(finish-checks "waking")
