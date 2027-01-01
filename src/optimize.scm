;; The optimizer: core -> core, for the whole program at once.
;;
;; One simplification pass per global, on demand from the main program, so that
;; unused library code costs nothing. It does the few things that matter:
;; inlining, copy and constant propagation, folding, and dropping dead code.

;; ---- Globals ------------------------------------------------------------------------

(define-record global
  name
  value       ; core expression, simplified once state is done
  defs sets   ; how many (define g ...) and (set! g ...) in the program
  early?      ; may be read before its definition has run
  certain?    ; no: nothing before its definition mentions it, or finds variables by name
  state       ; new, busy, done
  used        ; reached from the main program
  open?       ; a procedure that may be replaced while the program runs: see open-calls?
  linked?     ; a procedure of the library that this module will be linked to: see `lower-module'
  inlined)    ; its description, once it has been inlined somewhere: see `mark-of'

(define globals (make-table))
(define (global-info name)
  (or (table-ref globals name #f)
      (let ((g (make-global name #f 0 0 #f #f 'new #f #f #f #f)))
        (table-set! globals name g)
        g)))

;; Defined exactly once, before it is used, and never assigned: its value is known.
(define (global-fixed? g) (and (= (global-defs g) 1) (= (global-sets g) 0) (not (global-early? g))))
;; (define g h), and h is a procedure that stays: the name h, or #f.
(define (other-name g)
  (let ((v (global-value g)))
    (and (global-fixed? g) (pair? v) (eq? (car v) 'global) (not (eq? (cadr v) (global-name g)))
         (let ((h (global-info (cadr v)))) (and (or (global-procedure? h) (other-name h)) (cadr v))))))
(define (lambda-form? x) (and (pair? x) (eq? (car x) 'lambda)))
(define (global-procedure? g) (and (global-fixed? g) (lambda-form? (global-value g))))
;; Does a call of it go to the procedure we know?
(define (known-global? g) (and (global-procedure? g) (not (global-open? g))))

;; For `tower debug': all calls of procedures of the program look at the global variable,
;; so that traces and breakpoints (lib/advice.scm) see them, and one can replace a procedure
;; while the program runs. What define-record makes is still inlined. A constant or another name for something counts as assigned,
;; or its value would be in the code already when somebody defines it again.
(define open-calls? #f)
(define (stays-open? x)
  (and (lambda-form? x)
       (not (core-any? (lambda (x) (and (pair? x) (eq? (car x) 'prim) (memq (cadr x) '(%record %record?)))) x))))
(define (keep-open! item)
  (when (eq? (car item) 'define)
    (let ((g (global-info (cadr item))) (e (caddr item)))
      (cond ((stays-open? e) (set-global-open?! g #t))
            ((or (constant? e) (and (pair? e) (eq? (car e) 'global))) (set-global-sets! g (+ (global-sets g) 1)))))))

;; A program that modules are loaded into, and such a module: whoever is loaded later may assign what is defined here, so no value
;; of it may be in the code. Calls of its procedures look at the variable, and other variables count as assigned.
(define shared-globals? #f)
(define block-declared? #f)               ; (declare (block)) in the file: as Gambit, its own definitions are its own, unless it assigns them
(define (share-global! item)
  (when (eq? (car item) 'define)
    (let ((g (global-info (cadr item))) (e (caddr item)))
      (cond ((stays-open? e) (set-global-open?! g #t))
            ((not (lambda-form? e)) (set-global-sets! g (+ (global-sets g) 1)))))))

;; A constant that may be duplicated: no identity to preserve, no space used.
(define (small-constant? x)
  (and (constant? x)
       (let ((d (cadr x)))
         (not (or (pair? d) (string? d) (vector? d) (bignum? d) (ratio? d) (%flcomplex? d))))))

;; ---- Walking ---------------------------------------------------------------------------

;; Rebuild a core form with f applied to each direct subexpression.
(define (map-core f x)
  (cond ((not (pair? x)) x)
        (else
         (case (car x)
           ((quote global) x)
           ((set-local! set-global!) (list (car x) (cadr x) (f (caddr x))))
           ((let letrec)
            (let ((bindings (map (lambda (b) (list (car b) (f (cadr b)))) (cadr x))))
              (list (car x) bindings (f (caddr x)))))
           ((lambda)
            (match x (('lambda name params rest? body source)
                      (list 'lambda name params rest? (f body) source))))
           ((prim hint) (cons (car x) (cons (cadr x) (map f (cddr x)))))
           (else (cons (car x) (map f (cdr x))))))))      ; if begin call

(define (for-each-core f x)
  (if (pair? x)
      (case (car x)
        ((quote global) #f)
        ((set-local! set-global!) (f (caddr x)))
        ((let letrec) (for-each (lambda (b) (f (cadr b))) (cadr x)) (f (caddr x)))
        ((lambda) (f (list-ref x 4)))
        ((prim hint) (for-each f (cddr x)))
        (else (for-each f (cdr x))))))

;; Is there a subexpression (not looking inside `quote`) satisfying p?
(define (core-any? p x) (core-any-within? p x #f))
(define (core-any-within? p x part)      ; part: x -> the part of it to look at, or #f
  (let loop ((x x))
    (let ((x (if part (part x) x)))
      (or (and (not (and (pair? x) (eq? (car x) 'begin) (marked? x))) (p x))       ; marks do not count
          (and (pair? x)
               (case (car x)
                 ((quote global) #f)
                 ((set-local! set-global!) (loop (caddr x)))
                 ((let letrec) (or (any (lambda (b) (loop (cadr b))) (cadr x)) (loop (caddr x))))
                 ((lambda) (loop (list-ref x 4)))
                 ((prim hint) (any loop (cddr x)))
                 ((begin) (any loop (if (marked? x) (cddr x) (cdr x))))
                 (else (any loop (cdr x)))))))))

(define (mentions? x vars) (core-any? (lambda (e) (and (record? e) (memq e vars))) x))

;; ---- Untangling letrec --------------------------------------------------------------------

;; Bodies with internal definitions arrive as one big letrec*. Split it so that
;; afterwards `letrec` binds only lambdas and everything else is a `let`.
(define (untangle x)
  (let ((x (map-core untangle x)))
    (if (and (pair? x) (eq? (car x) 'letrec))
        (untangle-letrec (cadr x) (caddr x))
        x)))

(define (untangle-letrec bindings body)
  (let ((lambdas (filter (lambda (b) (lambda-form? (cadr b))) bindings))
        (value (find (lambda (b) (not (lambda-form? (cadr b)))) bindings)))
    (cond ((null? bindings) body)
          ((not value) (list 'letrec bindings body))
          (else
           ;; `value` must be computed now. Bind first the lambdas it needs.
           (let* ((needed (lambdas-needed (list value) lambdas))
                  (rest (filter (lambda (b) (not (or (eq? b value) (memq b needed)))) bindings))
                  (pending (cons (car value)
                                 (map car (filter (lambda (b) (not (lambda-form? (cadr b)))) rest))))
                  (early (filter (lambda (v) (or (mentions? (cadr value) (list v))
                                                 (any (lambda (b) (mentions? (cadr b) (list v))) needed)))
                                 pending)))
             (if (null? early)
                 (let ((inner (list 'let (list value) (untangle-letrec rest body))))
                   (if (null? needed) inner (list 'letrec needed inner)))
                 ;; Something refers to a variable before it has a value: make
                 ;; those variables assigned ones.
                 (list 'let (map (lambda (v) (list v void-constant)) early)
                       (untangle-letrec
                        (map (lambda (b) (if (memq (car b) early)
                                             (list (new-var 'ignored) (list 'set-local! (car b) (cadr b)))
                                             b))
                             bindings)
                        body))))))))

;; The lambdas mentioned, directly or not, by the given bindings.
(define (lambdas-needed from lambdas)
  (let loop ((found '()) (work from))
    (if (null? work)
        (filter (lambda (b) (memq b found)) lambdas)
        (let ((new (filter (lambda (l) (and (not (memq l found)) (mentions? (cadr (car work)) (list (car l)))))
                           lambdas)))
          (loop (append new found) (append new (cdr work)))))))

;; ---- Counting references ----------------------------------------------------------------------

;; Sets var-refs and var-sets, and var-info to the number of plain calls. (It stays `procedure', see note-procedure!.)
(define (count! x)
  (cond ((record? x) (set-var-refs! x (+ (var-refs x) 1)))
        ((pair? x)
         (case (car x)
           ((let letrec) (for-each (lambda (b) (reset-counts! (car b))) (cadr x)))
           ((lambda) (for-each reset-counts! (list-ref x 2)))
           ((set-local!) (set-var-sets! (cadr x) (+ (var-sets (cadr x)) 1)))
           ((call)
            (let ((f (cadr x)))
              (if (and (record? f) (not (eq? (var-info f) 'procedure))) (set-var-info! f (+ (or (var-info f) 0) 1))))))
         (for-each-core count! x))))

(define (reset-counts! v)
  (set-var-refs! v 0) (set-var-sets! v 0) (set-var-info! v 0) (set-var-value! v #f))

;; ---- Simplification ------------------------------------------------------------------------------

(define inline-limit 20)
(define leaf-limit 40)                   ; for procedures that only compute
(define specialize-limit 80)
;; --small: a version of its own only for a call in what is run over and over, a procedure that calls itself.
(define specialize-only-in-loops? #f)
(define specialize-always '())           ; these are worth it outside of loops, too
(define loop-nesting 0)                  ; how many procedures that call themselves we are inside of
(define (simplifying-loop recursive? thunk)
  (if recursive? (set! loop-nesting (+ loop-nesting 1)))
  (let ((result (thunk)))
    (if recursive? (set! loop-nesting (- loop-nesting 1)))
    result))
(define specialize-depth 0)              ; how many specialized calls we are inside of

;; During this pass (var-value v) is #f, or an atom to replace v by, or
;; (inline . lambda) for a procedure called from just one place, or
;; (copy . lambda) for one already simplified, to be copied where it is called.

(define (simplify x)
  (cond ((record? x)
         (let ((v (var-value x)))
           (if v v x)))
        (else
         (case (car x)
           ((quote) x)
           ((global)
            (let ((g (global-info (cadr x))))
              (cond ((and (global-fixed? g) (small-constant? (global-value g))) (global-value g))
                    ((other-name g) => (lambda (h) (simplify (list 'global h))))
                    (else x))))
           ((if) (simplify-if (simplify (cadr x)) (caddr x) (cadddr x)))
           ((begin) (cond ((marked-call? x) (mark-calls (cadr x) (simplify (caddr x))))
                          ((inlined? x) (with-mark (cadr x) (simplify (caddr x))))
                          ((unchecked? x) (simplify-unchecked x))
                          ((inlining? x) (simplify (caddr x)))           ; it has been inlined: the mark was for that
                          (else (simplify-begin (cdr x)))))
           ((lambda)
            (match x (('lambda name params rest? body source)
                      (list 'lambda name params rest? (if (inlining? body) (list 'begin (cadr body) (simplify (caddr body))) (simplify body)) source))))
           ((let)
            (let loop ((b (cadr x)) (kept '()))
              (if (null? b)
                  (finish-let kept (simplify (caddr x)))
                  (loop (cdr b) (bind-variable (caar b) (cadar b) #f kept (caddr x))))))
           ((letrec)
            (let* ((used (filter (lambda (b) (or (> (var-refs (car b)) 0) (> (var-sets (car b)) 0))) (cadr x)))
                   (handed (filter (lambda (b) (handed-on? (car b) (caddr x))) used))
                   (live (filter (lambda (b) (not (memq b handed))) used))
                   (once (filter (lambda (b) (single-call? (car b) (cadr b))) live)))
              (define (simplify-body)      ; none of `handed' mentions another
                (for-each (lambda (b) (set-var-value! (car b) (simplify (cadr b)))) handed)
                (simplify (caddr x)))
              ;; A lone procedure that does not call itself is just a let.
              (if (and (pair? once) (null? (cdr live))
                       (not (mentions? (cadr (car once)) (list (caar once)))))
                  (begin (set-var-value! (caar once) (cons 'inline (cadar once)))
                         (simplify-body))
                  (let ((bindings (simplify-procedures live)))
                    (if (null? bindings)
                        (simplify-body)
                        (list 'letrec bindings (simplify-body)))))))
           ((prim)
            (let ((args (map simplify (cddr x))))
              (if (and (eq? (cadr x) 'vector) (= (constants-at-end args) (length args)) (pair? args)) (list 'call '(global vector-copy) (list 'quote (list->vector (map cadr args))))
                  (simplify-prim (cadr x) args))))
           ((call) (simplify-call (cadr x) (map simplify (cddr x))))
           (else (map-core simplify x))))))

;; (begin (prim %unchecked) e), from src/declare.scm: the mark stays if e is a call of what is not known, or a variable. If e
;; becomes the body of an inlined procedure, it must go: that has not said that its calls are good.
(define (simplify-unchecked x)
  (define e (caddr x))
  (define (unknown? f)
    (cond ((not (record? f)) (not (or (lambda-form? f) (and (eq? (car f) 'global) (known-global? (global-info (cadr f)))))))
          ((not (var-value f)) #t)
          ((and (pair? (var-value f)) (memq (car (var-value f)) '(inline copy))) #f)
          (else (unknown? (var-value f)))))
  (let ((keep? (case (car e)
                 ((call) (unknown? (cadr e)))
                 ((global) (unknown? e))
                 (else (and (marked-call? e) (unknown? (cadr (caddr e)))))))
        (new (simplify e)))
    (if (and keep? (not (constant? new))) (list 'begin (cadr x) new) new)))

;; Of these local procedures the ones to keep, simplified. The others are small, like the global ones that become part of their
;; callers, and are only called: by those that come after them, and by the body.
(define (simplify-procedures l)
  (let loop ((l l) (kept '()))
    (if (null? l) (reverse kept)
        (let* ((v (caar l)) (e (simplifying-loop (mentions? (cadar l) (list v)) (lambda () (simplify (cadar l))))))
          (if (and (only-called? v e) (small? e #f) (not (any (lambda (x) (mentions? x (list v))) (cons e (map cadr kept)))))
              (begin (set-var-value! v (cons 'copy e)) (loop (cdr l) kept))
              (begin (note-procedure! v e) (loop (cdr l) (cons (list v e) kept))))))))
;; We keep v, bound to e. If that is a procedure, `known-procedure?' will say so.
(define (note-procedure! v e) (if (and (lambda-form? e) (= (var-sets v) 0)) (set-var-info! v 'procedure)))

;; Decide what to do with `v`, bound to e in body. Returns the bindings to keep, latest first.
(define (bind-variable v e simplified? kept body)
  (if (and (not simplified?) (single-call? v e))
      (begin (set-var-value! v (cons 'inline e)) kept)
      (let ((e (if simplified? e (simplify e))))
        (cond ((and (= (var-sets v) 0)
                    (or (small-constant? e)
                        (and (record? e) (= (var-sets e) 0))
                        (and (pair? e) (eq? (car e) 'global) (known-global? (global-info (cadr e))))))
               (set-var-value! v e)
               (if simplified? (set-var-info! v 'parameter))
               kept)
              ((and simplified? (only-called? v e) (or (= (var-refs v) 1) (small? e #f)))
               (set-var-value! v (cons 'copy e))
               kept)
              ((and (lambda-form? e) (handed-on? v body)) (set-var-value! v e) kept)
              ((and (= (var-refs v) 0) (= (var-sets v) 0) (droppable? e)) kept)
              (else (note-procedure! v e) (cons (list v e) kept))))))

;; Is v, bound to a lambda, mentioned just once, to give it to somebody? Then the lambda goes there, so that for instance
;; `map', which gives its procedure to %map1, does not hide it. Not into another lambda, and a loop is one: it
;; would be made each time. Else it does not matter when it is made: that does nothing that anybody can see.
(define (handed-on? v body)
  (define (here? x)
    (cond ((record? x) (eq? x v))
          ((lambda-form? x) #f)
          (else (let ((found #f)) (for-each-core (lambda (x) (if (and (not found) (here? x)) (set! found #t))) x) found))))
  (and (= (var-refs v) 1) (= (var-sets v) 0) (eqv-fixnum? (var-info v) 0) (here? body)))

(define (finish-let kept body)
  ;; One variable per let from here on, which also fixes the order. The cell of an assigned variable has to be made after the last call in the
  ;; values that follow: a continuation captured there, and called again, must find a new one (R7RS 4.1.4).
  (define (set? b) (> (var-sets (car b)) 0))
  (define (calls? e) (and (not (lambda-form? e)) (core-any? (lambda (x) (and (pair? x) (eq? (car x) 'call))) e)))
  (define (wrap body b) (list 'let (list b) body))
  (if (or (null? kept) (null? (cdr kept)) (not (any set? kept)))
      (fold-left wrap body kept)
      (let loop ((l kept) (calls-later? #f) (outside '()) (body body))        ; the latest first
        (cond ((null? l) (fold-left wrap body (reverse outside)))
              ((and calls-later? (set? (car l)))
               (let ((new (new-var (var-name (caar l)))))
                 (set-var-refs! new 1)
                 (loop (cdr l) #t (cons (list new (cadar l)) outside) (wrap body (list (caar l) new)))))
              (else (loop (cdr l) (or calls-later? (calls? (cadar l))) (cons (car l) outside) body))))))

(define (only-called? v e)               ; is it a procedure, and all that we do with it is to call it?
  (and (lambda-form? e) (not (list-ref e 3)) (= (var-sets v) 0) (> (var-refs v) 0) (eqv-fixnum? (var-refs v) (var-info v))
       (not (uninterrupted? e))))        ; inside of another, it would lose its declaration, or give it away
(define (uninterrupted? e)               ; a procedure under (declare (not interrupts-enabled)): see declare.scm
  (let ((body (list-ref e 4)))
    (and (inlining? body)
         (let ((rest (caddr body)))
           (and (pair? rest) (eq? (car rest) 'begin) (equal? (cadr rest) '(prim %uninterrupted)))))))
(define (single-call? v e)
  (and (only-called? v e) (= (var-refs v) 1)))
(define (eqv-fixnum? a b) (and (fixnum? a) (= a b)))

(define (droppable? x)
  (or (record? x)
      (case (car x)
        ((quote lambda) #t)
        ((global) (global-fixed? (global-info (cadr x))))
        ((prim) (and (op-droppable? (cadr x)) (every droppable? (cddr x))))
        ((begin) (and (inlined? x) (droppable? (caddr x))))
        (else #f))))

(define (simplify-if test a b)
  (cond ((constant? test) (simplify (if (cadr test) a b)))
        ((and (promised? b) (not (only-looks? test))) (simplify a))
        (else (list 'if test (simplify a) (simplify b)))))

;; (if test e b), where b is the %trap for a promise, src/declare.scm. If the test calls something that has not been inlined, or
;; changes something, then no pass can learn from it. As nobody shall wait for a test that is not made, it goes here.
(define (promised? b)
  (match b (('call ('global '%trap) op . _) (equal? op broken-promise)) (_ #f)))
(define (only-looks? x)
  (or (record? x)
      (case (car x)
        ((quote global) #t)
        ((prim) (and (or (op-flag? (cadr x) 'pure) (op-flag? (cadr x) 'fails)) (every only-looks? (cddr x))))
        ((if) (every only-looks? (cdr x)))
        ((let) (and (every (lambda (b) (only-looks? (cadr b))) (cadr x)) (only-looks? (caddr x))))
        ((begin) (only-looks? (last x)))
        ((call) (and (pair? (cadr x)) (eq? (car (cadr x)) 'global) (or (self? (cadr x) '%trap) (rare-operation? (cadr (cadr x)))) (every only-looks? (cddr x))))
        (else #f))))

(define (simplify-begin l)
  (let loop ((l l) (kept '()))
    (let ((e (simplify (car l))))
      (cond ((null? (cdr l)) (make-begin (reverse (cons e kept))))
            ((droppable? e) (loop (cdr l) kept))
            (else (loop (cdr l) (cons e kept)))))))

;; Of a marked call we may have made anything. If it was one of a library procedure, and was
;; inlined, then the calls in there are seen as coming from this line.
(define (mark-calls mark x)
  (cond ((or (not (pair? x)) (marked-call? x)) x)
        ((inlined? x)                    ; the line of the call belongs to whoever is outside, once
         (list 'begin (if (null? (cdddr (cadr x))) (append (cadr x) (cddr mark)) (cadr x)) (mark-calls mark (caddr x))))
        ((eq? (car x) 'call) (list 'begin mark (map-core (lambda (x) (mark-calls mark x)) x)))
        (else (map-core (lambda (x) (mark-calls mark x)) x))))

;; When the body of a procedure of the program takes the place of a call, it gets a mark: when something fails in
;; there, or calls, the backtrace shows the procedure too. The mark makes no code, and nobody shall take it for
;; something that the program does. This is the one for a global procedure, or #f.
(define (mark-of g)
  (or (global-inlined g)
      (let ((e (global-value g))) (if (of-record? e) #f (begin (set-global-inlined! g (new-mark e)) (global-inlined g))))))
(define (new-mark e)
  (let ((source (list-ref e 5)))
    (if (or (not (pair? source)) (not (car source)) (string-prefix? "lib/" (car source))) #f
        (list 'prim '%inside (list 'quote (make-inlinee (description-of e) #f))))))
;; Did define-record make it? It fails in its own name, which says enough.
(define (of-record? e)
  (match (list-ref e 4)
    (('if ('prim '%record? . _) ('prim . _) ('call '(global %trap) . _)) #t)
    (('prim (or '%record '%record?) . _) #t)
    (_ #f)))
(define-record inlinee description info)  ; info: the same as static data, in the image being made
(define (with-mark mark x)
  (if (harmless? x) x (list 'begin mark x)))
(define (harmless? x)                    ; does it neither fail nor call?
  (or (record? x)
      (case (car x)
        ((quote global lambda) #t)
        ((prim) (and (op-flag? (cadr x) 'pure) (every harmless? (cddr x))))
        ((if) (and (harmless? (cadr x)) (harmless? (caddr x)) (harmless? (cadddr x))))
        (else #f))))
(define (description-of e)               ; of a lambda, as in lib/debug.scm
  (define (names l) (cond ((null? l) '()) ((and (null? (cdr l)) (list-ref e 3)) (car l)) (else (cons (car l) (names (cdr l))))))
  (list (and (cadr e) (ordinary-symbol (cadr e))) (names (map name-for-people (caddr e))) '() (car (list-ref e 5)) #f))

;; gcc needs half a minute for code that makes a list of 3000 elements, one after the other, and more than seven for 10000. So the last arguments, if they are more than 50 constants,
;; are a new list made from a constant vector. That is what a table in a program looks like: (u16vector 1 2 3 ...). (Not from a constant list: such a loop we would run ourselves.)
(define most-single-constants 50)
(define (constants-at-end args)          ; how many, if they are too many; else 0
  (if (let more? ((l args) (n 0)) (and (pair? l) (or (> n most-single-constants) (more? (cdr l) (+ n 1)))))
      (let ((n (let count ((l (reverse args)) (n 0)) (if (and (pair? l) (constant? (car l))) (count (cdr l) (+ n 1)) n)))) (if (> n most-single-constants) n 0))
      0))
(define (arguments->list args)           ; an expression that makes a list of them
  (let* ((n (constants-at-end args)) (others (- (length args) n)))
    (fold-right (lambda (a l) (list 'prim 'cons a l))
                (if (= n 0) ''() (list 'call '(global vector->list) (list 'quote (list->vector (map cadr (list-tail args others))))))
                (list-head args others))))
(define (simplify-call f args)
  (if (= (constants-at-end args) 0) (simplify-short-call f args)
      (list 'call '(global apply) f (arguments->list args))))
(define (simplify-short-call f args)
  (cond ((record? f)
         (let ((v (var-value f)))
           (cond ((not v) (cons 'call (cons f args)))
                 ((and (pair? v) (eq? (car v) 'inline))
                  (let ((e (cdr v)))
                    (if (= (length args) (length (caddr e)))
                        (apply-lambda e args #f)
                        (cons 'call (cons (simplify e) args)))))
                 ((and (pair? v) (eq? (car v) 'copy))
                  (if (= (length args) (length (caddr (cdr v))))
                      (apply-lambda (counted-copy (cdr v)) args (new-mark (cdr v)))
                      (cons 'call (cons (cdr v) args))))
                 ((and (eq? (var-info f) 'parameter) (wrong-number? v args)) (arity-error v args))
                 (else (simplify-call v args)))))
        ((and (lambda-form? f) (not (list-ref f 3)) (= (length args) (length (caddr f))))
         (apply-lambda f args #f))
        ;; Most procedures mention %trap, which is never inlined. To simplify it now, and with it all that shows errors, would
        ;; be too early: what we are in is not finished, so nothing in there could inline it.
        ((or (self? f '%trap) (self? f '%downward)) (cons 'call (cons f args)))    ; the latter: see downward.scm
        ((eq? (car f) 'global)
         (let ((g (global-info (cadr f))))
           (cond ((and (known-global? g) (not (eq? (global-state g) 'busy)))
                  (simplify-global! g)
                  (let* ((e (global-value g)) (all (if (list-ref e 3) (gather-rest args (caddr e)) args)))
                    (cond ((split? e)
                           (let ((x (call-of-clause e args))) (if x (simplify-call (cadr x) (cddr x)) (cons 'call (cons f args)))))
                          ((or (not (= (length all) (length (caddr e)))) (and exact-names (rare-operation? (global-name g))))
                           (cons 'call (cons f args)))
                          ((small? e (global-name g)) (apply-lambda (counted-copy e) all (mark-of g)))
                          ((worth-specializing? e (global-name g) all)
                           (set! specialize-depth (+ specialize-depth 1))
                           (let ((x (apply-lambda (counted-copy e) all (mark-of g))))
                             (set! specialize-depth (- specialize-depth 1))
                             x))
                          (else (cons 'call (cons f args))))))
                 (else (cons 'call (cons (simplify f) args))))))
        (else (cons 'call (cons (simplify f) args)))))

;; An inlined procedure may call its parameter in several ways, of which only some fit the procedure that
;; we now know it to be: as `call-with-values' does with its consumer. The others are errors if they are
;; reached. That is not for sure, so nobody should be warned of a wrong call.
(define (wrong-number? f args)
  (and (pair? f) (eq? (car f) 'global)
       (let ((g (global-info (cadr f)))) (and (known-global? g) (not (takes? (global-value g) args))))))
(define (arity-error f args)
  (make-begin (append (filter (lambda (a) (not (droppable? a))) args)
                      (list (list 'call '(global %trap) ''arity f (list 'quote (length args)))))))

;; Is it a (case-lambda ...) whose clauses are global procedures, from `split-clauses'? Nothing in there is to be simplified.
(define (split? e)
  (and (lambda-form? e) (list-ref e 3) (split-body? (list-ref e 4))))
;; Its first clause that fits these arguments, called with them; or #f.
(define (call-of-clause e args)
  (let loop ((params (clause-lists (case-description (list-ref e 4)))) (x (list-ref e 4)))
    (cond ((null? params) #f)
          ((fits? (car params) args) (cons 'call (cons (cadr (caddr x)) (arguments-for (car params) args))))
          (else (loop (cdr params) (cadddr x))))))
(define (fits? params args)
  (cond ((pair? params) (and (pair? args) (fits? (cdr params) (cdr args)))) ((null? params) (null? args)) (else #t)))
(define (arguments-for params args)
  (cond ((pair? params) (cons (car args) (arguments-for (cdr params) (cdr args))))
        ((null? params) '())
        (else (gather-rest args '(rest)))))
;; Can a lambda be called with these arguments?
(define (takes? e args)
  (let ((d (case-description (list-ref e 4))))
    (if d (any (lambda (params) (fits? params args)) (clause-lists d))
        (let ((n (- (length (caddr e)) (if (list-ref e 3) 1 0))))
          ((if (list-ref e 3) >= =) (length args) n)))))

;; ((lambda (x ...) body) arg ...) with simplified args. The mark, or #f, is only for the body: the arguments are the caller's.
(define (apply-lambda e args mark)
  (let loop ((params (caddr e)) (args args) (kept '()))
    (if (null? params)
        (finish-let kept (let ((x (simplify (list-ref e 4)))) (if mark (with-mark mark x) x)))
        (loop (cdr params) (cdr args)
              (bind-variable (car params) (car args) #t kept (list-ref e 4))))))

;; Arguments for a rest parameter become one, a list. No change if there are too few.
(define (gather-rest args params)
  (let ((n (- (length params) 1)))
    (if (< (length args) n) args
        (append (list-head args n)
                (list (fold-right (lambda (a l) (list 'prim 'cons a l)) ''() (list-tail args n)))))))

;; What is usually done of an operation that is written with tests. Or else no procedure that adds something, or
;; that takes a part of a record, would be small. Of arithmetic with exact numbers (src/arithmetic.scm) it is without what it
;; does if the operands or the result are no fixnums: tests and operations on atoms, at the end the call of
;; the procedure for all cases. Whatever else ends so is the program's own. And without the calls of %trap for
;; wrong operands, of which only the tests are left; the access to a record counts as one operation.
(define (usual-part e)
  (define (atomic? x) (or (record? x) (memq (car x) '(quote global))))
  (define (simple? x)
    (or (atomic? x) (and (eq? (car x) 'prim) (every atomic? (cddr x))) (and (eq? (car x) 'if) (every simple? (cdr x)))))
  (define (unusual? x)
    (match x
      (('call ('global name) . args) (and (rare-operation? name) (every atomic? args)))
      (('if test then x) (and (simple? test) (simple? then) (unusual? x)))
      (('begin ('prim '%inside . _) x) (unusual? x))
      (_ #f)))
  (match e
    (('if _ x (? promised? _)) x)         ; it costs nothing
    (('if ('prim '%record? . _) x ('call '(global %trap) . _)) x)
    (('if _ x (? unusual? _)) (if exact-names (usual-part x) e))
    (('if test x ('call '(global %trap) . (? (lambda (args) (every atomic? args)) _))) (list 'begin test x))
    (_ e)))
(define (any-usual? p e) (core-any-within? p e usual-part))

;; In a procedure after (declare (not inline)) or (inlining-limit n): how much of the usual size may it have, in percent?
(define (inlining-of e)
  (let ((body (if (lambda-form? e) (list-ref e 4) e)))
    (cond ((inlining? body) (cadr (caddr (cadr body))))
          ((and (pair? body) (eq? (car body) 'letrec) (null? (cdr (cadr body)))) (inlining-of (cadr (car (cadr body)))))    ; from `loopify'
          (else 100))))

;; Is e at most this big, with no part that satisfies `bad?`?
(define (within? e budget bad?)
  (let ((percent (inlining-of e)))
    (and (> percent 0) (within-budget? e (if (= percent 100) budget (quotient (* percent budget) 100)) bad?))))
(define (within-budget? e budget bad?)
  (not (any-usual? (lambda (x) (set! budget (- budget 1)) (or (< budget 0) (bad? x))) e)))
(define (self? x name) (and (pair? x) (eq? (car x) 'global) (eq? (cadr x) name)))

;; Worth inlining: small, not recursive, and neither creates closures nor loops.
;; It may be bigger if it calls nothing and allocates nothing: then a call would
;; cost more than the work, and inside its caller the types of things are known. (A
;; call of %trap does not count: it is not made if all goes well.)
(define (small? e name)
  (within? e (if (any-usual? (lambda (x) (and (pair? x) (or (and (eq? (car x) 'call) (not (self? (cadr x) '%trap)))
                                                            (and (eq? (car x) 'prim) (memq (cadr x) '(cons vector %record))))))
                             e)
                 inline-limit
                 leaf-limit)
           (lambda (x) (or (self? x name)
                           (and (pair? x) (or (eq? (car x) 'letrec)
                                              (and (eq? (car x) 'lambda) (not (eq? x e)))))))))

;; Also worth it: a bigger one, even with loops, that calls a procedure we give
;; it, when we know which. It gets a version of its own, like a C++ template. A procedure defined
;; inside of the caller is known, too: then the version calls that directly.
(define (worth-specializing? e name args)
  (and (< specialize-depth 4)
       (or (not specialize-only-in-loops?) (> loop-nesting 0) (memq name specialize-always)
           (any (lambda (b) (and (small-argument? (cdr b)) (applied-in-loop? e (car b)))) (map cons (caddr e) args)))
       (or (not (list-ref e 3)) (equal? (last args) ''()))      ; (map f l), not (map f l m)
       (any (lambda (b) (and (known-procedure? (cdr b)) (applies? e (car b)))) (map cons (caddr e) args))
       (within? e specialize-limit (lambda (x) (self? x name)))))
(define (known-procedure? x)
  (or (lambda-form? x) (and (record? x) (eq? (var-info x) 'procedure)) (and (pair? x) (eq? (car x) 'global) (known-global? (global-info (cadr x))))))

;; --small has one kind of version outside of loops: of a procedure that calls in a loop of its own what it is given, if that is so
;; small that it becomes part of the loop. Without these some loops with flonums ran three times as long.
(define small-argument-limit 30)        ; measured: with 15 spectral-norm was as slow as without them
(define (small-argument? x)
  (define (small-value? e) (within-budget? e small-argument-limit (lambda (y) #f)))
  (cond ((lambda-form? x) (small-value? x))
        ((and (pair? x) (eq? (car x) 'global)) (and (known-global? (global-info (cadr x))) (small-value? (global-value (global-info (cadr x))))))
        (else #f)))
(define (applied-in-loop? e p)
  (core-any? (lambda (x) (and (pair? x) (eq? (car x) 'letrec)
                              (core-any? (lambda (y) (and (pair? y) (eq? (car y) 'call) (or (eq? (cadr y) p) (memq p (cddr y))))) x)))
             e))
;; Does e call its variable p, or give it to a global procedure that will?
(define (applies? e p)
  (define seen '())                      ; ((variable . depth) ...): it was looked for from there on, in vain so far
  (define (through? e p depth)
    (let ((before (assq p seen)))
      (and (not (and before (<= (cdr before) depth)))
           (begin
             (set! seen (cons (cons p depth) seen))
             (core-any? (lambda (x)
                          (and (pair? x) (eq? (car x) 'call)
                               (or (eq? (cadr x) p)
                                   (and (memq p (cddr x)) (< depth 3) (pair? (cadr x)) (eq? (car (cadr x)) 'global)
                                        (let ((g (global-info (cadr (cadr x)))))
                                          (and (known-global? g)
                                               (= (length (cddr x)) (length (caddr (global-value g))))
                                               (any (lambda (b) (and (eq? (cdr b) p) (through? (global-value g) (car b) (+ depth 1))))
                                                    (map cons (caddr (global-value g)) (cddr x)))))))))
                        e)))))
  (through? e p 0))

;; A copy, with exact counts for the variables inside.
(define (counted-copy e)
  (let ((e (copy-core e))) (count! e) e))

;; ---- Loops ---------------------------------------------------------------------------------------

;; A global procedure that calls itself becomes one that contains a loop:
;;
;;     (define (f p x) ... (f p y) ...)  =>  (define (f p x') (let loop ((x x')) ... (loop y) ...))
;;
;; when these are all tail calls, or when p, which never changes, is a procedure
;; it calls: then f can be specialized for a given p.
(define (loopify name e)
  (let* ((params (caddr e)) (body (list-ref e 4)) (calls '()) (all-tail? #t) (other? #f))
    (define (walk x tail?)
      (cond ((not (pair? x)) #f)
            ((self? x name) (set! other? #t))
            (else
             (case (car x)
               ((if) (walk (cadr x) #f) (walk (caddr x) tail?) (walk (cadddr x) tail?))
               ((begin) (let loop ((l (cdr x)))
                          (walk (car l) (and tail? (null? (cdr l))))
                          (if (pair? (cdr l)) (loop (cdr l)))))
               ((let) (for-each (lambda (b) (walk (cadr b) #f)) (cadr x)) (walk (caddr x) tail?))
               ((letrec) (for-each (lambda (b) (walk (cadr b) #f)) (cadr x)) (walk (caddr x) tail?))
               ((call)
                (if (and (self? (cadr x) name) (= (length (cddr x)) (length params)))
                    (begin (set! calls (cons (cddr x) calls))
                           (if (not tail?) (set! all-tail? #f)))
                    (walk (cadr x) #f))
                (for-each (lambda (a) (walk a #f)) (cddr x)))
               (else (for-each-core (lambda (e) (walk e #f)) x))))))
    (define (fixed? p)
      (and (= (var-sets p) 0)
           (every (lambda (args) (eq? p (cdr (assq p (map cons params args))))) calls)))
    (if (not (list-ref e 3)) (walk body #t))
    (if (or (null? calls) other?
            (not (or all-tail? (any (lambda (p) (and (fixed? p) (applies? e p))) params))))
        e
        (let* ((loop (new-var name))
               ;; Frames show the short name of a procedure in a module (docs/MODULES.md)
               (shown (if (and (cadr e) (string-suffix? (symbol-name (cadr e)) (symbol-name name))) (cadr e) name))
               (varying (filter (lambda (p) (not (fixed? p))) params))
               (outer (map (lambda (p) (if (memq p varying) (copy-var p) p)) params)))
          (define (select args of) ; those for the varying parameters
            (map cdr (filter (lambda (b) (memq (car b) varying)) (map cons of args))))
          (define (redirect x)
            (let ((x (map-core redirect x)))
              (if (and (pair? x) (eq? (car x) 'call) (self? (cadr x) name))
                  (cons 'call (cons loop (select (cddr x) params)))
                  x)))
          (define (marked-as-before x)   ; the procedure around the loop has the same declarations
            (if (uninterrupted? e) (list 'begin (cadr body) (list 'begin '(prim %uninterrupted) x)) x))
          (list 'lambda (cadr e) outer #f
                (marked-as-before
                 (list 'letrec (list (list loop (list 'lambda shown varying #f (redirect body) (list-ref e 5))))
                       (cons 'call (cons loop (select outer params)))))
                (list-ref e 5))))))

;; A copy with fresh variables, without counts.
(define (copy-core x)
  (define (fresh! v) (set-var-type! v (copy-var v)))     ; var-type is free until types.scm
  (define (renamed v) (or (var-type v) v))
  (let copy ((x x))
    (cond ((record? x) (renamed x))
          (else
           (case (car x)
             ((set-local!) (list 'set-local! (renamed (cadr x)) (copy (caddr x))))
             ((begin) (if (marked? x) (list 'begin (cadr x) (copy (caddr x))) (map-core copy x)))
             ((let letrec)
              (for-each (lambda (b) (fresh! (car b))) (cadr x))
              (list (car x) (map (lambda (b) (list (renamed (car b)) (copy (cadr b)))) (cadr x))
                    (copy (caddr x))))
             ((lambda)
              (for-each fresh! (caddr x))
              (list 'lambda (cadr x) (map renamed (caddr x)) (list-ref x 3) (copy (list-ref x 4)) (list-ref x 5)))
             (else (map-core copy x)))))))

;; ---- Folding --------------------------------------------------------------------------------------

(define (small-fixnum? x) (and (fixnum? x) (< -536870912 x 536870912)))

(define (simplify-prim op args)
  (let ((folded (and (every constant? args) (fold-constants op (map cadr args)))))
    (if folded folded (cons 'prim (cons op args)))))

;; Returns a quote form, or #f if op cannot be evaluated now.
(define (fold-constants op l)
  (define (bool x) (if x ''#t ''#f))
  (let ((n (length l)))
    (cond ((and (= n 2) (small-fixnum? (car l)) (small-fixnum? (cadr l)))
           (let ((a (car l)) (b (cadr l)))
             (case op
               ((+) (list 'quote (+ a b)))
               ((-) (list 'quote (- a b)))
               ((* %negate) (list 'quote (* a b)))
               ((= eq?) (bool (= a b)))
               ((<) (bool (< a b)))
               ((>) (bool (> a b)))
               ((<=) (bool (<= a b)))
               ((>=) (bool (>= a b)))
               ((bitwise-and) (list 'quote (bitwise-and a b)))
               ((bitwise-or) (list 'quote (bitwise-or a b)))
               (else #f))))
          ((and (= n 2) (eq? op '-) (eq? (car l) 0) (flonum? (cadr l)))    ; -1.5 is (- 1.5)
           (list 'quote (- 0 (cadr l))))
          ((= n 1)
           (let ((a (car l)))
             (case op
               ((null?) (bool (null? a)))
               ((pair?) (bool (pair? a)))
               ((fixnum?) (bool (fixnum? a)))
               ((flonum?) (bool (flonum? a)))
               ((symbol?) (bool (symbol? a)))
               ((string?) (bool (string? a)))
               ((char->integer) (and (char? a) (list 'quote (char->integer a))))
               ((integer->char) (and (fixnum? a) (<= 0 a 1114111) (list 'quote (integer->char a))))
               ((fixnum->flonum) (and (small-fixnum? a) (list 'quote (fixnum->flonum a))))
               (else #f))))
          (else #f))))

;; ---- The whole program ------------------------------------------------------------------------------

(define (simplify-global! g)
  (if (eq? (global-state g) 'new)
      (begin
        (set-global-state! g 'busy)
        (if (split? (global-value g)) (count! (global-value g))
            (let ((e (simplify-global-value g)))
              (set-global-value! g (if (and (lambda-form? e) (not (global-open? g))) (loopify (global-name g) e) e))))
        (set-global-state! g 'done))))

;; What it is inside of does not count: it is simplified when it is first seen, wherever that is.
(define (simplify-global-value g)
  (let ((outer loop-nesting) (x (global-value g)))
    (set! loop-nesting (if (core-any? (lambda (y) (self? y (global-name g))) x) 1 0))
    (let ((result (simplify-top x)))
      (set! loop-nesting outer)
      result)))
(define (simplify-top x)
  (count! x)
  (simplify x))

;; Note what the item defines and assigns, before anything is done with it.
(define (register-item! item)
  (if (and (pair? item) (eq? (car item) 'define))
      (let ((g (global-info (cadr item))) (e (untangle (caddr item))))
        (set-global-defs! g (+ (global-defs g) 1))
        (set-global-value! g e)
        (count-assignments! e)
        (list 'define (cadr item) e))
      (let ((e (untangle item)))
        (count-assignments! e)
        e)))

;; items: (define g e) and expressions, in order. `library` holds the items of
;; library files, whose definitions are dropped when unused (their
;; initializers must not have effects that matter).
;;
;; optional: names that the program defines, but need not if nobody mentions them.
;;
;; Returns the list of items the program needs, in order.
(define (optimize library program roots optional)
  (let ((parts (optimize-parts library program roots optional))) (append (car parts) (cdr parts))))

;; Variables that code finds by name when it runs: symbol-value and its like keep the one that they mention, or if
;; the name is computed all of these. (Compiled separately, a program does the same with `keep!' in backend-c.scm.)
(define findable-names '())
(define found-names (make-table))

;; The same as (library items . program items)
(define (optimize-parts library program roots optional)
  (define (simplify-item item)
    (if (and (pair? item) (eq? (car item) 'define))
        (let ((g (global-info (cadr item))))
          (if (global-fixed? g)
              (begin (simplify-global! g) (list 'define (cadr item) (global-value g)))
              (list 'define (cadr item) (simplify-top (caddr item)))))
        (simplify-top item)))
  (let* ((library (map register-item! library))
         (program (types-first (map register-item! program)))
         (texts (texts-among (append library program)))        ; in a whole program, the library has them
         (program (if to-specialize?
                      (begin (find-early-reads! program) (specialize-items program))
                      program))
         (literals (literals-among program optional))
         (program (if (null? optional) program (without-unused program (remove (lambda (n) (memq n literals)) optional) roots)))
         (_ (if open-calls? (for-each keep-open! program)))
         (_ (if (and shared-globals? (not block-declared?)) (for-each share-global! program)))
         (program (texts-together (without-literals (begin (find-early-reads! program) (map simplify-item program)) literals roots) texts))
         (table (make-table)))
    ;; Library definitions by name. If there are several, all are needed.
    (for-each (lambda (item)
                (if (eq? (car item) 'define)
                    (table-set! table (cadr item) (cons item (table-ref table (cadr item) '())))))
              library)
    (let ((kept (make-table)))            ; name -> simplified items
      (define (visit x)
        (if (pair? x)
            (begin
              (if (memq (car x) '(global set-global!)) (need (cadr x)))
              (if (and (eq? (car x) 'prim) (memq (cadr x) '(symbol-value set-symbol-value! symbol-bound?)))
                  (match (caddr x)
                    (('quote name) (find! name))
                    (_ (for-each find! findable-names))))
              (for-each-core visit x))))
      (define (find! name)
        (when (and (symbol? name) (not (table-has? found-names name)))
          (table-set! found-names name #t)
          (need name)))
      (define (need name)
        (let ((g (global-info name)))
          (if (not (global-used g))
              (begin
                (set-global-used! g #t)
                (let ((items (map simplify-item (reverse (table-ref table name '())))))
                  (table-set! kept name items)
                  (for-each (lambda (i) (visit (caddr i))) items))))))
      (for-each need roots)
      (for-each (lambda (item)
                  (if (eq? (car item) 'define) (set-global-used! (global-info (cadr item)) #t)))
                program)
      (for-each (lambda (item) (visit (if (eq? (car item) 'define) (caddr item) item))) program)
      ;; Library items in their original order: definitions that are needed,
      ;; and never expressions, which library files must not contain.
      (if (any (lambda (item) (and (eq? (car item) 'define) (table-ref texts (cadr item) #f) (pair? (table-ref kept (cadr item) '())))) library) (need '%define-texts!))
      (cons
       (texts-together
        (append-map (lambda (item)
                      (if (eq? (car item) 'define)
                          (let ((items (table-ref kept (cadr item) '())))
                            (if (null? items) '()
                                (begin (table-set! kept (cadr item) (cdr items)) (list (car items)))))
                          '()))
                    library)
        texts)
       program))))

;; The literals of the program that must be built when it starts, as src/r7rs-compile.scm defines them: names of those that are optional. They go when the rest has been
;; simplified: until then, a procedure of a library may be inlined that mentions one.
(define (literals-among program optional)
  (let ((names (make-table)))
    (for-each (lambda (n) (table-set! names n #t)) optional)
    (append-map (lambda (i)
                  (match i
                    (('define name ('call ('global (? literal-code-function?)) . rest)) (if (table-ref names name #f) (list name) '()))
                    (('define name ('quote #f)) (if (table-ref names name #f) (list name) '()))     ; a box of Gambit's, made at its first use
                    (_ '())))
                program)))
;; What the code of a literal calls to make it: src/r7rs-compile.scm.
(define (literal-code-function? f)
  (memq f '(utf8->text %read-literal %literal-text %literal-keyword %build-literal %literal-texts! %literal-keywords!)))
(define (without-literals program literals roots)
  (if (null? literals) program
      (let ((unused (make-table)))
        (define (visit x)
          (when (pair? x)
            (if (eq? (car x) 'global) (table-set! unused (cadr x) #f))
            (for-each-core visit x)))
        (for-each (lambda (n) (table-set! unused n #t)) literals)
        (for-each (lambda (n) (table-set! unused n #f)) roots)
        (for-each (lambda (i) (visit (if (eq? (car i) 'define) (caddr i) i))) program)
        (remove (lambda (i) (and (eq? (car i) 'define) (table-ref unused (cadr i) #f))) program))))

;; A program is full of strings, and each has to be made when it starts, by a call that gcc would have to compile. So of those that follow one another we make
;; one call, with a vector of names and bytes: %define-texts! in lib/r7rs/strings.scm. texts: name -> bytes, from before `utf8->text' was inlined.
(define (texts-among program)
  (define texts (make-table))
  (for-each (lambda (i) (match i (('define name ('call ('global 'utf8->text) ('quote bytes))) (table-set! texts name bytes)) (_ #f))) program)
  texts)
(define (texts-together program texts)
  (define (text i) (and (eq? (car i) 'define) (table-ref texts (cadr i) #f)))
  (let loop ((l program) (result '()))
    (cond ((null? l) (reverse result))
          ((and (text (car l)) (pair? (cdr l)) (text (cadr l)))
           (let more ((l l) (words '()))
             (if (and (pair? l) (text (car l)))
                 (begin (set-global-used! (global-info (cadr (car l))) #t)
                        (more (cdr l) (cons (text (car l)) (cons (cadr (car l)) words))))
                 (loop l (cons (list 'call '(global %define-texts!) (list 'quote (list->vector (reverse words)))) result)))))
          (else (loop (cdr l) (cons (car l) result))))))

;; The program without the optional definitions that nobody mentions. After `specialize', which has
;; removed calls of interpreters that have done their work.
(define (without-unused program optional roots)
  (let ((names (make-table)) (definitions (make-table)) (needed (make-table)))
    (define (optional? item) (and (eq? (car item) 'define) (table-ref names (cadr item) #f) (droppable? (caddr item))))
    (define (visit x)
      (if (pair? x)
          (begin (if (memq (car x) '(global set-global!)) (need (cadr x)))
                 (for-each-core visit x))))
    (define (need name)
      (if (not (table-ref needed name #f))
          (begin (table-set! needed name #t)
                 (for-each visit (table-ref definitions name '())))))
    (for-each (lambda (n) (table-set! names n #t)) optional)
    (for-each (lambda (i) (if (optional? i) (table-set! definitions (cadr i) (cons (caddr i) (table-ref definitions (cadr i) '())))))
              program)
    (for-each need roots)
    (for-each (lambda (i) (if (not (optional? i)) (visit (if (eq? (car i) 'define) (caddr i) i)))) program)
    (filter (lambda (i) (or (not (optional? i)) (table-ref needed (cadr i) #f) (begin (warn-of-calls (caddr i)) #f))) program)))

;; Of calls with a wrong number of arguments `lower' warns, but it does not see what has been dropped.
(define (warn-of-calls x)
  (let visit ((x x) (source #f))
    (match x
      (('lambda _ _ _ body source) (visit body source))
      (('call ('global name) . args)
       (let ((g (global-info name)))
         (if (and (known-global? g) (not (takes? (global-value g) args)))
             (warn-arguments name source))
         (for-each (lambda (a) (visit a source)) args)))
      (_ (if (pair? x) (for-each-core (lambda (x) (visit x source)) x))))))

;; The types of records are made of constants alone, and the procedures that define-record-type makes depend on nothing but the type. So the program
;; can begin with them. Then nothing reads them too early (next procedure), and what a test of a type has told remains known. (Else one
;; (define table (make-table read-it)) before the definition of a type that `read-it' mentions is enough to have it read and tested again for each field.)
(define (types-first program)
  (define types (make-table))
  (define (type? i)
    (match i
      (('define name ('prim '%record . args)) (and (global-fixed? (global-info name)) (every constant? args) (begin (table-set! types name #t) #t)))
      (_ #f)))
  (define (of-a-type? i)                   ; mentions a type, and no other variable but %trap
    (match i
      (('define name ('lambda . l))
       (and (global-fixed? (global-info name))
            (let ((found? #f) (others? #f))
              (let visit ((x (list-ref l 3)))
                (match x
                  (('global g) (cond ((table-ref types g #f) (set! found? #t)) ((not (eq? g '%trap)) (set! others? #t))))
                  (_ (if (pair? x) (for-each-core visit x)))))
              (and found? (not others?)))))
      (_ #f)))
  (let* ((first (filter type? program)) (rest (remove type? program)))
    (append first (filter of-a-type? rest) (remove of-a-type? rest))))

;; Which globals of the program may be read before their definition has run? Those
;; that code running earlier mentions, or a procedure it mentions, and so on. Such
;; a read is an error, so it has to stay, with its test; this is rare, and nothing
;; is lost for the other globals. (We trust the library.)
;; A procedure that is the value of a definition, as in (define get (make-getter 1)), does not run in it: what its body mentions counts
;; from where the variable is mentioned.
;; Code that gets the name of a variable when it runs, as `eval' does, may read any. It is not known to
;; do so, therefore those that are defined later are not `early?', but not `certain?' either.
(define (find-early-reads! program)
  (let ((ours (make-table)) (defined (make-table)) (visited (make-table)) (called (make-table)) (by-name? #f))
    (define (visit x)
      (if (pair? x)
          (begin
            (if (and (eq? (car x) 'prim) (eq? (cadr x) 'symbol-value) (not (constant? (caddr x)))) (set! by-name? #t))
            (if (eq? (car x) 'global)
                (let ((name (cadr x)))
                  (read! name)
                  (if (not (table-ref visited name #f))
                      (begin (table-set! visited name #t)
                             (visit (global-value (global-info name)))))))
            (for-each-core visit x))))
    (define (read! name)
      (if (and (table-ref ours name #f) (not (table-ref defined name #f))) (set-global-early?! (global-info name) #t)))
    (define (visit-value x)              ; what runs until x has its value, which is that of a definition
      (match x
        (('lambda . _) #f)
        (('global name) (read! name))    ; another name of it: whoever mentions that one gets to it
        (('if test then other) (visit test) (visit-value then) (visit-value other))
        (((or 'let 'letrec) bindings body) (for-each (lambda (b) (visit (cadr b))) bindings) (visit-value body))
        (('begin . l) (for-each visit (list-head l (- (length l) 1))) (visit-value (last l)))
        (('call ('lambda _ _ _ body _) . args) (for-each visit args) (visit-value body))
        (('call ('global name) . args)
         (let* ((g (global-info name)) (e (global-value g)))
           (for-each visit args)
           (cond ((not (and (= (global-defs g) 1) (= (global-sets g) 0) (lambda-form? e))) (visit (cadr x)))
                 (else (read! name)
                       (if (not (or (table-ref visited name #f) (table-ref called name #f)))
                           (begin (table-set! called name #t) (visit-value (list-ref e 4))))))))
        (_ (visit x))))
    (for-each (lambda (i) (if (eq? (car i) 'define) (table-set! ours (cadr i) #t))) program)
    (for-each (lambda (i)
                (cond ((not (eq? (car i) 'define)) (visit i))
                      (else ((if (= (global-defs (global-info (cadr i))) 1) visit-value visit) (caddr i))
                            (table-set! defined (cadr i) #t)
                            (set-global-certain?! (global-info (cadr i)) (not by-name?)))))
              program)))
;; In an executable, reading such a variable needs no test. (If a definition fails, the program ends. In the REPL and
;; in the debugger it does not, and one can go on without that variable.)
(define executable? #f)                  ; are we compiling one?
(define (always-bound? g) (and executable? (global-certain? g) (not (global-early? g))))

(define (count-assignments! x)
  (if (pair? x)
      (begin
        (if (eq? (car x) 'set-global!)
            (let ((g (global-info (cadr x)))) (set-global-sets! g (+ (global-sets g) 1))))
        (for-each-core count-assignments! x))))
