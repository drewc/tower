(include "check.scm")

;; Each clause may become a procedure of its own (split-clauses in src/expand.scm), which calls with a known number of
;; arguments go to. So everything is tested in three ways: such a call, the value of the variable, and `apply'.
(define trace '())
(define (t x) (set! trace (cons x trace)) x)
(define-macro (three-ways f . arguments)
  `(let ((unknown (if (pair? trace) ,f ,f)))
     (list (,f ,@arguments) (unknown ,@arguments) (apply ,f (list ,@arguments)))))
(define-macro (check-ways call value) `(check (three-ways ,@call) (let ((v ,value)) (list v v v))))
(define (message-of thunk) (try thunk condition->string))

(define area
  (case-lambda
    (() 'none)
    ((side) (* side side))
    ((a b) (* a b))
    ((a b . more) (list a b more))))
(check-ways (area) 'none)
(check-ways (area 3) 9)
(check-ways (area 3 4) 12)
(check-ways (area 3 4 5) '(3 4 (5)))
(check-ways (area 3 4 5 6) '(3 4 (5 6)))

;; The first clause that fits is taken, also if a later one is more special.
(define first (case-lambda ((a . l) (list 'rest a l)) ((a) 'one) (l (list 'all l))))
(check-ways (first 1) '(rest 1 ()))
(check-ways (first 1 2 3) '(rest 1 (2 3)))
(check-ways (first) '(all ()))
(check (first (t 1) (t 2)) '(rest 1 (2)))
(check trace '(2 1))                     ; each argument once, from left to right

;; Even if it takes everything.
(define all (case-lambda (l (list 'all l)) ((a) 'one)))
(check-ways (all 1) '(all (1)))
(check-ways (all) '(all ()))
(if (procedure-parameters all) (check (procedure-parameters all) 'l))      ; the seed does not know

;; Clauses call the others, or themselves; bodies have definitions; bindings alone are a body too.
(define sum
  (case-lambda
    ((a b) (define c (+ a b)) c)
    ((a) (let ((b a)) b))
    (() (let () 0))
    ((a b . l) (apply sum (sum a b) l))))
(check-ways (sum) 0)
(check-ways (sum 5) 5)
(check-ways (sum 1 2 3 4 5) 15)
(define (count n) (let loop ((i 0) (s 0)) (if (= i n) s (loop (+ i 1) (sum s 1)))))
(check (count 100000) 100000)

;; Not at top level: with variables of its own.
(define (counter)
  (let ((n 0)) (case-lambda (() (set! n (+ n 1)) n) ((m) (set! n m) n))))
(define c (counter))
(define d (counter))
(check (begin (c) (c) (d 7) (list (c) (d) (c 1) (c))) '(3 8 1 2))
(check (let ((f (case-lambda ((x) x) ((x y) (list y x))))) (list (f 1) (f 1 2))) '(1 (2 1)))
(define (local) (define f (case-lambda ((x) x) ((x y) (f (list y x))))) (f 1 2))
(check (local) '(2 1))

;; No clause fits: the message says what does.
(define two (case-lambda
  ((a) a) ((a b c . d) d)))
(define (wrong-two n) (message-of (lambda () (apply two (iota n)))))
(check (string-prefix? "wrong number of arguments: #<procedure " (wrong-two 2)) #t)
(check (string-suffix? "> takes 1 argument (a), or at least 3 arguments (a b c . d), got 2" (wrong-two 2)) #t)
(check (string-suffix? "got 0" (wrong-two 0)) #t)
(when (procedure-parameters two)         ; not in the seed
  (check (string-prefix? "#<procedure two " (procedure->string two)) #t)
  (check (procedure-parameters two) '((a) (a b c . d)))
  (check (procedure-name two) 'two)
  (check (procedure-parameters (case-lambda ((x) x))) '((x))))
;; Through a value: the entry goes to the clause. Only the clause with a rest parameter makes a list, and must test
;; for space: nothing else in this loop does.
(define many (case-lambda
  (() 0) ((a b c d e) (- a e)) ((a b) (+ a b)) ((a . l) l) ))
(define (call-often f n l) (if (= n 0) l (call-often f (- n 1) (f n 2 3))))
(define (calls f)
  (list (f) (f 1) (f 1 2) (f 1 2 3) (f 1 2 3 4) (f 1 2 3 4 5) (f 1 2 3 4 5 6) (apply f 1 (iota 300)) (call-often f 1000000 '())))
(check (calls many) (list 0 '() 3 '(2 3) '(2 3 4) -4 '(2 3 4 5 6) (iota 300) '(2 3)))
(check (calls (car (list many))) (calls (lambda l (apply many l))))

;; A variable that is assigned, or defined twice: calls see the new procedure, and the old one is as it was.
(define changing (case-lambda ((a) (list 'old a)) ((a b) (changing (list a b)))))
(define old changing)
(define (use) (changing 1))
(check-ways (changing 1) '(old 1))
(set! changing (case-lambda ((a) (list 'new a)) ((a b) 'new-two)))
(check-ways (changing 1) '(new 1))
(check (list (use) (old 1) (old 1 2)) '((new 1) (old 1) (new (1 2))))
(set! changing list)
(check (list (use) (changing 1 2 3)) '((1) (1 2 3)))

(define again (case-lambda ((a) (list 'first a)) (() 'first)))
(define first-again again)
(check (list (again 1) (again)) '((first 1) first))
(define again (case-lambda ((a) (list 'second a)) (() 'second)))
(check (list (again 1) (again) (first-again 1) (first-again)) '((second 1) second (first 1) first))

;; Global procedures with a rest parameter get clauses for the numbers of arguments where the list is not needed: `computed-clauses' in src/expand.scm.
;; They pass it on with `apply', which then is a call.
(define (add a . l) (if (null? l) a (apply add (+ a (car l)) (cdr l))))
(check-ways (add 1) 1)
(check-ways (add 1 2) 3)
(check-ways (add 1 2 3) 6)
(check-ways (add 1 2 3 4 5 6 7 8 9) 45)
(define (pass . l) (apply list 'passed l))
(check-ways (pass) '(passed))
(check-ways (pass 1 2) '(passed 1 2))
(check-ways (pass 1 2 3 4 5 6 7 8) '(passed 1 2 3 4 5 6 7 8))
(define mixed (case-lambda ((a b) (list 'two a b)) ((a) (list 'one a)) ((a . l) (apply mixed l))))   ; the clause for two is before those that are computed
(check-ways (mixed 1 2) '(two 1 2))
(check-ways (mixed 1 2 3) '(two 2 3))
(check-ways (mixed 1 2 3 4 5 6 7 8) '(two 7 8))
;; The list itself is wanted: a new one for each call, that can be changed
(define (keep a . l) (if (pair? l) (set-car! l (list a (car l)))) l)
(check-ways (keep 1) '())
(check-ways (keep 1 2 3) '((1 2) 3))
(check (eq? (keep 1 2) (keep 1 2)) #f)
(define (both a . l) (if (null? l) 'none (if (null? (cdr l)) (list 'one (car l)) (cons 'list l))))
(check-ways (both 1) 'none)
(check-ways (both 1 2) '(one 2))
(check-ways (both 1 2 3) '(list 2 3))
;; A variable for the list that is assigned, and closures over it
(define (assigned a . l) (if (null? l) (set! l (list a))) (apply list l))
(check-ways (assigned 1) '(1))
(check-ways (assigned 1 2) '(2))
(define (later a . l) (lambda () (apply list a l)))
(check (list ((later 1)) ((later 1 2)) ((later 1 2 3))) '((1) (1 2) (1 2 3)))
;; What `apply' gets may not be a procedure, or not take so many
(define (wrong f . l) (apply f l))
(check (message-of (lambda () (wrong (lambda (x) x) 1 2))) (message-of (lambda () (apply (car (list (lambda (x) x))) '(1 2)))))

(finish)
