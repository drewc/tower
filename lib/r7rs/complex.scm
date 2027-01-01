;;; complex.scm -- complex numbers: those with an imaginary part that is not an exact 0.
;;;
;;; If both parts are flonums, it is an object with two raw doubles, which the compiler knows: docs/COMPLEX.md. Any others are records
;;; of two real parts, each exact or not by itself. lib/exact.scm asks for real numbers first, then for two of the former,
;;; and gives the rest to %complex-arithmetic, which is #f until the first complex number is made. So real arithmetic
;;; costs what it did; and an executable contains this file only if the program uses something that can make a
;;; complex number: what refers to %rectangular. The others here must reach the rest through %complex-arithmetic only.
;;; Where the compiler makes complex numbers itself, the program starts by setting it: `makes-complex?' in src/r7rs-compile.scm.
;;;
;;; The compiler takes the result of %exact+ ... for a flonum if one operand is known to be one (flonum-call? in
;;; src/improve.scm). So where a flonum may meet a complex number, we have to call %on-complex.

(define-record %mixed real imaginary)
(define (%complex? x) (cond ((fixnum? x) #f) ((%flcomplex? x) #t) (else (%mixed? x)))) ; fixnums are frequent: one test for them
(define (%complex-real x) (if (%flcomplex? x) (%flreal x) (%mixed-real x)))
(define (%complex-imaginary x) (if (%flcomplex? x) (%flimag x) (%mixed-imaginary x)))
(define (%rectangular a b)
  (cond ((eq? b 0) a)
        (else (if (not %complex-arithmetic) (set! %complex-arithmetic %on-complex))
              (if (and (flonum? a) (flonum? b)) (%flcomplex a b) (make-%mixed a b)))))

;; (%complex-names (f . how) ...): r7:f is exact:f, and (%complex-arithmetic 'how x #f) for a complex number. The cases of flonums and
;; fixnums are the most frequent, and small enough to be done where it is called; there the compiler knows the type of x.
(define-macro (%complex-names . names)
  (define (named prefix f) (string->symbol (string-append prefix (symbol->string f))))
  (cons 'begin
        (append-map (lambda (n)
                      (let ((exact (named "exact:" (car n))) (others (named "%any-" (car n))))
                        `((define (,(named "r7:" (car n)) x) (cond ((flonum? x) (,exact x)) ((fixnum? x) (,exact x)) (else (,others x))))
                          (define (,others x) (if (%complex? x) (%complex-arithmetic ',(cdr n) x #f) (,exact x))))))
                    names)))
(%complex-names (exact . exact) (inexact . inexact) (inexact->exact . exact) (exact->inexact . inexact)
  (exact? . exact?) (inexact? . inexact?) (finite? . finite?) (infinite? . infinite?) (nan? . nan?))

(define (r7:number? x) (if (exact:number? x) #t (%complex? x)))
(define (r7:complex? x) (r7:number? x))

;; Procedures whose first case is that of flonums are small, so that the compiler puts this case where they are called.
(define (r7:real-part x) (if (%flcomplex? x) (%flreal x) (%real-part-of x)))
(define (r7:imag-part x) (if (%flcomplex? x) (%flimag x) (%imag-part-of x)))
(define (%real-part-of x) (if (%mixed? x) (%mixed-real x) (%check-number x 'real-part)))
(define (%imag-part-of x) (if (%mixed? x) (%mixed-imaginary x) (begin (%check-number x 'imag-part) 0)))

;;; ---------------------------------------------------------------- What %exact+ and the others ask for

;; First what is frequent and simple: two flonums as parts, and a flonum or a fixnum. It gives what %on-parts would: a fixnum meets
;; a flonum in each operation, and so does the exact 0 that is the imaginary part of the real number.
(define (%on-complex who a b)
  (define (near-real? r) (or (flonum? r) (fixnum? r)))
  (define (double r) (if (flonum? r) r (fixnum->flonum r)))
  (cond ((and (%flcomplex? a) (near-real? b))
         (let ((x (%flreal a)) (y (%flimag a)))
           (cond ((eq? who '*) (let ((u (double b))) (%flcomplex (* x u) (* y u))))
                 ((eq? who '+) (let ((u (double b))) (%flcomplex (+ x u) (+ y 0.))))
                 ((eq? who '-) (let ((u (double b))) (%flcomplex (- x u) (- y 0.))))
                 ((eq? who '/) (let ((u (double b))) (%flcomplex (/ x u) (/ y u))))
                 (else (%on-others who a b)))))
        ((and (%flcomplex? b) (near-real? a))
         (let ((u (%flreal b)) (v (%flimag b)))
           (cond ((eq? who '*) (let ((x (double a))) (%flcomplex (* x u) (* x v))))
                 ((eq? who '+) (let ((x (double a))) (%flcomplex (+ x u) (+ 0. v))))
                 ((eq? who '-) (if (eq? a 0) (%flcomplex (- u) (- v)) (let ((x (double a))) (%flcomplex (- x u) (- 0. v)))))
                 ((eq? who '/) (let ((x (double a))) (%flcomplex (%flquotient-real x 0. u v) (%flquotient-imag x 0. u v))))
                 (else (%on-others who a b)))))
        (else (%on-others who a b))))

(define (%on-others who a b)
  (define (a-in f) (f (%complex-real a) (%complex-imaginary a)))
  (define (both? f) (a-in (lambda (x y) (and (f x) (f y)))))
  (define (either? f) (a-in (lambda (x y) (or (f x) (f y)))))
  (define (parts f) (a-in (lambda (x y) (%rectangular (f x) (f y)))))
  (define (not-real) (error (string-append (symbol-name who) ": complex numbers have no order:") a b))
  (case who
    ((+ - * / =)
     (if (not (and (r7:number? a) (r7:number? b))) (%trap who a b))
     (%on-parts who (r7:real-part a) (r7:imag-part a) (r7:real-part b) (r7:imag-part b)))
    ((< > <= >=) (if (and (r7:number? a) (r7:number? b)) (not-real) (%trap who a b)))
    ((number real)                      ; is a one, for the procedure b?
     (cond ((not (%complex? a)) (%trap b a #f))
           ((eq? who 'number) a)
           (else (error (string-append (symbol-name b) ": not a real number:") a))))
    ((number->string) (%complex->string a b))
    ((eqv?) (and (%complex? b) (r7:eqv? (%complex-real a) (%complex-real b))
                 (r7:eqv? (%complex-imaginary a) (%complex-imaginary b))))
    ((exact) (parts exact:exact))
    ((inexact) (parts exact:inexact))
    ((exact?) (both? exact:exact?))
    ((inexact?) (either? flonum?))
    ((finite?) (both? exact:finite?))
    ((infinite?) (either? exact:infinite?))
    ((nan?) (either? exact:nan?))
    (else (%trap who a b))))

;; (x + yi) op (u + vi). A part that is an exact 0 is no factor: infinities would make a nan of it, and flonums 0.
(define (%on-parts op x y u v)
  (define (of-y f) (if (eq? y 0) 0 (f y u)))
  (case op
    ((+) (%rectangular (%exact+ x u) (%exact+ y v)))
    ((-) (if (and (eq? x 0) (eq? y 0))
             (%rectangular (%exact-negate u) (%exact-negate v)) ; -0. as well
             (%rectangular (%exact- x u) (%exact- y v))))
    ((*) (cond ((eq? v 0) (%rectangular (%exact* x u) (of-y %exact*)))
               ((eq? y 0) (%rectangular (%exact* x u) (%exact* x v)))
               (else (%rectangular (%exact- (%exact* x u) (%exact* y v)) (%exact+ (%exact* x v) (%exact* y u))))))
    ((/) (cond ((eq? v 0) (%rectangular (%exact/ x u) (of-y %exact/)))
               ;; Smith's algorithm: u^2 + v^2 could overflow.
               ((%exact>= (exact:abs u) (exact:abs v))
                (let* ((r (%exact/ v u)) (d (%exact+ u (%exact* v r))))
                  (%rectangular (%exact/ (%exact+ x (%exact* y r)) d) (%exact/ (%exact- y (%exact* x r)) d))))
               (else
                (let* ((r (%exact/ u v)) (d (%exact+ v (%exact* u r))))
                  (%rectangular (%exact/ (%exact+ (%exact* x r) y) d) (%exact/ (%exact- (%exact* y r) x) d))))))
    (else (if (and (%exact= x u) (%exact= y v)) 0 1)))) ; =, see %order

;;; ---------------------------------------------------------------- Text

;; In a radix other than 10, #i makes both parts inexact.
(define (%complex->string z radix)
  (let* ((a (%complex-real z)) (b (%complex-imaginary z)) (inexact? #f))
    (define (text x)                    ; without a prefix
      (let ((s (exact:number->string x radix)))
        (if (string-prefix? "#i" s) (begin (set! inexact? #t) (substring s 2 (string-length s))) s)))
    (define (signed s)
      (cond ((string=? s "1") "+")
            ((string=? s "-1") "-")
            ((memv (byte-ref s 0) '(43 45)) s)
            (else (string-append "+" s))))
    (let* ((real (if (eq? a 0) "" (text a))) (imaginary (signed (text b))))
      (if (and inexact? (not (eq? a 0)) (not (and (flonum? a) (flonum? b)))) (%trap 'number->string z #f))
      (string-append (if inexact? "#i" "") real imaginary "i"))))

;; Syntax: a real number; or one or none, then one with a sign, or only a sign, then i; or a@b, for polar coordinates.
;; Prefixes are for both parts. rectangular and polar make the number of the parts.
(define (%parse-any-number s radix) (%parse-parts s radix %rectangular %polar))
(define (%parse-parts s radix rectangular polar)
  (or (%parse-number s radix)
      (let ((end (string-length s)))
        (define (prefix-end i) (if (and (< (+ i 1) end) (eq? (byte-ref s i) 35)) (prefix-end (+ i 2)) i))
        (define start (prefix-end 0))
        (define prefix (substring s 0 start))
        (define (part i j) (%parse-number (string-append prefix (substring s i j)) radix))
        (define (imaginary i)           ; which starts with a sign at i
          (if (= i (- end 2))
              (%parse-number (string-append prefix (substring s i (- end 1)) "1") radix)
              (part i (- end 1))))
        (define (last-is? b) (and (> end (+ start 1)) (eq? (bitwise-or (byte-ref s (- end 1)) 32) b)))
        (cond ((last-is? 105)
               ;; Which sign is it? That of an exponent leaves something that is no number.
               (let loop ((i (- end 2)))
                 (cond ((< i start) #f)
                       ((not (memv (byte-ref s i) '(43 45))) (loop (- i 1)))
                       (else
                        (let ((a (if (= i start) 0 (part start i))) (b (imaginary i)))
                          (if (and a b) (rectangular a b) (loop (- i 1))))))))
              ((string-index s #\@)
               => (lambda (at)
                    (let ((r (part start at)) (angle (part (+ at 1) end)))
                      (and r angle
                           (let ((z (polar r angle))) ; #e1@2 is exact
                             (if (or (string-index prefix #\e) (string-index prefix #\E)) (r7:exact z) z))))))
              (else #f)))))

(define (%polar r angle) (if (eq? r 0) 0 (%rectangular (%exact* r (exact:cos angle)) (%exact* r (exact:sin angle)))))

;;; ---------------------------------------------------------------- (scheme complex)

(define (r7:make-rectangular a b) (if (if (flonum? a) (flonum? b) #f) (%flcomplex a b) (%rectangular-of a b)))
(define (%rectangular-of a b)
  (%rectangular (%check-number a 'make-rectangular) (%check-number b 'make-rectangular)))
(define (r7:make-polar r angle) (%polar (%check-number r 'make-polar) (%check-number angle 'make-polar)))
(define (r7:magnitude x) (if (%flcomplex? x) (%flmagnitude (%flreal x) (%flimag x)) (%magnitude-of x)))
(define (%magnitude-of x)
  (if (%mixed? x)
      (%hypotenuse (exact:abs (%mixed-real x)) (exact:abs (%mixed-imaginary x)))
      (exact:abs (%check-number x 'magnitude))))
(define (r7:angle x)
  (if (%complex? x)
      (exact:atan (%complex-imaginary x) (%complex-real x))
      (exact:atan 0 (%check-number x 'angle))))

;;; ---------------------------------------------------------------- Functions

(define (%i* z) (%rectangular (%exact-negate (r7:imag-part z)) (r7:real-part z)))
(define (%negative-real? x) (if (flonum? x) (< x 0.) (and (%exact? x) (exact:negative? x))))
(define (%minus? x) (if (flonum? x) (%negative-sign? x) (exact:negative? x))) ; also -0.

;; (%complex-functions ((f x y) complex) ...): r7:f is exact:f, and the expression `complex' for x + yi.
(define-macro (%complex-functions . functions)
  (define (named prefix f) (string->symbol (string-append prefix (symbol->string f))))
  (cons 'begin
        (map (lambda (l)
               (let ((f (caar l)))
                 `(define (,(named "r7:" f) z)
                    (cond ((flonum? z) (,(named "exact:" f) z))
                          ((%complex? z) (let ((,(cadr (car l)) (%complex-real z)) (,(caddr (car l)) (%complex-imaginary z))) ,(cadr l)))
                          (else (,(named "exact:" f) z))))))
             functions)))
(%complex-functions
  ((exp x y) (%polar (exact:exp x) y))
  ((sin x y) (%rectangular (%exact* (exact:sin x) (%cosh y)) (%exact* (exact:cos x) (%sinh y))))
  ((cos x y) (%rectangular (%exact* (exact:cos x) (%cosh y)) (%exact-negate (%exact* (exact:sin x) (%sinh y)))))
  ((tan x y) (%complex-tan x y)))

(define (%cosh x) (let ((e (exp (exact:inexact x)))) (/ (+ e (/ 1. e)) 2.)))
(define (%sinh x)
  (let ((x (exact:inexact x)))
    (if (< (abs x) 1.)
        ;; The difference would lose digits: x + x^3/3! + x^5/5! ...
        (let loop ((n 1.) (term x) (sum 0.))
          (if (> n 21.) sum (loop (+ n 2.) (/ (* term (* x x)) (* (+ n 1.) (+ n 2.))) (+ sum term))))
        (let ((e (exp x))) (/ (- e (/ 1. e)) 2.)))))
(define (%complex-tan x y)
  (if (%exact> (exact:abs y) 20)        ; before sinh and cosh overflow: it is i or -i, to the last bit
      (%rectangular (%exact* 0. (exact:sin (%exact* 2 x))) (if (%minus? y) -1. 1.))
      (let ((d (%exact+ (exact:cos (%exact* 2 x)) (%cosh (%exact* 2 y)))))
        (%rectangular (%exact/ (exact:sin (%exact* 2 x)) d) (%exact/ (%sinh (%exact* 2 y)) d)))))

(define (%hypotenuse a b)               ; neither is negative
  (cond ((and (%exact? a) (%exact? b)) (exact:sqrt (%exact+ (%exact* a a) (%exact* b b))))
        ((or (exact:infinite? a) (exact:infinite? b)) +inf.0)
        (else
         (let* ((a (exact:inexact a)) (b (exact:inexact b)) (large (if (< a b) b a)) (small (if (< a b) a b)))
           (if (= large 0.) small (let ((q (/ small large))) (* large (flsqrt (+ 1. (* q q))))))))))

(define (r7:sqrt x)
  (cond ((flonum? x) (if (< x 0.) (%rectangular 0 (flsqrt (- x))) (flsqrt x)))
        ((%complex? x) (%complex-sqrt (%complex-real x) (%complex-imaginary x)))
        ((exact:negative? (%check-number x 'sqrt)) (%rectangular 0 (exact:sqrt (%exact- 0 x))))
        (else (exact:sqrt x))))
;; With m the magnitude, the parts are sqrt((m + |a|) / 2), which is the larger one, and |b| / 2 over that.
(define (%complex-sqrt a b)
  (let* ((half (lambda (x) (%exact/ (exact:abs x) 2)))
         (large (exact:sqrt (%exact+ (half (%hypotenuse (exact:abs a) (exact:abs b))) (half a))))
         (small (if (%exact= large 0) large (%exact/ (half b) large))))
    (define (signed x) (if (%minus? b) (%exact-negate x) x))
    (cond ((not (%negative-real? a)) (%rectangular large (signed small)))
          ((%exact= small 0) (%rectangular small large)) ; 6.2.6: if the real part is 0, the other is not negative
          (else (%rectangular small (signed large))))))

(define (r7:log x . base)
  (cond ((pair? base) (%on-complex '/ (r7:log x) (r7:log (car base))))
        ((if (flonum? x) (or (< x 0.) (and (= x 0.) (%negative-sign? x))) (or (%complex? x) (%negative-real? x))) (%rectangular (exact:log (r7:magnitude x)) (r7:angle x)))
        (else (exact:log x))))

(define (%beyond-1? x) (if (flonum? x) (> (abs x) 1.) (or (%complex? x) (and (exact:number? x) (%exact> (exact:abs x) 1)))))
(define (r7:asin x) (if (%beyond-1? x) (%complex-asin x) (exact:asin x)))
(define (r7:acos x) (if (%beyond-1? x) (%on-complex '- 1.5707963267948966 (%complex-asin x)) (exact:acos x)))
;; -i log(iz + sqrt(1 - z^2)). It is an odd function: take z or -z, such that the sum does not cancel digits.
(define (%complex-asin z)
  (let ((b (r7:imag-part z)))
    (if (if (eq? b 0) (%negative-real? z) (not (%minus? b)))
        (%exact- 0 (%complex-asin-1 (%exact- 0 z)))
        (%complex-asin-1 z))))
(define (%complex-asin-1 z)
  (%exact- 0 (%i* (r7:log (%on-complex '+ (%i* z) (%on-complex '* (r7:sqrt (%exact- 1 z)) (r7:sqrt (%exact+ 1 z))))))))

(define (r7:atan y . x)
  (cond ((pair? x) (exact:atan y (car x)))
        ((flonum? y) (exact:atan y))
        ((%complex? y)                  ; (log(1 + iy) - log(1 - iy)) / 2i
         (let ((iy (%i* y)))
           (%on-complex '/ (%on-complex '- (r7:log (%exact+ 1 iy)) (r7:log (%exact- 1 iy))) (%rectangular 0 2))))
        (else (exact:atan y))))

(define (r7:expt a b)
  (define (complex-power)
    (cond ((not (and (r7:number? a) (r7:number? b))) (%trap 'expt a b))
          ((not (%exact= a 0)) (r7:exp (%on-complex '* b (r7:log a))))
          ((exact:positive? (r7:real-part b)) a)
          (else (%trap 'expt a b))))
  (define (power a n result)
    (let ((result (if (odd? n) (%on-complex '* result a) result)) (n (shift-right n 1)))
      (if (= n 0) result (power (%exact* a a) n result))))
  (cond ((and (fixnum? b) (or (fixnum? a) (flonum? a))) (exact:expt a b)) ; the usual cases
        ((%complex? a)
         (cond ((not (fixnum? b)) (complex-power))
               ((< b 0) (%exact/ 1 (power a (- b) 1)))
               (else (power a b 1))))
        ((%complex? b) (complex-power))
        ((and (%negative-real? a) (exact:number? b) (exact:finite? a) (exact:finite? b) (not (exact:integer? b)))
         (complex-power))
        (else (exact:expt a b))))
