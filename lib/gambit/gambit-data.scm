;;; gambit-data.scm -- part of gambit.sld: fixnums, constants, keywords, structures, several values, tables.

;; ---- The names with ##: the operation without a check. Those that are not renamed core operations are ordinary procedures here.
(define-syntax define-same
  (syntax-rules () ((_ (new old) ...) (begin (define new old) ...))))
(define (|##pair?| x) (pair? x))
(define (|##null?| x) (null? x))
(define (|##eq?| a b) (eq? a b))
(define (|##not| x) (not x))
(define (|##cons| a b) (cons a b))
(define (|##vector?| x) (vector? x))
(define (|##procedure?| x) (procedure? x))
(define (|##string?| x) (string? x))
(define (|##symbol?| x) (symbol? x))
(define (|##number?| x) (number? x))
(define (|##fixnum?| x) (fixnum? x))
(define (|##cadr| x) (|##car| (|##cdr| x)))
(define (|##length| l) (let loop ((l l) (n 0)) (if (pair? l) (loop (|##cdr| l) (|##fx+| n 1)) n)))
(define (|##list-tail| l k) (if (eq? k 0) l (|##list-tail| (|##cdr| l) (|##fx-| k 1))))
(define |##apply| apply)
(define (|##memq| x l) (memq x l))
(define (|##eqv?| a b) (eqv? a b))
(define-same (|##list| list) (|##append| append) (|##vector| vector))
(define (|##vector-set!| v i x) (%set-record-word! v i x) v)
(define |##make-vector| (case-lambda ((n) (make-vector n 0)) ((n fill) (make-vector n fill))))     ; no list of the fill for each call
(define (no-vector? x) #f)                ; s8vector? and other types that Tower does not have
(define (u8vector? x) (bytevector? x))
(define (u8vector-length x) (bytevector-length x))
(define (u8vector-ref x i) (bytevector-u8-ref x i))
(define (u8vector-set! x i y) (bytevector-u8-set! x i y))
(define-same (u8vector bytevector) (make-u8vector make-bytevector))

;; ---- Processors: one unless TOWER_CORES says otherwise, as Tower's scheduler will count them when the first thread starts.
(host-declare (c "#include <stdlib.h>") (wasm ""))
(define-host (count-processors) int
  (c "setenv(\"TOWER_CORES\", \"1\", 0); long n = strtol(getenv(\"TOWER_CORES\"), NULL, 10); return n < 1 ? 1 : n > 256 ? 256 : (int)n;") (wasm "1"))
(define processors (count-processors))

;; What is ours and changes in several steps, on several processors: one lock for all of it, and who has it is not stopped for another thread.
;; Nothing inside may raise an error, wait, or call a procedure of the program. On one processor nothing is added: there a thread may still be
;; stopped in the middle of a change of a table, which Gambit does not do (that costs a sixth of each table operation to prevent).
(define shared-lock (vector #f))
(define-syntax atomically
  (syntax-rules ()
    ((_ e) (if (eq? processors 1) e
               (begin (%hold!)
                      (let spin () (if (not (%record-word-cas! shared-lock 0 #f #t)) (spin)))
                      (let ((r e)) (vector-set! shared-lock 0 #f) (%let-go!) r))))))

;; ---- Fixnums
;; Those without ## check what they get, all of it, and that the result is a fixnum: errors as Gambit has them. tests/gerbil/same/same.py compares.
(define (all? ok? type who l)             ; raises the error for the first that is not
  (let loop ((r l) (i 1)) (cond ((null? r) #t) ((ok? (car r)) (loop (cdr r) (+ i 1))) (else (raise-type-error type who l i)))))
(define (all-fixnums who . l) (all? fixnum? 'FIXNUM who l))
(define (all-flonums who . l) (all? flonum? 'FLONUM who l))
(define (overflow who . l) (raise (make-gambit-exception 'fixnum-overflow-exception 'procedure who 'arguments l)))
(define (divided-by-zero who . l) (raise (make-gambit-exception 'divide-by-zero-exception 'procedure who 'arguments l)))
(define (out-of-range i who . l) (raise (make-gambit-exception 'range-exception 'arg-id i 'procedure who 'arguments l)))
(define-syntax define-fixnum-tests
  (syntax-rules ()
    ((_ (name op) ...)
     (begin (define (name a b) (if (and (fixnum? a) (fixnum? b)) (op a b) (all-fixnums 'name a b))) ...))))
(define-fixnum-tests (fx= |##fx=|) (fx< |##fx<|) (fx> |##fx>|) (fx<= |##fx<=|) (fx>= |##fx>=|) (fxand |##fxand|) (fxior |##fxior|) (fxxor |##fxxor|))
(define-syntax define-fixnum-arithmetic   ; the names without %: for others, who may give more than two
  (syntax-rules ()
    ((_ (name who op) ...)
     (begin (define (name a b) (if (and (fixnum? a) (fixnum? b)) (let ((n (op a b))) (if (fixnum? n) n (overflow 'who a b))) (all-fixnums 'who a b))) ...))))
(define-fixnum-arithmetic (checked+ fx+ +) (checked- fx- -) (checked* fx* *))
(define (fxzero? a) (if (fixnum? a) (eq? a 0) (all-fixnums 'fxzero? a)))
(define (|##fxzero?| a) (eq? a 0))
(define (fxpositive? a) (if (fixnum? a) (|##fx>| a 0) (all-fixnums 'fxpositive? a)))
(define (fxnegative? a) (if (fixnum? a) (|##fx<| a 0) (all-fixnums 'fxnegative? a)))
;; The usual case first, and small enough to be inlined: fixnums, a positive divisor, few bits.
(define (|##fxquotient| a b) (%fxquotient a b))
(define (|##fxremainder| a b) (%fxremainder a b))
(define-syntax define-divisions
  (syntax-rules ()
    ((_ (name op general) ...)
     (begin (define (name a b)
              (if (and (fixnum? a) (fixnum? b) (|##fx>=| a 0) (|##fx>| b 0)) (op a b)
                  (begin (all-fixnums 'name a b) (if (eq? b 0) (divided-by-zero 'name a b)) (let ((n (general a b))) (if (fixnum? n) n (overflow 'name a b)))))) ...))))
(define-divisions (fxquotient %fxquotient quotient) (fxremainder %fxremainder remainder) (fxmodulo %fxremainder modulo))
(define (|##fxmodulo| a b) (fxmodulo a b))
(define (shifted-left who n k)
  (cond ((and (|##fx<| k 60) (fixnum? (* n (shift-left 1 k)))) (shift-left n k)) ((eq? n 0) 0) (else (overflow who n k))))
(define (shifted-right n k) (shift-right n (if (|##fx>| k 60) 60 k)))
(define (fxarithmetic-shift n k)
  (all-fixnums 'fxarithmetic-shift n k)
  (if (|##fx>=| k 0) (shifted-left 'fxarithmetic-shift n k) (shifted-right n (- k))))
(define (fxarithmetic-shift-left n k)
  (all-fixnums 'fxarithmetic-shift-left n k)
  (if (|##fx<| k 0) (out-of-range 2 'fxarithmetic-shift-left n k) (shifted-left 'fxarithmetic-shift-left n k)))
(define (fxarithmetic-shift-right n k)
  (all-fixnums 'fxarithmetic-shift-right n k)
  (if (|##fx<| k 0) (out-of-range 2 'fxarithmetic-shift-right n k) (shifted-right n k)))
(define (fxwraparithmetic-shift-left n k)
  (all-fixnums 'fxwraparithmetic-shift-left n k)
  (if (or (|##fx<| k 0) (|##fx>| k 60)) (out-of-range 2 'fxwraparithmetic-shift-left n k) (|##fxwraparithmetic-shift-left| n k)))
;; Of exact arguments Gambit gives exact results where it can tell what they are, and has no logarithm of 0, nor a negative power of it.
(define (number who x arguments i) (if (not (number? x)) (raise-type-error 'NUMBER who arguments i)))
(define (power-of-2? n) (and (> n 0) (eqv? (integer:and n (- n 1)) 0)))
(define (log2 x base)
  (define (power? x) (and (exact? x) (real? x) (positive? x) (power-of-2? (numerator x)) (power-of-2? (denominator x))))
  (define (exponent x) (- (integer-length (numerator x)) (integer-length (denominator x))))
  (if (and (power? x) (power? base))
      (/ (exponent x) (exponent base))
      (let ((a (log x)) (b (log base))) (if (eq? a 0) 0 (/ a b)))))
(define log
  (case-lambda ((x) (cond ((eq? x 0) (out-of-range 1 'log x)) ((eqv? x 1) 0) (else (r7:log x))))
               ((x base) (number 'log x (list x base) 1) (number 'log base (list x base) 2)
                         (cond ((eq? x 0) (out-of-range 1 'log x base)) ((or (eq? base 0) (eqv? base 1)) (out-of-range 2 'log x base)) (else (log2 x base))))))
(define atan
  (case-lambda ((x) (if (eq? x 0) 0 (r7:atan x)))
               ((y x) (if (not (real? y)) (raise-type-error 'REAL 'atan (list y x) 1))
                      (if (not (real? x)) (raise-type-error 'REAL 'atan (list y x) 2))
                      (cond ((or (nan? y) (nan? x)) +nan.0)
                            ((eq? y 0) (cond ((if (exact? x) (negative? x) (< (/ 1. x) 0.)) 3.141592653589793) ((exact? x) 0) (else 0.)))
                            ((eq? x 0) (if (if (flonum? y) (< (/ 1. y) 0.) (negative? y)) -1.5707963267948966 1.5707963267948966))
                            (else (r7:atan y x))))))
(define (integer-nth-root n k)            ; the largest r with r^k <= n
  (exact-integer 'integer-nth-root n (list n k) 1)
  (exact-integer 'integer-nth-root k (list n k) 2)
  (if (< n 0) (out-of-range 1 'integer-nth-root n k))
  (if (<= k 0) (out-of-range 2 'integer-nth-root n k))
  (if (or (< n 2) (eqv? k 1))
      n
      (let loop ((r (integer:shift 1 (quotient (+ (integer-length n) k -1) k))))       ; Newton, from above
        (let ((next (quotient (+ (* (- k 1) r) (quotient n (r7:expt r (- k 1)))) k)))
          (if (< next r) (loop next) r)))))
(define (|##integer-nth-root| n k) (integer-nth-root n k))
(define (exact-root x k)                  ; #f if x, exact and positive, has no exact one
  (let ((n (integer-nth-root (numerator x) k)) (d (integer-nth-root (denominator x) k)))
    (and (= (r7:expt n k) (numerator x)) (= (r7:expt d k) (denominator x)) (/ n d))))
(define (expt x y)
  (number 'expt y (list x y) 2)
  (number 'expt x (list x y) 1)
  (cond ((eq? y 0) 1)
        ((and (exact? y) (integer? y)) (if (and (eq? x 0) (negative? y)) (out-of-range 1 'expt x y) (r7:expt x y)))
        ((eqv? x 1) 1)
        ((eq? x 0) (cond ((and (flonum? y) (nan? y)) y) ((or (negative? (real-part y)) (and (not (real? y)) (= (real-part y) 0))) (out-of-range 1 'expt x y)) ((exact? y) 0) (else 0.)))
        ((and (exact? y) (real? y) (exact? x) (real? x))
         (cond ((negative? x)
                (if (eqv? (denominator y) 2) (make-rectangular 0 (let ((m (expt (- x) y))) (if (eqv? (modulo (numerator y) 4) 1) m (- m)))) (r7:expt x y)))
               ((exact-root x (denominator y)) => (lambda (r) (r7:expt r (numerator y))))
               (else (r7:expt x y))))
        (else (r7:expt x y))))
(define (|##log| x . base) (apply log x base))
(define (|##atan| y . x) (apply atan y x))
(define (|##expt| x y) (expt x y))
(define (fxeven? n) (if (fixnum? n) (even? n) (all-fixnums 'fxeven? n)))
(define (fxodd? n) (if (fixnum? n) (odd? n) (all-fixnums 'fxodd? n)))
(define (|##fxarithmetic-shift-left| n k) (shift-left n k))
(define (|##fxarithmetic-shift-right| n k) (shift-right n k))
(define (|##fxarithmetic-shift| n k) (if (|##fx>=| k 0) (shift-left n k) (shift-right n (|##fx-| 0 k))))
(define (|##fxbit-set?| i n) (odd? (shift-right n i)))
(define (|##fl>| a b) (declare (flonum) (not safe)) (> a b))
(define |##max-fixnum| 1152921504606846975)     ; ours have a bit less than Gambit's
(define |##min-fixnum| -1152921504606846976)

;; ---- Objects that are only themselves: constants of Tower
(define special? %special?)
(define |#!key| (%named-special 'key))
(define |#!rest| (%named-special 'rest))
(define |#!optional| (%named-special 'optional))
(define |#!unbound| (%named-special 'unbound))
(define absent (%named-special 'absent))
(define (|##absent-object|) absent)
(define script-marker (%named-special 'script))
(define (|##script-marker|) script-marker)
(define-record-type box (box value) box? (value box-value set-box-value!))
(define (unbox b) (if (box? b) (box-value b) (raise-type-error 'BOX 'unbox (list b) 1)))
(define (set-box! b x) (if (box? b) (set-box-value! b x) (raise-type-error 'BOX 'set-box! (list b x) 1)))


;; ---- Symbols and keywords
;; Their hash has to be Gambit's: the compiler of Gerbil makes tables from it for `case'. It is that of Fowler, Noll and Vo, FNV-1a with 32 bits (public domain), of
;; the characters, of which Gambit keeps 29 bits.
(define (hash-step h c) (|##fxand| (|##fx*| (|##fxxor| h c) 16777619) 4294967295))
(define (hash-of-text s)
  (declare (not interrupts-enabled))
  (let ((n (string-length s)))
    (let loop ((i 0) (h 2166136261)) (if (|##fx=| i n) (|##fxand| h 536870911) (loop (|##fx+| i 1) (hash-step h (char->integer (string-ref s i))))))))
;; Keywords are Tower's.
(define (string->keyword s) (%string->keyword s))
(define (keyword->string k) (if (keyword? k) (%keyword->string k) (raise-type-error 'KEYWORD 'keyword->string (list k) 1)))
(define (keyword-hash k) (hash-of-text (keyword->string k)))
(define (string->uninterned-keyword s) (make-%keyword (string-copy s)))
(define (|##find-interned-keyword| s) (%find-keyword (string->utf8 s)))
(define (uninterned-keyword? x) (and (keyword? x) (not (eq? x (|##find-interned-keyword| (keyword->string x))))))
(define (string->uninterned-symbol s . hash) (tower:make-symbol (string->utf8 s)))
(define (uninterned-symbol? x) (and (symbol? x) (not (eq? x (string->symbol (symbol->string x))))))
(define gensym-count -1)
(define (gensym . prefix)
  (let ((n (atomically (begin (set! gensym-count (+ gensym-count 1)) gensym-count))))
    (string->uninterned-symbol (string-append (if (pair? prefix) (symbol->string (car prefix)) "g") (r7:number->string n)))))
;; The count, so that a compiler can name what is in a module as if it had compiled nothing before; a new one, if given
(define (%gambit-gensym-count . new) (let ((n gensym-count)) (if (pair? new) (set! gensym-count (car new))) n))
;; The compiler of Gerbil asks for the same symbols again and again: the last hashes are kept, a place for each of 4096 values of
;; Tower's own hash, which the symbol has. A place holds one pair (symbol . hash), so threads never see half of it.
(define symbol-hashes (make-vector 4096 '(#f . 0)))
(define (symbol-hash s) (kept-symbol-hash s))
(define (kept-symbol-hash s)
  (let* ((i (|##fxand| (tower:symbol-hash s) 4095)) (kept (|##vector-ref| symbol-hashes i)))
    (if (eq? (|##car| kept) s) (|##cdr| kept)
        (let ((h (hash-of-text (symbol->string s))))
          (|##vector-set!| symbol-hashes i (cons s h))
          h))))
(define (|##symbol-hash| s) (if (symbol? s) (symbol-hash s) (keyword-hash s)))
(define (eq?-hash x) (hash-by-identity x))
(define (equal?-hash x) (hash (if (number-vector? x) (number-vector-elements x) x)))

;; ---- Structures. The type of types is its own type.
;; Compiled code calls it everywhere: no list of the fields, if they are few
(define-syntax define-structure-maker
  (syntax-rules ()
    ((_ name fields ...) (define name (case-lambda fields ... ((type . rest) (apply %record type rest)))))))
(define-structure-maker |##structure|
  ((t) (%record t)) ((t a) (%record t a)) ((t a b) (%record t a b)) ((t a b c) (%record t a b c)) ((t a b c d) (%record t a b c d))
  ((t a b c d e) (%record t a b c d e)) ((t a b c d e f) (%record t a b c d e f)) ((t a b c d e f g) (%record t a b c d e f g))
  ((t a b c d e f g h) (%record t a b c d e f g h)))
(define |##type-type| (%record #f '|##type-5| 'type 8 #f '#(id 1 #f name 5 #f flags 5 #f super 5 #f fields 5 #f)))
(|##vector-set!| |##type-type| 0 |##type-type|)
(define (|##type-id| t) (|##vector-ref| t 1))
(define (|##type-name| t) (|##vector-ref| t 2))
(define (|##type-flags| t) (|##vector-ref| t 3))
(define (|##type-super| t) (|##vector-ref| t 4))
(define (|##type-fields| t) (|##vector-ref| t 5))
(define-host (count-words (x any)) int (c "(int)(((unsigned long *)(x - 2))[0] >> 16)") (wasm "(%vector-length x)"))
(define-host (set-kind (x any) (kind int)) any
  (c "((unsigned long *)(x - 2))[0] = (((unsigned long *)(x - 2))[0] & ~0xFF00UL) | (unsigned long)kind << 8;" "return x;")
  (wasm "(begin (%set-kind! x kind) x)"))
(define-host (kind-of (x any)) int (c "(x & 7) == 2 ? ((unsigned char *)(x - 2))[1] : 0") (wasm "(%kind-of x)"))
(define-syntax gambit-structure?         ; is the record x one of Gambit's? Then its type is a structure, too; our descriptors have #f there, and types of host values #t
  (syntax-rules () ((_ x) (let ((t (|##vector-ref| x 0))) (and (tower:record? t) (tower:record? (|##vector-ref| t 0)))))))
(define (|##structure?| x) (and (tower:record? x) (gambit-structure? x)))
(define (|##structure-type| x) (|##vector-ref| x 0))
(define (|##structure-length| x) (count-words x))
(define (|##vector-length| x) (%vector-length x))
(define (|##make-structure| type n)     ; n words with the type; as in Gambit, the fields are the type until they are set
  (let ((s (%make-record type (- n 1))))
    (let loop ((i 1)) (if (|##fx<| i n) (begin (|##vector-set!| s i type) (loop (|##fx+| i 1)))))
    s))
(define (|##structure-copy| x)
  (let* ((n (count-words x)) (s (%make-record (|##vector-ref| x 0) (- n 1))))
    (let loop ((i 1)) (if (< i n) (begin (|##vector-set!| s i (|##vector-ref| x i)) (loop (+ i 1))) s))))
(define (|##structure-instance-of?| x id) (if (|##structure?| x) (below? (|##vector-ref| x 0) id) (and (symbol? id) (port? x) (port-instance-of? x id))))
(define (port-instance-of? x id)         ; ports are not structures here
  (or (eq? id (|##type-id| (macro-type-port))) (eq? id (|##type-id| (macro-type-object-port))) (eq? id (|##type-id| (macro-type-character-port))) (and (eq? id (|##type-id| (macro-type-byte-port))) (byte-port? x))))
(define (below? t id) (cond ((eq? (|##type-id| t) id) #t) ((|##type-super| t) => (lambda (t) (below? t id))) (else #f)))
(define (|##structure-direct-instance-of?| x id) (and (|##structure?| x) (eq? (|##type-id| (|##vector-ref| x 0)) id)))
(define (|##type?| x) (|##structure-instance-of?| x (|##type-id| |##type-type|)))
(define (|##unchecked-structure-ref| x i type who) (|##vector-ref| x i))
(define (|##unchecked-structure-set!| x v i type who) (|##vector-set!| x i v))
;; The type itself first: that is nearly always what it is.
(define (|##structure-ref| x i type who)
  (if (or (and (tower:record? x) (eq? (|##vector-ref| x 0) type)) (|##structure-instance-of?| x (|##type-id| type))) (|##vector-ref| x i) (raise-type-error type who (list x) 1)))
(define (|##structure-set!| x v i type who)
  (if (or (and (tower:record? x) (eq? (|##vector-ref| x 0) type)) (|##structure-instance-of?| x (|##type-id| type))) (%set-record-word! x i v) (raise-type-error type who (list x v) 1)))
(define (|##direct-structure-ref| x i type who)
  (if (or (and (tower:record? x) (eq? (|##vector-ref| x 0) type)) (|##structure-direct-instance-of?| x (|##type-id| type))) (|##vector-ref| x i) (raise-type-error type who (list x) 1)))
(define (|##direct-structure-set!| x v i type who)
  (if (or (and (tower:record? x) (eq? (|##vector-ref| x 0) type)) (|##structure-direct-instance-of?| x (|##type-id| type))) (%set-record-word! x i v) (raise-type-error type who (list x v) 1)))

;; ---- Several values
(define values
  (case-lambda
    ((x) x)
    ((x y) (set-kind (vector x y) 8))
    ((x y z) (set-kind (vector x y z) 8))
    (l (set-kind (list->vector l) 8))))
(define (|##values?| x) (eq? (kind-of x) 8))
(define (|##vector->list| x)
  (let loop ((i (- (count-words x) 1)) (l '())) (if (< i 0) l (loop (- i 1) (cons (|##vector-ref| x i) l)))))
(define (call-with-values producer consumer)
  (let ((x (producer)))
    (if (|##values?| x)
        (case (count-words x)                ; two and three without a list
          ((2) (consumer (|##vector-ref| x 0) (|##vector-ref| x 1)))
          ((3) (consumer (|##vector-ref| x 0) (|##vector-ref| x 1) (|##vector-ref| x 2)))
          (else (apply consumer (|##vector->list| x))))
        (consumer x))))

;; ---- Equality: structures, too, by their fields, unless their type says that they are only equal to themselves. Bit 0 of the flags: opaque;
;; bit 2 of those of a field: it does not count. Structures refer to each other in circles, and share parts. So, as Tower's own `equal?' does, we count
;; steps, and when they are used up, remember what has been compared: a table of sets of objects taken as equal (Adams and Dybvig, "Efficient
;; Nondestructive Equality Checking for Trees and Graphs", 2008). As there, we do not go on remembering: after some steps with the table we count
;; steps without it again, so large data without circles is mostly compared as it is. What the table knows already keeps us with it, so shared parts
;; are not gone through again and again.
(define (equal? a b)
  (cond ((eq? a b) #t)
        ((or (fixnum? a) (symbol? a)) #f)     ; the usual keys: only eq? ones are equal
        ((table? a)
         (and (table? b) (= (table-length a) (table-length b)) (eq? (option test: (table-options a) equal?) (option test: (table-options b) equal?))
              (not (table-search (lambda (k v) (let ((w (hash-table-ref/default (hash-table-of b) k missing))) (or (eq? w missing) (not (equal? v w))))) a))))
        ((or (pair? a) (vector? a) (box? a) (|##structure?| a)) (same-graph? a b))
        ((number-vector? a) (same-numbers? a b))
        (else (r7:equal? a b))))
(define (same-numbers? a b) (and (number-vector? b) (= (number-vector-kind a) (number-vector-kind b)) (r7:equal? (number-vector-elements a) (number-vector-elements b))))
(define (same-graph? a b)
  (let ((steps 1000) (sets #f))         ; above 0: without the table; down to -40: with it
    (define (root x) (let ((up (hash-table-ref/default sets x #f))) (if up (let ((r (root up))) (if (not (eq? r up)) (hash-table-set! sets x r)) r) x)))
    (define (seen? a b)                    ; are they being compared already? From now on, they are
      (cond ((> steps 0) (set! steps (- steps 1)) #f)
            (else (if (not sets) (set! sets (make-hash-table eq?)))
                  (let ((a (root a)) (b (root b)))
                    (cond ((eq? a b) (set! steps 0) #t)
                          (else (hash-table-set! sets a b)
                                (set! steps (if (< steps -40) 400 (- steps 1)))
                                #f))))))
    (define (same? a b)
      (cond ((eq? a b) #t)
            ((pair? a) (and (pair? b) (or (seen? a b) (and (same? (car a) (car b)) (same? (cdr a) (cdr b))))))
            ((vector? a) (and (vector? b) (= (vector-length a) (vector-length b))
                              (or (seen? a b)
                                  (let loop ((i 0)) (or (= i (vector-length a)) (and (same? (vector-ref a i) (vector-ref b i)) (loop (+ i 1))))))))
            ((box? a) (and (box? b) (or (seen? a b) (same? (unbox a) (unbox b)))))
            ((|##structure?| a)
             (let ((t (|##structure-type| a)))
               (and (|##structure?| b) (eq? (|##type-id| t) (|##type-id| (|##structure-type| b))) (= (|##fxand| (|##type-flags| t) 1) 0)
                    (or (seen? a b) (and (same-fields? a b t) #t)))))
            ((number-vector? a) (same-numbers? a b))
            (else (r7:equal? a b))))
    (define (same-fields? a b t)           ; #f, or the index after the last field of type t
      (let* ((super (|##type-super| t)) (start (if super (same-fields? a b super) 1)) (fields (|##type-fields| t)) (n (vector-length fields)))
        (and start
             (let loop ((i start) (k 0))
               (cond ((= k n) i)
                     ((or (= (|##fxand| (vector-ref fields (+ k 1)) 4) 4) (same? (|##vector-ref| a i) (|##vector-ref| b i))) (loop (+ i 1) (+ k 3)))
                     (else #f))))))
    (same? a b)))
(define (|##equal?| a b) (equal? a b))
;; Those that compare with it
;; R7RS's answer #f for what is no list
(define (check-list who name x l i)
  (if (not (or (pair? l) (null? l))) (raise-type-error name who (list x l) i)))
(define member (case-lambda ((x l) (check-list member 'LIST x l 2) (r7:member x l equal?)) ((x l same) (r7:member x l same))))
(define assoc (case-lambda ((x l) (check-list assoc 'LIST x l 2) (r7:assoc x l equal?)) ((x l same) (r7:assoc x l same))))
(define (delete x l . same) (let ((same? (if (pair? same) (car same) equal?))) (remove (lambda (y) (same? x y)) l)))
(define delete! delete)
(define (all-fields t)                    ; ((name flags) ...), those of the supertypes first
  (append (if (|##type-super| t) (all-fields (|##type-super| t)) '())
          (let loop ((l (vector->list (|##type-fields| t)))) (if (null? l) '() (cons (list (car l) (cadr l)) (loop (cdddr l)))))))

;; ---- Promises: r7:force returns what is no promise
(define (force x) (r7:force x))
(define (|##make-delay-promise| thunk) (delay (thunk)))

;; ---- The types of Gambit's own structures: gambit-types.scm has them.
(define-syntax define-types
  (syntax-rules ()
    ((_ (name id type flags super fields) ...)
     (begin (define name (let ((t #f)) (lambda () (if (not t) (set! t (|##structure| |##type-type| 'id 'type flags super 'fields))) t))) ...))))
(include "gambit-types.scm")

;; Tables, threads and mutexes are structures of these types, as programs ask for their class. (define-own-structure type (make field ...) test? (field index get set) ...)
(define (shown type) (if (eq? type (macro-type-thread)) 'THREAD type))     ; Gambit's words for a thread that is none
;; `cache' is a variable with the type in it: (type) makes it when it is first asked for, so a call of it is not inlined.
(define-syntax define-own-structure
  (syntax-rules ()
    ((_ type cache (make field ...) test? (index get set) ...)
     (begin (define cache (type))
            (define (make field ...) (%record cache field ...))
            (define (test? x) (and (tower:record? x) (eq? (|##vector-ref| x 0) cache)))     ; with this type it is a structure: no need to ask
            (define (get x) (if (or (test? x) (|##structure-instance-of?| x (|##type-id| cache))) (|##vector-ref| x index) (raise-type-error (shown cache) 'get (list x) 1))) ...
            (define (set x v) (if (or (test? x) (|##structure-instance-of?| x (|##type-id| cache))) (%set-record-word! x index v) (raise-type-error (shown cache) 'set (list x v) 1))) ...))))

;; ---- Tables: those of SRFI 69, with an `equal?' and a hash of our own, as boxes and structures are equal if what they contain is.
(define (content-hash x . bound)
  (declare (not interrupts-enabled))
  (define (mix h n) (|##fxand| (|##fx+| (|##fx*| h 31) n) 536870911))
  (define (of x depth)                    ; equal ones have the same: so nothing here may tell apart what `equal?' does not
    (cond ((string? x) (hash-of-text x)) ((symbol? x) (hash x)) ((fixnum? x) (|##fxand| x 536870911))
          ((pair? x) (if (eq? depth 0) 1 (let loop ((x x) (n 0) (h 2)) (if (and (pair? x) (|##fx<| n 8)) (loop (cdr x) (|##fx+| n 1) (mix h (of (car x) (|##fx-| depth 1)))) h))))
          ((vector? x) (let ((n (vector-length x))) (if (or (eq? n 0) (eq? depth 0)) n (mix n (of (vector-ref x 0) (|##fx-| depth 1))))))
          ((box? x) (if (eq? depth 0) 3 (mix 3 (of (unbox x) (|##fx-| depth 1)))))
          ((|##structure?| x) (let ((t (|##structure-type| x))) (if (eq? (|##fxand| (|##type-flags| t) 1) 0) (hash (|##type-id| t)) (hash-by-identity x))))
          ((number-vector? x) (number-vector-kind x))
          (else (hash x))))
  (of x 4))
(define-own-structure macro-type-table type:table (new-table hash-table options plain) table? (1 hash-table-of set-hash-table-of!) (2 table-options set-table-options!)
  (3 table-plain set-table-plain!))
;; `plain': its test and hash are ours and fail for no key, so its operations can be atomic. Those of a program's own run as they are.
(define (plain-test? options)
  (let ((test (option test: options r7:equal?))) (or (eq? test eq?) (eq? test eqv?) (eq? test equal?) (eq? test r7:equal?))))
(define-syntax on-table (syntax-rules () ((_ t e) (if (eq? processors 1) e (if (table-plain t) (atomically e) e)))))
(define missing (list 'missing))
(define (option name options default)
  (cond ((null? options) default) ((and (eq? (car options) name) (not (eq? (cadr options) absent))) (cadr options)) (else (option name (cddr options) default))))
(define test: (string->keyword "test"))
(define hash: (string->keyword "hash"))
(define init: (string->keyword "init"))
(define weak-keys: (string->keyword "weak-keys")) (define weak-values: (string->keyword "weak-values"))
(define size: (string->keyword "size")) (define min-load: (string->keyword "min-load")) (define max-load: (string->keyword "max-load"))
;; What Gambit does not take as an option of a table
(define (check-options options)
  (let loop ((l options) (i 1))
    (if (pair? l)
        (let ((name (car l)) (x (cadr l)))
          (cond ((eq? x absent))          ; as if it was not given: Gerbil's hash tables pass it on
                ((memq name (list test: hash: init: weak-keys: weak-values:)))
                ((memq name (list size: min-load: max-load:))
                 (if (not (if (eq? name size:) (and (number? x) (exact? x) (integer? x)) (real? x))) (raise-type-error (if (eq? name size:) 'EXACT-INTEGER 'REAL) 'make-table options 2)))
                (else (raise (make-gambit-exception 'unknown-keyword-argument-exception 'procedure 'make-table 'arguments options))))
          (loop (cddr l) (+ i 2))))))
(define (options-given options)                  ; an option that is #!absent is not given: so do procedures that pass theirs on, as Gerbil's
  (cond ((not (and (pair? options) (pair? (cdr options)))) options)
        ((eq? (cadr options) absent) (options-given (cddr options)))
        (else (cons (car options) (cons (cadr options) (options-given (cddr options)))))))
(define (make-table . all) (let ((options (options-given all))) (check-options options) (new-table (table-by options) options (plain-test? options))))
(define (table-by options)
  (let ((test (option test: options r7:equal?)) (hash (option hash: options #f)))
    (if (not (procedure? test)) (raise-type-error 'PROCEDURE 'make-table options 2))
    (cond ((eq? test eq?) (make-hash-table eq?))
          ((eq? test eqv?) (make-hash-table eqv?))
          ((or (eq? test equal?) (eq? test r7:equal?)) (make-hash-table equal? content-hash))
          ((eq? test string=?) (make-hash-table string=?))
          ((eq? test string-ci=?) (make-hash-table string-ci=? (lambda (s . bound) (hash-of-text (string-foldcase s)))))
          (hash (make-hash-table test hash))
          (else (error "make-table: a test without a hash function")))))
(define table-ref
  (case-lambda
    ((t k default) (if (not (table? t)) (raise-type-error (macro-type-table) 'table-ref (list t k default) 1)) (on-table t (hash-table-ref/default (hash-table-of t) k default)))
    ((t k) (let ((v (if (table? t) (on-table t (hash-table-ref/default (hash-table-of t) k missing)) (raise-type-error (macro-type-table) 'table-ref (list t k) 1))))
             (if (eq? v missing) (set! v (option init: (table-options t) missing)))
             (if (eq? v missing) (raise (make-gambit-exception 'unbound-key-exception 'procedure 'table-ref 'arguments (list t k))) v)))))
(define table-set!
  (case-lambda ((t k v) (if (table? t) (on-table t (hash-table-set! (hash-table-of t) k v)) (raise-type-error (macro-type-table) 'table-set! (list t k v) 1)))
    ((t k) (if (table? t) (on-table t (hash-table-delete! (hash-table-of t) k)) (raise-type-error (macro-type-table) 'table-set! (list t k) 1)))))
(define (table-length t) (if (not (table? t)) (raise-type-error (macro-type-table) 'table-length (list t) 1)) (hash-table-size (hash-table-of t)))
(define (table-for-each f t) (hash-table-walk (hash-table-of t) f) (|##void|))
(define (table-search f t)                ; the first result that is true
  (r7:call/cc (lambda (return) (hash-table-walk (hash-table-of t) (lambda (k v) (let ((x (f k v))) (if x (return x))))) #f)))
(define (table-copy t) (new-table (on-table t (hash-table-copy (hash-table-of t))) (table-options t) (table-plain t)))
(define (table->list t) (on-table t (hash-table->alist (hash-table-of t))))
(define (list->table l . options)
  (let ((t (apply make-table options))) (for-each (lambda (p) (if (eq? (hash-table-ref/default (hash-table-of t) (car p) missing) missing) (table-set! t (car p) (cdr p)))) l) t))
(define (table-merge! t from . theirs?)
  (hash-table-walk (hash-table-of from) (lambda (k v) (if (or (and (pair? theirs?) (car theirs?)) (eq? (table-ref t k missing) missing)) (table-set! t k v))))
  t)
(define (table-merge t from . theirs?) (apply table-merge! (table-copy t) from theirs?))
