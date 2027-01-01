;; From source files to C: puts all the passes together.

(define library-directory "lib/")
(define js-target? #f)                   ; --js: then there are no words in memory, and src/backend-js.scm writes
(define js-writer #f)                    ; (js-writer program port), where there is that back end

;; ---- Reading files ---------------------------------------------------------------

(define (directory-of path)
  (let loop ((i (string-length path)))
    (cond ((= i 0) "")
          ((char=? (string-ref path (- i 1)) #\/) (substring path 0 i))
          (else (loop (- i 1))))))

(define (file-name-of path) (substring path (string-length (directory-of path)) (string-length path)))

;; Library files a program may include explicitly, so that it can also run on a
;; system that does not load the library by itself. For us, they are no news.
(define (library-file? path)
  (and (member (file-name-of path) '("all.scm" "eval.scm" "exact.scm"))
       (string-suffix? "lib/" (directory-of path))))

;; The file that the one we are reading calls so.
(define (included-path file)
  (if (char=? (string-ref file 0) #\/) file (string-append (directory-of path-being-read) file)))

;; What positions call a file: those of the library, wherever it is, lib/name.scm or lib/r7rs/name.scm; the parts of it that
;; a program includes, library/name.scm: `specialize' does not look into what starts with lib/. The R7RS
;; library is a part of the program when we compile the compiler for R7RS.
(define (source-name path library?)
  (cond ((string-suffix? "lib/r7rs/" (directory-of path)) (string-append "lib/r7rs/" (file-name-of path)))
        (library? (string-append "lib/" (file-name-of path)))
        ((library-part? path) (string-append "library/" (file-name-of path)))
        (else (path-in-module path))))

;; The core forms of all top-level forms in the file. It is read only once: what the interface of
;; a module says about the file must be true of what we compile, even if somebody saves it now.
(define (expand-file path library?)      ; the library declares nothing, whoever includes it
  (if (or library? (library-part? path)) (with-declarations #f (lambda () (expand-in-file path library?))) (expand-in-file path library?)))
(define (expand-in-file path library?)
  (let* ((text (read-file path)) (language (if library? #f (language-of text)))
         (items (if language (expand-language path text language) (expand-text path text library?))))
    (if (not (or library? (library-part? path))) (note-source! path text (not language)))
    items))

;; (include-library "regexp"): a part of the library that becomes a part of the file that asks for it,
;; once. So `specialized' can look into it, and it costs nothing if nobody asks. That it has changed is
;; seen in build/version.
(define (library-part? path) (string=? (directory-of path) library-directory))
(define (include-library! form)
  (check-syntax (and (list? form) (= (length form) 2)) form)
  (let ((name (cadr form)))
    (if (not (member name '("regexp"))) (syntax-error "there is no such part of the library" form))
    (if (member name library-parts) '()
        (let ((items (split-clauses (expand-file (string-append library-directory name ".scm") #f))))
          (set! library-parts (cons name library-parts))
          (set! optional-names (append (map global-of (defined-names items)) optional-names))
          items))))
(table-set! top-forms 'include-library include-library!)
;; What it defines is not compiled if nobody mentions it. In the debugger and the REPL all is: a procedure that only people call,
;; when they look for an error, must be there. In an executable nobody can call it, and places.scm drops what cannot run.
(define optional-names '())
(define wasm-method-colds (make-table))  ; --cold: procedures that only methods reach whose selectors nothing names, see r7rs-compile.scm
(define kept-names '())                  ; those that the program may ask for by name when it runs: see src/r7rs-compile.scm
(define (optional-in program) (if (or open-calls? interactive? (exports-library? program)) '() optional-names))

;; A first line "#lang name" says that the rest is a program in another language, which
;; name.scm defines: with define-language, or as any macro that takes a text. As a whole:
;;     (include "name.scm") (name "the rest")
(define (language-of text)               ; or #f
  (and (string-prefix? "#lang " text)
       (substring text 6 (or (string-index text #\newline) (string-length text)))))

(define (expand-language path text language)
  (let* ((definition (expand-file (if (string-prefix? "/" language) (string-append language ".scm")
                                      (string-append (directory-of path) language ".scm"))
                                  #f))
         (form (list (string->symbol (file-name-of language))
                     (substring text (+ 6 (string-length language)) (string-length text))))
         (previous source-file) (previous-path path-being-read))
    (set! source-file path)
    (set! path-being-read path)
    (set! source-lines (list (cons form 1)))
    (let ((program (expand-top form #f #f)))
      (set! source-file previous)
      (set! path-being-read previous-path)
      (append definition program))))

(define (expand-text path text library?)
  (let ((port (%make-input path #f text (string-length text)))
        (previous source-file) (previous-path path-being-read))
    (define (include file library?)
      (let ((full (included-path file)))
        (if (and (not library?) (library-file? full)) '()
            (if (and js-target? library? (member file '("digits.scm" "integers.scm" "layout.scm" "decimals.scm")))
                (cond ((equal? file "integers.scm") (expand-file (included-path "js-integers.scm") library?))
                      ((equal? file "decimals.scm") (expand-file (included-path "js-decimals.scm") library?))
                      (else '()))
                (expand-file full library?)))))
    (let loop ((items '()))
      (set! source-lines '())
      (set! path-being-read path)
      (set! source-file (source-name path library?))
      (announce-steps-in! source-file library?)
      (let ((form (read-with-positions port
                    (lambda (pair line) (set! source-lines (cons (cons pair line) source-lines))))))
        (if (eof-object? form)
            (begin (set! source-file previous)
                   (set! path-being-read previous-path)
                   (append-map (lambda (l) l) (reverse items)))
            (let ((new (expand-top form library? include)))
              (if (not (or library? (opening-form? form))) (set! unit-begun? #t))
              (loop (cons new items))))))))

;; Procedures for the primitives that take a fixed number of arguments. Not for what takes only what is
;; known to be a flonum.
(define (fixed-wrappers)
  (append-map
   (lambda (p)
     (let ((name (car p)) (params (list-head '(a b c d e f) (cadr p))))
       (expand-top (list 'define-wrapper (cons name params) (cons name params)) #t #f)))
   (filter fixed-wrapper? primitive-list)))
(define (fixed-wrapper? p)               ; of primitive-list
  (let ((name (car p)))
    (not (or (not (cadr p)) (memq name '(+ - * %negate / = < > <= >= bitwise-and bitwise-or bitwise-xor %promised-flonum %any-order %unchecked %inlining %uninterrupted %record-set-flonum! %f64vector-store! %f64vector-set! %set-f64-element!))
             (string-prefix? "%fx" (symbol-name name)) (string-prefix? "%fl" (symbol-name name))))))

;; ---- Two variables with one name ----------------------------------------------------------

;; When a program defines a name that the library defines too, it gets a variable
;; of its own, and the library goes on using the one it knows, under the name
;; lib:name. To change the library's variable, use set!. Names starting with %
;; belong to the system: defining one replaces it.
(define (separate-names library program)
  (rename-globals library (shared-names (defined-names library) program) "lib:"))

(define (shared-names names program)     ; those that the program defines too
  (let ((mine (make-table)))
    (for-each (lambda (n) (if (not (string-prefix? "%" (symbol-name n))) (table-set! mine n #t)))
              (defined-names program))
    (filter (lambda (n) (table-ref mine n #f)) names)))

(define (defined-names items) (map cadr (filter (lambda (i) (eq? (car i) 'define)) items)))

(define (rename-globals items names prefix)
  (let ((new (make-table)))
    (for-each (lambda (n) (table-set! new n (string->symbol (string-append prefix (symbol->string n))))) names)
    (replace-globals items new)))

(define (replace-globals items new)      ; new: name -> new name
  (define (new-name n) (table-ref new n n))
  (define (rename x)
    (match x
      (('global name) (list 'global (new-name name)))
      (('set-global! name e) (list 'set-global! (new-name name) (rename e)))
      (('define name e) (list 'define (new-name name) (rename e)))
      (_ (map-core rename x))))
  (if (= (table-count new) 0) items (map rename items)))

;; ---- Compiling --------------------------------------------------------------------------

;; --no-eval: the program has no eval, load and environments when it runs, so it needs neither the evaluator nor the source texts and names that they
;; work with, and whoever calls them gets an error. Only the compiler for R7RS programs: src/r7rs-compile.scm.
(define no-eval? #f)
;; --level small: --no-eval if the program does not evaluate (src/r7rs-compile.scm)
(define no-eval-if-unused? #f)

;; --small with --wasm: smaller code, and where it does not run often, a little slower (docs/BACKENDS.md). All that it changes is here:
;;   clauses.scm: a procedure with optional arguments gets no copy of its body for each number of them;
;;   optimize.scm: a procedure gets a version for what it is given only where the call is in a loop, or where it calls a small one of
;;     these in a loop of its own;
;;   improve.scm: only in loops is code made twice for numbers that turn out to be flonums.
(define small-code? #f)
(define (use-small-code!)
  (set! small-code? #t)
  (set! clauses-limit 0)
  (set! split-only-in-loops? #t)
  (set! specialize-only-in-loops? #t)
  ;; Measured: without this one an HTML parser was 7% slower (all? of lib/gambit/gambit-data.scm checks the arguments of arithmetic).
  (set! specialize-always (list (string->symbol "(gambit)all?"))))
(define names-to-keep '())               ; --keep file: full names of variables that must be there, and be found by name, whether or not the program uses them

;; The one way from source to C, whoever asks: the command line, the REPL, or a program, with (tower compiler). It has four stages:
;;
;;     core        what the front end has made: a list of definitions (define g e) and expressions
;;     optimized   the same, after src/optimize.scm
;;     lowered     the first IR, as src/lower.scm writes it: a list of procedures
;;     ir          the last one: (program statics procedure ...)
;;
;; Each of them ends with (stage name x rest): x is what there is now, and (rest x) does all that is left to do. So whoever sets this variable
;; can stop here, look at x, and go on, later, or with another x: --to does, and src/compiler.scm. (--to segments looks at what comes after the last one: `cut-done' in src/segment-data.scm.) What is typed in the REPL, modules and the
;; library begin with the second.
(define (stage name x rest) (rest x))
(define stages '(core optimized lowered ir))

;; A program with this top-level form keeps everything (see lib/base.scm), also of what it includes.
(define (exports-library? items) (member '(call (global export-library)) items))

;; With (hide-program), code evaluated or loaded later does not see the variables
;; defined after this form: a REPL whose users can call their procedures as they
;; like. What is defined before it is exported like the library. Returns the items
;; from there on, or #f.
(define (hidden-part items) (member '(call (global hide-program)) items))

;; With the exact numbers (src/exact.scm), or without.
(define (expand-library exact?) (if exact? (add-exact-part (expand-core-library)) (expand-core-library)))
;; What the library defines, in order. The back end gives names to these first, so a procedure has the
;; same one in a module as in the library: a module can jump to it.
(define library-procedures '())
(define (expand-core-library)            ; in the REPL again and again, whatever has been typed
  ;; The sources may have been updated, and the compiler not built again: it need not understand them.
  (define (wasm-debug-file?) (and wasm? (wasm-debug-apart?)))          ; then lib/debugfile.scm is in place of lib/debughere.scm
  (define (debug-wanted-item? x) (and (pair? x) (eq? (car x) 'define) (eq? (cadr x) '%debug-wanted!)))
  (define (expand-part name)
    (try (lambda () (expand-file (string-append library-directory name) #t))
         (lambda (c)
           (write-string (string-append "note: this compiler does not understand Tower's own library, " library-directory
                                   "; if the sources are newer than build/, run make\n") stderr)
           (raise c))))
  (let ((items (as-library (lambda ()
                 (split-clauses
                  (append (if (wasm-debug-file?) (remove debug-wanted-item? (expand-part "all.scm")) (expand-part "all.scm"))
                          (if steps? (expand-part "explore.scm") '())
                          (expand-part "eval.scm")
                          (if js-target? '() (expand-part "low.scm"))
                          (if (target-is? 'collector 'library) (expand-part "collector.scm") '())
                          (if wasm? (expand-part "js.scm") '())
                          (cond (js-target? '())
                                (wasm? (if (or wasm-with-modules? wasm-side-module)
                                           (append (expand-part "modules.scm") (expand-part "modules-wasm.scm"))
                                           (expand-part "modules-none.scm")))
                                (else (append (expand-part "modules.scm") (expand-part "modules-native.scm"))))
                          (if (and wasm? (or wasm-cold-names wasm-files-list)) (expand-part "cold.scm") '())
                          (if (wasm-debug-file?) (expand-part "debugfile.scm") '())
                          (expand-part "wrappers.scm")
                          (fixed-wrappers)))))))
    (set! library-procedures (defined-names items))
    (set! library-values (make-table))   ; for check-uses, below
    (note-values! library-values items)
    items))

;; Forget what we know about the global variables of the previous program.
(define (reset-globals! library)
  (set! globals (make-table))
  (set! global-variables (make-table))
  (set! bound-globals (make-table))
  (for-each (lambda (n)                  ; two files with procedures of their own, but one name
              (if (table-has? bound-globals n) (error "the library defines this twice:" n))
              (table-set! bound-globals n #t))
            (defined-names library)))

;; (name . label) for those of the names whose value is a known procedure.
(define (static-procedures names)
  (map (lambda (n) (cons n n)) (filter (lambda (n) (global-procedure? (global-info n))) names)))

;; Expand a file of the program, noting the global variables it mentions for `check-uses'.
(define (expand-program-file path)
  (let ((before note-uses?))
    (set! global-uses '())
    (set! note-uses? #t)
    (let ((items (split-clauses (expand-file path #f))))
      (set! note-uses? before)
      items)))

(define library-values (make-table))     ; see `note-values!'
(define (note-values! values items)      ; global variable -> its value, or #f if it changes
  (for-each (lambda (i)
              (if (eq? (car i) 'define)
                  (table-set! values (cadr i) (if (table-has? values (cadr i)) #f (caddr i)))))
            items))

;; Warn about variables that nobody defines, and calls with a wrong number of arguments,
;; in the file just expanded: these are its items, before the names have been resolved.
;; Not if the library has not been expanded: the debugger reads the source of a module again.
(set! warn-of-declaration
  (lambda (d) (warn source-file "unknown declaration" d)))
(define strict? #f)                      ; --strict: such mistakes are errors
(define warned '())                      ; full names; one warning for each is enough
(define (check-uses items)
  (define values (make-table))
  (define own (make-table))              ; name or full name -> name
  (define (resolve name) (or (table-ref own name #f) (table-ref imports name #f) (exact-name name)))
  ;; In expansions of macros. An interface does not describe all variables of its module.
  (define (of-a-module? text) (any (lambda (u) (string-prefix? (string-append (symbol->string (unit-name u)) "#") text)) (used-units)))
  (define (known? name) (or (table-has? values name) (table-has? library-values name)))
  (define (assignments! x)               ; they do not define anything
    (if (and (pair? x) (eq? (car x) 'set-global!) (known? (resolve (cadr x)))) (table-set! values (resolve (cadr x)) #f))
    (for-each-core assignments! x))
  (define (warn-at use . l)
    (set! warnings? #t)
    (write-string (string-append (place (vector-ref use 2) (vector-ref use 3) (vector-ref use 4)) ": warning: "
                                 (string-append* l) "\n") stderr))
  (define (check-definition i)           ; is it the second one of this name?
    (let ((where (match (caddr i) (('lambda _ _ _ _ (position . _)) position) (_ #f))) (before (table-ref values (cadr i) #f)))
      (when before
        (set! warnings? #t)
        (write-string (string-append (if where (string-append where ": ") "") "warning: " (symbol->string (cadr i)) " is defined twice"
                                     (if (string? before) (string-append ", before at " before) "") "\n") stderr))
      (table-set! values (cadr i) (or where #t))))
  (define (check use)
    (let* ((written (table-ref own-variables (vector-ref use 0) (vector-ref use 0))) (nargs (vector-ref use 1)) (name (resolve written)) (text (symbol->string written)))
      (define (wrong! . l)
        (set! warned (cons (if (table-has? own written) (full-name name) name) warned))
        (apply warn-at use l))
      (cond ((or (warned? name) (table-ref library-variables written #f)))
            ((and (eq? nargs 'set!) (known? name))
             (if (and (not (table-has? own written)) (not (string-prefix? "%" text)) (lambda-form? (table-ref library-values name #f)))
                 (wrong! "set! of " text ", a procedure of the library, which may go on calling its own")))
            ((known? name)
             (match (table-ref values name (table-ref library-values name #f))
               (('lambda _ _ _ (? case-description body) _)
                (let ((clauses (clause-lists (case-description body))))
                  (if (and nargs (not (any (lambda (params) (fits? params (iota nargs))) clauses)))
                      (wrong! text " has no clause for " (number->string nargs) (if (= nargs 1) " argument" " arguments")))))
               (('lambda _ params rest? . _)
                (let ((n (- (length params) (if rest? 1 0))))
                  (if (and nargs (or (< nargs n) (and (not rest?) (> nargs n))))
                      (wrong! text " takes " (if rest? "at least " "") (number->string n)
                              (if (= n 1) " argument" " arguments") ", here it gets " (number->string nargs)))))
               (_ #f)))
            ((not (or (built-in? name) (of-a-module? text))) (wrong! "unbound variable: " text)))))
  (when (> (table-count library-values) 0)
    (for-each check-definition (filter (lambda (i) (eq? (car i) 'define)) items))
    (table-clear! values))
  (for-each (lambda (n) (table-set! own n n) (table-set! own (full-name n) n)) (defined-names items))
  (note-values! values items)
  (for-each (lambda (u) (note-values! values (unit-items u))) (used-units))
  (for-each (lambda (i) (assignments! (if (eq? (car i) 'define) (caddr i) i)))
            (append items (append-map unit-items (used-units))))
  (if (> (table-count library-values) 0) (for-each check (reverse global-uses)))
  (when (and strict? warnings?) (write-string "error: --strict: there are warnings\n" stderr) (exit 65)))

(define (warned? name)                   ; `tower run' may have renamed it: see run.scm
  (or (memq name warned) (memq (%without-prefix name) warned)))

(define (built-in? name) (or (primitive name) (assq name runtime-procedures) (eq? name 'apply)))

(define (compile-file path)              ; returns the IR
  (let* ((core (expand-core-library))
         (program (expand-main path))
         (program (if steps? (announce-variables program) program))
         (library (if (or (exact-program?) (exact-library-wanted? program)) (add-exact-part core) core))
         (hidden (hidden-part program))
         (public (if hidden (defined-names (list-head program (- (length program) (length hidden)))) '()))
         (program (if hidden (rename-globals program (defined-names hidden) "program:") program))
         (shared (shared-names (defined-names library) program))
         (library (rename-globals library shared "lib:"))
         (modules (rename-globals (append-map unit-items (used-units)) shared "lib:"))
         (program (library-resolved program shared)))
    (set! findable-names (append public (if hidden '() (defined-names program)) (defined-names modules) (defined-names library)))
    (stage 'core (append modules program) (lambda (program) (compile-items library (then-exit program) public)))))
;; The library's variables in expansions of its macros, if the program has others of the same names.
(define (library-resolved program shared)
  (let ((new (make-table)))
    (table-for-each (lambda (full name) (if (eq? (table-ref imports full #f) full) (table-set! new full (if (memq name shared) (symbol-append 'lib: name) name))))
                    library-variables)
    (replace-globals program new)))
(define (then-exit program) (append (js-preparing) program (js-lingering) (list '(call (global exit) '0))))

;; The library alone, for executables made of modules that are linked to it.
(define (compile-library exact?) (compile-library-items (expand-library exact?)))
(define (compile-library-items library)
  (note-library-symbols! library)
  (compile-items library '() (defined-names library)))

;; The main program of an executable refers to its own symbols, so its global variables, by address; but
;; if the library mentions a symbol, the one of the library is taken (see link_module in runtime/c/module.c).
;; Which are they? Those written in its source, names of primitives, and some that the compiler makes, as
;; a123 in patterns; generate-c makes sure of that when it compiles the library. A table if we need to
;; know, else #f.
(define library-symbols #f)
(define (note-library-symbols! items)
  (set! library-symbols (make-table))
  (let note ((x items))
    (cond ((pair? x) (note (car x)) (note (cdr x)))
          ((symbol? x) (table-set! library-symbols x #t))
          ((vector? x) (note (vector->list x))))))
(define (of-the-library? symbol)
  (let ((name (symbol-name symbol)))
    (or (table-has? library-symbols symbol) (built-in? symbol) (memq symbol '(%main self))
        (and (string-prefix? "a" name) (string->number (substring name 1 (string-length name)))))))

;; A variable of the library whose value is a pair or vector from its source, as the tables of Unicode are. In an executable
;; made with the compiled library it has that from the start, like a procedure, and is there only if somebody uses it.
(define (constant-item? i)
  (and library-symbols (eq? (car i) 'define) (global-fixed? (global-info (cadr i)))
       (match (caddr i) (('quote d) (or (pair? d) (vector? d))) (_ #f))))

(define called-by-compiler '(%trap %detached %joined))      ; there may be calls of these that the optimizer has not seen
(define (also-called) (if (and wasm? (or wasm-cold-names wasm-files-list)) (cons '%cold-wait called-by-compiler) called-by-compiler))  ; by the stubs

;; exported: names of globals to be kept, and found by name at run time.
(define (compile-items library program exported)
  (reset-globals! library)
  (set! library-here? #t) (set! all-here? (null? exported))
  (set! found-names (make-table))
  (let* ((all (append (host-setup) program))
         (tables? (and wasm? (or wasm-cold-names wasm-cold-record?) no-eval? (not wasm-with-modules?) (not wasm-side-module)))
         (deferred (and tables? (wasm-defer-tables library all (append (also-called) exported))))
         (library (if deferred (car deferred) library))
         (all (if deferred (cdr deferred) all))
         (items (optimize library all (append (also-called) exported) (optional-in program)))
         (exported (append exported (table-keys found-names)))
         (_ (set! executable? #t))
         (roots (append (also-called) exported)))
    (define (statics items)
      (if (null? exported)
          '()
          (append
           (map (lambda (p) (cons (car p) (car p)))
                (filter (lambda (p) (runtime-procedure? (car p))) runtime-procedures))
           (map (lambda (i) (cons (cadr i) (caddr i))) (filter constant-item? items))
           (static-procedures exported))))
    (stage 'optimized items
      (lambda (items)
        (stage 'lowered (lower-program (remove constant-item? items))
          (lambda (procs) (finished (statics items) (improve procs (if steps? #f items) roots)
                                   (if js-target? '() (target-answer 'runtime-calls)))))))))      ; for system.c
(define (finished statics procs low)     ; low: names of low-level procedures that must be there
  (stage 'ir (cons 'program (cons statics procs))
    (lambda (program) (append program (low-procedures-used (cddr program) low)))))

;; The IR of code to be linked to a system that has the library already, and maybe
;; modules, described by the items in `library' too. These procedures can still be
;; inlined in ours; after that they are global variables like any other.
(define assigned-elsewhere '())          ; variables that the program assigns, for which this is a module
(define (compile-module library program)
  (let ((items (optimize-module library program (optional-in program))))
    (set! executable? for-executable?)   ; the main program of one
    (stage 'optimized items
      (lambda (items)
        (let ((lowered (lower-module library items)))
          (if wasm-side-module (note-needs library lowered))
          lowered)))))

(define (optimize-module library program optional)
  (reset-globals! library)
  (set! library-here? #f) (set! all-here? #f)
  (set! executable? #f)
  ;; `tower run' sets these variables.
  (for-each (lambda (n) (set-global-sets! (global-info n) 1)) '(command-line r7:command-line))
  (for-each (lambda (n) (set-global-sets! (global-info n) 1)) assigned-elsewhere)
  (if shared-globals? (set-global-sets! (global-info '%uncaught) 1))   ; the program that is made of this, or loads it, does
  (if (loadable-module?)                     ; what the program has set up, it has: and of the literals only those that are still mentioned
      (without-unused-literals (cdr (optimize-parts (linkable library) program kept-names optional)))
      (if (pair? module-objects)
          (without-unused-literals (cdr (optimize-parts (linkable library) (append (host-setup) program) kept-names optional)))
          (cdr (optimize-parts (linkable library) (append (host-setup) program) kept-names optional)))))

;; What a module needs of the library, after all passes: they add calls of their own. Any mention of a name counts, which may be a few
;; more than are used.
(define (note-needs library lowered)
  (define of-the-library (make-table))
  (define seen (make-table))
  (for-each (lambda (name) (table-set! of-the-library name #t)) (defined-names library))
  (let visit ((x lowered))
    (cond ((symbol? x)
           (if (and (table-ref of-the-library x #f) (not (table-has? seen x)))
               (begin (table-set! seen x #t)
                      (if (and wasm-module-kept (not (table-ref wasm-module-kept x #f)))
                          (begin (write-string (string-append "error: the program that this is a module for was made with --keep, and its list lacks "
                                                              (symbol->string x) "\n") stderr)
                                 (exit 65)))
                      (set! wasm-module-needs (cons x wasm-module-needs)))))
          ((and (pair? x) (not (eq? (car x) 'quote))) (visit (car x)) (visit (cdr x))))))

;; A module's compiler reads the library and may inline from it, and so has the literals of the whole library too. Those that no
;; code mentions any more, after inlining, are dropped.
(define (without-unused-literals items)
  (define (literal? i) (and (eq? (car i) 'define) (string-prefix? "literal:" (symbol->string (cadr i)))))
  (define values (make-table))
  (define used (make-table))
  (define (visit x)
    (when (pair? x)
      (if (and (eq? (car x) 'global) (table-ref values (cadr x) #f) (not (table-has? used (cadr x))))
          (begin (table-set! used (cadr x) #t) (visit (table-ref values (cadr x) #f))))
      (for-each-core visit x)))
  (for-each (lambda (i) (if (literal? i) (table-set! values (cadr i) (caddr i)))) items)
  (for-each (lambda (i) (if (not (literal? i)) (visit (if (eq? (car i) 'define) (caddr i) i)))) items)
  (filter (lambda (i) (or (not (literal? i)) (table-has? used (cadr i)))) items))

(define (check-calls x source)           ; of procedures that are not ours; `lower-call' looks at the others
  (match x
    (('call ('global name) . args)
     (when (and (table-ref bound-globals name #f) (global-procedure? (global-info name))))
     (if (not (takes? (global-value (global-info name)) args)) (warn-arguments name source)))
    (_ #f))
  (let ((source (if (lambda-form? x) (list-ref x 5) source))) (for-each-core (lambda (x) (check-calls x source)) x)))

;; Calls of the library's procedures go straight to them, unless this code assigns the variable, or in
;; the debugger and the REPL, whose users may want to trace them. (Not so those of other modules, which can
;; be loaded again: there we look at the variable.)
(define (lower-module library items)
  (define roots (names-of-others library items))
  (note-library-types! library)
  (for-each (lambda (i) (check-calls i #f)) items)
  (if wasm-side-module                       ; what the program has and nobody here assigns is called as in one file
      (for-each (lambda (name) (let ((g (global-info name))) (if (and (global-procedure? g) (= (global-sets g) 0)
                                                                     (eqv? (length (caddr (global-value g))) (table-ref wasm-base-entries name #f)))
                                                                (set-global-linked?! g #t))))
                (defined-names library)))
  (if (not (or open-calls? interactive?))
      (for-each (lambda (n) (let ((g (global-info n))) (if (global-procedure? g) (set-global-linked?! g #t)))) library-procedures))
  ;; Except for %trap, which every target provides: `lower-call' knows that it does not return.
  (for-each (lambda (n) (if (not (eq? n '%trap)) (set-global-defs! (global-info n) 0))) (defined-names library))
  (stage 'lowered (lower-program items)
    (lambda (procs)
      (let ((procs (improve-module procs (and roots items) (or roots '()))))
        (define (there? s) (any (lambda (p) (eq? (cadr p) (cdr s))) procs))
        (finished (filter there? (static-procedures (defined-names items))) procs '())))))

;; Which procedures and variables may others use, code that we do not see? For src/places.scm. #f: in the REPL and the debugger, now or later (tower record), anything
;; may happen. All, if this is a module, or if modules are linked to this program; or if the program, or what it uses of
;; the library, looks up variables by names that it computes, as `eval' does. Else none, and all calls are here.
(define keep-all? #f)                    ; as if others might call all that is here: tower cfg --all
(define recorded? #f)                    ; will the debugger replay this run, and ask for anything by name?
(define (names-of-others library items)
  (define values (make-table))
  (define seen (make-table))
  (define (by-name? x)                   ; does x, or what it mentions?
    (core-any? (lambda (x)
                 (and (pair? x)
                      (case (car x)
                        ((global) (named? (cadr x)))
                        ((prim) (and (memq (cadr x) '(symbol-value set-symbol-value!)) (not (constant? (caddr x)))))
                        (else #f))))
               x))
  (define (named? name)
    (and (not (table-has? seen name))
         (begin (table-set! seen name #t) (any by-name? (table-ref values name '())))))
  (define (value i) (if (eq? (car i) 'define) (caddr i) i))
  (cond ((or open-calls? interactive? steps? recorded?) #f)
        ((or this-unit keep-all? (pair? kept-names) (pair? (used-units))
             (begin
               (for-each (lambda (i) (if (eq? (car i) 'define) (table-set! values (cadr i) (cons (caddr i) (table-ref values (cadr i) '()))))) library)
               (any (lambda (i) (by-name? (value i))) items)))
         (defined-names items))
        (else '())))
