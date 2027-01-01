;;; environments.scm -- eval, load and environments, on top of the front end (src/r7rs.scm).

;; The expander has global variables: it serves one thread at a time.
(define %expander (new-mutex))
;; Errors are raised when it has stopped: their handlers may use it again.
(define (%expanding thunk)
  ((%call-with-mutex %expander
     (lambda ()
       (try (lambda () (let ((result (thunk))) (lambda () result)))
            (lambda (c) (lambda () (r7:raise c))))))))

;; The core forms for x, a list of forms; first those of libraries that had to be loaded,
;; also by `environment' before.
(define (expand-with-libraries x module)
  (let* ((items (expand-program x module)) (libraries (reverse library-items)))
    (set! library-items '())
    (append libraries items)))

(define %environments 0)

;; The import sets are those of an import declaration.
(define (r7:environment . sets)
  (let ((module (%environment sets))) (set-module-fixed?! module #t) module))
(define (%environment sets)
  (set! %environments (+ %environments 1))
  (let ((module (new-module (string-append "environment" (number->string %environments) ":"))))
    (%expanding (lambda () (at-phase 0 (lambda () (import! sets module)))))
    module))

;; What the program consists of: src/r7rs-compile.scm calls this before anything of it runs. libraries: see `included-libraries' in
;; src/r7rs.scm; variables and contents: the same for the program itself; constants: the globals that it never assigns.
(define %program #f)
(define %constants #f)                   ; a list, until it is needed as a table
(define (%note-program! libraries variables constants contents)
  (set! %program (cons variables contents))
  (for-each (lambda (l) (table-set! included-libraries (car l) (cdr l))) libraries)
  (set! %constants constants)
  (set! constant-of-program?
    (lambda (g)
      (if (not (table? %constants)) (let ((all (make-table))) (for-each (lambda (g) (table-set! all g #t)) %constants) (set! %constants all)))
      (table-ref %constants g #f)))
  (set! variable-to-define %own-variable))

;; (eval '(define x 3) (interaction-environment)), where the compiled program defines x and never assigns it. The compiler has relied on that: the value may be
;; written into the code, procedures inlined, types known from it. So the program's x cannot change any more. But R7RS (6.12) calls this environment mutable,
;; and a definition has to work. What we do is what a definition of an imported name does, `car' for example: from then on the name means a new variable, here.
;; It starts with the value of the old one, so that (define x (+ x 1)) is what one expects. All that `eval' and `load' see later uses the new one; what is compiled, and what
;; `eval' has made before, goes on with the old one. A variable that the program does assign is shared, and a definition is an assignment that both see.
;; An assignment without a definition remains an error, as for imported names: the program would not see it, and nobody would be told.
(define (%own-variable g)
  (if (not (constant-of-program? g)) g
      (let ((new (symbol-append g "~eval")))
        (run-item (list 'define new (list 'global g)))
        new)))

;; The top level of the program: the standard libraries, what it imports, and what it defines.
(define %interaction-environment #f)
(define (r7:interaction-environment)
  (if (not %interaction-environment)
      (let ((module (new-module "main:")))
        (%expanding
         (lambda ()
           (at-phase 0 (lambda () (import! (map car r7rs-libraries) module)))
           (if %program (set-contents! module (car %program) (%read-literal (cdr %program))))))
        (set! %interaction-environment module)))
  %interaction-environment)

;; R7RS leaves open what a definition does in these two. Old programs make some, so they can.
;; There is only that of R5RS. For another version "an error is signaled" (6.12).
(define (%check-version version who) (if (not (eqv? version 5)) (%wrong who "not a version of the report that is supported" version)))
(define (r7:scheme-report-environment version)
  (%check-version version 'scheme-report-environment)
  (%environment '((scheme r5rs))))
(define (r7:null-environment version)
  (%check-version version 'null-environment)
  (%environment '((only (scheme r5rs) ... => _ and begin case cond define define-syntax delay do else if lambda let let*
                    let-syntax letrec letrec-syntax or quasiquote quote set! syntax-rules unquote unquote-splicing))))

;; Importing a library may have loaded it: run its body first.
(define (r7:eval x environment)
  (if (not (module? environment)) (%wrong 'eval "not an environment" environment))
  (let ((items (%expanding (lambda () (expand-with-libraries (list x) environment)))))
    (fold-left (lambda (result item) (run-item item)) (void) items)))

(define (r7:load path . environment)
  (let ((environment (if (pair? environment) (car environment) (r7:interaction-environment)))
        (saved source-file))
    (set! source-file (%utf8 path 'load))
    (if (%extension? source-file) (%run-extension source-file)
        (for-each (lambda (x) (r7:eval x environment)) (read-source-file source-file #f)))
    (set! source-file saved)))
;; What `tower --extension' has made: a shared object. docs/EXTENSIONS.md
;; A path without a slash would be looked for where the system has its libraries.
(define (%extension? path)               ; does it start as such a file does? With 127, "ELF"
  (let* ((p (open-input-file path)) (first (read-byte p))) (close-port p) (eqv? first 127)))
(define (%run-extension path)
  (let ((parts (%load-module (if (string-index path #\/) path (string-append "./" path)))))
    (if (symbol? parts) (error "cannot load the extension:" parts))
    (for-each (lambda (part) (part)) parts)))
;; It says at its start which variables of the program it assigns. As for `eval': the compiler has relied on it if the program itself never does.
(define (%check-assigned names)
  (for-each (lambda (g) (if (constant-of-program? g) (error "the extension assigns a variable that the program never assigns:" (string->symbol (substring (symbol-name g) 5 (string-length (symbol-name g))))))) names))
