;; Compiling R7RS programs: src/r7rs.scm in front of the passes of src/compile.scm.

;; Constants that contain strings or cycles, or the same object twice, cannot be
;; static data. They become global variables, set when the program starts.
(define literal-items '())
(define literal-count 0)
(define literal-prefix "literal:")       ; a module's are its own: see compile-r7rs-module

;; WebAssembly: there are thousands of strings and keywords in a large program, and a variable and a call for each would be some 150 bytes. So
;; all of a kind are in one vector, static data with their bytes until one loop has made them (lib/r7rs/data.scm); a use takes it from there.
;; kind: #(name maker count bytes-the-last-first values-while-we-expand places-or-#f). Equal keywords are one object anyway, so one entry.
(define (%literal-table name maker shared?) (vector name maker 0 '() (make-vector 64 #f) (and shared? (make-table))))
(define literal-texts (%literal-table "texts" '%literal-texts! #f))
(define literal-keywords (%literal-table "keywords" '%literal-keywords! #t))
(define (%literal-table-name table) (string->symbol (string-append literal-prefix (vector-ref table 0))))
(define (%literal-in-table table x bytes)
  (list 'prim 'vector-ref (list 'global (%literal-table-name table))
        (list 'quote (or (and (vector-ref table 5) (table-ref (vector-ref table 5) bytes #f))
                         (%literal-add! table x bytes)))))
(define (%literal-add! table x bytes)
  (let ((k (vector-ref table 2)) (values (vector-ref table 4)))
    (if (= k (vector-length values))
        (let ((more (make-vector (* 2 k) #f)))
          (do ((i 0 (+ i 1))) ((= i k)) (vector-set! more i (vector-ref values i)))
          (vector-set! table 4 more)))
    (vector-set! (vector-ref table 4) k x)
    (vector-set! table 2 (+ k 1))
    (vector-set! table 3 (cons bytes (vector-ref table 3)))
    (if (vector-ref table 5) (table-set! (vector-ref table 5) bytes k))
    (set-symbol-value! (%literal-table-name table) (vector-ref table 4))
    k))
(define (%literal-table-items table)
  (if (= (vector-ref table 2) 0) '()
      (list (list 'define (%literal-table-name table)
                  (list 'call (list 'global (vector-ref table 1)) (list 'quote (list->vector (reverse (vector-ref table 3)))))))))

;; A program for WebAssembly, though not a module for one, has its strings and keywords in static data, records as lib/r7rs/strings.scm and
;; data.scm have them: nothing is done at start. Their types are static, too, so that they can say what they are. What is shared: one record for
;; each keyword, as equal ones are one object; in R7RS one for equal strings, which then cannot be changed, as symbol->string's cannot; in
;; Gambit's mode one for each literal, which can be changed, as there.
(define static-literals? #t)             ; #f: a module, whose strings are made when it is loaded
(define static-keywords '())             ; all of the program's: string->keyword has to know them
(define keywords-noted (make-identities))
(define static-words #f)                 ; #(image records-by-identity strings-by-bytes types)

(define-record static-type name fields)  ; stands for the type record that define-record would make

(define (%note-keyword! x)
  (if (not (identity-ref keywords-noted x #f))
      (begin (identity-set! keywords-noted x #t) (set! static-keywords (cons x static-keywords)))))

(define (%static-constant img a x)
  (if (not (and static-words (eq? (vector-ref static-words 0) img)))
      (set! static-words (vector img (make-identities) (make-table) (make-table))))
  (%static-constant-of img a x))
(define (%static-constant-of img a x)
  (define records (vector-ref static-words 1))
  (define strings (vector-ref static-words 2))
  (define types (vector-ref static-words 3))
  (define (once table ref set key make)
    (or (ref table key #f) (let ((w (make))) (set table key w) w)))
  (define (type name fields)
    (once types table-ref table-set! name
          (lambda () (image-object! a 3 (list false-word (image-constant! img a name) (image-constant! img a fields))))))
  (define (chars-word chars constant?)
    (cond ((vector? chars) (image-object! a 2 (map (lambda (c) (image-constant! img a c)) (vector->list chars))))
          (constant? (image-string! img chars))
          (else (image-new-string! img chars))))
  (define (text x constant?)
    (let* ((chars (chars-word (text-chars x) constant?))
           (record (image-object! a 3 (cons (type 'text '(chars)) (cons chars (if constant? (list true-word) '()))))))
      (if (and (not (vector? (text-chars x))) (eq? a (image-data img)) (eq? (cadddr chars) a))
          (set! image-texts (cons (cons record chars) image-texts)))
      record))
  (cond ((static-type? x) (type (static-type-name x) (static-type-fields x)))
        ((%keyword? x)
         (once records identity-ref identity-set! x
               (lambda () (image-object! a 3 (list (type '%keyword '(text)) (text (%keyword-text x) #t))))))
        ((text? x)
         (if gambit-program?
             (once records identity-ref identity-set! x (lambda () (text x #f)))
             (once strings table-ref table-set! (text->utf8 x) (lambda () (text x #t)))))
        (else (error "cannot put this in static data" x))))
(set! image-other-constant %static-constant)
(set! source-unit (lambda (source) (identity-ref gambit-unit-of source #f)))

;; The definitions of the two types, in the library: the static ones.
(define (%with-static-types library)
  (if (not (and wasm? static-literals?)) library
      (map (lambda (x)
             (cond ((and (pair? x) (eq? (car x) 'define) (eq? (cadr x) '%type:text))
                    (list 'define (cadr x) (list 'quote (make-static-type 'text '(chars)))))
                   ((and (pair? x) (eq? (car x) 'define) (eq? (cadr x) '%type:%keyword))
                    (list 'define (cadr x) (list 'quote (make-static-type '%keyword '(text)))))
                   (else x)))
           library)))
;; %static-keywords of lib/r7rs/data.scm: all that are in static data.
(define (%static-keyword-items)
  (if (null? static-keywords) '()      ; first in the program: what is not a definition is dropped among the literals
      (list (list 'call (list 'global '%set-static-keywords!) (list 'quote (list->vector (reverse static-keywords)))))))

(set! literal
  (lambda (x)
    (cond
      ((and (not (circular? x)) (not (and %labels-read? (%find-labels x #t -1))) (static? x)) ; 2.4: what #0# stands for is the same object
        (list 'quote x))
      ((and gambit-program? (%gambit-holds-box? x)) (%gambit-late-literal x))
      ((and wasm? (text? x)) (%literal-in-table literal-texts x (text->utf8 x)))
      ((and wasm? (%keyword? x)) (%literal-in-table literal-keywords x (text->utf8 (%keyword-text x))))
      (else
        (let ((name (string->symbol (string-append literal-prefix (number->string literal-count)))))
          (set! literal-count (+ literal-count 1))
          (note-symbol! name)
          (set-symbol-value! name x)     ; for libraries that run while we expand
          (set! literal-items (cons (list 'define name (literal-code x)) literal-items))
          (list 'global name))))))

;; A box of a program for Gambit, which the reader has as (|#&| x): the (gambit) library makes it, so its constant is made where it is
;; first used, not when the program starts, before the library's definitions.
(define (%gambit-late-literal x)
  (let ((name (string->symbol (string-append literal-prefix (number->string literal-count)))))
    (set! literal-count (+ literal-count 1))
    (set-symbol-value! name x)
    (set! literal-items (cons (list 'define name ''#f) literal-items))
    (list 'if (list 'global name) (list 'global name)
          (list 'begin (list 'set-global! name (literal-code x)) (list 'global name)))))
(define (%gambit-box-datum? x)
  (and gambit-program? (pair? x) (eq? (car x) '|#&|) (pair? (cdr x)) (null? (cddr x)) (%gambit-box-maker)))
(define (%gambit-box-maker)             ; the global of `box', or #f without the library
  (let ((e (assq 'box (table-ref library-exports '(gambit) '()))))
    (and e (pair? (cdr e)) (eq? (cadr e) 'global) (cddr e))))
(define (%gambit-holds-box? x)
  (let ((seen (make-identities)))
    (let search ((x x))
      (and (or (pair? x) (vector? x))
           (not (identity-ref seen x #f))
           (begin (identity-set! seen x #t)
                  (cond ((%gambit-box-datum? x) #t)
                        ((pair? x) (or (search (car x)) (search (cdr x))))
                        (else (any search (vector->list x)))))))))

(define (static? x)
  (cond ((%gambit-box-datum? x) (static? (cadr x)) #f)      ; what is in it may need complex numbers
        ((pair? x) (and (static? (car x)) (static? (cdr x))))
        ((vector? x) (every static? (vector->list x)))
        ((%complex? x) (set! complex-numbers 'used) (if (%flcomplex? x) (set! makes-complex? #t)) (%flcomplex? x))
        ((and wasm? static-literals? (%keyword? x)) (%note-keyword! x) #t)
        ((and wasm? static-literals? (text? x)) #t)
        (else (not (or (record? x) (f64vector? x))))))

(define makes-complex? #f)               ; is there a complex number without a call of our library?

;; Code that makes the constant x when the program starts: what is in it that only a running program can make -- strings, keywords,
;; circles -- so that no reader is needed. A string or keyword alone is a call; anything else is made by %build-literal, lib/r7rs/data.scm,
;; which gets the constant as a list of steps. What the core can write as it is stays static data.
(define (literal-code x)
  (cond ((not (or wasm? gambit-program?)) (literal-code-read x))     ; for C as it was: a reader costs little there
        ((text? x) (text-code x))
        ((not (eq? x (strip x))) ''#f)   ; syntax: only used while we expand
        ((%keyword? x) (list 'call '(global %literal-keyword) (list 'quote (text->utf8 (%keyword-text x)))))
        (else (built-literal x))))
(define (text-code x) (list 'call '(global %literal-text) (list 'quote (text->utf8 x))))
(define (literal-code-read x)
  (cond ((text? x) (list 'call '(global utf8->text) (list 'quote (text->utf8 x))))
        ((not (eq? x (strip x))) ''#f)
        (else
         (let ((port (open-output-string)))
           (%print-datum x port #t (%find-labels x #t -1))
           (list 'call '(global %read-literal) (list 'quote (get-output-string port)))))))

(define (built-literal x)
  (define labels (%find-labels x #t -1))  ; the pairs and vectors that are there twice, or in a circle
  (define (labelled? x) (and labels (not (memq (identity-ref labels x 'done) '(open done)))))
  (define steps '())                      ; the last one first
  (define (step! . l) (set! steps (append (reverse l) steps)))
  (define constructors '())               ; names, in the order of their numbers
  (define (constructor name)
    (let ((known (memq name constructors)))
      (if known (- (length known) 1)
          (begin (set! constructors (cons name constructors)) (- (length constructors) 1)))))
  (define made 0)
  (define (plain? x)                      ; can it be static data, as it is?
    (and (not (labelled? x))
         (cond ((%gambit-box-datum? x) #f)
               ((pair? x) (and (plain? (car x)) (plain? (cdr x))))
               ((vector? x) (every plain? (vector->list x)))
               (else (static? x)))))
  (define (text! t) (step! 0 (text->utf8 t) 1 (constructor 'utf8->text)))
  (define (walk x)
    (cond ((and (labelled? x) (fixnum? (identity-ref labels x #f))) (step! 7 (identity-ref labels x #f)))
          ((labelled? x)
           (let ((k made))
             (set! made (+ made 1))
             (identity-set! labels x k)
             (cond ((pair? x) (step! 5 k 0 2) (walk (car x)) (walk (cdr x)) (step! 6 2))
                   (else (step! 5 k 1 (vector-length x)) (vector-for-each walk x) (step! 6 (vector-length x))))))
          ((plain? x) (step! 0 x))
          ((text? x) (text! x))
          ((%keyword? x) (text! (%keyword-text x)) (step! 1 (constructor '%string->keyword)))
          ((%gambit-box-datum? x) (walk (cadr x)) (step! 1 (constructor (%gambit-box-maker))))
          ((pair? x) (walk (car x)) (walk (cdr x)) (step! 2))
          ((vector? x) (vector-for-each walk x) (step! 3 (vector-length x)))
          ((%complex? x) (walk (r7:real-part x)) (walk (r7:imag-part x)) (step! 4 (constructor 'r7:make-rectangular)))
          ((f64vector? x) (step! 0 (%f64vector->list x) 1 (constructor '%list->f64vector)))
          ((%number-vector? x) (walk (%number-vector-kind x)) (walk (%number-vector-elements x)) (step! 4 (constructor 'make-%number-vector)))
          (else (error "cannot put this in a program:" x))))
  (walk x)
  (cons 'call (cons '(global %build-literal)
                    (cons (list 'quote (list->vector (reverse steps)))
                          (map (lambda (name) (list 'global name)) (reverse constructors))))))

(set! installed-libraries (lambda () library-directory))
;; The library (gambit), with which --gambit programs are compiled, is in a directory of its own, lib/gambit/, where only they look, last of all.
;; Positions call its files by their names alone, as those of a copy next to the program: it is not left out of what `specialize' and the
;; debugger look into, as lib/ is. To include a file from another, we need to know where the first one really is. Here and not in r7rs.scm,
;; which is a part of each program that evaluates.
(define (%gambit-directory) (string-append library-directory "gambit/"))
(define %gambit-real-paths (make-identities))     ; the name that positions have -> the path of the file
(set! library-path
      (let ((elsewhere library-path))
        (lambda (name)
          (or (elsewhere name)
              (and gambit-program? (= (length name) 1) (symbol? (car name))
                   (let ((path (string-append (%gambit-directory) (symbol-name (car name)) ".sld")))
                     (and (there? path) path)))))))
(set! shown-path
      (let ((elsewhere shown-path))
        (lambda (path)
          (let ((directory (%gambit-directory)))
            (if (string-prefix? directory path)
                (let ((shown (substring path (string-length directory) (string-length path))))
                  (identity-set! %gambit-real-paths shown path)
                  shown)
                (elsewhere path))))))
;; An include from the library is relative to where it really is. A --gambit program can also include a part of it that is not
;; next to the program: gambit-modules.scm, which tests/gerbil/modules.py asks for.
(set! source-path
      (let ((from source-path))
        (lambda (path place)
          (let ((found (from path (and place (cons (identity-ref %gambit-real-paths (car place) (car place)) (cdr place))))))
            (if (and gambit-program? (string-prefix? "gambit-" path) (not (there? found)))
                (let ((ours (string-append (%gambit-directory) path)))
                  (if (there? ours) ours found))
                found)))))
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
  ;; Modules load what they need of the base's library by name: its types must be variables there.
  (if (and wasm? wasm-with-modules?)
      (begin (set! static-literals? #f)
             (write-string "note: literals are made at the start, because the program loads modules\n" stderr)))
  (cond (native-module? (compile-r7rs-native-module path))
        (wasm-side-module (compile-r7rs-module path))
        (wasm-with-modules? (compile-r7rs-base path))
        (else
         (expand-r7rs-file path #t
           (lambda (library literals program exported)
             ;; Literals come with the library: they are there before the program starts.
             (stage 'core program
               (lambda (program)
                 (compile-items (append library literals)
                                (then-exit (set-uncaught (if steps? (announce-variables (map announce-accesses program)) program)))
                                exported))))))))

(define (library-hash name)             ; of a define-library of the program, as src/r7rs.scm keeps it
  (content-hash (with-output-to-string (lambda () (write (strip (cddr (table-ref library-forms name #f))))))))

;; A program that side modules can be loaded into (docs/SIDE-MODULES.md): all of the library stays, and all variables can be
;; found by name. What it assigns after its definition, a module may not take for a constant.
(define (compile-r7rs-base path)
  (set! keep-all? #t)
  (expand-r7rs-file path #t
    (lambda (library literals program exported)
      (stage 'core program
        (lambda (program)
      (let ((items (set-uncaught program)) (names (make-table)))
        (define (note-assignments! x)
          (if (and (pair? x) (eq? (car x) 'set-global!)) (table-set! names (cadr x) #t))
          (for-each-core note-assignments! x))
        ;; With --keep, what is kept of the libraries is what the program uses and the list, which is what its modules need.
        (set! optional-names (if (null? names-to-keep) '() (defined-names module-theirs)))
        (for-each (lambda (i) (note-assignments! (if (eq? (car i) 'define) (caddr i) i))) (append library items))
        (set! wasm-program-assigned (table-keys names))
        (set! wasm-program-own-names (filter global-name? (defined-names items)))
        (set! wasm-library-entries (remove (lambda (name) (table-ref names name #f)) (delete-duplicates (append (defined-names library) (defined-names module-theirs)))))
        (set! wasm-program-libraries (map (lambda (name) (cons name (library-hash name))) (table-keys library-forms)))
        (compile-items (append library literals) (then-exit items)
                       (delete-duplicates
                        (if (null? names-to-keep)
                            (append (defined-names library) (defined-names items) exported)
                            (let ((theirs (defined-names module-theirs)))
                              (append names-to-keep (remove (lambda (name) (memq name theirs)) (defined-names items)) exported)))))))))))

;; A module for such a program. The library, and the libraries that the program contains, are its: we only need to know them.
(define (compile-r7rs-module path)
  (set! wasm-module-interface (wasm-read-interface wasm-side-module))
  (for-each (lambda (e) (table-set! wasm-base-entries (string->symbol (car e)) (cdr e))) (list-ref wasm-module-interface 4))
  (if (list-ref wasm-module-interface 5)
      (begin (set! wasm-module-kept (make-table))
             (for-each (lambda (name) (table-set! wasm-module-kept (string->symbol name) #t)) (list-ref wasm-module-interface 5))))
  (set! warn-unbound (lambda (symbol where) (void)))      ; what is not ours is the program's, or another module's
  (set! program-own-meanings (cadddr wasm-module-interface))
  (set! module-mark (string-append (number->string (content-hash (read-file path))) "."))
  (set! static-literals? #f)
  (set! literal-prefix (string-append "literal:" module-mark))
  (expand-r7rs-file path #f
    (lambda (library literals program exported)
      ;; Procedures of a library may be inlined here: so the program must have the same one.
      (for-each (lambda (name)
                  (let ((theirs (assoc name (caddr wasm-module-interface))))
                    (if (not (and theirs (= (cdr theirs) (library-hash name))))
                        (begin (write-string "error: the program that this is a module for does not contain the same library " stderr)
                               (write name stderr) (newline stderr) (exit 65)))))
                (table-keys library-forms))
      ;; A module's definitions are variables for all, as with `load'. A full name of Gerbil's, with a #, says whose it is; another one that the
      ;; program has too would take its variable.
      (for-each (lambda (name)
                  (if (and (global-name? name) (memq name (cadddr wasm-module-interface)))
                      (begin (write-string (string-append "error: " path ": the program defines " (symbol->string (%without-prefix name))
                                                          " too: the module would take its variable\n") stderr)
                             (exit 65))))
                (defined-names module-items))
      (set! optional-names '()) (set! kept-names '()) (set! keep-all? #t)
      (set! assigned-elsewhere (cadr wasm-module-interface))
      (set! library-procedures '())     ; we do not link to them: they are variables of another module
      (compile-module (append library (without-definitions (defined-again module-theirs) module-theirs)) (append literals module-items)))))
;; A module for a C program built --with-modules. It is compiled against Tower's library alone, so that it fits every such program: the names of the
;; program are plain variables, found when it is loaded. What it imports, the program must have; only the module's own definitions are compiled.
(define (compile-r7rs-native-module path)
  (set! warn-unbound (lambda (symbol where) (void)))      ; what is not ours is the program's, or another module's
  (set! module-mark (case object-part ((gambit) "g.") ((eval) "e.") (else (string-append (number->string (content-hash (read-file path))) "."))))
  (set! object-name (string->symbol (string-append "object." module-mark)))
  (set! literal-prefix (string-append "literal:" module-mark))
  (set! one-namespace? #t)
  (expand-r7rs-file path #f
    (lambda (library literals program exported)
      (set! optional-names '()) (set! keep-all? #t) (set! shared-globals? #t)
      ;; (gambit)'s calls of its own are its own, as in Gambit's library, which is compiled with (declare (block))
      (if (eq? object-part 'gambit) (set! block-declared? #t))
      (if (not object-part) (set! assigned-elsewhere (redefinable module-theirs)))
      (let* ((theirs (if object-part '() module-theirs))         ; described here; in the object of a part, ours
             (items (case object-part
                      ((gambit) (append (list '(set-global! %uncaught (global r7:uncaught))) module-theirs (if no-eval? '() (list module-note))))
                      ((eval) (r7rs-library-file (if no-eval? "no-eval.scm" "eval.scm") 'in-program))
                      (else module-items)))
             (literals (if (eq? object-part 'eval) (reverse literal-items) literals)))
        (set! kept-names (defined-names items))
        ;; As written, before anything is inlined
        (note-facts (library-mentions (append library theirs) items #f) (defined-names items))
        (compile-module (append library (without-definitions (defined-again theirs) theirs)) (append literals items))))))
;; What the loader compares (runtime/c/module.c), one fact to a line. v name: a variable of the library; the program says which it assigns, the module
;; which it uses, so maybe directly or inlined: the two must not meet. l name hash: a library; the module's must be the program's. d name: what the
;; program or module defines, but names with a #; they must not meet.
(define (note-facts variables defines)
  (define (lines kind names) (map (lambda (n) (string-append kind " " (symbol->string n) "\n")) names))
  (set! native-note
        (string-append* (cons (string-append (if native-object? (string-append "tower-object\nm " (symbol->string object-name) "\n") "")
                                             "tower-abi:" (or native-abi "") "\n")
                              (append (lines "v" variables)
                                      ;; all it defines: the program that it is linked with must mean the same by these names
                                      (if (eq? object-part 'gambit) (lines "a" defines) '())
                                      (map (lambda (name) (string-append "l " (with-output-to-string (lambda () (write name))) " " (number->string (library-hash name)) "\n"))
                                           (table-keys library-forms))
                                      (lines "d" (filter global-name? defines)))))))
;; What `tower -s' checks of the objects that it links: as module.c does for a module that is loaded, and as early.
(define (check-objects notes library program)
  (define names (make-table))              ; defined by an object or the program -> which
  (define elsewhere (make-table))
  (define assigned (map symbol->string (library-mentions (append library module-theirs) program #t)))
  (define (define! name where)
    (let ((other (table-ref names name #f)))
      (if (and other (not (equal? other where))) (error (string-append other " and " where " both define:") name))
      (table-set! names name where)))
  (for-each (lambda (note path)
              (let ((abi (map (lambda (l) (car l)) (filter (lambda (l) (string-prefix? "tower-abi:" (car l))) note))))
                (if (not (equal? abi (list (string-append "tower-abi:" (or native-abi "")))))
                    (error "compiled by another Tower, C compiler or collector than this program:" path)))
              ;; not so the (gambit) object: what it defines is its own, as said above
              (if (not (member "object.g." (of-kind "m" note)))
                  (for-each (lambda (name)
                              (if (member name assigned) (error (string-append path " may have in its code the value of a variable that the program assigns:") name)))
                            (of-kind "v" note)))
              (for-each (lambda (l)
                          (if (not (member (cadr l) external-libraries))
                              (error (string-append path " imports a library that the (gambit) object does not have:") (cadr l))))
                        (filter (lambda (l) (string=? (car l) "l")) note))
              (for-each (lambda (name) (define! name path)) (of-kind "d" note))
              (for-each (lambda (name) (table-set! elsewhere name #t)) (of-kind "a" note)))
            notes module-objects)
  (for-each (lambda (name) (define! (symbol->string name) "the program"))
            (filter global-name? (defined-names (remove (lambda (i) (memq i theirs-elsewhere)) program))))
  (for-each (lambda (name)
              (if (not (table-ref elsewhere (symbol->string name) #f))
                  (error "the (gambit) object does not have what this program means by:" name)))
            (defined-names theirs-elsewhere)))

;; Of (gambit), what another file may define again: no value of it is in the code of a module, and calls look at the variable. Not so what
;; Gambit's compiler knows as primitives, in a file that declares that it may: (standard-bindings) for the names without ##, (extended-bindings)
;; for those with. That stays inline, as there. In a file without them another file's definition is the one that is called.
(define (redefinable items)
  (define (under declaration prefixes)
    (if (memq declaration declared-bindings) prefixes '()))
  (define inline
    (append (under 'standard-bindings '("(gambit)fx" "(gambit)fl" "(gambit)n:fx"))      ; n: gambit.sld renames those of any number of arguments
            (under 'extended-bindings '("(gambit)##fx" "(gambit)##fl" "(gambit)n:##fx" "(gambit)n:##fl"
                                        "(gambit)##car" "(gambit)##cdr" "(gambit)##cadr" "(gambit)##cddr" "(gambit)##cons" "(gambit)##char"
                                        "(gambit)##set-c" "(gambit)##vector" "(gambit)##u8vector" "(gambit)##f64vector" "(gambit)##structure"
                                        "(gambit)##unchecked" "(gambit)##direct" "(gambit)##mutable?"))))
  (define (primitive? name) (any (lambda (p) (string-prefix? p name)) inline))
  (filter (lambda (n) (let ((s (symbol->string n))) (and (string-prefix? "(gambit)" s) (not (primitive? s))))) (delete-duplicates (defined-names items))))

;; What an object says, a line each, as lists (kind word ...); see note-facts.
(define (object-note path)
  (let* ((bytes (read-file path)) (start (string-search bytes "tower-object\n")))
    (if (not start) (error "this is not an object of tower --loadable-module:" path))
    (let loop ((i start) (lines '()))
      (let line ((j i))
        (cond ((= (char->integer (string-ref bytes j)) 0) (reverse lines))
              ((char=? (string-ref bytes j) #\newline)
               (loop (+ j 1) (cons (note-words (substring bytes i j)) lines)))
              (else (line (+ j 1))))))))
(define (note-words line)                 ; "l (srfi 1) 123": ("l" "(srfi 1)" "123"); else kind and the rest
  (let ((space (string-index line #\space)))
    (cond ((not space) (list line))
          ((string-prefix? "l " line)
           (let back ((k (- (string-length line) 1)))
             (if (char=? (string-ref line k) #\space) (list "l" (substring line 2 k) (substring line (+ k 1) (string-length line)))
                 (back (- k 1)))))
          (else (list (substring line 0 space) (substring line (+ space 1) (string-length line)))))))
(define (of-kind kind note) (map cadr (filter (lambda (l) (string=? (car l) kind)) note)))

;; The variables of the library that the program assigns (assigned-only?); or those of which a module may have the value in its code: what it
;; mentions, and what the definitions of those mention, which may have been inlined; but not what its own compiler saw assigned, here or in
;; `optimize-module'.
(define (library-mentions library items assigned-only?)
  (define definitions (make-table))       ; of the library, by name
  (define assigned (make-table))
  (define seen (make-table))
  (define (assignments! x)
    (when (and (pair? x) (not (eq? (car x) 'quote)))
      (if (eq? (car x) 'set-global!) (table-set! assigned (cadr x) #t))
      (assignments! (car x))
      (assignments! (cdr x))))
  (define (note! name)
    (if (and (table-has? definitions name) (not (table-has? seen name)))
        (begin (table-set! seen name #t) (visit (table-ref definitions name #f)))))
  (define (visit x)
    (cond ((symbol? x) (note! x))
          ((and (pair? x) (not (eq? (car x) 'quote))) (visit (car x)) (visit (cdr x)))))
  (define (value item) (if (eq? (car item) 'define) (caddr item) item))
  (for-each (lambda (i) (if (eq? (car i) 'define) (table-set! definitions (cadr i) (caddr i)))) library)
  (cond (assigned-only?
         (for-each (lambda (i) (assignments! (value i))) items)
         (filter (lambda (name) (table-has? definitions name)) (table-keys assigned)))
        (else
         (for-each (lambda (i) (assignments! (value i))) library)
         (table-set! assigned '%uncaught #t)
         (for-each (lambda (i) (visit (value i))) items)
         ;; nor what is of (gambit): as in Gambit, code that is compiled keeps what it has of a primitive, and calls the others by their variables
         (filter (lambda (name) (not (or (table-has? assigned name) (string-prefix? "(gambit)" (symbol->string name))))) (table-keys seen)))))
;; A record type and its constructor may have one name, and what is defined twice is nothing to inline: it is left to the variable.
(define (defined-again items)
  (let ((once (make-table)))
    (filter (lambda (name) (or (table-ref once name #f) (begin (table-set! once name #t) #f))) (defined-names items))))
(define (global-name? name)             ; of the program or a module, and not one that is namespaced
  (let ((s (symbol-name name))) (not (or (string-index s #\#) (string-prefix? "literal:" s)))))
(define module-note #f)
(define module-theirs '())               ; of the last expansion: what its libraries define, and its own items
(define external-libraries '())           ; names, written, of the libraries that an object of the program has
(define external-eval? #f)                ; and `eval' is in an object too: the program still tells it what it consists of
(define theirs-elsewhere '())             ; what those libraries define: known here, compiled there
(define (items-of names)                  ; the code of these libraries, as far as this program links it
  (append-map (lambda (name) (let ((l (table-ref libraries name #f))) (if l (library-code l) '()))) names))
(define module-items '())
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
  (set! hosted? #t)
  (expand-r7rs-file path #f
    (lambda (library literals program exported)
      (compile-module library (then-exit (append literals program))))))

;; (tower compiler), (tower ast) and (tower ir) are procedures of this process.
(define hosted? #f)                      ; will what we compile run in it? See also src/r7rs-specialize.scm

;; The same for `tower -s', where the library does not contain our front end.
(define (compile-r7rs-separate path)
  (define notes (map object-note module-objects))
  (if (pair? module-objects)
      (begin
        (set! external-libraries (append-map (lambda (note) (of-kind "l" note)) (filter (lambda (note) (member "object.g." (of-kind "m" note))) notes)))
        (set! external-eval? (not no-eval?))
        (set! shared-globals? #t)
        (set! object-names (map (lambda (note) (string->symbol (car (of-kind "m" note)))) notes))))
  (set! one-namespace? (or (pair? module-objects) (and wasm-with-modules? (not wasm?))))
  (expand-r7rs-file path #t
    (lambda (library literals program exported)
      (note-library-symbols! library)
      (if (pair? module-objects) (check-objects notes library program))
      (if one-namespace? (set! assigned-elsewhere (redefinable module-theirs)))
      ;; A program that modules are loaded into has all of its libraries, and every variable can be found by name.
      (if wasm-with-modules?
          (begin (set! keep-all? #t) (set! shared-globals? (not wasm?)) (set! optional-names '()) (set! kept-names (delete-duplicates (defined-names (append module-theirs program))))))
      (stage 'core (append literals program)
        (lambda (program)
          (if wasm-with-modules?
              (note-facts (library-mentions (append library module-theirs) (append library program) #t) (defined-names (append module-theirs program))))
          (compile-module (append library (without-definitions (defined-again theirs-elsewhere) theirs-elsewhere)) (then-exit (if (pair? module-objects) program (set-uncaught program)))))))))
;; tower --extension: code that a running program loads. The libraries which it imports are in that program already, with all their state: for us they are what the
;; standard library is, something to check calls and to inline. And a name that is not defined here is a variable of the program, as for `eval'.
(define extension? #f)
(define (compile-r7rs-extension path)
  (set! extension? #t)
  (set! literal-prefix (string-append "literal:" (hash-name (string-append path (read-file path))) ":"))      ; the program has its own
  (set! warn-unbound (lambda (symbol where) (void)))
  (expand-r7rs-file path #f
    (lambda (library literals program exported)
      (define assigned (filter (lambda (name) (string-prefix? "main:" (symbol-name name)))
                               (remove (lambda (name) (memq name (defined-names program))) (delete-duplicates (assigned-names program)))))
      (set! kept-names (defined-names program))                                         ; other extensions, and `eval', may ask for them
      (compile-module library (append (if (null? assigned) '() `((call (global %check-assigned) (quote ,assigned)))) literals program)))))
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
    (lambda (e)
      (if (eq? (car e) 'define) (note-symbol! (cadr e)))      ; src/state.scm
      (if (refers-to? names-of-the-world (list e)) (set! depends-on-more? #t)))))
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
  (set! compiled-targets #f)             ; from now on we interpret
  (set! note-library (lambda (name) (void)))
  (set! note-file (lambda (path there?) (void)))
  (set! note-evaluated (lambda (e) (void)))
  ;; We are hidden from the program (see src/r7rs-main.scm), except for these.
  (for-each (lambda (p) (set-symbol-value! (car p) (cdr p))) evaluator)
  (provide-compiler!))
(define evaluator                        ; the procedures of lib/r7rs/environments.scm
  (list (cons 'r7:eval r7:eval) (cons 'r7:load r7:load) (cons 'r7:environment r7:environment) (cons '%check-assigned %check-assigned)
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

;; Is there a (declare (name)) at the top level?
(define (declares? name forms)
  (any (lambda (x) (and (pair? x) (list? x)
                        (case (car x)
                          ((declare) (member (list name) (cdr x)))
                          ((begin) (declares? name (cdr x)))
                          (else #f))))
       forms))
(define declared-bindings '())            ; which of standard-bindings and extended-bindings the file declares

;; Give the parts of the program to f, as core language: the library, definitions of
;; literals, the program with its own libraries; and names needed at run time.
;; What nobody uses of those libraries is not compiled: see `optional-names' in src/compile.scm.
;; with-eval?: a program that uses `eval' contains lib/r7rs/eval.scm.
(define (expand-r7rs-file source with-eval? f)      ; source: a file, or a list of forms
  ;; WebAssembly runs beside JavaScript, so js code serves it, too.
  (set! compiled-targets (if wasm? '(js wasm) '(C)))
  (if (and with-eval? no-eval? (not (member "no-eval" %features))) (set! %features (cons "no-eval" %features)))   ; for cond-expand
  (let* ((path (if (list? source) "program" source))
         (library (r7rs-library (expand-library #t)))
         (main (new-module "main:")))
    (if steps? (set! mark-form mark-position))
    (set! pure-r7rs? (eq? compiler-language 'r7rs-strict))
    (set! library-root (directory-of path))
    (set! project-directories (find-project library-root))
    (set! source-file path)
    (set! gambit-program? (eq? compiler-language 'r7rs-gambit))
    (set! static-cells? gambit-program?)
    (let ((forms (if (list? source) source (gambit-imports (read-source-file path #f gambit-program?)))))
      (set! block-declared? (and gambit-program? (declares? 'block forms)))
      (set! declared-bindings (filter (lambda (name) (declares? name forms)) '(standard-bindings extended-bindings)))
      ;; --level small, a program for Gambit: whether to leave out eval must be known before anything is expanded, and Gerbil's runtime
      ;; mentions eval without needing it. So we look for the names in the program's own files.
      (if (and no-eval-if-unused? gambit-program? with-eval? (not wasm-side-module))
          (let ((found (files-that-evaluate path forms)))
            (if (pair? found) (say-eval-stays found)
                (begin (set! no-eval? #t)
                       (if (pair? files-that-load-modules) (say-only-own-modules (car (reverse files-that-load-modules))))
                       (if (not (member "no-eval" %features)) (set! %features (cons "no-eval" %features)))))))
      ;; Without any import, everything is there.
      (if (not (any (lambda (x) (and (pair? x) (eq? (car x) 'import))) forms))
          (import! (usual-libraries) main))
      ;; Until the program or one of its libraries asks for them; or the option --r7rs does, for all programs.
      (set! complex-numbers (if (eq? compiler-language 'r7rs-strict) 'wanted 'possible))
      (set! makes-complex? #f)
      (let* ((items (expand-program forms main))
             (evaluates? (and (not extension?) (or (not (loadable-module?)) (and wasm-side-module with-eval?)) (or external-eval? (uses-eval? items))))
             ;; --level small, a program in Scheme: here we know what it reaches.
             (decided (if (and no-eval-if-unused? (not gambit-program?) with-eval? (not wasm-side-module))
                          (if evaluates? (say-eval-stays (list (cons "the program" "eval"))) (set! no-eval? #t))))
             (stubs? (and with-eval? no-eval? evaluates?))
             (lazy? (and wasm? wasm-lazy-eval? with-eval? evaluates? (not wasm-side-module)))   ; --lazy-eval: see lazy-eval-item
             (unit-items (if lazy? (append (r7rs-library-file "eval.scm" 'in-program) (r7rs-library-file "eval-constants.scm" 'in-program)) '()))
             (eval-items (cond (external-eval? '())
                               (stubs? (r7rs-library-file "no-eval.scm" 'in-program))
                               (lazy? (r7rs-library-file "eval-lazy.scm" 'in-program))
                               ((and with-eval? evaluates?) (r7rs-library-file "eval.scm" 'in-program))
                               (else '()))))
        (define there (items-of external-libraries))
        (define theirs
          (begin (set! theirs-elsewhere (split-clauses (at-run-time (filter (lambda (i) (memq i there)) (reverse library-items)))))
                 (split-clauses (at-run-time (remove (lambda (i) (memq i there)) (reverse library-items))))))
        (when (refers-to? '(r7:make-rectangular r7:make-polar) (append library-items items)) (set! complex-numbers 'used) (set! makes-complex? #t))
        (note-program! main (append library-items items))
        ;; From here on, "evaluates" means that code made at run time may ask for anything.
        (if (and with-eval? no-eval?) (set! evaluates? #f))
        ;; With --lazy-eval the program itself is compiled as with --no-eval, and all that eval needs is one more procedure, in a file of its own.
        (when lazy?
          (set! evaluates? #f)
          (set! eval-items (append eval-items
                                   (list (lazy-eval-item library theirs (append eval-items items) unit-items
                                                         (lazy-contents forms theirs items main)
                                                         ;; %exit-to and the like: what the forms of evaluated code expand into
                                                         (delete-duplicates (append (defined-names theirs) (standard-globals) r7rs-internal-names))
                                                         (remove (lambda (name) (string-prefix? "%" (symbol-name name)))
                                                                 (delete-duplicates (defined-names items))))))))
        (set! kept-names (if evaluates? (delete-duplicates (defined-names (append theirs items))) '()))
        (when (and gambit-program? (not evaluates?))
          (set! items (with-class-variables items (append library-items items))))
        (when (and wasm? wasm-cold-names gambit-program?) (note-unnamed-methods! (append theirs items)))
        (set! module-theirs (append theirs-elsewhere theirs))
        ;; The (gambit) object tells `eval' of its libraries itself: modules run before the program, which tells the rest.
        (if (and (eq? object-part 'gambit) (not no-eval?)) (set! module-note (what-we-contain forms items theirs main)))
        (when (loadable-module?)
          (set! module-items (split-clauses (at-run-time items))))
        ;; Literals that nobody mentions are not made: the names of those that are optional, with those of the library that nobody calls.
        (set! optional-names
              (append (defined-names (append (%literal-table-items literal-texts) (%literal-table-items literal-keywords) (reverse literal-items)))
                      (if evaluates? '() (defined-names (if (or lazy? (and with-eval? no-eval?)) (append theirs items) theirs)))))
        (f (if extension? (append (%with-static-types library) theirs) (%with-static-types library))
           (append (%literal-table-items literal-texts) (%literal-table-items literal-keywords) (reverse literal-items))
           (append (%static-keyword-items) (if makes-complex? '((set-global! %complex-arithmetic (global %on-complex))) '()) eval-items
                   (if (and wasm? (pair? eval-items)) '((set-global! interpreter-targets (quote (js wasm)))) '())
                   (if evaluates? (list (what-we-contain forms items theirs main)) '()) (if extension? '() theirs) (split-clauses (at-run-time items)))
           (delete-duplicates (append (kept-for-others (append library theirs items))
                                      (cond ((or lazy? stubs? (null? eval-items)) '()) (else (append kept-names (standard-globals)))))))))))

;; Gerbil's std/serde looks a class up by its name, computed: the global variable module#name::t, with ##global-var-ref. Without eval there
;; is nothing to look in, so a program that reaches that tells (gambit), after each definition of such a variable, how to read it. In the file
;; where the definition is, so that a file that comes later brings its classes. Only definitions of a top level: a class of a local definition,
;; or one made at run time, has a type id and no variable, and is not to be found (std/serde takes names from outside).
(define (with-class-variables items all)
  (define (named suffix)
    (let ((x (find (lambda (x) (and (eq? (car x) 'define) (string-suffix? suffix (symbol-name (cadr x))))) all)))
      (and x (cadr x))))
  (define (class-variable? name)
    (let ((s (symbol-name name))) (and (string-suffix? "::t" s) (string-index s #\#))))
  (define (written name)                  ; as the program has it, without the module's prefix
    (let ((s (symbol-name name)))
      (if (string-prefix? "main:" s) (string->symbol (substring s 5 (string-length s))) name)))
  (define lookup (named "##global-var-ref"))
  (define register (named "%gambit-class-variable!"))
  (if (not (and lookup register (refers-to? (list lookup) (reached-items items all)))) items
      (append-map (lambda (x)
                    (if (and (eq? (car x) 'define) (class-variable? (cadr x)))
                        (list x `(call (global ,register) (quote ,(written (cadr x))) (lambda ,(cadr x) () #f (global ,(cadr x)) (#f . #f))))
                        (list x)))
                  items)))

;; Gerbil binds its methods at the top level, (bind-method! type 'selector procedure), and most of those of the standard library nobody
;; calls. A method is called by its selector, so where no code that is reached has that symbol, what only the method leads to can wait in the
;; second file. It stays bound: a selector that is made when the program runs still finds it, only later. A list of --cold that records what
;; ran has its own word on this; for a list of "-name" lines, which leaves all else hot, these are cold too.
(define (note-unnamed-methods! items)
  (let ((procedures (make-table)) (reached (make-table)) (named (make-table)) (slots-read (make-table)) (waiting '()) (todo '()))
    (define (procedure? x) (and (eq? (car x) 'define) (pair? (caddr x)) (memq (car (caddr x)) '(lambda case-lambda))))
    (define (global-name x) (and (pair? x) (eq? (car x) 'global) (symbol->string (cadr x))))
    (define (method-selector x)          ; of a binding, if x is one whose selector is a literal symbol
      (and (eq? (car x) 'call) (pair? (cdr x)) (let ((s (global-name (cadr x)))) (and s (string-search s "bind-method!")))
           (>= (length x) 5) (let ((q (list-ref x 3))) (and (pair? q) (eq? (car q) 'quote) (symbol? (cadr q)) (cadr q)))))
    (define (name! datum)                 ; every symbol of a literal may be a selector
      (cond ((symbol? datum) (table-set! named (symbol->string datum) #t))
            ((pair? datum) (name! (car datum)) (name! (cdr datum)))
            ((vector? datum) (for-each name! (vector->list datum)))))
    ;; (definterface I ...) lists the selectors N::I::m of its methods, and calls them through its procedures #I-m, which hold no
    ;; selector, or, where gxc has inlined the call, reads the method from a slot of the instance with '#f 'm as the last operands:
    ;; a selector of such a list is named when one of the two is reached.
    (define (slot-read! e)
      (if (list? e)
          (let ((end (reverse e)))
            (if (and (pair? end) (pair? (cdr end)) (equal? (cadr end) '(quote #f)))
                (let ((x (car end)))
                  (if (and (pair? x) (eq? (car x) 'quote) (symbol? (cadr x))) (table-set! slots-read (symbol->string (cadr x)) #t)))))))
    (define (wrapper! name)
      (let ((at (string-search name "#")))
        (when at
          (let loop ((i (+ at 1)))       ; past "__", "::" or "&" in front of I-m
            (if (and (< i (string-length name)) (memv (string-ref name i) '(#\_ #\: #\&)))
                (loop (+ i 1))
                (table-set! named (substring name i (string-length name)) #t))))))
    (define (wrapped? selector)          ; "N::I::m" is called through I-m
      (let* ((s (symbol->string selector)) (colons (let find ((i (- (string-length s) 2)) (found '()))
                                                     (if (or (< i 0) (>= (length found) 2)) found
                                                         (if (string=? (substring s i (+ i 2)) "::") (find (- i 2) (cons i found))
                                                             (find (- i 1) found))))))
        (and (= (length colons) 2)
             (let ((interface (substring s (+ (car colons) 2) (cadr colons))) (method (substring s (+ (cadr colons) 2) (string-length s))))
               (or (table-ref named (string-append interface "-" method) #f) (table-ref slots-read method #f))))))
    (define (named? selector) (or (table-ref named (symbol->string selector) #f) (wrapped? selector)))
    (define (visit! x)
      (let walk ((e x))
        (if (pair? e)
            (cond ((eq? (car e) 'quote) (name! (cadr e)))
                  ((eq? (car e) 'global) (reach! (cadr e)))
                  ;; the list of an interface's methods names none
                  ((and (eq? (car e) 'call) (let ((s (global-name (cadr e)))) (and s (string-search s "interface-descriptor:::init!"))))
                   (for-each walk (list-head (cdr e) 3)))
                  (else (slot-read! e) (walk (car e)) (walk (cdr e)))))))
    (define (reach! name)
      (if (not (table-ref reached name #f))
          (begin (table-set! reached name #t)
                 (wrapper! (symbol->string name))
                 (let ((x (table-ref procedures name #f))) (if x (set! todo (cons (caddr x) todo)))))))
    (define (root! x)
      (cond ((eq? (car x) 'begin) (for-each root! (cdr x)))
            ((method-selector x) (set! waiting (cons x waiting)))
            ((procedure? x) (table-set! procedures (cadr x) x))
            (else (set! todo (cons (if (eq? (car x) 'define) (caddr x) x) todo)))))
    (for-each root! items)
    (let loop ()
      (cond ((pair? todo) (let ((x (car todo))) (set! todo (cdr todo)) (visit! x) (loop)))
            (else (let ((now (filter (lambda (x) (named? (method-selector x))) waiting)))
                    (when (pair? now)
                      (set! waiting (remove (lambda (x) (named? (method-selector x))) waiting))
                      (set! todo now)
                      (loop))))))
    (for-each (lambda (name) (table-set! wasm-method-colds (symbol->string name) (not (table-ref reached name #f))))
              (table-keys procedures))))

;; The names of --keep, all of which there must be: what is asked for and missing stops the build, not the program that runs.
(define (kept-for-others items)
  (if (null? names-to-keep) '()
      (let ((defined (make-table)))
        (for-each (lambda (name) (table-set! defined name #t)) (defined-names items))
        (let ((missing (remove (lambda (name) (table-ref defined name #f)) names-to-keep)))
          (if (pair? missing) (error "--keep: there is no variable of this name:" (car missing))))
        names-to-keep)))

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
           ;; Under `tower debug' none is constant: there one can replace what the program has defined, see `open-calls?' in src/optimize.scm.
           (quote ,(if open-calls? '() (filter (lambda (name) (not (table-ref assigned name #f))) kept-names)))
           (quote ,(contents (if (null? imports) (usual-libraries) imports) own-syntax
                             (remove (lambda (x) (and (pair? x) (memq (car x) '(import define-library)))) forms))))))

;; --lazy-eval: what eval is told. It sees of the program what it sees when all is in one file: its variables, of which it may not assign those
;; that the program never does.
(define (lazy-contents forms theirs items main)
  (set! kept-names (delete-duplicates (defined-names (append theirs items))))
  (let ((contents (what-we-contain forms items theirs main)))
    (set! kept-names '())
    contents))

;; There are no syntax objects at run time: the procedures for them are for transformers, and fail if the program calls them.
(define (at-run-time items)
  (let ((new (make-table)))
    (for-each (lambda (p) (table-set! new (car p) '%only-for-syntax)) syntax-procedures)
    (table-set! new 'r7:gensym 'gensym)  ; it makes symbols, and works everywhere
    (replace-globals items new)))

;; Does the program refer to a procedure of lib/r7rs/eval.scm, itself or by a procedure of a library that it uses?
;; The files of a program for Gambit that name eval or load, or ask for eval by its name: (module . name) of each. Every file that is included
;; counts, those of libraries and packages, too, except the modules of Gerbil's runtime: they name these without needing them.
;; load-module of Gerbil is not one of them: what the program holds it has loaded, and another is "module not found", or, as a
;; file of Scheme, the error of load that was compiled out. So std/serde, which asks for the module of a type by its name, needs
;; no eval.
(define evaluating-names (map string->symbol '("eval" "load" "##eval" "##load" "eval-syntax" "__eval")))
(define files-that-load-modules '())      ; those that name load-module, the last one first
(define (files-that-evaluate path forms)
  (define found '())                     ; the last one first
  (define (module-of file)               ; static/std__sugar.scm, gerbil/x~0.scm -> std/sugar, x
    (let* ((name (substring file (string-length (directory-of file)) (string-length file)))
           (end (or (string-search name "~0.scm") (string-search name ".scm") (string-length name))))
      (let loop ((s (substring name 0 end)))
        (let ((at (string-search s "__" 1)))
          (if at (loop (string-append (substring s 0 at) "/" (substring s (+ at 2) (string-length s)))) s)))))
  (define (file! path forms)
    (define mention #f)
    (define loads #f)
    (define (mention! name) (if (not mention) (set! mention (symbol->string name))))
    (define (walk x)
      (cond ((symbol? x) (if (memq x evaluating-names) (mention! x)
                             (if (memq x '(load-module __load-module)) (set! loads #t))))
            ((not (pair? x)) #f)
            ;; a name that is data: what (##global-var-ref 'eval) is asked with
            ((eq? (car x) 'quote) (if (and (pair? (cdr x)) (memq (cadr x) (list 'eval (string->symbol "##eval")))) (mention! (cadr x))))
            ((and (memq (car x) (list 'include (string->symbol "##include"))) (pair? (cdr x)) (or (string? (cadr x)) (text? (cadr x))))
             (let* ((name (if (text? (cadr x)) (text->utf8 (cadr x)) (cadr x)))
                    (other (if (string-prefix? "/" name) name (string-append (directory-of path) name))))
               (if (and (not (string-search other "/gerbil/runtime/")) (file-exists? other)) (file! other (read-source-file other #f #t)))))
            (else (walk (car x)) (walk (cdr x)))))
    (walk forms)
    (if mention (set! found (cons (cons (module-of path) mention) found)))
    (if loads (set! files-that-load-modules (cons (module-of path) files-that-load-modules))))
  (set! files-that-load-modules '())
  (file! path forms)
  (reverse found))
(define (say-eval-stays files)           ; ((module . name) ...)
  (define (first l n) (if (or (null? l) (= n 0)) "" (string-append (if (< n 5) ", " "") (car (car l)) " (`" (cdr (car l)) "')" (first (cdr l) (- n 1)))))
  (write-string (string-append "level small: eval stays in the program, which names it in " (first files 5)
                               (if (> (length files) 5) (string-append " and " (number->string (- (length files) 5)) " more") "")
                               "; it is much larger with it (--no-eval leaves it out, and to evaluate is then an error)\n")
                stderr))

(define (say-only-own-modules file)
  (write-string (string-append "level small: eval is left out; load-module, named in " file
                               ", finds only the modules that are part of the program (--eval keeps eval)\n")
                stderr))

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
