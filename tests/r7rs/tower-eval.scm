;; What is particular to our eval. It must be the same in an executable, which contains
;; its own front end, as with `tower run', where it is that of the compiler.
(define-library (inside) (export one) (import (scheme base)) (begin (define one 1)))
(import (scheme base) (scheme eval) (scheme repl) (tower threads) (inside) (libraries asks) (only (libraries native) doubled) (check)
        (only (srfi 151) bit-count) (only (tower core) last-pair))

(define of-the-program 2)
(define base (environment '(scheme base)))

;; It knows the program: its libraries, and its top level as (interaction-environment). What the program never assigns stays as it is for the program:
;; a definition makes a variable for `eval', which starts with the program's value.
(check one => 1)
(check (eval 'one (environment '(inside))) => 1)
(check (eval 'of-the-program (interaction-environment)) => 2)
(check-error (eval 'of-the-program base))
(check (eval '(begin (define of-eval 3) (+ of-eval of-the-program)) (interaction-environment)) => 5)
(check-error (eval '(set! of-the-program 3) (interaction-environment)))
(eval '(define (made-before) of-the-program) (interaction-environment))
(check (eval '(begin (define of-the-program (+ of-the-program 5)) of-the-program) (interaction-environment)) => 7)
(check (eval 'of-the-program (interaction-environment)) => 7)
(check (eval '(begin (set! of-the-program 8) (define of-the-program (+ of-the-program 1)) of-the-program) (interaction-environment)) => 9)
(check (list of-the-program (eval '(made-before) (interaction-environment))) => '(2 2))
(define (called-by-program x) (list 'program x))
(define (calls-it x) (called-by-program x))
(check (eval '(begin (define (called-by-program x) (list 'eval x)) (list (called-by-program 1) (calls-it 1))) (interaction-environment)) => '((eval 1) (program 1)))
(define shared 1) (set! shared 2)
(check (begin (eval '(define shared 3) (interaction-environment)) shared) => 3)
(check-error (eval '(define of-the-program (car 5)) (interaction-environment)))
(check (eval 'of-the-program (interaction-environment)) => 9)
(check of-the-program => 2)
;; Also with --whole, where only what something may use is there: what a library passes on under another name, what comes from
;; (tower core), and what a library that is only loaded at run time takes from there.
(check (eval '(bit-count 7) (interaction-environment)) => 3)
(check (eval '(last-pair '(1 2)) (interaction-environment)) => '(2))
(check (eval '(list (top 3/4) (bytevector? (first-word (string->symbol "s")))) (environment '(scheme base) '(libraries words))) => '(3 #t))
;; Constants are the objects given.
(define data (list "a" 100000000000000000000 1/2))
(check (eq? (eval (list 'quote data) base) data) => #t)
(check (eval '(let loop ((i 0) (sum 0.)) (if (= i 4) (* sum (/ 1 2) (+ 1 2)) (loop (+ i 1) (+ sum i)))) base) => 9.)
;; Arithmetic: in line for the compiler, so the evaluator must have all operations that this needs.
(define-syntax same
  (syntax-rules () ((_ e ...) (begin (check (eval 'e base) => e) ...))))
(same (+ 7 2) (- 7 2) (* 7 2) (/ 7 2) (= 7 2) (< 7 2) (> 7 2) (<= 7 2) (>= 7 2) (quotient 7 2) (remainder -7 2) (- 7)
      (truncate-quotient -7 2) (truncate-remainder -7 2) (quotient 7 -1) (+ 1152921504606846975 1) (- -1152921504606846976 1)
      (* 1152921504606846975 3) (- -1152921504606846976) (+ 1/2 3) (- 7.5 2) (* 7.5 2.5) (< 1/2 0.75) (inexact 7) (inexact 1/4)
      (+ 1 2 3.) (- 10 1 2) (* 2 3 4) (< 1 2 3))
(check-error (eval '(- 'a 1) base))
(check-error (eval '(quotient 1 0) base))

;; A transformer of a library that calls a procedure of one with C: `eval' expands that one again, where there is no C compiler.
(check (list (asked) (doubled 4)) => '(2 8))
(check (eval '(list (asked) (doubled 4)) (interaction-environment)) => '(2 8))
;; (when the program is compiled for WebAssembly, the compiler runs the code for it, and can call: #(#f 7))
(check (if (member (asked-c) '(#(#t 0) #(#f 7))) #t (asked-c)) => #t)
(check (eval '(asked-c) (interaction-environment)) => #(#t 0))

;; Variables that a macro introduces are numbered, those of eval apart from those of the program.
(define-syntax define-constant (syntax-rules () ((_ name value) (begin (define hidden value) (define (name) hidden)))))
(define-constant constant-one 1)
(check (list (constant-one) (eval '(begin (define-syntax define-constant (syntax-rules () ((_ name value) (begin (define hidden value) (define (name) hidden)))))
                                          (define-constant constant-two 2) (constant-two))
                                   (interaction-environment)))
       => '(1 2))

;; With threads: in several at once, and of programs that use them

(define (iota n) (do ((i (- n 1) (- i 1)) (l '() (cons i l))) ((< i 0) l)))
(define env (environment '(scheme base) '(tower threads)))
(check (parallel-map (lambda (i) (eval `(let-values (((a b) (values ,i 1))) (cond ((= a 0) 'zero) (else (+ a b)))) env)) (iota 30))
       => (cons 'zero (map (lambda (i) (+ i 2)) (iota 29))))
(check (eval '(let ((c (new-channel)) (m (new-mutex)))
                (future (with-mutex m (channel-send! c 'x)))
                (list (select ((receive y c) y) ((timeout 5) 'late)) (parallel 1 2)))
             env)
       => '(x (1 2)))
(finish)
