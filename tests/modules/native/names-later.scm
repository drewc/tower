(define (error-exception-message e) "mine")
(define (##symbol->string s) "mine too")
(set! current-thread-group (lambda () 'ours))
