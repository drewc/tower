(define (caught thunk) (with-exception-catcher (lambda (e) e) thunk))
(define e (caught (lambda () (error "the library's own" 1))))
(write (list (early-message e) (error-exception-message e) (early-name) (##symbol->string 'abc) (early-void)))
(newline)
;; the library's own calls keep their own definitions
(display-exception e (current-output-port))
(write (list 'abc (symbol->string 'abc)))
(newline)
