;;; eval.scm -- an evaluator for the core language produced by src/expand.scm.
;;;
;;; This is the technique of Marc Feeley and Guy Lapalme, "Using Closures for Code
;;; Generation", Computer Languages 12(1), 1987: an expression is first converted to a procedure
;;; from environments to values, once; running it then involves no analysis at all.
;;; Tail calls, call/cc, errors and garbage collection are inherited from the
;;; system we run on: procedures made here are ordinary procedures.
;;;
;;; The environment is the list of the values of the local variables, innermost
;;; first. Conversion knows it as a list of the variables themselves (records,
;;; unique for each binding), so that a variable becomes an index.
;;;
;;; For debuggers (see debug.scm), an environment also says what its variables are:
;;; below the parameters of a procedure is its description, an `evaluated' record, and
;;; below those of a `let', a `%scope'. And in every frame that the evaluator has on
;;; the stack while something is computed, there is the environment, as the variable
;;; e. There are two ways to fail or wait without a frame, for which there are two
;;; operations, which cost next to nothing:
;;;
;;;     (%blame! e)          if the primitive that follows fails, that is reported
;;;                          to have happened in e, instead of in this file
;;;     (%note-caller! e)    a tail call follows: leave a note on the stack that it was made
;;;                          in e, in place of the note of the previous tail call, if any

(define-record evaluated info)
(define-record %scope names)

