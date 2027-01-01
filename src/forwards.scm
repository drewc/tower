;; Lists built from the front: core -> core, before lowering.
;;
;; The most frequent recursion in Scheme conses what it has computed onto what the rest gives:
;;
;;     (define (loop l) (if (null? l) '() (cons (f (car l)) (loop (cdr l)))))
;;
;; Nothing is left to do after the inner call but to fill the cdr of a pair whose car is known. So make the pair first, with a cdr
;; that is still open, and let a loop fill it. No frame for each element, no second visit when the recursion returns:
;;
;;     (define (loop l)
;;       (letrec ((on (lambda (l head last)                    ; the list from head to last is made, the cdr of last is open
;;                      (if (null? l) (done '() head last)
;;                          (let ((p (%open-pair (f (car l)))))
;;                            (on (cdr l) (link! last p) p))))))
;;         (if (null? l) '() (let ((p (%open-pair (f (car l))))) (on (cdr l) p p)))))
;;
;; This is tail recursion modulo cons: Friedman and Wise, Unwinding Structured Recursions into Iterations, 1975; as a transformation of
;; programs in OCaml: Bour, Clement, Scherer, Tail Modulo Cons, 2021.
;;
;; But in Scheme f can return twice, and each time the rest of the list must be a new one. Leijen and Lorenzen (Tail Recursion Modulo Context,
;; POPL 2023) copy the context if it is shared, which their reference counts tell. We have none, but only a continuation can return twice. So an
;; open cdr has a number, vm.open_end, and whoever captures the stack takes the next number. If last still has the current one, nobody has captured us
;; since that pair was made: we may fill it. Else what we have stays as it is for ever, and we begin another list, that remembers
;; this one (%detached in lib/base.scm). In the end all of them are joined, by copying all but the last. So each capture costs
;; a constant amount, as before, and no list that has been returned ever changes.
;;
;; If all that is called in the procedure is known, and calls nothing but such procedures, no call can return twice, and no test is needed.
;; (That a thread is interrupted, and its stack saved, does not matter: it goes on once.)
;;
;; What is seen of it: frames that are missing in backtraces, as after tail calls. So not in the debugger, nor in the REPL.

(define forwards-limit 400)              ; operations in the body, which will exist twice
(define forwards-twice 20)               ; in the call of itself, if that shall exist twice in there

(define local-procedures '())            ; in this item: ((variable . lambda) ...)
(define (procedure-of f)                 ; the lambda that is called by (call f ...), or #f
  (if (record? f) (let ((b (assq f local-procedures))) (and b (cdr b)))
      (and (eq? (car f) 'global)
           (let ((g (global-info (cadr f)))) (and (or (known-global? g) (global-linked? g)) (global-procedure? g) (global-value g))))))

(define (build-forwards x)               ; x: an item of a program
  (set! local-procedures '())
  (if (and (eq? (car x) 'define) (global-procedure? (global-info (cadr x))))
      (list 'define (cadr x) (forwards-version (lambda (f) (self? f (cadr x))) (forwards-inside (caddr x))))
      (forwards-inside x)))
(define (forwards-inside x)
  (if (and (pair? x) (memq (car x) '(let letrec)))
      (for-each (lambda (b) (if (and (lambda-form? (cadr b)) (not (assigned? (car b)))) (set! local-procedures (cons (cons (car b) (cadr b)) local-procedures))))
                (cadr x)))
  (let ((x (map-core forwards-inside x)))
    (if (and (pair? x) (memq (car x) '(let letrec)))
        (list (car x)
              (map (lambda (b) (if (and (lambda-form? (cadr b)) (not (assigned? (car b))))
                                   (list (car b) (forwards-version (lambda (f) (eq? f (car b))) (cadr b)))
                                   b))
                   (cadr x))
              (caddr x))
        x)))

(define (forwards-version me? e)         ; e: a lambda; me?: does a variable stand for it?
  (define params (caddr e))
  (define (my-call? x) (and (eq? (car x) 'call) (me? (cadr x)) (= (length (cddr x)) (length params))))
  ;; (first . rest) if x makes a pair and nothing else happens after its cdr has been computed; or #f.
  (define (parts x)
    (match x
      (('prim 'cons a d) (cons a d))
      (('let ((v d)) ('prim 'cons a b)) (and (eq? b v) (atom? a) (not (eq? a v)) (or (pair? a) (not (assigned? a))) (cons a d)))
      (_ #f)))
  (define (ends-in-me? x)
    (and (pair? x)
         (case (car x)
           ((call) (my-call? x))
           ((if) (or (ends-in-me? (caddr x)) (ends-in-me? (cadddr x))))
           ((begin) (ends-in-me? (last x)))
           (else (let ((p (parts x))) (if p (ends-in-me? (cdr p)) (and (memq (car x) '(let letrec)) (ends-in-me? (caddr x)))))))))
  (define (list-maker? x) (let ((p (parts x))) (and p (ends-in-me? (cdr p)))))
  (define (makes-list? x)                ; at its end, somewhere?
    (and (pair? x)
         (or (list-maker? x)
             (case (car x)
               ((if) (or (makes-list? (caddr x)) (makes-list? (cadddr x))))
               ((begin) (makes-list? (last x)))
               ((let letrec) (makes-list? (caddr x)))
               (else #f)))))
  (define on (new-var (cadr e)))
  (define done (new-var 'done))
  (define quiet? (not (may-return-twice? (list-ref e 4) me?)))
  ;; x at the end of the procedure. The list so far goes from head to end, or there is none: then these are #f.
  (define (ending x head end)
    (define (again x) (ending x head end))
    (cond ((list-maker? x)
           (let* ((l (parts x)) (a (new-var temporary-v)) (p (new-var temporary-t)) (open-pair (list 'prim '%open-pair a)))
             (define (with v e body) (list 'let (list (list v e)) body))
             (define (detached p) (list 'call '(global %detached) head end p))
             (with a (car l)
               (cond (quiet?
                      (with p (list 'prim 'cons a ''())
                        (if head (list 'begin (list 'prim '%set-cdr! end p) (ending (cdr l) head p)) (ending (cdr l) p p))))
                     ((not head) (with p open-pair (ending (cdr l) p p)))
                     ((and (my-call? (cdr l)) (within? (cdr l) forwards-twice (lambda (x) #f)))     ; the usual way needs no join
                      (let ((q (new-var temporary-t)) (h (new-var temporary-t)))
                        (list 'if (list 'prim '%open? end)
                              (with p (list 'prim 'cons a (list 'prim '%cdr end)) (list 'begin (list 'prim '%set-cdr! end p) (ending (cdr l) head p)))
                              (with q open-pair (with h (detached q) (ending (fresh-copy (cdr l)) h q))))))
                     (else
                      (let ((h (new-var temporary-t)))
                        (with p open-pair
                              (with h (list 'if (list 'prim '%open? end) (list 'begin (list 'prim '%set-cdr! end p) head) (detached p))
                                    (ending (cdr l) h p)))))))))
          ((not head)
           (if (makes-list? x) (inside x again) x))
          ((and (pair? x) (my-call? x)) (cons 'call (cons on (append (cddr x) (list head end)))))
          ((and (pair? x) (or (memq (car x) '(if let letrec)) (and (eq? (car x) 'begin) (or (not (marked-call? x)) (my-call? (caddr x))))))
           (inside x again))
          ((and (pair? x) (eq? (car x) 'call) (self? (cadr x) '%trap)) x)
          (else (list 'call done x head end))))
  (define (inside x f)                   ; f for the expressions at its end
    (case (car x)
      ((if) (list 'if (cadr x) (f (caddr x)) (f (cadddr x))))
      ((begin) (append (list-head x (- (length x) 1)) (list (f (last x)))))
      (else (list (car x) (cadr x) (f (caddr x))))))
  (define (procedure name vars body) (list 'lambda name vars #f body (list-ref e 5)))
  ;; A tree: what makes the element calls us again, perhaps by way of others. If all calls are known, a direct function does that better
  ;; (docs/DIRECT.md); and the lists in trees are most often so short that beginning and ending them costs more than we gain (nboyer: +9%).
  (define seen '())
  (define (calls-me? x)
    (core-any? (lambda (y)
                 (and (pair? y) (eq? (car y) 'call)
                      (or (me? (cadr y))
                          (let ((f (procedure-of (cadr y))))
                            (and f (not (memq f seen)) (< (length seen) 100)
                                 (begin (set! seen (cons f seen)) (calls-me? (list-ref f 4))))))))
               x))
  (define (calls-between? x)
    (or (and (list-maker? x) (calls-me? (car (parts x))))
        (and (pair? x) (case (car x) ((if) (or (calls-between? (caddr x)) (calls-between? (cadddr x)))) ((begin) (calls-between? (last x))) ((let letrec) (calls-between? (caddr x))) (else #f)))))
  (if (or (list-ref e 3) (not (makes-list? (list-ref e 4))) (calls-between? (list-ref e 4)) (not (within? e forwards-limit (lambda (x) #f)))) e
      (let* ((copy (fresh-copy e)) (v (new-var temporary-v)) (head (new-var temporary-t)) (end (new-var temporary-t)) (h (copy-var head)) (l (copy-var end)))
        (procedure (cadr e) params
          (list 'letrec
                (list (list done (procedure 'done (list v head end)
                                   (let ((usual (list 'begin (list 'prim '%set-cdr! end v) head)))
                                     (if quiet? usual
                                         (list 'if (list 'if (list 'prim '%open? end) (list 'prim 'pair? head) ''#f) usual
                                               (list 'call '(global %joined) head end v)))))))
                (list 'letrec
                      (list (list on (procedure (cadr e) (append (caddr copy) (list h l)) (ending (list-ref copy 4) h l))))
                      (ending (list-ref e 4) #f #f)))))))

;; A copy with counts, of something that was copied before: then its variables may still have what replaced them.
(define (fresh-copy e) (forget-renaming! e) (counted-copy e))
(define (forget-renaming! x)               ; a variable that has been copied has its copy where its type will be: see copy-core
  (if (record? x) (set-var-type! x #f)
      (begin (if (and (pair? x) (eq? (car x) 'set-local!)) (set-var-type! (cadr x) #f))
             (for-each-core forget-renaming! x))))

;; Can a call in x return more than once? If something is called that we do not know, or that calls such. me?: a call of this is none.
(define quiet-globals (make-table))      ; name -> #t, or #f if a call in there may return twice; for a program
(define captures '(apply call/cc %call/cc-or %exit-to %call-at %suspend %load-module %run-command %replay))      ; of the runtime
(define (may-return-twice? x me?)
  (define looked-at '())                 ; globals, if all is well with the others
  (define locals-looked-at '())          ; and procedures that are local outside of x
  (define (known? g) (and (or (known-global? g) (global-linked? g)) (global-procedure? g)))
  (define (loud? x known-locals me?)
    (define (inside? x) (loud? x known-locals me?))
    (cond ((not (pair? x)) #f)
          (else
           (case (car x)
             ((quote global) #f)
             ((set-local! set-global!) (inside? (caddr x)))
             ((lambda) #f)               ; to make it calls nothing
             ((let letrec)
              (let ((known-locals (append (map car (filter (lambda (b) (and (lambda-form? (cadr b)) (not (assigned? (car b))))) (cadr x))) known-locals)))
                (define (inside? x) (loud? x known-locals me?))
                (or (any (lambda (b) (inside? (if (lambda-form? (cadr b)) (list-ref (cadr b) 4) (cadr b)))) (cadr x)) (inside? (caddr x)))))
             ((prim hint) (or (find-host-function (cadr x)) (memq (cadr x) '(%tail-apply %return-to)) (any inside? (cddr x))))
             ((call)
              (or (let ((f (cadr x)))
                    (cond ((me? f) #f)
                          ((record? f) (not (or (memq f known-locals) (memq f locals-looked-at) (quiet-local? f))))
                          ((eq? (car f) 'global) (loud-global? (cadr f)))
                          (else #t)))
                  (any inside? (cddr x))))
             (else (any inside? (cdr x)))))))
  (define (quiet-local? f)
    (let ((p (procedure-of f)))
      (and p (begin (set! locals-looked-at (cons f locals-looked-at)) (not (loud? (list-ref p 4) '() (lambda (f) #f)))))))
  (define (loud-global? name)
    (cond ((or (eq? name '%trap) (rare-procedure? name)) #f)
          ((table-has? quiet-globals name) (not (table-ref quiet-globals name #f)))
          ((memq name looked-at) #f)
          ((runtime-procedure? name) (memq name captures))
          (else
           (let ((g (global-info name)))
             (or (not (known? g))
                 (begin
                   (set! looked-at (cons name looked-at))
                   (let ((loud (loud? (list-ref (global-value g) 4) '() (lambda (f) #f))))
                     (if loud (table-set! quiet-globals name #f))
                     loud)))))))
  (let ((loud (loud? x '() me?)))
    (if (not loud) (for-each (lambda (n) (table-set! quiet-globals n #t)) looked-at))
    loud))
