;;; lazy-eval.scm -- --lazy-eval: eval, load and environments as one procedure, %eval-unit, which the back end for WebAssembly puts into a file of
;;; its own (docs/SIDE-MODULES.md). The rest of the program is compiled as with --no-eval. So the procedure may use of the program only what it
;;; can use without changing that: the variables that the program assigns, or computes, and the procedures that it already uses as values. Of all
;;; other procedures that eval may ask for, it has a copy of its own, a local variable. It puts them into the values of their symbols when it
;;; runs; the symbols it makes then, so that their names are in its file.
;; library, theirs: the definitions of the libraries; program: what runs in the program itself; evaluator: the items of eval.scm; contain: what
;; tells it about the program; names: the variables of the libraries that it may be asked for; own: those of the program, which stay there
;; because they are named here. The result: the definition of %eval-unit.
;;
;; %eval-unit must not have many variables: a function of WebAssembly takes no more than 1000 parameters, and procedures that call each
;; other are given what they need, and what is kept while memory is asked for is given to a function. So all that it has is in one vector, and
;; what has to run is in a chain of small procedures, each of which calls the next.
(define (lazy-eval-item library theirs program evaluator contain names own)
  (define definitions (make-table))      ; name -> the items that define it, the last one first
  (define reached (make-table))          ; name -> #t: the program has it
  (define as-value (make-table))         ; name -> #t: the program uses it other than by calling it
  (define assigned (make-table))         ; name -> #t: somebody assigns it
  (define locals (make-table))           ; name -> variable of %eval-unit, or its place in `vector'
  (define vars (new-var 'variables))
  (define places 0)
  (define lambdas '())                   ; its bindings, the last one first
  (define others '())                    ; all that runs, in order, the last one first
  (define symbols (make-table))          ; symbol -> its number: the unit makes them all at once, into one vector
  (define symbol-names '())              ; the last one first
  (define symbol-vector (new-var 'symbols))
  (define constants '())                 ; (place . datum as encoded) of those that mention symbols
  (define (lambda-item? x) (and (pair? x) (eq? (car x) 'lambda)))
  (define (note-assigned! x)
    (when (pair? x)
      (if (eq? (car x) 'set-global!) (table-set! assigned (cadr x) #t))
      (for-each-core note-assigned! x)))

  (define (visit x)                      ; what the program has
    (when (pair? x)
      (case (car x)
        ((global) (need! (cadr x)) (table-set! as-value (cadr x) #t))
        ((set-global!) (need! (cadr x)) (visit (caddr x)))
        ((call) (if (and (pair? (cadr x)) (eq? (car (cadr x)) 'global)) (need! (cadr (cadr x))) (visit (cadr x)))
                (for-each visit (cddr x)))
        (else (for-each-core visit x)))))
  (define (need! name)
    (when (not (table-ref reached name #f))
      (table-set! reached name #t)
      (for-each (lambda (i) (visit (caddr i))) (table-ref definitions name '()))))

  (define (shared? name)
    (or (not (table-ref definitions name #f))
        (string-prefix? "literal:" (symbol->string name))
        (and (table-ref reached name #f)
             (or (table-ref assigned name #f) (table-ref as-value name #f)
                 (not (every (lambda (i) (lambda-item? (caddr i))) (table-ref definitions name '())))))))

  (define (new-local! name)              ; a place in the vector
    (set! places (+ places 1))
    (table-set! locals name (- places 1))
    (- places 1))
  (define (value-of l) (list 'prim 'vector-ref vars (list 'quote l)))
  (define (store l e) (list 'prim 'vector-set! vars (list 'quote l) e))
  (define (define-local! l value)        ; the copy first: what it needs comes before it among what runs
    (let ((value (copy value (make-identities))))
      (if (lambda-item? value)
          (set! lambdas (cons (store l value) lambdas))
          (set! others (cons (store l value) others)))))
  (define (local name)                   ; where it is, or #f: it is the program's
    (or (table-ref locals name #f)
        (if (shared? name) #f
            (let* ((items (reverse (table-ref definitions name '())))
                   (l (new-local! name)))
              (define-local! l (caddr (car items)))
              (for-each (lambda (i) (set! others (cons (store l (copy (caddr i) (make-identities))) others))) (cdr items))
              l))))

  (define (has-symbol? d)
    (cond ((symbol? d) (eq? d (string->symbol (symbol->string d))))
          ((pair? d) (or (has-symbol? (car d)) (has-symbol? (cdr d))))
          ((vector? d) (any has-symbol? (vector->list d)))
          (else #f)))
  (define (global name) (let ((l (local name))) (if l (value-of l) (list 'global name))))
  (define (symbol-number d)
    (or (table-ref symbols d #f)
        (let ((n (length symbol-names)))
          (set! symbol-names (cons (symbol->string d) symbol-names))
          (table-set! symbols d n)
          n)))
  (define (encoded d)                    ; as lib/r7rs/eval-constants.scm reads it
    (cond ((symbol? d) (vector (symbol-number d)))
          ((pair? d) (cons (encoded (car d)) (encoded (cdr d))))
          ((vector? d) (vector #f (encoded (vector->list d))))
          (else d)))
  (define (datum d)                      ; an expression for the constant d, which mentions symbols
    (cond ((symbol? d) (list 'prim 'vector-ref symbol-vector (list 'quote (symbol-number d))))
          ((not (has-symbol? d)) (list 'quote d))
          (else (set! places (+ places 1))
                (set! constants (cons (cons (- places 1) (encoded d)) constants))
                (value-of (- places 1)))))

  (define (copy x env)                   ; env: variable -> its new one
    (define (bound v) (let ((new (copy-var v))) (identity-set! env v new) new))
    (define (again e) (copy e env))
    (cond ((not (pair? x)) (identity-ref env x x))
          (else
           (case (car x)
             ((quote) (if (has-symbol? (cadr x)) (datum (cadr x)) x))
             ((global) (global (cadr x)))
             ((set-global!) (let ((l (local (cadr x))))
                              (if l (store l (again (caddr x))) (list 'set-global! (cadr x) (again (caddr x))))))
             ((set-local!) (list 'set-local! (again (cadr x)) (again (caddr x))))
             ((let letrec)
              (let* ((inits (if (eq? (car x) 'let) (map (lambda (b) (again (cadr b))) (cadr x)) #f))
                     (vars (map (lambda (b) (bound (car b))) (cadr x)))
                     (inits (or inits (map (lambda (b) (again (cadr b))) (cadr x)))))
                (list (car x) (map list vars inits) (again (caddr x)))))
             ((lambda) (match x (('lambda name params rest? body source)
                                 (let ((params (map bound params)))
                                   (list 'lambda name params rest? (again body) source)))))
             ((prim hint) (cons (car x) (cons (cadr x) (map again (cddr x)))))
             (else (cons (car x) (map again (cdr x))))))))

  (define steps '())                     ; the procedures of the chain, made
  (define (procedure name body) (list 'lambda name '() #f body (cons #f #f)))
  (define (chain! statements)            ; a procedure that does them all, in groups, and calls the next: the expression that starts them
    (let loop ((groups (reverse (grouped statements 32))) (next (list 'quote #f)))
      (if (null? groups) next
          (let ((l (begin (set! places (+ places 1)) (- places 1))))
            (set! steps (cons (store l (procedure '%eval-step (make-begin (append (car groups) (list next))))) steps))
            (loop (cdr groups) (list 'call (value-of l)))))))
  (define (grouped l n)
    (if (null? l) '()
        (let ((k (min n (length l))))
          (cons (list-head l k) (grouped (list-tail l k) n)))))
  (for-each (lambda (i) (if (eq? (car i) 'define) (table-set! definitions (cadr i) (cons i (table-ref definitions (cadr i) '())))))
            (append library theirs))
  (for-each (lambda (i) (note-assigned! (if (eq? (car i) 'define) (caddr i) i))) (append library theirs program evaluator))
  ;; What the program has: what runs of it, and of the libraries what that needs.
  (for-each (lambda (i) (visit (if (eq? (car i) 'define) (caddr i) i))) program)
  (for-each (lambda (i) (cond ((not (eq? (car i) 'define)) (visit i))
                              ;; (define x y) is no reason: y is a variable that `without-unused' finds constant, and drops x with it.
                              ((not (and (pair? (caddr i)) (eq? (car (caddr i)) 'global))) (if (not (droppable? (caddr i))) (need! (cadr i))))))
            theirs)
  ;; eval.scm's own variables are local ones, all of them.
  (for-each (lambda (i) (if (and (eq? (car i) 'define) (not (table-ref locals (cadr i) #f))) (new-local! (cadr i))))
            evaluator)
  (for-each (lambda (i)
              (if (eq? (car i) 'define)
                  (define-local! (table-ref locals (cadr i) #f) (caddr i))
                  (let ((e (copy i (make-identities))))
                    (set! others (cons e others)))))
            evaluator)
  (let* (;; A variable that is the program's is named here all the same, which keeps it there: `reached' counts what later passes drop.
         ;; The program may evaluate before it has defined all its variables, so they are read without the check (src/declare.scm).
         (register (map (lambda (name)
                          (let ((value (global name)))
                            (list 'prim 'set-symbol-value! (datum name)
                                  (if (eq? (car value) 'global) (list 'begin '(prim %unchecked) value) value))))
                        ;; (some of the internal names are procedures of the runtime, without a definition)
                        (append (filter (lambda (name) (or (table-ref definitions name #f) (memq name r7rs-internal-names))) names) own)))
         (contain (copy contain (make-identities)))
         (entries '(r7:eval r7:load r7:environment r7:interaction-environment r7:scheme-report-environment r7:null-environment))
         ;; eval, load and the environments themselves: the program's, if it has them.
         (enter (map (lambda (name)
                       (let ((symbol (datum name)))
                         (list 'if (list 'prim 'symbol-bound? symbol) (list 'quote #f)
                               (list 'prim 'set-symbol-value! symbol (global name)))))
                     entries))
         (result (cons 'call (cons (global 'vector) (map global entries))))
         ;; These run before there is a vector, so they are the program's.
         (make-constants
          (list 'call (global '%eval-constants!) vars symbol-vector
                (list 'quote (list->vector (map car constants)))
                (list 'quote (list->vector (map cdr constants)))))
         (to-symbol '(global string->symbol))
         (to-list '(global vector->list))
         (to-vector '(global list->vector))
         (map-of '(global map))
         (make '(global make-vector))
         (make-symbols (list 'set-local! symbol-vector
                             (list 'call to-vector
                                   (list 'call map-of to-symbol
                                         (list 'call to-list (list 'quote (list->vector (reverse symbol-names))))))))
         (run (chain! (append (reverse others) register)))
         ;; The procedures of the program are made first, and need nothing but the two vectors; also they are made in groups, by procedures.
         (made (chain! (reverse lambdas)))
         (make-variables (list 'set-local! vars (list 'call make (list 'quote places) (list 'quote #f))))
         (body (make-begin (append (list make-symbols make-variables) (reverse steps) (list made make-constants run contain) enter (list result))))
         (whole (list 'let (list (list symbol-vector void-constant)) (list 'let (list (list vars void-constant)) body)))
         (source (cons #f #f)))
    (set! wasm-lazy-unit "%eval")
    (identity-set! gambit-unit-of source wasm-lazy-unit)
    (list 'define '%eval-unit (list 'lambda '%eval-unit '() #f (list 'lambda '%eval-set-up '() #f whole (cons #f #f)) source))))
