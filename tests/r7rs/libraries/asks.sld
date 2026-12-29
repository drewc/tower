(define-library (libraries asks)
  (export asked asked-c)
  (import (scheme base) (tower syntax) (libraries native))
  (begin (define-syntax asked (lambda (x) (syntax-case x () ((k) (datum->syntax #'k (two))))))
    ;; a transformer cannot call C, also not without arguments: #(it failed, what is asked for while a library is loaded)
    (define-syntax asked-c
      (lambda (x) (syntax-case x () ((k) (datum->syntax #'k (vector (guard (e (#t #t)) (seven) #f) (loaded)))))))))
