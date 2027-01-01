;; ,apropos and ,lib for Scheme: src/apropos.scm. A library is looked at before it is imported: it is expanded, as for (import ...), but does not become part of
;; the program, and nothing of it runs. So we know which names are syntax, and what parameters its procedures have.

(define (in-library-world thunk) (expanding (lambda () (in-our-world thunk))))
(define (library-text name) (with-output-to-string (lambda () (write name))))

;; ---- Which libraries are there? --------------------------------------------------------------------------

;; Those in files, whose names say where they are
(define (libraries-below directory)
  (define start (if (string=? directory "") "./" directory))
  (define (name-of path)
    (let ((parts (string-split (substring path (string-length start) (- (string-length path) 4)) #\/)))
      (map (lambda (p) (let ((n (string->number p))) (if (and (fixnum? n) (>= n 0)) n (string->symbol p)))) parts)))
  (define paths
    (with-temporary-directory
      (lambda (temporary)
        (define file (string-append temporary "paths"))
        (%run-command (string-append "find -L " (quoted start) " -maxdepth 4 -name '.?*' -prune -o -name '*.sld' -type f -print 2>/dev/null > " (quoted file)))
        (filter (lambda (l) (and (string-prefix? start l) (string-suffix? ".sld" l))) (string-split (read-file file) #\newline)))))
  (filter (lambda (name) (defines-library? (library-path name) name)) (map name-of paths)))
(define (defines-library? path name) (and path (any (lambda (form) (library-form? form name)) (forms-of path)) #t))
(define (library-form? form name) (and (pair? form) (eq? (car form) 'define-library) (pair? (cdr form)) (equal? (cadr form) name)))
(define (forms-of path) (try (lambda () (read-source-file path #f)) (lambda (c) '())))

;; Those that come with us: SRFIs. What they share has no number, and is not for others.
(define (srfi-libraries)
  (sort (filter (lambda (n) (and (eq? (car n) 'srfi) (fixnum? (cadr n)))) (libraries-below (installed-libraries)))
        (lambda (a b) (< (cadr a) (cadr b)))))
;; Next to the program or in its project
(define (own-libraries)
  (define srfis (srfi-libraries))
  (filter (lambda (n) (not (member n srfis)))
   (delete-duplicates (append (map car library-files) (append-map libraries-below (cons library-root (map cdr (filter (lambda (p) (not (car p))) project-directories))))))))
(define (standard-libraries)
  (define (there? name) (not (or (null? (table-ref library-exports name '())) (refused-extension? name) (and (equal? name '(tower schedules)) (not steps?)))))
  (define others (filter (lambda (name) (and (eq? (car name) 'tower) (not (assoc name (built-in-libraries))))) (table-keys library-exports)))
  (filter there? (append (map car (built-in-libraries)) others)))
(define (known-libraries) (delete-duplicates (append (standard-libraries) (srfi-libraries) (own-libraries))))

;; ---- What do they export? ---------------------------------------------------------------------------------

;; The names only. A library that is a file with plain (export ...) forms is only read.
(define (names-exported-by name)
  (define known (table-ref library-exports name #f))
  (define path (if known #f (library-path name)))
  (define form (and path (find (lambda (f) (library-form? f name)) (forms-of path))))
  (define (plain? d) (not (and (pair? d) (memq (car d) '(cond-expand include-library-declarations)))))
  (cond (known (map car known))
        ((and form (every plain? (cddr form)))
         (append-map (lambda (d) (if (and (pair? d) (eq? (car d) 'export)) (map (lambda (e) (if (pair? e) (last e) e)) (cdr d)) '())) (cddr form)))
        (else (try (lambda () (map car (find-library name))) (lambda (c) '())))))

(define (meaning-here symbol)            ; #f: none
  (let ((b (own-binding symbol (module-scopes (cdr our-world)) 0))) (and b (binding-meaning b))))
(define (same-meaning? a b) (or (eq? a b) (and (pair? a) (pair? b) (equal? a b))))
(define (r5rs? name) (equal? name '(scheme r5rs)))       ; its names are those of others

;; The library that a name comes from, or #f: it is defined here.
(define (home symbol meaning)
  (define (in? library) (let ((e (assq symbol (table-ref library-exports library '())))) (and e (same-meaning? (cdr e) meaning))))
  (or (find in? (remove r5rs? (standard-libraries))) (find in? (table-keys library-exports))))

(define (all-names-here)
  (filter meaning-here (table-keys (scope-bindings (scopes-newest (module-scopes (cdr our-world)))))))

(define home-of-names '())               ; ((symbol . library or #f) ...) of those that can be used, for names-elsewhere
(define (grouped l)                      ; ((symbol . library) ...) -> ((title . symbols) ...)
  (let ((groups (make-table)))
    (for-each (lambda (e) (table-update! groups (cdr e) (lambda (l) (cons (car e) l)) '())) l)
    (let ((ours (table-ref groups #f '())))
      (table-delete! groups #f)
      (cons (cons "defined here" ours)
            (sort (map (lambda (g) (cons (library-text (car g)) (cdr g))) (table->list groups)) (lambda (a b) (string<? (car a) (car b))))))))
(set! names-here
  (lambda ()
    (in-library-world
      (lambda ()
        (set! home-of-names (map (lambda (s) (cons s (home s (meaning-here s)))) (all-names-here)))
        (grouped home-of-names)))))
(set! names-elsewhere
  (lambda (text)
    (define (usable? s) (let ((e (assq s home-of-names))) (and e (cdr e))))
    (in-library-world
      (lambda ()
        (map (lambda (name) (cons (library-text name) (filter (lambda (s) (and (contains? s text) (not (usable? s)))) (names-exported-by name))))
             (remove r5rs? (known-libraries)))))))

;; ---- One library ------------------------------------------------------------------------------------------

;; What we can say of the global variable g: its lists of parameters; or 'variable; or #f, if nothing. The library may not be part of the program yet: then its
;; definitions are only code.
(define (parameters-of g)
  (define prefix (let ((end (string-index (symbol->string g) #\)))) (if end (substring (symbol->string g) 0 (+ end 1)) #f)))
  (define library (and prefix (table-ref libraries prefix #f)))
  (define definition (and library (find (lambda (x) (and (pair? x) (eq? (car x) 'define) (eq? (cadr x) g))) (library-code library))))
  (define (of-code e)
    (match e
      (('lambda _ params rest? body _)
       (let ((d (case-description body))) (if d (let ((l (vector-ref d 1))) (if (%clauses? l) l (list l))) (list (parameter-names params rest?)))))
      (('global h) (if (eq? h g) #f (parameters-of h)))
      (_ 'variable)))
  (cond ((symbol-bound? g)
         (let ((v (symbol-value g)))
           (if (not (procedure? v)) 'variable
               (let ((l (procedure-parameters v))) (cond ((and (pair? l) (or (pair? (car l)) (null? (car l)))) l) (l (list l)) (else #f))))))
        (definition (of-code (caddr definition)))
        (else #f)))

(define (plain-library-name set)         ; that of an import set
  (if (and (memq (car set) '(only except prefix rename)) (pair? (cdr set)) (pair? (cadr set))) (plain-library-name (cadr set)) set))

(define (describe-library set)
  (define name (plain-library-name set))
  (define exports (import-set set))                 ; an error if there is none
  (define (here? e) (let ((m (meaning-here (car e)))) (and m (same-meaning? m (cdr e)))))
  (define path (let ((p (and (not (assoc name (built-in-libraries))) (library-path name)))) (and p (shown-path p))))
  (define count (length exports))
  (define here (length (filter here? exports)))
  (define facts                           ; a global variable is (global . g)
    (map (lambda (e) (cons (car e) (if (and (pair? (cdr e)) (eq? (cadr e) 'global)) (parameters-of (cddr e)) 'syntax))) exports))
  (define (those what) (map car (filter (lambda (f) (eq? (cdr f) what)) facts)))
  (define (names title l) (when (pair? l) (print "\n" title ":") (print-names l)))
  (print (library-text set) (if path (string-append ", " path) "") ": " count (if (= count 1) " name" " names")
         (cond ((= here count) ", imported") ((= here 0) ", not imported") (else (string-append ", " (number->string here) " of them can be used here"))))
  (let ((procedures (filter (lambda (f) (or (pair? (cdr f)) (not (cdr f)))) facts)))
    (when (pair? procedures)
      (print "\nprocedures:")
      (for-each (lambda (symbol)
                  (let ((l (cdr (assq symbol procedures))))
                    (for-each (lambda (parameters) (print "  " (with-output-to-string (lambda () (write (if (eq? parameters 'unknown) symbol (cons symbol parameters)))))))
                              (or l '(unknown)))))
                (sorted-names (map car procedures)))))
  (names "syntax" (those 'syntax))
  (names "variables" (those 'variable))
  (names "of these, the names that mean something else here now, until you import them"
         (map car (filter (lambda (e) (and (not (here? e)) (meaning-here (car e)))) exports))))

(define (list-libraries)
  (define (names l) (for-each (lambda (n) (print "  " (library-text n))) l))
  (define (rows l)                        ; several in a line
    (let loop ((l (map library-text l)) (line "  "))
      (cond ((null? l) (print line))
            ((and (> (string-length line) 2) (> (+ (string-length line) (string-length (car l))) 78)) (print line) (loop l "  "))
            (else (loop (cdr l) (string-append line (car l) " "))))))
  (define own (own-libraries))
  (print "standard and ours, always there:") (rows (standard-libraries))
  (print "SRFIs:") (rows (srfi-libraries))
  (when (pair? own) (print "in files here:") (names own))
  (print "\n,lib (srfi 1) shows what is in one of them"))

(set! show-library
  (lambda (arguments)
    (in-library-world
      (lambda ()
        (cond ((null? arguments) (list-libraries))
              ((pair? (car arguments)) (describe-library (car arguments)))
              (else (describe-library arguments)))))))     ; ,lib srfi 1
