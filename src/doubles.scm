;; Doubles as parameters and results of C functions: "Doubles as arguments and results" in docs/DIRECT.md.
;;
;; Between segments a flonum is a word. A leaf (leaves.scm) and a direct function (direct.scm, direct-c.scm) are functions of C, and each has a signature of its own: which
;; of its parameters are C doubles, and is its result one? There is no second version of a procedure for that: these functions are the version for
;; doubles, the segments are the general one, and as such a function can always stop, a signature is only a good guess. Whoever calls the
;; function with a word tests that it is a flonum, and if not, goes the general way.
;;
;; We suppose at first that all parameters and results of all these functions are doubles, and take back what turns out to be wrong until nothing changes:
;;
;;   a parameter is one   if the function computes with it, never needs it as a word, no call passes what is certainly something else, and it is clear
;;                        that flonums are meant: a call passes one, or the procedure computes with it as with a flonum without a test
;;   a result is one      if the function returns nothing but flonums
;;
;; Inside of the function more variables are doubles than in the segments of the same procedure, as parameters and results are flonums there: `doubles' in
;; the signature. While we look at the function, or write it, var-info says so (`holding-doubles').

(define-record signature params result? doubles)         ; params: for each parameter, is it a double?
(define leaf-signatures (make-table))    ; label -> signature. Whoever is not there has only words
(define direct-signatures (make-table))
(define (forget-signatures!) (set! leaf-signatures (make-table)) (set! direct-signatures (make-table)))

