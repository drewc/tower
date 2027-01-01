;; Direct functions in C: the printer for what src/direct.scm has decided. See docs/DIRECT.md; the macros are in runtime/c/vm.h.

(define direct-names (make-table))       ; label -> named: the function
(define (named-direct label)
  (named-in direct-names label (lambda (label) (new-named (unique-name (string-append "d_" (c-name label))) #f))))
(define (direct-name label) (need! (named-direct label)))
;; A direct function whose trampoline can carry its words: no double among its parameters, and not returning one. The others stay plain C.
(define (direct-trampolinable? f)
  (let ((s (called-signature direct-signatures f)))
    (and (not (returns-double? direct-signatures f))
         (not (and s (any (lambda (x) x) (signature-params s)))))))
(define (direct-label-trampolinable?) (direct-trampolinable? (list 'known direct-label)))

;; `stopping' is a label behind what is inside of it, if anybody goes there. Then its variables are in scope.
(define current-stop #f)                 ; (label . used?), or #f when we are not in such a function; in a leaf: what to do
;; What f writes is operation s. If it can stop, src/direct.scm must have known that.
(define (emit-that x s f)
  (if (and stop-often? (pair? current-stop) (can-fail? x s)) (emit "    if (STOP_NOW) " (stop-c) ";\n"))
  (let ((before ways-out))
    (let ((result (f)))
      (if (not (or (= before ways-out) (can-fail? x s))) (error "compiler: this operation can stop a direct function:" s))
      result)))
(define ways-out 0)                      ; how many have been written
(define (stop-c)
  (set! ways-out (+ ways-out 1))
  (if (string? current-stop) current-stop
      (begin (set-cdr! current-stop #t) (string-append "goto " (car current-stop)))))
(define returned #f)                     ; the C of the word that the last call has returned
(define (stopping-c how)
  (define outer current-stop)
  (define (stop frame args pushed)
    (define boxes? (> (boxes (append frame args)) 0))
    (let ((c (string-append "{ " (if boxes? (late-boxes-c) "") "STACK_END(" (number->string (if pushed (length frame) 0)) ");"
                            (if pushed (emitted (lambda () (emit-saved "PUSHED" (map atom-c frame)))) ""))))
      (lambda (call)
        (if (or boxes? (direct-result-double?)) (string-append c " " call "; " (if boxes? (boxes-made-c) "") (return-stopped-c) "; }")
            (string-append c " word r_ = " call "; return " (result-c "r_") "; }")))))
  (set! current-stop #f)                 ; now flonums get boxes, if they need them
  (let ((c (match how
             (('at to frame self . args)
              ((stop frame args #t)
               (string-append "rt_stop(" (commas (cons* "sp" (segment-c to) (if self "self" "NOTHING") (number->string (length args)) (map atom-c args))) ")")))
             (('behind x to frame)
              ((stop '() (cons x frame) #f)
               (string-append "rt_stop_returning(" (commas (cons* "sp" returned (segment-c to) (number->string (length frame)) (map atom-c frame))) ")"))))))
    (set! current-stop outer)
    c))
;; Boxes that are made when a function stops: the end of the heap is in `hp' if it allocates, else in vm.hp.
(define (late-boxes-c)
  (if (not (boxing? direct-label)) (error "compiler: a direct function stops with flonums, but it does not know where the heap ends:" direct-label))
  (if (allocating? direct-label) "BOXES_ALLOWED(); " "LATE_BOXES(); "))
(define (boxes-made-c) (if (allocating? direct-label) "" "vm.hp = hp; "))
(define (return-stopped-c)
  (cond ((not (direct-result-double?)) (string-append "return " (result-c "STOPPED")))
        ((allocating? direct-label) "vm.hp = hp; return STOPPED_DOUBLE")
        (else "return STOPPED_DOUBLE")))
(define (result-c c) (if (allocating? direct-label) (string-append "WITH_HP(" c ")") c))
(define (direct-parts-c f room args)
  (define (all) (map atom-c args))
  (define s (called-signature direct-signatures f))
  (cons room (append (if (allocating? (cadr f)) '("hp") '()) (if (pair? (cddr f)) (list (atom-c (caddr f))) '())
                     (if s (map (lambda (a double?) (without-parentheses (if double? (atom-double-c a) (atom-c a)))) args (signature-params s)) (all)))))
(define (direct-macro kind name parts)   ; kind: DIRECT_CALL, DIRECT_CALL_HP or DIRECT_TAIL; parts: the arguments in C
  (string-append kind "_" (number->string (length parts)) "(" name ", " (commas parts) ")"))
(define (direct-call-c f room args)      ; the arguments must have been tested: `emit-flonum-tests'
  (let ((parts (direct-parts-c f room args)) (name (direct-name (cadr f))))
    (if (direct-trampolinable? f)
        (direct-macro (if (allocating? (cadr f)) "DIRECT_CALL_HP" "DIRECT_CALL") name parts)
        (string-append name "(" (commas parts) ")"))))
(define (direct-tail-c f room args)      ; a tail call, or a jump in the trampoline
  (direct-macro "DIRECT_TAIL" (direct-name (cadr f)) (direct-parts-c f room args)))
(define (emit-flonum-tests f args)       ; what is passed as a double must be one
  (let ((l (arguments-to-test direct-signatures f args)))
    (if (and stop-often? (pair? l)) (emit "    if (STOP_NOW) " (stop-c) ";\n"))
    (for-each (lambda (a) (emit "    if (UNLIKELY(!IS_FLONUM(" (atom-c a) "))) " (stop-c) ";\n")) l)))
;; Before a call by a function that has the end of the heap in hp, of one that has not, but looks for it in vm.hp; and when that one has stopped
(define (needs-hp-in-vm? f) (and (allocating? direct-label) (not (allocating? (cadr f))) (boxing? (cadr f))))
(define (direct-declaration label name params)       ; params: declarations
  (string-append "DIRECT " (cond ((returns-double? direct-signatures (list 'known label)) "double ") ((allocating? label) "value_and_hp ") (else "word ")) name
                 "(" (commas (cons "word room" (append (if (allocating? label) '("word *hp") '()) params))) ")"))
(define start-used? #f)                  ; does it call itself last? Then there is a label, `start`
(define direct-params '())
(define direct-quiet? #f)                ; is what we write code under (declare (not interrupts-enabled))? See cut.scm

;; The function that is the rest of the one that we write, if it has one; `again' then starts with the head.
(define direct-rest #f)
(define (rest-parts-c room args)
  (cons room (append (if (allocating? direct-label) '("hp") '()) (if direct-self '("self") '()) args)))
(define (rest-call-c room args)
  (let ((parts (rest-parts-c room args)) (name (need! direct-rest)))
    (if (direct-label-trampolinable?)
        (direct-macro (if (allocating? direct-label) "DIRECT_CALL_HP" "DIRECT_CALL") name parts)
        (string-append name "(" (commas parts) ")"))))
(define (rest-tail-c room args)
  (direct-macro "DIRECT_TAIL" (need! direct-rest) (rest-parts-c room args)))

;; A call at the end is a jump, always. But GCC 16 calls itself without end (find_tail_calls) when there is a loop that calls nothing before a return, as in
;; some low-level procedures. If we call such, we do not insist: a callee that can lead back to us is not called then, see `direct-callee?', so space stays bounded.
(define (last-call-c) (if (calls-low? direct-label) "    return " "    GOTO "))
;; A plain C tail call (no musttail, doubles keep their C type) leaves the caller's frame: charge room for it.
(define tail-room "TAIL_ROOM(2)")
(define (emit-tail-left) (emit "    if (!TAIL_LEFT) " (stop-c) ";\n"))

(define (emit-return-of-word t)
  (emit "    return " (result-c (if (var? (cadr t)) (string-append "NOT_STOPPED(" (atom-c (cadr t)) ")") (atom-c (cadr t)))) ";\n"))
(define (emit-direct t)
  (case (car t)
    ((stopping)
     (let ((outer current-stop) (stop (cons (string-append "stop" (number->string (next-temporary))) #f)) (how (stopping-c (cadr t))))
       (set! current-stop stop)
       (before-more (lambda () (emit-direct (caddr t))))       ; nothing falls through to what is behind: the label comes between
       (if (cdr stop) (emit "  " (car stop) ":\n    " how ";\n"))
       (set! current-stop outer)))
    ((stop) (emit "    " (stop-c) ";\n"))
    ((let) (emit-that (cadr t) (caddr t) (lambda () (emit-op (cadr t) (caddr t)))) (emit-direct (cadddr t)))
    ((do)
     (let ((s (cadr t)))
       (case (car s)
         ((%stack-left) (emit "    if (!STACK_LEFT) " (stop-c) ";\n"))
         ((%heap-left) (emit "    if (!HEAP_LEFT(" (cadr s) ")) " (stop-c) ";\n"))
         ((%no-interrupt)                ; not between two rounds of a tiny loop
          (if (not (and (eq? (car (caddr t)) 'goto) (next-round? (cadr (caddr t)))))
              (emit "    if (!" (if direct-quiet? "NO_COLLECT" "NO_INTERRUPT") ") " (stopping-c (cadr s)) ";\n")))
         (else (emit-that #f s (lambda () (emit-op #f s)))))
       (emit-direct (caddr t))))
    ((return)
     (if (direct-result-double?) (emit (if (allocating? direct-label) "    vm.hp = hp; return " "    return ") (without-parentheses (atom-double-c (cadr t))) ";\n")
         (emit-return-of-word t)))
    ((if) (emit-arm (emit-that #f (cadr t) (lambda () (condition-c (cadr t)))) (lambda () (emit-direct (caddr t)))) (emit-direct (cadddr t)))
    ((rest)
     (if (and (direct-label-trampolinable?) (not (calls-low? direct-label)))
         (emit "    " (rest-tail-c "room" (map var-c (cdr t))) ";\n")
         (begin (emit-tail-left)
                (emit (last-call-c) (rest-call-c tail-room (map var-c (cdr t))) ";\n"))))
    ((again)
     (emit-flonum-tests (list 'known direct-label) (cdr t))
     (if direct-rest
         (if (and (direct-label-trampolinable?) (not (calls-low? direct-label)))
             (emit "    " (direct-tail-c (list 'known direct-label) "room" (cdr t)) ";\n")
             (begin (emit-tail-left)
                    (emit (last-call-c) (direct-call-c (list 'known direct-label) tail-room (cdr t)) ";\n")))
         (begin (assign-parallel direct-params (cdr t)) (set! start-used? #t) (emit "    goto start;\n"))))
    ((tail)                              ; what does not allocate never comes back to what does: so if this is no jump for C, it does no harm
     (emit-flonum-tests (cadr t) (caddr t))
     (let* ((trampoline-tail? (and (eq? (allocating? direct-label) (allocating? (cadr (cadr t))))
                                   (direct-label-trampolinable?) (direct-trampolinable? (cadr t)) (not (calls-low? direct-label))))
            (c (direct-call-c (cadr t) (if trampoline-tail? "room" tail-room) (caddr t))))
       (if (not trampoline-tail?) (emit-tail-left))
       (cond ((eq? (allocating? direct-label) (allocating? (cadr (cadr t))))
              (if trampoline-tail?
                  (emit "    " (direct-tail-c (cadr t) "room" (caddr t)) ";\n")
                  (emit (last-call-c) c ";\n")))
             ((direct-result-double?) (emit "    vm.hp = hp;\n" (last-call-c) c ";\n"))
             ((boxing? (cadr (cadr t))) (emit "    vm.hp = hp; word r_ = " c "; hp = vm.hp; return " (result-c "r_") ";\n"))
             (else (emit "    HP_IN_VM; return " (result-c c) ";\n")))))
    ((call)
     (match t
       ((_ x f args to frame rest . origin)
        (emit-flonum-tests f args)
        (let* ((double? (returns-double? direct-signatures f)) (convert? (and x (flonum-var? x) (not double?)))
               (r (if (and x (not convert?)) (var-c x) (string-append "r" (number->string (next-temporary))))) (n (length frame)) (back (return-c to #f origin))
               (boxes? (> (boxes frame) 0)) (outer current-stop))
          (let ((c (direct-call-c f (string-append "room - " (number->string (+ n 1)) " * sizeof(word)") args)))
            (if (needs-hp-in-vm? f) (emit "    vm.hp = hp;\n"))
            (cond (double? (emit (if (allocating? direct-label) "    HP_IN_VM; double " "    double ") r " = " c ";" (if (allocating? (cadr f)) " hp = vm.hp;" "") "\n"))
                  ((allocating? (cadr f))
                   (let ((both (string-append "b" (number->string (next-temporary)))))
                     (emit "    value_and_hp " both " = " c "; word " r " = VALUE_OF(" both "); hp = HP_OF(" both ");\n")))
                  (else (emit (if (allocating? direct-label) "    HP_IN_VM; word " "    word ") r " = " c ";\n"))))
          (emit (if double? (string-append "    if (DOUBLE_STOPPED(" r ")) { ") (string-append "    if (UNLIKELY(" r " == STOPPED)) { "))
                (if (needs-hp-in-vm? f) "hp = vm.hp; " "") (if boxes? (late-boxes-c) "") "LATE_FRAME(" n ", " back ");")
          (set! current-stop #f)         ; if a word needs a box, it is made now
          (emit-saved "SAVED" (map atom-c frame))
          (set! current-stop outer)
          (emit " " (if boxes? (boxes-made-c) "") (return-stopped-c) "; }\n")
          (if convert? (emit "    " (declare-c x) " = FLONUM_OR_ZERO(" r ");\n"))
          (set! returned (cond ((not double?) r) (x (string-append "FLO(" r ")")) (else "VOID")))       ; nobody needs it: no box
          (emit-direct rest)))))
    ((join) (emit-join (cadr t) (caddr t) (lambda () (emit-direct (list-ref t 4))) (lambda () (emit-direct (cadddr t)))))
    ((loop)
     (match t
       ((_ l params inits body rounds)
        (let ((entry (cons l #f)) (outer direct-quiet?))
          (set! direct-quiet? (label-quiet? l))
          (for-each (lambda (p a) (emit "    " (declare-c p) " = " (as-variable p a) ";\n")) params inits)
          (set! inline-labels (cons entry inline-labels))
          (emit "  " (label-c l) ":;\n")
          (emit-rounds l rounds (lambda () (emit-direct body)))
          (set! inline-labels (delete-entry entry inline-labels))
          (set! direct-quiet? outer)))))
    ((goto)
     (let ((l (cadr t)))
       (when (not (comes-next? l (cddr t)))
         (set-cdr! (assq l inline-labels) #t)
         (assign-parallel (cadr (cdr (assq l label-code))) (cddr t))
         (emit "    goto " (if (car (cdr (assq l label-code))) (round-label l) (label-c l)) ";\n"))))))

(define (emit-quick t)                   ; from `quick-ways', in a segment
  (case (car t)
    ((stop) (emit "    " (stop-c) ";\n"))
    ((let) (emit-op (cadr t) (caddr t)) (emit-quick (cadddr t)))
    ((do) (emit-quick (caddr t)))        ; a mark: %uninterrupted or %inlining
    ((if) (emit-arm (condition-c (cadr t)) (lambda () (emit-quick (caddr t)))) (emit-quick (cadddr t)))
    (else (emit "    RETURN(" (atom-c (cadr t)) ");\n"))))

;; The function for a procedure whose segments start with `segment`, which is called `entry`; and if this is not `name`, a
;; segment `name` that tries the function first, unless the call is a leaf.
(define (emit-direct-procedure name label entry segment params closure? plain)
  (define signature (or (table-ref direct-signatures label #f) (make-signature (map (lambda (p) #f) params) #f '())))
  (define start (named-c entry))
  (define body #f)
  (define declaration #f)
  (define split #f)
  (define (declared vars) (append (if closure? '("word self") '()) (map declare-c vars)))
  (define (emit-body form)
    (set! direct-params params) (set! start-used? #f)
    (set! direct-quiet? (and (segment? segment) (segment-quiet segment)))
    (let ((function (emitted (lambda () (emit-direct form)))))
      (emit "    " (if (allocating? label) "IN_DIRECT" "IN_DIRECT_NO_HP") ";\n" (if start-used? "  start:;\n" "") function)))
  (define (emit-functions!)
    (let ((form (direct-form label params closure? segment body)))
      (set! split (split-direct form))
      (check-direct form)
      (set! declaration (direct-declaration label (direct-name label) (declared params)))
      (set! direct-rest (and split (new-named (unique-name (string-append (direct-name label) "_rest")) #f)))
      (define-inline! (named-direct label) (string-append (if split "HEAD " "inline ") declaration)
        (comment-text label (map var-name params))
        (lambda () (need! entry) (emit-body (if split (car split) form))))
      (if split
          (define-inline! direct-rest (string-append "static inline " (direct-declaration label (named-c direct-rest) (declared (cadr split)))) "the rest"
            (lambda () (need! entry) (emit-body (cddr split)))))
      (set! direct-rest #f)))
  (let* ((new '()) (plain (holding-doubles signature (lambda () (with-double-results plain (signature-result? signature) (lambda (y) (set! new (cons y new))))))))
    (holding-doubles (make-signature (signature-params signature) (signature-result? signature) (append new (signature-doubles signature)))
      (lambda () (set! body (annotate-live (with-resumptions label plain))) (emit-functions!))))
  (emit "\nextern " declaration ";\n")  ; other parts may have a copy, but the definition for all is here
  (when (not (eq? name start))
    (emit "\nSEGMENT(" name ") {\n")
    (enter-with params)
    (set! current-stop (list "recursive"))
    (emit-quick (quick-ways body))
    (set! current-stop #f)
    (let* ((doubles (map car (filter cdr (map cons params (signature-params signature)))))
           (parts (cons "room" (append (if (allocating? label) '("hp") '()) (if closure? '("self") '())
                                       (map (lambda (p double?) (if double? (atom-double-c p) (var-c p))) params (signature-params signature)))))
           (call (if (direct-trampolinable? (list 'known label))
                     (direct-macro (if (allocating? label) "DIRECT_CALL_HP" "DIRECT_CALL") (direct-name label) parts)
                     (string-append (direct-name label) "(" (commas parts) ")"))))
      (emit "  recursive:\n")
      (if (pair? doubles) (emit "    if (" (string-join (map (lambda (p) (string-append "IS_FLONUM(" (var-c p) ")")) doubles) " && ") ")\n"))
      (emit "    TRY_DIRECT" (cond ((signature-result? signature) "_DOUBLE(") ((allocating? label) (if (boxing? label) "_HP_BOXING(" "_HP(")) ((boxing? label) "_BOXING(") (else "("))
            call ");\n"))
    (emit-jump start "self" (map var-c params))
    (emit "}\n")))

;; ---- The library ----------------------------------------------------------------------------------------

;; The library is compiled apart. Programs call its direct functions as functions that GCC does not see: `functions-for-programs' in leaves.scm.
(define (direct-for-programs procs)
  (append-map (lambda (p) (if (and (direct-version (cadr p)) (table-has? linked-names (cadr p))) (list (list (cadr p) (direct-args-of (cadr p)) (allocating? (cadr p)) (boxing? (cadr p)))) '())) procs))
(define (note-library-direct! label args allocating? boxing?)
  (table-set! direct-table label 'library) (table-set! args-of-direct label args) (if allocating? (table-set! allocating label #t)) (if boxing? (table-set! boxing label #t))
  (let ((name (named-direct label)))
    (set-named-foreign?! name #t)
    (set-named-declaration! name (string-append (direct-declaration label (named-c name) (map (lambda (i) "word") (iota (- args (if allocating? 1 0))))) ";\n"))))

;; ---- Why not? ---------------------------------------------------------------------------------------------

;; With TOWER_CALLS in the environment, the C says for each procedure what keeps it from being direct, and for each frame which procedure is called;
;; tools/count-calls puts this together with how often each happens.
(define tell-calls? #f)
(define (tell-obstacles! proc)
  (when tell-calls?
    (emit "/*@ (procedure " (procedure-name (cadr proc)) " " (cond ((direct-version (cadr proc)) => symbol->string) (else "none"))
          (if (branches? (list-ref proc 5) (lambda (l) (eq? l (cadr proc)))) " branches" " -"))
    (for-each (lambda (o)
                (emit " " (cond ((symbol? o) (symbol->string o))
                                ((eq? (car o) 'size) (string-append "(size " (number->string (cadr o)) ")"))
                                (else (string-append "(callee " (procedure-name (cadr o)) ")")))))
              (direct-obstacles proc))
    (emit ") */\n")))
