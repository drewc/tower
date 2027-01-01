;; Liveness: which variables will still be needed?
;;
;; Annotates a procedure body for the back end:
;;   (call x F args T)  becomes  (call x F args T live)  the variables T needs, except x;
;;                      for exact arithmetic the operands, too, so that the debugger can show them
;;   (label-info l)     becomes the variables needed at join or loop l, besides
;;                      its parameters

;; Sets are lists without duplicates. While walking up the tree, a set may
;; also contain labels, standing for whatever is live there.
(define (adjoin x set) (if (memq x set) set (cons x set)))
(define (union a b) (fold-left (lambda (set x) (adjoin x set)) b a))
(define (without x set) (if (memq x set) (delete x set) set))
(define (without-all l set) (fold-left (lambda (set x) (without x set)) set l))

(define (add-atoms l set)
  (fold-left (lambda (set a) (if (record? a) (adjoin a set) set)) set l))
(define (add-operands s set)             ; the variables read by operation s
  (cond ((record? s) (adjoin s set))
        ((memq (car s) '(quote proc free self global %global)) set)
        (else (add-atoms (cdr s) set))))

(define live-out '())                    ; second result of `annotate`

(define (annotate t)
  (define (result set t) (set! live-out set) t)
  (case (car t)
    ((let) (let ((rest (annotate (cadddr t))))
             (result (add-operands (caddr t) (without (cadr t) live-out))
                     (node4 'let (cadr t) (caddr t) rest (cddddr t)))))
    ((do) (let ((rest (annotate (caddr t))))
            (result (add-operands (cadr t) live-out) (node3 'do (cadr t) rest (cdddr t)))))
    ((call) (let* ((rest (annotate (list-ref t 4))) (live (without (cadr t) live-out)))
              (result (add-operands (caddr t) (add-atoms (cadddr t) live))
                      (node5 'call (cadr t) (caddr t) (cadddr t) rest
                             (cons (if (exact-procedure? (caddr t)) (add-atoms (cadddr t) live) live) (cdr (cddddr t)))))))
    ((tail) (result (add-operands (cadr t) (add-atoms (caddr t) '())) t))
    ((return) (result (add-atoms (cdr t) '()) t))
    ((goto) (result (add-atoms (cddr t) (list (cadr t))) t))
    ((if) (let* ((a (annotate (caddr t))) (la live-out) (b (annotate (cadddr t))))
            (result (add-operands (cadr t) (union la live-out)) (node4 'if (cadr t) a b (cddddr t)))))
    ((join) (match t
              ((_ j params after body)
               (let* ((after (annotate after)) (la (without-all params live-out)) (body (annotate body)))
                 (set-label-info! j la)
                 (result (if (memq j live-out) (union la (without j live-out)) live-out)
                         (list 'join j params after body))))))
    ((loop) (match t
              ((_ l params inits body)
               (let* ((body (annotate body)) (live (without l (without-all params live-out))))
                 (set-label-info! l live)
                 (result (add-atoms inits live) (list 'loop l params inits body))))))))

;; Replace labels in the sets by what is live there. Outer labels come first,
;; so by the time a label is met its own set holds only variables. This turns the order of a set around, but
;; at a join that is there only for a leaf (leaves.scm): a backtrace shall show the variables as without it.
(define (expand-labels! t)
  (define (expanded set)
    (fold-left (lambda (acc x) (if (label? x) (union (if (memq x leaf-joins) (reverse (label-info x)) (label-info x)) acc) (adjoin x acc))) '() set))
  (let walk ((t t))
    (case (car t)
      ((let) (walk (cadddr t)))
      ((do) (walk (caddr t)))
      ((call) (set-car! (list-tail t 5) (expanded (list-ref t 5))) (walk (list-ref t 4)))
      ((if) (walk (caddr t)) (walk (cadddr t)))
      ((join) (set-label-info! (cadr t) (expanded (label-info (cadr t))))
              (walk (cadddr t)) (walk (list-ref t 4)))
      ((loop) (set-label-info! (cadr t) (expanded (label-info (cadr t))))
              (walk (list-ref t 4))))))

(define (annotate-live t)
  (let ((t (annotate t))) (expand-labels! t) (pack-captured! t) (place-in-frames! t) t))

;; A closure holds the variables that it has captured as long as it lives. So where two or more of them are still needed, one
;; word is saved in their place, the closure, and they are fetched from it again when they are used. A `pack' in a set stands for that.
;; It is always in `self' where a segment goes on: jumps to joins and loops pass it there.
;; If a set at a label has one, so do all sets on the way there: they contain these variables, too. That is why it does not matter whether
;; one variable alone is worth it. But if one of the variables is not needed any more, what it holds must not live on because of that: then
;; each is saved. (Chez Scheme and Gambit keep the closure in frames in any case.)
(define-record pack vars)                ; ((variable . the operation that fetches it) ...)

(define captured-by-all 0)               ; if this is a clause (clauses.scm): the variables in the closure that it shares with others. It fetches only its own.

(define (pack-captured! t)
  (define places '())
  (define (all-fetched?) (>= (length (filter (lambda (e) (eq? (cadr e) 'free)) places)) captured-by-all))
  (define (note! t)
    (case (car t)
      ((let) (if (and (pair? (caddr t)) (memq (car (caddr t)) '(free self)))
                 (set! places (cons (cons (cadr t) (caddr t)) places)))
             (note! (cadddr t)))
      ((do) (note! (caddr t)))))
  (define (packed set)
    (let ((inside (filter (lambda (e) (memq (car e) set)) places)))
      (if (or (null? inside) (null? (cdr inside)) (any (lambda (e) (and (eq? (cadr e) 'free) (not (memq (car e) set)))) places)) set
          (append (remove (lambda (x) (assq x places)) set) (list (make-pack (reverse inside)))))))
  (define (walk! t)
    (case (car t)
      ((let) (walk! (cadddr t)))
      ((do) (walk! (caddr t)))
      ((call) (set-car! (list-tail t 5) (packed (list-ref t 5))) (walk! (list-ref t 4)))
      ((if) (walk! (caddr t)) (walk! (cadddr t)))
      ((join) (set-label-info! (cadr t) (packed (label-info (cadr t)))) (walk! (cadddr t)) (walk! (list-ref t 4)))
      ((loop) (set-label-info! (cadr t) (packed (label-info (cadr t)))) (walk! (list-ref t 4)))))
  (when (not count-tests?)                ; else it is recorded: replay.c looks for variables in frames
    (note! t)
    (if (and (pair? places) (all-fetched?)) (walk! t))))
(define (pack-of set) (and (pair? set) (let ((x (last set))) (and (pack? x) x))))
