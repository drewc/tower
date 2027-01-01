;; Inlining in the IR: for improve.scm. docs/PIPELINE.md says why it is done here.
;;
;; The optimizer of core (optimize.scm) has inlined what is small and called by its name. What it cannot see: which procedure a variable, a
;; field or a captured variable holds (places.scm finds out), and what is called at one place only once all others are gone.
;; So when `specialize-types' comes to a call whose procedure is known, the body of that takes the place of the call, if
;; it is small or if there is no other call of it. The body is the one from before its types were known, and is specialized here, with all that is known
;; about these arguments: analysis and rewriting in one walk, as in M. N. Wegman and F. K. Zadeck, Constant propagation with
;; conditional branches (1991). So there is no second round.
;;
;; After this: a procedure that was called at one place only, and is not too large, is a part of its caller, and is gone.
;;
;; The parameters become the arguments, which are atoms and have been computed; captured variables become those that the closure was made with. A `return' becomes
;; a jump to what follows the call, and a tail call a call before this jump. Where the call was a tail call, both stay what they are.

(define small-limit 5)                   ; operations of a procedure that may be copied
(define once-limit 200)                  ; of one that has a single call
(define inline-limit-here 400)           ; all that comes into one procedure
(define inline-budget 0)
(define keep-procedures? #f)             ; --cold: what is in place of its call cannot go to the second file
(define already-inlined '())             ; ((call label . what took its place) ...), of this procedure: loops are gone through several times

;; ---- How often is each procedure called, and used as a value? -----------------------------------------

;; And which call themselves, directly or not? A copy of these in place of a call would only be the first of many calls. These are the cycles in the graph of the known calls:
;; R. Tarjan, Depth-first search and linear graph algorithms (1972).
(define call-counts (make-table))        ; label -> calls; a use as a value counts as many
(define recursive (make-table))          ; label -> #t
(define (count-calls! procs)
  (define callees (make-table))          ; label -> labels
  (define (add! label n) (table-set! call-counts label (+ n (table-ref call-counts label 0))))
  (define (count! label x)
    (if (and (pair? x) (not (eq? (car x) 'quote)))
        (case (car x)
          ((known) (add! (cadr x) 1) (table-set! callees label (cons (cadr x) (table-ref callees label '()))) (for-each (lambda (x) (count! label x)) (cddr x)))
          ((proc closure) (add! (cadr x) (if (table-has? only-called (cadr x)) 0 2)) (for-each (lambda (x) (count! label x)) (cddr x)))
          (else (let loop ((l x)) (when (pair? l) (count! label (car l)) (loop (cdr l))))))))
  (define numbers (make-table))          ; label -> when we came to it; #f: its cycle is complete
  (define path '())
  (define time 0)
  (define (visit label)                  ; -> the first on our path that can be reached from here
    (define mine (begin (set! time (+ time 1)) time))
    (table-set! numbers label mine)
    (set! path (cons label path))
    (let ((first (fold-left (lambda (first callee)
                              (if (eq? callee label) (table-set! recursive label #t))
                              (let ((n (if (table-has? numbers callee) (table-ref numbers callee #f) (visit callee)))) (if (and n (< n first)) n first)))
                            mine (table-ref callees label '()))))
      (when (= first mine)
        (let ((cycle? (not (eq? (car path) label))))
          (let loop ()
            (let ((l (car path)))
              (set! path (cdr path))
              (table-set! numbers l #f)
              (if cycle? (table-set! recursive l #t))
              (if (not (eq? l label)) (loop))))))
      first))
  (set! inlinees (make-table))
  (set! call-counts (make-table))
  (set! recursive (make-table))
  (for-each (lambda (p) (count! (cadr p) (list-ref p 5))) procs)
  (for-each (lambda (p) (if (not (table-has? numbers (cadr p))) (visit (cadr p)))) procs))
(define (called-once? label) (and (= (table-ref call-counts label 0) 1) (not (memq label kept-procedures))))

;; ---- Is it worth it? ----------------------------------------------------------------------------------

;; Operations that ask in which procedure they are.
(define frame-operations '(%blame! %note-caller! %stack-frame %call-at tail-apply return-to))
(define (code-size t limit loops?)       ; how many operations, or #f: more than limit, or a loop if there shall be none, or it cannot be moved
  (define left limit)
  (define (operation! s) (set! left (- left 1)) (and (>= left 0) (or (atom? s) (not (memq (car s) frame-operations)))))
  (define (callee! f) (and (operation! f) (or (atom? f) (not (memq (cadr f) frame-operations)))))
  (and (let walk ((t t))
         (case (car t)
           ((let) (and (or (memq (car* (caddr t)) '(free self)) (operation! (caddr t))) (walk (cadddr t))))
           ((do) (and (operation! (cadr t)) (walk (caddr t))))
           ((if) (and (operation! (cadr t)) (walk (caddr t)) (walk (cadddr t))))
           ((call) (and (callee! (caddr t)) (walk (list-ref t 4))))
           ((tail) (or (equal? (cadr t) '(known %trap)) (callee! (cadr t))))
           ((join) (and (walk (cadddr t)) (walk (list-ref t 4))))
           ((loop) (and loops? (walk (list-ref t 4))))
           ((return goto) #t)
           (else #f)))
       (- limit left)))
(define (car* s) (and (pair? s) (car s)))

;; The values that the closure a was made with, if that was here; or #f.
(define (captured-values a)
  (let ((s (and (record? a) (var-value a))))
    (and (pair? s) (eq? (car s) 'closure) (not (member ''#f (cddr s))) (cddr s))))     ; #f: it comes later, by closure-set!

;; The notes of the known procedure f, if it is to be inlined here; or #f. Not in places where a copy would cost more than the call:
;; - What follows a call that is no tail call is reached from each `return' of the body. If there are calls in the body, the back end makes copies of it.
;;   So then there must be one `return' only, or no other call of the procedure.
;; - A loop in the middle of a procedure is slower than one in a procedure of its own, which can be a leaf (leaves.scm). At the end it is the same.
(define (procedure-to-inline f tail?)
  (let ((k (and places? (not searching?) (pair? f) (eq? (car f) 'known) (table-ref procedure-notes (cadr f) #f))))
    (and k
         (not keep-procedures?)
         (not (eq? (cadr f) this-label))
         (not (table-ref clause-entries (cadr f) #f)) (not (table-ref clause-of (cadr f) #f))
         (not (rare-operation? (cadr f)))
         (not (eq? (slot-fact (notes-result k)) 'none))           ; it never returns: an error, most often
         (not (memq (cadr f) never-return))                      ; exit: what follows it was not looked at (places.scm), so it has to stay a call
         (or (null? (cddr f)) (captured-values (caddr f)))
         (let* ((body (list-ref (notes-proc k) 5))
                (once? (called-once? (cadr f)))
                (limit (cond (once? once-limit)
                             ((table-has? recursive (cadr f)) 0)
                             ((or tail? (<= (count-returns body) 1) (not (calls-any? body))) small-limit)
                             (else 0)))
                (limit (quotient (* (table-ref inlining-percents (cadr f) 100) limit) 100))
                (size (and (> limit 0) (code-size body (min limit inline-budget) (and tail? once?)))))
           (and size (begin (set! inline-budget (- inline-budget size)) k))))))
(define (calls-any? t)
  (some-part? (lambda (t) (or (eq? (car t) 'call) (and (eq? (car t) 'tail) (not (equal? (cadr t) '(known %trap)))))) t))

;; A procedure that mostly returns soon, and calls another one only in rare cases, can be a leaf: a function of C. With the body of the
;; other one in it, too much may be done before the first call that is no leaf itself. Then `improve-procedure' takes it back.
(define (might-be-leaf? proc)            ; if nothing that it calls is a leaf
  (let ((table leaf-table))
    (set! leaf-table (make-table))
    (let ((leaf (as-leaf proc)))
      (set! leaf-table table)
      (and leaf #t))))

;; ---- Doing it ------------------------------------------------------------------------------------------

;; What comes in place of the call t, or #f. line: what %line says about it, or #f.
(define (inlined-call t line)
  (define tail? (eq? (car t) 'tail))
  (define f (if tail? (cadr t) (caddr t)))
  (define args (if tail? (caddr t) (cadddr t)))
  (let ((before (assq t already-inlined)) (callee (known-callee f args)))
    (cond ((and before (pair? callee) (eq? (cadr before) (cadr callee))) (cddr before))
          ((arithmetic-call f) #f)
          ((procedure-to-inline callee tail?) =>
           (lambda (k)
             (if (not origins) (set! origins (origins-in (list-ref (notes-proc (table-ref procedure-notes this-label #f)) 5))))
             (let ((new (if tail? (body-here k callee args (cdddr t) line #f)
                            (body-before k callee args (cdr (cddddr t)) line (cadr t) (list-ref t 4)))))
               (if mentions (count-mentions! new))
               (set! already-inlined (cons (cons t (cons (cadr callee) new)) already-inlined))
               new)))
          (else #f))))

;; All origins in t, each once, for `origin-inside'.
(define (origins-in t)
  (define found '())
  (define (look! x)
    (when (pair? x)
      (cond ((eq? (car x) 'quote))
            ((spot? (car x)) (if (not (memq x found)) (begin (set! found (cons x found)) (look! (cdr x)))))
            (else (look! (car x)) (look! (cdr x))))))
  (look! t)
  found)

;; The body, and then `rest' with its result as v.
(define (body-before k f args at line v rest)
  (define (only-tested? v)
    (and v (eq? (car rest) 'if) (eq? (cadr rest) v) (not (memq v (variables-needed (caddr rest)))) (not (memq v (variables-needed (cadddr rest))))))
  (cond ((= (count-returns (list-ref (notes-proc k) 5)) 1)
         (body-here k f args at line (lambda (a) (if v (list 'let v a rest) rest))))
        ((only-tested? v)                ; each `return' goes to its branch
         (let* ((yes (new-label 'yes #f)) (no (new-label 'no #f))
                (body (body-here k f args at line
                                 (lambda (a) (cond ((record? a) (node4 'if a (list 'goto yes) (list 'goto no) (cddddr rest)))
                                                   ((equal? a ''#f) (list 'goto no))
                                                   (else (list 'goto yes)))))))
           (list 'join yes '() (caddr rest) (list 'join no '() (cadddr rest) body))))
        (else
         (let ((j (new-label 'join #f)) (v (or v (new-var 'unused))))
           (list 'join j (list v) rest (body-here k f args at line (lambda (a) (list 'goto j a))))))))
(define (count-returns t)                ; 2 for one in a loop: what follows does not belong there
  (case (car t)
    ((let) (count-returns (cadddr t)))
    ((do) (count-returns (caddr t)))
    ((call) (count-returns (list-ref t 4)))
    ((if) (+ (count-returns (caddr t)) (count-returns (cadddr t))))
    ((join) (+ (count-returns (cadddr t)) (count-returns (list-ref t 4))))
    ((loop) (* 2 (count-returns (list-ref t 4))))
    ((tail) (if (equal? (cadr t) '(known %trap)) 0 1))
    ((return) 1)
    (else 0)))

;; A copy of the body for these arguments. leave: what comes in place of (return a); or #f, then it stays.
(define (body-here k f args at line leave)
  (match (notes-proc k)
    ((_ label params _ _ body info)
     (copy-code body params args (and (pair? (cddr f)) (caddr f)) (origin-of-body label info line at) leave))))

(define inlinees (make-table))           ; label -> what `new-mark' in optimize.scm makes for a procedure of the program; or #f
(define (origin-of-body label info line at)
  (let ((inlinee (table-ref inlinees label 'new)))
    (if (eq? inlinee 'new)
        (let ((source (list-ref info 3)))
          (set! inlinee (if (or (not (pair? source)) (not (car source)) (string-prefix? "lib/" (car source))) #f
                            (make-inlinee (list (car info) (cadr info) '() (car source) #f) #f)))
          (table-set! inlinees label inlinee)))
    (if inlinee (origin-inside inlinee line at) at)))
