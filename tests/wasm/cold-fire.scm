;;; Sync functions that a timer calls during a long computation, while the second file of --cold may not be there. JavaScript gets the errors as
;;; exceptions, with what failed or what was needed, and the program goes on. The argument's length is the number: recorded with "r", which
;;; comes neither to the cold procedures nor to any error. What this prints is in cold-fire.out, and in cold-fire.later.out when the second
;;; file has to be waited for.
(import (scheme base) (scheme write) (scheme process-context) (tower host))
(define-host (later (name string) (f (function (int) int sync))) void
  (js "setTimeout(() => { let r; try { r = 'value ' + f(8); } catch (e) { r = e.message.split('\\n')[0]; } (globalThis.got ||= []).push(name + ': ' + r); }, 1);"))
(define-host (got) string (js "(globalThis.got || []).join('\\n')"))
(define-host (answers) int (js "(globalThis.got || []).length"))
(define-host (now) double (js "performance.now()"))

(define (cold-one x) (let loop ((i 0) (a 0)) (if (< i x) (loop (+ i 1) (+ a 10)) a)))
(define (cold-two x) (let loop ((i 0) (a 0)) (if (< i x) (loop (+ i 1) (+ a 100)) a)))
(define (cold-three x) (let loop ((i 0) (a 0)) (if (< i x) (loop (+ i 1) (+ a 1000)) a)))
(define hidden (vector cold-one cold-two cold-three))       ; so that they are not copied into their callers
(define (show x) (write x) (newline))
(define n (string-length (cadr (command-line))))

(later "needs" (lambda (k) (if (> n 5) ((vector-ref hidden 0) k) k)))
;; A handler of its own, which runs while the error is reported, and needs the second file too
(later "handles" (lambda (k) (if (> n 5) (with-exception-handler (lambda (e) ((vector-ref hidden 1) k)) (lambda () (+ 0 ((vector-ref hidden 0) k)))) k)))
(later "fails" (lambda (k) (if (> n 5) (error "no such thing" (list 'k k)) k)))
;; The record sees this one run in such a call: it is never cold, though the test's list also says "-main:cold-three"
(later "recorded" (lambda (k) ((vector-ref hidden 2) 3)))
(define end (+ (now) 100))
(let loop () (if (or (< (now) end) (< (answers) 4)) (begin (make-vector 100 0) (loop))))
(display (got))
(newline)
(if (> n 5) (show ((vector-ref hidden 0) 3)))        ; outside a call we can wait
(show "end")
