;; Types over a whole program: for improve.scm. docs/TYPES.md says why it is right.
;;
;; What improve.scm learns on a path through a procedure ends with that path. Here we find the types of places, where a
;; value waits until it is read elsewhere:
;;
;;   a parameter, and the result, of a procedure of the program
;;   a variable that a closure has captured
;;   a global variable of the program
;;   a field of the records of a type that the program defines
;;
;; The type of a place is the join of the types of all that is ever stored there. We suppose first that nothing is, and nothing
;; runs but the start of the program; go through that code with improve.scm, which notes what it sees being stored
;; and called; and go through a procedure again when a place that it reads has changed. At the end, what was supposed is what was found.
;;
;; This needs all the code that can store something. So what others can use whose code we do not see, `roots', can have any type;
;; `names-of-others' in compile.scm finds out what that is. It is all that a module defines, and in most programs
;; nothing. The parameters of a procedure that is used as a value can be anything, too.
;;
;; The idea is old: sets of types that flow through the whole program are in J. M. Siskind's compiler Stalin (1999) and, as 0-CFA,
;; in O. Shivers, Control-Flow Analysis in Scheme (PLDI 1988). Ours is their simplest form: one type for each place, for all calls.

;; Does code that is not here, the library, use this name? If the library is a part of what we compile, as in an executable made with --whole,
;; its procedures and variables are like those of the program: only `roots' are kept.
(define library-here? #f)                ; compile.scm says so
(define all-here? #f)                    ; and nobody can add anything later, as `eval' does
(define (of-other-code? name) (and (not library-here?) (table-ref bound-globals name #f)))

(define places? #f)                      ; do we know the places of this program?
(define searching? #f)                   ; are we still looking for them?

;; fact: as in facts.scm, but without variables; or none, so far. readers: the procedures that have read it.
(define-record slot fact readers)
(define (new-slot fact) (make-slot fact '()))

;; What the search knows of a procedure. params, free: lists of places
(define-record notes proc params result free reached? waiting? escapes?)
(define procedure-notes (make-table))   ; label -> notes, of the program
(define global-slots (make-table))      ; name -> place, of globals of the program
(define record-types (make-table))       ; number of the variable for the descriptor -> record-type, of the program
;; fields: list of places. made: the operation that makes the descriptor. raw: for each field #f, or its place in the record, if it is
;; stored as a raw double; or #f, if there are none.
(define-record layout fields made raw)

(define work '())                        ; those to go through, again
(define this-label #f)                   ; that which we are going through
(define (this-known) (table-ref procedure-notes this-label #f))

;; ---- Reading and storing ---------------------------------------------------------------------

(define (fact-for-others fact)           ; what is true outside of the procedure
  (cond ((pair? fact) (make-range (cadr fact) (caddr fact) '() '()))
        ((eq? fact 'bound) 'any)
        (else fact)))

(define (read-slot p)
  (if (and searching? (not (memq this-label (slot-readers p)))) (set-slot-readers! p (cons this-label (slot-readers p))))
  (slot-fact p))

(define (add-to-place! p fact)
  (if searching?
      (let* ((old (slot-fact p)) (new (fact-for-others fact))
             (new (if (eq? old 'none) new (widened old (type-join old new)))))
        (when (not (same-fact? old new))
          (set-slot-fact! p new)
          (for-each wake! (slot-readers p))))))

(define (wake! label)
  (let ((p (table-ref procedure-notes label #f)))
    (when (not (notes-waiting? p))
      (set-notes-waiting?! p #t)
      (set! work (cons label work)))))

;; Global variables that change are here, too. Any other type: improve.scm follows the variable itself on its path.
(define (global-fact name) (let ((p (table-ref global-slots name #f))) (if searching? (note-read! name)) (if p (read-slot p) 'any)))

(define (free-fact i) (let ((k (this-known))) (if k (read-slot (list-ref (notes-free k) i)) 'any)))

(define (field-slot type i)             ; #f: we do not know what is there
  (let ((t (and (var? type) (table-ref record-types (var-id type) #f))))
    (and t (pair? i) (fixnum? (cadr i)) (<= 1 (cadr i) (length (layout-fields t)))
         (list-ref (layout-fields t) (- (cadr i) 1)))))
;; That a field holds flonums would have to be proved by src/ir-check.scm, too, so we do not say it, if it is not raw.
(define (field-fact type i)
  (let* ((p (field-slot type i)) (fact (if p (read-slot p) 'any)))
    (if (and (eq? fact 'flo) (not (raw-possible? (table-ref record-types (var-id type) #f)))) 'any fact)))

;; An operation that may store something, with its operands.
(define (note-stores! s)
  (note-made! s)
  (case (car s)
    ((set-global!) (let ((p (table-ref global-slots (cadr s) #f))) (if p (add-to-place! p (fact-of (caddr s))))))
    ((closure)
     (let ((k (table-ref procedure-notes (cadr s) #f)))
       (if k (for-each (lambda (p a) (add-to-place! p (fact-of a))) (notes-free k) (cddr s)))))
    ((closure-set!)
     (let* ((made (var-value (cadr s))) (k (and (pair? made) (eq? (car made) 'closure) (table-ref procedure-notes (cadr made) #f))))
       (cond (k (add-to-place! (list-ref (notes-free k) (caddr s)) (fact-of (cadddr s))))
             (else (error "closure-set! of an unknown closure" s)))))
    ((%record)
     (let ((type (descriptor (cadr s))))
       (cond (type (let ((t (table-ref record-types (var-id type) #f)))
                     (if t (for-each (lambda (p a) (add-to-place! p (fact-of a))) (layout-fields t) (cddr s)))))
             ((not (constant? (cadr s))) (forget-fields!)))))
    ((%record-set!) (store-field! (type-of (cadr s)) (caddr s) (cadddr s)))
    ((%record-ref) (if (not (or (var? (type-of (cadr s))) (equal? (caddr s) ''0))) (read-any-field!)))
    ((%record-cas!)                      ; such a field is never raw
     (let ((p (field-slot (type-of (cadr s)) (caddr s))))
       (cond (p (add-to-place! p 'any)) (else (store-field! (type-of (cadr s)) (caddr s) (list-ref s 4))))))
    ((%set-record-word!) (store-word! (type-of (cadr s)) (caddr s) (cadddr s)))
    ((%record-word-cas!) (store-word! (type-of (cadr s)) (caddr s) (list-ref s 4)))))

(define (store-field! type i a)
  (cond ((field-slot type i) => (lambda (p) (add-to-place! p (fact-of a))))
        ((not (and (var? type) (pair? i))) (forget-fields!))))      ; else it is a type of the library

;; The library stores something in a record of a type of its own, by the number of the field: %record-word-cas!. If we do not know which type, then in
;; all of them that have so many fields.
;; What the scheduler stores in records of the library (runtime/c/scheduler.c and control.c).
(define stored-by-c '((thread resume slot pending waits-for) (self rank)))
(define library-layouts '())               ; layouts
(define (store-word! type i a)
  (define fact (if (eq? (fact-of a) 'flo) 'any (fact-of a)))       ; such a field is never raw
  (define (store! fields)
    (cond ((not (and (pair? i) (fixnum? (cadr i)))) (for-each (lambda (p) (add-to-place! p 'any)) fields))
          ((<= 1 (cadr i) (length fields)) (add-to-place! (list-ref fields (- (cadr i) 1)) fact))))      ; word 0 is the type, not a field
  (let ((t (and (var? type) (table-ref record-types (var-id type) #f))))
    (cond (t (store! (layout-fields t)))
          ((and searching? (not (var? type))) (for-each (lambda (t) (store! (layout-fields t))) library-layouts)))))

;; Something may store anything in any record.
(define fields-forgotten? #f)
(define (forget-fields!)
  (when (and searching? (not fields-forgotten?))
    (set! fields-forgotten? #t)
    (table-for-each (lambda (id t) (forget-type! t)) record-types)))
(define (forget-type! t) (for-each (lambda (p) (add-to-place! p 'any)) (layout-fields t)))

;; ---- Raw doubles in records -------------------------------------------------------------------------
;;
;; A field that only ever gets flonums is stored as a raw double (docs/FLONUMS.md): after the other fields, as an object
;; with raw contents inside the record. The descriptor says where: in its list of names there is (x . place) for x.
;; All code of the program that reads or changes such a field must know the type. If some does not, there are none;
;; the library, which prints records of any type, looks at the descriptor.

(define any-field-read? #f)              ; does the program read a field of a record of unknown type?
(define (raw-possible? t) (and (layout-made t) (not any-field-read?)))
(define (read-any-field!)                ; then those that have read a flonum must know that it is not raw
  (when (not any-field-read?)
    (set! any-field-read? #t)
    (table-for-each (lambda (id t) (for-each (lambda (p) (if (eq? (slot-fact p) 'flo) (for-each wake! (slot-readers p)))) (layout-fields t))) record-types)))
(define raw-fields? #f)                  ; are there raw fields in this program?
(define (choose-raw-fields!)
  (table-for-each
    (lambda (id t)
      (let* ((flo? (lambda (p) (eq? (slot-fact p) 'flo))) (fields (layout-fields t)) (words (length (remove flo? fields))))
        (when (and (raw-possible? t) (any flo? fields) (< (length fields) 4000))     ; see RECORD_DOUBLE in runtime/c/word.h
          (set! raw-fields? #t)
          (set-layout-raw! t (let loop ((l fields) (place (+ words 2)))
                               (cond ((null? l) '()) ((flo? (car l)) (cons place (loop (cdr l) (+ place 1)))) (else (cons #f (loop (cdr l) place)))))))))
    record-types))

(define (raw-of type) (let ((t (and raw-fields? (var? type) (table-ref record-types (var-id type) #f)))) (and t (layout-raw t))))
;; An operation on a record, for its new layout. It gets a word less if some fields before it are raw.
(define (place-in-record s)              ; %record-ref, %record-set! or %record-cas!
  (let* ((type (type-of (cadr s))) (raw (raw-of type)) (i (caddr s)))
    (cond ((and raw-fields? (not (var? type)) (not (equal? i ''0))) (error "a field of an unknown record, but some are raw:" s))
          ((or (not raw) (equal? i ''0)) s)
          ((list-ref raw (- (cadr i) 1)) =>
           (lambda (place)
             (cons (case (car s) ((%record-ref) '%record-ref-flonum) ((%record-set!) '%record-set-flonum!) (else (error "a raw field:" s)))
                   (cons (cadr s) (cons (list 'quote place) (cdddr s))))))
          (else (cons (car s) (cons (cadr s) (cons (list 'quote (length (remove (lambda (x) x) (cons #f (list-head raw (- (cadr i) 1)))))) (cdddr s))))))))
(define (raw-record s)                   ; %record
  (let ((raw (raw-of (descriptor (cadr s)))))
    (define (those p?) (map car (filter (lambda (e) (p? (cdr e))) (map cons (cddr s) raw))))
    (if (not raw) s
        (let ((doubles (those (lambda (r) r))))
          (cons '%record-with-flonums (cons (list 'quote (length doubles)) (cons (cadr s) (append (those not) doubles))))))))
(define (raw-descriptor s)               ; what makes the descriptor
  (let ((t (and raw-fields? (find (lambda (t) (eq? (layout-made t) s)) (map cdr (table->list record-types))))))
    (match s
      ((op type name ('quote names)) (if (and t (layout-raw t)) (list op type name (list 'quote (map (lambda (n r) (if r (cons n r) n)) names (layout-raw t)))) s))
      (_ s))))

;; Is the value of s, in the procedure `label', a word that is a flonum because the place that it comes from holds only these?
(define (always-flonum? slot) (eq? (slot-fact slot) 'flo))
(define (claimed-flonum? label s)
  (and (pair? s)
       (let ((slot (case (car s)
                     ((global %global) (table-ref global-slots (cadr s) #f))
                     ((free) (let ((k (table-ref procedure-notes label #f))) (and k (list-ref (notes-free k) (cadr s)))))
                     ((known) (let ((k (table-ref procedure-notes (cadr s) #f))) (and k (notes-result k))))
                     (else #f))))
         (and slot (always-flonum? slot)))))

;; ---- Calls -----------------------------------------------------------------------------------------

;; These never return: the first by what they are for, the others by R7RS, except for what the debugger does.
(define never-return '(%trap r7:raise r7:error exit r7:exit r7:emergency-exit %exit))
(define (never-returns? label) (one-of? label never-return))
;; Is this one of these procedures, or a clause of one: r7:error:clause2 (src/clauses.scm)? The answers are kept, as each call asks.
(define clause-answers (make-table))     ; label -> (name), or (#f)
(define (one-of? label names)
  (or (memq label names)
      (let ((known (table-ref clause-answers label '())))
        (define name (if (pair? known) (car known) (clause-owner label)))
        (if (null? known) (table-set! clause-answers label (list name)))
        (and name (memq name names)))))
(define (clause-owner label)                ; the name of the procedure whose clause this is, or #f
  (let* ((s (symbol->string label)) (n (string-length s)))
    (let loop ((i 1))
      (cond ((>= (+ i 7) n) #f)
            ((and (char=? (string-ref s i) #\:) (string=? (substring s i (+ i 7)) ":clause")) (string->symbol (substring s 0 i)))
            (else (loop (+ i 1)))))))

;; The type of what a call of f with these arguments returns; none: it never does.
(define (call-fact f args)
  (let* ((label (and (pair? f) (eq? (car f) 'known) (cadr f))) (k (and label (table-ref procedure-notes label #f))))
    (if (and k searching?)
        (begin (reach! label) (for-each (lambda (p a) (add-to-place! p (fact-of a))) (notes-params k) args)))
    (if (and label (not k) searching?) (note-made-by-runtime! label))
    (cond ((and places? label (never-returns? label)) 'none)
          (k (read-slot (notes-result k)))
          (else (fact-of-any-target f)))))

;; ---- Which procedure is it? -----------------------------------------------------------------------
;;
;; The value of a variable, field, global or result may be one of a few procedures of the program: facts.scm keeps their labels. If there is only
;; one, its call is that of a known procedure: no test that it is one, no number of arguments. This is 0-CFA (Shivers 1988), but for
;; two things that keep it small: sets have a few elements at most, and the parameters of a procedure that is used as a value can be anything.
;; In the search, a set may still grow: then whoever has read it is looked at again.
(define (targets-of f)                   ; notes, or #f
  (let ((fact (if (atom? f) (fact-of f) (if (eq? (car f) 'unchecked) (fact-of (cadr f)) #f))))
    (if (and places? (targets? fact))
        (let ((l (map (lambda (label) (table-ref procedure-notes label #f)) (targets-labels fact)))) (if (every (lambda (k) k) l) l #f))
        #f)))
(define (known-callee f args)            ; f, or the same as a known procedure
  (let ((l (targets-of f)))
    (if (not (and l (null? (cdr l)))) f
        (match (notes-proc (car l))
          ((_ label params rest? nfree . _)
           (if (or rest? (table-ref clause-entries label #f) (table-ref clause-of label #f) (not (= (length params) (length args)))) f
               (cons 'known (cons label (if (= nfree 0) '() (list (if (atom? f) f (cadr f))))))))))))
(define (static-target? label) (let ((k (table-ref procedure-notes label #f))) (and k (= (list-ref (notes-proc k) 4) 0))))
;; With two or three procedures one could compare, and call each as a known one. Tried on 28 December: no program executed fewer instructions.
;; That a result is a flonum must be seen for each call (src/ir-check.scm), so it is not said here.
(define (fact-of-any-target f)
  (let ((l (targets-of f)))
    (if (or (not l) (any (lambda (k) (table-ref clause-entries (cadr (notes-proc k)) #f)) l)) 'any
        (let ((fact (fold-left (lambda (fact k) (let ((new (read-slot (notes-result k)))) (cond ((eq? fact 'none) new) ((eq? new 'none) fact) (else (type-join fact new))))) 'none l)))
          (if (eq? fact 'flo) 'num fact)))))

(define (note-result! fact)              ; of the procedure that we are going through
  (if (and searching? (not (eq? fact 'none))) (add-to-place! (notes-result (this-known)) fact)))

(define (reach! label)
  (let ((k (table-ref procedure-notes label #f)))
    (when (and k (not (notes-reached? k)))
      (set-notes-reached?! k #t)
      (for-each (lambda (c) (reach! (caddr c))) (or (table-ref clause-entries label #f) '()))       ; its code mentions them, even if nobody calls it
      (look-at-values! (notes-proc k))
      (wake! label))))
(define (escape! label)                  ; it is a value, so anybody may call it
  (let ((k (table-ref procedure-notes label #f)))
    (when (and k (not (notes-escapes? k)))
      (set-notes-escapes?! k #t)
      (for-each (lambda (p) (add-to-place! p 'any)) (notes-params k))
      (reach! label))))

;; ---- What is used as a value --------------------------------------------------------------------------

;; Procedures, once somebody can get them; and descriptors: who has one can make and change records of this type.
(define (look-at-values! proc)
  (define descriptors '())               ; ((variable descriptor . record-type or #f) ...)
  (define (value! a)
    (cond ((record? a) (let ((d (assq a descriptors))) (when d (exists! (cadr d)) (if (cddr d) (forget-type! (cddr d))))))
          ((eq? (car a) 'proc) (escape! (cadr a)) (name! (cadr a)) (note-made-by-runtime! (cadr a)))
          (else (note-constant! (cadr a)))))
  (define (name! n) (when (memq n '(%record %make-record %record-set! %record-cas!)) (forget-fields!) (exists! 'every-record)))
  (define (values! l) (for-each value! l))
  (define (operation! s)
    (if (atom? s) (value! s)
        (case (car s)
          ((free self) #f)
          ((global %global) (name! (cadr s)))
          ((known) (name! (cadr s)) (values! (cddr s)))
          ((closure) (if (table-has? only-called (cadr s)) (reach! (cadr s)) (escape! (cadr s))) (values! (cddr s)))
          ((set-global!) (if (not (later! (cadr s) (caddr s))) (value! (caddr s))))
          ((closure-set!) (value! (cadddr s)))
          ((%record) (values! (cddr s)))
          ((%record?) (value! (cadr s)))
          ((eq?) (for-each (lambda (a) (if (not (assq a descriptors)) (value! a))) (cdr s)))        ; whoever compares a descriptor makes nothing with it
          (else (values! (cdr s))))))
  (define (arguments! f args) (operation! f) (values! (if (and (equal? f '(known %trap)) (pair? args)) (cdr args) args)))
  (let walk ((t (list-ref proc 5)))
    (case (car t)
      ((let)
       (let* ((s (caddr t)) (type (and (pair? s) (memq (car s) '(global %global)) (descriptor-named (cadr s))))
              (known (and type (table-ref record-types (var-id type) #f))))
         (if type (set! descriptors (cons (cons (cadr t) (cons type known)) descriptors)))
         (match t
           (('let v ('%record ''#f . _) ('do ('set-global! name a) _) . _)
            (let ((t (and (descriptor-named name) (table-ref record-types (var-id (global-variable name)) #f)))) (if (and t (eq? a v)) (set-layout-made! t s))))
           (_ #f))
         (operation! s)
         (walk (cadddr t))))
      ((do) (operation! (cadr t)) (walk (caddr t)))
      ((call) (arguments! (caddr t) (cadddr t)) (walk (list-ref t 4)))
      ((tail) (arguments! (cadr t) (caddr t)))
      ((if) (operation! (cadr t)) (walk (caddr t)) (walk (cadddr t)))
      ((join) (walk (cadddr t)) (walk (list-ref t 4)))
      ((loop) (values! (cadddr t)) (walk (list-ref t 4)))
      ((goto) (values! (cddr t)))
      (else (values! (cdr t))))))        ; return, tail-apply, return-to

;; ---- The search ------------------------------------------------------------------------------------------

;; items: the definitions of the program that `procs' were made from. roots: labels and globals that others know by name.
;; Returns those of the procedures that can run.
(define (find-places! procs items roots)
  (define known-to-others (make-table))
  (forget-places!)
  (forget-kinds! (and all-here? (not (host-code-used?))))
  (for-each (lambda (p)
              (match p
                ((_ label params rest? nfree . _)
                 (table-set! procedure-notes label
                   (make-notes p (map (lambda (x) (new-slot 'none)) params) (new-slot 'none)
                                         (map (lambda (i) (new-slot 'none)) (iota nfree)) #f #f #f)))))
            procs)
  (for-each (lambda (p)                  ; the clauses of a procedure read what is stored in its closure
              (let ((whole (table-ref clause-of (cadr p) #f)))
                (if whole (set-notes-free! (table-ref procedure-notes (cadr p) #f) (notes-free (table-ref procedure-notes whole #f))))))
            procs)
  (for-each (lambda (name) (table-set! known-to-others name #t)) roots)
  (for-each (lambda (i)
              (match i
                (('define name value)
                 (if (not (or (table-has? procedure-notes name) (table-ref known-to-others name #f) (of-other-code? name)))
                     (table-set! global-slots name (new-slot 'none)))
                 (match value
                   (('prim '%record ''#f ('quote type) ('quote fields))
                    (if (and (global-fixed? (global-info name)) (table-has? global-slots name))
                        (let* ((library? (table-ref bound-globals name #f))
                               (by-c (if library? (cdr (or (assq type stored-by-c) '(#f))) '()))
                               (t (make-layout (map (lambda (f) (new-slot (if (memq f by-c) 'any 'none))) fields) #f #f)))
                          (table-set! record-types (var-id (global-variable name)) t)
                          (if library? (set! library-layouts (cons t library-layouts))))))
                   (_ #f)))
                (_ #f)))
            items)
  (set! places? #t)
  (set! searching? #t)
  (reach! '%main)
  (for-each always-keep! roots)
  (for-each (lambda (p) (if (of-other-code? (cadr p)) (always-keep! (cadr p)))) procs)          ; the library calls these, or C does
  (go-through-work!)
  ;; Host code that nobody calls stays: if it is wrong, the C compiler has to say so.
  (for-each (lambda (p) (if (and (not (notes-reached? (table-ref procedure-notes (cadr p) #f))) (calls-host? (list-ref p 5))) (always-keep! (cadr p)))) procs)
  (go-through-work!)
  ;; Procedures of the program that never return are most often those that raise an error. What follows their calls is kept: the variables
  ;; that it needs are in the backtrace.
  (let again ()
    (define (never-returns? p)
      (let ((k (table-ref procedure-notes (cadr p) #f)))
        (and (notes-reached? k) (eq? (slot-fact (notes-result k)) 'none) (not (memq (cadr p) never-return)) k)))
    (let ((l (filter never-returns? procs)))
      (for-each (lambda (p) (add-to-place! (notes-result (never-returns? p)) 'any)) l)
      (go-through-work!)
      (if (pair? l) (again))))
  (set! searching? #f)
  (choose-raw-fields!)
  (filter (lambda (p) (notes-reached? (table-ref procedure-notes (cadr p) #f))) procs))
(define kept-procedures '())             ; these must be there, whoever mentions them: labels
(define (always-keep! label) (set! kept-procedures (cons label kept-procedures)) (escape! label))
(define (calls-host? x)                   ; is there any in this piece of IR?
  (and (pair? x) (not (eq? (car x) 'quote))
       (or (and (symbol? (car x)) (find-host-function (car x)) #t)
           (let loop ((l x)) (and (pair? l) (or (calls-host? (car l)) (loop (cdr l))))))))
(define (go-through-work!)
  (when (pair? work)
    (let ((l (reverse work)))
      (set! work '())
      (for-each (lambda (label)
                  (let ((k (table-ref procedure-notes label #f)))
                    (set-notes-waiting?! k #f)
                    (find-types (notes-proc k))))
                l)
      (go-through-work!))))
(define (forget-places!)
  (set! places? #f) (set! searching? #f) (set! fields-forgotten? #f) (set! any-field-read? #f) (set! raw-fields? #f)
  (set! procedure-notes (make-table)) (set! global-slots (make-table)) (set! record-types (make-table))
  (set! work '()) (set! kept-procedures '()) (set! library-layouts '())
  (forget-kinds! #f))
