;;; What a program says about its procedures with --backtraces full, separate and none, and without the file of separate. run.sh compares
;;; the output with debug-file.full.out (full and separate print the same) and debug-file.none.out; the numbers of a build are written N.
(import (scheme base) (scheme write) (scheme eval))

(define (show . l) (for-each display l) (newline) (flush-output-port))
(define (inner x) (+ 1 (car x)))
(define (outer x) (+ 1 (inner x)))
(define (two a b) a)
(define (try-it thunk)
  (guard (e (#t (show "caught: " (error-object-message e) " " (error-object-irritants e)))) (thunk)))

(try-it (lambda () (apply two (list 1))))                       ; arity: the name of the procedure
(try-it (lambda () (outer 5)))                                  ; wrong type: the name of the primitive
(try-it (lambda () (vector-ref (vector 1) 9)))
(try-it (lambda () (eval 'nowhere (environment '(scheme base)))))        ; unbound: the name of the variable
(try-it (lambda () (error "my own message" 'a 2)))
(show two " " car)
(outer 7)                                                       ; taken by nobody: reported with a backtrace