(define (eval-core x)
  (%add-disguise! %evaluated-procedure)
  (set! %disguised-frame %evaluated-frame)
  ((%gen x '() #f) '()))

;; Convert expression x, in the scope of the variables `vars'. tail?: is it in tail
;; position of a procedure?
(define (%gen x vars tail?)
  (if (record? x)
      (%gen-local (%variable-index x vars))
      (match x
        (('quote d) (lambda (e) d))
        (('global g) (lambda (e) (%blame! e) (symbol-value g)))
        (('prim op . args) (%gen-primitive op (%gen-all args vars)))
        (('call ('global g) . args) ((if tail? %gen-global-tail-call %gen-global-call) g (%gen-all args vars)))
        (('call f . args) ((if tail? %gen-tail-call %gen-call) (%gen f vars #f) (%gen-all args vars)))
        (('if a b c)
         (let ((a (%gen a vars #f)) (b (%gen b vars tail?)) (c (%gen c vars tail?)))
           (lambda (e) (if (a e) (b e) (c e)))))
        (('let bindings body)
         (let ((scope (%scope-of (map car bindings))))
           (%gen-let (%gen-all (map cadr bindings) vars) scope
                     (%gen body (%extend (map car bindings) scope vars) tail?))))
        (('lambda name params rest? body source)
         (let ((d (make-evaluated (%description-of name params rest? source body))))
           (%gen-lambda (length params) rest? (%gen body (%extend params d vars) #t) d)))
        (('letrec bindings body)
         (let* ((scope (%scope-of (map car bindings))) (vars (%extend (map car bindings) scope vars)))
           (%gen-letrec (%gen-all (map cadr bindings) vars) scope (%gen body vars tail?))))
        (('begin . l) (%gen-begin l vars tail?))
        (('set-local! x v)
         (let ((i (%variable-index x vars)) (v (%gen v vars #f)))
           (lambda (e) (let ((value (v e))) (set-car! (list-tail e i) value)))))
        (('set-global! g v)
         (let ((v (%gen v vars #f)))
           (lambda (e)
             (let ((value (v e)))
               (%blame! e)
               (if (not (symbol-bound? g)) (%warn-of-unbound g))
               (set-symbol-value! g value)))))
        (('specialized x) (%gen x vars tail?))
        (('hint . l) (%gen (last l) vars tail?))
        (_ (error "eval-core: not a core expression:" x)))))

(define (%gen-all l vars) (map (lambda (x) (%gen x vars #f)) l))

;; Assigned, and not defined before: probably a mistake in the name. The compiler warns too.
(define (%warn-of-unbound name)
  (write-string (string-append "warning: unbound variable: " (symbol->string (%without-prefix name)) "\n") stderr))

;;; ---------------------------------------------------------------- Variables

;; What says in the environment what these variables are; or #f, if they are all made
;; by macros, and it is not worth a word.
(define (%scope-of vars)
  (let ((names (map (lambda (v) (%record-word v 1)) vars)))
    (if (any (lambda (n) (eq? n (string->symbol (symbol-name n)))) names) (make-%scope names) #f)))

(define (%extend new scope vars) (append-reverse new (if scope (cons #f vars) vars)))

(define (%variable-index x vars)
  (let loop ((l vars) (i 0))
    (cond ((null? l) (error "eval-core: variable out of scope:" x))
          ((eq? (car l) x) i)
          (else (loop (cdr l) (+ i 1))))))

(define (%gen-local i)
  (case i
    ((0) (lambda (e) (car e)))
    ((1) (lambda (e) (car (cdr e))))
    ((2) (lambda (e) (car (cdr (cdr e)))))
    ((3) (lambda (e) (car (cdr (cdr (cdr e))))))
    (else
     (let ((i (- i 4)))
       (lambda (e) (car (list-tail (cdr (cdr (cdr (cdr e)))) i)))))))

;;; ---------------------------------------------------------------- Sequences and bindings

(define (%gen-begin l vars tail?)
  (if (null? (cdr l))
      (%gen (car l) vars tail?)
      (let ((first (%gen (car l) vars #f)) (rest (%gen-begin (cdr l) vars tail?)))
        (lambda (e) (first e) (rest e)))))

;; Evaluate the expressions of l in environment e, and push the values on new.
(define (%push-values l e new)
  (if (null? l) new (%push-values (cdr l) e (cons ((car l) e) new))))

(define (%gen-let inits scope body)
  (cond ((not (and (pair? inits) (null? (cdr inits))))
         (lambda (e) (body (%push-values inits e (if scope (cons scope e) e)))))
        (scope
         (let ((init (car inits)))
           (lambda (e) (body (cons (init e) (cons scope e))))))
        (else
         (let ((init (car inits)))
           (lambda (e) (body (cons (init e) e)))))))

;; Push a void for each variable, then replace them in order.
(define (%gen-letrec inits scope body)
  (let ((n (length inits)))
    (lambda (e)
      (let loop ((k n) (e (if scope (cons scope e) e)))
        (if (> k 0)
            (loop (- k 1) (cons (void) e))
            (begin
              (let set ((l inits) (i (- n 1)))
                (when (pair? l)
                  (let ((value ((car l) e))) (set-car! (list-tail e i) value))
                  (set (cdr l) (- i 1))))
              (body e)))))))

;;; ---------------------------------------------------------------- Procedures

;; source: the expression it was made from, with its position before it if that is known;
;; or #f. It may be a named let, so the names of the parameters come from the variables.
(define (%description-of name params rest? source body)
  (define (names l)
    (cond ((null? l) '())
          ((and rest? (null? (cdr l))) (%record-word (car l) 1))
          (else (cons (%record-word (car l) 1) (names (cdr l))))))
  (let* ((position (if (and (pair? source) (or (string? (car source)) (not (car source)))) (car source) #f))
         (form (if (and (pair? source) (not (eq? (car source) 'lambda))) (cdr source) source)))
    (vector name (or (%clauses-of body) (names params)) '() position form)))
(define (%clauses-of body)               ; the parameters of each, if this is a `case-lambda': see src/expand.scm
  (match body
    (('if _ _ otherwise) (%clauses-of otherwise))
    (('call ('global '%trap) ('quote 'arity) ('quote (? vector? d)) _) (vector-ref d 1))
    (_ #f)))

;; n parameters, the last of which receives a list if rest? is true. With a
;; fixed, small number of them, the system checks argument counts for us. d: the description,
;; for the environment.
(define (%gen-lambda n rest? body d)
  (define (general e)
    (define (f . args)
      (let loop ((l args) (k n) (new (cons d e)))
        (cond ((and rest? (= k 1)) (body (cons l new)))
              ((and (pair? l) (> k 0)) (loop (cdr l) (- k 1) (cons (car l) new)))
              ((and (null? l) (= k 0)) (body new))
              (else (%trap 'arity f (length args))))))
    f)
  (case (if rest? -1 n)
    ((0) (lambda (e) (lambda () (body (cons d e)))))
    ((1) (lambda (e) (lambda (a) (body (cons a (cons d e))))))
    ((2) (lambda (e) (lambda (a b) (body (cons b (cons a (cons d e)))))))
    ((3) (lambda (e) (lambda (a b c) (body (cons c (cons b (cons a (cons d e))))))))
    ((4) (lambda (e) (lambda (a b c z) (body (cons z (cons c (cons b (cons a (cons d e)))))))))
    (else general)))

;; Calls of a global variable, or of the value of any expression; in tail position with a
;; note. The macro gets the operator, in which f is what the generator was given, and what
;; to do between evaluating the arguments and the call.
(define-macro (%define-call-generator name operator . before)
  `(define (,name f args)
     (match args
       (() (lambda (e) (let ((f ,operator)) ,@before (f))))
       ((a) (lambda (e) (let* ((f ,operator) (a (a e))) ,@before (f a))))
       ((a b) (lambda (e) (let* ((f ,operator) (a (a e)) (b (b e))) ,@before (f a b))))
       ((a b c) (lambda (e) (let* ((f ,operator) (a (a e)) (b (b e)) (c (c e))) ,@before (f a b c))))
       ((a b c d) (lambda (e) (let* ((f ,operator) (a (a e)) (b (b e)) (c (c e)) (d (d e))) ,@before (f a b c d))))
       (_ (lambda (e) (let* ((f ,operator) (args (%values args e))) ,@before (apply f args)))))))
(%define-call-generator %gen-call (f e) (%blame! e))
(%define-call-generator %gen-tail-call (f e) (%blame! e) (%note-caller! e))
(%define-call-generator %gen-global-call (begin (%blame! e) (symbol-value f)) (%blame! e))
(%define-call-generator %gen-global-tail-call (begin (%blame! e) (symbol-value f)) (%blame! e) (%note-caller! e))

(define (%values l e)
  (if (null? l) '() (let ((x ((car l) e))) (cons x (%values (cdr l) e)))))

;;; ---------------------------------------------------------------- Primitives

;; The generator of a primitive takes the converted arguments. Having the
;; operation itself in the code, rather than a procedure to call, matters: this
;; is most of what programs do. (It is a `case', and no table, for the sake of partial
;; evaluation: that can follow it for a known operation.)
(define-macro (%primitive-generators op . groups)
  ;; group: ((parameter ...) op ...)
  `(case ,op
     ,@(append-map
        (lambda (group)
          (let ((params (car group)))
            (map (lambda (op)
                   `((,op)
                      (lambda ,params
                        (lambda (e) (let* ,(map (lambda (p) (list p (list p 'e))) params) (%blame! e) (,op ,@params))))))
                 (cdr group))))
        groups)
     (else #f)))

(define (%primitive-generator op)        ; or #f
  (%primitive-generators op
   (() void eof-object %dynamic)
   ((a) car cdr pair? null? fixnum? bignum? ratio? flonum? char? symbol? string? vector? procedure? record?
        fixnum->flonum flonum->fixnum flsqrt flfloor flonum-high flonum-low
        %special? %special %special-number
        char->integer integer->char string-length vector-length f64vector? f64vector-length
        symbol-value symbol-bound? symbol-name symbol-hash %set-dynamic! %dynamic-binding)
   ((a b) cons set-car! set-cdr! eq? + - * / = < > <= >= quotient remainder
          bitwise-and bitwise-or bitwise-xor shift-left shift-right wrap+ wrap- wrap*
          %sum-fits? %difference-fits? %product-fits? %wrap+ %wrap- %wrap* %root? %index? %vector-index? %bytes-index?  ; src/arithmetic.scm, src/r7rs.scm
          make-flonum byte-ref vector-ref f64vector-ref set-symbol-value! %record? %record-ref)
   ((a b c) byte-set! vector-set! f64vector-set! %record-set!)))

;; Make op an operation that calls the procedure f. For the REPL, whose users can
;; add operations written in C.
(define %added-primitives (make-table))
(define (%add-primitive! op f)
  (table-set! %added-primitives op (lambda args (%gen-tail-call (lambda (e) f) args))))

(define (%gen-primitive op args)
  (cond ((%primitive-generator op) => (lambda (generator) (apply generator args)))
        ((eq? op '%negate) (let ((x (cadr args))) (lambda (e) (let ((x (x e))) (%blame! e) (- x)))))
        ((assq op '((%fx+ . +) (%fx- . -) (%fx* . *) (%fx= . =) (%fx< . <) (%fx> . >) (%fx<= . <=) (%fx>= . >=)    ; the checks
                    (%fxand . bitwise-and) (%fxor . bitwise-or) (%fxxor . bitwise-xor)                             ; do no harm
                    (%shift-left . shift-left) (%shift-right . shift-right)
                    ;; in code after (declare (not safe)): src/declare.scm
                    (%fl+ . +) (%fl- . -) (%fl* . *) (%fl/ . /) (%fl= . =) (%fl< . <) (%fl> . >) (%fl<= . <=) (%fl>= . >=)
                    (%flsqrt . flsqrt) (%flfloor . flfloor) (%fixnum->flonum . fixnum->flonum) (%fxquotient . quotient) (%fxremainder . remainder)
                    (%car . car) (%cdr . cdr) (%set-car! . set-car!) (%set-cdr! . set-cdr!)
                    (%element . vector-ref) (%set-element! . vector-set!) (%vector-length . vector-length)
                    (%byte . byte-ref) (%set-byte! . byte-set!) (%string-length . string-length)
                    (%f64-element . f64vector-ref) (%set-f64-element! . f64vector-set!) (%f64vector-length . f64vector-length)
                    (%char->integer . char->integer) (%integer->char . integer->char)))
         => (lambda (checked) (%gen-primitive (cdr checked) args)))
        ((memq op '(%promised-flonum %any-order)) (car args))              ; whoever uses it checks
        ((memq op '(%unchecked %inlining %uninterrupted)) (lambda (e) #f))
        ((eq? op 'vector) (lambda (e) (%list->vector (%values args e))))
        ((eq? op '%record) (lambda (e) (apply %record (%values args e))))
        ((table-ref %added-primitives op #f) => (lambda (generator) (apply generator args)))
        ((symbol-bound? op) (%gen-global-call op args))      ; made with define-primitive: also a procedure
        ;; C of (tower host), in a library that the compiler runs for a transformer. Constants, and what tells the back end of types, are #f;
        ;; what a module asks of C while it is loaded, with the flag `at-load', is 0.
        ((string-prefix? "%host" (symbol-name op))
         (cond ((string-prefix? "%host-at-load:" (symbol-name op)) (lambda (e) 0))
               ((or (memq op '(%host-set-type %host-set-export %host-watch)) (and (null? args) (not (string-prefix? "%host-call:" (symbol-name op))))) (lambda (e) #f))
               (else (lambda (e) (error "C can be called only in the compiled program:" op)))))
        (else (error "eval-core: unknown primitive:" op))))

;;; ---------------------------------------------------------------- For debuggers

;; What debug.scm needs to know about procedures and frames of ours. First, given the
;; result of %closure-parts: #f, or (description . captured variables).
(define (%evaluated-procedure parts)
  (and (%evaluator? (vector-ref parts 0))
       (let ((d (%part-named 'd parts)))
         (and (evaluated? d) (cons (evaluated-info d) (%environment-variables (%part-named 'e parts)))))))
(define (%part-named name parts)         ; the value of a captured variable, or #f
  (let loop ((names (vector-ref (vector-ref parts 0) 2)) (i 1))
    (cond ((null? names) #f) ((eq? (car names) name) (vector-ref parts i)) (else (loop (cdr names) (+ i 1))))))

(define (%evaluator? info)               ; #(info outer), see debug.scm, is never ours
  (and (vector? info) (> (vector-length info) 2) (vector-ref info 3) (string-prefix? "lib/eval.scm" (vector-ref info 3))))

;; Given a frame, as returned by %stack-frame: #f if it is none of ours; #t if it is, but
;; nothing to show; or (call . frame). We may have several frames for one call of a
;; procedure; the first one knows most variables. inner: the call that belongs to the frame
;; before, or #f if that was none of ours. A procedure that was interrupted at its start has no environment yet: we make the one
;; that it was about to make.
;;
;; Of a tail call from one evaluated procedure to another we say nothing: there would be one in
;; each loop.
(define (%evaluated-frame f inner)
  (define (saved-e)
    (let ((e (assq 'e (%saved-variables f)))) (if e (cdr e) (and (vector-ref f 5) (first-e (%closure-parts (vector-ref f 5)))))))
  (define (first-e parts)
    (let ((d (%part-named 'd parts)) (arguments (map cdr (%saved-variables f))))
      (and (evaluated? d)
           (append-reverse (if (= (length arguments) (length (%parameter-names (vector-ref (evaluated-info d) 1)))) arguments '())
                           (cons d (%part-named 'e parts))))))
  (let* ((info (vector-ref f 0)) (note? (not (vector-ref f 1)))
         (e (cond ((or (pair? info) (null? info)) info) ((%evaluator? info) (saved-e)) (else (void))))
         (call (%innermost-call e)))
    (cond ((void? e) #f)
          ((or (not call) (eq? call inner) (and note? inner)) #t)
          (else (cons call (make-frame (evaluated-info (car call)) (%environment-variables e)))))))

;; The part of an environment that starts with the description of the innermost
;; procedure. There is only one such pair for each call.
(define (%innermost-call e)
  (cond ((not (pair? e)) #f) ((evaluated? (car e)) e) (else (%innermost-call (cdr e)))))

;; The variables in an environment as ((name . value) ...): those of the innermost
;; procedure first, then those of the ones around it. What is shadowed is left out.
(define (%environment-variables e)
  ;; values: those since the last description, in the order of its names; more may follow, of
  ;; variables made by macros. mine: variables of the same procedure; inner: of those inside.
  (let loop ((e e) (values '()) (mine '()) (inner '()))
    (cond ((not (pair? e)) (append inner mine))
          ((or (evaluated? (car e)) (%scope? (car e)))
           (let* ((names (if (%scope? (car e)) (%scope-names (car e)) (%parameter-names (vector-ref (evaluated-info (car e)) 1))))
                  (new (filter (lambda (v) (not (or (assq (car v) mine) (assq (car v) inner)))) (map cons names values)))
                  (mine (append new mine)))
             (if (%scope? (car e))
                 (loop (cdr e) '() mine inner)
                 (loop (cdr e) '() '() (append inner mine)))))
          (else (loop (cdr e) (cons (car e) values) mine inner)))))
(define (%parameter-names p)
  (cond ((null? p) '())
        ((not (pair? p)) (list p))
        ((%clauses? p) '(arguments))     ; before it has chosen one
        (else (cons (car p) (%parameter-names (cdr p))))))
