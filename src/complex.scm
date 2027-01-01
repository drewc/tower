;; Complex numbers whose parts are both flonums, in the IR: docs/COMPLEX.md.
;;
;; Such a number has the type `complex' (facts.scm). (%flcomplex x y) makes one, and allocates; (%flreal z) and (%flimag z) are its
;; parts, doubles. This file has two parts for improve.scm:
;;
;;   complex-call         arithmetic on numbers of this type becomes operations on doubles, and one %flcomplex for the result
;;   complex-as-doubles   where only the parts are needed, there is no object; variables of loops and joins become two doubles

;; What the program does with complex numbers: `none', if there cannot be any; `possible', in all R7RS programs, but one
;; that meets a flonum is an error; `wanted', the rules of R7RS; `used', the same, and the program or a library
;; that it uses asks for them itself. Only then we test for them in line.
(define complex-numbers 'none)
(define (any-complex?) (and (memq complex-numbers '(wanted used)) #t))

(define complex-here? #f)                ; have we seen some in this procedure?
(define tested-operands '())             ; those of calls for all other cases, behind our tests: found by identity

(define (complex? a) (eq? (type-of a) 'complex))
(define (real? a) (type-fits? (type-of a) 'real))
(define (flo? a) (eq? (type-of a) 'flo))

;; ---- Arithmetic ------------------------------------------------------------------------------------

;; What takes the place of a call of arithmetic and what follows it, (call v f args rest . at), or #f.
(define (complex-call t)
  (match t
    ((_ v f args rest . at)
     (let* ((name (called-name f)) (op (if (eq? name '%exact-zero?) '= (arithmetic-call f)))
            (operands (if (eq? name '%exact-zero?) (list (car args) ''0) args)))
       (define (unknown? a) (and (record? a) (eq? (type-of a) 'any)))
       (define (easy? a)                 ; do we know its parts, or at least its type?
         (or (complex? a) (flo? a) (small-exact? a) (and (eq? (type-of a) 'fix) (not (eq? op '=)))))
       (cond ((and (eq? name 'r7:inexact) (complex? (car args))) (with-parts (car args) at (lambda (x y) (node4 'let v (list '%flcomplex x y) rest at))))
             ((not (memq op '(+ - * / =))) #f)
             ((and (any complex? operands) (every easy? operands)) (on-doubles op (car operands) (cadr operands) v rest at))
             ((and (eq? complex-numbers 'used) (not searching?) (not (memq args tested-operands))
                   (any unknown? operands) (every (lambda (a) (or (easy? a) (unknown? a))) operands))
              (test-operands f args v rest at))
             (else #f))))))
(define (small-exact? a) (and (pair? a) (eq? (type-of a) 'fix) (<= -9007199254740992 (cadr a) 9007199254740992)))

(define (let-double s at k) (let ((x (new-var 'part))) (node4 'let x s (k x) at)))
(define (with-parts a at k)              ; a: any easy operand. The imaginary part of a real one is #f
  (cond ((complex? a)
         (let-double (list '%flreal a) at (lambda (x) (let-double (list '%flimag a) at (lambda (y) (k x y))))))
        ((flo? a) (k a #f))
        ((pair? a) (k (flonum-constant a) #f))
        (else (let-double (list '%fixnum->flonum a) at (lambda (x) (k x #f))))))

;; (x + yi) op (u + vi). An exact 0 as imaginary part is no factor, and it is 0. in a sum: as `%on-parts' in lib/r7rs/complex.scm, so
;; that all special cases, nans, infinities and signs of zeros, are the same.
(define (on-doubles op a b v rest at)
  (define (both s1 s2)
    (let-double s1 at (lambda (x) (let-double s2 at (lambda (y) (node4 'let v (list '%flcomplex x y) rest at))))))
  (with-parts a at
    (lambda (x y)
      (with-parts b at
        (lambda (u w)
          (define (z part) (or part ''0.))
          (case op
            ((+) (both (list '%fl+ x u) (list '%fl+ (z y) (z w))))
            ((-) (if (equal? a ''0) (both (list '%fl* ''-1. u) (list '%fl* ''-1. w)) ; (- z)
                     (both (list '%fl- x u) (list '%fl- (z y) (z w)))))
            ((*) (cond ((not w) (both (list '%fl* x u) (list '%fl* y u)))
                       ((not y) (both (list '%fl* x u) (list '%fl* x w)))
                       (else
                        (let-double (list '%fl* x u) at
                          (lambda (xu)
                            (let-double (list '%fl* y w) at
                              (lambda (yw)
                                (let-double (list '%fl* x w) at
                                  (lambda (xw)
                                    (let-double (list '%fl* y u) at
                                      (lambda (yu) (both (list '%fl- xu yw) (list '%fl+ xw yu)))))))))))))
            ((/) (if w (both (list '%flquotient-real x (z y) u w) (list '%flquotient-imag x (z y) u w))
                     (both (list '%fl/ x u) (list '%fl/ y u))))
            (else                        ; =
             (follow v rest at
               (lambda (finish)
                 (node4 'if (list '%fl= x u)
                        (let ((same (new-var 'same))) (node4 'let same (list '%fl= (z y) (z w)) (finish same) at))
                        (finish ''#f) at))))))))))

;; (f finish), where (finish a) goes on with `rest' for v = a: it may do so in several places.
(define (follow v rest at f)
  (if (memq (car rest) '(goto return))
      (f (lambda (a) (map (lambda (x) (if (and v (eq? x v)) a x)) rest)))
      (let ((j (new-label 'after #f)))
        (list 'join j (if v (list v) '()) rest (f (lambda (a) (cons 'goto (cons j (if v (list a) '())))))))))

;; Operands that may be complex numbers: if they are, `complex-call' knows them the next time. Else the call as it was.
(define (test-operands f args v rest at)
  (define (same) (append args '()))
  (follow v rest at
    (lambda (finish)
      (define (call args) (let ((x (new-var 'result))) (node5 'call x f args (finish x) at)))
      (let ((others (new-label 'others #f)) (plain (same)))
        (set! tested-operands (cons plain tested-operands))
        (list 'join others '() (call plain)
              (let test ((l args))
                (cond ((null? l) (call (same)))
                      ((not (eq? (type-of (car l)) 'any)) (test (cdr l)))
                      (else
                       (node4 'if (list '%flcomplex? (car l)) (test (cdr l))
                              (if (any complex? args) (node4 'if (list 'flonum? (car l)) (test (cdr l)) (list 'goto others) at)
                                  (list 'goto others))
                              at)))))))))

;; (%flreal z) or (%flimag z), if we know what z was made of.
(define (part-of-known s)
  (let* ((z (cadr s)) (made (if (record? z) (var-value z) z)) (real? (eq? (car s) '%flreal)))
    (cond ((not (pair? made)) s)
          ((and (eq? (car made) 'quote) (%flcomplex? (cadr made))) (list '%flonum (list 'quote (if real? (%flreal (cadr made)) (%flimag (cadr made))))))
          ((eq? (car made) '%flcomplex) (list '%flonum (if real? (cadr made) (caddr made))))
          (else s))))

;; Procedures of the library whose result has flonums as parts if their arguments do.
(define (complex-result? f args)
  (let ((name (called-name f)))
    (cond ((memq name '(r7:exp r7:sin r7:cos r7:tan r7:sqrt)) (and (pair? args) (complex? (car args))))
          ((eq? name 'r7:log) (and (pair? args) (pair? (cdr args)) (complex? (car args)) (equal? (cadr args) ''())))
          ((memq name '(r7:make-polar %polar %rectangular)) (every flo? args))
          (else #f))))
;; A flonum that is none only if one operand was a complex number: is that impossible?
(define (real-result? f args)
  (let ((name (called-name f)))
    (cond ((memq (arithmetic-call f) '(+ - * /)) (and (any flo? args) (every real? args)))
          ((eq? name 'r7:inexact) (real? (car args)))
          ((eq? name 'r7:angle) (complex? (car args)))
          (else #f))))

;; ---- Two doubles instead of an object -----------------------------------------------------------------
;;
;; A parameter of a loop or a join that is always such a number becomes two, if its parts are used, and if this does not make objects from the
;; parts of others that are there already. Where the number itself is needed, for a call, a store or a result, it is
;; made as late as possible: maybe there is a way that does not need it.

(define (complex-as-doubles t)
  (define params-of (make-table))        ; label -> its parameters
  (define part-used (make-table))        ; variable -> #t
  (define word-used (make-table))
  (define passed '())                    ; ((parameter . atom) ...), for those that could be two doubles
  (define split (make-table))            ; parameter -> (real part . imaginary part)
  (define (mark! table a) (if (record? a) (table-set! table (var-id a) #t)))
  (define (marked? table a) (and (record? a) (table-ref table (var-id a) #f)))
  (define (pass! label args)
    (for-each (lambda (p a) (if (complex? p) (set! passed (cons (cons p a) passed)) (mark! word-used a))) (table-ref params-of (label-id label) '()) args))
  (define (operation! s)
    (cond ((and (pair? s) (memq (car s) '(%flreal %flimag))) (mark! part-used (cadr s)))
          (else (map-atoms (lambda (a) (mark! word-used a) a) s))))
  (define (look t)
    (case (car t)
      ((let) (operation! (caddr t)) (look (cadddr t)))
      ((do) (operation! (cadr t)) (look (caddr t)))
      ((call) (operation! (caddr t)) (for-each (lambda (a) (mark! word-used a)) (cadddr t)) (look (list-ref t 4)))
      ((tail) (operation! (cadr t)) (for-each (lambda (a) (mark! word-used a)) (caddr t)))
      ((if) (operation! (cadr t)) (look (caddr t)) (look (cadddr t)))
      ((join) (table-set! params-of (label-id (cadr t)) (caddr t)) (look (list-ref t 4)) (look (cadddr t)))
      ((loop) (table-set! params-of (label-id (cadr t)) (caddr t)) (pass! (cadr t) (cadddr t)) (look (list-ref t 4)))
      ((goto) (pass! (cadr t) (cddr t)))
      (else (for-each (lambda (a) (mark! word-used a)) (cdr t)))))
  (define (new-double) (let ((x (new-var 'part))) (set-var-type! x 'flo) (set-var-info! x #t) x))
  (define (choose!)
    (define (made? a) (or (pair? a) (marked? split a) (let ((s (var-value a))) (and (pair? s) (eq? (car s) '%flcomplex)))))
    (define (split! p) (table-set! split (var-id p) (cons (new-double) (new-double))))
    (let again ()                        ; those whose parts are used, directly or by another such parameter
      (let ((more (filter (lambda (e) (and (not (marked? split (car e))) (or (marked? part-used (car e)) (any (lambda (f) (and (eq? (cdr f) (car e)) (marked? split (car f)))) passed)))) passed)))
        (when (pair? more) (split! (car (car more))) (again))))
    (for-each (lambda (e) (if (not (marked? split (car e))) (mark! word-used (cdr e)))) passed)
    (for-each (lambda (e)
                (let ((p (car e)))
                  (if (and (marked? split p) (marked? word-used p)
                           (not (any (lambda (f) (and (eq? (car f) p) (not (eq? (cdr f) p)) (made? (cdr f)))) passed)))
                      (table-set! split (var-id p) #f))))
              passed))

  ;; known: ((variable real part . imaginary part) ...), either may be #f. They are doubles.
  (define (parts a known)
    (cond ((pair? a) (cons (list 'quote (%flreal (cadr a))) (list 'quote (%flimag (cadr a)))))
          ((assq a known) => cdr)
          (else (cons #f #f))))
  (define (as-double a k)                ; a: a flonum
    (if (or (pair? a) (var-info a)) (k a) (let ((x (new-double))) (list 'let x (list '%flonum a) (k x)))))
  (define (load-parts a known k)         ; k: the parts, and what is known then
    (let* ((p (parts a known)) (x (or (car p) (new-double))) (y (or (cdr p) (new-double)))
           (t (k x y (if (and (car p) (cdr p)) known (cons (cons a (cons x y)) known)))) (t (if (cdr p) t (list 'let y (list '%flimag a) t))))
      (if (car p) t (list 'let x (list '%flreal a) t))))
  (define (split-params l) (append-map (lambda (p) (let ((s (marked? split p))) (if s (list (car s) (cdr s)) (list p)))) l))
  (define (split-args params args known k)
    (let loop ((params params) (args args) (known known) (done '()))
      (cond ((null? params) (k (reverse done)))
            ((marked? split (car params))
             (load-parts (car args) known (lambda (x y known) (loop (cdr params) (cdr args) known (cons y (cons x done))))))
            (else (loop (cdr params) (cdr args) known (cons (car args) done))))))
  (define (with-objects params known t)  ; t, in which these can be used as words, too
    (let ((split-ones (filter (lambda (p) (marked? split p)) params)))
      (fold-left (lambda (t p) (let ((s (marked? split p))) (place-object p (list '%flcomplex (car s) (cdr s)) t)))
                 (walk t (append (map (lambda (p) (cons p (marked? split p))) split-ones) known))
                 split-ones)))
  (define (walk t known)
    (case (car t)
      ((let)
       (let* ((x (cadr t)) (s (caddr t)) (op (and (pair? s) (car s))))
         (define (next s known) (node4 'let x s (walk (cadddr t) known) (cddddr t)))
         (cond ((eq? op '%flcomplex)
                (as-double (cadr s)
                  (lambda (a) (as-double (caddr s)
                                (lambda (b)
                                  (let ((rest (walk (cadddr t) (cons (cons x (cons a b)) known)))) (if x (place-object x (list '%flcomplex a b) rest) rest)))))))
               ((and x (memq op '(%flreal %flimag)))
                (let* ((z (cadr s)) (p (parts z known)) (part (if (eq? op '%flreal) (car p) (cdr p))))
                  (if part (next (list '%flonum part) known)
                      (next s (cons (cons z (if (eq? op '%flreal) (cons x (cdr p)) (cons (car p) x))) known)))))
               (else (next s known)))))
      ((do) (node3 'do (cadr t) (walk (caddr t) known) (cdddr t)))
      ((call) (node5 'call (cadr t) (caddr t) (cadddr t) (walk (list-ref t 4) known) (cdr (cddddr t))))
      ((if) (let ((a (walk (caddr t) known))) (node4 'if (cadr t) a (walk (cadddr t) known) (cddddr t))))
      ((join) (match t ((_ j params after body)
                        (let ((after (with-objects params known after))) (list 'join j (split-params params) after (walk body known))))))
      ((loop) (match t ((_ l params inits body)
                        (load-all (if (calls-inside? body) '() (loaded-inside body)) known
                          (lambda (known)
                            (split-args params inits known
                              (lambda (inits) (list 'loop l (split-params params) inits (with-objects params known body)))))))))
      ((goto) (split-args (table-ref params-of (label-id (cadr t)) '()) (cddr t) known (lambda (args) (cons 'goto (cons (cadr t) args)))))
      (else t)))
  (define (load-all l known k)
    (if (null? l) (k known) (load-parts (car l) known (lambda (x y known) (load-all (cdr l) known k)))))
  (define (loaded-inside t)              ; objects from outside of the loop t whose parts it loads: once before it is enough
    (define (loads-of t)
      (define found '())
      (some-part? (lambda (t)
                    (let ((s (and (eq? (car t) 'let) (caddr t))))
                      (if (and (pair? s) (memq (car s) '(%flreal %flimag)) (record? (cadr s)) (not (memq (cadr s) found)) (complex-from-start? (cadr s)))
                          (set! found (cons (cadr s) found))))
                    #f)
                  t)
      found)
    (let ((needed (variables-needed t))) (filter (lambda (z) (memq z needed)) (loads-of t))))
  (define (complex-from-start? z) (complex? z)) ; what tests have shown is forgotten by now
  (look t)
  (choose!)
  (walk t '()))

;; (let x s t), as far inside of t as possible, for an s without effects. Not behind a call: x is one word to save, its parts are two.
(define (place-object x s t)
  (define (uses? t) (memq x (variables-needed t)))
  (define (here) (list 'let x s t))
  (define (operand-of? s) (let ((found #f)) (map-atoms (lambda (a) (if (eq? a x) (set! found #t)) a) s) found))
  (define (renamed t new)
    (define (a y) (if (eq? y x) new y))
    (define (op s) (map-atoms a s))
    (let copy ((t t))
      (case (car t)
        ((let) (node4 'let (cadr t) (op (caddr t)) (copy (cadddr t)) (cddddr t)))
        ((do) (node3 'do (op (cadr t)) (copy (caddr t)) (cdddr t)))
        ((call) (node5 'call (cadr t) (op (caddr t)) (map a (cadddr t)) (copy (list-ref t 4)) (cdr (cddddr t))))
        ((if) (node4 'if (op (cadr t)) (copy (caddr t)) (copy (cadddr t)) (cddddr t)))
        ((join) (list 'join (cadr t) (caddr t) (copy (cadddr t)) (copy (list-ref t 4))))
        ((loop) (list 'loop (cadr t) (caddr t) (map a (cadddr t)) (copy (list-ref t 4))))
        ((tail) (node3 'tail (op (cadr t)) (map a (caddr t)) (cdddr t)))
        (else (cons (car t) (map a (cdr t)))))))
  (if (not (uses? t)) t
      (case (car t)
        ((let) (if (operand-of? (caddr t)) (here) (node4 'let (cadr t) (caddr t) (place-object x s (cadddr t)) (cddddr t))))
        ((do) (if (operand-of? (cadr t)) (here) (node3 'do (cadr t) (place-object x s (caddr t)) (cdddr t))))
        ((if)
         (let ((a (caddr t)) (b (cadddr t)))
           (cond ((operand-of? (cadr t)) (here))
                 ((not (uses? b)) (node4 'if (cadr t) (place-object x s a) b (cddddr t)))
                 (else (let ((new (copy-var x)))
                         (node4 'if (cadr t) (place-object x s a) (place-object new s (renamed b new)) (cddddr t)))))))
        ((join)
         (match t ((_ j params after body)
                   (cond ((not (uses? body)) (list 'join j params (place-object x s after) body))
                         ((not (uses? after)) (list 'join j params after (place-object x s body)))
                         (else (here))))))
        (else (here)))))
