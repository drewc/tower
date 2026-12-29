;; With C, and a procedure that transformers call: see ../tower-eval.scm.
(define-library (libraries native)
  (export two doubled)
  (import (scheme base) (tower host))
  (begin
    (define-host (doubled (x int)) int (c "return 2 * x;") (wasm "(+ x x)"))
    (define-host-type handle (c "int *"))
    (define-host (seven) int (c "return 7;") (wasm "7"))
    (define loaded (seven))             ; C that is asked for without arguments while the library is loaded fails in no `eval'
    (define (two) (if (handle? 1) 3 2))))
