;; With C, and a procedure that transformers call: see ../tower-eval.scm.
(define-library (libraries native)
  (export two doubled)
  (import (scheme base) (tower host))
  (begin
    (define-host (doubled (x int)) int (c "return 2 * x;") (wasm "(+ x x)"))
    (define (two) 2)))
