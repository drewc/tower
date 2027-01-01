;; Dynamic bindings are found in a list, by way of a table for each processor (DYNAMIC_BINDING in runtime/c/vm.h), which remembers what was found in which
;; state. So: more parameters than it has places, states that come back, continuations, and threads. What collections must make it forget: tests/lib/test-dynamic.scm.
(import (scheme base) (scheme write) (srfi 18) (check))

(define parameters (let loop ((i 0)) (if (< i 200) (cons (make-parameter i) (loop (+ i 1))) '())))
(define (sum) (let loop ((l parameters) (s 0)) (if (pair? l) (loop (cdr l) (+ s ((car l)))) s)))
(define (garbage n) (let loop ((i 0) (l '())) (if (< i n) (loop (+ i 1) (if (= 0 (modulo i 1000)) '() (cons i l))) l)))
(define base (sum))

;; All of them bound, one inside of the other; at each depth all are read, on the way in and on the way out
(define (nested l depth)
  (if (null? l) 0
      (let* ((p (car l)) (before (p)) (outside (sum))
             (inside (parameterize ((p (+ before 1000))) (let ((s (sum))) (nested (cdr l) (+ depth 1)) (if (= s (sum)) s 'changed)))))
        (if (and (eqv? inside (+ outside 1000)) (= (p) before) (= outside (sum))) 0 (error "wrong at depth" depth inside outside)))))
(check (nested parameters 0) => 0)
(check (sum) => base)

;; The same parameter deep down, with collections, and one that is never bound
(define p (make-parameter 'outside))
(define q (make-parameter 'never))
(define (deep n) (if (= n 0) (begin (garbage 300000) (list (p) (q))) (parameterize ((p n)) (let ((r (deep (- n 1)))) (if (and (= (p) n) (eq? (q) 'never)) r 'wrong)))))
(check (deep 1000) => '(1 never))
(check (p) => 'outside)

;; Back into a state that was left, and out of one
(define again #f)
(define seen '())
(define (note! x) (set! seen (cons x seen)))
(let ((times 0))
  (parameterize ((p 'first)) (call/cc (lambda (k) (set! again k))) (note! (p)))
  (note! (p))
  (set! times (+ times 1))
  (garbage 100000)
  (if (< times 3) (parameterize ((p times)) (note! (p)) (again #f))))
(check (reverse seen) => '(first outside 1 first outside 2 first outside))
(check (call/cc (lambda (k) (parameterize ((p 'inside)) (p) (k (p))))) => 'inside)
(check (p) => 'outside)
(check (guard (e (#t (list e (p)))) (parameterize ((p 'raised)) (raise (p)))) => '(raised outside))

;; Each thread has its own bindings, and inherits those of its start
(define (work k)
  (lambda ()
    (let ((start (p)))
      (let loop ((i 0))
        (if (= i 2000) (list start (p))
            (if (and (eqv? (parameterize ((p (+ k i))) (if (= 0 (modulo i 50)) (thread-yield!)) (let ((x (p))) (garbage 20) x)) (+ k i)) (eq? (p) start)) (loop (+ i 1)) 'wrong))))))
(define threads (map (lambda (k) (parameterize ((p k)) (thread-start! (make-thread (work (* k 10000)))))) '(1 2 3 4 5 6 7 8)))
(check (map thread-join! threads) => '((1 1) (2 2) (3 3) (4 4) (5 5) (6 6) (7 7) (8 8)))
(finish)
