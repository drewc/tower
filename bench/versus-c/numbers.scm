;; Read all numbers in a text: how many are there, and what is their sum?
(import (scheme base) (scheme write))

(define (digit? c) (<= 48 c 57))

(define (numbers text)
  (let ((end (bytevector-length text)))
    (define (byte i) (if (< i end) (bytevector-u8-ref text i) 32))
    (let next ((i 0) (count 0) (sum 0))
      (cond ((= i end) (list count sum))
            ((digit? (byte i))
             (let digits ((i i) (n 0))
               (if (digit? (byte i))
                   (digits (+ i 1) (+ (* 10 n) (- (byte i) 48)))
                   (next i (+ count 1) (+ sum n)))))
            (else (next (+ i 1) count sum))))))

(define (text n)
  (let ((port (open-output-bytevector)))
    (do ((k 0 (+ k 1)) (x 42 (remainder (* x 16807) 2147483647))) ((= k n) (get-output-bytevector port))
      (write-bytevector (string->utf8 (number->string (quotient x (if (even? k) 1 100000)))) port)
      (write-u8 (if (= (remainder k 10) 9) 10 32) port))))

(let ((t (text 100000)))
  (do ((k 0 (+ k 1))) ((= k 100)) (numbers t))
  (display (numbers t))
  (newline))
