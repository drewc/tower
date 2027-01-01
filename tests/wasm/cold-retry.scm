;;; The cold file (--cold) that cannot be had at first (tests/wasm/page.js, TOWER_FAIL_FETCH): an error that can be caught, and a later call
;;; fetches again. Recorded with "record". With "idle", the fetch that fails is the one of the start, which nobody waits for: no error at all. With the
;;; second file of a changed build, both calls say so.
(import (scheme base) (scheme write) (scheme process-context) (srfi 18))

(define (cold-one n) (let loop ((i 0) (a 0)) (if (< i n) (loop (+ i 1) (+ a 2)) a)))      ; not inlined
(define (attempt n)
  (guard (e (#t (display (error-object-message e)) (newline)))
    (display (if (< n 1) (error "warm") (cold-one n)))
    (newline)))

(define how (if (pair? (cdr (command-line))) (cadr (command-line)) ""))
(if (member how '("record" "idle")) (thread-sleep! 0.3))        ; the program leaves, and the idle fetch is made
(if (string=? how "record")
    (attempt 0)
    (begin (attempt 21)
           (attempt 4)))
