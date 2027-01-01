;;; js-integers.scm -- exact integers of any size, for JavaScript (--js). It takes the place of digits.scm and integers.scm:
;;; there a large integer is a BigInt, so whole operations are done by the engine. An integer up to 2^53 - 1 in size is a
;;; number, a BigInt beyond: a fixnum if it fits in 61 bits, else a large integer. The other operations are procedures of
;;; the runtime (runtime/js/tower.js); src/driver.scm lists them.

(define-macro (%< a b) `(%fx< ,a ,b))

(define (%integer? x) (if (fixnum? x) #t (bignum? x)))
(define (%negative? n) (if (fixnum? n) (%< n 0) (%negative-bignum? n)))

(define (%negate n) (%integer- 0 n))
(define (%absolute n) (if (%negative? n) (%negate n) n))

;; (quotient . remainder), truncating; b is not 0, here and below
(define (%integer-divide a b) (cons (%integer-quotient a b) (%integer-remainder a b)))

;; Rounding down: the remainder has the sign of b.
(define (%rounds-up? r b) (if (eq? r 0) #f (not (eq? (%negative? r) (%negative? b)))))
(define (%integer-floor-divide a b)
  (let* ((q+r (%integer-divide a b)) (r (cdr q+r)))
    (if (%rounds-up? r b) (cons (%integer- (car q+r) 1) (%integer+ r b)) q+r)))
(define (%integer-modulo a b)
  (let ((r (%integer-remainder a b))) (if (%rounds-up? r b) (%integer+ r b) r)))
