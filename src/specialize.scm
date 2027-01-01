;; The partial evaluator: (specialized e) -> what is left of e when all that is
;; known about it at compile time has been done. See docs/SPECIALIZE.md. The field: Jones, Gomard,
;; Sestoft, "Partial Evaluation and Automatic Program Generation", 1993.
;;
;; It runs the core language on *symbolic* values, in continuation-passing style:
;; (pe x env ctx k) returns the code for "evaluate x, then do what k says". An
;; operation on known values is done now; any other one becomes an instruction
;; of the residual program. Every call of a procedure that might not end is looked
;; up by (procedure, what is known of its arguments): if we have been there, the
;; residual program jumps there too. All else follows from that.
;;
;; What a symbolic value can be:
;;
;;   var          a variable of the residual program: nothing is known
;;   known        a constant; for a compound one, always the same record for the
;;                same part of the same datum
;;   obj          a pair, vector, record or assigned variable made while
;;                specializing. The residual program does not contain it, unless
;;                it escapes
;;   clo          a procedure: its code, and the symbolic values of its variables
;;   (global g)   the value of a global variable that never changes
;;   (prim op a ...)  a test not yet made: only `if' sees these

(define-record known datum id parts lines used? from)
(define-record obj kind id fields site mark changed?)
(define-record clo code env id global name mark)

;; A place in the program that makes objects. Decisions are made for all of them; but
;; those made for different places of the interpreted program are kept apart.
(define-record site op
  touched?      ; are they ever changed, or do they escape?
  keyed?        ; has a version been made that depends on that?
  real?         ; then do not even try: make them in the residual program
  global        ; the variable whose initial value this is part of
  places)       ; ((node . site) ...): this site, for one place of the interpreted program

;; A lambda expression.
(define-record code id name params rest? body source frees leaf library site points forget)

;; What to do with a value. fn: symbolic value -> code; #f: return it.
(define-record kont fn roots next ctx
  home          ; the version whose code we were making: whose variables fn can use
  born          ; ... which are not newer than this, the number of a variable
  state id frozen shared? tiny? versions
  watched)      ; versions that go on with it: when it is used, we know what they cost

(define-record ctx
  shared        ; objects older than this belong to somebody else as well
  epoch         ; objects older than this were made in another version
  depth         ; how many undecided tests we are behind
  stack         ; versions of the calls we are in, latest first
  node)         ; where we are in the interpreted program: a known, or #f

;; A procedure or label of the residual program.
(define-record version id name kont tokens hash extra params body clo args state depth emitted
  cost          ; operations before it goes on with kont, #f if not known yet
  home node point dead? escape
  previous      ; the innermost version at the same point that this one is inside of, or #f
  nesting       ; how many there are;
  rounds        ; ... that differ from the next in a number that is no index
  variety       ; ... or in anything but indexes, with some code made in between
  entry)        ; for `assemble'

;; A procedure at one place of the interpreted program: the same code, with the same
;; compound constants among its arguments.
(define-record point
  widen         ; what to forget about the arguments: paths
  procs         ; groups of versions that must be procedures
  live          ; number of versions
  groups)       ; hash of the tokens -> ((tokens version ...) ...)

