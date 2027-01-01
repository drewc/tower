;;; (exit) in a sync function that a timer calls while the program computes: the program has ended, and is not entered again, neither by the rest
;;; of its computation nor by later calls, which get an exception. Run as a page (page.js); what it prints is in js-exit-inside.out.
(define-host (later (ms int) (f (function (int) int sync))) void
  (js "setTimeout(() => { try { f(8); } catch (e) { console.log('caller: ' + e.message.split('\\n')[0]); } }, ms);"))
(define-host (now) double (js "performance.now()"))
(later 20 (lambda (k) (exit 3)))
(later 60 (lambda (k) k))
(define end (+ (now) 200))
(let loop () (if (< (now) end) (begin (make-vector 100 0) (loop))))
(write-string "the program went on\n")
(channel-receive! (new-channel 1))
