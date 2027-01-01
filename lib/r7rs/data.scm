;;; data.scm -- equivalence, lists, vectors, bytevectors, and tables of objects.

;;; ---------------------------------------------------------------- Tables of objects

;; A table whose keys are any objects, compared with eq?. The hash value of an object is its address. Since the
;; collector moves objects, the index is made again when there has been a collection since the last time.
;;
;; Keys and values are in the order in which they came, and only the index depends on addresses (the layout of Python's
;; dictionaries, see docs/CREDITS.md). It is searched and filled by low-level procedures, which take no time as
;; `tower replay' counts it: so a program takes the same steps wherever its objects are, and whenever they move.
(define-record identity-table
  index                                 ; open addressing: places in the vectors, or #f; twice as long as these
  keys values count
  collections)                          ; (%gc-count) when the index was made

(define (make-identities) (make-identity-table (make-vector 16 #f) (make-vector 8 #f) (make-vector 8 #f) 0 (%gc-count)))

(define-layout (slots value 2) (header word) (start address))
(define-primitive (%slots-length (v value)) word (unsigned-shift-right (slots-header v) 16))

;; The address in the index where the place of x is, or #f where it would go.
(define-primitive (%index-entry (index value) (keys value) (x value)) word
  (let ((mask (- (%slots-length index) 1)) (start (slots-start index)) (first (slots-start keys)))
    (let loop ((i (unsigned-shift-right (* (value->word x) #x9E3779B97F4A7C5) 30)))
      (let* ((entry (+ start (shift-left (bitwise-and i mask) 3))) (place (word->value (load entry))))
        (if (or (eq? place #f) (= (load (+ first (value->word place))) (value->word x))) entry (loop (+ i 1)))))))

(define-primitive (%key-place (index value) (keys value) (x value)) value
  (word->value (load (%index-entry index keys x))))

;; Put the keys from place `from' to place `to' in the index.
(define-primitive (%fill-index! (index value) (keys value) (from value) (to value)) void
  (for (i (fixnum->word from) (fixnum->word to))
    (store! (%index-entry index keys (word->value (load (+ (slots-start keys) (shift-left i 3)))))
            (value->word (word->fixnum i)))))

