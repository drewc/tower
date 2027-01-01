;;; texts-two.scm: texts of JavaScript while threads wait for promises, in a program that runs twice at once (texts-two.js). Each prints its name's own results.
(define name (car (cdr (command-line))))
(define (add a b) (##inline-host-expression "@host2scm@(@scm2host@(@1@) + @scm2host@(@2@))" a b))
;; a function of JavaScript whose result is a promise: the thread that calls it waits
(define later (##inline-host-expression "@host2scm@((ms, v) => new Promise((done) => setTimeout(() => done(v), @scm2host@(ms))))"))
(define (ask who)
  (let loop ((i 0) (seen '()))
    (if (= i 5) (reverse seen)
        (let* ((x (later (+ 1 (remainder i 3)) (add who (add name i)))) (y (add x "!")))
          (loop (+ i 1) (cons y seen))))))
(define threads (map (lambda (who) (let ((t (make-thread (lambda () (ask who))))) (thread-start! t) t)) (list "a" "b")))
(for-each (lambda (t) (write (thread-join! t)) (newline)) threads)
;; a promise as the result of a text is an object, as with the old bridge: nothing waits
(write (foreign? (##inline-host-expression "@host2scm@(new Promise((done) => setTimeout(done, 1)))")))
(thread-sleep! .01)
(write (add name " done"))
(newline)
