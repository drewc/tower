;; The front end for R7RS programs: libraries, hygienic macros, and the forms of
;; the report -> the core language, as produced by src/expand.scm.
;;
;; It takes the place of the core's expander, and shares the rest of the
;; compiler. Compiled into programs that use `eval`, it serves there too.
;;
;; Hygiene is by sets of scopes: see src/scopes.scm and docs/EXPANDER.md. All procedures here
;; get a form together with the set of the place where it stands. In what a macro
;; returns, all names have their own sets already, so that is expanded in a place with none.

;; ---- Meanings ------------------------------------------------------------------------

;; The top level of a library, of the program, or of `eval`.
(define-record module
  name                                   ; prefix of its global variables, a string
  scopes                                 ; the set of what it contains
  context                                ; see below
  counts                                 ; global -> how many names like this one macros have defined here
  library                                ; what it defines, if that is a library, or #f
  fixed?)                                ; one that `environment' has made: R7RS 6.12 wants an error if something is defined there

(define (new-module name) (make-module name (add-scope (new-module-scope) '()) (make-context #f) (make-table) #f #f))
(define (check-mutable module x) (if (module-fixed? module) (r7rs-error "this environment is immutable:" x)))

;; What an identifier can mean:
;;   a `var` record      a local variable
;;   (global . g)        the global variable g of the core
;;   a `special` record  a form that this file expands
;;   a `macro` record    a macro
;;   #f                  nothing
;; Two identifiers are the same (for literals of macros, `else`...) if their
;; meanings are the same object: imports share it.
(define-record special name expander)    ; expander: form, set of scopes -> core expression
(define-record macro
  transformer                            ; form, set of scopes -> form without a place
  context                                ; where it is defined
  value)                                 ; #f for those of this file; else see src/phases.scm

;; Programs are at phase 0, what defines their macros at phase 1, and so on.
(define current-phase 0)

(define (lookup id set)
  (let* ((symbol (bare id)) (set (scopes-of id set)) (b (binding-of symbol set)))
    (cond (b (binding-meaning b))
          ((in-set? base-scope set) (base-meaning symbol))
          (else #f))))
(define (binding-of symbol set)
  (if (= highest-phase 0) (find-binding symbol set 0)       ; only syntax-rules
      (let look ((phase current-phase))
        (cond ((find-binding symbol set phase))
              ((> phase 0) (look (- phase 1)))    ; without this line, everything has to be imported for each phase
              (else #f)))))

(define (bind-identifier! id set meaning)
  (bind! (bare id) (scopes-of id set) current-phase meaning enclosing-forms))

(define (same-identifier? a set-a b set-b)
  (let ((meaning-a (lookup a set-a)) (meaning-b (lookup b set-b)))
    (if (or meaning-a meaning-b)
        (eq? meaning-a meaning-b)
        (eq? (bare a) (bare b)))))

;; Does x mean what `name` means in the report? If it means nothing, for lack of an import, its
;; name decides.
(define (standard? x name set)
  (and (identifier? x)
       (let ((meaning (lookup x set)))
         (cond ((not meaning) (eq? (bare x) name))
               ((special? meaning) (eq? (special-name meaning) name))
               ((macro? meaning) (eq? meaning (lookup name base-scopes)))
               (else #f)))))

(set! ambiguous
  (lambda (symbol a b)
    (define (place b) (or (position-of-forms (binding-where b)) "somewhere"))
    (r7rs-error (string-append "ambiguous: this could be the name bound at " (place a) ", or that at " (place b) ":") symbol)))

;; ---- Contexts ------------------------------------------------------------------------

;; A body, or the top level of a module. Its definitions can be made by macros that it defines itself. The
;; operands of such a macro would have all scopes that its template has, so they get one more.
(define-record context uses?)            ; have there been such macros?
(define current-context (make-context #f))
(define current-module #f)

(define (in-context context thunk)
  (let ((outside current-context))
    (set! current-context context)
    (let ((result (thunk)))
      (set! current-context outside)
      result)))
(define phase-start 0)                   ; the newest scope when we got to this phase
(define (at-phase phase thunk)
  (let ((outside current-phase) (start phase-start))
    (set! current-phase phase)
    (set! phase-start scope-count)
    (let ((result (with-declarations #f thunk)))
      (set! current-phase outside)
      (set! phase-start start)
      result)))
(define (in-module module thunk)
  (let ((outside current-module))
    (set! current-module module)
    (let ((result (with-declarations #f (lambda () (in-context (module-context module) thunk)))))
      (set! current-module outside)
      result)))

;; The set of a name that is defined here
(define (defining-scopes id set)
  (let ((all (scopes-of id set)))
    (if (context-uses? current-context) (without-uses all current-context) all)))

;; Use a macro. The result has no place.
(define (apply-macro macro x set)
  (define here? (eq? (macro-context macro) current-context))
  (if here? (set-context-uses?! current-context #t))
  (let* ((set (if here? (add-scope (new-use-scope current-context) set) set)) (new ((macro-transformer macro) x set)))
    (note-step x set new)
    new))
(define (note-step x set new) (void))    ; see watch-steps in src/phases.scm

;; ---- Errors ----------------------------------------------------------------------------

;; The forms we are in, innermost first: macro uses, definitions, elements of
;; bodies. What a macro makes has no position in the source, so errors refer to
;; the first of these forms that has one.
(define enclosing-forms '())
(define (within form thunk)
  (let ((saved enclosing-forms))
    (set! enclosing-forms (cons form saved))
    (let ((result (thunk)))
      (set! enclosing-forms saved)
      result)))

;; Where the pairs read come from: pair -> (path . line)
(define source-places (make-identities))

;; Of the first of the forms that has a position: (path . line) or #f; "path:line"
(define (place-of forms) (or (place-among forms) (place-among enclosing-forms)))
(define (place-among forms)
  (any (lambda (x) (let ((x (bare x))) (and (pair? x) (identity-ref source-places x #f)))) forms))
;; `new` replaces the form x: if it has no position, let it have that of x.
(define (at-place-of x new)
  (let ((place (place-of (list x))))
    (if (and place (pair? new) (not (identity-ref source-places new #f)))
        (identity-set! source-places new place))
    new))

(define (position-of forms) (place-text (place-of forms)))
(define (position-of-forms forms) (place-text (place-among forms)))
(define (place-text place) (and place (string-append (mapped-path (car place)) ":" (number->string (cdr place)))))

(define (r7rs-error message form)
  (r7:raise (make-condition 'syntax
                            (located message form)
                            (list (strip form)))))
(define (located message form)           ; for `eval' there may be no place
  (let ((place (or (position-of (list form)) (mapped-path source-file)))) (if (string=? place "") message (string-append place ": " message))))

(define (check-form ok? form) (if (not ok?) (r7rs-error "bad syntax:" form)))
(define (check-length form least)        ; a list of at least that many elements
  (check-form (and (list? form) (>= (length form) least)) form))

;; ---- Expressions -------------------------------------------------------------------------

