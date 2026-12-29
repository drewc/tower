;;; gambit-vectors.scm -- part of gambit.sld: vectors of numbers, and what only loaded files ask for.

;; u8vectors are bytevectors, and f64vectors are Tower's. Of the others the library of Gerbil has literals, and little else: each is
;; a record of its subtype and an ordinary vector, or a bytevector if they have 64 bits, as C code takes them from there (gambit-c.scm). An element of an
;; f32vector is a flonum rounded to 32 bits.
(define new-number-vector make-%number-vector)        ; the record of the core: literals are of it
(define number-vector? %number-vector?)
(define number-vector-kind %number-vector-kind)
(define (number-vector-elements x)                    ; of 64 bits they are bytes, made when first asked for
  (let ((e (%number-vector-elements x)))
    (if (and (> (%number-vector-kind x) 26) (vector? e))
        (let ((b (list->elements (vector->list e) (%number-vector-kind x)))) (set-%number-vector-elements! x b) b)
        e)))
(define (number-vector-of? x kind) (and (number-vector? x) (= (number-vector-kind x) kind)))
(define (elements-of x kind who args) (if (number-vector-of? x kind) (number-vector-elements x) (raise-type-error (cadr (assv kind number-vector-types)) who args 1)))
(define (check-index i n who args) (exact-integer who i args 2) (if (not (< -1 i n)) (apply out-of-range 2 who args)))
(define (wide-ref b i signed?) (let ((at (* 8 i))) (let loop ((j 6) (n (let ((top (bytevector-u8-ref b (+ at 7)))) (if (and signed? (> top 127)) (- top 256) top)))) (if (< j 0) n (loop (- j 1) (+ (* 256 n) (bytevector-u8-ref b (+ at j))))))))
(define (wide-set! b i x) (let ((at (* 8 i))) (let loop ((j 0) (x x)) (if (< j 8) (begin (bytevector-u8-set! b (+ at j) (floor-remainder x 256)) (loop (+ j 1) (floor-quotient x 256)))))))
(define (elements-length e) (if (vector? e) (vector-length e) (quotient (bytevector-length e) 8)))
(define (elements-ref e i signed?) (if (vector? e) (vector-ref e i) (wide-ref e i signed?)))
(define (elements-set! e i x) (if (vector? e) (vector-set! e i x) (wide-set! e i x)))
(define (list->elements l kind)
  (if (< kind 27) (list->vector l) (let ((b (make-bytevector (* 8 (length l)) 0))) (let loop ((i 0) (l l)) (if (null? l) b (begin (wide-set! b i (car l)) (loop (+ i 1) (cdr l))))))))
(define (make-elements n x kind)
  (if (< kind 27) (make-vector n x) (let ((b (make-bytevector (* 8 n) 0))) (if (not (eqv? x 0)) (do ((i 0 (+ i 1))) ((= i n)) (wide-set! b i x))) b)))
