;; Chapters 2 and 3 and section 7.1.1, rule by rule: what `read' accepts and what it makes of it.
;; Each rule is quoted or named before its checks. The examples of the report are in 2-7-examples.scm.
(import (scheme base) (scheme char) (scheme cxr) (scheme inexact) (scheme read) (scheme write) (check))

(define (reads s) (read (open-input-string s)))
(define (reads-all s) (let ((port (open-input-string s))) (let loop ((l '())) (let ((x (read port))) (if (eof-object? x) (reverse l) (loop (cons x l)))))))
(define (writes x) (let ((port (open-output-string))) (write x port) (get-output-string port)))
(define (try s) (guard (e ((read-error? e) 'read-error)) (reads-all s)))

;; 2.1 "All implementations must support the following extended identifier characters"
(check (map (lambda (c) (symbol->string (reads (string #\a c #\b)))) (string->list "!$%&*+-./:<=>?@^_~"))
       => (map (lambda (c) (string #\a c #\b)) (string->list "!$%&*+-./:<=>?@^_~")))
(check (map (lambda (c) (symbol? (reads (string c)))) (string->list "!$%&*+-/:<=>?^_~")) => (make-list 16 #t))
;; 7.1.1 <peculiar identifier>
(check (map symbol? (try "+ - +a -a ++ +- -- +@ -@ +.a +.. -.. .. ... .a .+ .- .@ +.+ -> +$ +ab +in +inf +na +nan.0a +inf.0x")) => (make-list 27 #t))
;; "+i, -i and <infnan> below are exceptions to the <peculiar identifier> rule; they are parsed as numbers"
(check (map number? (try "+i -i +I -I +inf.0 -inf.0 +nan.0 -nan.0 +INF.0 -Inf.0 +NaN.0 -NAN.0 +inf.0i -nan.0i")) => (make-list 14 #t))
(check (map symbol? (try "|+i| |1| |+inf.0| |.| ||")) => '(#t #t #t #t #t))
(check (writes (map string->symbol '("+i" "1" "+inf.0" "." "" "a b" "A" "|" "\\" "a.b" "#a" "a#" "+1" "-" "+a" "1e2" "1/2" ".5" "-.e" "+NaN.0" "a;b" "a'b" "(" "a,b" "`" "\"" "\x7f;" "\x0;" "\t")))
       => "(|+i| |1| |+inf.0| |.| || |a b| A |\\|| |\\\\| a.b |#a| a# |+1| - +a |1e2| |1/2| |.5| -.e |+NaN.0| |a;b| |a'b| |(| |a,b| |`| |\"| |\\x7f;| |\\x0;| |\\t|)")
