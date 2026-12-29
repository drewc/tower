;; (tower syntax): macros that are procedures, and code that runs while a program is expanded. See
;; docs/EXPANDER.md. The code of phase 1 and above is run by the evaluator, lib/eval.scm. At those phases
;; there are syntax objects (src/scopes.scm); at run time there are none.

;; ---- Macros that are procedures -----------------------------------------------------------------------

(define-record variable-transformer procedure)     ; it handles (set! x e) too
(define-record unhygienic procedure)               ; from define-macro

;; The macro with this value, computed at the next phase. A value that is no procedure is for syntax-local-value.
(define (computed-macro value context)
  (make-macro (cond ((procedure? value) (hygienic value))
                    ((variable-transformer? value) (hygienic (variable-transformer-procedure value)))
                    ((unhygienic? value) (lambda (x set) (wrap (apply (unhygienic-procedure value) (strip (cdr x))) set)))
                    (else (lambda (x set) (r7rs-error "this syntax is a value, not a macro:" x))))
              context value))

;; The operands get a scope, which is flipped in the result: so what the macro has inserted has it, and nothing else.
(define (hygienic procedure)
  (lambda (x set)
    (let ((scope (new-expansion-scope))) (flip (procedure (wrap x (add-scope scope set))) scope))))

;; Expand macros at the head of the form x, until there is none, or one of `stops'.
(define (local-expand x . stops)
  (let* ((form (plain x)) (head (if (pair? form) (car form) #f)) (meaning (if (and head (identifier? head)) (lookup head '()) #f)))
    (if (and (macro? meaning) (not (any (lambda (s) (same-identifier? s '() head '())) stops)))
        (apply local-expand (within form (lambda () (apply-macro meaning form '()))) stops)
        x)))

;; ---- Phases ----------------------------------------------------------------------------------------------

;; Definitions and expressions for the next phase: expand and run them now.
(define (run-for-syntax forms set)
  (for-each run-item (at-phase (+ current-phase 1) (lambda () (expand-definitions forms set)))))
(define (note-evaluated e) (void))       ; for the compiler: src/r7rs-compile.scm
(define (run-item item)
  (note-evaluated item)
  (if (eq? (car item) 'define) (set-symbol-value! (cadr item) (eval-core (caddr item))) (eval-core item)))

;; What the global g, of phase 0, is called at the current one. The system's procedures are there at all phases. Those of
;; libraries exist once for each: at phase 2, (a b)x is 2:(a b)x. The variables of what we are expanding have no values yet.
(define (global-at-phase g form)
  (let ((library (library-of g)))
    (cond (library (run-library! library current-phase) (symbol-append (number->string current-phase) ":" g))
          ((string-prefix? (module-name current-module) (symbol-name g))
           (r7rs-error "this variable exists only at run time, use define-for-syntax:" form))
          (else g))))

(define (library-of g)                   ; or #f
  (let* ((name (symbol-name g)) (n (string-length name)))
    (let loop ((i 0))
      (cond ((= i n) #f)
            ((eq? (string-ref name i) #\))
             (let ((prefix (substring name 0 (+ i 1)))) (or (table-ref libraries prefix #f) (included-library prefix))))
            (else (loop (+ i 1)))))))

(define (run-library! library phase)
  (when (not (memv phase (library-phases library)))
    (set-library-phases! library (cons phase (library-phases library)))
    (for-each (lambda (l) (run-library! l phase)) (reverse (library-imports library)))
    (for-each (lambda (item) (run-item (item-at-phase item phase))) (library-code library))))

(define (item-at-phase x phase)
  (define (walk x)
    (cond ((not (pair? x)) x)
          ((eq? (car x) 'quote) x)
          ((marked-call? x) (walk (caddr x)))        ; the evaluator knows no lines
          ((eq? (car x) 'lambda) (append (list-head x 4) (list (walk (list-ref x 4)) (list-ref x 5))))
          ((and (memq (car x) '(global set-global! define)) (library-of (cadr x)))
           (cons (car x) (cons (symbol-append (number->string phase) ":" (cadr x)) (map walk (cddr x)))))
          (else (map walk x))))
  (walk x))

(define-r7rs-macro 'define-for-syntax
  (lambda (x) (check-form (list? x) x) (list (base 'begin-for-syntax) (cons (base 'define) (cdr x)))))

;; (define-macro (name . parameters) body ...) or (define-macro name procedure): it gets and returns data without scopes. What it
;; returns stands where the macro is used.
(define-r7rs-macro 'define-macro
  (lambda (x)
    (check-length x 3)
    (let* ((target (plain (cadr x))) (procedure (if (pair? target) (cons (base 'lambda) (cons (cdr target) (cddr x))) (caddr x))))
      (list (base 'define-syntax) (if (pair? target) (car target) target) (list (base '%unhygienic) procedure)))))

;; ---- syntax-case and templates ---------------------------------------------------------------------------------

;; What a variable of a pattern means. Its value is in a local variable.
(define-record pattern-variable depth variable)

;; (syntax-case e (literal ...) (pattern [condition] result) ...)
(define-special 'syntax-case
  (lambda (x set)
    (check-length x 3)
    (let ((form (new-var 'form)) (literals (plain (caddr x))))
      (define (literal? id set-id) (any (lambda (l) (same-name? l set id set-id)) literals))
      (define (special? name) (lambda (id set-id) (standard? id name set-id)))
      (define (clause c next)            ; next: core expression for the other clauses
        (let ((c (plain c)))
          (check-form (and (list? c) (<= 2 (length c) 3)) c)
          (let* ((p (translate-pattern (car c) set literal? (special? '...) (special? '_)))
                 (inside (add-scope (new-scope) set)) (values (new-var 'values)) (others (new-var 'others))
                 (vars (map (lambda (v)
                              (let ((var (new-var (bare (car v)))))
                                (set-var-info! var current-phase)
                                (bind-identifier! (car v) (add-scope (scopes-newest inside) '()) (make-pattern-variable (cadr v) var))
                                var))
                            (cdr p)))
                 (body (within c (lambda () (expand-each (cdr c) inside)))) (else-call (list 'call others)))
            (forget-variables vars)
            (list 'let (list (list others (list 'lambda #f '() #f next '(#f lambda () ...))))
                  (list 'let (list (list values (list 'call '(global %match-syntax) (constant (car p)) (list 'quote (length vars)) form)))
                        (list 'if values
                              (let ((result (if (null? (cdr body)) (car body) (list 'if (car body) (cadr body) else-call))))
                                (if (null? vars) result
                                    (list 'let (map (lambda (v i) (list v (list 'call '(global vector-ref) values (list 'quote i)))) vars (iota (length vars)))
                                          result)))
                              else-call))))))
      (check-form (and (list? literals) (every identifier? literals)) x)
      (list 'let (list (list form (expand-r7rs (cadr x) set)))
            (fold-right clause (list 'call '(global %no-clause) form) (cdddr x))))))

(define (match-syntax pattern n x)       ; -> vector of the values of the variables, or #f
  (let ((values (make-vector n #f))) (if (match! pattern x '() values) values #f)))
(define (no-clause x) (r7rs-error "no clause matches:" x))

(define-special 'syntax
  (lambda (x set)
    (check-form (and (list? x) (= (length x) 2)) x)
    (let ((used '()))                    ; variables of patterns: ((meaning . number) ...)
      (define (variable id set-id)
        (let ((meaning (lookup id set-id)))
          (cond ((not (pattern-variable? meaning)) #f)
                ((not (eq? (var-info (pattern-variable-variable meaning)) current-phase))
                 (r7rs-error "this variable of a pattern exists at another phase:" id))
                (else
                 (if (not (assq meaning used)) (set! used (cons (cons meaning (length used)) used)))
                 (cons (pattern-variable-depth meaning) (cdr (assq meaning used)))))))
      (let ((template (translate-template (cadr x) set variable (lambda (id set-id) (standard? id '... set-id)) (lambda (set) (without-bindings set phase-start)))))
        (list 'call '(global %fill-syntax) (constant template)
              (cons 'call (cons '(global vector) (map (lambda (u) (pattern-variable-variable (car u))) (reverse used)))))))))
(define (fill-syntax template values) (fill-template template values #f))

;; A name in place of each (unsyntax e), with e as its value: (with-syntax ((name e) ...) (syntax template))
(define-r7rs-macro 'quasisyntax
  (lambda (x)
    (define bindings '())
    (define (name! e splice?)
      (let ((name (temporary 'part)))
        (set! bindings (cons (list (if splice? (list name (base '...)) name) e) bindings))
        name))
    (define (walk x depth)
      (let ((l (if (identifier? x) x (plain x))))
        (define (is? x name) (and (pair? x) (standard? (car x) name '()) (pair? (cdr x)) (null? (cddr x))))
        (define (inner depth) (list (car l) (walk (cadr l) depth)))
        (cond ((is? l 'unsyntax) (if (= depth 1) (name! (cadr l) #f) (inner (- depth 1))))
              ((is? l 'quasisyntax) (inner (+ depth 1)))
              ((and (pair? l) (is? (plain (car l)) 'unsyntax-splicing) (= depth 1))
               (cons (name! (cadr (plain (car l))) #t) (cons (base '...) (walk (cdr l) depth))))
              ((and (pair? l) (is? (plain (car l)) 'unsyntax-splicing))
               (cons (list (car (plain (car l))) (walk (cadr (plain (car l))) (- depth 1))) (walk (cdr l) depth)))
              ((pair? l) (cons (walk (car l) depth) (walk (cdr l) depth)))
              ((vector? (bare l)) (list->vector (walk (plain (wrap (vector->list (bare l)) (scopes-of l '()))) depth)))
              (else x))))
    (check-form (and (list? x) (= (length x) 2)) x)
    (let ((template (walk (cadr x) 1)))
      (list (base 'with-syntax) (reverse bindings) (list (base 'syntax) template)))))
(for-each (lambda (name) (define-special name (lambda (x set) (r7rs-error "bad use of auxiliary syntax:" x))))
          '(unsyntax unsyntax-splicing))

;; ---- Procedures ---------------------------------------------------------------------------------------------------

;; Give the parts of the datum that have none the scopes of an identifier, or of another syntax object.
(define (datum->syntax like datum)
  (define set (stx-scopes (check-arg stx? like 'datum->syntax)))
  (define (walk x)
    (cond ((pair? x) (cons (walk (car x)) (walk (cdr x)))) ((vector? x) (vector-map walk x)) ((stx? x) x) (else (wrap x set))))
  (if (eq? (strip datum) datum) (wrap datum set) (walk datum)))
(define (syntax->list x) (let ((l (plain x))) (if (list? l) l #f)))
(define (syntax-local-value id)
  (let ((meaning (lookup id '())))
    (cond ((not (and (macro? meaning) (macro-value meaning))) (r7rs-error "not defined with a value for syntax:" id))
          ((variable-transformer? (macro-value meaning)) (variable-transformer-procedure (macro-value meaning)))
          (else (macro-value meaning)))))
(define (syntax-violation who message form . part)
  (r7rs-error (string-append (cond ((symbol? who) (string-append (symbol-name who) ": ")) (who (string-append (text->utf8 who) ": ")) (else "")) (text->utf8 message))
              (if (pair? part) (car part) form)))

;; The evaluator finds them by these names, in the compiler and in programs that contain `eval'.
(define syntax-procedures
  (list (cons '%match-syntax match-syntax) (cons '%no-clause no-clause) (cons '%fill-syntax fill-syntax)
        (cons '%unhygienic make-unhygienic)
        (cons 'r7:bound-identifier=? (lambda (a b) (same-name? a '() b '())))
        (cons 'r7:free-identifier=? (lambda (a b) (same-identifier? a '() b '())))
        (cons 'r7:datum->syntax datum->syntax) (cons 'r7:syntax->datum strip) (cons 'r7:syntax->list syntax->list)
        (cons 'r7:generate-temporaries (lambda (l) (map (lambda (x) (temporary 'temporary)) (syntax->list l))))
        (cons 'r7:gensym gensym) (cons 'r7:identifier? identifier?) (cons 'r7:local-expand local-expand)
        (cons 'r7:make-variable-transformer make-variable-transformer)
        (cons 'r7:syntax-local-value syntax-local-value) (cons 'r7:syntax-violation syntax-violation)
        (cons 'r7:syntax-source (lambda (x) (place-among (list x))))))
(for-each (lambda (p) (set-symbol-value! (car p) (cdr p))) syntax-procedures)

;; ---- What the expander does, step by step ----------------------------------------------------------------------------

;; Run thunk, and call (show name place before after) for each use of a macro; place: where it was defined, or #f. A name that a
;; macro has inserted, and that is not known to mean anything, is shown with the number of that step: tmp.1
(define (watch-steps show thunk)
  (define step 0)
  (define steps '())                     ; ((scope of an expansion . its step) ...)
  (define (step-of set)                  ; the last one that marked this name, or #f
    (cond ((null? set) #f)
          ((not (scope-expansion? (scopes-newest set))) (step-of (scopes-others set)))
          ((assq (scopes-newest set) steps) => cdr)
          (else (set! steps (cons (cons (scopes-newest set) step) steps)) step)))
  (define (known? symbol meaning)
    (or (special? meaning) (macro? meaning) (memq symbol r7rs-core-names) (string-prefix? "%" (symbol-name symbol))
        (and (pair? meaning) (not (eq? (cdr meaning) symbol)))))
  (define (shown x set)
    (cond ((stx? x) (shown (stx-datum x) (join set (stx-scopes x))))
          ((symbol? x)
           (let ((n (step-of set))) (if (or (not n) (known? x (lookup x set))) x (symbol-append x "." (number->string n)))))
          ((pair? x) (if (standard? (car x) 'quote set) (strip x) (cons (shown (car x) set) (shown (cdr x) set))))
          ((vector? x) (vector-map (lambda (e) (shown e set)) x))
          (else x)))
  (define outside note-step)
  (define (leave!) (set! note-step outside))
  (set! note-step
    (lambda (x set new)
      (let* ((name (if (pair? x) (car x) x)) (b (binding-of (bare name) (scopes-of name set))))
        (set! step (+ step 1))
        (show (bare name) (if b (position-of-forms (binding-where b)) #f) (shown x set) (shown new '())))))
  (let ((result (try thunk (lambda (c) (leave!) (r7:raise c)))))
    (leave!)
    result))

;; ---- The start -------------------------------------------------------------------------------------------------------

(expand-top-level r7rs-syntax (make-module "" base-scopes (make-context #f) (make-table) #f))

;; What the libraries known so far export: name -> ((identifier . meaning) ...)
(define (built-in-exports)
  (let ((exports (make-table)))
    (for-each (lambda (l) (table-set! exports (car l) (map (lambda (name) (cons name (lookup name base-scopes))) (cdr l))))
              (built-in-libraries))
    (table-set! exports '(tower host) (absent-host-library))
    exports))
;; (tower host) where there is no C compiler, as for `eval': a library with C is expanded again if a transformer calls its procedures, and what
;; it has in C is there, but only fails when called. The compiler puts the real one in its place: src/r7rs-host.scm.
(define (absent-host-library)
  (define (nothing x) (list (base 'begin)))
  ;; (define-host (name parameter ...) ...), and define-for-host. One without parameters and with the flag `at-load' is what a module asks of C
  ;; while it is loaded, as Gerbil's modules do with ##c-code: 0.
  (define (stub x)
    (check-length x 2)
    (let* ((head (plain (cadr x))) (name (car head)))
      (list (base 'define) (cons name (base 'l))
            (if (and (null? (cdr head)) (any (lambda (e) (and (identifier? e) (eq? (bare e) 'at-load))) (cddr x))) 0
                (list (base 'error) (utf8->text "a procedure in C can be called only in the compiled program:") (list (base 'quote) name))))))
  (define (constant x) (check-length x 2) (list (base 'define) (cadr x) #f))
  (define (type x)                       ; its predicate: nothing here is of it
    (let ((id (cadr x)))
      (list (base 'define) (list (make-stx (symbol-append (bare id) '?) (scopes-of id '())) (base 'x)) #f)))
  (append (map (lambda (p) (cons (car p) (r7rs-macro (cdr p))))
               (list (cons 'define-host stub) (cons 'define-for-host stub) (cons 'define-host-constant constant) (cons 'define-host-type type)
                     (cons 'define-host-struct nothing) (cons 'host-declare nothing) (cons 'host-link nothing)))
          (map (lambda (name) (cons name (cons 'global name))) '(host-value? host-address host-release! host-released?))))
(define library-exports (built-in-exports))
