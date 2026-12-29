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
  (write-string "usage: tower program.scm [-o program.c] [--library dir/] [--ir] [--source] [--explain] [--strict] [--safe]\n" stderr)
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
           (let* ((program (compile input compile-file report))
                  (port (if output (or-exit report (lambda () (open-output-file output))) stdout)))
             (cond (ir? (write-ir program port))
                   (wasm? (wasm-generate program port) (or-exit report (lambda () (js-write-file output))))
                   (else (generate-c program port)))
             (close-output-port port)))
          ((and (string=? (car l) "-o") (pair? (cdr l))) (loop (cddr l) input (cadr l) ir?))
          ((and (string=? (car l) "--library") (pair? (cdr l)))
           (set! library-directory (cadr l)) (loop (cddr l) input output ir?))
          ((string=? (car l) "--repl") (set! always-safe? #t) (start-repl (cdr l)))
          ((and (assoc (car l) commands) (pair? (cdr l)))
           (if (string=? (car l) "--debug") (set! always-safe? #t))
           ((cdr (assoc (car l) commands)) (cadr l) (cddr l)))
          ((string=? (car l) "--wasm") (set! wasm? #t) (set! host-target 'wasm) (loop (cdr l) input output ir?))
          ((string=? (car l) "--ir") (loop (cdr l) input output #t))
          ((string=? (car l) "--steps") (set! steps? #t) (set! always-safe? #t) (for-each (lambda (p) (apply add-runtime-procedure! p)) step-procedures)
           (loop (cdr l) input output ir?))
          ((string=? (car l) "--replay-build") (set! count-tests? #t) (loop (cdr l) input output ir?))
          ((string=? (car l) "--explain") (set! spec-explain? #t) (loop (cdr l) input output ir?))
          ((string=? (car l) "--r7rs") (set! compiler-language 'r7rs-strict) (loop (cdr l) input output ir?))    ; pure R7RS; only for the compiler for R7RS
          ((string=? (car l) "--strict") (set! strict? #t) (loop (cdr l) input output ir?))
          ((string=? (car l) "--safe") (set! always-safe? #t) (loop (cdr l) input output ir?))
          ((string=? (car l) "--source") (set! include-source? #t) (loop (cdr l) input output ir?))
          (else (loop (cdr l) (car l) output ir?)))))

;; Output must not depend on what the system running us has already generated.
(set! %gensym-count 0)
