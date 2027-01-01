(define ran (list (quote second)))
;; eval, before the program has begun: the libraries are known already
(write (eval '(vector-map (lambda (x) (##fx+ x 1)) (vector 1 2)))) (newline)
(display "modules run in the order given") (newline)
