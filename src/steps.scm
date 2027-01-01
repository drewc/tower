;; Programs whose schedules are explored: docs/REPLAY.md, lib/explore.scm.
;;
;; With the option --steps, every access to data that threads may share is announced
;; before it happens: (%step operation object field old). At these points
;; lib/explore.scm decides which thread goes on. Announced are
;;
;;   - fields of records, by their accessors, and %record-cas!
;;   - changes of the dynamic state, and %hold!: they are nobody else's business, but after them an
;;     interruption finds other handlers, or none can come; so one must be able to come just before
;;   - in the program itself also vectors, global variables that are assigned, and local
;;     variables that are both assigned and captured, which move to a record for that
;;
;; This is done in the program and in the parts of the library that are about threads.
;; What the rest of the library does is a single step, and pairs are taken as immutable.
;;
;; (set! %at "file:line") goes before each call: it says where we are, for the reports.

(define steps? #f)                       ; the option
(define announcing? #f)                  ; ... in the file being expanded

(define (announce-steps-in! path library?)
  (set! announcing? (and steps? (or (not library?) (member path '("lib/threads.scm" "lib/r7rs/threads.scm" "lib/interrupt.scm" "lib/priorities.scm" "lib/dynamic.scm"))))))

;; Numbers of the operations, as in runtime/c/explore.h
(define step:read ''0)
(define step:write ''1)
(define step:cas ''2)
(define step:let-go ''13)
(define step:private ''17)               ; known to lib/explore.scm only

(define (step operation object field old)
  (list 'call '(global %step) operation object field old))

;; accessor -> (operation . number of the field)
(define step-accessors (make-table))
(table-set! step-accessors '%state (cons step:read 1))     ; lib/threads.scm: the same field of a record of any type, without the check
(define (register-accessors! form)       ; (define-record name field ...)
  (let ((name (symbol->string (cadr form))))
    (let loop ((l (cddr form)) (i 1))
      (if (pair? l)
          (let ((field (symbol->string (car l))))
            (table-set! step-accessors (string->symbol (string-append name "-" field)) (cons step:read i))
            (table-set! step-accessors (string->symbol (string-append "set-" name "-" field "!")) (cons step:write i))
            (loop (cdr l) (+ i 1)))))))

;; The core form e, made from x: say where x is, then do it.
(define (add-position e x)
  (let ((at (assq x source-lines)))
    (if at (list 'begin (list 'set-global! '%at (list 'quote (string-append (mapped-path source-file) ":" (number->string (cdr at))))) e) e)))

;; e is the core form of the call x.
(define (add-step e x)
  (define (here e) (add-position e x))
  ;; Evaluate the operands, then (f operands): the steps, and what is left of the call.
  (define (with-operands l f)
    (let ((vars (map (lambda (a) (new-var 'operand)) l)))
      (list 'let (map list vars l) (here (cons 'begin (f vars))))))
  (match e
    (('prim (? (lambda (op) (memq op '(%record-cas! %record-word-cas!))) op) r i old new)
     (with-operands (cddr e) (lambda (v) (list (step step:cas (car v) (cadr v) (caddr v)) (append (list 'prim op) v)))))
    (('prim (? (lambda (op) (memq op '(%set-dynamic! %hold!))) op) . operands)
     (with-operands operands (lambda (v) (list (step step:private (list 'quote op) ''0 ''#f) (append (list 'prim op) v)))))
    (('prim '%let-go!) (here (list 'begin (step step:let-go '(prim %thread) ''0 ''#f) e)))
    (('prim (? (lambda (op) (memq op '(vector-ref vector-set! f64vector-ref f64vector-set!))) op) . operands)
     (if (string-prefix? "lib/" source-file) e       ; there they are immutable
         (with-operands operands
           (lambda (v) (list (step (if (memq op '(vector-ref f64vector-ref)) step:read step:write) (car v) (cadr v) ''#f)
                             (append (list 'prim op) v))))))
    (('call ('global name) . operands)
     (let ((access (table-ref step-accessors name #f)))
       (if (and access (= (length operands) (if (eq? (car access) step:read) 1 2)))
           (with-operands operands
             (lambda (v) (list (step (car access) (car v) (list 'quote (cdr access)) ''#f) (append (list 'call (cadr e)) v))))
           (here e))))
    (_ (here e))))

;; ---- Variables ---------------------------------------------------------------------------

;; items: the core forms of the program.
(define (announce-variables items)
  (let ((assigned (make-table)))
    (define (look x)
      (if (and (pair? x) (eq? (car x) 'set-global!) (not (string-prefix? "%" (symbol->string (cadr x)))))
          (table-set! assigned (cadr x) #t))
      (for-each-core look x))
    (define (globals x)
      (match x
        (('global name)
         (if (table-ref assigned name #f) (list 'begin (step step:read (list 'quote name) ''0 ''#f) x) x))
        (('set-global! name e)
         (if (table-ref assigned name #f)
             (let ((v (new-var 'value)))
               (list 'let (list (list v (globals e))) (list 'begin (step step:write (list 'quote name) ''0 ''#f) (list 'set-global! name v))))
             (list 'set-global! name (globals e))))
        (_ (map-core globals x))))
    (for-each look items)
    (map (lambda (item) (globals (shared-variables item))) items)))

;; A variable that is assigned, and used by another procedure than the one that binds
;; it, becomes a record: its name, then the value.
(define (shared-variables x)
  (define binder (make-table))           ; number of a variable -> the lambda it belongs to
  (define captured (make-table))
  (define assigned (make-table))
  (define (look x here)
    (define (use v) (if (not (eq? (table-ref binder (var-id v) here) here)) (table-set! captured (var-id v) #t)))
    (define (bind v) (table-set! binder (var-id v) here))
    (cond ((var? x) (use x))
          ((pair? x)
           (case (car x)
             ((set-local!) (use (cadr x)) (table-set! assigned (var-id (cadr x)) #t))
             ((let letrec) (for-each (lambda (b) (bind (car b))) (cadr x)))
             ((lambda) (for-each (lambda (v) (table-set! binder (var-id v) x)) (caddr x))))
           (for-each-core (lambda (y) (look y (if (eq? (car x) 'lambda) x here))) x))))
  (define (shared? v) (and (table-ref assigned (var-id v) #f) (table-ref captured (var-id v) #f)))
  (define (box v e) (list 'prim '%record (list 'quote (var-name v)) e))
  (define (change x)
    (cond ((var? x)
           (if (shared? x) (list 'begin (step step:read x ''1 ''#f) (list 'prim '%record-ref x ''1)) x))
          ((not (pair? x)) x)
          (else
           (case (car x)
             ((set-local!)
              (if (shared? (cadr x))
                  (let ((v (new-var 'value)))
                    (list 'let (list (list v (change (caddr x))))
                          (list 'begin (step step:write (cadr x) ''1 ''#f) (list 'prim '%record-set! (cadr x) ''1 v))))
                  (map-core change x)))
             ((let)
              (list 'let
                    (map (lambda (b) (list (car b) (if (shared? (car b)) (box (car b) (change (cadr b))) (change (cadr b))))) (cadr x))
                    (change (caddr x))))
             ((letrec)
              (let ((boxes (filter shared? (map car (cadr x))))
                    (rest (list 'letrec
                                (map (lambda (b)
                                       (if (shared? (car b))
                                           (list (new-var 'unused) (list 'prim '%record-set! (car b) ''1 (change (cadr b))))
                                           (list (car b) (change (cadr b)))))
                                     (cadr x))
                                (change (caddr x)))))
                (if (null? boxes) rest (list 'let (map (lambda (v) (list v (box v ''#f))) boxes) rest))))
             ((lambda)
              (match x
                (('lambda name params rest? body source)
                 (let* ((new (map (lambda (v) (if (shared? v) (new-var (var-name v)) v)) params))
                        (boxes (filter (lambda (b) b)
                                       (map (lambda (v n) (if (shared? v) (list v (box v n)) #f)) params new))))
                   (list 'lambda name new rest?
                         (if (null? boxes) (change body) (list 'let boxes (change body))) source)))))
             (else (map-core change x))))))
  (look x #f)
  (change x))

;; What runtime/c/explore.c provides, in programs compiled in this way.
(define step-procedures '((%step 4) (%explore 1) (%run-ready 1) (%made-ready 0) (%wake 1) (%set-clock! 1) (%miss! 0)))
