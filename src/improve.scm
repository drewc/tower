;; Improving the IR, one procedure at a time. Three passes:
;;
;;   clean       inline join points used once, unroll loops that never loop,
;;               do the first iteration of some loops separately
;;   specialize-types  infer types along every path, drop checks that cannot fail. What comes from elsewhere, as parameters
;;               and fields of records do, has a type if the whole program has been looked at: places.scm
;;   sweep       drop operations whose result is not used

;; ---- 1. Clean ----------------------------------------------------------------------------

;; (var-type v) is the atom replacing v, if any.
(define (resolve a) (if (record? a) (or (var-type a) a) a))
(define (forget! v) (set-var-type! v #f))

;; Clean can also make a copy, in which every variable and label is a new one.
(define copying? #f)
(define (binding v)                      ; the variable to bind in the output instead of v
  (cond ((not v) v)
        (copying? (set-var-type! v (copy-var v)) (var-type v))
        (else (forget! v) v)))

(define (map-atoms f s)
  (cond ((record? s) (f s))
        (else
         (case (car s)
           ((quote proc free self global %global) s)
           ((set-global! closure) (cons (car s) (cons (cadr s) (map f (cddr s)))))
           ((closure-set!) (list 'closure-set! (f (cadr s)) (caddr s) (f (cadddr s))))
           ((known) (cons 'known (cons (cadr s) (map f (cddr s)))))
           (else (cons (car s) (map f (cdr s))))))))

;; (label-info l) is #f, or the label replacing l, or (params after depth) if
;; gotos are to be replaced by the code they lead to. That is not done from
;; inside a loop: a loop should not contain what comes after it.
(define loop-depth 0)

(define (clean t)
  (case (car t)
    ((let) (let* ((s (map-atoms resolve (caddr t))) (v (binding (cadr t)))) (node4 'let v s (clean (cadddr t)) (cddddr t))))
    ((do) (node3 'do (map-atoms resolve (cadr t)) (clean (caddr t)) (cdddr t)))
    ((call)
     (let* ((f (map-atoms resolve (caddr t))) (args (map resolve (cadddr t))) (v (binding (cadr t))))
       (node5 'call v f args (clean (list-ref t 4)) (cdr (cddddr t)))))
    ((tail) (node3 'tail (map-atoms resolve (cadr t)) (map resolve (caddr t)) (cdddr t)))
    ((return tail-apply return-to) (cons (car t) (map resolve (cdr t))))
    ((if) (let* ((s (map-atoms resolve (cadr t))) (a (clean (caddr t)))) (node4 'if s a (clean (cadddr t)) (cddddr t))))
    ((join)
     (match t
       ((_ j params after body)
        (set-label-info! j (cond ((or (<= (label-uses j) 1) (trivial? after)) (list params after loop-depth))
                                 (copying? (copy-label j))
                                 (else #f)))
        (let ((body (clean body)) (info (label-info j)))
          (if (pair? info) body
              (let ((params (map binding params)))
                (list 'join (or info j) params (clean after) body)))))))
    ((loop)
     (match t
       ((_ l params inits body)
        (let ((inits (map resolve inits)))
          (cond ((= (label-uses l) 0) (for-each set-var-type! params inits) (clean body))
                ((and (not copying?) (worth-peeling? params body)) (peel l params inits body))
                (else (clean-loop l params inits body)))))))
    ((goto)
     (let ((info (label-info (cadr t))) (args (map resolve (cddr t))))
       (cond ((label? info) (cons 'goto (cons info args)))
             ((and info (or (= (caddr info) loop-depth) (trivial? (cadr info))))
              (for-each set-var-type! (car info) args)
              (clean (cadr info)))
             (else (set-label-info! (cadr t) #f)
                   (cons 'goto (cons (cadr t) args))))))))

(define (clean-loop l params inits body)
  (set-label-info! l (and copying? (copy-label l)))
  (set! loop-depth (+ loop-depth 1))
  (let* ((params (map binding params)) (body (clean body)))
    (set! loop-depth (- loop-depth 1))
    (list 'loop (or (label-info l) l) params inits body)))

;; Do the first iteration separately, then loop: what it learned about the
;; types of variables needs no checking in the others.
(define (peel l params inits body)
  (let ((again (copy-label l)) (next (map copy-var params)))
    (for-each set-var-type! params inits)
    (set-label-info! l again)
    (set! copying? #t)
    (set! loop-depth (+ loop-depth 1))
    (let ((first (clean body)))
      (set! copying? #f)
      (set! loop-depth (- loop-depth 1))
      (list 'join again next (clean-loop l params next body) first))))

;; Their second operand is an index for the first.
(define indexing-operations '(vector-ref vector-set! byte-ref byte-set! f64vector-ref f64vector-set! %f64vector-store!))
;; These take a flonum as a double: their third operand.
(define flonum-stores '(%record-set-flonum! %f64vector-store! %f64vector-set! %set-f64-element!))

;; Is this a small innermost loop, without calls, that indexes a vector or
;; string which is always the same?
(define peel-limit 150)
(define (worth-peeling? params body)
  (let ((size 0) (bound params) (found #f))
    (define (see! s)
      (set! size (+ size 1))
      (if (and (pair? s) (memq (car s) indexing-operations) (not (memq (cadr s) bound)))
          (set! found #t)))
    (and (let walk ((t body))
           (case (car t)
             ((let) (see! (caddr t)) (set! bound (cons (cadr t) bound)) (walk (cadddr t)))
             ((do) (see! (cadr t)) (walk (caddr t)))
             ((if) (and (walk (caddr t)) (walk (cadddr t))))
             ((join) (set! bound (append (caddr t) bound)) (and (walk (cadddr t)) (walk (list-ref t 4))))
             ((loop call) #f)
             (else #t)))
         found (<= size peel-limit))))

;; Cheaper to repeat than to jump to.
(define (trivial? t)
  (case (car t)
    ((return) #t)
    ((goto) (let ((info (label-info (cadr t)))) (or (not (pair? info)) (trivial? (cadr info)))))
    (else #f)))

;; ---- 2. Specialize -------------------------------------------------------------------------

;; What is known about variables, and how: facts.scm.

;; Operations that check their operands, the types they need, and the variants without tests: `checked-operations' in checks.scm.

;; Those that never check: whoever wrote them, the library or a program after (declare (not safe)), knows that the operands have
;; these types and that the index is good. From here on, so do we.
(define trusting-operations
  (let ((t (make-table)))
    (for-each (lambda (e) (table-set! t (car e) (cdr e)))
      '((%car pair) (%cdr pair) (%set-car! pair any) (%set-cdr! pair any)
        (%element vector index) (%set-element! vector index any) (%vector-length vector)
        (%byte string index) (%set-byte! string index fix) (%string-length string)
        (%f64-element doubles index) (%set-f64-element! doubles index any) (%f64vector-length doubles)
        (%char->integer char) (%integer->char fix) (%fixnum->flonum fix)
        (%wrap+ fix fix) (%wrap- fix fix) (%wrap* fix fix)
        (%fx= fix fix) (%fx< fix fix) (%fx> fix fix) (%fx<= fix fix) (%fx>= fix fix)))
    t))
(define (learn-from-trust! s types)
  (for-each (lambda (a type)
              (learn! a (if (eq? type 'index) 'fix type))
              (if (eq? type 'index) (learn-index! a (cadr s))))
            (cdr s) types))
(define (learn-index! i v)
  (let ((n (and (record? v) (length-variable v))))
    (narrow! i 0 (- greatest-length 1) '() '())
    (if n (learn-less! i n))))

;; (generic operation, for fixnums, for flonums, and for fixnums if the result is one)
(define arithmetic-variants
  '((+ %fx+ %fl+ %wrap+) (- %fx- %fl- %wrap-) (* %fx* %fl* %wrap*) (%negate %fxnegate %fl* %wrap*) (/ #f %fl/)
    (= %fx= %fl=) (< %fx< %fl<) (> %fx> %fl>) (<= %fx<= %fl<=) (>= %fx>= %fl>=)))

;; Of the core language after (declare (not safe)), see core-operations in declare.scm: (operation, as above, for fixnums).
(define any-operations
  '((%any+ + %wrap+) (%any- - %wrap-) (%any* * %wrap*)))
(define (specialize-any s e result!)
  (if (every (lambda (a) (eq? (type-of a) 'fix)) (cdr s))
      (result! (range-of-result (cadr e) (cadr s) (caddr s)) (cons (caddr e) (cdr s)))
      (specialize-op (cons (cadr e) (cdr s)))))

;; These tell that both operands are fixnums, and that the result of an operation is one, too. If we know
;; the first, there is a variant that asks only for the second.
(define fixnum-tests
  '((%sum-fits? %fx-sum-fits? +) (%difference-fits? %fx-difference-fits? -) (%product-fits? %fx-product-fits? *)))
(define (fixnum-test op) (any (lambda (e) (and (memq op e) e)) fixnum-tests))
;; The last such test that has succeeded, as #(operation a b): in place of the type of a variable, as this makes
;; sure that it is forgotten where it must be.
(define fitting (new-var 'fitting))
(define (known-to-fit? op a b)
  (or (result-fits? op a b)
      (let ((f (var-type fitting)))      ; as a vector: a list would be a range
        (and (vector? f) (eq? (vector-ref f 0) op) (same-atom? (vector-ref f 1) a) (same-atom? (vector-ref f 2) b)))))
(define (same-atom? a b) (or (eq? a b) (and (pair? a) (pair? b) (equal? a b))))

;; Is atom a known to be what is wanted? A `count` is a number of bits to shift by, and a `divisor` is not 0 or -1.
(define (proves? a wanted)
  (case wanted
    ((count) (and (pair? a) (eq? (car a) 'quote) (fixnum? (cadr a)) (<= 0 (cadr a) 60)))
    ((divisor) (at-least? a 1))
    (else (type-fits? (type-of a) wanted))))

;; Returns the improved operation, learns what its success implies, and leaves
;; the type of its result here:
(define result-type 'any)

(define (specialize-op s)
  (define (result! type s) (set! result-type type) s)
  (if (atom? s) (result! (fact-of s) s)
      (let ((op (car s)))
        (if searching? (note-stores! s))
        (cond ((assq op arithmetic-variants) => (lambda (v) (specialize-arithmetic s v)))
              ((assq op any-operations) => (lambda (e) (specialize-any s e result!)))
              ((and (assq op type-tests) (decided? (type-of (cadr s)) (cdr (assq op type-tests))))
               => (lambda (d) (result! 'bool (list 'quote (eq? d 'yes)))))
              ((and (assq op type-tests) (none-exists? (cdr (assq op type-tests)))) (result! 'bool ''#f))
              ((and (eq? op 'f64vector-set!) (eq? (type-of (cadddr s)) 'flo)) (specialize-op (cons '%f64vector-store! (cdr s))))
              ((table-ref checked-operations op #f) => (lambda (e) (let ((s (specialize-checked s e))) (result! (result-fact s) (easy-division s)))))
              ((fixnum-test op) => (lambda (e) (result! 'bool (specialize-fixnum-test e (cadr s) (caddr s)))))
              ((eq? op '%index?)
               (result! 'bool (if (and (at-least? (cadr s) 0) (less? (cadr s) (caddr s))) ''#t s)))
              ((eq? op '%record?)
               (let ((wanted (descriptor (caddr s))) (type (type-of (cadr s))))
                 (result! 'bool (cond ((not wanted) s) ((eq? type wanted) ''#t) ((none-exists? wanted) ''#f) (else s)))))
              ((and (eq? op '%root?) (not-negative? (caddr s) 8)) (result! 'bool ''#t))
              ((eq? op '%record) (result! (or (descriptor (cadr s)) 'record) (raw-record s)))
              ((memq op '(%record-set! %record-cas!)) (let ((s (place-in-record s))) (result! (result-fact s) s)))
              ((and (memq op '(global %global)) (global-fixed? (global-info (cadr s))))
               (let* ((v (global-variable (cadr s))) (known (fact-of v)) (stored (global-fact (cadr s))))
                 ;; That it holds a flonum must be seen for each variable (src/ir-check.scm), so what tests tell is not passed on.
                 (if (eq? known 'any) (begin (set-fact! v (if (memq stored '(any none)) 'bound stored)) (result! stored s))
                     (result! (if (memq known '(bound flo num)) stored known) (list '%global (cadr s))))))
              ((memq op '(global %global)) (result! (global-fact (cadr s)) s))
              ((memq op '(%flreal %flimag)) (set! complex-here? #t) (result! 'flo (part-of-known s)))
              ((eq? op '%flcomplex) (set! complex-here? #t) (result! 'complex s))
              ((eq? op 'free) (result! (free-fact (cadr s)) s))
              ((eq? op '%record-ref)
               (let ((new (place-in-record s)))
                 (result! (if (eq? (car new) '%record-ref) (field-fact (type-of (cadr s)) (caddr s)) 'flo) new)))
              ((eq? op 'closure) (result! (one-target (cadr s)) s))
              ((eq? op 'self) (result! (if (table-ref clause-of this-label #f) 'closure (one-target this-label)) s))
              ((eq? op '%promised-flonum) (if (eq? (type-of (cadr s)) 'flo) (result! 'flo (cadr s)) (begin (learn! (cadr s) 'flo) (result! 'flo s))))
              ((eq? op '%any-order) (let ((fact (fact-of (cadr s)))) (result! fact (if (eq? fact 'flo) s (cadr s)))))
              ((table-ref trusting-operations op #f) => (lambda (types) (learn-from-trust! s types) (specialize-trusting s)))
              (else (result! (result-fact s) (easy-division s)))))))

;; That x has just been found to be divisible by d, as after (even? x): #(x d), like `fitting'.
(define dividing (new-var 'dividing))
(define (learn-divisible! rest zero)     ; rest = zero is true
  (let ((s (and (record? rest) (equal? zero ''0) (var-value rest))))
    (if (and (pair? s) (memq (car s) '(%fxand %fxremainder)) (record? (cadr s)) (constant? (caddr s)) (fixnum? (cadr (caddr s))) (> (cadr (caddr s)) 0))
        (let ((n (cadr (caddr s))))
          (cond ((eq? (car s) '%fxremainder) (set-fact! dividing (vector (cadr s) n)))
                ((= (bitwise-and n (+ n 1)) 0) (set-fact! dividing (vector (cadr s) (+ n 1)))))))))
(define (known-divisible? x n) (let ((f (var-type dividing))) (and (vector? f) (fixnum? n) (> n 0) (eq? (vector-ref f 0) x) (= (remainder (vector-ref f 1) n) 0))))

;; A number that is not negative, divided by a power of 2; or any, if nothing is left.
(define (easy-division s)
  (define (power-of-2 a)                 ; its logarithm, or #f
    (and (constant? a) (fixnum? (cadr a)) (> (cadr a) 0) (let loop ((n (cadr a)) (k 0)) (cond ((= n 1) k) ((odd? n) #f) (else (loop (quotient n 2) (+ k 1)))))))
  (let ((k (and (memq (car s) '(%fxquotient %fxremainder)) (or (at-least? (cadr s) 0) (and (eq? (car s) '%fxquotient) (constant? (caddr s)) (known-divisible? (cadr s) (cadr (caddr s)))))
                (power-of-2 (caddr s)))))
    (cond ((not k) s)
          ((eq? (car s) '%fxremainder) (list '%fxand (cadr s) (list 'quote (- (cadr (caddr s)) 1))))
          (else (list '%shift-right (cadr s) (list 'quote k))))))

;; The answer of a comparison may be known; and the result of the others can have a range.
(define (specialize-trusting s)
  (let ((answer (if (op-flag? (car s) 'test) (compared (car s) (cadr s) (caddr s)) #f)))
    (set! result-type (if (op-flag? (car s) 'test) 'bool (result-fact s)))
    (if answer (list 'quote (eq? answer 'yes)) s)))

(define (specialize-checked s e)         ; e: from checked-operations
  (let* ((args (cdr s)) (wanted (car e)) (proven? (every-pair? proves? args wanted))
         (index? (memq (car s) indexing-operations))
         (index-proven? (and index? proven? (index-of? (cadr args) (car args)))))
    (for-each (lambda (a w) (learn! a (if (memq w '(count divisor)) 'fix w))) args wanted)
    (if index? (learn-index! (cadr args) (car args)))
    (let ((op (or (and index-proven? (pair? (cdr e)) (pair? (cddr e)) (caddr e)) (and proven? (pair? (cdr e)) (cadr e)))))
      (if op (cons op args) s))))

(define (specialize-fixnum-test e a b)   ; e: from fixnum-tests
  (let ((da (decided? (type-of a) 'fix)) (db (decided? (type-of b) 'fix)))
    (cond ((or (eq? da 'no) (eq? db 'no)) ''#f)
          ((not (and da db)) (list (car e) a b))
          ((result-fits? (caddr e) a b) ''#t)
          (else (list (cadr e) a b)))))

;; What is known of the result of s if it succeeds.
(define generic-names                    ; of operations on fixnums whose result has a range
  '((quotient . quotient) (%fxquotient . quotient) (remainder . remainder) (%fxremainder . remainder)
    (bitwise-and . bitwise-and) (%fxand . bitwise-and) (bitwise-or . bitwise-or) (%fxor . bitwise-or)
    (bitwise-xor . bitwise-xor) (%fxxor . bitwise-xor) (shift-right . shift-right) (%shift-right . shift-right)
    (shift-left . shift-left) (%shift-left . shift-left)))
(define (result-fact s)
  (let ((op (car s)) (p (primitive (car s))))
    (cond ((assq op generic-names) =>
           (lambda (e)
             (if (or (not (memq (cdr e) '(shift-left shift-right))) (proves? (caddr s) 'count))
                 (range-of-result (cdr e) (cadr s) (caddr s))
                 'fix)))
          ((assq op '((%wrap+ . +) (%wrap- . -) (%wrap* . *))) =>
           (lambda (e) (if (known-to-fit? (cdr e) (cadr s) (caddr s)) (range-of-result (cdr e) (cadr s) (caddr s)) 'fix)))
          (else
           (case op
             ((vector-length %vector-length string-length %string-length f64vector-length %f64vector-length)
              (if (record? (cadr s)) (fact-of (length-variable (cadr s))) (make-range 0 greatest-length '() '())))
             ((byte-ref %byte-ref %byte) (make-range 0 255 '() '()))
             ((char->integer %char->integer) (make-range 0 1114111 '() '()))
             (else (if p (primitive-result p) 'any)))))))

(define (every-pair? p a b) (or (null? a) (and (p (car a) (car b)) (every-pair? p (cdr a) (cdr b)))))

(define (specialize-arithmetic s v)      ; v: from arithmetic-variants
  (let* ((test? (op-flag? (car s) 'test)) (fix-op (cadr v)) (flo-op (caddr v)) (op (if (eq? (car s) '%negate) '* (car s)))
         (a (cadr s)) (b (caddr s)) (ta (type-of a)) (tb (type-of b)))
    (define (done type s) (set! result-type (cond (test? 'bool) ((and (eq? type 'num) (none-exists? 'flo)) 'fix) (else type))) s)
    (cond ((and (eq? ta 'fix) (eq? tb 'fix))
           (cond ((not fix-op) (done 'num s))
                 (test? (let ((answer (compared fix-op a b))) (done 'bool (if answer (list 'quote (eq? answer 'yes)) (list fix-op a b)))))
                 (else (done (range-of-result op a b) (list (if (result-fits? op a b) (cadddr v) fix-op) a b)))))
          ((and (eq? ta 'flo) (eq? tb 'flo)) (done 'flo (list flo-op a b)))
          ((and (eq? ta 'flo) (pair? b) (eq? tb 'fix)) (done 'flo (list flo-op a (flonum-constant b))))
          ((and (eq? tb 'flo) (pair? a) (eq? ta 'fix)) (done 'flo (list flo-op (flonum-constant a) b)))
          (else
           (let ((number (if (none-exists? 'flo) 'fix 'num))) (learn! a number) (learn! b number))
           (done (if (or (eq? ta 'flo) (eq? tb 'flo)) 'flo 'num) s)))))

;; Is this flonum a sum of squares, or a root? It may be nan or -0.0. For (%root? root a), see src/r7rs.scm.
(define (not-negative? a depth)
  (let ((s (if (record? a) (var-value a) a)))
    (and (pair? s) (> depth 0)
         (case (car s)
           ((quote) (and (flonum? (cadr s)) (>= (cadr s) 0.)))
           ((%flsqrt) #t)
           ((%fl*) (or (and (record? (cadr s)) (eq? (cadr s) (caddr s)))
                       (and (not-negative? (cadr s) (- depth 1)) (not-negative? (caddr s) (- depth 1)))))
           ((%fl+) (and (not-negative? (cadr s) (- depth 1)) (not-negative? (caddr s) (- depth 1))))
           (else #f)))))

(define (flonum-constant a) (list 'quote (+ 0.0 (cadr a))))

;; Variables defined with type flo are marked in var-info for the back ends.
;; (var-value v) is the operation that computed v, or #f if not known.
;; During this pass, var-sets is the time when we came to this definition.
(define (define-type! v type)
  (set! moment (+ moment 1))
  (if v (begin (set-var-type! v type) (set-var-sets! v moment) (set-var-info! v (eq? type 'flo)) (set-var-value! v #f))))

;; For what comes from elsewhere and is a word there, also if we know that it is a flonum.
(define (define-word! v type) (define-type! v type) (if v (set-var-info! v #f)))

;; In place of the code `rest' after something that does not return. The variables that `rest' needed are still mentioned, as the
;; backtrace of an error shows those that are alive.
(define (never-reached v rest)
  (define-word! v 'any)
  (let ((used (variables-needed rest)) (u (new-var 'unused)))
    (if (null? used) (broken-claim ''#f)
        (begin (define-word! u 'vector) (list 'let u (cons 'vector used) (broken-claim u))))))
(define (variables-needed t)             ; which t does not define itself
  (define defined '())
  (define needed '())
  (define (use! a) (if (and (record? a) (not (memq a defined)) (not (memq a needed))) (set! needed (cons a needed))) a)
  (define (define! v) (set! defined (cons v defined)))
  (let walk ((t t))
    (case (car t)
      ((let) (map-atoms use! (caddr t)) (define! (cadr t)) (walk (cadddr t)))
      ((do) (map-atoms use! (cadr t)) (walk (caddr t)))
      ((call) (map-atoms use! (caddr t)) (for-each use! (cadddr t)) (define! (cadr t)) (walk (list-ref t 4)))
      ((tail) (map-atoms use! (cadr t)) (for-each use! (caddr t)))
      ((if) (map-atoms use! (cadr t)) (walk (caddr t)) (walk (cadddr t)))
      ((join) (for-each define! (caddr t)) (walk (cadddr t)) (walk (list-ref t 4)))
      ((loop) (for-each use! (cadddr t)) (for-each define! (caddr t)) (walk (list-ref t 4)))
      ((goto) (for-each use! (cddr t)))
      (else (for-each use! (cdr t)))))
  (reverse needed))

;; To test places.scm: with TOWER_CHECK_TYPES in the environment, programs check all that it says when they run.
(define check-types? #f)
(define (broken-claim v) (list 'tail '(known %trap) (list ''%claim v ''#f)))
(define (after-claim v type rest)        ; v has just got a value which has this type, or #f: this is no claim of places.scm
  (define (check test) (list 'if test rest (broken-claim v)))
  (define (check-bound op n rest) (if n (list 'if (list op v (list 'quote n)) rest (broken-claim v)) rest))
  (cond ((not (and check-types? places? (not searching?) type v)) rest)
        ((targets? type)
         (if (not (every static-target? (targets-labels type))) (check (list 'procedure? v))
             (let ((j (new-label 'target #f)))
               (list 'join j '() rest
                     (fold-left (lambda (other label) (list 'if (list 'eq? v (list 'proc label)) (list 'goto j) other)) (broken-claim v) (targets-labels type))))))
        ((var? type)
         (let ((d (new-var 'type)))
           (list 'let d (list '%global (name-of-global type)) (check (list '%record? v d)))))
        ((pair? type) (list 'if (list 'fixnum? v) (check-bound '%fx>= (cadr type) (check-bound '%fx<= (caddr type) rest)) (broken-claim v)))
        ((eq? type 'num)
         (let ((j (new-label 'number #f)))
           (list 'join j '() rest (list 'if (list 'fixnum? v) (list 'goto j) (list 'if (list 'flonum? v) (list 'goto j) (broken-claim v))))))
        ((find (lambda (e) (eq? (cdr e) type)) type-tests) => (lambda (e) (check (list (car e) v))))
        (else rest)))
(define (claims-at-start params types body)
  (if (null? params) body
      (after-claim (car params) (car types) (claims-at-start (cdr params) (cdr types) body))))

(define (learn-from-test! s true?)
  (cond ((memq (car s) '(%fx= %fx< %fx> %fx<= %fx>=))
         (learn-compared! (car s) (cadr s) (caddr s) true?)
         (if (and true? (eq? (car s) '%fx=)) (begin (learn-divisible! (cadr s) (caddr s)) (learn-divisible! (caddr s) (cadr s)))))
        ((not true?) #f)
        ((assq (car s) type-tests) => (lambda (test) (learn! (cadr s) (cdr test))))
        ((fixnum-test (car s)) =>
         (lambda (e)
           (learn! (cadr s) 'fix) (learn! (caddr s) 'fix)
           (set-fact! fitting (vector (caddr e) (cadr s) (caddr s)))))
        ((eq? (car s) '%index?)
         (learn! (cadr s) 'fix) (learn! (caddr s) 'fix)
         (narrow! (cadr s) 0 #f '() '()) (learn-less! (cadr s) (caddr s)))
        ((eq? (car s) '%record?) (learn! (cadr s) (or (descriptor (caddr s)) 'record)))))

;; What `if` tests: for a variable whose value is a test, that test. Then the
;; branches know what it tells, and most often the variable is not needed. And what has a type that #f has not is true: a procedure, say, that
;; places.scm has found in a captured variable.
(define (tested s)
  (let ((value (cond ((and (atom? s) (not (memq (basic (fact-of s)) '(any bool)))) ''#t) ((record? s) (var-value s)) (else #f))))
    (if (and (pair? value) (or (eq? (car value) 'quote) (and (op-flag? (car value) 'test) (op-flag? (car value) 'pure))))
        value
        s)))

(define (vector-made! v n type)
  (learn! n 'fix)
  (narrow! n 0 greatest-length '() '())
  (if v (begin (define-type! v type) (learn-equal! n (length-variable v)))))

;; Arithmetic on numbers of any kind (src/arithmetic.scm), that is, a call: if one operand is a flonum, so is the
;; result; and `inexact' always gives one. (Without this, one such call in a loop would spoil all its types.) If both
;; are known to be flonums, or one is a small constant, there is no need for the call.
;;
;; In R7RS programs, the other operand may be a complex number. In one that asks for these (complex-numbers, in complex.scm), such a
;; result can be anything, unless we know that this operand is real. In others it is tested after the call, which is rare: an error, but never a wrong number.
(define (arithmetic-call f)              ; the operation, or #f
  (let* ((name (called-name f)) (entry (any (lambda (e) (and (eq? (cadr e) name) e)) exact-operations)))
    (and entry (list-ref entry 4))))
(define (called-name f)                  ; with tower -s, the library's procedures are not known, but globals
  (cond ((and (pair? f) (eq? (car f) 'known)) (cadr f))
        ((and (record? f) (pair? (var-value f)) (memq (car (var-value f)) '(global %global))) (cadr (var-value f)))
        (else #f)))
;; (eqv? a b), where one of them can only be equal to what is the same object.
(define (same-object-call? f args)
  (and (memq (called-name f) '(r7:eqv? r7:equal? eqv? equal?)) (= (length args) 2)
       (any (lambda (a) (memq (type-of a) '(fix char bool null symbol))) args)))
(define (flonum-call? f args is-flonum?)
  (and (not (any-complex?))
       (or (memq (called-name f) '(exact:inexact r7:inexact)) (and (memq (arithmetic-call f) '(+ - * /)) (any is-flonum? args)))))
(define (on-flonums-only? args)
  (and (any (lambda (a) (eq? (type-of a) 'flo)) args)
       (every (lambda (a) (or (eq? (type-of a) 'flo) (and (pair? a) (eq? (type-of a) 'fix) (<= -9007199254740992 (cadr a) 9007199254740992)))) args)))

;; Exact arithmetic gives a flonum on one path and another number on the others, where they join. Then what
;; follows gets a version of its own for flonums: there, all that is computed from this one is a flonum, too, and
;; stays in a register. In each procedure, not more than so many operations are copied.
(define split-limit 400)
(define split-budget 0)
(define split-only-in-loops? #f)         ; --small
(define split-loop-depth 0)
(define (worth-splitting? params after body)
  (define (index? t)                     ; is a parameter used as one? Then it is no flonum.
    (let* ((s (case (car t) ((let) (caddr t)) ((do if) (cadr t)) (else #f))) (e (and (pair? s) (table-ref checked-operations (car s) #f))))
      (and e (not (every-pair? (lambda (a wanted) (not (and (memq wanted '(fix divisor)) (memq a params)))) (cdr s) (car e))))))
  (and (> split-budget 0) (or (not split-only-in-loops?) (> split-loop-depth 0)) (pair? params) (<= (tail-size after) split-budget)
       (unusual-path? body)
       (not (some-part? index? after))))
(define (unusual-path? body)
  (some-part? (lambda (t) (and (eq? (car t) 'call) (or (arithmetic-call (caddr t)) (memq (called-name (caddr t)) '(r7:sqrt r7:inexact %real-part-of %imag-part-of %rectangular-of %magnitude-of))))) body))

;; If that is too much to copy: most often only the next operation uses the parameters, as in (* x (sqrt y)), and then all
;; paths join again. So (join j params (join k more rest next) body) is (join k more rest (join j params next body)) if
;; `rest' does not mention the parameters, and there is only `next' to copy.
(define next-limit 20)
(define mentions #f)                     ; how often is each variable mentioned? A table, or #f where nothing is split
(define (count-mentions! t)
  (cond ((pair? t) (if (not (eq? (car t) 'quote)) (begin (count-mentions! (car t)) (count-mentions! (cdr t)))))
        ((var? t) (table-set! mentions (var-id t) (+ 1 (table-ref mentions (var-id t) 0))))))
(define (narrower-join t)                ; or #f
  (match t
    ((_ j params ('join k more rest next) body)
     (define (count v t) (cond ((pair? t) (if (eq? (car t) 'quote) 0 (+ (count v (car t)) (count v (cdr t))))) ((eq? t v) 1) (else 0)))
     (and mentions (pair? params) (unusual-path? body)
          (<= (tail-size next) next-limit)
          (every (lambda (p) (= (+ 1 (count p next)) (table-ref mentions (var-id p) 0))) params) ; and once in params
          (begin (set! split-budget (max split-budget (tail-size next)))
                 (list 'join k more rest (list 'join j params next body)))))
    (_ #f)))

;; Programs with integers only should not pay for this, and those without exact numbers not even for finding out. (That arithmetic tests for flonums tells nothing: it always does.)
;; One that computes with flonums may do so in a procedure that mentions none: they are in its vectors. So a program or module that is
;; linked to the library is judged as a whole (see improve-module), and in the library each procedure by itself.
(define flonums-near? #f)
(define (mentions-flonums? t)
  (cond ((not (pair? t)) #f)
        ((eq? (car t) 'quote) (flonum? (cadr t)))
        ((memq (car t) '(flsqrt flfloor fixnum->flonum flonum->fixnum)) #t)
        (else (or (mentions-flonums? (car t)) (mentions-flonums? (cdr t))))))
;; How many operations? Too many if there is a loop: it finds out its types itself.
(define (tail-size t)
  (case (car t)
    ((let) (+ 1 (tail-size (cadddr t))))
    ((do) (+ 1 (tail-size (caddr t))))
    ((call) (+ 1 (tail-size (list-ref t 4))))
    ((loop) (+ split-limit 1))
    ((if) (+ 1 (tail-size (caddr t)) (tail-size (cadddr t))))
    ((join) (+ (tail-size (cadddr t)) (tail-size (list-ref t 4))))
    (else 1)))

;; With new variables and labels for those bound in t.
(define (copy-tail t) (copy-code t '() '() #f #f #f))
;; The same for the body of another procedure (inline.scm): with these arguments for its parameters, and self for its closure. Its code comes from `at', a list of `spot's. leave:
;; the code in place of (return a), which is not in tail position there; or #f, if it is.
(define (copy-code t params args self at leave)
  (define new (make-table))
  (define copies '())                    ; ((origin . copy) ...): a `spot' belongs to one procedure
  (define (v x)
    (if x
        (let ((n (copy-var x)))
          (if mentions (table-set! mentions (var-id n) (table-ref mentions (var-id x) 0)))
          (table-set! new (var-id x) n)
          n)
        x))
  (define (l x) (let ((n (copy-label x))) (table-set! new (label-id x) n) n))
  (define (a x) (if (record? x) (table-ref new (if (label? x) (label-id x) (var-id x)) x) x))
  (define (s x)
    (case (if at (car* x) #f)
      ((self) self)
      ((free) (list-ref (captured-values self) (cadr x)))
      (else (map-atoms a x))))
  (define (o origin)
    (cond ((not at) origin)
          ((null? origin) at)
          ((assq origin copies) => cdr)
          (else (let ((copy (origin-inside (spot-inlinee (car origin)) (spot-line (car origin)) (o (cdr origin)))))
                  (set! copies (cons (cons origin copy) copies))
                  copy))))
  (for-each (lambda (p a) (table-set! new (var-id p) a)) params args)
  (let copy ((t t))
    (case (car t)
      ((let) (let* ((e (s (caddr t))) (x (v (cadr t)))) (node4 'let x e (copy (cadddr t)) (o (cddddr t)))))
      ((do) (node3 'do (s (cadr t)) (copy (caddr t)) (o (cdddr t))))
      ((call) (let* ((f (s (caddr t))) (args (map a (cadddr t))) (x (v (cadr t)))) (node5 'call x f args (copy (list-ref t 4)) (o (cdr (cddddr t))))))
      ((if) (let* ((c (s (cadr t))) (x (copy (caddr t)))) (node4 'if c x (copy (cadddr t)) (o (cddddr t)))))
      ((join) (let* ((body (begin (l (cadr t)) (copy (list-ref t 4)))) (params (map v (caddr t))))
                (list 'join (a (cadr t)) params (copy (cadddr t)) body)))
      ((loop) (let* ((inits (map a (cadddr t))) (j (l (cadr t))) (params (map v (caddr t)))) (list 'loop j params inits (copy (list-ref t 4)))))
      ((tail)
       (let ((f (s (cadr t))) (args (map a (caddr t))) (at (o (cdddr t))))
         (if (and leave (not (equal? f '(known %trap))))
             (let ((r (new-var temporary-v))) (node5 'call r f args (leave r) at))
             (node3 'tail f args at))))
      ((return) (if leave (leave (a (cadr t))) (list 'return (a (cadr t)))))
      (else (cons (car t) (map a (cdr t)))))))

(define (specialize-types t)
  (case (car t)
    ((let) (let ((s (specialize-op (raw-descriptor (caddr t)))))
             (cond ((eq? result-type 'none) (node4 'let (cadr t) s (never-reached (cadr t) (cadddr t)) (cddddr t)))
                   (else
                    (let ((claim (and (pair? s) (memq (car s) '(free global %global %record-ref)) result-type)))
                      ((if claim define-word! define-type!) (cadr t) result-type)
                      (if (cadr t) (set-var-value! (cadr t) s))
                      (node4 'let (cadr t) s (after-claim (cadr t) claim (specialize-types (cadddr t))) (cddddr t)))))))
    ((do)
     (let ((next (caddr t)))
       (cond ((and (eq? (car (cadr t)) '%line) (eq? (car next) 'call) (inlined-call next (cadr (cadr (cadr t))))) => specialize-types)
             (else (let ((s (specialize-op (cadr t)))) (node3 'do s (specialize-types next) (cdddr t)))))))
    ((call)
     (match t
       ((_ v f args rest . at)
        (let ((op (arithmetic-call f)) (f (known-callee f args))
              (flonum? (or (flonum-call? f args (lambda (a) (eq? (type-of a) 'flo))) (and (any-complex?) (real-result? f args)))))
          (cond ((and op (on-flonums-only? args)) (specialize-types (node4 'let v (cons op args) rest at)))
                ((same-object-call? f args) (specialize-types (node4 'let v (cons 'eq? args) rest at)))
                ((complex-call t) => specialize-types)
                ((and flonum? (not (eq? complex-numbers 'none)))
                 (let ((result (new-var 'result)))
                   (define-type! result (begin (call-fact f args) 'any))       ; so that the search knows of the call
                   (node5 'call result f args
                          (specialize-types (node4 'let v (list '%need-flonum result (list 'quote (or op 'inexact))) rest at)) at)))
                ((and (not flonum?) (inlined-call t #f)) => specialize-types)
                (else
                 (let* ((returned (call-fact f args)) (type (if flonum? 'flo returned))
                        (type (cond ((not (and (any-complex?) (eq? type 'any))) type)
                                    ((complex-result? f args) 'complex)
                                    ((or (and (memq op '(+ - * /)) (every real? args)) (memq (called-name f) '(%real-part-of %imag-part-of %magnitude-of))) 'real)
                                    (else type))))
                   ;; What has an order is real.
                   (if (and (any-complex?) (memq op '(< > <= >=))) (for-each (lambda (a) (learn! a 'real)) args))
                   (cond ((eq? type 'none) (node5 'call v f args (never-reached v rest) at))
                         (else
                          ((if flonum? define-type! define-word!) v type)
                          (if (and (pair? f) (eq? (car f) 'known) (memq (cadr f) '(make-vector make-f64vector)) (runtime-procedure? (cadr f)))
                              (vector-made! v (car args) (if (eq? (cadr f) 'make-vector) 'vector 'doubles)))
                          (node5 'call v f args (after-claim v (and (not flonum?) type) (specialize-types rest)) at))))))))))
    ;; Never a tail call: if it is an error, the backtrace tells where, and the operands (see also live.scm).
    ((tail)
     (if (or (arithmetic-call (cadr t)) (same-object-call? (cadr t) (caddr t)))
         (let ((v (new-var 'result))) (specialize-types (node5 'call v (cadr t) (caddr t) (list 'return v) (cdddr t))))
         (let ((f (known-callee (cadr t) (caddr t))) (new (inlined-call t #f)))
           (cond (new (specialize-types new))
                 (else (note-result! (call-fact f (caddr t)))
                       (if (eq? f (cadr t)) t (node3 'tail f (caddr t) (cdddr t))))))))
    ((return) (note-result! (fact-of (cadr t))) t)
    ((tail-apply return-to) (note-result! 'any) t)
    ((if)
     (let ((s (specialize-op (tested (cadr t)))))
       (cond ((and (pair? s) (eq? (car s) 'quote)) (specialize-types (if (cadr s) (caddr t) (cadddr t))))
             (else
              (let ((mark trail))
                (if (pair? s) (learn-from-test! s #t))
                (let ((a (specialize-types (caddr t))))
                  (undo-to! mark)
                  (if (pair? s) (learn-from-test! s #f))
                  (let ((b (specialize-types (cadddr t))))
                    (undo-to! mark)
                    (node4 'if s a b (cddddr t)))))))))
    ;; (label-info l) is (types facts mark versions signs) for a join, versions: ((type . label) ...); for a loop, (types . time), and until we have been through it
    ;; once, (types time . types only from the jumps back).
    ((goto)
     (let* ((info (label-info (cadr t))) (loop-start (if (pair? (cdr info)) (and (fixnum? (cadr info)) (cadr info)) (cdr info))))
       (define (joined types)
         (map (lambda (type a) (let ((fact (fact-beside type a))) (type-join type (if loop-start (without-later loop-start fact) fact)))) types (cddr t)))
       (cond ((and (not loop-start) (find (lambda (e) (any (lambda (a) (eq? (type-of a) (car e))) (cddr t))) (cadddr info)))
              => (lambda (e) (specialize-types (cons 'goto (cons (cdr e) (cddr t))))))       ; to the version for flonums
             (else
              (set-label-info! (cadr t)
                (if loop-start (cons (joined (car info)) (if (pair? (cdr info)) (cons loop-start (joined (cddr info))) loop-start))
                    (let ((facts (facts-since (caddr info))))
                      (list (joined (car info)) (if (cadr info) (common-facts (cadr info) facts) facts) (caddr info) (cadddr info)
                            (map (lambda (sign a) (and sign (eq? (type-of a) 'flo) (not-negative? a 8))) (list-ref info 4) (cddr t))))))
              t))))
    ((join)
     (match t
       ((_ j params after body)
        (let* ((split? (worth-splitting? params after body)) (narrower (and (not split?) (narrower-join t))))
          (if narrower (specialize-types narrower) (specialize-join t split?))))))
    ((loop) (set! split-loop-depth (+ split-loop-depth 1))
            (let ((loop (specialize-loop (promise-before-loop t)))) (set! split-loop-depth (- split-loop-depth 1)) loop))
    (else t)))
(define (specialize-loop t)
  (if (eq? (car t) 'let) (specialize-types t)
     (match t
       ((_ l params inits body)
        ;; Assume the types of the initial values; widen until the jumps back agree. An inner
        ;; loop starts with what it found the last time: else n nested loops take 2^n attempts.
        (define start (+ moment 1))
        (define (with-first types) (map (lambda (type a) (type-join type (fact-beside type a))) types inits))
        (if (and (label-info l) (< (cdr (label-info l)) procedure-start)) (set-label-info! l #f))      ; from another time through the procedure
        (let try ((types (if (label-info l) (with-first (car (label-info l))) (map fact-of inits))) (first? (not (label-info l)))
                  (budget split-budget))
          (set! split-budget budget)
          (for-each define-type! params types)
          (set-label-info! l (cons types (if first? (cons start (map (lambda (p) #f) params)) start)))
          (let* ((mark trail) (new (specialize-types body)) (found (car (label-info l))) (back (cdr (label-info l))))
            (undo-to! mark)
            (if (every-pair? same-fact? found types)
                (begin (set-label-info! l (cons types start)) (list 'loop l params inits new))
                ;; The jumps back may tell that a variable is not greater than x: is that true for its first value?
                (try (map widened types (if first? (with-first (cdr back)) found)) #f budget))))))))

;; Does each round begin by promising that p is a flonum? Then its first value a is one, too. If nothing else tells that, we promise it before the loop,
;; and p can be a raw double.
(define (promised-at-start? p a body)
  (and (record? a) (memq (type-of a) '(any real num bound))
       (let walk ((t body))
         (case (car t)
           ((let) (or (equal? (caddr t) (list '%promised-flonum p)) (walk (cadddr t))))
           ((do) (walk (caddr t)))
           ((join) (walk (list-ref t 4)))
           (else #f)))))
(define (promise-before-loop t)          ; the same loop, or (let q (%promised-flonum a) loop)
  (match t
    ((_ l params inits body)
     (let ((promised (map (lambda (p a) (and (promised-at-start? p a body) (cons (new-var 'flonum) a))) params inits)))
       (if (not (any (lambda (e) e) promised)) t
           (fold-left (lambda (t e) (if e (list 'let (car e) (list '%promised-flonum (cdr e)) t) t))
                      (list 'loop l params (map (lambda (e a) (if e (car e) a)) promised inits) body)
                      promised))))))

(define (specialize-join t split?)       ; split?: with a version of its own for flonums, and one for complex numbers
  (match t
    ((_ j params after body)
     (let ((versions (if split? (map (lambda (type) (cons type (copy-label j))) (if (eq? complex-numbers 'used) '(flo complex) '(flo))) '())) (mark trail))
       (define (reached? j) (cadr (label-info j)))
       (define (after-join j params after)
         (undo-to! mark)
         (for-each (lambda (p type sign)
                     (define-type! p (or type 'any))
                     (if (and p sign) (set-var-value! p (list '%flsqrt p)))) ; that is, not-negative?
                   params (car (label-info j)) (list-ref (label-info j) 4))
         (for-each (lambda (f) (set-fact! (car f) (cdr f))) (or (cadr (label-info j)) '()))
         (specialize-types after))
       (define (nothing-known versions) (list (map (lambda (p) #f) params) #f trail versions (map (lambda (p) #t) params)))
       (for-each (lambda (e) (set-label-info! (cdr e) (nothing-known '()))) versions)
       (set-label-info! j (nothing-known versions))
       (let* ((body (specialize-types body)) (labels (filter reached? (append (map cdr versions) (list j)))))
         (if (null? labels) body         ; what follows cannot happen, and teaches nothing
             (let next ((l (car labels)) (more (cdr labels)))     ; all but the last get a copy
               (if (null? more) (list 'join l params (after-join l params after) body)
                   (begin
                     (set! split-budget (- split-budget (tail-size after)))
                     (let* ((copy (copy-tail (list 'loop l params '() after))) (own (after-join l (caddr copy) (list-ref copy 4))))
                       (list 'join l (caddr copy) own (next (car more) (cdr more)))))))))))))

;; Is this atom held as a double? Arithmetic with one of them is done on doubles.
(define (double-atom? a)
  (if (record? a) (var-info a) (flonum? (cadr a))))
(define (arithmetic? op) (and (assq op arithmetic-variants) #t))
(define flonum-ops (append '(%flonum %promised-flonum %any-order %flsqrt %flfloor %root? %flcomplex %flmagnitude %flquotient-real %flquotient-imag) (map caddr arithmetic-variants)))   ; they take doubles
(define (flonum-op? op) (memq op flonum-ops))

;; ---- 3. Sweep ---------------------------------------------------------------------------------

;; From the end backwards, so that when we reach a binding we have seen all its uses.
;; var-sets counts those that need the value as a word. When a number is only
;; ever used as a double, it can be one from the start.
;; An operation may have turned out to be nothing but one of its operands: that is used in its place from here on.
(define (sweep t)
  (define same (make-table))             ; (let v a ...): v -> a
  (define (meant a) (if (record? a) (table-ref same (var-id a) a) a))
  (define (use! a)
    (let ((a (meant a)))
      (if (record? a) (set-var-sets! a (+ (var-sets a) 1)))
      (count-use! a)))
  (define (use-double! a) (count-use! (meant a)))
  (define (count-use! a) (if (record? a) (set-var-refs! a (+ (var-refs a) 1))) a)
  (define (used s)
    (let ((params (and (pair? s) (typed-parameters (car s)))))
      (if params
          (cons (car s) (map (lambda (p a) (if (double-parameter? p) (use-double! a) (use! a))) params (cdr s)))
          (used-by-operation s))))
  (define (used-by-operation s)
    (map-atoms (if (and (pair? s) (or (flonum-op? (car s))
                                      (and (arithmetic? (car s)) (any double-atom? (cdr s)))))
                   use-double! use!)
               s))
  (define (fresh! v) (if v (begin (set-var-refs! v 0) (set-var-sets! v 0))))
  (define (droppable-op? s) (or (atom? s) (memq (car s) '(free self %global closure cell cell-ref)) (op-droppable? (car s))))
  (let walk ((t t))
    (case (car t)
      ((let)
       (let ((v (cadr t)) (s (caddr t)))
         (fresh! v)
         (if (and v (atom? s)) (table-set! same (var-id v) (meant s)))
         (let ((rest (walk (cadddr t))))
           (cond ((and v (> (var-refs v) 0))
                  (if (and (= (var-sets v) 0) (pair? s) (memq (car s) '(+ - * %negate /))) (set-var-info! v #t))
                  (node4 'let v (used s) rest (cddddr t)))
                 ((droppable-op? s) rest)
                 (else (node4 'let #f (used s) rest (cddddr t)))))))
      ((do) (let ((rest (walk (caddr t))))
              (if (droppable-op? (cadr t)) rest (node3 'do (used (cadr t)) rest (cdddr t)))))
      ((call)
       (let ((v (cadr t)))
         (fresh! v)
         (let ((rest (walk (list-ref t 4))))
           (node5 'call (and v (> (var-refs v) 0) v) (used (caddr t)) (map use! (cadddr t)) rest (cdr (cddddr t))))))
      ((tail) (node3 'tail (used (cadr t)) (map use! (caddr t)) (cdddr t)))
      ((return tail-apply return-to) (cons (car t) (map use! (cdr t))))
      ((goto) (cons 'goto (cons (cadr t) (map use! (cddr t)))))
      ((if) (let* ((a (walk (caddr t))) (b (walk (cadddr t)))) (node4 'if (used (cadr t)) a b (cddddr t))))
      ((join) (match t ((_ j params after body)
                        (for-each fresh! params)
                        (let ((after (walk after))) (list 'join j params after (walk body))))))
      ((loop) (match t ((_ l params inits body)
                        (for-each fresh! params)
                        (let ((body (walk body))) (list 'loop l params (map use! inits) body))))))))

;; ---- All together --------------------------------------------------------------------------------

;; items: what these procedures were made from, if this is all of the program and roots are the only names of it that
;; others know; or #f, then each procedure is for itself.
(define (improve procs items roots)
  (forget-places!)
  (if (not items) (map (lambda (p) (improve-procedure (clean-procedure p))) procs)
      (let ((procs (find-places! (map clean-procedure procs) items roots)))
        (count-calls! procs)
        (improve-what-is-used procs))))

;; Inlining may have left nobody who mentions a procedure: then it is gone.
(define (improve-what-is-used procs)
  (define improved (make-table))         ; label -> improved procedure, or #t: it will be
  (define waiting '())
  (define (use! label)
    (when (and (not (table-has? improved label)) (table-has? procedure-notes label))
      (table-set! improved label #t)
      (set! waiting (cons label waiting))))
  (define (uses! x)
    (when (and (pair? x) (not (eq? (car x) 'quote)))
      (if (memq (car x) '(known proc closure)) (use! (cadr x)))
      (let loop ((l x)) (when (pair? l) (uses! (car l)) (loop (cdr l))))))
  (for-each use! (cons '%main kept-procedures))
  (let loop ()
    (when (pair? waiting)
      (let* ((label (car waiting)) (new (improve-procedure (notes-proc (table-ref procedure-notes label #f)))))
        (set! waiting (cdr waiting))
        (table-set! improved label new)
        (for-each (lambda (c) (use! (caddr c))) (or (table-ref clause-entries label #f) '()))
        (uses! (list-ref new 5))
        (loop))))
  (filter pair? (map (lambda (p) (table-ref improved (cadr p) #f)) procs)))

;; The same for a program or module that is linked to the library.
(define (improve-module procs items roots)
  (set! flonums-near? (and exact-names (any (lambda (p) (mentions-flonums? (list-ref p 5))) procs)))
  (let ((improved (improve procs items roots)))
    (set! flonums-near? #f)
    improved))

(define (clean-procedure proc)
  (match proc
    ((_ label params rest? nfree body info)
     (for-each forget! params)
     (list 'proc label params rest? nfree (clean (thread-jumps body)) info))))

(define (improve-procedure proc)
  (let ((new (improve-with-budget proc inline-limit-here)))
    (or (and (pair? already-inlined) (not (might-be-leaf? new))
             (let ((old (improve-with-budget proc 0))) (and (might-be-leaf? old) old)))     ; see inline.scm
        new)))
(define (improve-with-budget proc budget)
  (match proc
    ((_ label params rest? nfree body info)
     (set! split-budget (if (and exact-names (or flonums-near? (eq? complex-numbers 'used) (mentions-flonums? body))) split-limit 0))
     (set! complex-here? #f)
     (set! already-inlined '()) (set! inline-budget budget) (set! origins #f)
     (set! mentions (and (> split-budget 0) (make-table)))
     (if mentions (count-mentions! body))
     (let* ((body (find-types proc)) (body (sweep (if complex-here? (complex-as-doubles body) body))) (known (this-known))
            (body (if known (doubles-before-loops body (filter (lambda (p) (eq? (var-type p) 'flo)) params)) body)))
       (list 'proc label params rest? nfree body
             (append (list-head info 4) (list (flonum-variables body))))))))

;; The body with types. For places.scm, which only wants to know what is stored where, we go through a procedure several times.
(define (find-types proc)
  (set! this-label (cadr proc))
  (set! trail '())
  (set! length-variables (make-table))
  (set! ends '()) (set! remainders '())
  (set! tested-operands '())
  (if searching? (begin (set! split-budget 0) (set! mentions #f)))
  (set! procedure-start (+ moment 1))
  (let* ((known (this-known)) (params (caddr proc))
         (types (if known (map read-slot (notes-params known)) (map (lambda (p) 'any) params))))
    (for-each define-word! params types)
    (let ((body (specialize-types (list-ref proc 5))))
      (undo-to! '())                     ; that a global is bound holds on these paths only
      (claims-at-start params types body))))
(define procedure-start 0)               ; `time' then

;; ---- 4. Doubles for loops ------------------------------------------------------------------------
;;
;; A parameter, a global or captured variable and the result of a call are words. If places.scm knows that one is a flonum, and a loop
;; computes with it, it becomes a double before the loop. Not if there are calls in the loop: they would have to save it as a word.

(define (doubles-before-loops t words)   ; words: variables that are flonums, but no doubles
  (define (known-word x s) (if (and x (not (var-info x)) (claimed-flonum? this-label s)) (cons x words) words))
  (case (car t)
    ((let) (let ((words (known-word (cadr t) (caddr t)))) (node4 'let (cadr t) (caddr t) (doubles-before-loops (cadddr t) words) (cddddr t))))
    ((do) (node3 'do (cadr t) (doubles-before-loops (caddr t) words) (cdddr t)))
    ((call) (let ((words (known-word (cadr t) (caddr t)))) (node5 'call (cadr t) (caddr t) (cadddr t) (doubles-before-loops (list-ref t 4) words) (cdr (cddddr t)))))
    ((if) (let ((a (doubles-before-loops (caddr t) words))) (node4 'if (cadr t) a (doubles-before-loops (cadddr t) words) (cddddr t))))
    ((join) (let ((after (doubles-before-loops (cadddr t) words))) (list 'join (cadr t) (caddr t) after (doubles-before-loops (list-ref t 4) words))))
    ((loop)
     (match t
       ((_ l params inits body)
        (if (or (null? words) (calls-inside? body)) (list 'loop l params inits (doubles-before-loops body words))
            (let* ((doubles '()) (body (with-doubles body words (lambda (v)
                                                                  (let ((known (assq v doubles)))
                                                                    (if known (cdr known)
                                                                        (let ((d (copy-var v)))
                                                                          (set-var-info! d #t)
                                                                          (set! doubles (cons (cons v d) doubles))
                                                                          d)))))))
              (fold-left (lambda (t d) (list 'let (cdr d) (list '%flonum (car d)) t)) (list 'loop l params inits body) doubles))))))
    (else t)))
(define (calls-inside? t)
  (case (car t)
    ((let) (calls-inside? (cadddr t)))
    ((do) (calls-inside? (caddr t)))
    ((if) (or (calls-inside? (caddr t)) (calls-inside? (cadddr t))))
    ((join) (or (calls-inside? (cadddr t)) (calls-inside? (list-ref t 4))))
    ((loop) (calls-inside? (list-ref t 4)))
    ((call) #t)
    (else #f)))
(define (with-doubles t words double)    ; t, where operations on doubles use (double x) in place of a word x
  (define (as-operand a) (if (and (record? a) (memq a words)) (double a) a))
  (define (operation s)
    (cond ((not (pair? s)) s)
          ((flonum-op? (car s)) (cons (car s) (map as-operand (cdr s))))
          ((memq (car s) flonum-stores) (list (car s) (cadr s) (caddr s) (as-operand (cadddr s))))
          (else s)))
  (let walk ((t t))
    (case (car t)
      ((let) (let ((s (operation (caddr t)))) (node4 'let (cadr t) s (walk (cadddr t)) (cddddr t))))
      ((do) (let ((s (operation (cadr t)))) (node3 'do s (walk (caddr t)) (cdddr t))))
      ((if) (let* ((s (operation (cadr t))) (a (walk (caddr t)))) (node4 'if s a (walk (cadddr t)) (cddddr t))))
      ((join) (let ((after (walk (cadddr t)))) (list 'join (cadr t) (caddr t) after (walk (list-ref t 4)))))
      ((loop) (list 'loop (cadr t) (caddr t) (cadddr t) (walk (list-ref t 4))))
      (else t))))

(define (flonum-variables t)
  (let walk ((t t) (acc '()))
    (define (add v acc) (if (and v (var-info v)) (cons v acc) acc))
    (case (car t)
      ((let) (walk (cadddr t) (add (cadr t) acc)))
      ((do) (walk (caddr t) acc))
      ((call) (walk (list-ref t 4) (add (cadr t) acc)))
      ((if) (walk (cadddr t) (walk (caddr t) acc)))
      ((join) (walk (list-ref t 4) (walk (cadddr t) (fold-left (lambda (acc v) (add v acc)) acc (caddr t)))))
      ((loop) (walk (list-ref t 4) (fold-left (lambda (acc v) (add v acc)) acc (caddr t))))
      (else acc))))

;; ---- 5. Promises ---------------------------------------------------------------------------------
;;
;; In code after (declare (not safe)), (assume e) is a test that ends in a %trap of its own (src/declare.scm), and so the passes have
;; learned from it like from any other test. Now that src/ir-check.scm has seen them, these tests go, with all that was only
;; computed for them: what leads to this %trap never happens.
(define (believed program)
  (cons (car program) (cons (cadr program) (map believe-procedure (cddr program)))))
(define (believe-procedure proc)
  (match proc
    (('proc label params rest? nfree body info)
     (if (not (some-part? broken-promise? body)) proc
         (let ((body (sweep (or (believe body) body))))
           (list 'proc label params rest? nfree body (append (list-head info 4) (list (flonum-variables* params body)))))))
    (_ proc)))
(define (flonum-variables* params body) (append (filter var-info params) (flonum-variables body)))
(define (broken-promise? t)
  (match t
    (('tail ('known '%trap) (op . _) . _) (equal? op broken-promise))
    (_ #f)))

;; t without the ways that end in a broken promise; #f if all do.
(define (believe t)
  (define never '())                     ; labels that lead there
  (define (only-asked? t r)              ; is r, what a slow comparison has said, only looked at here?
    (and (eq? (car t) 'if) (eq? (cadr t) r)))
  (define (walk t)
    (case (car t)
      ((let) (let ((rest (walk (cadddr t)))) (and rest (node4 'let (cadr t) (caddr t) rest (cddddr t)))))
      ((do) (let ((rest (walk (caddr t)))) (and rest (node3 'do (cadr t) rest (cdddr t)))))
      ((call)
       (let ((rest (walk (list-ref t 4))))
         (cond ((not rest) #f)
               ((and (cadr t) (only-asked? (list-ref t 4) (cadr t)) (not (only-asked? rest (cadr t))) (rare-operation? (called-name (caddr t)))) rest)
               (else (node5 'call (cadr t) (caddr t) (cadddr t) rest (cdr (cddddr t)))))))
      ((if)
       (let* ((a (walk (caddr t))) (b (walk (cadddr t))))
         (cond ((not a) b)
               ((not b) a)
               ((and (same-jump? a b) (or (atom? (cadr t)) (op-flag? (car (cadr t)) 'pure))) a)
               (else (node4 'if (cadr t) a b (cddddr t))))))
      ((join)
       (match t
         ((_ j params after body)
          (let ((after (walk after)))
            (if (not after) (set! never (cons j never)))
            (let ((body (walk body)))
              (cond ((not (and after body)) body)
                    ((and (eq? (car body) 'goto) (eq? (cadr body) j))
                     (fold-left (lambda (rest b) (list 'let (car b) (cdr b) rest)) after (map cons params (cddr body))))
                    ((some-part? (lambda (t) (and (eq? (car t) 'goto) (eq? (cadr t) j))) body) (list 'join j params after body))
                    (else body)))))))
      ((loop) (match t ((_ l params inits body) (let ((body (walk body))) (and body (list 'loop l params inits body))))))
      ((goto) (if (memq (cadr t) never) #f t))
      (else (if (broken-promise? t) #f t))))
  (walk t))
(define (same-jump? a b)
  (and (eq? (car a) 'goto) (eq? (car b) 'goto) (eq? (cadr a) (cadr b)) (every-pair? same-atom? (cddr a) (cddr b))))

;; ---- Printing -------------------------------------------------------------------------------------

;; The IR as plain data: variables and labels become symbols like x.12, and origins, at the end of a form, are left out.
(define (ir->datum x)
  (cond ((var? x) (symbol-append (var-name x) (string->symbol ".") (string->symbol (number->string (var-id x)))))
        ((label? x) (symbol-append (label-name x) (string->symbol ".") (string->symbol (number->string (label-id x)))))
        ((and (pair? x) (eq? (car x) 'quote)) x)
        ((pair? x) (if (spot? (car x)) '() (cons (ir->datum (car x)) (ir->datum (cdr x)))))
        (else x)))
