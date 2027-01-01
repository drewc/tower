;; The nodes of the core language and of the IR, described once. For programs that look at them or make new ones: (tower ast) and (tower ir),
;; docs/COMPILER-LIBRARY.md. The passes of the compiler itself take the lists apart with `match', which is shorter there and costs nothing.
;;
;; A description is (kind tag part ...), a part (name what), or (name what rest) for all that is left, or (name what default) if one need not say it.
;; What it can be: a node or a list of nodes; a variable, variables, or a label, where they are bound or assigned; bindings, ((variable node) ...); a symbol;
;; a name, which is a symbol or #f; a count; a flag; a datum; a note, for messages only.
;;
;; With the prefix ast- or ir-, each kind has a constructor, a predicate, and an accessor for each part: make-ast-if, ast-if?, ast-if-test ...

(define core-nodes
  '((constant quote (value datum))
    (global global (name symbol))
    (set-local set-local! (variable variable) (value node))
    (set-global set-global! (name symbol) (value node))
    (if if (test node) (then node) (else node))
    (begin begin (expressions node rest))
    (let let (bindings bindings) (body node))
    (letrec letrec (bindings bindings) (body node))
    (lambda lambda (name name) (parameters variables) (rest? flag) (body node) (source note (#f)))
    (operation prim (name symbol) (operands node rest))
    (call call (operator node) (operands node rest))
    (specialized specialized (expression node))
    (hint hint (kind symbol) (expressions node rest))
    (definition define (name symbol) (value node))))

(define ir-nodes
  '((constant quote (value datum))
    (static-closure proc (label symbol))
    (global (global %global) (name symbol))
    (set-global set-global! (name symbol) (value node))
    (captured free (index count))
    (closure closure (label symbol) (values node rest))
    (closure-set closure-set! (closure node) (index count) (value node))
    (known known (label symbol) (closure node rest))
    (unchecked unchecked (procedure node))
    (let let (variable variable) (value node) (body node))
    (do do (operation node) (body node))
    (call call (variable variable) (operator node) (operands nodes) (body node))
    (tail-call tail (operator node) (operands nodes))
    (return return (value node))
    (if if (test node) (then node) (else node))
    (join join (label label) (parameters variables) (after node) (body node))
    (loop loop (label label) (parameters variables) (initial nodes) (body node))
    (goto goto (label label) (operands node rest))
    (procedure proc (label symbol) (parameters variables) (rest? flag) (captured count) (body node) (description note (#f () () (#f) ())))
    (operation #f (name symbol) (operands node rest))))       ; (car x), and all others: the name is the tag

(define-record grammar prefix tags)      ; tag -> its description
(define (new-grammar prefix nodes)
  (let ((tags (make-table)))
    (for-each (lambda (n) (for-each (lambda (tag) (if (not (table-has? tags tag)) (table-set! tags tag n))) (if (list? (cadr n)) (cadr n) (list (cadr n))))) nodes)
    (make-grammar prefix tags)))
(define core-grammar (new-grammar "ast-" core-nodes))
(define ir-grammar (new-grammar "ir-" ir-nodes))

;; The description of a node that is no variable; or #f
(define (description-of-node g x)
  (define tags (grammar-tags g))
  (cond ((not (and (pair? x) (symbol? (car x)))) #f)
        ((and (eq? (car x) 'proc) (> (length x) 2)) (assq 'procedure ir-nodes))    ; (proc label) is a value
        (else (table-ref tags (car x) (table-ref tags #f #f)))))
(define (parts-of-node x description) (if (cadr description) (cdr x) x))
(define (rest-part? part) (and (pair? (cddr part)) (eq? (caddr part) 'rest)))

;; What follows the parts is the origin of the operation (docs/IR.md).
(define (without-origin x description)
  (if (any rest-part? (cddr description)) x (list-head x (min (length x) (+ 1 (length (cddr description)))))))

;; The same node with (f what part) instead of each part. What follows the parts, the origin of an operation, stays.
(define (map-parts f x description)
  (let ((new (let loop ((parts (cddr description)) (l (parts-of-node x description)))
               (cond ((or (null? parts) (null? l)) l)
                     ((rest-part? (car parts)) (map (lambda (y) (f (cadr (car parts)) y)) l))
                     (else (let ((a (f (cadr (car parts)) (car l)))) (cons a (loop (cdr parts) (cdr l)))))))))
    (if (cadr description) (cons (car x) new) new)))
(define (map-nodes-of-part f what x)
  (case what
    ((node) (f x))
    ((nodes) (map f x))
    ((bindings) (map (lambda (b) (list (car b) (f (cadr b)))) x))
    (else x)))

;; f gets each node, those inside of it first, and returns what stands in its place. Variables are nodes where they are used, not where they are bound.
(define (map-nodes g f x)
  (let walk ((x x))
    (let ((description (description-of-node g x)))
      (f (if description (map-parts (lambda (what part) (map-nodes-of-part walk what part)) x description) x)))))
;; ... and here those inside after it.
(define (for-each-node g f x)
  (let walk ((x x))
    (let ((description (description-of-node g x)))
      (f x)
      (if description (map-parts (lambda (what part) (map-nodes-of-part walk what part) #f) x description))
      (void))))

;; ---- Procedures for programs --------------------------------------------------------------------------

(define (part-is? what x)
  (case what
    ((node) (or (var? x) (pair? x)))
    ((nodes) (and (list? x) (every (lambda (y) (part-is? 'node y)) x)))
    ((variable) (or (not x) (var? x)))
    ((variables) (and (list? x) (every var? x)))
    ((label) (label? x))
    ((bindings) (and (list? x) (every (lambda (b) (and (list? b) (= (length b) 2) (var? (car b)) (part-is? 'node (cadr b)))) x)))
    ((symbol) (symbol? x))
    ((name) (or (not x) (symbol? x)))
    ((count) (and (fixnum? x) (>= x 0)))
    ((flag) (boolean? x))
    (else #t)))

(define (node-procedures g nodes)        ; ((name . procedure) ...)
  (define (name . l) (string->symbol (string-append* (map (lambda (x) (if (symbol? x) (symbol->string x) x)) l))))
  (define prefix (grammar-prefix g))
  (append-map
   (lambda (d)
     (define kind (car d))
     (define make (name "make-" prefix kind))
     (define (is? x) (eq? (description-of-node g x) d))
     (define (good part x) (if (part-is? (cadr part) x) x (error (string-append (symbol->string make) ": " (symbol->string (car part)) ", a " (symbol->string (cadr part)) ", cannot be") x)))
     (define (new . l)
       (define values
         (let loop ((parts (cddr d)) (l l))
           (cond ((null? parts) (if (null? l) '() (error (string-append (symbol->string make) ": too many parts:") l)))
                 ((rest-part? (car parts)) (map (lambda (x) (good (car parts) x)) l))
                 ((pair? l) (let ((a (good (car parts) (car l)))) (cons a (loop (cdr parts) (cdr l)))))
                 ((pair? (cddar parts)) (list (caddr (car parts))))
                 (else (error (string-append (symbol->string make) ": missing:") (caar parts))))))
       (cond ((not (cadr d)) values) ((pair? (cadr d)) (cons (caadr d) values)) (else (cons (cadr d) values))))
     (define (accessor part i)
       (define this (name prefix kind "-" (car part)))
       (cons this
             (lambda (x)
               (if (not (is? x)) (error (string-append (symbol->string this) ": not a node of this kind:") (node->data g x)))
               (let ((l (list-tail (parts-of-node x d) i))) (if (rest-part? part) l (car l))))))
     (cons* (cons make new) (cons (name prefix kind "?") is?)
            (map accessor (cddr d) (iota (length (cddr d))))))
   nodes))

;; ---- Written and read ------------------------------------------------------------------------------------

;; Core as data: a variable is x.12, as in the IR (src/ir-data.scm), and of the source of a procedure there is only the place. An inlined procedure of the optimized program is
;; #(inlined name).
(define (core->data x) (node->data core-grammar x))
(define (node->data g x)
  (define (variable v) (and v (ir-name v)))
  (define (part what x)
    (case what
      ((variable) (variable x)) ((variables) (map variable x)) ((label) (ir-name x))
      ((bindings) (map (lambda (b) (list (variable (car b)) (walk (cadr b)))) x))
      ((nodes) (map walk x))
      ((node) (walk x))
      ((note) (list (if (pair? x) (car x) #f)))
      (else x)))
  (define (walk x)
    (let ((description (description-of-node g x)))
      (cond ((var? x) (variable x))
            ((not description) x)
            ((not (eq? (car x) 'quote)) (map-parts part (without-origin x description) description))
            ((inlinee? (cadr x)) (list 'quote (vector 'inlined (car (inlinee-description (cadr x))))))
            (else (constant->data (cadr x))))))
  (walk x))

(define (data->core data)                ; one item
  (define records (make-table))
  (define (wrong what x) (error (string-append "not the core language: " what) x))
  (define (variable name)
    (cond ((not (and (symbol? name) (numbered-name name))) (wrong "a variable without a number:" name))
          ((table-ref records name #f))
          (else (let* ((n (numbered-name name)) (v (make-var (car n) (cdr n) 0 0 #f #f #f #f)))
                  (set! var-counter (max var-counter (cdr n)))
                  (table-set! records name v)
                  v))))
  (define (part what x)
    (case what
      ((variable) (variable x)) ((variables) (map variable x))
      ((bindings) (map (lambda (b) (list (variable (car b)) (walk (cadr b)))) x))
      ((node) (walk x))
      (else x)))
  (define (walk x)
    (cond ((symbol? x) (variable x))
          ((and (pair? x) (eq? (car x) 'coded)) (list 'quote (decoded (cadr x))))
          ((description-of-node core-grammar x) => (lambda (d) (if (eq? (car x) 'quote) x (map-parts part x d))))
          (else (wrong "no such form:" x))))
  (walk data))

;; ---- Is this a program in the core language? -------------------------------------------------------------

;; For what somebody else has made or changed; the front ends are not checked. The IR has src/ir-check.scm.
(define (check-core items)
  (define (wrong what x) (error (string-append "not the core language: " what) (core->data x)))
  (define (check-all l scope) (for-each (lambda (x) (check x scope)) l))
  (define (check x scope)
    (define d (description-of-node core-grammar x))
    (define (parts-good? parts l)
      (cond ((null? parts) (null? l))
            ((rest-part? (car parts)) (every (lambda (y) (part-is? (cadr (car parts)) y)) l))
            (else (and (pair? l) (part-is? (cadr (car parts)) (car l)) (parts-good? (cdr parts) (cdr l))))))
    (cond ((var? x) (if (not (memq x scope)) (wrong "a variable is used where it is not bound:" x)))
          ((not d) (wrong "no such form:" x))
          ((not (and (list? x) (parts-good? (cddr d) (cdr x)))) (wrong "parts are missing, or of the wrong kind:" x))
          (else
           (case (car x)
             ((let) (check-all (map cadr (cadr x)) scope) (check (caddr x) (append (map car (cadr x)) scope)))
             ((letrec) (let ((scope (append (map car (cadr x)) scope))) (check-all (map cadr (cadr x)) scope) (check (caddr x) scope)))
             ((lambda) (check (list-ref x 4) (append (caddr x) scope)))
             ((set-local!) (check (cadr x) scope) (check (caddr x) scope))
             ((begin) (if (null? (cdr x)) (wrong "it has no value:" x)) (check-all (cdr x) scope))
             ((define) (wrong "a definition can only be at top level:" x))
             ((prim)
              (let ((p (primitive (cadr x))))
                (if (not p) (wrong "no such operation:" x))
                (if (and (primitive-args p) (not (= (primitive-args p) (length (cddr x))))) (wrong "wrong number of operands:" x))
                (check-all (cddr x) scope)))
             (else (for-each-core (lambda (y) (check y scope)) x))))))
  (for-each (lambda (i)
              (if (and (pair? i) (eq? (car i) 'define))
                  (if (and (list? i) (= (length i) 3) (symbol? (cadr i))) (check (caddr i) '()) (wrong "a bad definition:" i))
                  (check i '())))
            items))
