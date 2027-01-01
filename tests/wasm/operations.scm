;; Does the back end for WebAssembly know each operation of the compiler? One that it does not know fails when a program comes there, which no other test may do.
(define (forms file) (read-from-string (read-file file)))
(define (value-of name file)             ; of (define name 'value)
  (cadr (caddr (find (lambda (x) (and (pair? x) (eq? (car x) 'define) (eq? (cadr x) name))) (forms file)))))
(define known (make-table))
(let note! ((x (forms "src/backend-wasm.scm")))
  (cond ((pair? x) (note! (car x)) (note! (cdr x)))
        ((symbol? x) (table-set! known x #t))))
;; Not needed: %blame! and %line end in src/settle.scm; src/improve.scm makes one of the others of %any+ ...; src/leaves.scm makes %leaf ... for the C back end only; and there is no host code here yet.
(define others '(%blame! %line %any+ %any- %any* %leaf %leaf! %stopped? %host-set-type %host-set-export %host-watch))
(define missing
  (remove (lambda (op) (or (table-ref known op #f) (memq op others)))
          (append (map car (value-of 'primitive-list "src/prims.scm")) (map (lambda (row) (list-ref row 3)) (value-of 'low-operations "src/low.scm")))))
(if (null? missing) (print "every operation is known: ok")
    (begin (print "operations that src/backend-wasm.scm does not know: FAILED " missing) (exit 1)))
