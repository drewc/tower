;;; A page keeps room before its spaces for what it places while it runs (symbols' table, what JavaScript and the program hold of each other).
;;; Here more than fits, so that the rest goes behind the spaces, and these grow before and after: what this prints is in js-places.out.
(import (scheme base) (scheme write) (tower js))

(define (grow n) (let loop ((i 0) (l '())) (if (< i n) (loop (+ i 1) (cons i l)) l)))
(define (name i) (string->symbol (string-append "s" (number->string i))))
(define (names from to) (if (= from to) '() (cons (name from) (names (+ from 1) to))))
(define (same? l from) (or (null? l) (and (eq? (car l) (name from)) (same? (cdr l) (+ from 1)))))
(define object (js-function "i => ({ i })"))
(define (objects from to) (if (= from to) '() (cons (object from) (objects (+ from 1) to))))
(define (held? l from) (or (null? l) (and (= (js-ref (car l) "i") from) (held? (cdr l) (+ from 1)))))

(define few (names 0 100))
(define first (grow 300000))
(define many (names 100 40000))
(define held (objects 0 20000))
(define second (grow 600000))
(for-each (lambda (x) (display x) (newline))
          (list (same? few 0) (same? many 100) (held? held 0) (length first) (length second)))
