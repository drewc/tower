; The only large integers are made by string->number, and by a sum that is too large.
(import (scheme base) (scheme write))
(define x (string->number (read-line)))
(write (list (> x 5) (quotient x 1000000007) (exact-integer? x) (= x x) (number->string x 16))) (newline)
(define (double n i) (if (= i 0) n (double (+ n n) (- i 1))))
(write (double 3 (string->number (read-line)))) (newline)
