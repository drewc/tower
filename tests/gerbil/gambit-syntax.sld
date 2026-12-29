;;; gambit-syntax.sld -- the forms of Gambit that Scheme does not have, as macros, for code that a program loads or evaluates.
;;; Parameters after #!optional and #!rest, declarations, calls marked ##fast-call. What they mean is in Gambit's manual; the macros are ours.
;;; The reader of (gambit) gives objects for #!optional and the like; like keywords, they are constants for `eval'.
(define-library (gambit-syntax)
  (export lambda define declare include define-macro |##fast-call| |##meta-info| |##namespace| namespace define-structure c-declare c-initialize c-define-type c-lambda define-cond-expand-feature define-type-of-thread |##c-code| |##c-module| c-define)
  (import (except (scheme base) define lambda include) (rename (only (scheme base) define lambda include) (define r7:define) (lambda r7:lambda) (include r7:include))
          (scheme case-lambda) (scheme char) (scheme cxr) (tower host) (tower syntax) (only (tower core) %named-special %keyword? %string->keyword %keyword->string))
  (begin
;; What a list of parameters says: #(required optional keys rest early?). optional and keys: (name default) ...; rest: a name or #f;
    ;; early?: it stands before #!key, and gets the keywords, too.
    (define-for-syntax mark?
      (r7:lambda (x name) (eq? x (%named-special name))))
    (define-for-syntax split-parameters
      (r7:lambda (parameters)
        (let loop ((l parameters) (required '()) (optional '()) (keys '()) (rest #f) (early? #f) (state 'required))
          (r7:define (result rest) (vector (reverse required) (reverse optional) (reverse keys) rest early?))
          (syntax-case l ()
            (() (result rest))
            ((x . more)
             (let ((d (syntax->datum #'x)))
               (r7:define (with-default) (if (pair? d) #'x #'(x #f)))
               (cond ((mark? d 'optional) (loop #'more required optional keys rest early? 'optional))
                     ((mark? d 'key) (loop #'more required optional keys rest (and rest #t) 'keys))
                     ((mark? d 'rest) (loop #'more required optional keys rest early? 'rest))
                     ((eq? state 'required) (loop #'more (cons #'x required) optional keys rest early? state))
                     ((eq? state 'optional) (loop #'more required (cons (with-default) optional) keys rest early? state))
                     ((eq? state 'keys) (loop #'more required optional (cons (with-default) keys) rest early? state))
                     (else (loop #'more required optional keys #'x early? state)))))
            (tail (result #'tail))))))
    (define-for-syntax marked?
      (r7:lambda (parameters)
        (let loop ((l (syntax->datum parameters)))
          (and (pair? l) (or (mark? (car l) 'optional) (mark? (car l) 'rest) (mark? (car l) 'key) (loop (cdr l)))))))
    ;; A procedure with all parameters, `worker', and one clause for each number of optional arguments, which adds the defaults: these may use the
    ;; parameters before them. Of parameters that are marked: #(parameters-of-the-worker clauses).
    (define-for-syntax optional-clauses
      (r7:lambda (parameters worker)
        (let* ((p (split-parameters parameters)) (required (vector-ref p 0)) (optional (vector-ref p 1)) (keys (vector-ref p 2)) (rest (vector-ref p 3)) (early? (vector-ref p 4))
               (names (r7:lambda (l) (map (r7:lambda (o) (syntax-case o () ((name default) #'name))) l)))
               (every (append required (names optional) (names keys) (if rest (list rest) '())))
               (clause               ; k: how many optional arguments there are
                (r7:lambda (k)
                  (let* ((given (append required (let loop ((l (names optional)) (k k)) (if (= k 0) '() (cons (car l) (loop (cdr l) (- k 1))))))) (missing (list-tail optional k)) (last? (null? missing)))
                    (with-syntax (((all ...) every) ((default ...) (append missing keys)) ((key ...) keys) (worker worker))
                      (cond ((and last? (pair? keys))
                             (with-syntax ((formals (append given #'arguments)) (rest (or rest #'left)) (kind (cond ((not rest) #'none) (early? #'early) (else #'late))))
                               #'(formals (with-keywords arguments kind rest (key ...) (worker all ...)))))
                            ((and last? rest) (with-syntax ((formals (append given rest))) #'(formals (worker all ...))))
                            (else (with-syntax ((formals given) (rest (or rest #'left))) #'(formals (let* ((rest '()) default ...) (worker all ...)))))))))))
          (let loop ((k (length optional)) (clauses '()))
            (if (>= k 0) (loop (- k 1) (cons (clause k) clauses)) (vector every clauses))))))
    (define-for-syntax only-rest?          ; then it is a procedure as Scheme has it
      (r7:lambda (parameters)
        (let ((p (split-parameters parameters))) (and (null? (vector-ref p 1)) (null? (vector-ref p 2))))))
    (define-for-syntax plain-formals
      (r7:lambda (parameters) (let ((p (split-parameters parameters))) (append (vector-ref p 0) (or (vector-ref p 3) '())))))
    (define-syntax lambda
      (r7:lambda (x)
        (syntax-case x ()
          ((_ parameters . body)
           (cond ((not (marked? #'parameters)) #'(r7:lambda parameters . body))
                 ((only-rest? #'parameters) (with-syntax ((formals (plain-formals #'parameters))) #'(r7:lambda formals . body)))
                 (else
                  (let ((p (optional-clauses #'parameters #'worker)))
                    (with-syntax (((all ...) (vector-ref p 0)) ((clause ...) (vector-ref p 1)))
                      #'(let ((worker (r7:lambda (all ...) . body))) (case-lambda clause ...))))))))))
;; The keywords and their values stand first among the arguments; what comes after them is for a rest parameter, or an error. The first of two counts.
    (define-syntax with-keywords
      (syntax-rules (early)
        ((_ given early rest ((name default) ...) call)
         (let* ((rest given) (name (keyword-argument given 'name (r7:lambda () default))) ...) call))
        ((_ given kind rest ((name default) ...) call)
         (let ((left (after-keywords given '(name ...) 'kind)))
           (let* ((name (keyword-argument given 'name (r7:lambda () default))) ... (rest left)) call)))))
    (r7:define (keyword-argument given name default)
      (let ((key (%string->keyword (symbol->string name))))
        (let loop ((l given))
          (cond ((not (and (pair? l) (%keyword? (car l)) (pair? (cdr l)))) (default)) ((eq? (car l) key) (cadr l)) (else (loop (cddr l)))))))
    (r7:define (after-keywords given names kind)
      (let loop ((l given))
        (cond ((and (pair? l) (%keyword? (car l)) (pair? (cdr l)))
               (if (memq (string->symbol (%keyword->string (car l))) names) (loop (cddr l)) (error "Unknown keyword argument passed to procedure" (car l))))
              ((and (pair? l) (eq? kind 'none)) (error (if (%keyword? (car l)) "Keyword without a value passed to procedure" "Keyword argument expected") (car l)))
              (else l))))
    ;; A definition of such a procedure makes two, so that the calls of the worker are calls of a known procedure. Its name is not one that the
    ;; macro makes up: `eval' numbers those, and would take that of the compiled program.
    (define-syntax define
      (r7:lambda (x)
        (syntax-case x (lambda c-lambda)
          ((_ (name . parameters) . body) #'(define name (lambda parameters . body)))
          ((_ name (lambda parameters . body))
           (and (marked? #'parameters) (not (only-rest? #'parameters)))
           (let* ((worker (datum->syntax #'name (string->symbol (string-append (symbol->string (syntax->datum #'name)) " all"))))
                  (p (optional-clauses #'parameters worker)))
             (with-syntax ((worker worker) ((all ...) (vector-ref p 0)) ((clause ...) (vector-ref p 1)))
               #'(begin (r7:define worker (r7:lambda (all ...) . body)) (r7:define name (case-lambda clause ...))))))
          ((_ name (c-lambda parameters result code)) #'(c-define name parameters result code))
          ((_ name) #'(r7:define name #f))
          ((_ name value) #'(r7:define name value)))))
    (define-syntax declare (syntax-rules () ((_ . any) (begin))))
    ;; Gambit's own macros are procedures here.
    (define-syntax include
      (r7:lambda (x)
        (syntax-case x ()
          ((_ "~~lib/_gambit#.scm") #'(begin))
          ((_ file ...) #'(r7:include file ...)))))
    (define-syntax |##namespace| (syntax-rules () ((_ . any) (begin))))
    (define-syntax namespace (syntax-rules () ((_ . any) (begin))))
    )
  ;; The C interface. In what `eval' gets, (tower host) makes procedures that fail when called, as Gambit for JavaScript does. A declaration
  ;; of the library, so that the file is read now: the program that evaluates has its forms, and needs no file.
  (include "gambit-c.scm")
  (begin
    (define-syntax define-cond-expand-feature (syntax-rules () ((_ . any) (begin))))
    (define-syntax define-type-of-thread (syntax-rules () ((_ . any) (begin))))       ; (gambit) has what it would define
    (define-syntax |##meta-info| (syntax-rules () ((_ . any) (begin))))
    (define-syntax |##fast-call| (syntax-rules () ((_ f x ...) (f x ...))))
    ;; (define-structure name field ...): make-name, name?, name-field and name-field-set!. The type is made as those of (gambit) are; its names are the user's.
    (define-syntax define-structure
      (r7:lambda (x)
        (syntax-case x ()
          ((k name field ...)
           (let* ((named (r7:lambda parts (datum->syntax #'name (string->symbol (apply string-append (map (r7:lambda (p) (if (string? p) p (symbol->string (syntax->datum p)))) parts))))))
                  (fields (syntax->list #'(field ...))))
             (with-syntax ((type (named "##type-" #'name)) (make (named "make-" #'name)) (test (named #'name "?"))
                           ((get ...) (map (r7:lambda (f) (named #'name "-" f)) fields))
                           ((set ...) (map (r7:lambda (f) (named #'name "-" f "-set!")) fields))
                           ((i ...) (let loop ((l fields) (i 1)) (if (null? l) '() (cons i (loop (cdr l) (+ i 1))))))
                           ((described ...) (apply append (map (r7:lambda (f) (list f 0 #f)) fields)))
                           (make-type (datum->syntax #'k '|##structure|)) (of-type (datum->syntax #'k '|##structure-instance-of?|)) (type-type (datum->syntax #'k '|##type-type|))
                           (ref (datum->syntax #'k '|##structure-ref|)) (put (datum->syntax #'k '|##structure-set!|)) (new-id (datum->syntax #'k 'gensym)) (type-id (datum->syntax #'k '|##type-id|)))
               #'(begin
                   (define type (let ((id (new-id 'name))) (make-type type-type id 'name 8 #f '#(described ...))))
                   (define (make field ...) (make-type type field ...))
                   (define (test x) (of-type x (type-id type)))
                   (define (get x) (ref x i type get)) ...
                   (define (set x v) (put x v i type set)) ...)))))))))
