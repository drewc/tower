;; What the libraries export: the standard ones of R7RS, and ours.
;;
;; A name stands for a derived form of src/r7rs-syntax.scm or src/r7rs.scm if
;; there is one, for the global of the core if it is in `r7rs-core-names`, and
;; else for the global `r7:name`, from lib/r7rs/.

(define r7rs-libraries
  '(((scheme base)
     * + - / < <= = > >= ... => _ abs and append apply assoc assq assv begin binary-port? boolean=? boolean? bytevector
     bytevector-append bytevector-copy bytevector-copy! bytevector-length bytevector-u8-ref bytevector-u8-set!
     bytevector? caar cadr call-with-current-continuation call-with-port call-with-values call/cc car case cdar cddr
     cdr ceiling char->integer char-ready? char<=? char<? char=? char>=? char>? char? close-input-port
     close-output-port close-port complex? cond cond-expand cons current-error-port current-input-port
     current-output-port define define-record-type define-syntax define-values denominator do dynamic-wind else
     eof-object eof-object? eq? equal? eqv? error error-object-irritants error-object-message error-object? even?
     exact exact-integer-sqrt exact-integer? exact? expt features file-error? floor floor-quotient floor-remainder
     floor/ flush-output-port for-each gcd get-output-bytevector get-output-string guard if include include-ci
     inexact inexact? input-port-open? input-port? integer->char integer? lambda lcm length let let* let*-values
     let-syntax let-values letrec letrec* letrec-syntax list list->string list->vector list-copy list-ref list-set!
     list-tail list? make-bytevector make-list make-parameter make-string make-vector map max member memq memv min
     modulo negative? newline not null? number->string number? numerator odd? open-input-bytevector
     open-input-string open-output-bytevector open-output-string or output-port-open? output-port? pair?
     parameterize peek-char peek-u8 port? positive? procedure? quasiquote quote quotient raise raise-continuable rational?
     rationalize read-bytevector read-bytevector! read-char read-error? read-line read-string read-u8 real?
     remainder reverse round set! set-car! set-cdr! square string string->list string->number string->symbol
     string->utf8 string->vector string-append string-copy string-copy! string-fill! string-for-each string-length
     string-map string-ref string-set! string<=? string<? string=? string>=? string>? string? substring
     symbol->string symbol=? symbol? syntax-error syntax-rules textual-port? truncate truncate-quotient
     truncate-remainder truncate/ u8-ready? unless unquote unquote-splicing utf8->string values vector vector->list
     vector->string vector-append vector-copy vector-copy! vector-fill! vector-for-each vector-length vector-map
     vector-ref vector-set! vector? when with-exception-handler write-bytevector write-char write-string write-u8
     zero?)
    ((scheme case-lambda) case-lambda)
    ((scheme char)
     char-alphabetic? char-ci<=? char-ci<? char-ci=? char-ci>=? char-ci>? char-downcase char-foldcase
     char-lower-case? char-numeric? char-upcase char-upper-case? char-whitespace? digit-value string-ci<=?
     string-ci<? string-ci=? string-ci>=? string-ci>? string-downcase string-foldcase string-upcase)
    ((scheme complex) angle imag-part magnitude make-polar make-rectangular real-part)
    ((scheme cxr)
     caaar caadr cadar caddr cdaar cdadr cddar cdddr caaaar caaadr caadar caaddr cadaar cadadr caddar cadddr cdaaar
     cdaadr cdadar cdaddr cddaar cddadr cdddar cddddr)
    ((scheme eval) environment eval)
    ((scheme file)
     call-with-input-file call-with-output-file delete-file file-exists? open-binary-input-file
     open-binary-output-file open-input-file open-output-file with-input-from-file with-output-to-file)
    ((scheme inexact) acos asin atan cos exp finite? infinite? log nan? sin sqrt tan)
    ((scheme lazy) delay delay-force force make-promise promise?)
    ((scheme load) load)
    ((scheme process-context) command-line emergency-exit exit get-environment-variable get-environment-variables)
    ((scheme r5rs)
     * + - / < <= = > >= ... => _ abs acos and angle append apply asin assoc assq assv atan begin boolean? caaaar caaadr
     caaar caadar caaddr caadr caar cadaar cadadr cadar caddar cadddr caddr cadr call-with-current-continuation
     call-with-input-file call-with-output-file call-with-values car case cdaaar cdaadr cdaar cdadar cdaddr cdadr
     cdar cddaar cddadr cddar cdddar cddddr cdddr cddr cdr ceiling char->integer char-alphabetic? char-ci<=?
     char-ci<? char-ci=? char-ci>=? char-ci>? char-downcase char-lower-case? char-numeric? char-ready? char-upcase
     char-upper-case? char-whitespace? char<=? char<? char=? char>=? char>? char? close-input-port
     close-output-port complex? cond cons cos current-input-port current-output-port define define-syntax delay
     denominator display do dynamic-wind else eof-object? eq? equal? eqv? eval even? exact->inexact exact? exp expt
     floor for-each force gcd if imag-part inexact->exact inexact? input-port? integer->char integer? interaction-environment
     lambda lcm length let let* let-syntax letrec letrec-syntax list list->string list->vector list-ref list-tail
     list? load log magnitude make-polar make-rectangular make-string make-vector map max member memq memv min modulo negative? newline not
     null-environment null? number->string number? numerator odd? open-input-file open-output-file or output-port?
     pair? peek-char positive? procedure? quasiquote quote quotient rational? rationalize read read-char real-part real?
     remainder reverse round scheme-report-environment set! set-car! set-cdr! sin sqrt string string->list
     string->number string->symbol string-append string-ci<=? string-ci<? string-ci=? string-ci>=? string-ci>?
     string-copy string-fill! string-length string-ref string-set! string<=? string<? string=? string>=? string>?
     string? substring symbol->string symbol? syntax-rules tan truncate unquote unquote-splicing values vector
     vector->list vector-fill! vector-length vector-ref vector-set! vector? with-input-from-file
     with-output-to-file write write-char zero?)
    ((scheme read) read)
    ((scheme repl) interaction-environment)
    ((scheme time) current-jiffy current-second jiffies-per-second)
    ((scheme write) display write write-shared write-simple)))

