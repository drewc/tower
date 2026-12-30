;; The command line of the compilers: src/main.scm and src/r7rs-main.scm.

;; The library's macros are part of the compiler. This macro turns each
;; (define-macro (name . params) body ...) of the files that lib/all.scm includes into
;; code that registers the macro when the compiler starts, as a compiled procedure.
(define-macro (library-macros directory)
  (define (forms file) (read-from-string (read-file (string-append directory file))))
  (cons 'begin
        (append-map
         (lambda (inclusion)
           (map (lambda (form) `(register-macro! ',(caadr form) (lambda ,(cdadr form) . ,(cddr form))))
                (filter (lambda (form) (if (pair? form) (eq? (car form) 'define-macro) #f)) (forms (cadr inclusion)))))
         (append (forms "all.scm") '((include "low.scm"))))))
(library-macros "lib/")

(export-library)

(define (usage)
  (write-string "usage: tower program.scm [-o program.c] [--library dir/] [--ir] [--source] [--explain] [--strict] [--safe] [--gambit]\n" stderr)
  (exit 64))

;; Mistakes in the program get a message, and if one of its macros has failed, the frames of
;; that; only our own mistakes get a backtrace.
(define (or-exit report f)
  (with-handler
   (lambda (c)
     (if (and (condition? c) (memq (condition-kind c) '(error read file syntax)))
         (begin (report c) (show-frames (filter of-program? (call/cc error-frames)) stderr) (exit 65))
         (raise c)))
   f))

(define (of-program? frame) (and (frame-position frame) (not (%frame-from? frame '("src/" "lib/")))))

(define (compile path compile-file report)
  (let ((program (or-exit report (lambda () (compile-file path)))))
    (check-program program)
    (if (not (environment-variable "TOWER_IR_AGAIN")) program
        (let ((again (read-ir (open-input-string (let ((port (open-output-string))) (write-ir program port) (get-output-string port)))))) (check-program again) again))))

(define (library-compiler compile-library)     ; f: -> IR
  (lambda (path rest)
    (let ((program (compile-library)) (port (open-output-file path)))
      (generate-c program port)
      (close-output-port port)
      (write-file (string-append path ".leaves")     ; for `program-linker'
                  (with-output-to-string (lambda () (write (leaves-for-programs (remove low? (cddr program))))))))))

;; The IR of a main program as its executable gets it, when the library is compiled separately: to see, and to test, what
;; the passes have found out.
(define (separate-ir compile-program report)
  (lambda (path rest)
    (set! for-executable? #t)
    (write-ir (compile path compile-program report) stdout)))

;; --hashed-names: the files of a build are program.DIGEST.wasm, program.DIGEST.cold.wasm and so on, with one digest of all of them, so that a
;; browser that keeps files never puts those of two builds together. tower.js finds the others from the name of the first. program.json says what
;; the names are: {"program": ..., "files": [...]}.
(define (hash-names! output)
  (if (not (and wasm? output (string-suffix? ".wasm" output)))
      (begin (write-string "error: --hashed-names is for --wasm, with -o NAME.wasm\n" stderr) (exit 64)))
  (let* ((stem (substring output 0 (- (string-length output) 5)))
         (files (cons output (reverse wasm-files-written)))
         (digest (number->string (bitwise-and (content-hash (apply string-append (map read-file files))) #xffffffffffff) 16))
         (hashed (lambda (file) (string-append stem "." digest (substring file (string-length stem) (string-length file)))))
         (quoted (lambda (file) (let ((name (js-base-name (hashed file))))   ; no quote or backslash in what a build is named
                                  (string-append "\"" name "\"")))))
    (for-each (lambda (file)
                ;; program.js imports program.imports.js by its name
                (if (and (string-suffix? ".js" file) (not (string-suffix? ".imports.js" file)))
                    (let* ((text (read-file file))
                           (imports (js-imports-file-name output))
                           (at (string-search text (string-append "\"./" (js-base-name imports) "\""))))
                      (if at
                          (write-file file (string-append (substring text 0 at) "\"./" (js-base-name (hashed imports)) "\""
                                                          (substring text (+ at (string-length (js-base-name imports)) 4) (string-length text)))))))
                (rename-file file (hashed file)))
              files)
    (write-file (string-append stem ".json")
                (string-append "{\"program\": " (quoted output) ", \"files\": [" (quoted output)
                               (apply string-append (map (lambda (f) (string-append ", " (quoted f))) (cdr files))) "]}\n"))))

;; compile-file: path -> IR; report: writes the message of a condition to stderr;
;; start-repl: gets the files to load first; commands: ((option . f) ...), where f
;; gets the path of a program and its arguments
(define (main compile-file report start-repl commands arguments)
  (if (environment-variable "TOWER_CHECK_TYPES") (set! check-types? #t))       ; improve.scm
  (choose-collector!)
  (set! always-safe? #f)
  (let loop ((l arguments) (input #f) (output #f) (ir? #f))
    (cond ((null? l)
           (if (not input) (usage))
           (if wasm? (set! wasm-output-name (or output "program")))
           ;; --small means --backtraces separate, if nothing else is said. Modules find theirs in their own data.
           (if (or (not wasm?) wasm-with-modules? wasm-side-module) (set! wasm-debug #f)
               (begin (if (and (not wasm-debug) small-code?) (set! wasm-debug 'file))
                      (if (wasm-debug-apart?) (add-runtime-procedure! '%wasm-debug-load 0))))
           (let* ((program (compile input compile-file report))
                  (port (if output (or-exit report (lambda () (open-output-file output))) stdout)))
             (cond (ir? (write-ir program port))
                   (wasm? (wasm-generate program port) (or-exit report (lambda () (js-write-file output))))
                   (else (generate-c program port)))
             (close-output-port port)
             (if wasm-hashed-names? (hash-names! output))))
          ((and (string=? (car l) "-o") (pair? (cdr l))) (loop (cddr l) input (cadr l) ir?))
          ((and (string=? (car l) "--library") (pair? (cdr l)))
           (set! library-directory (cadr l)) (loop (cddr l) input output ir?))
          ((string=? (car l) "--repl") (set! always-safe? #t) (start-repl (cdr l)))
          ((and (assoc (car l) commands) (pair? (cdr l)))
           (if (string=? (car l) "--debug") (set! always-safe? #t))
           ((cdr (assoc (car l) commands)) (cadr l) (cddr l)))
          ((string=? (car l) "--wasm") (set! wasm? #t) (set! host-target 'wasm) (loop (cdr l) input output ir?))
          ((and (string=? (car l) "--cold") (pair? (cdr l))) (set! wasm-cold-names (cadr l))    ; docs/SIDE-MODULES.md
           (if (not wasm-files-list) (add-runtime-procedure! '%wasm-cold-load 2)) (loop (cddr l) input output ir?))
          ((and (string=? (car l) "--files") (pair? (cdr l))) (set! wasm-files-list (cadr l))    ; docs/SIDE-MODULES.md
           (if (not wasm-cold-names) (add-runtime-procedure! '%wasm-cold-load 2))
           (add-runtime-procedure! '%wasm-load-file 1) (loop (cddr l) input output ir?))
          ((string=? (car l) "--hashed-names") (set! wasm-hashed-names? #t) (loop (cdr l) input output ir?))
          ((string=? (car l) "--cold-digest-name") (set! wasm-cold-digest-name? #t) (loop (cdr l) input output ir?))
          ((string=? (car l) "--cold-record") (set! wasm-cold-record? #t) (loop (cdr l) input output ir?))
          ((and (string=? (car l) "--eval-on-demand") (pair? (cdr l))) (set! wasm-eval-file (cadr l)) (set! wasm-with-modules? #t)   ; the second file
           (loop (cddr l) input output ir?))
          ((string=? (car l) "--eval-record") (set! wasm-eval-record? #t) (loop (cdr l) input output ir?))
          ((and (string=? (car l) "--eval-profile") (pair? (cdr l))) (set! wasm-eval-profile (cadr l)) (loop (cddr l) input output ir?))
          ((string=? (car l) "--eval-rest") (set! wasm-eval-rest? #t) (loop (cdr l) input output ir?))
          ((and (string=? (car l) "--backtraces") (pair? (cdr l)))
           (set! wasm-debug (cond ((assoc (cadr l) '(("full" . inline) ("separate" . file) ("none" . none))) => cdr) (else (usage)))) (loop (cddr l) input output ir?))
          ((string=? (car l) "--with-modules") (set! wasm-with-modules? #t) (loop (cdr l) input output ir?))           ; docs/SIDE-MODULES.md
          ((and (string=? (car l) "--base") (pair? (cdr l))) (set! wasm-side-module (cadr l)) (loop (cddr l) input output ir?))    ; a module for it; R7RS only
          ((string=? (car l) "--no-function-names") (set! wasm-function-names? #f) (loop (cdr l) input output ir?))
          ((string=? (car l) "--small") (use-small-code!) (loop (cdr l) input output ir?))
          ((and (string=? (car l) "--path-map") (pair? (cdr l))) (add-path-map! (cadr l)) (loop (cddr l) input output ir?))
          ((string=? (car l) "--short-backtraces") (set! short-backtraces? #t) (loop (cdr l) input output ir?))
          ((and (string=? (car l) "--keep") (pair? (cdr l)))      ; a file of names, one on each line
           (set! names-to-keep (map string->symbol (remove (lambda (s) (string=? s "")) (map string-trim (string-split (read-file (cadr l)) #\newline)))))
           (loop (cddr l) input output ir?))
          ((string=? (car l) "--ir") (loop (cdr l) input output #t))
          ((string=? (car l) "--steps") (set! steps? #t) (set! always-safe? #t) (for-each (lambda (p) (apply add-runtime-procedure! p)) step-procedures)
           (loop (cdr l) input output ir?))
          ((string=? (car l) "--replay-build") (set! count-tests? #t) (loop (cdr l) input output ir?))
          ((string=? (car l) "--explain") (set! spec-explain? #t) (loop (cdr l) input output ir?))
          ((string=? (car l) "--r7rs") (set! compiler-language 'r7rs-strict) (loop (cdr l) input output ir?))    ; pure R7RS; only for the compiler for R7RS
          ((string=? (car l) "--gambit") (set! compiler-language 'r7rs-gambit) (loop (cdr l) input output ir?))   ; only the compiler for R7RS
          ((string=? (car l) "--no-eval") (set! no-eval? #t) (loop (cdr l) input output ir?))   ; only the compiler for R7RS
          ((string=? (car l) "--strict") (set! strict? #t) (loop (cdr l) input output ir?))
          ((string=? (car l) "--safe") (set! always-safe? #t) (loop (cdr l) input output ir?))
          ((string=? (car l) "--source") (set! include-source? #t) (loop (cdr l) input output ir?))
          (else (loop (cdr l) (car l) output ir?)))))

;; Output must not depend on what the system running us has already generated.
(set! %gensym-count 0)
