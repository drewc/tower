;; The low level: procedures on untagged words. docs/LOWLEVEL.md is the manual.
;;
;;   (define-primitive (%hash-bytes (p word) (n word)) word body ...)
;;
;; adds an operation to the table of primitives, as if it were built into the back
;; end. The body goes through the same passes as everything else, right here, when
;; the form is met; only the types are assigned by a pass of its own, below, which
;; is also the check: there is nothing to infer, as types follow from the text.

(define-record low-procedure
  name
  params        ; ((name . type) ...)
  result        ; type
  file          ; where it is defined
  vars          ; the parameters as variables
  body)         ; its IR, a tail expression without calls

(define low-procedures (make-table))     ; name -> low-procedure
(define (find-low-procedure op) (table-ref low-procedures op #f))
(define (in-library? file) (string-prefix? "lib/" file))

;; ---- Operations --------------------------------------------------------------------------

;; What an operation means for operands of these types:
;;   (name operands result operation flag ...)
;; Those with several rows have the names that ordinary code uses. Flags are as in
;; prims.scm; `reads`: the value depends on when it is computed.
(define low-operations
  '((+ (word word) word %word+ pure)                  (+ (double double) double %fl+)
    (- (word word) word %word- pure)                  (- (double double) double %fl-)
    (* (word word) word %word* pure)                  (* (double double) double %fl*)
    (%negate (word word) word %word* pure)            (%negate (double double) double %fl*)
    (/ (double double) double %fl/)
    (%fl*alone (double double) double %fl*alone pure) ; a product that no C compiler makes one operation of with a sum: see assign-types
    (quotient (word word) word %word-quotient pure)
    (remainder (word word) word %word-remainder pure)
    (= (word word) test %word= pure)                  (= (double double) test %fl=)
    (< (word word) test %word< pure)                  (< (double double) test %fl<)
    (> (word word) test %word> pure)                  (> (double double) test %fl>)
    (<= (word word) test %word<= pure)                (<= (double double) test %fl<=)
    (>= (word word) test %word>= pure)                (>= (double double) test %fl>=)
    (eq? (word word) test %word= pure)                (eq? (value value) test eq?)
    (unsigned< (word word) test unsigned< pure)
    (bitwise-and (word word) word %word-and pure)
    (bitwise-or (word word) word %word-or pure)
    (bitwise-xor (word word) word %word-xor pure)
    (shift-left (word word) word %word-shift-left pure)
    (shift-right (word word) word %word-shift-right pure)
    (unsigned-shift-right (word word) word unsigned-shift-right pure)
    (flsqrt (double) double %flsqrt)                  (flfloor (double) double %flfloor)
    (word->double (word) double word->double pure)    (double->word (double) word double->word pure)
    (value->word (value) word value->word pure)       (word->value (word) value word->value pure)
    (count-leading-zeros (word) word count-leading-zeros pure)     ; not of 0
    (count-trailing-zeros (word) word count-trailing-zeros pure)
    (wide* (word word) wide wide* pure)               (word->wide (word) wide word->wide pure)      ; all unsigned
    (+ (wide wide) wide %wide+ pure)                  (+ (wide word) wide %wide+word pure)
    (- (wide wide) wide %wide- pure)                  (- (wide word) wide %wide-word pure)
    (< (wide wide) test %wide< pure)
    (low-word (wide) word low-word pure)              (high-word (wide) word high-word pure)
    (shift-left (wide word) wide %wide-shift-left pure) (unsigned-shift-right (wide word) wide %wide-shift-right pure)
    (quotient (wide word) word %wide-quotient pure)   ; it must fit
    (load (word) word load pure reads)                (store! (word word) void store!)
    (store-value! (word word) void store-value!)      ; of what may be a pointer into the heap: the generational collector must know of it
    (load-byte (word) word load-byte pure reads)      (store-byte! (word word) void store-byte!)
    (load-double (word) double load-double pure reads) (store-double! (word double) void store-double!)
    (load-float (word) double load-float pure reads)   (store-float! (word double) void store-float!)    ; 4 bytes; a double outside
    (copy-bytes! (word word word) void copy-bytes!)))

(define (kind-of-result type) (case type ((double) 'flo) ((void) 'none) ((test) 'bool) (else 'any)))

(for-each
 (lambda (row)
   (let ((operation (list-ref row 3)))
     (if (not (primitive operation))
         (apply add-primitive! (append (list operation (length (cadr row)) (kind-of-result (caddr row)) 'low)
                                       (if (eq? (caddr row) 'test) '(test) '()) (list-tail row 4))))))
 low-operations)

;; For the expander: what may stand at the head of a form in a low-level procedure?
(define (low-operation? op)
  (or (eq? op 'void) (and (assq op low-operations) #t)))

;; (type . operation) of op on operands of these types, or #f. Operations are also
;; found by the name they have in the result: see check-low-procedure.
(define (find-low-operation op types)
  (let ((p (find-low-procedure op)))
    (if p
        (and (equal? types (map cdr (low-procedure-params p))) (cons (low-procedure-result p) op))
        (let ((row (find (lambda (r) (and (or (eq? (car r) op) (eq? (list-ref r 3) op)) (equal? (cadr r) types)))
                         low-operations)))
          (and row (cons (if (eq? (caddr row) 'test) 'value (caddr row)) (list-ref row 3)))))))

;; ---- Types ---------------------------------------------------------------------------------

;; Every variable has one of the types word, wide, double and value; one that is assigned,
;; (cell T); and the result of an `if' that is a word on one path and a value on
;; another is `mixed', which is right as long as nobody uses it. A literal number is
;; a word or a double, any other literal a value.
;;
;; Replaces the operations in the body t by those for the types of their operands,
;; sets var-type, and var-info for the variables that hold doubles.
(define (assign-types t result complain)
  ;; (var-value x) is the test that x is the result of, or the outcome of it, a constant,
  ;; where that is known; otherwise #f.
  (define (bind! x type)
    (if x (begin (set-var-type! x type)
                 (set-var-info! x (and (member type '(double (cell double))) #t))
                 (set-var-value! x #f))))
  (define (type a)
    (cond ((var? a) (var-type a))
          ((not (eq? (car a) 'quote)) (complain "a procedure is not a value here:" a) 'value)
          ((fixnum? (cadr a)) 'word)
          ((flonum? (cadr a)) 'double)
          (else 'value)))
  ;; A C compiler may make one operation of a product and a sum, which then is rounded once. The library's own procedures on doubles
  ;; (lib/elementary.scm) count on each operation being rounded by itself, whatever CFLAGS say. Those of programs gain by it.
  (define product (if (in-library? source-file) '%fl*alone '%fl*))
  (define (typed s)                      ; (type . operation)
    (if (atom? s) (cons (type s) s)
        (let ((types (map type (cdr s))))
          (case (car s)
            ((cell) (cons (list 'cell (car types)) s))
            ((cell-ref) (cons (cadr (car types)) s))
            ((cell-set!)
             (if (not (eq? (cadr (car types)) (cadr types)))
                 (complain "set! changes the type of a variable:" (cadr s) (cadr (car types)) (cadr types)))
             (cons 'void s))
            (else
             (cond ((and (eq? (car s) '%negate) (eq? (cadr types) 'double)) (typed (list '* ''-1.0 (caddr s))))
                   ((find-low-operation (car s) types) =>
                    (lambda (found) (cons (car found) (cons (if (eq? (cdr found) '%fl*) product (cdr found)) (cdr s)))))
                   (else (complain "no such operation:" (cons (car s) types)) (cons 'value s))))))))
  (define (join-types a b) (map (lambda (a b) (if (eq? a b) a 'mixed)) a b))
  (let walk ((t t))
    (match t
      (('let x s rest)
       (let* ((typed (typed s)) (s (cdr typed)))
         (bind! x (car typed))
         (if (and x (not (atom? s)) (op-flag? (car s) 'test)) (set-var-value! x s))
         (list 'let x s (walk rest))))
      (('do s rest) (let ((s (cdr (typed s)))) (list 'do s (walk rest))))
      (('if c a b)
       (if (and (atom? c) (not (eq? (type c) 'value))) (complain "always true, as only #f is false:" (type c)))
       (let ((known (and (var? c) (var-value c))))
         (define (branch outcome t)
           (if (var? c) (set-var-value! c (list 'quote outcome)))
           (let ((t (walk t)))
             (if (var? c) (set-var-value! c known))
             t))
         (if (and known (eq? (car known) 'quote))
             (walk (if (cadr known) a b))
             (let* ((c (or known (cdr (typed c)))) (a (branch #t a))) (list 'if c a (branch #f b))))))
      (('return a)
       (if (not (memq result (list 'void (type a)))) (complain "the result should be of type" result 'not (type a)))
       t)
      (('goto l . args)                  ; (label-info l): the types so far, or #f
       (let ((types (map type args)))
         (set-label-info! l (if (label-info l) (join-types (label-info l) types) types)))
       t)
      (('join j params after body)
       (set-label-info! j #f)
       (let ((body (walk body)))
         (for-each bind! params (or (label-info j) (map (lambda (p) 'mixed) params)))
         (list 'join j params (walk after) body)))
      (('loop l params inits body)
       (let ((types (map type inits)))
         (for-each bind! params types)
         (set-label-info! l types)
         (let ((body (walk body)))
           (for-each (lambda (p old new) (if (not (eq? old new)) (complain "a loop variable changes its type:" p old)))
                     params types (label-info l))
           (list 'loop l params inits body))))
      (_ (complain "not possible in a low-level procedure:" (car t)) t))))

;; Procedures without effects can be dropped like other operations.
(define (without-effects? t)
  (define (harmless? s) (or (atom? s) (memq (car s) '(cell cell-ref cell-set!)) (op-droppable? (car s))))
  (match t
    (('let x s rest) (and (harmless? s) (without-effects? rest)))
    (('do s rest) (and (harmless? s) (without-effects? rest)))
    (('if c a b) (and (without-effects? a) (without-effects? b)))
    (('join j params after body) (and (without-effects? after) (without-effects? body)))
    (('loop l params inits body) (without-effects? body))
    (_ #t)))

;; ---- The form ----------------------------------------------------------------------------------

(define (expand-define-primitive form)   ; ((name (parameter type) ...) result e ...)
  (define (type? x) (memq x '(word wide double value)))
  (define (bad message) (syntax-error (string-append "define-primitive: " message) (if (pair? form) (car form) form)))
  (if (not (and (list? form) (>= (length form) 3) (list? (car form)) (pair? (car form)) (symbol? (caar form))
                (every (lambda (p) (and (list? p) (= (length p) 2) (symbol? (car p)))) (cdar form))))
      (bad "expected (name (parameter type) ...) result body ..., not"))
  (let* ((short (caar form)) (result (cadr form)) (params (map (lambda (p) (cons (car p) (cadr p))) (cdar form)))
         (types (map cdr params)) (ours? (not (in-library? source-file)))
         (name (if ours? (global-of short) short)) (previous (find-low-procedure name)))
    (if (not (and (every type? types) (or (type? result) (eq? result 'void))))
        (bad "types are word, wide, double and value, for a result also void:"))
    ;; The library is expanded again each time; other names can be reused only in the REPL.
    (if (and ours? (or (and (primitive short) (not (find-low-procedure short)))
                       (and previous (or (not interactive?) (in-library? (low-procedure-file previous))))))
        (bad "this primitive exists already:"))
    (when ours? (take-name! short #f) (define-here! (list short)) (table-delete! user-globals short))
    (define-low-procedure! name params result
      (lambda ()
        (let ((body (expand-lambda short (map car params) (cddr form) '() (cons 'define-primitive form))))
          (if ours? (set! program-primitives (cons (list name params result (core->datum body)) program-primitives)))
          body))
      bad)
    (if ours? (set! new-low-procedures (cons name new-low-procedures)))
    ;; As a value it is an ordinary procedure, like other primitives.
    (if (any (lambda (t) (memq t '(word wide))) (cons result types)) '(begin)
        (let ((call (cons short (map car params)))) (list 'define-wrapper call call)))))
(register-macro! 'define-primitive (lambda form (expand-define-primitive form)))

(define new-low-procedures '())          ; of the user, for the REPL, which has to load them

;; make-body: returns its core form, a lambda; bad: reports a mistake
(define (define-low-procedure! name params result make-body bad)
  (define previous (find-low-procedure name))
  (define description (primitive name))
  (define (declare! vars body . flags)
    (table-set! low-procedures name (make-low-procedure name params result source-file vars body))
    (apply add-primitive!
           (append (list name (length params) (kind-of-result result)) (if (eq? result 'double) '(alloc) '())
                   (if (any (lambda (t) (memq t '(word wide))) (cons result (map cdr params))) '(low) '()) flags)))
  (define (text x) (with-output-to-string (lambda () (display " ") (write (ir->datum x)))))
  (define (complain what . where) (bad (string-append* (append (list what) (map text where) '(", in")))))
  (declare! #f #f)                       ; it may call itself
  (set! low-level? #t)
  (with-handler
   (lambda (c)
     (set! low-level? #f)
     (table-set! low-procedures name previous)
     (table-set! primitive-table name description)
     (raise c))
   (lambda ()
     (let ((procs (lower-procedure name (simplify-top (untangle (make-body))))))
       (if (pair? (cdr procs)) (bad "a local procedure is neither a loop nor called from just one place, in"))
       (match (car procs)
         ((_ label vars rest? nfree body info)
          (for-each forget! vars)
          (let ((body (clean body)))
            (assign-parameter-types! vars params)
            (let ((body (sweep (assign-types body result complain))))
              (if (without-effects? body) (declare! vars body 'pure 'reads) (declare! vars body)))))))))
  (set! low-level? #f))

;; Those of a module (modules.scm), as others see them: ((name params result core form as data) ...)
(define program-primitives '())          ; of the file being compiled, latest first
(define (make-primitives-known! l)
  (for-each
   (lambda (p)
     (match p
       ((name params result body)
        (define-low-procedure! name params result (lambda () (datum->core body))
                               (lambda (message) (error (string-append "define-primitive: " message) name))))))
   l))

(define (assign-parameter-types! vars params)
  (for-each (lambda (v p) (set-var-type! v (cdr p)) (set-var-info! v (eq? (cdr p) 'double))) vars params))

;; ---- For the passes that follow ------------------------------------------------------------------------

;; The low-level procedures that a program needs, those that others call first.
;; procs: IR; roots: names of some that are needed anyway.
(define (low-procedures-used procs roots)
  (let ((seen (make-table)) (used '()))
    (define (visit x)
      (cond ((pair? x) (if (not (eq? (car x) 'quote)) (begin (visit (car x)) (visit (cdr x)))))
            ((and (symbol? x) (not (table-ref seen x #f)))
             (table-set! seen x #t)
             (let ((p (find-low-procedure x)))
               (if p
                   (begin
                     (visit (low-procedure-body p))
                     (set! used (cons (low-procedure-item x) used))))))))
    (for-each visit roots)
    (for-each (lambda (p) (visit (list-ref p 5))) procs)
    (reverse used)))

(define (low-procedure-item name)        ; for the IR; or #f
  (let ((p (find-low-procedure name)))
    (and p (list 'low name (map list (low-procedure-vars p) (map cdr (low-procedure-params p))) (low-procedure-result p) (low-procedure-body p)))))

;; For ir-check.scm: the types of the finished body are assigned once more. Now there
;; must be nothing to complain about, and nothing to change.
(define (check-low-procedure p wrong)
  (match p
    ((_ name params result body)
     (assign-parameter-types! (map car params) (map (lambda (p) (cons (car p) (cadr p))) params))
     (let ((again (assign-types body result (lambda (what . where) (apply wrong (cons what (cons name where)))))))
       (if (not (equal? (ir->datum again) (ir->datum body))) (wrong "types are not final in" name))))))
