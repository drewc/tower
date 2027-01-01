;; The main program of Gerbil's compiler as WebAssembly, which starts from a checkpoint (runtime/wasm/snapshot.mjs, built with --snapshot):
;; gxc-start.scm script argument ...   It runs the script as start.scm does, but what comes before the script, the expander and what a first
;; compilation reads, is saved and need not be done again.
(define start#main
  (lambda ignored
    (gerbil-load-expander!)
    (eval '(define-alias ##begin begin))   ; as in src/gerbil/boot/gerbil-boot.scm
    (let ((warm (get-environment-variable "TOWER_GXC_WARM")))        ; a script that compiles a little, for the checkpoint to have it done
      (if warm                           ; checkpoint or none, so what is written later is the same
          (with-exception-catcher (lambda (e) #f) (lambda () (load warm)))))       ; where it cannot write, it goes on without
    (##gc)                                 ; what is saved is what is alive
    (if (= (%gambit-checkpoint) 1) (start#restored!))
    (let ((line (command-line)))
      (load (cadr line)))))
;; ---- The names in what is compiled depend on the module, not on what the process has done before (gxc/pool.mjs compiles with several): a script
;; says which module it compiles next, and its names count from the same number. The optimizer forgets what it has read of other modules' effects,
;; which it would use for any module that comes after: what is made of a module depends on what that one imports, and on nothing else. What is loaded for it has a range of its own, told by the last two
;; parts of its name, so that it is the same whenever it is loaded and wherever the files are; names made while loading are written into what uses them.
(define start#target #f)
(define (start#begin-module! path)
  (set! start#target path)
  (gxc#current-compile-optimizer-info #f)
  (%gambit-gensym-count 100000))
(define (start#range path)
  (let* ((s (if (string? path) path (object->string path)))
         (up (path-strip-directory (path-strip-trailing-directory-separator (path-directory s))))
         (name (path-strip-extension (path-strip-directory s))))
    (+ 10000000 (* 10000 (modulo (string=?-hash (string-append up "/" name)) 1000000)))))
(define (start#apart name load)
  (lambda args
    (if (equal? (car args) start#target)
        (apply load args)
        (let ((count (%gambit-gensym-count)))
          (%gambit-gensym-count (start#range (name (car args))))
          (call-with-values (lambda () (apply load args))
            (lambda results (%gambit-gensym-count count) (apply values results)))))))
(set! gx#core-import-module__% (start#apart values gx#core-import-module__%))
(set! gx#core-import-module__0 (start#apart values gx#core-import-module__0))
;; a module's code is run when something first needs it
(set! gx#core-eval-module (start#apart (lambda (m) (if (gx#module-context? m) (gx#expander-context-id m) m)) gx#core-eval-module))
;; The context of another phase is made when something first shifts to it, and then kept, by contexts that outlive the module: whichever module of a process is first would take numbers for them that
;; no other takes. They are numbered apart.
(define start#phases 9000000000000)
(define (start#numbered-apart make)
  (lambda args
    (let ((count (%gambit-gensym-count)))
      (%gambit-gensym-count start#phases)
      (let ((made (apply make args)))
        (set! start#phases (%gambit-gensym-count))
        (%gambit-gensym-count count)
        made))))
(set! gx#core-context-shift-alloc (start#numbered-apart gx#core-context-shift-alloc))
;; What every module is optimized with first, the tables of the builtins and of the runtime, is loaded once, and each module gets a copy: it is the same for all, and loading it again was an eighth
;; of the whole work. It is in the checkpoint. Its names are numbered apart, as what comes after must not tell whether it was loaded just now.
(define start#builtin #f)
(define start#methods '())                           ; the method tables of its classes, which declarations change in place, as they were
(define (start#table-copy! to from) (hash-clear! to) (hash-for-each (lambda (k v) (hash-put! to k v)) from))
(define (start#method-tables info)
  (let ((found '()))
    (hash-for-each (lambda (k v) (if (gxc#!class? v) (let ((t (gxc#!class-method-table v))) (if (and t (not (assq t found))) (set! found (cons (cons t (hash-copy t)) found))))))
                   (gxc#optimizer-info-classes info))
    found))
(define start#tables
  (list (cons gxc#optimizer-info-type gxc#optimizer-info-type-set!) (cons gxc#optimizer-info-classes gxc#optimizer-info-classes-set!) (cons gxc#optimizer-info-ssxi gxc#optimizer-info-ssxi-set!)
        (cons gxc#optimizer-info-methods gxc#optimizer-info-methods-set!) (cons gxc#optimizer-info-nominal-types gxc#optimizer-info-nominal-types-set!)
        (cons gxc#optimizer-info-rigid-parameters gxc#optimizer-info-rigid-parameters-set!) (cons gxc#optimizer-info-case-dispatch gxc#optimizer-info-case-dispatch-set!)
        (cons gxc#optimizer-info-fixed-entries gxc#optimizer-info-fixed-entries-set!) (cons gxc#optimizer-info-inference-rules gxc#optimizer-info-inference-rules-set!)
        (cons gxc#optimizer-info-predicates gxc#optimizer-info-predicates-set!) (cons gxc#optimizer-info-higher-order-summaries gxc#optimizer-info-higher-order-summaries-set!)
        (cons gxc#optimizer-info-structural-families gxc#optimizer-info-structural-families-set!) (cons gxc#optimizer-info-component-operations gxc#optimizer-info-component-operations-set!)))
(define (start#core? ctx)
  (let* ((id (symbol->string (gx#expander-context-id ctx))) (under? (lambda (p) (and (>= (string-length id) (string-length p)) (string=? (substring id 0 (string-length p)) p)))))
    (or (under? "gerbil/runtime") (under? "gerbil/core"))))
(define (start#once load)
  (lambda (ctx)
    (let ((info (gxc#current-compile-optimizer-info)))
      (cond ((or (start#core? ctx) (> (hash-length (gxc#optimizer-info-ssxi info)) 0)) (load ctx))
            (start#builtin (for-each (lambda (t table) ((cdr t) info (hash-copy table))) start#tables start#builtin)
                           (for-each (lambda (p) (start#table-copy! (car p) (cdr p))) start#methods))
            (else (let ((count (%gambit-gensym-count)))
                    (%gambit-gensym-count 8000000000000)
                    (load ctx)
                    (%gambit-gensym-count count)
                    (set! start#builtin (map (lambda (t) (hash-copy ((car t) info))) start#tables))
                    (set! start#methods (start#method-tables info))))))))
(set! gxc#optimizer-load-builtin-ssxi (start#once gxc#optimizer-load-builtin-ssxi))
;; Where the program goes on, the directory, the environment and the arguments are those of the new process
(define (start#restored!)
  (%gambit-restored!)
  (set-load-path!
   (let ((user (path-expand "lib" (gerbil-path))) (library (path-expand "lib" (gerbil-home)))
         (more (getenv "GERBIL_LOADPATH" #f)))
     (let ((usual (if (getenv "GERBIL_BUILD_PREFIX" #f) (list library) (list user library))))
       (if more
           ;; Windows separates with a semicolon, and has colons in its paths
           (append (filter (lambda (x) (not (string=? x ""))) (string-split more (if (or (memv #\; (string->list more)) (and (> (string-length more) 1) (char=? (string-ref more 1) #\:))) #\; #\:))) usual)
           usual)))))
