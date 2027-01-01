;; Sections 4.3, 5.3 to 5.5: macros and definitions, rule by rule
(import (scheme base) (scheme eval) (scheme repl) (scheme write) (check))

(define env (environment '(scheme base)))
(define-syntax refused (syntax-rules () ((_ form ...) (begin (check-error (eval 'form env)) ...))))
;; (matches (literal ...) (pattern template) ... (input ...)): the last is what follows the keyword
(define-syntax matches
  (syntax-rules ::: (=>) ((_ literals (rule :::) input => value) (check (let-syntax ((m (syntax-rules literals rule :::))) (m . input)) => value))))

;; 4.3.2 "The keyword at the beginning of the pattern is not involved in the matching and is considered neither a pattern variable nor a literal"
(check (let-syntax ((m (syntax-rules (x) ((x y) 'y)))) (m 1)) => 1)
(define-syntax keyword (syntax-rules () ((keyword a) '(keyword a))))
(check (keyword 1) => '(keyword 1))
;; "beginning with the leftmost <syntax rule>"
(matches () (((_ a) 'one) ((_ . r) 'any)) (1) => 'one)
;; P is an underscore; a literal; "If an underscore appears in the literals, that takes precedence"
(matches () (((_ _ _ x) 'x)) (1 2 3) => 3)
(matches (_) (((m _) 'underscore) ((m x) 'other)) (5) => 'other)
(matches (_) (((m _) 'underscore) ((m x) 'other)) (_) => 'underscore)
;; P is a list, an improper list, "whose nth tail matches Pn+1"
(matches () (((_ a b) 'two) ((_ a . b) '(a b))) (1 2) => 'two)
(matches () (((_ a b) 'two) ((_ a . b) '(a b))) (1 2 3) => '(1 (2 3)))
(matches () (((_ (a . b)) '(a b))) ((1 . 2)) => '(1 2))
(matches () (((_ (a . b)) '(a b))) ((1)) => '(1 ()))
(matches () (((_ (a . b)) 'pair) ((_ a) 'no)) (()) => 'no)
(matches () (((_ ()) 'empty) ((_ a) 'no)) (()) => 'empty)
;; Ellipsis with a tail, also improper
(matches () (((_ a ... b c) '((a ...) b c))) (1 2 3 4 5) => '((1 2 3) 4 5))
(matches () (((_ a ... b c) '((a ...) b c)) ((_ . r) 'short)) (1) => 'short)
(matches () (((_ (a b ... c . d)) '(a (b ...) c d))) ((1 2 3 4 . 5)) => '(1 (2 3) 4 5))
(matches () (((_ (a b ... c . d)) '(a (b ...) c d))) ((1 2)) => '(1 () 2 ()))
(matches () (((_ (a ... . d)) '((a ...) d))) ((1 2 . 3)) => '((1 2) 3))
(matches () (((_ (a ... . d)) '((a ...) d))) (3) => '(() 3))
(matches () (((_ (a ... b) ...) '((a ... ) ... (b ...)))) ((1 2 3) (4)) => '((1 2) () (3 4)))
(matches () (((_ (a ... b) ... c) '((b ...) c))) ((1 2 3) (4) 5) => '((3 4) 5))
(matches () (((_ ((a b ...) ... z) ...) '((a ...) ... (z ...)))) (((1 2) (3) 4) (5)) => '((1 3) () (4 5)))
;; Vectors
(matches () (((_ #(a b)) '(a b))) (#(1 2)) => '(1 2))
(matches () (((_ #(a b)) '(a b)) ((_ x) 'no)) (#(1 2 3)) => 'no)
(matches () (((_ #(a ... b c)) '((a ...) b c))) (#(1 2 3 4)) => '((1 2) 3 4))
(matches () (((_ #(a (b ...) ...)) '#(a (b ... x) ...))) (#(1 (2 3) ())) => '#(1 (2 3 x) (x)))
(matches () (((_ #()) 'empty) ((_ x) 'no)) (#()) => 'empty)
(matches () (((_ (a b)) 'list) ((_ #(a b)) 'vector)) (#(1 2)) => 'vector)
;; "P is a constant and E is equal to P in the sense of the equal? procedure"
(matches () (((_ "a" 1.5 #\a #t #u8(1 2)) 'yes) ((_ . r) 'no)) ("a" 1.5 #\a #t #u8(1 2)) => 'yes)
(matches () (((_ 1) 'exact) ((_ 1.0) 'inexact) ((_ x) 'no)) (1.0) => 'inexact)
(matches () (((_ #f) 'false) ((_ x) 'no)) (()) => 'no)
;; Templates: improper, vectors, several ellipses, constants, a variable twice
(matches () (((_ a ...) '(a ... . end))) (1 2) => '(1 2 . end))
(matches () (((_ a ...) '#(a ... (a a) ...))) (1 2) => '#(1 2 (1 1) (2 2)))
(matches () (((_ (a ...) ...) '(a ... ...))) ((1 2) () (3)) => '(1 2 3))
(matches () (((_ ((a ...) ...) ...) '(a ... ... ...))) (((1) (2 3)) ((4))) => '(1 2 3 4))
(matches () (((_ (a b ...) ...) '((a b ... a) ...))) ((1 2 3) (4)) => '((1 2 3 1) (4 4)))
(matches () (((_ (a ...) (b ...)) '((a b) ...))) ((1 2) (3 4)) => '((1 3) (2 4)))
(matches () (((_ a (b ...) ...) '((a b ...) ...))) (0 (1 2) (3)) => '((0 1 2) (0 3)))
;; "(<ellipsis> <template>) is identical to <template>, except that ellipses within have no special meaning"
(matches () (((_ a) '((... ...) a))) (1) => '(... 1))
(matches () (((_ a) '(... (a ...)))) (1) => '(1 ...))
(matches () (((_ a) '(... (a (b ...) . ...)))) (1) => '(1 (b ...) . ...))
(matches () (((_ a ...) '((... (a ...)) ...))) () => '())
;; Custom ellipsis: then ... is an ordinary identifier, and (<custom> t) escapes
(check (let-syntax ((m (syntax-rules ooo () ((_ a ooo) '(a ooo ...))))) (m 1 2)) => '(1 2 ...))
(check (let-syntax ((m (syntax-rules ooo () ((_ a ooo) '((ooo ooo) a ooo))))) (m 1 2)) => '(ooo 1 2))
(check (let-syntax ((m (syntax-rules ooo () ((_ a ...) '(a ...))))) (m 1 2)) => '(1 2))
(check (let-syntax ((m (syntax-rules ooo (ooo) ((_ a ooo) '(a yes)) ((_ . r) 'no)))) (list (m 1 ooo) (m 1 2))) => '((1 yes) no))
;; "unless <ellipsis> appears in the literals, in which case it is matched as a literal"
(matches (...) (((_ a ...) 'yes) ((_ a b) 'no)) (1 ...) => 'yes)
(matches (...) (((_ a ...) 'yes) ((_ a b) 'no)) (1 2) => 'no)
;; Hygiene of the ellipsis itself: be-like-begin with an ellipsis as argument
(define-syntax elli (syntax-rules () ((_ e body) (let-syntax ((m (syntax-rules e () ((_ x e) '(x e))))) body))))
(check (let-syntax ((m2 (syntax-rules () ((_ e) (let-syntax ((m (syntax-rules e () ((_ x e) '(x e 0))))) (m 1 2)))))) (m2 ooo)) => '(1 2 0))

;; Literals match by binding: "either both its occurrence in the macro expression and in the macro definition have the same lexical binding, or [...] both have no lexical binding"
(define-syntax is-else (syntax-rules (else) ((_ else) #t) ((_ x) #f)))
(check (is-else else) => #t)
(check (let ((else 1)) (is-else else)) => #f)
(check (let ((else 1)) (define-syntax is-this (syntax-rules (else) ((_ else) #t) ((_ x) #f))) (is-this else)) => #t)
(define-syntax is-nowhere (syntax-rules (nowhere) ((_ nowhere) #t) ((_ x) #f)))
(check (is-nowhere nowhere) => #t)
(check (let ((nowhere 1)) (is-nowhere nowhere)) => #f)
(define-syntax through (syntax-rules () ((_ x) (is-else x))))
(check (list (through else) (through 1)) => '(#t #f))

;; "If a macro transformer inserts a binding for an identifier, the identifier will be renamed throughout its scope", for all binding forms
(define-syntax bind-t
  (syntax-rules ()
    ((_ e) (list (let ((t 0)) e) (let* ((t 0)) e) (letrec ((t 0)) e) (letrec* ((t 0)) e) (let t () e) (let-values (((t) 0)) e) (let*-values (((t) 0)) e) ((lambda (t) e) 0) ((lambda t e) 0)
                 (do ((t 0 (+ t 1))) ((= t 1) e)) (guard (t (#t e)) (raise 1)) (let () (define t 0) e) (let () (define (t) 0) e) (let () (define-values (t u) (values 0 0)) e)
                 (let () (define-values t (values 0 0)) e) (let () (define-record-type t (make-t) t?) e) (let () (define-record-type r (make-r x) r? (x t)) e) (let () (define-syntax t (syntax-rules ())) e)
                 (let-syntax ((t (syntax-rules ()))) e) (letrec-syntax ((t (syntax-rules ()))) e)))))
(check (let ((t 'mine)) (bind-t t)) => (make-list 20 'mine))
;; "If a macro transformer inserts a free reference to an identifier, the reference refers to the binding that was visible where the transformer was specified"
(define-syntax swap! (syntax-rules () ((_ a b) (let ((t a)) (set! a b) (set! b t)))))
(check (let ((t 1) (set! 2)) (swap! t set!) (list t set!)) => '(2 1))
(check (let ((let 1) (if 2) (x 3)) (swap! let if) (list let if)) => '(2 1))
(check (let ((list vector) (car cdr) (cons +)) (cond ((assv 1 '((1 2))) => cadr) (else 0))) => 2)
(check (let ((append vector) (cons list) (list->vector car)) `(1 ,@'(2 3) ,4)) => '(1 2 3 4))
(check (let ((memv list) (eqv? list) (values list) (call-with-values list) (raise-continuable list) (dynamic-wind list)) (list (case 1 ((2) 'no) (else 'yes)) (guard (e ((eq? e 1) 'caught)) (raise 1)) (let-values (((a b) (exact-integer-sqrt 5))) b)))
       => '(yes caught 1))
(check (let ((begin list) (quote list) (lambda list) (define list)) (when #t 1 2)) => 2)
;; Nested macros that define macros with pattern variables from outside
(define-syntax def-const (syntax-rules () ((_ name v) (define-syntax name (syntax-rules () ((_) v) ((_ x (... ...)) (list v x (... ...))))))))
(def-const seven 7)
(check (list (seven) (seven 8 9)) => '(7 (7 8 9)))
(define-syntax ten (syntax-rules () ((_ a) (let ((x 10)) (let-syntax ((add (syntax-rules () ((_ y) (+ x y a))))) (let ((x 1)) (add x)))))))
(check (let ((x 100)) (ten x)) => 111)
;; Bound identifiers from different expansions are different
(define-syntax lets (syntax-rules () ((_ (e ...) body) (lets "x" (e ...) () body)) ((_ "x" () ((t e) ...) body) (let ((t e) ...) (list t ... body))) ((_ "x" (e0 e ...) (p ...) body) (lets "x" (e ...) (p ... (t e0)) body))))
(check (lets (1 2 3) 4) => '(1 2 3 4))
;; Quoted names of a macro are plain symbols
(define-syntax q (syntax-rules () ((_ x) (let ((y 1)) (list 'y 'x (eq? 'y 'x) '#(y x))))))
(check (q y) => '(y y #t #(y y)))
(define-syntax case-y (syntax-rules () ((_ x) (case x ((y) 'yes) (else 'no)))))
(check (case-y 'y) => 'yes)
;; Macros expand into definitions "in any context that permits them"
(define-syntax def2 (syntax-rules () ((_ a b v) (begin (define a v) (define b v)))))
(def2 one-a one-b 1)
(check (let () (def2 a b 5) (list a b one-a one-b)) => '(5 5 1 1))
(define-syntax def-rec (syntax-rules () ((_ name make pred (f get set) ...) (define-record-type name (make f ...) pred (f get set) ...))))
(def-rec point make-point point? (x px set-px!) (y py set-py!))
(check (let ((p (make-point 1 2))) (set-px! p 5) (list (px p) (py p) (point? p) (point? 1))) => '(5 2 #t #f))
;; Two fields of the same spelling from different expansions are different fields
(define-syntax def-hidden (syntax-rules () ((_ name make pred f get get2) (define-record-type name (make f hidden) pred (f get) (hidden get2)))))
(def-hidden h make-h h? hidden h-1 h-2)
(check (let ((r (make-h 1 2))) (list (h-1 r) (h-2 r))) => '(1 2))
(define-syntax def-values (syntax-rules () ((_ (a b) e) (define-values (a b) e))))
(def-values (v1 v2) (values 1 2))
(check (list v1 v2) => '(1 2))
(define-syntax def-values-tmp (syntax-rules () ((_ a) (begin (define-values (a tmp) (values 1 2)) (define-values (tmp2 . a2) (values tmp 4))))))
(define tmp 'mine)
(def-values-tmp v3)
(check (list v3 tmp) => '(1 mine))

;; Errors: literals and ellipsis must be identifiers, rules must have two parts, a variable twice, no match, wrong depths
(refused (let-syntax ((m (syntax-rules (1) ((_) 1)))) (m)) (let-syntax ((m (syntax-rules 1 () ((_) 1)))) (m)) (let-syntax ((m (syntax-rules () ((_))))) (m)) (let-syntax ((m (syntax-rules () ((_) 1 2)))) (m))
         (let-syntax ((m (syntax-rules () ((_ a a) 1)))) (m 1 2)) (let-syntax ((m (syntax-rules () ((_ a) 1)))) (m)) (let-syntax ((m (syntax-rules () ((_ a ...) a)))) (m 1)) (let-syntax ((m (syntax-rules () ((_ a) '(a ...))))) (m 1))
         (let-syntax ((m (syntax-rules () ((_ (a ...) (b ...)) '((a b) ...))))) (m (1) (2 3))) (let-syntax ((m (syntax-rules () ((_ a ... b ...) 1)))) (m 1)) (let-syntax ((m 5)) (m)) (let-syntax ((m (syntax-rules () ((_) 1)) (m (syntax-rules () ((_) 1)))) (m)) (m))
         (let-syntax ((m (syntax-rules () ((_) 1)))) m) (let-syntax ((m (syntax-rules () ((_) 1)))) (set! m 1)) (let ((x 1)) (define-syntax x (syntax-rules () ((_) 1))) x))
;; 4.3.3: the message is that of syntax-error, after the place if there is one; the arguments are the irritants
(define (end-of s n) (string-copy s (- (string-length s) n)))
(check (guard (e ((error-object? e) (list (end-of (error-object-message e) 9) (error-object-irritants e)))) (eval '(let-syntax ((m (syntax-rules () ((_ x) (syntax-error "bad thing" x 5))))) (m (a b))) env)) => '("bad thing" ((a b) 5)))

;; 4.3.1 let-syntax and letrec-syntax have a body; 5.3.2 says definitions in it are local to it
(check (let ((x 1)) (let-syntax ((m (syntax-rules () ((_) x)))) (define x 2) (list x (m)))) => '(2 1))
(check (let ((x 1)) (let-syntax () (define x 2) x) x) => 1)
(define outside 1)
(let-syntax ((def (syntax-rules () ((_ n v) (define n v))))) (def outside 2) outside)
(check outside => 1)
(check (letrec-syntax ((ev? (syntax-rules () ((_) #t) ((_ x . r) (od? . r)))) (od? (syntax-rules () ((_) #f) ((_ x . r) (ev? . r))))) (list (ev? 1 2) (ev? 1 2 3))) => '(#t #f))
(check (let-syntax ((a (syntax-rules () ((_) 'outer)))) (let-syntax ((a (syntax-rules () ((_) 'inner))) (b (syntax-rules () ((_) (a))))) (b))) => 'outer)
(check (let-syntax ((a (syntax-rules () ((_) 'outer)))) (letrec-syntax ((a (syntax-rules () ((_) 'inner))) (b (syntax-rules () ((_) (a))))) (b))) => 'inner)

;; 5.3, 5.3.2, 5.3.3
(define (no-args) 1)
(define (rest . r) r)
(define (some a . r) (list a r))
(check (list (no-args) (rest) (rest 1 2) (some 1) (some 1 2)) => '(1 () (1 2) (1 ()) (1 (2))))
(check (let () (define a 1) (set! a 2) (define b a) b) => 2)
(check (let () (define (ev? n) (or (= n 0) (od? (- n 1)))) (define (od? n) (and (> n 0) (ev? (- n 1)))) (ev? 10)) => #t)
(check (let ((x 1)) (define-values (x . y) (values 2 3 4)) (list x y)) => '(2 (3 4)))
(check (let () (define-values () (values)) 1) => 1)
(define-values () (values))
(define-values (only-one) 1)
(check only-one => 1)
(check (let () (define-values (a b) (values 1 2)) (define-values (c d) (values (+ a b) b)) (list a b c d)) => '(1 2 3 2))
(check (let () (define-values (f g) (values (lambda (n) (if (= n 0) 'done (g n))) (lambda (n) (f (- n 1))))) (f 3)) => 'done)
(refused (let () (define a 1) (define a 2) a) (let () (define-values (a b) (values 1)) a) (let () (define-values (a) (values 1 2)) a) (let () (define-values (a a) (values 1 2)) a) (define) (let () (define x)) (let () (define 1 2) 1))
;; 5.3.1 "if <variable> is bound to a non-syntax value, [define] has the same effect as set!": a definition again reaches those who use it
(define again 1)
(define (get-again) again)
(define again 2)
(check (get-again) => 2)
;; 5.4 a use of a keyword before its definition does not apply an outer one
(check (let ((x 1)) (define-syntax foo (syntax-rules () ((_ y) (bar y)))) (define-syntax bar (syntax-rules () ((_ y) (+ x y)))) (define x 5) (foo 1)) => 6)
(define-syntax m1 (syntax-rules () ((_) 'first)))
(define before (m1))
(define-syntax m1 (syntax-rules () ((_) 'second)))
(check (list before (m1)) => '(first second))
(define m1 (lambda () 'variable))
(check (m1) => 'variable)

;; 5.5 records
(define-record-type t1 (make-t1 b) t1? (a t1-a set-t1-a!) (b t1-b))
(check (let ((r (make-t1 5))) (set-t1-a! r 1) (list (t1-a r) (t1-b r))) => '(1 5))
(define-record-type t2 (make-t2) t2?)
(check (map t2? (list (make-t2) (make-t1 1) 't2)) => '(#t #f #f))
(define-record-type t3 (make-t3 b a) t3? (a t3-a) (b t3-b))
(check (let ((r (make-t3 1 2))) (list (t3-a r) (t3-b r))) => '(2 1))
;; "The define-record-type construct is generative"
(check (let ((make (lambda () (define-record-type t (make-t x) t? (x t-x)) (list make-t t? t-x)))) (let ((a (make)) (b (make))) (list ((cadr a) ((car a) 1)) ((cadr a) ((car b) 1))))) => '(#t #f))
(check-error (t1-a (make-t2)))
(check-error (set-t1-a! 5 1))
(check-error (make-t1))
(refused (let () (define-record-type t (make-t z) t? (a t-a)) 1) (let () (define-record-type t (make-t a) t? (a t-a) (a t-b)) 1) (let () (define-record-type t (make-t) t? (a t-a) (b t-a)) 1))
(finish)
