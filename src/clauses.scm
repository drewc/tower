;; A procedure of its own for each number of arguments.
;;
;; A local procedure with a rest parameter often does not want a list, but only looks what there is: (case-lambda ...) is one, and what others
;; write by hand, (lambda (x . more) (if (pair? more) (car more) ...)). If all that is done with the list is to take it apart, then
;; with n arguments we know the result of each test, and what is left is a procedure with n parameters. So we compute the body for 0, 1, 2... arguments
;; more than the required ones, until it does not look at the end of the list any more. The list is gone, and the other numbers of arguments
;; go to the procedure as it was written.
;;
;; All of them share one closure (CLOSURE_CODE in runtime/c/word.h). Whoever calls it with the usual number of arguments jumps to that
;; clause; with another one, after some comparisons. Calls that the compiler knows go to their clause, too, and if there are no others, no closure is made at all.
;; For global procedures, `split-clauses' in expand.scm does the same, before anything else, as their clauses are to be inlined.

(define clauses-early? #f)               ; are we asked by `computed-clauses' in expand.scm, before the optimizer?
;; Instead of (apply f x ... l): l holds the variables of the elements. Whether f takes so many is not for sure to matter, as nobody may ever call this clause. So
;; it is an error when it happens, and no warning: the optimizer does that for what it finds in a parameter, see `wrong-number?' there.
(define (call-with f+args l)
  (let ((f (car f+args)) (args (append (cdr f+args) l)))
    (cond (clauses-early? (let ((v (new-var 'procedure))) (list 'call (list 'lambda #f (list v) #f (cons 'call (cons v args)) '(#f)) f)))
          ((wrong-number? f args) (arity-error f args))
          (else (cons 'call (cons f args))))))

(define clauses-limit 200)               ; operations in the copies that we make, if the body stays, too
(define early-clauses-limit 100)         ; of global procedures, before anything is simplified. With 200, the C of the compiler is 3% longer; with 100, 0.4%

;; The clauses of a (case-lambda ...) share nothing, so each part of it is in one copy. What others write by hand can go on, after its test, with code that
;; then is in all copies, and stays in the body, too. If there were such a procedure in that code, each copy of it would again be copied, and so on: so only
;; the innermost of them get clauses.
(define (has-rest-lambda? x) (core-any? (lambda (x) (and (lambda-form? x) (list-ref x 3))) x))

(define (clauses-for params body)        ; ((parameters rest? body) ...), or '() if it does not pay
  (define rest-parameter (last params))
  (define required (- (length params) 1))
  (define description (case-description body))
  (define (small-list? p) (and (list? p) (<= (length p) max-taken)))
  (define all? (and description (every small-list? (vector-ref description 1))))       ; will the clauses cover all that does not fail?
  (define left (if clauses-early? early-clauses-limit clauses-limit))
  (define (fits-in? e) (or all? (within? e left (lambda (x) (set! left (- left 1)) #f))))
  (if (or (= clauses-limit 0) (assigned? rest-parameter) (and (not all?) (has-rest-lambda? body))) '()
      (let loop ((n 0) (found '()))
        (define (finish found) (cond ((null? found) '()) (all? (reverse found)) (else (reverse (cons (list params #t body) found)))))
        (cond ((> (+ required n) max-taken) (finish found))
              (else
               (let ((r (body-for params n body)))    ; (outcome looked? params body)
                 (case (car r)
                   ((wrong) (loop (+ n 1) found))
                   ((a-list) (if description (loop (+ n 1) found) (finish found)))
                   (else
                    (let ((clause (list (caddr r) #f (cadddr r))))
                      (cond ((not (fits-in? (caddr clause))) (finish found))
                            ((cadr r) (loop (+ n 1) (cons clause found)))
                            (else (finish (cons clause found)))))))))))))

;; What is left of the body if there are n arguments more than required: (outcome looked? parameters body). outcome: ok; or a-list, if
;; it wants the list itself; or wrong, if no clause takes so many. looked?: would it be something else with more arguments?
(define (body-for params n body)
  (define copy (fresh-copy (list 'lambda #f params #t body '(#f))))
  (define rest-parameter (last (caddr copy)))
  (define vars (map (lambda (i) (new-var (if (= n 1) (var-name rest-parameter) 'argument))) (iota n)))
  (define all-params (append (list-head params 0) (list-head (caddr copy) (- (length params) 1)) vars))
  (define looked? #f)
  (define inside 0)                      ; so many procedures in this one: if they get a wrong number of arguments, that is not our affair
  (define (look! x) (set! looked? #t) x)
  (call/cc
    (lambda (return)
      (define (give-up why) (return (list why #t all-params #f)))
      ;; known: ((variable . the variables with the elements of the list that it is) ...)
      (define (elements x known)         ; (variable ...), or #f if x is something else
        (cond ((record? x) (let ((e (assq x known))) (and e (cdr e))))
              (else (match x
                      (('prim 'cdr l) (let ((e (elements l known))) (and (pair? e) (cdr e))))
                      (_ #f)))))
      ;; (apply f x ... l) is (f x ... element ...): the elements of l, if x is such a call; or #f
      (define (applied x known)
        (and (pair? x) (eq? (car x) 'call) (member (cadr x) '((global apply) (global r7:apply))) (> (length x) 3) (elements (last x) known)))
      (define (walk x known)
        (let ((e (elements x known)))
          (cond ((pair? e) (give-up 'a-list))
                (e (look! ''()))
                ((record? x) x)
                ((applied x known) => (lambda (l) (look! (call-with (map (lambda (x) (walk x known)) (list-head (cddr x) (- (length x) 3))) l))))
                (else
                 (match x
                   (('prim (? (lambda (op) (memq op '(pair? null?))) op) l)
                    (let ((e (elements l known)))
                      (cond ((not e) (list 'prim op (walk l known)))
                            (else (if (null? e) (look! #f)) (if (eq? (eq? op 'pair?) (pair? e)) ''#t ''#f)))))
                   (('prim 'car l)
                    (let ((e (elements l known))) (if (pair? e) (car e) (list 'prim 'car (walk l known)))))
                   (('if test a b)
                    (let ((test (walk test known)))
                      (cond ((not (constant? test)) (list 'if test (walk a known) (walk b known))) ((cadr test) (walk a known)) (else (walk b known)))))
                   (('let ((v l)) b)
                    (let ((e (elements l known)))
                      (cond ((and e (not (assigned? v))) (walk b (cons (cons v e) known)))
                            (else (let ((value (walk l known)))
                                    (if (and (record? value) (memq value vars)) (set-var-name! value (var-name v)))
                                    (list 'let (list (list v value)) (walk b known)))))))
                   (('call ('global '%trap) ''arity . _) (if (and (= inside 0) (case-description x)) (give-up 'wrong) (map-core (lambda (x) (walk x known)) x)))
                   ((? lambda-form?)
                    (set! inside (+ inside 1))
                    (let ((f (map-core (lambda (x) (walk x known)) x))) (set! inside (- inside 1)) f))
                   (_ (map-core (lambda (x) (walk x known)) x)))))))
      (let ((body (walk (list-ref copy 4) (list (cons rest-parameter vars)))))
        (list 'ok looked? all-params body)))))

;; The code of the whole procedure f, for those who have only its closure. The back end writes comparisons of the number of arguments instead (emit-choice), but
;; this says the same, for all that asks who calls what.
(define (dispatch f)
  (define params (fn-params f))
  (define required (- (length params) 1))
  (define l (last params))
  (let loop ((clauses (fn-clauses f)))
    (if (null? clauses)
        (list 'call '(global %trap) ''arity (list 'quote (or (case-description (fn-body f)) #f)) ''0)
        (let* ((g (car clauses)) (n (- (length (fn-params g)) (if (fn-rest g) 1 0) required)))
          (list 'if (has-elements l n (fn-rest g))
                (cons 'call-clause (cons g (append (list-head params required) (map (lambda (i) (list 'prim 'car (nth-tail l i))) (iota n)) (if (fn-rest g) (list (nth-tail l n)) '()))))
                (loop (cdr clauses)))))))
