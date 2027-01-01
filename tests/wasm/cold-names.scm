;;; cold-names.scm: a list of --cold outlives another build of the program. run.sh records it, then gives the procedures other numbers, as another
;;; run of gxc would, and then adds a lambda at the top level, so that the lambdas there cannot be told apart.
(import (scheme base) (scheme write) (scheme process-context))
(define (show . l) (for-each write l) (newline))
(define (_%twice101%_ f x) (f (f x)))
(define adders (list (lambda (x) (+ x 1)) (lambda (x) (+ x 2))))
;; added
(define (pick n) ((list-ref adders n) 10))
(define (_%scaled102%_ x) (map (lambda (y) (* y x)) (list 1 2 3)))
(show (_%twice101%_ (lambda (x) (* x x)) 3) (pick 0))
(if (> (length (command-line)) 1) (show (_%scaled102%_ 4) (pick 1)))
