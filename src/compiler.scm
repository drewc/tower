;; (tower ast), (tower ir) and (tower compiler): the compiler for the programs that it runs. docs/COMPILER-LIBRARY.md is the manual.
;;
;; A program that is being compiled is a value here: what there is after some stage, what is left to do, and the state of the compiler. Between two stages the compiler
;; does not run, so a pass of somebody else is ordinary code: it may print, fail, or compile something itself.

(define-record compilation
  stage         ; one of `stages' in src/compile.scm
  data          ; what there is, as that file says; perhaps others have changed it
  given         ; what the compiler had made
  rest          ; what is left to do: a procedure of the data; #f if this was not made from source
  state         ; for that: see src/state.scm
  steps         ; how many steps this state has done
  origin)       ; the compilation at the stage before, or the source

(compiler-state "src/" "r7rs-main.scm"
  ("profile.scm" "editor.scm" "repl.scm" "cfg.scm" "apropos.scm" "debugger.scm" "replay.scm" "r7rs-repl.scm" "r7rs-apropos.scm" "driver.scm" "state.scm" "compiler.scm"
   "../lib/r7rs/environments.scm")
  (%gensym-count %labels-read? %exact-syntax?))

;; What a new compiler has, with the options of this one; from before it has done anything.
(define first-state #f)
(set! before-command (lambda () (set! first-state (new-state-from (compiler-variables) compiler-tables '()))))

;; ---- From stage to stage ----------------------------------------------------------------------------------

(define (next-stop c)
  (define state (compilation-state c))
  (define steps (+ 1 (state-steps state)))
  (define (stop name x rest) (make-compilation name x x rest state steps c))
  (set-state-steps! state steps)
  (within-state state (lambda () (set! stage stop) ((compilation-rest c) (compilation-data c)))))
(define (first-stop source)              ; a file, or a list of forms
  (define (start source) (set! for-executable? #t) (compile-r7rs-separate source))
  (let ((c (next-stop (make-compilation #f source source start (copy-state first-state) 0 #f)))) (set-compilation-origin! c source) c))
(define (with-data c data)
  (make-compilation (compilation-stage c) data (compilation-given c) (compilation-rest c) (compilation-state c) (compilation-steps c) (compilation-origin c)))
(define (without-source stage data) (make-compilation stage data '() #f #f 0 #f))

(define (compilation-from source)
  (cond ((text? source) (first-stop (text->utf8 source)))
        ((list? source) (first-stop source))
        ((not (compilation? source)) (error "a program is the name of a file, a list of forms, or what compile-to has made; not" source))
        ((not (compilation-rest source)) ; an empty program, with this in the place of what there is
         (let loop ((c (first-stop '((import (scheme base))))))
           (if (eq? (compilation-stage c) (compilation-stage source)) (checked "this program" (in-place-of c source (compilation-data source))) (loop (next-stop c)))))
        ((= (compilation-steps source) (state-steps (compilation-state source))) (checked "this program" (in-place-of source source (compilation-data source))))
        (else (checked "this program" (renewed source)))))

;; Each step changes the state, and what is written into variables. So for a program that has gone on already, all steps before this one are done again,
;; with what others had made of them, but without calling the others.
(define (renewed c)
  (define before (compilation-origin c))
  (define new (if (compilation? before) (next-stop (renewed before)) (first-stop before)))
  (if (not (equal? (stage->data (compilation-stage c) (compilation-given c)) (stage->data (compilation-stage c) (compilation-given new))))
      (error "the source has changed since this program was made from it:" before))
  (in-place-of new c (compilation-data c)))

;; The compilation c, going on with data. A variable or label in it that `old' was given is the one with the same number that c was given. The others are of
;; somebody else: c gets new ones, with a new number if there is one like this already.
(define (in-place-of c old data)
  (define (numbered x) (if (var? x) (var-id x) (label-id x)))
  (define (for-each-name f x)
    (cond ((pair? x) (if (not (eq? (car x) 'quote)) (let loop ((x x)) (if (pair? x) (begin (for-each-name f (car x)) (loop (cdr x))) (for-each-name f x)))))
          ((or (var? x) (label? x)) (f x))))
  (define ours (make-table))             ; number -> variable or label
  (define theirs (make-table))           ; what `old' was given
  (define replaced (make-identities))
  (define (replacement x)
    (define n (numbered x))
    (if (eq? (table-ref theirs n #f) x) (table-ref ours n x)
        (let ((n (if (table-has? ours n) (begin (set! var-counter (+ var-counter 1)) var-counter) n)))
          (define new (if (var? x) (make-var (var-name x) n 0 0 #f #f #f #f) (make-label (label-name x) n 0 #f (label-line x))))
          (table-set! ours n new)
          new)))
  (define (replace x)
    (cond ((pair? x)
           (if (eq? (car x) 'quote) x
               (let ((a (replace (car x))) (d (replace (cdr x)))) (if (and (eq? a (car x)) (eq? d (cdr x))) x (cons a d)))))
          ((or (var? x) (label? x)) (or (identity-ref replaced x #f) (let ((new (replacement x))) (identity-set! replaced x new) new)))
          (else x)))
  (for-each-name (lambda (x) (table-set! ours (numbered x) x)) (compilation-given c))
  (for-each-name (lambda (x) (table-set! theirs (numbered x) x)) (compilation-given old))
  (with-data c
    (within-state (compilation-state c)
      (lambda ()
        (for-each-name (lambda (x) (set! var-counter (max var-counter (numbered x)))) data)
        (let ((data (replace data)))
          ;; Variables of others that hold flonums; it does no harm to say so again.
          (if (eq? (compilation-stage c) 'ir) (for-each (lambda (p) (if (eq? (car p) 'proc) (for-each (lambda (x) (set-var-info! x #t)) (list-ref (list-ref p 6) 4)))) (cddr data)))
          data)))))

;; ---- Passes of others ------------------------------------------------------------------------------------------

;; passes: ((after stage procedure ...) ...). The checker runs after each procedure, and an error says which one it was.
(define (check-passes passes)
  (for-each (lambda (p) (if (not (and (list? p) (> (length p) 1) (eq? (car p) 'after) (memq (cadr p) stages) (every procedure? (cddr p))))
                            (error "a pass is (after stage procedure ...), with a stage of (core optimized lowered ir); not" p)))
            passes))
(define (with-passes c passes)
  (fold-left with-pass c (append-map cddr (filter (lambda (p) (eq? (cadr p) (compilation-stage c))) passes))))
(define (with-pass c pass)
  (define state (compilation-state c))
  (define before var-counter)
  (define who (string-append "the pass " (%brief (%without-prefix (label-of pass)) 60)))
  (set! var-counter (within-state state (lambda () var-counter)))      ; so its variables have the same numbers whatever was compiled before
  (let* ((there (without-source (compilation-stage c) (compilation-data c))) (new (pass there)))
    (set! var-counter (max var-counter before))
    (cond ((eq? new there) c)
          ((not (and (compilation? new) (eq? (compilation-stage new) (compilation-stage c))))
           (error (string-append (whose who c) "it has to return a program at this stage, not") new))
          (else (checked who (in-place-of c c (compilation-data new)))))))
(define (whose who c) (string-append who ", after " (symbol->string (compilation-stage c)) ": "))
(define (checked who c)                  ; c, or an error that says who has made it
  (try (lambda () (check-compilation c))
       (lambda (e) (r7:raise (if (condition? e) (make-condition 'error (string-append (whose who c) (condition-message e)) (condition-irritants e)) e))))
  c)
(define (check-compilation c)
  (define data (compilation-data c))
  (within-state (compilation-state c)
    (lambda ()
      (case (compilation-stage c)
        ((core optimized) (check-core data))
        (else
         (let ((report (open-output-string)))
           (try (lambda () (check-program (if (eq? (compilation-stage c) 'lowered) (cons 'program (cons '() (map with-flonum-variables data))) data) report))
                (lambda (e) (error (string-append (string-trim (get-output-string report)) (if (string=? (get-output-string report) "") (condition->string e) "")))))))))))

;; ---- (tower compiler) -----------------------------------------------------------------------------------------

(define (reach wanted source passes)     ; the compilation at this stage
  (check-passes passes)
  (let loop ((c (with-passes (compilation-from source) passes)))
    (cond ((eq? (compilation-stage c) wanted) c)
          ((memq wanted (memq (compilation-stage c) stages)) (loop (with-passes (next-stop c) passes)))
          (else (error (string-append "this program is past the stage " (symbol->string wanted) " already: it is at") (compilation-stage c))))))

;; f gets the last IR, in the state that belongs to it.
(define (finish source passes f)
  (define c (reach 'ir source passes))
  (within-state (compilation-state c)
    (lambda ()
      (let ((ir ((compilation-rest c) (compilation-data c))))
        (check-program ir)
        (f ir)))))

(define (compile-to wanted source . passes)
  (cond ((eq? wanted 'c) (utf8->text (finish source passes (lambda (ir) (let ((port (open-output-string))) (write-c-to port ir '()) (get-output-string port))))))
        ((memq wanted stages) (reach wanted source passes))
        (else (error "not one of core, optimized, lowered, ir and c:" wanted))))

(define (compile-program-file source target . passes)
  (define output (text->utf8 target))
  (need-c-compiler!)
  (finish source passes
    (lambda (ir)
      (make-executable (lambda parts (if (not (= 0 (%run-command (string-append* (cons (as-bin-tower) parts))))) (error "the C compiler has failed:" (string->symbol output))))
                       ir '() #f output (shared-parts-directory))))
  (void))

(define (check-program-stage c wanted who)
  (if (not (and (compilation? c) (memq (compilation-stage c) wanted))) (error (string-append who ": not a program at one of these stages:") wanted c)))
(define (program-items c) (check-program-stage c '(core optimized) "program-items") (compilation-data c))
(define (program-with-items c items) (check-program-stage c '(core optimized) "program-with-items") (with-data c items))
(define (program-procedures c)
  (check-program-stage c '(lowered ir) "program-procedures")
  (if (eq? (compilation-stage c) 'lowered) (compilation-data c) (remove low? (cddr (compilation-data c)))))
(define (program-procedure c label)
  (or (find (lambda (p) (eq? (cadr p) label)) (program-procedures c)) (error "no such procedure is in this program, or none is left:" label)))
(define (program-with-procedures c procs)
  (check-program-stage c '(lowered ir) "program-with-procedures")
  (with-data c
    (if (eq? (compilation-stage c) 'lowered) procs
        (let ((data (compilation-data c)))
          (cons 'program (cons (filter (lambda (s) (or (pair? (cdr s)) (any (lambda (p) (eq? (cadr p) (cdr s))) procs))) (cadr data)) procs))))))
(define (program-from stage parts)       ; what no source is there for
  (cond ((memq stage '(core optimized lowered)) (without-source stage parts))
        ((eq? stage 'ir) (without-source 'ir (cons 'program (cons '() parts))))
        (else (error "not one of core, optimized, lowered and ir:" stage))))

;; The same text as that of --to. A program that was read can be compiled like one that has been put together.
(define (compilation->data c)
  (if (and (eq? (compilation-stage c) 'ir) (compilation-rest c))
      (within-state (copy-state (compilation-state c)) (lambda () (stage->data 'ir ((compilation-rest c) (compilation-data c)))))
      (stage->data (compilation-stage c) (compilation-data c))))
(define (write-compilation c . port)
  (r7:write-string (utf8->text (with-output-to-string (lambda () (write-data (compilation->data c) (current-output))))) (if (pair? port) (car port) (r7:current-output-port))))
(define (read-compilation stage path)
  (define data (read-data (open-input-string (read-file (text->utf8 path)))))
  (case stage
    ((ir) (without-source 'ir (data->ir (remove low? data))))
    ((core) (without-source 'core (map data->core data)))
    (else (error "only core and ir can be read, not" stage))))

;; What the variable is called that a library of ours exports: (library-variable-named '(scheme write) 'display) is r7:display.
(define (exported-global library name)
  (let ((e (assq name (table-ref library-exports library '()))))
    (if (and e (pair? (cdr e)) (eq? (cadr e) 'global)) (cddr e) (error "no variable of a library that comes with Tower:" library name))))

;; ---- Nodes -------------------------------------------------------------------------------------------------------

;; f for the nodes of one node, or of a whole program
(define (mapper g parts with-parts)
  (lambda (f x) (if (compilation? x) (with-parts x (map (lambda (p) (map-nodes g f p)) (parts x))) (map-nodes g f x))))
(define (visitor g parts)
  (lambda (f x) (if (compilation? x) (for-each (lambda (p) (for-each-node g f p)) (parts x)) (for-each-node g f x))))
(define (data-maker g) (lambda (x) (if (compilation? x) (compilation->data x) (node->data g x))))

;; A string of R7RS is no static data: in the core language it is made when the program runs.
(define (constant-node d)
  (if (text? d) (list 'call '(global utf8->text) (list 'quote (text->utf8 d))) (list 'quote d)))

(define for-variables
  (list (cons 'new-variable new-var) (cons 'variable? (lambda (x) (var? x))) (cons 'variable-name (lambda (v) (var-name v)))))
(define ast-library
  (append (list (cons 'ast-map (mapper core-grammar program-items program-with-items)) (cons 'ast-for-each (visitor core-grammar program-items))
                (cons 'ast->data (data-maker core-grammar)) (cons 'data->ast data->core) (cons 'make-ast-constant constant-node))
          (remove (lambda (p) (eq? (car p) 'make-ast-constant)) (node-procedures core-grammar core-nodes))
          for-variables))
(define ir-library
  (append (list (cons 'ir-map (mapper ir-grammar program-procedures program-with-procedures)) (cons 'ir-for-each (visitor ir-grammar program-procedures))
                (cons 'ir->data (data-maker ir-grammar))
                (cons 'new-label (lambda (name) (new-label name #f))) (cons 'label? (lambda (x) (label? x))) (cons 'label-name (lambda (l) (label-name l))))
          (node-procedures ir-grammar ir-nodes)
          for-variables))
(define compiler-library
  (list (cons 'compile-to compile-to) (cons 'compile-file compile-program-file)
        (cons 'program? (lambda (x) (compilation? x))) (cons 'program-stage (lambda (c) (compilation-stage c))) (cons 'make-program program-from)
        (cons 'program-items program-items) (cons 'program-with-items program-with-items)
        (cons 'program-procedures program-procedures) (cons 'program-procedure program-procedure) (cons 'program-with-procedures program-with-procedures)
        (cons 'write-program write-compilation) (cons 'read-program read-compilation) (cons 'library-global exported-global)))

;; Like (tower host), these libraries are known to the compiler, not to the `eval' of a program. A program finds the procedures by the names of these variables: `provide-eval'.
(define compiler-libraries (list (cons '(tower ast) ast-library) (cons '(tower ir) ir-library) (cons '(tower compiler) compiler-library)))
(define (compiler-global name) (symbol-append 'compiler: name))
(for-each (lambda (l) (table-set! library-exports (car l) (map (lambda (e) (cons (car e) (cons 'global (compiler-global (car e))))) (cdr l)))) compiler-libraries)
(define (provide-compiler!)
  (for-each (lambda (l) (for-each (lambda (e) (set-symbol-value! (compiler-global (car e)) (cdr e))) (cdr l))) compiler-libraries))
