(define-library (shop stock)
  (export make-item item? item-name item-price add! total items describe-item)
  (import (scheme base))
  (begin
    (define-record-type item (make-item name price) item? (name item-name) (price item-price))
    (define items '())
    (define (add! x) (set! items (cons x items)))
    (define (total) (apply + (map item-price items)))
    (define (describe-item x) (string-append "item " (item-name x)))))
