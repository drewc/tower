;; What is known about variables at one point of a procedure: for improve.scm.
;;
;; Types: any, real (no complex number), num (fix or flo), fix flo pair null string vector symbol char bool closure record, and
;; complex: with two flonums as parts, see complex.scm.
;; (var-type v) is what is known about v at the current point; `trail` lets us undo it when leaving a branch.
;;
;; A fixnum can have a range, too. Then instead of `fix`, var-type is (fix low high below at-most): the least and
;; the greatest value, or #f; and two lists of variables, those that v is less than, and others that it is not
;; greater than. The length of a vector or string is represented by a variable of its own. Variables never change, and
;; neither does the length of an object, so all of this stays true whatever is called or assigned. Every range
;; comes from a test that is made, or from what an operation gives.
;;
;; A procedure can be one of a few that we know, by their labels. Then instead of `closure', var-type is a record `targets'. For calls: see
;; `known-callee' in places.scm.
;;
;; A global that never changes is represented by a variable of its own: what is known about its value, or just
;; that it is `bound`, once that has been read. The same variable also serves as the type of the records
;; whose descriptor is the value of this global.

(define global-variables (make-table))
(define (global-variable name)
  (or (table-ref global-variables name #f)
      (let ((v (new-var name)))
        (table-set! global-variables name v)
        v)))
(define (name-of-global v) (let ((e (find (lambda (e) (eq? (cdr e) v)) (table->list global-variables)))) (and e (car e))))
;; If atom a is the value of a global that never changes, the variable standing for that global.
(define (descriptor a)
  (let ((s (and (record? a) (var-value a))))
    (and (pair? s) (memq (car s) '(global %global)) (descriptor-named (cadr s)))))
(define (descriptor-named name)
  (and (or (global-fixed? (global-info name)) (table-ref library-types name #f)) (global-variable name)))
;; Compiled separately, a program knows nothing about the variables of the library, but for these, the types of records.
(define library-types (make-table))
(define (note-library-types! items)
  (set! library-types (make-table))
  (for-each (lambda (i)
              (match i
                (('define name ('prim '%record ''#f . _)) (if (global-fixed? (global-info name)) (table-set! library-types name #t)))
                (_ #f)))
            items))

;; ---- Types ---------------------------------------------------------------------------------

(define-record targets labels)
(define most-targets 4)
(define (one-target label) (make-targets (list label)))
(define (targets-join a b)               ; one of them may be another type
  (if (not (and (targets? a) (targets? b))) (type-join (basic a) (basic b))
      (let ((all (either-of (targets-labels a) (targets-labels b))))
        (cond ((= (length all) (length (targets-labels b))) b) ((> (length all) most-targets) 'closure) (else (make-targets all))))))

(define (fact-of a)                      ; the type, with its range
  (cond ((record? a) (or (var-type a) 'any))
        ((eq? (car a) 'proc) (one-target (cadr a)))
        (else
         (let ((d (cadr a)))
           (cond ((fixnum? d) (make-range (bounded d) (bounded d) '() '())) ((flonum? d) 'flo) ((pair? d) 'pair) ((null? d) 'null)
                 ((string? d) 'string) ((symbol? d) 'symbol) ((char? d) 'char) ((vector? d) 'vector)
                 ((or (eq? d #t) (eq? d #f)) 'bool) ((%flcomplex? d) 'complex) (else 'any))))))
(define (basic fact) (cond ((pair? fact) 'fix) ((targets? fact) 'closure) (else fact)))
(define (type-of a) (basic (fact-of a)))

(define (record-type? type) (or (eq? type 'record) (var? type)))
(define (type-join a b)
  (cond ((eq? a b) a) ((not a) b) ((not b) a)
        ((or (targets? a) (targets? b)) (targets-join a b))
        ((and (pair? a) (pair? b)) (range-join a b))
        ((or (pair? a) (pair? b)) (type-join (basic a) (basic b)))
        ((or (eq? a 'bound) (eq? b 'bound)) 'bound)
        ((and (memq a '(fix flo num)) (memq b '(fix flo num))) 'num)
        ((and (type-fits? a 'real) (type-fits? b 'real)) 'real)
        ((and (record-type? a) (record-type? b)) 'record)
        (else 'any)))

(define (type-fits? type wanted)
  (or (eq? wanted 'any) (eq? type wanted) (and (eq? wanted 'num) (memq type '(fix flo)))
      (and (eq? wanted 'real) (memq type '(fix flo num bignum ratio)))
      (and (eq? wanted 'record) (var? type))))

;; Does something of this type satisfy the test? yes, no, or #f: unknown.
(define (decided? type tested)
  (cond ((eq? type 'any) #f)
        ((or (eq? type tested) (and (eq? tested 'record) (var? type))) 'yes)
        ((and (eq? type 'num) (memq tested '(fix flo))) #f)
        ((and (eq? type 'real) (memq tested '(fix flo bignum ratio))) #f)
        (else 'no)))

;; ---- Learning and forgetting ------------------------------------------------------------------

(define trail '())                       ; ((variable . what was known before) ...)
(define (set-fact! v fact)
  (set! trail (cons (cons v (var-type v)) trail))
  (set-var-type! v fact))
(define (learn! a type)                  ; type: without a range
  (if (record? a)
      (let ((old (var-type a)) (global (descriptor a)))
        (if (not (and old (type-fits? (basic old) type)))
            (begin (set-fact! a type)
                   ;; A fixnum can only be computed from fixnums.
                   (if (and (eq? type 'fix) (pair? (var-value a)) (arithmetic? (car (var-value a))))
                       (for-each (lambda (x) (learn! x 'fix)) (cdr (var-value a))))))
        (if (and global (not (type-fits? (basic (var-type global)) type))) (set-fact! global type)))))
(define (undo-to! mark)
  (if (not (eq? trail mark))
      (begin (set-var-type! (caar trail) (cdar trail))
             (set! trail (cdr trail))
             (undo-to! mark))))

;; What has been learned since the trail was `mark`: ((variable . fact) ...)
(define (facts-since mark)
  (let loop ((l trail) (facts '()))
    (cond ((eq? l mark) facts)
          ((assq (caar l) facts) (loop (cdr l) facts))
          (else (loop (cdr l) (cons (cons (caar l) (var-type (caar l))) facts))))))
(define (common-facts a b)
  (filter (lambda (f) (not (eq? (cdr f) 'any)))
          (map (lambda (f) (let ((g (assq (car f) b))) (cons (car f) (if g (type-join (cdr f) (cdr g)) 'any)))) a)))

;; ---- Ranges -----------------------------------------------------------------------------------

;; Bounds are not greater than this, so that we can add two without an overflow of our own.
(define greatest-bound 72057594037927936)                ; 2^56
(define greatest-length 281474976710655)                 ; 2^48 - 1: see HEADER in word.h
(define (bounded n) (and n (<= (- greatest-bound) n greatest-bound) n))
(define most-below 8)                    ; variables in such a list
(define (make-range low high below at-most)
  (define (some l) (if (> (length l) most-below) (list-head l most-below) l))
  (if (or low high (pair? below) (pair? at-most))
      (list 'fix low high (some below) (some (filter (lambda (x) (not (memq x below))) at-most)))
      'fix))
(define (low a) (let ((f (fact-of a))) (and (pair? f) (cadr f))))
(define (high a) (let ((f (fact-of a))) (and (pair? f) (caddr f))))
(define (below a) (let ((f (fact-of a))) (if (pair? f) (cadddr f) '())))
(define (at-most a) (let ((f (fact-of a))) (if (pair? f) (list-ref f 4) '())))
(define (at-least? a n) (let ((l (low a))) (and l (>= l n))))
(define (at-most? a n) (let ((h (high a))) (and h (<= h n))))

(define (either-of a b) (if (null? a) b (append (filter (lambda (x) (not (memq x b))) a) b)))
(define (least a b) (and a b (if (< a b) a b)))
(define (greatest a b) (and a b (if (< a b) b a)))

;; What is true for both.
(define (range-join a b)
  (define (in-both l m) (filter (lambda (x) (memq x m)) l))
  (let ((below (in-both (cadddr a) (cadddr b))))
    (make-range (least (cadr a) (cadr b)) (greatest (caddr a) (caddr b)) below
                (in-both (either-of (cadddr a) (list-ref a 4)) (either-of (cadddr b) (list-ref b 4))))))
;; What is known about a, before it is joined with `other`, from another path. That a is less than x may follow from
;; the bounds of both, as 0 < x if x is 1 or more. Later this cannot be seen any more, so put it into the lists now.
(define (fact-beside other a)
  (let ((fact (fact-of a)))
    (if (not (and (pair? other) (pair? fact))) fact
        (let ((all (either-of (cadddr other) (list-ref other 4))))
          (make-range (cadr fact) (caddr fact)
                      (either-of (filter (lambda (x) (less? a x)) all) (cadddr fact))
                      (either-of (filter (lambda (x) (not-greater? a x)) all) (list-ref fact 4)))))))
(define (same-fact? a b)
  (define (same? a b) (and (= (length a) (length b)) (every (lambda (x) (memq x b)) a)))
  (or (eq? a b)
      (and (targets? a) (targets? b) (same? (targets-labels a) (targets-labels b)))
      (and (pair? a) (pair? b) (eq? (cadr a) (cadr b)) (eq? (caddr a) (caddr b))
           (same? (cadddr a) (cadddr b)) (same? (list-ref a 4) (list-ref b 4)))))

;; For a variable of a loop that had `old`, and one turn later `new`. Do not count to the end of the range one by one:
;; try a constant that something is compared with, as 10 if a loop ends with (= i 10), then the greatest length.
(define ends '())                        ; such constants in this procedure
(define (note-end! a) (if (and (pair? a) (not (memq (cadr a) ends))) (set! ends (cons (cadr a) ends))))
;; Then the greatest remainders: in a loop with (loop (remainder (* x 16807) 2147483647)), x is not greater than 2147483646, and the product is a fixnum.
(define remainders '())
(define (widened old new)
  (define (next h)
    (define (reachable l) (filter (lambda (n) (<= h n greatest-length)) l))
    (define (least-of l) (fold-left least (car l) (cdr l)))
    (cond ((and (memq h remainders) (> (quotient h 2) (caddr old))) h)
          ((memq (caddr old) remainders) greatest-length)
          ((and (not (memq (caddr old) ends)) (pair? (reachable ends))) (least-of (reachable ends)))
          ((pair? (reachable remainders)) (least-of (reachable remainders)))
          (else greatest-length)))
  (if (not (and (pair? old) (pair? new))) new
      (let ((l (cadr new)) (h (caddr new)))
        (make-range (cond ((eq? l (cadr old)) l) ((and l (>= l 0)) 0) (else #f))
                    (cond ((eq? h (caddr old)) h) ((and h (<= h greatest-length)) (next h)) (else #f))
                    (cadddr new) (list-ref new 4)))))
;; What is known in a turn of a loop can be about variables of this turn. Only what is known about those that were there
;; before the loop, when `time` was what it is here, is true in the next one.
(define moment 0)
(define (without-later moment fact)
  (define (before? x) (< (var-sets (if (length-variable? x) (var-value x) x)) moment))
  (if (pair? fact) (make-range (cadr fact) (caddr fact) (filter before? (cadddr fact)) (filter before? (list-ref fact 4))) fact))

;; a, known to be a fixnum, is not less than l, not greater than h, less than those in `less`, and so on.
(define (narrow! a l h less most)
  (if (and (record? a) (eq? (type-of a) 'fix))
      (let* ((l1 (low a)) (h1 (high a)) (b1 (below a))
             (l2 (if (and l1 l) (if (< l l1) l1 l) (or l1 l))) (h2 (if (and h1 h) (if (< h h1) h h1) (or h1 h)))
             (new (make-range l2 h2 (either-of less b1) (either-of most (at-most a)))))
        (if (not (same-fact? (fact-of a) new)) (set-fact! a new))
        (if (not (eq? (represented a) a)) (narrow! (represented a) l2 h2 '() '())))))

;; The variable for the length of an object. What we know about n, a length, is known about this one, too.
(define length-variables (make-table))
(define (length-variable? x) (eq? (var-info x) 'length))
(define (length-variable v)
  (let ((v (or (descriptor v) v)))
    (or (table-ref length-variables (var-id v) #f)
        (let ((x (new-var 'length)))
          (set-var-info! x 'length) (set-var-value! x v)
          (set-var-type! x (make-range 0 greatest-length '() '()))
          (table-set! length-variables (var-id v) x)
          x))))
(define (represented n)                  ; the variable that stands for n in facts
  (let ((s (var-value n)))
    (if (and (pair? s) (memq (car s) '(vector-length %vector-length string-length %string-length f64vector-length %f64vector-length)) (record? (cadr s)))
        (length-variable (cadr s))
        n)))

;; Is i a good index for v?
(define (index-of? i v)
  (and (at-least? i 0)
       (if (record? v) (less? i (length-variable v))
           (and (vector? (cadr v)) (at-most? i (- (vector-length (cadr v)) 1))))))

;; a < b, a <= b for all values that they can have?
(define (less? a b)
  (or (let ((h (high a)) (l (low b))) (and h l (< h l)))
      (and (record? b) (memq (represented b) (below a)) #t)))
(define (not-greater? a b)
  (or (eq? a b) (less? a b)
      (let ((h (high a)) (l (low b))) (and h l (<= h l)))
      (and (record? b) (or (and (record? a) (eq? (represented a) (represented b))) (memq (represented b) (at-most a))) #t)))

(define (less-by-one n) (and n (- n 1)))
(define (one-more n) (and n (+ n 1)))
(define (all-above b) (either-of (below b) (at-most b)))
(define (itself b) (if (record? b) (list (represented b)) '()))
(define (learn-less! a b)
  (let ((l (one-more (low a))) (h (less-by-one (high b))) (more (either-of (itself b) (all-above b))))
    (narrow! a #f h more '())
    (narrow! b (bounded l) #f '() '())))
(define (learn-not-greater! a b)
  (let ((l (low a)) (h (high b)) (less (below b)) (most (either-of (itself b) (at-most b))))
    (narrow! a #f h less most)
    (narrow! b l #f '() '())))
(define (learn-equal! a b) (learn-not-greater! a b) (learn-not-greater! b a))
(define (learn-different! a b)           ; useful if b is the end of the range of a
  (define (one-way a b)
    (cond ((and (pair? b) (fixnum? (cadr b)))
           (cond ((eqv? (low a) (cadr b)) (narrow! a (one-more (low a)) #f '() '()))
                 ((eqv? (high a) (cadr b)) (narrow! a #f (less-by-one (high a)) '() '()))))
          ((not-greater? a b) (learn-less! a b))))
  (one-way a b) (one-way b a))

;; Comparisons of two fixnums: is the answer known? yes, no or #f.
(define (compared op a b)
  (define (decide yes? no?) (cond (yes? 'yes) (no? 'no) (else #f)))
  (case op
    ((%fx<) (decide (less? a b) (not-greater? b a)))
    ((%fx>) (compared '%fx< b a))
    ((%fx<=) (decide (not-greater? a b) (less? b a)))
    ((%fx>=) (compared '%fx<= b a))
    ((%fx=) (note-end! a) (note-end! b)
            (decide (and (not-greater? a b) (not-greater? b a)) (or (less? a b) (less? b a))))
    (else #f)))
(define (learn-compared! op a b true?)
  (case op
    ((%fx<) (if true? (learn-less! a b) (learn-not-greater! b a)))
    ((%fx>) (learn-compared! '%fx< b a true?))
    ((%fx<=) (if true? (learn-not-greater! a b) (learn-less! b a)))
    ((%fx>=) (learn-compared! '%fx<= b a true?))
    ((%fx=) (if true? (learn-equal! a b) (learn-different! a b)))))

;; Is the result of this operation on two fixnums always a fixnum?
(define greatest-product 288230376151711744)             ; 2^58
(define (size a) (let ((l (low a)) (h (high a))) (and l h (if (< (- l) h) h (- l)))))
(define (result-fits? op a b)
  (case op
    ((+) (let ((la (low a)) (lb (low b)) (ha (high a)) (hb (high b)))
           (and (or (and la lb) (at-least? a 0) (at-least? b 0))
                (or (and ha hb) (at-most? a 0) (at-most? b 0)
                    (and (at-most? a 1) (pair? (below b))) (and (at-most? b 1) (pair? (below a)))))))
    ((-) (let ((la (low a)) (lb (low b)) (ha (high a)) (hb (high b)))
           (and (or (and la hb) (at-least? a 0) (at-most? b 0))
                (or (and ha lb) (at-most? a -1) (at-least? b 0)))))
    ((*) (let ((m (size a)) (n (size b)))
           (and m n (or (= m 0) (<= n (quotient greatest-product m))))))
    (else #f)))

;; The range of the result, if it did not overflow.
(define (range-of-result op a b)
  (let ((la (low a)) (lb (low b)) (ha (high a)) (hb (high b)))
    (define (natural? x) (at-least? x 0))
    (define (range low high) (make-range low high '() '()))
    (define (range-to low high x) (make-range low high (below x) (either-of (itself x) (at-most x))))      ; not greater than x
    ;; x + y, where y is not greater than most
    (define (sum low high x most)
      (cond ((not most) (range low high))
            ((<= most -1) (make-range low high (either-of (itself x) (all-above x)) '()))
            ((= most 0) (range-to low high x))
            ((= most 1) (make-range low high '() (below x)))
            (else (range low high))))
    (case op
      ((+) (let ((low (and la lb (bounded (+ la lb)))) (high (and ha hb (bounded (+ ha hb)))))
             (if (record? a) (sum low high a hb) (sum low high b ha))))
      ((-) (sum (and la hb (bounded (- la hb))) (and ha lb (bounded (- ha lb))) a (and lb (- lb))))
      ((*) (if (not (result-fits? '* a b)) 'fix
               (let ((l (list (* la lb) (* la hb) (* ha lb) (* ha hb))))
                 (range (bounded (fold-left least (car l) l)) (bounded (fold-left greatest (car l) l))))))
      ((bitwise-and)
       (cond ((and (natural? a) (natural? b))
              (make-range 0 (or (least ha hb) ha hb) (either-of (below a) (below b))
                          (either-of (itself a) (either-of (itself b) (either-of (at-most a) (at-most b))))))
             ((natural? a) (range-to 0 ha a))
             ((natural? b) (range-to 0 hb b))
             (else 'fix)))
      ((bitwise-or bitwise-xor)
       (if (and (natural? a) (natural? b)) (range 0 (and ha hb (all-ones (greatest ha hb)))) 'fix))
      ((quotient) (if (and (natural? a) (at-least? b 1)) (range-to 0 ha a) 'fix))
      ((remainder)                       ; b is not 0
       (if (and lb (eqv? lb hb) (> lb 1)) (if (not (memq (- lb 1) remainders)) (set! remainders (cons (- lb 1) remainders))))
       (let ((h (less-by-one hb)) (less (either-of (itself b) (all-above b))))
         (cond ((and (natural? a) (natural? b)) (make-range 0 (or (least ha h) ha h) less '()))
               ((natural? a) (range-to 0 ha a))
               ((natural? b) (make-range (and hb (- 1 hb)) h less '()))
               (else 'fix))))
      ((shift-right)                     ; b is a constant
       (if (natural? a) (range-to (and la (shift-right la (cadr b))) (and ha (shift-right ha (cadr b))) a) 'fix))
      ((shift-left)
       (if (and (natural? a) ha (<= ha (shift-right greatest-bound (cadr b))))
           (range (shift-left la (cadr b)) (shift-left ha (cadr b)))
           'fix))
      (else 'fix))))
(define (all-ones n) (let loop ((m 1)) (if (<= n m) m (if (>= m greatest-bound) #f (loop (+ m m 1))))))
