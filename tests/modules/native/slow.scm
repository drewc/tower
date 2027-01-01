(import (scheme base) (srfi 18))
(thread-sleep! 0.2)
(set! load-count (+ load-count 1))
(define (slow) 'done)
