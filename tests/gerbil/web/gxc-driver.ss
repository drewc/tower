;;; The requests of gxc.js to the resident compiler, one a line on the standard input, each a list: (info "path") says what a module is called and
;;; imports, (compile "path" "outdir") compiles it. A reply is one line that begins with @; all else on the standard output is the compiler's talk.
(extern namespace: #f gxc#compile-module gx#import-module gx#current-compilation-target gx#current-expander-compiling?
        gx#expander-context-id gx#module-context? gx#module-context-path gx#module-context-import
        gx#module-import? gx#module-import-source gx#module-export? gx#module-export-context gx#import-set? gx#import-set-source
        SyntaxError? __AST-source start#begin-module!)

(def (import-module path reload?)
  (parameterize ((gx#current-compilation-target 'js) (gx#current-expander-compiling? #t))
    (gx#import-module path reload?)))

;; the files that a module imports
(def (module-imports ctx path)
  (def (import-context in)
    (cond
     ((gx#module-context? in) in)
     ((gx#module-import? in) (import-context (gx#module-import-source in)))
     ((gx#module-export? in) (import-context (gx#module-export-context in)))
     ((gx#import-set? in) (import-context (gx#import-set-source in)))
     (else #f)))
  (let lp ((rest (gx#module-context-import ctx)) (paths []))
    (if (pair? rest)
      (let* ((ctx (import-context (car rest)))
             (from (and ctx (gx#module-context-path ctx)))
             (from (if (pair? from) (last from) from)))         ; a module in a module
        (if (and (string? from) (not (equal? from path)) (not (member from paths)))
          (lp (cdr rest) (cons from paths))
          (lp (cdr rest) paths)))
      (reverse paths))))

(def (reply . x) (newline) (display "@") (for-each write x) (newline) (force-output))

;; Where an error is, (file line column) counted from 1 and the column in characters, or #f: as LOCATE in gerbil-scheme's compile.js
(def (locate exn)
  (def (place locat)
    (and locat
         (string? (##locat-container locat))
         ;; a position is line + 65536*column, from 0: Gambit's ##filepos-line and the others are not in this runtime
         (let (pos (##locat-start-position locat))
           (list (##container->path (##locat-container locat))
                 (+ (remainder pos 65536) 1)
                 (+ (quotient pos 65536) 1)))))
  (def (source stx)
    (let (locat (__AST-source stx))
      (and locat (place locat))))
  (def (in-context where)
    (and (pair? where)
         (or (match (car where) (['@ stx] (source stx)) (else #f))
             (in-context (cdr where)))))
  ;; the reader's: (path message (line: line col: column)), counted from 0
  (def (read-error irritants)
    (match irritants
      ([path _ [_ line _ column]]
       (and (string? path) (fixnum? line) (fixnum? column)
            (list path (##fx+ line 1) (##fx+ column 1))))
      (else #f)))
  (cond
   ((SyntaxError? exn)
    (let (irritants (slot-ref exn 'irritants))
      (or (and (eq? (slot-ref exn 'where) 'read-module) (read-error irritants))
          (ormap source irritants)
          (in-context (slot-ref exn 'where)))))
   ((datum-parsing-exception? exn)
    (place (##readenv->locat (datum-parsing-exception-readenv exn))))
   (else #f)))

;; the module that was just expanded, to be compiled next
(def expanded #f)

(def (request form)
  (case (car form)
    ((info)
     (when (caddr form)          ; expanded anew: what is named now stays when it is compiled
       (start#begin-module! (cadr form))
       (set! expanded (cadr form)))
     (let* ((path (cadr form))
            (ctx (import-module path (caddr form))))
       (reply 'ok (cons (symbol->string (gx#expander-context-id ctx)) (module-imports ctx path)))))
    ((compile)
     (unless (equal? (cadr form) expanded) (start#begin-module! (cadr form)))
     (set! expanded #f)
     (parameterize ((gx#current-compilation-target 'js) (gx#current-expander-compiling? #t))
       (gxc#compile-module (cadr form) [target: 'js output-dir: (caddr form) keep-scm: #t optimize: #t generate-ssxi: #t invoke-gsc: #f]))
     (reply 'ok '()))))

;; LOCATE of gerbil-scheme's compile.js, where the image's build took it from the Gerbil (locate.scm), so that both ways find places with the same
;; code. It is (located procedure file argument ...), and (located #f) says the place as a vector. Without it, locate above.
(def located
  (let (file (path-expand "locate.scm" (getenv "GERBIL_HOME" ".")))
    (and (file-exists? file) (eval (call-with-input-file file read)))))

;; thunk, about the file; fail has the exception and the place or #f
(def (with-place file fail thunk)
  (if located
    (with-catch (lambda (e) (fail e (let (found (located #f)) (and found (vector->list found)))))
                (lambda () (located (lambda (file) (thunk)) file)))
    (let (found #f)
      (with-catch
       (lambda (e) (fail e found))
       (lambda ()
         ;; the place is taken where the error is raised: with-catch adds a backtrace to what is raised again
         (with-exception-handler
          (lambda (e) (set! found (with-catch false (cut locate e))) (raise e))
          thunk))))))

;; the current directory by the name that the compiler knows it by: on Windows the host's is D:\a, which here is no whole name, and what is
;; made relative to it, as in the message of an error, would fail
(let (directory (getenv "TOWER_GXC_CWD" #f))
  (when directory (current-directory directory)))

(let loop ()
  (let (line (read-line))
    (unless (eof-object? line)
      (let (form (read (open-input-string line)))
        (with-place (cadr form)
         (lambda (e found)
           (reply 'error (cons (call-with-output-string (lambda (port) (display-exception e port)))
                               (if found (list (car found) (number->string (cadr found)) (number->string (caddr found))) '()))))
         (lambda () (request form))))
      (loop))))
