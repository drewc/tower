;;; eval in a file of its own (--lazy-eval, docs/SIDE-MODULES.md), loaded when it is first used. The argument is the directory of the program;
;;; the file is there as "lazy-eval.hold" and not yet under its name.
(import (scheme base) (scheme write) (scheme file) (scheme eval) (scheme repl) (scheme process-context) (tower threads) (srfi 18))

(define directory (cadr (command-line)))
(define (file name) (string-append directory "/" name))
(define (show x) (write x) (newline))
(define (try thunk)
  (guard (e ((error-object? e) 'error) (#t (list 'raised e)))
    (thunk)))
(define (ev x) (eval x (environment '(scheme base))))

;; The file is not there: an error that can be caught, twice, and the program goes on
(show (try (lambda () (ev '(+ 1 2)))))
(show (try (lambda () (ev '(+ 1 2)))))
(call-with-port (open-binary-input-file (file "lazy-eval.hold"))
  (lambda (in)
    (call-with-port (open-binary-output-file (file "lazy-eval.eval.wasm"))
      (lambda (to)
        (let loop () (let ((b (read-bytevector 65536 in))) (unless (eof-object? b) (write-bytevector b to) (loop))))))))

;; Two threads at once: the file is run once, so both get the very same procedure
(define (in-thread x) (thread-start! (make-thread (lambda () (ev x)))))
(define a (in-thread 'exact-integer-sqrt))
(define b (in-thread 'exact-integer-sqrt))
(show (eq? (thread-join! a) (thread-join! b)))
(show (ev '(let loop ((i 0) (l '())) (if (< i 300000) (loop (+ i 1) (if (= 0 (remainder i 1000)) (cons (vector i 'x "y") l) l)) (length l)))))
(show (ev '(map (lambda (x) (* x x)) '(1 2 3))))
;; what a form of evaluated code expands into is there, too
(show (ev '(guard (e ((symbol? e) e)) (raise 'caught))))

;; The program's own variables that are defined after eval is first used: unbound until then, and the same ones afterwards
(define (here x) (eval x (interaction-environment)))
(show (try (lambda () (here '(later-procedure)))))
(show (try (lambda () (here 'later-value))))
(define (later-procedure) 'later)
(define later-value 7)
(show (list (here '(later-procedure)) (here 'later-value)))
(set! later-value 8)
(show (here 'later-value))
