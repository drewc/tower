;; Chapter 4, rule by rule. The examples of the report are in 2-7-examples.scm, tail calls (3.5) in tail/.
(import (scheme base) (scheme case-lambda) (scheme eval) (scheme inexact) (scheme lazy) (scheme read) (scheme write) (check))

(define trace '())
(define (note x) (set! trace (cons x trace)) x)
(define-syntax traced (syntax-rules () ((_ e ...) (begin (set! trace '()) (let ((x (let () e ...))) (list x (reverse trace)))))))
(define-syntax values-of (syntax-rules () ((_ e) (call-with-values (lambda () e) list))))
(define env (environment '(scheme base) '(scheme case-lambda) '(scheme lazy) '(scheme write)))
(define-syntax refused (syntax-rules () ((_ form ...) (begin (check-error (eval 'form env)) ...))))

;; 4.1.2 literals of all self-evaluating types, also within quote
(check (list 1 -1.5 1/2 "s" #\c #t #false #(a (b)) #u8(1)) => (list '1 '-1.5 '1/2 '"s" '#\c '#t '#false '#(a (b)) '#u8(1)))
;; 4.1.3 all operands are evaluated once; the operator, too
(check (let ((n 0)) (define (one) (set! n (+ n 1)) n) ((begin (one) list) (one) (one)) n) => 3)
(refused (car) (car 1 2) ((lambda (x . y) x)) ((lambda () 1) 2))
;; 4.1.4 "fresh locations"; the rest list is "newly allocated"
(check (let* ((l (list 1 2 3)) (r (apply (lambda x x) l))) (set-car! r 'x) l) => '(1 2 3))
(check (let* ((l (list 1 2 3)) (r (apply (lambda (a . x) x) l))) (set-car! r 'x) l) => '(1 2 3))
(check (let* ((l (list 1 2 3)) (r (apply list l))) (set-car! r 'x) l) => '(1 2 3))
(check (let ((make (lambda (n) (lambda () (set! n (+ n 1)) n)))) (let ((a (make 0)) (b (make 10))) (a) (a) (b) (list (a) (b)))) => '(3 12))
(refused (lambda (x x) x) (lambda (x . x) x) (lambda (x)) (lambda (1) 1) (lambda))
;; 4.1.5 `if' passes on all values; 4.1.6 a variable that is not bound
(check (values-of (if #t (values 1 2) 3)) => '(1 2))
(check (values-of (if #f 1 (values))) => '())
(refused (set! not-bound 1) (if) (if 1) (if 1 2 3 4) (set! x) not-bound (quote) (quote 1 2) ())

;; 4.2.1 cond: "the values returned by this procedure are returned"
(check (values-of (cond ((+ 1 1) => (lambda (x) (values x x))) (else 1))) => '(2 2))
(check (values-of (cond (#f 1) (else (values 1 2)))) => '(1 2))
(check (values-of (cond (#t (values 1 2 3)))) => '(1 2 3))
(check (traced (cond ((note #f) 1) ((note 2) (note 3) (note 4)) ((note 5) 6))) => '(4 (#f 2 3 4)))
(check (traced (cond ((note 7)) (else 1))) => '(7 (7)))
;; case: eqv?, => in a clause and in else, several values; the key is evaluated once
(check (map (lambda (x) (case x ((1 2) 'exact) ((1.0) 'inexact) ((#\a #t ()) 'other) ((a b) 'symbol) ((1/2) 'ratio) ((0.0) 'zero) ((-0.0) 'minus-zero) (else => list)))
            (list 1 1.0 2.0 #\a #t '() 'b "a" 1/2 0.0 -0.0 0 #f))
       => '(exact inexact (2.0) other other other symbol ("a") ratio zero minus-zero (0) (#f)))
(check (traced (case (note 1) ((1) (note 2) (note 3)))) => '(3 (1 2 3)))
(check (values-of (case 1 ((1) => (lambda (x) (values x 'b))))) => '(1 b))
(check (values-of (case 1 ((2) 1) (else => (lambda (x) (values x 'b))))) => '(1 b))
(check (let ((=> list) (x 1)) (case x ((1) => 'last))) => 'last)
(check (case 'else ((else) 1) (else 2)) => 1)
(check (case '=> ((=>) 1) (else 2)) => 1)
(check (case 1 (() 2) (else 3)) => 3)
(check (map (lambda (n) (case n ((0) 'a) ((1) 'b) ((2 3) 'c) ((4) 'd) ((5) 'e) ((6 7 8) 'f) ((100000000000) 'g) (else #f))) '(0 1 2 3 4 5 6 7 8 9 -1 100000000000)) => '(a b c c d e f f f #f #f g))
(check (values-of (and 1 (values 2 3))) => '(2 3))
(check (values-of (or #f (values 2 3))) => '(2 3))
(check (values-of (when 1 (values 2 3))) => '(2 3))
(check (traced (and (note 1) (note #f) (note 2))) => '(#f (1 #f)))
(check (traced (or (note #f) (note 1) (note 2))) => '(1 (#f 1)))
(refused (cond (else)) (case) (cond ((1 2) =>)) else => (else 1) (cond (else 1) (#t 2)))
;; cond-expand
(check (cond-expand (r7rs 1 2 3)) => 3)
(check (cond-expand ((and) 1) (else 2)) => 1)
(check (cond-expand ((or) 1) (else 2)) => 2)
(check (cond-expand ((not (and r7rs (library (scheme write)))) 1) (full-unicode 2) (else 3)) => 2)
(check (let () (cond-expand (r7rs (define a 1) (define b 2))) (+ a b)) => 3)
(cond-expand (r7rs (define from-cond-expand 1)) (else (define from-cond-expand 2)))
(check from-cond-expand => 1)
(cond-expand (r7rs) (else (car '())))
(check (let ((r7rs #f) (and #f)) (cond-expand ((and r7rs) 1) (else 2))) => 1)

;; 4.2.2 regions; bodies with definitions
(check (let ((x 1)) (let ((x 2) (y x)) (list x y))) => '(2 1))
(check (let ((x 1)) (let* ((x 2) (y x)) (list x y))) => '(2 2))
(check (let* ((x 1) (x (+ x 1)) (x (* x 10))) (define y x) (+ y 1)) => 21)
(check (letrec* ((a 1) (b (+ a 1)) (f (lambda () (+ a b)))) (define c (f)) c) => 3)
(check (letrec () (define a 1) a) => 1)
(check (let-values (((a b) (values 1 2)) (c (values)) ((d . e) (values 3))) (list a b c d e)) => '(1 2 () 3 ()))
(check (let*-values (((a b) (values 1 2)) ((a) (+ a b)) (l (values a b))) (define z l) z) => '(3 2))
(check (let*-values () (define a 1) a) => 1)
(check (let ((a 1)) (let-values (((a) 2) ((b) a)) (list a b))) => '(2 1))
(refused (let ((x 1) (x 2)) x) (letrec ((x 1) (x 2)) x) (letrec* ((x 1) (x 2)) x) (let-values (((x) 1) ((x) 2)) x) (let-values (((x x) (values 1 2))) x) (do ((x 1) (x 2)) (#t x))
         (let) (let ()) (let ((x)) x) (let x) (let ((x 1 2)) x) (let-values (((x) (values 1 2))) x) (let-values (((x y) 1)) x) (let*-values (((x) (values))) x))
;; Continuations of <init>s: letrec evaluates all inits, then assigns (4.2.2). Both are known tests, by Alan Bawden and Al Petrofsky
(check (let ((cont #f)) (letrec ((x (call/cc (lambda (c) (set! cont c) 0))) (y (call/cc (lambda (c) (set! cont c) 0)))) (if cont (let ((c cont)) (set! cont #f) (set! x 1) (set! y 1) (c 0)) (+ x y)))) => 0)
(check (letrec ((x (call/cc list)) (y (call/cc list))) (cond ((procedure? x) (x (pair? y))) ((procedure? y) (y (pair? x)))) (let ((x (car x)) (y (car y))) (and (call/cc x) (call/cc y) (call/cc x)))) => #t)
;; also if the values refer to the variables
(check (letrec ((x (call/cc (lambda (k) (list k (lambda () y))))) (y (call/cc (lambda (k) (list k (lambda () x))))) (f (lambda () (list x y))))
         (if (pair? (car x)) (list (car x) (eq? (car (f)) x) (pair? y)) ((car x) (list (list 'again) ((cadr x))))))
       => '((again) #t #t))
(check (letrec* ((a 1) (f (lambda () (+ a b))) (b (+ a 1)) (c (f))) (list a b c)) => '(1 2 3))
;; 4.1.4 "the variables will be bound to fresh locations", each time that the body is entered, by a procedure call or one of its derived forms
(define-syntax twice
  (syntax-rules () ((_ x y k) (if k (let ((c k)) (set! k #f) (set! x 1) (set! y 1) (c 0)) (list x y)))))
(check (let ((k #f)) (let ((x 0) (y (call/cc (lambda (c) (set! k c) 0)))) (twice x y k))) => '(0 0))
(check (let ((k #f)) (let ((x (call/cc (lambda (c) (set! k c) 0))) (y (call/cc (lambda (c) (set! k c) 0)))) (twice x y k))) => '(0 0))
(check (let ((k #f)) ((lambda (x y) (twice x y k)) 0 (call/cc (lambda (c) (set! k c) 0)))) => '(0 0))
(check (let ((k #f)) (define (f x y) (twice x y k)) (f 0 (call/cc (lambda (c) (set! k c) 0)))) => '(0 0))
(check (let ((k #f)) (let f ((x 0) (y (call/cc (lambda (c) (set! k c) 0)))) (twice x y k))) => '(0 0))
(check (let ((k #f)) (do ((x 0) (y (call/cc (lambda (c) (set! k c) 0)))) (#t (twice x y k)))) => '(0 0))
(check (let ((k #f)) (let-values (((x) 0) ((y) (call/cc (lambda (c) (set! k c) 0)))) (twice x y k))) => '(0 0))
;; let* is nested: x is made once
(check (let ((k #f)) (let* ((x 0) (y (call/cc (lambda (c) (set! k c) 0)))) (twice x y k))) => '(1 0))

;; 4.2.3 begin
(check (values-of (begin 1 (values 2 3))) => '(2 3))
(check (begin (values 1 2) (values) 3) => 3)               ; 6.10: these continuations take any number of values
(check (let () (values) (values 1 2) 4) => 4)
(check (cond (#t (values 1 2) 5)) => 5)
(check (case 1 ((1) (values) 6)) => 6)
(check (when #t (values 1 2) 7) => 7)
(check (let-syntax () (values 1 2) 8) => 8)
(check (guard (e (#t 0)) (values 1 2) 9) => 9)
(check (parameterize () (values 1 2) 10) => 10)
(check (do ((i 0 (+ i 1))) ((= i 2) (values) 11) (values 1 2)) => 11)
(begin (begin (define b1 1)) (begin) (define b2 (+ b1 1)))
(check b2 => 2)
(check (let () (begin (define a 1) (begin (define b (+ a 1)))) (begin) (+ a b)) => 3)

;; 4.2.4 do: a fresh location for each iteration; no step; no expressions; the regions
(check (let ((l '())) (do ((i 0 (+ i 1))) ((= i 3)) (set! l (cons (lambda () i) l))) (map (lambda (f) (f)) l)) => '(2 1 0))
(check (let ((l '())) (do ((i 0 (+ i 1))) ((= i 3)) (set! l (cons (lambda () (set! i (+ i 10)) i) l))) (map (lambda (f) (f)) l)) => '(12 11 10))
(check (do ((i 0 (+ i 1)) (x 'same)) ((= i 3) x)) => 'same)
(check (begin (do ((i 0 (+ i 1))) ((= i 3))) 'ok) => 'ok)
(check (let ((i 5)) (do ((i i (- i 1)) (j i (+ j 1))) ((= i 0) (list i j)))) => '(0 10))
(check (do ((i 0 (+ i 1)) (j 0 i)) ((= i 3) (list i j))) => '(3 2))
(check (values-of (do () (#t (values 1 2)))) => '(1 2))
(check (traced (do ((i 0 (+ i 1))) ((note (= i 1)) (note 'a) (note 'b)) (note 'body))) => '(b (#f body #t a b)))
;; named let: the name is bound within the body only
(check (let ((f list)) (let f ((x (f 1))) (if (pair? x) (f 2) x))) => 2)
(check (let loop ((i 0)) (define j (* i 2)) (if (< j 10) (loop (+ i 1)) j)) => 10)
(check (let f () (define f 1) f) => 1)

;; 4.2.5 "if it is forced a second time, the previously computed value is returned"
(check (let* ((n 0) (p (delay (begin (set! n (+ n 1)) n)))) (list (force p) (force p) n)) => '(1 1 1))
(check (let* ((n 0) (p (delay-force (begin (set! n (+ n 1)) (make-promise n))))) (list (force p) (force p) n)) => '(1 1 1))
(check (force (delay-force (delay 1))) => 1)
(check (force (delay-force (delay-force (delay 1)))) => 1)
(check (promise? (force (delay (delay 1)))) => #t)
(check (force 5) => 5)                                      ; "it may be returned unchanged"
(check (map promise? (list (delay 1) (delay-force (delay 1)) (make-promise 1) 1 (lambda () 1) '(1))) => '(#t #t #t #f #f #f))
(check (let ((p (delay 1))) (eq? p (make-promise p))) => #t)
(check (let ((p (make-promise (list 1)))) (eq? (force p) (force p))) => #t)
;; "a delayed expression is evaluated using the parameter values and exception handler of the call to force which first requested its value"
(define q (make-parameter 1))
(check (let ((p (parameterize ((q 2)) (delay (q))))) (list (parameterize ((q 3)) (force p)) (force p))) => '(3 3))
(check (let ((p (parameterize ((q 2)) (delay-force (delay (q)))))) (list (parameterize ((q 3)) (force p)) (force p))) => '(3 3))
(check (let ((p (with-exception-handler (lambda (e) 1) (lambda () (delay (+ 1 (raise-continuable 'x))))))) (with-exception-handler (lambda (e) 10) (lambda () (force p)))) => 11)
;; An exception while it is forced: no value has been computed, so the next one computes again
(check (let* ((n 0) (p (delay (begin (set! n (+ n 1)) (if (= n 1) (raise 'first) n))))) (list (guard (e (#t e)) (force p)) (force p) (force p))) => '(first 2 2))
;; SRFI 45, reentrancy
(define q2 (delay (begin (set! c2 (+ c2 1)) (if (> c2 x2) c2 (force q2)))))
(define c2 0)
(define x2 5)
(check (list (force q2) (begin (set! x2 10) (force q2))) => '(6 6))
(define (stream n) (delay (cons n (stream (+ n 1)))))
(define (skip s n) (delay-force (if (= n 0) s (skip (cdr (force s)) (- n 1)))))
(check (car (force (skip (stream 0) 20000))) => 20000)

;; 4.2.6 the converter is called for the first value and by parameterize, once for each, and not when values are restored
(check (traced (define p (make-parameter 1 (lambda (x) (note x) (* x 10)))) (list (p) (parameterize ((p 2)) (list (p) (p))) (p))) => '((10 (20 20) 10) (1 2)))
;; "The effect of parameterize ((x (x)))": converted again
(check (let ((p (make-parameter 1 (lambda (x) (* x 10))))) (parameterize ((p (p))) (p))) => 100)
(check (let ((k #f) (n 0)) (define p (make-parameter 0 (lambda (x) (set! n (+ n 1)) x)))
         (define r '())
         (parameterize ((p 1)) (call/cc (lambda (c) (set! k c))) (set! r (cons (p) r)))
         (if (< (length r) 3) (k #f)) (list r n (p)))
       => '((1 1 1) 2 0))
;; "It is evaluated in a dynamic environment in which ...": also what the body calls; an escape restores
(check (let ((p (make-parameter 1))) (define (get) (p)) (list (parameterize ((p 2)) (get)) (call/cc (lambda (k) (parameterize ((p 3)) (k (get))))) (get))) => '(2 3 1))
;; The converter runs outside of the new binding; expressions of the params may be anything
(check (let ((p (make-parameter 1)) (r (make-parameter 0 (lambda (x) x)))) (parameterize (((if #t p r) 5) ((car (list r)) (p))) (list (p) (r)))) => '(5 1))
(check (values-of (parameterize ((q 2)) (define a (q)) (values a (q)))) => '(2 2))
(check-error (parameterize ((5 1)) 1))
(check-error (parameterize ((car 1)) 1))
(check (let ((p (make-parameter 1 (lambda (x) (if (number? x) x (raise 'converter)))))) (list (guard (e (#t e)) (parameterize ((p 'a)) (p))) (p))) => '(converter 1))

;; 4.2.7 guard; the rest is in 6.11-rules
(check (guard (e (#f 1)) 2) => 2)
(check (guard (e) 2) => 2)
(check (guard (e ((memv e '(1 2 3)) => length) (else 'other)) (raise 2)) => 2)
(check (guard (e ((memv e '(1 2 3)))) (raise 2)) => '(2 3))
(check (values-of (guard (e (#t (values e 2))) (raise 1))) => '(1 2))
(check (values-of (guard (e (#t 0)) (values 1 2))) => '(1 2))
(check (guard (e (#t (list 'outer e))) (guard (e ((eq? e 'x) (raise 'y))) (raise 'x))) => '(outer y))
(check (guard (e (#t e)) (define a 1) (define b (+ a 1)) (raise b)) => 2)
(check (let ((=> #f)) (guard (e (#t => 'ok)) (raise 1))) => 'ok)

;; 4.2.8
(check `1 => 1)
(check `,(+ 1 2) => 3)
(check `() => '())
(check `(,@'()) => '())
(check `(,@'() . x) => 'x)
(check `(,@'(1 2) . ,(+ 1 2)) => '(1 2 . 3))
(check `(1 ,@'(2 3)) => '(1 2 3))
(check `(1 ,@2) => '(1 . 2))                                 ; as `append' does
(check `(,@'(1) ,@'(2) ,@'() 3 ,@'(4)) => '(1 2 3 4))
(check `#(,@'(1 2) 3 ,@'()) => #(1 2 3))
(check `#(,@'()) => #())
(check `("a" #\b #u8(1) ,'c) => '("a" #\b #u8(1) c))
(check `(1 `,(+ 1 ,(+ 1 1))) => '(1 `,(+ 1 2)))
(check `(1 `(2 ,(3 ,@(list 4 5)))) => '(1 `(2 ,(3 4 5))))
(check `(1 ```,,@,,@(list (+ 1 2)) 4) => '(1 ```,,@,3 4))
(check `(1 . `(2 . ,(3 . ,(+ 1 3)))) => '(1 . `(2 . ,(3 . 4))))
(check `(,'quote ,'a) => ''a)
(check `(quasiquote (unquote (unquote (+ 1 2)))) => '`,3)
(check (let ((l (list 2 3))) (eq? (cdr `(1 ,@l)) l)) => #t)       ; shares, as `append'
(check (let ((f (lambda (x) `(a ,x b)))) (eq? (f 1) (f 2))) => #f)
(refused (unquote 1) (unquote-splicing 1) (quasiquote (unquote not-bound)))

;; 4.2.9 the first clause that agrees; each clause has a body with definitions
(define f (case-lambda ((a) (define b (* a 2)) b) ((a b) 'two) ((a . r) (list 'rest a r)) (r 'none)))
(check (list (f 1) (f 1 2) (f 1 2 3) (f)) => '(2 two (rest 1 (2 3)) none))
(check ((case-lambda ((x y . z) 'first) ((x . y) 'second)) 1) => 'second)
(check (procedure? (case-lambda)) => #t)
(check-error ((case-lambda) 1))
(check-error ((case-lambda ((a) 1) ((a b c) 3)) 1 2))
(check (let ((x 1)) ((case-lambda ((y) (set! x (+ x y)) x) (() x)) 5)) => 6)
(check (values-of ((case-lambda ((a) (values a a)) ((a b) a)) 1)) => '(1 1))
(finish)
