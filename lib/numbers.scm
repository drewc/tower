;;; numbers.scm -- conversion between numbers and text, and elementary functions.
;;;
;;; Flonums are printed with the fewest digits that read back as the same
;;; flonum, and reading rounds correctly. Both have a fast path in flonum
;;; arithmetic for numbers of up to 15 digits, i.e. nearly all in practice. The
;;; other cases need exact arithmetic on integers of up to some 1100 bits, for
;;; which we have a minimal bignum package.

;;; ---------------------------------------------------------------- Bignums

(define-macro (%quick-number? x) `(or (fixnum? ,x) (flonum? ,x)))

;; A natural number is a list of digits in base 2^28, least significant first,
;; the last one not zero. So 0 is (). Digit * multiplier + carry must fit in a
;; fixnum: multipliers are at most 2^30.

(define (%big n) (if (eq? n 0) '() (cons (bitwise-and n #xFFFFFFF) (%big (shift-right n 28)))))

(define (%big-cons digit rest)
  (if (and (eq? digit 0) (null? rest)) '() (cons digit rest)))

(define (%big*+ a m carry)              ; a * m + carry
  (if (null? a)
      (%big carry)
      (let ((x (+ (* (car a) m) carry)))
        (%big-cons (bitwise-and x #xFFFFFFF) (%big*+ (cdr a) m (shift-right x 28))))))

(define (%big+ a b carry)
  (cond ((null? a) (if (eq? carry 0) b (%big*+ b 1 carry)))
        ((null? b) (%big*+ a 1 carry))
        (else
         (let ((x (+ (car a) (car b) carry)))
           (cons (bitwise-and x #xFFFFFFF) (%big+ (cdr a) (cdr b) (shift-right x 28)))))))

(define (%big-submul a b m borrow)      ; a - b * m - borrow; must not be negative
  (if (null? a)
      '()
      (let ((x (- (car a) borrow (if (null? b) 0 (* (car b) m)))))
        (%big-cons (bitwise-and x #xFFFFFFF)
                   (%big-submul (cdr a) (if (null? b) b (cdr b)) m (- (shift-right x 28)))))))

(define (%big-shift a n)                ; a * 2^n
  (let loop ((a (%big*+ a (shift-left 1 (remainder n 28)) 0)) (k (quotient n 28)))
    (if (or (eq? k 0) (null? a)) a (loop (cons 0 a) (- k 1)))))

(define (%big*10^ a n)
  (cond ((>= n 8) (%big*10^ (%big*+ a 100000000 0) (- n 8)))
        ((eq? n 0) a)
        (else (%big*10^ (%big*+ a 10 0) (- n 1)))))

(define (%big-compare a b)              ; negative, zero or positive, like a - b
  (let loop ((a a) (b b) (so-far 0))
    (cond ((null? a) (if (null? b) so-far -1))
          ((null? b) 1)
          (else (loop (cdr a) (cdr b) (if (eq? (car a) (car b)) so-far (- (car a) (car b))))))))

(define (%big-bits a)                   ; length in bits
  (let loop ((a a) (n 0))
    (if (null? (cdr a)) (+ n (%fixnum-bits (car a))) (loop (cdr a) (+ n 28)))))

(define (%fixnum-bits n) (if (eq? n 0) 0 (+ 1 (%fixnum-bits (shift-right n 1)))))

;; (quotient . remainder), for a quotient below 2^30. We divide approximations
;; made of the top digits; the result is off by a few units at most, always
;; less than the true quotient thanks to the factor.
(define (%big-divide a b)
  (define (top x skip)                  ; x / 2^(28 skip), as a flonum
    (let loop ((x x) (skip skip))
      (cond ((null? x) 0.)
            ((> skip 0) (loop (cdr x) (- skip 1)))
            (else (+ (car x) (* 268435456. (loop (cdr x) 0)))))))
  (let ((skip (max 0 (- (length b) 3))))
    (let ((q (flonum->fixnum (* (/ (top a skip) (top b skip)) 0.9999999999))))
      (let loop ((q q) (r (%big-submul a b q 0)))
        (if (< (%big-compare r b) 0)
            (cons q r)
            (loop (+ q 1) (%big-submul r b 1 0)))))))

;;; ---------------------------------------------------------------- Flonum structure

;; 2^n as a flonum, for -1074 <= n <= 1023.
(define (%exp2 n)
  (cond ((>= n -1022) (make-flonum (shift-left (+ n 1023) 20) 0))
        ((>= n -1042) (make-flonum (shift-left 1 (+ n 1042)) 0))
        (else (make-flonum 0 (shift-left 1 (+ n 1074))))))

(define (nan? x) (and (flonum? x) (not (= x x))))
(define (infinite? x) (and (flonum? x) (or (= x +inf.0) (= x -inf.0))))
(define (%negative-sign? x) (>= (flonum-high x) #x80000000)) ; also true of -0.

(define %powers-of-10
  '#(1e0 1e1 1e2 1e3 1e4 1e5 1e6 1e7 1e8 1e9 1e10 1e11 1e12 1e13 1e14 1e15 1e16 1e17 1e18
     1e19 1e20 1e21 1e22))              ; all exact, and 1e23 is not

;;; ---------------------------------------------------------------- number->string

(define (number->string x . radix)
  (let ((radix (%radix radix 'number->string x)))
    (cond ((fixnum? x) (%fixnum->string x radix))
          ((and (flonum? x) (= radix 10)) (%flonum->string x))
          (else (%trap 'number->string x (if (= radix 10) #f radix))))))

;; l: the optional argument for the radix. x: the other one, for the error.
(define (%radix l who x)
  (cond ((null? l) 10)
        ((and (fixnum? (car l)) (<= 2 (car l)) (<= (car l) 36)) (car l))
        (else (%trap who x (car l)))))

(define (%fixnum->string n radix)
  ;; On negative numbers, as the smallest fixnum has no opposite.
  (define (digits n count)              ; count: characters after this digit
    (let ((s (if (> n (- radix))
                 (make-string (+ count 1 start) 45)
                 (digits (quotient n radix) (+ count 1))))
          (d (- (remainder n radix))))
      (byte-set! s (- (string-length s) count 1) (if (< d 10) (+ d 48) (+ d 87)))
      s))
  (define start (if (< n 0) 1 0))
  (digits (if (< n 0) n (- n)) 0))

;; Gambit writes 1e300 and we write 1.0e300: the (gambit) library asks for its way.
(define %gambit-exponents? #f)
(define (%gambit-exponents!) (set! %gambit-exponents? #t))

(define (%flonum->string x)
  (cond ((not (= x x)) "+nan.0")
        ((= x +inf.0) "+inf.0")
        ((= x -inf.0) "-inf.0")
        ((%negative-sign? x) (string-append "-" (%positive->string (- x))))
        (else (%positive->string x))))

(define (%positive->string x)
  (cond ((= x 0) "0.0")
        ((and (<= 1e-7 x) (< x 1e15)) (%try-short x))
        (else (%shortest-digits x %format-decimal))))

;; If x is a decimal number d / 10^k with d < 10^15 and k <= 22, then that is
;; what we get by rounding x * 10^k, since the error of the product is well
;; below 1/2; and the division, of two exact numbers, gives x back. The first k
;; that works has the fewest digits.
(define (%try-short x)
  (let loop ((k 0))
    (let ((d (if (> k 22) 1e15 (flfloor (+ (* x (vector-ref %powers-of-10 k)) 0.5)))))
      (cond ((>= d 1e15) (%shortest-digits x %format-decimal))
            ((= (/ d (vector-ref %powers-of-10 k)) x) (%format-decimal (flonum->fixnum d) (- k)))
            (else (loop (+ k 1)))))))

;; Text of the number n * 10^e, n > 0.
(define (%format-decimal n e)
  (if (eq? (remainder n 10) 0)
      (%format-decimal (quotient n 10) (+ e 1))
      (let ((s (%fixnum->string n 10)))
        (let ((len (string-length s)))
          (let ((point (+ len e)))      ; the number is 0.s * 10^point
            (cond ((and (< 0 point) (<= point 21))
                   (if (<= len point)
                       (string-append s (make-string (- point len) 48) ".0")
                       (string-append (substring s 0 point) "." (substring s point len))))
                  ((and (< -6 point) (<= point 0))
                   (string-append "0." (make-string (- point) 48) s))
                  (else
                   (string-append (substring s 0 1) (cond ((> len 1) ".") (%gambit-exponents? "") (else ".0")) (substring s 1 len)
                                  "e" (%fixnum->string (- point 1) 10)))))))))

;; Free-format printing, after Burger and Dybvig, "Printing floating-point
;; numbers quickly and accurately" (1996). Calls (k n e): x prints as n * 10^e.
;;
;; x is r/s. Any number strictly between (r - low)/s and (r + high)/s reads as
;; x, where low and high are half the distances to the neighbours of x; so do
;; the ends of this interval if the mantissa is even, as ties go to even. We
;; generate digits until what we have is inside the interval.
(define (%shortest-digits x k)
  (let ((biased (shift-right (flonum-high x) 20))
        (fraction (+ (* (bitwise-and (flonum-high x) #xFFFFF) 4294967296) (flonum-low x))))
    (let ((f (if (eq? biased 0) fraction (+ fraction 4503599627370496))) ; x = f * 2^e
          (e (- (max biased 1) 1075))
          ;; Below a power of 2, neighbours are twice as close as above.
          (narrow (if (and (eq? fraction 0) (> biased 1)) 1 0)))
      (let ((scale (%decimal-exponent (+ e (%fixnum-bits f) -1))))
        ;; Multiply everything by 2^(1+narrow), to have integers; and either s, or
        ;; the others, by a power of 10 such that r/s < 10 or so.
        (define (up a) (%big*10^ (%big-shift a (max e 0)) (max (- scale) 0)))
        (%generate-digits (up (%big (shift-left f (+ 1 narrow))))
                          (%big*10^ (%big-shift '(1) (+ 1 narrow (max (- e) 0))) (max scale 0))
                          (up '(1))
                          narrow
                          (eq? (bitwise-and f 1) 0)
                          scale
                          k)))))

;; floor(log10(2^n)), roughly: it may be one less than floor(log10 x), for x
;; between 2^n and 2^(n+1). 1233/4096 is log10(2) to 5 digits.
(define (%decimal-exponent n) (shift-right (* n 1233) 12))

;; Digits of r/s, the first of weight 10^scale; it can be 0. closed?: the ends of
;; the interval belong to it.
(define (%generate-digits r s low narrow closed? scale k)
  (define (high low) (if (eq? narrow 0) low (%big+ low low 0)))
  (define (inside? order) (if closed? (<= order 0) (< order 0)))
  (define (loop r low scale n)
    (let ((q+r (%big-divide r s)))
      (let ((n (+ (* n 10) (car q+r))) (r (cdr q+r)))
        (let ((down? (inside? (%big-compare r low)))               ; n is close enough
              (up? (inside? (%big-compare s (%big+ r (high low) 0))))) ; n + 1 is
          (cond ((and down? up?)        ; take the closest, or the even one
                 (let ((order (%big-compare (%big+ r r 0) s)))
                   (k (if (or (< order 0) (and (= order 0) (even? n))) n (+ n 1)) scale)))
                (down? (k n scale))
                (up? (k (+ n 1) scale))
                (else (loop (%big*+ r 10 0) (%big*+ low 10 0) (- scale 1) n)))))))
  (let ((s10 (%big*+ s 10 0)))
    (if (inside? (%big-compare s10 (%big+ r (high low) 0)))
        (%generate-digits r s10 low narrow closed? (+ scale 1) k) ; scale was too low
        (loop r low scale 0))))


;;; ---------------------------------------------------------------- string->number

;; The number written in s, or #f if s is not the syntax of a number. Integers
;; that are not fixnums are an overflow error.
(define (string->number s . radix)
  (let ((radix (%radix radix 'string->number s)) (end (string-length s)))
    (define (digits? i)                 ; non-empty, up to the end
      (let loop ((j i))
        (if (= j end) (> j i) (and (%digit (byte-ref s j) radix) (loop (+ j 1))))))
    (define (integer i negative?)       ; accumulate negative numbers: see above
      (let loop ((i i) (n 0))
        (cond ((< i end) (loop (+ i 1) (- (* n radix) (%digit (byte-ref s i) radix))))
              (negative? n)
              (else (- n)))))
    (if (= end 0)
        #f
        (let ((sign (byte-ref s 0)))
          (let ((start (if (or (eq? sign 43) (eq? sign 45)) 1 0)))
            (cond ((digits? start) (integer start (eq? sign 45)))
                  ((not (= radix 10)) #f)
                  (else (%parse-decimal s start end (eq? sign 45)))))))))

(define (%digit b radix)                ; value of a digit, or #f
  (let ((d (cond ((and (<= 48 b) (<= b 57)) (- b 48))
                 ((and (<= 97 b) (<= b 122)) (- b 87))
                 ((and (<= 65 b) (<= b 90)) (- b 55))
                 (else 99))))
    (if (< d radix) d #f)))

;; digits [. digits] [e [sign] digits], with a digit before the e. The digits,
;; without the point, make an integer: we keep it in chunks, since it may be
;; long. `scale' counts the digits after the point.
(define (%parse-decimal s start end negative?)
  (define (signed x) (if negative? (- x) x))
  (define (mantissa i n count big point? scale)
    ;; so far, the integer is big * 10^count + n
    (let ((d (if (< i end) (%digit (byte-ref s i) 10) #f)))
      (cond (d
             (let ((n (+ (* n 10) d)) (scale (if point? (+ scale 1) scale)))
               (if (= count 7)
                   (mantissa (+ i 1) 0 0 (%big*+ big 100000000 n) point? scale)
                   (mantissa (+ i 1) n (+ count 1) big point? scale))))
            ((and (< i end) (eq? (byte-ref s i) 46) (not point?))
             (mantissa (+ i 1) n count big #t scale))
            ((= (- i start) (if point? 1 0)) #f) ; no digits
            (else
             (let ((big (%big*+ (%big*10^ big count) 1 n)))
               (cond ((= i end) (if point? (signed (%decimal->flonum big (- scale))) #f))
                     ((or (eq? (byte-ref s i) 101) (eq? (byte-ref s i) 69))
                      (let ((e (exponent (+ i 1))))
                        (if e (signed (%decimal->flonum big (- e scale))) #f)))
                     (else #f)))))))
  (define (exponent i)
    (let ((sign (if (< i end) (byte-ref s i) 0)))
      (let ((first (if (or (eq? sign 43) (eq? sign 45)) (+ i 1) i)))
        (let loop ((i first) (n 0))
          (if (= i end)
              (cond ((= i first) #f) ((eq? sign 45) (- n)) (else n))
              (let ((d (%digit (byte-ref s i) 10)))
                ;; Stop counting when it is huge, or it might overflow.
                (if d (loop (+ i 1) (if (< n 100000000) (+ (* n 10) d) n)) #f)))))))
  (cond ((string=? s "+inf.0") +inf.0)
        ((string=? s "-inf.0") -inf.0)
        ((or (string=? s "+nan.0") (string=? s "-nan.0")) +nan.0)
        (else (mantissa start 0 0 '() #f 0))))

;; The flonum nearest to big * 10^e, ties to even.
(define (%decimal->flonum big e)
  (define (small?) (or (null? (cdr big)) (and (null? (cddr big)) (< (cadr big) #x2000000))))
  (cond ((null? big) 0.)
        ((and (<= -22 e) (<= e 22) (small?))
         ;; Both numbers are exact flonums: a single operation rounds correctly.
         (let ((x (+ (fixnum->flonum (car big))
                     (if (null? (cdr big)) 0. (* 268435456. (cadr big))))))
           (if (< e 0)
               (/ x (vector-ref %powers-of-10 (- e)))
               (* x (vector-ref %powers-of-10 e)))))
        (else
         ;; The number is in 10^(magnitude-1) .. 10^(magnitude+1).
         (let ((magnitude (+ e (quotient (* (%big-bits big) 1233) 4096))))
           (cond ((> magnitude 310) +inf.0)
                 ((< magnitude -326) 0.)
                 (else (%ratio->flonum (%big*10^ big (max e 0)) (%big*10^ '(1) (max (- e) 0)))))))))

;; The flonum nearest to a/b: find the integer q nearest to 2^shift * a/b, where
;; shift is such that q has 53 bits, or less if x is subnormal.
(define (%ratio->flonum a b)
  (define (round-with shift)
    (let ((a (%big-shift a (max shift 0))) (b (%big-shift b (+ 27 (max (- shift) 0)))))
      ;; In two steps, since %big-divide gives only 30 bits at a time.
      (let ((high (%big-divide a b)))
        (let ((low (%big-divide (%big-shift (cdr high) 27) b)))
          (let ((q (+ (shift-left (car high) 27) (car low)))
                (half (%big-compare (%big+ (cdr low) (cdr low) 0) b)))
            (if (or (> half 0) (and (= half 0) (odd? q))) (+ q 1) q))))))
  (let ((estimate (- 53 (- (%big-bits a) (%big-bits b)))))
    ;; 2^estimate * a/b is in 2^52 .. 2^54. Take one bit less if there is one too many.
    (let ((fits? (< (%big-compare (%big-shift a (max estimate 0))
                                  (%big-shift b (+ 53 (max (- estimate) 0))))
                    0)))
      (let ((shift (min 1074 (if fits? estimate (- estimate 1)))))
        (let ((q (round-with shift)))
          (if (< shift -971)
              +inf.0
              (* (fixnum->flonum q) (%exp2 (- shift)))))))))

;;; ---------------------------------------------------------------- Elementary functions

(define (sqrt x)
  (let ((r (flsqrt (exact->inexact x))))
    (if (and (fixnum? x) (>= x 0))
        (let ((n (flonum->fixnum r)))
          (if (= (wrap* n n) x) n r))   ; the square of a fixnum
        r)))

(include "elementary.scm")

;; A fixnum when both arguments are and b >= 0. Integer powers of exact numbers are computed by repeated squaring,
;; those of flonums by %flonum-power.
(define (expt a b)
  (define (power a n)                   ; n > 0
    (cond ((eq? n 1) a)
          ((even? n) (power (* a a) (quotient n 2)))
          (else (* a (power a (- n 1))))))
  (cond ((and (flonum? a) (eq? b 2)) (* a a))
        ((flonum? b) (let ((n (%small-exponent b)) (a (exact->inexact a)))
                       (cond ((eq? n 2) (* a a)) ((eq? n 0) (%flonum-power a b)) (else (%flonum-integer-power a n)))))
        ((eq? b 0) (if (flonum? a) 1. 1))
        ((flonum? a) (%flonum-integer-power a b))
        ((> b 0) (power a b))
        (else (/ 1 (power a (- b))))))
