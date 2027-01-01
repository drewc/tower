;; Symbols that look like numbers are written with bars, and only these: the reader and %number-syntax? in lib/r7rs/write.scm must agree.
(import (scheme base) (scheme write) (check))

(define (written s) (let ((port (open-output-string))) (write (string->symbol s) port) (get-output-string port)))
(define (starts-like-a-number? s) (memv (string-ref s 0) (string->list "+-.0123456789")))
(define wrong '())
(define count 0)
(define (try! s)
  (let ((bars? (char=? (string-ref (written s) 0) #\|)))
    (set! count (+ count 1))
    (if (not (eq? bars? (or (and (string->number s) #t) (string=? s ".")))) (set! wrong (cons s wrong)))))

;; All texts of up to n of these characters that begin like a number
(define (try-all! alphabet n)
  (let loop ((s "") (n n))
    (if (and (> (string-length s) 0) (starts-like-a-number? s)) (try! s))
    (if (> n 0) (for-each (lambda (c) (loop (string-append s (string c)) (- n 1))) alphabet))))
(try-all! (string->list "10.+-eEi/@") 4)

;; Longer ones, made of parts
(define parts '("+" "-" "1" "0" "00" "." "e" "E10" "i" "I" "/" "@" "#x" "#e" "#I" "#b" "#d" "inf.0" "INF.0" "nan.0" "nan." "a" "f" "x" "1/2" "1/0" "1.5"))
(define (try-parts! n)
  (let loop ((s "") (n n))
    (if (= n 0) (if (starts-like-a-number? s) (try! s)) (for-each (lambda (p) (loop (string-append s p) (- n 1))) parts))))
(try-parts! 2)
(try-parts! 3)
;; and at random
(define seed 1)
(define (random n) (set! seed (modulo (+ (* seed 1103515245) 12345) 2147483648)) (quotient (* n (quotient seed 256)) 8388608))
(do ((i 0 (+ i 1))) ((= i 20000))
  (try! (let loop ((n (+ 1 (random 7))) (s (list-ref '("1" "+" "-" "." "0") (random 5)))) (if (= n 0) s (loop (- n 1) (string-append s (list-ref parts (random 27))))))))

(check wrong => '())
(check (> count 20000) => #t)

(finish)