(define (versions-like point hash tokens)          ; the group, which may be new
  (let* ((l (table-ref (point-groups point) hash '()))
         (g (find (lambda (g) (same-tokens? (car g) tokens)) l)))
    (or g (let ((g (list tokens))) (table-set! (point-groups point) hash (cons g l)) g))))

;; ---- The state of the residual program at the current point ---------------------------

(define spec-state '())        ; ((obj . fields) ...) or (obj . var) if it is real; else obj-fields
(define spec-frozen '())       ; objects that others have seen
(define spec-frozen-before 0)  ; ... and all older than this
(define spec-pending '())      ; ((var . operation) ...) latest first: code not yet wrapped up
(define spec-home #f)          ; the version whose code we are making
(define spec-cache '())        ; ((clo . var) ...): closures that this block has made

(define spec-ids 0)
(define (spec-id!) (set! spec-ids (+ spec-ids 1)) spec-ids)
(define spec-steps 0)
(define spec-emitted 0)
(define spec-emitted-before 0)           ; when this expression was begun
(define spec-version-count 0)
(define spec-versions '())     ; all of them, latest first
(define spec-restart #f)       ; escape: start again, with what we have learned
(define spec-callcc? #f)       ; does the program use call/cc?
(define spec-notes '())        ; decisions, for --explain
(define spec-subject #f)       ; the definition that the expression is in, or #f
(define spec-explain? #f)                 ; #t, or the name of a definition

;; Limits. Whatever the program, one of them ends the work, with a message that says what
;; kept changing: see spec-give-up.
(define spec-step-limit 5000000)         ; expressions evaluated
(define spec-size-limit 200000)          ; operations in the residual program, with what is thrown away
(define spec-versions-limit 100000)      ; versions of all procedures
(define spec-version-limit 1000)         ; at one point, inside of each other: then all but indexes is forgotten
(define spec-crowd-limit 128)            ; versions at one point that differ in a number
(define spec-round-size 2000)            ; what such a round may cost: variables, objects, constants made
(define spec-round-limit 64)             ; rounds of a loop over numbers that are done at compile time
(define spec-variety-limit 16)           ; versions inside of each other that differ in what is not an index
(define spec-join-limit 8)
(define spec-inline-limit 24)            ; operations in a version that may be repeated for each call

;; Run f, which makes the code of one block, and leave the state as it was.
(define (spec-block f)
  (let ((state spec-state) (frozen spec-frozen) (before spec-frozen-before)
        (pending spec-pending) (cache spec-cache) (home spec-home))
    (set! spec-pending '())
    (let* ((code (f))
           (code (fold-left (lambda (code b) (list 'let (list (list (car b) (cdr b))) code)) code spec-pending)))
      (set! spec-state state) (set! spec-frozen frozen) (set! spec-frozen-before before)
      (set! spec-pending pending) (set! spec-cache cache) (set! spec-home home)
      code)))

(define (spec-emit! name e)              ; -> the variable that holds the value
  (let ((v (new-var name)))
    (set! spec-pending (cons (cons v e) spec-pending))
    (set! spec-emitted (+ spec-emitted 1))
    v))

(define (spec-note! what . details)
  (if (not (member (cons what details) spec-notes)) (set! spec-notes (cons (cons what details) spec-notes))))

;; ---- Preparing the source ----------------------------------------------------------------

;; Core -> nearly the same, easier to run:
;;   var  known  code  (global g)  (begin a b)  (let x e body)
;;   (if a b c x)                x: #f, or a variable that has the value of a in b and c
;;   (letrec ((x . code) ...) body)  (prim op site e ...)  (call site f e ...)
;;   (set-local! x e)  (set-global! g e)  (hint kind e ...)
;; `sprim' is a prim whose operands are all simple: it needs no continuation.

(define (spec-simple? x) (or (record? x) (memq (car x) '(global sprim))))

(define (new-site op) (make-site op #f #f #f #f '()))

(define (prepare x lines)
  (define (walk x)
    (cond ((record? x) x)
          (else
           (case (car x)
             ((quote) (know (cadr x) (or (assq-tail (cadr x) quoted-lines) lines)))
             ((global) x)
             ((if) (list 'if (walk (cadr x)) (walk (caddr x)) (walk (cadddr x)) #f))
             ((begin) (let loop ((l (cdr x)))
                        (if (null? (cdr l)) (walk (car l)) (let ((a (walk (car l)))) (list 'begin a (loop (cdr l)))))))
             ((let) (let loop ((l (cadr x)))
                      (if (null? l) (walk (caddr x))
                          (let ((v (caar l)) (e (walk (cadar l))))
                            (note-variable! v)
                            (let ((rest (loop (cdr l))))
                              ;; What `or' expands to: a test whose value has a name.
                              (if (and (pair? rest) (eq? (car rest) 'if) (eq? (cadr rest) v) (not (list-ref rest 4)))
                                  (list 'if e (caddr rest) (cadddr rest) v)
                                  (list 'let v e rest)))))))
             ((letrec)
              (for-each (lambda (b) (note-variable! (car b))) (cadr x))
              (let ((bindings (map (lambda (b) (cons (car b) (walk (cadr b)))) (cadr x))))
                (list 'letrec bindings (walk (caddr x)))))
             ((lambda)
              (match x (('lambda name params rest? body source)
                        (for-each note-variable! params)
                        (let ((body (walk body)))
                          (new-code name params rest? body source)))))
             ((prim)
              (let ((args (map walk (cddr x))))
                (cons (if (every spec-simple? args) 'sprim 'prim)
                      (cons (cadr x) (cons (if (memq (cadr x) '(cons vector %record)) (new-site (cadr x)) #f) args)))))
             ((call) (cons 'call (cons (new-site 'list) (map walk (cdr x)))))
             ((set-local!) (list 'set-local! (cadr x) (walk (caddr x))))
             ((set-global!) (list 'set-global! (cadr x) (walk (caddr x))))
             ((specialized) (walk (cadr x)))
             ((hint) (cons 'hint (cons (cadr x) (map walk (cddr x)))))
             (else (error "specialized: unknown form" (car x)))))))
  (walk x))

(define (assq-tail d l) (let ((e (assq d l))) (and e (cdr e))))

;; An assigned variable is an object with one field.
(define (note-variable! v)
  (set-var-value! v #f)
  (set-var-info! v (if (> (var-sets v) 0) (make-site 'variable #t #f #f #f '()) #f)))

(define (new-code name params rest? body source)
  (let ((position (and (pair? source) (string? (car source)) (car source))))
    (make-code (spec-id!) name params rest? body source (free-variables body params) #f
               (and position (string-prefix? "lib/" position)
                    (if (any (lambda (f) (string-prefix? f position)) '("lib/base.scm" "lib/macros.scm" "lib/wrappers.scm" "lib/eval.scm"))
                        'open 'closed))
               (new-site 'list) (make-table) '())))

(define (free-variables x bound)
  (let ((found '()))
    (define (use! v bound) (if (not (or (memq v bound) (memq v found))) (set! found (cons v found))))
    (let walk ((x x) (bound bound))
      (cond ((var? x) (use! x bound))
            ((code? x) (for-each (lambda (v) (use! v bound)) (code-frees x)))
            ((record? x) #f)
            (else
             (case (car x)
               ((global) #f)
               ((let) (walk (caddr x) bound) (walk (cadddr x) (cons (cadr x) bound)))
               ((if) (walk (cadr x) bound)
                     (let ((bound (if (list-ref x 4) (cons (list-ref x 4) bound) bound)))
                       (walk (caddr x) bound) (walk (cadddr x) bound)))
               ((letrec) (let ((bound (append (map car (cadr x)) bound)))
                           (for-each (lambda (b) (walk (cdr b) bound)) (cadr x))
                           (walk (caddr x) bound)))
               ((prim sprim) (for-each (lambda (x) (walk x bound)) (cdddr x)))
               ((call) (for-each (lambda (x) (walk x bound)) (cddr x)))
               ((set-local!) (use! (cadr x) bound) (walk (caddr x) bound))
               ((set-global! hint) (for-each (lambda (x) (walk x bound)) (cddr x)))
               (else (for-each (lambda (x) (walk x bound)) (cdr x)))))))   ; begin
    (reverse found)))

;; A leaf is small and calls only leaves: it can be run without further thought.
(define (leaf? c)
  (if (not (code-leaf c))
      (begin
        (set-code-leaf! c 'no)           ; in case it calls itself
        (set-code-leaf! c
          (let ((budget 60))
            (define (ok? x)
              (set! budget (- budget 1))
              (cond ((< budget 0) #f)
                    ((record? x) #t)
                    (else
                     (case (car x)
                       ((global) #t)
                       ((letrec) #f)
                       ((let) (and (ok? (caddr x)) (ok? (cadddr x))))
                       ((prim sprim) (every ok? (cdddr x)))
                       ((call) (and (every ok? (cddr x)) (pair? (caddr x)) (eq? (car (caddr x)) 'global)
                                    (let ((g (global-symbol (cadr (caddr x)))))
                                      (or (memq (cadr (caddr x)) '(%trap error)) (and (clo? g) (leaf? (clo-code g)))))))
                       ((set-local! set-global! hint) (every ok? (cddr x)))
                       ((if) (every ok? (list-head (cdr x) 3)))
                       (else (every ok? (cdr x)))))))
            (if (ok? (code-body c)) 'yes 'no)))))
  (eq? (code-leaf c) 'yes))

;; ---- Constants -------------------------------------------------------------------------------

(define (compound? d) (or (pair? d) (vector? d) (string? d) (record? d)))
(define (know d lines) (make-known d (if (compound? d) (spec-id!) #f) #f lines #f '()))
(define (constant d) (know d #f))
(define (known-compound? v) (and (known? v) (known-id v) #t))
(define (known-scalar? v) (and (known? v) (not (known-id v))))

;; The part i of a pair (0, 1) or vector: always the same record.
(define (known-part v i)
  (let ((d (known-datum v)))
    (if (not (known-parts v)) (set-known-parts! v (make-vector (if (pair? d) 2 (vector-length d)) #f)))
    (or (vector-ref (known-parts v) i)
        (let ((part (know (if (pair? d) (if (eq? i 0) (car d) (cdr d)) (vector-ref d i)) (known-lines v))))
          (vector-set! (known-parts v) i part)
          part))))

;; The number v has been used to look something up in known data. So have those it
;; was computed from. Such numbers are positions in the interpreted program; others
;; are its data, and not worth a version for each value.
(define (index! v)
  (if (not (known-used? v))
      (begin (set-known-used?! v #t) (for-each index! (known-from v)))))
(define (renewed v)                      ; the same constant, to be watched separately
  (if (known-scalar? v) (make-known (known-datum v) #f #f #f #f (list v)) v))

;; "file:line" of a constant that was read from there, or whose first element was.
(define (known-position v)
  (let* ((lines (and v (known-lines v))) (d (and v (known-datum v)))
         (at (and lines (or (assq d (cdr lines)) (and (pair? d) (assq (car d) (cdr lines)))))))
    (and at (string-append (car lines) ":" (number->string (cdr at))))))

;; ---- Global variables ----------------------------------------------------------------------------

(define global-symbols (make-table))     ; name -> symbolic value
(define changing-globals '())            ; those whose initial value turned out to be changed

(define (global-symbol name)             ; #f: it can change, read it when needed
  (or (table-ref global-symbols name #f)
      (let* ((g (global-info name))
             (e (and (global-fixed? g) (global-value g)))
             (v (cond ((and (= (global-defs g) 0) (runtime-procedure? name)) (list 'global name))
                      ((not e) #f)
                      ((elsewhere? name) (list 'global name))
                      ((lambda-form? e) (count! e) (make-clo (prepare e #f) '() (spec-id!) name #f 0))
                      ((constant? e) (prepare e #f))
                      ((or spec-set-pairs? (memq name changing-globals) (memq (cadr e) '(%record vector))) (list 'global name))
                      (else (static-value e name)))))
        (if v (table-set! global-symbols name v))
        v)))

;; The initial value of a global variable, as for the table of the primitives of a language: if
;; it is made of pairs, constants and procedures only, and nothing had to be left for run time.
;; Vectors and records are most often there to be changed, so we do not even try. And pairs
;; are taken for constant only if the program itself has no set-car! or set-cdr!.
;; A procedure of a module compiled separately, that is too big for its interface: there, its
;; body is only its name (`interface-items' in modules.scm).
(define (elsewhere? name)
  (let ((e (global-value (global-info name)))) (and (lambda-form? e) (equal? (list-ref e 4) (list 'global name)))))

;; We cannot look into f. Say so if that is a pity: it gets data that it could be specialized for.
(define (warn-elsewhere f args)
  (if (and (pair? f) (eq? (car f) 'global) (elsewhere? (cadr f)) (any known-compound? args) (not (memq (cadr f) warned-elsewhere)))
      (begin (set! warned-elsewhere (cons (cadr f) warned-elsewhere))
             (warn #f "not specialized, for its code is in a module compiled separately (see docs/SPECIALIZE.md):" (full-name (cadr f))))))
(define warned-elsewhere '())

(define (static-value e name)            ; or (global name)
  (define nothing (list 'global name))
  (define site (make-site 'cons #f #f #f name '()))
  (define ok? #t)
  (define (copy v)
    (cond ((and (obj? v) (eq? (obj-kind v) 'pair) (pair? (contents v)))
           (make-obj 'pair (spec-id!) (map copy (contents v)) site 0 #f))
          ((or (known? v) (pair? v) (and (clo? v) (or (clo-global v) (every (lambda (x) (known? x)) (captured v))))) v)
          (else (set! ok? #f) v)))
  (table-set! global-symbols name nothing)         ; in case it refers to itself
  (count! e)
  (let ((result #f) (now (spec-id!)) (emitted spec-emitted))
    (spec-block
     (lambda ()
       (let ((ctx (make-ctx now now 0 '() #f)))
         (pe (prepare e #f) '() ctx
             (new-kont (lambda (v) (if (and (= spec-emitted emitted) (obj? v)) (set! result (copy v))) (list 'quote #f))
                       '() (return-kont ctx) ctx)))))
    (if (and result ok?) result nothing)))
(define spec-set-pairs? #f)              ; does the program itself use set-car! or set-cdr!?

;; ---- Objects --------------------------------------------------------------------------------------

(define (contents o)
  (let ((e (and (obj-changed? o) (assq o spec-state)))) (if e (cdr e) (obj-fields o))))
(define (set-contents! o x)
  (set-obj-changed?! o #t)
  (set! spec-state (cons (cons o x) spec-state)))
(define (never-changed? o) (and (site-global (obj-site o)) (not (obj-changed? o))))     ; part of a global variable, and like a constant

(define (shared? o ctx)
  (or (< (obj-id o) (ctx-shared ctx)) (< (obj-id o) spec-frozen-before) (memq o spec-frozen)
      (site-global (obj-site o))))

;; o is about to change or to escape. If somebody else may have made a copy of what we
;; know about it, that would be wrong. Then such objects must be real from the start.
(define (touch! o ctx escapes?)
  (let ((s (obj-site o)))
    (if (not (site-touched? s))
        (begin (set-site-touched?! s #t)
               (if (site-keyed? s) (spec-restart 'restart))))
    (if (or (shared? o ctx) (and escapes? (< (obj-id o) (ctx-epoch ctx))))
        (begin
          (if (site-global s) (set! changing-globals (cons (site-global s) changing-globals)))
          (set-site-real?! s #t)
          (spec-note! 'real (site-op s) (and (ctx-node ctx) (known-position (ctx-node ctx))))
          (spec-restart 'restart)))))

(define (site-at site node)
  (cond ((not node) site)
        ((assq node (site-places site)) => cdr)
        (else (let ((s (make-site (site-op site) (site-touched? site) #f #f #f '())))
                (set-site-places! site (cons (cons node s) (site-places site)))
                s))))

(define (allocate kind fields site ctx)
  (let* ((site (site-at site (ctx-node ctx))) (o (make-obj kind (spec-id!) fields site 0 #f)))
    (cond ((not (site-real? site)) o)
          (else
           (let ((v (spec-emit! kind (allocation kind (map (lambda (f) (materialize f ctx)) fields)))))
             (cond ((eq? kind 'variable) (set-contents! o v) o)
                   (else v)))))))

(define (allocation kind atoms)
  (case kind
    ((variable) (list 'prim 'cons (car atoms) ''()))
    ((pair) (cons 'prim (cons 'cons atoms)))
    ((vector) (cons 'prim (cons 'vector atoms)))
    (else (cons 'prim (cons '%record atoms)))))

(define (field o i)
  (let ((c (contents o)))
    (if (var? c) (force-test (list 'prim (if (eq? i 0) '%car '%cdr) c)) (list-ref c i))))

(define (set-field! o i v ctx)
  (let ((c (contents o)))
    (if (var? c)
        (spec-emit! 'ignored (list 'prim (if (eq? i 0) '%set-car! '%set-cdr!) c (materialize v ctx)))
        (begin (touch! o ctx #f)
               (set-contents! o (let loop ((l (contents o)) (i i))
                                  (if (eq? i 0) (cons v (cdr l)) (cons (car l) (loop (cdr l) (- i 1))))))))))

;; ---- From symbolic values to code ---------------------------------------------------------------------

;; An operand of the residual program that is v.
(define (materialize v ctx)
  (cond ((var? v) v)
        ((known? v) (list 'quote (known-datum v)))
        ((clo? v) (materialize-closure v ctx))
        ((obj? v) (materialize-object v ctx))
        ((eq? (car v) 'prim) (force-test v))
        (else v)))

(define busy-objects '())                ; being made: ((obj . (container index) ...) ...)

(define (materialize-object o ctx)
  (let ((c (contents o)))
    (if (var? c) c
        (begin
          (touch! o ctx #t)
          (let* ((entry (list o)) (outer busy-objects))
            (set! busy-objects (cons entry busy-objects))
            (let* ((late '())
                   (atoms (let loop ((l c) (i 0))
                            (if (null? l) '()
                                (let* ((f (car l)) (busy (and (obj? f) (assq f busy-objects)))
                                       (a (cond (busy (set! late (cons (cons busy i) late)) ''#f)
                                                (else (materialize f ctx)))))
                                  (cons a (loop (cdr l) (+ i 1)))))))
                   (v (spec-emit! (obj-kind o) (allocation (obj-kind o) atoms))))
              (set! busy-objects outer)
              (set-contents! o v)
              ;; Fields that refer to an object that contains this one are set when that exists.
              (let ((kind (obj-kind o)))
                (for-each (lambda (l)
                            (set-cdr! (car l) (cons (lambda (value) (field-setter kind v (cdr l) value)) (cdr (car l)))))
                          late))
              (for-each (lambda (setter) (spec-emit! 'ignored (setter v))) (cdr entry))
              v))))))
(define (field-setter kind object i value)
  (case kind
    ((vector) (list 'prim 'vector-set! object (list 'quote i) value))
    ((record) (list 'prim '%record-set! object (list 'quote i) value))
    (else (list 'prim (if (eq? i 0) '%set-car! '%set-cdr!) object value))))

;; A procedure of the residual program. Its body is a version like any other, for
;; arguments of which nothing is known.
(define (materialize-closure f ctx)
  (cond ((clo-global f) (list 'global (clo-global f)))
        ((assq f spec-cache) => cdr)
        (else
         (let* ((c (clo-code f)) (params (map copy-var (code-params c)))
                (name (or (clo-name f) (code-name c)))
                (now (spec-id!))
                (body (spec-block
                       (lambda ()
                         (set! spec-cache '())
                         (let ((ctx (make-ctx now now (+ (ctx-depth ctx) 1) (ctx-stack ctx) (ctx-node ctx))))
                           (call-version f params ctx (return-kont ctx))))))
                (v (spec-emit! (or name 'procedure)
                               (list 'lambda name params (code-rest? c) body
                                     (cons (or (closure-position f) (code-position c)) (cdr-or-false (code-source c)))))))
           (freeze! (list f))
           (set! spec-cache (cons (cons f v) spec-cache))
           v))))
(define (cdr-or-false x) (if (pair? x) (cdr x) #f))
(define (code-position c) (and (pair? (code-source c)) (car (code-source c))))

;; For a procedure of the interpreted language: where the constants it holds come from.
(define (closure-position f) (any (lambda (v) (and (known-compound? v) (known-position v))) (captured f)))

;; Others will know what these values are now: they must not change any more.
(define (freeze! values)
  (walk-start!)
  (for-each (lambda (v) (walk! v #f)) values)
  (for-each (lambda (o)
              (if (and (site-touched? (obj-site o)) (not (memq o spec-frozen)))
                  (set! spec-frozen (cons o spec-frozen))))
            walk-objects))

(define (force-test v)                   ; a test becomes a variable
  (if (and (pair? v) (eq? (car v) 'prim)) (spec-emit! 't v) v))

;; Forget what is known about v.
(define (forget v ctx)
  (let ((a (materialize v ctx)))
    (if (var? a) a (spec-emit! 'v a))))

;; ---- Looking at everything a value consists of ----------------------------------------------------------

;; `walk!' writes down all that is known about a value as a list of tokens, the same for
;; values that may be exchanged for each other. Variables get numbers in the order in
;; which they are met: these become parameters.
(define walk-serial 0)
(define walk-tokens '())
(define walk-hash 0)
(define walk-variables '())
(define walk-count 0)
(define walk-objects '())                ; the virtual ones, and assigned variables
(define walk-real '())                   ; those that have become real
(define walk-touched? #f)                ; is there one that is changed somewhere?
(define shared-token (vector 'shared))

(define (walk-start!)
  (set! walk-serial (+ walk-serial 1048576))
  (set! walk-tokens '()) (set! walk-hash 5381)
  (set! walk-variables '()) (set! walk-count 0) (set! walk-objects '()) (set! walk-real '())
  (set! walk-touched? #f))

(define (token! x)
  (set! walk-tokens (cons x walk-tokens))
  (set! walk-hash (wrap+ (wrap* walk-hash 33)
                         (cond ((fixnum? x) x) ((symbol? x) (symbol-hash x)) ((char? x) (char->integer x)) (else 7)))))
(define (walk-mark!) (set! walk-count (+ walk-count 1)) (+ walk-serial walk-count))

(define (walk-variable! v)
  (let ((m (var-value v)))
    (token! 1)
    (if (and (fixnum? m) (> m walk-serial))
        (token! (- m walk-serial))
        (let ((m (walk-mark!)))
          (set-var-value! v m)
          (token! (- m walk-serial))
          (set! walk-variables (cons v walk-variables))))))

;; ctx: to tell objects that others know as well; #f: all of them do
(define (walk! v ctx)
  (cond ((var? v) (walk-variable! v))
        ((known? v)
         (if (known-id v) (begin (token! 3) (token! (known-id v)))
             (begin (token! 2) (token! (known-datum v)))))
        ((clo? v)
         (cond ((clo-global v) (token! 4) (token! (clo-global v)))
               ((> (clo-mark v) walk-serial) (token! 5) (token! (- (clo-mark v) walk-serial)))
               (else
                (set-clo-mark! v (walk-mark!))
                (token! 6) (token! (code-id (clo-code v)))
                (for-each (lambda (x) (walk! (value-of x (clo-env v)) ctx)) (code-frees (clo-code v))))))
        ((and (obj? v) (never-changed? v)) (token! 3) (token! (obj-id v)))
        ((obj? v)
         (let ((c (contents v)))
           (cond ((and (var? c) (not (eq? (obj-kind v) 'variable))) (set! walk-real (cons v walk-real)) (walk-variable! c))
                 ((> (obj-mark v) walk-serial) (token! 5) (token! (- (obj-mark v) walk-serial)))
                 (else
                  (set-obj-mark! v (walk-mark!))
                  (set! walk-objects (cons v walk-objects))
                  (set-site-keyed?! (obj-site v) #t)
                  (token! 7) (token! (obj-kind v))
                  (cond ((var? c) (walk-variable! c))
                        (else
                         (if (site-touched? (obj-site v))
                             (begin (set! walk-touched? #t)
                                    (if (and ctx (shared? v ctx)) (token! shared-token))))
                         (token! (length c))
                         (for-each (lambda (f) (walk! f ctx)) c)))))))
        (else (token! 4) (token! (cadr v)))))

(define (same-tokens? a b)
  (cond ((null? a) (null? b)) ((null? b) #f)
        ((eqv? (car a) (car b)) (same-tokens? (cdr a) (cdr b)))
        (else #f)))

(define (value-of x env)
  (let ((e (assq x env)))
    (if e (cdr e) (error "specialized: a variable without value:" (var-name x)))))

;; ---- Continuations ---------------------------------------------------------------------------------------

;; roots: the environments and values that fn uses, so that we can tell which objects
;; are still of interest.
(define (new-kont fn roots next ctx)
  (make-kont fn roots next ctx spec-home var-counter spec-state (spec-id!) spec-frozen #f #f '() '()))
(define (return-kont ctx) (make-kont #f '() #f ctx spec-home 0 '() 0 '() #f #f '() '()))
(define (return? k) (not (kont-fn k)))

;; The code to do with v what k says.
(define (continue k v)
  (for-each (lambda (v) (if (not (version-cost v)) (set-version-cost! v (- spec-emitted (version-emitted v)))))
            (kont-watched k))
  (set-kont-watched! k '())
  (cond ((return? k) (materialize v (kont-ctx k)))
        ((kont-tiny? k) ((kont-fn k) v))
        ((kont-shared? k) (join k (force-test v)))
        (else ((kont-fn k) (force-test v)))))

;; From now on, k can be reached in several ways: its code becomes a label (or a few, if
;; what is known differs). Those reached only once are put back in place by `assemble'.
(define (share! k)
  (if (not (or (return? k) (kont-shared? k)))
      (begin (set-kont-shared?! k #t) (share! (kont-next k)))))

(define (join k v)
  (define (find-or-make v last?)
    (walk-start!)
    (walk! v (kont-ctx k))
    (let* ((ours (objects-of k)) (_ (walk-changes! k))
           (tokens walk-tokens) (hash walk-hash) (vars walk-variables)
           (old (find-version (kont-versions k) hash tokens ours)))
      (cond (old (cons 'goto (cons old vars)))
            ((and (not last?) (>= (length (kont-versions k)) spec-join-limit))
             (find-or-make (generalize v k) #t))
            (else
             (let ((new (new-version 'join k tokens hash ours vars #f (list v) (kont-ctx k) #f #f)))
               (set-kont-versions! k (cons new (kont-versions k)))
               (set-version-body! new
                 (spec-block (lambda ()
                               (set! spec-cache '()) (set! spec-home new)
                               ((kont-fn k) (car (own-variables! new (list (renewed v)) k))))))
               (cons 'goto (cons new vars)))))))
  (find-or-make v #f))

;; Which of the objects just walked may k know by name? Another object that looks the same
;; needs another version: k would take the one for the other.
(define (objects-of k) (map obj-id (filter (lambda (o) (< (obj-id o) (kont-id k))) walk-objects)))

;; Inside of version v, its parameters can have other values than the variables that were
;; passed for them the first time. But k may mean just those: then the parameter must be another
;; variable. Returns the values with such variables replaced.
(define (own-variables! v values k)
  (let ((new (map (lambda (x) (if (<= (var-id x) (kont-born k)) (cons x (copy-var x)) #f)) (version-params v))))
    (if (not (any (lambda (p) p) new)) values
        (let ((renamed (filter (lambda (p) p) new)) (done '()))
          (define (replace x)
            (cond ((var? x) (let ((p (assq x renamed))) (if p (cdr p) x)))
                  ((clo? x)
                   (cond ((or (clo-global x) (null? (code-frees (clo-code x)))) x)
                         ((assq x done) => cdr)
                         (else
                          (let ((f (make-clo (clo-code x) '() (clo-id x) #f (clo-name x) 0)))
                            (set! done (cons (cons x f) done))
                            (set-clo-env! f (map (lambda (y) (cons y (replace (value-of y (clo-env x))))) (code-frees (clo-code x))))
                            f))))
                  ;; An object that exists at run time is what its variable says: x itself stays
                  ;; as it is, for k may know it by name, and get another one here.
                  ((and (obj? x) (var? (contents x)) (not (eq? (obj-kind x) 'variable))) (replace (contents x)))
                  ((obj? x) (replace-contents! x) x)
                  (else x)))
          (define (replace-contents! x)
            (if (not (or (never-changed? x) (assq x done)))
                (begin
                  (set! done (cons (cons x x) done))
                  (let* ((c (contents x)) (d (if (var? c) (replace c) (map replace c))))
                    (if (not (if (var? c) (eq? c d) (every (lambda (x) x) (map eq? c d))))
                        (set-contents! x d))))))
          (set-version-params! v (map (lambda (x p) (if p (cdr p) x)) (version-params v) new))
          (let ((values (map replace values)))
            ;; Objects that have changed are parameters as well, even if no value contains them.
            (for-each replace-contents! (changed-objects k))
            values)))))

;; Too many different numbers and symbols arrive here: do not look at them.
(define (generalize v k)
  (for-each (lambda (o)
              (let ((c (contents o)))
                (if (pair? c)
                    (set-contents! o (map (lambda (f) (if (known-scalar? f) (forget f (kont-ctx k)) f)) c)))))
            (changed-objects k))
  (if (known-scalar? v) (forget v (kont-ctx k)) v))

;; Objects that k may use and that have changed since it was made.
(define (changed-objects k)
  (let ((changed (let loop ((l spec-state) (found '()))
                   (cond ((or (null? l) (eq? l (kont-state k))) found)
                         ((and (< (obj-id (caar l)) (kont-id k)) (not (memq (caar l) found)))
                          (loop (cdr l) (cons (caar l) found)))
                         (else (loop (cdr l) found))))))
    (if (null? changed) '()
        (let ((tokens walk-tokens) (hash walk-hash) (vars walk-variables) (count walk-count)
              (objects walk-objects) (real walk-real) (serial walk-serial))
          (set! walk-serial (+ walk-serial 524288))        ; marks of the outer walk stay valid
          (let loop ((k k))
            (if (not (return? k))
                (begin (for-each walk-root! (kont-roots k)) (loop (kont-next k)))))
          (let ((live (filter (lambda (o) (or (memq o walk-objects) (memq o walk-real))) changed)))
            (set! walk-tokens tokens) (set! walk-hash hash) (set! walk-variables vars) (set! walk-count count)
            (set! walk-objects objects) (set! walk-real real) (set! walk-serial (+ walk-serial 524288))
            live)))))
(define (walk-root! r)                   ; an environment, or a list of values
  (for-each (lambda (x) (walk! (if (pair? x) (if (eq? (car x) 'global) x (cdr x)) x) #f)) r))

(define (walk-changes! k)
  (let ((live (changed-objects k)) (vars walk-variables))
    ;; That used up the marks: number the variables again.
    (set! walk-count (length vars))
    (let loop ((l vars) (n (length vars)))
      (if (pair? l) (begin (set-var-value! (car l) (+ walk-serial n)) (loop (cdr l) (- n 1)))))
    (for-each (lambda (o) (token! (obj-id o)) (walk! o (kont-ctx k))) live)
    (for-each (lambda (o) (if (and (< (obj-id o) (kont-id k)) (not (memq o (kont-frozen k))))
                              (begin (token! 'frozen) (token! (obj-id o)))))
              spec-frozen)))

;; ---- Expressions ----------------------------------------------------------------------------------------------

(define (pe x env ctx k)
  (set! spec-steps (+ spec-steps 1))
  (cond ((> spec-steps spec-step-limit) (spec-give-up "too much work" (ctx-stack ctx) ctx))
        ((> (- spec-emitted spec-emitted-before) spec-size-limit) (spec-give-up "too much code" (ctx-stack ctx) ctx)))
  (if (spec-simple? x)
      (continue k (pe-simple x env ctx))
      (case (car x)
        ((if) (pe-if x env ctx k))
        ((let)
         (let ((v (cadr x)) (e (caddr x)) (body (cadddr x)))
           (pe-then e env ctx k '()
                    (lambda (value) (pe body (bind v (renamed value v) env ctx) ctx k)))))
        ((begin) (pe-then (cadr x) env ctx k '() (lambda (value) (pe (caddr x) env ctx k))))
        ((call) (pe-list (cddr x) env ctx k (lambda (l) (pe-call (car l) (cdr l) (cadr x) ctx k))))
        ((prim) (pe-list (cdddr x) env ctx k (lambda (l) (continue k (operate (cadr x) (caddr x) l ctx)))))
        ((letrec) (pe (caddr x) (bind-procedures (cadr x) env ctx) ctx k))
        ((set-local!)
         (pe-then (caddr x) env ctx k '()
                  (lambda (value) (set-field! (value-of (cadr x) env) 0 value ctx) (continue k (constant (void))))))
        ((set-global!)
         (pe-then (caddr x) env ctx k '()
                  (lambda (value)
                    (spec-emit! 'ignored (list 'set-global! (cadr x) (materialize value ctx)))
                    (continue k (constant (void))))))
        (else (pe-list (cddr x) env ctx k (lambda (l) (continue k (hint (cadr x) l ctx))))))))

;; (rest value) makes the code that comes after x; used: other values it needs
(define (pe-then x env ctx k used rest)
  (if (spec-simple? x)
      (rest (force-test (pe-simple x env ctx)))
      (pe x env ctx (new-kont rest (if (null? used) (list env) (list env used)) k ctx))))

(define (pe-list l env ctx k rest)
  (let loop ((l l) (values '()))
    (if (null? l) (rest (reverse values))
        (pe-then (car l) env ctx k values (lambda (v) (loop (cdr l) (cons v values)))))))

(define (pe-simple x env ctx)
  (cond ((var? x)
         (let ((v (value-of x env)))
           (if (and (obj? v) (eq? (obj-kind v) 'variable)) (field v 0) v)))
        ((known? x) x)
        ((code? x) (make-closure* x env ctx))
        ((eq? (car x) 'global) (or (global-symbol (cadr x)) (spec-emit! (cadr x) x)))
        (else (operate (cadr x) (caddr x)
                       (let loop ((l (cdddr x)))
                         (if (null? l) '() (let ((v (force-test (pe-simple (car l) env ctx)))) (cons v (loop (cdr l))))))
                       ctx))))

(define (bind v value env ctx)
  (cons (cons v (if (var-info v) (allocate 'variable (list value) (var-info v) ctx) value)) env))

;; Give a variable without a telling name that of the one it is bound to.
(define (renamed value v)
  (if (and (var? value) (memq (var-name value) '(t v))) (set-var-name! value (var-name v)))
  value)

(define (make-closure* c env ctx)
  (make-clo c
            (fold-left (lambda (env x)
                         (if (memq x (code-frees c)) (cons (cons x (forget (value-of x env) ctx)) env) env))
                       env (code-forget c))
            (spec-id!) #f #f 0))

(define (bind-procedures bindings env ctx)
  (let* ((clos (map (lambda (b) (make-closure* (cdr b) env ctx)) bindings))
         (new (fold-left (lambda (env b) (cons b env)) env
                         (map (lambda (b f) (if (var-info (car b)) (bind-pair (car b) (constant #f) ctx) (cons (car b) f))) bindings clos))))
    (for-each (lambda (f) (set-clo-env! f (if (null? (code-forget (clo-code f))) new
                                              (append (list-head (clo-env f) (- (length (clo-env f)) (length env))) new))))
              clos)
    ;; An assigned variable may have to be real, and so its value: only now is that complete.
    (for-each (lambda (b f) (if (var-info (car b)) (set-field! (value-of (car b) new) 0 f ctx))) bindings clos)
    new))
(define (bind-pair v value ctx) (car (bind v value '() ctx)))

(define (pe-if x env ctx k)
  (define test (cadr x))
  (define name (list-ref x 4))           ; a variable that holds the value of the test, or #f
  ;; yes and no make the code of a branch, given its context and the value of the test
  (define (decide test yes no)
    (cond ((known? test) (if (known-datum test) (yes ctx test) (no ctx test)))
          ((or (obj? test) (clo? test)) (yes ctx test))
          (else
           (share! k)
           (set! spec-emitted (+ spec-emitted 1))
           (let* ((inner (deeper ctx))
                  (a (spec-block (lambda () (yes inner (if (and (pair? test) (eq? (car test) 'prim)) (constant #t) test)))))
                  (b (spec-block (lambda () (no inner (constant #f))))))
             (list 'if test a b)))))
  (define (branch x)
    (lambda (ctx value) (pe x (if name (bind name (renamed value name) env ctx) env) ctx k)))
  (let ((yes (branch (caddr x))) (no (branch (cadddr x))))
    (if (spec-simple? test)
        (decide (pe-simple test env ctx) yes no)
        ;; If the test has branches itself, each may lead to both of ours: labels.
        (let ((both (new-kont #t (list env) k ctx)) (branch-ctx ctx))
          (define (label branch)
            (let ((label (new-kont (lambda (value) (branch branch-ctx value)) (list env) k ctx)))
              (lambda (ctx value)
                (if (kont-shared? both) (set-kont-shared?! label #t))
                (set! branch-ctx ctx)
                (continue label (if name value (constant #t))))))
          (let ((yes (label yes)) (no (label no)))
            (set-kont-tiny?! both #t)
            (set-kont-fn! both (lambda (test) (decide test yes no)))
            (pe test env ctx both))))))

(define (deeper ctx)
  (make-ctx (ctx-shared ctx) (ctx-epoch ctx) (+ (ctx-depth ctx) 1) (ctx-stack ctx) (ctx-node ctx)))

;; What the author of an interpreter wants us to know.
(define (hint kind l ctx)
  (case kind
    ((unknown) (forget (car l) ctx))
    ((known)
     (if (or (var? (car l)) (pair? (car l)))
         (spec-mistake ctx "as-known: this value is not known"))
     (if (known? (car l)) (index! (car l)))
     (car l))
    ((named)
     (let* ((name (and (known? (car l)) (known-datum (car l)))) (v (cadr l))
            (name (cond ((symbol? name) name) ((string? name) (string->symbol name)) (else #f))))
       (cond ((not name) v)
             ((clo? v) (make-clo (clo-code v) (clo-env v) (clo-id v) (clo-global v) name 0))
             ((var? v) (set-var-name! v name) v)
             (else v))))
    (else (error "specialized: unknown hint" kind))))

;; ---- Operations -----------------------------------------------------------------------------------------------

(define (operate op site args ctx)
  (define (residual)
    (let ((e (cons 'prim (cons op (map (lambda (a) (materialize a ctx)) args)))))
      (cond ((op-flag? op 'test) e)
            ((eq? (primitive-result (primitive op)) 'none) (spec-emit! 'ignored e) (constant (void)))
            (else (spec-emit! 't e)))))
  (define (truth x) (constant (if x #t #f)))
  (define a (if (pair? args) (car args) #f))
  (define b (if (and (pair? args) (pair? (cdr args))) (cadr args) #f))
  (define (virtual? kind) (and (obj? a) (eq? (obj-kind a) kind) (not (var? (contents a)))))
  (define (index i n)                    ; i as an index below n, if it is one
    (and (known? i) (fixnum? (known-datum i)) (<= 0 (known-datum i)) (< (known-datum i) n)
         (begin (index! i) (known-datum i))))
  (define (is-a? kind test)
    (cond ((known? a) (truth (test (known-datum a))))
          ((clo? a) (truth (eq? kind 'procedure)))
          ((and (obj? a) (not (var? (contents a)))) (truth (eq? (obj-kind a) kind)))
          (else (residual))))
  (case op
    ((cons) (allocate 'pair args site ctx))
    ((vector) (if (<= (length args) 256) (allocate 'vector args site ctx) (residual)))
    ((%record) (allocate 'record args site ctx))
    ((void) (constant (void)))
    ;; Notes of the evaluator for debuggers. They need its environments, which shall disappear.
    ((%blame! %note-caller!) (constant (void)))
    ((eof-object) (constant (eof-object)))
    ((car cdr)
     (let ((i (if (eq? op 'car) 0 1)))
       (cond ((virtual? 'pair) (list-ref (contents a) i))
             ((and (known? a) (pair? (known-datum a))) (known-part a i))
             (else (residual)))))
    ((set-car! set-cdr!)
     (cond ((virtual? 'pair) (set-field! a (if (eq? op 'set-car!) 0 1) b ctx) (constant (void)))
           (else (check-constant a op ctx) (residual))))
    ((vector-length)
     (cond ((virtual? 'vector) (constant (length (contents a))))
           ((and (known? a) (vector? (known-datum a))) (constant (vector-length (known-datum a))))
           (else (residual))))
    ((vector-ref)
     (cond ((and (virtual? 'vector) (index b (length (contents a)))) => (lambda (i) (list-ref (contents a) i)))
           ((and (known? a) (vector? (known-datum a)) (index b (vector-length (known-datum a))))
            => (lambda (i) (known-part a i)))
           (else (residual))))
    ((vector-set!)
     (cond ((and (virtual? 'vector) (index b (length (contents a))))
            => (lambda (i) (set-field! a i (caddr args) ctx) (constant (void))))
           (else (check-constant a op ctx) (residual))))
    ((byte-set!) (check-constant a op ctx) (residual))
    ((%record-ref)
     (cond ((virtual? 'record) (list-ref (contents a) (known-datum b)))
           ((known? a) (constant (%record-ref (known-datum a) (known-datum b))))
           (else (residual))))
    ((%record-set!)
     (cond ((virtual? 'record) (set-field! a (known-datum b) (caddr args) ctx) (constant (void)))
           (else (residual))))
    ((%record?)
     (cond ((virtual? 'record)
            (let ((type (car (contents a))))
              (if (and (pair? type) (pair? b)) (truth (eq? (cadr type) (cadr b))) (residual))))
           ((or (and (obj? a) (not (var? (contents a)))) (clo? a) (and (known? a) (not (record? (known-datum a))))) (truth #f))
           (else (residual))))
    ((pair?) (is-a? 'pair pair?))
    ((vector?) (is-a? 'vector vector?))
    ((record?) (is-a? 'record record?))
    ((procedure?) (is-a? 'procedure procedure?))
    ((null?) (is-a? 'null null?))
    ((symbol?) (is-a? 'symbol symbol?))
    ((string?) (is-a? 'string string?))
    ((fixnum?) (is-a? 'fixnum fixnum?))
    ((flonum?) (is-a? 'flonum flonum?))
    ((char?) (is-a? 'char char?))
    ((eq?)
     (let ((x (identity-of a)) (y (identity-of b)))
       (cond ((eq? x y) (truth #t))
             ((and (known? x) (known? y)) (truth (eq? (known-datum x) (known-datum y))))
             ((and (var? x) (or (var? y) (known? y) (clo? y) (pair? y))) (residual))
             ((and (var? y) (or (known? x) (clo? x) (pair? x))) (residual))
             ((and (pair? x) (pair? y)) (if (eq? (cadr x) (cadr y)) (truth #t) (residual)))
             ((or (pair? x) (pair? y)) (residual))
             (else (truth #f)))))        ; an object that nobody else has seen, or a procedure
    (else
     (or (and (pair? args) (every known? args) (op-foldable? op)
              (compute op args))
         (residual)))))

(define (identity-of v)
  (cond ((and (obj? v) (var? (contents v))) (contents v))
        ((and (clo? v) (clo-global v)) (list 'global (clo-global v)))
        (else v)))

;; Say where: in which procedure of the interpreter, and of the interpreted program.
(define (spec-mistake ctx message . irritants)
  (let* ((v (and ctx (find (lambda (v) (code-position (clo-code (version-clo v)))) (ctx-stack ctx))))
         (code (and v (clo-code (version-clo v)))) (node (and ctx (ctx-node ctx) (known-position (ctx-node ctx)))))
    (apply error (string-append "specialized: in "
                                (cond (code (string-append (symbol->string (or (code-name code) 'lambda)) " (" (code-position code) ")"))
                                      (spec-subject (symbol->string spec-subject))
                                      (else "the main program"))
                                (if node (string-append ", at " node) "") ": " message)
           irritants)))

(define (check-constant a op ctx)
  (if (known-compound? a)
      (spec-mistake ctx (string-append "this changes a constant with " (symbol->string op) ":") (known-datum a))))

;; What define-primitive made is about memory at run time, and not here to be called.
(define (op-foldable? op)
  (and (or (op-flag? op 'pure) (op-flag? op 'fails))
       (not (find-low-procedure op))
       (not (memq op '(symbol-value symbol-bound? %dynamic %dynamic-binding %thread string-hash)))))

(define (apply-operation op data)
  (case op                               ; the procedures of these names begin with 0 or 1
    ((+) (+ (car data) (cadr data)))
    ((*) (* (car data) (cadr data)))
    ((%negate) (- (cadr data)))
    (else (apply (symbol-value op) data))))

(define known-names (make-table))
;; The value of an operation on constants; #f if it fails: then it shall do so at run time.
(define (compute op args)
  (let* ((data (map known-datum args))
         (folded (or (fold-constants op data)
                     (try (lambda () (list 'quote (apply-operation op data)))
                          (lambda (c) #f)))))
    (cond ((not folded) #f)
          ((eq? op 'symbol-name)
           (or (table-ref known-names (car data) #f)
               (let ((v (constant (cadr folded)))) (table-set! known-names (car data) v) v)))
          (else
           (if (eq? op 'byte-ref) (index! (cadr args)))
           (let ((v (constant (cadr folded))))
             ;; If v is small enough for an index, so are the args. (Not so after a remainder.)
             (if (memq op '(+ - * quotient shift-left shift-right)) (set-known-from! v args))
             v)))))

;; ---- Calls --------------------------------------------------------------------------------------------------------

;; rest-site: for the list of the arguments that a rest parameter gets
(define (pe-call f args rest-site ctx k)
  (cond ((and spec-partial? (clo? f) (eq? (clo-global f) 'specialize) (partial args)) => (lambda (v) (continue k v)))
        ((clo? f)
         (let ((c (clo-code f)))
           (cond ((not (if (code-rest? c) (>= (length args) (- (length (code-params c)) 1)) (= (length args) (length (code-params c)))))
                  (residual-call f args ctx k))
                 ((not (worth-running? f args)) (residual-call f args ctx k))
                 (else
                  (let ((args (if (code-rest? c) (gather c args rest-site ctx) args)))
                    (if (leaf? c) (pe (code-body c) (bind-parameters f args ctx) ctx k)
                        (call-version f args ctx k)))))))
        ((equal? f '(global apply))
         (let ((l (and (= (length args) 2) (known-list (cadr args)))))
           (if l (pe-call (car args) (cdr l) rest-site ctx k) (residual-call f args ctx k))))
        ((and (equal? f '(global string->symbol)) (= (length args) 1) (known? (car args)) (string? (known-datum (car args))))
         (continue k (constant (string->symbol (known-datum (car args))))))
        ((and (equal? f '(global string=?)) (= (length args) 2) (every (lambda (a) (and (known? a) (string? (known-datum a)))) args))
         (continue k (constant (string=? (known-datum (car args)) (known-datum (cadr args))))))
        ((and (equal? f '(global make-vector)) (= (length args) 2) (known? (car args))
              (fixnum? (known-datum (car args))) (<= 0 (known-datum (car args)) 256))
         (continue k (allocate 'vector (map (lambda (i) (cadr args)) (iota (known-datum (car args)))) rest-site ctx)))
        (else (warn-elsewhere f args) (residual-call f args ctx k))))

;; The value of (specialize f a ...), as a procedure with the remaining parameters of f; or #f if
;; their number is not known.
(define (partial args)
  (let* ((f (car args)) (n (length (cdr args)))
         (e (cond ((clo? f) (let ((c (clo-code f))) (list 'lambda (or (clo-name f) (code-name c)) (code-params c) (code-rest? c) #f (code-source c))))
                  ((and (pair? f) (eq? (car f) 'global) (elsewhere? (cadr f))) (global-value (global-info (cadr f))))
                  (else #f))))
    (warn-elsewhere f (cdr args))
    (match e
      (('lambda name params rest? body source)
       (if (or rest? (> n (length params))) #f
           (let ((vars (map (lambda (x) (new-var 'known)) args)) (params (map copy-var (list-tail params n))))
             (make-clo (prepare (list 'lambda name params #f (cons 'call (append vars params)) source) #f)
                       (map cons vars args) (spec-id!) #f name 0))))
      (_ #f))))

(define (gather c args site ctx)
  (let ((n (- (length (code-params c)) 1)))
    (append (list-head args n)
            (list (fold-right (lambda (a l) (allocate 'pair (list a l) site ctx)) (constant '()) (list-tail args n))))))

(define (bind-parameters f args ctx)
  (let loop ((params (code-params (clo-code f))) (args args) (env (clo-env f)))
    (if (null? params) env
        (loop (cdr params) (cdr args) (bind (car params) (renamed (car args) (car params)) env ctx)))))

;; (#t element ...) if v is a list whose length is known, or #f.
(define (known-list v)
  (let loop ((v v) (l '()))
    (cond ((and (known? v) (null? (known-datum v))) (cons #t (reverse l)))
          ((and (known? v) (pair? (known-datum v))) (loop (known-part v 1) (cons (known-part v 0) l)))
          ((and (obj? v) (eq? (obj-kind v) 'pair) (pair? (contents v)))
           (loop (cadr (contents v)) (cons (car (contents v)) l)))
          (else #f))))

;; Shall we look into this procedure? Not if nothing is known, for then nothing can be
;; gained. And of the library only what deals with lists and the like: nobody wants a
;; version of `display' for each string.
(define (worth-running? f args)
  (let ((c (clo-code f)))
    (define (promising? a) (or (obj? a) (clo? a) (and (known-compound? a) (not (string? (known-datum a))))))
    (cond ((not (clo-global f)) #t)
          ((leaf? c) (or (not (eq? (code-library c) 'closed)) (any promising? args)))
          ((eq? (code-library c) 'closed) #f)
          ((code-library c) (or (any promising? args) (every known? args)))
          (else (or (null? args) (not (every var? args)))))))

(define (residual-call f args ctx k)
  (let* ((op (materialize f ctx)) (atoms (map (lambda (a) (materialize a ctx)) args)) (e (cons 'call (cons op atoms))))
    (if spec-callcc? (set! spec-frozen-before (spec-id!)))
    (if (or (return? k) (equal? op '(global %trap)) (equal? op '(global %exit))) e
        (continue k (spec-emit! 'v e)))))

;; ---- Versions -------------------------------------------------------------------------------------------------------

(define (new-version name k tokens hash extra params f args ctx point escape)
  (let ((v (make-version (spec-id!) name k tokens hash extra params #f f args spec-state (ctx-depth ctx)
                         spec-emitted #f (and k (kont-home k)) (ctx-node ctx) point #f escape #f 0 0 0 #f)))
    (set! spec-versions (cons v spec-versions))
    v))

(define (forget-version! v)              ; the latest one
  (set-version-dead?! v #t)
  (let ((p (version-point v)))
    (if p (let ((g (versions-like p (version-hash v) (version-tokens v))))
            (if (memq v (cdr g))
                (begin (set-cdr! g (cdr (memq v (cdr g)))) (set-point-live! p (- (point-live p) 1))))))))

(define (find-version l hash tokens extra)
  (find (lambda (v) (and (= (version-hash v) hash) (not (version-dead? v)) (same-tokens? (version-tokens v) tokens)
                         (equal? (version-extra v) extra)))
        l))

;; The point of the interpreted program that f and its arguments stand for.
(define (find-point f args ctx)
  (let* ((c (clo-code f))
         (ids (append (compound-ids args) (compound-ids (captured f))))
         (ids (if (and (null? ids) (ctx-node ctx)) (list (known-id (ctx-node ctx))) ids)))
    (or (table-ref (code-points c) ids #f)
        (let ((p (make-point '() '() 0 (make-table))))
          (table-set! (code-points c) ids p)
          p))))
(define (compound-ids l) (map known-id (filter known-compound? l)))

(define (call-version f args ctx k)
  (let ((state spec-state) (frozen spec-frozen) (before spec-frozen-before)
        (pending spec-pending) (cache spec-cache) (home spec-home) (busy busy-objects))
    (let again ()
      (let* ((first (+ spec-ids 1))
             (code (call/cc (lambda (escape) (attempt-call f args ctx k escape)))))
        (if (eq? code 'again)
            (begin
              ;; Something was decided that makes all we did since then worthless.
              (let loop ()
                (if (and (pair? spec-versions) (>= (version-id (car spec-versions)) first))
                    (begin (forget-version! (car spec-versions))
                           (set! spec-versions (cdr spec-versions))
                           (loop))))
              (set! spec-state state) (set! spec-frozen frozen) (set! spec-frozen-before before)
              (set! spec-pending pending) (set! spec-cache cache) (set! spec-home home) (set! busy-objects busy)
              (again))
            code)))))

(define (placed? v) (and (known-compound? v) (pair? (known-datum v)) (known-lines v)))     ; is it a piece of a program?
(define (captured f) (map (lambda (x) (value-of x (clo-env f))) (code-frees (clo-code f))))

(define (attempt-call f args ctx k escape)
  (let* ((point (find-point f args ctx))
         (widened (widen-all (cons f args) (reverse (point-widen point)) ctx))
         (f (car widened)) (args (cdr widened))
         (node (or (find placed? args) (find placed? (captured f)) (ctx-node ctx)))
         (name (or (clo-name f) (code-name (clo-code f)) 'lambda)))
    (define (walk-call! ctx)
      (walk-start!)
      (walk! f ctx)
      (for-each (lambda (a) (walk! a ctx)) args))
    (define (run! v ctx k group)
      (set-cdr! group (cons v (cdr group)))
      (set-point-live! point (+ (point-live point) 1))
      (let ((args (map renewed args))
            (ctx (make-ctx (ctx-shared ctx) (version-id v) (ctx-depth ctx) (cons v (ctx-stack ctx)) node)))
        (set-version-args! v args)
        (set-version-body! v
          (spec-block (lambda ()
                        (set! spec-cache '()) (set! spec-home v)
                        (let ((own (if k (own-variables! v (cons f args) k) (cons f args))))
                          (pe (code-body (clo-code f)) (bind-parameters (car own) (cdr own) ctx) ctx (or k (return-kont ctx))))))))
      (if (not (version-cost v)) (set-version-cost! v (- spec-emitted (version-emitted v)))))
    (walk-call! #f)
    (let* ((tokens walk-tokens) (hash walk-hash) (vars walk-variables) (touched? walk-touched?)
           (group (versions-like point hash tokens)) (same (cdr group)))
      ;; A version that returns its result, for whoever calls it.
      (define (procedure extra ctx)
        (or (find (lambda (v) (and (not (version-kont v)) (equal-extra? (version-extra v) extra))) same)
            (begin
              (let ((v (new-version name #f tokens hash extra vars f args ctx point escape)))
                (check-progress v ctx)
                (run! v ctx #f group)
                v))))
      ;; ... and for which all objects it gets are shared with others
      (define (independent-procedure)
        (let ((now (spec-id!)))
          (procedure '(() 0 ()) (make-ctx now now (ctx-depth ctx) (ctx-stack ctx) node))))
      (define (call-procedure)
        (let ((v (independent-procedure)))
          (freeze! (cons f args))
          (if spec-callcc? (set! spec-frozen-before (spec-id!)))
          (continue k (spec-emit! 'v (cons 'goto (cons v vars))))))
      (define procedure? (memq group (point-procs point)))
      (cond
       ((and procedure? (return? k)) (cons 'goto (cons (independent-procedure) vars)))
       (procedure? (call-procedure))
       ;; The same call is waiting for this one: real recursion.
       ((and (not (return? k))
             (find (lambda (v) (and (memq v (ctx-stack ctx)) (not (eq? (version-kont v) k)))) same))
        => (lambda (v)
             (set-point-procs! point (cons group (point-procs point)))
             ((version-escape v) 'again)))
       ((return? k)
        (let ((extra (if touched? (begin (walk-call! ctx) (list '() walk-hash walk-tokens)) '(() 0 ()))))
          (cons 'goto (cons (procedure extra ctx) vars))))
       ;; It is too big for another copy.
       ((any (lambda (v) (if (version-cost v) (> (version-cost v) spec-inline-limit) (not (version-kont v)))) same)
        (call-procedure))
       (else
        ;; A version that goes on with k itself. k may know some of the objects by name.
        (walk-call! ctx)
        (let* ((ours (objects-of k))
               (extra (cons ours (begin (walk-changes! k) (list walk-hash walk-tokens))))
               (vars walk-variables)
               (old (find (lambda (v) (and (eq? (version-kont v) k) (equal-extra? (version-extra v) extra))) same)))
          (if old (cons 'goto (cons old vars))
              (begin
                (let ((v (new-version name k tokens hash extra vars f args ctx point escape)))
                  (check-progress v ctx)
                  (set-kont-watched! k (cons v (kont-watched k)))
                  (run! v ctx k group)
                  (cons 'goto (cons v vars))))))))))) 

(define (equal-extra? a b)
  (and (equal? (car a) (car b)) (= (cadr a) (cadr b)) (same-tokens? (caddr a) (caddr b))))

;; ---- Will this end? ----------------------------------------------------------------------------------------------------

;; Before making another version at a point, compare with the one being made there, if
;; any: what differs is what changes in a loop. It can be something that has as many values
;; as the interpreted program has parts, or something that will never stop changing. The
;; latter must be forgotten: `widen' holds the places, as paths into the arguments.
(define (check-progress v ctx)
  (define point (version-point v))
  (define f (version-clo v))
  (define args (version-args v))
  (define (compare u) (differences u f args))
  (define (outermost u) (if (version-previous u) (outermost (version-previous u)) u))
  (define (widen! previous paths)
    (let ((new (delete-duplicates
                (filter (lambda (p) (not (member p (point-widen point)))) (map (lambda (p) (shorten p point)) paths)))))
      (if (pair? new)
          (begin
            (spec-note! 'forget (version-name v) (map path-name new)
                        (and (ctx-node ctx) (known-position (ctx-node ctx))))
            (set-point-widen! point (append new (point-widen point)))
            ((version-escape (outermost previous)) 'again)))))
  (define (path-name p)
    (cond ((find var? (reverse p)) => var-name)
          ((> (car p) 0) (var-name (list-ref (code-params (clo-code f)) (- (car p) 1))))
          (else 'procedure)))
  (set! spec-version-count (+ spec-version-count 1))
  (let ((previous (if (= (point-live point) 0) #f (find (lambda (u) (eq? (version-point u) point)) (ctx-stack ctx)))))
    (set-version-previous! v previous)
    (if previous (set-version-nesting! v (+ (version-nesting previous) 1)))
    (if (> spec-version-count spec-versions-limit) (spec-give-up "too many versions" (cons v (ctx-stack ctx)) ctx))
    (if previous
        (let ((d (compare previous)))
          (define (differs? kinds) (any (lambda (d) (memq (car d) kinds)) d))
          (define (widen-kinds! kinds) (widen! previous (map cdr (filter (lambda (d) (memq (car d) kinds)) d))))
          (set-version-rounds! v (+ (version-rounds previous) (if (differs? '(number)) 1 0)))
          (set-version-variety! v (+ (version-variety previous)
                                     (if (and (differs? '(number symbol shape code lost found))
                                              (> (version-emitted v) (version-emitted previous)))
                                         1 0)))
          (let ((many? (> (version-variety v) spec-variety-limit))
                (undecided? (> (ctx-depth ctx) (version-depth previous))))       ; is there a test between the two?
            (if (or many? undecided? (> (version-rounds v) spec-round-limit) (> (point-live point) spec-crowd-limit)
                    (> (- (version-id v) (version-id previous)) spec-round-size))
                (widen-kinds! '(number)))
            ;; Going down a known list, one finds known and unknown things. That is no loop.
            (if (or many? (not (differs? '(shape symbol code index)))) (widen-kinds! '(lost found)))
            (if (or many? (> (version-nesting v) spec-version-limit)) (widen-kinds! '(shape symbol code))))))))

;; Paths can get longer and longer: then forget the whole argument.
(define (shorten p point)
  (let ((same (filter (lambda (q) (eqv? (car q) (car p))) (point-widen point))))
    (if (and (> (length same) 12) (> (car p) 0)) (list (car p)) p)))

;; What distinguishes version v from a call of f with args: ((kind . path) ...). Kinds:
;;   index    different numbers, used to look into known data       number   other numbers
;;   symbol   different symbols, characters...                      shape    different objects
;;   code     different procedures, or constants from different places in the program
;;   lost     what was known then is not known now                  found    the other way around, a number
(define (differences v f args)
  (let ((then (version-state v)) (found '()))
    (define (contents-then o) (let ((e (and (obj-changed? o) (assq o then)))) (if e (cdr e) (obj-fields o))))
    (define (add! kind path) (set! found (cons (cons kind (reverse path)) found)))
    ;; Where a number was: other things in that place shall stay known. (It may be a place in
    ;; a list that a procedure walks along, and then it is a place of all elements.)
    (define (at x path) (if (known-number? x) (cons 'number path) path))
    (define (real c) (if (and (obj? c) (not (eq? (obj-kind c) 'variable))) (let ((x (contents c))) (if (var? x) x c)) c))
    (define (real-then c) (if (and (obj? c) (not (eq? (obj-kind c) 'variable))) (let ((x (contents-then c))) (if (var? x) x c)) c))
    (define (compare a b path)
      (let ((a (real-then a)) (b (real b)))
        (cond ((and (var? a) (var? b)) #f)
              ((var? a) (if (known-scalar? b) (add! 'found (at b path)) (add! 'shape path)))
              ((var? b) (add! 'lost (at a path)))
              ((and (known? a) (known? b))
               (cond ((and (known-id a) (known-id b)) (if (not (eq? a b)) (add! 'code path)))
                     ((or (known-id a) (known-id b)) (add! 'shape path))
                     ((eqv? (known-datum a) (known-datum b)) #f)
                     ((and (known-number? a) (known-number? b))
                      (add! (if (known-used? a) 'index 'number) (at b path)))
                     (else (add! 'symbol path))))
              ((and (clo? a) (clo? b))
               (cond ((or (clo-global a) (clo-global b)) (if (not (eq? (clo-global a) (clo-global b))) (add! 'code path)))
                     ((not (eq? (clo-code a) (clo-code b))) (add! 'code path))
                     ((> (clo-mark a) walk-serial) #f)
                     (else
                      (set-clo-mark! a (walk-mark!))
                      (for-each (lambda (x) (compare (value-of x (clo-env a)) (value-of x (clo-env b)) (cons x path)))
                                (code-frees (clo-code a))))))
              ((and (obj? a) (obj? b) (never-changed? a) (never-changed? b)) (if (not (eq? a b)) (add! 'shape path)))
              ((and (obj? a) (obj? b) (eq? (obj-kind a) (obj-kind b)))
               (let ((x (contents-then a)) (y (contents b)))
                 (cond ((> (obj-mark a) walk-serial) #f)
                       ((or (var? x) (var? y)) (if (not (and (var? x) (var? y))) (add! 'shape path)))
                       ((not (= (length x) (length y))) (add! 'shape path))
                       (else
                        (set-obj-mark! a (walk-mark!))
                        (let loop ((x x) (y y) (i 0))
                          (if (pair? x) (begin (compare (car x) (car y) (cons i path)) (loop (cdr x) (cdr y) (+ i 1)))))))))
              ((and (pair? a) (pair? b)) (if (not (eq? (cadr a) (cadr b))) (add! 'shape path)))
              (else (add! 'shape path)))))
    (walk-start!)
    (let loop ((a (cons (version-clo v) (version-args v))) (b (cons f args)) (i 0))
      (if (pair? a) (begin (compare (car a) (car b) (list i)) (loop (cdr a) (cdr b) (+ i 1)))))
    found))

;; values with what is at the end of each path forgotten
(define (widen-all values paths ctx)
  (fold-left (lambda (values p) (widen-list values p ctx)) values paths))
(define (widen-list l p ctx)
  (let loop ((l l) (i (car p)))
    (cond ((null? l) '())
          ((= i 0) (cons (widen (car l) (cdr p) ctx) (cdr l)))
          (else (cons (car l) (loop (cdr l) (- i 1)))))))
(define (known-number? v) (and (known-scalar? v) (number? (known-datum v))))
(define (widen v p ctx)
  (cond ((null? p) (if (var? v) v (forget v ctx)))
        ((eq? (car p) 'number) (if (known-number? v) (forget v ctx) v))
        ((and (obj? v) (fixnum? (car p)) (pair? (contents v)) (< (car p) (length (contents v))))
         (let* ((c (contents v)) (new (widen-list c p ctx)))
           (if (not (every (lambda (x) x) (map eq? c new))) (set-contents! v new))
           v))
        ((and (clo? v) (var? (car p)) (assq (car p) (clo-env v)))
         => (lambda (b)
              (let ((new (widen (cdr b) (cdr p) ctx)))
                (if (eq? new (cdr b)) v (with-variable v (car p) new)))))
        (else v)))

;; f with another value for its variable x, also for the procedures defined together with it.
(define (with-variable f x value)
  (let* ((old (clo-env f)) (result #f)
         (copies (map (lambda (b)
                        (cond ((eq? (car b) x) (cons x value))
                              ((and (clo? (cdr b)) (eq? (clo-env (cdr b)) old))
                               (let ((new (copy-clo (cdr b)))) (if (eq? (cdr b) f) (set! result new)) (cons (car b) new)))
                              (else b)))
                      old)))
    (for-each (lambda (b o) (if (and (clo? (cdr b)) (not (eq? (cdr b) (cdr o))) (not (eq? (car b) x))) (set-clo-env! (cdr b) copies)))
              copies old)
    (or result (let ((new (copy-clo f))) (set-clo-env! new copies) new))))
(define (copy-clo f) (make-clo (clo-code f) (clo-env f) (spec-id!) (clo-global f) (clo-name f) 0))

;; Who is to blame? Of the calls we are in, the one that is most often inside of itself.
(define (spec-give-up reason stack ctx)
  (let* ((v (fold-left (lambda (best v) (if (> (version-nesting v) (if best (version-nesting best) 0)) v best)) #f stack))
         (previous (and v (version-previous v)))
         (code (and v (clo-code (version-clo v))))
         (node (or (and v (version-node v)) (ctx-node ctx))))
    (define (show x)
      (cond ((known? x) (%brief (known-datum x) 40)) ((clo? x) "a procedure") ((obj? x) (string-append "a " (symbol->string (obj-kind x)) " made here"))
            (else "not known")))
    (define (changing)                   ; "n: 5, 6; ..." for the parameters that differ
      (string-join
       (let loop ((params (code-params code)) (new (version-args v)) (old (version-args previous)))
         (cond ((or (null? params) (null? new) (null? old)) '())
               ((or (eq? (car new) (car old))
                    (and (var? (car new)) (var? (car old)))
                    (and (known? (car new)) (known? (car old)) (eqv? (known-datum (car new)) (known-datum (car old)))))
                (loop (cdr params) (cdr new) (cdr old)))
               (else (cons (string-append (symbol->string (var-name (car params))) " (" (show (car old)) ", then " (show (car new)) ")")
                           (loop (cdr params) (cdr new) (cdr old))))))
       ", "))
    (error (string-append
            "specialized: gave up: " reason "."
            (if previous
                (let ((changes (changing)))
                  (string-append " A call of " (symbol->string (version-name v))
                                 (if (code-position code) (string-append " (" (code-position code) ")") "")
                                 " is inside of " (number->string (version-nesting v)) " others, each with different arguments"
                                 (if (and node (known-position node)) (string-append ", at " (known-position node)) "")
                                 (if (string=? changes "") "; what differs is in the variables it has captured"
                                     (string-append "; what keeps changing: " changes))
                                 ". If it need not be known at compile time, forget it with as-unknown"))
                "")))))

;; ---- Putting the versions together --------------------------------------------------------------------------------------

;; We have a graph of versions that jump to and call each other. Of it we make
;; procedures with loops and joins inside. Text that is reached from one place goes there.
;; A version that is only jumped to becomes a local procedure of the one that dominates it
;; (every way to it leads through that), as deep inside as possible: the compiler proper
;; makes loops and joins of those. All others become global procedures.

(define-record piece name params rest? source
  names         ; variables of the versions -> ours
  body
  callers       ; ((piece . arguments) ...) one for each jump or call
  targets       ; pieces it mentions
  entry?        ; called, not only jumped to
  order idom    ; in the graph
  inside        ; the pieces it dominates directly, if several jumps lead there
  variable      ; what calls it, once it is known: a var or (global g)
  dropped)      ; parameters whose value is the same for all callers
(define (new-piece name params rest? source names)
  (make-piece name params rest? source names #f '() '() #f #f #f '() #f '()))

(define (assemble code name)             ; -> (code . global definitions)
  (define pieces '())                     ; latest first
  (define todo '())
  (define (add! u code) (set! pieces (cons u pieces)) (set! todo (cons (cons u code) todo)) u)
  (define (piece-of v)
    (or (version-entry v)
        (let* ((params (map copy-var (version-params v)))
               (u (new-piece (version-name v) params #f (version-source v)
                            (append (map cons (version-params v) params)
                                    (if (version-home v) (piece-names (piece-of (version-home v))) '())))))
          (set-version-entry! v u)
          (add! u (version-body v)))))
  ;; Text of piece u, with its own names, in which jumps refer to pieces.
  (define (link x u tail?)
    (define (atom a) (if (var? a) (let ((e (assq a (piece-names u)))) (if e (cdr e) a)) a))
    (cond ((not (pair? x)) (atom x))
          (else
           (case (car x)
             ((let) (let ((b (caadr x))) (list 'let (list (list (car b) (link (cadr b) u #f))) (link (caddr x) u tail?))))
             ((if) (let* ((test (link (cadr x) u #f)) (a (link (caddr x) u tail?))) (list 'if test a (link (cadddr x) u tail?))))
             ((goto)
              (let ((to (piece-of (cadr x))) (args (map atom (cddr x))))
                (set-piece-callers! to (cons (cons u args) (piece-callers to)))
                (if (not (memq to (piece-targets u))) (set-piece-targets! u (cons to (piece-targets u))))
                (if (not tail?) (set-piece-entry?! to #t))
                (cons 'goto (cons to args))))
             ((lambda)
              (match x (('lambda name params rest? body source)
                        (let ((l (new-piece name params rest? source (piece-names u))))
                          (set-piece-entry?! l #t)
                          (list 'piece (add! l body))))))
             ((prim) (cons 'prim (cons (cadr x) (map atom (cddr x)))))
             ((call) (cons 'call (map atom (cdr x))))
             ((set-global!) (list 'set-global! (cadr x) (atom (caddr x))))
             (else x)))))
  (let ((root (new-piece name '() #f #f '())))
    (set-piece-entry?! root #t)
    (add! root code)
    (let loop ()
      (if (pair? todo)
          (let ((next (car todo)))
            (set! todo (cdr todo))
            (set-piece-body! (car next) (link (cdr next) (car next) #t))
            (loop))))
    (find-dominators! (reverse pieces))
    (let* ((shared (filter (lambda (u) (and (not (piece-idom u)) (pair? (piece-callers u)) (pair? (cdr (piece-callers u))))) (reverse pieces))))
      (for-each (lambda (u) (set-piece-variable! u (list 'global (global-version-name (piece-name u))))) shared)
      (for-each (lambda (v) (let ((u (piece-idom v))) (if (and (piece? u) (not (reached-once? v))) (set-piece-inside! u (cons v (piece-inside u))))))
                (reverse pieces))
      (let* ((main (build root)) (bodies (map build shared)))
        (drop-unused-parameters! pieces (cons main bodies))
        (cons (finish main)
              (map (lambda (u body)
                     (list 'define (cadr (piece-variable u))
                           (finish (list 'lambda (piece-name u) u #f body (piece-source u)))))
                   shared bodies))))))

(define (version-source v)
  (let ((c (clo-code* v)))
    (cons (or (and (version-node v) (known-position (version-node v))) (and c (code-position c)))
          (and c (cdr-or-false (code-source c))))))
(define (clo-code* v) (and (version-clo v) (clo-code (version-clo v))))

(define version-names (make-table))
(define (global-version-name name)       ; name~1, or in a module, module#name~1
  (table-update! version-names name (lambda (n) (+ n 1)) 0)
  (let ((new (full-name (symbol-append name '~ (string->symbol (number->string (table-ref version-names name 0)))))))
    (if (= (global-defs (global-info new)) 0) new (global-version-name name))))

;; piece-order: a number such that who jumps to a piece most often comes before it.
;; piece-idom: the piece that dominates it; #f for those that are entered from outside.
(define (find-dominators! pieces)
  (define order '())
  (define (visit u)
    (if (not (piece-order u))
        (begin (set-piece-order! u 0)
               (for-each visit (piece-targets u))
               (set! order (cons u order)))))
  (for-each (lambda (u) (if (piece-entry? u) (visit u))) (reverse pieces))
  (let loop ((l order) (n 1)) (if (pair? l) (begin (set-piece-order! (car l) n) (loop (cdr l) (+ n 1)))))
  ;; Cooper, Harvey, Kennedy: A Simple, Fast Dominance Algorithm. idom is #t: not known yet.
  (for-each (lambda (u) (set-piece-idom! u (if (piece-entry? u) #f #t))) order)
  (let again ()
    (let ((changed #f))
      (define (common a b)               ; #f is the root of all
        (cond ((eq? a b) a) ((or (not a) (not b)) #f)
              ((> (piece-order a) (piece-order b)) (common (piece-idom a) b))
              (else (common a (piece-idom b)))))
      (for-each
       (lambda (u)
         (if (not (piece-entry? u))
             (let ((new (let loop ((l (piece-callers u)) (new #t))
                          (cond ((null? l) new)
                                ((eq? (piece-idom (caar l)) #t) (loop (cdr l) new))
                                (else (loop (cdr l) (if (eq? new #t) (caar l) (common new (caar l)))))))))
               (if (not (eq? new (piece-idom u))) (begin (set! changed #t) (set-piece-idom! u new))))))
       order)
      (if changed (again)))))

(define (reached-once? u) (null? (cdr (piece-callers u))))

;; The text of u with all that it dominates inside.
(define (build u)
  (define (expand x)                     ; put what is reached once in place
    (if (not (pair? x)) x
        (case (car x)
          ((let) (let ((b (caadr x))) (list 'let (list (list (car b) (expand (cadr b)))) (expand (caddr x)))))
          ((if) (let ((a (expand (caddr x)))) (list 'if (cadr x) a (expand (cadddr x)))))
          ((piece) (let ((l (cadr x))) (list 'lambda (piece-name l) (piece-params l) (piece-rest? l) (build l) (piece-source l))))
          ((goto)
           (let ((to (cadr x)))
             (if (reached-once? to)
                 (begin (for-each (lambda (p a) (set-var-value! p a)) (piece-params to) (cddr x))
                        (build to))
                 x)))
          (else x))))
  (let* ((inside (sort (piece-inside u) (lambda (a b) (< (piece-order a) (piece-order b)))))
         (body (expand (piece-body u))))
    (fold-left place-in body (groups inside u))))

;; Pieces that jump to each other, though neither dominates the other, stay together.
(define (groups l u)
  (define (sibling v) (cond ((not v) #f) ((memq v l) v) ((eq? v u) #f) (else (sibling (piece-idom v)))))
  (define (last-caller v)                ; the last of the siblings from which v is reached
    (fold-left (lambda (n c) (let ((s (sibling (car c)))) (if s (max n (piece-order s)) n))) (piece-order v) (piece-callers v)))
  (let loop ((l l))
    (if (null? l) '()
        (let grow ((group (list (car l))) (rest (cdr l)) (end (last-caller (car l))))
          (if (and (pair? rest) (<= (piece-order (car rest)) end))
              (grow (cons (car rest) group) (cdr rest) (max end (last-caller (car rest))))
              (cons (reverse group) (loop rest)))))))

(define (jumps-to group x)               ; how many times?
  (let count ((x x))
    (if (not (pair? x)) 0
        (case (car x)
          ((let) (+ (count (cadr (caadr x))) (count (caddr x))))
          ((if) (+ (count (caddr x)) (count (cadddr x))))
          ((letrec) (fold-left (lambda (n b) (+ n (count (cadr b)))) (count (caddr x)) (cadr x)))
          ((lambda) (count (list-ref x 4)))
          ((goto) (if (memq (cadr x) group) 1 0))
          (else 0)))))

;; Define the pieces of the group in x: at the innermost place from which all of them can be seen.
(define (place-in x group)
  (let* ((bodies (map (lambda (u) (build u)) group))
         (total (fold-left (lambda (n u) (+ n (length (piece-callers u)))) 0 group))
         (outside (- total (fold-left (lambda (n b) (+ n (jumps-to group b))) 0 bodies))))
    (define (here x)
      (if (null? (cdr group)) (drop-parameters! (car group) x))
      (for-each (lambda (u) (set-piece-variable! u (new-var (piece-name u)))) group)
      (list 'letrec
            (map (lambda (u body) (list (piece-variable u) (list 'lambda (piece-name u) u #f body (piece-source u)))) group bodies)
            x))
    (let descend ((x x))
      (case (if (pair? x) (car x) #f)
        ((let)
         (let* ((b (caadr x)) (n (if (memq (car (cadr b)) '(let if letrec goto)) (jumps-to group (cadr b)) 0)))
           (cond ((= n 0) (list 'let (cadr x) (descend (caddr x))))
                 ((= n outside) (list 'let (list (list (car b) (descend (cadr b)))) (caddr x)))
                 (else (here x)))))
        ((if)
         (let ((n (jumps-to group (caddr x))))
           (cond ((= n 0) (list 'if (cadr x) (caddr x) (descend (cadddr x))))
                 ((= n outside) (list 'if (cadr x) (descend (caddr x)) (cadddr x)))
                 (else (here x)))))
        ((letrec) (if (= (jumps-to group (caddr x)) outside) (list 'letrec (cadr x) (descend (caddr x))) (here x)))
        (else (here x))))))

(define (resolved a)
  (if (var? a) (let ((v (var-value a))) (if (or (not v) (fixnum? v)) a (resolved v))) a))

;; A parameter that is always given the same value, one that can be seen from here, x.
(define (drop-parameters! u x)
  (let ((mark (- 0 (piece-order u))))
    (let loop ((x x))                    ; mark the variables bound inside
      (if (pair? x)
          (case (car x)
            ((let) (set-var-info! (car (caadr x)) mark) (loop (cadr (caadr x))) (loop (caddr x)))
            ((if) (loop (caddr x)) (loop (cadddr x)))
            ((letrec) (for-each (lambda (b) (let ((l (cadr b)))
                                              (if (piece? (caddr l)) (for-each (lambda (p) (set-var-info! p mark)) (piece-params (caddr l))))
                                              (loop (list-ref l 4)))) (cadr x))
                      (loop (caddr x))))))
    (let loop ((params (piece-params u)) (i 0))
      (if (pair? params)
          (let* ((p (car params))
                 (values (filter (lambda (a) (not (eq? a p)))
                                 (map (lambda (c) (resolved (list-ref (cdr c) i))) (piece-callers u))))
                 (v (and (pair? values) (car values))))
            (if (and v (every (lambda (w) (or (eq? v w) (and (pair? v) (pair? w) (eq? (car v) (car w)) (eqv? (cadr v) (cadr w))))) values)
                     (not (and (var? v) (eqv? (var-info v) mark))))
                (begin (set-var-value! p v) (set-piece-dropped! u (cons p (piece-dropped u)))))
            (loop (cdr params) (+ i 1)))))))

;; What nobody looks at need not be passed: say, what a stack machine leaves above the top
;; of its stack. A parameter is used if it occurs elsewhere than as an argument of a piece, or
;; as one for a used parameter.
(define (drop-unused-parameters! pieces texts)
  ;; Until a parameter is known to be used, its var-type lists what is passed for it.
  (define (use! a)
    (let ((v (resolved a)))
      (if (and (var? v) (not (eq? (var-info v) 'used)))
          (let ((passed (or (var-type v) '())))
            (set-var-info! v 'used) (set-var-type! v #f)
            (for-each use! passed)))))
  (define (walk x)
    (if (not (pair? x)) (use! x)
        (case (car x)
          ((goto)
           (for-each (lambda (p a) (if (eq? (var-info p) 'used) (use! a) (set-var-type! p (cons a (or (var-type p) '())))))
                     (piece-params (cadr x)) (cddr x)))
          ((let letrec) (for-each (lambda (b) (walk (cadr b))) (cadr x)) (walk (caddr x)))
          ((lambda) (walk (list-ref x 4)))
          ((quote global) #f)
          ((set-global!) (walk (caddr x)))
          ((prim) (for-each use! (cddr x)))
          (else (for-each walk (cdr x))))))      ; if call
  (for-each walk texts)
  (for-each (lambda (u)
              (for-each (lambda (p)
                          (set-var-type! p #f)
                          (if (not (or (eq? (var-info p) 'used) (memq p (piece-dropped u)))) (set-piece-dropped! u (cons p (piece-dropped u)))))
                        (piece-params u)))
            (filter (lambda (u) (not (piece-lambda? u))) pieces)))
(define (piece-lambda? u) (null? (piece-callers u)))         ; or the main program

;; Core language again.
(define (finish x)
  (if (not (pair? x)) (resolved x)
      (case (car x)
        ((goto)
         (let ((u (cadr x)))
           (cons 'call (cons (piece-variable u)
                             (let loop ((params (piece-params u)) (args (cddr x)))
                               (cond ((null? params) '())
                                     ((memq (car params) (piece-dropped u)) (loop (cdr params) (cdr args)))
                                     (else (cons (resolved (car args)) (loop (cdr params) (cdr args))))))))))
        ((lambda)
         (match x (('lambda name params rest? body source)
                   (list 'lambda name
                         (if (piece? params) (filter (lambda (p) (not (memq p (piece-dropped params)))) (piece-params params)) params)
                         rest? (finish body) source))))
        (else (map-core finish x)))))

;; ---- All together ---------------------------------------------------------------------------------------------------------

;; Free variables stand for themselves. Returns (code . global definitions).
(define (specialize-expression e name)
  (count! e)
  (set! spec-subject name) (set! spec-steps 0) (set! spec-emitted-before spec-emitted)
  (let* ((x (prepare e #f)) (free (free-variables x '())))
    (define (attempt restart)
      (set! spec-restart restart)
      (for-each forget-version! spec-versions)
      (set! spec-versions '()) (set! spec-version-count 0)
      (for-each (lambda (g) (table-delete! global-symbols g) (table-set! global-symbols g (list 'global g))) changing-globals)
      (set! spec-state '()) (set! spec-frozen '()) (set! spec-frozen-before 0)
      (set! spec-pending '()) (set! spec-cache '()) (set! spec-home #f) (set! busy-objects '())
      (let ((ctx (make-ctx 0 0 0 '() #f)))
        (spec-block (lambda () (pe x (map (lambda (v) (cons v v)) free) ctx (return-kont ctx))))))
    (for-each (lambda (v)
                (if (> (var-sets v) 0)
                    (spec-mistake #f "a variable from outside that is assigned somewhere; use a copy of it:" (var-name v))))
              free)
    (let again ((n 0))
      (let ((code (call/cc attempt)))
        (if (eq? code 'restart) (again (+ n 1))
            (let ((result (assemble code name)))
              (if (and spec-explain? (memq spec-explain? (list #t name))) (explain name n result))
              result))))))

(define (operations x)                   ; how many are there in a piece of core language?
  (cond ((not (pair? x)) 0)
        ((eq? (car x) 'quote) 0)
        ((eq? (car x) 'lambda) (+ 1 (operations (list-ref x 4))))
        (else (fold-left (lambda (n y) (+ n (operations y))) (if (memq (car x) '(prim call if)) 1 0) x))))

(define (explain name restarts result)   ; to stderr: numbers, decisions, and the residual program
  (define (say . l) (for-each (lambda (x) (display x stderr)) l) (newline stderr))
  (define (show name e)                  ; not a procedure: e is only a part of the definition of name
    (let ((e (readable (without-hints e)))) (show-residual (if (and name (lambda-form? e)) (list 'define name e) e))))
  (say "specialized in " (or name "the main program") ": " spec-steps " steps, " (length spec-versions) " versions, " restarts " restarts; " (operations result) " operations left")
  (for-each (lambda (n)
              (case (car n)
                ((forget) (say "  forgets " (caddr n) " of " (cadr n) (if (cadddr n) (string-append ", at " (cadddr n)) "")))
                ((real) (say "  really makes the objects of a `" (cadr n) "' that change or escape" (if (caddr n) (string-append ", at " (caddr n)) "")))))
            (reverse spec-notes))
  (for-each (lambda (d) (show (cadr d) (caddr d))) (cdr result))
  (show name (car result)))

;; Without the variables that are used once, right after they get their value.
(define (readable x)
  (define (uses v x) (let ((n 0)) (let count ((x x)) (if (eq? x v) (set! n (+ n 1)) (for-each-core count x))) n))
  (define (first-use? v x)               ; is v the first thing that x uses, but for variables and constants?
    (cond ((eq? x v) #t)
          ((not (pair? x)) #f)
          (else
           (case (car x)
             ((prim call) (let loop ((l (if (eq? (car x) 'prim) (cddr x) (cdr x))))
                            (cond ((null? l) #f) ((first-use? v (car l)) #t)
                                  ((or (record? (car l)) (memq (car (car l)) '(quote global))) (loop (cdr l)))
                                  (else #f))))
             ((if set-global!) (first-use? v (if (eq? (car x) 'if) (cadr x) (caddr x))))
             ((let) (first-use? v (cadr (caadr x))))
             (else #f)))))
  (define (put e v x) (if (eq? x v) e (map-core (lambda (y) (put e v y)) x)))
  (let ((x (map-core readable x)))
    (match x
      (('let ((v e)) body) (if (and (= (uses v body) 1) (first-use? v body)) (put e v body) x))
      (_ x))))

;; Core language as a program one can read.
(define (show-residual item)
  (pretty-print (residual->datum item) stderr))
(define (residual->datum item)
  (define taken (make-table))            ; name -> how many variables have it
  (define names '())
  (define (name-of v)
    (cond ((assq v names) => cdr)
          (else
           (table-update! taken (var-name v) (lambda (n) (+ n 1)) 0)
           (let* ((n (table-ref taken (var-name v) 0))
                  (name (if (= n 1) (string->symbol (symbol->string (var-name v)))
                            (string->symbol (string-append (symbol->string (var-name v)) "." (number->string n))))))
             (set! names (cons (cons v name) names))
             name))))
  (define (body x) (match (show x) (('begin . l) l) (y (list y))))
  (define (parameters l rest?) (cond ((null? l) '()) ((and rest? (null? (cdr l))) (name-of (car l))) (else (cons (name-of (car l)) (parameters (cdr l) rest?)))))
  (define (show x)
    (match x
      ((? record?) (name-of x))
      (('quote d) (if (or (pair? d) (symbol? d) (null? d) (vector? d)) x d))
      (('global g) g)
      (('prim '%car a) (list 'car (show a)))
      (('prim '%cdr a) (list 'cdr (show a)))
      (('prim '%negate m a) (list '- (show a)))
      (('prim op . l) (cons op (map show l)))
      (('call . l) (map show l))
      (('lambda name params rest? e source) (cons 'lambda (cons (parameters params rest?) (body e))))
      (('letrec bindings e)
       (append (list 'letrec (map (lambda (b) (list (name-of (car b)) (show (cadr b)))) bindings)) (body e)))
      (('let ((v e)) rest)
       (if (eq? (var-name v) 'ignored) (cons 'begin (cons (show e) (body rest)))
           (let ((binding (list (name-of v) (show e))))
             (match (show rest)
               (('let* bindings . l) (append (list 'let* (cons binding bindings)) l))
               (('begin . l) (append (list 'let* (list binding)) l))
               (y (list 'let* (list binding) y))))))
      ((kind . l) (cons kind (map show l)))
      (_ x)))
  (match item
    (('define name ('lambda _ params rest? e source)) (cons 'define (cons (cons name (parameters params rest?)) (body e))))
    (('define name e) (list 'define name (show e)))
    (_ (show item))))

(define spec-partial? #f)                ; is `specialize' that of the library?
(define (specialize-call? x) (match x (('call ('global 'specialize) _ . _) #t) (_ #f)))
(define (mentions-specialized? item)     ; or a hint, or neither
  (core-any? (lambda (x) (and (pair? x) (or (memq (car x) '(specialized hint)) (specialize-call? x)) #t))
             (if (and (pair? item) (eq? (car item) 'define)) (caddr item) item)))

(define (without-hints x)
  (if (and (pair? x) (memq (car x) '(hint specialized))) (without-hints (last x)) (map-core without-hints x)))

;; The items of a program, with (specialized e) and (specialize f a ...) replaced. Definitions that this makes go
;; through register-item!, and hints disappear.
(define (specialize-items items)
  (define new '())
  (define (walk x name)
    (cond ((not (pair? x)) x)
          ((and spec-partial? (marked-call? x) (specialize-call? (caddr x))) (walk (caddr x) name))
          ((or (eq? (car x) 'specialized) (and spec-partial? (specialize-call? x)))
           (let ((result (specialize-expression x name)))
             (set! new (append new (cdr result)))
             (car result)))
          (else (map-core (lambda (y) (walk y name)) x))))
  ;; A procedure defined as (define p (specialized ...)) is called p.
  (define (named result name e)
    (let ((e (if (marked-call? e) (caddr e) e))
          (result (match result (('let ((v f)) w) (if (and (eq? v w) (lambda-form? f)) f result)) (_ result))))
      (if (and name (pair? e) (or (eq? (car e) 'specialized) (specialize-call? e)) (lambda-form? result))
          (cons 'lambda (cons (short-name name) (cddr result)))
          result)))
  (define (replace item f)
    (if (and (pair? item) (eq? (car item) 'define))
        (let ((e (f (caddr item) (cadr item))))
          (if (eq? (global-value (global-info (cadr item))) (caddr item)) (set-global-value! (global-info (cadr item)) e))
          (list 'define (cadr item) e))
        (f item #f)))
  (set! global-symbols (make-table)) (set! changing-globals '()) (set! warned-elsewhere '()) (set! version-names (make-table)) (set! known-names (make-table))
  (set! spec-notes '())
  (set! spec-partial? (not (any (lambda (i) (and (pair? i) (memq (car i) '(define set-global!)) (eq? (cadr i) 'specialize))) items)))
  (let ((mentions? (lambda (names) (any (lambda (i) (core-any? (lambda (x) (and (pair? x) (or (and (eq? (car x) 'prim) (memq (cadr x) names))
                                                                                              (and (eq? (car x) 'global) (memq (cadr x) names)))))
                                                               (if (and (pair? i) (eq? (car i) 'define)) (caddr i) i)))
                                        items))))
    (set! spec-callcc? (and (mentions? '(call/cc)) #t))
    (set! spec-set-pairs? (and (mentions? '(set-car! set-cdr!)) #t)))
  (let ((done (map (lambda (i) (if (mentions-specialized? i)
                                   (replace i (lambda (e name) (count! e) (named (walk e name) name e)))
                                   i))
                   items)))
    (set! spec-versions '())
    (append (map register-item! new)
            (map (lambda (i) (replace i (lambda (e name) (without-hints e)))) done))))
