;;; eval-lazy.scm -- what a program built with --lazy-eval has in place of eval.scm: the same names, which load the file with %eval-unit
;;; (src/lazy-eval.scm) when one of them is first called, and run it once.

(define %eval-procedures #f)
(define %eval-lock (new-mutex))
;; The file is waited for without the lock: in a call from JavaScript, where that raises an error, a lock would stay taken. %eval-unit only
;; returns the procedure that sets all up.
(define (%eval-arrive n)
  (if (not %eval-procedures)
      (let ((set-up (apply %eval-unit '())))
        (%call-with-mutex %eval-lock (lambda () (if (not %eval-procedures) (set! %eval-procedures (set-up)))))))
  (vector-ref %eval-procedures n))
(define (r7:eval . arguments) (apply (%eval-arrive 0) arguments))
(define (r7:load . arguments) (apply (%eval-arrive 1) arguments))
(define (r7:environment . arguments) (apply (%eval-arrive 2) arguments))
(define (r7:interaction-environment . arguments) (apply (%eval-arrive 3) arguments))
(define (r7:scheme-report-environment . arguments) (apply (%eval-arrive 4) arguments))
(define (r7:null-environment . arguments) (apply (%eval-arrive 5) arguments))
