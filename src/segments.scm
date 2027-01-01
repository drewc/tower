;; Segments: what is known, and decided, about the pieces that a procedure is cut into, for all back ends. docs/LOWER-IR.md.
;;
;; A segment is what runs without coming back from a call: the entry of a procedure, what follows a call, and joins and loops that another segment
;; goes to. A back end writes them as it likes: src/backend-c.scm as C functions that end with tail calls, src/backend-wasm.scm as functions of WebAssembly.
;; What must be the same, or need not be found out twice, is here, and in these files:
;;
;;   live.scm      which variables a call must save, and which it takes from the closure again
;;   blocks.scm    where they are in the frame
;;   checks.scm    what an operation tests before it does its work
;;
;; and here: how much space a segment takes at most, where a procedure tests for it, how closures say what they take, and which loops call something.

;; ---- Closures ----------------------------------------------------------------------------------------

;; Closures say how many arguments their code takes: see CLOSURE_CODE in runtime/c/word.h. This is that number, or #f: then
;; the code tests it. Of a procedure with clauses, it is that of a clause, if possible.
(define max-taken 6)                     ; MAX_TAKEN
(define arities (make-table))            ; label -> number of parameters, or #f if there is a rest parameter
(define (taken-by label)
  (define (few n) (and n (<= n max-taken) n))
  (cond ((usual-clause label) => car)
        ((table-ref clause-entries label #f) #f)         ; all have rest parameters, or come after one that takes the same
        ((eq? label 'apply) #f)
        ((assq label runtime-procedures) => (lambda (p) (few (cadr p))))
        ((table-has? arities label) (few (table-ref arities label #f)))
        (else (error "closure of an unknown procedure:" label))))
;; The clause for the usual calls: for two arguments, if any number is possible, as for +; else the first, without optional ones.
(define (usual-clause label)             ; (required rest? label), or #f
  (let* ((clauses (or (table-ref clause-entries label #f) '()))
         (first? (lambda (c) (eq? c (find (lambda (d) (or (= (car d) (car c)) (and (cadr d) (< (car d) (car c))))) clauses))))      ; the first that takes this number
         (l (filter (lambda (c) (and (not (cadr c)) (<= (car c) max-taken) (first? c))) clauses)))
    (and (pair? l)
         (or (and (any cadr clauses) (find (lambda (c) (= (car c) 2)) l)) (car l)))))
(define with-clauses '())                ; variables of this procedure that hold a closure made by it whose variables come after these words
(define (closure-size s)                 ; (closure label variable ...): in the heap
  (+ (length s) (if (usual-clause (cadr s)) 2 0)))
(define clause? #f)                      ; is this procedure a clause of another, and uses its closure?
(define (closure-kind n) (if n (+ 1 (shift-left (+ n 1) 5)) 1))

;; ---- Labels --------------------------------------------------------------------------------------------

(define label-code '())                  ; ((label loop? params . body) ...) of all labels seen
(define (know-label! l loop? params body)
  (set! label-code (cons (cons l (cons loop? (cons params body))) label-code)))
;; Of a pack: ((name . place in the closure) ...), which `%saved-variables' in lib/debug.scm knows; of a hole, too: ()
(define (names-in-frame v)
  (cond ((hole? v) '())
        ((pack? v) (append-map (lambda (e) (if (eq? (cadr e) 'free) (list (cons (name-for-people (car e)) (caddr e))) '())) (pack-vars v)))
        (else (name-for-people v))))

;; ---- Quiet code ----------------------------------------------------------------------------------------

;; Code under (declare (not interrupts-enabled)), which src/declare.scm marks: the body of a procedure or of a loop that starts with
;; %uninterrupted, and what belongs to it, as its joins and what its calls return to. Its tests look for space only (vm.h), so that
;; nothing gets in until other code tests. When tests are counted (REPLAY in vm.h), they are the usual ones: see `quiet-body?' in cut.scm.
(define quiet-joins '())                 ; the joins of this procedure that are in such code
(define (marked-quiet? t)
  (case (car t)
    ((let) (marked-quiet? (cadddr t)))
    ((do) (or (eq? (car (cadr t)) '%uninterrupted) (marked-quiet? (caddr t))))
    (else #f)))

;; ---- Size and calls ------------------------------------------------------------------------------------

(define (more-than? n t call) (< (left-of n t call) 0))      ; does this tail expression have more than n operations?
(define (left-of n t call)               ; n less its operations, or something below 0. A call or loop counts as so many.
  (define (left n t)
    (if (< n 0) n
        (case (car t)
          ((let) (left (- n 1) (cadddr t)))
          ((do) (left (- n 1) (caddr t)))
          ((if) (left (left (- n 1) (caddr t)) (cadddr t)))
          ((join) (left (left n (cadddr t)) (list-ref t 4)))
          ((loop call) (left (- n call) (list-ref t 4)))
          (else (- n 1)))))
  (left n t))
;; n less the operations of the segment t, without what follows its calls; or something below 0, as soon as it is clear.
(define (size-left n t)
  (if (< n 0) n
      (case (car t)
        ((let) (size-left (- n 1) (cadddr t)))
        ((do) (size-left (- n 1) (caddr t)))
        ((if) (size-left (size-left (- n 1) (caddr t)) (cadddr t)))
        ((join) (size-left (size-left n (cadddr t)) (list-ref t 4)))
        ((loop) (size-left (- n 1) (list-ref t 4)))
        (else (- n 1)))))
(define (short? n t) (>= (size-left n t) 0))
;; What follows a join point is written in its place where a procedure starts or in a loop: the usual way is one piece of code, which gcc can
;; compile knowing what has happened before. Segments behind calls jump to a segment that has it. They know nothing that would make
;; a copy better: after a call, the variables come from the stack in any case. If each had its own, a sequence of n operations that can call
;; something would take n^2 / 2 times the code of one. But a little code is less than the jump. (docs/LOWER-IR.md has the measurements.)
(define little 15)                       ; operations
(define (rarely-called? f)
  (and (pair? f) (eq? (car f) 'known)
       (let ((name (symbol->string (cadr f))))
         (or (string-prefix? "%exact" name) (string-prefix? "exact:" name)))))

;; Does some path of the loop go through a call before starting over? Then a segment of its own is where each
;; turn starts. Calls of slow arithmetic do not count: after these, one jumps to that segment, but the usual
;; turns are made where the loop was entered, with its variables in C variables.
(define (loops-after-call? l t)
  (let walk ((t t) (called #f))
    (case (car t)
      ((let) (walk (cadddr t) called))
      ((do) (walk (caddr t) called))
      ((call) (walk (list-ref t 4) (or called (usual-call? t))))
      ((if) (or (walk (caddr t) called) (walk (cadddr t) called)))
      ((join) (or (walk (list-ref t 4) called)
                  ;; Conservative: the join may be reached after a call.
                  (walk (cadddr t) (or called (contains-call? (list-ref t 4))))))
      ((loop) (walk (list-ref t 4) (or called (contains-call? (list-ref t 4)))))
      ((goto) (and called (eq? (cadr t) l)))
      (else #f))))
(define (usual-call? t) (and (eq? (car t) 'call) (not (rarely-called? (caddr t))) (not (leaf-fallback? (caddr t)))))
(define (contains-call? t) (some-part? usual-call? t))

;; Is (test? p) true for t or a tail expression p inside of it?
(define (some-part? test? t)
  (define (some? t) (some-part? test? t))
  (or (test? t)
      (case (car t)
        ((let) (some? (cadddr t)))
        ((do) (some? (caddr t)))
        ((call loop) (some? (list-ref t 4)))
        ((if) (or (some? (caddr t)) (some? (cadddr t))))
        ((join) (or (some? (cadddr t)) (some? (list-ref t 4))))
        (else #f))))

;; ---- Space --------------------------------------------------------------------------------------------

(define usual-frame 32)                  ; words: see RESERVE in vm.h
(define credit #f)                       ; what is left for segments that are returned to; #f: this one has tested

;; Space: at most how many words does a segment take, on the heap and on the
;; stack? If that is 0 it needs no space test. (For procedures, see `place-tests'.)
(define (segment-cost t)
  (case (car t)
    ((let) (+ (operation-cost (cadr t) (caddr t)) (segment-cost (cadddr t))))
    ((do) (+ (operation-cost #f (cadr t)) (segment-cost (caddr t))))
    ((call) (if (untested-call? t) 0 (- (call-cost t) (if heap-only? (+ 1 (length (list-ref t 5))) 0))))
    ((tail) (+ (passing (length (caddr t))) (boxes (caddr t))))
    ((return) (boxes (cdr t)))
    ((goto) (if (memq (cadr t) joins-in-place) (boxes (cddr t))
              (+ (passing (length (cddr t))) (boxes (cddr t)) (boxes (label-info (cadr t))) (if heap-only? 0 (length (label-info (cadr t)))))))
    ((if) (+ (operation-cost #f (cadr t)) (max (segment-cost (caddr t)) (segment-cost (cadddr t)))))
    ((join)                              ; a way that pushes a frame in the body does not get to what follows
     (let* ((after (cost-after (cadr t) (cadddr t))) (body (list-ref t 4)) (outer joins-in-place))
       (if (always-in-place? (cadr t) (cadddr t)) (set! joins-in-place (cons (cadr t) outer)))
       (let ((cost (if heap-only? (+ after (segment-cost body)) (max (segment-cost body) (+ after (segment-heap body))))))
         (set! joins-in-place outer)
         cost)))
    ((loop) (+ (passing (length (cadddr t)))
               (boxes (cadddr t)) (boxes (caddr t)) (boxes (label-info (cadr t))) (segment-cost (list-ref t 4))))
    (else 0)))
(define (call-cost t) (+ 1 (length (list-ref t 5)) (passing (length (cadddr t))) (boxes (cadddr t)) (boxes (list-ref t 5))))
(define (untested-call? t) (and (rarely-called? (caddr t)) (<= (call-cost t) free-space)))
(define join-costs (make-table))         ; id of a label -> cost, which we need for each segment before it
(define join-heaps (make-table))         ; the same without frames
(define (cost-after j code)
  (let ((known (if heap-only? join-heaps join-costs)))
    (or (table-ref known (label-id j) #f)
        (let ((outer joins-in-place))    ; what we remember must hold for all segments, also for those that begin behind a call
          (set! joins-in-place '())
          (let ((cost (segment-cost code))) (set! joins-in-place outer) (table-set! known (label-id j) cost) cost)))))
(define heap-only? #f)                   ; do not count the frames of calls?
(define (segment-heap t) (set! heap-only? #t) (let ((n (segment-cost t))) (set! heap-only? #f) n))

;; A jump to another segment pushes the variables that live on there. One to a join in this segment is a goto of C, and pushes nothing; but
;; what follows the join may be in another segment (`in-place-of-jump?'), and then the way there pushes them. Joins for which that is certain not to be so:
(define joins-in-place '())              ; those around the part that `segment-cost' looks at
(define (always-in-place? j after) (or (memq j leaf-joins) (short? little after)))

;; If the segment we jump to has no space, it saves its arguments in a frame. The
;; reserve allows for 255 of them.
(define (passing n) (if (<= n max-arguments) 0 n))
(define max-arguments 255)               ; MAX_ARGS in vm.h
(define max-passed 4000)                 ; MAX_PASSED

;; A segment that is returned to needs no test either if it takes no more on the heap than its credit, and has a
;; frame of usual size. The credit is what the frame it pops gives back (its size is the length of vars: the return
;; address replaces the result). For what the heap gets, the stack must give up as much, or else the space would shrink
;; with each return from a deep recursion. But frames take turns at the same place: however many calls a procedure
;; makes one after the other, all it takes on the stack is its largest frame. So the reserve allows for one such frame
;; (`usual-frame'), and we need not ask again before each. A segment that relied on its credit passes on what is left
;; of it to those behind its own calls: together they must get along with the smallest of these frames. Behind a test
;; the count starts afresh. Such a segment cannot be part of a cycle without a test: somebody must push the first frame
;; each time, starting from the entry of a procedure, which tests before that.
;;
;; Chez Scheme, too, tests once in a procedure for all frames of usual size: M. Flatt and R. K. Dybvig, Compiler and
;; Runtime Support for Continuation Marks, PLDI 2020. There heap and stack are apart, so it needs no credit.
;;
;; Nor does a call of slow arithmetic count, unless its frame is very large: it is rare, and the usual path shall not
;; pay for it. The procedure that is called tests instead, always. Until then we have taken at most twice
;; `free-space', which the reserve allows for.
;;
;; The test of a procedure is where it is needed: `(do (%test) ...)' in its body. A way through it that takes no
;; space and just returns makes none; so procedures whose usual case is that return at once. If the test fails,
;; the procedure starts again with its arguments. So nothing may have happened before it that one could notice:
;; only operations without effect, that allocate nothing. And there must be a test in every cycle of calls, or
;; other threads could wait forever. A cycle pushes frames, or consists of tail calls: both are behind a test, or
;; call slow arithmetic, which makes one. (Procedures of the runtime just return, except for apply.) `check-tests' in ir-check.scm proves this of the result.
;;
;; Inspired by Chez Scheme (R. K. Dybvig and others), which tests only on the ways that make a call: seen in the code that
;; version 10.4.1 generates. OCaml 5 leaves the test out of leaf functions with small frames: K. C. Sivaramakrishnan
;; and others, Retrofitting Effect Handlers onto OCaml, PLDI 2021, section 5.2.
;;
;; Two kinds of procedures test first of all: those with a rest parameter, as its list was allocated relying on it,
;; and slow arithmetic, as its callers did not test (see above).
(define (tests-first? label rest?)
  (or rest? (table-has? clauses-with-rest label) (rarely-called? (list 'known label))))
(define (place-tests body)
  (define (test t) (list 'do '(%test) t))
  (define (finish kind t) (if (eq? kind 'needed) (test t) t))
  ;; k gets what t is, and t with tests inside: `never' needs any, or it is `needed' before t, or they are `inside'.
  (define (place t k)
    (define (after s rest rebuild)
      (place rest (lambda (kind new)
                    (cond ((or (eq? kind 'needed) (> (operation-cost #f s) 0)) (k 'needed t))
                          ((eq? kind 'never) (k 'never t))
                          ((repeatable? s) (k 'inside (rebuild new)))
                          (else (k 'needed t))))))
    (define (just-returns? . costs) (if (every (lambda (n) (= n 0)) costs) (k 'never t) (k 'needed t)))
    (case (car t)
      ((let) (if (> (operation-cost (cadr t) (caddr t)) 0) (k 'needed t)
                 (after (caddr t) (cadddr t) (lambda (new) (cons 'let (cons (cadr t) (cons (caddr t) (cons new (cddddr t)))))))))
      ((do) (after (cadr t) (caddr t) (lambda (new) (cons 'do (cons (cadr t) (cons new (cdddr t)))))))
      ((if)
       (place (caddr t)
              (lambda (kind1 yes)
                (place (cadddr t)
                       (lambda (kind2 no)
                         (cond ((or (> (operation-cost #f (cadr t)) 0) (and (eq? kind1 'needed) (eq? kind2 'needed))) (k 'needed t))
                               ((and (eq? kind1 'never) (eq? kind2 'never)) (k 'never t))
                               ((repeatable? (cadr t))
                                (k 'inside (cons 'if (cons (cadr t) (cons (finish kind1 yes) (cons (finish kind2 no) (cddddr t)))))))
                               (else (k 'needed t))))))))
      ((join)                            ; if all ways to it only decide something, the test can be behind it
       (place (cadddr t)
              (lambda (kind1 after)
                (place (list-ref t 4)
                       (lambda (kind2 body)
                         (cond ((and (eq? kind2 'inside) (leaf-attempt? (list-ref t 4)))
                                (k 'inside (list 'join (cadr t) (caddr t) (finish kind1 after) body)))
                               ((not (eq? kind2 'never)) (k 'needed t))
                               ((eq? kind1 'never) (k 'never t))
                               ((only-decides? (list-ref t 4))
                                (k 'inside (list 'join (cadr t) (caddr t) (finish kind1 after) (list-ref t 4))))
                               (else (k 'needed t))))))))
      ((loop) (place (list-ref t 4) (lambda (kind _) (k (if (and (eq? kind 'never) (= (segment-heap t) 0)) 'never 'needed) t))))   ; it tests itself
      ((return) (just-returns? (segment-cost t)))
      ((goto) (just-returns? (boxes (cddr t))))
      ((tail) (if (tests-or-returns? (cadr t)) (just-returns? (segment-cost t)) (k 'needed t)))
      ((call) (k (if (untested-call? t) 'never 'needed) t))
      (else (k 'needed t))))
  (place body finish))
;; Does this procedure make a test, or return, before it calls anything? That of %trap, which is called as if a primitive
;; had failed (`emit-call'), is shown by check-tests like that of all others: so it must not count on this for itself.
(define (tests-or-returns? f)
  (and (pair? f) (eq? (car f) 'known)
       (or (rarely-called? f) (eq? (cadr f) '%trap) (and (not (eq? (cadr f) 'apply)) (runtime-procedure? (cadr f))))))
(define (only-decides? t)
  (case (car t)
    ((let) (and (repeatable? (caddr t)) (only-decides? (cadddr t))))
    ((do) (and (repeatable? (cadr t)) (only-decides? (caddr t))))
    ((if) (and (repeatable? (cadr t)) (only-decides? (caddr t)) (only-decides? (cadddr t))))
    ((join) (and (only-decides? (cadddr t)) (only-decides? (list-ref t 4))))
    ((goto return) #t)
    (else #f)))
(define (repeatable? s)                  ; can s be done twice without anybody noticing? (%line and %blame! are for us)
  (or (atom? s) (memq (car s) '(free self global %global cell-ref %line %blame! %uninterrupted %inlining)) (op-flag? (car s) 'pure) (op-flag? (car s) 'fails)))

(define (operation-cost x s)             ; for x = s
  (define (result) (if (and x (flonum-var? x)) 0 2))
  (cond ((atom? s) (boxes (list s)))
        ((op-flag? (car s) 'test) (if (or (arithmetic? (car s)) (flonum-op? (car s))) 0 (boxes (cdr s))))
        ((eq? (car s) '%flcomplex) 3)
        ((or (arithmetic? (car s)) (flonum-op? (car s))) (result))
        ((find-host-function (car s)) => (lambda (f) (+ (boxes (cdr s)) (host-call-words f))))
        (else (+ (boxes (stored-as-words s))
                 (case (car s)
                   ((cons cell %open-pair) 2)
                   ((closure) (closure-size s))
                   ((vector %record %record-with-flonums %ratio) (length s))
                   ((%note-caller!) 2)
                   ((%leaf!) (if (and x (not (flonum-var? x)) (returns-double? leaf-signatures (list 'known (cadr s)))) 2 0))
                   (else (if (op-flag? (car s) 'alloc) (result) 0)))))))

;; The operands of s that it needs as words, not as doubles.
(define (stored-as-words s)
  (case (car s)
    ((%record-set-flonum! %f64vector-store! %f64vector-set! %set-f64-element!) (list-head (cdr s) 2))
    ((%leaf %leaf!) (leaf-words s))
    ((%record-with-flonums) (list-head (cddr s) (- (length (cddr s)) (cadr (cadr s)))))
    (else (cdr s))))

;; A flonum held as a C double becomes a word again where it is stored or
;; passed. If its exponent is extreme, this takes a box: 2 words.
(define (boxes atoms)
  (fold-left (lambda (n a) (if (and (var? a) (flonum-var? a)) (+ n 2) n)) 0 atoms))

;; What the space tests of the current segment must ask for. All of them, also
;; those of loops, use the total: any code of the segment may come next.
(define extra-space 0)
(define free-space 240)                  ; needs no asking: see RESERVE in vm.h
;; What is behind a jump to a label may take `usual-frame' more: see `credit-at-label'.
(define (set-extra-space! cost) (set! extra-space (if (<= (+ cost usual-frame) free-space) 0 (+ cost usual-frame))))

;; Does going around a loop use space? What it takes to leave it does not count:
;; the test at the start of the segment has made sure of that. targets: the labels
;; from this loop inwards that lead back to its start, with their parameters. A double that is passed to one
;; that is a word may need a box.
(define (iteration-allocates? t targets)
  (define (around? t)                    ; can t get there, without a call?
    (case (car t)
      ((let) (around? (cadddr t)))
      ((do) (around? (caddr t)))
      ((if) (or (around? (caddr t)) (around? (cadddr t))))
      ((goto) (and (assq (cadr t) targets) #t))
      ((join) (or (around? (cadddr t)) (around? (list-ref t 4))))
      ((loop) (around? (list-ref t 4)))
      (else #f)))
  (define (allocates? t) (iteration-allocates? t targets))
  (define (boxes-for? params args)
    (any (lambda (m) (and (not (flonum-var? (car m))) (> (boxes (cdr m)) 0))) (map list params args)))
  (case (car t)
    ((let) (or (and (> (operation-cost (cadr t) (caddr t)) 0) (around? (cadddr t))) (allocates? (cadddr t))))
    ((do) (or (and (> (operation-cost #f (cadr t)) 0) (around? (caddr t))) (allocates? (caddr t))))
    ((if) (or (and (> (operation-cost #f (cadr t)) 0) (around? t)) (allocates? (caddr t)) (allocates? (cadddr t))))
    ((goto) (let ((target (assq (cadr t) targets))) (and target (boxes-for? (cdr target) (cddr t)))))
    ((join) (or (allocates? (cadddr t))
                (iteration-allocates? (list-ref t 4) (if (around? (cadddr t)) (cons (cons (cadr t) (caddr t)) targets) targets))))
    ((loop) (or (and (boxes-for? (caddr t) (cadddr t)) (around? t))
                (iteration-allocates? (list-ref t 4) (if (around? t) (cons (cons (cadr t) (caddr t)) targets) targets))))
    (else #f)))
(define (low? p) (eq? (car p) 'low))
