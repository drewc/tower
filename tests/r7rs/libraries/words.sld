;; Loaded only at run time, by `eval' in tower-eval.scm.
(define-library (libraries words)
  (import (scheme base) (only (tower core) %record-word %numerator))
  (export first-word top)
  (begin (define (first-word r) (%record-word r 1))
         (define (top q) (%numerator q))))
