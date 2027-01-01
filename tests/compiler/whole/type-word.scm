;; Word 0 of a record of unknown type is written: that is its type, and no field. The analysis looked for field -1.
(import (scheme base) (scheme write) (only (tower core) %record %record-word %set-record-word!))
(define-record-type thing (make-thing a) thing? (a thing-a))
(define (set-type! r t) (%set-record-word! r 0 t))
(define one (make-thing 1))
(define two (%record #f 'x '(y)))
(set-type! (car (list two)) (%record-word one 0))
(write (list (thing-a one) (thing? one) (thing? two)))
(newline)
