(define-library (shapes)
  (export twice)
  (import (scheme base))
  (begin (define-syntax twice (syntax-rules () ((_ x) (let ((v x)) (+ v v)))))))
