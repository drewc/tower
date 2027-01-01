;;; WebAssembly has room for about a million arguments. A longer list given to `apply' is all of them or, there, an error that can be caught and
;;; says so: what comes out is the same either way.
(import (scheme base) (scheme write))

(define (all-or-too-many n)
  (guard (e ((error-object? e) (string=? (error-object-message e) "apply: too many arguments:")))
    (= n (length (apply list (make-list n 1))))))

(display (all-or-too-many 1100000))
(newline)
