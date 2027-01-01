(include "check.scm")

;; Dynamic bindings after collections. What was found is remembered by the addresses of the state and of the key (DYNAMIC_BINDING, runtime/c/vm.h), so a
;; collection, which moves the states, must make us forget. The keys are symbols of the program, which never move, and are bound in another order each time.
;; After each collection only one of them is read: reading a key replaces what was remembered of it, so an old entry does harm only if its key was not read for
;; some collections, until another state lies where its state was. Without `memset(...->found' in heap.c this fails.
(define keys '(k0 k1 k2 k3 k4 k5 k6 k7))
(define seed 1)
(define (random! n) (set! seed (remainder (+ (* seed 16807) 11) 2147483647)) (remainder (quotient seed 8192) n))
(define (garbage n) (let loop ((i 0) (l '())) (if (< i n) (loop (+ i 1) (if (= 0 (remainder i 1000)) '() (cons i l))) l)))
(define (bind l k v) (if (= k 0) (cons v (cdr l)) (cons (car l) (bind (cdr l) (- k 1) v))))
(define (vary depth expected)
  (if (= depth 0)
      (let ((k (random! 8))) (garbage 270000) (eq? (%dynamic-ref (list-ref keys k) 'none) (list-ref expected k)))
      (let ((k (random! 8))) (%with-binding (list-ref keys k) depth (lambda () (vary (- depth 1) (bind expected k depth)))))))
(define (rounds i wrong) (if (= i 1000) wrong (rounds (+ i 1) (if (vary (+ 1 (random! 9)) (map (lambda (k) 'none) keys)) wrong (+ wrong 1)))))
(check (rounds 0 0) 0)

(finish)
