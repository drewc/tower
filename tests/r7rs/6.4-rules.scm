;; Sections 6.4 to 6.9, rule by rule: lists, characters, strings, vectors, bytevectors. The examples of the report are in 2-7-examples.scm.
(import (scheme base) (scheme char) (scheme cxr) (scheme read) (scheme write) (check))

(define-syntax errors (syntax-rules () ((_ e ...) (begin (check-error e) ...))))
(define (circular . l) (let ((l (list-copy l))) (let loop ((p l)) (if (pair? (cdr p)) (loop (cdr p)) (set-cdr! p l))) l))

;; 6.4 "It is an error to take the car of the empty list"; the 28 compositions
(errors (car 1) (cdr '()) (cadr '(1)) (cddr '(1)) (caar '(1)) (cdddr '(1 2)) (cadddr '(1 2 3)) (set-car! '() 1) (set-cdr! 5 1))
(define tree '((((1 . 2) . (3 . 4)) . ((5 . 6) . (7 . 8))) . (((9 . 10) . (11 . 12)) . ((13 . 14) . (15 . 16)))))
(check (list (caaaar tree) (cdaaar tree) (cadaar tree) (cddaar tree) (caadar tree) (cdadar tree) (caddar tree) (cdddar tree) (caaadr tree) (cdaadr tree) (cadadr tree) (cddadr tree) (caaddr tree) (cdaddr tree) (cadddr tree) (cddddr tree))
       => '(1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16))
(check (list (caaar tree) (cdaar tree) (cadar tree) (cddar tree) (caadr tree) (cdadr tree) (caddr tree) (cdddr tree)) => '((1 . 2) (3 . 4) (5 . 6) (7 . 8) (9 . 10) (11 . 12) (13 . 14) (15 . 16)))
(check (list (caar tree) (cdar tree) (cadr tree) (cddr tree)) => '(((1 . 2) . (3 . 4)) ((5 . 6) . (7 . 8)) ((9 . 10) . (11 . 12)) ((13 . 14) . (15 . 16))))
(check (list (list? (circular 1 2 3)) (list? '(1 . 2)) (list? 5) (list? (circular 1))) => '(#f #f #f #f))
(check (list (make-list 0) (make-list 0 1) (length (make-list 3)) (make-list 2 'a)) => '(() () 3 (a a)))
(errors (length '(1 . 2)) (length 5) (make-list -1) (make-list 1.) (reverse '(1 . 2)) (reverse 5) (list-tail '(1 2) 3) (list-ref '(1 2) 2) (list-ref '(1 2) -1) (list-ref '(1 2) 1.) (list-set! (list 1 2) 2 0))
;; append: "If there is exactly one argument, it is returned. Otherwise the resulting list is always newly allocated, except that it shares structure with the last argument"
(check (list (append) (append 5) (append '() '()) (append '() 5) (append '(1) 2) (append '(1) '() '(2) '() '(3 . 4)) (append '(1) '())) => '(() 5 () 5 (1 . 2) (1 2 3 . 4) (1)))
(check (let ((a (list 1 2)) (b (list 3))) (let ((c (append a b)) (d (append a '()))) (list (eq? (cddr c) b) (eq? d a) (eq? (cdr d) (cdr a)) (eq? (append a) a)))) => '(#t #f #f #t))
(errors (append '(1 . 2) '(3)) (append 1 '(2)))
(check (list (list-tail '(1 2 3) 0) (list-tail '(1 2 3) 3) (list-tail '(1 2 . 3) 2) (list-ref (circular 1 2 3) 10) (car (list-tail (circular 1 2 3) 11))) => '((1 2 3) () 3 2 3))
;; memq memv member assq assv assoc: which predicate; the order of the arguments of compare; no match
(check (list (memq 'c '(a b)) (memv 1.5 '(1 1.5 2)) (memv 1/2 '(1/2)) (memv 100000000000000000000 '(1 100000000000000000000)) (member 2. '(1 2)) (member 2. '(1 2 3) =) (member "b" '("a" "b"))) => '(#f (1.5 2) (1/2) (100000000000000000000) #f (2 3) ("b")))
(check (let ((l '())) (member 1 '(2 3) (lambda (a b) (set! l (cons (list a b) l)) #f)) (assoc 1 '((2 . x) (3 . y)) (lambda (a b) (set! l (cons (list a b) l)) #f)) (reverse l)) => '((1 2) (1 3) (1 2) (1 3)))
(check (member 2 '(1 2 3) <) => '(3))
(check (list (assv 1/2 '((1 . a) (1/2 . b))) (assoc "b" '(("a" . 1) ("b" . 2))) (assoc 3 '((1 . a) (4 . b)) <) (assq 'x '())) => '((1/2 . b) ("b" . 2) (4 . b) #f))
(check (let ((l '(a b c))) (eq? (memq 'b l) (cdr l))) => #t)
(check (let ((l '((a 1) (b 2)))) (eq? (assq 'b l) (cadr l))) => #t)
;; list-copy
(check (list (list-copy '()) (list-copy 5) (list-copy '(1 2 . 3)) (list-copy '(1))) => '(() 5 (1 2 . 3) (1)))
(check (let* ((a (list (list 1) 2)) (b (list-copy a))) (list (eq? a b) (eq? (cdr a) (cdr b)) (eq? (car a) (car b)))) => '(#f #f #t))

;; 6.6 comparisons with several arguments, by code; -ci by char-foldcase
(check (list (char=? #\a #\a #\a) (char=? #\a #\a #\b) (char<? #\a #\b #\c) (char<? #\a #\c #\b) (char>? #\c #\b #\a) (char<=? #\a #\a #\b) (char>=? #\b #\b #\a) (char>=? #\b #\b #\c) (char<? #\A #\a) (char<? #\z #\λ)) => '(#t #f #t #f #t #t #t #f #t #t))
(check (list (char-ci=? #\a #\A #\a) (char-ci<? #\a #\B #\c) (char-ci>? #\C #\b #\A) (char-ci<=? #\a #\A #\b) (char-ci>=? #\b #\B #\a) (char-ci=? #\Σ #\ς #\σ) (char-ci=? #\ß #\ß) (char-ci<? #\_ #\A)) => '(#t #t #t #t #t #t #t #t))
(errors (char=? #\a 'a) (char<? #\a #\b 1) (char-upcase "a") (char->integer 1) (integer->char -1) (integer->char #x110000) (integer->char 1.))
;; "They must return #t when applied to characters with the Unicode properties Alphabetic, Numeric_Digit, White_Space, Uppercase, Lowercase"
(check (map (lambda (c) (list (char-alphabetic? c) (char-numeric? c) (char-whitespace? c) (char-upper-case? c) (char-lower-case? c)))
            (list #\a #\Z #\5 #\space #\tab #\newline #\xc #\x85 #\xa0 #\_ #\λ #\Λ #\ß #\x661 #\½ #\² #\中 #\ª #\x1c5 #\x2003 #\Ⅷ #\x345 #\x200b #\ⓐ))
       => '((#t #f #f #f #t) (#t #f #f #t #f) (#f #t #f #f #f) (#f #f #t #f #f) (#f #f #t #f #f) (#f #f #t #f #f) (#f #f #t #f #f) (#f #f #t #f #f) (#f #f #t #f #f) (#f #f #f #f #f) (#t #f #f #f #t) (#t #f #f #t #f) (#t #f #f #f #t) (#f #t #f #f #f) (#f #f #f #f #f) (#f #f #f #f #f) (#t #f #f #f #f) (#t #f #f #f #t) (#t #f #f #f #f) (#f #f #t #f #f) (#t #f #f #t #f) (#t #f #f #f #t) (#f #f #f #f #f) (#t #f #f #f #t)))
(check (map (lambda (c) (list (char-upcase c) (char-downcase c) (char-foldcase c))) (list #\a #\A #\1 #\ß #\ÿ #\ς #\Σ #\x1c5 #\Ω #\x2126 #\ı #\x13a0 #\xab70))
       => '((#\A #\a #\a) (#\A #\a #\a) (#\1 #\1 #\1) (#\ß #\ß #\ß) (#\Ÿ #\ÿ #\ÿ) (#\Σ #\ς #\σ) (#\Σ #\σ #\σ) (#\x1c4 #\x1c6 #\x1c6) (#\Ω #\ω #\ω) (#\x2126 #\ω #\ω) (#\I #\ı #\ı) (#\x13a0 #\xab70 #\x13a0) (#\x13a0 #\xab70 #\x13a0)))
(check (let loop ((i 0) (bad '())) (if (= i #x110000) bad (loop (if (= i #xd7ff) #xe000 (+ i 1)) (if (= i (char->integer (integer->char i))) bad (cons i bad))))) => '())
(check (let loop ((i 0) (bad '())) (if (= i #x30000) bad (loop (if (= i #xd7ff) #xe000 (+ i 1)) (let* ((c (integer->char i)) (d (digit-value c))) (if (if (char-numeric? c) (and (exact-integer? d) (<= 0 d 9)) (not d)) bad (cons i bad)))))) => '())

;; 6.7 "It is an error if k is not a valid index"; start and end (1.3.3): defaults, empty parts, errors
(define s "abcdef")
(errors (string-ref s 6) (string-ref s -1) (string-ref s 1.) (string-ref 'a 0) (string-set! (string-copy s) 6 #\a) (string-set! (string-copy s) 0 1) (make-string -1) (make-string 2 'a) (string #\a 1) (string-length 'a)
        (string-copy s 7) (string-copy s 3 2) (string-copy s 0 7) (string-copy s -1) (substring s 0 7) (substring s 4 3) (string->list s 7) (string->list s 2 1) (string->vector s 7) (string->utf8 s 0 7) (string-fill! (make-string 2) 1)
        (string-fill! (make-string 2) #\a 3) (string-copy! (make-string 2) 0 "abc") (string-copy! (make-string 2) 3 "") (string-copy! (make-string 2) -1 "a") (string-copy! (make-string 5) 1 "abc" 2 1) (string-append "a" #\b) (list->string '(#\a 1)) (list->string '(#\a . #\b)) (vector->string #(#\a 1))
        (string=? "a" 'a) (string<? "a" "b" 1))
(check (list (string-copy s) (string-copy s 2) (string-copy s 2 4) (string-copy s 6) (string-copy s 3 3) (substring s 0 0)) => '("abcdef" "cdef" "cd" "" "" ""))
(check (list (string->list s) (string->list s 4) (string->list s 1 3) (string->list s 6) (string->vector s 4) (string->vector s 1 3) (string->vector "") (vector->string #(#\a #\b #\c) 1) (vector->string #(1 #\b #\c 2) 1 3)) => '((#\a #\b #\c #\d #\e #\f) (#\e #\f) (#\b #\c) () #(#\e #\f) #(#\b #\c) #() "bc" "bc"))
(check (string-length (make-string 3)) => 3)
(check (list (string) (string #\a #\λ) (string-append) (string-append "a" "" "λ" "b") (make-string 0) (list->string '())) => '("" "aλ" "" "aλb" "" ""))
(check (let ((a (make-string 5 #\-))) (string-fill! a #\x 3) (string-fill! a #\λ 1 2) (string-fill! a #\y 5) a) => "-λ-xx")
;; "if the source and destination overlap, copying takes place as if the source is first copied into a temporary string"
(define (overlapped s . arguments) (let ((s (string-copy s))) (apply string-copy! s (car arguments) s (cdr arguments)) s))
(check (list (overlapped s 1 0 5) (overlapped s 0 1 6) (overlapped s 2 0 3) (overlapped s 0 2) (overlapped s 0) (overlapped "aλcdef" 1 0 5) (overlapped "aλcdef" 0 1 6)) => '("aabcde" "bcdeff" "ababcf" "cdefef" "abcdef" "aaλcde" "λcdeff"))
(check (let ((a (string-copy "12345"))) (string-copy! a 2 "λμν" 1) (string-copy! a 0 "x") (string-copy! a 5 "") a) => "x2μν5")
;; comparisons: exactly one of <, =, >; <= iff not >; several arguments; -ci by string-foldcase, a full folding
(check (list (string=? "a" "a" "a") (string=? "a" "a" "b") (string<? "a" "b" "c") (string<? "a" "c" "b") (string>? "c" "b" "a") (string<=? "a" "a" "b") (string>=? "b" "b" "c") (string<? "" "a") (string<? "a" "ab") (string<? "a" "a")) => '(#t #f #t #f #t #t #f #t #t #f))
(check (let ((l '("" "a" "A" "ab" "b" "λ" "aλ" "a\x0;" "é" "\x10000;" "\xffff;")))
         (let ((bad '())) (for-each (lambda (a) (for-each (lambda (b) (unless (and (= 1 (+ (if (string<? a b) 1 0) (if (string=? a b) 1 0) (if (string>? a b) 1 0))) (eq? (string<=? a b) (not (string>? a b))) (eq? (string>=? a b) (not (string<? a b))) (eq? (string<? a b) (string>? b a))) (set! bad (cons (list a b) bad)))) l)) l) bad)) => '())
(check (list (string-ci=? "Straße" "STRASSE" "strasse") (string-ci=? "ΧΑΟΣ" "χαος" "χαοσ") (string-ci<? "a" "B" "c") (string-ci>? "C" "b" "A") (string-ci<=? "a" "A" "b") (string-ci>=? "b" "B" "a") (string-ci=? "a" "b")) => '(#t #t #t #t #t #t #f))
(check (list (string-upcase "Straße λ ŉ") (string-downcase "ABC ÀΛ") (string-foldcase "Straße ΣΑΣ") (string-upcase "ﬁ") (string-upcase "") (string-downcase "İ")) => '("STRASSE Λ ʼN" "abc àλ" "strasse σασ" "FI" "" "i̇"))
(check (and (member (string-downcase "ΧΑΟΣ ΧΑΟΣΑ") '("χαος χαοσα" "χαοσ χαοσα")) #t) => #t)

;; 6.8
(define v #(1 2 3 4 5))
(errors (vector-ref v 5) (vector-ref v -1) (vector-ref v 1.) (vector-ref '(1) 0) (vector-set! (vector 1) 1 0) (make-vector -1) (vector-length '()) (vector->list v 6) (vector->list v 3 2) (vector-copy v 0 6) (vector-copy v 4 3) (vector-fill! (vector 1) 0 2) (vector-append v 1) (list->vector '(1 . 2)) (list->vector 1)
        (vector-copy! (vector 1 2) 0 #(1 2 3)) (vector-copy! (vector 1 2) 3 #()) (vector-copy! (vector 1 2) -1 #(1)) (vector-copy! (vector 1 2 3) 0 #(1 2 3) 2 1) (vector-map 1 #(1)) (vector-for-each car #(1)))
(check (list (vector) (make-vector 0) (vector-length (make-vector 3)) (make-vector 2 'a) (vector->list #()) (vector->list v 5) (vector->list v 3) (vector->list v 1 3) (vector-copy v 3) (vector-copy v 1 1) (vector-append) (vector-append #(1) #() #(2 3)) (list->vector '()))
       => '(#() #() 3 #(a a) () () (4 5) (2 3) #(4 5) #() #() #(1 2 3) #()))
(check (let ((a (vector 1 2 3 4 5))) (vector-fill! a 0 3) (vector-fill! a 9 0 1) (vector-fill! a 7 5) a) => #(9 2 3 0 0))
(define (moved v . arguments) (let ((v (vector-copy v))) (apply vector-copy! v (car arguments) v (cdr arguments)) v))
(check (list (moved v 1 0 4) (moved v 0 1 5) (moved v 2 0 3) (moved v 0 2) (moved v 5 0 0)) => '(#(1 1 2 3 4) #(2 3 4 5 5) #(1 2 1 2 3) #(3 4 5 4 5) #(1 2 3 4 5)))
;; 6.9
(define b #u8(1 2 3 4 5))
(errors (bytevector-u8-ref b 5) (bytevector-u8-ref b -1) (bytevector-u8-set! (bytevector 1) 0 256) (bytevector-u8-set! (bytevector 1) 0 -1) (bytevector-u8-set! (bytevector 1) 1 0) (bytevector-u8-set! (bytevector 1) 0 1.) (bytevector 256) (bytevector 'a) (make-bytevector 2 256) (make-bytevector -1) (bytevector-copy b 6) (bytevector-copy b 3 2)
        (bytevector-append b #(1)) (bytevector-copy! (bytevector 1 2) 0 b) (bytevector-copy! (bytevector 1 2) 3 #u8()) (bytevector-length #(1)) (utf8->string "a") (utf8->string b 6) (string->utf8 b) (bytevector-u8-ref "abc" 0))
(check (list (bytevector-length (make-bytevector 3)) (bytevector-length #u8()) (bytevector-copy b) (bytevector-copy b 3) (bytevector-copy b 5) (bytevector-append) (bytevector-append b #u8() #u8(255))) => '(3 0 #u8(1 2 3 4 5) #u8(4 5) #u8() #u8() #u8(1 2 3 4 5 255)))
(define (shifted v . arguments) (let ((v (bytevector-copy v))) (apply bytevector-copy! v (car arguments) v (cdr arguments)) v))
(check (list (shifted b 1 0 4) (shifted b 0 1 5) (shifted b 2 0 3) (shifted b 0 2)) => '(#u8(1 1 2 3 4) #u8(2 3 4 5 5) #u8(1 2 1 2 3) #u8(3 4 5 4 5)))
(check (list (utf8->string #u8(97 206 187 98) 1) (utf8->string #u8(97 206 187 98) 1 3) (utf8->string #u8()) (string->utf8 "aλ中\x1f600;") (string->utf8 "aλb" 1) (string->utf8 "aλb" 1 2) (string->utf8 "") (utf8->string #u8(240 159 152 128)))
       => '("λb" "λ" "" #u8(97 206 187 228 184 173 240 159 152 128) #u8(206 187 98) #u8(206 187) #u8() "\x1f600;"))
(finish)
