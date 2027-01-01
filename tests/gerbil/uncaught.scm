;; What nobody handles goes to the primordial exception handler that the program has set, as in Gambit: so Gerbil writes its messages, with
;; their irritants. Also outside of ##run-main. The status is 70.
(##display-exception-hook-set! (lambda (e port) (write-string "shown: " port) (##default-display-exception e port)))
(##primordial-exception-handler-hook-set!
 (lambda (e continue) (write-string "asked: ") (##repl-exception-handler-hook e continue)))
(println "before")
(error "boom" 1 "two")
(println "not here")
