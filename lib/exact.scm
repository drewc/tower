;;; exact.scm -- exact numbers of any size: integers and ratios, together with flonums.
;;;
;;; This is not part of every program. One that contains the form (exact-numbers) gets it
;;; (src/exact.scm, docs/NUMBERS.md): there, + means `exact:+', as defined here, and so on
;;; for each name that is defined here with the prefix `exact:'. The compiler emits the
;;; cases of two fixnums or two flonums in line, and calls %exact+ ... for the others. R7RS
;;; programs use the same procedures (lib/r7rs/numbers.scm).
;;;
;;; Numbers are always reduced: an integer that fits in a fixnum is one, and a ratio has a
;;; denominator of at least 2. So who stays within fixnums never meets the rest.

(include "digits.scm")
(include "integers.scm")

(define (%exact? x) (if (%integer? x) #t (ratio? x)))
(define (exact:number? x) (if (flonum? x) #t (%exact? x)))
;; What to do with operands that are not all real numbers: (f who a b). In R7RS programs, lib/r7rs/complex.scm
;; puts a procedure here with the first complex number that it makes. Else it is an error.
(define %complex-arithmetic #f)
(define (%beyond-reals who a b) (if %complex-arithmetic (%complex-arithmetic who a b) (%trap who a b)))

(define (%check-number x who) (if (exact:number? x) x (%check-other 'real x who)))
(define (%check-operand x who) (if (exact:number? x) x (%check-other 'number x who)))
(define (%check-other kind x who) (if %complex-arithmetic (%complex-arithmetic kind x who) (%trap who x #f)))

(define (%top x) (if (ratio? x) (%numerator x) x))
(define (%bottom x) (if (ratio? x) (%denominator x) 1))

;; a / b, reduced; b is not 0.
(define (%divide-exactly a b)
  (let* ((g (%integer-gcd a b)) (g (if (%negative? b) (%negate g) g)))
    (%reduced-ratio (if (eq? g 1) a (%integer-quotient a g)) (if (eq? g 1) b (%integer-quotient b g)))))
(define (%reduced-ratio top bottom) (if (eq? bottom 1) top (%ratio top bottom)))

;;; ---------------------------------------------------------------- To and from flonums

;; The flonum nearest to n 2^e, ties to even, for a fixnum n > 0. If n is only the first
;; bits of a number, at least 55, and its last bit is 1 if there is any 1 after them,
;; that is also the flonum nearest to the number.
(define (%nearest-flonum n e)
  (let ((s (max (- (%digit-bits n) 53) (- -1074 e)))) ; bits that do not fit
    (cond ((> (+ e (max s 0)) 1023) +inf.0)
          ((<= s 0) (* (fixnum->flonum n) (%exp2 e)))
          ((> s 60) 0.)
          (else
           (let* ((q (shift-right n s)) (rest (- n (shift-left q s))) (half (shift-left 1 (- s 1))))
             (* (fixnum->flonum (if (or (> rest half) (and (= rest half) (odd? q))) (+ q 1) q)) (%exp2 (+ e s))))))))

(define (%exact->flonum x)
  (cond ((fixnum? x) (fixnum->flonum x))
        ((%negative? (%top x)) (- (%exact->flonum (%exact- 0 x))))
        ((bignum? x)
         (let ((s (- (%integer-length x) 60)))
           (%nearest-flonum (bitwise-or (%integer-shift x (- s)) (if (< (%trailing-zeros x) s) 1 0)) s)))
        (else
         (let* ((top (%numerator x)) (bottom (%denominator x)) (s (- 58 (- (%integer-length top) (%integer-length bottom))))
                (q+r (%integer-divide (%integer-shift top (max s 0)) (%integer-shift bottom (max (- s) 0)))))
           (%nearest-flonum (bitwise-or (car q+r) (if (eq? (cdr q+r) 0) 0 1)) (- s))))))

(define (%flonum x who)                 ; any number as a flonum
  (cond ((flonum? x) x) ((%exact? x) (%exact->flonum x)) (else (%check-other 'real x who))))

(define (exact:inexact x) (%flonum x 'inexact))
(define (exact:exact x)
  (cond ((not (flonum? x)) (%check-number x 'exact))
        ((not (= (- x x) 0)) (%trap 'exact x #f)) ; infinite or nan
        ((and (< (abs x) 1e18) (= x (flfloor x))) (flonum->fixnum x))
        (else                           ; x is f 2^e
         (let* ((biased (bitwise-and (shift-right (flonum-high x) 20) 2047))
                (fraction (+ (* (bitwise-and (flonum-high x) #xFFFFF) 4294967296) (flonum-low x)))
                (f (if (eq? biased 0) fraction (+ fraction 4503599627370496)))
                (f (if (< x 0) (- f) f)) (e (- (max biased 1) 1075)))
           (if (>= e 0) (%integer-shift f e) (%divide-exactly f (%integer-shift 1 (- e))))))))
(define (exact:exact->inexact x) (%flonum x 'exact->inexact))
(define (exact:inexact->exact x) (exact:exact x))

;;; ---------------------------------------------------------------- Arithmetic

;; (%define-arithmetic (f a b) who integer ratio complex): integer and ratio are the values for
;; two integers, and for two exact numbers. A flonum and a fixnum meet often, and have rows of their own.
;; complex is that for x + yi and u + vi, all flonums; other complex numbers are in lib/r7rs/complex.scm. The compiler
;; does the same in line where it knows both: src/complex.scm.
(define-macro (%define-arithmetic header who op integer ratio complex)
  (let ((a (cadr header)) (b (caddr header)))
    `(define ,header
       (cond ((and (%integer? ,a) (%integer? ,b)) ,integer)
             ((and (flonum? ,a) (flonum? ,b)) (,op ,a ,b))
             ((and (flonum? ,a) (fixnum? ,b)) (,op ,a (fixnum->flonum ,b)))
             ((and (fixnum? ,a) (flonum? ,b)) (,op (fixnum->flonum ,a) ,b))
             ((and (%exact? ,a) (%exact? ,b)) ,ratio)
             ((and (exact:number? ,a) (exact:number? ,b)) (,op (%flonum ,a ',who) (%flonum ,b ',who)))
             ((and (%flcomplex? ,a) (%flcomplex? ,b))
              (let ((x (%flreal ,a)) (y (%flimag ,a)) (u (%flreal ,b)) (v (%flimag ,b)))
                ,complex))
             (else (%beyond-reals ',who ,a ,b))))))

(%define-arithmetic (%exact+ a b) + + (%integer+ a b) (%add-ratios a b %integer+) (%flcomplex (+ x u) (+ y v)))
(%define-arithmetic (%exact- a b) - - (%integer- a b) (%add-ratios a b %integer-) (%flcomplex (- x u) (- y v)))
(%define-arithmetic (%exact* a b) * * (%integer* a b) (%multiply-ratios (%top a) (%bottom a) (%top b) (%bottom b))
  (%flcomplex (- (* x u) (* y v)) (+ (* x v) (* y u))))
(%define-arithmetic (%exact/ a b) / /
  (if (eq? b 0) (%trap '/ a b) (%divide-exactly a b))
  (cond ((eq? b 0) (%trap '/ a b))
        ((%negative? (%top b)) (%multiply-ratios (%negate (%top a)) (%bottom a) (%bottom b) (%negate (%top b))))
        (else (%multiply-ratios (%top a) (%bottom a) (%bottom b) (%top b))))
  (%flcomplex (%flquotient-real x y u v) (%flquotient-imag x y u v)))

;; Both use that a and b are reduced, to compute the divisors of smaller numbers than
;; those of the result (Knuth, The Art of Computer Programming, 4.5.1).
(define (%add-ratios a b add)
  (let* ((a1 (%top a)) (a2 (%bottom a)) (b1 (%top b)) (b2 (%bottom b)) (g (%integer-gcd a2 b2)))
    (if (eq? g 1)
        (%reduced-ratio (add (%integer* a1 b2) (%integer* b1 a2)) (%integer* a2 b2))
        (let* ((c (%integer-quotient a2 g)) (t (add (%integer* a1 (%integer-quotient b2 g)) (%integer* b1 c)))
               (h (%integer-gcd t g)))
          (%reduced-ratio (%integer-quotient t h) (%integer* c (%integer-quotient b2 h)))))))

(define (%multiply-ratios a1 a2 b1 b2)  ; a2 and b2 are positive
  (let ((g (%integer-gcd a1 b2)) (h (%integer-gcd b1 a2)))
    (define (part x g) (if (eq? g 1) x (%integer-quotient x g)))
    (%reduced-ratio (%integer* (part a1 g) (part b1 h)) (%integer* (part a2 h) (part b2 g)))))

(define (%reduce who f l unit)
  (cond ((null? l) unit)
        ((null? (cdr l)) (%check-operand (car l) who))
        (else (fold-left f (car l) (cdr l)))))
(define exact:+ (case-lambda ((a b) (%exact+ a b)) (l (%reduce '+ %exact+ l 0))))
(define exact:* (case-lambda ((a b) (%exact* a b)) (l (%reduce '* %exact* l 1))))
(define exact:- (case-lambda ((a b) (%exact- a b)) ((a) (%exact-negate a)) ((a . l) (fold-left %exact- a l))))
(define exact:/ (case-lambda ((a b) (%exact/ a b)) ((a) (%exact/ 1 a)) ((a . l) (fold-left %exact/ a l))))
(define (%exact-negate a) (if (flonum? a) (- a) (%exact- 0 a))) ; (- 0.) is -0.

;;; ---------------------------------------------------------------- Comparison

;; -1, 0 or 1, or nan if a or b is, which then compares false with 0. An exact and an
;; inexact number are compared exactly: this keeps = transitive.
(define (%order who a b)
  (cond ((and (%integer? a) (%integer? b)) (%compare-integers a b))
        ((and (flonum? a) (flonum? b)) (cond ((< a b) -1) ((= a b) 0) ((> a b) 1) (else +nan.0)))
        ((and (flonum? a) (%exact? b))
         (cond ((= (- a a) 0) (%order who (exact:exact a) b))
               ((= a a) (if (> a 0) 1 -1))
               (else a)))
        ((and (%exact? a) (flonum? b)) (- (%order who b a)))
        ((and (%exact? a) (%exact? b))
         (%compare-integers (%integer* (%top a) (%bottom b)) (%integer* (%top b) (%bottom a))))
        ((and (%flcomplex? a) (%flcomplex? b) (eq? who '=))
         (if (and (= (%flreal a) (%flreal b)) (= (%flimag a) (%flimag b))) 0 1))
        (else (%beyond-reals who a b)))) ; for =: 0 or 1

;; The nearest flonum to a fixnum in this range is the same number: so to compare two flonums is exact, too. That is
;; most of what programs compare; the others go through %order.
(define (%as-flonum? x) (and (fixnum? x) (<= -9007199254740992 x 9007199254740992)))
(define-macro (%define-comparison name op)
  `(define (,name a b)
     (cond ((and (flonum? a) (%as-flonum? b)) (,op a (fixnum->flonum b)))
           ((and (flonum? b) (%as-flonum? a)) (,op (fixnum->flonum a) b))
           ((if (bignum? a) (%integer? b) (and (fixnum? a) (bignum? b))) (,op (%compare-integers a b) 0))
           (else (,op (%order ',op a b) 0)))))
(%define-comparison %exact= =)
(%define-comparison %exact< <)
(%define-comparison %exact> >)
(%define-comparison %exact<= <=)
(%define-comparison %exact>= >=)

;; Is (ok? x y) true of all neighbours x y in the list a . l? All are compared, even after
;; a failure, in order to check their types.
(define (%chain ok? a l)
  (let loop ((a a) (l l) (result #t))
    (if (null? l) result (loop (car l) (cdr l) (if (ok? a (car l)) result #f)))))
;; Two numbers are compared here if `sort' or the like has got the procedure; otherwise that is done in line. Three are
;; mostly fixnums, as in (<= 0 i n). The error for what is no number is that of the first two that are compared, as in line.
(define-macro (%define-chains check . names)
  (cons 'begin
        (map (lambda (op)
               (let ((exact (string->symbol (string-append "%exact" (symbol->string op)))))
                 `(define ,(string->symbol (string-append "exact:" (symbol->string op)))
                    (case-lambda
                      ((a b)
                       (if (if (fixnum? a) (fixnum? b) (and (flonum? a) (flonum? b))) (,op a b) (,exact a b)))
                      ((a b c)
                       (if (and (fixnum? a) (fixnum? b) (fixnum? c)) (if (,op a b) (,op b c) #f)
                           (%chain ,exact a (list b c))))
                      ((a . l) (%chain ,exact (if (null? l) (,check a ',op) a) l))))))
             names)))
(%define-chains %check-operand =)
(%define-chains %check-number < > <= >=)

(define (exact:zero? x) (cond ((fixnum? x) (eq? x 0)) ((flonum? x) (= x 0.)) (else (%exact-zero? x))))
(define (exact:positive? x) (cond ((fixnum? x) (> x 0)) ((flonum? x) (> x 0.)) (else (%exact-positive? x))))
(define (exact:negative? x) (cond ((fixnum? x) (< x 0)) ((flonum? x) (< x 0.)) (else (%exact-negative? x))))
(define (%exact-zero? x) (%exact= (%check-operand x 'zero?) 0))
(define (%exact-positive? x) (%exact> (%check-number x 'positive?) 0))
(define (%exact-negative? x) (%exact< (%check-number x 'negative?) 0))

;; If one argument is inexact, so is the result.
(define (%choose who better? x l)
  (let loop ((x (%check-number x who)) (l l))
    (if (null? l)
        x
        (let* ((y (car l)) (y (if (or (fixnum? y) (flonum? y)) y (%check-number y who))) (best (if (or (better? y x) (nan? y)) y x)))
          (loop (if (or (flonum? x) (flonum? y)) (exact:inexact best) best) (cdr l))))))
(define exact:max
  (case-lambda
    ((a b) (if (and (fixnum? a) (fixnum? b)) (if (> b a) b a) (%max-of-two a b)))
    ((x . l) (%max x l))))
(define (%max x l) (%choose 'max %exact> x l))
(define (%max-of-two a b) (if (and (flonum? a) (flonum? b)) (if (or (> b a) (nan? b)) b a) (%max a (list b))))
(define exact:min
  (case-lambda
    ((a b) (if (and (fixnum? a) (fixnum? b)) (if (< b a) b a) (%min-of-two a b)))
    ((x . l) (%min x l))))
(define (%min x l) (%choose 'min %exact< x l))
(define (%min-of-two a b) (if (and (flonum? a) (flonum? b)) (if (or (< b a) (nan? b)) b a) (%min a (list b))))
(define (exact:abs x)
  (cond ((fixnum? x) (if (< x 0) (%exact- 0 x) x))
        ((flonum? x) (if (%negative-sign? x) (- x) x))
        (else (if (%exact< (%check-number x 'abs) 0) (%exact- 0 x) x))))

;;; ---------------------------------------------------------------- Classes of numbers

(define (exact:exact? x) (if (flonum? x) #f (begin (%check-number x 'exact?) #t)))
(define (exact:inexact? x) (if (flonum? x) #t (begin (%check-number x 'inexact?) #f)))
(define (exact:exact-integer? x) (%integer? x))
(define (exact:exact-rational? x) (%exact? x))
(define (exact:rational? x) (if (flonum? x) (= (- x x) 0) (%exact? x)))
(define (exact:integer? x) (if (flonum? x) (and (= (- x x) 0) (= x (flfloor x))) (%integer? x)))
(define (exact:finite? x) (if (flonum? x) (= (- x x) 0) (begin (%check-number x 'finite?) #t)))
(define (exact:infinite? x) (infinite? (%check-number x 'infinite?)))
(define (exact:nan? x) (nan? (%check-number x 'nan?)))

(define (exact:odd? n) (if (fixnum? n) (odd? n) (%odd? n 'odd?)))
(define (exact:even? n) (not (if (fixnum? n) (odd? n) (%odd? n 'even?))))
(define (%odd? n who)
  (cond ((fixnum? n) (odd? n))
        ((bignum? n) (odd? (%digit-ref n 0)))
        (else (%odd? (%to-integer n who) who))))

(define (%to-integer x who) (if (exact:integer? x) (exact:exact x) (%trap who x #f)))
(define (%check-integer x who) (if (%integer? x) x (%trap who x #f)))

;;; ---------------------------------------------------------------- Integer division

;; Apply f to a and b as exact integers. If one was inexact, so is the result.
(define (%integers who a b f)
  (let ((result (f (%to-integer a who) (%to-integer b who))))
    (if (or (flonum? a) (flonum? b)) (exact:inexact result) result)))
(define (%division who divide part)
  (lambda (a b) (%integers who a b (lambda (a b) (if (eq? b 0) (%trap who a b) (part (divide a b)))))))

;; The usual cases do not go through these. Nor does anything with them, if it is neither zero nor a flonum:
(define (%integer-division? a b) (and (%integer? a) (%integer? b) (not (eq? b 0))))
(define %quotient (%division 'quotient %integer-divide car))
(define %remainder (%division 'remainder %integer-divide cdr))
(define %floor-quotient (%division 'floor-quotient %integer-floor-divide car))
(define %modulo (%division 'modulo %integer-floor-divide cdr))
;; Two of them have two names.
(define %truncate-quotient (%division 'truncate-quotient %integer-divide car))
(define %truncate-remainder (%division 'truncate-remainder %integer-divide cdr))
(define %floor-remainder (%division 'floor-remainder %integer-floor-divide cdr))
(define (exact:quotient a b) (cond ((and (fixnum? a) (fixnum? b) (> b 0)) (quotient a b)) ((%integer-division? a b) (%integer-quotient a b)) (else (%quotient a b))))
(define (exact:truncate-quotient a b) (cond ((and (fixnum? a) (fixnum? b) (> b 0)) (quotient a b)) ((%integer-division? a b) (%integer-quotient a b)) (else (%truncate-quotient a b))))
(define (exact:remainder a b) (cond ((and (fixnum? a) (fixnum? b) (> b 0)) (remainder a b)) ((%integer-division? a b) (%integer-remainder a b)) (else (%remainder a b))))
(define (exact:truncate-remainder a b) (cond ((and (fixnum? a) (fixnum? b) (> b 0)) (remainder a b)) ((%integer-division? a b) (%integer-remainder a b)) (else (%truncate-remainder a b))))
(define (exact:floor-quotient a b) (if (and (fixnum? a) (fixnum? b) (> b 0) (>= a 0)) (quotient a b) (%floor-quotient a b)))
(define (exact:modulo a b) (cond ((and (fixnum? a) (fixnum? b) (> b 0) (>= a 0)) (remainder a b)) ((%integer-division? a b) (%integer-modulo a b)) (else (%modulo a b))))
(define (exact:floor-remainder a b) (cond ((and (fixnum? a) (fixnum? b) (> b 0) (>= a 0)) (remainder a b)) ((%integer-division? a b) (%integer-modulo a b)) (else (%floor-remainder a b))))

(define (%gcd a b) (%integers 'gcd a b %integer-gcd))
(define (%lcm a b)
  (%integers 'lcm a b
    (lambda (a b)
      (if (or (eq? a 0) (eq? b 0)) 0 (%absolute (%integer* a (%integer-quotient b (%integer-gcd a b))))))))
(define exact:gcd (case-lambda ((a b) (%gcd a b)) (l (fold-left %gcd 0 l))))
(define exact:lcm (case-lambda ((a b) (%lcm a b)) (l (fold-left %lcm 1 l))))

;; Of an inexact number: that of the ratio it is equal to.
(define (exact:numerator x)
  (if (flonum? x) (exact:inexact (%top (exact:exact x))) (%top (%check-number x 'numerator))))
(define (exact:denominator x)
  (if (flonum? x) (exact:inexact (%bottom (exact:exact x))) (%bottom (%check-number x 'denominator))))

;;; ---------------------------------------------------------------- Bits

(define (%bits who operation a b) (%integer-bits operation (%check-integer a who) (%check-integer b who)))
(define (%exact-and a b) (%bits 'bitwise-and 'and a b))
(define (%exact-or a b) (%bits 'bitwise-or 'or a b))
(define (%exact-xor a b) (%bits 'bitwise-xor 'xor a b))
(define (exact:bitwise-and . l) (fold-left %exact-and -1 l))
(define (exact:bitwise-or . l) (fold-left %exact-or 0 l))
(define (exact:bitwise-xor . l) (fold-left %exact-xor 0 l))
(define (exact:bitwise-not n) (%integer- -1 (%check-integer n 'bitwise-not)))
(define (exact:arithmetic-shift n s)    ; floor(n 2^s)
  (if (not (fixnum? s)) (%trap 'arithmetic-shift n s))
  (%integer-shift (%check-integer n 'arithmetic-shift) s))
(define (exact:integer-length n) (%integer-length (%check-integer n 'integer-length)))
(define (exact:bit-count n) (%bit-count (%check-integer n 'bit-count)))
(define (exact:bit-set? i n)
  (if (not (and (fixnum? i) (>= i 0))) (%trap 'bit-set? i n))
  (odd? (%integer-bits 'and 1 (%integer-shift (%check-integer n 'bit-set?) (- i)))))

;;; ---------------------------------------------------------------- Rounding

(define (exact:floor x)
  (cond ((flonum? x) (floor x))
        ((ratio? x) (car (%integer-floor-divide (%numerator x) (%denominator x))))
        (else (%check-number x 'floor))))
(define (exact:ceiling x)
  (if (flonum? x) (ceiling x) (%exact- 0 (exact:floor (%exact- 0 (%check-number x 'ceiling))))))
(define (exact:truncate x)
  (cond ((flonum? x) (truncate x)) ((exact:negative? (%check-number x 'truncate)) (exact:ceiling x)) (else (exact:floor x))))
(define (exact:round x)
  (cond ((flonum? x) (round x))
        ((ratio? x)
         (let ((n (exact:floor (%exact+ x (%ratio 1 2)))))
           ;; Halfway between two integers, take the even one.
           (if (and (eq? (%denominator x) 2) (exact:odd? n)) (%integer- n 1) n)))
        (else (%check-number x 'round))))

;; The simplest number (that of smallest denominator) that differs from x by at most y.
(define (exact:rationalize x y)
  (define (simplest low high)           ; 0 < low < high
    (let ((n (exact:floor low)))
      (cond ((%exact= n low) n)
            ((%exact< n (exact:floor high)) (%exact+ n 1))
            (else (%exact+ n (%exact/ 1 (simplest (%exact/ 1 (%exact- high n)) (%exact/ 1 (%exact- low n)))))))))
  (define (between low high)
    (cond ((%exact= low high) low)
          ((exact:positive? low) (simplest low high))
          ((exact:negative? high) (%exact- 0 (simplest (%exact- 0 high) (%exact- 0 low))))
          (else 0)))
  (%check-number x 'rationalize) (%check-number y 'rationalize)
  (cond ((not (and (exact:finite? x) (exact:finite? y)))
         (cond ((or (nan? x) (nan? y)) +nan.0) ((exact:finite? x) 0.) ((exact:finite? y) x) (else +nan.0)))
        (else
         (let* ((ex (exact:exact x)) (ey (exact:abs (exact:exact y))) (r (between (%exact- ex ey) (%exact+ ex ey))))
           (if (or (flonum? x) (flonum? y)) (exact:inexact r) r)))))

;;; ---------------------------------------------------------------- Powers and roots

(define (exact:square x) (%exact* x x))

(define (exact:expt a b)
  (cond ((and (flonum? a) (fixnum? b)) (expt a b))
        ((and (%exact? a) (%integer? b))
         (cond ((or (eq? a 1) (eq? b 0)) 1)
               ((eq? a -1) (if (exact:odd? b) -1 1))
               ((eq? a 0) (if (%negative? b) (%trap 'expt a b) 0))
               ((not (fixnum? b)) (%trap 'expt a b)) ; far too large
               ((< b 0) (%exact/ 1 (exact:expt a (%negate b))))
               (else (%reduced-ratio (%integer-power (%top a) b) (%integer-power (%bottom a) b)))))
        ((and (eq? a 0) (ratio? b) (exact:positive? b)) 0)
        (else (expt (%flonum a 'expt) (%flonum b 'expt)))))

(define (exact:expt-mod a n m)          ; a^n modulo m
  (if (not (and (%integer? a) (%integer? n) (%integer? m) (not (%negative? n)) (not (%negative? m)) (not (eq? m 0))))
      (%trap 'expt-mod a n))
  (%power-modulo a n m))

;; (s . r): n = s^2 + r, for the greatest s where r is not negative
(define (exact:exact-integer-sqrt n)
  (if (or (not (%integer? n)) (%negative? n)) (%trap 'exact-integer-sqrt n #f))
  (%integer-sqrt n))

;; Exact if possible.
(define (exact:sqrt x)
  (if (or (flonum? x) (exact:negative? x))
      (flsqrt (%flonum x 'sqrt))
      (let ((a (%integer-sqrt (%top x))) (b (%integer-sqrt (%bottom x))))
        (cond ((and (eq? (cdr a) 0) (eq? (cdr b) 0)) (%reduced-ratio (car a) (car b)))
              ((and (fixnum? x) (<= x 9007199254740992)) (flsqrt (fixnum->flonum x)))
              (else (%inexact-root (%top x) (%bottom x)))))))
;; The flonum nearest to sqrt(top/bottom), which is no rational number: the integer root s of q = 4^t top/bottom, with
;; 58 bits or so, and a last bit for what is left.
(define (%inexact-root top bottom)
  (let* ((t (shift-right (- 115 (- (%integer-length top) (%integer-length bottom))) 1))
         (q+r (%integer-divide (%integer-shift top (max (* 2 t) 0)) (%integer-shift bottom (max (* -2 t) 0))))
         (s+r (%integer-sqrt (car q+r))))
    (%nearest-flonum (bitwise-or (car s+r) (if (and (eq? (cdr q+r) 0) (eq? (cdr s+r) 0)) 0 1)) (- t))))

;;; ---------------------------------------------------------------- Transcendental functions

;; An exact argument whose result is exact gives it, as in (exp 0).
(define (exact:exp x) (if (eq? x 0) 1 (exp (%flonum x 'exp))))
(define (exact:log x . base)
  (cond ((pair? base) (%exact/ (exact:log x) (exact:log (car base))))
        ((eq? x 1) 0)
        ((and (or (bignum? x) (ratio? x)) (not (%negative? (%top x)))) (%exact-log x))
        (else (log (%flonum x 'log)))))
;; The logarithm of a positive exact number: also of one that is no flonum, or that a flonum rounds to 1. x = 2^k y
;; with y between sqrt(1/2) and sqrt(2), and y is m + ml in two flonums.
(define (%exact-log x)
  (let* ((k (- (%integer-length (%top x)) (%integer-length (%bottom x))))
         (times (lambda (x k) (if (< k 0) (%exact/ x (%integer-shift 1 (- k))) (%exact* x (%integer-shift 1 k)))))
         (y (times x (- k)))
         (m (%exact->flonum y))
         (k (cond ((> m 1.4142135623730951) (+ k 1)) ((< m 0.7071067811865476) (- k 1)) (else k)))
         (y (times x (- k)))
         (m (%exact->flonum y)))
    (%log-of-parts m (%exact->flonum (%exact- y (exact:exact m))) k)))
(define (exact:sin x) (if (eq? x 0) 0 (sin (%flonum x 'sin))))
(define (exact:cos x) (if (eq? x 0) 1 (cos (%flonum x 'cos))))
(define (exact:tan x) (if (eq? x 0) 0 (tan (%flonum x 'tan))))
(define (exact:asin x) (if (eq? x 0) 0 (%arcsine (%flonum x 'asin))))
(define (exact:acos x) (if (eq? x 1) 0 (%arccosine (%flonum x 'acos))))
(define (exact:atan y . x)
  (cond ((null? x) (if (eq? y 0) 0 (atan (%flonum y 'atan))))
        ((and (eq? y 0) (%exact? (car x)) (exact:positive? (car x))) 0)
        (else (atan (%flonum y 'atan) (%flonum (car x) 'atan)))))

;;; ---------------------------------------------------------------- Numbers to text

;; Points and exponents are for radix 10. In others, a flonum is written as the integer or ratio
;; that it is, with #i: 1.5 is #i11/10 in radix 2.
(define (exact:number->string x . radix)
  (let ((radix (%radix radix 'number->string x)))
    (cond ((%integer? x) (%integer->string x radix))
          ((and (flonum? x) (or (eq? radix 10) (not (exact:finite? x)))) (%number->bytes x))
          ((flonum? x) (string-append (if (%negative-sign? x) "#i-" "#i") (exact:number->string (exact:abs (exact:exact x)) radix)))
          ((ratio? x) (string-append (%integer->string (%numerator x) radix) "/" (%integer->string (%denominator x) radix)))
          (else (%trap 'number->string x #f)))))

;;; ---------------------------------------------------------------- Text to numbers

;; The number written in s, or #f. Syntax: [#x #b #o #d] [#e #i] then an integer, ratio,
;; decimal number, infinity or nan.
(define (exact:string->number s . radix)
  (%parse-number s (%radix radix 'string->number s)))

(define (%parse-number s radix)
  (let loop ((s (%ascii-downcase s)) (radix radix) (radix? #f) (exactness #f)) ; radix?: was there a prefix for it? One is allowed: 7.1.1
    (define (prefixed s new) (if radix? #f (loop s new #t exactness)))
    (if (and (>= (string-length s) 2) (eq? (byte-ref s 0) 35))
        (let ((rest (substring s 2 (string-length s))))
          (case (string-ref s 1)
            ((#\x) (prefixed rest 16))
            ((#\d) (prefixed rest 10))
            ((#\o) (prefixed rest 8))
            ((#\b) (prefixed rest 2))
            ((#\e #\i) (if exactness #f (loop rest radix radix? (string-ref s 1))))
            (else #f)))
        (let ((x (or (%parse-ratio s radix)
                     (cond ((not (= radix 10)) (if (member s '("+inf.0" "-inf.0" "+nan.0" "-nan.0")) (%parse-flonum s) #f))
                           ((eq? exactness #\e) (%parse-exact-decimal s))
                           (else (%parse-flonum s))))))
          (cond ((not x) #f)
                ((eq? exactness #\i) (if (and (eq? x 0) (eq? (byte-ref s 0) 45)) -0. (exact:inexact x)))
                ((and (eq? exactness #\e) (flonum? x)) (if (exact:finite? x) (exact:exact x) #f))
                (else x))))))

(define (%ascii-downcase s)
  (let ((r (string-copy s)))
    (do ((i 0 (+ i 1))) ((= i (string-length r)) r)
      (string-set! r i (char-downcase (string-ref r i))))))

(define (%parse-ratio s radix)
  (let ((slash (string-index s #\/)) (end (string-length s)))
    (if slash
        (let ((a (%parse-integer s 0 slash radix #t)) (b (%parse-integer s (+ slash 1) end radix #f)))
          (and a b (not (eq? b 0)) (%divide-exactly a b)))
        (%parse-integer s 0 end radix #t))))

;; The integer written in s from start to end, or #f.
(define (%parse-integer s start end radix sign?)
  (let* ((sign (if (and sign? (< start end)) (byte-ref s start) 0))
         (first (if (or (eq? sign 43) (eq? sign 45)) (+ start 1) start)))
    (define (digits? i) (or (= i end) (and (%digit (byte-ref s i) radix) (digits? (+ i 1)))))
    (if (and (< first end) (digits? first))
        (let ((n (%text->integer s first end radix))) (if (eq? sign 45) (%negate n) n))
        #f)))

(define (%parse-flonum s)
  (let ((sign (if (> (string-length s) 0) (byte-ref s 0) 0)))
    (%parse-decimal s (if (or (eq? sign 43) (eq? sign 45)) 1 0) (string-length s) (eq? sign 45))))

;; #e1.25e3: the digits without the point, times a power of ten.
(define (%parse-exact-decimal s)
  (and (%parse-flonum s)                ; the syntax is right
       (let* ((e (or (string-index s #\e) (string-length s)))
              (point (or (string-index s #\.) e))
              (exponent (if (< e (string-length s)) (%parse-integer s (+ e 1) (string-length s) 10 #t) 0))
              (after (max 0 (- e point 1)))
              (digits (string-append (substring s 0 point) (substring s (- e after) e)))
              (n (%parse-integer digits 0 (string-length digits) 10 #t)))
         (and n (%exact* n (exact:expt 10 (%integer- exponent after)))))))

;;; ---------------------------------------------------------------- What the library asks for

;; These take the place of the library's procedures of the same names, without `exact:'.

(define (exact:%same-number? a b)       ; for eqv?; a and b are not flonums, and not eq?
  (cond ((bignum? a) (and (bignum? b) (eq? (%compare-integers a b) 0)))
        ((ratio? a) (and (ratio? b) (%same-integer? (%numerator a) (%numerator b))
                         (%same-integer? (%denominator a) (%denominator b))))
        (else #f)))
(define (%same-integer? a b) (or (eq? a b) (exact:%same-number? a b)))

(define (exact:%hash-other x)
  (cond ((bignum? x)
         (%mix (let loop ((e 0) (h (if (%negative? x) 7 5)))
                 (if (< e (%digit-count x)) (loop (+ e 1) (wrap+ (wrap* h 31) (%mix (%digit-ref x e)))) h))))
        ((ratio? x) (%mix (wrap+ (wrap* (%hash (%numerator x)) 31) (%hash (%denominator x)))))
        (else (%trap 'hash x #f))))

(define (exact:%other->string x)        ; or #f
  (cond ((or (bignum? x) (ratio? x)) (exact:number->string x))
        ((%flcomplex? x) (%complex-arithmetic 'number->string x 10))
        (else #f)))
(define (exact:%kind-of-other x)
  (cond ((bignum? x) (string-append "integer of " (number->string (%integer-length x)) " bits "))
        ((ratio? x) "ratio ")
        ((%flcomplex? x) "complex number ")
        (else "constant ")))

;; How the reader reads numbers. In the compiler, that depends on the program.
(define %exact-syntax? #f)
(define (exact:%read-number token radix)
  (if %exact-syntax? (%parse-number token radix) (string->number token radix)))
(define (exact:%use-exact-numbers!) (set! %exact-syntax? #t))
