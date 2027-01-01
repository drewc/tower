;;; The cold file (--cold, docs/SIDE-MODULES.md). Without an argument, what the profile is recorded from: little. With one, procedures that did
;;; not run then are called: by name, through a variable, as closures, with any number of arguments, from a second thread, and one fails.
(import (scheme base) (scheme write) (scheme process-context) (scheme char) (srfi 18))

(define (warm x) (+ x 1))
(define (cold-add a b) (+ a b))
(define (cold-rest a . more) (cons a (length more)))
(define (cold-closure n) (lambda (x) (+ x n)))
(define (cold-loop n) (let loop ((i 0) (l '())) (if (< i n) (loop (+ i 1) (cons (make-string 3 #\a) l)) (length l))))
(define (cold-fails x) (car x))
(define through (lambda (f) f))

(define (rest-of-it)
  (display (list (cold-add 2 3) (cold-rest 1 2 3) ((cold-closure 10) 5) ((through cold-add) 4 4) (apply cold-rest '(1 2)))) (newline)
  (display (map (cold-closure 1) '(1 2 3))) (newline)
  (display (cold-loop 300000)) (newline)
  (display (list (string-upcase "cold") (char-upcase #\x) (inexact 1/3) (string->symbol "s")))
  (newline))

(display (warm 1)) (newline)
(if (pair? (cdr (command-line)))
    (let ((t (make-thread (lambda () (rest-of-it) 'done))))
      (thread-start! t)
      (display (thread-join! t)) (newline)
      (rest-of-it)
      (cold-fails 5)))
