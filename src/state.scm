;; Several compilations in one process. The state of the compiler is in its global variables. So a compilation that is not the only one brings its own
;; values for them: they are put in place when it starts, or goes on, and taken away when it stops (`within-state'). The rest of the compiler knows nothing of
;; that, and is not any slower. Two cannot run at the same time: see `%expanding' in lib/r7rs/environments.scm, which is a lock.
;;
;; Which variables? Nobody has to remember to register them: when the compiler is compiled, this macro reads its files, and finds all global variables that some
;; procedure assigns, and those that start with a table. The files are those that `main' includes, but `others' are not for compiling: they may only assign
;; variables of the first. `more' are variables of the library.
;; (compiler-state directory main others more) defines (compiler-variables), a vector of values; (set-compiler-variables! v); and compiler-tables, a list of those tables
;; whose variables nobody assigns.
(define-macro (compiler-state directory main others more)
  (define (forms file) (read-from-string (read-file (string-append directory file))))
  (define (names-in x) (cond ((pair? x) (append (names-in (car x)) (names-in (cdr x)))) ((symbol? x) (list x)) (else '())))
  (define defined
    (append-map (lambda (x) (match x (('include file) (if (or (string-prefix? "../" file) (member file others)) '() (list file))) (_ '()))) (forms main)))
  (define (mentions? name x) (memq name (names-in x)))
  (define assigned (make-table))
  (define (definitions body)
    (append-map (lambda (x) (if (and (pair? x) (eq? (car x) 'define) (pair? (cdr x))) (if (pair? (cadr x)) (list (caadr x)) (list (cadr x))) '())) (if (list? body) body '())))
  (define (walk-body l bound) (let ((bound (append (definitions l) bound))) (walk-all l bound)))
  (define (walk-all l bound) (when (pair? l) (walk (car l) bound) (walk-all (cdr l) bound)))
  ;; Local variables may have the names of global ones.
  (define (walk x bound)
    (match x
      (('quote . _) #f)
      (('set! (? symbol? name) e) (if (not (memq name bound)) (table-set! assigned name #t)) (walk e bound))
      (('define (name . parameters) . body) (walk-body body (append (names-in parameters) bound)))
      (('lambda parameters . body) (walk-body body (append (names-in parameters) bound)))
      (('let (? symbol? name) (? list? bindings) . body) (walk (cons* 'let bindings body) (cons name bound)))
      (((? (lambda (s) (memq s '(let let* letrec do))) _) (? list? bindings) . body)
       (walk-all bindings bound)
       (walk-body body (append (append-map (lambda (b) (if (pair? b) (names-in (car b)) '())) bindings) bound)))
      (('match e . clauses) (walk e bound) (for-each (lambda (c) (walk-body (cdr c) (append (names-in (car c)) bound))) clauses))
      ((_ . _) (walk-all x bound))
      (_ #f)))
  (define ours (append-map forms defined))
  (for-each (lambda (x) (walk x '())) (append ours (append-map forms others)))
  (let* ((names (delete-duplicates (append-map (lambda (x) (match x (('define (name . _) . _) (list name)) (('define name . _) (list name)) (_ '()))) ours)))
         (variables (append more (filter (lambda (n) (table-has? assigned n)) names)))
         (tables (append-map (lambda (x)
                               (match x
                                 (('define (? symbol? name) e) (if (and (not (table-has? assigned name)) (or (mentions? 'make-table e) (mentions? 'make-identities e))) (list name) '()))
                                 (_ '())))
                             ours)))
    `(begin
       (define (compiler-variables) (vector ,@variables))
       (define (set-compiler-variables! v) ,@(map (lambda (n i) `(set! ,n (vector-ref v ,i))) variables (iota (length variables))))
       (define compiler-tables (filter (lambda (x) (or (table? x) (identity-table? x))) (list ,@tables))))))

;; What a compilation has while it is not running: values, and the contents of the tables, in other tables; and the symbols that it has given values,
;; ((symbol . value) ...), the last one first, as those of libraries that run while a program is expanded. While it runs, this is what the others had.
(define-record state variables tables symbols steps)      ; steps: a number for src/compiler.scm
(define (same-contents x)
  (cond ((table? x) (table-copy x))
        ((identity-table? x) (make-identity-table (vector-copy (identity-table-index x)) (vector-copy (identity-table-keys x)) (vector-copy (identity-table-values x))
                                                  (identity-table-count x) (identity-table-collections x)))
        (else x)))
(define (new-state-from variables tables symbols)
  (make-state (list->vector (map same-contents (vector->list variables))) (map same-contents tables) (map (lambda (e) (cons (car e) (cdr e))) symbols) 0))
(define (copy-state s) (new-state-from (state-variables s) (state-tables s) (state-symbols s)))

(define (exchange-contents! a b)
  (define (swap! get set) (let ((x (get a))) (set a (get b)) (set b x)))
  (cond ((table? a)
         (swap! hash-table-entries set-hash-table-entries!) (swap! hash-table-index set-hash-table-index!)
         (swap! hash-table-used set-hash-table-used!) (swap! hash-table-count set-hash-table-count!))
        (else
         (swap! identity-table-index set-identity-table-index!) (swap! identity-table-keys set-identity-table-keys!) (swap! identity-table-values set-identity-table-values!)
         (swap! identity-table-count set-identity-table-count!) (swap! identity-table-collections set-identity-table-collections!))))
(define (exchange-value! e)
  (let ((now (symbol-value (car e)))) (set-symbol-value! (car e) (cdr e)) (set-cdr! e now)))
(define (exchange-state! s)
  (let ((variables (compiler-variables)))
    (set-compiler-variables! (state-variables s))
    (set-state-variables! s variables)
    (for-each exchange-contents! compiler-tables (state-tables s))))

;; The symbols that get a value while a compilation runs, with what they had before; #f if none does.
(define symbols-given #f)
(define (note-symbol! name)
  (if symbols-given (set! symbols-given (cons (cons name (if (symbol-bound? name) (symbol-value name) #f)) symbols-given))))

;; The value of (thunk) in this state, which is changed by it. Variables that are made later, elsewhere, are newer than all here.
(define (within-state s thunk)
  (define (leave!)
    (let ((newest var-counter))
      (set-state-symbols! s symbols-given)
      (for-each exchange-value! symbols-given)
      (set! symbols-given #f)
      (exchange-state! s)
      (set! var-counter (max var-counter newest))))
  (%expanding
   (lambda ()
     (exchange-state! s)
     (for-each exchange-value! (reverse (state-symbols s)))
     (set! symbols-given (state-symbols s))
     (let ((value (try thunk (lambda (c) (leave!) (r7:raise c)))))
       (leave!)
       value))))
