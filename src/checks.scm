;; What each operation tests before it does its work: one table for all who need to know.
;;
;;   (operation (test ...) variant ...)
;;
;; All tests must hold, and are made in this order. A test is (name operand ...), where 1 is the first operand of the operation. So
;; (vector-ref ((vector? 1) (%index-of? 2 1)) %vector-ref %element) says: the first is a vector, and the second is an index of it. The variants do the
;; same without some of the tests: the first, for operands that have the right types, still tests an index; the second tests nothing.
;;
;; Who reads it:
;;   - src/improve.scm: which types the operands have afterwards, and which variant will do if they are known before
;;   - src/ir-check.scm: the same, to check that
;;   - src/settle.scm: it puts the tests before the operation, for all back ends. These only have to know how to do each test
;;   - src/counted.scm: what to test before a loop instead of in each round
;; If these disagreed, the compiler would rely on something that nobody has tested.
;;
;; Not here: arithmetic on numbers of any kind (+ and so on, and %fx+), which is no test and then some work, but several ways: see src/backend-c.scm.
;; What a program must do if a test fails is the same for all: call %trap with the operation, as the program knows it (`blame-for'), and its operands.

;; Tests that are operations, too, and the type that they prove.
(define type-tests
  '((pair? . pair) (null? . null) (fixnum? . fix) (flonum? . flo) (char? . char) (symbol? . symbol)
    (string? . string) (vector? . vector) (procedure? . closure) (record? . record)
    (bignum? . bignum) (ratio? . ratio) (f64vector? . doubles) (%flcomplex? . complex)))

;; The others are only made here. Except where it says so, their operands are already known to be of the right type.
;;   (%fixnums? a b)          both are fixnums
;;   (%divisor? b)            not 0
;;   (%quotient-fits? a b)    the quotient is a fixnum: not that of the least one by -1
;;   (%shift-count? n)        from 0 to 60
;;   (%fits-fixnum? x)        this flonum has an integer part that is a fixnum
;;   (%half? n)               from 0 to 2^32 - 1
;;   (%code-point? n)         from 0 to #x10FFFF
;;   (%index-of? i v)         a fixnum, of any value, and an index of this vector or string
;;   (%index-in? i v)         an index, if it is a fixnum
;;   (%byte? n)               a fixnum from 0 to 255
;;   (%small? n)              from 0 to 255, if it is a fixnum
;;   (%bound? s)              this symbol has a value
;;   (%flonum-promised? x)    not tested by anybody: whoever wrote the operation knows that it is a flonum
;;   (%quotient-overflows? a b)    the opposite of %quotient-fits?, only to say what went wrong
(define operation-checks
  (let ((t (make-table)))
    (for-each (lambda (e) (table-set! t (car e) (cdr e)))
      '((car ((pair? 1)) %car) (cdr ((pair? 1)) %cdr)
        (set-car! ((pair? 1)) %set-car!) (set-cdr! ((pair? 1)) %set-cdr!)

        (quotient ((%fixnums? 1 2) (%divisor? 2) (%quotient-fits? 1 2)) %fxquotient)
        (remainder ((%fixnums? 1 2) (%divisor? 2)) %fxremainder)
        (bitwise-and ((%fixnums? 1 2)) %fxand) (bitwise-or ((%fixnums? 1 2)) %fxor) (bitwise-xor ((%fixnums? 1 2)) %fxxor)
        (shift-left ((%fixnums? 1 2) (%shift-count? 2)) %shift-left) (shift-right ((%fixnums? 1 2) (%shift-count? 2)) %shift-right)
        (wrap+ ((%fixnums? 1 2)) %wrap+) (wrap- ((%fixnums? 1 2)) %wrap-) (wrap* ((%fixnums? 1 2)) %wrap*)

        (fixnum->flonum ((fixnum? 1)) %fixnum->flonum) (flonum->fixnum ((flonum? 1) (%fits-fixnum? 1)))
        (flsqrt ((flonum? 1)) %flsqrt) (flfloor ((flonum? 1)) %flfloor) (%need-flonum ((flonum? 1)))
        (flonum-high ((flonum? 1))) (flonum-low ((flonum? 1))) (make-flonum ((%fixnums? 1 2) (%half? 1) (%half? 2)))

        (char->integer ((char? 1))) (integer->char ((fixnum? 1) (%code-point? 1)))
        (string-length ((string? 1)) %string-length)
        (byte-ref ((string? 1) (%index-of? 2 1)) %byte-ref %byte) (%byte-ref ((%index-in? 2 1)))
        (byte-set! ((string? 1) (%index-of? 2 1) (%byte? 3)) %byte-set!) (%byte-set! ((%index-in? 2 1) (%small? 3)))

        (vector-length ((vector? 1)) %vector-length)
        (vector-ref ((vector? 1) (%index-of? 2 1)) %vector-ref %element) (%vector-ref ((%index-in? 2 1)))
        (vector-set! ((vector? 1) (%index-of? 2 1)) %vector-set! %set-element!) (%vector-set! ((%index-in? 2 1)))
        (f64vector-length ((f64vector? 1)) %f64vector-length)
        (f64vector-ref ((f64vector? 1) (%index-of? 2 1)) %f64vector-ref %f64-element) (%f64vector-ref ((%index-in? 2 1)))
        (f64vector-set! ((f64vector? 1) (%index-of? 2 1) (flonum? 3)))
        (%f64vector-store! ((f64vector? 1) (%index-of? 2 1) (%flonum-promised? 3)) %f64vector-set! %set-f64-element!) (%f64vector-set! ((%index-in? 2 1)))

        (symbol-value ((symbol? 1) (%bound? 1))) (set-symbol-value! ((symbol? 1))) (symbol-bound? ((symbol? 1)))
        (symbol-name ((symbol? 1))) (symbol-hash ((symbol? 1)))))
    t))
(define (operation-check op) (let ((e (table-ref operation-checks op #f))) (if e (car e) '())))    ; its tests

;; The tests of (op a ...): ((name a ...) ...). For example, for (vector-ref v i): ((vector? v) (%index-of? i v)).
(define (tests-of op args)
  (define (operand i) (if (= i 1) (car args) (list-ref args (- i 1))))
  (let loop ((l (operation-check op)))
    (cond ((null? l) '())
          ((eq? (car (car l)) '%flonum-promised?) (loop (cdr l)))
          (else (cons (cons (car (car l)) (map operand (cdr (car l)))) (loop (cdr l)))))))
;; The same as an operation of its own, to be done before s: (%check (test ...) blame a b), see src/settle.scm; or #f, there is nothing to test.
(define (check-of s)
  (and (pair? s) (table-has? operation-checks (car s))
       (let ((tests (tests-of (car s) (cdr s))))
         (and (pair? tests) (list '%check tests (blame-for (car s) (cdr s)) (cadr s) (and (pair? (cddr s)) (caddr s)))))))
;; And s without its tests: another operation that makes none, if there is one.
(define (without-tests s) (if (pair? s) (let ((op (untested-operation (car s)))) (if (eq? op (car s)) s (cons op (cdr s)))) s))
(define (untested-operation op)
  (let ((e (table-ref operation-checks op #f)))
    (if (and e (pair? (cdr e)) (null? (operation-check (last e)))) (last e) op)))
;; In a back end's table, an operation whose tests are made elsewhere needs no line of its own if one of the others has it.
(define (share-lines! t)
  (for-each (lambda (op)
              (define other (and (not (table-has? t op)) (find (lambda (o) (table-has? t o)) (cdr (table-ref operation-checks op #f)))))
              (if other (table-set! t op (table-ref t other #f))))
            (table-keys operation-checks)))
;; What the program knows op as: a name, or (test name-if-true name-if-false), if there are two ways to fail.
(define (blame-for op args)
  (case op
    ((%vector-ref) 'vector-ref) ((%byte-ref) 'byte-ref) ((%vector-set!) 'vector-set!) ((%byte-set!) 'byte-set!)
    ((%f64vector-ref) 'f64vector-ref) ((%f64vector-store! %f64vector-set!) 'f64vector-set!)
    ((quotient-of-numbers) (list (cons '%quotient-overflows? args) 'overflow '/))
    ((quotient) (list (cons '%quotient-overflows? args) 'overflow 'quotient))
    ((symbol-value) (list (cons 'symbol? args) 'unbound 'symbol-value))
    (else op)))

;; For src/improve.scm: (types variant ...) for the operations whose tests prove a type. The types that operands must have, so that the first variant will
;; do: `any', one of those above, divisor (a fixnum greater than 0), or count (one from 0 to 60).
(define checked-operations
  (let ((t (make-table)))
    (define (type-shown test position)     ; or #f: it says nothing about this operand
      (let ((op (car test)) (here? (memv position (cdr test))))
        (cond ((not here?) #f)
              ((assq op type-tests) => cdr)
              (else (case op
                      ((%fixnums? %byte?) 'fix) ((%divisor?) 'divisor) ((%shift-count?) 'count) ((%flonum-promised?) 'flo)
                      ((%index-of?) (if (= position (cadr test)) 'fix #f))
                      (else #f))))))
    (define (type-of-operand tests position)     ; the last word is the most exact
      (fold-left (lambda (type test) (or (type-shown test position) type)) 'any tests))
    (for-each (lambda (e)
                (let ((types (map (lambda (i) (type-of-operand (cadr e) (+ i 1))) (iota (primitive-args (primitive (car e)))))))
                  (if (any (lambda (type) (not (eq? type 'any))) types) (table-set! t (car e) (cons types (cddr e))))))
              (table->list operation-checks))
    t))
