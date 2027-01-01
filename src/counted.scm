;;; Counted loops over vectors: the rounds that are certain to pass the tests of the loop and of its indices, without them.
;;;
;;; A loop such as (let loop ((i i)) (if (< i n) (begin (f64vector-set! r i (* x (f64vector-ref a i))) (loop (+ i 1))))) tests
;;; in each round whether to go on, whether another thread wants to run, and two indices. GCC cannot use vector instructions for
;;; that, nor see how simple it is. With ordinary vectors and strings there are no vector instructions to gain, but the tests cost
;;; as much. So we put before the loop:
;;;
;;;   1. The tests of the first round. If one fails, on to the loop as it is.
;;;   2. How many more rounds pass them? What is tested is the same in all rounds, or grows by a constant and has a limit.
;;;   3. That many rounds, but at most FAST_ROUNDS, with none of these tests. Then the loop as it is, or, after FAST_ROUNDS, again from 1.
;;;
;;; Other tests stay, as that an element is a number: if one fails, we do this round again in the loop as it is, and stay there. So
;;; in a round no such test may come after something has been stored.
;;;
;;; Whatever is special happens in the loop as it is: the last round, errors, interruptions. So nothing here must be complete, only
;;; safe. To test the range of an index once before a loop is an old idea: Gupta, "Optimizing array bound checks using flow
;;; analysis", 1993; Java's HotSpot also makes a loop without tests between two with them.
;;;
;;; `counted-loop' finds this for the usual way through one round, a list of steps without joins and branches. The result, or #f:
;;; (before body arguments growths totals), where `before' has
;;;     (let x S)       compute       (check (test A ...) ...) if one of these is false: to the loop as it is
;;;     (yes C) (no C)  the same for a condition
;;;     (limit A B step)              A < B, and in each round A grows by `step', a number or a variable, or B falls by it
;;;     (room A)                      A can grow or fall for FAST_ROUNDS and stays a fixnum
;;; and `body' (let x S), (check ...), (yes C), and (put TEMPLATE A ...), a C statement. S can be an operation, or (%select C A B): A if C, else B.
;;; growths: for each parameter by how much it grows, or #f. totals: see `regrouped'.

(define (counted-loop l params body)
  (let ((way (usual-round l params body)))
    (and way (split-round params (cadr way) (reverse (cddr way))))))