(define (elements->list e signed?) (let loop ((i (- (elements-length e) 1)) (l '())) (if (< i 0) l (loop (- i 1) (cons (elements-ref e i signed?) l)))))
(define (number-vector->list x) (elements->list (number-vector-elements x) (= (number-vector-kind x) 27)))
(define (single x)                        ; the nearest number with 24 bits, or fewer near 0; to even if there are two
  (if (or (nan? x) (infinite? x) (= x 0.)) x
      (let* ((n (abs (exact x))) (e (let loop ((e -149)) (if (< (/ n (expt 2 e)) 16777216) e (loop (+ e 1))))) (m (* (round (/ n (expt 2 e))) (expt 2 e))) (y (if (>= m (expt 2 128)) +inf.0 (inexact m))))
        (if (< x 0.) (- y) y))))
(define (element x low high who args i)   ; argument i of the call, args, of who
  (cond ((if low (and (number? x) (exact? x) (integer? x) (<= low x high)) (flonum? x)) (if low x (single x)))
        ((not low) (raise-type-error 'FLONUM who args i))
        (else (raise-type-error 'EXACT-INTEGER who args i))))
(define (elements l low high who args) (let loop ((l l) (i 1)) (if (pair? l) (let ((x (element (car l) low high who args (if args i 1)))) (cons x (loop (cdr l) (+ i 1)))) '())))
(define number-vector-types '((20 S8VECTOR) (22 S16VECTOR) (23 U16VECTOR) (24 S32VECTOR) (25 U32VECTOR) (26 F32VECTOR) (27 S64VECTOR) (28 U64VECTOR)))
(define-syntax define-number-vectors
  (syntax-rules ()
    ((_ begins-of readers (kind begins low high is? is2? new new2 make make2 length length2 ref ref2 set set2 from-list from-list2 to-list to-list2) ...)
     (begin
       (define (begins-of x) (case (number-vector-kind x) ((kind) begins) ...))
       (begin
         (define (is? x) (number-vector-of? x kind))
         (define (from-list l) (if (not (list? l)) (raise-type-error 'LIST 'from-list (list l) 1)) (new-number-vector kind (list->elements (map (lambda (x) (element x low high 'from-list (list l) 1)) l) kind)))
         (define (new . l) (new-number-vector kind (list->elements (elements l low high 'new l) kind)))
         (define (make n . fill)
           (exact-integer 'make n (cons n fill) 1)
           (if (< n 0) (apply out-of-range 1 'make n fill))
           (new-number-vector kind (make-elements n (element (cond ((pair? fill) (car fill)) (low 0) (else 0.)) low high 'make (cons n fill) 2) kind)))
         (define (length x) (elements-length (elements-of x kind 'length (list x))))
         (define (ref x i) (let ((e (elements-of x kind 'ref (list x i)))) (check-index i (elements-length e) 'ref (list x i)) (elements-ref e i (and low (< low 0)))))
         (define (set x i y) (let ((e (elements-of x kind 'set (list x i y)))) (check-index i (elements-length e) 'set (list x i y)) (elements-set! e i (element y low high 'set (list x i y) 3))))
         (define (to-list x) (elements->list (elements-of x kind 'to-list (list x)) (and low (< low 0))))
         (define (set2 x i y) (set x i y) x)    ; Gambit's ## setters return the vector
         (define-same (is2? is?) (new2 new) (make2 make) (length2 length) (ref2 ref) (from-list2 from-list) (to-list2 to-list))) ...
       (define readers (list (cons begins from-list) ...))))))
(define-number-vectors number-vector-begins number-vector-readers
  (20 "#s8(" -128 127
    s8vector? |##s8vector?| s8vector |##s8vector| make-s8vector |##make-s8vector| s8vector-length |##s8vector-length| s8vector-ref |##s8vector-ref| s8vector-set! |##s8vector-set!| list->s8vector |##list->s8vector| s8vector->list |##s8vector->list|)
  (22 "#s16(" -32768 32767
    s16vector? |##s16vector?| s16vector |##s16vector| make-s16vector |##make-s16vector| s16vector-length |##s16vector-length| s16vector-ref |##s16vector-ref| s16vector-set! |##s16vector-set!| list->s16vector |##list->s16vector| s16vector->list |##s16vector->list|)
  (23 "#u16(" 0 65535
    u16vector? |##u16vector?| u16vector |##u16vector| make-u16vector |##make-u16vector| u16vector-length |##u16vector-length| u16vector-ref |##u16vector-ref| u16vector-set! |##u16vector-set!| list->u16vector |##list->u16vector| u16vector->list |##u16vector->list|)
  (24 "#s32(" -2147483648 2147483647
    s32vector? |##s32vector?| s32vector |##s32vector| make-s32vector |##make-s32vector| s32vector-length |##s32vector-length| s32vector-ref |##s32vector-ref| s32vector-set! |##s32vector-set!| list->s32vector |##list->s32vector| s32vector->list |##s32vector->list|)
  (25 "#u32(" 0 4294967295
    u32vector? |##u32vector?| u32vector |##u32vector| make-u32vector |##make-u32vector| u32vector-length |##u32vector-length| u32vector-ref |##u32vector-ref| u32vector-set! |##u32vector-set!| list->u32vector |##list->u32vector| u32vector->list |##u32vector->list|)
  (26 "#f32(" #f #f
    f32vector? |##f32vector?| f32vector |##f32vector| make-f32vector |##make-f32vector| f32vector-length |##f32vector-length| f32vector-ref |##f32vector-ref| f32vector-set! |##f32vector-set!| list->f32vector |##list->f32vector| f32vector->list |##f32vector->list|)
  (27 "#s64(" -9223372036854775808 9223372036854775807
    s64vector? |##s64vector?| s64vector |##s64vector| make-s64vector |##make-s64vector| s64vector-length |##s64vector-length| s64vector-ref |##s64vector-ref| s64vector-set! |##s64vector-set!| list->s64vector |##list->s64vector| s64vector->list |##s64vector->list|)
  (28 "#u64(" 0 18446744073709551615
    u64vector? |##u64vector?| u64vector |##u64vector| make-u64vector |##make-u64vector| u64vector-length |##u64vector-length| u64vector-ref |##u64vector-ref| u64vector-set! |##u64vector-set!| list->u64vector |##list->u64vector| u64vector->list |##u64vector->list|))

(define (list->f64vector l)
  (if (not (list? l)) (raise-type-error (if (pair? l) '|PROPER LIST| 'LIST) 'list->f64vector (list l) 1))
  (let ((v (make-f64vector (length l) 0.)))
    (let loop ((i 0) (r l))
      (cond ((null? r) v)
            ((flonum? (car r)) (f64vector-set! v i (car r)) (loop (+ i 1) (cdr r)))
            (else (raise-type-error '|Inexact REAL LIST| 'list->f64vector (list l) 1))))))

;; ---- Only loaded files ask for these.
(define-same
  (|##string-copy| string-copy) (|##string->number| string->number) (|##string-downcase| string-downcase) (|##string-upcase| string-upcase)
  (|##string->list| string->list) (|##string-ci=?| string-ci=?) (|##string>?| string>?) (|##string<=?| string<=?) (|##string>=?| string>=?)
  (|##integer->char| integer->char) (|##char<?| char<?) (|##char>?| char>?) (|##char-ci=?| char-ci=?) (|##char-upcase| char-upcase)
  (|##char-downcase| char-downcase) (|##char-foldcase| char-foldcase) (|##assoc| assoc) (|##assq| assq) (|##assv| assv) (|##member| member) (|##memv| memv)
  (|##reverse| reverse) (|##map| map) (|##list->vector| list->vector) (|##vector-copy| vector-copy) (|##set-box!| set-box!)
  (|##fxnegative?| fxnegative?) (|##u8vector?| u8vector?) (|##u8vector-ref| u8vector-ref)
  (|##subvector-move!| subvector-move!) (|##f64vector?| f64vector?) (|##f64vector-length| f64vector-length) (|##call-with-values| call-with-values))
(define (|##u8vector-set!| v i x) (u8vector-set! v i x) v)
(define (|##fxeven?| n) (even? n))
(define (|##fxodd?| n) (odd? n))
(define (bit-set? k n) (exact-integer 'bit-set? k (list k n) 1) (exact-integer 'bit-set? n (list k n) 2) (if (< k 0) (out-of-range 1 'bit-set? k n)) (odd? (arithmetic-shift n (- k))))
(define (subu8vector b start end) (bytevector-copy b start end))
(define (|##u8vector-copy| b . range) (apply bytevector-copy b range))
(define (u8vector-append . l) (apply bytevector-append l))
(define (list->u8vector l) (apply bytevector l))
(define (u8vector->list b) (let loop ((i (- (bytevector-length b) 1)) (l '())) (if (< i 0) l (loop (- i 1) (cons (bytevector-u8-ref b i) l)))))
(define (subu8vector-move! from start end to at) (bytevector-copy! to at from start end))
(define (substring-move! from start end to at) (string-copy! to at from start end))
(define (subvector v start end) (vector-copy v start end))
(define-same (|##subu8vector| subu8vector)
  (|##u8vector-append| u8vector-append) (|##subu8vector-move!| subu8vector-move!))
(define (|##port-name| port) (if (source? port) (source-name port) #f))
(define (|##port-name->container| name) name)
(define (|##make-filepos| line column offset) (+ line (* column 65536)))
(define (|##make-locat| container start end) (vector container start (or end start)))
(define (|##for-each| f l . more)        ; anything that is not a pair ends the list: the display of an error without irritants has #f there
  (if (pair? more) (apply for-each f l more) (let loop ((l l)) (if (pair? l) (begin (f (car l)) (loop (cdr l)))))))
