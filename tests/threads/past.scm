;;; Time limits that are over before they begin: nothing waits for them, on any path. In the core they are seconds from now; for the clock below them, a time
;;; may also be before its beginning, and so negative. past-18.scm is the same for (srfi 18).
(define (check what value expected) (if (not (equal? value expected)) (begin (print "FAILED: " what ": " value) (exit 1))))
(check "the clock" (map %passed? (list 0 -1 (- (%clock) 1000000000000000000) (- (%clock) 1) (+ (%clock) 3600000000000))) '(#t #t #t #t #f))
(define never (new-channel 1))
(define waits (spawn (lambda () (channel-receive! never))))
(define m (new-mutex))
(define full (new-channel 1))
(channel-send! full 1)
(mutex-lock! m)
(for-each
 (lambda (limit)
   (check "join" (thread-join waits limit 'late) 'late)
   (check "receive" (channel-receive! never limit 'late) 'late)
   (check "send" (channel-send! full 2 limit) #f)
   (check "mutex" (thread-join (spawn (lambda () (mutex-lock! m limit)))) #f)
   (sleep limit))
 '(0 -1 -0.5 -1000000000000))
(print "limits in the past: ok")
