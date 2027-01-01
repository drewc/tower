;; The primitive table: everything the compiler knows about each operation.
;;
;;   (name nargs result flag ...)
;;
;; nargs   number of arguments, or #f for any number
;; result  type of the result, see types.scm: any fix flo pair string vector
;;         symbol char bool closure null record complex none
;; flags   test    is a condition; as a value gives #t/#f
;;         pure    no effect, cannot fail: can be dropped if unused, and folded
;;         fails   no effect, but may trap
;;         alloc   allocates a small, fixed amount
;;         low     only for low-level procedures; low.scm adds those operations
;; An operation with neither pure nor fails has an effect. If its name ends in !, it must be one: see check-operations.

(define primitive-list
  '(;; Pairs
    (cons 2 pair pure alloc)
    (car 1 any fails) (cdr 1 any fails)
    (set-car! 2 none) (set-cdr! 2 none)
    (%car 1 any pure) (%cdr 1 any pure)
    (%set-car! 2 none) (%set-cdr! 2 none)
    (%open-pair 1 pair pure alloc) (%open? 1 bool test pure)     ; a pair whose cdr is still to come: see src/forwards.scm

    ;; Types
    (eq? 2 bool test pure)
    (pair? 1 bool test pure) (null? 1 bool test pure)
    (fixnum? 1 bool test pure) (flonum? 1 bool test pure)
    (char? 1 bool test pure) (symbol? 1 bool test pure)
    (string? 1 bool test pure) (vector? 1 bool test pure)
    (%special? 1 bool test pure)         ; an object that is only itself, for each number: see lib/output.scm
    (%special 1 any pure) (%special-number 1 fix pure)
    (procedure? 1 bool test pure) (record? 1 bool test pure)

    ;; Generic arithmetic
    (+ 2 num fails alloc) (- 2 num fails alloc) (* 2 num fails alloc) (/ 2 num fails alloc)
    (%negate 2 num fails alloc)          ; (%negate '-1 x): * for the value of (- x), - for its errors
    (= 2 bool test fails) (< 2 bool test fails) (> 2 bool test fails)
    (<= 2 bool test fails) (>= 2 bool test fails)

    ;; The same after (declare (not safe)) in the core language; src/improve.scm makes one of the others of them.
    (%any+ 2 num fails alloc) (%any- 2 num fails alloc) (%any* 2 num fails alloc)

    ;; Fixnums
    (quotient 2 fix fails) (remainder 2 fix fails)
    (bitwise-and 2 fix fails) (bitwise-or 2 fix fails) (bitwise-xor 2 fix fails)
    (shift-left 2 fix fails) (shift-right 2 fix fails)
    (wrap+ 2 fix fails) (wrap- 2 fix fails) (wrap* 2 fix fails)
    (%fx+ 2 fix fails) (%fx- 2 fix fails) (%fx* 2 fix fails) (%fxnegate 2 fix fails)
    (%fx= 2 bool test pure) (%fx< 2 bool test pure) (%fx> 2 bool test pure)
    (%fx<= 2 bool test pure) (%fx>= 2 bool test pure)
    (%fxand 2 fix pure) (%fxor 2 fix pure) (%fxxor 2 fix pure)
    (%shift-left 2 fix pure) (%shift-right 2 fix pure)
    (%wrap+ 2 fix pure) (%wrap- 2 fix pure) (%wrap* 2 fix pure)
    (%fxquotient 2 fix pure) (%fxremainder 2 fix pure)           ; the divisor is greater than 0

    ;; Exact numbers that are not fixnums (lib/integers.scm). Except for the first two, UNCHECKED.
    (bignum? 1 bool test pure) (ratio? 1 bool test pure)
    (%ratio 2 any pure alloc) (%numerator 1 any pure) (%denominator 1 any pure)
    (%digit-count 1 fix pure) (%digit-ref 2 fix pure) (%digit-set! 3 none) (%negative-bignum? 1 bool test pure)
    (%sum-fits? 2 bool test pure) (%difference-fits? 2 bool test pure) (%product-fits? 2 bool test pure)
    (%fx-sum-fits? 2 bool test pure) (%fx-difference-fits? 2 bool test pure) (%fx-product-fits? 2 bool test pure)
    (%index? 2 bool test pure)
    (%vector-index? 2 bool test pure) (%bytes-index? 2 bool test pure)     ; of the right kind, and an index inside: any operands

    ;; Flonums
    (fixnum->flonum 1 flo fails alloc) (flonum->fixnum 1 fix fails)
    (flsqrt 1 flo fails alloc) (flfloor 1 flo fails alloc) (%need-flonum 2 flo fails alloc)
    (flonum-high 1 fix fails) (flonum-low 1 fix fails) (make-flonum 2 flo fails alloc)
    (%fl+ 2 flo pure alloc) (%fl- 2 flo pure alloc) (%fl* 2 flo pure alloc) (%fl/ 2 flo pure alloc)
    (%flonum 1 flo pure alloc)           ; UNCHECKED: a flonum, as a double
    (%promised-flonum 1 flo pure alloc)  ; the same, when the program says so: src/declare.scm
    (%any-order 1 flo pure alloc)        ; the same: a sum or product that may be computed in any order, says the program
    (%fixnum->flonum 1 flo pure alloc) (%flsqrt 1 flo pure alloc) (%flfloor 1 flo pure alloc)
    (%fl= 2 bool test pure) (%fl< 2 bool test pure) (%fl> 2 bool test pure)
    (%fl<= 2 bool test pure) (%fl>= 2 bool test pure) (%root? 2 bool test pure)

    ;; Complex numbers whose parts are both flonums (docs/COMPLEX.md). UNCHECKED, but for the test. The doubles of a quotient are x y u v,
    ;; for (x + yi) / (u + vi).
    (%flcomplex? 1 bool test pure) (%flcomplex 2 complex pure alloc) (%flreal 1 flo pure alloc) (%flimag 1 flo pure alloc)
    (%flquotient-real 4 flo pure alloc) (%flquotient-imag 4 flo pure alloc) (%flmagnitude 2 flo pure alloc)

    ;; Characters, strings, vectors
    (char->integer 1 fix fails) (integer->char 1 char fails) (%char->integer 1 fix pure) (%integer->char 1 char pure)
    (string-length 1 fix fails) (byte-ref 2 fix fails) (byte-set! 3 none)
    (vector-length 1 fix fails) (vector-ref 2 any fails) (vector-set! 3 none)
    (vector #f vector pure alloc)
    (%string-length 1 fix pure) (%byte-ref 2 fix fails) (%byte-set! 3 none)
    (%vector-length 1 fix pure) (%vector-ref 2 any fails) (%vector-set! 3 none)
    (%byte 2 fix pure) (%set-byte! 3 none) (%element 2 any pure) (%set-element! 3 none)      ; UNCHECKED: the index is known to be good

    ;; (label argument ...): what the leaf of this procedure returns, see src/leaves.scm. Only the back end makes these.
    (%leaf #f any pure) (%leaf! #f any) (%stopped? 1 bool test pure)

    ;; Symbols and records
    ;; Vectors of raw doubles. UNCHECKED are those that end in element or element!
    (f64vector? 1 bool test pure) (f64vector-length 1 fix fails) (%f64vector-length 1 fix pure)
    (f64vector-ref 2 flo fails alloc) (%f64vector-ref 2 flo fails alloc) (%f64-element 2 flo pure alloc)
    (f64vector-set! 3 none) (%f64vector-store! 3 none) (%f64vector-set! 3 none) (%set-f64-element! 3 none)      ; but for the first, of flonums
    (symbol-value 1 any fails) (set-symbol-value! 2 none) (%set-variable! 2 none) (symbol-bound? 1 bool test fails)
    (symbol-name 1 string fails) (symbol-hash 1 fix fails)
    (%record #f record pure alloc) (%record? 2 bool test pure)
    (%record-ref 2 any pure) (%record-set! 3 none)
    (%record-word 2 any pure) (%set-record-word! 3 none)    ; the same for a record of any type, if this is no raw double: `%record-fields'
    ;; Raw doubles in records; only src/places.scm makes the first and the last. (%record-with-flonums 'n type word ... flonum ...)
    (%record-with-flonums #f record pure alloc) (%record-ref-flonum 2 flo pure alloc) (%record-set-flonum! 3 none)
    (void 0 any pure) (eof-object 0 any pure)
    (%dynamic 0 any fails) (%set-dynamic! 1 none) (%dynamic-binding 1 any fails)     ; the innermost pair with this key in (%dynamic), or #f
    (%blame! 1 none) (%note-caller! 1 none)                  ; for debuggers: see lib/eval.scm
    (%line 1 none)                       ; the call that follows is here: see src/expand.scm
    (%unchecked 0 none) (%inlining 1 none) (%uninterrupted 0 none)       ; marks: see src/declare.scm
    (%thread 0 any fails) (%set-thread! 1 none) (%record-cas! 4 bool test)
    (%record-word-cas! 4 bool test)      ; the same for the library, which knows that it is a record of a type of its own
    (%hold! 0 none) (%let-go! 0 none)        ; no interruptions between these: HOLD in runtime/c/vm.h
    (%in-order! 0 none)))                    ; what is read after it is read after what was read or swapped before it: IN_ORDER there

;; Procedures provided by the target's runtime: (name number-of-arguments).
(define runtime-procedures
  '((make-vector 2) (make-f64vector 2) (%make-record 2) (make-string 2) (substring 3) (%string-append 2) (%short-subtext 3) (%short-append 3) (%make-digits 1) (%new-digits 1)
    (string->symbol 1) (%interned-symbol 1) (%substring->symbol 3) (make-symbol 1) (apply 2) (call/cc 1) (%call/cc-or 2) (%exit-to 2) (%call-at 2)
    (%suspend 1) (%schedule 0) (%poke 1) (%ready! 1) (%yield 0) (%gambit-heartbeat! 1) (%gambit-beat 0) (%sleep-until 2) (%cancel-sleep 1) (%wait-for-fd 4) (%cancel-wait-for-fd 2) (%core-count 0)
    (%read 4) (%write 4) (%open 2) (%close 1) (%error-text 1) (%exit 1) (%clock 0) (%deadline 1) (%passed? 1) (%any-of 1) (%terminal? 1) (%edit-terminal 2)
    (%stack-frame 2) (%closure-parts 1)
    (%load-module 1) (%run-command 1) (%temporary-directory 1) (%remove-directory 1) (command-line 0) (%on-signal 2) (%replay 3)
    (%change-files 3) (%file-status 3) (%set-file-times 3) (%open-directory 1) (%next-entry 1) (%real-path 1) ; for lib/files.scm
    (%start-program 2) (%wait-for-program 1)
    (%javascript 2)                     ; for the host of WebAssembly: docs/HOST.md
    (%rank! 1)                          ; for lib/priorities.scm
    (%ready? 1) (%wall-clock 0) (%gc-count 0) (%usage 1))) ; for lib/r7rs/

(define primitive-table
  (let ((t (make-table)))
    (for-each (lambda (p) (table-set! t (car p) (cdr p))) primitive-list)
    t))

(define (primitive name) (table-ref primitive-table name #f))

;; Programs can add operations and runtime procedures of their own: see host.scm.
(define (add-primitive! name . description) (table-set! primitive-table name description))
(define (add-runtime-procedure! name nargs)
  (set! runtime-procedures (cons (list name nargs) runtime-procedures)))

(define (primitive-args p) (car p))
(define (primitive-result p) (cadr p))
(define (primitive-flag? p flag) (memq flag (cddr p)))
(define (op-flag? op flag)
  (let ((p (primitive op))) (and p (primitive-flag? p flag))))
;; Can a call to op be deleted when its result is not used?
(define (op-droppable? op) (op-flag? op 'pure))
