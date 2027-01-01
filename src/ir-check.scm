;; Is this a program in the language of docs/IR.md? For people changing the
;; compiler: it always runs after the last pass, and takes no noticeable time. It
;; reads like the grammar.
;;
;; Checked: the shape of everything; that variables are bound once, before their
;; use, on every path; that direct calls, closures and gotos give their targets
;; what these expect; that variables said to hold flonums always do, or else hold
;; numbers that are never needed except as doubles. If places.scm says that a parameter, a result, a captured or a global variable
;; always holds a flonum, that is proved again: by looking at all that is stored there.

(define (check-program program . port)   ; where to write what is wrong, else stderr
  (define report (if (pair? port) (car port) stderr))
  (define (low? p) (eq? (car p) 'low))
  (check-operations)
  (let ((procs (make-table)) (count 0))
    (define (wrong what . where)
      (set! count (+ count 1))
      (write-string "IR error: " report) (write-string what report)
      (for-each (lambda (x) (write-string " " report) (write-limited (ir->datum x) report 4 12)) where)
      (newline report))
    (for-each (lambda (p)
                (if (table-ref procs (cadr p) #f) (wrong "two procedures named" (cadr p)))
                (table-set! procs (cadr p) p))
              (remove low? (cddr program)))
    (for-each (lambda (s)
                (let ((p (and (symbol? (cdr s)) (table-ref procs (cdr s) #f))))
                  (if (not (or (pair? (cdr s)) (and p (= (list-ref p 4) 0)) (runtime-procedure? (cdr s))))
                      (wrong "a static variable without its procedure" s))))
              (cadr program))
    (if (not (table-ref procs '%main #f)) (wrong "no %main"))
    (for-each (lambda (p) (if (low? p) (check-low-procedure p wrong) (check-procedure p procs wrong)))
              (cddr program))
    (if (> count 0) (error "errors in the intermediate representation:" count))))

(define (check-procedure proc procs wrong)
  (match proc
    ((_ name params rest? nfree body info)
     (let ((flonums (list-ref info 4)) (bound (make-table)) (doubles (make-table)))

       (define (complain what . where) (apply wrong (cons (string-append (symbol->string name) ": " what) where)))

       ;; What places.scm says of flonums.
       (define (claimed? slot) (always-flonum? slot))
       (define (stored! slot a scope where) (if (and (claimed? slot) (not (flonum-value? a scope))) (complain "a place for flonums gets" a where)))
       (define (all-stored! slots atoms scope where) (for-each (lambda (s a) (stored! s a scope where)) slots atoms))
       (define (notes-of label) (table-ref procedure-notes label #f))
       (define (claimed-value? s) (claimed-flonum? name s))
       (define (filter-by p? l of) (map car (filter (lambda (e) (p? (cdr e))) (map cons l of))))
       (define (with-claim x s scope) (if (and x (claimed-value? s)) (cons (list 'flonum x) scope) scope))
       (define (returned! s scope)       ; s: an atom, or the procedure whose result this is
         (let ((k (notes-of name)))
           (if (and k (claimed? (notes-result k)) (not (if (and (pair? s) (eq? (car s) 'known)) (or (never-returns? (cadr s)) (claimed-value? s) (seen-not-to-return? s))
                                                           (flonum-value? s scope))))
               (complain "said to return flonums, but returns" s))))
       (define (seen-not-to-return? f) (let ((k (notes-of (cadr f)))) (and k (eq? (slot-fact (notes-result k)) 'none))))
       (define (called-by-anybody label)
         (let ((k (notes-of label))) (if (and k (any claimed? (notes-params k))) (complain "a value, but its parameters are said to be flonums:" label))))

       ;; scope: the variables and labels that can be used here
       (define (bind x scope)
         (cond ((not x) scope)
               ((not (var? x)) (complain "not a variable:" x) scope)
               (else (if (table-ref bound (var-id x) #f) (complain "bound twice:" x))
                     (table-set! bound (var-id x) #t)
                     (cons x scope))))
       (define (bind-all l scope) (fold-left (lambda (scope x) (bind x scope)) scope l))

       (define (atom a scope)
         (cond ((var? a)
                (if (not (memq a scope)) (complain "used where it is not bound:" a))
                (if (table-ref doubles (var-id a) #f) (complain "maybe a fixnum, converted, but needed as it is:" a)))
               ((and (pair? a) (eq? (car a) 'quote)))
               ((and (pair? a) (eq? (car a) 'proc)) (called-by-anybody (cadr a)) (target (cadr a) 0 a))
               (else (complain "not an atom:" a))))
       (define (atoms l scope) (for-each (lambda (a) (atom a scope)) l))

       ;; A procedure of the program with n captured variables. Returns it, or #f.
       (define (target label n where)
         (let ((p (table-ref procs label #f)))
           (cond (p (if (not (= n (list-ref p 4))) (complain "wrong number of captured variables:" where)) p)
                 ((and (= n 0) (runtime-procedure? label)) #f)
                 (else (complain "no such procedure:" where) #f))))

       (define (count= l n where) (if (not (= (length l) n)) (complain "wrong number of operands:" where)))
       (define (index i where)
         (if (not (and (fixnum? i) (<= 0 i) (< i nfree))) (complain "no such captured variable:" where)))

       (define (operation s scope)
         (cond
          ((or (var? s) (not (pair? s))) (atom s scope))
          (else
           (case (car s)
             ((quote proc) (atom s scope))
             ((free) (index (cadr s) s))
             ((self) (count= s 1 s))
             ((global %global) (if (not (symbol? (cadr s))) (complain "not a name:" s)))
             ((set-global!) (count= s 3 s) (atom (caddr s) scope)
              (if (table-ref global-slots (cadr s) #f) (stored! (table-ref global-slots (cadr s) #f) (caddr s) scope s)))
             ((closure) (target (cadr s) (length (cddr s)) s) (atoms (cddr s) scope) (if (not (table-has? only-called (cadr s))) (called-by-anybody (cadr s)))
              (if (notes-of (cadr s)) (all-stored! (notes-free (notes-of (cadr s))) (cddr s) scope s)))
             ((closure-set!) (count= s 4 s) (atom (cadr s) scope) (atom (cadddr s) scope)
              (if (not (fixnum? (caddr s))) (complain "not an index:" s)))
             ((cell cell-ref) (count= s 2 s) (atoms (cdr s) scope))
             ((cell-set!) (count= s 3 s) (atoms (cdr s) scope))
             (else
              (let ((p (primitive (car s))))
                (cond ((not p) (complain "no such operation:" s))
                      ((primitive-flag? p 'low) (complain "only for low-level procedures:" s))
                      ((primitive-args p) (count= (cdr s) (primitive-args p) s)))
                (cond ((typed-parameters (car s)) =>
                       (lambda (params)
                         (for-each (lambda (p a) (if (double-parameter? p) (number a scope) (atom a scope)))
                                   params (cdr s))))
                      ((memq (car s) flonum-stores) (atoms (list-head (cdr s) 2) scope) (flonum (cadddr s) scope s))
                      ((eq? (car s) '%record-with-flonums)
                       (let ((words (- (length (cddr s)) (cadr (cadr s)))))
                         (atoms (list-head (cddr s) words) scope)
                         (for-each (lambda (a) (flonum a scope s)) (list-tail (cddr s) words))))
                      ((memq (car s) '(%flcomplex %flmagnitude %flquotient-real %flquotient-imag))
                       (for-each (lambda (a) (flonum a scope s)) (cdr s)))
                      ((computes-doubles? s scope) (for-each (lambda (a) (number a scope)) (cdr s)))
                      ;; It believes places.scm, and so it can only stand where that has said it.
                      ((eq? (car s) '%flonum) (flonum (cadr s) scope s))
                      (else (atoms (cdr s) scope)))))))))
       (define (number a scope)           ; needed only as a double
         (if (not (and (var? a) (memq a scope))) (atom a scope)))
       (define (flonum a scope where)    ; stored as a raw double
         (number a scope)
         (if (not (flonum-value? a scope)) (complain "a raw double, but maybe no flonum:" a where)))
       (define (computes-doubles? s scope)
         (or (memq (car s) '(%fl+ %fl- %fl* %fl/ %fl= %fl< %fl> %fl<= %fl>= %promised-flonum %any-order))
             (and (memq (car s) '(+ - * %negate / = < > <= >=)) (any (lambda (a) (flonum-value? a scope)) (cdr s)))))

       (define (condition c scope)
         (operation c scope)
         (if (and (pair? c) (not (op-flag? (car c) 'test))) (complain "not a test:" c)))

       (define (callee f args scope)
         (atoms args scope)
         (cond ((and (pair? f) (eq? (car f) 'known))
                (atoms (cddr f) scope)
                (let ((p (table-ref procs (cadr f) #f)))
                  (cond ((and (not p) (eq? (cadr f) '%trap)) (count= args 3 (cons f args)))      ; in a module
                        ((not p)
                         (cond ((runtime-procedure? (cadr f)) (count= args (cadr (assq (cadr f) runtime-procedures)) (cons f args)))
                               ((not (global-linked? (global-info (cadr f)))) (complain "no such procedure:" f))
                               (else     ; one of the library
                                (let ((e (global-value (global-info (cadr f)))))
                                  (when (lambda-form? e)
                                    (if (split? e) (complain "it has clauses, so only its value can be called:" f))
                                    (count= args (length (caddr e)) (cons f args)))))))
                        (else
                         (count= args (length (caddr p)) (cons f args))
                         (if (notes-of (cadr f)) (all-stored! (notes-params (notes-of (cadr f))) args scope f))
                         (if (not (eq? (> (list-ref p 4) 0) (pair? (cddr f))))
                             (complain "closure missing, or not needed:" f))))))
               ((and (pair? f) (eq? (car f) 'unchecked)) (count= f 2 f) (atom (cadr f) scope))
               (else (atom f scope))))

       ;; x is about to hold the value of s. Besides its variables, a scope tells
       ;; what tests have shown: (flonum x).
       (define (holds x s scope)
         (cond ((not (and (var? x) (memq x flonums))))
               ((flonum-value? s scope))
               ((and (pair? s) (memq (car s) '(+ - * %negate /))) (table-set! doubles (var-id x) #t))
               (else (complain "said to hold a flonum, but gets" x s))))
       (define (flonum-value? s scope)
         (cond ((var? s) (or (and (memq s flonums) (not (table-ref doubles (var-id s) #f))) (member (list 'flonum s) scope)))
               ((eq? (car s) 'quote) (flonum? (cadr s)))
               ((memq (car s) '(+ - * %negate /)) (any (lambda (a) (flonum-value? a scope)) (cdr s)))
               (else (let ((p (primitive (car s)))) (and p (eq? (primitive-result p) 'flo))))))
       ;; After s has succeeded, operands that must be flonums are known to be.
       (define (succeeded s scope)
         (let ((e (and (pair? s) (if (eq? (car s) '%promised-flonum) '((flo)) (table-ref checked-operations (car s) #f)))))
           (if (not e) scope
               (let loop ((l (cdr s)) (wanted (car e)) (scope scope))
                 (cond ((or (null? l) (null? wanted)) scope)
                       (else (loop (cdr l) (cdr wanted)
                                   (if (eq? (car wanted) 'flo) (cons (list 'flonum (car l)) scope) scope))))))))
       (define (shown c scope)
         (if (and (pair? c) (eq? (car c) 'flonum?)) (cons (list 'flonum (cadr c)) scope) scope))

       ;; By label: the (flonum x) that hold at every goto seen so far.
       (define shown-at (make-table))
       (define (flonums-known scope) (filter (lambda (e) (and (pair? e) (eq? (car e) 'flonum))) scope))

       (define (jump t scope)             ; labels are in the scope as (label params)
         (let ((l (assq (cadr t) (filter pair? scope))) (known (flonums-known scope)))
           (table-set! shown-at (label-id (cadr t))
             (filter (lambda (f) (member f known)) (table-ref shown-at (label-id (cadr t)) known)))
           (cond ((not l) (complain "goto a label out of scope:" t))
                 (else (count= (cddr t) (length (cadr l)) t)
                       (if (= (length (cddr t)) (length (cadr l))) (for-each (lambda (x a) (holds x a scope)) (cadr l) (cddr t)))))
           (atoms (cddr t) scope)))

       (define (walk t scope)
         (match t
           (('let x s rest . _) (operation s scope) (holds x s scope) (walk rest (with-claim x s (bind x (succeeded s scope)))))
           (('do s rest . _) (operation s scope) (walk rest (succeeded s scope)))
           (('call x f args rest . _)
            (callee f args scope)
            (if (not (flonum-call? f args (lambda (a) (flonum-value? a scope))))   ; see improve.scm
                (holds x '(call) scope))
            (walk rest (with-claim x f (bind x scope))))
           (('tail f args . _) (callee f args scope) (returned! f scope))
           (('return a) (atom a scope) (returned! a scope))
           (('if c a b . _) (condition c scope) (walk a (shown c scope)) (walk b scope))
           (('join j params after body)
            (walk body (cons (list j params) scope))
            (walk after (append (filter (lambda (f) (not (member f scope))) (table-ref shown-at (label-id j) '())) (bind-all params scope))))
           (('loop l params inits body)
            (atoms inits scope)
            (count= inits (length params) (list 'loop l params))
            (if (= (length inits) (length params)) (for-each (lambda (x a) (holds x a scope)) params inits))
            (walk body (cons (list l params) (bind-all params scope))))
           (('goto . _) (jump t scope))
           (_ (complain "not a tail expression:" t))))

       (for-each (lambda (p) (holds p '(call) '())) params)
       (let ((k (notes-of name)))
         (walk body (append (if k (map (lambda (p) (list 'flonum p)) (filter-by claimed? params (notes-params k))) '()) (bind-all params '()))))))
    (_ (wrong "not a procedure:" proc))))

;; All that is said about effects, so also check-tests below, relies on the flags in prims.scm: does an operation whose
;; name says that it changes something claim to have no effect? One did, %record-cas!, and a claim was made twice.
(define (check-operations)
  (for-each (lambda (p)
              (let ((name (symbol->string (car p))))
                (if (and (char=? (string-ref name (- (string-length name) 1)) #\!) (or (memq 'pure (cdddr p)) (memq 'fails (cdddr p))))
                    (error "prims.scm: this operation has an effect, and says that it has none:" (car p)))))
            primitive-list))

;; Has `place-tests' (segments.scm) put the tests for space and interrupts where they must be? On each way through
;; the body of a procedure: before the test, nothing is allocated or changed, as it may start again there; and before
;; it calls anything, except for the runtime, it has made one. Loops make one in each turn. So whatever runs forever
;; makes tests. That holds for the IR. In C there are fewer: cut.scm leaves out the first one of a loop, backend-c.scm makes up to four rounds
;; of a tiny one for each (rounds-per-test), and counted.scm up to FAST_ROUNDS. That there is still no way around without a test, and that rounds
;; that take space are not repeated, is what tests/compiler/polls.py looks for in the C.
(define (check-tests label body)
  (define (wrong what t) (error "test for space:" what label (car t)))
  (define (pass s x tested? changed? t)  ; -> changed?
    (if (and (not tested?) (> (operation-cost x s) 0)) (wrong "space taken before it in" t))
    (or changed? (not (repeatable? s))))
  ;; joins: ((label tested? . changed?) ...), of all ways that lead there: is it tested on each, changed on any?
  (let walk ((t body) (tested? #f) (changed? #f) (joins '()))
    (case (car t)
      ((let) (walk (cadddr t) tested? (pass (caddr t) (cadr t) tested? changed? t) joins))
      ((do) (cond ((not (eq? (car (cadr t)) '%test)) (walk (caddr t) tested? (pass (cadr t) #f tested? changed? t) joins))
                  ((or tested? changed?) (wrong (if tested? "twice in" "after a change in") t))
                  (else (walk (caddr t) #t #f joins))))
      ((if) (let ((changed? (pass (cadr t) #f tested? changed? t)))
              (walk (caddr t) tested? changed? joins) (walk (cadddr t) tested? changed? joins)))
      ((join) (let ((ways (cons (cadr t) (cons #t #f))))
                (walk (list-ref t 4) tested? changed? (cons ways joins))
                (walk (cadddr t) (cadr ways) (cddr ways) joins)))
      ((goto) (let ((ways (assq (cadr t) joins)))
                (if ways (set-cdr! ways (cons (and (cadr ways) tested?) (or (cddr ways) changed?))))))
      ((loop) (if (and (not tested?) (> (segment-heap t) 0)) (wrong "space taken before it in" t))
              (walk (list-ref t 4) tested? #t joins))       ; the next turn comes after this one
      ((return) (if (and (not tested?) (> (segment-cost t) 0)) (wrong "space taken before it in" t)))
      ((tail) (if (not (or tested? (and (tests-or-returns? (cadr t)) (not (eq? label '%trap)) (= (segment-cost t) 0)))) (wrong "missing in" t)))
      ((call) (if (not (or tested? (untested-call? t))) (wrong "missing in" t)))
      (else (if (not tested?) (wrong "missing in" t))))))
