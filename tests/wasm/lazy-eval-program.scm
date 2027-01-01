;;; eval in a file of its own (--lazy-eval, docs/SIDE-MODULES.md), in a program with state, types, threads and symbols of its own, which
;;; evaluated code shares. The argument is the directory of the program; the file is there as "lazy-eval-program.hold" and not yet under
;;; its name. The names of the program are program.wasm and program.eval.wasm.
(import (scheme base) (scheme write) (scheme file) (scheme eval) (scheme repl) (scheme process-context) (tower threads) (srfi 18))

(define directory (cadr (command-line)))
(define (file name) (string-append directory "/" name))
(define (show x) (write x) (newline))

;; A symbol made while the program runs, before there is a second file that has one of this name in its constants, or not
(define before (string->symbol "made-before"))
(define also-before (string->symbol "lambda"))

;; State and types of the program and the library, before the second file
(define counter 0)
(define (step!) (set! counter (+ counter 1)) counter)
(step!)
(define-record-type point (make-point x y) point? (x point-x) (y point-y))
(define origin (make-point 3 4))
(set! counter (+ counter 10))
(define (twice x) (* 2 x))
(define table (list (cons car 'car) (cons twice 'twice) (cons vector-ref 'vector-ref)))
(define parameter (make-parameter 'outer))
(define first-symbol (string->symbol "one"))
(define out (current-output-port))
(define trace '())
(define (note! x) (set! trace (cons x trace)))

(define (try thunk)
  (guard (e ((error-object? e) (list 'error (error-object-message e) (error-object-irritants e)))
            (#t (list 'raised e)))
    (thunk)))
(define (ev x) (eval x (interaction-environment)))

;; The file is not there: an error that can be caught, and the next call fetches again
(show (car (try (lambda () (ev '(+ 1 2))))))
(call-with-port (open-binary-input-file (file "lazy-eval-program.hold"))
  (lambda (in)
    (call-with-port (open-binary-output-file (file "program.eval.wasm"))
      (lambda (to)
        (let loop () (let ((b (read-bytevector 65536 in))) (unless (eof-object? b) (write-bytevector b to) (loop))))))))

;; The load itself inside parameterize and dynamic-wind, left by a continuation; by two threads at once
(define (in-thread x) (thread-start! (make-thread (lambda () (ev x)))))
(show (parameterize ((parameter 'inner))
        (call/cc (lambda (leave)
                   (dynamic-wind (lambda () (note! 'before))
                                 (lambda ()
                                   (let ((a (in-thread '(+ 1 2))) (b (in-thread '(* 6 7))))
                                     (leave (list (thread-join! a) (thread-join! b) (parameter) (ev '(+ 1 1))))))
                                 (lambda () (note! 'after)))))))
(show (list (parameter) (reverse trace)))

;; Symbols
(show (list (eq? (ev ''made-before) before) (eq? (ev ''lambda) also-before) (eq? (ev '(string->symbol "made-before")) before)
            (eq? (ev ''one) first-symbol)))
;; Variables: what the program has set is not set again by what the second file defines
(show (list (ev 'counter) (step!) (ev 'counter)))
;; Records, one type for both
(show (list (ev '(point-x origin)) (point? (ev '(make-point 1 2))) (ev '(point? origin))))
;; Procedures are the same objects
(show (list (eq? car (ev 'car)) (eq? twice (ev 'twice)) (eq? vector-ref (ev 'vector-ref))
            (assq (ev 'car) table) (assq (ev 'twice) table) (assq (ev 'vector-ref) table)
            (assq car table) (assq twice table) (memv (ev 'car) (list car))))
;; Parameters and ports
(show (let ((s (open-output-string)))
        (parameterize ((current-output-port s)) (ev '(display "inside")))
        (list (get-output-string s) (eq? out (ev '(current-output-port))))))
(show (parameterize ((parameter 'set)) (ev '(parameter))))
;; Errors and conditions, both ways
(show (try (lambda () (ev '(error "made by eval" 1 2)))))
(show (try (lambda () (ev '(car 5)))))
(show (try (lambda () (ev '(raise 'thrown)))))
(show (ev '(guard (e ((error-object? e) (error-object-message e)) (#t (list 'got e))) (raise-from-program))))
(define (raise-from-program) (error "made by the program"))
(show (ev '(guard (e ((error-object? e) (error-object-message e))) (raise-from-program))))
(show (ev '(guard (e ((point? e) (point-y e))) (raise origin))))
;; Threads and the scheduler
(show (ev '(let ((t (make-thread (lambda () (parameter))))) (thread-join! (thread-start! t)))))
;; Collections, with constants of both files in use
(define (churn n) (let loop ((i 0) (keep '())) (if (< i n) (loop (+ i 1) (if (= 0 (remainder i 1000)) (cons (make-vector 8 i) keep) keep)) (length keep))))
(ev '(define kept (list 'constant-of-eval "a string" (make-point 5 6))))
(show (churn 1000000))
(show (ev '(let loop ((i 0) (l '())) (if (< i 300000) (loop (+ i 1) (if (= 0 (remainder i 1000)) (cons (vector i) l) l)) (length l)))))
(churn 1000000)
(show (ev '(list (car kept) (cadr kept) (point-y (caddr kept)))))
(show (list (cdr (assq car table)) (point-x origin) before))
