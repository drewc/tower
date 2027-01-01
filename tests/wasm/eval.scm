;; `eval' finds what the program imports, also what its libraries pass on from others under another name: (srfi 151) has exact:bit-count as bit-count.
(import (scheme base) (scheme write) (scheme eval) (scheme repl) (srfi 151))
(define (there? name) (guard (e (#t #f)) (procedure? (eval name (interaction-environment)))))
(write (map there? '(bit-count integer-length arithmetic-shift bit-field car there? not-there))) (newline)
(write (eval '(bit-count 7) (interaction-environment))) (newline)
;; A syntax error in what is evaluated has its own message
(write (guard (e (#t (error-object-message e))) (eval '(let ((x)) x) (interaction-environment)))) (newline)
