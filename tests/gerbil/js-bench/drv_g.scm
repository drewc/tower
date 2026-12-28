;;; drv_g.scm -- for Gambit only: the structure type, then the command line runs the benchmark.
(define-structure pt x y)
(set! g-struct-type (##structure-type (make-pt 1 2)))
(apply bench#main (cdr (command-line)))