;; 6.5 "any symbol that has been returned as part of a literal expression, or read, and written out using write, will read back in as the identical symbol"
(define (comes-back? s) (let ((x (string->symbol s))) (eq? x (reads (writes x)))))
(check (let loop ((i 0) (bad '())) (if (= i 256) bad (loop (+ i 1) (if (and (comes-back? (string (integer->char i))) (comes-back? (string #\a (integer->char i) #\b))) bad (cons i bad))))) => '())
(check (let ((parts '("+" "-" "." "i" "1" "e" "/" "@" "inf.0" "nan.0" "#" "x" "")))
         (let ((bad '()))
           (for-each (lambda (a) (for-each (lambda (b) (for-each (lambda (c) (for-each (lambda (d) (let ((s (string-append a b c d))) (unless (comes-back? s) (set! bad (cons s bad))))) parts)) parts)) parts)) parts)
           bad))
       => '())
;; Escapes in identifiers: \x<hex>; and the mnemonic ones; 7.1.1 <symbol element>
(check (map symbol->string (try "|\\a\\b\\t\\n\\r\\|| |\\x41;\\X42;\\x3bb;\\x3BB;| |a\nb| |;| |#| |\"|")) => '("\a\b\t\n\r|" "ABλλ" "a\nb" ";" "#" "\""))
(check (try "a|b c|") => (try "a |b c|"))                    ; <delimiter> includes |
;; "Identifiers that begin with a vertical line are terminated by another vertical line"
(check (length (try "|a||b||c|d")) => 4)
;; 2.1 case
(check (eq? 'a 'A) => #f)

;; 2.2, 7.1.1 comments; the line ending is newline, return newline, or return
(check (try "1;x\n2;x\r3;x\r\n4;") => '(1 2 3 4))
(check (try "1 #|a|#2 #|#||#|#3 #||#4 #|||#5 #|#|#|x|#|#|#6") => '(1 2 3 4 5 6))
(check (try "#| |# |#x|") => '(|#x|))
(check (try "(a . b #;c)") => '((a . b)))
(check (try "(a #;b . c)") => '((a . c)))
(check (try "(a . #;b c)") => '((a . c)))
(check (try "#(1 #;2 #| 3 |# 4) #u8(1 #;2 3 ;4\n)") => '(#(1 4) #u8(1 3)))
(check (try "#; ;a\n b c") => '(c))
(check (try "#;#|x|# b c") => '(c))
(check (try "#;'a b #;#(1) c #;\"d\" e") => '(b c e))
(check (try "'#;a b") => '('b))
(check (try ",#|x|#@a") => '((unquote @a)))
(check (try "1 #|") => 'read-error)
(check (try "1 #;") => 'read-error)
(check (try "(1 #;)") => 'read-error)
;; "tokens which require implicit termination may be terminated by any delimiter"
(check (try "a\"b\"c(d)e;f") => '(a "b" c (d) e))
(check (try "#t(1)#f\"x\"#true;y\n12\"z\"#\\a(b)") => '(#t (1) #f "x" #t 12 "z" #\a (b)))
(check (try "a\tb\nc\rd e") => '(a b c d e))
(check (try "'a'b") => '('a 'b))

;; 2.1, 7.1.1 directives: treated as comments; "must be followed by a delimiter"; they affect the reading of subsequent data from the same port
(check (try "#!fold-case AbC #\\A #\\SPACE \"AbC\" #TRUE #!no-fold-case AbC") => '(abc #\A #\space "AbC" #t AbC))
(check (try "(a #!fold-case B . #!no-fold-case C)") => '((a b . C)))
(check (let ((p (open-input-string "#!fold-case A B")) (q (open-input-string "A"))) (let* ((a (read p)) (c (read q)) (b (read p))) (list a b c))) => '(a b A))
(check (try "#!fold-case #!no-fold-case") => '())
(check (try "#!fold-case ΣΑΣ Straße") => (map string->symbol (map string-foldcase '("ΣΑΣ" "Straße"))))
;; 2.1 "does not distinguish between upper and lower case in numbers, nor in <inline hex escape>s"
(check (try "#XFF #xfF #E1.5 1E2 #\\x4a #\\x4A \"\\x4A;\" \"\\X4a;\" #B1 #O7 #D9 #I1/2 1@0 #X1a") => '(255 255 3/2 100. #\J #\J "J" "J" 1 7 9 .5 1 26))
(check (try "#T #F #TRUE #False #U8(1)") => '(#t #f #t #f #u8(1)))
(check (try "#\\Space") => 'read-error)                      ; "#\space and #\Space are distinct"

;; 2.3, 7.1.2 lists
(check (try "(1 . 2) (1 .5) (1 . (2 3)) (1 .(2)) (1 . ()) ( ) ((1)2)") => '((1 . 2) (1 .5) (1 2 3) (1 2) (1) () ((1) 2)))
(check (map try '("(. 1)" "( . )" "(1 . 2 3)" "(1 . 2 . 3)" ". 1" "(1 .)" "#(1 . 2)" "#(" "(" "'" "#(1" "\"" "\"\\" "#" "#u8(1" "#u8(-1)" "#u8(1.0)" "#u8(a)" "#\\" "(1 '"))
       => (make-list 20 'read-error))
(check (map writes (try "'a `(b ,c ,@d) (quote) (quote a b) (quote . a) (a quote b) (unquote x)")) => '("'a" "`(b ,c ,@d)" "(quote)" "(quote a b)" "(quote . a)" "(a quote b)" ",x"))
(check (reads (writes ''(unquote @a))) => ''(unquote @a))         ; 4.2.8: ", @a" is not ",@a"
(check (reads (writes '(1 unquote @a))) => '(1 unquote @a))
(check (reads (writes '(unquote (unquote-splicing a)))) => '(unquote (unquote-splicing a)))

;; 2.3, 6.6 characters
(check (try "#\\a #\\A #\\( #\\) #\\; #\\\" #\\' #\\# #\\x #\\\\ #\\| #\\1") => '(#\x61 #\x41 #\x28 #\x29 #\x3b #\x22 #\x27 #\x23 #\x78 #\x5c #\x7c #\x31))
(check (try "(#\\a) (#\\)) (#\\() #\\  #\\\n") => '((#\a) (#\)) (#\() #\space #\newline))
(check (try "#\\alarm #\\backspace #\\delete #\\escape #\\newline #\\null #\\return #\\space #\\tab") => '(#\x7 #\x8 #\x7f #\x1b #\xa #\x0 #\xd #\x20 #\x9))
(check (try "#\\x0 #\\x41 #\\x10FFFF #\\λ #\\x3bb") => (map integer->char '(0 65 #x10ffff 955 955)))
(check (map try '("#\\spac" "#\\xyz" "#\\ab" "#\\x110000" "#\\xD800" "#\\12")) => (make-list 6 'read-error))
(check (map writes '(#\a #\space #\newline #\tab #\null #\delete #\escape #\alarm #\backspace #\return #\( #\" #\\ #\x #\x1 #\λ))
       => '("#\\a" "#\\space" "#\\newline" "#\\tab" "#\\null" "#\\delete" "#\\escape" "#\\alarm" "#\\backspace" "#\\return" "#\\(" "#\\\"" "#\\\\" "#\\x" "#\\x1" "#\\λ"))
(check (let loop ((i 0) (bad '())) (if (= i #x3000) bad (loop (+ i 1) (if (eqv? (integer->char i) (reads (writes (integer->char i)))) bad (cons i bad))))) => '())

;; 6.7 strings, 7.1.1 <string element>
(check (reads "\"\\a\\b\\t\\n\\r\\\"\\\\\\|\"") => (list->string (map integer->char '(7 8 9 10 13 34 92 124))))
(check (reads "\"\\x41;\\x3bb;x;\"") => "Aλx;")
(check (reads "\"a\\\n   b\"") => "ab")
(check (reads "\"a\\ \t \n \t b\"") => "ab")
(check (reads "\"a\\\r\n   b\"") => "ab")
(check (reads "\"a\\\r   b\"") => "ab")
(check (reads "\"a\\\n\n b\"") => "a\n b")
;; "Any other line ending has the same effect as inserting a \n character into the string"
(check (map reads '("\"a\nb\"" "\"a\r\nb\"" "\"a\rb\"" "\"a\r\rb\"")) => '("a\nb" "a\nb" "a\nb" "a\n\nb"))
(check (map try '("\"\\x41\"" "\"\\xg;\"" "\"\\x110000;\"" "\"\\x;\"")) => (make-list 4 'read-error))
(check (writes "a\"b\\c\nd\te|") => "\"a\\\"b\\\\c\\nd\\te|\"")
(check (let loop ((i 0) (bad '())) (if (= i #x3000) bad (loop (+ i 1) (let ((s (string #\a (integer->char i) #\b))) (if (equal? s (reads (writes s))) bad (cons i bad)))))) => '())

;; 2.4 datum labels: "the result is the same object as the #n="
(check (try "#0=a #1=(b #2=c #2#)") => '(a (b c c)))
(check (let ((x (reads "(#0=(1) #0# #1=\"s\" #1# #22=#(2) #22#)"))) (map eq? (list (car x) (caddr x) (car (cddddr x))) (list (cadr x) (cadddr x) (cadr (cddddr x))))) => '(#t #t #t))
(check (let ((x (reads "#0=(#0#)"))) (eq? x (car x))) => #t)
(check (let ((x (reads "#0=(a . #0#)"))) (eq? x (cdr x))) => #t)
(check (let ((x (reads "#0='#0#"))) (eq? x (cadr x))) => #t)
(check (let ((x (reads "(#0=(1 . 2) (3 . #0#))"))) (eq? (car x) (cdadr x))) => #t)
(check (let ((x (reads "#0=#(#1=(#0#) #1#)"))) (list (eq? x (car (vector-ref x 1))) (eq? (vector-ref x 0) (vector-ref x 1)))) => '(#t #t))
;; "The scope of a datum label is the portion of the outermost datum in which it appears that is to the right of the label"
(check (try "(#0=a) #0#") => 'read-error)
(check (try "(#0# #0=a)") => 'read-error)
(check (try "#0=#0#") => 'read-error)
(check (try "(#0=#0# 1)") => 'read-error)
(check (let ((x (reads "(#0=(1 2) #;#0# #0#)"))) (eq? (car x) (cadr x))) => #t)
(check (let ((x '(#0=(1 2) #0#))) (eq? (car x) (cadr x))) => #t)
(check (let ((x '#0=(1 #0# . #0#))) (and (eq? x (cadr x)) (eq? x (cddr x)))) => #t)
(check (let ((x '#0=#(1 #0#))) (eq? x (vector-ref x 1))) => #t)

;; 3.2 "No object satisfies more than one of the following predicates"
(define-record-type thing (make-thing) thing?)
(define predicates (list boolean? char? null? pair? procedure? symbol? bytevector? eof-object? number? port? string? vector? thing?))
(check (map (lambda (x) (apply + (map (lambda (p) (if (p x) 1 0)) predicates)))
            (list #t #f #\a '() '(1) car (lambda () 1) 'a #u8() #u8(1) (eof-object) 1 1.5 1/2 +i 100000000000000000000 (current-output-port) (open-input-string "") "" "λ" #() #(1) (make-thing) (call/cc (lambda (k) k)) (make-parameter 1)))
       => (make-list 25 1))
(check (map (lambda (p) (p #t)) predicates) => '(#t #f #f #f #f #f #f #f #f #f #f #f #f))

;; 3.4 "All objects created by the other procedures listed in this report are mutable" (new ones each time: 6.1)
(check (map (lambda (s) (string-set! s 0 #\λ) (string-ref s 0))
            (list (make-string 1 #\a) (string #\a) (string-copy "abc") (string-append "abc") (string-append "abc" "") (list->string '(#\a)) (vector->string #(#\a)) (utf8->string #u8(65)) (number->string 10) (substring "abc" 0 3)
                  (string-map (lambda (c) c) "abc") (read-line (open-input-string "abc")) (read-string 2 (open-input-string "abc"))))
       => (make-list 13 #\λ))
(check (let ((s "abc")) (string-set! (string-append s) 0 #\x) (string-set! (string-copy s) 0 #\x) (string-set! (string-append s "") 0 #\x) (string-set! (string-append "" s) 0 #\x) s) => "abc")
(check (let ((v (vector 1 2)) (b (bytevector 1 2)) (l (list 1 2)))
         (vector-set! (vector-append v) 0 'x) (vector-set! (vector-copy v) 0 'x) (vector-set! (vector-append v #()) 0 'x)
         (bytevector-u8-set! (bytevector-append b) 0 9) (bytevector-u8-set! (bytevector-copy b) 0 9) (bytevector-u8-set! (bytevector-append b #u8()) 0 9)
         (set-car! (list-copy l) 'x) (set-car! (map + l) 'x) (set-car! (reverse l) 'x) (set-car! (vector->list v) 'x) (vector-set! (list->vector l) 0 'x) (vector-set! (vector-map + v) 0 'x)
         (list v b l))
       => '(#(1 2) #u8(1 2) (1 2)))
(finish)
