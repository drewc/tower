;; Cycles that Gambit's write would follow for ever (a list entered through a cdr), where we label instead; where Gambit ends, this is its text.
;; The expectations in cycles.out are literal: never asked of Gambit, which hangs. Run by known-texts.sh, with a time limit.
(define x (list 1 2)) (set-cdr! (cdr x) x)
(write (cons 0 x)) (newline) (display x) (newline) (write-shared (cons 0 x)) (newline)
(define y (list 1 2)) (set-car! y y) (write y) (newline)
(define v (vector 1 (list 2))) (set-cdr! (vector-ref v 1) v) (write v) (newline)
(define s (list 1)) (write (vector (cons 0 s) s)) (newline) (write-shared (vector (cons 0 s) s)) (newline)
(write (list 'quote "a\\b" '|a b| #\space foo: 1.5 (vector) '())) (newline)
(define z (list 'quote 'a)) (set-cdr! (cdr z) z) (write (list "s" #\c 'sym: z)) (newline)
(define (f) 1) (define w (list f)) (set-cdr! w w) (pretty-print w)
