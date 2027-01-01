;;; texts-eval.scm: texts of JavaScript in what `eval' gets, and so in the modules that `eval' and `load' bring in. A define-host only fails there.
;; an expression, a statement, a known text, the form that include-js makes, and a procedure that is defined by eval and called later
(define (show x) (write x) (newline))
(show (eval '(##inline-host-expression "@host2scm@(1+@scm2host@(@1@))" 41)))
(show (eval '(let ((v (make-vector 1 0))) (##inline-host-statement "@1@.@slots@ = 0;" v) 'statement)))
(show (eval '(##inline-host-expression "@host2scm@(Math.imul(@scm2host@(@1@) ^ @scm2host@(@2@), 16777619) & 0x1fffffff)" 2166 5)))
(show (eval '(let ((v (make-u8vector 8 0)))
               (##inline-host-statement "new DataView(@1@.@elems@.buffer, @1@.@elems@.byteOffset).setFloat64(@scm2host@(@2@), @scm2host@(@3@), true);" v 0 1.5)
               (##inline-host-expression "new @Flonum@(new DataView(@1@.@elems@.buffer, @1@.@elems@.byteOffset).getFloat64(@scm2host@(@2@), true))" v 0))))
(eval '(define file (##inline-host-expression "@host2foreign@(\n{ double: (x) => 2 * x }\n)")))
(show (eval '(##inline-host-expression "@host2scm@(@foreign2host@(@1@).double(@scm2host@(@2@)))" file 21)))
(eval '(define (rnd n) (##inline-host-expression "@host2scm@(Math.max(@scm2host@(@1@),7)*2)" n)))
(show (eval '(rnd 21)))
(show ((eval 'rnd) 3))
