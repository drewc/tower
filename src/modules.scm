;; Modules: files that use each other. docs/MODULES.md is the design.
;;
;; When a file has been expanded, `finish-unit' makes a `unit' of it, which says all that
;; others need to know. There are two ways to obtain the unit of a file that is
;; used: expand its source too (then the whole program is compiled at once), or read
;; the interface written when it was compiled, compiling it first if necessary.

(define-record unit
  name          ; a symbol
  path
  exports       ; ((name . full name) ...), of variables and macros
  macros        ; ((full name core form . names) ...). name: of the module, in its expansions; (name): a keyword
                ; that it looks for in its operands; (name #t): both
  helpers       ; ((full name . core form) ...), what macros call when they run
  primitives    ; low-level procedures: see make-primitives-known!
  items         ; its definitions; from an interface, only what others need to know
  links         ; what its host code wants to be linked with
  uses          ; units, in order
  exact?        ; does it, or one that it uses, want exact numbers? (src/exact.scm)
  hash)         ; of the interface

;; ---- The file being compiled -----------------------------------------------------------

(define this-unit #f)                    ; its name; #f for the main program
(define this-directory "")               ; with the / at the end
(define exported-names #f)               ; ((name . place) ...); #f if there is no `export' so far
(define units-used '())                  ; ((path as written . unit) ...), latest first
(define sources '())                     ; the files read: ((path in module, hash, data-hash) ...)
(define program-macros '())              ; ((name params body ...) ...), latest first
(define imported-macros (make-table))    ; name -> full name; `imports' has the variables
(define path-being-read "")              ; of the file being read, which may be included
(define library-parts '())               ; the names of those that this file includes: include-library!, in compile.scm

(define (this-state)
  (list this-unit this-directory exported-names units-used sources imports
        macro-table program-macros macro-helpers helper-prefix user-globals global-uses %exact-syntax? unit-begun?
        program-primitives taken imported-macros library-parts declared))
(define (set-state! l)
  (match l
    ((name directory exported used files names macros new-macros helpers prefix globals uses exact? begun? primitives others from-modules parts here)
     (set! this-unit name) (set! this-directory directory) (set! exported-names exported) (set! units-used used)
     (set! sources files) (set! imports names)
     (set! macro-table macros) (set! program-macros new-macros)
     (set! macro-helpers helpers) (set! helper-prefix prefix) (set! user-globals globals)
     (set! global-uses uses) (set! %exact-syntax? exact?) (set! unit-begun? begun?)
     (set! program-primitives primitives) (set! taken others) (set! imported-macros from-modules) (set! library-parts parts) (set! declared here))))

;; That of a file which knows only the library.
(define (new-state directory macros globals)
  (list #f directory #f '() '() (make-table) macros '() (make-table) #f globals '() #f #f '() '() (make-table) '() nothing-declared))

;; For what is expanded while the program is, but belongs to the library: its macros, when they are
;; first used, and lib/exact.scm.
(set! as-library
  (lambda (thunk)
    (let ((saved (this-state)) (names (or library-names (cons macro-table user-globals))))
      (set-state! (new-state "" (car names) (cdr names)))
      (let ((result (try thunk (lambda (c) (set-state! saved) (raise c)))))
        (set-state! saved)
        result))))

;; Start a module: it sees the library, and nothing of the file that uses it.
(define (start-unit! path)
  (set-state! (new-state (directory-of path) (table-copy (car library-names)) (table-copy (cdr library-names))))
  (name-unit! (default-name path)))
(define (name-unit! name)
  (set! this-unit name)
  (set! helper-prefix (string-append "macro:" (symbol->string name) "#")))
(define (default-name path)              ; without directory and extension
  (let* ((file (file-name-of path)) (dot (string-index file #\. 1)))
    (string->symbol (if dot (substring file 0 dot) file))))
(define (remember-library-names!) (set! library-names (cons (table-copy macro-table) (table-copy user-globals))))

(define (full-name name) (if this-unit (symbol-append this-unit "#" name) name))

;; For names in expansions: ,(own-name x) is x of the file that this is written in. In the main program, too,
;; x could be a macro of the library until the program defines it: there it is a symbol for own:x.
(define own-variables (make-table))      ; own:x -> x
(define (own-full-name name) (if this-unit (full-name name) (symbol-append 'own: name)))
(register-macro! 'own-name (lambda (name) (if this-unit (list 'quote (full-name name)) (list '%own-name name))))
(define-core-form '%own-name             ; not (quote symbol), which would become x again
  (lambda (x env)
    (let* ((name (cadr x)) (full (own-full-name name)))
      (table-set! own-variables full name)
      (if (not (table-ref imports full #f)) (table-set! imports full (global-of-own name)))
      (list 'quote (stand-in full name)))))
(define (global-of-own name) (if (own? name) (global-of name) name))

;; Macros can be called by their full names, too.
(set! note-macro!
  (lambda (name source)
    (set! program-macros (cons (cons name source) program-macros))
    (table-set! macro-table (own-full-name name) source)))
(set! forget-macro!
  (lambda (name)
    (set! program-macros (filter (lambda (m) (not (eq? (car m) name))) program-macros))
    (table-delete! macro-table (own-full-name name))))

;; What a file is called in what we write out: in positions ("file:line" in descriptions, backtraces and messages) and in prog.js. With
;; --path-map OLD=NEW, a path that starts with OLD starts with NEW instead, the longest OLD first. For WebAssembly, whose files are sent to
;; others, an absolute path that none of these covers is shortened: below the current directory it is relative to it, in Tower's library
;; it is lib/..., and else only its last two parts stay. C keeps paths as they are: debuggers open them.
(define path-maps '())                  ; ((old . new) ...), from the options
(define (add-path-map! text)
  (let ((at (string-index text #\=)))
    (if (not (and at (> at 0))) (begin (write-string (string-append "error: --path-map wants OLD=NEW: " text "\n") stderr) (exit 64)))
    (set! path-maps (cons (cons (substring text 0 at) (substring text (+ at 1) (string-length text))) path-maps))))
(set! mapped-path (lambda (path)
  (define (after prefix) (and (string-prefix? prefix path) (substring path (string-length prefix) (string-length path))))
  (define (directory d) (if (or (string=? d "") (string-suffix? "/" d)) d (string-append d "/")))
  (define mapped
    (let loop ((l path-maps) (best #f))
      (cond ((null? l) best)
            ((and (string-prefix? (car (car l)) path) (or (not best) (> (string-length (car (car l))) (string-length (car best)))))
             (loop (cdr l) (car l)))
            (else (loop (cdr l) best)))))
  (cond (mapped (string-append (cdr mapped) (after (car mapped))))
        ((or (not wasm?) (not (string-prefix? "/" path))) path)
        (else
         (let ((here (directory (setting "PWD" "")))
               (library (and (string-prefix? "/" library-directory) (directory library-directory))))
           (cond ((and library (after library)) (string-append "lib/" (after library)))
                 ((and (> (string-length here) 1) (after here)) (after here))
                 (else (let ((parts (reverse (string-split path #\/))))
                         (if (pair? (cdr parts)) (string-append (cadr parts) "/" (car parts)) (car parts))))))))))

;; Positions in a module do not depend on where the module is.
(define (path-in-module path)
  (if this-unit (relative-path this-directory path) path))
;; The inverse of `path-from': both are relative to the same directory, or absolute.
(define (relative-path directory path)
  (let loop ((from (string-split directory #\/)) (to (string-split path #\/)))     ; from ends with ""
    (cond ((and (pair? (cdr from)) (pair? (cdr to)) (string=? (car from) (car to))) (loop (cdr from) (cdr to)))
          ((or (member ".." from) (not (eq? (string-prefix? "/" directory) (string-prefix? "/" path)))) path)
          (else (string-append (string-append* (map (lambda (d) "../") (cdr from))) (string-join to "/"))))))

(define main-directory #f)               ; if the sources of the main program are wanted too: see `cached-program'
;; scheme?: or is it just a text, in which nothing is a comment?
(define (note-source! path text scheme?)
  (define (note! name) (set! sources (cons (list name (content-hash text) (and scheme? (data-hash text))) sources)))
  (cond (this-unit (note! (path-in-module path)))
        (main-directory (note! (relative-path main-directory path)))))

;; FNV-1a, with 61 bits.
(define (content-hash s)
  (let ((n (string-length s)))
    (let loop ((i 0) (h 875011580284897061))
      (if (= i n) h
          (loop (+ i 1) (wrap* (bitwise-xor h (byte-ref s i)) 1099511628211))))))

;; The same for two texts if only comments and blanks differ, and all is still on its line: of what the reader
;; makes of it, and the lines. #f if it is not Scheme.
(define (data-hash text)
  (and (not (language-of text))
       (try (lambda ()
              (let ((port (open-input-string text)) (out (open-output-string)))
                (let loop ()
                  (let ((x (read-with-positions port (lambda (pair line) (write line out) (write-char #\space out)))))
                    (write x out)
                    (if (eof-object? x) (content-hash (get-output-string out)) (loop))))))
            (lambda (c) #f))))

;; ---- (export name ...), (module-name name) and (use "file" name ...) -----------------------------

(define (export-names! form)
  (check-syntax (and (list? form) (every symbol? (cdr form))) form)
  (let ((here (place (list form) source-file source-lines)))
    (set! exported-names (append (or exported-names '()) (map (lambda (n) (cons n here)) (cdr form)))))
  '())
(table-set! top-forms 'export export-names!)

(define (choose-name! form)
  (check-syntax (and (list? form) (= (length form) 2) (symbol? (cadr form))) form)
  (if (pair? program-macros) (syntax-error "must come before the macros" form))
  (if this-unit (name-unit! (cadr form)))
  '())
(table-set! top-forms 'module-name choose-name!)

(define (use-module! form)
  (define (entry path) (cons path (find-unit (path-from "" path) form)))
  (check-syntax (and (list? form) (pair? (cdr form)) (string? (cadr form)) (not (string=? (cadr form) ""))
                     (every symbol? (cddr form)))
                form)
  (if interactive?                       ; those used before may have changed since
      (set! units-used (map (lambda (u) (entry (car u))) units-used)))
  (let* ((used (entry (if (char=? (string-ref (cadr form) 0) #\/) (cadr form)
                          (string-append (directory-of path-being-read) (cadr form)))))
         (unit (cdr used)) (names (cddr form)))
    (for-each (lambda (n)
                (if (not (assq n (unit-exports unit))) (syntax-error (string-append (cadr form) " does not export " (symbol->string n)) form)))
              names)
    (set! units-used (cons used (filter (lambda (u) (not (string=? (unit-path (cdr u)) (unit-path unit)))) units-used)))
    (for-each (lambda (u) (make-macros-known! u) (make-primitives-known! (unit-primitives u))) (all-units (list unit)))
    (for-each (lambda (e) (if (or (null? names) (memq (car e) names)) (import-name! (car e) (cdr e) form)))
              (unit-exports unit))
    '()))
(table-set! top-forms 'use use-module!)

(define (import-name! name full form)
  (let ((old (or (table-ref imported-macros name #f) (table-ref imports name #f))) (macro (table-ref macro-table full #f)))
    (if (and old (not (eq? old full)))
        (syntax-error (string-append "this would import two variables with one name, " (symbol->string old) " and "
                                     (symbol->string full) "; say which names you want")
                      form))
    ;; What the file has defined itself before this stays; but in the REPL the latest wins.
    (when (or interactive? (not (defined-here? name)))
      (if (not (eq? old full)) (take-name! name (and macro #t)))
      (if macro (table-set! macro-table name macro)))
    ;; What has been written as a variable is one, even if this imports a macro of that name.
    (table-set! (if macro imported-macros imports) name full)
    (table-delete! (if macro imports imported-macros) name)
    (if (or (primitive name) (eq? name 'apply)) (table-set! user-globals name #t))))

;; So far, by the file that is being read.
(define (defined-here? name) (or (table-ref macro-helpers name #f) (assq name program-macros)))

;; Procedure from the operands of this macro to ((name . symbol to take its place) ...): what its expansion may
;; mention, but could mean something else here. What the module owns always could: a definition may follow.
;; Other exports, such as names that the macro makes, are left alone if they mean the same so far.
(define (names-in-expansions unit macro)
  (define (full name) (cond ((assq name (unit-exports unit)) => cdr) (else (symbol-append (unit-name unit) "#" name))))
  (define (entry name) (cons name (stand-in (full name) name)))
  (define keywords (map car (filter pair? (cddr macro))))
  (define always (map entry (append (filter symbol? (cddr macro)) (keywords-too macro))))
  (define others (filter (lambda (e) (not (or (assq (car e) always) (memq (car e) keywords)))) (unit-exports unit)))
  (define (another? e) (or (defined-here? (car e)) (of-library? (car e)) (not (eq? (meaning (car e)) (cdr e)))))
  (define (add-passed x names)           ; those of another expansion, in the operands
    (cond ((pair? x) (add-passed (car x) (add-passed (cdr x) names)))
          ((and (symbol? x) (stands-for x)) =>
           (lambda (meaning) (let ((name (with-names x))) (if (and (not (assq name names)) (eq? meaning (full name))) (cons (cons name x) names) names))))
          (else names)))
  (lambda (operands)
    (add-passed operands (append always (map entry (map car (filter another? others))) taken))))

(define (keywords-too macro) (map car (filter (lambda (n) (and (pair? n) (pair? (cdr n)))) (cddr macro))))

;; Under their full names, as expansions can mention those.
(define (make-macros-known! unit)
  (for-each (lambda (m)
              (let ((procedure #f) (names-in #f))      ; made when they are first needed
                (table-set! macro-table (car m)
                  (lambda form
                    (when (not procedure)
                      (set! names-in (names-in-expansions unit m))
                      (set! procedure (linked-macro unit (cadr m))))
                    (let ((names (names-in form)))
                      (if (null? names) (apply procedure form) (expand-with names (keywords-too m) procedure form)))))))
            (unit-macros unit))
  (helpers-known! unit))
(define (helpers-known! unit)
  (for-each (lambda (h) (table-set! macro-helpers (car h) (lambda () (cdr h)))) (unit-helpers unit)))

;; While it runs, it knows the library and its module's helpers, whatever the file that uses it has defined. But that
;; file has its own copy of the helpers' variables: so expansions do not depend on what else is compiled.
(define (linked-macro unit core)
  (let ((prefix helper-prefix))
    (as-library (lambda ()
                  (set! helper-prefix prefix)
                  (helpers-known! unit)
                  (eval-core (link-helpers core))))))

;; These units and all those they use, each once, in the order in which they run.
(define (all-units units)
  (let ((found '()))
    (define (visit u)
      (let ((same (find (lambda (f) (eq? (unit-name f) (unit-name u))) found)))
        (cond ((not same) (for-each visit (unit-uses u)) (set! found (cons u found)))
              ((not (string=? (unit-path same) (unit-path u)))
               (mistake (string-append "two modules have the name " (symbol->string (unit-name u)) ": " (unit-path same) " and "
                                       (unit-path u) "; give one of them another, with (module-name name) at its start"))))))
    (for-each visit units)
    (reverse found)))
(define (used-units) (all-units (map cdr (reverse units-used))))

;; ---- Finding a module ------------------------------------------------------------------------

(define known-units (make-table))        ; path -> unit
(define units-in-progress (make-parameter '()))      ; paths of the modules being compiled, or looked at
(define unit-of-file #f)                 ; path, form -> unit. See below, and run.scm

(define (find-unit path form)
  (let ((above (units-in-progress)))
    (if (not (file-exists? path)) (syntax-error (string-append "there is no file " path) form))
    (if (member path above)
        (syntax-error (string-append "modules use each other: " (string-join (reverse (cons path above)) " ")) form))
    (or (table-ref known-units path #f)
        (let ((unit (parameterize ((units-in-progress (cons path above))) (unit-of-file path form))))
          (table-set! known-units path unit)
          unit))))

;; The file as seen from the directory, without any "x/../" and "./".
(define (path-from directory file)
  (let loop ((parts (string-split (if (char=? (string-ref file 0) #\/) file (string-append directory file)) #\/)) (kept '()))
    (cond ((null? parts) (string-join (reverse kept) "/"))
          ((string=? (car parts) ".") (loop (cdr parts) kept))
          ((and (string=? (car parts) "..") (pair? kept) (not (member (car kept) '("" "..")))) (loop (cdr parts) (cdr kept)))
          (else (loop (cdr parts) (cons (car parts) kept))))))

;; ---- A unit from source --------------------------------------------------------------------------

;; The items of the main program. The names it uses are resolved, its own stay as they are.
(define (expand-main path)
  (remember-library-names!)
  (let ((items (expand-program-file path)))
    (define-here! (defined-names items))
    (let ((resolved (exact-items (resolve-names items path))))
      (check-uses items)
      resolved)))

(define (unit-from-source path form)
  (let ((saved (this-state)) (lines source-lines))
    (start-unit! path)
    (let ((unit (compile-unit path)))
      (set-state! saved)
      (set! source-lines lines)
      unit)))
(set! unit-of-file unit-from-source)
(define (compile-unit path)              ; after `start-unit!'
  (let* ((items (expand-program-file path)) (unit (finish-unit path items)))
    (check-uses items)
    unit))

;; The variable that a definition of this name makes. names-taken: names that a program needs
;; to avoid, since it is loaded into a process where they exist; this is done by `tower run',
;; and by whatever is typed when its debugger stops. Names starting with % belong to the
;; system, and are replaced.
(define names-taken '())
(define (global-of name)
  (cond (this-unit (full-name name))
        ((and (memq name names-taken) (not (string-prefix? "%" (symbol->string name)))) (symbol-append 'run: name))
        (else name)))

;; `imports' says what each name means at top level. Our own definitions win.
(define (define-here! names)
  (if (and interactive? (not this-unit))
      (for-each (lambda (n) (if (and (symbol-bound? n) (not (own? n)) (eq? (global-of n) n)) (library-variable n))) names))
  (if (not this-unit) (for-each (lambda (n) (table-set! own-globals n #t)) names))
  (for-each (lambda (n) (if (eq? (global-of n) n) (table-delete! imports n) (table-set! imports n (global-of n)))) names)
  (if (not this-unit) (table-for-each (lambda (full name) (if (memq name names) (table-set! imports full (global-of name)))) own-variables))
  ;; The library's will be lib:error, see compile-file.
  (if (not (or this-unit interactive? (pair? names-taken)))
      (table-for-each (lambda (full name) (if (and (memq name names) (not (string-prefix? "%" (symbol->string name)))) (table-set! imports full full)))
                      library-variables)))
(define (meaning name) (or (table-ref imported-macros name #f) (table-ref imports name name)))
(define (short-name name)                ; as it was written, of a variable defined here
  (let ((s (symbol->string (%without-prefix name))) (prefix (if this-unit (string-append (symbol->string this-unit) "#") "")))
    (string->symbol (if (string-prefix? prefix s) (substring s (string-length prefix) (string-length s)) s))))

(define (resolve-names items where)      ; where: for error messages
  (let ((items (replace-globals items imports)) (units (used-units)))
    (for-each
     (lambda (n)
       (let ((unit (find (lambda (u) (any (lambda (i) (and (eq? (car i) 'define) (eq? (cadr i) n))) (unit-items u))) units)))
         (if (and unit (not (memq n (assigned-names (unit-items unit)))))
             (let ((at (find (lambda (a) (eq? (table-ref imports (car a) (car a)) n)) assignments)))
               (mistake (string-append (if at (cdr at) where) ": cannot assign to a variable of a module that never does so itself:") n)))))
     (assigned-names items))
    items))

(define (assigned-names items)
  (let ((names '()))
    (define (walk x)
      (when (pair? x)
        (if (eq? (car x) 'set-global!) (set! names (cons (cadr x) names)))
        (for-each-core walk x)))
    (for-each walk items)
    names))

(define (finish-unit path items)
  (if (not (equal? (read-from-string (symbol->string this-unit)) (list this-unit)))
      (mistake (string-append path ": the name of this file is not a symbol; choose one with (module-name name) at the start")))
  (if (not exported-names)
      (mistake (string-append path " is not a module, as it has no (export name ...): include it instead")))
  (let* ((defined (defined-names items)) (names (begin (define-here! defined) imports))
         (macros (map (lambda (m) (cons (car m) (expand (cons 'lambda (cdr m)) '()))) (unique-names program-macros)))
         (helpers (helpers-of (map cdr macros) path))
         (primitives (reverse program-primitives))
         (ours (append defined (map car macros) (map (lambda (p) (short-name (car p))) primitives)))
         (exports (map (lambda (n)
                         (cons n (cond ((memq n ours) (full-name n))
                                       ((or (table-ref imported-macros n #f) (table-ref imports n #f)))
                                       (else (mistake (string-append (cdr (assq n exported-names)) ": exports a name that it does not define:") n)))))
                       (delete-duplicates (map car exported-names)))))
    (define (full entries)
      (map (lambda (e) (cons (full-name (car e)) (car (replace-globals (list (cdr e)) names)))) entries))
    ;; Names of ours in its templates, which are all that it quotes. But what it compares with something, or
    ;; has in the value of a variable, it probably looks for in its operands: these are the keywords.
    (define (mentioned macro)
      (let ((names (append ours (map car exports))) (found '()) (compared '()))
        (define (in-datum x)
          (cond ((pair? x) (append (in-datum (car x)) (in-datum (cdr x)))) ((memq x names) (list x)) (else '())))
        (define (constant? x) (and (pair? x) (eq? (car x) 'quote)))
        (define (walk x)
          (cond ((constant? x) (set! found (append (in-datum (cadr x)) found)))
                ((and (pair? x) (memq (car x) '(prim call))
                      (member (cadr x) '(eq? (global eqv?) (global equal?) (global library:equal?) (global memq) (global member) (global assq) (global assoc))))
                 (for-each (lambda (o) (if (constant? o) (set! compared (append (in-datum (cadr o)) compared)) (walk o))) (cddr x)))
                (else (for-each-core walk x))))
        (for-each (lambda (x) (if (constant? x) (set! compared (append (in-datum (cadr x)) compared)) (walk x)))
                  (cons (cdr macro) (map cdr (helpers-of (list (cdr macro)) path))))
        (append (filter (lambda (n) (not (memq n compared))) (delete-duplicates found))
                (map (lambda (n) (if (memq n found) (list n #t) (list n))) (delete-duplicates compared)))))
    (make-unit this-unit path exports
               (map (lambda (full macro) (cons (car full) (cons (cdr full) (mentioned macro)))) (full macros) macros)
               (full helpers) primitives (exact-items (resolve-names items path)) (reverse host-links)
               (map cdr (reverse units-used)) (exact-program?) #f)))

(define (unique-names l)                 ; the first of each name; in reverse
  (fold-left (lambda (acc e) (if (assq (car e) acc) acc (cons e acc))) '() l))

;; ((name . core form) ...) for the definitions of this module that these core forms need when they run.
(define (helpers-of forms where)
  (let ((found '()))
    (define (visit x)
      (when (pair? x)
        (if (memq (car x) '(global set-global!))
            (let ((helper (table-ref macro-helpers (cadr x) #f)))
              (if (and (not helper) (table-ref imports (cadr x) #f) (not (table-ref library-variables (cadr x) #f))) (imported-helper (cadr x) where))
              (when (and helper (not (procedure? helper)) (not (assq (cadr x) found)))
                (let ((core (expand helper '())))
                  (set! found (cons (cons (cadr x) core) found))
                  (visit core)))))
        (for-each-core visit x)))
    (for-each visit forms)
    (reverse found)))

;; ---- Interfaces ------------------------------------------------------------------------------------

;; What others need to know about the module just optimized, as text. `unit' has all of
;; its items; it is still the one being compiled. Numbers have the syntax of exact numbers,
;; whether the module uses them or not.
(define (interface-text unit)
  (let ((port (open-output-string)))
    (define (line x) (write x port) (newline port))
    (line (list 'module (unit-name unit) (unit-exact? unit)))
    (line (cons 'uses (map (lambda (u) (cons (path-in-module (car u)) (unit-hash (cdr u)))) (reverse units-used))))
    (line (cons 'exports (unit-exports unit)))
    (line (cons 'links (unit-links unit)))
    (for-each (lambda (m) (line (append (list 'macro (car m) (core->datum (cadr m))) (cddr m)))) (unit-macros unit))
    (for-each (lambda (p) (line (cons 'primitive p))) (unit-primitives unit))
    (for-each (lambda (h) (line (list 'helper (car h) (core->datum (cdr h))))) (unit-helpers unit))
    (for-each (lambda (i) (line (list (car i) (cadr i) (core->datum (caddr i)))))
              (interface-items (defined-names (unit-items unit)) (map cdr (unit-exports unit))))
    (get-output-string port)))

;; The unit from the data in this file, whose hash is given; uses: the units that it names.
(define (interface->unit path hash data uses)
  (let ((unit (make-unit #f path '() '() '() '() '() '() '() #f hash)))
    (for-each
     (lambda (x)
       (case (car x)
         ((module) (set-unit-name! unit (cadr x)) (set-unit-exact?! unit (caddr x)))
         ((uses) (set-unit-uses! unit uses))
         ((exports) (set-unit-exports! unit (cdr x)))
         ((links) (set-unit-links! unit (cdr x)))
         ((macro) (set-unit-macros! unit (cons (cons (cadr x) (cons (datum->core (caddr x)) (cdddr x))) (unit-macros unit))))
         ((primitive) (set-unit-primitives! unit (append (unit-primitives unit) (list (cdr x)))))
         ((helper) (set-unit-helpers! unit (cons (cons (cadr x) (datum->core (caddr x))) (unit-helpers unit))))
         (else (set-unit-items! unit (cons (list (car x) (cadr x) (datum->core (caddr x))) (unit-items unit))))))
     data)
    unit))

(define (read-exactly text) (with-exact-syntax #t (lambda () (read-from-string text))))

;; Constants that this would not read again as they were: a symbol 1/2, from a module without
;; exact numbers. Then all symbols become #("name"), and vectors #(element ...) are #(#f element ...).
(define (constant->datum x)              ; x: (quote value)
  (define (encode x)
    (cond ((symbol? x) (vector (symbol->string x)))
          ((pair? x) (cons (encode (car x)) (encode (cdr x))))
          ((vector? x) (list->vector (cons #f (map encode (vector->list x)))))
          (else x)))
  (if (equal? (read-exactly (with-output-to-string (lambda () (write (cadr x))))) (cdr x)) x
      (list 'encoded (encode (cadr x)))))
(define (datum->constant x)
  (define (decode x)
    (cond ((pair? x) (cons (decode (car x)) (decode (cdr x))))
          ((not (vector? x)) x)
          ((vector-ref x 0) => string->symbol)
          (else (list->vector (map decode (cdr (vector->list x)))))))
  (if (eq? (car x) 'encoded) (list 'quote (decode (cadr x))) x))

;; Those of the optional names that this module, just expanded, does not have to define: others can use what it
;; exports, and what is in the templates of its macros.
(define (optional-in-unit unit)
  (let ((theirs (append (map cdr (unit-exports unit)) (map (lambda (n) (full-name (if (pair? n) (car n) n)))      ; (name): a keyword
                              (append-map cddr (unit-macros unit))))))
    (filter (lambda (n) (not (memq n theirs))) optional-names)))

;; Items that say about our variables what the optimizer may use elsewhere. Those that
;; are not exported matter too if a procedure to be inlined mentions them.
(define (interface-items ours exported)
  (let ((done (make-table)) (items '()))
    (define (add! item) (set! items (cons item items)))
    (define (describe! name)
      (when (and (memq name ours) (not (table-ref done name #f)))
        (table-set! done name #t)
        (let* ((g (global-info name)) (e (global-value g)))
          (cond ((not (global-fixed? g))
                 (add! (list 'define name void-constant))
                 (add! (list 'set-global! name void-constant)))
                ((small-constant? e) (add! (list 'define name e)))
                ((other-name g) => (lambda (h) (add! (list 'define name (list 'global h))) (describe! h)))
                ((not (lambda-form? e)) (add! (list 'define name void-constant)))
                ((or (split? e) (useful-elsewhere? e name))
                 (define-procedure! name e (list-ref e 4) (file-only (list-ref e 5)))
                 (visit e))
                (else (define-procedure! name e (list 'global name) '(#f)))))))    ; a body that mentions itself is never inlined
    (define (define-procedure! name e body source)
      (add! (list 'define name (list 'lambda (cadr e) (caddr e) (cadddr e) (without-marks body) source))))
    (define (visit x)
      (when (pair? x)
        (if (memq (car x) '(global set-global!)) (describe! (cadr x)))
        (for-each-core visit x)))
    (for-each describe! exported)
    (reverse items)))

;; Where a procedure to be inlined comes from, for backtraces: without the line, or all modules that use
;; ours would have to be compiled again when a line is added above it.
(define (file-only source)
  (let* ((position (and (pair? source) (car source))) (colon (and position (string-index position #\:))))
    (list (if colon (substring position 0 colon) position))))

;; Could the optimizer inline it, and does it mean the same in another module?
(define (useful-elsewhere? e name)
  (and (or (small? e name)
           (and (within? e specialize-limit (lambda (x) (self? x name)))
                (any (lambda (p) (applies? e p)) (caddr e))))
       (not (core-any? (lambda (x)
                         (and (pair? x)
                              (case (car x)
                                ((quote) (or (pair? (cadr x)) (vector? (cadr x))))     ; must stay one object
                                ((prim global) (or (find-host-function (cadr x)) (memq (cadr x) '(%host-set-type %host-set-export %host-watch))))
                                (else #f))))
                       e))))

;; Core forms contain variables: records. As data, they are symbols like 3:x, numbered
;; anew in each item. Of the source of a procedure, only the position remains.
(define (core->datum x)
  (let ((names (make-table)))
    (convert-core x
      (lambda (v)
        (or (table-ref names (var-id v) #f)
            (let ((name (symbol-append (number->string (table-count names)) ":" (var-name v))))
              (table-set! names (var-id v) name)
              name)))
      (lambda (source) (if (pair? source) (car source) #f))
      constant->datum)))
(define (datum->core x)
  (let ((variables (make-table)))
    (convert-core x
      (lambda (name)
        (or (table-ref variables name #f)
            (let* ((s (symbol->string name)) (colon (string-index s #\:))
                   (v (new-var (string->symbol (substring s (+ colon 1) (string-length s))))))
              (table-set! variables name v)
              v)))
      list
      datum->constant)))

(define (convert-core x variable source constant)
  (let convert ((x x))
    (if (not (pair? x)) (variable x)
        (case (car x)
          ((quote encoded) (constant x))
          ((global) x)
          ((set-global!) (list 'set-global! (cadr x) (convert (caddr x))))
          ((let letrec)
           (let ((bindings (map (lambda (b) (list (variable (car b)) (convert (cadr b)))) (cadr x))))
             (list (car x) bindings (convert (caddr x)))))
          ((lambda)
           (match x
             (('lambda name params rest? body s)
              (let ((params (map variable params)))
                (list 'lambda name params rest? (convert body) (source s))))))
          ((prim) (cons 'prim (cons (cadr x) (map convert (cddr x)))))
          (else (cons (car x) (map convert (cdr x))))))))        ; if begin call set-local!
