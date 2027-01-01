;; What a program says about its own code: (declare ...), as in Gambit (Marc Feeley), docs/HINTS.md.
;;
;; A declaration holds in the body in which it stands, or for all that follows it at top level. So the front ends,
;; src/expand.scm for the core and src/r7rs.scm for R7RS, keep in `declared' what holds where they are, and here is what they
;; make of a call of an operation there: no pass after them knows of declarations. What they make is
;;
;;   - other operations, those of prims.scm that do not check their operands
;;   - (prim %promised-flonum e): e is a flonum
;;   - a promise: (if test e (call (global %trap) broken-promise who '#f)). The passes learn from the test, as from every test.
;;     When all is done, and src/ir-check.scm has seen how each raw double is justified, `believe' drops it.
;;   - (begin (prim %unchecked) e): e is a call of a procedure, or a global variable that has a value
;;   - (begin (prim %inlining 'n) body): in place of the body of a lambda. See `inlining-of'.
;;   - (begin (prim %uninterrupted) body): in place of the body of a lambda under (declare (not interrupts-enabled)). The back ends
;;     make its tests, and those of what they write for it, so that no other thread gets in: see QUIET_SPACE_FOR in runtime/c/vm.h.

(define-record declarations
  safe?
  kinds                                  ; ((fixnum or flonum or generic . operations or #t for all) ...), latest first
  inline?
  limit                                  ; of (inlining-limit n), or #f
  quiet?                                 ; (not interrupts-enabled)
  any-order)                             ; may sums and products of flonums be computed in any order? A list of + and *
(define nothing-declared (make-declarations #t '() #t #f #f '()))
(define declared nothing-declared)       ; here

;; Is each test to be made in spite of all declarations? So it is in the REPL, in the debugger, in what `eval' gets, in what macros
;; run while they expand; and with the option --safe, to find promises that are not true. The compiler says no: src/driver.scm.
(define always-safe? #t)
(define (unsafe?) (and (not always-safe?) (not (declarations-safe? declared))))

;; The value of (thunk), with these declarations; #f: none.
(define (with-declarations d thunk)
  (let ((outside declared))
    (set! declared (or d nothing-declared))
    (let ((result (thunk)))
      (set! declared outside)
      result)))

;; Those of Gambit that we accept, with (not ...) or operands or without. They hold here anyway, or ask for something that we decide.
(define declarations-without-effect
  '(ieee-scheme r4rs-scheme r5rs-scheme gambit-scheme block separate core inline-primitives allocation-limit
    lambda-lift constant-fold standard-bindings extended-bindings run-time-bindings poll-on-return
    debug debug-location debug-source debug-environments proper-tail-calls generative-lambda
    optimize-dead-local-variables optimize-dead-definitions))
(define generic-declarations             ; they only say which numbers are usual
  '(generic mostly-generic mostly-fixnum mostly-fixnum-flonum mostly-fixnum-iflonum mostly-flonum mostly-iflonum
    mostly-flonum-fixnum mostly-iflonum-fixnum))

;; (declare d ...): from here on. unknown: called with what we do not know.
(define (declare! l unknown)
  (define (change! d)
    (define safe? (declarations-safe? declared))
    (define kinds (declarations-kinds declared))
    (define inline? (declarations-inline? declared))
    (define limit (declarations-limit declared))
    (define quiet? (declarations-quiet? declared))
    (define any-order (declarations-any-order declared))
    (define (numbers! kind operations) (set! kinds (cons (cons kind (if (null? operations) #t operations)) kinds)))
    (match d
      (('safe) (set! safe? #t))
      (('not 'safe) (set! safe? #f))
      (('inline) (set! inline? #t))
      (('not 'inline) (set! inline? #f))
      (('interrupts-enabled) (set! quiet? #f))
      (('not 'interrupts-enabled) (set! quiet? #t))
      (('any-order) (set! any-order '(+ *)))
      (('any-order . (? list? l)) (if (every (lambda (op) (memq op '(+ *))) l) (set! any-order l) (unknown d)))
      (('not 'any-order) (set! any-order '()))
      (('inlining-limit (? fixnum? n)) (if (< n 0) (unknown d) (set! limit n)))
      (((? symbol? name) . (? list? rest))
       (cond ((and (memq name '(fixnum flonum)) (every symbol? rest)) (numbers! name rest))
             ((and (memq name generic-declarations) (every symbol? rest)) (numbers! 'generic rest))
             ((memq name declarations-without-effect))
             ((and (eq? name 'not) (= (length rest) 1) (memq (car rest) declarations-without-effect)))
             (else (unknown d))))
      (_ (unknown d)))
    (set! declared (make-declarations safe? kinds inline? limit quiet? any-order)))
  (for-each change! l))
(define (warn-of-declaration d) (void))  ; see src/compile.scm

;; ---- Operations --------------------------------------------------------------------------------

;; Which numbers does this operation get here?
(define (declared-kind name)
  (let ((entry (find (lambda (k) (or (eq? (cdr k) #t) (memq name (cdr k)))) (declarations-kinds declared))))
    (if entry (car entry) 'generic)))

;; The code for a call of the standard procedure `name' with these arguments, expanded, if that is not what it is anywhere
;; else; or #f. compute: (compute name argument ...) calls such a procedure without looking at declarations.
(define (declared-operation name args compute)
  (if (eq? declared nothing-declared) #f
      (or (in-any-order name args compute)
          (case (declared-kind name)
            ((fixnum) (fixnum-operation name args))
            ((flonum) (flonum-operation name args compute))
            (else #f))
          (and (unsafe?) (unchecked-operation name args)))))

;; (+ a b c), as (+ (+ a b) c), where each sum has the mark that it may be regrouped with others: for loops, see src/counted.scm.
(define (in-any-order name args compute)
  (define here declared)
  (define (binary a b)
    (%prim '%any-order
      (with-declarations (make-declarations (declarations-safe? here) (declarations-kinds here) (declarations-inline? here) (declarations-limit here) (declarations-quiet? here) (declarations-any-order here))
        (lambda () (or (declared-operation name (list a b) compute) (compute name a b) (%prim name a b))))))
  (and (memq (if (eq? name '-) '+ name) (declarations-any-order declared)) (>= (length args) 2) (from-left binary args)))

(define (%prim . l) (cons 'prim l))
(define (of-constant? test x) (and (constant? x) (test (cadr x))))
(define (failure text a b) (list 'call '(global %trap) (list 'quote text) a (or b ''#f)))
(define (all-of tests) (if (null? (cdr tests)) (car tests) (list 'if (car tests) (all-of (cdr tests)) ''#f)))

;; (+ a b c) from the left; and (< a b c), if all atoms have been computed.
(define (from-left binary atoms) (fold-left binary (binary (car atoms) (cadr atoms)) (cddr atoms)))
(define (each-pair binary atoms)
  (let ((test (binary (car atoms) (cadr atoms)))) (if (null? (cddr atoms)) test (list 'if test (each-pair binary (cdr atoms)) ''#f))))

;; ---- Fixnums

;; Without tests this is the arithmetic of the machine, which wraps around; and to divide by 0 stops the program.
(define fixnum-arithmetic '((+ %sum-fits? %wrap+) (- %difference-fits? %wrap-) (* %product-fits? %wrap*)))
(define fixnum-comparisons '((= . %fx=) (< . %fx<) (> . %fx>) (<= . %fx<=) (>= . %fx>=)))
(define (fixnum-operation name args)
  (define n (length args))
  (define (checked name atoms e)         ; e, if they are fixnums
    (let ((unknown (remove (lambda (a) (of-constant? fixnum? a)) atoms)))
      (if (or (unsafe?) (null? unknown)) e
          (list 'if (all-of (map (lambda (a) (%prim 'fixnum? a)) unknown)) e
                (if (null? (cdr atoms)) (failure (string-append (symbol->string name) ": not a fixnum:") (car atoms) #f)
                    (failure (string-append (symbol->string name) ": not both fixnums:") (car atoms) (cadr atoms)))))))
  (define (compute name)
    (let ((e (assq name fixnum-arithmetic)))
      (lambda (a b)
        (if (unsafe?) (%prim (caddr e) a b)
            (with-atoms (list a b)
              (lambda (a b) (list 'if (%prim (cadr e) a b) (%prim (caddr e) a b)
                                  (failure (string-append (symbol->string name) ": not both fixnums, or the result is none:") a b))))))))
  (define (compare name) (lambda (a b) (checked name (list a b) (%prim (cdr (assq name fixnum-comparisons)) a b))))
  (define (divide rounds-down? f)        ; f: of the operands, the quotient and the remainder, which it may use several times
    (lambda (a b)
      (define (quotient a b) (if (unsafe?) (%prim '%fxquotient a b) (%prim 'quotient a b)))
      (define (remainder a b) (if (unsafe?) (%prim '%fxremainder a b) (%prim 'remainder a b)))
      (if (not rounds-down?) (f quotient remainder a b)
          (with-atoms (list (remainder a b))
            (lambda (r)                  ; is it to be corrected? If its sign is not that of b
              (f quotient
                 (if (of-constant? (lambda (b) (and (fixnum? b) (> b 0))) b) (%prim '%fx< r ''0)
                     (list 'if (%prim '%fx= r ''0) ''#f (%prim '%fx< (%prim '%fxxor r b) ''0)))
                 a b r))))))
  (define (two f) (and (= n 2) (with-atoms args f)))
  (define (one f) (and (= n 1) (with-atoms args (lambda (a) (checked name (list a) (f a))))))
  (define (parity k) (one (lambda (a) (%prim '%fx= (%prim '%fxand a ''1) k))))
  (define (choose test) (and (>= n 1) (with-atoms args (lambda atoms
                          (fold-left (lambda (x y) (with-atoms (list x) (lambda (x) (checked name (list x y) (list 'if (%prim test x y) x y))))) (car atoms) (cdr atoms))))))
  (case name
    ((+ *) (if (= n 0) #f (if (= n 1) (one (lambda (a) a)) (from-left (compute name) args))))
    ((-) (if (= n 0) #f (if (= n 1) ((compute '-) ''0 (car args)) (from-left (compute '-) args))))
    ((= < > <= >=) (and (> n 1) (with-atoms args (lambda atoms (each-pair (compare name) atoms)))))
    ((quotient truncate-quotient) (two (divide #f (lambda (q r a b) (q a b)))))
    ((remainder truncate-remainder) (two (divide #f (lambda (q r a b) (r a b)))))
    ((modulo floor-remainder) (two (divide #t (lambda (q wrong? a b r) (list 'if wrong? (%prim '%wrap+ r b) r)))))
    ((floor-quotient) (two (divide #t (lambda (q wrong? a b r) (list 'if wrong? (%prim '%wrap- (q a b) ''1) (q a b))))))
    ((zero?) (one (lambda (a) (%prim '%fx= a ''0))))
    ((positive?) (one (lambda (a) (%prim '%fx> a ''0))))
    ((negative?) (one (lambda (a) (%prim '%fx< a ''0))))
    ((even?) (parity ''0))
    ((odd?) (parity ''1))
    ((square) (and (= n 1) (with-atoms args (lambda (a) ((compute '*) a a)))))
    ((abs) (one (lambda (a) (list 'if (%prim '%fx< a ''0) ((compute '-) ''0 a) a))))
    ((min) (choose '%fx<))
    ((max) (choose '%fx>))
    ((bitwise-and) (and (= n 2) (unsafe?) (apply %prim '%fxand args)))
    ((bitwise-or) (and (= n 2) (unsafe?) (apply %prim '%fxor args)))
    ((bitwise-xor) (and (= n 2) (unsafe?) (apply %prim '%fxxor args)))
    (else #f)))

;; ---- Flonums

;; An exact constant is converted, as the generic operation would do it: (+ x 1).
(define flonum-arithmetic '((+ . %fl+) (- . %fl-) (* . %fl*) (/ . %fl/) (= . %fl=) (< . %fl<) (> . %fl>) (<= . %fl<=) (>= . %fl>=)))
(define flonum-functions '(exp log sin cos tan asin acos atan expt round))
(define (flonum-operation name args compute)
  (define n (length args))
  (define (is-flonum? e)                 ; as its form shows
    (or (of-constant? flonum? e) (and (pair? e) (eq? (car e) 'prim) (primitive (cadr e)) (eq? (primitive-result (primitive (cadr e))) 'flo))))
  (define (as-flonum e)
    (cond ((of-constant? fixnum? e) (list 'quote (+ 0.0 (cadr e))))
          ((or (is-flonum? e) (not (unsafe?))) e)
          (else (%prim '%promised-flonum e))))
  (define (checked name l e)             ; e, if these atoms are flonums
    (let ((unknown (remove is-flonum? l)))
      (if (or (unsafe?) (null? unknown)) e
          (list 'if (all-of (map (lambda (a) (%prim 'flonum? a)) unknown)) e
                (if (null? (cdr l)) (failure (string-append (symbol->string name) ": not a flonum:") (car l) #f)
                    (failure (string-append (symbol->string name) ": not both flonums:") (car l) (cadr l)))))))
  (define (operate op name)              ; two operands
    (lambda (a b)
      (if (unsafe?) (%prim op a b)
          (with-atoms (list a b) (lambda (a b) (checked name (list a b) (%prim op a b)))))))
  (define operands (map as-flonum args))
  (define (one f) (and (= n 1) (with-atoms operands (lambda (a) (checked name (list a) (f a))))))
  (define (compared op) (one (lambda (a) (%prim op a ''0.0))))
  (define (negative a) (%prim '%fl* ''-1.0 a))
  (define (floor a) (if (unsafe?) (%prim '%flfloor a) (%prim 'flfloor a)))
  (define (ceiling a) (negative (floor (negative a))))
  (define (choose test) (and (>= n 1) (with-atoms operands (lambda atoms
                          (fold-left (lambda (x y) (with-atoms (list x) (lambda (x) (checked name (list x y) (list 'if (%prim test x y) x y))))) (car atoms) (cdr atoms))))))
  (case name
    ((+ *) (if (= n 0) #f (if (= n 1) (one (lambda (a) a)) (from-left (operate (cdr (assq name flonum-arithmetic)) name) operands))))
    ((-) (if (= n 0) #f (if (= n 1) (one negative) (from-left (operate '%fl- name) operands))))
    ((/) (if (= n 0) #f (if (= n 1) ((operate '%fl/ name) ''1.0 (car operands)) (from-left (operate '%fl/ name) operands))))
    ((= < > <= >=) (and (> n 1) (with-atoms operands (lambda atoms (each-pair (operate (cdr (assq name flonum-arithmetic)) name) atoms)))))
    ((zero?) (compared '%fl=))
    ((positive?) (compared '%fl>))
    ((negative?) (compared '%fl<))
    ((square) (one (lambda (a) (%prim '%fl* a a))))
    ((abs magnitude) (one (lambda (a) (list 'if (%prim '%fl<= a ''0.0) (%prim '%fl- ''0.0 a) a))))    ; 0. for -0., too
    ((sqrt) (one (lambda (a) (if (unsafe?) (%prim '%flsqrt a) (%prim 'flsqrt a)))))      ; nan for negative ones
    ((floor) (one floor))
    ((ceiling) (one ceiling))
    ((truncate) (one (lambda (a) (list 'if (%prim '%fl< a ''0.0) (ceiling a) (floor a)))))
    ((min) (choose '%fl<))
    ((max) (choose '%fl>))
    (else
     (and (memq name (append '(inexact exact->inexact) flonum-functions))     ; the first two take any number
          (let ((e (apply compute name (if (memq name flonum-functions) operands args))))
            (cond ((not e) #f)
                  ((unsafe?) (%prim '%promised-flonum e))
                  (else (with-atoms (list e) (lambda (x) (list 'if (%prim 'flonum? x) x (failure (string-append (symbol->string name) ": the result is no flonum:") x #f)))))))))))

;; ---- Data

;; Without any test: neither the types of the operands nor the index.
(define unchecked-operations
  '((car . %car) (cdr . %cdr) (set-car! . %set-car!) (set-cdr! . %set-cdr!)
    (vector-ref . %element) (vector-set! . %set-element!) (vector-length . %vector-length)
    (byte-ref . %byte) (byte-set! . %set-byte!)
    (bytevector-u8-ref . %byte) (bytevector-u8-set! . %set-byte!) (bytevector-length . %string-length)
    (f64vector-ref . %f64-element) (f64vector-length . %f64vector-length)
    (char->integer . %char->integer) (integer->char . %integer->char)
    (wrap+ . %wrap+) (wrap- . %wrap-) (wrap* . %wrap*) (shift-left . %shift-left) (shift-right . %shift-right)
    (fixnum->flonum . %fixnum->flonum)))
(define characters-compared '((char=? . %fx=) (char<? . %fx<) (char>? . %fx>) (char<=? . %fx<=) (char>=? . %fx>=)))
(define (unchecked-operation name args)
  (define n (length args))
  (define (fits? op) (= n (primitive-args (primitive op))))
  (cond ((assq name unchecked-operations) => (lambda (e) (and (fits? (cdr e)) (cons 'prim (cons (cdr e) args)))))
        ((assq name characters-compared) =>
         (lambda (e) (and (= n 2) (%prim (cdr e) (%prim '%char->integer (car args)) (%prim '%char->integer (cadr args))))))
        ((memq name '(flsqrt flfloor))
         (and (= n 1) (%prim (if (eq? name 'flsqrt) '%flsqrt '%flfloor) (%prim '%promised-flonum (car args)))))
        ((eq? name 'f64vector-set!)
         (and (= n 3) (%prim '%set-f64-element! (car args) (cadr args) (%prim '%promised-flonum (caddr args)))))
        ((and (= n 1) (steps-of name)) =>
         (lambda (steps) (fold-right (lambda (step x) (%prim (if (eqv? step #\a) '%car '%cdr) x)) (car args) steps)))
        (else #f)))
(define (steps-of name)                  ; caddr: (#\a #\d #\d), or #f
  (let* ((s (symbol->string name)) (n (string-length s)))
    (and (<= 4 n 6) (char=? (string-ref s 0) #\c) (char=? (string-ref s (- n 1)) #\r)
         (let ((l (map (lambda (i) (string-ref s i)) (iota (- n 2) 1)))) (and (every (lambda (c) (or (char=? c #\a) (char=? c #\d))) l) l)))))

;; In the core language it is an error if the sum of two fixnums is none; so without tests it does not happen. (In R7RS it is a larger number.)
(define core-operations
  '((+ . %any+) (- . %any-) (* . %any*) (quotient . %fxquotient) (remainder . %fxremainder)
    (bitwise-and . %fxand) (bitwise-or . %fxor) (bitwise-xor . %fxxor)))
(define (core-operation name)
  (let ((e (and (unsafe?) (not %exact-syntax?) (assq name core-operations)))) (if e (cdr e) name)))

;; ---- Promises

;; (if test then (%trap ...)), in the program or made by the forms for records: in code without tests, that is a promise.
(define (declared-if test then else)
  (match else
    (('call ('global '%trap) a b c)
     (list 'if test then (if (unsafe?) (list 'call '(global %trap) broken-promise (or (find constant? (list b a c)) ''#f) ''#f) else)))
    (_ (list 'if test then else))))
(define broken-promise ''"a promise was not kept:")         ; only seen where all tests are made

(define promising? #f)                   ; are we in a test that will not be made? Then nobody asks what is wrong if it fails
(define (test-of-promise thunk)
  (let ((outside promising?))
    (set! promising? (unsafe?))
    (let ((test (thunk))) (set! promising? outside) test)))

;; (assume e ... ["message" irritant ...]), from SRFI 145 (Marc Nieper-Wisskirchen), where it takes one e. l: ((e . e expanded) ...)
(define (assumption written test message irritants)
  (declared-if test void-constant
    (list 'call '(global %trap) (list 'quote (if message (string-append "assume: " message ":") "assume: this is not true:")) (list 'quote written)
          (if (null? irritants) ''#f (fold-right (lambda (a l) (%prim 'cons a l)) ''() irritants)))))
;; (the p e): the value of e, of which p is true. The form is that of Common Lisp, which has types there.
(define (value-that p-written test x)
  (declared-if test x (list 'call '(global %trap) (list 'quote "the: the value is not as promised:") (list 'quote p-written) x)))

;; ---- Marks

;; For the code that calls what may be no procedure, or uses a variable that may be unbound.
(define (without-test e) (if (unsafe?) (list 'begin '(prim %unchecked) e) e))
(define (unchecked? x) (and (pair? x) (eq? (car x) 'begin) (equal? (cadr x) '(prim %unchecked))))
(define (without-unchecked x) (if (unchecked? x) (caddr x) x))

;; How much of a procedure that is written here may take the place of a call, in percent of the usual; or #f, as usual.
;; Gambit's usual limit is 370.
;; Is the body just expanded under (not interrupts-enabled)? A declaration in the body counts, so it is asked there, at its end.
(define quiet-body-expanded? #f)
(define (note-quiet body)
  (set! quiet-body-expanded? (declarations-quiet? declared))
  body)
(define (inlining-here)                  ; what is quiet stays a procedure of its own: in another one it would not be
  (cond ((or (not (declarations-inline? declared)) quiet-body-expanded?) 0)
        ((declarations-limit declared) => (lambda (n) (quotient (* 100 n) 370)))
        (else #f)))
(define (with-inlining body)
  (let ((body (if quiet-body-expanded? (list 'begin '(prim %uninterrupted) body) body))
        (n (inlining-here)))
    (if n (list 'begin (list 'prim '%inlining (list 'quote n)) body) body)))
(define (inlining? x) (and (pair? x) (eq? (car x) 'begin) (pair? (cadr x)) (eq? (car (cadr x)) 'prim) (eq? (cadr (cadr x)) '%inlining)))
