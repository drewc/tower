;; Lowering: core -> IR (docs/IR.md).
;;
;; Three questions are answered here for every local procedure:
;;
;;   goto     All its calls return to the same place: it becomes a join point
;;            or a loop inside its parent. No call at all.
;;   lift     All its calls are known: free variables become extra parameters.
;;            No closure is ever allocated.
;;   closure  It is used as a value: a closure, or a static one if it has no
;;            free variables.

(define-record fn
  label name params rest body source
  var        ; the variable it is bound to, or #f
  parent     ; enclosing fn that is a real procedure
  home       ; tail context of the expression binding it
  calls      ; tail contexts it is called from
  mode       ; goto lift closure
  frees      ; variables it captures
  callees    ; lifted procedures it calls
  recursive
  clauses    ; if it has a rest parameter: a procedure for each number of arguments, see clauses.scm; or '()
  whole)     ; for one of these: the procedure whose clause it is, or #f

;; A join or loop label. line: where the loop is, if the profiler wants to know.
(define-record label name id uses info line)
(define (new-label name line)
  (set! var-counter (+ var-counter 1))
  (make-label (or name 'lambda) var-counter 0 #f line))
(define (copy-label l) (new-label (label-name l) (label-line l)))

;; Fields of var used here:
;;   value  the fn it is bound to, if any
;;   info   the fn whose procedure binds it (its owner)
;;   type   the atom that replaces it
(define (var-fn v) (and (fn? (var-value v)) (var-value v)))
(define (assigned? v) (> (var-sets v) 0))

(define all-fns '())
;; Name -> how many procedures of that name are in this global procedure. So that another one leaves the names of the others as they are: C that
;; has not changed is not compiled again (docs/COMPILE-TIME.md).
(define label-counts (make-table))

(define (make-local-fn x var home prefix)
  (match x
    (('lambda name params rest? body source)
     (table-set! label-counts name (+ 1 (table-ref label-counts name 0)))
     (let ((f (make-fn (symbol-append prefix '/ (or name 'lambda) '- (string->symbol (number->string (table-ref label-counts name 0))))
                       name params rest? body source var #f home '() 'goto '() '() #f '() #f)))
       (set! all-fns (cons f all-fns))
       (if rest? (add-clauses! f (clauses-once params body)))
       f))))
;; If the procedure is analyzed again (see lower-with-exits), it must get the same clauses, not new copies: `kept' names variables that are in them.
(define clauses-made '())                ; in this global procedure: ((rest parameter . clauses) ...)
(define (clauses-once params body)
  (cdr (or (assq (last params) clauses-made)
           (let ((l (clauses-for params body)))
             (set! clauses-made (cons (cons (last params) l) clauses-made))
             (car clauses-made)))))
(define (add-clauses! f l)               ; l: ((parameters rest? body) ...)
  (define count 0)
  (define (clause c)
    (set! count (+ count 1))
    (make-fn (symbol-append (fn-label f) (string->symbol (string-append ":clause" (number->string count))))
             (fn-name f) (car c) (cadr c) (caddr c) (fn-source f) (new-var (fn-name f)) #f (fn-home f) '() 'goto '() '() #f '() f))
  (set-fn-clauses! f (map clause l))
  (for-each (lambda (g) (set-var-value! (fn-var g) g)) (fn-clauses f))
  (set! all-fns (append (fn-clauses f) all-fns)))
;; Who gets a call of f with these arguments: a clause, or f.
(define (called f args)
  (or (find (lambda (g) (argument-count-ok? args (fn-params g) (fn-rest g))) (fn-clauses f)) f))
(define (can-call? f args)
  (if (null? (fn-clauses f)) (argument-count-ok? args (fn-params f) (fn-rest f)) (not (eq? (called f args) f))))
;; If a procedure with clauses is never used as a value, only these are left.
(define (split-up fs)
  (append-map (lambda (f) (if (and (pair? (fn-clauses f)) (not (eq? (fn-mode f) 'closure))) (filter (lambda (g) (pair? (fn-calls g))) (fn-clauses f)) (list f))) fs))
(define (decide-clauses!)
  ;; If it is one, they share its closure. Else each is a procedure like others, and may even become a closure of its own: worth-a-closure.
  (for-each (lambda (f)
              (for-each (lambda (g) (if (eq? (fn-mode f) 'closure) (set-fn-mode! g 'closure) (set-fn-whole! g #f))) (fn-clauses f)))
            all-fns)
  (set! all-fns (filter (lambda (f) (or (eq? (fn-mode f) 'closure) (null? (fn-clauses f)))) all-fns)))

;; ---- 1. Analysis ---------------------------------------------------------------------

;; Walk the body, making an fn for every lambda and recording how each is
;; used. A tail context is an fn (tail position of its body) or a new list
;; (context c) for each non-tail position, c being the one around it. Returns the
;; form with (lambda ...) replaced by (fn f).
(define (analyze x ctx prefix)
  (define (inner x) (analyze x (list 'context ctx) prefix))
  (define (tail x) (analyze x ctx prefix))
  (define (enter! f)
    (if (pair? (fn-clauses f)) (for-each enter! (fn-clauses f))
        (set-fn-body! f (analyze (fn-body f) f prefix)))
    (for-each (lambda (v) (set-var-value! v #f)) (fn-params f)))
  (cond ((record? x)
         (cond ((var-fn x) (set-fn-mode! (var-fn x) 'closure))
               ((exit? (var-value x)) (keep-continuation! x)))
         x)
        (else
         (case (car x)
           ((quote global) x)
           ((if) (let* ((a (inner (cadr x))) (b (tail (caddr x)))) (list 'if a b (tail (cadddr x)))))
           ((begin)
            (if (inlined? x) (list 'begin (cadr x) (tail (caddr x)))
                (cons 'begin (let loop ((l (cdr x)))
                               (if (null? (cdr l)) (list (tail (car l)))
                                   (let ((a (inner (car l)))) (cons a (loop (cdr l)))))))))
           ((let)
            (let* ((b (caadr x)) (v (car b)))
              (cond ((with-receiver b (caddr x)) => tail)
                    ((and (lambda-form? (cadr b)) (not (assigned? v)))
                     (let ((f (make-local-fn (cadr b) v ctx prefix)))
                       (enter! f)
                       (set-var-value! v f)
                       (list 'fix (list f) (tail (caddr x)))))
                    (else
                     (set-var-value! v #f)
                     (let ((e (inner (cadr b))))
                       (list 'let (list (list v e)) (tail (caddr x))))))))
           ((letrec)
            (let ((variable (filter (lambda (b) (assigned? (car b))) (cadr x)))
                  (fixed (filter (lambda (b) (not (assigned? (car b)))) (cadr x))))
              (if (pair? variable)
                  ;; Assigned procedures are ordinary variables.
                  (tail (fold-left
                         (lambda (body b) (list 'let (list (list (car b) void-constant)) body))
                         (list 'letrec fixed
                               (cons 'begin
                                     (append (map (lambda (b) (list 'set-local! (car b) (cadr b))) variable)
                                             (list (caddr x)))))
                         variable))
                  (let ((fs (map (lambda (b)
                                   (let ((f (make-local-fn (cadr b) (car b) ctx prefix)))
                                     (set-var-value! (car b) f)
                                     f))
                                 fixed)))
                    (for-each enter! fs)
                    (list 'fix fs (tail (caddr x)))))))
           ((lambda)
            (let ((f (make-local-fn x #f #f prefix)))
              (set-fn-mode! f 'closure)
              (enter! f)
              (list 'fn f)))
           ((call)
            (if (leaves-only? x) (analyze-exit x ctx prefix)
            (let* ((op (cadr x)) (f (and (record? op) (var-fn op))) (args (map inner (cddr x))))
              (cond ((and f (can-call? f args))
                     (let ((f (called f args))) (set-fn-calls! f (cons ctx (fn-calls f))))
                     (cons 'call (cons op args)))
                    ((and (record? op) (exit? (var-value op)) (leave op (var-value op) args ctx)))
                    (else (let ((op (inner op))) (cons 'call (cons op args))))))))
           (else (map-core inner x))))))

(define (argument-count-ok? args params rest?)
  (if rest?
      (>= (length args) (- (length params) 1))
      (= (length args) (length params))))

;; ---- Continuations that are jumps

;; In (call/cc (lambda (k) body)), k is often there to leave a loop, or a nest of tests, and nothing else is done
;; with it. If k is only called, and each call is in the procedure of the call/cc itself (after loops and local
;; procedures have become labels), then no continuation is made: body is a part of the procedure, and (k e) means
;; that e is what the call/cc returns, wherever we are. The form (exit k body) says so in what `analyze' returns.
;; Which procedure the calls will be in, we only know after `decide-gotos!'. So we first suppose that all is well;
;; and if it is not, the whole procedure is analyzed again, with k among those to be kept: see lower-procedure.
(define-record exit
  home         ; tail context of the call/cc
  calls        ; contexts of the calls of k
  state        ; if the body changes the dynamic state: the variable that has the one outside
  go-to        ; for R7RS: what restores the state, see lib/r7rs/control.scm
  continuation) ; what to do with the value: see `lower'
(define exits '())                       ; those of the procedure: k ...
(define kept '())                        ; and those that are not
(define (keep-continuation! k) (if (not (memq k kept)) (set! kept (cons k kept))))

(define (leaves-only? x)                 ; may it be such a call?
  (let ((op (cadr x)) (args (cddr x)))
    (and (pair? op) (eq? (car op) 'global) (memq (cadr op) '(call/cc %call/cc-or %exit-to)) (runtime-procedure? (cadr op))
         (= (length args) (cadr (assq (cadr op) runtime-procedures)))
         (match (car args)
           (('lambda _ (k) #f body _)
            (and (not (assigned? k)) (not (memq k kept)) (or (null? (cdr args)) (member (cadr args) '((global %go-to) '#f))) (not (uses? '(%hold! %let-go!) body))))
           (_ #f)))))
;; What an inlined procedure that calls call/cc with its argument leaves, such as that of R7RS: b is (v (lambda ...)), x
;; is (call/cc v). Then (call/cc (lambda ...)), if it may be such a call; or #f.
(define (with-receiver b x)
  (cond ((not (and (lambda-form? (cadr b)) (pair? x))) #f)
        ((marked? x) (let ((e (with-receiver b (caddr x)))) (and e (list 'begin (cadr x) e))))
        ((and (eq? (car x) 'call) (pair? (cddr x)) (eq? (caddr x) (car b)))
         (let ((call (cons 'call (cons (cadr x) (cons (cadr b) (cdddr x)))))) (and (leaves-only? call) call)))
        (else #f)))
(define (uses? names x)                  ; primitives or procedures
  (core-any? (lambda (x) (and (pair? x) (memq (car x) '(prim global)) (memq (cadr x) names))) x))

(define (analyze-exit x ctx prefix)
  (match (cddr x)
    ((('lambda _ (k) #f body _) . go-to)
     (let* ((state (and (uses? '(%set-dynamic! %clean-up %rewind!) body) (new-var temporary-t)))
            (e (make-exit ctx '() state (and (pair? go-to) (not (constant? (car go-to))) (car go-to)) #f)))
       (set-var-value! k e)
       (set! exits (cons k exits))
       (let ((code (list 'exit k (analyze body ctx prefix))))
         (if state (list 'let (list (list state '(prim %dynamic))) code) code))))))

;; A call of k, whose arguments have been analyzed. #f if it must be kept.
(define (leave k e args ctx)
  (define (back values)                  ; to the state outside, unless that is ours; and the value for several values
    (list 'call (exit-go-to e) ''#f values (or (exit-state e) '(prim %dynamic))))
  (define (as-list l) (if (null? l) ''() (list 'prim 'cons (car l) (as-list (cdr l)))))
  (define (return value) (list 'call k value))
  (set-exit-calls! e (cons ctx (exit-calls e)))
  (cond ((not (= (length args) 1)) (and (exit-go-to e) (return (back (as-list args)))))
        ((not (exit-state e)) (return (car args)))
        (else
         (let ((v (new-var temporary-v)) (state (exit-state e)))
           (list 'let (list (list v (car args)))
                 (list 'begin
                       (if (exit-go-to e)
                           (list 'if (list 'prim 'eq? '(prim %dynamic) state) void-constant (back ''()))
                           (list 'prim '%set-dynamic! state))
                       (return v)))))))

;; Keep the k whose calls are not all in the procedure of the call/cc.
(define (check-exits!)
  (define (owner ctx)
    (cond ((not (fn? ctx)) (owner (cadr ctx)))
          ((eq? (fn-mode ctx) 'goto) (owner (fn-home ctx)))
          (else ctx)))
  (for-each (lambda (k)
              (let* ((e (var-value k)) (home (owner (exit-home e))))
                (if (not (every (lambda (ctx) (eq? (owner ctx) home)) (exit-calls e))) (keep-continuation! k))))
            exits))

;; ---- 2. Which procedures are just gotos? ---------------------------------------------

;; f may be a goto if every call is in tail position with respect to the
;; expression that binds f, possibly through the bodies of other gotos.
(define (decide-gotos! fns)
  (define (goto? f) (eq? (fn-mode f) 'goto))
  (define (reaches? ctx home)
    (or (eq? ctx home)
        (and (fn? ctx) (goto? ctx) (reaches? (fn-home ctx) home))))
  (define (called-within? f g)           ; is f called from inside g, looking through gotos?
    (any (lambda (ctx)
            (let loop ((c ctx)) (and (fn? c) (or (eq? c g) (and (goto? c) (loop (fn-home c)))))))
          (fn-calls f)))
  (for-each (lambda (f)
              (if (and (goto? f) (or (fn-rest f) (null? (fn-calls f)))) (set-fn-mode! f 'lift))
              (set-fn-recursive! f (called-within? f f)))
            fns)
  ;; The IR has loops but no mutually recursive labels. We go from each goto to those next to it
  ;; that call it; coming back to one that we are still at, we have found a cycle.
  (let ((state (make-table)))
    (define (visit f)
      (table-set! state (fn-label f) 'active)
      (for-each (lambda (ctx)
                  (let loop ((g ctx))
                    (cond ((or (not (fn? g)) (eq? g f) (not (goto? g))) #f)
                          ((not (eq? (fn-home g) (fn-home f))) (loop (fn-home g)))
                          ((eq? (table-ref state (fn-label g) #f) 'active) (set-fn-mode! g 'lift))
                          ((not (table-ref state (fn-label g) #f)) (visit g)))))
                (fn-calls f))
      (table-set! state (fn-label f) 'done))
    (for-each (lambda (f) (if (and (goto? f) (not (table-ref state (fn-label f) #f))) (visit f))) fns))
  (let loop ()
    (let ((changed #f))
      (for-each (lambda (f)
                  (if (and (goto? f)
                           (not (every (lambda (ctx) (reaches? ctx (fn-home f))) (fn-calls f))))
                      (begin (set-fn-mode! f 'lift) (set! changed #t))))
                fns)
      (if changed (loop)))))

;; ---- 3. Free variables ----------------------------------------------------------------

;; Set the owner of every variable, then find what each procedure captures.
(define (find-frees! x top)
  (define closure-uses '())              ; (user . fn) for procedures used as values
  (define (capture! v user)              ; v is needed in user: also in everything between it and v's owner
    (let loop ((p user))
      (if (not (or (eq? p (var-info v)) (eq? (or (fn-whole p) p) (var-value v))))
          (if (memq v (fn-frees p)) #f
              (begin (set-fn-frees! p (append (fn-frees p) (list v)))
                     (loop (fn-parent p)))))))
  (define (own! v f) (set-var-info! v f))
  (define (use-fn! f user) (set! closure-uses (cons (cons user f) closure-uses)))
  (define (walk x f)
    (cond ((record? x) (if (var-fn x) (use-fn! (var-fn x) f) (capture! x f)))
          (else
           (case (car x)
             ((set-local!) (capture! (cadr x) f) (walk (caddr x) f))
             ((let) (let ((b (caadr x))) (walk (cadr b) f) (own! (car b) f) (walk (caddr x) f)))
             ((fix) (let ((l (split-up (cadr x))))
                      (for-each (lambda (g) (own! (fn-var g) f)) l)
                      (for-each (lambda (g) (enter g f)) l))
                    (walk (caddr x) f))
             ((fn) (enter (cadr x) f) (use-fn! (cadr x) f))
             ((exit) (walk (caddr x) f))
             ((call)
              (let* ((g (and (record? (cadr x)) (var-fn (cadr x)))) (g (and g (if (eq? (fn-mode g) 'closure) g (called g (cddr x))))))
                (cond ((exit-call? x) #f)
                      ((not g) (walk (cadr x) f))
                      ((eq? (fn-mode g) 'lift)
                       (if (not (memq g (fn-callees f))) (set-fn-callees! f (cons g (fn-callees f)))))
                      ((eq? (fn-mode g) 'closure) (use-fn! g f)))
                (for-each (lambda (a) (walk a f)) (cddr x))))
             (else (for-each-core (lambda (e) (walk e f)) x))))))
  (define (enter g f)
    (set-fn-parent! g f)
    (let ((owner (if (eq? (fn-mode g) 'goto) f g)))
      (for-each (lambda (v) (own! v owner)) (fn-params g))
      (if (pair? (fn-clauses g)) (for-each (lambda (c) (enter c g)) (fn-clauses g))
          (walk (fn-body g) owner))))
  (walk x top)
  (let loop ()
    (let ((before (total-frees)))
      (for-each (lambda (f)
                  (for-each (lambda (g) (for-each (lambda (v) (capture! v f)) (fn-frees g))) (fn-callees f)))
                (cons top all-fns))
      ;; A closure with free variables is itself a value to be captured.
      (for-each (lambda (use)
                  (let ((user (car use)) (g (cdr use)))
                    (if (and (pair? (fn-frees g)) (fn-var g)) (capture! (fn-var g) user))))
                closure-uses)
      (if (> (total-frees) before) (loop)))))

(define (exit-call? x) (and (record? (cadr x)) (exit? (var-value (cadr x)))))

(define (total-frees) (fold-left (lambda (n f) (+ n (length (fn-frees f)))) 0 all-fns))

(define (static-closure? f) (and (eq? (fn-mode f) 'closure) (null? (fn-frees f))))

;; A lifted procedure gets its free variables as arguments, with each call. What does not fit into registers goes through memory, and
;; a procedure that is called there, and calls others, saves all of them in frames. So procedures with many free variables that are called in
;; a loop, or by each other, are better closures after all, made once, where they are defined: then a call passes one word,
;; and each fetches what it needs. Their calls are all known: nobody else gets these closures, and nothing else changes.
;; (Which variables go into a closure if a call is known: A. W. Keep, A. Hearn and R. K. Dybvig, Optimizing closures in O(0) time, 2012.)
(define only-called (make-table))        ; labels of such procedures: a closure of them is not a value for others
(define arguments-in-registers 3)        ; REGISTER_ARGS in vm.h
(define too-many 2)                      ; words that do not fit
(define (worth-a-closure top)
  (define reached (make-table))          ; label -> the labels that can run while it does
  (define often (make-table))            ; labels
  (define (reach f)
    (or (table-ref reached (fn-label f) #f)
        (let ((seen (make-table)))
          (let visit ((f f)) (for-each (lambda (g) (when (not (table-has? seen (fn-label g))) (table-set! seen (fn-label g) g) (visit g))) (fn-callees f)))
          (table-set! reached (fn-label f) seen)
          seen)))
  (define (inside? f g) (let loop ((p (fn-parent f))) (and p (or (eq? p g) (loop (fn-parent p))))))     ; then each round of g makes f
  (define (called-in-loop? f)            ; that is a part of the procedure around it
    (any (lambda (ctx)
           (let loop ((c ctx)) (cond ((or (not c) (eq? c (fn-home f))) #f) ((not (fn? c)) (loop (cadr c)))
                                     ((not (eq? (fn-mode c) 'goto)) #f) (else (or (fn-recursive c) (loop (fn-home c)))))))
         (fn-calls f)))
  (define (lifted? f) (eq? (fn-mode f) 'lift))
  (define (words f) (- (+ (length (fn-params f)) (length (fn-frees f))) arguments-in-registers))
  (define (many? f) (and (lifted? f) (>= (min (length (fn-frees f)) (words f)) too-many)))
  (if (not (any many? all-fns)) '()
      (begin
        (for-each (lambda (g)
                    (if (table-has? (reach g) (fn-label g))
                        (table-for-each (lambda (l f) (if (not (inside? f g)) (table-set! often l #t))) (reach g))
                        (if (and (lifted? g) (called-in-loop? g))
                            (begin (table-set! often (fn-label g) #t) (table-for-each (lambda (l f) (if (not (inside? f g)) (table-set! often l #t))) (reach g))))))
                  all-fns)
        (filter (lambda (f) (and (many? f) (table-has? often (fn-label f)))) all-fns))))

;; ---- 4. Generating the IR ----------------------------------------------------------------

;; Code is generated by (lower x k), where the continuation k says what to do
;; with the value of x:
;;
;;   (return)              return it
;;   (goto label)          jump there with it
;;   (bind f)              (f s) builds the rest of the code, s being a simple operation or atom
;;   (test then else)      branch; then and else are functions building the code
;;
;; `bind` and `test` build code each time they are used, so before being used
;; more than once they are turned into join points: see `share`.

(define return-k '(return))
(define void-atom (list 'quote (void)))
(define current-fn #f)
(define current-self #f)                 ; the variable holding its own closure
(define pending-fns '())                 ; procedures still to be generated

(define (atom? s) (or (record? s) (memq (car s) '(quote proc))))

(define (deliver s k)
  (case (car k)
    ((bind) ((cadr k) s))
    ((test) (cond ((and (pair? s) (eq? (car s) 'quote)) (if (cadr s) ((cadr k)) ((caddr k))))
                  ((and (pair? s) (eq? (car s) 'proc)) ((cadr k)))
                  ((or (record? s) (op-flag? (car s) 'test))
                   (let* ((at (origin-of-operation s)) (then ((cadr k)))) (node4 'if s then ((caddr k)) at)))
                  (else (named s (lambda (a) (deliver a k))))))
    ((return) (named s (lambda (a) (list 'return a))))
    ((goto) (named s (lambda (a) (jump (cadr k) (list a)))))))

(define (jump label args)
  (set-label-uses! label (+ (label-uses label) 1))
  (cons 'goto (cons label args)))

;; Our own variables look like those of the program in the IR and in C. In backtraces
;; they appear as _: nobody shall take our t for the t of the program. Those of macros have the
;; name that gensym was given.
(define temporary-t (make-symbol "t"))
(define temporary-v (make-symbol "v"))
(define (name-for-people v) (if (memq (var-name v) (list temporary-t temporary-v)) '_ (ordinary-symbol (var-name v))))
(define (ordinary-symbol name)           ; for constants: no two shall look the same
  (string->symbol (symbol->string name)))

;; Give s a name unless it is an atom, then continue with (f atom).
(define (named s f)
  (if (atom? s) (f s)
      (let ((t (new-var temporary-t)) (at (origin-of-operation s))) (node4 'let t s (f t) at))))

(define (effect s k) (let ((at (origin-of-operation s))) (node3 'do s (deliver void-atom k) at)))

;; Where are we, if it is in the body of an inlined procedure? The origin of an operation is a list of
;; `spot's: the procedure it comes from, the one in which that was inlined, and so on. The last of all, the
;; one that we are compiling, does not count; so for most operations it is (). It is the tail of the forms
;; let, do, if, call and tail (docs/IR.md), and all passes keep it. As the operation can be delivered to where
;; it does not come from, but at once, we remember the last one.
(define-record spot
  inlinee      ; what `new-mark' in optimize.scm made
  line         ; of the call, if it is marked
  info)        ; static data: see origin-data in backend-c.scm
(define origin '())
(define origins '())                     ; those of the current procedure: only one of each
(define last-operation #f)
(define last-origin '())
(define (placed s)                       ; operation s, which may fail
  (if (pair? origin) (begin (set! last-operation s) (set! last-origin origin)))
  s)
(define (origin-of-operation s) (if (eq? s last-operation) last-origin '()))

;; Forms of 3, 4 or 5 elements with their origin.
(define (node3 a b c origin) (cons a (cons b (cons c origin))))
(define (node4 a b c d origin) (cons a (cons b (cons c (cons d origin)))))
(define (node5 a b c d e origin) (cons a (cons b (cons c (cons d (cons e origin))))))

;; The origin of what comes from inlinee, called at this line in code whose origin is outer
(define (origin-inside inlinee line outer)
  (or (find (lambda (o) (and (eq? (spot-inlinee (car o)) inlinee) (eq? (cdr o) outer) (equal? (spot-line (car o)) line))) origins)
      (let ((new (cons (make-spot inlinee line #f) outer))) (set! origins (cons new origins)) new)))

;; As (lower e k), when e was the body of a procedure; k is outside.
(define (lower-inside inlinee line e k)
  (define outer origin)
  (define here (origin-inside inlinee line outer))
  (define (outside f)
    (lambda l
      (set! origin outer)
      (let ((code (apply f l))) (set! origin here) code)))
  (set! origin here)
  (let ((code (lower e (case (car k)
                         ((bind) (list 'bind (outside (cadr k))))
                         ((test) (cons 'test (cons (outside (cadr k)) (cons (outside (caddr k)) (cdddr k)))))
                         (else k)))))
    (set! origin outer)
    code))

;; Call (f k*) where k* does the same as k but can be used many times.
(define (share k f)
  (case (car k)
    ((bind)
     (let* ((j (new-label 'join #f)) (v (new-var temporary-v)) (rest ((cadr k) v)))
       (list 'join j (list v) rest (f (list 'goto j)))))
    ((test)
     (if (pair? (cdddr k)) (f k)
         (let* ((yes (new-label 'yes #f)) (no (new-label 'no #f))
                (then ((cadr k))) (else* ((caddr k))))
           (list 'join yes '() then
                 (list 'join no '() else*
                       (f (list 'test (lambda () (jump yes '())) (lambda () (jump no '())) 'shared)))))))
    (else (f k))))

(define (lower-atom x f)
  (lower x (list 'bind (lambda (s) (named s f)))))

(define (lower-atoms l f)
  (let loop ((l l) (atoms '()))
    (if (null? l) (f (reverse atoms))
        (lower-atom (car l) (lambda (a) (loop (cdr l) (cons a atoms)))))))

;; The value held by variable v itself: for an assigned variable, its cell.
(define (variable-value v)
  (let ((f (var-fn v)))
    (cond ((and f (static-closure? f)) (list 'proc (fn-label f)))
          ((and f (eq? f (or (fn-whole current-fn) current-fn))) current-self)
          (else (or (var-type v) v)))))

;; Call f with atoms for the values of vars; #f stands for one not known yet.
(define (with-captured vars f)
  (let loop ((l vars) (atoms '()))
    (if (null? l) (f (reverse atoms))
        (named (if (car l) (variable-value (car l)) ''#f)
               (lambda (a) (loop (cdr l) (cons a atoms)))))))

(define (lower x k)
  (if (record? x)
      (deliver (if (assigned? x) (list 'cell-ref (or (var-type x) x)) (variable-value x)) k)
      (case (car x)
        ((quote) (deliver x k))
        ((global) (deliver (placed (global-value-op (cadr x))) k))
        ((fn) (make-closure (cadr x) (lambda (s) (deliver s k))))
        ((set-local!) (lower-atom (caddr x) (lambda (a) (effect (list 'cell-set! (variable-value (cadr x)) a) k))))
        ((set-global!) (lower-atom (caddr x) (lambda (a) (effect (list 'set-global! (cadr x) a) k))))
        ((begin)
         (cond ((unchecked? x)
                (let ((e (caddr x)))
                  (if (eq? (car e) 'global) (deliver (let ((s (global-value-op (cadr e)))) (if (eq? (car s) 'global) (cons '%global (cdr s)) s)) k)
                      (begin (set! unchecked-call? #t) (lower e k)))))
               ((inlining? x) (lower (caddr x) k))
               ((inlined? x) (lower-inside (cadr (caddr (cadr x))) (if (pair? (cdddr (cadr x))) (cadr (cadddr (cadr x))) #f) (caddr x) k))
               (else
         (let loop ((l (if (marked-call? x) (begin (set! call-mark (cadr x)) (cddr x)) (cdr x))))
           (if (null? (cdr l)) (lower (car l) k)
               (lower (car l) (list 'bind (lambda (s)
                                            (let* ((at (origin-of-operation s)) (rest (loop (cdr l))))
                                              (if (atom? s) rest (node3 'do s rest at)))))))))))
        ((if)
         (share k (lambda (k)
                    (define (then)       ; (if t t e) comes from `or': where t is tested again, it is true
                      (if (and (eq? (car k) 'test) (record? (cadr x)) (eq? (cadr x) (caddr x)))
                          ((cadr k))
                          (lower (caddr x) k)))
                    (lower (cadr x) (list 'test then (lambda () (lower (cadddr x) k)))))))
        ((let)
         (let ((v (caar (cadr x))))
           (lower (cadar (cadr x))
                  (list 'bind (lambda (s) (bind-value v s (lambda () (lower (caddr x) k))))))))
        ((fix) (lower-fix (cadr x) (caddr x) k))
        ((exit) (set! call-mark #f) (set! unchecked-call? #f)
                (share k (lambda (k) (set-exit-continuation! (var-value (cadr x)) k) (lower (caddr x) k))))
        ((prim) (lower-prim (cadr x) (cddr x) k))
        ((call-clause)                   ; made by `dispatch'
         (let ((g (cadr x)))
           (lower-atoms (cddr x) (lambda (atoms) (node3 'tail (cons 'known (cons (fn-label g) (if (static-closure? (fn-whole g)) '() (list current-self)))) atoms '())))))
        ((call) (cond
                  ((self? (cadr x) '%downward) (lower (caddr x) k))      ; only for downward.scm
                  ((exit-call? x)
                    (begin (set! call-mark #f) (set! unchecked-call? #f) (lower (caddr x) (exit-continuation (var-value (cadr x))))))
                  (else (lower-call (cadr x) (cddr x) k)))))))

;; Bind v to the simple operation or atom s, then continue with (rest).
(define (bind-value v s rest)
  (cond ((assigned? v)
         (set-var-type! v #f)
         (named s (lambda (a) (list 'let v (list 'cell a) (rest)))))
        ((atom? s) (set-var-type! v s) (rest))
        (else (set-var-type! v #f) (let ((at (origin-of-operation s))) (node4 'let v s (rest) at)))))

(define (lower-prim op args k)
  (lower-atoms args
    (lambda (atoms)
      (cond ((eq? op '%tail-apply) (cons 'tail-apply atoms))
            ((eq? op '%return-to) (cons 'return-to atoms))
            ((eq? op 'void) (deliver void-atom k))
            ((eq? (primitive-result (primitive op)) 'none) (effect (placed (cons op atoms)) k))
            (else (deliver (placed (cons op atoms)) k))))))

;; ---- Procedures ---------------------------------------------------------------------------

(define (lower-fix fs body k)
  (let* ((fs (split-up fs))
         (gotos (filter (lambda (f) (eq? (fn-mode f) 'goto)) fs))
         (others (filter (lambda (f) (not (eq? (fn-mode f) 'goto))) fs)))
    (set! pending-fns (append others pending-fns))
    (create-closures (filter (lambda (f) (and (eq? (fn-mode f) 'closure) (pair? (fn-frees f)))) others)
      (lambda ()
        (if (null? gotos)
            (lower body k)
            (share k (lambda (k) (lower-gotos (callees-first gotos) body k))))))))

;; Order gotos so that each comes after those it calls.
(define (callees-first fs)
  (define (calls? f g)                   ; is g called from inside f?
    (any (lambda (ctx) (let loop ((c ctx)) (and (fn? c) (or (eq? c f) (and (eq? (fn-mode c) 'goto) (loop (fn-home c)))))))
          (fn-calls g)))
  (let loop ((left fs) (done '()))
    (if (null? left) (reverse done)
        (let ((next (find (lambda (f) (not (any (lambda (g) (and (not (eq? f g)) (calls? f g))) left))) left)))
          (loop (delete next left) (cons next done))))))

(define (lower-gotos fs body k)
  (if (null? fs)
      (lower body k)
      (let* ((f (car fs)) (entry (new-label (fn-name f) #f)) (inits (map copy-var (fn-params f)))
             (code (if (fn-recursive f)
                       (let ((again (new-label (fn-name f) (and mark-line (car (fn-source f))))))
                         (set-fn-label! f again)
                         (with-parameters (fn-params f)
                           (lambda (params)
                             (let ((code (lower (fn-body f) k)))
                               (lambda (wrap) (list 'loop again params inits (wrap code)))))))
                       (with-parameters (fn-params f)
                         (lambda (params)
                           (set! inits params)
                           (let ((code (lower (fn-body f) k)))
                             (lambda (wrap) (wrap code))))))))
        (set-fn-label! f entry)
        (list 'join entry inits code (lower-gotos (cdr fs) body k)))))

;; Parameters that are assigned arrive in a fresh variable and move to a cell.
;; (f params) returns a function taking the code transformer that does it.
(define (with-parameters params f)
  (let* ((wrap (lambda (code) code))
         (new (map (lambda (p)
                     (set-var-type! p #f)
                     (if (assigned? p)
                         (let ((raw (copy-var p)) (next wrap))
                           (set! wrap (lambda (code) (list 'let p (list 'cell raw) (next code))))
                           raw)
                         p))
                   params)))
    (let ((build (f new))) (build wrap))))

;; Allocate the closures fs, which may refer to each other.
(define (create-closures fs rest)
  (let loop ((l fs) (patches '()))
    (if (null? l)
        (fold-left (lambda (code p) (list 'do p code)) (rest) patches)
        (let* ((f (car l)) (later (map fn-var l)))
          (set-var-type! (fn-var f) #f)
          (with-captured (map (lambda (v) (if (memq v later) #f v)) (fn-frees f))
            (lambda (atoms)
              (list 'let (fn-var f) (cons 'closure (cons (fn-label f) atoms))
                    (loop (cdr l)
                          (append
                           (let find-patches ((frees (fn-frees f)) (i 0))
                             (cond ((null? frees) '())
                                   ((memq (car frees) later)
                                    (cons (list 'closure-set! (fn-var f) i (car frees))
                                          (find-patches (cdr frees) (+ i 1))))
                                   (else (find-patches (cdr frees) (+ i 1)))))
                           patches)))))))))

(define (make-closure f rest)
  (set! pending-fns (cons f pending-fns))
  (if (null? (fn-frees f))
      (rest (list 'proc (fn-label f)))
      (with-captured (fn-frees f)
        (lambda (atoms) (rest (cons 'closure (cons (fn-label f) atoms)))))))

;; ---- Calls -----------------------------------------------------------------------------------

;; The operation %line that belongs to the call we lower next, or #f.
(define call-mark #f)
(define unchecked-call? #f)              ; and is what it calls a procedure, as the program says? See src/declare.scm

(define (lower-call op args k)
  (define mark call-mark)
  (define unchecked? unchecked-call?)
  (define (call-value op args k)         ; what we do not know is (unchecked f) in the IR if it needs no test
    (lower-atom (if (and unchecked? (pair? op) (eq? (car op) 'global)) (list 'begin '(prim %unchecked) op) op)
                (lambda (fa) (lower-atoms args (lambda (atoms) (call (if unchecked? (list 'unchecked fa) fa) atoms k))))))
  (define (call f atoms k)
    (if (eq? (car k) 'return) (node3 'tail f atoms origin)
        (let* ((at origin) (v (new-var temporary-v)) (code (node5 'call v f atoms (deliver v k) at)))
          (if mark (list 'do (cdr mark) code) code))))
  (set! call-mark #f)
  (set! unchecked-call? #f)
  (let ((f (and (record? op) (var-fn op) (called (var-fn op) args)))
        (g (and (pair? op) (eq? (car op) 'global) (global-info (cadr op)))))
    (cond ((and f (eq? (fn-mode f) 'goto))
           (lower-atoms args (lambda (atoms) (jump (fn-label f) atoms))))
          ((and f (null? (fn-clauses f)) (argument-count-ok? args (fn-params f) (fn-rest f)))
           (lower-atoms args
             (lambda (atoms)
               (with-rest-list atoms (fn-params f) (fn-rest f)
                 (lambda (atoms)
                   (if (eq? (fn-mode f) 'lift)
                       (with-captured (fn-frees f)
                         (lambda (extra) (call (list 'known (fn-label f)) (append atoms extra) k)))
                       (if (static-closure? (or (fn-whole f) f))
                           (call (list 'known (fn-label f)) atoms k)
                           (named (variable-value (if (fn-whole f) op (fn-var f)))
                             (lambda (self) (call (list 'known (fn-label f) self) atoms k))))))))))
          ((and g (or (known-global? g) (global-linked? g)))
           (let ((params (caddr (global-value g))) (rest? (list-ref (global-value g) 3)))
             (if (and (takes? (global-value g) args) (not (split? (global-value g))))
                 (lower-atoms args
                   (lambda (atoms)
                     (with-rest-list atoms params rest?
                       ;; %trap does not return: whatever comes next is unreachable.
                       (lambda (atoms) (call (list 'known (global-name g)) atoms (if (eq? (global-name g) '%trap) return-k k))))))
                 (begin                   ; by the procedure's value, which may be in the library
                   (if (not (takes? (global-value g) args)) (warn-arguments (global-name g) (fn-source current-fn)))
                   (call-value op args k)))))
          ((and g (runtime-procedure? (global-name g)) (= (length args) (cadr (assq (global-name g) runtime-procedures))))
           (lower-atoms args (lambda (atoms) (call (list 'known (global-name g)) atoms k))))
          (else (call-value op args k)))))

;; A known callee with a rest parameter receives it as a ready-made list.
(define (with-rest-list atoms params rest? f)
  (if (not rest?) (f atoms)
      (let* ((n (- (length params) 1)) (fixed (list-head atoms n)))
        (let loop ((l (reverse (list-tail atoms n))) (acc ''()))
          (if (null? l)
              (f (append fixed (list acc)))
              (named (list 'cons (car l) acc) (lambda (a) (loop (cdr l) a))))))))

(define (global-value-op name)
  (let ((g (global-info name)))
    (cond ((or (known-global? g) (runtime-procedure? name)) (list 'proc name))
          ((or (table-ref bound-globals name #f) (always-bound? g)) (list '%global name))
          (else (list 'global name)))))

;; Provided by the runtime, unless the program has its own definition.
(define (runtime-procedure? name)
  (and (assq name runtime-procedures) (= (global-defs (global-info name)) 0)
       (= (global-sets (global-info name)) 0)))

;; Library variables are initialized before anything can use them.
(define bound-globals (make-table))

;; source: of the procedure in which the call is. If that has been inlined at top level, there is
;; none; then once is enough.
(define calls-warned-of '())
(define (warn-arguments name source)
  (let ((where (and (pair? source) (car source))))
    (when (not (or (warned? name) (member (cons name where) calls-warned-of) (and (not where) (assq name calls-warned-of))))
      (set! calls-warned-of (cons (cons name where) calls-warned-of))
      (warn where (string-append (if where "in the procedure that starts here, " "") "wrong number of arguments in call to")
            (%without-prefix name)))))
(define warnings? #f)                    ; have there been any?
(define (warn where message what)        ; where: "file:line" or #f
  (set! warnings? #t)
  (if where (write-string (string-append where ": ") stderr))
  (write-string "warning: " stderr) (write-string message stderr)
  (write-string " " stderr) ((if (symbol? what) display write) what stderr) (newline stderr)) ; a name as it is, without bars

;; ---- A whole procedure --------------------------------------------------------------------------

;; Returns the list of procs for x, a simplified (lambda ...), and all the
;; procedures inside it.
(define (lower-procedure label x)
  (set! kept '())
  (set! clauses-made '())
  (lower-with-exits label x))
(define (lower-with-exits label x)
  (define before (length kept))
  (set! exits '())
  (set! all-fns '())
  (table-clear! label-counts)
  (match x
    (('lambda name params rest? body source)
     (let ((top (make-fn label name params rest? body source #f #f #f '() 'closure '() '() #f '() #f)))
       (for-each (lambda (v) (set-var-value! v #f)) params)
       (set-fn-body! top (analyze body top label))
       (decide-clauses!)
       (decide-gotos! all-fns)
       (check-exits!)
       (if (> (length kept) before)
           (begin (for-each (lambda (k) (set-var-value! k #f)) exits) (lower-with-exits label x))
           (generate-all top params))))))
;; --files: the procedures that belong to a unit, and to which. A procedure is of the unit that its source is noted for, else of that of what it
;; is in. The front end that has units says which sources are (r7rs-compile.scm).
(define source-unit (lambda (source) #f))
(define procedure-units (make-table))           ; the name of a procedure -> its unit
;; And from which file each comes, for the names of --cold's lists (wasm-cold.scm): the last part of the path, so that a list holds where the
;; files are elsewhere.
(define procedure-files (make-table))           ; the name of a procedure -> its file
(define (position-file position)                ; of "file:line"
  (let* ((end (let find ((i (- (string-length position) 1))) (cond ((< i 0) (string-length position)) ((char=? (string-ref position i) #\:) i) (else (find (- i 1))))))
         (start (let find ((i (- end 1))) (cond ((< i 0) 0) ((char=? (string-ref position i) #\/) (+ i 1)) (else (find (- i 1)))))))
    (list->string (map (lambda (c) (if (char=? c #\space) #\_ c)) (string->list (substring position start end))))))
(define (note-units! top)
  (define (file f)
    (and f (let ((source (fn-source f)))
             (or (and (pair? source) (string? (car source)) (position-file (car source))) (file (or (fn-whole f) (fn-parent f)))))))
  (define (unit f) (and f (or (source-unit (fn-source f)) (unit (or (fn-whole f) (fn-parent f))))))
  (for-each (lambda (f)
              (let ((u (unit f)) (from (file f)) (name (symbol->string (fn-label f))))
                (if u (table-set! procedure-units name u))
                (if from (table-set! procedure-files name from))))
            (cons top all-fns)))
(define (generate-all top params)
  (define (find!) (for-each (lambda (v) (set-var-info! v top)) params) (find-frees! (fn-body top) top))
  (find!)
  (let ((l (worth-a-closure top)))
    (when (pair? l)
      (for-each (lambda (f) (set-fn-mode! f 'closure) (table-set! only-called (fn-label f) #t)) l)
      (for-each (lambda (f) (set-fn-frees! f '()) (set-fn-callees! f '())) (cons top all-fns))
      (find!)))
  (note-units! top)
  (set! pending-fns (list top))
  (let loop ((procs '()))
    (if (null? pending-fns)
        (reverse procs)
        (let ((f (car pending-fns)))
          (set! pending-fns (cdr pending-fns))
          (loop (cons (generate f) procs))))))

;; The clauses that the value of a global `case-lambda' goes to: label -> ((required rest? label of the clause) ...), or #f.
;; See `split-clauses' in expand.scm. The back end makes an entry of them, so that no list is made for a clause without
;; a rest parameter; what the others get is allocated without a test, so these make one. It is #f if a clause is only
;; the value of a variable, as when the program may have called the procedure before its definition.
(define clause-entries (make-table))
(define clauses-with-rest (make-table))
(define clause-of (make-table))          ; label of a clause that has the captured variables of the whole procedure -> label of that
(define (clauses-of body)
  (define (required p) (if (pair? p) (+ 1 (required (cdr p))) 0))
  (define (rest? p) (if (pair? p) (rest? (cdr p)) (not (null? p))))
  (let ((d (and (split-body? body) (case-description body))))
    (and d
         (let loop ((x body) (params (clause-lists d)))
           (match x
             (('if _ ('call ('global g) . _) otherwise)
              (let ((l (and (global-procedure? (global-info g)) (loop otherwise (cdr params)))))
                (and l (cons (list (required (car params)) (rest? (car params)) g) l))))
             (_ (if (null? params) '() #f)))))))

(define inlining-percents (make-table))  ; label -> what `inlining-of' says, if it is not 100: for inline.scm
(define (generate f)
  (let ((clauses (and (fn-rest f)
                      (if (pair? (fn-clauses f)) (map (lambda (g) (list (- (length (fn-params g)) (if (fn-rest g) 1 0)) (fn-rest g) (fn-label g))) (fn-clauses f))
                          (clauses-of (fn-body f))))))
    (when (pair? (fn-clauses f))
      (set! pending-fns (append (fn-clauses f) pending-fns))
      (for-each (lambda (g) (table-set! clause-of (fn-label g) (fn-label f))) (fn-clauses f))
      (set-fn-body! f (dispatch f)))
    (table-set! clause-entries (fn-label f) clauses)
    (if clauses (for-each (lambda (c) (if (cadr c) (table-set! clauses-with-rest (caddr c) #t))) clauses)))
  (let ((percent (inlining-of (fn-body f)))) (if (not (= percent 100)) (table-set! inlining-percents (fn-label f) percent)))
  (set! current-fn f)
  (set! origin '()) (set! origins '())
  (set! current-self (new-var 'self))
  (let* ((closure? (eq? (fn-mode f) 'closure)) (frees (fn-frees f)) (captured (if (fn-whole f) (fn-frees (fn-whole f)) frees)))
    (for-each (lambda (v) (set-var-type! v #f)) frees)
    (let ((params '()))
      (let ((code (with-parameters (fn-params f)
                    (lambda (ps)
                      (set! params ps)
                      (let ((code (lower (fn-body f) return-k)))
                        (lambda (wrap) (wrap code)))))))
        (list 'proc (fn-label f)
              (if closure? params (append params frees))
              (fn-rest f)
              (if closure? (length captured) 0)
              (if (and closure? (pair? captured)) (list 'let current-self '(self) (load-frees captured frees code)) code)
              (list (and (fn-name f) (ordinary-symbol (fn-name f))) (source-params f) (map name-for-people frees) (fn-source f) '()))))))

(define (load-frees captured frees code) ; frees: those of them that are needed
  (let loop ((l captured) (i 0))
    (cond ((null? l) code)
          ((memq (car l) frees) (list 'let (car l) (list 'free i) (loop (cdr l) (+ i 1))))
          (else (loop (cdr l) (+ i 1))))))

(define (source-params f)
  (define d (case-description (fn-body f)))
  (if d (vector-ref d 1) (listed-params f)))
(define (listed-params f)
  (let loop ((l (map name-for-people (fn-params f))))
    (cond ((null? l) '())
          ((and (null? (cdr l)) (fn-rest f)) (car l))
          (else (cons (car l) (loop (cdr l)))))))

;; items: the output of `optimize`. Returns the IR of the program.
(define (lower-program items)
  (set! quiet-globals (make-table))
  (lower-items (cond ((or open-calls? interactive?) items) (steps? (map use-exits items)) (else (map use-exits (map build-forwards items))))))
(define (lower-items items)
  (define (procedure-item? i)
    (and (eq? (car i) 'define) (global-procedure? (global-info (cadr i)))))
  (let* ((procs (append-map (lambda (i) (lower-procedure (cadr i) (caddr i))) (filter procedure-item? items)))
         (rest (filter (lambda (i) (not (procedure-item? i))) items))
         (body (map (lambda (i) (if (eq? (car i) 'define) (cons 'set-global! (cdr i)) i)) rest)))
    (append (lower-procedure '%main
                             (list 'lambda '%main '() #f
                                   (if (null? body) void-constant (make-begin body)) '(#f . #f)))
            procs)))
