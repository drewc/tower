;; Instead of specialize.scm, in the compiler for R7RS programs: nothing is specialized
;; there. The library (tower specialize) gives the forms the meaning that they have where
;; nobody specializes; only the speed differs.

(define spec-explain? #f)
(define (specialize-items items) items)

(define noted? #f)
(set! note-library
  (lambda (name)
    (if (and (not hosted?) (assoc name compiler-libraries))
        (r7rs-error "for programs that the compiler runs, with tower run or debug, or in the REPL; not for executables yet:" name))
    (if (equal? name '(scheme complex)) (set! complex-numbers 'used)) ; see src/improve.scm
    (when (and (not noted?) (equal? name '(tower specialize)))
      (set! noted? #t)
      (write-string "note: nothing is specialized in R7RS programs: (tower specialize) only gives the forms their plain meaning\n" stderr))))
(set! explain-definition (lambda (name) (print "nothing is specialized in R7RS programs")))
