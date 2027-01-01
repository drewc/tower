;; Make many binary trees, and count their nodes, while a large one stays alive.
(import (scheme base) (scheme write))

(define (tree depth)
  (if (= depth 0) (cons #f #f)
      (cons (tree (- depth 1)) (tree (- depth 1)))))

(define (nodes t)
  (if (car t) (+ 1 (nodes (car t)) (nodes (cdr t))) 1))

(let ((long-lived (tree 16)))
  (do ((k 0 (+ k 1)) (sum 0 (+ sum (nodes (tree 10))))) ((= k 4000) (display sum) (newline)))
  (display (nodes long-lived))
  (newline))
