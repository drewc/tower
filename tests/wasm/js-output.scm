;;; Output from procedures of ours that JavaScript calls, during a call and later: the program has threads then, and writing would first wait for
;;; the file. And errors in them that cannot be told. What this prints is in js-output.out.
(define-host (run (f (function (int) int)) (n int)) int calls-back (js "f(n)"))
(define-host (told (f (function (int) int))) string calls-back (js "try { f(1); return 'no'; } catch (e) { return e.message; }"))
(define-host (ask (f (function (int) int)) (n int)) (promise int) (js "await new Promise(ok => setTimeout(ok, 1)); return await f(n);"))
(define (show . l) (for-each (lambda (x) (write x) (display " ")) l) (newline) (flush-output stdout))
(show (run (lambda (n) (show 'inside n) (flush-output stdout) (+ n 1)) 1))
(show (run (lambda (n) (write 'to-stderr stderr) (newline stderr) n) 2))
(show (ask (lambda (n) (show 'later n) n) 3))
;; The irritants are no list: the text of this error cannot be made
(define odd (make-condition 'error "odd" 5))
(show (told (lambda (n) (raise odd))))
(show (try (lambda () (run (lambda (n) (raise odd)) 0)) (lambda (c) (eq? c odd))))
(show (run (lambda (n) (try (lambda () (run (lambda (m) (error "deeper" m)) n)) (lambda (c) (show (condition-message c)) n))) 4))
;; Then we wait for files as before
(show %js-callbacks)
(exit 0)
