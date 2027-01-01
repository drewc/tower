;;; js-wish.scm: a poll asks the program to leave for JavaScript, and a breath comes before the scheduler has been there. It must not leave later for
;;; that, without a look at who sleeps: nobody would wake it. known-texts.sh runs it.
(define-syntax function (syntax-rules () ((_ code) (##host-function-memoized (##inline-host-expression "/*host-function*/@1@" code)))))
(define never (function '#&"(async () => { await new Promise((r) => {}); })"))
(define busy (function '#&"((ms) => { const end = Date.now() + Number(ms); while (Date.now() < end); })"))
(define waiting (thread-start! (make-thread (lambda () (never)))))        ; polls look for JavaScript only while somebody waits
(thread-sleep! .01)
(define (once)
  (define t (make-thread (lambda ()
                           (thread-yield!) (thread-yield!)      ; alone: it looks, and is asked to leave
                           (make-vector 100000 0)               ; a breath, as the program has run for long
                           (thread-sleep! .001)
                           'slept)))
  (make-vector 100000 0)                                        ; the time that it has run counts from here
  (thread-start! t)
  (busy 30)
  (thread-join! t))
(write (let loop ((i 0)) (if (= i 5) '() (let ((x (once))) (cons x (loop (+ i 1)))))))
(exit 0)
