;; With C, and a procedure that transformers call: see ../tower-eval.scm.
(define-library (libraries native)
  (export two doubled seven loaded)
  (import (scheme base) (tower host))
  (begin
    (define-host (doubled (x int)) int (c "return 2 * x;") (wasm "(+ x x)"))
    (define-host (seven) int (c "return 7;") (wasm "7"))
    (define-host (loaded) int (c "return 7;") (wasm "7") at-load)       ; where there is no C compiler: 0
    (define at-start (loaded))
    (define (two) 2)))
