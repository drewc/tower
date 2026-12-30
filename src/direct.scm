;; Direct versions of procedures: see docs/DIRECT.md.
;;
;; A procedure whose recursion is a tree, and simple enough, also becomes an ordinary C
;; function, which calls others with the calls of C. Such a function can stop at
;; any time: it goes back to C's caller, and so do all those that are waiting for it,
;; while each leaves the frame on our own stack that its segments would have
;; pushed. Then the segments go on.
;;
;; It stops for whatever is not simple: the space or the time is over, there is an
;; error, a flonum needs a box, a number is not a fixnum (src/exact.scm). The segment we would be in starts again, and does all
;; of this in the usual way. So there must be no effect between the start of a
;; segment and a point where the function may stop: it would happen twice.

;; ---- Which procedures? ------------------------------------------------------------------

(define direct-args 5)                   ; at most so many: with sp, those that C passes in registers
(define direct-size 60)                  ; operations at most. In more, a call matters little; and it bounds the C stack

(define (may-stop? s)                    ; operation s
  (and (pair? s)
       (not (memq (car s) '(quote proc free self %global closure-set! cell-ref %uninterrupted %inlining)))
       (let ((p (primitive (car s)))) (not (and p (primitive-flag? p 'pure) (not (primitive-flag? p 'alloc)))))))
(define (effect? s)
  (and (pair? s)
       (or (and (memq (car s) '(set-global! cell-set!)) #t)
           (let ((p (and (not (memq (car s) '(%uninterrupted %inlining))) (primitive (car s)))))     ; those are marks: see declare.scm
             (and p (not (primitive-flag? p 'pure)) (not (primitive-flag? p 'fails)))))))
(define (contains-effect? t)
  (some-part? (lambda (t) (case (car t) ((let) (effect? (caddr t))) ((do) (effect? (cadr t))) (else #f))) t))

;; Is this the procedure for what arithmetic hardly ever meets, integers of any size and ratios? We do
;; not call it, but stop. So for direct functions this is no call. Nor is eqv? of what is neither the same object
;; nor a flonum: %same-number? is where the library asks lib/exact.scm, %complex-arithmetic is for complex numbers.
;; %equal-further is where equal? of large data starts to remember what it has compared.
(define (exact-procedure? f) (rare-procedure? (called-name f)))
(define (rare-procedure? name) (or (memq name '(%same-number? %complex-arithmetic %equal-further)) (rare-operation? name)))
(define (exact-arithmetic? t)
  (some-part? (lambda (t) (case (car t) ((call) (exact-procedure? (caddr t))) ((tail) (exact-procedure? (cadr t))) (else #f))) t))
(define (as-double? v) (and v (flonum-var? v)))        ; there is no variable if nobody uses the result
(define (really-calls? t) (some-part? (lambda (t) (and (eq? (car t) 'call) (not (exact-procedure? (caddr t))))) t))

;; Can this procedure be direct, if those are for which (direct? label) is true?
(define (can-be-direct? proc direct?)
  (define count 0)
  (define (callee? f) (and (pair? f) (eq? (car f) 'known) (direct? (cadr f))))
  ;; dirty: has there been an effect since the start of the segment?
  (define (walk t dirty)
    (define (operation s)
      (set! count (+ count 1))
      ;; %record-cas! is a test with an effect: too rare to care about. The others are for debuggers and
      ;; profilers, which want to see segments.
      (not (or (and dirty (may-stop? s))
               (and (pair? s) (or (memq (car s) '(%record-cas! %record-word-cas! %line %blame! %note-caller!)) (find-host-function (car s)))))))
    (case (car t)
      ((let) (if (as-double? (cadr t)) (not dirty)      ; in exact arithmetic: it stops
              (and (operation (caddr t)) (walk (cadddr t) (or dirty (effect? (caddr t)))))))
      ((do) (and (operation (cadr t)) (walk (caddr t) (or dirty (effect? (cadr t))))))
      ((call) (if (exact-procedure? (caddr t)) (not dirty) (and (callee? (caddr t)) (walk (list-ref t 4) #f))))
      ((tail) (or (callee? (cadr t)) (and (not dirty) (or (exact-procedure? (cadr t)) (equal? (cadr t) '(known %trap))))))
      ((if) (and (operation (cadr t)) (walk (caddr t) dirty) (walk (cadddr t) dirty)))
      ((join) (let ((body (list-ref t 4)))
                (and (not (any as-double? (caddr t)))
                     (walk body dirty)
                     (walk (cadddr t) (and (not (really-calls? body)) (or dirty (contains-effect? body)))))))
      ((loop) (and (not (any as-double? (caddr t))) (walk (list-ref t 4) #f)))
      ((return goto) #t)
      (else #f)))
  (match proc
    ((_ label params rest? nfree body info)
     (and (not rest?)
          (<= (+ (length params) (min nfree 1)) direct-args)
          ;; No flonums as C doubles: saving them may take a box. Exact arithmetic has them after its test
          ;; for fixnums, and there we stop.
          (or (null? (list-ref info 4)) (and (exact-arithmetic? body) (not (any as-double? params))))
          (walk body #f)
          (<= count direct-size)))))

(define (callee t)                       ; the label of the known procedure that t calls, or #f
  (let ((f (case (car t) ((call) (caddr t)) ((tail) (cadr t)) (else #f))))
    (and (pair? f) (eq? (car f) 'known) (cadr f))))

;; Does t, after a call for which (recursive? label) is true, make another one, or start a loop
;; over? If so there are many more calls than the stack is deep: this is where the calls of
;; C are faster. (A list copied by recursion gains nothing.)
(define (branches? t recursive?)
  (define loops '())
  (define (calls? t) (let ((label (callee t))) (and label (recursive? label))))
  (define (loop-of? l) (lambda (t) (and (eq? (car t) 'loop) (eq? (cadr t) l))))
  (define (again? after)
    (some-part? (lambda (t)
                  (or (calls? t)
                      (and (eq? (car t) 'goto) (memq (cadr t) loops) (not (some-part? (loop-of? (cadr t)) after)))))
                after))
  (some-part? (lambda (t) (if (eq? (car t) 'loop) (set! loops (cons (cadr t) loops))) #f) t)
  (some-part? (lambda (t)
                (case (car t)
                  ((call) (and (calls? t) (again? (list-ref t 4))))
                  ((join) (and (some-part? calls? (list-ref t 4)) (again? (cadddr t))))
                  (else #f)))
              t))

;; label -> 'entry if its first segment tries the direct version, 'inner if only other direct
;; functions call this. (A loop like memq gains nothing when segments call it.)
(define direct-table (make-table))
(define (direct-version label) (table-ref direct-table label #f))

;; All that can be, by giving up those that cannot until nothing changes. Of these,
;; those whose recursion branches, and what they call.
(define (find-direct-procedures! procs)
  (define able (make-table))             ; label -> the labels it calls, or #f
  (define (able? l) (table-ref able l #f))
  (define (reaches? from to)
    (define seen (make-table))
    (let visit ((l from))
      (or (eq? l to)
          (and (not (table-ref seen l #f))
               (begin (table-set! seen l #t) (any visit (or (able? l) '())))))))
  (define (choose! l)
    (if (and (able? l) (not (direct-version l)))
        (begin (table-set! direct-table l 'inner) (for-each choose! (able? l)))))
  (set! direct-table (make-table))
  (set! procs (filter (lambda (p) (not (exact-procedure? (list 'known (cadr p))))) procs))
  (for-each (lambda (p)
              (define calls '())
              (some-part? (lambda (t) (if (callee t) (set! calls (cons (callee t) calls))) #f) (list-ref p 5))
              (table-set! able (cadr p) calls))
            procs)
  (let again ((l procs))
    (let ((rest (filter (lambda (p) (or (can-be-direct? p able?) (begin (table-set! able (cadr p) #f) #f))) l)))
      (if (< (length rest) (length l))
          (again rest)
          (for-each (lambda (p)
                      (if (branches? (list-ref p 5) (lambda (label) (reaches? label (cadr p))))
                          (begin (choose! (cadr p)) (table-set! direct-table (cadr p) 'entry))))
                    rest)))))

;; ---- Their code ----------------------------------------------------------------------------

(define direct-names (make-table))       ; label -> named: the function
(define (named-direct label)
  (named-in direct-names label (lambda (label) (new-named (unique-name (string-append "d_" (c-name label))) #f))))
(define (direct-name label) (need! (named-direct label)))

;; A segment of the function ends with the code that stops it, if anybody goes there. Then its
;; variables are in scope.
(define current-stop #f)                 ; (label . used?), or #f when we are not in such a function; in a leaf: what to do
(define (stop-c)
  (if (string? current-stop) current-stop
      (begin (set-cdr! current-stop #t) (string-append "goto " (car current-stop)))))
(define (in-segment how-to-stop t tested?)              ; emit t, which starts one
  (let ((outer current-stop) (stop (cons (string-append "stop" (number->string (next-temporary))) #f)))
    (set! current-stop stop)
    (emit-direct t tested? #f)
    (if (cdr stop) (emit "  " (car stop) ":\n    " how-to-stop ";\n"))
    (set! current-stop outer)))

(define (stop-at segment self args)      ; args: C expressions
  (string-append "STOP_AT(" (commas (cons segment (cons self (cons (number->string (length args)) args)))) ")"))
(define (stop-at-label l args)
  (let ((frame (label-info l)) (stop (stop-at (segment-c (label-segment l)) "NOTHING" (map atom-c args))))
    (if (null? frame) stop
        (string-append "{ sp -= " (number->string (length frame)) ";" (emitted (lambda () (emit-saved "PUSHED" (map atom-c frame)))) " " stop "; }"))))

;; The words that operation s allocates; and those of t before its next call or loop.
(define (words-of s)
  (if (pair? s)
      (case (car s) ((cons cell %open-pair) 2) ((%flcomplex) 3) ((closure) (closure-size s)) ((vector %record %record-with-flonums %ratio) (length s)) (else 0))
      0))
(define (allocates t)
  (case (car t)
    ((let) (+ (words-of (caddr t)) (allocates (cadddr t))))
    ((do) (+ (words-of (cadr t)) (allocates (caddr t))))
    ((if) (max (allocates (caddr t)) (allocates (cadddr t))))
    ((join) (allocates (list-ref t 4)))
    (else 0)))

;; The procedure we are in, and its first segment.
(define direct-label #f)
(define direct-params '())
(define direct-self #f)                  ; "self" if it is a closure
(define direct-start #f)
(define start-used? #f)                  ; does it call itself last? Then there is a label, `start`

;; Emit t.
;; tested?: a test for stack space has been made since the current segment started. Every
;;   cycle has one: it goes through a call, a loop or a tail call; and so does every
;;   path to an effect, after which it is too late to stop.
;; space?: there has been a test for space on the heap.
(define (emit-direct t tested? space?)
  (case (car t)
    ((let) (if (as-double? (cadr t)) (emit "    " (stop-c) ";\n")
               (emit-direct-operation (cadr t) (caddr t) (cadddr t) t tested? space?)))
    ((do) (emit-direct-operation #f (cadr t) (caddr t) t tested? space?))
    ((return) (emit "    return " (atom-c (cadr t)) ";\n"))
    ((if)
     (emit-arm (condition-c (cadr t)) (lambda () (emit-direct (caddr t) tested? space?)))
     (emit-direct (cadddr t) tested? space?))
    ((tail)
     (cond ((not (direct-version (callee t))) (emit "    " (stop-c) ";\n"))         ; %trap, or rare
           ((and (eq? (callee t) direct-label) (not direct-self))
            (if (not (or tested? space?)) (test-interrupt (stop-at direct-start "NOTHING" (map atom-c (caddr t)))))
            (assign-parallel direct-params (caddr t))
            (set! start-used? #t)
            (emit "    goto start;\n"))
           (else
            (test-stack tested?)
            (emit "    GOTO " (direct-call-c (cadr t) "sp" (caddr t)) ";\n"))))
    ((call)
     (cond ((exact-procedure? (caddr t)) (emit "    " (stop-c) ";\n"))
           (else (test-stack tested?) (emit-direct-call (cadr t) t (map atom-c (list-ref t 5))))))
    ((join) (emit-direct-join (cadr t) (caddr t) (cadddr t) (list-ref t 4) tested? space?))
    ((loop)
     (let* ((l (cadr t)) (params (caddr t)) (body (list-ref t 4)) (entry (cons l #f)) (outer quiet?))
       (know-label! l #t params body)
       (set! quiet? (label-quiet? l))
       (for-each (lambda (p a) (emit "    " (declare-c p) " = " (atom-c a) ";\n")) params (cadddr t))
       (set! inline-labels (cons entry inline-labels))
       (emit "  " (label-c l) ":;\n")
       (emit-rounds l params body (lambda () (in-segment (stop-at-label l params) body #f)))
       (set! inline-labels (delete-entry entry inline-labels))
       (set! quiet? outer)))
    ((goto)
     (let* ((l (cadr t)) (code (cdr (assq l label-code))))
       (if (and (car code) (not (or tested? space? (next-round? l)))) (test-interrupt (stop-at-label l (cddr t))))
       (when (not (comes-next? l (cddr t)))
         (set-cdr! (assq l inline-labels) #t)
         (assign-parallel (cadr code) (cddr t))
         (emit "    goto " (if (car code) (round-label l) (label-c l)) ";\n"))))))

(define (test-stack tested?) (if (not tested?) (emit "    if (!STACK_LEFT) " (stop-c) ";\n")))
(define (test-interrupt how-to-stop) (emit "    if (!NO_INTERRUPT) " how-to-stop ";\n"))

;; x = s, then rest; both are t.
(define (emit-direct-operation x s rest t tested? space?)
  (let* ((effect? (effect? s)) (words (if space? 0 (allocates t)))
         (allocates? (> words (allocates rest))))           ; the first: ask for all of them
    (if effect? (test-stack tested?))
    (if allocates? (emit "    if (!HEAP_LEFT(" words ")) " (stop-c) ";\n"))
    (emit-op x s)
    (emit-direct rest (or tested? effect?) (or space? allocates?))))

;; clang takes `musttail' only between functions with the same parameters: with it, all have the most that there are (DIRECT_PAD in vm.h).
(define (direct-pad macro count)
  (if (< count direct-args) (string-append " " macro (number->string (- direct-args count))) ""))

(define (direct-call-c f sp args)
  (let ((all (append (if (pair? (cddr f)) (list (atom-c (caddr f))) '()) (map atom-c args))))
    (string-append (direct-name (cadr f)) "(" (commas (cons sp all)) (direct-pad "DIRECT_FILL" (length all)) ")")))

(define (emit-direct-call x t saved)     ; saved: what the frame would hold, in C
  (let ((r (if x (var-c x) (string-append "r" (number->string (next-temporary))))) (n (length saved)) (back (return-c (return-segment t) (list-ref t 5) (list-tail t 6))))
    (emit "    word " r " = " (direct-call-c (caddr t) (string-append "sp - " (number->string (+ n 1))) (cadddr t)) ";\n"
          "    if (UNLIKELY(" r " == STOPPED)) { LATE_FRAME(" n ", " back ");")
    (emit-saved "SAVED" saved)
    (emit " return STOPPED; }\n")
    (in-segment (string-append "STOP_RETURNING(" (commas (cons r (cons back (cons (number->string n) saved)))) ")")
                (list-ref t 4) #t)))

(define (emit-direct-join j params after body tested? space?)
  (let* ((called? (really-calls? body)) (effect? (and (not called?) (contains-effect? body))))
    (know-label! j #f params after)
    (if effect? (test-stack tested?))
    (emit-join j params (lambda () (emit-direct body (or tested? effect?) space?))
               ;; Never repeat a call: if there was one, a new segment starts here.
               (lambda () (if called? (in-segment (stop-at-label j params) after #f)
                              (emit-direct after (or tested? effect?) #f))))))

;; The paths through t that return without a call, an effect or allocation, for a segment. Elsewhere
;; go to `recursive`. (equal? and hash are mostly called with leaves: these need no function.)
(define (emit-leaves t)
  (define (leaf? t)
    (case (car t)
      ((return) #t)
      ((let) (and (simple? (caddr t)) (leaf? (cadddr t))))
      ((if) (or (leaf? (caddr t)) (leaf? (cadddr t))))
      ((do) (and (mark? (cadr t)) (leaf? (caddr t))))
      (else #f)))
  (define (mark? s) (and (memq (car s) '(%uninterrupted %inlining)) #t))      ; see declare.scm
  (define (simple? s) (and (not (effect? s)) (= (words-of s) 0)))
  (cond ((not (leaf? t)) (emit "    " (stop-c) ";\n"))
        ((eq? (car t) 'let) (emit-op (cadr t) (caddr t)) (emit-leaves (cadddr t)))
        ((eq? (car t) 'do) (emit-leaves (caddr t)))
        ((eq? (car t) 'if)
         (emit-arm (condition-c (cadr t)) (lambda () (emit-leaves (caddr t)))) (emit-leaves (cadddr t)))
        (else (emit "    RETURN(" (atom-c (cadr t)) ");\n"))))

;; The function for a procedure whose segments start with `entry`, and if this is not `name`, a
;; segment `name` that tries the function first, unless the call is a leaf.
(define (emit-direct-procedure name label entry params closure? body)
  (define start (named-c entry))
  (define self (if closure? "self" "NOTHING"))
  (define args (append (if closure? '("self") '()) (map var-c params)))
  (define declaration
    (string-append "word " (direct-name label) "(" (commas (cons "word *sp" (map (lambda (a) (string-append "word " a)) args)))
                   (direct-pad "DIRECT_PAD" (length args)) ")"))
  (set! direct-label label) (set! direct-start start) (set! direct-params params)
  (set! direct-self closure?) (set! start-used? #f)
  (define-inline! (named-direct label) (string-append "inline " declaration)
    (comment-text label (map var-name params))
    (lambda ()
      (need! entry)
      (let ((function (emitted (lambda () (in-segment (stop-at start self (map var-c params)) body #f)))))
        (emit (if start-used? "  start:;\n" "") function))))
  (emit "\nextern " declaration ";\n")  ; other parts may have a copy, but the definition for all is here
  (when (not (eq? name start))
    (emit "\nSEGMENT(" name ") {\n")
    (enter-with params)
    (set! current-stop (list "recursive"))
    (emit-leaves body)
    (set! current-stop #f)
    (emit "  recursive:\n    TRY_DIRECT(" (direct-name label) "(" (commas (cons "sp" args)) (direct-pad "DIRECT_FILL" (length args)) "));\n")
    (emit-jump start "self" (map var-c params))
    (emit "}\n")))
