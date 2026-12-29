;; Leaves: see "Leaves" in docs/DIRECT.md.
;;
;; Most calls return without having called anything, and without having allocated anything. The ways through a procedure that do
;; so are also made a C function, l_..., and calls in loops, and some others, call this function first: no frame, no space test,
;; a return that the processor predicts; and the loop stays a loop in C. On all other ways it stops: it returns STOPPED, and then
;; the usual call is made, which starts from the beginning. So a leaf can stop only as long as nothing has changed, and it
;; is not worth it if much has been done by then.

(define leaf-args 6)                     ; those that C passes in registers
(define leaf-size 150)                   ; operations at most
(define leaf-waste 12)                   ; operations at most that are done in vain
(define leaf-height 3)                   ; leaves may call leaves, so deep

;; What we know of the leaf of a procedure. order: one can only call those with a smaller one, so there is no recursion.
;; stops?: on a way that is not rare. cost: operations at most on its ways, #f if it has a loop.
;; loops?: it may have a loop, and so run for longer than a time slice.
(define-record leaf-facts order height effect? loops? stops? cost)
(define leaf-table (make-table))         ; label -> leaf
(define leaf-order #f)                   ; that of the leaf we are in, or #f
(define (leaf-callee f)                  ; the leaf that a call of f can use here, or #f
  (let ((l (and (pair? f) (eq? (car f) 'known) (table-ref leaf-table (cadr f) #f))))
    (and l
         (or (not leaf-order) (and (< (leaf-facts-order l) leaf-order) (< (leaf-facts-height l) leaf-height)))
         l)))
(define (leaf-op? s) (and (pair? s) (or (eq? (car s) '%leaf) (eq? (car s) '%leaf!))))

(define leaves? #t)                      ; not for the profiler and the REPL: they show the procedures that run

;; Operation s is not for a leaf: it allocates an object, or is only for segments.
(define (ends-leaf? s)
  (and (pair? s)
       (or (> (words-of s) 0) (memq (car s) '(%note-caller! %hold! %let-go!)) (find-host-function (car s)))
       #t))
;; Nor is a condition with an effect, %record-cas!: too rare to care about.
(define (ends-leaf-if? s) (or (ends-leaf? s) (effect? s)))
;; %blame! says who is to blame for an error, %line where a call is: a leaf has neither.
(define (for-segments? s) (and (pair? s) (memq (car s) '(%blame! %line)) #t))

;; Can it stop here? dirty: has something changed? n: how many operations have been done, or #f after a loop.
;; rare?: is this an error, an interrupt, or slow arithmetic?
(define (can-stop? dirty n rare?) (and (not dirty) (or rare? (and n (<= n leaf-waste)))))
;; What is dirty after x = s? A low-level procedure may say with its result whether it has changed anything: %take-char! takes a character
;; from the buffer, or returns #f if there is none, and then all is as before. After it, dirty is x: a variable, instead of #t.
(define (dirty-after dirty x s)
  (cond ((not (effect? s)) dirty)
        ((and x (not dirty) (all-or-nothing? (car s))) x)
        (else #t)))
(define (dirty-if-true dirty) (and dirty #t))
(define (dirty-if-false c dirty) (if (and (record? dirty) (eq? c dirty)) #f dirty))
;; And at the join j? t is what comes before it: does each jump from where something may have changed pass on the variable that says so?
(define (dirty-at-join j params t dirty)
  (define jumps '())                     ; (dirty argument ...)
  (define (walk t dirty)
    (case (car t)
      ((let) (walk (cadddr t) (dirty-after dirty (cadr t) (caddr t))))
      ((do) (walk (caddr t) (dirty-after dirty #f (cadr t))))
      ((if) (walk (caddr t) (dirty-if-true dirty)) (walk (cadddr t) (dirty-if-false (cadr t) dirty)))
      ((goto) (if (eq? (cadr t) j) (set! jumps (cons (cons dirty (cddr t)) jumps))))
      ((join) (walk (list-ref t 4) dirty) (walk (cadddr t) (dirty-at-join (cadr t) (caddr t) (list-ref t 4) dirty)))
      ((call) (let ((l (leaf-callee (caddr t)))) (walk (list-ref t 4) (or dirty (and l (leaf-facts-effect? l))))))
      ((loop) (walk (list-ref t 4) (or dirty (changes? (list-ref t 4)))))))
  (walk t dirty)
  (let ((after-change (filter car jumps)))
    (if (null? after-change) #f
        (let loop ((l params) (i 1))
          (cond ((null? l) #t)
                ((every (lambda (jump) (eq? (car jump) (list-ref jump i))) after-change) (car l))
                (else (loop (cdr l) (+ i 1))))))))
;; Has it changed nothing if it returns #f? Then after each effect it returns what is no #f.
(define changes-by-result (make-table))  ; name -> the answer
(define (all-or-nothing? op)
  (define true '())                      ; variables
  (define (never-false? a) (if (record? a) (memq a true) (not (equal? a ''#f))))
  (define (fine? t dirty)
    (case (car t)
      ((let) (if (and (pair? (caddr t)) (memq (car (caddr t)) '(code->char word->fixnum))) (set! true (cons (cadr t) true)))
             (fine? (cadddr t) (or dirty (effect? (caddr t)))))
      ((do) (fine? (caddr t) (or dirty (effect? (cadr t)))))
      ((if) (and (fine? (caddr t) dirty) (fine? (cadddr t) dirty)))
      ((join) (let ((body (list-ref t 4))) (and (fine? body dirty) (fine? (cadddr t) (or dirty (contains-effect? body))))))
      ((loop) (fine? (list-ref t 4) (or dirty (contains-effect? (list-ref t 4)))))
      ((goto) #t)
      ((return) (or (not dirty) (and (never-false? (cadr t)) #t)))
      (else #f)))
  (let ((p (find-low-procedure op)))
    (and p (begin (if (not (table-has? changes-by-result op)) (table-set! changes-by-result op (fine? (low-procedure-body p) #f)))
                  (table-ref changes-by-result op #f)))))

;; Does t only raise an error?
(define (fails? t)
  (case (car t)
    ((let) (fails? (cadddr t)))
    ((do) (fails? (caddr t)))
    ((tail) (and (memq (called-name (cadr t)) '(%trap error raise r7:error r7:raise)) #t))
    (else #f)))
;; Does every way through t, a part of a leaf, end by stopping? Then it need not be started.
(define (hopeless? t)
  (case (car t)
    ((let) (or (ends-leaf? (caddr t)) (hopeless? (cadddr t))))
    ((do) (or (ends-leaf? (cadr t)) (hopeless? (caddr t))))
    ((if) (or (ends-leaf-if? (cadr t)) (and (hopeless? (caddr t)) (hopeless? (cadddr t)))))
    ((tail) (or (exact-procedure? (cadr t)) (not (leaf-callee (cadr t)))))
    ((call) (or (exact-procedure? (caddr t)) (not (leaf-callee (caddr t))) (hopeless? (list-ref t 4))))
    ((join) (hopeless? (list-ref t 4)))
    (else #f)))
(define (hopeless-arm? t dirty n) (and (can-stop? dirty n (fails? t)) (hopeless? t)))      ; for an arm of an `if'

(define (plus n k) (and n k (+ n k)))
(define (operands s) (if (atom? s) (list s) (cdr s)))
(define (changes? t)                     ; does a leaf's t have an effect?
  (or (contains-effect? t)
      (some-part? (lambda (t) (let ((l (and (eq? (car t) 'call) (leaf-callee (caddr t))))) (and l (leaf-facts-effect? l)))) t)))
(define (longest t)                      ; the operations on the longest way through t, or #f if there is a loop
  (define (longer a b) (and a b (if (< a b) b a)))
  (case (car t)
    ((let) (plus 1 (longest (cadddr t))))
    ((do) (plus 1 (longest (caddr t))))
    ((if) (plus 1 (longer (longest (caddr t)) (longest (cadddr t)))))
    ((join) (plus (longest (cadddr t)) (longest (list-ref t 4))))
    ((call) (let ((l (leaf-callee (caddr t)))) (if l (plus (leaf-facts-cost l) (longest (list-ref t 4))) 0)))
    ((loop) #f)
    (else 0)))

;; The leaf of a procedure, or #f.
(define (as-leaf proc)
  (define returns? #f)                   ; is there a way that ends?
  (define effects? #f)
  (define loops? #f)
  (define stops? #f)
  (define height 1)
  (define cost 0)
  (define size 0)
  ;; Is there a way through t on which it cannot stop where it must? Then the result is #f.
  (define (walk t dirty n)
    (define (stop-now dirty n rare?) (if (not rare?) (set! stops? #t)) (can-stop? dirty n rare?))
    (define (stop rare?) (stop-now dirty n rare?))
    (define (arm t dirty n) (if (hopeless-arm? t dirty n) (stop-now dirty n (fails? t)) (walk t dirty n)))
    (define (no-boxes? atoms) (not (and dirty (> (boxes atoms) 0))))
    (define (fine? s) (and (no-boxes? (operands s)) (or (not (may-stop? s)) (stop #t))))
    (define (after x s) (if (effect? s) (set! effects? #t)) (dirty-after dirty x s))
    (define (end more) (set! returns? #t) (let ((n (plus n more))) (set! cost (and cost n (if (< cost n) n cost)))) #t)
    (define (fine-call? l args)
      (if (>= (leaf-facts-height l) height) (set! height (+ 1 (leaf-facts-height l))))
      (if (leaf-facts-effect? l) (set! effects? #t))
      (if (leaf-facts-loops? l) (set! loops? #t))
      (and (no-boxes? args) (stop (not (leaf-facts-stops? l)))))
    (set! size (+ size 1))
    (case (if (<= size leaf-size) (car t) 'too-large)
      ((let) (if (ends-leaf? (caddr t)) (stop (fails? t))
                 (and (fine? (caddr t)) (walk (cadddr t) (after (cadr t) (caddr t)) (plus n 1)))))
      ((do) (cond ((for-segments? (cadr t)) (walk (caddr t) dirty n))
                  ((ends-leaf? (cadr t)) (stop (fails? t)))
                  (else (and (fine? (cadr t)) (walk (caddr t) (after #f (cadr t)) (plus n 1))))))
      ((return) (end 0) (no-boxes? (cdr t)))
      ((if) (if (ends-leaf-if? (cadr t)) (stop #f)
                (and (fine? (cadr t)) (arm (caddr t) (dirty-if-true dirty) (plus n 1)) (arm (cadddr t) (dirty-if-false (cadr t) dirty) (plus n 1)))))
      ((tail) (cond ((or (exact-procedure? (cadr t)) (fails? t)) (stop #t))
                    ((leaf-callee (cadr t)) => (lambda (l) (end (leaf-facts-cost l)) (fine-call? l (caddr t))))
                    (else (stop #f))))
      ((call) (cond ((exact-procedure? (caddr t)) (stop #t))
                    ((leaf-callee (caddr t)) =>
                     (lambda (l) (and (fine-call? l (cadddr t)) (walk (list-ref t 4) (or dirty (leaf-facts-effect? l)) (plus n (leaf-facts-cost l))))))
                    (else (stop #f))))
      ((join) (let ((body (list-ref t 4)))
                (and (walk body dirty n) (walk (cadddr t) (dirty-at-join (cadr t) (caddr t) body dirty) (plus n (longest body))))))
      ((loop) (let ((body (list-ref t 4)))
                (set! loops? #t)
                (and (no-boxes? (cadddr t))
                     (not dirty) (not (changes? body))   ; as it stops for an interrupt
                     (walk body dirty #f))))
      ((goto) (no-boxes? (cddr t)))
      (else #f)))
  (match proc
    ((_ label params rest? nfree body info)
     (and (not rest?)
          (<= (+ (length params) (min nfree 1)) leaf-args)
          (not (any as-double? params))
          (not (exact-procedure? (list 'known label)))
          (walk body #f 0)
          returns?
          (make-leaf-facts (table-count leaf-table) height effects? loops? stops? cost)))))

;; First those that a procedure calls, then itself.
(define (find-leaves! procs)
  (define bodies (make-table))
  (define (visit! label)
    (let ((p (table-ref bodies label #f)))
      (when p
        (table-set! bodies label #f)
        (some-part? (lambda (t) (if (callee t) (visit! (callee t))) #f) (list-ref p 5))
        (let ((l (as-leaf p))) (if l (table-set! leaf-table label l))))))
  (set! leaf-table (make-table))
  (for-each note-library-leaf! (if for-module? library-leaves '()))
  (set! leaf-order 1000000000)           ; all there are, but not too high ones
  (for-each (lambda (p) (table-set! bodies (cadr p) p)) procs)
  (for-each (lambda (p) (visit! (cadr p))) procs)
  (set! leaf-order #f))

;; What a program that is linked with the library knows of its leaves, from a file beside the compiled library:
;; ((label parameters height effect? loops? stops? cost) ...)
(define library-leaves '())
(define (leaves-for-programs procs)
  (define (entry p)
    (let ((l (table-ref leaf-table (cadr p) #f)))
      (if (and l (table-has? linked-names (cadr p)))
          (list (list (cadr p) (length (caddr p)) (leaf-facts-height l) (leaf-facts-effect? l) (leaf-facts-loops? l) (leaf-facts-stops? l) (leaf-facts-cost l)))
          '())))
  (append-map entry procs))
(define (note-library-leaf! e)
  (table-set! leaf-table (car e) (apply make-leaf-facts (cons -1 (cddr e))))
  (let ((name (named-leaf (car e))))
    (set-named-foreign?! name #t)
    (set-named-declaration! name (string-append "word " (named-c name) "(" (if (= (cadr e) 0) "void" (commas (map (lambda (i) "word") (iota (cadr e))))) ");\n"))))

;; ---- Calls ---------------------------------------------------------------------------------

;; Before a call of a procedure that has one, call the leaf:
;;     (call x F args T)  becomes  (join j (x) T (let r (%leaf label arg ...) (if (%stopped? r) (call y F args (goto j y)) (goto j r))))
;; Then T exists twice, behind the leaf and in the segment that the procedure returns to. So there is a limit to how much
;; is repeated in a procedure, starting with the calls that have least behind them. It is higher for calls in loops: they are
;; made more often, and without a call that makes a frame the loop is one for C as well.
;;
;; The usual call has a test for space. If it fails, the segment starts again, and so calls the leaf again. That must not happen if
;; the leaf has an effect. Nor if it has a loop: the leaf stops for an interrupt, the test fails for the same interrupt,
;; and if the loop needs longer than a time slice, it would never end. So %leaf! has the test before it.
(define leaf-repeated 100)               ; operations
;; The library is in every executable, though most programs use little of it. In its loops, no leaves are tried: that was no
;; faster, and executables 3 to 10% larger.
(define leaf-repeated-in-library 18)
(define left-to-repeat 0)
(define left-in-loops 0)
(define leaf-refused #f)                 ; the label of a procedure whose leaf is not to be tried, or #f
(define (start-leaves! label body place) ; for the next procedure; place: "file:line", or #f
  ;; If it calls itself, but only once, its leaf can do no more than the last of these calls.
  (set! leaf-refused (if (branches? body (lambda (l) (eq? l label))) #f label))
  (let ((library? (and place (in-library? place))))
    (set! left-to-repeat (if library? leaf-repeated-in-library leaf-repeated))
    (set! left-in-loops (if library? 0 freely-repeated)))
  (set! leaf-fallbacks '()) (set! loop-fallbacks '()) (set! leaf-joins '()))

(define (try-leaves t loop?)             ; loop?: is it in a loop?
  (define (in t) (try-leaves t loop?))
  (case (car t)
    ((let) (node4 'let (cadr t) (caddr t) (in (cadddr t)) (cddddr t)))
    ((do) (node3 'do (cadr t) (in (caddr t)) (cdddr t)))
    ((if) (node4 'if (cadr t) (in (caddr t)) (in (cadddr t)) (cddddr t)))
    ((join) (list 'join (cadr t) (caddr t) (in (cadddr t)) (in (list-ref t 4))))
    ((loop) (list 'loop (cadr t) (caddr t) (cadddr t) (try-leaves (list-ref t 4) #t)))
    ((call)
     (let* ((x (cadr t)) (f (caddr t)) (args (cadddr t)) (rest (in (list-ref t 4))) (origin (cdr (cddddr t))) (leaf (if (and leaf-refused (eq? (callee t) leaf-refused)) #f (leaf-callee f)))
            (left (if leaf (left-of (if loop? left-in-loops left-to-repeat) (list-ref t 4) 1) -1)))
       (if (< left 0) (node5 'call x f args rest origin)
           (let ((j (new-label 'after #f)) (r (new-var 'r)) (y (and x (new-var (var-name x)))) (f (cons 'known (cdr f))))
             (if loop? (set! left-in-loops left) (set! left-to-repeat left))
             (set! leaf-fallbacks (cons f leaf-fallbacks))
             (if loop? (set! loop-fallbacks (cons f loop-fallbacks)))
             (set! leaf-joins (cons j leaf-joins))
             (list 'join j (if x (list x) '()) rest
                   (list 'let r (cons (if (or (leaf-facts-effect? leaf) (leaf-facts-loops? leaf)) '%leaf! '%leaf) (cons (cadr f) (append (cddr f) args)))
                         (list 'if (list '%stopped? r)
                               (node5 'call y f args (cons 'goto (cons j (if x (list y) '()))) origin)
                               (cons 'goto (cons j (if x (list r) '()))))))))))
    (else t)))
(define leaf-fallbacks '())              ; what the calls made when a leaf has stopped call, in this procedure: found by identity
(define loop-fallbacks '())              ; those of leaf-fallbacks that are in a loop
(define leaf-joins '())                  ; and the labels where both ways meet
(define (leaf-fallback? f) (and (memq f leaf-fallbacks) #t))
;; Such a call that is made only for an error, an interrupt or slow arithmetic: the leaf has no other way to stop.
(define (rare-fallback? f) (and (leaf-fallback? f) (not (leaf-facts-stops? (leaf-callee f)))))
;; Is t what comes before the join in such a construction?
(define (leaf-attempt? t)
  (and (eq? (car t) 'let) (leaf-op? (caddr t)) (eq? (car (cadddr t)) 'if) (eq? (car (cadr (cadddr t))) '%stopped?)))

;; ---- Their code ----------------------------------------------------------------------------

(define leaf-names (make-table))         ; label -> named: the function
(define (named-leaf label)
  (named-in leaf-names label (lambda (label) (new-named (unique-name (string-append "l_" (procedure-c-name label))) #f))))
(define (leaf-name label) (need! (named-leaf label)))
(define (leaf-call-c label args) (string-append (leaf-name label) "(" (commas (map atom-c args)) ")"))

(define (emit-leaf t dirty n)            ; dirty, n: as in `walk' above
  (define (stop) (emit "    return STOPPED;\n"))
  (case (car t)
    ((let) (if (ends-leaf? (caddr t)) (stop)
               (begin (emit-op (cadr t) (caddr t)) (emit-leaf (cadddr t) (dirty-after dirty (cadr t) (caddr t)) (plus n 1)))))
    ((do) (cond ((for-segments? (cadr t)) (emit-leaf (caddr t) dirty n))
                ((ends-leaf? (cadr t)) (stop))
                (else (emit-op #f (cadr t)) (emit-leaf (caddr t) (dirty-after dirty #f (cadr t)) (plus n 1)))))
    ((return) (emit "    return " (atom-c (cadr t)) ";\n"))
    ((if)
     (let ((arm (lambda (t dirty) (let ((n (plus n 1))) (if (hopeless-arm? t dirty n) (stop) (emit-leaf t dirty n))))))
       (if (ends-leaf-if? (cadr t)) (stop)
           (begin (emit "    if (" (condition-c (cadr t)) ") {\n") (arm (caddr t) (dirty-if-true dirty))
                  (emit "    } else {\n") (arm (cadddr t) (dirty-if-false (cadr t) dirty)) (emit "    }\n")))))
    ((tail call)
     (let* ((tail? (eq? (car t) 'tail)) (f (if tail? (cadr t) (caddr t))) (args (if tail? (caddr t) (cadddr t))) (l (leaf-callee f)))
       (if (or (exact-procedure? f) (fails? t) (not l)) (stop)
           (let ((call (leaf-call-c (cadr f) (append (cddr f) args))) (x (and (not tail?) (cadr t))))
             (if tail? (emit "    return " call ";\n")
                 (let ((r (string-append "r" (number->string (next-temporary)))))
                   (emit "    word " r " = " call ";\n"
                         "    if (UNLIKELY(" r " == STOPPED)) return STOPPED;\n")
                   (if x (emit "    " (declare-c x) " = " (if (flonum-var? x) (string-append "flonum_value(" r ")") r) ";\n"))
                   (emit-leaf (list-ref t 4) (or dirty (leaf-facts-effect? l)) (plus n (leaf-facts-cost l)))))))))
    ((join)
     (let* ((j (cadr t)) (body (list-ref t 4)) (entry (cons j #f)))
       (know-label! j #f (caddr t) (cadddr t))
       (set! inline-labels (cons entry inline-labels))
       (for-each (lambda (p) (emit "    " (declare-c p) ";\n")) (caddr t))
       (emit "    {\n") (emit-leaf body dirty n) (emit "    }\n")
       (set! inline-labels (delete-entry entry inline-labels))
       (if (cdr entry)
           (begin (emit "  " (label-c j) ":;\n")
                  (emit-leaf (cadddr t) (dirty-at-join j (caddr t) body dirty) (plus n (longest body)))))))
    ((loop)
     (let* ((l (cadr t)) (entry (cons l #f)))
       (know-label! l #t (caddr t) (list-ref t 4))
       (for-each (lambda (p a) (emit "    " (declare-c p) " = " (as-variable p a) ";\n")) (caddr t) (cadddr t))
       (set! inline-labels (cons entry inline-labels))
       (let ((plan (counted-loop l (caddr t) (list-ref t 4)))) (if plan (emit-fast-rounds l (caddr t) plan (label-c l) "return STOPPED;")))
       (emit "  " (label-c l) ":;\n")
       (emit-rounds l (caddr t) (list-ref t 4) (lambda () (emit-leaf (list-ref t 4) dirty #f)))
       (set! inline-labels (delete-entry entry inline-labels))))
    ((goto)
     (let* ((l (cadr t)) (code (cdr (assq l label-code))))
       (set-cdr! (assq l inline-labels) #t)
       (assign-parallel (cadr code) (cddr t))
       (if (and (car code) (not (next-round? l))) (emit "    if (!NO_INTERRUPT) return STOPPED;\n"))
       (emit "    goto " (round-label l) ";\n")))))

(define (emit-leaf-procedure label params closure? body)
  (define declaration
    (string-append "word " (named-c (named-leaf label)) "("
                   (if (and (null? params) (not closure?)) "void"
                       (commas (map (lambda (a) (string-append "word " a)) (append (if closure? '("self") '()) (map var-c params)))))
                   ")"))
  (define for-programs? (and (divided?) (table-has? linked-names label)))
  (define-inline! (named-leaf label) (string-append (if for-programs? "inline " "static inline ") declaration) (comment-text label (map var-name params))
    (lambda ()
      (set! leaf-order (leaf-facts-order (table-ref leaf-table label #f)))
      (set! current-stop "return STOPPED")
      (emit-leaf body #f 0)
      (set! leaf-order #f)
      (set! current-stop #f)))
  (when for-programs?                    ; each part has a copy for GCC to inline, and here is the definition for all
    (leaf-name label)
    (emit "\nextern " declaration ";\n")))
