;;; eval-constants.scm -- part of %eval-unit (src/lazy-eval.scm): the constants of the unit that mention symbols. The symbols are made when the
;;; unit runs, so such a constant is written with #(n) for symbol number n, and #(#f list) for a vector; here all of them are made, once.
(define (%eval-constant x symbols)
  (cond ((pair? x) (cons (%eval-constant (car x) symbols) (%eval-constant (cdr x) symbols)))
        ((vector? x) (if (= (vector-length x) 1)
                         (vector-ref symbols (vector-ref x 0))
                         (list->vector (%eval-constant (vector-ref x 1) symbols))))
        (else x)))
(define (%eval-constants! variables symbols places constants)
  (do ((i 0 (+ i 1))) ((= i (vector-length places)))
    (vector-set! variables (vector-ref places i) (%eval-constant (vector-ref constants i) symbols))))
