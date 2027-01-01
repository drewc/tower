(define (early-message e) (error-exception-message e))
(define (early-name) (##symbol->string 'abc))
(define (early-void) (current-thread-group))
