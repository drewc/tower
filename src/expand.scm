;; The expander: source forms -> the core language.
;;
;; It resolves names, runs macros, and rewrites n-ary arithmetic. In its output
;; every form is one of:
;;
;;   (quote d)                     x           a local variable: a `var` record
;;   (global g)                    (set-local! x e)     (set-global! g e)
;;   (if a b c)                    (begin e e ...)
;;   (let ((x e) ...) e)           (letrec ((x e) ...) e)      evaluated in order
;;   (lambda name (x ...) rest? e source)
;;   (prim op e ...)               (call f e ...)
;;   (specialized e)               (hint kind e ...)           until specialize.scm has seen them

;; ---- Variables ------------------------------------------------------------------

;; Every binding gets its own record, so later passes never worry about names
;; and can keep notes in the fields.
(define-record var
  name id
  refs          ; number of references       (count pass)
  sets          ; number of assignments      (count pass)
  value         ; what it is bound to, or a replacement; varies by pass
  info          ; for the pass or back end currently running
  mentioned?    ; for the back end: does the code that it has just written use it?
  type)         ; types.scm

(define var-counter 0)
(define (new-var name)
  (set! var-counter (+ var-counter 1))
  (make-var (without-number name) var-counter 0 0 #f #f #f #f))
(define (copy-var x) (new-var (var-name x)))
(define (constant? x) (and (pair? x) (eq? (car x) 'quote)))

;; What `gensym` was given, for one of its symbols. Its number tells how many macros were used before:
;; in the C, a line more at the start of a program would change all that follows.
(define (without-number name)             ; or #f
  (define s (if name (symbol->string name) ""))
  (define end (let loop ((i (string-length s))) (if (and (> i 0) (char-numeric? (string-ref s (- i 1)))) (loop (- i 1)) i)))
  (if (or (= end 0) (= end (string-length s)) (eq? name (string->symbol s))) name (make-symbol (substring s 0 end))))

;; ---- Error messages ----------------------------------------------------------------

;; Line of each pair of the top-level form being compiled: ((pair . line) ...)
(define source-lines '())
(define mapped-path (lambda (path) path)) ; what it is called in what we write out: src/modules.scm, which programs that evaluate do not have
(define source-file "")

;; The form being expanded, and those around it, innermost first. If a macro has made
;; it, the first of them that has a line.
(define enclosing '())

;; Of the kind syntax are the messages that say where, already.
(define (mistake message . irritants) (raise (make-condition 'syntax message irritants)))
(define (syntax-error message form)
  (let* ((written (written-forms (cons form enclosing))) (user (if (pair? written) (car written) form))
         (message (string-append (place written source-file source-lines) ": " message)))
    (cond ((or (not (pair? form)) (eq? user form)) (mistake message form))
          ((calls-own-macro? user) (mistake message form 'in user))
          (else (mistake message user)))))
;; Those of the forms that somebody has written: they have a line. In place of one that a macro made in
;; `expand-head' there is the call of the macro, which is not in `enclosing' any more.
(define expanded-from '())                   ; ((form . the call of a macro that it was) ...)
(define (written-forms forms)
  (define (written? x) (assq x source-lines))
  (filter written? (map (lambda (x) (let ((m (if (written? x) #f (assq x expanded-from)))) (if m (cdr m) x))) forms)))
(define (calls-own-macro? x)             ; one of the program: what others and the compiler make says nothing to its user
  (and (symbol? (car x)) (table-ref macro-table (car x) #f)
       (let ((place (table-ref macro-places (car x) #f))) (and place (not (in-library? (car place)))))))
(define (place forms file lines)
  (let ((at (any (lambda (x) (assq x lines)) forms)))
    (if at (string-append file ":" (number->string (cdr at))) file)))

;; Where the program mentions global variables, for warnings (see compile.scm):
;; #(name number-of-arguments enclosing source-file source-lines); #f if it is not called,
;; set! if it is assigned
(define global-uses '())
(define note-uses? #f)
(define (note-use! name nargs)
  (if note-uses? (set! global-uses (cons (vector name nargs enclosing source-file source-lines) global-uses))))

;; Where global variables are assigned, the last one first: ((name . place) ...). Only at the end
;; of the file do we know whose they are.
(define assignments '())
(define (note-assignment! name)
  (set! assignments (cons (cons name (place enclosing source-file source-lines)) assignments)))

;; A macro of the library or a core form that gets something that no program should contain does
;; not check that: something fails inside of it. Then say where in the program; and also if a
;; macro calls `error', or a file to include is not there. The handler is that of a whole top-level form; the innermost form with a
;; line is what the user wrote.
(define (saying-where thunk)
  (with-handler
   (lambda (c)
     (if (and (condition? c) (pair? enclosing) (not (memq (condition-kind c) '(read syntax interrupt memory deadlock))))
         (let* ((written (written-forms enclosing)) (form (if (pair? written) (car written) (last enclosing))))
           (mistake (string-append (place (list form) source-file source-lines) ": "
                                   (if (and (pair? form) (not (memq (condition-kind c) '(error file))))
                                       (string-append "bad " (%brief (with-all-names (car form)) 30) ": ") "")
                                   (condition->string c) " in " (%brief (with-all-names form) 60))))
         (raise c)))
   thunk))

(define (check-syntax ok? form)
  (if (not ok?) (syntax-error "bad syntax" form)))

;; ---- Macros --------------------------------------------------------------------------

;; name -> procedure, or (params body ...) until it is first used.
(define macro-table (make-table))

;; Macros run while compiling, and may call functions defined in the program.
;; Such a function gets a second life at compile time, under the global name
;; `macro:f` so that it cannot clobber one of the compiler's own functions.
(define macro-helpers (make-table))      ; name -> source; or a procedure returning the core form
(define helper-prefix "macro:")

;; What src/modules.scm adds.
(define imports (make-table))            ; name of a variable -> its name in the module that defines it
(define top-forms (make-table))          ; name -> procedure from a top-level form to a list of core forms
(define (note-macro! name source) #f)    ; called for each macro of the program
(define (note-definition! name x) #f)    ; and for each definition, for src/debugger.scm

(define (register-macro! name procedure) (table-set! macro-table name procedure))

(define (find-macro name)
  (let ((m (table-ref macro-table name #f)))
    (if (pair? m)
        (let ((p (if (and (of-library? name) (not (assq name taken)) (not (only-library?)))
                     (as-library (lambda () (find-macro name)))       ; whatever the program has defined
                     (in-its-file name (lambda () (eval-at-compile-time (cons 'lambda m) name))))))
          (table-set! macro-table name p)
          p)
        (or m (let ((full (stands-for name))) (if full (find-macro full) #f))))))

;; Macros are expanded when they are first used. Their frames in the REPL should show where they are from.
(define macro-places (make-table))       ; name -> (source-file . source-lines)
(define (in-its-file name thunk)
  (let ((place (table-ref macro-places name #f)) (file source-file) (lines source-lines))
    (define (set-place! file lines) (set! source-file file) (set! source-lines lines))
    (if place (set-place! (car place) (cdr place)))
    (let ((result (thunk)))
      (set-place! file lines)
      result)))

(define (eval-at-compile-time form . name)
  (let ((outside low-level?))
    (set! low-level? #f)                 ; macros are not, even if we met this one there
    (let ((code (link-helpers (with-declarations #f (lambda () (expand-named (if (pair? name) (car name) #f) form '()))))))
      (set! low-level? outside)
      (eval-core code))))

(define (link-helpers x)
  (cond ((not (pair? x)) x)
        ((eq? (car x) 'quote) x)
        ((and (eq? (car x) 'global) (table-ref library-variables (cadr x) #f)) => (lambda (name) (list 'global name)))
        ((and (eq? (car x) 'global) (table-ref macro-helpers (cadr x) #f))
         (list 'global (macro-helper (cadr x))))
        ;; In the REPL, definitions replace what the macros of the library and of modules call.
        ((and (eq? (car x) 'global) interactive? (or (in-library? source-file) (only-library?)) (not (string-prefix? "%" (symbol->string (cadr x)))))
         (list 'global (library-variable (cadr x))))
        ((and (eq? (car x) 'global) (table-ref imports (cadr x) #f))
         (imported-helper (cadr x) source-file))
        ((and (eq? (car x) 'set-global!) (table-ref macro-helpers (cadr x) #f))
         (list 'set-global! (macro-helper (cadr x)) (link-helpers (caddr x))))
        ((eq? (car x) 'lambda)
         (match x (('lambda name params rest? body source)
                   (list 'lambda name params rest? (link-helpers body)
                         (if (pair? source) (list (car source)) #f)))))       ; its position will do
        (else (cons (link-helpers (car x)) (link-helpers (cdr x))))))

(define (imported-helper name where)
  (mistake (string-append where ": a macro cannot use a variable of another module while it runs; include that file:") name))

(define (macro-helper name)
  (let ((alias (symbol-append helper-prefix name)) (helper (table-ref macro-helpers name #f)))
    (if (not (symbol-bound? alias))
        (begin
          (set-symbol-value! alias #f)   ; stops the recursion
          (set-symbol-value! alias (if (procedure? helper) (eval-core (link-helpers (helper))) (eval-at-compile-time helper)))))
    alias))

;; ---- Lines ---------------------------------------------------------------------------------

;; Lines are not part of the core language. But if this is set, to a procedure (mark x line
;; outer e), then e, what x became, is replaced by what that returns, for each pair x. line is
;; that of x, outer that of the expression around it, or #f. The debugger does so, to run
;; a procedure line by line (src/debugger.scm), and the profiler.
(define mark-line #f)
(define current-line #f)                 ; that of the expression around

(define (expand-marked x env)
  (let* ((at (assq x source-lines)) (outer current-line) (line (if at (cdr at) outer)))
    (set! current-line line)
    (let ((e (expand-form x env)))
      (set! current-line outer)
      (if line (mark-line x line outer e) e))))

;; For the profiler (src/profile.scm): (begin (prim %line '"file:line") call), for all calls outside
;; of the library. That makes no code. It adds the line to the description of the place that
;; the call returns to. See simplify-marked and lower.
(define (mark-call x line outer e)
  (cond ((or (not (pair? e)) (string-prefix? "lib/" source-file)) e)
        ((unchecked? e) (list 'begin (cadr e) (mark-call x line outer (caddr e))))
        ((eq? (car e) 'call) (list 'begin (list 'prim '%line (list 'quote (string-append (mapped-path source-file) ":" (number->string line)))) e))
        (else e)))
(define (marked-call? x)
  (and (pair? x) (eq? (car x) 'begin) (pair? (cadr x)) (eq? (car (cadr x)) 'prim) (eq? (cadr (cadr x)) '%line)))
;; And (begin (prim %inside 'inlinee ['"file:line"]) e): e is the body of a procedure of the program that
;; has been inlined here; and the line of the call, if calls are marked. See `mark-of' in optimize.scm, and lower-inside.
(define (inlined? x)
  (and (pair? x) (eq? (car x) 'begin) (pair? (cadr x)) (eq? (car (cadr x)) 'prim) (eq? (cadr (cadr x)) '%inside)))
(define (marked? x) (or (marked-call? x) (inlined? x) (unchecked? x) (inlining? x)))      ; the last two: declare.scm
(define (without-marks x) (if (marked? x) (without-marks (caddr x)) (map-core without-marks x)))

;; ---- Expressions ------------------------------------------------------------------------

;; env: ((name . var) ...). A local variable shadows macros and core forms.
(define (expand x env)
  (cond ((symbol? x) (expand-name x env))
        ((pair? x)
         (let ((outside enclosing))
           (set! enclosing (cons x outside))
           (let ((e (if (and mark-line (not low-level?)) (expand-marked x env) (expand-form x env))))
             (set! enclosing outside)
             e)))
        ((null? x) (syntax-error "() is not an expression, quote it" x))
        (else (list 'quote x))))

(define (expand-form x env)
  (let ((head (car x)))
    (if (and (symbol? head) (not (assq head env)))
        (let ((form (table-ref core-forms head #f)))
          (if form
              (if (and announcing? (memq head '(if set!))) (add-position (form x env) x) (form x env))
              (let ((macro (find-macro head)))
                (if macro
                    (expand (expand-macro macro x) env)
                    (expand-call x env)))))
        (expand-call x env))))

(define (expand-macro macro x)
  (check-syntax (list? x) x)
  (if (and (pair? taken) (library-macro? (car x)))
      (expand-with taken '() macro (cdr x))
      (apply macro (cdr x))))

;; ---- What macros expand to, and what the program defines ----------------------------------------

;; At top level, too, the later definition wins over a macro, from there on. But whatever a program
;; defines, and wherever: in expansions of the library's macros, names of the library mean the library's,
;; and in those of a module's macros, names of the module mean the module's.
;;
;; Variables are resolved at the end of the file. The library's macros write (%library error), which is
;; the variable library:error, see library-variable. In an expansion of a module's macro, each name
;; that the module owns is replaced by a symbol that looks the same, and stands for m#name: see
;; make-macros-known! in modules.scm.
;; What a macro or a primitive is depends on what stands before. After a program has defined `when' or
;; `car', such a symbol takes its place in what the library's macros expand to.
(define taken '())                       ; ((when . that symbol) ...), what this file has defined
(define library-variables (make-table))  ; library:car -> car
(define library-names #f)                ; (macro-table . user-globals) without the program's; or #f
(define (as-library thunk) (thunk))      ; see modules.scm
(define (only-library?) (and library-names (eq? macro-table (car library-names))))       ; in as-library
(define (of-library? name) (and library-names (table-ref (car library-names) name #f) #t))
(define (library-macro? name)
  (if (assq name taken) #f (or (of-library? name) (any (lambda (t) (eq? (cdr t) name)) taken))))

(define (look-alike name) (make-symbol (symbol->string name)))
(define stand-ins (make-table))          ; m#name, library:car -> the symbol
(define (stand-in full name)
  (or (table-ref stand-ins full #f)
      (let ((symbol (look-alike name)))
        (set-symbol-value! symbol (cons stand-ins full))
        (table-set! stand-ins full symbol)
        symbol)))
;; The name of the variable or macro that a symbol stands for, or #f. We ask this about each name.
(define (stands-for symbol)
  (let ((v (if (symbol-bound? symbol) (symbol-value symbol) #f)))
    (if (and (pair? v) (eq? (car v) stand-ins)) (cdr v) #f)))

;; The variable or primitive of the library, under a name that no program can define. See also
;; define-here!. In the REPL a definition replaces the library's variable: there it is one that has
;; got the value before.
(define (library-variable name)
  (let ((full (symbol-append 'library: name)) (typed? (and interactive? (not this-unit))))
    (table-set! library-variables full name)
    (if (and typed? (symbol-bound? name) (not (symbol-bound? full))) (set-symbol-value! full (symbol-value name)))
    (if (not (table-ref imports full #f)) (table-set! imports full (if typed? full name)))
    full))

;; The file defines this name, as a macro or as something else; or imports it.
(define (take-name! name macro?)
  (if (table-ref core-forms name #f) (syntax-error "cannot redefine a core form:" name))
  (when (and library-names (not (assq name taken)))
    (cond ((of-library? name)
           (let ((alias (look-alike name)))
             (table-set! macro-table alias (as-library (lambda () (find-macro name))))
             (set! taken (cons (cons name alias) taken))))
          ((or (primitive name) (eq? name 'apply))
           (set! taken (cons (cons name (stand-in (library-variable name) name)) taken)))))
  (when (not macro?)
    (table-delete! macro-table name)
    (forget-macro! name)))
(define (forget-macro! name) (void))     ; see modules.scm

;; Apply a macro in whose expansion some names mean something else than to the program: names is ((name .
;; symbol to take its place) ...). In its operands, it gets others in their place, which look the same: so
;; those left in the expansion are its own. Those that it defines there are the program's.
;; keywords: the names among these that the macro also looks for in its operands. They stay as they are, and
;; those left in pairs that the macro has made are its own.
(define hidden-names (make-table))       ; name -> symbol; always the same, as a macro may remember it
(define (expand-with names keywords macro operands)
  (define copies '())                    ; ((copy . original) ...): the original has a line
  (define ours '())                      ; ((symbol . what was there) ...)
  (define (hidden name)
    (let ((symbol (or (table-ref hidden-names name #f) (look-alike name))))
      (table-set! hidden-names name symbol)
      (if (not (assq symbol ours)) (set! ours (cons (cons symbol name) ours)))
      symbol))
  (define (rebuilt x a d) (if (and (eq? a (car x)) (eq? d (cdr x))) x (cons a d)))
  (define (hide x)
    (cond ((pair? x)
           (let ((new (rebuilt x (hide (car x)) (hide (cdr x)))))
             (if (not (eq? new x)) (set! copies (cons (cons new x) copies)))
             new))
          ((assq x names) (if (memq x keywords) x (hidden x)))
          ;; From another expansion: here, too, it is the name that this macro knows.
          ((find (lambda (n) (eq? (cdr n) x)) names) => car)
          (else x)))
  ;; Where in x are these symbols? #f: nowhere, so x is not worth a search among the copies.
  (define (places x)
    (if (pair? x)
        (let ((a (places (car x))) (d (places (cdr x)))) (if (or a d) (cons a d) #f))
        (assq x ours)))
  (define (pairs x l) (if (pair? x) (pairs (car x) (pairs (cdr x) (cons x l))) l))
  (define theirs (if (null? keywords) '() (pairs operands '())))
  (define (show x places quoted? names)
    (cond ((and (or places (pair? theirs)) (assq x copies)) => cdr)
          ((and (pair? theirs) (memq x theirs)) x)
          ((pair? x)
           (let ((quoted? (or quoted? (eq? (car x) 'quote))))
             (rebuilt x (show (car x) (and places (car places)) quoted? names) (show (cdr x) (and places (cdr places)) quoted? names))))
          (places (cdr places))
          ((and (not quoted?) (assq x names)) => cdr)
          (else x)))
  (let* ((new (apply macro (hide operands))) (defined (defined-in new)))
    (show new (if (null? ours) #f (places new)) #f
          (if (null? defined) names (filter (lambda (n) (not (memq (car n) defined))) names)))))

(define (defined-in x)                   ; names that an expansion defines
  (match x
    (('begin . forms) (if (list? forms) (append-map defined-in forms) '()))
    (('define (name . _) . _) (list name))
    (('define name . _) (list name))
    (('define-macro (name . _) . _) (list name))
    (_ '())))

;; Some of these symbols turn out to be data, as in (case x ((when) ...)).
(define (with-names x)
  (cond ((pair? x) (let ((a (with-names (car x))) (d (with-names (cdr x)))) (if (and (eq? a (car x)) (eq? d (cdr x))) x (cons a d))))
        ((not (symbol? x)) x)
        ((or (stands-for x) (any (lambda (t) (eq? (cdr t) x)) taken)) (string->symbol (symbol->string x)))
        (else x)))
(define (with-all-names x) (if (and (null? taken) (= (table-count stand-ins) 0)) x (with-names x)))

(define (expand-name x env)
  (let ((local (assq x env)))
    (cond (local (cdr local))
          ((or (table-ref core-forms x #f) (table-ref macro-table x #f))
           (syntax-error "this is syntax, not a variable" x))
          (low-level? (syntax-error "a low-level procedure has only its own variables, not" x))
          (else
           (primitive-of x x)            ; an error, if it is on words
           (let ((e (variable-named x #f))) (if (own-variable? x) (without-test e) e))))))
(define (own-variable? x) (not (or (in-library? source-file) (stands-for x) (string-prefix? "%" (symbol->string x)))))    ; else it has a value
(define (variable-named name use)       ; use: see note-use!
  (let ((full (or (stands-for name) name))) (note-use! full use) (if (eq? use 'set!) (note-assignment! full)) (list 'global full)))

(define (expand-all l env) (map (lambda (x) (expand x env)) l))

(define (expand-call x env)
  (check-syntax (list? x) x)
  (let ((op (car x)))
    ;; (apply f a b l) is (apply f (cons a (cons b l)))
    (if (and (eq? op 'apply) (not (assq op env)) (not (table-ref user-globals op #f)) (> (length x) 3))
        (set! x (list 'apply (cadr x)
                      (let loop ((l (cddr x))) (if (null? (cdr l)) (car l) (list 'cons (car l) (loop (cdr l))))))))
    (let ((e (cond ((and low-level? (eq? op 'not) (not (assq op env)) (= (length x) 2))     ; elsewhere, a procedure
                    (list 'if (expand (cadr x) env) ''#f ''#t))
                   ((and (symbol? op) (not (assq op env)) (primitive-of op x)) =>
                    (lambda (op) (expand-primitive op x (expand-all (cdr x) env))))
                   (else
                    (let* ((f (expand-operator op x env)) (e (cons 'call (cons (without-unchecked f) (expand-all (cdr x) env)))))
                      (if (or (not (symbol? op)) (assq op env) (own-variable? op)) (without-test e) e))))))
      (if (and announcing? (not low-level?)) (add-step e x) e))))      ; see steps.scm

;; The operation that op stands for in the call x, or #f. Operations made with define-primitive
;; (low.scm) belong to a module, like variables. In low-level procedures there are others than
;; elsewhere, and there is nothing else to call.
(define (primitive-of op x)
  (let* ((library? (in-library? source-file)) (full (or (stands-for op) op)) (of-library (if (eq? full op) #f (table-ref library-variables full #f)))
         (op (or of-library full)) (name (if (or library? of-library) op (table-ref imports op op)))
         (ours? (and (not of-library) (table-ref user-globals op #f))) (p (if ours? #f (find-low-procedure name)))
         (low (and p (or (not library?) (in-library? (low-procedure-file p))) name)))
    (cond (low-level?
           (or low (if (low-operation? op) op #f)
               (syntax-error "low-level procedures can only call operations on words and each other:" x)))
          (low (if (op-flag? low 'low) (syntax-error "words are only for low-level procedures:" x) low))
          (else (and (not p) (not ours?) (primitive op) (not (op-flag? op 'low)) op)))))
(define low-level? #f)                   ; is this the body of a low-level procedure?

(define (expand-operator op x env)
  (cond ((or (not (symbol? op)) (assq op env)) (expand op env))
        ((memq op '(define-syntax let-syntax letrec-syntax define-record-type define-values))
         (syntax-error (string-append "`" (symbol->string op) "' is for R7RS programs, which start with an (import ...)") x))
        ((declaration? x env) (syntax-error "only allowed at the start of a body or at top level" x))
        (else
         (if (eq? op 'specialize) (set! to-specialize? #t))
         (variable-named op (- (length x) 1)))))

;; Programs may define a global with the name of a primitive, which wins.
(define user-globals (make-table))

;; ---- Primitives and n-ary arithmetic -----------------------------------------------------

(define (expand-primitive op x args)
  (let ((n (length args)) (expected (primitive-args (primitive op))))
    (cond ((declared-operation op args (lambda (name . args) #f)))
          ((or (not expected) (= n expected)) (cons 'prim (cons (core-operation op) args)))
          ((memq op '(+ * bitwise-or bitwise-xor bitwise-and))
           (cond ((= n 0) (list 'quote (case op ((*) 1) ((bitwise-and) -1) (else 0))))
                 ((= n 1) (list 'prim op (car args) (list 'quote (case op ((*) 1) ((bitwise-and) -1) (else 0)))))
                 (else (fold-operands op args))))
          ((memq op '(- /))
           (cond ((= n 0) (syntax-error "missing operands" x))
                 ((= n 1)                ; (- x) is not (- 0 x) if x is 0.
                  (if (eq? op '-) (list 'prim '%negate ''-1 (car args)) (list 'prim '/ ''1 (car args))))
                 (else (fold-operands op args))))
          ((memq op '(= < > <= >=))
           (if (< n 2) (syntax-error "missing operands" x) (chain-comparison op args)))
          (else (syntax-error (string-append "wrong number of operands for "
                                             (symbol->string op)) x)))))

(define (fold-operands op args)
  (let ((op (core-operation op)))
    (fold-left (lambda (acc arg) (list 'prim op acc arg)) (list 'prim op (car args) (cadr args)) (cddr args))))

;; (< a b c) evaluates all its operands once, then compares pairwise.
(define (chain-comparison op args)
  (let* ((vars (map (lambda (a) (new-var 'operand)) args))
         (body (let loop ((v vars))
                 (let ((test (list 'prim (core-operation op) (car v) (cadr v))))
                   (if (null? (cddr v)) test
                       (list 'if test (loop (cdr v)) ''#f))))))
    (list 'let (map list vars args) body)))

;; ---- Core forms ----------------------------------------------------------------------------

(define core-forms (make-table))
(define (define-core-form name f) (table-set! core-forms name f))

(define void-constant '(prim void))

(define-core-form 'quote
  (lambda (x env)
    (check-syntax (= (length x) 2) x)
    (let ((datum (with-all-names (cadr x)))) (if (not (eq? datum (cadr x))) (set! x (list 'quote datum))))
    (if (and (pair? (cadr x)) (not (string-prefix? "lib/" source-file)))
        (set! quoted-lines
              (cons (cons (cadr x)
                          (cons source-file
                                ;; A program in another language: its lines are counted from
                                ;; the one where the text begins.
                                (if (eq? (cadr x) (car (%program-places)))
                                    (map (lambda (p) (cons (car p) (+ (cdr p) (- (enclosing-line) 1)))) (cdr (%program-places)))
                                    source-lines)))
                    quoted-lines)))
    x))
(define (enclosing-line) (or (any (lambda (x) (let ((at (assq x source-lines))) (if at (cdr at) #f))) enclosing) 1))
;; Where constants come from, for specialize.scm: ((datum file (pair . line) ...) ...)
(define quoted-lines '())

;; (include-string "file"): what is in the file, now, as a constant.
(define-core-form 'include-string
  (lambda (x env)
    (check-syntax (and (= (length x) 2) (string? (cadr x)) (not (string=? (cadr x) ""))) x)
    (let ((path (included-path (cadr x))))
      (list 'quote (try (lambda () (let ((text (read-file path))) (note-source! path text #f) text))
                        (lambda (c) (syntax-error (condition->string c) x)))))))

(define-core-form 'if
  (lambda (x env)
    (match x
      ((_ a b)   (list 'if (expand a env) (expand b env) void-constant))
      ((_ a b c) (let* ((a (expand a env)) (b (expand b env))) (declared-if a b (expand c env))))
      (_ (syntax-error "bad if" x)))))

(define-core-form 'set!
  (lambda (x env)
    (check-syntax (and (= (length x) 3) (symbol? (cadr x))) x)
    (let ((local (assq (cadr x) env)) (value (expand (caddr x) env)))
      (if local
          (list 'set-local! (cdr local) value)
          (list 'set-global! (cadr (variable-named (cadr x) 'set!)) value)))))

(define-core-form 'begin
  (lambda (x env)
    (check-syntax (pair? (cdr x)) x)
    (make-begin (expand-all (cdr x) env))))

(define (make-begin l) (if (null? (cdr l)) (car l) (cons 'begin l)))

(define-core-form 'lambda
  (lambda (x env)
    (check-syntax (and (list? x) (>= (length x) 3)) x)
    (expand-lambda #f (cadr x) (cddr x) env x)))

(define (expand-lambda name params body env source)
  (let loop ((p params) (names '()))
    (cond ((pair? p)
           (check-syntax (symbol? (car p)) source)
           (loop (cdr p) (cons (car p) names)))
          (else
           (check-syntax (or (null? p) (symbol? p)) source)
           (let* ((names (reverse (if (null? p) names (cons p names))))
                  (vars (map new-var names)) (line current-line))
             (check-distinct names source)
             (set! current-line #f)      ; the body starts anew
             (let ((body (with-inlining (expand-body body (append (map cons names vars) env) source))))
               (set! current-line line)
               (list 'lambda (without-number name) vars (not (null? p)) body (cons (source-position source) source))))))))

;; (case-lambda (formals body ...) ...). This is one procedure, which receives a list and takes the first clause that
;; fits, or `%trap' if there is none:
;;
;;   (lambda name (l) #t
;;     (if (is l a list of two?) (let ((x (car l)) (y (car (cdr l)))) body)
;;         (if ... ... (call (global %trap) 'arity '#(name ((x y) ...) () position #f) (call (global %length) l)))) source)
;;
;; The constant describes it as those of other procedures do (lib/debug.scm), with a list of parameters for each clause.
;; At top level each clause is a procedure of its own: see `split-clauses'.
(define-core-form '%case-lambda
  (lambda (x env)
    (check-syntax (and (list? x) (pair? (cdr x)) (every (lambda (c) (and (list? c) (pair? c) (pair? (cdr c)))) (cdr x))) x)
    (case-procedure (map (lambda (c) (expand-lambda #f (car c) (cdr c) env (cons 'lambda c))) (cdr x))
                    (let ((form (find (lambda (l) (and (pair? (cdar l)) (eq? (cadar l) (cadr x)))) source-lines)))       ; what the macro has got
                      (cons (source-position (if form (car form) (cons 'lambda (cons '() (cdr x))))) (cons 'case-lambda (cdr x)))))))

(define (case-procedure clauses source)  ; clauses: core lambdas
  (define l (new-var 'arguments))
  (define (tail n) (nth-tail l n))
  (define (fits n rest?) (has-elements l n rest?))
  (define (clause c otherwise)
    (let* ((params (caddr c)) (rest? (cadddr c)) (n (- (length params) (if rest? 1 0))))
      (list 'if (fits n rest?)
            (if (null? params) (list 'begin (list-ref c 4))
                (list 'let
                      (map (lambda (v i) (list v (if (< i n) (list 'prim 'car (tail i)) (tail i)))) params (iota (length params)))
                      (list-ref c 4)))
            otherwise)))
  (define takes-all? (and (pair? clauses) (let ((c (car clauses))) (and (cadddr c) (null? (cdr (caddr c)))))))
  (if takes-all? (car clauses)           ; so what the constant has cannot be taken for the parameters of one procedure
      (list 'lambda #f (list l) #t
            (fold-right clause
                        (list 'call '(global %trap) ''arity
                              (list 'quote (vector #f (map (lambda (c) (parameter-names (caddr c) (cadddr c))) clauses) '() (car source) #f))
                              (list 'call '(global %length) l))
                        clauses)
            source)))
;; Core expressions: the list in variable l without its first n elements, and: does it have n, or if rest? is true, n or more?
(define (nth-tail l n) (if (= n 0) l (list 'prim 'cdr (nth-tail l (- n 1)))))
(define (has-elements l n rest?)
  (let loop ((i 0))
    (cond ((< i n) (list 'if (list 'prim 'pair? (nth-tail l i)) (loop (+ i 1)) ''#f))
          (rest? ''#t)
          (else (list 'prim 'null? (nth-tail l n))))))
(define (parameter-names vars rest?)
  (cond ((null? vars) '())
        ((and rest? (null? (cdr vars))) (var-name (car vars)))
        (else (cons (var-name (car vars)) (parameter-names (cdr vars) rest?)))))

;; The constant in the body of such a procedure; #f for any other body.
(define (case-description body)
  (match body
    (('if _ _ otherwise) (case-description otherwise))
    (('call ('global '%trap) ('quote 'arity) ('quote (? vector? d)) _) d)
    (_ #f)))
;; Are its clauses procedures of their own? `split-clauses' says so in the description: a clause that only calls something
;; looks the same, but what it calls has other operands.
;; What each clause in the body takes, in this order. Clauses that `computed-clauses' has added are not in the description for people.
(define (clause-lists d) (if (= (vector-length d) 6) (vector-ref d 5) (vector-ref d 1)))
(define (split-body? body) (let ((d (case-description body))) (and d (eq? (vector-ref d 4) 'split))))
(define (with-name name e)               ; a nameless lambda
  (let ((d (case-description (list-ref e 4)))) (if d (vector-set! d 0 name)))
  (cons 'lambda (cons name (cddr e))))

;; Each clause of a global (case-lambda ...) becomes a global procedure, name:clause1 and so on, with a list as
;; the last argument if it has a rest parameter. So calls with a known number of arguments go there, or it gets inlined:
;; see `call-of-clause' in optimize.scm. What the variable `name' has is still the whole procedure, which calls the others. Is
;; there another definition of the variable, its clauses stay where they are, since both values may be in use.
;;
;; A procedure with a rest parameter gets clauses, too, or more of them, for the numbers of arguments where we can do without the list: `clauses-for' in
;; clauses.scm. So (define (add a . l) (if (null? l) a (apply add (+ a (car l)) (cdr l)))) has the clauses (a), (a b) and so on, which call each other.
(define (split-clauses items)            ; of a whole program, module or library, not of each file it includes
  (if open-calls? items (split-all items)))
;; Another vector: copies of the code share the first one, and the REPL compiles its definitions more than once.
(define (split-description d) (let ((new (list->vector (vector->list d)))) (vector-set! new 4 'split) new))
(define (split-all items)
  (let ((taken (make-table)))
    (define (split-before? i) (match i (('define _ (? lambda-form? e)) (split? e)) (_ #f)))
    (define own-apply? (any (lambda (i) (match i (('define 'apply _) #t) (('set-global! 'apply _) #t) (_ #f))) items))
    (define (split name e)
      (let ((new '()))
        (define (clause x i)
          (let ((g (symbol-append name ":clause" (number->string i))))
            (define (procedure vars values body)
              (set! new (cons (list 'define g (list 'lambda (cadr e) vars #f body (list-ref e 5))) new))
              (cons 'call (cons (list 'global g) values)))
            (match x
              (('begin body) (procedure '() '() body))
              (('let bindings body) (procedure (map car bindings) (map cadr bindings) body)))))
        (let ((body (let loop ((x (list-ref e 4)) (i 1))
                      (match x
                        (('if test x otherwise) (let ((x (clause x i))) (list 'if test x (loop otherwise (+ i 1)))))
                        (('call trap kind ('quote d) . l) (cons* 'call trap kind (list 'quote (split-description d)) l))))))
          (append (reverse new) (list (list 'define name (list 'lambda (cadr e) (caddr e) #t body (list-ref e 5))))))))
    (for-each (lambda (i) (if (split-before? i) (table-set! taken (cadr i) #t))) items)      ; by `include-library!'
    (append-map (lambda (i)
                  (match i
                    (('define name ('lambda _ _ '#t _ _))
                     (let ((e (if (or own-apply? (split? (caddr i))) (caddr i) (computed-clauses (caddr i)))))
                       (if (or (not (case-description (list-ref e 4))) (table-has? taken name)) (list i)
                           (begin (table-set! taken name #t) (split name e)))))
                    (_ (list i))))
                items)))

;; A lambda with a rest parameter -> one with a clause for each number of arguments where the list is not needed; or the same, if there is none.
(define (computed-clauses e)
  (define d (case-description (list-ref e 4)))
  (define (lambda-of vars rest? body) (list 'lambda #f vars rest? body (list-ref e 5)))
  (define (improper? p) (if (pair? p) (improper? (cdr p)) (not (null? p))))
  (define clauses                        ; as lambdas
    (if (not d) (list e)
        (let loop ((x (list-ref e 4)) (l (vector-ref d 1)))
          (match x
            (('if _ clause otherwise)
             (cons (match clause
                     (('let bindings body) (lambda-of (map car bindings) (improper? (car l)) body))
                     (('begin body) (lambda-of '() #f body)))
                   (loop otherwise (cdr l))))
            (_ '())))))
  (define (more c)
    (count! c)                           ; which variables are assigned?
    (set! clauses-early? #t)
    (let ((l (if (cadddr c) (clauses-for (caddr c) (list-ref c 4)) '())))
      (set! clauses-early? #f)
      (for-each forget-renaming! (caddr c)) (forget-renaming! (list-ref c 4))
      (if (not (any (lambda (x) (and (not (cadr x)) (>= (length (car x)) (length (caddr c))))) l)) (list c)      ; without an argument for it, a list costs nothing
          (filter (lambda (new) (or (eq? (list-ref new 4) (list-ref c 4)) (not (any (lambda (old) (same-number? old new)) clauses))))      ; there is one already
                  (map (lambda (x) (lambda-of (car x) (cadr x) (caddr x))) l)))))
  (define (same-number? a b) (and (not (cadddr a)) (not (cadddr b)) (= (length (caddr a)) (length (caddr b)))))
  (let ((all (append-map more clauses)))
    (if (= (length all) (length clauses)) e
        (let* ((new (case-procedure all (cons #f #f))) (body (list-ref new 4)) (its (case-description body)))
          ;; for people: as it was
          (vector-set! its 0 (cadr e))
          (vector-set! its 1 (if d (vector-ref d 1) (parameter-names (caddr e) #t)))
          (vector-set! its 3 (if d (vector-ref d 3) (car (list-ref e 5))))
          (list 'lambda (cadr e) (caddr new) #t
                (with-lists body (list->vector (append (vector->list its) (list (map (lambda (c) (parameter-names (caddr c) (cadddr c))) all)))))
                (list-ref e 5))))))
(define (with-lists body d)              ; with this description
  (match body
    (('if test clause otherwise) (list 'if test clause (with-lists otherwise d)))
    (('call trap kind _ . l) (cons* 'call trap kind (list 'quote d) l))))

;; "file:line" of a (lambda ...) form, or #f. For one made by `define`, the reader
;; knows nothing: then it is the position of the first part it does know.
(define (source-position source)
  (let ((at (or (any (lambda (x) (and (pair? x) (assq x source-lines))) (cons source (cddr source)))
                (and (pair? source-lines) (last source-lines)))))  ; made by a macro: where the form is
    (and at (string-append (mapped-path source-file) ":" (number->string (cdr at))))))

;; Name a lambda after the variable it is bound to: for people reading
;; backtraces and generated code.
(define (expand-named name x env)
  (let ((e (expand x env)))
    (match e
      (('lambda #f . _) (with-name (without-number name) e))
      (_ e))))

(define-core-form 'let
  (lambda (x env)
    (check-syntax (and (list? x) (>= (length x) 3)) x)
    (if (symbol? (cadr x))
        (expand-named-let x env)
        (let ((bindings (cadr x)))
          (check-bindings bindings x)
          (if (null? bindings)
              (expand-body (cddr x) env x)
              (let* ((values (map (lambda (b) (expand-named (car b) (cadr b) env)) bindings))
                     (vars (map (lambda (b) (new-var (car b))) bindings)))
                (list 'let (map list vars values)
                      (expand-body (cddr x) (append (map cons (map car bindings) vars) env) x))))))))

(define (check-bindings bindings x)
  (check-syntax (and (list? bindings)
                     (let loop ((b bindings))
                       (or (null? b)
                           (and (pair? (car b)) (symbol? (caar b)) (pair? (cdar b)) (null? (cddar b))
                                (loop (cdr b))))))
                x)
  (check-distinct (map car bindings) x))

;; The names of variables bound at the same time.
(define (check-distinct names form)
  (when (pair? names)
    (if (memq (car names) (cdr names))
        (syntax-error (string-append "two variables with the name `" (symbol->string (car names)) "' in") form))
    (check-distinct (cdr names) form)))

(define (expand-named-let x env)
  (let ((name (cadr x)) (bindings (caddr x)) (body (cdddr x)))
    (check-bindings bindings x)
    (check-syntax (pair? body) x)
    (let* ((inits (expand-all (map cadr bindings) env))      ; outside the scope of `name`
           (loop (new-var name)))
      (list 'letrec
            (list (list loop (expand-lambda name (map car bindings) body
                                            (cons (cons name loop) env) x)))
            (cons 'call (cons loop inits))))))

(define-core-form 'letrec
  (lambda (x env)
    (check-syntax (and (list? x) (>= (length x) 3)) x)
    (check-bindings (cadr x) x)
    (expand-letrec (cadr x) (cddr x) env x)))

(define (expand-letrec bindings body env x)
  (check-distinct (map car bindings) x)
  (let* ((vars (map (lambda (b) (new-var (car b))) bindings))
         (env (append (map cons (map car bindings) vars) env)))
    (list 'letrec
          (map (lambda (v b) (list v (expand-named (car b) (cadr b) env))) vars bindings)
          (expand-body body env x))))

;; A body: definitions (possibly made by macros), then expressions. A name
;; defined so far hides the macro of that name: `scope` is env with such names,
;; whose variables do not exist yet.
(define (expand-body body env x) (with-declarations declared (lambda () (note-quiet (expand-in-body body env x)))))
(define (expand-in-body body env x)
  (let loop ((forms body) (bindings '()) (scope env))
    (check-syntax (and (pair? forms) (list? forms)) x)
    (let ((form (expand-head (car forms) scope)))
      (cond ((and (pair? form) (eq? (car form) 'define) (not (assq 'define scope)))
             (let ((binding (normalize-define form)))
               (loop (cdr forms) (cons binding bindings) (cons (cons (car binding) #f) scope))))
            ((and (pair? form) (eq? (car form) 'begin) (not (assq 'begin scope))
                  (pair? (cdr form)) (pair? (cdr forms)))
             (loop (append (cdr form) (cdr forms)) bindings scope))
            ((declaration? form scope) (declare-in-core! form) (loop (cdr forms) bindings scope))
            ((null? bindings) (make-begin (expand-all (cons form (cdr forms)) env)))
            (else (expand-letrec (reverse bindings) (cons form (cdr forms)) env x))))))

;; (declare ...), if the program has nothing else of that name. It holds for all of the body, also for definitions before it.
(define (declaration? x env)
  (and (pair? x) (eq? (car x) 'declare) (not (assq 'declare env)) (not (table-has? macro-helpers 'declare)) (not (table-has? imports 'declare))))
(define (declare-in-core! x)
  (check-syntax (list? x) x)
  (declare! (cdr x) (lambda (d) (warn-of-declaration d))))

;; (assume e ... ["message" irritant ...]) and (the p e), docs/HINTS.md: what the macros of lib/macros.scm become.
(define-core-form '%assume
  (lambda (x env)
    (check-syntax (and (list? x) (= (length x) 4)) x)
    (match x
      ((_ e message irritants) (assumption (with-all-names e) (test-of-promise (lambda () (expand e env))) message (expand-all irritants env))))))
(define-core-form '%the
  (lambda (x env)
    (match x
      ((_ p e) (let ((name (make-symbol "value")) (v (new-var 'value)))
                 (list 'let (list (list v (expand e env)))
                       (value-that (with-all-names p) (expand (list p name) (cons (cons name v) env)) v))))
      (_ (syntax-error "bad the" x)))))

;; Expand macros until the head of the form is not a macro.
(define (expand-head x env)
  (if (and (pair? x) (symbol? (car x)) (not (assq (car x) env)) (not (table-ref core-forms (car x) #f)))
      (let ((macro (find-macro (car x))))
        (if macro
            (let ((outside enclosing))
              (set! enclosing (cons x outside))
              (let ((new (expand-head (expand-macro macro x) env)))
                (set! enclosing outside)
                (if (pair? new) (set! expanded-from (cons (cons new x) expanded-from)))
                new))
            x))
      x))

;; (define (f . params) body ...) or (define x e)  ->  (name expression)
(define (normalize-define x)
  (check-syntax (and (list? x) (>= (length x) 3)) x)
  (cond ((pair? (cadr x))
         (check-syntax (symbol? (caadr x)) x)
         (list (caadr x) (cons 'lambda (cons (cdadr x) (cddr x)))))
        (else
         (check-syntax (and (symbol? (cadr x)) (null? (cdddr x))) x)
         (cdr x))))

(for-each
 (lambda (name)
   (define-core-form name
     (lambda (x env) (syntax-error "only allowed at the start of a body or at top level" x))))
 '(define define-macro include))

;; (%library error): see library-variable. For the seed it is a macro.
(define-core-form '%library
  (lambda (x env) (list 'global (if (in-library? source-file) (cadr x) (library-variable (cadr x))))))

;; Partial evaluation, see specialize.scm: (specialized e), and hints for it. Without the %,
;; they are macros (lib/macros.scm).
(define to-specialize? #f)               ; has there been anything for specialize.scm?
(define-core-form '%specialized
  (lambda (x env)
    (set! to-specialize? #t)
    (check-syntax (= (length x) 2) x) (list 'specialized (expand (cadr x) env))))
(define (define-hint name kind)
  (define-core-form name (lambda (x env) (set! to-specialize? #t) (cons 'hint (cons kind (expand-all (cdr x) env))))))
(define-hint '%as-known 'known)
(define-hint '%as-unknown 'unknown)
(define-hint '%as-named 'named)

;; ---- Programs ----------------------------------------------------------------------------------

;; An expansion can define what it got from another one.
(define (defining-names form)
  (define (ours? name) (and (symbol? name) (stands-for name)))
  (if (and (pair? form) (memq (car form) '(define define-macro)) (pair? (cdr form)))
      (let ((target (cadr form)))
        (cond ((ours? target) (cons (car form) (cons (with-names target) (cddr form))))
              ((and (pair? target) (ours? (car target)))
               (cons (car form) (cons (cons (with-names (car target)) (cdr target)) (cddr form))))
              (else form)))
      form))

;; Expand one top-level form. Returns a list of core forms in which a
;; definition is (define g e). `library?` forms do not count as the user's own.
;; read-forms expands an included file.
(define (expand-top form library? read-forms)
  (let ((outside enclosing))
    (set! enclosing (list form))
    (set! expanded-from '())
    (let ((new (saying-where (lambda () (expand-top-form form library? read-forms)))))
      (set! enclosing outside)
      new)))
(define (expand-top-form form library? read-forms)
  (if (and announcing? (pair? form) (eq? (car form) 'define-record)) (register-accessors! form))
  (let ((form (expand-head form '())))
    (match (defining-names form)
      (('begin . forms)
       (append-map (lambda (f) (expand-top f library? read-forms)) forms))
      ((? (lambda (form) (declaration? form '())) _) (declare-in-core! form) '())
      (('define-macro (name . params) . body)
       (if (not library?) (take-name! name #t))
       (table-set! macro-table name (cons params body))
       (table-set! macro-places name (cons source-file source-lines))
       (if (not library?) (note-macro! name (cons params body)))
       '())
      (('define-macro . _) (syntax-error "bad define-macro" form))
      (('include path) (read-forms path library?))
      (('define-wrapper . rest)           ; lib/wrappers.scm: primitives as procedures
       (list (expand-definition (normalize-define form))))
      (('define . rest)
       (let ((d (normalize-define form)))
         (if (or (primitive (car d)) (find-low-procedure (table-ref imports (car d) #f)) (eq? (car d) 'apply))
             (table-set! user-globals (car d) #t))
         (if (not library?) (begin (take-name! (car d) #f) (table-set! macro-helpers (car d) (cadr d)) (note-definition! (car d) (cadr d))))
         (list (expand-definition d))))
      (((? symbol? name) . _)
       ;; Not if the program has a procedure of this name.
       (when (and (not library?) (table-ref top-forms name #f) (not (table-ref macro-helpers name #f))))
       ((table-ref top-forms name #f) form))
      ;; `optimize-parts' takes the definitions that a program needs from the library, and nothing else.
      (_ (when (eq? library? #t)) (syntax-error "only definitions can be in the library, programs would not get this" form))
      (_ (list (expand form '()))))))

(define (expand-definition d)
  (list 'define (car d) (expand-named (car d) (cadr d) '())))
