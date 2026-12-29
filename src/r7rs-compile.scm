;; Compiling R7RS programs: src/r7rs.scm in front of the passes of src/compile.scm.

;; Constants that contain strings or cycles cannot be
;; static data. They become global variables, set when the program starts.
(define literal-items '())
(define literal-count 0)

(set! literal
  (lambda (x)
    (if (and (not (circular? x)) (static? x))
        (list 'quote x)
        (let ((name (string->symbol (string-append "literal:" (number->string literal-count)))))
          (set! literal-count (+ literal-count 1))
          (set-symbol-value! name x)     ; for libraries that run while we expand
          (set! literal-items (cons (list 'define name (literal-code x)) literal-items))
          (list 'global name)))))

(define (static? x)
  (cond ((pair? x) (and (static? (car x)) (static? (cdr x))))
        ((vector? x) (every static? (vector->list x)))
        ((%complex? x) (set! complex-numbers 'used) (if (%flcomplex? x) (set! makes-complex? #t)) (%flcomplex? x))
        (else (not (or (record? x) (f64vector? x))))))

(define makes-complex? #f)               ; is there a complex number without a call of our library?

(define (literal-code x)
  (cond ((text? x) (list 'call '(global utf8->text) (list 'quote (text->utf8 x))))
        ((not (eq? x (strip x))) ''#f)   ; syntax: only used while we expand
        (else
         (let ((port (open-output-string)))
           (%print-datum x port 'literal (%find-labels x #t -1))
           (list 'call '(global %read-literal) (list 'quote (get-output-string port)))))))

(set! installed-libraries (lambda () library-directory))
(set! fetched-libraries (lambda () (fetched-projects)))

(define unbound-names '())
(set! warn-unbound
  (lambda (symbol where)
    (when (not (memq symbol unbound-names))
      (set! unbound-names (cons symbol unbound-names))
      (warn where (or (forgotten-import symbol) "unbound variable:") symbol))))

;; What to say if one of our libraries has this name; else #f. Many names of the others are also in (scheme r5rs).
(define (forgotten-import symbol)
  (define (search l) (let ((l (find (lambda (l) (memq symbol (cdr l))) l))) (and l (car l))))
  (define (r5rs? l) (equal? (car l) '(scheme r5rs)))
  (let ((name (or (search (remove r5rs? (built-in-libraries))) (search (built-in-libraries)) (srfi-with symbol))))
    (and name (string-append "unbound variable, as (import " (with-output-to-string (lambda () (write name))) ") is missing:"))))
;; Those SRFIs that come with us are files, which name first what they export.
(define (srfi-with symbol)
  (define (exports? form)
    (any (lambda (x) (and (pair? x) (eq? (car x) 'export) (any (lambda (e) (eq? symbol (if (pair? e) (caddr e) e))) (cdr x))))
         (cddr form)))
  (any (lambda (feature)
         (let ((name (if (string-prefix? "srfi-" feature) (list 'srfi (string->number (substring feature 5 (string-length feature)))) #f)))
           (and name (library-path name) (exports? (car (read-source-file (library-path name) #f))) name)))
       %features))

(define (compile-r7rs-file path)          ; returns the IR
  (expand-r7rs-file path #t
    (lambda (library literals program exported)
      ;; Literals come with the library: they are there before the program starts.
      (compile-items (append library literals)
                     (then-exit (set-uncaught (if steps? (announce-variables (map announce-accesses program)) program)))
                     exported))))
(define (set-uncaught program) (cons '(set-global! %uncaught (global r7:uncaught)) program))

(define (r7rs-library-file name library?) (split-clauses (expand-file (string-append library-directory "r7rs/" name) library?)))
(define (r7rs-library core)
  (let* ((r7rs (r7rs-library-file "all.scm" #t))
         (items (append (without-definitions '(%brief %operand-texts %more-operand-rules %hidden-prefixes)   ; it has its own
                                            (separate-names core r7rs))
                       r7rs
                       (if steps? (r7rs-library-file "schedules.scm" #t) '()))))
    (set! library-procedures (defined-names items))                                             ; a program calls them directly
    items))

(define (note-program! module items) (void))         ; for the debugger: its top level, and all core forms

;; For `tower run': we have the library already, see src/run.scm. Errors go where they
;; go in this process: to the report, or to the debugger.
(define (compile-r7rs-program path)
  (expand-r7rs-file path #f
    (lambda (library literals program exported)
      (compile-module library (then-exit (append literals program))))))

;; The same for `tower -s', where the library does not contain our front end.
(define (compile-r7rs-separate path)
  (expand-r7rs-file path #t
    (lambda (library literals program exported)
      (note-library-symbols! library)
      (compile-module library (then-exit (append literals (set-uncaught program)))))))
(define (compile-r7rs-library)
  (set! complex-numbers 'possible)
  (compile-library-items (r7rs-library (expand-library #t))))

;; What a program is made from, for `cached-program' in src/run.scm, with absolute paths. main-directory: only then somebody wants to know.
(define (note-what-we-read!)
  (define (absolute path) (if (string-prefix? "/" path) path (string-append (setting "PWD" "") "/" path)))
  (set! note-file
    (lambda (path there?)
      (if main-directory (set! sources (cons (list (absolute path) (if there? (content-hash (read-file path)) 'absent) #f) sources)))))
  (set! note-evaluated
    (lambda (e) (if (refers-to? names-of-the-world (list e)) (set! depends-on-more? #t)))))
;; With these, a macro can find out what we do not note.
(define names-of-the-world
  (append '(eval load environment read-file file-exists? open-input-file read-line %open %open-file %run-command %clock setting command-line %load-module)
          (map (lambda (name) (string->symbol (string-append "r7:" (symbol->string name))))
               '(eval load environment file-exists? open-input-file open-binary-input-file call-with-input-file with-input-from-file delete-file
                 current-input-port read read-char read-line read-string read-u8 read-bytevector get-environment-variable get-environment-variables command-line
                 current-second current-jiffy))))
(note-what-we-read!)
(set! before-run (lambda () (provide-eval)))

;; The front end has done its work for the compiler. From now on it is that of the
;; program's `eval', which must find it as in an executable: knowing nothing of the
;; program, making constants that are ordinary objects.
(define (provide-eval)
  (set! library-exports (built-in-exports))
  (set! library-items '())
  (set! loading '())
  (set! library-root "")
  (set! project-directories '())
  (set! source-file "")
  (set! gambit-paths '())
  (set! gambit-program? #f)
  (set! kept-names '())
  (set! instance "eval:")
  (set! always-safe? #t)
  (set! literal (lambda (x) (list 'quote x)))
  (set! warn-unbound (lambda (symbol where) (void)))
  (set! note-library (lambda (name) (void)))
  (set! note-file (lambda (path there?) (void)))
  (set! note-evaluated (lambda (e) (void)))
  ;; We are hidden from the program (see src/r7rs-main.scm), except for these.
  (for-each (lambda (p) (set-symbol-value! (car p) (cdr p))) evaluator))
(define evaluator                        ; the procedures of lib/r7rs/environments.scm
  (list (cons 'r7:eval r7:eval) (cons 'r7:load r7:load) (cons 'r7:environment r7:environment)
        (cons 'r7:interaction-environment r7:interaction-environment) (cons '%note-program! %note-program!)
        (cons 'r7:null-environment r7:null-environment)
        (cons 'r7:scheme-report-environment r7:scheme-report-environment)))

;; A program for Gambit without imports gets those of R7RS and, if it comes with a library (gambit), what that has: later ones count.
(define (gambit-imports forms)
  (if (and gambit-program? (not (any (lambda (x) (and (pair? x) (eq? (car x) 'import))) forms)) (library-exists? '(gambit)))
      (cons '(import (scheme base) (scheme char) (scheme cxr) (scheme file) (scheme process-context) (scheme case-lambda) (gambit)
                     (except (gambit-syntax) include))
            forms)
      forms))

;; Give the parts of the program to f, as core language: the library, definitions of
;; literals, the program with its own libraries; and names needed at run time.
;; What nobody uses of those libraries is not compiled: see `optional-names' in src/compile.scm.
;; with-eval?: a program that uses `eval' contains lib/r7rs/eval.scm.
(define (expand-r7rs-file path with-eval? f)
  (let* ((library (r7rs-library (expand-library #t)))
         (main (new-module "main:")))
    (if steps? (set! mark-form mark-position))
    (set! pure-r7rs? (eq? compiler-language 'r7rs-strict))
    (set! library-root (directory-of path))
    (set! project-directories (find-project library-root))
    (set! source-file path)
    (set! gambit-program? (eq? compiler-language 'r7rs-gambit))
    (let ((forms (gambit-imports (read-source-file path #f gambit-program?))))
      ;; Without any import, everything is there.
      (if (not (any (lambda (x) (and (pair? x) (eq? (car x) 'import))) forms))
          (import! (usual-libraries) main))
      ;; Until the program or one of its libraries asks for them; or the option --r7rs does, for all programs.
      (set! complex-numbers (if (eq? compiler-language 'r7rs-strict) 'wanted 'possible))
      (set! makes-complex? #f)
      (let* ((items (expand-program forms main)) (evaluates? (uses-eval? items))
             (eval-items (if (and with-eval? evaluates?) (r7rs-library-file "eval.scm" 'in-program) '())))
        (define theirs (split-clauses (at-run-time (reverse library-items))))
        (when (refers-to? '(r7:make-rectangular r7:make-polar) (append library-items items)) (set! complex-numbers 'used) (set! makes-complex? #t))
        (note-program! main (append library-items items))
        (set! optional-names (if evaluates? '() (defined-names theirs)))
        (set! kept-names (if evaluates? (delete-duplicates (defined-names (append theirs items))) '()))
        (f library
           (reverse literal-items)
           (append (if makes-complex? '((set-global! %complex-arithmetic (global %on-complex))) '()) eval-items (if evaluates? (list (what-we-contain forms items theirs main)) '()) theirs (split-clauses (at-run-time items)))
           (if (null? eval-items) '() (append kept-names (standard-globals))))))))

;; For `eval', an expression that tells it what the program consists of: its libraries that did not come with the compiler's own, what it
;; imports, its variables and its macros; and which variables it never assigns.
(define (what-we-contain forms items theirs main)
  (define assigned (make-table))
  (define defined (make-table))
  (define own-syntax syntax-forms)
  (define (note-assignments! x)
    (if (pair? x) (begin (if (eq? (car x) 'set-global!) (table-set! assigned (cadr x) #t)) (for-each-core note-assignments! x))))
  (define (text x)
    (let ((port (open-output-string)) (x (strip x)))
      (%print-datum x port 'literal (%find-labels x #t -1))
      (get-output-string port)))
  (define (variables module items)       ; ((x . global) ...), if that is what x means at the end
    (define prefix (module-name module))
    (append-map (lambda (name)
                  (let* ((s (symbol-name name)) (x (if (string-prefix? prefix s) (string->symbol (substring s (string-length prefix) (string-length s))) #f))
                         (meaning (and x (lookup x (module-scopes module)))))
                    (if (and (pair? meaning) (eq? (cdr meaning) name)) (list (cons x name)) '())))
                (delete-duplicates (defined-names items))))
  (define (contents imports syntax forms) (text (cons imports (or (if syntax (reverse syntax) #f) forms))))
  (define (declarations name x) (append-map cdr (filter (lambda (d) (and (pair? d) (eq? (car d) name))) x)))
  (define (describe name)
    (let* ((l (table-ref library-forms name #f)) (definition (cddr l)) (prefix (library-prefix name))
           (names (map (lambda (e) (if (pair? e) (cons (caddr e) (cadr e)) (cons e e))) (declarations 'export (cddr definition))))
           (exports (map (lambda (e) (if (and (pair? (cdr e)) (eq? (cadr e) 'global)) e (assq (car e) names))) (table-ref library-exports name '()))))
      (list prefix name exports (variables (cadr l) theirs)
            (if (every (lambda (e) (pair? (cdr e))) exports) #f
                (contents (declarations 'import (cddr definition)) (car l) (declarations 'begin (cddr definition))))
            (text definition))))
  (for-each (lambda (x)
              (when (eq? (car x) 'define)
                (table-set! (if (table-ref defined (cadr x) #f) assigned defined) (cadr x) #t))
              (note-assignments! (if (eq? (car x) 'define) (caddr x) x)))
            (append theirs items))
  (let ((imports (declarations 'import forms)))
    `(call (global %note-program!)
           (quote ,(map describe (table-keys library-forms)))
           (quote ,(variables main items))
           (quote ,(filter (lambda (name) (not (table-ref assigned name #f))) kept-names))
           (quote ,(contents (if (null? imports) (usual-libraries) imports) own-syntax
                             (remove (lambda (x) (and (pair? x) (memq (car x) '(import define-library)))) forms))))))

;; There are no syntax objects at run time: the procedures for them are for transformers, and fail if the program calls them.
(define (at-run-time items)
  (let ((new (make-table)))
    (for-each (lambda (p) (table-set! new (car p) '%only-for-syntax)) syntax-procedures)
    (table-set! new 'r7:gensym 'gensym)  ; it makes symbols, and works everywhere
    (replace-globals items new)))

;; Does the program refer to a procedure of lib/r7rs/eval.scm, itself or by a procedure of a library that it uses?
(define (uses-eval? items)
  (and (refers-to? (map car evaluator) (append library-items items))
       (refers-to? (map car evaluator) (append (reached-items items library-items) items))))
;; What `items' use of the others, directly or not. An item that is no definition of a procedure may do something, so it counts.
(define (reached-items items others)
  (let ((procedures (make-table)) (reached '()))
    (define (visit! x)
      (core-any? (lambda (e)
                   (if (and (pair? e) (eq? (car e) 'global)) (reach! (cadr e)))
                   #f)
                 (if (eq? (car x) 'define) (caddr x) x)))
    (define (reach! name)
      (let ((x (table-ref procedures name #f)))
        (when x
          (table-set! procedures name #f)
          (set! reached (cons x reached))
          (visit! x))))
    (define (procedure? x) (and (eq? (car x) 'define) (pair? (caddr x)) (memq (car (caddr x)) '(lambda case-lambda))))
    (for-each (lambda (x) (if (procedure? x) (table-set! procedures (cadr x) x))) others)
    (for-each (lambda (x) (when (not (procedure? x)) (set! reached (cons x reached)) (visit! x))) others)
    (for-each visit! items)
    reached))
(define (refers-to? names items)
  (define (refers? x)
    (core-any? (lambda (e) (and (pair? e) (eq? (car e) 'global) (memq (cadr e) names)))
               (if (eq? (car x) 'define) (caddr x) x)))
  (any refers? items))

;; All the globals that code made at run time by `eval` may refer to.
(define (standard-globals)
  (append r7rs-internal-names (delete-duplicates names-of-core)
          (map cdr r7rs-binary-versions) (map cadr exact-operations) '(r7:sqrt r7:inexact)
          (map car (filter fixed-wrapper? primitive-list))      ; libraries of the program may export these: lib/eval.scm calls what it has no code for
          (delete-duplicates
           (append-map (lambda (name)
                         (append-map (lambda (e) (if (pair? (cdr e)) (list (cddr e)) '()))
                                     (table-ref library-exports name '())))
                       (append (map car (built-in-libraries))
                               (table-keys library-forms))))))      ; these may export what is not theirs, as (srfi 151) does with exact:bit-count

;; ---- tower explore --------------------------------------------------------------------------

;; What src/steps.scm does for the core. Here, macros and record types have become core forms before we see them. So positions come first, by `mark-form' of
;; src/r7rs.scm, and then all accesses in these forms are announced: those to records are in the accessors.
(define (mark-position x expand)
  (let ((place (position-of-forms (list x))) (e (expand)))
    (if (or (not place) (not (pair? e)) (memq (car e) '(quote global lambda))) e
        (list 'begin (list 'set-global! '%at (list 'quote place)) e))))

;; The line of each call, as `mark-call' in src/expand.scm says it.
(define (mark-call-line x expand)
  (let ((place (and (= current-phase 0) (position-of-forms (list x)))) (e (expand)))
    (if (and place (pair? e) (eq? (car e) 'call)) (list 'begin (list 'prim '%line (list 'quote place)) e) e)))

(define (announce-accesses x)
  (define (walk x at)
    ;; The operands may have been on other lines: say again where we are.
    (define (announce operation f)
      (let ((vars (map (lambda (a) (new-var 'operand)) (cddr x))))
        (list 'let (map (lambda (v a) (list v (walk a at))) vars (cddr x))
              (cons 'begin (append (if at (list (list 'set-global! '%at at)) '())
                                   (list (f operation vars) (append (list 'prim (cadr x)) vars)))))))
    (define (element operation vars) (step operation (car vars) (cadr vars) ''#f))
    (match x
      (('begin ('set-global! '%at place) e) (list 'begin (cadr x) (walk e place)))
      (('prim '%record-ref _ ''0) (map-core (lambda (y) (walk y at)) x))       ; the type
      (('prim (? (lambda (op) (memq op '(%record-ref vector-ref %vector-ref))) op) _ _) (announce step:read element))
      (('prim (? (lambda (op) (memq op '(%record-set! vector-set! %vector-set!))) op) _ _ _) (announce step:write element))
      (_ (map-core (lambda (y) (walk y at)) x))))
  (walk x #f))
