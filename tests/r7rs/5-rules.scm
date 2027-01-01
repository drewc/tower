;; Sections 5.1, 5.2, 5.6, 5.7: programs and libraries, rule by rule. 5.3 to 5.5 are in 4.3-rules.scm

;; 5.6.1 "When a library is loaded, its expressions are executed in textual order": all <begin>, include and include-ci
;; declarations, "in the order in which they appear in the library"
(define-library (rules order)
  (begin (define log '()) (define (note! x) (set! log (cons x log))) (note! 1))
  (export (rename get-log log) note!)
  (begin (note! 2) (define late (begin (note! 3) 'late)))
  (import (scheme base))                ; imports hold for all of the library, wherever they stand
  (cond-expand (full-unicode (begin (note! 4))) (else (begin (note! 'no-unicode))))
  (begin (define (get-log) (reverse log)) (note! 5)))
;; "The exports: an <identifier> names itself, (rename <identifier1> <identifier2>)"
(define-library (rules names)
  (export a (rename b c) (rename a d) swap! (rename my-if if*))
  (import (scheme base))
  (begin (define a 'a) (define b 'b)
         (define-syntax swap! (syntax-rules () ((_ x y) (let ((t x)) (set! x y) (set! y t)))))
         (define-syntax my-if (syntax-rules () ((_ c x y) (cond (c x) (else y)))))))
;; include-ci, include-library-declarations: 5.6.1
(define-library (rules files)
  (export folded)
  (import (scheme base))
  (include-ci "included/upper.scm"))
(define-library (rules declarations)
  (include-library-declarations "included/declarations.scm"))
;; "<library name> is a list whose members are identifiers and exact non-negative integers"
(define-library (rules 0 12 x) (export n) (import (scheme base)) (begin (define n 12)))
;; Exports imported from elsewhere, and nothing but them
(define-library (rules reexport) (export car (rename cdr rest) n) (import (scheme base) (rules 0 12 x)))
;; An empty library
(define-library (rules empty))
;; cond-expand in a library, 5.6.1 and 4.2.1: and, or, not, library, else; no clause that holds
(define-library (rules conditions)
  (export l)
  (import (scheme base))
  (begin (define l '()) (define-syntax add (syntax-rules () ((_ x) (set! l (cons x l))))))
  (cond-expand ((and) (begin (add 'and))) (else (begin (add 'wrong))))
  (cond-expand ((or) (begin (add 'wrong))) ((or no-such-feature r7rs) (begin (add 'or))))
  (cond-expand ((not r7rs) (begin (add 'wrong))) ((not (not (library (scheme base)))) (begin (add 'not))))
  (cond-expand ((library (no such library)) (begin (add 'wrong))) ((and r7rs (library (rules names))) (begin (add 'library) (add 'two))))
  (cond-expand (no-such-feature (begin (add 'wrong))))
  (cond-expand (r7rs)))
;; What a library defines is its own: a macro refers to what is not exported
(define-library (rules hidden)
  (export count-up! counted)
  (import (scheme base))
  (begin (define count 0)
         (define (increase! n) (set! count (+ count n)))
         (define (counted) count)
         (define-syntax count-up! (syntax-rules () ((_) (increase! 1)) ((_ n) (begin (increase! n) count))))))
;; A library may define a name that others have in (scheme base)
(define-library (rules own-list)
  (export list own)
  (import (rename (scheme base) (list base:list)))
  (begin (define (list . l) (base:list 'own l)) (define (own) (list 1))))

(import (scheme base) (scheme eval) (scheme repl) (scheme write) (check))
;; 5.2 import sets, one in the other: "only", "except", "prefix", "rename"
(import (rules order)
        (only (rules names) a c d)
        (prefix (except (rules names) a c d) n:)
        (rename (rules files) (folded f1))
        (only (prefix (rename (rules 0 12 x) (n m)) p:) p:m)
        (except (rename (prefix (rules reexport) r:) (r:rest tail)) r:n)
        (rules declarations) (rules empty)
        (rename (rules conditions) (l conditions))
        (rules hidden)
        (prefix (rules own-list) own:))
(check log => log)
(check (log) => '(1 2 3 4 5))
(check (list a c d) => '(a b a))
(check (let ((x 1) (y 2)) (n:swap! x y) (list x y)) => '(2 1))
(check (let ((cond list) (else #f)) (n:if* #f 1 2)) => 2)
;; 5.6.1 include-ci: "as if it began with the #!fold-case directive"
(check f1 => '(abc "Abc" #\A))
(check p:m => 12)
(check (list (r:car '(1 2)) (tail '(1 2))) => '(1 (2)))
(check from-declarations => 'declared)
(check conditions => '(two library not or and))
(define count 'mine) (define (increase! n) 'mine)
(check (begin (count-up!) (count-up! 5)) => 6)
(check (list count (counted) (increase! 1)) => '(mine 6 mine))
(check (list (own:list 1 2) (own:own) (list 1 2)) => '((own (1 2)) (own (1)) (1 2)))
;; "Regardless of the number of times that a library is loaded, each program or library that imports bindings from a library must do so from a
;; single loading of that library, regardless of the number of import declarations in which it appears."
(import (prefix (rules order) again:) (prefix (rules hidden) again:))
(check (begin (again:note! 'more) (log)) => '(1 2 3 4 5 more))
(check (begin (again:count-up!) (counted)) => 7)
;; 5.2 the same name with the same binding, twice
(import (only (scheme base) car) (only (rules reexport) car))
(check (car '(1)) => 1)
;; 5.6.2 the example with (scheme base) `define' renamed; syntax can be renamed as anything else
(import (rename (only (scheme base) if lambda define) (if wenn) (lambda fn) (define def)))
(def (f x) (wenn x 'yes 'no))
(check (map (fn (x) (f x)) '(#t #f)) => '(yes no))

;; 5.1 a <begin> at top level is a sequence of its forms, with definitions; it may be empty
(begin)
(begin (define b1 1) (begin (define b2 (+ b1 1))) (define-syntax b3 (syntax-rules () ((_) (+ b1 b2)))))
(check (list b1 b2 (b3)) => '(1 2 3))

;; What is wrong. In 5.2 and 5.6 "it is an error" to do these; we say so.
(define-syntax refused (syntax-rules () ((_ form ...) (begin (check-error (eval 'form (environment '(only (scheme base) import)))) ...))))
(check-error (environment '(no such library)))
(check-error (environment '(only (scheme base) no-such-name)))
(check-error (environment '(except (scheme base) no-such-name)))
(check-error (environment '(rename (scheme base) (no-such-name x))))
(check-error (environment '(rename (scheme base) car)))
(check-error (environment 5))
;; A library cannot use what it does not import
(check-error (let ((e (environment '(only (scheme base) quote)))) (eval 'car e)))
(check-error (let ((e (environment '(only (scheme base) quote)))) (eval '(if 1 2 3) e)))
(check (eval ''x (environment '(only (scheme base) quote))) => 'x)

;; 6.12 with 5.2: `environment' takes import sets, all kinds
(check (eval '(b:kar (cons 1 2)) (environment '(prefix (rename (only (scheme base) car) (car kar)) b:) '(only (scheme base) cons))) => 1)

;; Appendix A: every library, all of its names and no others. A name of syntax cannot be evaluated: then `only' finds it.
(define-syntax exports
  (syntax-rules () ((_ library name ...) (begin (check (begin (environment '(only library name)) 'there) => 'there) ...))))
(exports (scheme base)
  * + - / < <= = > >= ... => _ abs and append apply assoc assq assv begin binary-port? boolean=? boolean? bytevector bytevector-append bytevector-copy
  bytevector-copy! bytevector-length bytevector-u8-ref bytevector-u8-set! bytevector? caar cadr call-with-current-continuation call-with-port
  call-with-values call/cc car case cdar cddr cdr ceiling char->integer char-ready? char<=? char<? char=? char>=? char>? char? close-input-port
  close-output-port close-port complex? cond cond-expand cons current-error-port current-input-port current-output-port define define-record-type
  define-syntax define-values denominator do dynamic-wind else eof-object eof-object? eq? equal? eqv? error error-object-irritants error-object-message
  error-object? even? exact exact-integer-sqrt exact-integer? exact? expt features file-error? floor floor-quotient floor-remainder floor/
  flush-output-port for-each gcd get-output-bytevector get-output-string guard if include include-ci inexact inexact? input-port-open? input-port?
  integer->char integer? lambda lcm length let let* let*-values let-syntax let-values letrec letrec* letrec-syntax list list->string list->vector
  list-copy list-ref list-set! list-tail list? make-bytevector make-list make-parameter make-string make-vector map max member memq memv min modulo
  negative? newline not null? number->string number? numerator odd? open-input-bytevector open-input-string open-output-bytevector open-output-string or
  output-port-open? output-port? pair? parameterize peek-char peek-u8 port? positive? procedure? quasiquote quote quotient raise raise-continuable rational?
  rationalize read-bytevector read-bytevector! read-char read-error? read-line read-string read-u8 real? remainder reverse round set! set-car! set-cdr!
  square string string->list string->number string->symbol string->utf8 string->vector string-append string-copy string-copy! string-fill! string-for-each
  string-length string-map string-ref string-set! string<=? string<? string=? string>=? string>? string? substring symbol->string symbol=? symbol?
  syntax-error syntax-rules textual-port? truncate truncate-quotient truncate-remainder truncate/ u8-ready? unless unquote unquote-splicing utf8->string
  values vector vector->list vector->string vector-append vector-copy vector-copy! vector-fill! vector-for-each vector-length vector-map vector-ref
  vector-set! vector? when with-exception-handler write-bytevector write-char write-string write-u8 zero?)
(exports (scheme case-lambda) case-lambda)
(exports (scheme char)
  char-alphabetic? char-ci<=? char-ci<? char-ci=? char-ci>=? char-ci>? char-downcase char-foldcase char-lower-case? char-numeric? char-upcase
  char-upper-case? char-whitespace? digit-value string-ci<=? string-ci<? string-ci=? string-ci>=? string-ci>? string-downcase string-foldcase string-upcase)
(exports (scheme complex) angle imag-part magnitude make-polar make-rectangular real-part)
(exports (scheme cxr)
  caaaar caaadr caaar caadar caaddr caadr cadaar cadadr cadar caddar cadddr caddr cdaaar cdaadr cdaar cdadar cdaddr cdadr cddaar cddadr cddar cdddar cddddr cdddr)
(exports (scheme eval) environment eval)
(exports (scheme file)
  call-with-input-file call-with-output-file delete-file file-exists? open-binary-input-file open-binary-output-file open-input-file open-output-file
  with-input-from-file with-output-to-file)
(exports (scheme inexact) acos asin atan cos exp finite? infinite? log nan? sin sqrt tan)
(exports (scheme lazy) delay delay-force force make-promise promise?)
(exports (scheme load) load)
(exports (scheme process-context) command-line emergency-exit exit get-environment-variable get-environment-variables)
(exports (scheme read) read)
(exports (scheme repl) interaction-environment)
(exports (scheme time) current-jiffy current-second jiffies-per-second)
(exports (scheme write) display write write-shared write-simple)
(exports (scheme r5rs) exact->inexact inexact->exact null-environment scheme-report-environment force delay load eval interaction-environment rationalize)
;; Not in the report's list: these come with other libraries only
(check-error (environment '(only (scheme base) caddr)))
(check-error (environment '(only (scheme base) write)))
(check-error (environment '(only (scheme base) exit)))
(check-error (environment '(only (scheme r5rs) exact)))
(check-error (environment '(only (scheme r5rs) transcript-on)))
(finish)