(define (called-signature signatures f) (and (pair? f) (eq? (car f) 'known) (table-ref signatures (cadr f) #f)))
(define (returns-double? signatures f) (let ((s (called-signature signatures f))) (and s (signature-result? s))))
;; The arguments that a call of f passes as doubles, and the others.
(define (arguments-passed signatures f args double?)
  (let ((s (called-signature signatures f)))
    (if (not s) (if double? '() args)
        (map car (filter (lambda (e) (eq? (cdr e) double?)) (map cons args (signature-params s)))))))
;; Those that are words here, but must be flonums there: each has to be tested.
(define (arguments-to-test signatures f args)
  (filter (lambda (a) (not (double-atom? a))) (arguments-passed signatures f args #t)))
(define (call-may-stop? signatures f args)   ; before the call: for a test, or a box
  (or (pair? (arguments-to-test signatures f args)) (> (boxes (arguments-passed signatures f args #f)) 0)))

(define (holding-doubles signature f)
  (define vars (if signature (filter (lambda (v) (not (var-info v))) (signature-doubles signature)) '()))
  (for-each (lambda (v) (set-var-info! v #t)) vars)
  (let ((result (f)))
    (for-each (lambda (v) (set-var-info! v #f)) vars)
    result))

;; What a test says if it is known because an operand is a double: yes, no, or #f. double?: is this atom one?
(define (decided-by-doubles c double?)
  (and (pair? c)
       (case (car c)
         ((flonum?) (and (double? (cadr c)) 'yes))
         ((fixnum? bignum? ratio? pair? null? string? symbol? vector? char? procedure? record? f64vector? %flcomplex? %index?) (and (double? (cadr c)) 'no))
         ((%sum-fits? %difference-fits? %product-fits?) (and (or (double? (cadr c)) (double? (caddr c))) 'no))
         (else #f))))
;; t without the ways that no double goes; of an undecided body.
(define (without-dead-ways t)
  (case (car t)
    ((let) (node4 'let (cadr t) (caddr t) (without-dead-ways (cadddr t)) (cddddr t)))
    ((do) (node3 'do (cadr t) (without-dead-ways (caddr t)) (cdddr t)))
    ((if) (case (decided-by-doubles (cadr t) double-atom?)
            ((yes) (without-dead-ways (caddr t)))
            ((no) (without-dead-ways (cadddr t)))
            (else (node4 'if (cadr t) (without-dead-ways (caddr t)) (without-dead-ways (cadddr t)) (cddddr t)))))
    ((call) (node5 'call (cadr t) (caddr t) (cadddr t) (without-dead-ways (list-ref t 4)) (cdr (cddddr t))))
    ((join) (let ((body (without-dead-ways (list-ref t 4))) (j (cadr t)))
              (if (some-part? (lambda (t) (and (eq? (car t) 'goto) (eq? (cadr t) j))) body) (list 'join j (caddr t) (without-dead-ways (cadddr t)) body) body)))
    ((loop) (list 'loop (cadr t) (caddr t) (cadddr t) (without-dead-ways (list-ref t 4))))
    (else t)))

;; The body of a procedure, in which each call of a function that returns a double has a variable for it. If the result is needed as a word, that is made in an
;; operation of its own, which may stop: (call y F args (let x y T)). If this function returns a word, such a call is not its last act, either. One that returns
;; doubles only ends with calls of others that do, so none comes back from there by a last call: space stays bounded.
(define (with-double-results t result? note!)        ; note! gets each new variable
  (define (in t) (with-double-results t result? note!))
  (define (double!) (let ((y (new-var 'double))) (note! y) y))
  (case (car t)
    ((let) (node4 'let (cadr t) (caddr t) (in (cadddr t)) (cddddr t)))
    ((do) (node3 'do (cadr t) (in (caddr t)) (cdddr t)))
    ((if) (node4 'if (cadr t) (in (caddr t)) (in (cadddr t)) (cddddr t)))
    ((join) (list 'join (cadr t) (caddr t) (in (cadddr t)) (in (list-ref t 4))))
    ((loop) (list 'loop (cadr t) (caddr t) (cadddr t) (in (list-ref t 4))))
    ((call)
     (let ((x (cadr t)) (rest (in (list-ref t 4))))
       (if (or (not x) (flonum-var? x) (not (returns-double? direct-signatures (caddr t)))) (node5 'call x (caddr t) (cadddr t) rest (cdr (cddddr t)))
           (let ((y (double!))) (node5 'call y (caddr t) (cadddr t) (list 'let x y rest) (cdr (cddddr t)))))))
    ((tail)
     (if (or result? (not (returns-double? direct-signatures (cadr t)))) t
         (let ((y (double!))) (node5 'call y (cadr t) (caddr t) (list 'return y) (cdddr t)))))
    (else t)))

;; ---- What is a double in a function? ------------------------------------------------------------------------

;; body: what the function has of a procedure, with (stop) where it always stops. signature: what we suppose of it. Returns the signature that is left, and calls
;; (passed! f args double?) for each call.
(define (looked-at body params signature signatures passed!)
  (define flonums (make-table))          ; id of a variable -> #t: it always holds a flonum, if all that we suppose is right
  (define mixed (make-table))            ; parameters of joins and loops that get something else, too
  (define words (make-table))            ; those that are needed as words
  (define useful #f)                     ; a table: those with which something is computed
  (define returned? #f)                  ; does it return anything?
  (define result? (signature-result? signature))
  (define doubles '())
  (define changed? #f)
  (define label-params '())
  (define reached '())                   ; labels
  (define last? #f)                      ; is this the last time that we go through it?
  (define (double? a)
    (if (var? a) (or (and (var-info a) #t) (and (table-ref flonums (var-id a) #f) (not (table-ref words (var-id a) #f))))
        (and (eq? (car a) 'quote) (flonum? (cadr a)))))
  (define (note! table v) (when (not (table-ref table (var-id v) #f)) (table-set! table (var-id v) #t) (set! changed? #t)))
  (define (word! a) (if (and (var? a) (not (var-info a))) (note! words a)))
  (define (useful! a) (if (var? a) (table-set! useful (var-id a) #t)))
  (define (bind! v flonum?) (if v (begin (table-set! flonums (var-id v) flonum?) (set! doubles (cons v doubles)))))
  (define (computes? s)                  ; with doubles?
    (or (flonum-op? (car s)) (and (arithmetic? (car s)) (any double? (cdr s)))))
  (define (flonum-from? s)
    (if (atom? s) (double? s)
        (let ((p (primitive (car s)))) (or (and p (eq? (primitive-result p) 'flo)) (and (memq (car s) '(+ - * / %negate)) (computes? s))))))
  (define (used! s)                      ; its operands
    (cond ((atom? s) (word! s))
          ((memq (car s) '(quote proc free self global %global)) #f)
          ((computes? s) (for-each useful! (cdr s)))
          ((typed-parameters (car s)) => (lambda (l) (for-each (lambda (p a) (if (double-parameter? p) (useful! a) (word! a))) l (cdr s))))
          (else
           (let* ((atoms (filter var? (cdr s))) (as-words (filter var? (stored-as-words s))))
             (for-each (lambda (a) (if (memq a as-words) (word! a) (useful! a))) atoms)))))
  (define (pass! params args)            ; to a join or loop
    (for-each (lambda (p a)
                (cond ((var-info p) (useful! a))
                      ((not (double? a)) (word! a) (note! mixed p))
                      ((not (double? p)) (word! a))))
              params args))
  (define (call! f args)
    (for-each word! (cddr f))
    (let ((s (called-signature signatures f)))
      (if s (for-each (lambda (double? a) (if double? (useful! a) (word! a))) (signature-params s) args) (for-each word! args)))
    (if last? (passed! f args double?)))
  (define (enter! l params loop?)
    (set! label-params (cons (cons l params) label-params))
    (for-each (lambda (p) (bind! p (not (table-ref mixed (var-id p) #f)))) params))
  (define (walk t)
    (case (car t)
      ((let)
       (let ((x (cadr t)) (s (caddr t)))
         (bind! x (flonum-from? s))
         (if (and (var? s) x (double? x)) (useful! s) (used! s))
         (walk (cadddr t))))
      ((do) (used! (cadr t)) (walk (caddr t)))
      ((if)
       (case (decided-by-doubles (cadr t) double?)
         ((yes) (walk (caddr t)))
         ((no) (walk (cadddr t)))
         (else (used! (cadr t)) (walk (caddr t)) (walk (cadddr t)))))
      ((call) (call! (caddr t) (cadddr t)) (bind! (cadr t) (returns-double? signatures (caddr t))) (walk (list-ref t 4)))
      ((tail) (set! returned? #t) (call! (cadr t) (caddr t)) (if (not (returns-double? signatures (cadr t))) (set! result? #f)))
      ((return)
       (set! returned? #t)
       (if (not (double? (cadr t))) (set! result? #f))
       (if (not result?) (word! (cadr t)) (useful! (cadr t))))
      ((join)
       (enter! (cadr t) (caddr t) #f)
       (walk (list-ref t 4))
       (if (memq (cadr t) reached) (walk (cadddr t))))
      ((loop) (enter! (cadr t) (caddr t) #t) (pass! (caddr t) (cadddr t)) (walk (list-ref t 4)))
      ((goto) (set! reached (cons (cadr t) reached)) (pass! (cdr (assq (cadr t) label-params)) (cddr t)))
      (else #f)))
  (let again ()
    (let ((result-before result?))
      (set! changed? #f) (set! doubles '()) (set! useful (make-table)) (set! reached '()) (set! label-params '())
      (for-each bind! params (signature-params signature))
      (walk body)
      (if (or changed? (not (eq? result? result-before))) (again))))
  (let ((is (map (lambda (p) (and (double? p) (table-ref useful (var-id p) #f))) params)))
    (set! last? #t) (walk body)
    (make-signature is (and result? returned?)
                    (filter (lambda (v) (and (not (var-info v)) (double? v) (let ((p (memq v params))) (or (not p) (list-ref is (- (length params) (length p))))))) doubles))))

;; ---- Of all functions ------------------------------------------------------------------------------------------

;; Does it have anything to do with flonums?
(define (has-flonums? proc)
  (or (pair? (list-ref (list-ref proc 6) 4))
      (some-part? (lambda (t)
                    (define (test? s) (and (pair? s) (or (eq? (car s) 'flonum?) (flonum-op? (car s)))))
                    (case (car t) ((let) (test? (caddr t))) ((do if) (test? (cadr t))) (else #f)))
                  (list-ref proc 5))))

;; Where does the program pass flonums, as far as its text says so? (label i) -> #t. An argument that is a parameter itself is one if somebody passes one for that.
(define flonums-passed (make-table))     ; label -> list, for each parameter: #t, or #f
(define never-passed (make-table))       ; the same: does a call pass what is certainly none?
(define (find-flonums-passed! procs)
  (define ways '())                      ; ((label i n from . j) ...): parameter i of label, which has n, gets parameter j of from
  (define (flags label n table) (or (table-ref table label #f) (let ((l (map (lambda (i) #f) (iota n)))) (table-set! table label l) l)))
  (define (set-flag! label i n table) (let ((l (list-tail (flags label n table) i))) (and (not (car l)) (begin (set-car! l #t) #t))))
  (define (flag? label i table) (let ((l (table-ref table label #f))) (and l (list-ref l i))))
  (define kinds (make-table))            ; id of a variable -> other, if it is certainly no flonum; or its place among the parameters
  (define (look! proc)
    (define label (cadr proc))
    (define (argument! g n) (lambda (a i)
      (define kind (if (var? a) (if (var-info a) 'flonum (table-ref kinds (var-id a) #f)) (if (and (eq? (car a) 'quote) (flonum? (cadr a))) 'flonum 'other)))
      (cond ((eq? kind 'flonum) (set-flag! g i n flonums-passed))
            ((eq? kind 'other) (set-flag! g i n never-passed))
            (kind (set! ways (cons (cons* g i n label kind) ways))))))
    (define (call! f args)
      (if (and (pair? f) (eq? (car f) 'known)) (for-each (argument! (cadr f) (length args)) args (iota (length args)))))
    (for-each (lambda (p i) (table-set! kinds (var-id p) i)) (caddr proc) (iota (length (caddr proc))))
    (some-part? (lambda (t)
                  (case (car t)
                    ((let) (if (and (cadr t) (pair? (caddr t)))
                               (let ((p (primitive (car (caddr t)))))
                                 (table-set! kinds (var-id (cadr t)) (and p (not (memq (primitive-result p) '(any num flo none))) 'other)))))
                    ((call) (call! (caddr t) (cadddr t)))
                    ((tail) (call! (cadr t) (caddr t))))
                  #f)
                (list-ref proc 5)))
  (set! flonums-passed (make-table)) (set! never-passed (make-table))
  (for-each look! procs)
  (let again ()
    (if (fold-left (lambda (new? w)
                     (or (and (flag? (cadddr w) (cddddr w) flonums-passed) (set-flag! (car w) (cadr w) (caddr w) flonums-passed)) new?))
                   #f ways)
        (again))))
(define (passed-somewhere? table label i) (let ((l (table-ref table label #f))) (and l (list-ref l i))))

;; Does the procedure compute with p as with a flonum, and nowhere test what it is? Then src/places.scm has found that it is one. (Not if only a promise says so:
;; that may be for some ways only.)
(define (never-tested? p body)
  (define computed? #f)
  (define (other-use? s)
    (and (pair? s) (not (eq? (car s) 'quote)) (memq p (cdr s))
         (if (and (flonum-op? (car s)) (not (eq? (car s) '%promised-flonum))) (begin (set! computed? #t) #f) #t)))
  (and (not (some-part? (lambda (t) (case (car t) ((let) (other-use? (caddr t))) ((do if) (other-use? (cadr t))) (else #f))) body))
       computed?))

;; functions: ((proc . what the function has of its body) ...). Returns the table.
(define (find-signatures functions no-others?)       ; no-others?: does a call from a segment go to the function, too?
  (define signatures (make-table))
  (define passed (make-table))           ; label -> flags: a function passes a double
  (define found '())
  (define changed? #f)
  (define (label-of e) (cadr (car e)))
  (define (note-passed! f args double?)
    (let ((l (table-ref passed (cadr f) #f)))
      (if l (for-each (lambda (a i) (if (and (double? a) (not (memq a this-params))) (set-car! (list-tail l i) #t))) args (iota (length args))))))
  (define this-params '())
  (define (look! e)
    (define proc (car e))
    (define old (table-ref signatures (cadr proc) #f))
    (set! this-params (caddr proc))
    (let ((new (looked-at (cdr e) (caddr proc) old signatures note-passed!)))
      (if (not (and (equal? (signature-params old) (signature-params new)) (eq? (signature-result? old) (signature-result? new)))) (set! changed? #t))
      (table-set! signatures (cadr proc) new)))
  (define (settle!)
    (set! changed? #f)
    (for-each (lambda (e) (table-set! passed (label-of e) (map (lambda (p) #f) (caddr (car e))))) functions)
    (for-each look! functions)
    (if changed? (settle!)))
  (for-each (lambda (e)
              (define label (label-of e))
              (table-set! signatures label
                (make-signature (map (lambda (p i) (and (not (as-double? p)) (or (not no-others?) (not (passed-somewhere? never-passed label i))))) (caddr (car e)) (iota (length (caddr (car e)))))
                                #t '())))
            functions)
  (settle!)
  ;; Those for which nobody is seen to pass a flonum stay words.
  (let again ()
    (define wrong? #f)
    (for-each (lambda (e)
                (define label (label-of e))
                (define s (table-ref signatures label #f))
                (define params
                  (map (lambda (double? p i)
                         (and double? (or (passed-somewhere? flonums-passed label i) (passed-somewhere? passed label i) (never-tested? p (list-ref (car e) 5)))))
                       (signature-params s) (caddr (car e)) (iota (length (signature-params s)))))
                (if (not (equal? params (signature-params s)))
                    (begin (set! wrong? #t) (table-set! signatures label (make-signature params (signature-result? s) '())))))
              functions)
    (if wrong? (begin (settle!) (again))))
  signatures)

;; The parts of a body that a leaf has: a (stop) is where it stops for more than an error in an operation.
(define (part-in-leaf t)
  (case (car t)
    ((let) (if (ends-leaf? (caddr t)) '(stop) (node4 'let (cadr t) (caddr t) (part-in-leaf (cadddr t)) '())))
    ((do) (cond ((for-segments? (cadr t)) (part-in-leaf (caddr t))) ((ends-leaf? (cadr t)) '(stop)) (else (list 'do (cadr t) (part-in-leaf (caddr t))))))
    ((if) (if (ends-leaf-if? (cadr t)) '(stop) (list 'if (cadr t) (part-in-leaf (caddr t)) (part-in-leaf (cadddr t)))))
    ((call) (if (or (exact-procedure? (caddr t)) (not (leaf-callee (caddr t)))) '(stop) (list 'call (cadr t) (caddr t) (cadddr t) (part-in-leaf (list-ref t 4)))))
    ((tail) (if (or (exact-procedure? (cadr t)) (fails? t) (not (leaf-callee (cadr t)))) '(stop) t))
    ((join) (list 'join (cadr t) (caddr t) (part-in-leaf (cadddr t)) (part-in-leaf (list-ref t 4))))
    ((loop) (list 'loop (cadr t) (caddr t) (cadddr t) (part-in-leaf (list-ref t 4))))
    (else t)))

;; Functions that programs call are compiled apart from these: they have only words.
(define (for-programs? label) (and (divided?) (table-has? linked-names label)))

;; Is all that t does with x arithmetic on doubles, which does not test it? Then x can be a double from the start, in the segments, too. (If the usual call returns something else, as unsafe
;; code may do that then never comes to the arithmetic, x is any double.)
(define (only-computes-with? x t)
  (define computes? #f)
  (define (other-use? s)
    (cond ((atom? s) (eq? s x))
          ((or (eq? (car s) 'quote) (not (memq x (cdr s)))) #f)
          ((or (and (flonum-op? (car s)) (not (eq? (car s) '%promised-flonum))) (and (memq (car s) flonum-stores) (not (memq x (list-head (cdr s) 2))))) (set! computes? #t) #f)
          (else #t)))
  (and (not (some-part? (lambda (t)
                          (case (car t)
                            ((let) (other-use? (caddr t)))
                            ((do if) (other-use? (cadr t)))
                            ((call) (or (eq? (caddr t) x) (and (pair? (caddr t)) (memq x (caddr t))) (memq x (cadddr t))))
                            ((tail) (or (eq? (cadr t) x) (and (pair? (cadr t)) (memq x (cadr t))) (memq x (caddr t))))
                            ((loop) (memq x (cadddr t)))
                            ((return goto) (memq x (cdr t)))
                            (else #f)))
                        t))
       computes?))
(define (results-as-doubles! procs)      ; of leaves
  (for-each (lambda (p)
              (some-part? (lambda (t)
                            (if (and (eq? (car t) 'call) (cadr t) (returns-double? leaf-signatures (caddr t)) (only-computes-with? (cadr t) (list-ref t 4)))
                                (set-var-info! (cadr t) #t))
                            #f)
                          (list-ref p 5)))
            procs))

;; To be called when the direct functions and leaves are known. What is a leaf depends on what is a double, too: a double that is returned takes no box.
(define (find-doubles! procs)
  (define refused '())                   ; labels of functions that cannot be what they must be with their signature
  ;; A last call finds only the places for words in memory that the function has got itself (`direct-callee?'), and has fewer if some of its arguments are doubles.
  (define (words-passed label) (let ((s (table-ref direct-signatures label #f))) (- (direct-args-of label) (if s (length (filter (lambda (x) x) (signature-params s))) 0))))
  (define (needs-more-places? label)
    (define places (max args-in-registers (words-passed label)))
    (some-part? (lambda (t) (and (eq? (car t) 'tail) (direct-callee? (cadr t) #t label) (> (words-passed (cadr (cadr t))) places)))
                (list-ref (assoc-proc label) 5)))
  (define (assoc-proc label) (car (filter (lambda (p) (eq? (cadr p) label)) procs)))
  (define (of-flonums procs) (filter (lambda (p) (and (has-flonums? p) (not (for-programs? (cadr p))))) procs))
  (define (leaf-functions)
    (append-map (lambda (p)
                  (let ((l (table-ref leaf-table (cadr p) #f)))
                    (if (or (not l) (memq (cadr p) refused)) '()
                        (begin (set! leaf-order (leaf-facts-order l))
                               (let ((part (part-in-leaf (list-ref p 5)))) (set! leaf-order #f) (list (cons p part)))))))
                (of-flonums procs)))
  (define (direct-functions)
    (append-map (lambda (p)
                  (if (or (not (memq (direct-version (cadr p)) '(entry inner))) (memq (cadr p) refused)) '()
                      (begin (look-for-doubles! (cadr p) (list-ref p 5))
                             (if doubles-stop? '() (list (cons p (reached (list-ref p 5))))))))
                (of-flonums procs)))
  (forget-signatures!)
  (when (any has-flonums? procs)
    (find-flonums-passed! procs)
    (let again ()
      (set! direct-signatures (find-signatures (direct-functions) #f))
      (let ((none (filter needs-more-places? (table-keys direct-signatures))))
        (when (pair? none) (set! refused (append none refused)) (again))))
    (set! refused '())
    (when leaves?
      (let again ()
        (set! leaf-signatures (make-table))
        (set! boxes-at-returns? #f)      ; for now, as if all could return doubles
        (find-leaves! procs)
        (set! boxes-at-returns? #t)
        (let ((signatures (find-signatures (leaf-functions) #t)))
          (set! leaf-signatures signatures)
          (find-leaves! procs)
          (let ((none (filter (lambda (label) (not (table-has? leaf-table label))) (table-keys signatures))))
            (when (pair? none) (set! refused (append none refused)) (again))))))
    (results-as-doubles! procs))
  (find-boxing! procs))
