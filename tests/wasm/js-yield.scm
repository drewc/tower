;;; thread-yield in a procedure that JavaScript calls during a call returns at once: no other thread runs on top of the call.
;;; What this prints is in js-yield.out.
(define-host (run (f (function (int) int)) (n int)) int calls-back (js "f(n)"))
(define (show . l) (for-each (lambda (x) (write x) (display " ")) l) (newline))
(define others '())
(define (other name) (spawn (lambda () (set! others (cons name others)))))
(define a (other 'a))
(show (run (lambda (n) (thread-yield) (+ n (length others))) 10))
(show others)
(thread-yield)
(show others)
(exit 0)
