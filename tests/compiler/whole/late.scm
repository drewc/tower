; The first flonum, ratio, bignum and complex number come from the input.
(import (scheme base) (scheme write) (scheme read))
(define (kinds x) (list x (number? x) (exact? x) (integer? x) (equal? x x) (eqv? x (- x))))
(let loop () (let ((x (read))) (if (not (eof-object? x)) (begin (write (if (number? x) (kinds x) x)) (newline) (loop)))))