;; The first way from the start of a round to the next one that has no call, no return and no other loop: (l arguments step ...),
;; the last step first, or #f. Parameters of joins are replaced by what they stand for.
;;
;; Where an element decides, as in (if (> x most) x most), both ways are usual. If they only compute, and meet again, a round computes both and
;; chooses: (let y (%select condition x most)). This is an old idea, too: J. R. Allen, K. Kennedy, C. Porterfield, J. Warren, "Conversion of
;; control dependence to data dependence", 1983. What only one of them needs is then computed always, so nothing in it may fail or be read without a test.
(define (usual-round l params body)
  (define fuel 2000)                       ; joins may be reached in many ways
  ;; From t to the label l, or to one of the joins `stops': (label arguments step ...). joins: ((label params after) ...), the innermost first
  (define (go t env joins stops steps)
    (define (atom a) (let ((e (and (record? a) (assq a env)))) (if e (cdr e) a)))
    (define (operation s) (if (atom? s) (atom s) (cons (car s) (map atom (cdr s)))))
    (define (follow r)                     ; from where r = (label arguments step ...) has come to, on to where we stop
      (let ((j (assq (car r) joins)))
        (if (or (not j) (memq j stops)) r
            (go (caddr j) (append (map cons (cadr j) (cadr r)) env) (cdr (memq j joins)) stops (cddr r)))))
    (set! fuel (- fuel 1))
    (and (> fuel 0)
         (case (car t)
           ((let) (let ((x (cadr t)) (s (operation (caddr t))) (rest (cadddr t)))
                    (if (atom? s) (go rest (cons (cons x s) env) joins stops steps) (go rest env joins stops (cons (list 'let x s) steps)))))
           ((do) (case (car (cadr t))
                   ((%line %blame!) (go (caddr t) env joins stops steps))
                   ((%space %self) #f)
                   (else (go (caddr t) env joins stops (cons (list 'do (operation (cadr t))) steps)))))
           ((if)
            (let* ((c (operation (cadr t))) (yes? (reaches? (caddr t) joins)) (no? (and (or (not yes?) (chooses? c)) (reaches? (cadddr t) joins))))
              (define (way t) (go t env joins joins '()))
              (define (one-way r mark) (and r (follow (cons* (car r) (cadr r) (append (cddr r) (cons (list mark c) steps))))))
              (if (and yes? no?)
                  (let* ((yes (way (caddr t))) (no (and yes (way (cadddr t)))) (both (and no (choice c yes no env joins))))
                    (if both (follow (cons* (car both) (cadr both) (append (cddr both) steps))) (one-way yes 'yes)))
                  (if yes? (one-way (way (caddr t)) 'yes) (and no? (one-way (way (cadddr t)) 'no))))))
           ((join) (match t ((_ j params after body) (go body env (cons (list j params after) joins) stops steps))))
           ((goto) (let ((j (assq (cadr t) joins)))
                     (and (or j (eq? (cadr t) l)) (follow (cons* (cadr t) (map atom (cddr t)) steps)))))
           (else #f))))
  ;; Is there a way from t to the label l?
  (define known '())                       ; for joins: ((label . #t or #f) ...)
  (define (reaches? t joins)
    (case (car t)
      ((let) (reaches? (cadddr t) joins))
      ((do) (and (not (memq (car (cadr t)) '(%space %self))) (reaches? (caddr t) joins)))
      ((if) (or (reaches? (caddr t) joins) (reaches? (cadddr t) joins)))
      ((join) (match t ((_ j params after body) (reaches? body (cons (list j params after) joins)))))
      ((goto) (let ((j (assq (cadr t) joins)) (k (assq (cadr t) known)))
                (cond (k (cdr k))
                      (j (let ((r (reaches? (caddr j) (cdr (memq j joins))))) (set! known (cons (cons (cadr t) r) known)) r))
                      (else (eq? (cadr t) l)))))
      (else #f)))
  ;; Both ways, as far as they go apart; or #f.
  (define (choice c yes no env joins)
    (define (place r) (let ((j (assq (car r) joins))) (if j (length (memq j joins)) 0)))      ; the greater, the further inside
    (define (advance r)                    ; through the join where it is
      (let ((j (assq (car r) joins)))
        (go (caddr j) (append (map cons (cadr j) (cadr r)) env) (cdr (memq j joins)) (cdr (memq j joins)) (cddr r))))
    (let loop ((a yes) (b no))
      (cond ((not (and a b)) #f)
            ((eq? (car a) (car b)) (chosen c a b (if (eq? (car a) l) params (cadr (assq (car a) joins)))))
            ((> (place a) (place b)) (loop (advance a) b))
            (else (loop a (advance b))))))
  (define (chosen c a b params)
    (define selects '())
    (define (select p x y)                 ; what p gets, or #f
      (cond ((same-atom? x y) x)
            ((not (and (eq? (double-atom? x) (double-atom? y)) (eq? (and (double-atom? x) #t) (flonum-var? p)))) #f)
            (else (let ((v (copy-var p))) (set-var-info! v (var-info p)) (set! selects (cons (list 'let v (list '%select c x y)) selects)) v))))
    (let ((steps (append (map always-possible (cddr b)) (map always-possible (cddr a)))) (args (map select params (cadr a) (cadr b))))
      (and (every (lambda (x) x) steps) (every (lambda (x) x) args)
           (cons* (car a) args (append selects steps)))))
  (go body '() '() '() '()))

;; A condition after which both ways are usual: not a test of a type, whether a sum is a fixnum, or an index an index. It must be safe for all values.
(define (chooses? c)
  (or (atom? c)
      (case (car c)
        ((eq? null? %fx= %fx< %fx> %fx<= %fx>=) #t)
        ((%fl= %fl< %fl> %fl<= %fl>=) (every double-atom? (cdr c)))
        (else #f))))
;; This step, for a round that may not need it: the same, one with more tests, or #f. A test of a type may stay: if it fails, the round is done again.
(define (always-possible step)
  (define (constant-operand? s) (let ((k (caddr s))) (and (pair? k) (eq? (car k) 'quote) (fixnum? (cadr k)) (> (cadr k) 0))))
  (case (car step)
    ((yes) (let ((c (cadr step))) (and (pair? c) (or (assq (car c) type-tests) (assq (car c) fixnum-tests) (any (lambda (e) (eq? (cadr e) (car c))) fixnum-tests)) step)))
    ((let)
     (let* ((s (caddr step)) (op (car s)))
       (case op
         ((%select %wrap+ %wrap- %wrap* %fxand %fxor %fxxor %shift-right %char->integer %integer->char %fixnum->flonum) step)
         ((%fxquotient %fxremainder) (and (constant-operand? s) step))
         ((%fl+ %fl- %fl* %fl/ %flsqrt %flfloor %any-order) (and (every double-atom? (cdr s)) step))
         ((vector-ref %vector-ref %element) (list 'let (cadr step) (cons 'vector-ref (cdr s))))
         ((byte-ref %byte-ref %byte) (list 'let (cadr step) (cons 'byte-ref (cdr s))))
         ((f64vector-ref %f64vector-ref %f64-element) (and (flonum-var? (cadr step)) (list 'let (cadr step) (cons 'f64vector-ref (cdr s)))))
         (else #f))))
    (else #f)))

(define (split-round params arguments steps)
  ;; What a variable does from round to round: 0 if it stays the same, n if it grows by the fixnum n (or falls, if n < 0), q if it grows by a
  ;; variable q that stays the same and is tested before the loop to be greater than 0, or #f.
  (define growth '())
  (define (know! x n) (set! growth (cons (cons x n) growth)))
  (define (growth-of a) (let ((e (and (record? a) (assq a growth)))) (if e (cdr e) 0)))
  (define (same? a) (eqv? (growth-of a) 0))
  (define (step-of p a)                    ; p is a in the next round
    (cond ((eq? a p) 0)
          ((not (record? a)) #f)
          (else (let ((s (any (lambda (step) (and (eq? (car step) 'let) (eq? (cadr step) a) (caddr step))) steps)))
                  (cond ((and (pair? s) (memq (car s) '(%wrap+ %fx+ +)) (eq? (caddr s) p) (not (eq? (cadr s) p))) (small-count (cadr s)))
                        ((not (and s (pair? s) (pair? (cdr s)) (eq? (cadr s) p))) #f)
                        ((memq (car s) '(%wrap+ %fx+ +)) (or (small-count (caddr s)) (and (steady? (caddr s)) (not (double-atom? (caddr s))) (caddr s))))
                        ((memq (car s) '(%wrap- %fx- -)) (let ((n (small-count (caddr s)))) (and n (- 0 n))))
                        (else #f))))))
  (define (steady? a)                      ; the same in all rounds, as one can see at once
    (and (record? a)
         (or (not (memq a params)) (eq? (next-value a) a))
         (not (any (lambda (step) (and (eq? (car step) 'let) (eq? (cadr step) a))) steps))))
  (define (small-count a) (and (not (record? a)) (eq? (car a) 'quote) (fixnum? (cadr a)) (< 0 (cadr a) 1000000) (cadr a)))
  (define (small n) (and n (< -1000000 n 1000000) n))
  (define (by-variable? n) (record? n))

  ;; Variables that do not grow by the same in each round, but by little: a sum of bytes, or how many elements have passed a test. That they stay fixnums
  ;; is tested before the loop, too. (excursion a) is (p low . high): a is between p + low and p + high, for a parameter p; or (#f low . high), a fixnum
  ;; between these; or #f.
  (define excursions '())
  (define (excursion a)
    (define (known) (assq a excursions))
    (cond ((not (record? a)) (and (eq? (car a) 'quote) (fixnum? (cadr a)) (small (cadr a)) (cons* #f (cadr a) (cadr a))))
          ((memq a params) (cons* a 0 0))
          ((known) => cdr)
          (else (let* ((step (find (lambda (step) (and (eq? (car step) 'let) (eq? (cadr step) a))) steps)) (e (and step (excursion-of (caddr step)))))
                  (set! excursions (cons (cons a e) excursions))
                  e))))
  (define (excursion-of s)
    (define (range who low high) (and (small low) (small high) (cons* who low high)))
    (case (if (pair? s) (car s) #f)
      ((%wrap+ %fx+ +)
       (let* ((a (excursion (cadr s))) (b (and a (excursion (caddr s)))))
         (and b (not (and (car a) (car b))) (range (or (car a) (car b)) (+ (cadr a) (cadr b)) (+ (cddr a) (cddr b))))))
      ((%wrap- %fx- -)
       (let* ((a (excursion (cadr s))) (b (and a (excursion (caddr s))))) (and b (not (car b)) (range (car a) (- (cadr a) (cddr b)) (- (cddr a) (cadr b))))))
      ((%select)
       (let* ((a (excursion (caddr s))) (b (and a (excursion (cadddr s))))) (and b (eq? (car a) (car b)) (range (car a) (min (cadr a) (cadr b)) (max (cddr a) (cddr b))))))
      ((byte-ref %byte-ref %byte) (cons* #f 0 255))
      ((%fxand) (let ((n (or (small-count (cadr s)) (small-count (caddr s))))) (and n (>= n 0) (cons* #f 0 n))))
      ((%fxremainder) (let ((n (small-count (caddr s)))) (and n (> n 0) (cons* #f (- 1 n) (- n 1)))))
      (else #f)))
  (define (next-value p) (cdr (assq p (map cons params arguments))))
  (define (drifts? p)                      ; does this parameter grow or fall by little in each round?
    (let ((e (excursion (next-value p)))) (and e (eq? (car e) p))))
  (define settled '())                     ; those of which it is known now that they stay fixnums
  (define (stays-fixnum? e)                ; is a, with this excursion, a fixnum in all rounds?
    (and e (or (not (car e))
               (and (drifts? (car e))
                    (begin (when (not (memq (car e) settled))
                             (set! settled (cons (car e) settled))
                             (before! (list 'check (list 'fixnum? (car e)))) (before! (list 'room (car e))))
                           #t)))))
  (define before '()) (define body '()) (define elements 0) (define limits 0)
  (define after '())                       ; what the body does from the first store on
  (define late '())                        ; variables that get their values there
  (define stops? #f)                       ; may a round end in the body, before all is done?
  (define (before! step)                   ; the same test only once
    (if (or (eq? (car step) 'let) (not (any (lambda (s) (same-form? s step)) before))) (set! before (cons step before)))
    #t)
  ;; What a step of the body needs, may it fail, and does it read what may have been stored?
  (define (body! step operands fails? reads?)
    (if fails? (set! stops? #t))
    (cond ((not (or (and reads? (pair? after)) (any (lambda (a) (memq a late)) operands))) (set! body (cons step body)) #t)
          (fails? #f)
          (else (if (eq? (car step) 'let) (set! late (cons (cadr step) late))) (set! after (cons step after)) #t)))
  (define (store! step) (set! after (cons step after)) #t)
  (define (compute! x s fails? reads?) (know! x #f) (body! (list 'let x s) (operands-of s) fails? reads?))

  (define (limit! a b)                     ; a < b
    (let ((m (growth-of a)) (n (growth-of b)))
      (cond ((not (and m n)) #f)
            ((or (by-variable? m) (by-variable? n))
             (cond ((and (by-variable? m) (eqv? n 0)) (set! limits (+ limits 1)) (before! (list 'check (list 'fixnum? m))) (before! (list 'limit a b m)))
                   ((and (by-variable? n) (eqv? m 0)) (before! (list 'check (list 'fixnum? n))) (before! (list 'yes (list '%fx< ''0 n))))
                   (else #f)))
            ((and (<= m 0) (>= n 0)) #t)
            ((and (> m 0) (= n 0)) (set! limits (+ limits 1)) (before! (list 'limit a b m)))
            ((and (= m 0) (< n 0)) (set! limits (+ limits 1)) (before! (list 'limit a b (- 0 n))))
            (else #f))))

  ;; An element: test the first one, and limit the index. Or, if the index is not of that kind, test each.
  (define (element! v i check length)      ; check: an operation that makes the tests, or #f if the program has made them
    (set! elements (+ elements 1))
    (cond ((and (same? v) (growth-of i))
           (or (not check)
               (begin
                 (before! (cons 'check (tests-of check (list v i))))
                 (or (same? i)
                     (let ((n (new-var 'length))) (before! (list 'let n (list length v))) (and (limit! ''-1 i) (limit! i n)))))))
          (check (body! (cons 'check (tests-of check (list v i))) (list v i) #t #f))
          (else #t)))
  (define (access op)                      ; (check length operation without a test)
    (case op
      ((f64vector-ref f64vector-set! %f64vector-store!) (list 'f64vector-ref '%f64vector-length '%f64-element))
      ((%f64vector-ref %f64vector-set!) (list '%f64vector-ref '%f64vector-length '%f64-element))
      ((%f64-element %set-f64-element!) '(#f #f %f64-element))
      ((vector-ref vector-set!) (list 'vector-ref '%vector-length '%element))
      ((%vector-ref %vector-set!) (list '%vector-ref '%vector-length '%element))
      ((%element %set-element!) '(#f #f %element))
      ((byte-ref byte-set!) (list 'byte-ref '%string-length '%byte))
      ((%byte-ref %byte-set!) (list '%byte-ref '%string-length '%byte))
      ((%byte %set-byte!) '(#f #f %byte))
      (else #f)))

  ;; What is the same in all rounds is computed before them. But if a round may end before it gets there, then perhaps none ever does; and
  ;; in code after (declare (not safe)) no test says that it must not. So here is one; or it stays where it is.
  ;;
  ;; An operand that is the same in all rounds, but is in memory: take it out of there before.
  (define (as-double a)
    (if (and (record? a) (not (flonum-var? a)) (same? a))
        (let ((d (new-var 'd))) (set-var-info! d #t) (before! (list 'check (list 'flonum? a))) (before! (list 'let d a)) d)
        a))
  (define (compute-before! x s)            ; or not
    (define (it) (know! x 0) (before! (list 'let x s)))
    (let ((op (car s)))
      (cond ((assq op sure-kinds) => (lambda (e) (before! (cons 'check (tests-of (cdr e) (list (cadr s))))) (it)))
            ((flonum-op? op) (know! x 0) (before! (list 'let x (cons op (map as-double (cdr s))))))
            ((not stops?) (it))
            ((memq op '(%fxquotient %fxremainder)) (if (small-count (caddr s)) (it) (compute! x s #f #f)))
            ((or (computes? op) (eq? op '%global) (op-flag? op 'test) (null? (cdr s)) (known-record? (cadr s))) (it))
            (else (compute! x s (not (op-flag? op 'pure)) #t)))))
  (define (known-record? a)                ; has the round tested that? Then before, as `a' is the same
    (any (lambda (step) (and (eq? (car step) 'yes) (pair? (cadr step)) (eq? (car (cadr step)) '%record?) (eq? (cadr (cadr step)) a))) before))

  (define (sum a b) (let ((m (growth-of a)) (n (growth-of b))) (cond ((eqv? n 0) m) ((eqv? m 0) n) ((or (by-variable? m) (by-variable? n)) #f) (else (small (and m n (+ m n)))))))
  (define (difference a b) (let ((m (growth-of a)) (n (growth-of b))) (cond ((eqv? n 0) m) ((or (by-variable? m) (by-variable? n)) #f) (else (small (and m n (- m n)))))))
  (define (product a b)
    (define (times a b) (let ((n (growth-of a)) (k (small-count b))) (small (and n k (not (by-variable? n)) (* k n)))))
    (or (times a b) (times b a)))
  (define (computes? op)                   ; does it only depend on its operands, and need no memory but for a flonum?
    (or (assq op arithmetic-variants) (assq op generic-names) (assq op fixnum-ops) (flonum-op? op)
        (memq op '(%wrap+ %wrap- %wrap* wrap+ wrap- wrap* char->integer fixnum->flonum %fixnum->flonum %fxquotient %fxremainder
                   integer->char %char->integer %integer->char %select))))
  (define (unused s)                       ; nobody needs the value of s, but it may fail
    (let ((x (new-var 'unused)) (p (primitive (car s)))) (if (and p (eq? (primitive-result p) 'flo)) (set-var-info! x #t)) x))
  (define (let! x s)
    (let ((op (car s)) (args (cdr s)) (x (or x (unused s))))
      (define (index-step n s)
        (know! x n) (before! (list 'let x s)) (or (eqv? n 0) (body! (list 'let x s) (cdr s) #f #f)))
      (define (fixnum-operation fits plain) (and (condition! (list fits (car args) (cadr args)) #t) (let! x (cons plain args))))
      (define (fails?) (not (and (op-flag? op 'pure) (without-check? op))))
      (cond
       ((> (words-of s) 0) #f)             ; nobody has tested for space
       ((access op) => (lambda (e)
                         (and (element! (car args) (cadr args) (car e) (cadr e))
                              (compute! x (cons (caddr e) args) (and (eq? (caddr e) '%f64-element) (not (flonum-var? x))) #t))))
       ((eq? op '%global) (compute-before! x s))
       ((not (computes? op))
        (and (every same? args) (or (op-flag? op 'pure) (op-flag? op 'fails)) (table-ref op-templates op #f) (not (op-flag? op 'reads)) (compute-before! x s)))
       ((every same? (operands-of s)) (compute-before! x s))
       ((and (eq? op '%fx+) (sum (car args) (cadr args))) (fixnum-operation '%fx-sum-fits? '%wrap+))
       ((and (eq? op '%fx-) (difference (car args) (cadr args))) (fixnum-operation '%fx-difference-fits? '%wrap-))
       ((and (eq? op '%fx*) (product (car args) (cadr args))) (fixnum-operation '%fx-product-fits? '%wrap*))
       ((and (memq op '(+ - *)) (not (flonum-var? x)) (not (any double-atom? args))
             ((case op ((+) sum) ((-) difference) (else product)) (car args) (cadr args)))
        (two-fixnums! args) (let! x (cons (cdr (assq op '((+ . %fx+) (- . %fx-) (* . %fx*)))) args)))
       ((and (eq? op '%wrap+) (sum (car args) (cadr args))) => (lambda (n) (index-step n s)))
       ((and (eq? op '%wrap-) (difference (car args) (cadr args))) => (lambda (n) (index-step n s)))
       ((and (eq? op '%wrap*) (product (car args) (cadr args))) => (lambda (n) (index-step n s)))
       ((and (assq op '((%wrap+ . %wrap+) (%fx+ . %wrap+) (+ . %wrap+) (%wrap- . %wrap-) (%fx- . %wrap-) (- . %wrap-))) (not (flonum-var? x)) (not (any double-atom? args))
             (let ((e (excursion x))) (and e (car e) (stays-fixnum? e))))
        (compute! x (cons (cdr (assq op '((%wrap+ . %wrap+) (%fx+ . %wrap+) (+ . %wrap+) (%wrap- . %wrap-) (%fx- . %wrap-) (- . %wrap-)))) args) #f #f))
       ((eq? op '%select) (compute! x s #f #f))
       ((flonum-op? op) (compute! x (cons op (map as-double args)) (not (flonum-var? x)) #f))
       ((and (memq op '(+ - * /)) (or (flonum-var? x) (any double-atom? args))) (compute! x (cons op (map as-double args)) #t #f))
       (else (compute! x s (fails?) #f)))))

  ;; Operations on any numbers: here only on two fixnums.
  (define (two-fixnums! args) (before! (list 'check (cons '%fixnums? args))))

  (define (condition! c yes?)
    (define (it) (before! (list (if yes? 'yes 'no) c)))
    (cond
     ((atom? c) (and (same? c) (it)))
     ((effect? c) #f)                      ; %record-cas!
     ;; What an element is decides: then the other way is often taken, and we come here in vain. (With such loops, ecraven's graphs
     ;; was 17% slower.) Only a test of its type, or whether a sum is a fixnum, is nearly always passed.
     ((and yes? (not (every growth-of (cdr c)))
           (cond ((memq (car c) '(fixnum? %fixnums?)) (every (lambda (a) (stays-fixnum? (excursion a))) (cdr c)))
                 ((memq (car c) '(%sum-fits? %fx-sum-fits?)) (stays-fixnum? (excursion-of (cons '%wrap+ (cdr c)))))
                 ((memq (car c) '(%difference-fits? %fx-difference-fits?)) (stays-fixnum? (excursion-of (cons '%wrap- (cdr c)))))
                 (else #f))))
     ((not (every growth-of (cdr c))) (and yes? (or (assq (car c) type-tests) (assq (car c) fixnum-tests) (any (lambda (e) (eq? (cadr e) (car c))) fixnum-tests)) (body! (list 'yes c) (cdr c) #t #f)))
     ((and (not (any double-atom? (cdr c))) (assq (car c) fixnum-comparisons))
      => (lambda (e) (two-fixnums! (cdr c)) (condition! (cons (cdr e) (cdr c)) yes?)))
     ((not (without-check? (car c))) #f)
     ((every same? (cdr c)) (before! (list (if yes? 'yes 'no) (if (flonum-op? (car c)) (cons (car c) (map as-double (cdr c))) c))))
     (else
      (let* ((a (cadr c)) (b (and (pair? (cddr c)) (caddr c))))
        (define (below a b) (and (it) (limit! a b)))
        (define (room op)
          (and yes? (it) (for-each (lambda (a) (if (by-variable? (growth-of a)) (before! (list 'yes (list '%fx< (growth-of a) ''1000000))))) (cdr c))
               (let ((r (new-var 'most))) (before! (list 'let r (list op a b))) (before! (list 'room r)))))
        (case (car c)
          ((fixnum? flonum?) (it))         ; it stays what it is, thanks to `room'
          ((%fx<) (if yes? (below a b) (below b a)))
          ((%fx<=) (if yes? (below a b) (below b a)))
          ((%fx>) (if yes? (below b a) (below a b)))
          ((%fx>=) (if yes? (below b a) (below a b)))
          ((%index?) (and yes? (below a b) (limit! ''-1 a)))
          ((%fx= eq?) (and (not yes?) (let ((n (difference a b))) (and n (not (by-variable? n)) (if (> n 0) (below a b) (below b a))))))
          ((%sum-fits? %fx-sum-fits?) (and (sum a b) (room '%wrap+)))
          ((%difference-fits? %fx-difference-fits?) (and (difference a b) (room '%wrap-)))
          ((%product-fits? %fx-product-fits?) (and (product a b) (room '%wrap*)))
          (else #f))))))

  (define (step! step)
    (case (car step)
      ((let) (let! (cadr step) (caddr step)))
      ((yes) (condition! (cadr step) #t))
      ((no) (condition! (cadr step) #f))
      (else
       (let* ((s (cadr step)) (op (car s)) (e (and (memq op stores) (access op))))
         (and e
              (let ((v (cadr s)) (i (caddr s)) (x (cadddr s)))
                (and (element! v i (car e) (cadr e))
                     (case (caddr e)
                       ((%f64-element)
                        (let ((test? (and (not (double-atom? x)) (eq? op 'f64vector-set!))))
                          (and (or (not test?) (and (record? x) (same? x)) (and (record? x) (body! (list 'check (list 'flonum? x)) (list x) #t #f)))
                               (store! (list 'put "SET_DOUBLE_ELEMENT($1, $2, #3)" v i (as-double x))))))
                       ((%byte)
                        (and (or (eq? op '%set-byte!) (if (same? x) (before! (list 'check (list '%byte? x))) (body! (list 'check (list '%byte? x)) (list x) #t #f)))
                             (store! (list 'put byte-store v i x))))
                       (else
                        (if (and (record? x) (flonum-var? x))
                            (let ((w (new-var 'word)))      ; the flonum as a word, if it needs no object
                              (and (compute! w x #t #f) (store! (list 'put (if generational? "STORE_UNMARKED(ELEMENT_AT($1, $2), $3)" "STORE(ELEMENT_AT($1, $2), $3)") v i w))))
                            (store! (list 'put "STORE(ELEMENT_AT($1, $2), $3)" v i x))))))))))))

  (for-each (lambda (p a) (know! p (step-of p a))) params arguments)
  (and (every step! steps) (> elements 0) (> limits 0)
       (not (any (lambda (m) (and (not (flonum-var? (car m))) (double-atom? (cadr m)))) (map list params arguments)))
       (let ((steps (append (reverse body) (reverse after))))
         (list (reverse before) steps arguments (map growth-of params) (regrouped params arguments steps growth-of)))))
;; Parameters that are sums or products which the program allows to compute in any order, (declare (any-order)): ((p . + or *) ...). Not '() only if all
;; that a round does is to compute these, and variables that grow by the same in each round.
(define (regrouped params arguments steps growth-of)
  (define (marked? x) (any (lambda (step) (equal? (caddr step) (list '%any-order x))) steps))
  (define (total p next)                   ; + or *, or #f
    (define kind #f)
    (define partial (list p))              ; what is computed from p
    (define (partial? a) (memq a partial))
    (define (kind! k) (if (not kind) (set! kind k)) (eq? kind k))
    (define (goes-on? x s)                 ; is it the same total, with something more in it?
      (let ((op (car s)) (a (cadr s)))
        (case op
          ((%any-order) #t)
          ((%fl+ %fl*) (and (marked? x) (not (and (partial? a) (partial? (caddr s)))) (kind! (if (eq? op '%fl+) '+ '*))))
          ((%fl-) (and (marked? x) (partial? a) (not (partial? (caddr s))) (kind! '+)))
          ((%select) (and (not (any partial? (if (pair? a) (cdr a) (list a)))) (partial? (caddr s)) (partial? (cadddr s))))
          (else #f))))
    (and (every (lambda (step)
                  (or (not (any partial? (operands-of (caddr step))))
                      (and (goes-on? (cadr step) (caddr step)) (begin (set! partial (cons (cadr step) partial)) #t))))
                steps)
         (partial? next)
         (every (lambda (e) (or (eq? (car e) p) (not (partial? (cdr e))))) (map cons params arguments))
         kind))
  (if (not (every (lambda (step) (eq? (car step) 'let)) steps)) '()
      (let ((totals (map (lambda (p a) (and (not (growth-of p)) (flonum-var? p) (let ((k (total p a))) (and k (cons p k))))) params arguments)))
        (if (every (lambda (e) (or (growth-of (car e)) (cdr e))) (map cons params totals)) (filter pair? totals) '()))))
(define (same-form? a b)
  (cond ((eq? a b) #t)
        ((and (pair? a) (pair? b)) (and (same-form? (car a) (car b)) (same-form? (cdr a) (cdr b))))
        (else (and (not (record? a)) (not (record? b)) (eqv? a b)))))
(define byte-store "BYTE_AT($1, $2) = (unsigned char)UNFIX($3)")
(define (operands-of s)
  (cond ((atom? s) (list s))
        ((eq? (car s) '%select) (append (if (atom? (cadr s)) (list (cadr s)) (cdr (cadr s))) (cddr s)))
        (else (cdr s))))
(define stores
  '(f64vector-set! %f64vector-store! %f64vector-set! %set-f64-element! vector-set! %vector-set! %set-element! byte-set! %byte-set! %set-byte!))
(define sure-kinds                       ; what these read, they read of an object of the kind that the other one tests
  '((%car . car) (%cdr . cdr) (%vector-length . vector-length) (%string-length . string-length) (%f64vector-length . f64vector-length)))
(define (without-check? op) (and (table-ref op-templates op #f) (null? (remove (lambda (test) (eq? (car test) '%flonum-promised?)) (operation-check op)))))

;; ---- In C ----------------------------------------------------------------------------------------------

;; After FAST_ROUNDS, if others want to run: `interrupted', a statement. `entered': the label of the loop as it is.
;;
;; If nothing in these rounds can end them, they are also a function of their own, compiled for wide vectors (AVX2), which many processors have
;; and others have not: so the program asks when it runs (WIDE_VECTORS in vm.h), and only if there are enough rounds to be worth a call.
(define (emit-fast-rounds l params plan entered interrupted)
  (match plan
    ((before body arguments growths totals)
     (let ((fast (string-append (label-c l) "_fast")) (outer current-stop) (steps (map list params arguments growths)))
       ;; An index of bytes that grows is there as a number of C, too, named k_at: GCC does not see that the bytes at k / 4 follow each other if k grows by 4.
       (define byte-indices
         (let loop ((l body) (found '()))
           (if (null? l) found
               (let* ((i (match (car l) (('let _ ('%byte v i)) i) (('put template v i . _) (and (eq? template byte-store) i)) (_ #f))) (s (and i (assq i steps))))
                 (loop (cdr l) (if (and s (not (memq i found)) (caddr s) (not (eqv? (caddr s) 0))) (cons i found) found))))))
       (define (at i) (if (memq i byte-indices) (string-append (var-c i) "_at") (string-append "UNFIX(" (atom-c i) ")")))
       (define (emit-byte-indices) (for-each (lambda (i) (emit "        sword " (at i) " = UNFIX(" (var-c i) ");\n")) byte-indices))
       (define (unless-true c) (emit "        if (!(" c ")) goto " entered ";\n"))
       (define (emit-step step)
         (match step
           (('let x ('%select c a b))
            (let ((c (condition-c c)))
              (emit "    " (declare-c x) " = " c " ? " (if (flonum-var? x) (atom-double-c a) (atom-c a)) " : " (if (flonum-var? x) (atom-double-c b) (atom-c b)) ";\n")))
           (('let x ('%byte v i)) (emit "    " (declare-c x) " = FIX(STRING_BYTES(" (atom-c v) ")[" (at i) "]);\n"))
           (('let x s) (emit-op x s))
           (('check . tests) (unless-true (tests-c tests)))
           (('yes c) (unless-true (condition-c c)))
           (('no c) (emit "        if (" (condition-c c) ") goto " entered ";\n"))
           (('put (? (lambda (t) (eq? t byte-store))) v i x) (emit "    STRING_BYTES(" (atom-c v) ")[" (at i) "] = (unsigned char)UNFIX(" (atom-c x) ");\n"))
           (('put template . l) (emit "    " (fill (store-template template l) l) ";\n"))
           (('room a) (unless-true (string-append "ROOM_FOR_ROUNDS(" (atom-c a) ")")))
           (('limit a b (? record? step)) (emit "        LIMIT_ROUNDS_BY(" (atom-c a) ", " (atom-c b) ", " (atom-c step) ", " entered ");\n"))
           (('limit a b step) (emit "        LIMIT_ROUNDS(" (atom-c a) ", " (atom-c b) ", " step ", " entered ");\n"))))
       (define (emit-rounds from)
         (emit-byte-indices)
         (emit "        for (word round = " from "; round < rounds; round++) {\n")
         (for-each emit-step body)
         (for-each (lambda (i) (emit "        " (at i) " += UNFIX(" (growth-c (caddr (assq i steps))) ");\n")) byte-indices)
         (assign-parallel params arguments)
         (emit "        }\n"))
       (set! current-stop (string-append "goto " entered))      ; for operations that fail
       (emit "  " fast ": {\n        word rounds = FAST_ROUNDS;\n")
       (for-each emit-step before)
       (let* ((loop (emitted (lambda ()
                               (if (pair? totals) (emit-side-by-side steps totals (lambda () (emit-byte-indices) (for-each emit-step body))))
                               (emit-rounds (if (pair? totals) "grouped" "0")))))
              (wide (and (not (string-search loop "goto")) (not (string-search loop "STORE")) (vectors-likely? params growths totals) (emit-wide-call l steps body loop))))
         (emit (if wide "        else {\n" "") loop (if wide "        }\n" "")))
       (set! current-stop outer)
       (emit "        if (rounds == FAST_ROUNDS) { if (NO_INTERRUPT) goto " fast "; " interrupted " }\n    }\n")))))

;; Not for steps by a variable, and not for sums of flonums whose order is fixed. Nor for stores of values (STORE), which other threads may see: GCC makes no vectors of these.
(define (vectors-likely? params growths totals)
  (every (lambda (e) (if (cdr e) (fixnum? (cdr e)) (or (not (flonum-var? (car e))) (assq (car e) totals)))) (map cons params growths)))
(define (growth-c n) (if (record? n) (atom-c n) (string-append "FIX(" (number->string n) ")")))

;; Sums that may be computed in any order: LANES of them side by side, each over each LANES-th round, and at the end their sum. GCC makes vectors of
;; them. The first `grouped' rounds are done like this. steps: ((parameter its next value growth) ...); emit-body: what a round computes
(define (emit-side-by-side steps totals emit-body)
  (define moving (filter (lambda (s) (and (caddr s) (not (eqv? (caddr s) 0)))) steps))
  (define (each f l) (for-each (lambda (x) (f x)) l))
  (emit "        word grouped = rounds & -LANES;\n")
  (each (lambda (s) (emit "        word " (var-c (car s)) "_first = " (var-c (car s)) ";\n")) moving)
  (each (lambda (t) (emit "        double " (var-c (car t)) "_lanes[LANES] = " (if (eq? (cdr t) '+) "NO_SUM" "NO_PRODUCT") ";\n")) totals)
  (emit "        for (word round = 0; round < grouped; round += LANES) for (word lane = 0; lane < LANES; lane++) {\n")
  (each (lambda (s) (emit "            word " (var-c (car s)) " = " (var-c (car s)) "_first + (round + lane) * " (growth-c (caddr s)) ";\n")) moving)
  (each (lambda (t) (emit "            double " (var-c (car t)) " = " (var-c (car t)) "_lanes[lane];\n")) totals)
  (emit-body)
  (each (lambda (t) (emit "            " (var-c (car t)) "_lanes[lane] = " (atom-double-c (cadr (assq (car t) steps))) ";\n")) totals)
  (emit "        }\n")
  (each (lambda (s) (emit "        " (var-c (car s)) " += grouped * " (growth-c (caddr s)) ";\n")) moving)
  (each (lambda (t) (emit "        for (int lane = 0; lane < LANES; lane++) " (var-c (car t)) " " (symbol->string (cdr t)) "= " (var-c (car t)) "_lanes[lane];\n")) totals))

;; The rounds as a function: its text is `loop', the same as here. It gets all variables that it uses, and returns the parameters that do not just grow by the same.
;; A loop may be written several times in a procedure: the function is there once.
(define wide-functions (make-table))     ; id of the label -> (loop named . variables)
(define procedure-written "")            ; its C name
(define (forget-wide-functions! name) (table-clear! wide-functions) (set! procedure-written name))
(define (emit-wide-call l steps body loop)
  (define found '())
  (define own '())
  (define (use! a) (if (and (record? a) (not (memq a own)) (not (memq a found))) (set! found (cons a found))))
  (define (uses! step)
    (match step
      (('let x s) (for-each use! (operands-of s)) (set! own (cons x own)))
      ((_ template . l) (for-each use! l))))
  (define changed (filter (lambda (s) (not (eqv? (caddr s) 0))) steps))
  (define results (filter (lambda (s) (not (caddr s))) steps))
  (for-each uses! body)
  (for-each (lambda (s) (use! (car s)) (use! (cadr s)) (if (record? (caddr s)) (use! (caddr s)))) changed)
  (let* ((known (table-ref wide-functions (label-id l) #f)) (used (reverse found)) (names (map var-c used))
         (e (if (and known (equal? (car known) loop) (equal? (cdr (cdr known)) names)) (cadr known)
                (define-wide! l loop (map (lambda (x) (string-append (type-c x) " " (var-c x))) used) results)))
         (call (lambda () (string-append (need! e) "(rounds, " (commas names) ")"))))
    (table-set! wide-functions (label-id l) (cons* loop e names))
    (emit "        if (rounds >= WIDE_ROUNDS && WIDE_VECTORS) {\n            ")
    (case (length results)
      ((0) (emit (call) ";\n"))
      ((1) (emit (var-c (car (car results))) " = " (call) ";\n"))
      (else (emit "struct " (named-c e) "_results results = " (call) ";\n           ")
            (for-each (lambda (s) (emit " " (var-c (car s)) " = results." (var-c (car s)) ";")) results)
            (emit "\n")))
    (for-each (lambda (s) (if (caddr s) (emit "            " (var-c (car s)) " += rounds * " (growth-c (caddr s)) ";\n"))) changed)
    (emit "        }\n")
    #t))
(define (define-wide! l loop parameters results)
  (let* ((name (unique-name (string-append "w" (substring procedure-written 1 (string-length procedure-written)) "_" (label-c l)))) (e (new-named name #f))
         (one (and (= (length results) 1) (car (car results)))) (struct (string-append "struct " name "_results"))
         (fields (string-append* (map (lambda (s) (string-append (type-c (car s)) " " (var-c (car s)) "; ")) results))))
    (define-inline! e (string-append "WIDE " (cond ((null? results) "void") (one (type-c one)) (else struct)) " " name "(word rounds, " (commas parameters) ")")
      "the rounds of a loop, for wide vectors"
      (lambda ()
        (emit loop)
        (cond ((null? results))
              (one (emit "    return " (var-c one) ";\n"))
              (else (emit "    return (" struct ") { " (commas (map (lambda (s) (var-c (car s))) results)) " };\n")))))
    (if (> (length results) 1) (set-named-declaration! e (string-append struct " { " fields "};\n" (named-declaration e))))
    e))
