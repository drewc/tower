;; Run a program after partial evaluation, but without compiling it: the evaluator runs
;; what is left. To test specialize.scm with many programs, quickly.
;;
;;     evaluate library/ program.scm argument ...
;;     evaluate library/ --explain program.scm argument ...

(include "../../lib/all.scm")
(include "../../lib/eval.scm")
(hide-program)
(include "../../src/prims.scm")
(include "../../src/expand.scm")
(include "../../src/arithmetic.scm")
(include "../../src/host.scm")
(include "../../src/optimize.scm")
(include "../../src/specialize.scm")
(include "../../src/lower.scm")
(include "../../src/facts.scm")
(include "../../src/improve.scm")
(include "../../src/inline.scm")
(include "../../src/places.scm")
(include "../../src/low.scm")
(include "../../src/exact.scm")
(include "../../src/modules.scm")
(include "../../src/compile.scm")
(export-library)
;; Of the back end, which is not here:
(define runtime-procedures '())
(define (runtime-procedure? name) (= (global-defs (global-info name)) 0))
(define global-variables #f)
(define (warn . l) (void))
(define bound-globals #f)

(define-macro (builtin-macros path)
  (cons 'begin
        (append-map (lambda (form)
                      (if (and (pair? form) (eq? (car form) 'define-macro))
                          (list `(register-macro! ',(caadr form) (lambda ,(cdadr form) . ,(cddr form))))
                          '()))
                    (read-from-string (read-file path)))))
(builtin-macros "lib/macros.scm")
(builtin-macros "lib/dynamic.scm")

;; The evaluator does not need these, for their arguments are always right or are tested by
;; the library; but the insides of library procedures come to light here.
(for-each (lambda (p) (%add-primitive! (car p) (cdr p)))
          (list (cons '%car car) (cons '%cdr cdr) (cons '%set-car! set-car!) (cons '%set-cdr! set-cdr!)
                (cons '%blame! void) (cons '%note-caller! void)))

(define (evaluate-program path)
  (let* ((library (expand-core-library)) (program (expand-file path #f))
         (both (filter (lambda (n) (memq n (defined-names program))) (defined-names library)))
         (library (separate-names library program)))
    (for-each (lambda (n) (set-symbol-value! (symbol-append 'lib: n) (symbol-value n))) both)
    (reset-globals! library)
    (for-each register-item! library)
    (let ((program (map register-item! program)))
      (find-early-reads! program)
      (for-each (lambda (item)
                  (if (eq? (car item) 'define)
                      (set-symbol-value! (cadr item) (eval-core (caddr item)))
                      (eval-core item)))
                (specialize-items program)))))

(let* ((arguments (command-line)) (explain? (string=? (cadr arguments) "--explain"))
       (arguments (if explain? (cddr arguments) (cdr arguments))))
  (set! library-directory (car (command-line)))
  (set! spec-explain? explain?)
  (set-symbol-value! 'command-line (lambda () (cdr arguments)))
  (evaluate-program (car arguments)))
