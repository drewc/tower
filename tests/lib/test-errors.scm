(include "check.scm")

(define (message thunk) (try thunk condition->string))
(define (kind thunk) (try thunk condition-kind))

;; What the system signals
(check (map kind (list (lambda () (car 5)) (lambda () (+ 1 'a)) (lambda () (vector-ref (vector 1) 1))
                       (lambda () (* 4294967296 4294967296)) (lambda () (symbol-value 'no-such-variable))
                       (lambda () (5 6)) (lambda () ((lambda (x) x))) (lambda () (error "x")) (lambda () (quotient 1 0))
                       (lambda () (read-from-string "("))))
       '(car + vector-ref overflow unbound call arity error quotient read))
(check (message (lambda () (car 5))) "car: not a pair: 5")
(check (message (lambda () (+ 1 "x"))) "+: not both numbers: 1 \"x\"")
(check (message (lambda () (vector-ref (vector 1 2) 7))) "vector-ref: index out of range: #(1 2) 7")
(check (message (lambda () (* 4294967296 4294967296))) "fixnum overflow: 4294967296 4294967296")
(check (message (lambda () (symbol-value 'no-such-variable))) "unbound variable: no-such-variable")
(check (message (lambda () (5 6))) "not a procedure: 5")
(check (message (lambda () (vector-ref '#(1 2) 'a))) "vector-ref: not an index: #(1 2) a")
(check (message (lambda () (vector-ref 5 0))) "vector-ref: not a vector: 5 0")
(check (message (lambda () (+ 1 #f))) "+: not both numbers: 1 #f")
(check (message (lambda () (- 'a))) "-: not a number: a")
(check (message (lambda () (quotient 5 0))) "quotient: division by zero: 5 0")
;; Under both names, when the program may have used either
(check (message (lambda () (string-ref "abc" 3))) "string-ref/byte-ref: index out of range: \"abc\" 3")
(check (message (lambda () (string-set! "abc" 0 (integer->char 1000)))) "string-set!/byte-set!: not a byte, for this place: \"abc\" 0")
(check (message (lambda () (symbol->string 5))) "symbol->string/symbol-name: not a symbol: 5")
(define (two a b) a)
(define (at-least-one a . l) a)
(define (call f . args) (apply f args))
(define (ending s mark) (let loop ((i 0)) (if (string-prefix? mark (substring s i (string-length s))) (substring s i (string-length s)) (loop (+ i 1)))))
(define described? (procedure-parameters two))         ; not by Gambit
(check (ending (message (lambda () (call two 1))) (if described? "takes" "got")) (if described? "takes 2 arguments (a b), got 1" "got 1"))
(check (ending (message (lambda () (call at-least-one))) (if described? "takes" "got"))
       (if described? "takes at least 1 argument (a . l), got 0" "got 0"))
(check (try (lambda () (call two 1)) condition-irritants) (list two 1))
(check (string-prefix? "wrong number of arguments: #<procedure" (message (lambda () ((lambda (x) x))))) #t)
(check (message (lambda () (error "msg:" 'a "b" '(1 #\c)))) "msg: a \"b\" (1 #\\c)")
(check (message (lambda () (error 'who "msg"))) "who \"msg\"")
(check (message (lambda () (error "big:" (iota 1000)))) "big: (0 1 2 3 4 5 6 7 8 9 10 11 ...)")
(check (message (lambda () (raise '(any object)))) "(any object)")

;; with-handler: the value of the handler replaces that of the operation
(check (condition-kind (try (lambda () (with-handler (lambda (c) 41) (lambda () (+ 1 (car 5)))))
                            (lambda (c) c)))
       'returned)                       ; errors in primitives cannot be resumed
(check (with-handler (lambda (c) 41) (lambda () (+ 1 (error "x")))) 42)
(check (with-handler (lambda (c) (* 2 c)) (lambda () (+ 1 (raise 5)))) 11)
(check (with-handler (lambda (c) 1) (lambda () 5)) 5)
;; The innermost handler runs, under the outer ones
(check (with-handler (lambda (c) (list 'outer c))
         (lambda () (with-handler (lambda (c) (list 'inner c)) (lambda () (raise 1)))))
       '(inner 1))
(check (with-handler (lambda (c) (list 'outer c))
         (lambda () (with-handler (lambda (c) (raise (list 'inner c))) (lambda () (raise 1)))))
       '(outer (inner 1)))
;; Handlers are back in force after a handler returns, and gone after the thunk does
(check (with-handler (lambda (c) (* c 10)) (lambda () (list (raise 1) (raise 2)))) '(10 20))
(check (with-handler (lambda (c) 'outer)
         (lambda () (let ((a (with-handler (lambda (c) 'inner) (lambda () (raise 1))))) (list a (raise 2)))))
       '(inner outer))

;; try
(check (try (lambda () (+ 1 (car 5))) (lambda (c) (condition-irritants c))) '(5))
(check (try (lambda () 5) (lambda (c) 'no)) 5)
(check (try (lambda () (try (lambda () (raise 1)) (lambda (c) (raise (+ c 1))))) (lambda (c) (list 'outer c))) '(outer 2))
(check (try (lambda () (try (lambda () (raise 1)) list) (raise 5)) list) '(5))
(check (with-handler (lambda (c) 'outer)
         (lambda () (let ((a (try (lambda () (raise 1)) (lambda (c) 'inner)))) (list a (raise 2)))))
       '(inner outer))
;; The handler of try is called in tail position: a retry loop needs no stack
;; (long runs crash Gambit v4.9.7-86, on which we also run: only with "full")
(check (let loop ((n (if full? 1000000 1000))) (try (lambda () (if (> n 0) (raise n) 'done)) (lambda (n) (if (= n 1) 'done (loop (- n 1)))))) 'done)

;; Escaping with a continuation restores the handlers of the place it goes to
(check (with-handler (lambda (c) 'outer)
         (lambda ()
           (let ((a (call/cc (lambda (k) (with-handler (lambda (c) 'inner) (lambda () (k 1)))))))
             (list a (raise 2)))))
       '(1 outer))
;; and so does entering one again
(check (let ((k #f) (n 0))
         (let ((r (with-handler (lambda (c) (list 'inner c))
                    (lambda () (let ((x (call/cc (lambda (c) (set! k c) 0)))) (raise x))))))
           (set! n (+ n 1))
           (if (< n 3) (k n) r)))
       '(inner 2))

;; Parameters
(define p (make-parameter 1))
(define q (make-parameter 2 (lambda (x) (* x 10))))
(check (list (p) (q)) '(1 20))
(check (list (parameterize ((p 5) (q 6)) (list (p) (q))) (p) (q)) '((5 60) 1 20))
(check (parameterize ((p 5)) (parameterize ((p (+ (p) 1)) (q (p))) (list (p) (q)))) '(6 50))
(check (parameterize () 7) 7)
(check (list (try (lambda () (parameterize ((p 5)) (raise (p)))) list) (p)) '((5) 1))
(check (with-handler (lambda (c) (p)) (lambda () (parameterize ((p 5)) (raise 0)))) 5) ; a handler sees the bindings
(check (with-output-to-string (lambda () (display "a") (print 'b "c") (write "d"))) "abc\n\"d\"")
(check (let ((port (open-output-string))) (try (lambda () (with-output-to port (lambda () (display "in") (car 5)))) list) (get-output-string port)) "in")

;; A procedure whose rest parameter the compiler does without, for some numbers of arguments
(define (add a . l) (if (null? l) a (apply add (+ a (car l)) (cdr l))))
(define mixed (case-lambda ((a b) (list 'two a b)) ((a) (list 'one a)) ((a . l) (apply mixed l))))
;; Messages speak of the procedure as it was written
(check (number? (string-search (try (lambda () (apply add '())) condition->string) "takes at least 1 argument (a . l), got 0")) #t)
(check (procedure-parameters add) '(a . l))
(check (procedure-parameters mixed) '((a b) (a) (a . l)))

(finish)
