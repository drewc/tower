;; The host interface: calling code written in the language of the target, and
;; being called by it. docs/HOST.md is the manual.
;;
;; This file is what all targets share: the forms (define-host ...), and their
;; types. The forms are macros. They note what the back end will need in the lists
;; below, and expand to ordinary definitions that use new operations:
;;
;;   (define-host (hypot (x double) (y double)) double (c "hypot"))
;;   =>  (define (hypot x y) (%host:hypot x y))
;;
;; If the call is `direct', %host:hypot is a primitive, for which the back end
;; emits code in place. Otherwise it is a runtime procedure: one that comes with
;; the program instead of the runtime.
;;
;; What an expansion consists of is ours, except for what goes through `theirs'. R7RS programs
;; have other names and strings: src/r7rs-host.scm replaces the procedures of the next section.
;;
;; A back end provides (see host-c.scm):
;;
;;                                   the tag of the bodies it understands is the name of the target: src/target.scm
;;   (host-struct-forms name body fields)   definitions for define-host-struct
;;   code for the operations in host-functions, for %host-set-type and %host-set-export

;; ---- What depends on the front end ------------------------------------------------------------

(define (theirs name) name)              ; a name that the program gave, or can use
(define (host-text x) (if (string? x) x #f))       ; a string in the program as one of bytes, or #f
(define (host-place body)                ; (file . line) of a body, or #f
  (let ((at (assq body source-lines))) (if at (cons source-file (cdr at)) #f)))
(define (host-error message form) (syntax-error message form))
;; Expressions: e, given for a parameter, as our operation f wants it; e, passed to us from there, as the program wants it.
(define (to-host f name type e) e)
(define (from-host type e) e)

;; ---- What the program declares ---------------------------------------------------------

(define-record host-function
  name          ; for error messages
  op            ; the operation, or the label of the runtime procedure
  params        ; ((name . type) ...)
  result        ; type
  flags         ; among: blocking calls-back constant
  body          ; a host-code
  target)       ; for the back end

(define-record host-code text file line)

(define-record host-type name body release number)     ; body, release: host-code; or release: #f
(define-record host-export name params result body number)

;; In reverse order.
(define host-functions '())
(define host-types '())
(define host-exports '())
(define host-type-count 0)               ; the last number given; 0 is `pointer'
(define host-export-count 0)
(define host-declarations '())           ; host-codes
(define host-links '())                  ; strings

(define (host-code-used?) (or (pair? host-functions) (pair? host-declarations) (pair? host-exports)))

(define (find-host-function op)
  (table-ref host-function-table op #f))

;; Is this parameter, a (name . type), a C double, so that a number passed to it
;; needs no tag? For improve.scm and ir-check.scm.
(define (double-parameter? p) (and (memq (cdr p) '(double float)) #t))
(define host-function-table (make-table))

;; The parameters of an operation declared with types, ((name . type) ...), or #f.
(define (typed-parameters op)
  (cond ((find-host-function op) => host-function-params)
        ((find-low-procedure op) => low-procedure-params)
        (else #f)))

;; ---- Types -----------------------------------------------------------------------------------

;; A type is a symbol, or a list:
;;
;;   (maybe T)  #f stands for the null value of the host
;;   (owned T)  (borrowed T)     results: must we release it?
;;   (consumed T)                parameters: the host takes the value over
;;   (ref T)                     parameters of callbacks: a pointer to a T, which is what we get
;;   (function (T ...) T [(if-escape value)])
;;   (list (name T) ...)         results: several

;; Basic types and what the compiler calls their values (see improve.scm).
(define basic-types
  '((int . fix) (unsigned . fix) (long . fix) (size . fix) (ssize . fix)
    (int8 . fix) (int16 . fix) (int32 . fix) (int64 . fix)
    (uint8 . fix) (uint16 . fix) (uint32 . fix) (uint64 . fix)
    (double . flo) (float . flo) (bool . bool) (char . char) (char32 . char)
    (string . string) (bytes . string) (buffer . string)
    (pointer . any) (any . any) (void . none)))

(define (type-is? type tag) (and (pair? type) (eq? (car type) tag)))
(define (type-has? type tag)             ; among the qualifiers of the type
  (and (pair? type) (memq (car type) '(maybe owned borrowed consumed))
       (or (eq? (car type) tag) (type-has? (cadr type) tag))))
;; The type without its qualifiers: a symbol, or a ref, function or list.
(define (type-base type)
  (if (and (pair? type) (memq (car type) '(maybe owned borrowed consumed ref)))
      (type-base (cadr type))
      type))

(define (find-host-type name) (find (lambda (t) (eq? (host-type-name t) name)) host-types))
(define (pointer-type? base) (or (eq? base 'pointer) (and wasm? (eq? base 'js)) (and (symbol? base) (find-host-type base) #t)))
(define (scalar-type? base) (and (memq (type-value base) '(fix flo bool char)) #t))
(define (type-value base)                ; #f if there is no such type
  (cond ((not (symbol? base)) 'any)
        ((assq base basic-types) => cdr)
        ((find-host-type base) 'any)
        ((and wasm? (eq? base 'js)) 'any)        ; anything of JavaScript: src/host-js.scm
        (else #f)))

;; Check that the type makes sense in this position: parameter result
;; callback-parameter callback-result element (of a list).
(define (check-type type position form)
  (define (bad message)
    (host-error (string-append "host type " (with-output-to-string (lambda () (write type))) ": " message ", in") form))
  (define (within? . positions) (memq position positions))
  (define (well-formed? n) (and (list? type) (>= (length type) n)))
  (define (check base)
    (cond ((eq? base 'void) (if (not (within? 'result 'callback-result)) (bad "void is only for results")))
          ((eq? base 'buffer) (if (not (within? 'parameter)) (bad "buffer is only for parameters")))
          ((eq? base 'bytes) (if (not (or wasm? (within? 'parameter 'result))) (bad "not possible here")))
          ((eq? base 'string)
           (if (and (not wasm?) (within? 'callback-result)) (bad "a callback cannot return a string, which may move"))
           (if (within? 'element) (bad "not possible in a list")))
          ((eq? base 'any) (if (not (within? 'parameter 'result)) (bad "not possible here")))))
  (cond
   ((symbol? type)
    (if (not (type-value type)) (bad "unknown"))
    (check type))
   ((not (and (pair? type) (symbol? (car type)))) (bad "bad syntax"))
   (else
    (case (car type)
      ((maybe owned borrowed consumed)
       (if (not (and (well-formed? 2) (null? (cddr type)))) (bad "bad syntax"))
       (check-type (cadr type) position form)
       (let ((base (type-base type)))
         (case (car type)
           ((maybe) (if (not (or (pointer-type? base) (memq base '(string bytes buffer)) (type-is? base 'function)))
                        (bad "maybe needs a type of pointers or strings")))
           ((owned) (if (not (and (within? 'result) (memq base '(string bytes))))
                        (bad "owned is for results that are strings or bytes")))
           ((borrowed) (if (not (and (within? 'result 'element) (find-host-type* base)))
                           (bad "borrowed is for results of a type made by define-host-type")))
           (else (if (not (and (within? 'parameter) (find-host-type* base)))
                     (bad "consumed is for parameters of a type made by define-host-type"))))))
      ((ref)
       (if (not (and (within? 'callback-parameter) (well-formed? 2) (scalar-type? (cadr type))))
           (bad "ref is for parameters of callbacks: pointers to numbers, bool or char")))
      ((function)
       (if (not (within? 'parameter)) (bad "function is only for parameters"))
       (if (not (and (well-formed? 3) (list? (cadr type)))) (bad "bad syntax"))
       (if (> (length (cadr type)) 16) (bad "at most 16 parameters"))
       (for-each (lambda (t) (check-type t 'callback-parameter form)) (cadr type))
       (check-type (caddr type) 'callback-result form)
       (check-if-escape (delete 'sync (cdddr type)) (caddr type) form))
      ((promise)
       (if (not (and wasm? (within? 'result) (well-formed? 2) (null? (cddr type)))) (bad "promise is only for results of js bodies"))
       (check-type (cadr type) position form))
      ((list)
       (if (not (within? 'result)) (bad "list is only for results"))
       (for-each (lambda (e)
                   (if (not (and (list? e) (= (length e) 2) (symbol? (car e)))) (bad "bad syntax"))
                   (check-type (cadr e) 'element form))
                 (cdr type)))
      (else (bad "unknown"))))))
(define (find-host-type* base) (and (symbol? base) (find-host-type base)))

;; What follows the result type of a callback: () or ((if-escape value)).
(define (check-if-escape rest result form)
  (if (pair? rest)
      (let ((ok? (match rest
                   ((('if-escape value))
                    (case (type-value (type-base result))
                      ((fix) (fixnum? value))
                      ((flo) (flonum? value))
                      ((bool) (or (eq? value #t) (eq? value #f)))
                      ((none) (eq? value 'void))
                      (else (eq? value #f))))
                   (_ #f))))
        (if (not ok?) (host-error "bad (if-escape value):" form)))))
(define (if-escape-value rest) (let ((e (find pair? rest))) (and e (cdr e))))      ; (value) or #f. Among what follows the result may be `sync': src/host-js.scm

;; ---- Parsing ---------------------------------------------------------------------------------------

(define (host-syntax ok? message form)
  (if (not ok?) (host-error message form)))

;; host-target: for a body in the language of another target than the one we compile for: src/host-js.scm.
(define host-target #f)
(define (body-tag) (or host-target (target-name)))
;; From bodies (target text ...) ..., the one for our target. Several strings are
;; as many lines.
(define (select-body bodies form)
  (for-each (lambda (b)
              (host-syntax (and (pair? b) (list? b) (symbol? (car b)) (pair? (cdr b)) (every host-text (cdr b)))
                           "expected a body like (c \"text\"):" form))
            bodies)
  (let ((body (assq (body-tag) bodies)))
    (if (not body)
        (host-error (string-append "no body for the target `" (symbol->string (body-tag)) "':") form))
    (let ((place (or (host-place body) (cons source-file #f))))
      (make-host-code (string-join (map host-text (cdr body)) "\n") (car place) (cdr place)))))

;; For some targets a body is an expression in the core language, with its operations and the parameters, instead of code in another
;; language: (wasm "(%file-status path 1)"). Arguments are converted; only their use shows if they have the wrong type.
(define (select-expression bodies form)
  (let ((l (read-from-string (host-code-text (select-body bodies form)))))
    (host-syntax (= (length l) 1) "expected one expression:" form)
    (car l)))
(define (text-bodies?) (target-is? 'host-bodies 'text))
(define (not-possible) (string-append "not possible for " (target-answer 'title) ":"))
(define (only-with-text form) (host-syntax (text-bodies?) (not-possible) form))
(define (select-text bodies)             ; of a declaration: without text there is nothing to declare, (wasm "")
  (let ((body (select-body bodies bodies)))
    (host-syntax (or (text-bodies?) (string=? (host-code-text body) "")) (not-possible) bodies)
    body))

(define (check-params params position form)
  (host-syntax (and (list? params)
                    (every (lambda (p) (and (list? p) (= (length p) 2) (symbol? (car p)))) params))
               "expected parameters like (x int):" form)
  (let loop ((l params))
    (if (pair? l)
        (begin (host-syntax (not (assq (caar l) (cdr l))) "a parameter appears twice:" form)
               (check-type (cadar l) position form)
               (loop (cdr l)))))
  (map (lambda (p) (cons (car p) (cadr p))) params))

(define (check-signature x form) (host-syntax (and (pair? x) (symbol? (car x))) "expected (name (parameter type) ...):" form))

;; ---- define-host ------------------------------------------------------------------------------------------

;; Does the call block, or call us back? The flag `at-load' says neither.
(define (blocks-or-calls-back? flags) (or (memq 'blocking flags) (memq 'calls-back flags)))

;; Can the call be made in the middle of our code? Then during the call nothing
;; else happens, and its result takes a bounded amount of memory.
(define (direct-call? f)
  (and (not (blocks-or-calls-back? (host-function-flags f)))
       (not (memq (type-base (host-function-result f)) '(string bytes)))))

;; Returns the operation, after telling the compiler about it.
;; The name of a call without arguments says what it is, for lib/eval.scm, which cannot make it: a constant, what a module asks of C while it
;; is loaded (the flag `at-load'), or else a call.
(define (add-host-function! name params result flags body)
  (let ((op (let loop ((n 1))
              (let ((op (symbol-append (cond ((or (pair? params) (memq 'constant flags)) '%host:) ((memq 'at-load flags) '%host-at-load:) (else '%host-call:))
                                       name (string->symbol (if (= n 1) "" (string-append "-" (number->string n)))))))
                (if (find-host-function op) (loop (+ n 1)) op))))
        (n (length params)))
    (let ((f (make-host-function name op params result flags body #f)))
      (set! host-functions (cons f host-functions))
      (table-set! host-function-table op f)
      (cond ((direct-call? f)
             (add-primitive! op n (if (pair? result) 'any (type-value result))))
            (else (add-runtime-procedure! op n)))
      op)))

(define (expand-define-host form)
  (host-syntax (and (list? form) (>= (length form) 3)) "bad define-host:" form)
  (check-signature (car form) form)
  (let* ((signature (car form)) (name (car signature)) (params (check-params (cdr signature) 'parameter signature))
         (result (cadr form))
         (flags (filter symbol? (cddr form)))
         (bodies (filter (lambda (x) (not (symbol? x))) (cddr form)))
         (js? (js-body? bodies))
         (body (and (not js?) ((if (text-bodies?) select-body select-expression) bodies signature))))
    (check-type result 'result signature)
    (for-each (lambda (flag) (host-syntax (memq flag '(blocking calls-back at-load)) "expected blocking, calls-back or a body:" signature))
              flags)
    (let ((flags (if (any (lambda (p) (type-is? (type-base (cdr p)) 'function)) params) (adjoin-flag 'calls-back flags) flags))
          (types (cons result (map cdr params))))
      (host-syntax (not (and (blocks-or-calls-back? flags) (any (lambda (t) (eq? t 'any)) types)))
                   "`any' is not possible if the call blocks or calls back, as values may move:" signature)
      (if js?
          (let ((js (js-expand-function signature name params result bodies #f (and (memq 'calls-back (filter symbol? (cddr form))) #t))))
            `(define (,(theirs name) ,@(car js)) ,(from-host (js-settled-type result) (cadr js))))
          `(define (,(theirs name) ,@(map car params))
             ,(from-host result (cons (if (text-bodies?) (add-host-function! name params result flags body) `(lambda ,(map car params) ,body))
                                      (map (lambda (p) (to-host name (car p) (cdr p) (car p))) params))))))))
;; For WebAssembly: a (js "...") body, if there is no (wasm "...") one, which needs no JavaScript.
(define (js-body? bodies) (and wasm? (assq 'js bodies) (not (assq 'wasm bodies))))
(define (adjoin-flag flag flags) (if (memq flag flags) flags (cons flag flags)))

;; ---- Constants, types, structures ---------------------------------------------------------------------------

(define (expand-define-constant form)
  (host-syntax (and (list? form) (>= (length form) 3) (symbol? (car form))) "bad define-host-constant:" form)
  (let ((name (car form)) (type (cadr form)))
    (if (and (pair? type) (eq? (car type) 'js-function))
        (begin
          (host-syntax (and (js-body? (cddr form)) (list? type) (= (length type) 2) (list? (cadr type)))
                       "expected (define-host-constant name (js-function (parameter ...)) (js ...)):" form)
          `(define ,(theirs name) ,(js-add-text! (cadr type) (js-select-body (cddr form) form))))
        (expand-constant-of name type form))))
(define (expand-constant-of name type form)
  (check-type type 'result form)
  (host-syntax (not (eq? type 'void)) "a constant has a value:" form)
  `(define ,(theirs name)
     ,(from-host type (cond ((js-body? (cddr form)) (cadr (js-expand-function form name '() type (cddr form) #t #f)))
                            ((text-bodies?) (list (add-host-function! name '() type '(constant) (select-body (cddr form) form))))
                            (else (select-expression (cddr form) form))))))

(define (set-type-form number descriptor) `(define ,(gensym "%host-type") (%host-set-type ,number ,descriptor)))

(define (expand-define-type form)
  (if (and (list? form) (>= (length form) 2) (symbol? (car form)) wasm? (assq 'js (filter pair? (cdr form))))
      (js-expand-type form)
      (expand-c-type form)))
(define (expand-c-type form)
  (only-with-text form)
  (host-syntax (and (list? form) (>= (length form) 2) (symbol? (car form))) "bad define-host-type:" form)
  (let* ((name (car form))
         (release? (lambda (x) (and (pair? x) (eq? (car x) 'release))))
         (release (find release? (cdr form)))
         (body (select-body (filter (lambda (x) (not (release? x))) (cdr form)) form))
         (number (+ host-type-count 1))
         (descriptor (symbol-append '%type: name)))
    (if (and interactive? (find-host-type name)) (set! host-types (delete (find-host-type name) host-types)))
    (host-syntax (not (type-value name)) "this host type exists already:" form)
    (host-syntax (< number 256) "too many host types:" form)
    (let ((release (and release (select-body (cdr release) form))))
      (set! host-type-count number)
      (set! host-types (cons (make-host-type name body release number) host-types))
      `(begin
         (define ,descriptor
           (%record #t ',name '(address)
                    ,(if release
                         `(lambda (it)
                            (,(add-host-function! (symbol-append 'release- name) (list (cons 'it (list 'consumed name)))
                                                  'void '() release)
                             it))
                         #f)))
         (define (,(theirs (symbol-append name '?)) x) (%record? x ,descriptor))
         ,(set-type-form number descriptor)))))

;; (define-host-struct name (c "struct s") (field type [(c "expression")]) ...)
(define (expand-define-struct form)
  (only-with-text form)
  (host-syntax (and (list? form) (>= (length form) 2) (symbol? (car form))) "bad define-host-struct:" form)
  (let* ((field? (lambda (x) (and (pair? x) (pair? (cdr x)) (symbol? (cadr x)))))
         (fields (filter field? (cdr form)))
         (body (select-body (filter (lambda (x) (not (field? x))) (cdr form)) form)))
    (for-each (lambda (f)
                (host-syntax (and (list? f) (or (type-value (cadr f)) (eq? (cadr f) (car form)))
                                  (or (scalar-type? (cadr f)) (pointer-type? (cadr f)) (eq? (cadr f) (car form))))
                             "fields must be numbers, bool, char or pointers:" f))
              fields)
    `(begin
       ,@(host-struct-forms (car form) (host-code-text body)
                            (map (lambda (f)
                                   (list (car f) (cadr f)
                                         (and (pair? (cddr f)) (host-code-text (select-body (cddr f) f)))))
                                 fields)))))

;; ---- define-for-host ---------------------------------------------------------------------------------------------

(define (expand-define-for-host form)
  (only-with-text form)
  (host-syntax (and (list? form) (>= (length form) 4)) "bad define-for-host:" form)
  (check-signature (car form) form)
  (let* ((signature (car form)) (name (car signature)) (params (check-params (cdr signature) 'callback-parameter signature))
         (result (cadr form)) (rest (cddr form))
         (escape (if (type-is? (car rest) 'if-escape) (list (car rest)) '()))
         (rest (if (pair? escape) (cdr rest) rest))
         (number host-export-count) (body (select-body (list (car rest)) signature)))
    (check-type result 'callback-result signature)
    (check-if-escape escape result signature)
    (host-syntax (<= (length params) 16) "at most 16 parameters:" signature)
    (host-syntax (< number 256) "too many procedures for the host:" signature)
    (host-syntax (pair? (cdr rest)) "no body:" signature)
    (set! host-export-count (+ number 1))
    (set! host-exports
          (cons (make-host-export name params (cons result escape) body number)
                (filter (lambda (e) (not (and interactive? (string=? (host-code-text (host-export-body e)) (host-code-text body)))))
                        host-exports)))
    `(begin
       (define (,(theirs name) ,@(map (lambda (p) (theirs (car p))) params)) ,@(cdr rest))
       (define ,(gensym "%host-export")
         (%host-set-export ,number ,(from-host (list 'function (map cdr params) result) (theirs name)))))))

;; ---- The forms -------------------------------------------------------------------------------------------------------

(add-primitive! '%host-set-type 2 'none)
(add-primitive! '%host-set-export 2 'none)
(add-primitive! '%host-watch 1 'none)
(add-primitive! '%kind-of 1 'any)        ; for WebAssembly: the kind of an object (docs/VALUES.md), or 0
(add-primitive! '%set-kind! 2 'none)
(add-primitive! '%set-length! 2 'none)      ; the same, for bytevectors that become shorter

(register-macro! 'define-host (lambda form (expand-define-host form)))
(register-macro! 'define-host-constant (lambda form (expand-define-constant form)))
(register-macro! 'define-host-type (lambda form (expand-define-type form)))
(register-macro! 'define-host-struct (lambda form (expand-define-struct form)))
(register-macro! 'define-for-host (lambda form (expand-define-for-host form)))
(register-macro! 'host-declare (lambda bodies (expand-declare bodies)))
(register-macro! 'host-link (lambda bodies (expand-link bodies)))
(define (expand-declare bodies)
  (let ((body (select-text bodies))) (if (text-bodies?) (set! host-declarations (cons body host-declarations))))
  '(begin))
(define (expand-link bodies)
  (let ((body (select-text bodies))) (if (text-bodies?) (set! host-links (cons (host-code-text body) host-links))))
  '(begin))

;; ---- What runs first -------------------------------------------------------------------------------------------------

;; At the start of each program or module with host code (compile.scm): be prepared for crashes; and the runtime, which
;; knows types by number, learns what `pointer' is, 0. Others follow where they are defined.
(define (host-setup)
  (if (host-code-used?)
      (list '(prim %host-watch (global %host-output)) '(prim %host-set-type '0 (global %type:pointer)))
      '()))

;; ---- In the REPL ------------------------------------------------------------------------------------------------------

;; There, definitions can be made again, and those with mistakes are forgotten.
(define interactive? #f)
(define (all-host-code) (list host-functions host-types host-exports host-declarations host-links))
(define (set-all-host-code! l)
  (match l
    ((functions types exports declarations links)
     (set! host-functions functions) (set! host-types types) (set! host-exports exports)
     (set! host-declarations declarations) (set! host-links links))))