(define (expand-r7rs x set)
  (cond ((stx? x) (expand-r7rs (stx-datum x) (join set (stx-scopes x))))
        ((symbol? x) (expand-identifier x set))
        ((pair? x) (if mark-form (mark-form x (lambda () (expand-form-r7rs x set))) (expand-form-r7rs x set)))
        ((null? x) (r7rs-error "() is not an expression, quote it" x))
        ((var? x) x)                     ; see `the'
        (else (constant (strip x)))))
(define (expand-form-r7rs x set)
  (let ((meaning (if (identifier? (car x)) (lookup (car x) set) #f)))
    (cond ((special? meaning) ((special-expander meaning) (plain-form x) set))
          ((macro? meaning) (use-macro meaning x set))
          ((and (not meaning) (identifier? (car x)) (of-expansion? (car x) 'compilation-target?)) (compilation-target-test (plain-form x)))
          (else (expand-application (plain-form x) set)))))
(define mark-form #f)                    ; for the debugger: (x expand) gives the core form of x, perhaps with a mark
(define (use-macro macro x set) (within x (lambda () (expand-r7rs (apply-macro macro x set) '()))))

(define (plain-form x) (let ((new (plain x))) (if (eq? new x) x (at-place-of x new))))
(define (expand-each l set) (map (lambda (x) (expand-r7rs x set)) l))

(define (expand-identifier x set)
  (let ((meaning (lookup x set)))
    (cond ((var? meaning)
           (if (not (eq? (var-info meaning) current-phase))
               (r7rs-error (if (var-info meaning) "this variable exists at another phase:" "this variable is used outside of its scope:") x))
           meaning)
          ((pair? meaning)
           (let ((g (if (= current-phase 0) (cdr meaning) (global-at-phase (cdr meaning) x))))
             (if (of-the-system? g) (list 'global g) (without-test (list 'global g)))))
          ((and (macro? meaning) (macro-value meaning)) (use-macro meaning x set))
          ((and (symbol? x) (null? set)) (r7rs-error "a macro returned a symbol without scopes, see datum->syntax:" x))
          ((and (not meaning) (of-expansion? x 'current-compilation-target)) (list 'global 'current-compilation-target))
          ((not meaning) (list 'global (unbound-global (bare x))))
          (else (r7rs-error "this is syntax, not a variable:" x)))))

;; The global for an identifier that means nothing. Using it will be an error at
;; run time, unless it is defined in the meantime (by a later `eval`).
(define (unbound-global symbol)
  (warn-unbound symbol (position-of '()))
  (module-global symbol current-module))

(define (warn-unbound symbol where) (void))    ; the compiler says something (src/r7rs-compile.scm)

(define (module-global symbol module)
  (string->symbol (string-append (module-prefix module) (symbol-name symbol))))
(define (module-prefix module)           ; f at phase 1 is 1'main:f
  (if (= current-phase 0) (module-name module) (string-append (number->string current-phase) "'" (module-name module))))

(define (expand-application x set)
  (check-form (list? x) x)
  (let* ((f (without-unchecked (expand-r7rs (car x) set))) (args (expand-each (cdr x) set)) (n (length args))
         (g (and (pair? f) (eq? (car f) 'global) (cadr f))) (binary (and (= n 2) (assq g r7rs-binary-versions))))
    (cond ((not g) (general-call f args))
          ((declared-operation-r7rs g args))
          ((inline-arithmetic g args))
          (binary (list 'call (list 'global (cdr binary)) (car args) (cadr args)))
          ((and (primitive g) (or (not (primitive-args (primitive g))) (= n (primitive-args (primitive g)))))
           (cons 'prim (cons g args)))
          (else (general-call f args)))))
;; The convention for calls has room for the number of arguments in a byte (backend-c.scm). With more, there is `apply'.
(define (general-call f args)
  (if (<= (length args) 255)
      (let ((e (cons 'call (cons f args))))
        (if (or (var? f) (not (eq? (car f) 'global)) (not (of-the-system? (cadr f)))) (without-test e) e))
      (list 'call '(global apply) f (arguments->list args))))

;; What declarations make of a call of this global variable, or #f: src/declare.scm.
(define (declared-operation-r7rs g args)
  (if (or (eq? declared nothing-declared) (not (global-of-core? g))) #f
      (let ((name (if (string-prefix? "r7:" (symbol-name g)) (string->symbol (substring (symbol-name g) 3 (string-length (symbol-name g)))) g)))
        (or (declared-operation name args
              (lambda (name . args)
                (let ((g (symbol-append "r7:" name))) (or (inline-arithmetic g args) (cons 'call (cons (list 'global g) args))))))
            (and (unsafe?) (unchecked-text-operation name args))))))
;; The characters of a string are in a core string or, if that has no room for one of them, a vector: lib/r7rs/strings.scm.
(define (unchecked-text-operation name args)
  (define (characters f) (with-atoms args (lambda (t . more) (let ((chars (new-var 'chars))) (list 'let (list (list chars (list 'prim '%record-ref t ''1))) (apply f (cons chars more)))))))
  (case name
    ((string-ref)
     (and (= (length args) 2)
          (characters (lambda (chars i) (list 'if (list 'prim 'string? chars) (list 'prim '%integer->char (list 'prim '%byte chars i)) (list 'prim '%element chars i))))))
    ((string-length)
     (and (= (length args) 1)
          (characters (lambda (chars) (list 'if (list 'prim 'string? chars) (list 'prim '%string-length chars) (list 'prim '%vector-length chars))))))
    (else #f)))

;; ---- Arithmetic ----------------------------------------------------------------------------

;; That of files with exact numbers, `operation' in src/arithmetic.scm: in line for fixnums and for flonums, else a call.
(define arithmetic-operations
  '((r7:+ . +) (r7:- . -) (r7:* . *) (r7:/ . /) (r7:= . =) (r7:< . <) (r7:> . >) (r7:<= . <=) (r7:>= . >=)
    (r7:quotient . quotient) (r7:remainder . remainder)
    (r7:truncate-quotient . truncate-quotient) (r7:truncate-remainder . truncate-remainder)))

;; The code for a call of the global variable `name' if this is arithmetic that is done in line, or else #f.
(define (inline-arithmetic name args)
  (define (binary a b) (operation (cdr (assq name arithmetic-operations)) (list a b) #t (lambda (name) name)))
  (define (when-type test a then else) (list 'if (list 'prim test a) then else))
  (case (length args)
    ((1)
     (case name
       ((r7:-) (operation '%negate (cons ''-1 args) #t (lambda (name) name)))
       ((r7:sqrt)
        (with-atoms args
          (lambda (a)
            (let ((root (new-var 'root)) (call (list 'call '(global r7:sqrt) a)))
              ;; (%root? root a): a is not negative, as the root is no nan (or a is nan). True for a sum of squares: see
              ;; `not-negative?' in src/improve.scm.
              (when-type 'flonum? a
                (list 'let (list (list root (list 'prim 'flsqrt a))) (list 'if (list 'prim '%root? root a) root call))
                call)))))
       ((r7:inexact)
        (with-atoms args
          (lambda (a) (when-type 'fixnum? a (list 'prim 'fixnum->flonum a)
                                 (when-type 'flonum? a a (list 'call '(global r7:inexact) a))))))
       (else #f)))
    ((2) (and (assq name arithmetic-operations) (apply binary args)))
    ((0) #f)
    ;; All arguments are computed before the first addition or comparison.
    (else
     (cond ((memq name '(r7:+ r7:- r7:* r7:/))
            (with-atoms args (lambda atoms (fold-left binary (car atoms) (cdr atoms)))))
           ((and (memq name '(r7:= r7:< r7:> r7:<= r7:>=)) (<= (length args) 4))
            (with-atoms args (lambda atoms (chain binary name atoms))))
           (else #f)))))
;; (< a b c): is a < b, and b < c? The answer is no as soon as one of them says so, but what has not been looked at must be a number;
;; if it is neither a fixnum nor a flonum, the procedure for any number of arguments finds that out.
(define (chain binary name atoms)
  (define (no rest)
    (if (or promising? (null? rest)) ''#f
        (list 'if (list 'prim 'fixnum? (car rest)) (no (cdr rest))
              (list 'if (list 'prim 'flonum? (car rest)) (no (cdr rest)) (cons 'call (cons (list 'global name) atoms))))))
  (let loop ((l atoms))
    (let ((test (binary (car l) (cadr l))))
      (if (null? (cddr l)) test (list 'if test (loop (cdr l)) (no (cddr l)))))))

;; ---- Constants -----------------------------------------------------------------------------

;; Turn the identifiers in a datum back into symbols. What does not contain any is
;; not copied, so that constants keep their identity; and since macros do not
;; make circular data, there is nothing to look for in it.
(define (strip x)
  (define (walk x)
    (cond ((stx? x) (strip (stx-datum x)))
          ((pair? x)
           (let ((a (walk (car x))) (d (walk (cdr x))))
             (if (and (eq? a (car x)) (eq? d (cdr x))) x (cons a d))))
          ((vector? x)
           (let* ((old (vector->list x)) (new (walk old)))
             (if (eq? old new) x (list->vector new))))
          (else x)))
  (if (circular? x) x (walk x)))

(define (circular? x) (if (%find-cycles x) #t #f))

;; The core expression for a constant. With `eval`, it is the object itself. The
;; compiler replaces this procedure, as not all objects can be static data.
(define (literal x) (list 'quote x))
(define (constant x) (if (= current-phase 0) (literal x) (list 'quote x)))

;; ---- Bodies ----------------------------------------------------------------------------------

;; A form and the set of its place: (form . set), the form with a plain spine.
;; Expand macros until the form is something else. That will be expanded later:
;; let it have the position of the macro use.
(define (expand-macros x set)
  (if (stx? x)
      (expand-macros (stx-datum x) (join set (stx-scopes x)))
      (let ((meaning (if (and (pair? x) (identifier? (car x))) (lookup (car x) set) #f)))
        (if (macro? meaning)
            (within x
              (lambda ()
                (let ((new (expand-macros (apply-macro meaning x set) '())))
                  (cons (at-place-of x (car new)) (cdr new)))))
            (cons (if (pair? x) (plain-form x) x) set)))))

;; Which of the forms that a body or a top level treats specially is x? Its
;; name, or #f.
(define (definition-kind x set)
  (let ((meaning (if (and (pair? x) (identifier? (car x))) (lookup (car x) set) #f)))
    (if (and (special? meaning) (memq (special-name meaning) '(begin define declare define-syntax begin-for-syntax %gambit-unit)))
        (special-name meaning)
        #f)))

;; What is defined, or just computed: to be expanded when all the definitions are known.
(define-record item
  variable                               ; #f if it is an expression
  form                                   ; or a `procedure-form'
  scopes
  declared)                              ; what holds here: src/declare.scm
(define-record procedure-form formals body source)       ; (define (f . formals) body ...)

;; At top level a name can be syntax first and a variable later, or the other way round, or other syntax (5.3.1). The forms before that mean
;; the old one, but are expanded when all the forms have been seen; so this stands among the items.
(define-record change binding old new)   ; two meanings
(define (binding-to-change id set syntax?) ; or #f. syntax?: will it be syntax?
  (let ((b (own-binding (bare id) (defining-scopes id set) current-phase)))
    (and b (or syntax? (macro? (binding-meaning b))) (defined-at-top? b) b)))
(define (defined-at-top? b)              ; and not imported
  (let ((meaning (binding-meaning b)) (where (binding-where b)))
    (if (pair? meaning) (string-prefix? (module-prefix current-module) (symbol-name (cdr meaning)))
        (and (pair? where) (pair? (car where)) (eq? (bare (caar where)) 'define-syntax)))))
(define (change-meanings! changes meaning)
  (for-each (lambda (c) (if (change? c) (set-binding-meaning! (change-binding c) (meaning c)))) changes))

;; Go through the forms of a body or top level, expanding macros and binding the names that are
;; defined. `define!`, given an identifier and a set, makes the variable. before-definition!: called before the first
;; definition; returns a scope to be added to all forms, or #f. Returns the items.
(define (scan-forms forms set before-definition! define!)
  (define top? (eq? define! define-global!))
  (let loop ((entries (map (lambda (f) (cons f set)) forms)) (items '()) (new? #t))
    (if (null? entries)
        (reverse items)
        (let* ((entry (expand-macros (caar entries) (cdar entries))) (x (car entry)) (kind (definition-kind x (cdr entry)))
               (unit (identity-ref gambit-unit-of (car entries) #f)))
          (define (of-the-unit e) (if unit (identity-set! gambit-unit-of e unit)) e)         ; an entry or item that comes from this one
          (define scope (if (and new? (memq kind '(define define-syntax))) (before-definition!) #f))
          (define (with-scope set) (if scope (add-scope scope set) set))
          (define set (with-scope (cdr entry)))
          (define (go-on item)
            (when scope
              (for-each (lambda (i) (set-item-scopes! i (with-scope (item-scopes i)))) items)
              (for-each (lambda (e) (set-cdr! e (with-scope (cdr e)))) (cdr entries)))
            (loop (cdr entries) (if item (cons item items) items) #f))
          ;; define! gives the variable; or #f, if it makes id syntax
          (define (go-on-with id syntax? define! form)
            (let* ((b (if (and top? (pair? items)) (binding-to-change id set syntax?) #f)) (old (and b (binding-meaning b))) (v (define! id set)))
              (if b (set! items (cons (make-change b old (binding-meaning b)) items)))
              (go-on (and v (of-the-unit (make-item v form set declared))))))
          (if (and (memq kind '(define-syntax begin-for-syntax)) top? (= current-phase 0)) (note-syntax-form! (caar entries)))
          (if (and top? (memq kind '(define define-syntax))) (check-mutable current-module x))
          (case kind
            ((begin)
             (check-length x 1)
             (loop (append (map (lambda (f) (of-the-unit (cons f set))) (cdr x)) (cdr entries)) items new?))
            ((%gambit-unit)
             (check-length x 3)
             (let ((e (cons (caddr x) set)))
               (identity-set! gambit-unit-of e (gambit-unit-name (cadr x)))
               (loop (cons e (cdr entries)) items new?)))
            ((define)
             (check-length x 3)
             (let ((target (plain (cadr x))))
               (cond ((pair? target)
                      (check-form (identifier? (car target)) x)
                      (go-on-with (car target) #f define! (make-procedure-form (cdr target) (cddr x) x)))
                     (else
                      (check-form (and (identifier? target) (null? (cdddr x))) x)
                      (go-on-with target #f define! (caddr x))))))
            ((define-syntax)
             (check-form (and (list? x) (= (length x) 3) (identifier? (cadr x))) x)
             (let ((meaning (within x (lambda () (syntax-meaning (caddr x) set current-context)))))
               (go-on-with (cadr x) #t
                 (lambda (id set) (bind! (bare id) (defining-scopes id set) current-phase meaning (cons x enclosing-forms)) #f)
                 #f)))
            ((begin-for-syntax)
             (check-length x 1)
             (run-for-syntax (cdr x) set)
             (loop (cdr entries) items new?))
            ((declare)
             (check-length x 1)
             (declare! (strip (cdr x)) (lambda (d) (warn-of-declaration d)))
             (loop (cdr entries) items new?))
            (else (loop (cdr entries) (cons (of-the-unit (make-item #f x set declared)) items) new?)))))))

;; The forms of a body stand in a place with this set, whose newest scope is that of the form around it. Does that
;; bind anything? Then definitions here, which may have the same names, need a scope of their own.
;; context: a new one, if somebody needs it already.
(define (expand-r7rs-body forms set bound? x . context)
  (let ((forms (plain forms)) (variables '()))
    (define (define! id set)
      (let ((all (defining-scopes id set)) (v (new-var (bare id))))
        (make-known! (bare id) all v x)
        (set! variables (cons v variables))
        v))
    (check-form (and (list? forms) (pair? forms)) x)
    (in-context (if (pair? context) (car context) (make-context #f))
      (lambda ()
       (with-declarations declared (lambda ()
        (let ((items (scan-forms forms set (lambda () (and bound? (new-scope))) define!)))
          ;; What follows the last definition is the body proper.
          (note-quiet
           (let loop ((l (reverse items)) (body '()))
             (cond ((and (pair? l) (not (item-variable (car l)))) (loop (cdr l) (cons (expand-item (car l)) body)))
                   ((null? body) (r7rs-error "a body must end with an expression:" x))
                   ((null? l) (make-begin body))
                   (else
                    (let ((bindings (map (lambda (i) (list (or (item-variable i) (new-var 'ignored)) (expand-item i))) (reverse l))))
                      (forget-variables variables)
                      (list 'letrec bindings (make-begin body))))))))))))))

(define (expand-item i)
  (within-gambit-unit (identity-ref gambit-unit-of i #f) (lambda () (with-declarations (item-declared i) (lambda () (expand-item-here i))))))
(define (expand-item-here i)
  (let ((form (item-form i)) (v (item-variable i)))
    (if (procedure-form? form)
        (within (procedure-form-source form)
          (lambda () (named-after v (expand-procedure (procedure-form-formals form) (procedure-form-body form) (item-scopes i) (procedure-form-source form)))))
        (expand-value v form (item-scopes i)))))

;; Expand x, the value of variable v (a var record, symbol, or #f). A procedure
;; is given the name of the variable.
(define (expand-value v x set) (named-after v (within x (lambda () (expand-r7rs x set)))))
(define (named-after v e)
  (if (and v (pair? e) (eq? (car e) 'lambda) (not (cadr e)))
      (with-name (if (var? v) (var-name v) (%without-prefix v)) e)
      e))

;; ---- The forms -------------------------------------------------------------------------------

;; The base module: definitions of this file's forms, and of the procedures, are visible to all
;; macros of the report. A name it does not know is a global of the core.
(define base-scope (new-module-scope))
(define base-scopes (add-scope base-scope '()))
(define (base-meaning symbol)
  (let ((meaning (cons 'global symbol))) (bind! symbol base-scopes 0 meaning '()) meaning))

;; For macros written as procedures: `name' as this expansion inserts it.
(define inserted-scopes base-scopes)
(define (base name) (make-stx name inserted-scopes))

(define (define-special name expander) (bind! name base-scopes 0 (make-special name expander) '()))
;; transformer: form -> form. All parts of the form have their scopes.
(define (define-r7rs-macro name transformer) (bind! name base-scopes 0 (r7rs-macro transformer) '()))
(define (r7rs-macro transformer)         ; its meaning, for one that not every program sees
  (define (transform x set)
    (let ((outside inserted-scopes))
      (set! inserted-scopes (add-scope (new-expansion-scope) base-scopes))
      (let ((new (transformer (plain (wrap x set)))))
        (set! inserted-scopes outside)
        new)))
  (make-macro transform #f #f))
(define (temporary id)                   ; a new identifier that looks like id
  (make-stx (bare id) (add-scope (new-expansion-scope) (scopes-of id '()))))

(for-each (lambda (l)
            (for-each (lambda (name)
                        (if (not (own-binding name base-scopes 0))
                            (bind! name base-scopes 0
                                   (cons 'global (if (memq name r7rs-core-names) name (symbol-append "r7:" name)))
                                   '())))
                      (cdr l)))
          (built-in-libraries))

(define-special 'quote
  (lambda (x set) (check-form (and (list? x) (= (length x) 2)) x) (constant (strip (cadr x)))))

(define-special 'if
  (lambda (x set)
    (check-form (and (list? x) (<= 3 (length x) 4)) x)
    (let ((parts (expand-each (cdr x) set)))
      (if (null? (cddr parts)) (cons 'if (append parts (list void-constant))) (apply declared-if parts)))))

(define-special 'set!
  (lambda (x set)
    (check-form (and (list? x) (= (length x) 3) (identifier? (cadr x))) x)
    (let ((meaning (lookup (cadr x) set)))
      (if (and (macro? meaning) (variable-transformer? (macro-value meaning)))
          (use-macro meaning x set)
          (let ((target (without-unchecked (expand-identifier (cadr x) set))) (value (expand-r7rs (caddr x) set)))
            (cond ((var? target) (set-var-sets! target 1) (list 'set-local! target value)) ; for `make-let'; count! starts anew
                  ((not (eq? (car target) 'global)) (check-form #f x))
                  ((global-of-core? (cadr target)) (r7rs-error "cannot assign to a standard procedure:" x))
                  ((and (symbol? (cadr x)) (module-fixed? current-module)) (check-mutable current-module x))      ; a macro of a library may assign its variables
                  ((constant-of-program? (cadr target)) (r7rs-error "cannot assign to a variable that the compiled program never assigns; `define' makes one for eval:" x))
                  (else (list 'set-global! (cadr target) value))))))))
;; For `eval' in a program: is g one of its variables that it does not assign itself? The compiler relies on their values.
(define (constant-of-program? g) #f)     ; see lib/r7rs/environments.scm
(define (variable-to-define g) g)        ; a definition of g by `eval': which variable does it set? The same file says

;; Those of modules have a prefix with a parenthesis or colon at the end (see
;; `library-prefix`).
(define (global-of-core? g)
  (or (string-prefix? "r7:" (symbol-name g)) (if (memq g r7rs-core-names) #t #f)))

(define (of-the-system? g) (or (global-of-core? g) (string-prefix? "%" (symbol-name g))))      ; also what macros insert

(define-special 'begin
  (lambda (x set)
    (check-length x 1)
    (if (null? (cdr x)) void-constant (make-begin (expand-each (cdr x) set)))))

;; (declare d ...), (assume e ... ["message" irritant ...]), (the p e) and (unchecked body ...): docs/HINTS.md.
(define-special 'declare (lambda (x set) (r7rs-error "only allowed in a body or at top level:" x)))
(define-special 'assume
  (lambda (x set)
    (check-length x 2)
    (let* ((message (let find ((l (cddr x))) (if (null? l) #f (if (text? (strip (car l))) l (find (cdr l))))))
           (tests (if message (list-head (cdr x) (- (length (cdr x)) (length message))) (cdr x))))
      (make-begin
        (map (lambda (e)
               (assumption (core-source (strip e)) (test-of-promise (lambda () (expand-r7rs e set))) (and message (text->utf8 (strip (car message)))) (if message (expand-each (cdr message) set) '())))
             tests)))))
(define-special 'the
  (lambda (x set)
    (check-form (and (list? x) (= (length x) 3)) x)
    (let ((v (new-var 'value)))          ; it stands for itself in the call of p
      (list 'let (list (list v (expand-r7rs (caddr x) set))) (value-that (core-source (strip (cadr x))) (expand-r7rs (list (cadr x) v) set) v)))))
(define-r7rs-macro 'unchecked
  (lambda (x) (check-length x 2) `(,(base 'let) () (,(base 'declare) (not safe)) ,@(cdr x))))

(define-special 'lambda
  (lambda (x set) (check-length x 3) (expand-procedure (cadr x) (cddr x) set x)))

;; (%gambit-unit "ID" form): form belongs to the module ID, which --files may put into a file of its own (docs/SIDE-MODULES.md). At top level
;; it stands for form, which may be a definition; else it is form's value. What counts is where the procedures are made: all lambdas in it.
(define current-gambit-unit #f)
(define gambit-unit-of (make-identities))       ; the source of a lambda, or a scanned entry or item -> its unit
(define-special '%gambit-unit
  (lambda (x set)
    (check-length x 3)
    (within-gambit-unit (gambit-unit-name (cadr x)) (lambda () (expand-r7rs (caddr x) set)))))
(define (gambit-unit-name x)                   ; the ID as the back end has it from --files: bytes
  (let ((id (strip x)))
    (check-form (text? id) x)
    (text->utf8 id)))
(define (within-gambit-unit unit f)
  (if (not unit) (f)
      (let ((outside current-gambit-unit))
        (set! current-gambit-unit unit)
        (let ((e (f)))
          (set! current-gambit-unit outside)
          e))))

(define (expand-procedure formals body set x)
  (let loop ((l (plain formals)) (ids '()))
    (cond ((pair? l)
           (check-form (identifier? (car l)) x)
           (loop (cdr l) (cons (car l) ids)))
          (else
           (check-form (or (null? l) (identifier? l)) x)
           (let* ((ids (reverse (if (null? l) ids (cons l ids)))) (inside (add-scope (new-scope) set)) (vars (bind-variables! ids inside x))
                  (e (with-inlining (expand-r7rs-body body inside (pair? ids) x))))
             (forget-variables vars)
             ;; What debuggers see: the position, and the source without the body.
             (let ((source (append (list (position-of (cons x (plain body))) 'lambda (strip formals)) (if keep-source? (core-source (strip body)) '(...)))))
               (if current-gambit-unit (identity-set! gambit-unit-of source current-gambit-unit))
               (list 'lambda #f vars (not (null? l)) e source)))))))
(define keep-source? #f)                 ; for the REPL and the debugger
(define-special 'case-lambda             ; see `case-procedure' in expand.scm
  (lambda (x set)
    (check-length x 1)                   ; there may be no clause at all: 4.2.9
    (case-procedure (map (lambda (clause) (let ((c (plain clause))) (check-length c 2) (expand-procedure (car c) (cdr c) set x))) (cdr x))
                    (cons (position-of (cons x (cdr x))) (if keep-source? (core-source (strip x)) '(case-lambda ...))))))

;; x as the core can print it, and keep it as static data: it has other strings.
(define (core-source x)
  (define (walk x)
    (cond ((pair? x) (cons (walk (car x)) (walk (cdr x))))
          ((vector? x) (list->vector (map walk (vector->list x))))
          ((text? x) (text->utf8 x))
          ((record? x) '...)
          (else x)))
  (if (circular? x) '(...) (walk x)))

;; New variables for the identifiers, bound in a place with this set. As long as we are in its scope, a variable knows its phase.
(define (bind-variables! ids set x)
  (map (lambda (id) (let ((v (new-var (bare id)))) (make-known! (bare id) (scopes-of id set) v x) v)) ids))
(define (make-known! symbol set v x)
  (if (own-binding symbol set current-phase)
      (r7rs-error (string-append "two variables with the name `" (symbol->string symbol) "' in") x))
  (bind! symbol set current-phase v (cons x enclosing-forms))
  (set-var-info! v current-phase))
(define (forget-variables vars) (for-each (lambda (v) (set-var-info! v #f)) vars))

;; (let ((x e) ...) body ...) and (let name ((x e) ...) body ...)
(define-special 'let
  (lambda (x set)
    (check-length x 3)
    (let ((inside (add-scope (new-scope) set)))
      (if (identifier? (cadr x))
          (let* ((bindings (check-bindings-r7rs (caddr x) x)) (inits (expand-each (map cadr bindings) set))
                 (loop (bind-variables! (list (cadr x)) inside x)))
            (check-length x 4)
            (let ((procedure (within x (lambda () (expand-procedure (map car bindings) (cdddr x) inside x)))))
              (forget-variables loop)
              (list 'letrec (list (list (car loop) (named-after (car loop) procedure))) (cons 'call (cons (car loop) inits)))))
          (let* ((bindings (check-bindings-r7rs (cadr x) x)) (vars (bind-variables! (map car bindings) inside x))
                 (values (map (lambda (v b) (expand-value v (cadr b) set)) vars bindings))
                 (body (expand-r7rs-body (cddr x) inside (pair? vars) x)))
            (forget-variables vars)
            (if (null? bindings) body (make-let (map list vars values) body)))))))

;; A `let' whose body has been expanded, so we know which variables it assigns. Each time that the body is entered, they are new ones (4.1.4),
;; also if a continuation captured in one of the values enters it again. The evaluator and the compiler make each variable when its value is
;; there: so an assigned one, followed by a value that contains a call, is made of a temporary variable, inside. src/optimize.scm does the same
;; for procedures that it inlines (finish-let).
(define (make-let bindings body)
  (define (set? b) (> (var-sets (car b)) 0))
  (define (calls? e) (and (pair? e) (not (memq (car e) '(quote lambda global))) (or (eq? (car e) 'call) (any calls? e))))
  (if (or (null? (cdr bindings)) (not (any set? bindings)))
      (list 'let bindings body)
      (let loop ((l (reverse bindings)) (calls-later? #f) (outside '()) (inside '()))
        (cond ((null? l) (list 'let outside (if (null? inside) body (list 'let inside body))))
              ((and calls-later? (set? (car l)))
               (let ((new (new-var (var-name (caar l)))))
                 (loop (cdr l) #t (cons (list new (cadar l)) outside) (cons (list (caar l) new) inside))))
              (else (loop (cdr l) (or calls-later? (calls? (cadar l))) (cons (car l) outside) inside))))))

(define (check-bindings-r7rs l x)
  (let ((l (plain l)))
    (check-form (list? l) x)
    (map (lambda (b)
           (let ((b (plain b)))
             (check-form (and (list? b) (= (length b) 2) (identifier? (car b))) x)
             b))
         l)))

(define (expand-letrec-r7rs make x set)
  (check-length x 3)
  (let* ((bindings (check-bindings-r7rs (cadr x) x)) (inside (add-scope (new-scope) set)) (vars (bind-variables! (map car bindings) inside x))
         (values (map (lambda (v b) (expand-value v (cadr b) inside)) vars bindings))
         (body (expand-r7rs-body (cddr x) inside (pair? vars) x)))
    (forget-variables vars)
    (if (null? bindings) body (make (map list vars values) body))))
(define (letrec-in-order bindings body) (list 'letrec bindings body)) ; the core's letrec is letrec*
(define-special 'letrec* (lambda (x set) (expand-letrec-r7rs letrec-in-order x set)))
;; The report's letrec (4.2.2) computes all values before any variable gets one. One can see that if a continuation captured in
;; one value is called later: the others must not change. It matters if two or more values are neither procedures nor constants.
;; Usually they do not refer to the variables, so a `let' around the procedures will do. Otherwise, they are assigned.
(define-special 'letrec
  (lambda (x set)
    (define (simple? b) (and (pair? (cadr b)) (memq (caadr b) '(lambda quote))))
    (define (refers? x vars)
      (if (pair? x) (and (not (eq? (car x) 'quote)) (or (refers? (car x) vars) (refers? (cdr x) vars))) (memq x vars)))
    (define (values-first bindings body)
      (let ((simple (filter simple? bindings)) (others (remove simple? bindings)))
        (cond ((or (null? others) (null? (cdr others))) (letrec-in-order bindings body))
              ((refers? (map cadr others) (map car bindings))
               (let ((new (map (lambda (b) (new-var (var-name (car b)))) others)))
                 (letrec-in-order (append simple (map (lambda (b) (list (car b) ''#f)) others))
                   (make-begin (list (list 'let (map (lambda (v b) (list v (cadr b))) new others)
                                           (make-begin (map (lambda (v b) (list 'set-local! (car b) v)) new others)))
                                     body)))))
              (else (make-let others (if (null? simple) body (letrec-in-order simple body)))))))
    (expand-letrec-r7rs values-first x set)))

(define (expand-let-syntax recursive?)
  (lambda (x set)
    (check-length x 3)
    (let* ((bindings (check-bindings-r7rs (cadr x) x)) (inside (add-scope (new-scope) set)) (context (make-context #f))
           (meanings (map (lambda (b) (syntax-meaning (cadr b) (if recursive? inside set) (if recursive? context #f))) bindings)))
      (for-each (lambda (b m) (bind-identifier! (car b) inside m)) bindings meanings)
      (expand-r7rs-body (cddr x) inside (pair? bindings) x context))))
(define-special 'let-syntax (expand-let-syntax #f))
(define-special 'letrec-syntax (expand-let-syntax #t))

(for-each (lambda (name)
            (define-special name (lambda (x set) (r7rs-error "a definition is not allowed here:" x))))
          '(define define-syntax begin-for-syntax))
(for-each (lambda (name)
            (define-special name (lambda (x set) (r7rs-error "bad use of auxiliary syntax:" x))))
          '(else => ... _ unquote unquote-splicing syntax-rules))

;; Included files are read as they are met, and take the place of the form.
;; Paths are relative to the file with the form: 4.1.7. (If a macro made it, to the file that uses the macro.)
(define (included-forms names fold? x)
  (check-form (and (pair? names) (every text? names)) x)
  (append-map (lambda (name)
                (let ((path (source-path (text->utf8 name) (place-of (list x)))))
                  (if (not (there? path)) (r7rs-error (string-append "there is no file " path ":") x))
                  (read-source-file path fold? (member (let ((place (place-of (list x)))) (if place (car place) source-file)) gambit-paths))))
              ;; What Gambit's _gambit#.scm defines is in (gambit), see lib/gambit/_gambit#.scm: including it adds nothing, also by the path that
              ;; path-expand makes of ~~lib/, whether a Gambit is installed there or not.
              (if gambit-program?
                  (filter (lambda (name) (let ((s (text->utf8 name))) (not (or (string=? s "~~lib/_gambit#.scm") (string-suffix? "/lib/_gambit#.scm" s))))) names)
                  names)))
(define (include-forms fold?)            ; they stand where the word `include' does
  (lambda (x)
    (check-form (list? x) x)
    (cons (base 'begin) (map (lambda (form) (wrap form (scopes-of (car x) '()))) (included-forms (cdr x) fold? x)))))
(define-r7rs-macro 'include (include-forms #f))
(define-r7rs-macro 'include-ci (include-forms #t))

(define (source-path path place)
  (if (string-prefix? "/" path) path (string-append (%directory-of (if place (car place) source-file)) path)))
(define (%directory-of path)
  (let loop ((i (string-length path)))
    (cond ((= i 0) "") ((eq? (string-ref path (- i 1)) #\/) (substring path 0 i)) (else (loop (- i 1))))))

;; All the forms of a file. Their positions are added to `source-places`.
(define (note-file path there?) (void))  ; for the compiler: what the program depends on, see src/r7rs-compile.scm
(define (there? path)                    ; that there is no such file is something to depend on, too
  (or (r7:file-exists? (utf8->text path)) (begin (note-file path #f) #f)))
(define gambit-paths '())                ; the files that were read as Gambit reads: the program, and what it includes
;; What a file written for Gambit says as a whole. Where it has (declare (not safe)), its for-each is Gambit's that checks nothing: it ends at
;; whatever is not a pair. Renamed in place, which keeps the positions.
(define (gambit-file forms)
  (define (walk x f) (if (pair? x) (begin (f x) (walk (car x) f) (walk (cdr x) f))))
  (define unsafe? #f)
  (define c? #f)
  (walk forms (lambda (x)
                (cond ((and (eq? (car x) 'declare) (pair? (cdr x)) (member '(not safe) (cdr x))) (set! unsafe? #t))
                      ((memq (car x) '(c-declare c-lambda c-define-type c-initialize)) (set! c? #t)))))
  (if unsafe? (walk forms (lambda (x) (if (eq? (car x) 'for-each) (set-car! x (string->symbol "##for-each"))))))
  ;; A file with C: what its static functions and macros are called holds only in it, see lib/gambit/gambit-c.scm.
  ;; The names that c-lambda gives are numbered from a place of the file's own: modules that are compiled each by itself must not meet.
  (if c? (cons (list (string->symbol "##c-module") (file-number forms)) forms) forms))
(define (file-number forms)              ; of what the file says: files of the same name in two directories differ
  (let* ((text (with-output-to-string (lambda () (write forms)))) (n (string-length text)))
    (let loop ((i 0) (number 1))
      (if (= i n) number (loop (+ i 1) (remainder (+ (* number 131) (char->integer (string-ref text i))) 1000000007))))))
(define (read-source-file path fold? . gambit)
  (let* ((gambit? (and (pair? gambit) (car gambit) #t))
         (port (%make-input path (%open-file path 0) (make-string 4096 0) 0))
         (shown (shown-path path))
         (note (lambda (pair line) (identity-set! source-places pair (cons shown line))))
         (reader (make-reader port note fold? '() gambit?)))
    (note-file path #t)                  ; before we read it: if somebody saves it now, it does not count as the same next time
    (if gambit? (set! gambit-paths (cons path (cons shown gambit-paths))))
    (let loop ((forms '()))
      (if (%r7-more? reader)
          (loop (cons (%read-next reader) forms))
          (begin (close-input-port port) (let ((forms (reverse forms))) (if gambit? (gambit-file forms) forms)))))))

;; 4.3.3: like `error', so these are the message and the irritants. The message starts with the place of the macro use.
(define-r7rs-macro 'syntax-error
  (lambda (x)
    (check-length x 2)
    (let ((l (strip (cdr x))))
      (check-form (text? (car l)) x)
      (r7:raise (make-condition 'syntax (located (text->utf8 (car l)) x) (cdr l))))))

;; ---- Derived forms, written as procedures ----------------------------------------------------------

;; (case key ((datum ...) body ...) ... (else body ...)), where a body can be => f
(define-r7rs-macro 'case
  (lambda (x)
    (check-length x 3)
    (let ((key (base 'key)))
      (define (test d) (list (base (if (or (fixnum? d) (identifier? d) (char? d) (null? d)) 'eq? 'eqv?))
                             key (list (base 'quote) d)))
      (define (clause c)
        (let ((c (plain c)))
          (check-length c 2)
          (cons (cond ((standard? (car c) 'else '()) (base 'else))
                      (else (let ((data (plain (car c)))) (check-form (list? data) c) (cons (base 'or) (map test data)))))
                (if (standard? (cadr c) '=> '())
                    (begin (check-form (= (length c) 3) c) (list (list (caddr c) key)))
                    (cdr c)))))
      (list (base 'let) (list (list key (cadr x)))
            (cons (base 'cond) (map clause (cddr x)))))))

;; Constant parts of the template stay as they are: only what surrounds an unquote is taken apart.
;; Expanded by walking through the template with its depth of nesting: Bawden, "Quasiquotation in Lisp", 1999.
(define-r7rs-macro 'quasiquote
  (lambda (x)
    (define (constant x set) (list (base 'quote) (wrap x set)))
    ;; (e) if x is (name e), else #f
    (define (operand x name set)
      (and (pair? x) (standard? (car x) name set)
           (let ((l (plain (cdr x)))) (and (pair? l) (null? (cdr l)) (list (wrap (car l) set))))))
    ;; (name e) in a template inside of another. The list (e) is a template, too: e can be ,@l, for no or several elements.
    (define (nest name x set depth) (list (base 'cons) (constant name '()) (template (cdr x) set depth)))
    (define (template x set depth)
      (cond ((stx? x) (template (stx-datum x) (join set (stx-scopes x)) depth))
            ((not (or (pair? x) (vector? x))) (constant x set))
            ((vector? x) (list (base 'list->vector) (template (vector->list x) set depth)))
            ((operand x 'unquote set) => (lambda (e) (if (= depth 1) (car e) (nest 'unquote x set (- depth 1)))))
            ((operand x 'quasiquote set) => (lambda (e) (nest 'quasiquote x set (+ depth 1))))
            ((operand (bare (car x)) 'unquote-splicing (scopes-of (car x) set))
             => (lambda (e)
                  (cond ((> depth 1)
                         (list (base 'cons) (nest 'unquote-splicing (bare (car x)) (scopes-of (car x) set) (- depth 1)) (template (cdr x) set depth)))
                        ((null? (bare (cdr x))) (car e))
                        (else (list (base 'append) (car e) (template (cdr x) set depth))))))
            ((quasi-constant? x set) (constant x set))
            (else (list (base 'cons) (template (car x) set depth) (template (cdr x) set depth)))))
    ;; Nothing that could be an unquote inside
    (define (quasi-constant? x set)
      (cond ((stx? x) (quasi-constant? (stx-datum x) (join set (stx-scopes x))))
            ((pair? x) (and (quasi-constant? (car x) set) (quasi-constant? (cdr x) set)))
            ((vector? x) (quasi-constant? (vector->list x) set))
            (else (not (or (standard? x 'unquote set) (standard? x 'unquote-splicing set) (standard? x 'quasiquote set))))))
    (check-form (and (list? x) (= (length x) 2)) x)
    (template (cadr x) '() 1)))

;; The values go to temporary variables first: the expressions must not see the others.
(define-r7rs-macro 'let-values
  (lambda (x)
    (check-length x 3)
    (let ((clauses (map plain (check-list (plain (cadr x)) x))))
      (check-form (every (lambda (b) (and (list? b) (= (length b) 2))) clauses) x)
      (let loop ((l clauses) (bindings '()))
        (if (null? l)
            (cons (base 'let) (cons (reverse bindings) (cddr x)))
            (let* ((formals (plain (caar l))) (ids (formal-names formals)) (new (map temporary ids)))
              (list (base 'call-with-values)
                    (list (base 'lambda) '() (cadar l))
                    (list (base 'lambda) (rename-formals formals (map cons ids new))
                          (loop (cdr l) (append-reverse (map list ids new) bindings))))))))))
(define (check-list l x) (check-form (list? l) x) l)

;; (define-values formals e): e gives a list, from which we take the values.
(define-r7rs-macro 'define-values
  (lambda (x)
    (check-form (and (list? x) (= (length x) 3)) x)
    (let* ((all (base 'values)) (formals (plain (cadr x))) (ids (formal-names formals)) (new (map temporary ids)))
      (cons (base 'begin)
            (cons (list (base 'define) all
                        (list (base 'call-with-values) (list (base 'lambda) '() (caddr x))
                              (list (base 'lambda) (rename-formals formals (map cons ids new))
                                    (cons (base 'vector) new))))
                  (map (lambda (id i) (list (base 'define) id (list (base 'vector-ref) all i)))
                       ids (iota (length ids))))))))

(define (formal-names l)
  (cond ((pair? l) (check-form (identifier? (car l)) l) (cons (car l) (formal-names (cdr l))))
        ((null? l) '())
        (else (check-form (identifier? l) l) (list l))))
(define (rename-formals l new)
  (cond ((pair? l) (cons (rename-formals (car l) new) (rename-formals (cdr l) new)))
        ((null? l) l)
        (else (cdr (assq l new)))))

;; (select clause ...) of (tower threads): see lib/threads.scm, whose `%select' does
;; the work. The names of the clauses are recognized by their spelling: they mean
;; nothing elsewhere, and a program may well have a variable `timeout'.
(define-r7rs-macro 'select
  (lambda (x)
    (let ((chosen (base 'chosen)) (operations '()) (limit #f) (else? #f))
      (define (operation! channel value)
        (set! operations (cons (list (base 'cons) channel value) operations))
        (- (length operations) 1))
      (define (is? c name n)            ; ((name x ...) e ...) with n elements in the first list
        (and (list? (car c)) (= (length (car c)) n) (identifier? (caar c)) (eq? (bare (caar c)) name)))
      ;; -> clause of `cond'
      (define (clause form)
        (define c (let ((l (plain form))) (if (pair? l) (cons (plain (car l)) (cdr l)) l)))
        (define (when-chosen tag bindings)
          (list (list (base 'eq?) (list (base 'car) chosen) (list (base 'quote) tag))
                (cons (base 'let) (cons bindings (if (null? (cdr c)) (list (list (base 'if) #f #f)) (cdr c))))))
        (check-length c 1)
        (cond ((is? c 'receive 3)
               (when-chosen (operation! (caddr (car c)) #f) (list (list (cadr (car c)) (list (base 'cdr) chosen)))))
              ((is? c 'send 3)
               (when-chosen (operation! (cadr (car c)) (list (base 'list) (caddr (car c)))) '()))
              ((and (is? c 'timeout 2) (not limit)) (set! limit (cadr (car c))) (when-chosen 'timeout '()))
              ((and (identifier? (car c)) (eq? (bare (car c)) 'else)) (set! else? #t) (when-chosen 'else '()))
              (else (check-form #f form))))
      (check-length x 2)
      (let ((clauses (map clause (cdr x))))
        (list (base 'let)
              (list (list chosen (list (base '%select) (cons (base 'vector) (reverse operations))
                                       (if limit (list (base 'inexact) limit) #f) else?)))
              (cons (base 'cond) clauses))))))

;; (define-record-type name (constructor field ...) predicate (field accessor [modifier]) ...)
;; The representation is that of define-record in lib/macros.scm. Instead of
;; (constructor field ...) we accept a name alone, for all fields, or #f.
(define-r7rs-macro 'define-record-type
  (lambda (x)
    (check-length x 4)
    (let* ((type (let ((type (plain (cadr x)))) (if (pair? type) (car type) type)))
           (constructor (plain (caddr x))) (predicate (cadddr x))
           (fields (map (lambda (f) (if (identifier? f) (list f) (plain f))) (cddddr x)))
           (names (map car fields)) (r (base 'r)) (v (base 'v)))
      (define (among? f l) (any (lambda (x) (same-name? f '() x '())) l))
      (define (quoted x) (list (base 'quote) x))
      (define (define-it name params body) (list (base 'define) (cons name params) body))
      (define (trap name) (list (base '%trap) type r (quoted name))) ; see lib/errors.scm
      (define (checked body failure) (list (base 'if) (list (base '%record?) r type) body failure))
      (check-form (and (identifier? type)
                       (every (lambda (f) (and (list? f) (<= 1 (length f) 3) (every identifier? f))) fields)
                       (let different? ((l names)) (or (null? l) (and (not (among? (car l) (cdr l))) (different? (cdr l)))))
                       (or (not constructor) (identifier? constructor)
                           (and (list? constructor) (every (lambda (f) (among? f names)) (cdr constructor)))))
                  x)
      `(,(base 'begin)
        (,(base 'define) ,type
         (,(base '%record) #f ,(quoted (record-name type)) ,(quoted names)))
        ,@(if constructor
              (let ((params (if (pair? constructor) (cdr constructor) names)))
                (list (define-it (if (pair? constructor) (car constructor) constructor) params
                        `(,(base '%record) ,type ,@(map (lambda (f) (if (among? f params) f #f)) names)))))
              '())
        ,@(if predicate (list (define-it predicate (list r) (list (base '%record?) r type))) '())
        ,@(apply append (map
           (lambda (f i)
             (append
              (if (pair? (cdr f))
                  (list (define-it (cadr f) (list r)
                          (checked (list (base '%record-ref) r i) (trap (cadr f)))))
                  '())
              (if (= (length f) 3)
                  (list (define-it (caddr f) (list r v)
                          (checked (list (base '%record-set!) r i v) (trap (caddr f)))))
                  '())))
           fields (iota (length fields) 1)))))))

;; The type <point> is shown as point.
(define (record-name type)
  (let* ((s (symbol-name (bare type))) (n (string-length s)))
    (if (and (> n 2) (string-prefix? "<" s) (string-suffix? ">" s)) (string->symbol (substring s 1 (- n 1))) type)))

;; (cond-expand (requirement form ...) ... [(else form ...)])
;; Two extensions of requirements, to work with sources of Gambit and Gerbil:
;; ,e                          e is computed while we expand: any expression, which may use (compilation-target? name)
;; (compilation-target t ...)  Gambit's. A name asks what the code is compiled for; a list (x), or (_) for any, asks
;;                             whether it is interpreted: by `eval', or by us while we expand, and then on x.
(define-r7rs-macro 'cond-expand
  (lambda (x) (cons (base 'begin) (cond-expand-forms x (lambda (e) (computed-at-the-next-phase e '()))))))

(define compiled-targets #f)             ; while we compile a program, its targets
(define interpreter-targets '(C))        ; where `eval' runs
(define (current-targets) (or compiled-targets interpreter-targets))
(define (target? t)
  (let ((interpreted? (or (> current-phase 0) (not compiled-targets))) (t (plain t)))
    (if (pair? t)
        (and interpreted? (null? (cdr t)) (let ((x (bare (car t)))) (if (or (eq? x '_) (memq x interpreter-targets)) #t #f)))
        (and (not interpreted?) (if (memq (bare t) compiled-targets) #t #f)))))

;; (compilation-target? name) and (current-compilation-target) are there at expansion time without an import, unless
;; the program defines the name itself.
(define (of-expansion? id name) (and (> current-phase 0) (eq? (bare id) name) (not (refused-extension? '(tower syntax)))))
(define (compilation-target-test x)
  (check-form (and (list? x) (= (length x) 2) (identifier? (cadr x))) x)
  (constant (if (memq (bare (cadr x)) (current-targets)) #t #f)))
(set-symbol-value! 'current-compilation-target (lambda () (car (current-targets))))

(define (computed-at-the-next-phase e set)
  (at-phase (+ current-phase 1)
    (lambda () (let ((code (expand-r7rs e set))) (note-evaluated code) (eval-core code)))))

(define (cond-expand-forms x evaluate)
  (define (extension)
    (if (refused-extension? '(tower syntax)) (r7rs-error "an extension of Tower, which programs in pure R7RS (--r7rs) do not have:" x)))
  (define (true? r)
    (let* ((r (plain r)) (op (if (pair? r) (bare (car r)) #f)))
      (check-form (or (identifier? r) (list? r)) x)
      (case (if (and op (standard? (car r) 'unquote '())) 'unquote op)
        ((unquote) (extension) (check-length r 2) (if (evaluate (cadr r)) #t #f))
        ((#f) (let ((s (bare r))) (or (eq? s 'else) (if (memq s (r7:features)) #t #f))))
        ((and) (every true? (cdr r)))
        ((or) (any true? (cdr r)))
        ((not) (not (true? (cadr r))))
        ((compilation-target) (extension) (any target? (cdr r)))
        ((library) (let ((name (strip (cadr r)))) (and (not (refused-extension? name)) (library-exists? name))))
        (else (r7rs-error "bad requirement:" x)))))
  (let ((clause (find (lambda (c) (check-length c 1) (true? (car c))) (map plain (cdr x)))))
    (if clause (cdr clause) '())))

;; ---- syntax-rules -----------------------------------------------------------------------------------

;; What an expression that defines syntax means: (syntax-rules ...), a macro use that gives one, the name of other
;; syntax; or it is computed, at the next phase.
(define (syntax-meaning x set context)
  ((at-phase (+ current-phase 1)
     (lambda ()
       (let* ((entry (expand-macros x set)) (x (car entry)) (set (cdr entry)) (meaning (and (identifier? x) (lookup x set))))
         (cond ((and (pair? x) (standard? (car x) 'syntax-rules set))
                (let ((macro (make-macro (syntax-rules x set) context #f))) (lambda () macro)))
               ((or (special? meaning) (macro? meaning)) (lambda () meaning))
               (else (let ((code (expand-r7rs x set))) (note-evaluated code) (lambda () (computed-macro (eval-core code) context))))))))))

;; (syntax-rules [ellipsis] (literal ...) (pattern template) ...), standing in a place with this set -> transformer
(define (syntax-rules x set)
  (let* ((custom (if (and (pair? (cdr x)) (identifier? (cadr x))) (cadr x) #f))
         (rest (if custom (cddr x) (cdr x))))
    (check-form (and (list? x) (pair? rest)) x)
    (let ((literals (plain (car rest))))
      (define (literal? id set-id) (any (lambda (l) (same-name? l set id set-id)) literals))
      (define (ellipsis? id set-id)
        (and (not (literal? id set-id)) (if custom (same-name? custom set id set-id) (standard? id '... set-id))))
      (define (translate rule)           ; -> #(pattern template number-of-variables)
        (let* ((l (plain rule)) (whole (if (pair? l) (plain (car l)) #f)))
          (check-form (and (list? l) (= (length l) 2) (pair? whole)) rule)
          ;; The first element of the pattern stands for the macro.
          (let* ((p (translate-pattern (cdr whole) set literal? ellipsis? (lambda (id set-id) (standard? id '_ set-id))))
                 (variables (cdr p)))
            (define (variable id set-id)
              (let ((v (find (lambda (v) (same-name? (car v) '() id set-id)) variables))) (if v (cdr v) #f)))
            (vector (car p) (translate-template (cadr l) set variable ellipsis? (lambda (set) set)) (length variables)))))
      (check-form (and (list? literals) (every identifier? literals)) x)
      (let ((rules (map translate (cdr rest))))
        ;; An operand passes through unchanged. So only what the template inserts gets the scope of the expansion.
        (lambda (form set)
          (let loop ((l rules))
            (if (null? l) (r7rs-error "no rule of the macro matches:" form)
                (let ((values (make-vector (vector-ref (car l) 2) #f)))
                  (if (match! (vector-ref (car l) 0) (cdr form) set values)
                      (fill-template (vector-ref (car l) 1) values (new-expansion-scope))
                      (loop (cdr l)))))))))))

;; ---- Libraries -----------------------------------------------------------------------------------------

;; name -> ((external name . meaning) ...)
(define (library-key name)
  (check-form (and (list? name) (pair? name)
                   (every (lambda (x) (or (symbol? x) (and (fixnum? x) (>= x 0)))) name))
              name)
  name)

;; What a library consists of. It becomes part of the program when it is imported at phase 0. To run it at another
;; phase, see src/phases.scm.
(define-record library
  imports                                ; those of its imports that are libraries like this one
  code                                   ; core expressions and definitions
  linked?                                ; is it part of the program?
  phases)                                ; at which others it has been run
(define libraries (make-table))          ; prefix of its globals -> library

;; Those of the libraries that became part of the program while the forms that import them were expanded, latest first.
(define library-items '())
(define (link! library)
  (when (not (library-linked? library))
    (set-library-linked?! library #t)
    (for-each link! (reverse (library-imports library)))
    (set! library-items (append-reverse (library-code library) library-items))))

(define loading '())                     ; files of libraries met so far

;; For `eval' in a program: the libraries that the program contains, by the prefix of their globals. Their bodies are not expanded again.
;;   exports: ((name . meaning) ...), but for a macro its name in the library stands for the meaning
;;   variables: ((name . global) ...), all that it defines
;;   contents: a text, its import sets and the forms that define macros; or #f, if it exports none
;;   definition: a text, all of it: for transformers that call its procedures, see `library-of' in src/phases.scm
(define included-libraries (make-table)) ; prefix -> (name exports variables contents definition)
(define (find-included! name)
  (let ((l (table-ref included-libraries (standard-prefix name) #f)))
    (if l
        (let ((exports (cadr l)) (contents (cadddr l)))
          (table-set! library-exports name
                      (if contents
                          (let ((module (new-module (standard-prefix name))))
                            (set-contents! module (caddr l) (%read-literal contents))
                            (map (lambda (e) (if (pair? (cdr e)) e (cons (car e) (lookup (cdr e) (module-scopes module))))) exports))
                          exports))))))
(define (set-contents! module variables contents)        ; contents: (import-sets form ...)
  (let ((saved source-file))
    (set! source-file "")
    (at-phase 0
      (lambda ()
        (import! (car contents) module)
        (for-each (lambda (v) (bind-identifier! (car v) (module-scopes module) (cons 'global (cdr v)))) variables)
        (expand-top-level (cdr contents) module)))
    (set! source-file saved)))
(define (included-library prefix)        ; as a `library' record, or #f
  (let ((l (table-ref included-libraries prefix #f)) (saved source-file))
    (and l
         (begin
           (set! source-file "")
           (let ((library (at-phase 0 (lambda () (define-library (%read-literal (list-ref l 4)))))))
             (set-library-linked?! library #t)
             (set! source-file saved)
             library)))))
;; What the compiler keeps for that. The forms that define macros at the top level that was expanded last; or #f, if a macro made one of them.
(define syntax-forms '())
;; What eval gets to define the program's macros. A macro made by a macro can't be given: a program for Gambit goes on without it, as
;; the other way, all of its forms expanded again, left its eval without (gambit).
(define (note-syntax-form! x)
  (set! syntax-forms (and syntax-forms (if (eq? (strip x) x) (cons x syntax-forms) (and gambit-program? syntax-forms)))))
(define library-forms (make-table))      ; name -> (syntax-forms module . its definition, with what it includes in place, and without conditions)

(define (note-library-file name path) (void))   ; for the REPL: src/r7rs-repl.scm
(define (note-library name) (void))      ; for the compiler: src/r7rs-specialize.scm

;; What a library exports, after loading it from its file if necessary.
(define (find-library name)
  (note-library name)
  (or (table-ref library-exports (library-key name) #f)
      (begin (find-included! name) (table-ref library-exports (library-key name) #f))
      (let ((path (library-path name)))
        (if (not path) (r7rs-error "library not found:" name))
        (let ((saved source-file))
          (if (member path loading) (r7rs-error "libraries that import each other:" name))
          (set! loading (cons path loading))
          (note-library-file name path)
          (set! source-file path)
          (at-phase 0
            (lambda ()
              (for-each (lambda (form)
                          (check-form (and (pair? form) (eq? (car form) 'define-library)) form)
                          (within form (lambda () (define-library form))))
                        (read-source-file path #f))))
          (set! source-file saved))
        (or (table-ref library-exports name #f) (r7rs-error "the file does not define this library:" name)))))

(define (library-exists? name)
  (or (table-has? library-exports (library-key name)) (table-has? included-libraries (standard-prefix name)) (let ((path (library-path name))) (if path (note-file path #t)) (if path #t #f))))

;; (a b 1) is in a/b/1.sld, next to the main program; or in its project, or one that that uses (src/r7rs-project.scm);
;; or else among those that come with us: lib/srfi/.
(define library-root "")
(define project-directories '())         ; ((name or #f . directory) ...)
(define (installed-libraries) #f)        ; their directory, if there is one: src/r7rs-compile.scm
(define (library-path name)
  (let ((file (string-append (string-join (map (lambda (x) (if (symbol? x) (symbol-name x) (number->string x))) name) "/") ".sld")))
    (any (lambda (directory)
           (let ((path (if directory (string-append directory file) #f)))
             (if (and path (there? path)) path #f)))
         (append (list library-root)
                 (map cdr (filter (lambda (p) (or (not (car p)) (eq? (car p) (car name)))) project-directories))
                 (list (installed-libraries))))))
;; Positions do not tell where we are installed: C code and backtraces are the same everywhere.
(define (shown-path path)
  (let ((directory (installed-libraries)))
    (if (and directory (string-prefix? directory path))
        (string-append "lib/" (substring path (string-length directory) (string-length path)))
        (let ((fetched (fetched-libraries)))
          (if (and fetched (string-prefix? fetched path)) (substring path (string-length fetched) (string-length path)) path)))))
(define (fetched-libraries) #f)          ; where projects of others are: src/r7rs-project.scm

;; The global variables of library (a b) are named (a b)x. No symbol of the core
;; contains a parenthesis.
;; The start of the names of a library's globals. A program with `eval` sets
;; `instance`, so that libraries loaded then from files do not touch others with the same names.
(define instance "")
(define module-mark "")                  ; in a side module, for the numbered names of its main module: see compile-r7rs-module
(define (library-prefix name)
  (let ((prefix (standard-prefix name))) (if (table-has? included-libraries prefix) prefix (string-append instance prefix))))
(define (standard-prefix name) (string-append "(" (string-join (map (lambda (x) (if (symbol? x) (symbol-name x) (number->string x))) name) " ") ")"))

;; tower --r7rs: programs in pure R7RS do not have the extensions. Libraries that come with us, as (srfi 1), are made with them.
(define pure-r7rs? #f)
(define (refused-extension? name)
  (and pure-r7rs? (pair? name) (eq? (car name) 'tower) (not (and source-file (string-prefix? (installed-libraries) source-file)))))

(define names-of-core '())               ; what was imported from (tower core): macros may bring these names into code for `eval'
;; An import set -> ((name . meaning) ...)
(define (import-set x)
  (define (modifier? name) (and (eq? (car x) name) (pair? (cdr x)) (pair? (cadr x))))
  (define (entry name l) (or (assq name l) (within x (lambda () (r7rs-error "not exported by the library:" name)))))
  (check-form (and (list? x) (pair? x)) x)
  (cond ((refused-extension? (if (modifier? 'only) (cadr x) x)) (r7rs-error "an extension of Tower, which programs in pure R7RS (--r7rs) do not have:" x))
        ((and (modifier? 'only) (equal? (cadr x) '(tower core)))        ; it has too many names to list them
         (set! names-of-core (append (cddr x) names-of-core))
         (map (lambda (name)            ; %gambit-unit is no procedure but a special form (modules.py writes it, lib/gambit/gambit.sld)
                (cons name (if (eq? name '%gambit-unit) (lookup name base-scopes) (cons 'global name))))
              (cddr x)))
        ((modifier? 'only)
         (let ((l (import-set (cadr x)))) (map (lambda (name) (entry name l)) (cddr x))))
        ((modifier? 'except)
         (let ((l (import-set (cadr x))))
           (for-each (lambda (name) (entry name l)) (cddr x))
           (filter (lambda (e) (not (memq (car e) (cddr x)))) l)))
        ((modifier? 'prefix)
         (check-form (= (length x) 3) x)
         (map (lambda (e) (cons (symbol-append (caddr x) (car e)) (cdr e))) (import-set (cadr x))))
        ((modifier? 'rename)
         (let ((l (import-set (cadr x))))
           (for-each (lambda (r) (check-form (and (list? r) (= (length r) 2)) x) (entry (car r) l)) (cddr x))
           (map (lambda (e) (let ((r (assq (car e) (cddr x)))) (if r (cons (cadr r) (cdr e)) e))) l)))
        ((and (equal? x '(tower schedules)) (not steps?))
         (r7rs-error "only for programs that are run with `tower explore':" x))
        (else (find-library x))))

;; (for-syntax set ...) imports for the next phase, and can contain others.
(define (import! sets module)
  (for-each (lambda (set)
              (cond ((and (pair? set) (eq? (car set) 'for-syntax)) (at-phase (+ current-phase 1) (lambda () (import! (cdr set) module))))
                    (else
                     (for-each (lambda (e) (bind-identifier! (car e) (module-scopes module) (program-meaning (car e) (cdr e) module))) (import-set set))
                     (if (= current-phase 0) (import-code! (imported-library set) module)))))
            sets))
;; In a module for a program (--base): what the program defines under a name that is also a library's is what that name means in the module, as
;; it does in the program's own forms. The program's names are main: and the name.
(define program-own-meanings '())        ; main:name of what the program defines
(define (program-meaning name meaning module)
  (if (and (pair? program-own-meanings) (= current-phase 0) (string=? (module-name module) "main:") (symbol? name))
      (let ((global (module-global name module)))
        (if (memq global program-own-meanings) (cons 'global global) meaning))
      meaning))
(define (imported-library set)           ; or #f, for a standard one
  (if (and (memq (car set) '(only except prefix rename)) (pair? (cdr set)) (pair? (cadr set)))
      (imported-library (cadr set))
      (table-ref libraries (library-prefix set) #f)))
(define (import-code! library module)
  (let ((importer (module-library module)))
    (cond ((not library))
          (importer (set-library-imports! importer (cons library (library-imports importer))))
          (else (link! library)))))

(define (define-library x)
  (check-length x 2)
  (let* ((name (library-key (cadr x))) (library (make-library '() '() #f '())) (module (new-module (library-prefix name))))
    (define exports '())                 ; ((internal external declaration) ...)
    (define body '())                    ; forms, latest first
    (define imports '())                 ; import declarations, latest first
    (define (declaration d)
      (check-form (and (list? d) (pair? d)) d)
      (case (car d)
        ((export)
         (for-each (lambda (e)
                     (check-form (or (symbol? e) (and (list? e) (= (length e) 3) (eq? (car e) 'rename))) d)
                     (set! exports (cons (if (symbol? e) (list e e d) (list (cadr e) (caddr e) d)) exports)))
                   (cdr d)))
        ((import) (set! imports (cons d imports)) (within d (lambda () (import! (cdr d) module))))
        ((begin) (set! body (append-reverse (cdr d) body)))
        ((include include-ci)
         (set! body (append-reverse (included-forms (cdr d) (eq? (car d) 'include-ci) d) body)))
        ((include-library-declarations) (for-each declaration (included-forms (cdr d) #f d)))
        ((cond-expand)
         (for-each declaration
                   (cond-expand-forms d (lambda (e) (in-module module (lambda () (computed-at-the-next-phase e (module-scopes module))))))))
        (else (r7rs-error "bad library declaration:" d))))
    (set-module-library! module library)
    (for-each declaration (cddr x))
    (let ((items (expand-top-level (reverse body) module)))
      (warn-of-second-definitions items (library-prefix name))
      (table-set! library-exports name
                  (map (lambda (e)
                         (cons (cadr e)
                               (or (lookup (car e) (module-scopes module)) (within (caddr e) (lambda () (r7rs-error "exported but not defined:" (car e)))))))
                       exports))
      (table-set! library-forms name
                  `(,syntax-forms ,module define-library ,name (export ,@(map (lambda (e) (if (eq? (car e) (cadr e)) (car e) `(rename ,(car e) ,(cadr e)))) (reverse exports)))
                     ,@(reverse imports) (begin ,@(reverse body))))
      (set-library-code! library items)
      (table-set! libraries (library-prefix name) library)
      library)))

;; In a program a second definition is an assignment (R7RS 5.3.1). In a library it is a mistake, but not one that has to stop anybody: the last one counts.
(define (warn-of-second-definitions items prefix)
  (define places (make-table))
  (for-each (lambda (i)
              (match i
                (('define g e)
                 (let ((place (match e (('lambda _ _ _ _ (position . _)) (if (string? position) position #f)) (_ #f))))
                   (if (table-has? places g) (warn place "a second definition, in a library, of" (string->symbol (substring (symbol->string g) (string-length prefix) (string-length (symbol->string g))))))
                   (table-set! places g #t)))
                (_ #f)))
            items))

;; ---- Top level -----------------------------------------------------------------------------------------------

;; Expand the forms of a library or program. Returns a list of core expressions
;; and definitions (define g e), as src/optimize.scm wants them.
(define (expand-top-level forms module)
  (set! syntax-forms '())
  (in-module module (lambda () (expand-definitions forms (module-scopes module)))))
(define (note-item! item module) (void)) ; for the debugger, which may expand it again
(define (expand-definitions forms set)
  (define (expand item)
    (let ((e (expand-item item)))
      (if (and keep-source? (item-variable item)) (note-item! item current-module))
      (if (item-variable item) (list 'define (item-variable item) e) e)))
  (let ((items (scan-forms forms set (lambda () #f) define-global!)))
    (change-meanings! (reverse items) change-old)
    (let loop ((l items) (result '()))
      (cond ((null? l) (reverse result))
            ((change? (car l)) (change-meanings! (list (car l)) change-new) (loop (cdr l) result))
            (else (loop (cdr l) (cons (expand (car l)) result)))))))

;; Defined again, or for the first time (perhaps replacing an import)? A name that
;; a macro has inserted is a new variable, whatever it means there.
(define (define-global! id set)
  (let* ((module current-module) (symbol (bare id)) (all (defining-scopes id set)) (known (own-binding symbol all current-phase))
         (meaning (if known (binding-meaning known) #f)))
    (if (and (pair? meaning) (string-prefix? (module-prefix module) (symbol-name (cdr meaning))))
        (let ((g (variable-to-define (cdr meaning))))
          (if (not (eq? g (cdr meaning))) (bind! symbol all current-phase (cons 'global g) enclosing-forms))
          g)
        (let ((g (module-global (if (eq? all (module-scopes module)) symbol (numbered symbol module)) module)))
          (if (and inherited (pair? meaning) (eq? (car meaning) 'global) (eq? all (module-scopes module)))
              (set! inherited (cons (cons g (cdr meaning)) inherited)))
          (bind! symbol all current-phase (cons 'global g) enclosing-forms)
          g))))
(define (numbered symbol module)
  (let ((name (module-global symbol module)))
    (table-update! (module-counts module) name (lambda (n) (+ n 1)) 0)
    ;; `eval' counts on its own, from 1: it must not come to the names that the compiled program has.
    (symbol-append symbol "~" instance (if (string=? (module-name module) "main:") module-mark "") (number->string (table-ref (module-counts module) name 0)))))

;; A program written for Gambit (tower --gambit), where what is loaded later replaces what was there: docs/R7RS.md.
(define gambit-program? #f)
(define inherited #f)                    ; ((global . imported one) ...) for the imports that the program defines again
;; A program read with --gambit whose files are compiled by themselves (modules): what one of them defines again of (gambit), the others
;; must see, as in Gambit. There the definition assigns the variable of (gambit).
(define one-namespace? #f)
;; Until the definition of such a name it is the imported one. A name defined twice is assigned the second time. And procedures are there
;; from the beginning, as in a module that Gambit compiles with (declare (block)): one may be used before its definition.
(define (expand-gambit-program forms module)
  (set! inherited '())
  (let ((items (expand-top-level forms module)) (defined (make-table)))
    (for-each (lambda (p) (table-set! defined (car p) #t)) inherited)
    (if one-namespace?
        (let ((theirs (filter (lambda (p) (string-prefix? "(gambit)" (symbol->string (cdr p)))) inherited))
              (new (make-table)))
          (for-each (lambda (p) (table-set! new (car p) (cdr p))) theirs)
          (set! items (replace-globals (map (lambda (x) (if (and (eq? (car x) 'define) (table-ref new (cadr x) #f)) (cons 'set-global! (cdr x)) x)) items)
                                       new))
          (set! inherited (remove (lambda (p) (memq p theirs)) inherited))))
    (let loop ((l items) (procedures '()) (others '()))
      (if (null? l)
          (let ((first (map (lambda (p) (list 'define (car p) (list 'global (cdr p)))) (reverse inherited))))
            (set! inherited #f)
            (append first (reverse procedures) (reverse others)))
          (let ((x (car l)))
            (cond ((not (eq? (car x) 'define)) (loop (cdr l) procedures (cons x others)))
                  ((table-ref defined (cadr x) #f) (loop (cdr l) procedures (cons (cons 'set-global! (cdr x)) others)))
                  (else
                   (table-set! defined (cadr x) #t)
                   (if (makes-procedure? (caddr x)) (loop (cdr l) (cons x procedures) others) (loop (cdr l) procedures (cons x others))))))))))
;; Can the core expression e be evaluated before anything else? Also the form that a lambda with #!optional has.
(define (makes-procedure? e)
  (and (pair? e)
       (or (eq? (car e) 'lambda)
           (and (eq? (car e) 'let) (every (lambda (b) (makes-procedure? (cadr b))) (cadr e)) (makes-procedure? (caddr e))))))

;; The forms of a program: imports, libraries, then the rest. An import may also
;; come later, as at a REPL.
(define (expand-program forms module)
  (set! enclosing-forms '())
  (at-phase 0 (lambda () (expand-program-forms forms module))))
(define (expand-program-forms forms module)
  (let loop ((forms forms) (rest '()))
    (define (is? name) (and (pair? (car forms)) (eq? (caar forms) name) (not (lookup name (module-scopes module)))))
    (if (and (pair? forms) (or (is? 'import) (is? 'define-library))) (check-mutable module (car forms)))
    (cond ((null? forms) (if gambit-program? (expand-gambit-program (reverse rest) module) (expand-top-level (reverse rest) module)))
          ((is? 'import) (check-length (car forms) 1) (within (car forms) (lambda () (import! (cdar forms) module))) (loop (cdr forms) rest))
          ((is? 'define-library) (within (car forms) (lambda () (link! (define-library (car forms))))) (loop (cdr forms) rest))
          (else (loop (cdr forms) (cons (car forms) rest))))))
