;; (tower host): host code in R7RS programs. tests/host/types.scm has all the types; here it is what differs from the core:
;; names, strings, libraries, macros.
(import (scheme base) (scheme write) (tower host) (rename (libraries points) (length-of points:length)) (check))

(host-declare (c "#include <stdlib.h>" "#include <string.h>" "#include <stdio.h>"))

;; Numbers
(define-host (triple (x int)) int (c "int r = x;" "r *= 3;" "return r;"))
(define-host-constant max-int int (c "INT_MAX"))
(check (map triple '(1 2 -3)) => '(3 6 -9))
(check max-int => 2147483647)
(define (message thunk)
  (guard (e (#t (apply string-append (error-object-message e) (map (lambda (x) (let ((p (open-output-string))) (write-string " " p) (write x p) (get-output-string p)))
                                                                   (error-object-irritants e))))) (thunk)))
(check (message (lambda () (triple 'a))) => "triple: x is not of type int: a")
(check (message (lambda () (triple 4294967296))) => "triple: x is not of type int: 4294967296")
(check (message (lambda () (triple (expt 10 30)))) => "triple: x is not of type int: 1000000000000000000000000000000")
(define-host (half (x double)) double (c "x / 2"))
(check (list (half 3) (half 1.5)) => '(1.5 .75))
(check (message (lambda () (half 1/2))) => "half: x is not of type double: 1/2")

;; Names are hygienic, those that a parameter or the program hides too.
(define (f list define) (define-host (g (begin int) (if int)) int (c "begin * 10 + if_")) (+ (g 3 4) list define))
(check (f 1 2) => 37)

;; Strings are those of R7RS, in UTF-8 for C. Bytes are bytevectors.
(define-host (c-length (s string)) size (c "strlen"))
(define-host (same (s string)) string (c "s"))
(define-host (copy (s (maybe string))) (maybe (owned string)) (c "s ? strdup(s) : NULL"))
(define-host (sum (b bytes)) int (c "int s = 0; for (size_t i = 0; i < b_length; i++) s += b[i]; return s;"))
(define-host (fill! (b buffer) (x uint8)) void (c "memset(b, x, b_length)"))
(check (map c-length '("" "abc" "λx" "\x1F600;")) => '(0 3 3 4))
(check (map same '("" "abc" "é" "λx\x1F600;")) => '("" "abc" "é" "λx\x1F600;"))
(check (map copy '("λ" #f)) => '("λ" #f))
(check (message (lambda () (c-length 'a))) => "c-length: s is not of type string: a")
(check (message (lambda () (c-length (bytevector 65)))) => "c-length: s is not of type string: #u8(65)")
(check (message (lambda () (copy 5))) => "copy: s is not of type (maybe string): 5")
(check (sum (bytevector 1 2 3)) => 6)
(check (let ((b (make-bytevector 3 0))) (fill! b 7) b) => #u8(7 7 7))
(define-host (next (c char32)) char32 (c "c + 1"))
(check (next #\λ) => #\μ)

;; Procedures, called by C
(define-host (each-word (s string) (f (function (string int) void))) void
  (c "char *copy = strdup(s), *p = copy; int n = 0;"
     "for (char *w; (w = strsep(&p, \" \")); n++) f(w, n);"
     "free(copy);"))
(define (words s) (let ((l '())) (each-word s (lambda (w n) (set! l (cons (cons n w) l)))) (reverse l)))
(check (words "one λ three") => '((0 . "one") (1 . "λ") (2 . "three")))
(check (message (lambda () (each-word "a" 5))) => "each-word: f is not of type (function (string int) void): 5")
(check (call/cc (lambda (k) (each-word "a b" (lambda (w n) (k w))) 'end)) => "a")
(define-for-host (shout (s string) (n int)) int (c "shout") (set! shouted (list (string-append s "!") n)) (+ n 1))
(define shouted #f)
(define-host (call-shout) int calls-back (c "return shout(\"hé\", 4);"))
(check (call-shout) => 5)
(check shouted => '("hé!" 4))
(check (shout "directly" 1) => 2)

;; Types
(define-host-type cell (c "int *") (release (c "free")))
(define-host (new-cell (n int)) cell (c "int *p = malloc(sizeof *p); *p = n; return p;"))
(define-host (cell-value (p cell)) int (c "*p"))
(define c (new-cell 42))
(check (list (cell? c) (cell? 5) (host-value? c) (cell-value c)) => '(#t #f #t 42))
(host-release! c)
(check (list (host-released? c) (host-address c)) => '(#t 0))
(check (message (lambda () (cell-value 3))) => "cell-value: p is not of type cell: 3")
(define-host (divide (a int) (b int)) (list (quotient int) (remainder int)) (c "*quotient = a / b; *remainder = a % b;"))
(check (divide 17 5) => '(3 2))
(define-host (home) (maybe pointer) (c "return NULL;"))
(check (home) => #f)

;; From a library, and from its macros
(define p (make-point 3. 4))
(check (list (point? p) (point? c) (points:length p) (point-x p)) => '(#t #f 5. 3.))
(set-point-x! p 0)
(check (points:length p) => 4.)
(define-twice twice int)
(define-twice twice-as-much double)
(define helper 'mine)
(check (list (twice 4) (twice-as-much 1.5) helper) => '(8 3. mine))
(define-syntax define-c
  (syntax-rules () ((_ (name x ...) text) (define-host (name (x int) ...) int (c text)))))
(define-c (sub a b) "a - b")
(check (sub 10 3) => 7)
(finish)
