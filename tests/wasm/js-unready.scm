;;; A file that is not ready, in a procedure that JavaScript calls: waiting for it is an error there, and no other thread runs. Run with a pipe
;;; on standard input that has nothing in it at first (tests/wasm/run.sh). What this prints is in js-unready.out.
(define-host (run (f (function (int) int)) (n int)) int calls-back (js "f(n)"))
(define (show . l) (for-each (lambda (x) (write x) (display " ")) l) (newline) (flush-output stdout))
(define others '())
(define other (spawn (lambda () (set! others '(ran)))))
(define said (try (lambda () (run (lambda (n) (read-line stdin) n) 1)) condition->string))
(define ran others)                     ; before we write, which lets others run
(show said)
(show ran)
;; The port is free again, and outside we wait as ever
(show (read-line stdin))
(show others)
(exit 0)