(define-primitive (%clear-slots! (v value)) void
  (for (i 0 (%slots-length v)) (store! (+ (slots-start v) (shift-left i 3)) (value->word #f))))

(define (%refill-index! t)
  (set-identity-table-collections! t (%gc-count))
  (%clear-slots! (identity-table-index t))
  (%fill-index! (identity-table-index t) (identity-table-keys t) 0 (identity-table-count t)))

(define (%identity-place t x)           ; or #f
  (if (not (eq? (identity-table-collections t) (%gc-count))) (%refill-index! t))
  (%key-place (identity-table-index t) (identity-table-keys t) x))

;; The same for the tables of SRFI 69 (lib/srfi/69.sld tells how they are made): keys that are found by their address
;; have the code 1 in `entries'. `index' has a power of two elements, and one more; an element is
;; the code, 31 bits | the place in entries, 29 bits.
(define-primitive (%address-code (k value)) word
  (let ((n (* (unsigned-shift-right (value->word k) 3) 880753656798294137)))
    (bitwise-or (bitwise-and (unsigned-shift-right n 30) #x7FFFFFFE) 1)))

(define-primitive (%address-find (index value) (entries value) (k value)) value         ; the place, or -1
  (let ((mask (- (%slots-length index) 2)) (code (%address-code k)))
    (let loop ((i (unsigned-shift-right code 1)) (left (+ mask 1)))
      (let ((w (fixnum->word (word->value (load (+ (slots-start index) (shift-left (bitwise-and i mask) 3)))))))
        (cond ((or (< w 0) (= left 0)) (word->fixnum -1))
              ((and (= (unsigned-shift-right w 29) code)
                    (= (load (+ (slots-start entries) (shift-left (bitwise-and w #x1FFFFFFF) 3))) (value->word k)))
               (word->fixnum (bitwise-and w #x1FFFFFFF)))
              (else (loop (+ i 1) (- left 1))))))))

;; Without the index: right whatever has moved.
(define-primitive (%address-scan (entries value) (used value) (k value)) value
  (let ((end (fixnum->word used)))
    (let loop ((at 0))
      (cond ((>= at end) (word->fixnum -1))
            ((= (load (+ (slots-start entries) (shift-left at 3))) (value->word k)) (word->fixnum at))
            (else (loop (+ at 3)))))))

;; Put the keys from place `from' to place `to' in the index, except those with another odd code. The result is 1 if
;; there were keys with code 1, plus 2 if there were others with an odd code.
(define-primitive (%address-fill! (index value) (entries value) (from value) (to value)) value
  (let ((mask (- (%slots-length index) 2)) (end (fixnum->word to)))
    (let loop ((at (fixnum->word from)) (kinds 0))
      (if (>= at end)
          (word->fixnum kinds)
          (let ((code (fixnum->word (word->value (load (+ (slots-start entries) (shift-left (+ at 2) 3)))))))
            (cond ((< code 0) (loop (+ at 3) kinds))
                  ((and (= (bitwise-and code 1) 1) (not (= code 1))) (loop (+ at 3) (bitwise-or kinds 2)))
                  (else
                   (let ((code (if (= code 1) (%address-code (word->value (load (+ (slots-start entries) (shift-left at 3))))) code)))
                     (let search ((i (unsigned-shift-right code 1)) (left mask))   ; one round: see `place!' in lib/srfi/69.sld
                       (let ((entry (+ (slots-start index) (shift-left (bitwise-and i mask) 3))))
                         (if (< (fixnum->word (word->value (load entry))) 0)
                             (store! entry (value->word (word->fixnum (bitwise-or (shift-left code 29) at))))
                             (if (> left 0) (search (+ i 1) (- left 1))))))
                     (loop (+ at 3) (bitwise-or kinds (if (= (fixnum->word (word->value (load (+ (slots-start entries) (shift-left (+ at 2) 3))))) 1) 1 0)))))))))))

(define (identity-ref t x default)
  (let ((place (%identity-place t x)))
    (if place (vector-ref (identity-table-values t) place) default)))

(define (identity-set! t x value)
  (let ((place (%identity-place t x)) (n (identity-table-count t)))
    (cond (place (vector-set! (identity-table-values t) place value))
          ((= n (vector-length (identity-table-keys t)))
           (let ((keys (make-vector (* 2 n) #f)) (values (make-vector (* 2 n) #f)) (index (make-vector (* 4 n) #f)))
             (vector-copy! keys 0 (identity-table-keys t) 0 n)
             (vector-copy! values 0 (identity-table-values t) 0 n)
             (set-identity-table-keys! t keys)
             (set-identity-table-values! t values)
             (set-identity-table-index! t index)
             (%refill-index! t)
             (identity-set! t x value)))
          (else
           (vector-set! (identity-table-keys t) n x)
           (vector-set! (identity-table-values t) n value)
           (set-identity-table-count! t (+ n 1))
           (%fill-index! (identity-table-index t) (identity-table-keys t) n (+ n 1))))))

;;; ---------------------------------------------------------------- Keywords

;; Gambit's keywords, such as foo: in programs that are read in its way: not symbols. Equal names give the same object.
(define-record %keyword text)           ; a constant text
;; Gambit's other vectors of numbers, #s16(...) and so on, for programs that are read in its way. The kind is Gambit's subtype; the elements
;; are an ordinary vector here, until the library (gambit) makes the bytes that it wants of them.
(define-record %number-vector kind elements)
(define %number-vector-kinds            ; name, kind, lowest, highest; none for flonums and for 64 bits, which are more than a fixnum
  '(("#s8" 20 -128 127) ("#s16" 22 -32768 32767) ("#u16" 23 0 65535) ("#s32" 24 -2147483648 2147483647) ("#u32" 25 0 4294967295) ("#f32" 26 #f #f)
    ("#s64" 27 #f #f) ("#u64" 28 #f #f)))
(define %keywords (make-table))         ; the bytes of a name -> keyword
(define %keywords-lock (new-mutex))
;; For WebAssembly the program's keywords are static data: a vector of them, until somebody asks for a keyword by name (src/r7rs-compile.scm).
(define %static-keywords #f)
(define (%set-static-keywords! v) (set! %static-keywords v))
(define (%enter-static-keywords!)
  (vector-for-each (lambda (k) (table-set! %keywords (text->utf8 (%keyword-text k)) k)) %static-keywords)
  (set! %static-keywords #f))
;; The keyword of that name (its bytes) if there is one; makes none.
(define (%find-keyword name)
  (with-mutex %keywords-lock
    (if %static-keywords (%enter-static-keywords!))
    (table-ref %keywords name #f)))
(define (%string->keyword t)
  (let ((name (text->utf8 t)))
    (with-mutex %keywords-lock
      (if %static-keywords (%enter-static-keywords!))
      (or (table-ref %keywords name #f)
          (let ((k (make-%keyword (%constant-text (text-chars (%subtext t 0 (%text-length t)))))))
            (table-set! %keywords name k)
            k)))))

;; A constant of the program that cannot be static data: see `built-literal' in src/r7rs-compile.scm. It gets the steps that make it, and
;; the procedures that they call, so that only what a program has in its constants is in it. A step is a number with its operands:
;;     0 x        x, which is static data         4 f      what procedure f makes of the last two
;;     1 f        what procedure f makes of       5 k v n  a new pair (v 0) or vector (v 1) of n, which is number k
;;                the last one                    6 n      the last n go into the one made before them
;;     2          a pair of the last two          7 k      number k once more
;;     3 n        a vector of the last n
(define (%list->f64vector l)
  (let ((v (make-f64vector (length l) 0.)))
    (let fill ((i 0) (l l))
      (if (null? l) v (begin (f64vector-set! v i (car l)) (fill (+ i 1) (cdr l)))))))
(define (%build-literal steps . procedures)
  (define made (make-table))
  (define (procedure i) (list-ref procedures (vector-ref steps i)))
  (define (pop-into n stack f)           ; calls (f values rest) with the last n, in the order in which they were made
    (let loop ((n n) (stack stack) (values '()))
      (if (= n 0) (f values stack) (loop (- n 1) (cdr stack) (cons (car stack) values)))))
  (let next ((i 0) (stack '()))
    (if (= i (vector-length steps)) (car stack)
        (case (vector-ref steps i)
          ((0) (next (+ i 2) (cons (vector-ref steps (+ i 1)) stack)))
          ((1) (next (+ i 2) (cons ((procedure (+ i 1)) (car stack)) (cdr stack))))
          ((2) (next (+ i 1) (cons (cons (cadr stack) (car stack)) (cddr stack))))
          ((3) (pop-into (vector-ref steps (+ i 1)) stack (lambda (values rest) (next (+ i 2) (cons (list->vector values) rest)))))
          ((4) (next (+ i 2) (cons ((procedure (+ i 1)) (cadr stack) (car stack)) (cddr stack))))
          ((5) (let ((x (if (= (vector-ref steps (+ i 2)) 0) (cons #f #f) (make-vector (vector-ref steps (+ i 3)) #f))))
                 (table-set! made (vector-ref steps (+ i 1)) x)
                 (next (+ i 4) (cons x stack))))
          ((6) (pop-into (vector-ref steps (+ i 1)) stack
                         (lambda (values rest)
                           (let ((x (car rest)))
                             (if (pair? x) (begin (set-car! x (car values)) (set-cdr! x (cadr values)))
                                 (let fill ((j 0) (l values)) (when (pair? l) (vector-set! x j (car l)) (fill (+ j 1) (cdr l)))))
                             (next (+ i 2) rest)))))
          (else (next (+ i 2) (cons (table-ref made (vector-ref steps (+ i 1)) #f) stack)))))))

;; The constants of a program that are a string or a keyword (src/r7rs-compile.scm). There are thousands, and each should cost one call where it is
;; made: so these two call themselves, which is never done, and the optimizer does not copy them there.
(define (%literal-text bytes) (if bytes (utf8->text bytes) (%literal-text bytes)))
(define (%literal-keyword bytes) (if bytes (%string->keyword (utf8->text bytes)) (%literal-keyword bytes)))
;; For WebAssembly all of a kind at once: v has the bytes of each, and then what they are the bytes of.
(define (%literal-texts! v)
  (do ((i 0 (+ i 1))) ((= i (vector-length v)) v) (vector-set! v i (utf8->text (vector-ref v i)))))
(define (%literal-keywords! v)
  (do ((i 0 (+ i 1))) ((= i (vector-length v)) v) (vector-set! v i (%string->keyword (utf8->text (vector-ref v i))))))
(define (%keyword->string k)
  (if (%keyword? k) (%keyword-text k) (%wrong 'keyword->string "not a keyword" k)))

;;; ---------------------------------------------------------------- Equivalence

;; Is x equal, in the sense of eqv? and equal?, only to what is eq? to it? That is so for symbols and for all that
;; is no object in memory: fixnums, characters, constants, flonums without a box (docs/VALUES.md).
(define-layout (any-object value 2) (header word) (words address))
(define-primitive (%only-eq? (x value)) value
  (let ((tag (bitwise-and (value->word x) 7)))
    (cond ((= tag 1) #f)
          ((= tag 2) (= (bitwise-and (any-object-header x) #x1F00) #x400))
          (else #t))))

;; Are a and b two strings, flonums in boxes or large integers with the same contents? They are the objects whose
;; fields are not values, with kinds from 16 on: if kind, size and all words are the same.
(define-primitive (%same-contents? (a value) (b value)) value
  (if (and (= (bitwise-and (value->word a) 7) 2) (= (bitwise-and (value->word b) 7) 2)
           (= (any-object-header a) (any-object-header b)) (not (= (bitwise-and (any-object-header a) #x1000) 0)))
      (let* ((header (any-object-header a)) (count (unsigned-shift-right header 16))
             (size (if (= (bitwise-and header #x1F00) #x1000) count (* count 8)))
             (p (any-object-words a)) (q (any-object-words b)))
        (let loop ((i 0))
          (cond ((>= i size) #t)
                ((= (load (+ p i)) (load (+ q i))) (loop (+ i 8)))
                (else #f))))
      #f))

(define (r7:eqv? a b)
  (cond ((eq? a b) #t)
        ((%only-eq? a) #f)
        ((%same-contents? a b) (not (or (string? a) (f64vector? a))))
        ((%mixed? a) (%complex-arithmetic 'eqv? a b))     ; with two flonums as parts: the same contents, or none
        (else (%same-number? a b))))

;; equal? must terminate on circular data, and soon if the same parts appear again and again. But to remember what
;; we have compared costs much more than to compare it. So we count steps, and only if they are used up, remember some.
(define (r7:equal? a b)
  (let ((same (%same-texts a b %type:text))) (if (eq? same 0) (%equal? a b) same)))
(define (%equal? a b)
  (if (or (pair? a) (vector? a))
      (let ((n (%equal-steps a b 10000 #f))) (or (not (fixnum? n)) (>= n 0)))
      (%equal-leaves? a b)))

(define (%equal-leaves? a b)
  (cond ((eq? a b) #t)
        ((%only-eq? a) #f)
        (else
         (let ((same (%same-texts a b %type:text)))
           (cond ((not (eq? same 0)) same)
                 ((text? a) (and (text? b) (eq? 0 (%text-chars-order (text-chars a) (text-chars b)))))
                 ((%same-contents? a b) #t)
                 (else (r7:eqv? a b)))))))

;; The result is -1 if a and b differ, else the number of steps left of the n that we had. A step is a pair or a
;; vector; the stack only grows with the depth of the cars. At first there is no state. If the steps are used up then,
;; %equal-further makes one and the result is this state, with the number of steps in it: whoever called us goes on
;; with that. If the state is #t, then the result is -2: we do not know. This is a direct function, which stops at
;; %equal-further (src/direct.scm).
(define-macro (%equal-parts x y n state)        ; most parts need no call
  (let ((a (gensym "a")) (b (gensym "b")))
    `(let ((,a ,x) (,b ,y)) (cond ((eq? ,a ,b) ,n) ((%only-eq? ,a) -1) (else (%equal-steps ,a ,b ,n ,state))))))
(define (%equal-steps a b n state)
  (cond ((pair? a)
         (cond ((not (pair? b)) -1)
               ((= n 0) (%equal-further a b n state))
               (else (let ((n (%equal-parts (car a) (car b) (- n 1) state)))
                       (cond ((not (fixnum? n)) (%equal-further (cdr a) (cdr b) n state))
                             ((< n 0) n)
                             (else (%equal-parts (cdr a) (cdr b) n state)))))))
        ((vector? a)
         (cond ((not (and (vector? b) (= (vector-length a) (vector-length b)))) -1)
               ((= n 0) (%equal-further a b n state))
               (else (let loop ((i 0) (n (- n 1)))
                       (if (= i (vector-length a))
                           n
                           (let ((x (vector-ref a i)) (y (vector-ref b i)))
                             (cond ((eq? x y) (loop (+ i 1) n))
                                   ((%only-eq? x) -1)
                                   ((not (fixnum? n)) (let ((n (%equal-further x y n state))) (if (eq? n -1) n (loop (+ i 1) n))))
                                   (else (let ((n (%equal-steps x y n state))) (if (and (fixnum? n) (< n 0)) n (loop (+ i 1) n)))))))))))
        ((%equal-leaves? a b) n)
        (else -1)))

;; After "Efficient Nondestructive Equality Checking for Trees and Graphs", Adams and Dybvig, 2008. Two objects that we
;; have met are assumed to be equal: if they are not, that is found where we met them. They are in the same class. A
;; class is a tree, whose nodes know their parent. We look for the classes of 20 pairs of objects, then compare without
;; for a number of steps. It is random, lest it fits the length of a cycle, and below a limit: 256 after we have found
;; objects of the same class, and twice as much whenever we have not, up to 8192. But that we found parts which are
;; compared in 16 steps does not count, as to look for a class costs more. In a large graph such luck is rare, but what we
;; compare without looking is compared again and again. So after 32 times we look for the classes of all pairs that
;; follow, and then no two objects are compared twice. In a list or a tree without shared parts it never happens.
;; State: #(steps-left table-of-parents classes-to-look-for last-random-number limit-1 finds-left), looking for -1: for all.
(define (%equal-further a b n state)
  (cond ((eq? state #t) -2)
        (state                          ; then n = 0, and a is a pair or a vector
         (let ((found? (%same-class? a b (vector-ref state 1))) (looks (vector-ref state 2)))
           (cond ((< looks 0) (if found? 0 (%equal-steps a b 1 state)))
                 ((and found? (= (%equal-steps a b 16 #t) -2))
                  (let ((finds (- (vector-ref state 5) 1)))
                    (vector-set! state 2 (if (= finds 0) -1 20)) (vector-set! state 4 255) (vector-set! state 5 finds) 0))
                 ((> looks 0) (vector-set! state 2 (- looks 1)) (if found? 0 (%equal-steps a b 1 state)))
                 (found? 0)
                 (else (let ((r (%mix (+ (vector-ref state 3) 1))) (limit (vector-ref state 4)))
                         (vector-set! state 2 20)
                         (vector-set! state 3 r)
                         (vector-set! state 4 (if (< limit 8191) (+ limit limit 1) limit))
                         (%equal-steps a b (+ (bitwise-and r limit) 1) state))))))
        (else
         (let* ((state (if (fixnum? n) (vector 0 (make-identities) 20 1 255 32) n)) (n (%equal-parts a b (vector-ref state 0) state)))
           (if (< n 0) n (begin (vector-set! state 0 n) state))))))

(define (%same-class? a b parents)      ; if not, now they are
  (define (root x)
    (let ((parent (identity-ref parents x #f)))
      (if parent
          (let ((r (root parent))) (if (not (eq? r parent)) (identity-set! parents x r)) r)
          x)))
  (let ((ra (root a)) (rb (root b)))
    (or (eq? ra rb) (begin (identity-set! parents ra rb) #f))))

;;; ---------------------------------------------------------------- Lists

(define (r7:make-list n . fill)
  (let ((x (if (pair? fill) (car fill) (void))))
    (let loop ((n (%length n 'make-list)) (l '())) (if (= n 0) l (loop (- n 1) (cons x l))))))

;; The part of l after k elements.
(define (%tail l k who)
  (let loop ((rest l) (n (if (fixnum? k) k (%wrong who "not an index" k))))
    (cond ((eq? n 0) rest)
          ((pair? rest) (loop (cdr rest) (- n 1)))
          (else (%trap who l k)))))
(define (r7:list-tail l k) (%tail l k 'list-tail))
(define (r7:list-ref l k)
  (let ((rest (%tail l k 'list-ref))) (if (pair? rest) (car rest) (%trap 'list-ref l k))))
(define (r7:list-set! l k x)
  (let ((rest (%tail l k 'list-set!))) (if (pair? rest) (set-car! rest x) (%trap 'list-set! l k))))

;; With a key such as a symbol or a fixnum, all of these are memq and assq.
(define (r7:memv x l)
  (if (%only-eq? x) (memq x l) (let loop ((l l)) (and (pair? l) (if (r7:eqv? x (car l)) l (loop (cdr l)))))))
;; The key of an element of an association list, a variable.
(define-macro (%key e who) `(if (pair? ,e) (car ,e) (%wrong ,who "not a pair" ,e)))
(define-macro (%find-key l same? who) `(let loop ((l ,l)) (and (pair? l) (let ((e (car l))) (if (,same? x (%key e ,who)) e (loop (cdr l)))))))
(define (r7:assq x l) (if (pair? l) (let ((e (car l))) (if (eq? x (%key e 'assq)) e (r7:assq x (cdr l)))) #f))
(define (r7:assv x l) (if (%only-eq? x) (%find-key l eq? 'assv) (%find-key l r7:eqv? 'assv)))

;; member and assoc take an optional predicate.
(define (r7:member x l . same?)
  (cond ((pair? same?)
         (let ((same? (car same?))) (let loop ((l l)) (and (pair? l) (if (same? x (car l)) l (loop (cdr l)))))))
        ((%only-eq? x) (memq x l))
        (else (let loop ((l l)) (and (pair? l) (if (r7:equal? x (car l)) l (loop (cdr l))))))))
(define (r7:assoc x l . same?)
  (cond ((pair? same?)
         (let ((same? (car same?))) (%find-key l same? 'assoc)))
        ((%only-eq? x) (%find-key l eq? 'assoc))
        (else (%find-key l r7:equal? 'assoc))))

(define r7:apply
  (case-lambda
    ((f l) (apply f l))
    ((f a l) (apply f (cons a l)))
    ((f a . l) (apply f (let loop ((a a) (l l)) (if (null? l) a (cons a (loop (car l) (cdr l)))))))))

;; The compositions of car and cdr: (%define-compositions (cadr d a) ...), where d and a are the steps.
(define-macro (%define-compositions . names)
  (cons 'begin
        (map (lambda (l)
               (let ((name (car l)))
                 (define (then steps x)
                   (if (null? steps) x
                       (let ((y (gensym "part")))
                         `(let ((,y (if (pair? ,x) (,(if (eq? (car steps) 'a) 'car 'cdr) ,x) (%wrong ',name "there is no such part in" x))))
                            ,(then (cdr steps) y)))))
                 `(define (,(symbol-append "r7:" name) x) ,(then (cdr l) 'x))))
             names)))
(%define-compositions
  (caar a a) (cadr d a) (cdar a d) (cddr d d)
  (caaar a a a) (caadr d a a) (cadar a d a) (caddr d d a) (cdaar a a d) (cdadr d a d) (cddar a d d) (cdddr d d d)
  (caaaar a a a a) (caaadr d a a a) (caadar a d a a) (caaddr d d a a) (cadaar a a d a) (cadadr d a d a)
  (caddar a d d a) (cadddr d d d a) (cdaaar a a a d) (cdaadr d a a d) (cdadar a d a d) (cdaddr d d a d)
  (cddaar a a d d) (cddadr d a d d) (cdddar a d d d) (cddddr d d d d))

;;; ---------------------------------------------------------------- Vectors

(define (r7:make-vector n . fill) (make-vector (%length n 'make-vector) (if (pair? fill) (car fill) (void))))
(define (r7:vector->list v . range)
  (%with-range 'vector->list range (vector-length (%vector v 'vector->list))
    (lambda (start end)
      (let loop ((i (- end 1)) (l '())) (if (< i start) l (loop (- i 1) (cons (vector-ref v i) l)))))))
(define (r7:vector-copy v . range)
  (%with-range 'vector-copy range (vector-length (%vector v 'vector-copy)) (lambda (start end) (subvector v start end))))
(define (r7:vector-copy! to at from . range)
  (%with-range 'vector-copy! range (vector-length (%vector from 'vector-copy!))
    (lambda (start end)
      (if (not (and (fixnum? at) (<= 0 at (- (vector-length (%vector to 'vector-copy!)) (- end start)))))
          (%wrong 'vector-copy! "so many elements do not fit at" at))
      (vector-copy! to at from start (- end start)))))
(define (r7:vector-fill! v x . range)
  (%with-range 'vector-fill! range (vector-length (%vector v 'vector-fill!))
    (lambda (start end) (do ((i start (+ i 1))) ((= i end)) (vector-set! v i x)))))
(define r7:vector-append
  (case-lambda
    ((a b) (vector-append (%vector a 'vector-append) (%vector b 'vector-append)))
    (l (list->vector (append-map (lambda (v) (vector->list (%vector v 'vector-append))) l)))))
;; f may return again, and must not change what we have returned. So we fill the vector only as long as nobody has captured the stack, see
;; src/forwards.scm. Then what f returns is put into a new vector at the end.
(define r7:vector-map
  (case-lambda
    ((f v)
     (let* ((n (vector-length (%vector v 'vector-map))) (r (make-vector n 0)) (captured (%open-pair #f)))
       (let loop ((i 0))
         (if (< i n)
             (let ((x (f (vector-ref v i))))
               (if (%open? captured) (begin (vector-set! r i x) (loop (+ i 1))) (%vector-map-from f v i x r)))
             r))))
    ((f v w)
     (let ((n (min (vector-length (%vector v 'vector-map)) (vector-length (%vector w 'vector-map)))))
       (let loop ((i 0) (l '()))
         (if (< i n) (loop (+ i 1) (cons (f (vector-ref v i) (vector-ref w i)) l)) (%reversed->vector l n)))))
    ((f v . more) (list->vector (apply map f (map (lambda (v) (vector->list (%vector v 'vector-map))) (cons v more)))))))
(define (%vector-map-from f v i x r)     ; the same, if r has the results before i, but must not change, and x is the next one
  (define n (vector-length v))
  (let loop ((j (+ i 1)) (l (list x)))
    (if (< j n) (loop (+ j 1) (cons (f (vector-ref v j)) l))
        (let ((new (%reversed->vector l n))) (vector-copy! new 0 r 0 i) new))))
(define (%reversed->vector l n)           ; if there are fewer than n, they are the last ones
  (let ((v (make-vector n 0)))
    (do ((i (- n 1) (- i 1)) (l l (cdr l))) ((null? l) v) (vector-set! v i (car l)))))
(define r7:vector-for-each
  (case-lambda
    ((f v) (vector-for-each f (%vector v 'vector-for-each)))
    ((f v w)
     (let ((n (min (vector-length (%vector v 'vector-for-each)) (vector-length (%vector w 'vector-for-each)))))
       (do ((i 0 (+ i 1))) ((= i n)) (f (vector-ref v i) (vector-ref w i)))))
    ((f v . more) (apply for-each f (map (lambda (v) (vector->list (%vector v 'vector-for-each))) (cons v more))))))

;;; ---------------------------------------------------------------- Bytevectors: core strings

(define (r7:bytevector? x) (string? x))
(define (r7:make-bytevector n . fill)
  (let ((x (if (pair? fill) (car fill) 0))) (make-string (%length n 'make-bytevector) (%byte x 'make-bytevector))))
(define (r7:bytevector . l)
  (let ((b (make-string (length l) 0)))
    (let loop ((i 0) (l l)) (if (null? l) b (let ((x (car l))) (byte-set! b i (%byte x 'bytevector)) (loop (+ i 1) (cdr l)))))))
(define (r7:bytevector-length b) (string-length (%bytes b 'bytevector-length)))
(define (r7:bytevector-u8-ref b i)
  (byte-ref b (%index i (string-length (%bytes b 'bytevector-u8-ref)) b 'bytevector-u8-ref)))
(define (r7:bytevector-u8-set! b i x)
  (byte-set! b (%index i (string-length (%bytes b 'bytevector-u8-set!)) b 'bytevector-u8-set!) (%byte x 'bytevector-u8-set!)))
(define (r7:bytevector-append . l)
  (for-each (lambda (b) (%bytes b 'bytevector-append)) l)
  (string-append* l))
(define (r7:bytevector-copy b . range)
  (%with-range 'bytevector-copy range (string-length (%bytes b 'bytevector-copy)) (lambda (start end) (substring b start end))))
(define (r7:bytevector-copy! to at from . range)
  (%with-range 'bytevector-copy! range (string-length (%bytes from 'bytevector-copy!))
    (lambda (start end)
      (if (not (and (fixnum? at) (<= 0 at (- (string-length (%bytes to 'bytevector-copy!)) (- end start)))))
          (%wrong 'bytevector-copy! "so many bytes do not fit at" at))
      (string-copy! to at from start (- end start)))))
