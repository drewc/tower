;;; Programs that need more memory than there is: tests/wasm/run.sh
;; Sizes that no space has room for, up to those that would be negative as 32 bits: the error of C, with the MB. Nothing is allocated for them.
(define (show f) (display (try f condition->string)) (newline) (flush-output stdout))
(show (lambda () (make-vector 268435456 0) 'made))
(show (lambda () (make-f64vector 4000000000 0.) 'made))
(show (lambda () (make-string 2147483648 0) 'made))
(show (lambda () (let ((s (make-string 1073741823 97))) (string-append s s) 'made)))
(display (string-length (string-append (make-string 1000 97) "b"))) (newline)
(define (grow l n) (grow (cons (make-vector 100000 n) l) (+ n 1)))
(display (try (lambda () (make-vector 134000000 0) (make-vector 134000000 0) 'made) condition->string)) (newline) (flush-output stdout)
(display (try (lambda () (let ((a (make-vector 134000000 0)) (b (make-vector 134000000 0))) (make-vector 100000000 0) 'made)) condition->string)) (newline) (flush-output stdout)
(display (+ 1 (try (lambda () (define (d n) (+ 1 (d n))) (d 1)) (lambda (c) (display (condition->string c)) (newline) 41)))) (newline) (flush-output stdout)
(display (try (lambda () (grow '() 0)) condition->string)) (newline) (flush-output stdout)
(display "still here") (newline) (flush-output stdout)