;; These have to be imported: a program without any import gets the standard ones only.
(define tower-libraries
  '(((tower threads)
     channel-close! channel-for-each channel-receive! channel-send! channel? current-thread future mutex-lock!
     mutex-owner mutex-unlock! mutex? new-channel new-mutex new-waiting-room notify-all! notify-one! parallel parallel-map
     select sleep spawn thread-interrupt! thread-join thread-name thread-raise! thread-receive thread-send thread-terminate!
     thread-yield thread? touch wait-for-input wait-for-output wait-in!
     with-mutex)
    ((tower syntax)                     ; src/phases.scm
     begin-for-syntax bound-identifier=? datum->syntax define-for-syntax define-macro free-identifier=? generate-temporaries
     gensym identifier? local-expand make-variable-transformer quasisyntax syntax syntax->datum syntax->list
     syntax-case syntax-local-value syntax-source syntax-violation unsyntax unsyntax-splicing with-syntax)
    ((tower declare) assume declare fixnum? flonum? the unchecked)    ; src/declare.scm
    ((tower time) time)
    ((tower schedules) check-schedules) ; lib/r7rs/schedules.scm
    ((tower core))                      ; all names of the core, but only by name: `import-set' in r7rs.scm
    ((tower specialize) as-known as-named as-unknown specialize specialized))) ; see r7rs-specialize.scm
;; The REPL and programs without imports have the standard libraries and these; with --r7rs, only the standard ones. Not there: (tower core), whose strings are bytes;
;; (tower specialize), which does nothing yet; (tower schedules), only for `tower explore'.
(define extensions '((tower declare) (tower host) (tower syntax) (tower threads) (tower time)))
(define (usual-libraries) (append (if pure-r7rs? '() extensions) (map car r7rs-libraries)))
(define (built-in-libraries) (append r7rs-libraries tower-libraries))

(define r7rs-core-names
  '(append boolean? car cdr
    char->integer char? cons eof-object eof-object? eq? for-each integer->char length list list->vector list-copy
    list? map memq not null? pair? procedure? reverse set-car! set-cdr! symbol? vector
    vector-length vector-ref vector-set! vector?
    fixnum? flonum?                     ; of (tower declare)
    ;; of (tower threads)
    channel-close! channel-for-each channel? current-thread mutex-owner mutex-unlock!
    mutex? new-channel new-mutex new-waiting-room notify-all! notify-one! thread-interrupt! thread-name
    thread-raise! thread-send thread-terminate! thread-yield thread? wait-for-input wait-for-output
    specialize))

;; Procedures with a faster version for exactly two arguments. (Arithmetic is in r7rs.scm.)
(define r7rs-binary-versions
  '((r7:char=? . %char=?) (r7:char<? . %char<?) (r7:string=? . %text=?) (r7:apply . apply)))

;; Globals that expansions refer to, besides the standard ones: `eval` must be
;; able to find them.
(define r7rs-internal-names '(%call-with-mutex %delay-force %downward %eager %exit-to %guarded %length %parameterize %parameterize-one %record %select %timed %trap))
