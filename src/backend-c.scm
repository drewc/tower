;; The C back end: IR -> C, written with the macros of runtime/c/vm.h.
;;
;; A procedure becomes several C functions ("segments") linked by tail calls:
;; one for its entry, one for each place a call returns to, and one for each
;; loop or join point that has to be reached from another segment. Inside a
;; segment, loops and joins are plain C labels.

;; ---- Output --------------------------------------------------------------------------

(define c-out #f)                        ; the code being generated goes to this port

(define (emit . parts)
  (for-each (lambda (p)
              (cond ((string? p) (write-string p c-out))
                    ((fixnum? p) (write-string (number->string p) c-out))
                    ((symbol? p) (write-string (symbol->string p) c-out))
                    (else (error "emit" p))))
            parts))

(define (commas l) (string-join l ", "))

;; ---- Names ----------------------------------------------------------------------------

;; Turn a symbol into (part of) a C identifier, readable but unambiguous enough;
;; the callers make it unique.
(define (c-name symbol)
  (let ((s (symbol->string symbol)))
    (let loop ((i 0) (parts '()))
      (if (= i (string-length s))
          (let ((name (string-append* (reverse parts))))
            (if (and (> (string-length name) 0) (char-numeric? (string-ref name 0))) (string-append "_" name) name))
          (let ((c (string-ref s i)))
            (loop (+ i 1)
                  (cons (cond ((or (char-alphabetic? c) (char-numeric? c)) (substring s i (+ i 1)))
                              ((assv c '((#\- . "_") (#\_ . "_") (#\? . "P") (#\! . "X") (#\/ . "_") (#\> . "gt")
                                         (#\< . "lt") (#\= . "eq") (#\+ . "plus") (#\* . "star")
                                         (#\% . "") (#\: . "_") (#\. . "_")))
                               => cdr)
                              (else "_"))
                        parts)))))))

;; The name of a procedure must be the same wherever it is compiled, as others jump to it: so it depends on
;; the symbol alone, and is never the same for two symbols. Like c-name otherwise: list->vector is
;; list_GTvector, %make-port is _make_port, and r7:cadr is r7__cadr.
(define (procedure-c-name symbol)
  (let* ((s (symbol->string symbol)) (n (string-length s)))
    (define (small? i) (let ((c (byte-ref s i))) (or (<= 97 c 122) (<= 48 c 57))))      ; a to z, 0 to 9
    (define (joins? i)                   ; the - at i: one, after a letter; but x_checked is taken, see named-check
      (and (> i 0) (small? (- i 1)) (not (string=? (substring s i n) "-checked"))))
    (string-append*
     (map (lambda (i)
            (let ((c (string-ref s i)))
              (cond ((small? i) (string c))
                    ((and (char=? c #\-) (joins? i)) "_")
                    ((and (char=? c #\%) (= i 0)) "_")
                    ((assv c '((#\: . "__") (#\? . "P") (#\! . "X") (#\> . "GT") (#\< . "LT") (#\= . "EQ") (#\+ . "PLUS") (#\- . "MINUS")
                               (#\* . "STAR") (#\/ . "OVER") (#\. . "DOT") (#\% . "PERCENT")))
                     => cdr)
                    (else (string-append "U" (hex (char->integer c) 2))))))
          (iota n)))))

(define used-names (make-table))         ; C identifier -> #t
(define (unique-name base)
  (let loop ((n 1))
    (let ((name (if (= n 1) base (string-append base "_" (number->string n)))))
      (if (table-ref used-names name #f) (loop (+ n 1))
          (begin (table-set! used-names name #t) name)))))

(define procedure-names (make-table))    ; label -> named
(define linked-names (make-table))       ; the same for all of the library's: see library-procedures
;; Each part of the C file declares the names it mentions, and no others: so what GCC sees of it changes
;; only if it does. This is what we know of one:
(define-record named
  c                                      ; the identifier
  declaration                            ; C, or #f for a segment
  function                               ; if it is an inline function: (needs . C)
  foreign?                               ; a segment of the library
  user                                   ; the number of the last part, or inline function, that needed it
  uses)                                  ; how many parts need the inline function
(define (new-named c declaration) (make-named c declaration #f #f 0 0))
(define (named-in table x make)          ; make: x -> named, if there is nothing yet
  (or (table-ref table x #f) (let ((e (make x))) (table-set! table x e) e)))

;; (need! e) is the identifier; the part or inline function that we write needs it. (with-needs f) returns
;; ((named ...) . value of f).
(define (need! e)
  (when (not (= (named-user e) user))
    (set-named-user! e user)
    (set! needs (cons e needs)))
  (named-c e))
(define needs '())                       ; the last one first; may be there twice
(define user 0)
(define users 0)                         ; how many there have been
(define (new-user!) (set! users (+ users 1)) (set! user users))
(define (with-needs f)
  (let ((outer-needs needs) (outer user))
    (new-user!) (set! needs '())
    (let* ((value (f)) (result (cons (reverse needs) value)))
      (set! needs outer-needs) (set! user outer)
      result)))

(define (named-procedure label)
  (named-in procedure-names label
    (lambda (label)
      (if (assq label runtime-procedures)
          (make-named (string-append "rt_" (c-name label)) #f #f #t 0 0)
          (or (table-ref linked-names label #f) (new-named (unique-name (string-append "f_" (procedure-c-name label))) #f))))))
(define (closure-words label)            ; of a closure without free variables
  (let ((clause (usual-clause label)))
    (if clause (list (list 'code (caddr clause)) clauses-word (list 'other-code label)) (list (list 'code label)))))
(define (closure-entry label)            ; what a closure points to
  (need! (closure-code label)))
(define (closure-code label) (if (or (taken-by label) (table-ref clause-entries label #f)) (named-procedure label) (named-check label)))
(define (named-check label)              ; the entry that checks the number of arguments
  (named-in check-names label
    (lambda (label)
      (let ((e (named-procedure label)))
        (make-named (string-append (named-c e) "_checked") #f #f (named-foreign? e) 0 0)))))
(define check-names (make-table))
(define (procedure-name label) (need! (named-procedure label)))
(define (named-low-procedure name)
  (named-in low-procedure-names name (lambda (name) (new-named (unique-name (string-append "p_" (c-name name))) #f))))
(define (low-procedure-c name) (need! (named-low-procedure name)))
(define low-procedure-names (make-table))

;; Variables and labels: x_1, x_2... anew in each procedure, so that its C depends on nothing else.
;; All other names that end in _ and a number belong to procedures and symbols; but those start with
;; one of `global-prefixes', and no variable does.
(define local-names (make-table))        ; id -> C identifier; and x -> how many there are
(define (forget-local-names!) (set! local-names (make-table)) (set! temporary-counter 0))
(define global-prefixes '("f_" "d_" "l_" "p_" "c_" "h_" "k_" "s_" "v_" "w_" "rt_"))
(define (local-name name id)
  (or (table-ref local-names id #f)
      (let* ((s (c-name name)) (x (if (any (lambda (p) (string-prefix? p s)) global-prefixes) (string-append "v_" s) s))
             (n (+ (table-ref local-names x 0) 1)) (c (string-append x "_" (number->string n))))
        (table-set! local-names x n)
        (table-set! local-names id c)
        c)))
(define (var-c v) (set-var-mentioned?! v #t) (local-name (var-name v) (var-id v)))
(define (label-c l) (local-name (label-name l) (label-id l)))

;; ---- Constants -------------------------------------------------------------------------

(define c-image #f)
(define (info-constant! d) (image-constant! c-image (image-info c-image) d))
;; symbol -> named: s_x, the place written as SYM(x)
(define symbol-names (make-table))
(define (symbol-place s)
  (named-in symbol-names s (lambda (s) (image-symbol! c-image s) (new-place (string-append "s_" (c-name s))))))
(define (symbol-c macro s)
  (let ((place (need! (symbol-place s))))
    (string-append (if (own-symbol? s) "" "SHARED_") macro "(" (substring place 2 (string-length place)) ")")))
;; Only the part with the data says where that is, see place-c.
(define (new-place name)
  (let ((c (unique-name name))) (new-named c (string-append "PLACE(" c ");\n"))))
;; A module finds its symbols when it is loaded; but those of a main program that are not in the library are always its own.
(define (own-symbol? s) (or (not for-module?) (and library-symbols (not (of-the-library? s)))))

(define (constant-c d)
  (cond ((fixnum? d)
         (let ((n (string-append (number->string d) (if (< -1000000000 d 1000000000) "" "LL"))))
           (if low-level? n (string-append "FIX(" n ")"))))
        ((eq? d #t) "TRUE")
        ((eq? d #f) "FALSE")
        ((null? d) "NIL")
        ((char? d) (string-append "MAKE_CHAR(" (number->string (char->integer d)) ")"))
        ((symbol? d) (symbol-c "SYM" d))
        ((string? d) (place-c (shared-constant d) (string-place-name d)))
        (else (place-c (shared-constant d)))))
;; A string is there once, whoever uses it. So its name comes from what it says, not from the first procedure that uses it: that would be
;; another one in another program. "expected a pair" is k_expected_a_p_ and a hash.
(define (string-place-name s)
  (string-append "k_" (c-name (string->symbol (substring s 0 (min 12 (string-length s))))) "_" (hex (bitwise-and (content-hash s) #xFFFFFFFF) 8)))
;; Optimizations copy constants around: all copies must stay the same object.
(define (shared-constant d)
  (cond ((assq d constant-words) => cdr)
        (else (let ((w (image-constant! c-image (image-data c-image) d)))
                (if (or (pair? d) (vector? d)) (set! constant-words (cons (cons d w) constant-words)))
                w))))
(define constant-words '())              ; ((pair or vector . word of the image) ...)

(define (hex n digits)
  (let loop ((n n) (k digits) (acc '()))
    (if (= k 0) (string-append* acc)
        (loop (shift-right n 4) (- k 1)
              (cons (let ((d (bitwise-and n 15))) (substring "0123456789ABCDEF" d (+ d 1))) acc)))))

;; A word of the image as a C expression, in code. Each place in the static data that code refers to
;; has a name, given in the part with the data: a new constant moves all that follow. It is called
;; after the first procedure that uses it. (Never two names for one place: GCC would think that they differ.)
(define (place-c w . name)
  (if (eq? (car w) 'pointer)
      (let ((place (named-in (array-places (cadddr w)) (cadr w)
                     (lambda (index)
                       (new-place (if (pair? name) (car name)
                                      (string-append "k" (substring this-procedure 1 (string-length this-procedure)) "_" (number->string (next-place)))))))))
        (string-append (if (= (caddr w) 1) "PAIR_IN(" "OBJECT_IN(") (need! place) ")"))
      (word-c w)))
(define for-module? #f)
(define place-count 0)                   ; in this procedure
(define (next-place) (set! place-count (+ place-count 1)) place-count)

;; ... and in the data.
(define (word-c w)
  (match w
    (('pointer index tag array)
     (if (and (eq? (array-name array) 'symbols) (not for-module?))
         (symbol-c "SYM" (table-ref (array-places array) index #f))
         (string-append (cadr (assq (array-name array)
                                    (if (= tag 1) '((data "PAIR(") (info "INFO_PAIR("))
                                        '((data "OBJECT_AT(") (symbols "SYMBOL_AT(") (names "NAME_AT(") (info "INFO_AT(")))))
                        (number->string (array-piece array)) ", " (number->string index) ")")))
    (('code label) (string-append "ENTRY(" (closure-entry label) ")"))
    (('other-code label) (string-append "ENTRY(" (procedure-name label) ")"))
    (('raw 0 5) "FALSE")
    (('raw 0 21) "TRUE")
    (('raw 0 37) "NIL")
    (('raw 0 53) "VOID")
    (('raw 0 69) "EOFVAL")
    (('raw 0 85) "UNBOUND")
    (('raw 0 117) "CLAUSES")
    (('raw high low)
     (string-append "0x" (if (= high 0) "" (hex high 8)) (hex low 8) "u"))))

;; ... and in the data of a whole program, which is in assembler: gcc needs 5 s to read the 250,000 words of our compiler as C expressions, and
;; under 1 s like this. So nothing in it needs a declaration. TAG_OBJECT is 2.
(define (word-asm w)
  (match w
    (('pointer index tag array)
     (if (eq? (array-name array) 'symbols)
         (string-append (named-c (symbol-place (table-ref (array-places array) index #f))) "+2")
         (string-append (array-c array) "+" (number->string (+ (* 8 index) tag)))))
    (('code label) (code-asm (closure-code label)))
    (('other-code label) (code-asm (named-procedure label)))
    (('raw high low) (if (= high 0) (number->string low) (string-append "0x" (hex high 8) (hex low 8))))))
(define (code-asm e) (let ((name (named-c e))) (if (and generational? (string=? name "f__main")) "f__main_generational" name)))     ; as in vm.h
(define (assembler-data?) (not (or for-module? (divided?))))
(define (data-word w) (if (assembler-data?) (word-asm w) (word-c w)))
;; A C compiler needs half the memory for the data of a large program if it is written without casts, as bytes of the arrays (3.3 to 1.6 GB
;; for Gerbil's). Where the data is not in assembler, we do that for programs for Gambit; what others get is as it was. See STATIC_CELLS in vm.h.
(define static-cells? #f)
(define (cells?) (and static-cells? (not (assembler-data?))))
(define (data-word-c w)                  ; as an initializer of a `cell'
  (if (eq? (car w) 'pointer)
      (string-append (cadr (assq (array-name (cadddr w))
                                 (if (= (caddr w) 1) '((data "D_PAIR(") (info "D_IPAIR("))
                                     '((data "D_OBJECT(") (symbols "D_SYMBOL(") (names "D_NAME(") (info "D_INFO(")))))
                     (number->string (array-piece (cadddr w))) ", " (number->string (cadr w)) ")")
      (let ((c (word-c w)))
        (if (member c '("FALSE" "TRUE" "NIL" "VOID" "EOFVAL" "UNBOUND" "CLAUSES")) (string-append "D_" c) (string-append "{" c "}")))))
(define (static-word w) (if (cells?) (data-word-c w) (data-word w)))    ; of an array, or of a row

(define (double-c d)
  (let ((high (flonum-high d)))
    (if (= (bitwise-and (shift-right high 20) 2047) 2047)      ; infinity or NaN
        (string-append "bits_to_double(0x" (hex high 8) (hex (flonum-low d) 8) "u)")
        (let ((s (number->string d)))
          (string-append (if (char=? (string-ref s 0) #\.) "0" "") s)))))

;; ---- Atoms ---------------------------------------------------------------------------------

(define flonum-vars '())                 ; variables of this procedure held as C doubles
(define (flonum-var? v) (and (var-info v) #t))

;; An atom as a C expression of type word...
(define (atom-c a)
  (cond ((pack? a) "self")               ; stands for captured variables: live.scm
        ((and (record? a) (expression-of a)) => low-operand-c)
        ((record? a) (cond ((not (flonum-var? a)) (var-c a))
                           (current-stop (string-append "UNBOXED(" (var-c a) ", " (stop-c) ")"))
                           (else (string-append "FLO(" (var-c a) ")"))))
        ((eq? (car a) 'proc) (place-c (image-closure! c-image (cadr a))))
        (else (constant-c (cadr a)))))

;; ... or double, for one known to hold a flonum. (For another constant, the code
;; is never reached: the check before it has failed.)
(define (atom-double-c a)
  (cond ((and (record? a) (expression-of a)) => low-operand-c)
        ((record? a) (if (flonum-var? a) (var-c a) (string-append "flonum_value(" (var-c a) ")")))
        (else (double-c (if (flonum? (cadr a)) (cadr a) 0.0)))))

(define (type-c v) (cond ((flonum-var? v) "double") ((and low-level? (member (var-type v) '(wide (cell wide)))) "wide") (else "word")))
(define (declare-c v) (if (memq v already-declared) (var-c v) (string-append (type-c v) " " (var-c v))))
(define already-declared '())                    ; variables that the segment has declared at its start, for all of its code: see `emit-copies'
(define (as-variable v a) (without-parentheses (if (flonum-var? v) (atom-double-c a) (atom-c a))))

;; ---- Operations --------------------------------------------------------------------------------

(define this-info #f)                    ; the description of this procedure: a word of the image
(define this-description '())            ; its elements, as static data; one of them may be the whole source
(define info-by-line '())                ; ((line . the description with this line, a word of the image) ...)
(define blamed '())                      ; who, if what we write now fails: see src/settle.scm

(define (trap-c op a b)
  (if current-stop (stop-c)              ; and do it again: see direct-c.scm
      (string-append "TRAP(" (blamed-c) ", " op ", " a ", " b ")")))
(define (blamed-c)
  (cond ((null? blamed) (place-c this-info))
        ((not blamed) "FALSE")
        ((eq? (car blamed) 'value) (atom-c (cadr blamed)))
        (else (place-c (origin-data blamed #f)))))

;; Descriptions of places in procedures that have been inlined, #(info outer): lib/debug.scm makes
;; several frames of it. origin: see `placed' in lower.scm.
(define inlined-used '())                ; all `inlinee's that have static data in this image
(define (forget-inlined!) (for-each (lambda (i) (set-inlinee-info! i #f)) inlined-used) (set! inlined-used '()))
(define (inlined-data i line)
  (define (data more) (image-object! (image-info c-image) 2 (append (map info-constant! (inlinee-description i)) more)))
  (cond (line (data (list (info-constant! line))))
        (else (if (not (inlinee-info i)) (begin (set-inlinee-info! i (data '())) (set! inlined-used (cons i inlined-used))))
              (inlinee-info i))))
(define (origin-data origin line)
  (define (data) (image-object! (image-info c-image) 2 (let ((inner (inlined-data (spot-inlinee (car origin)) line))) (list inner (origin-data (cdr origin) (spot-line (car origin)))))))
  (cond ((null? origin) (if line (info-with line) this-info))
        (line (data))
        (else (if (not (spot-info (car origin))) (set-spot-info! (car origin) (data)))
              (spot-info (car origin)))))

;; Fixed templates: $1 $2 $3 are the operands as words, #1 #2 as doubles.
;;
;; First the tests that are no operations of their own; what they mean, and which operation makes which, is in checks.scm.
(define op-templates                     ; operation or test -> (result template)
  (let ((t (make-table)))
    (for-each (lambda (e) (table-set! t (car e) (cdr e)))
      '((%fixnums? t "BOTH_FIXNUMS($1, $2)") (%divisor? t "$1 != 0") (%quotient-fits? t "!QUOTIENT_OVERFLOWS($1, $2)")
        (%quotient-overflows? t "QUOTIENT_OVERFLOWS($1, $2)") (%shift-count? t "SHIFT_OK($1)")
        (%fits-fixnum? t "FITS_FIXNUM(#1)") (%half? t "HALF_OK($1)") (%code-point? t "$1 <= FIX(CHAR_MAX_CODE)")
        (%index-of? t "INDEX_OK($2, $1)") (%index-in? t "(word)$1 < HEADER_COUNT_FIX(HEADER_OF($2))") (%byte? t "BYTE_OK($1)") (%small? t "$1 <= FIX(255)")
        (%bound? t "SYMBOL_VALUE($1) != UNBOUND")
        ;; Those of the program. result: w word, d double, t test, n nothing. What makes a test before it does the work of another one, checks.scm,
        ;; needs no line.
        (%car w "CAR($1)") (%cdr w "CDR($1)")
        (%set-car! n "STORE(CAR($1), $2)") (%set-cdr! n "STORE(CDR($1), $2)")
        (eq? t "$1 == $2") (pair? t "IS_PAIR($1)") (null? t "$1 == NIL") (%open? t "CDR($1) == vm.open_end")
        (fixnum? t "IS_FIXNUM($1)") (flonum? t "IS_FLONUM($1)") (char? t "IS_CHAR($1)") (%special? t "IS_SPECIAL($1)")
        (%special w "MAKE_SPECIAL(UNFIX($1))") (%special-number w "FIX(SPECIAL_NUMBER($1))")
        (symbol? t "IS_SYMBOL($1)") (string? t "IS_STRING($1)") (vector? t "IS_VECTOR($1)")
        (procedure? t "IS_CLOSURE($1)") (record? t "IS_RECORD($1)")
        (%fxquotient w "FIX_QUOTIENT($1, $2)") (%fxremainder w "FIX_REMAINDER($1, $2)")
        (%fxand w "$1 & $2")
        (%fxor w "$1 | $2")
        (%fxxor w "$1 ^ $2")
        (%shift-left w "SHIFT_LEFT($1, $2)") (%shift-right w "SHIFT_RIGHT($1, $2)")
        (%wrap+ w "$1 + $2") (%wrap- w "$1 - $2") (%wrap* w "(word)UNFIX($1) * $2")
        (%fx= t "$1 == $2") (%fx< t "(sword)$1 < (sword)$2") (%fx> t "(sword)$1 > (sword)$2")
        (%fx<= t "(sword)$1 <= (sword)$2") (%fx>= t "(sword)$1 >= (sword)$2")
        (bignum? t "IS_BIGNUM($1)") (ratio? t "IS_RATIO($1)")
        (%numerator w "OBJECT_FIELD($1, 1)") (%denominator w "OBJECT_FIELD($1, 2)")
        (%digit-count w "FIX(COUNT_OF($1))") (%negative-bignum? t "KIND_OF($1) == KIND_NEGATIVE")
        (%digit-ref w "ELEMENT_AT($1, $2)") (%digit-set! n "ELEMENT_AT($1, $2) = $3")
        (%index? t "IS_FIXNUM($1) && (word)$1 < (word)$2")
        (%sum-fits? t "BOTH_FIXNUMS($1, $2) && !FIX_ADD_OVERFLOWS($1, $2, &(word){0})")
        (%difference-fits? t "BOTH_FIXNUMS($1, $2) && !FIX_SUB_OVERFLOWS($1, $2, &(word){0})")
        (%product-fits? t "BOTH_FIXNUMS($1, $2) && !FIX_MUL_OVERFLOWS($1, $2, &(word){0})")
        (%fx-sum-fits? t "!FIX_ADD_OVERFLOWS($1, $2, &(word){0})")
        (%fx-difference-fits? t "!FIX_SUB_OVERFLOWS($1, $2, &(word){0})")
        (%fx-product-fits? t "!FIX_MUL_OVERFLOWS($1, $2, &(word){0})")
        (%fl+ d "#1 + #2") (%fl- d "#1 - #2") (%fl* d "#1 * #2") (%fl/ d "#1 / #2") (%fl*alone d "ROUNDED(#1 * #2)")
        (%fl= t "#1 == #2") (%fl< t "#1 < #2") (%fl> t "#1 > #2")
        (%fl<= t "#1 <= #2") (%fl>= t "#1 >= #2") (%root? t "#1 == #1") ; is (flsqrt #2) a number?
        (fixnum->flonum d "(double)UNFIX($1)")
        (flonum->fixnum w "FIX((sword)#1)")
        (%flonum d "#1") (%promised-flonum d "#1") (%any-order d "#1") (%fixnum->flonum d "(double)UNFIX($1)") (%flsqrt d "__builtin_sqrt(#1)") (%flfloor d "__builtin_floor(#1)")
        (%need-flonum d "#1")
        (%flcomplex? t "IS_COMPLEX($1)") (%flreal d "complex_part($1, 1)") (%flimag d "complex_part($1, 2)")
        (%flquotient-real d "quotient_real(#1, #2, #3, #4)") (%flquotient-imag d "quotient_imag(#1, #2, #3, #4)")
        (%flmagnitude d "complex_magnitude(#1, #2)")
        (flonum-high w "FLONUM_HIGH(#1)") (flonum-low w "FLONUM_LOW(#1)")
        (make-flonum d "MAKE_DOUBLE($1, $2)")
        (char->integer w "FIX(CHAR_CODE($1))")
        (%char->integer w "FIX(CHAR_CODE($1))") (%integer->char w "MAKE_CHAR(UNFIX($1))")
        (integer->char w "MAKE_CHAR(UNFIX($1))")
        (%string-length w "FIX(STRING_LENGTH($1))")
        (%byte-ref w "FIX(BYTE_AT($1, $2))")
        (%byte-set! n "BYTE_AT($1, $2) = (unsigned char)UNFIX($3)")
        (vector-length w "FIX(COUNT_OF($1))") (%vector-length w "FIX(COUNT_OF($1))")
        (%vector-index? t "IS_VECTOR($1) && INDEX_OK($1, $2)")
        (%bytes-index? t "IS_STRING($1) && IS_FIXNUM($2) && UNFIX($2) >= 0 && (word)UNFIX($2) < STRING_LENGTH($1)")
        (vector-ref w "ELEMENT_AT($1, $2)")
        (%vector-ref w "ELEMENT_AT($1, $2)")
        (%vector-set! n "STORE(ELEMENT_AT($1, $2), $3)")
        (%byte w "FIX(BYTE_AT($1, $2))") (%set-byte! n "BYTE_AT($1, $2) = (unsigned char)UNFIX($3)") (%element w "ELEMENT_AT($1, $2)") (%set-element! n "STORE(ELEMENT_AT($1, $2), $3)")
        (f64vector? t "IS_DOUBLES($1)")
        (%f64vector-length w "FIX(COUNT_OF($1))")
        (%f64vector-ref d "DOUBLE_ELEMENT($1, $2)") (%f64-element d "DOUBLE_ELEMENT($1, $2)")
        (f64vector-set! n "SET_DOUBLE_ELEMENT($1, $2, #3)")
        (%f64vector-set! n "SET_DOUBLE_ELEMENT($1, $2, #3)")
        (%set-f64-element! n "SET_DOUBLE_ELEMENT($1, $2, #3)")
        (symbol-value w "SYMBOL_VALUE($1)")
        (set-symbol-value! n "STORE(SYMBOL_VALUE($1), $2)")
        (%set-variable! n "STORE(SYMBOL_VALUE($1), $2)")                  ; the same, but for names that the compiler knows: only %define-texts! does it
        (symbol-bound? t "SYMBOL_VALUE($1) != UNBOUND")
        (symbol-name w "SYMBOL_NAME($1)") (symbol-hash w "SYMBOL_HASH($1)")
        (%record? t "IS_RECORD($1) && RECORD_TYPE($1) == $2")
        (void w "VOID") (eof-object w "EOFVAL")
        (%thread w "vm.thread") (%set-thread! n "__atomic_store_n(&vm.thread, $1, __ATOMIC_RELAXED)")
        (%record-ref-flonum d "RECORD_DOUBLE($1, UNFIX($2))")
        (%record-set-flonum! n "SET_RECORD_DOUBLE($1, UNFIX($2), #3)")
        (%record-cas! t "RECORD_CAS($1, UNFIX($2), $3, $4)") (%record-word-cas! t "RECORD_CAS($1, UNFIX($2), $3, $4)")
        (%uninterrupted n "(void)0") (%hold! n "HOLD()") (%let-go! n "LET_GO(HELD)") (%in-order! n "IN_ORDER()")
        (%dynamic w "vm.dynamic") (%set-dynamic! n "vm.dynamic = $1") (%dynamic-binding w "DYNAMIC_BINDING($1)")
        (%note-caller! n "NOTE_CALLER($1)")
        (cell-ref w "CELL_VALUE($1)") (cell-set! n "STORE(CELL_VALUE($1), $2)")
        (self w "self")
        (%stopped? t "$1 == STOPPED")
        ;; Words, in low-level procedures
        (%word+ w "$1 + $2") (%word- w "$1 - $2") (%word* w "$1 * $2")
        (%word-quotient w "WORD_QUOTIENT($1, $2)") (%word-remainder w "WORD_REMAINDER($1, $2)")
        (%word-and w "$1 & $2") (%word-or w "$1 | $2") (%word-xor w "$1 ^ $2")
        (%word-shift-left w "(word)$1 << $2") (%word-shift-right w "WORD_SHIFT_RIGHT($1, $2)")
        (unsigned-shift-right w "(word)$1 >> $2") (unsigned< t "(word)$1 < (word)$2")
        (%word= t "$1 == $2") (%word< t "(sword)$1 < (sword)$2") (%word> t "(sword)$1 > (sword)$2")
        (%word<= t "(sword)$1 <= (sword)$2") (%word>= t "(sword)$1 >= (sword)$2")
        (word->double d "(double)(sword)$1") (double->word w "(word)(sword)#1")
        (value->word w "$1") (word->value w "$1")
        (count-leading-zeros w "(word)__builtin_clzl($1)") (count-trailing-zeros w "(word)__builtin_ctzl($1)")
        (wide* w "(wide)(word)$1 * (word)$2") (word->wide w "(wide)(word)$1") ; (word), as -1 is an int in C
        (%wide+ w "$1 + $2") (%wide- w "$1 - $2") (%wide+word w "$1 + (word)$2") (%wide-word w "$1 - (word)$2")
        (%wide-shift-left w "$1 << $2") (%wide-shift-right w "$1 >> $2") (%wide< t "$1 < $2") (low-word w "(word)$1") (high-word w "(word)($1 >> 64)")
        (%wide-quotient w "(word)($1 / (word)$2)")
        (load w "WORD_AT($1)") (store! n "WORD_AT($1) = $2") (store-value! n "WORD_AT($1) = $2")
        (load-byte w "BYTE_AT_ADDRESS($1)") (store-byte! n "BYTE_AT_ADDRESS($1) = $2")
        (load-double d "DOUBLE_AT($1)") (store-double! n "DOUBLE_AT($1) = #2")
        (load-float d "(double)FLOAT_AT($1)") (store-float! n "FLOAT_AT($1) = (float)#2")
        (copy-bytes! n "memmove((void *)$1, (void *)$2, $3)")))
    (share-lines! t)
    t))
(define (memv-char? c) (or (char=? c #\$) (char=? c #\#)))

(define (fill template args)
  (let ((n (string-length template)))
    (let loop ((i 0) (start 0) (parts '()))
      (cond ((= i n) (string-append* (reverse (cons (substring template start n) parts))))
            ((and (memv-char? (string-ref template i)) (< (+ i 1) n) (char-numeric? (string-ref template (+ i 1))))
             (let* ((a (list-ref args (- (byte-ref template (+ i 1)) 49)))
                    (text (if (char=? (string-ref template i) #\$) (atom-c a) (atom-double-c a))))
               (loop (+ i 2) (+ i 2)
                     (cons (if (alone? template i (+ i 2)) (without-parentheses text) text)
                           (cons (substring template start i) parts)))))
            (else (loop (+ i 1) start parts))))))

;; For the generational collector (docs/GENERATIONS.md), generated code marks the place where it stores a pointer: STORE in vm.h. If we
;; know that the value, the last argument, is none, or that it is one, there is another macro for it. bin/tower sets TOWER_GC for all processes of a compilation.
(define generational? #f)
(define (choose-collector!)
  (set! tell-calls? (and (environment-variable "TOWER_CALLS") #t))
  (set! stop-often? (and (environment-variable "TOWER_STOPS") #t))
  (set! generational? (equal? (environment-variable "TOWER_GC") "generational"))
  (if generational? (table-set! op-templates 'store-value! '(n "STORE_VALUE_AT($1, $2)"))))
(define (store-template template args)
  (if (not (and generational? (string-prefix? "STORE(" template))) template
      (let* ((v (last args)) (n (string-length template)) (place (substring template 6 (- n 3))) (value (substring template (- n 2) n)))
        (cond ((or (no-pointer? v) (memq (car args) always-new)) (string-append "STORE_UNMARKED(" place "$" value))
              ((and (record? v) (flonum-var? v)) (string-append "STORE_DOUBLE(" place "#" value))
              ((and (record? v) (memq (type-of v) '(pair string vector))) (string-append "STORE_POINTER(" place "$" value))
              (else template)))))
;; No collection happens while a C function of ours is running: a test that fails leaves it, and it begins again. So the pair at the end of a list that a loop
;; builds from its front (src/forwards.scm) is new, if each turn makes the next one: except the pair that comes from outside, the first time and after
;; each such test. That one gets its mark before the loop, and the stores in the loop need none.
(define always-new '())
(define (new-in-each-turn l params body)
  (define pairs '())                     ; the variables that stand for a pair made in this turn
  (define changed '())                   ; those whose cdr is changed
  (define turns '())                     ; the arguments for the next one
  (define (walk! t)                      ; not what follows a call: that is another C function, which comes back from outside
    (case (car t)
      ((let) (if (and (pair? (caddr t)) (eq? (car (caddr t)) 'cons)) (set! pairs (cons (cadr t) pairs)))
             (walk! (cadddr t)))
      ((do) (let ((s (cadr t))) (if (and (pair? s) (memq (car s) '(set-cdr! %set-cdr!))) (set! changed (cons (cadr s) changed))))
            (walk! (caddr t)))
      ((if) (walk! (caddr t)) (walk! (cadddr t)))
      ((join) (walk! (cadddr t)) (walk! (list-ref t 4)))
      ((loop) (walk! (list-ref t 4)))
      ((goto) (if (eq? (cadr t) l) (set! turns (cons (cddr t) turns))))))
  (if generational? (walk! body))
  (map cdr (filter (lambda (e) (and (memq (cdr e) changed) (every (lambda (arguments) (memq (list-ref arguments (car e)) pairs)) turns)))
                   (map cons (iota (length params)) params))))
(define (emit-marks new) (for-each (lambda (p) (emit "    WRITTEN(CDR(" (atom-c p) "));\n")) new))

;; The type is that of the definition of the variable: at the end of improve.scm, nothing is left of what only tests have told.
(define (no-pointer? a)                  ; into the heap
  (cond ((pack? a) #f)
        ((record? a) (or (memq (type-of a) '(fix bool char null)) (and current-stop (flonum-var? a))))         ; see UNBOXED
        ((eq? (car a) 'proc) #t)         ; static data
        (else (not (symbol? (cadr a))))))

;; Is what goes to positions i to j of the template a whole argument, or all that is assigned?
(define (alone? template i j)
  (and (or (= i 0) (char=? (string-ref template (- i 1)) #\()
           (and (> i 1) (memv (string-ref template (- i 2)) '(#\, #\=)) #t))
       (or (= j (string-length template)) (and (memv (string-ref template j) '(#\) #\,)) #t))))
(define (without-parentheses text)       ; around all of it
  (define end (- (string-length text) 1))
  (define (closing i depth)              ; where the parenthesis at the start is closed
    (case (string-ref text i)
      ((#\() (closing (+ i 1) (+ depth 1)))
      ((#\)) (if (= depth 1) i (closing (+ i 1) (- depth 1))))
      (else (closing (+ i 1) depth))))
  (if (and (char=? (string-ref text 0) #\() (= (closing 0 0) end)) (substring text 1 end) text))

;; What src/settle.scm has put before an operation that can fail; direct functions and leaves, which stop instead, write it with the operation.
(define (emit-check tests blame a b)
  (emit "    if (UNLIKELY(!(" (tests-c tests) "))) " (trap-c (blame-c blame) (atom-c a) (if b (atom-c b) "FALSE")) ";\n"))
(define (tests-c tests) (string-join (map test-c tests) " && "))
(define (test-c test) (if (and (eq? (car test) '%stopped?) (flonum-var? (cadr test))) (string-append "DOUBLE_STOPPED(" (var-c (cadr test)) ")") (usual-test-c test)))
(define (usual-test-c test) (fill (cadr (table-ref op-templates (car test) #f)) (cdr test)))
(define (blame-c blame)                  ; the operation as the program knows it
  (if (symbol? blame) (constant-c blame)
      (string-append (test-c (car blame)) " ? " (constant-c (cadr blame)) " : " (constant-c (caddr blame)))))
(define (emit-check-of s) (match (check-of s) ((_ tests blame a b) (emit-check tests blame a b)) (_ #f)))

(define arithmetic-ops '((+ . "ADD") (- . "SUB") (* . "MUL") (%negate . "MUL") (/ . "DIV")))
(define fixnum-ops '((%fx+ + . "FIX_ADD_OVERFLOWS") (%fx- - . "FIX_SUB_OVERFLOWS") (%fx* * . "FIX_MUL_OVERFLOWS")
                     (%fxnegate %negate . "FIX_MUL_OVERFLOWS")))
(define comparison-ops '((= . "==") (< . "<") (> . ">") (<= . "<=") (>= . ">=")))

;; kind: the name of a failed arithmetic operation, in C, or #f: that of op.
(define (failed-arithmetic-c kind op a b)
  (if (eq? op '%negate)                  ; the program only knows (- b)
      (trap-c (or kind (constant-c '-)) (atom-c b) "FALSE")
      (trap-c (or kind (constant-c op)) (atom-c a) (atom-c b))))
(define (arithmetic-trap op a b)
  (failed-arithmetic-c (if (eq? op '/)
                           (blame-c (blame-for 'quotient-of-numbers (list a b)))
                           (string-append "BLAME(" (constant-c (if (eq? op '%negate) '- op)) ", "
                                          (constant-c 'overflow) ", " (atom-c a) ", " (atom-c b) ")"))
                       op a b))

;; An operand of arithmetic on doubles, as a C expression. If its type is not
;; known, emit a conversion first.
(define (operand-double-c op a b other)
  (cond ((double-atom? other) (atom-double-c other))
        (else
         (let ((d (string-append "d" (number->string (next-temporary)))))
           (emit "    double " d "; TO_DOUBLE(" d ", " (atom-c other) ", "
                 (failed-arithmetic-c #f op a b) ");\n")
           d))))
(define (double-operation-c s operator)
  (let* ((a (cadr s)) (b (caddr s)) (p (operand-double-c (car s) a b a)))
    (string-append p " " operator " " (operand-double-c (car s) a b b))))

;; Emit code for x = s; x may be #f. emit-op: with its tests; in segments, they are there already.
(define (emit-op x s) (emit-check-of s) (emit-tested x s))
(define (emit-tested x s)
  (define (target) (if x (string-append (declare-c x) " = ") "    (void)"))
  (define (result kind text)             ; store an expression of the given kind in x
    (if x
        (emit "    " (declare-c x) " = "
              (cond ((and (eq? kind 'd) current-stop (not (flonum-var? x))) (string-append "UNBOXED(" text ", " (stop-c) ")"))
                    ((eq? kind 'd) (if (flonum-var? x) text (string-append "FLO(" text ")")))
                    ((eq? kind 't) (string-append "BOOL(" text ")"))
                    ((flonum-var? x) (string-append "flonum_value(" text ")"))
                    (else text))
              ";\n")))
  (define (object kind words)            ; words: C expressions
    (let ((n (length words)) (name (if x (var-c x) "ignored")))
      (emit "    word " name "; " "OBJECT(" name ", " kind ", " n ");")
      (let loop ((i 0) (l words))
        (if (pair? l) (begin (emit " INIT(" name ", " i ", " (car l) ");") (loop (+ i 1) (cdr l)))))
      (emit "\n")))
  (cond
   ((atom? s) (result 'w (if (and x (flonum-var? x)) (atom-c s) (atom-c s))))
   ((and low-level? (memq (car s) '(cell cell-ref cell-set!)))           ; a cell is a C variable
    (if (eq? (car s) 'cell-set!)
        (emit "    " (var-c (cadr s)) " = " (as-variable (cadr s) (caddr s)) ";\n")
        (emit "    " (declare-c x) " = " (as-variable x (cadr s)) ";\n")))
   (else
    (let ((op (car s)) (args (cdr s)))
      (cond
       ((find-low-procedure op) =>
        (lambda (p)
          (if x (result (if (eq? (low-procedure-result p) 'double) 'd 'w) (low-call-c p args))
              (emit "    " (low-call-c p args) ";\n"))))
       ((find-host-function op) =>
        (lambda (f)
          (let ((value (emit-host-call f args)))
            (if x (result (car value) (cdr value)) (emit "    (void)(" (cdr value) ");\n")))))
       ((table-ref op-templates op #f) =>
        (lambda (e)
          (if (memq op '(symbol-value set-symbol-value! symbol-bound?)) (keep! (and (not (record? (car args))) (cadr (car args)))))
          (if (eq? (car e) 'n)
              (emit "    " (fill (store-template (cadr e) args) args) ";\n")
              (let ((c (fill (cadr e) args)))
                (if (and (not x) (memq op '(%record-cas! %record-word-cas!)))      ; a test that also stores: nobody asks if it did
                    (emit "    (void)" c ";\n")
                    (result (car e) c))))))
       ((assq op arithmetic-ops) =>
        (lambda (e)
          (if (any double-atom? args)
              (result 'd (double-operation-c s (if (eq? op '%negate) "*" (symbol->string op))))
              (let ((r (if x (var-c x) (string-append "r" (number->string (next-temporary))))) (double? (and x (flonum-var? x))))
                (emit (if double? "    double " "    word ") r "; " (if current-stop "DIRECT_" "") (cdr e) (if double? "_DOUBLE(" "(") r ", "
                      (atom-c (car args)) ", " (atom-c (cadr args)) ", "
                      (arithmetic-trap op (car args) (cadr args)) ");\n")
                (if (not x) (emit "    (void)" r ";\n"))))))
       ((assq op fixnum-ops) =>
        (lambda (e)
          (let ((r (if x (var-c x) (string-append "r" (number->string (next-temporary))))))
            (emit "    word " r "; FIX_OP(" r ", " (atom-c (car args)) ", " (atom-c (cadr args)) ", " (cddr e) ", "
                  (failed-arithmetic-c (constant-c 'overflow) (cadr e) (car args) (cadr args)) ");\n"))))
       ((assq op comparison-ops) (result 't (emit-comparison s)))
       ((leaf-op? s)
        (let ((double? (and x (flonum-var? x))))
          (result (if double? 'd 'w) (leaf-call-c (car args) (cdr args) double? (if (eq? op '%leaf!) "LEAF_FLONUM" "LEAF_WORD")))))
       (else
        (case op
          ((cons) (let ((r (if x (var-c x) (string-append "r" (number->string (next-temporary))))))
                    (emit "    word " r "; " "CONS(" r ", " (atom-c (car args)) ", " (atom-c (cadr args)) ");\n")))
          ((%open-pair) (let ((r (if x (var-c x) (string-append "r" (number->string (next-temporary))))))
                          (emit "    word " r "; " "CONS(" r ", " (atom-c (car args)) ", vm.open_end);\n")))
          ((vector) (object "KIND_VECTOR" (map atom-c args)))
          ((%record) (object "KIND_RECORD" (map atom-c args)))
          ((%record-with-flonums)        ; the doubles are an object inside of the record
           (let* ((n (cadar args)) (words (- (length args) n 1)))
             (object "KIND_RECORD"
                     (append (map atom-c (list-head (cdr args) words))
                             (list (string-append "HEADER(KIND_FLONUM, " (number->string n) ")"))
                             (map (lambda (a) (string-append "double_to_bits(" (atom-double-c a) ")"))
                                  (list-tail (cdr args) words))))))
          ((%flcomplex) (object "KIND_COMPLEX" (map (lambda (a) (string-append "double_to_bits(" (atom-double-c a) ")")) args)))
          ((cell) (object "KIND_CELL" (map atom-c args)))
          ((%ratio) (object "KIND_RATIO" (map atom-c args)))
          ((closure)
           (let ((clause (usual-clause (car args))) (n (taken-by (car args))))
             (if clause (set! with-clauses (cons x with-clauses)))
             (object (if n (string-append "CLOSURE_TAKING(" (number->string n) ")") "KIND_CLOSURE")
                     (append (if clause (list (string-append "ENTRY(" (procedure-name (caddr clause)) ")") "CLAUSES") '())
                             (list (string-append "ENTRY(" (closure-entry (car args)) ")"))
                             (map atom-c (cdr args))))))
          ((closure-set!)
           (emit "    CLOSURE_VAR(" (atom-c (car args)) ", " (+ (cadr args) (if (memq (car args) with-clauses) 2 0)) ") = " (atom-c (caddr args)) ";\n"))
          ((free) (result 'w (string-append "CLOSURE_VAR(self, " (number->string (+ (car args) (if clause? 2 0))) ")")))
          ((%record-ref %record-word) (result 'w (record-field args)))
          ((%record-set! %set-record-word!) (emit "    " (fill (store-template "STORE(RECORD_REF($1, UNFIX($2)), $3)" args) args) ";\n"))
          ((%global) (result 'w (global-c (car args))))
          ((global)
           (let ((g (global-c (car args))))
             (emit "    if (UNLIKELY(" g " == UNBOUND)) " (trap-c (constant-c 'unbound) (constant-c (car args)) "FALSE") ";\n")
             (result 'w g)))
          ((set-global!)
           (emit (if generational? "    STORE_ROOT(" "    STORE(") (global-c (car args)) ", " (atom-c (cadr args)) ");\n"))
          (else (error "C back end: unknown operation" op)))))))))

(define (record-field args)
  (string-append "RECORD_REF(" (atom-c (car args)) ", UNFIX(" (atom-c (cadr args)) "))"))

(define temporary-counter 0)
(define (next-temporary) (set! temporary-counter (+ temporary-counter 1)) temporary-counter)

;; Generic comparisons need a statement first. Returns the condition.
(define (emit-comparison s)
  (if (any double-atom? (cdr s))
      (double-operation-c s (cdr (assq (car s) comparison-ops)))
      (emit-word-comparison s)))
(define (emit-word-comparison s)
  (let ((c (string-append "c" (number->string (next-temporary)))) (a (cadr s)) (b (caddr s)))
    (emit "    int " c "; " (if current-stop "DIRECT_" "") "COMPARE(" c ", " (atom-c a) ", " (cdr (assq (car s) comparison-ops)) ", " (atom-c b) ", "
          (trap-c (constant-c (car s)) (atom-c a) (atom-c b)) ");\n")
    c))

;; Emit what must come before testing s, and return the C condition.
(define (condition-c s) (emit-check-of s) (tested-condition-c s))
(define (tested-condition-c s)
  (cond ((atom? s) (string-append (atom-c s) " != FALSE"))
        ((assq (car s) comparison-ops) (emit-comparison s))
        (else
         (if (eq? (car s) 'symbol-bound?) (keep! (and (not (record? (cadr s))) (cadr (cadr s)))))
         (test-c s))))

;; ---- What the linker keeps -----------------------------------------------------------------------------

;; The library is divided into pieces, and the linker drops those that nobody refers to: docs/RUNTIME.md. That code
;; mentions a symbol does not keep the procedure or constant that is its value from the start; the C must say so, with
;; KEEP(its code, or the label of the constant), where the variable is used. If the name is computed, that is every variable, so `everything`.
(define (global-c s) (keep! s) (symbol-c "GLOBAL" s))
(define (keep! name)                     ; or #f: we do not know which one
  (let ((code (cond ((not name) "everything")
                    ((or (assq name runtime-procedures) (table-has? linked-names name)) (value-label name))
                    (else #f))))
    ;; Not for a module's own variable; and in the library only for a procedure or constant.
    (if (and code (not (and name (eq? for-module? (table-has? (image-statics c-image) name)))))
        (need! (named-in keep-names code (lambda (code) (new-named (string-append "KEEP(" code ")") "")))))))
(define keep-names (make-table))         ; code -> named, with nothing to declare
(define (kept? e) (equal? (named-declaration e) ""))
;; What stands for the first value of a variable: the code of a procedure of the library. That of a procedure of the
;; runtime is not in a piece, and a constant has none: each has a piece that contains only this label, and the binding.
(define (value-label name)
  (if (assq name runtime-procedures) (string-append "v_" (c-name name))
      (named-c (table-ref linked-names name #f))))
(define (label-only? name) (or (assq name runtime-procedures) (pair? (table-ref (image-statics c-image) name #f))))
;; The first value of a variable: a procedure or constant of this piece. In a module, its symbol has it from the start.
(define (bind-variable! name)
  (let ((value (table-ref (image-statics c-image) name #f)))
    (if value
        (let ((symbol (image-symbol! c-image name)))
          (if (not for-module?)
              (let ((word (match value (('quote d) (shared-constant d)) (_ (image-closure! c-image value)))))
                (set! bindings (cons (list symbol word) bindings))))))))
(define bindings '())                    ; ((symbol value) ...), words
(define (divided?) (and library-symbols (not for-module?)))

;; ---- Procedures and jumps ---------------------------------------------------------------------------

(define this-procedure "")               ; C name
(define inline-labels '())               ; ((label . used?) ...): C labels in the current function

(define debug-entries '())               ; rows of the code table: (named info saved)
(define (info-with line)
  (if (not (assv line info-by-line))
      (set! info-by-line (cons (cons line (image-object! (image-info c-image) 2 (append this-description (list (info-constant! line)))))
                               info-by-line)))
  (cdr (assv line info-by-line)))
(define (add-debug-entry! name vars line origin)
  (define info (static-word (origin-data origin line)))
  (set! debug-entries (cons (list (new-named name #f) info (static-word (info-constant! (names-of-frame vars)))) debug-entries)))
(define (fetch-captured! pack) (if pack (for-each (lambda (e) (emit-op (car e) (cdr e))) (pack-vars pack))))

(define (new-segment suffix) (new-named (unique-name (string-append this-procedure "_" suffix)) #f))
(define (new-segment-name suffix) (need! (new-segment suffix)))      ; a procedure is never divided: it needs a declaration only here

(define (enter-with vars)                ; variables arrive in argument registers
  (let loop ((l vars) (i 1))
    (cond
     ((null? l) #f)
     ((pack? (car l)) (fetch-captured! (car l)))         ; the last one
     (else
        (let ((source (if (<= i register-args) (string-append "a" (number->string i)) (string-append "MORE(" (number->string i) ")"))))
          (emit "    " (declare-c (car l)) " = "
                (if (flonum-var? (car l)) (string-append "flonum_value(" source ")") source) ";\n")
          (loop (cdr l) (+ i 1)))))))

(define register-args 3)                 ; REGISTER_ARGS in vm.h

(define (emit-jump f self args)          ; args: C expressions
  (emit-more args)
  (emit "    ")
  (emit-jump-only f self args))
(define (emit-more args)                 ; those that are not passed in registers
  (let ((n (length args)))
    (if (> n max-passed) (error "procedure too large: too many variables live at once in" this-procedure))
    (let loop ((l (if (> n register-args) (list-tail args register-args) '())) (i (+ register-args 1)))
      (if (pair? l) (begin (emit "    MORE(" i ") = " (car l) ";\n") (loop (cdr l) (+ i 1)))))))
(define (emit-jump-only f self args)
  (let ((n (length args)))
    (emit "JUMP" (min n register-args) "(" f ", " self)
    (for-each (lambda (a) (emit ", " a)) (if (> n register-args) (list-head args register-args) args))
    (emit ");\n")))

;; Load what the segment uses. Its C has been written: so we know.
(define (emit-loads place frame)
  (let loop ((l frame) (i 1))
    (when (pair? l)
      (cond ((hole? (car l)) #f)
            ((pack? (car l)) (emit "    self = " place "(" i ");\n")
             (for-each (lambda (e) (if (var-mentioned? (car e)) (emit-op (car e) (cdr e)))) (pack-vars (car l))))
            ((var-mentioned? (car l))
             (emit "    " (declare-c (car l)) " = " (if (flonum-var? (car l)) "flonum_value(" "(") place "(" i "));\n")))
      (loop (cdr l) (+ i 1)))))

;; Labels of C are known in all of the function: if a loop or join is written a second time in a segment, its label gets another name, meanwhile.
(define labels-here '())                 ; ((label . its first name) ...)
(define (own-label! l)
  (let ((name (label-c l)) (n (length (filter (lambda (e) (eq? (car e) l)) labels-here))))
    (set! labels-here (cons (cons l name) labels-here))
    (if (> n 0) (table-set! local-names (label-id l) (string-append (cdr (assq l (reverse labels-here))) "_again" (number->string n))))
    name))
(define (with-own-label l f)
  (let ((name (own-label! l))) (f) (table-set! local-names (label-id l) name)))
(define (forget-labels!)                 ; at the end of a segment
  (for-each (lambda (e) (table-set! local-names (label-id (car e)) (cdr e))) labels-here)      ; the first one comes last
  (set! labels-here '()))

;; If the test fails, the variables are saved in a frame (rt_retry in control.c):
;; name them, for debuggers. Only the first segment of a closure reads `self'.
(define closure? #f)                     ; has this procedure captured variables?
(define known-entry #f)                  ; it can be at several places, but the debugger needs to know it once
(define (emit-entry-poll name vars space)
  (if (not (eq? name known-entry)) (add-debug-entry! name vars #f '()))
  (set! known-entry name)
  (emit "    " (if (= space 0) "POLL(" "POLL_MORE(") name ", " (length vars) (if closure? " | WITH_SELF" ""))
  (if (> space 0) (emit ", " space))
  (emit ");\n"))
;; If the test fails, rt_retry puts the parameters on top of what is pushed: so they are one frame, until it starts again.
(define (emit-label-poll name params pushed line space popped)
  (add-debug-entry! name (append params pushed) line '())
  (emit "    " (if count-tests? "LABEL_POLL(" "POLL_POPPED(") name ", " (length params) ", " space ", " popped ");\n"))

(define (iota1 n) (map (lambda (i) (+ i 1)) (iota n)))

;; ---- Quiet code ------------------------------------------------------------------------------------

;; Its tests look for space only (vm.h): see `quiet-body?' in cut.scm. We write it as other code and then rename the tests.
(define quiet? #f)                       ; is what we are writing such code?
(define quiet-tests '(("NO_INTERRUPT" . "NO_COLLECT") ("SPACE_FOR" . "QUIET_SPACE_FOR") ("POLL" . "QUIET_POLL") ("POLL_MORE" . "QUIET_POLL_MORE")
                      ("POLL_POPPED" . "QUIET_POLL_POPPED") ("POLL_RETURN" . "QUIET_POLL_RETURN") ("POLL_RETURN_POPPED" . "QUIET_POLL_RETURN_POPPED")
                      ("POLL_INTERRUPT_RETURN" . "QUIET_POLL_INTERRUPT_RETURN")))
(define (with-quiet-tests c)             ; c, whose names of tests are replaced
  (define n (string-length c))
  (define (name-char? c) (or (char-alphabetic? c) (char-numeric? c) (char=? c #\_)))
  (define (end i) (if (and (< i n) (name-char? (string-ref c i))) (end (+ i 1)) i))
  (let loop ((i 0) (from 0) (done '()))
    (cond ((= i n) (string-append* (reverse (cons (substring c from n) done))))
          ((name-char? (string-ref c i))
           (let* ((to (end i)) (new (assoc (substring c i to) quiet-tests)))
             (if new (loop to to (cons (cdr new) (cons (substring c from i) done))) (loop to from done))))
          (else (loop (+ i 1) from done)))))
(define (emit-quietly quiet thunk)       ; thunk writes code that is quiet, or not
  (if (and quiet (not quiet?))
      (begin (set! quiet? #t)
             (let ((c (emitted thunk))) (set! quiet? #f) (emit (with-quiet-tests c))))
      (thunk)))

;; ---- A segment as C ---------------------------------------------------------------------------------

;; What must be where, and what is tested, src/cut.scm has decided. Here a segment becomes a C function: a goto is one of C, and what follows a join is there
;; once, behind a label. What the segment uses of its frame is loaded, and that we know only when the C of its body is there.
(define (segment-c s)                    ; its name, which it gets when it is mentioned first
  (or (segment-name s)
      (let ((name (new-segment-name (if (eq? (segment-kind s) 'return) (string-append "r" (number->string (segment-number s))) (label-c (segment-label s))))))
        (set-segment-name! s name)
        name)))
(define (return-c s line origin)         ; that of a segment that a call returns to
  (or (segment-name s)
      (let ((name (segment-c s))) (add-debug-entry! name (segment-frame s) line origin) name)))

(define written-segment #f)
(define frame-again? #f)                 ; does the segment push again the frame that it has popped?
(define home-labels '())                 ; C labels of the loops for which it is the home, the last one first
(define (test-with-homes test)           ; the C of a test, which ends with ");\n"
  (if (null? home-labels) test
      (string-append (substring test 0 (- (string-length test) 3))
                     (string-append* (map (lambda (name k) (string-append ", RESUMED_AT(" (number->string k) ", " name "_resumed)")) (reverse home-labels) (iota1 (length home-labels))))
                     ");\n")))

(define (emit-segment s)
  (define name (segment-c s))
  (define kind (segment-kind s))
  (define params (segment-params s))
  (define frame (segment-frame s))
  (define test (segment-test s))         ; #f, or (what words)
  (define tested? (and test (eq? (car test) 'space)))
  (define place (if (eq? kind 'return) "SAVED" "PUSHED"))
  (define popped (+ (length frame) (if (eq? kind 'return) 1 0)))
  (define (emit-test n)                  ; is there space for n words, and has nobody interrupted?
    (case kind
      ((entry) (emit-entry-poll name params n))
      ((return) (emit "    POLL_RETURN_POPPED(" n ", " popped ");\n"))
      (else (emit-label-poll name params frame (and (eq? kind 'loop) (label-line (segment-label s))) n popped))))
  (define (emit-interrupt-test)
    (if (and (eq? kind 'return) (null? home-labels)) (emit "    POLL_INTERRUPT_RETURN(" popped ");\n") (emit-test 0)))
  (define (forget! x) (set-var-mentioned?! x #f))
  (define (emit-body)
    (match (segment-body s)
      (('loop l params #f body poll home rounds fast) (emit-loop l params body poll home rounds fast))      ; its own
      (t (emit-tail t))))
  (set! written-segment s) (set! rare? (segment-rare? s))
  (set! frame-again? #f) (set! home-labels '()) (set! always-new '())
  (set! inline-labels (map (lambda (c) (cons (tail-copy-label c) 'copy)) (segment-copies s)))
  (emit-quietly (segment-quiet s)
   (lambda ()
  (emit "\nSEGMENT(" name ") {\n")
  (case kind
    ((resumed)
     (emit-label-poll name params frame (label-line (segment-label s)) (cadr test) 0)
     (emit "    RESUME(" (segment-c (segment-code s)) ", " (segment-number s) ");\n"))
    (else
     (if (not (eq? kind 'return)) (enter-with params)
         (if (car params) (emit "    " (declare-c (car params)) " = " (if (flonum-var? (car params)) "FLONUM_OR_ZERO(a1)" "a1") ";\n")))
     (if (eq? kind 'loop) (own-label! (segment-label s)))
     (let ((test (emitted (lambda ()
                            (cond (tested? (emit-test (cadr test)))
                                  (test (emit "    UNTESTED_RETURN(" (cadr test) ");\n")))))))
       (for-each (lambda (x) (cond ((pack? x) (for-each (lambda (e) (forget! (car e))) (pack-vars x))) ((var? x) (forget! x)))) frame)
       (let ((code (emitted (lambda () (emit-with-copies (append params frame) (segment-copies s) emit-body)))))
         (when (not (eq? kind 'entry))
           (emit-loads place frame)
           (if (and frame-again? (not (segment-kept s))) (emit "    word returned_to = sp[0];\n"))
           (cond ((eq? kind 'return) (emit "    POP_FRAME(" (length frame) ");\n"))
                 ((pair? frame) (emit "    POP(" (length frame) ");\n"))))
         (cond (tested? (emit (test-with-homes test)))
               ((pair? home-labels) (emit (test-with-homes (emitted emit-interrupt-test))))
               (else (emit test) (if (segment-interrupts? s) (emit-interrupt-test))))
         (emit code)))))
  (emit "}\n")
  (forget-labels!))))

;; The segment's own code, then the copies that a goto reaches. vars: those that the segment has declared.
(define (emit-with-copies vars copies emit-own)
  (let* ((code (emitted emit-own))
         (texts (map (lambda (c)
                       (set! already-declared (append-map (lambda (l) (filter var? (label-info l))) (tail-copy-entered c)))
                       (emitted (lambda () (emit-copy c))))
                     copies)))
    (set! already-declared '())
    (for-each (lambda (c) (for-each (lambda (p) (if (not (memq p vars)) (emit "    " (declare-c p) ";\n"))) (tail-copy-params c))) (reverse copies))
    (emit (if (pair? copies) "    {\n" "") code (if (pair? copies) "    }\n" ""))
    (for-each emit texts)))
(define (emit-copy c) (emit-quietly (label-quiet? (tail-copy-label c)) (lambda () (emit-copy-of c))))
(define (emit-copy-of c)
  (let ((l (tail-copy-label c)) (params (tail-copy-params c)) (body (tail-copy-body c)))
    (emit "  " (label-c l) ":\n")
    (emit-poll (tail-copy-poll c))
    (if (car (cdr (assq l label-code))) (emit-rounds l (tail-copy-rounds c) (lambda () (emit-tail body)))
        (begin (emit "    {\n") (emit-tail body) (emit "    }\n")))))
(define (emit-poll poll)                 ; to let others run, or to get space, go on in another segment
  (when poll
    (emit "    if (!" (if (car poll) (string-append "SPACE_FOR(" (number->string (car poll)) ")") "NO_INTERRUPT") ") {\n")
    (emit-tail (cdr poll))
    (emit "    }\n")))
(define (emit-jump-to-segment s stores args)
  (define name (segment-c s))
  (define values (map store-c stores))
  (when (pair? stores)
    (emit (if (eq? (segment-kind s) 'join) "    PUSH(" "    RARE_PUSH(") (length stores) ");")
    (emit-saved "PUSHED" values)
    (emit "\n"))
  (emit-jump name (if (and self-variable (eq? s self-segment)) "self" "UNUSED") (map atom-c args)))
(define (store-c a) (and a (atom-c a)))  ; #f: it is there. Flonums may be boxed: before moving sp

;; ---- Tail expressions --------------------------------------------------------------------------------

(define (emit-tail t)
  (case (car t)
    ((let) (if (not (and low-level? (becomes-expression? t)))
               (begin (set! blamed (cddddr t)) (emit-tested (cadr t) (caddr t))))
           (emit-tail (cadddr t)))
    ((do)
     (match (cadr t)
       (('%check tests blame a b) (set! blamed (cdddr t)) (emit-check tests blame a b))
       (('%space n) (emit-entry-poll (segment-c written-segment) (segment-params written-segment) n))
       (('%self x) (emit "    self = " (var-c x) ";\n"))
       (s (set! blamed (cdddr t)) (emit-tested #f s)))
     (emit-tail (caddr t)))
    ((return) (if low-level? (emit-low-return (cadr t)) (emit "    RETURN(" (atom-c (cadr t)) ");\n")))
    ((if)
     (set! blamed (cddddr t))
     (let ((c (tested-condition-c (cadr t))))
       (emit-arm c (lambda () (emit-tail (caddr t))))
       (emit-tail (cadddr t))))
    ((tail) (set! blamed (cdddr t)) (emit-call (cadr t) (caddr t)))
    ((jump) (emit-jump-to-segment (cadr t) (caddr t) (cdddr t)))
    ((call)
     (match t
       ((_ x f args back frame who line . origin)
        (emit-frame back frame line origin)
        (if tell-calls? (emit "/*@ (call " (segment-c back) " " (if (callee t) (procedure-name (callee t)) "?") ") */\n"))
        (set! blamed who)
        (emit-call f args))))
    ((join)
     (match t
       ((_ j params after body)
        (know-label! j #f params after)
        (with-own-label j (lambda () (emit-join j params (lambda () (emit-tail body)) (lambda () (emit-tail after))))))))
    ((loop)
     (match t
       ((_ l params inits body poll home rounds fast)
        (know-label! l #t params body)
        (for-each (lambda (p a) (emit "    " (declare-c p) " = " (as-variable p a) ";\n")) params inits)
        (with-own-label l (lambda () (emit-loop l params body poll home rounds fast))))
       ((_ l params inits body)          ; in a low-level procedure
        (know-label! l #t params body)
        (for-each (lambda (p a) (emit "    " (declare-c p) " = " (as-variable p a) ";\n")) params inits)
        (with-own-label l (lambda () (emit-loop l params body #f #f 1 #f))))))
    ((goto)
     (let* ((l (cadr t)) (entry (assq l inline-labels)))
       (when (not (comes-next? l (cddr t)))
         (if (eq? (cdr entry) 'copy) (own-label! l))
         (set-cdr! entry #t)
         (assign-parallel (cadr (cdr (assq l label-code))) (cddr t))
         (emit "    goto " (round-label l) ";\n"))))))

;; All that emit-tail writes ends by going somewhere else. So nothing needs an `else', and few blocks need braces.
(define (emit-arm condition f)           ; if (condition) what f writes
  (let* ((code (before-more (lambda () (emitted f)))) (n (string-length code)))
    (if (let find ((i 0)) (and (< i n) (if (char=? (string-ref code i) #\newline) (= i (- n 1)) (find (+ i 1)))))      ; one line
        (emit "    if (" condition ") { " (string-trim (substring code 0 (- n 1))) " }\n")
        (emit "    if (" condition ") {\n" code "    }\n"))))

;; Who comes last in the text before a join need not jump there.
(define next-join #f)                    ; (label . #f) of the join that follows what we write now; then (label arguments): how it gets there
(define (comes-next? l args) (and next-join (eq? (car next-join) l) (begin (set-cdr! next-join (list args)) #t)))
(define (before-more f)                  ; what f writes is not the last before the join
  (let ((outer next-join))
    (set! next-join #f)
    (let ((result (f))) (set! next-join outer) result)))
;; The code before join j, then what follows it.
(define (emit-join j params emit-body emit-after)
  (let ((entry (cons j #f)) (here (cons j #f)) (outer next-join))
    (set! inline-labels (cons entry inline-labels))
    (set! next-join here)
    (let ((body (emitted emit-body)))
      (set! next-join outer)
      (set! inline-labels (delete-entry entry inline-labels))
      (if (cdr entry) (for-each (lambda (p) (emit "    " (declare-c p) ";\n")) (needed params)))
      (emit body)
      (cond ((not (cdr here)) #f)
            ((cdr entry) (assign-parallel params (cadr here)))
            (else (for-each (lambda (p a) (if (pair? (needed (list p))) (emit "    " (declare-c p) " = " (as-variable p a) ";\n")))
                            params (cadr here))))
      (if (cdr entry) (emit "  " (label-c j) ":;\n"))
      (if (or (cdr entry) (cdr here)) (emit-after)))))

;; Loop l, whose parameters have their first values. poll and the others: see cut.scm and settle.scm.
(define (emit-loop l params body poll home rounds plan)
  (emit-quietly (label-quiet? l) (lambda () (emit-loop-of l params body poll home rounds plan))))
(define (emit-loop-of l params body poll home rounds plan)
  (let* ((entry (cons l #f)) (entered (string-append (label-c l) "_entered")) (plain? (or low-level? count-tests?))
         (new (if plain? '() (new-in-each-turn l params body))) (before always-new))
    (set! inline-labels (cons entry inline-labels))
    (set! always-new (append new always-new))
    (let ((rounds (emitted (lambda () (emit-rounds l rounds (lambda () (emit-tail body)))))))
      (set! always-new before)
      (emit-marks new)
      (when (or (cdr entry) count-tests?)
        (if plan (emit-fast-rounds l params plan entered (string-append "goto " (label-c l) ";")))
        (if (not plain?) (emit "    goto " entered ";\n"))      ; the first time around needs no test
        (if home (emit-home l params home plan new))
        (emit "  " (label-c l) ":\n")
        (emit-poll poll)
        (if (not plain?) (emit "  " entered ":\n")))
      (emit rounds))
    (set! inline-labels (delete-entry entry inline-labels))))
;; This segment is at the label of the loop, which segment `home' comes back to: then what the loop needs is loaded there.
(define (emit-home l params home fast? new)
  (let* ((frame (segment-frame home))
         (loaded (append params (append-map (lambda (x) (cond ((pack? x) (map car (pack-vars x))) ((var? x) (list x)) (else '()))) frame))))
    (segment-c home)                     ; it has its name
    (set! home-labels (cons (label-c l) home-labels))
    (emit "  " (label-c l) "_resumed:\n")
    ;; Loaded below, also what only the code behind the loop uses, of which we have written nothing yet: captured variables, too.
    (for-each (lambda (x) (cond ((pack? x) (for-each (lambda (e) (set-var-mentioned?! (car e) #t)) (pack-vars x))) ((var? x) (set-var-mentioned?! x #t))))
              frame)
    (let ((before already-declared))
      (set! already-declared (append loaded before))
      (enter-with params)
      (emit-loads "PUSHED" frame)
      (set! already-declared before))
    (if (pair? frame) (emit "    POP(" (length frame) ");\n"))
    (emit-marks (append new (filter (lambda (p) (memq p loaded)) always-new)))     ; also those of loops around this one: it may be long ago
    (if fast? (emit "    goto " (label-c l) "_fast;\n"))))

;; The body of a loop can be there several times, one after the other (settle.scm). Only the last one goes back to the test. The other bodies end
;; with a jump to the next: `next-round'.
(define next-round #f)                   ; (label . C label), or #f
(define (round-label l) (if (next-round? l) (cdr next-round) (label-c l)))
(define (next-round? l) (and next-round (eq? (car next-round) l)))
(define (emit-rounds l rounds emit-body)       ; the body of loop l
  (do ((k 2 (+ k 1))) ((> k rounds))
    (let ((next (string-append (label-c l) "_" (number->string k))))
      (set! next-round (cons l next))
      (emit "    {\n") (before-more emit-body) (emit "    }\n  " next ":;\n")))
  (set! next-round #f)
  (emit "    {\n") (before-more emit-body) (emit "    }\n"))        ; what it binds, the segment can have in its frame from the turn before

;; params = args, as if all at once.
(define (assign-parallel params args)
  (let* ((all (moves-for params args variables-read)) (clash? (car all)) (moves (cdr all)))
    (if clash?
        (begin
          (emit "    {")
          (for-each (lambda (m) (emit " " (type-c (car m)) " " (var-c (car m)) "_new = "       ; a new one, with its type, also if (car m) is declared
                                      (as-variable (car m) (cadr m)) ";")) moves)
          (for-each (lambda (m) (emit " " (var-c (car m)) " = " (var-c (car m)) "_new;")) moves)
          (emit " }\n"))
        (for-each (lambda (m) (emit "    " (var-c (car m)) " = " (as-variable (car m) (cadr m)) ";\n")) moves))))

;; ---- Calls ------------------------------------------------------------------------------------------------

;; Push the frame for a call: see settle.scm.
(define (emit-frame s frame line origin)
  (match frame
    ((how rare? . stores)
     (let* ((back (return-c s line origin)) (values (map store-c stores)) (n (length stores)))
       (cond (rare? (emit "    RARE_FRAME(" n ", " back ");"))
             ((eq? how 'new) (emit "    FRAME(" n ", " back ");"))
             (else (set! frame-again? #t) (emit "    " (if (eq? how 'same) "SAME_FRAME(" "FRAME_AGAIN(") n ", " back ");")))
       (emit-saved "SAVED" values)
       (emit "\n")))))
(define (emit-saved place values)
  (let loop ((l values) (i 1))
    (when (pair? l)
      (if (car l) (emit " " place "(" i ") = " (car l) ";"))         ; #f: it is there
      (loop (cdr l) (+ i 1)))))
(define (emit-call f args)
  (let ((values (map atom-c args)))
    (cond ((equal? f '(blamed %trap))       ; with a frame that says where
           (emit "    " (apply trap-c values) ";\n"))
          ((equal? f '(blamed %exit-to))   ; its mark says where, if this is a tail call; so guards leave a trace
           (emit-jump (procedure-name '%exit-to) (blamed-c) values))
          ((and (pair? f) (eq? (car f) 'known))
           (emit-jump (procedure-name (cadr f)) (if (pair? (cddr f)) (atom-c (caddr f)) "UNUSED") values))
          (else
           (let* ((unchecked? (and (pair? f) (eq? (car f) 'unchecked))) (fc (atom-c (if unchecked? (cadr f) f))))
             (if (> (length args) max-arguments) (error "call with more than 255 arguments in" this-procedure))
             (let* ((n (length args)) (count (number->string n)) (few? (<= n max-taken)))
               (emit-more values)
               (when few?
                 (emit "    if (LIKELY(" (if unchecked? "PROCEDURE_" "") "TAKES(" fc ", " count "))) ")
                 (emit-jump-only (string-append "CODE_OF(" fc ")") fc values))
               (if (not few?) (emit "    vm.argc = " count ";\n"))
               (emit "    ")             ; a frame says already who calls
               (if (not (equal? (blamed-c) "FALSE")) (emit "TAIL_"))
               (emit "CALL_" (if few? count "MANY") "(" fc)
               (for-each (lambda (a) (emit ", " a)) (if (> n register-args) (list-head values register-args) values))
               (if (not (equal? (blamed-c) "FALSE")) (emit ", " (blamed-c)))
               (emit ");\n")))))))

;; ---- Low-level procedures ------------------------------------------------------------------------------------

;; Those are plain C functions. They have neither calls that push a frame nor loops
;; that can be interrupted, so what is above suffices for their code, with two
;; differences while `low-level?' is true: literal numbers are words, and an operation
;; whose result is used only once is written where it is used, if nothing gets in its way.

(define (low-type-c type) (case type ((void) "void") ((double) "double") ((wide) "wide") (else "word")))
(define (low-call-c p args)
  (string-append (low-procedure-c (low-procedure-name p)) "("
                 (commas (map (lambda (p a) (without-parentheses (if (eq? (cdr p) 'double) (atom-double-c a) (atom-c a))))
                              (low-procedure-params p) args))
                 ")"))

(define (note-low-procedure! p)
  (match p
    ((_ name params result body)
     (forget-local-names!)
     (set! this-procedure (named-c (named-low-procedure name)))
     (set! place-count 0)
     (set! low-level? #t)
     (set! label-code '())
     (set! inline-labels '())
     (set! rare? #f)
     (set! this-result result)
     (define-inline! (named-low-procedure name)
       (string-append "inline " (low-type-c result) " " this-procedure "("
                      (if (null? params) "void" (commas (map (lambda (p) (declare-c (car p))) params))) ")")
       (comment-text name (map (lambda (p) (var-name (car p))) params))
       (lambda () (emit-tail body)))
     (set! low-level? #f))))
(define this-result 'void)
(define (emit-low-return a)
  (emit "    return"
        (if (eq? this-result 'void) ""
            (string-append " " (without-parentheses (if (eq? this-result 'double) (atom-double-c a) (atom-c a)))))
        ";\n"))

;; (var-value x) is the operation to be written instead of x, or #f.
(define (expression-of x) (and low-level? (var-value x)))
(define (low-operand-c s)                ; in parentheses, unless it looks like a call
  (cond ((find-low-procedure (car s)) => (lambda (p) (low-call-c p (cdr s))))
        ((eq? (car s) 'cell-ref) (var-c (cadr s)))
        (else
         (let* ((e (table-ref op-templates (car s) #f)) (text (fill (cadr e) (cdr s))))
           (cond ((eq? (car e) 't) (string-append "BOOL(" text ")"))
                 ((and (memv (string-ref (cadr e) 0) '(#\$ #\# #\()) (not (string=? (cadr e) "$1"))) (string-append "(" text ")"))
                 (else text))))))
(define (variables-read a)
  (cond ((not (record? a)) '())
        ((expression-of a) => (lambda (s) (append-map variables-read (cdr s))))
        (else (list a))))
(define (reads-memory? s)
  (or (eq? (car s) 'cell-ref) (op-flag? (car s) 'reads)
      (any (lambda (a) (and (record? a) (expression-of a) (reads-memory? (expression-of a)))) (cdr s))))
(define (needed params) (if low-level? (filter (lambda (p) (> (var-refs p) 0)) params) params))

(define (becomes-expression? t)          ; t: (let x s rest)
  (let ((x (cadr t)) (s (caddr t)))
    (define (uses? s) (if (atom? s) (eq? s x) (memq x (cdr s))))
    (define (met? t reads?)              ; do we find x before anything that changes what s reads?
      (case (car t)
        ((let) (or (uses? (caddr t)) (and (or (not reads?) (without-effect? (caddr t))) (met? (cadddr t) reads?))))
        ((do) (or (uses? (cadr t)) (and (not reads?) (met? (caddr t) reads?))))
        ((if) (or (uses? (cadr t)) (met? (caddr t) reads?) (met? (cadddr t) reads?)))
        ((return) (eq? (cadr t) x))
        ((goto) (memq x (cddr t)))
        ((join) (met? (list-ref t 4) reads?))
        ((loop) (memq x (cadddr t)))))
    (let ((once? (and x (= (var-refs x) 1) (pair? s) (not (atom? s)) (not (eq? (car s) 'cell)) (without-effect? s)
                      (and (met? (cadddr t) (reads-memory? s)) #t))))
      (if x (set-var-value! x (and once? s)))
      once?)))
(define (without-effect? s) (or (atom? s) (memq (car s) '(cell cell-ref)) (op-droppable? (car s))))

;; ---- Procedures ----------------------------------------------------------------------------------------------

(define include-source? #f)
;; --short-backtraces: frames name their procedure, file and line, but no variables; so a backtrace shows none. Those names are lists of their own for
;; each place a call returns to, the larger part of the descriptions.
(define short-backtraces? #f)
(define (names-of-frame vars) (if short-backtraces? '() (map names-in-frame vars)))

(define (describe-procedure! info)
  (set! this-description (map (lambda (d) (info-constant! d))
                              (list (or (car info) 'lambda) (cadr info) (caddr info)
                                    (car (cadddr info))    ; position
                                    (and include-source? (cdr (cadddr info))))))
  (set! this-info (image-object! (image-info c-image) 2 this-description))
  (set! info-by-line '()))

(define (emit-procedure proc)
  (match proc
    ((_ label params rest? nfree body info)
     (let ((name (procedure-name label)))
       (set! this-procedure name)
       (set! closure? (> nfree 0))
       (set! place-count 0)
       (describe-procedure! info)
       (bind-variable! label)
       (start-cut! (if (let ((place (car (cadddr info)))) (and place (in-library? place))) freely-copied-in-library freely-copied))
       (set! label-code '())
       (set! with-clauses '()) (set! clause? (table-has? clause-of label)) (set! captured-by-all (if clause? nfree 0))
       (set! rare? #f)
       (table-clear! join-costs)
       (table-clear! join-heaps)
       (forget-local-names!)
       (forget-wide-functions! name)
       (emit "\n\n/* " (comment-text label (cadr info)) " */\n")
       (tell-obstacles! proc)
       (let ((clauses (table-ref clause-entries label #f)) (before debug-entries))
         (define (describe! e) (set! debug-entries (cons (list e (static-word this-info) (if (assembler-data?) "5" (if (cells?) "D_FALSE" "FALSE"))) debug-entries)))
         (cond (clauses (describe! (named-procedure label))
                        (emit-choice name clauses))      ; nobody calls it directly: see `lower-call'
               (else
                (when (not (taken-by label))
                  (describe! (named-check label))
                  (emit (if rest? "CHECKED_REST(" "CHECKED(") name ", " (- (length params) (if rest? 1 0)) ")\n"))
                (start-leaves! label body (car (cadddr info)))
                (emit-procedure-body name label params rest? closure? body)
                ;; Its first segment may have an entry already, which says what a failed test saves.
                (if (not (let known? ((l debug-entries)) (and (not (eq? l before)) (or (string=? (named-c (car (car l))) name) (known? (cdr l))))))
                    (describe! (named-procedure label))))))))))

(define (emit-procedure-body name label params rest? closure? body)
  (let* ((plain body) (body (annotate-live (try-leaves body #f))) (direct (direct-version label))
         (entry (if (eq? direct 'entry) (new-segment "slow") (named-procedure label))))
    (let* ((first? (tests-first? label rest?)) (tested (if first? body (place-tests body))))
      (if (not first?) (check-tests label tested))
      (let ((s (request-entry! params tested first?)))
        (set-segment-name! s (need! entry))
        (if direct                       ; it calls other direct functions, not leaves
            (emit-direct-procedure name label entry s params closure? plain))
        (if (and (not direct) (not rest?) (or (not closure?) (own-closure body))) (know-self! label s closure? body))))
    (for-each emit-segment (finished-segments label))
    (set! self-label #f) (set! self-variable #f)
    (if (table-ref leaf-table label #f) (emit-leaf-procedure label params closure? plain))))

;; The entry of a `case-lambda' for calls that do not know what they call: it goes to the first clause that fits.
(define (emit-choice name clauses)
  (emit "SEGMENT(" name ") {\n")
  (for-each (lambda (c) (emit (if (cadr c) "    CLAUSE_REST(" "    CLAUSE(") (car c) ", " (procedure-name (caddr c)) ");\n")) clauses)
  (emit "    FORWARD(rt_wrong_arguments);\n}\n"))

(define (comment-text label params)
  (let ((p (open-output-string)))
    (write (cons label params) p)
    (string-join (string-split (get-output-string p) #\*) "+")))

;; A large program is divided into parts, for the C compiler to work on several
;; at once: it is given -DPART=0, -DPART=1... or nothing to compile everything.
;; Part 0 is the data. A small program is a single part.
;; A part ends where the name of a procedure says so, one of seven: then the parts after a change begin
;; where they did before, and need not be compiled again. See docs/PERFORMANCE.md.
(define (part-ends? size label)          ; size: in characters
  (define (one-of n) (= 0 (remainder (string-hash (symbol->string label)) n)))
  (cond ((not for-module?) (or (> size 150000) (and (> size 60000) (one-of 7))))
        ((host-code-used?) (> size 300000))   ; only one part can have the C functions, and GCC should inline them: so a program of usual size is one part
        (else (or (> size 30000) (and (> size 8000) (one-of 7))))))
(define part-count 1)
(define part-hashes '())                 ; of a module: of what GCC sees of each part, the last one first

;; Of the library, what every program needs comes first: what an error may lead to. That is divided only where
;; parts end, the rest into pieces of this size, in characters.
(define piece-size 1200)
(define start-up (make-table))           ; the labels of the procedures that every program needs
(define (start-up-first procs)
  (define bodies (make-table))
  (define (reach! label)
    (when (and (table-has? bodies label) (not (table-has? start-up label)))
      (table-set! start-up label #t)
      (visit (table-ref bodies label #f))))
  (define (visit x)
    (when (and (pair? x) (not (eq? (car x) 'quote)))
      (if (memq (car x) '(proc known closure global %global)) (reach! (cadr x)))
      (for-each visit x)))
  (for-each (lambda (p) (table-set! bodies (cadr p) (list-ref p 5))) procs)
  (for-each reach! '(%trap %main))
  (append (filter (lambda (p) (table-has? start-up (cadr p))) procs)
          (remove (lambda (p) (table-has? start-up (cadr p))) procs)))

;; Write the C of all procedures, after what `first' writes, and return the parts. Each is a list of pieces: (number needs
;; start . end), the last two saying where it is in the C. (One long string, as the collector copies short ones.)
;; procs: (proc label ...), or (label name) for a procedure of the C runtime or a constant.
(define (code-parts first procs)
  (define part-start (output-port-fill c-out))
  (define part-done? #f)
  (define (emit-piece)
    (define start (output-port-fill c-out))
    (define (size from) (- (output-port-fill c-out) from))
    (first)
    (set! first void)
    (let loop ()
      (when (pair? procs)
        (let* ((label (cadr (car procs))) (label? (eq? (car (car procs)) 'label)))
          (cond ((not label?) (emit-procedure (car procs)))
                (else (if (divided?) (emit "\nLABEL(" (value-label label) ");\n"))
                      (bind-variable! label)))
          (set! procs (cdr procs))
          (set! part-done? (part-ends? (size part-start) label))
          (if (not (or part-done? label? (and (divided?) (> (size start) piece-size) (not (table-has? start-up label)))))
              (loop)))))
    (if (divided?) (emit-rows))
    (cons start (output-port-fill c-out)))
  (let loop ((pieces '()))
    (let* ((number (image-piece c-image)) (pieces (cons (cons number (with-needs emit-piece)) pieces)))
      (if (divided?) (new-piece! c-image))
      (cond ((null? procs) (list (reverse pieces)))
            (part-done? (set! part-start (output-port-fill c-out))
                        (cons (reverse pieces) (loop '())))
            (else (loop pieces))))))
(define (emit-rows)
  (define (emit-table macro rows)
    (cond
     ((null? rows))
     ((assembler-data?)
      (emit "\n" macro "_ASM(" (image-piece c-image) ",")
      (for-each (lambda (row) (emit "\n    \".quad " (string-join row ",") "\\n\"")) (reverse rows))
      (emit ");\n"))
     (else
      (emit "\n" macro "(" (image-piece c-image) ") = {\n")
      (for-each (lambda (row) (emit "    {" (string-join row ", ") "},\n")) (reverse rows))
      (emit "};\n"))))
  (emit-table "ROWS" (map (lambda (e) (cons (if (assembler-data?) (code-asm (car e)) (need! (car e))) (cdr e))) debug-entries))
  (emit-table "BINDINGS" (map (lambda (b) (map data-word b)) bindings))
  (set! debug-entries '()) (set! bindings '()))

;; An inline function: each part that uses it has a copy, for GCC to inline. body: writes it.
(define (define-inline! e prototype comment body)
  (set-named-declaration! e (string-append prototype ";\n"))
  (set-named-function! e
    (with-needs
     (lambda ()
       (let ((function (emitted (lambda () (emit "\n/* " comment " */\n" prototype " {\n") (body) (emit "}\n")))))
         (emitted (lambda () (emit-indented function 0 (string-length function)))))))))

;; What a part needs, and what the inline functions among that need: (all . inline functions)
(define (all-needed needs)
  (define all '())
  (define functions '())
  (define (visit e)
    (when (not (= (named-user e) user))
      (set-named-user! e user)
      (set! all (cons e all))
      (when (named-function e)
        (for-each visit (car (named-function e)))
        (set-named-uses! e (+ (named-uses e) 1))
        (set! functions (cons e functions)))))
  (new-user!)
  (for-each visit needs)
  (cons (reverse all) (reverse functions)))

(define (emit-part needed data code pieces)      ; needed: from all-needed
  (define (declare e) (if (named-declaration e) (emit (named-declaration e)) (emit "DECLARE(" (named-c e) ");\n")))
  (define (emit-piece piece)
    (if (divided?) (emit "\n#undef  PIECE\n#define PIECE  " (car piece)))
    (emit-indented code (caddr piece) (cdddr piece))
    (if (or for-module? (divided?))
        (for-each (lambda (e) (if (kept? e) (emit (named-c e) ";\n"))) (cadr piece))))
  (cond (for-module?                     ; its own names are not looked up in a table when it runs
         (for-each declare (filter named-foreign? (car needed)))
         (emit "#pragma GCC visibility push(hidden)\n")
         (for-each declare (remove named-foreign? (car needed)))
         (emit "#pragma GCC visibility pop\n"))
        (else (for-each declare (car needed))))
  (emit data)
  (for-each (lambda (e)
              (define function (cdr (named-function e)))
              (if (or for-module? (> (named-uses e) 1))      ; if all parts are compiled at once, it is defined only once
                  (emit "\n#ifndef HAVE_" (named-c e) "\n#define HAVE_" (named-c e) function "#endif\n")
                  (emit function)))
            (cdr needed))
  (for-each emit-piece pieces))

;; ---- The whole file ------------------------------------------------------------------------------------------------

;; Forget the previous program.
(define (reset-backend!)
  (set! used-names (make-table)) (set! symbol-names (make-table))
  (set! procedure-names (make-table)) (set! linked-names (make-table)) (set! low-procedure-names (make-table))
  (set! debug-entries '()) (set! needs '())
  (set! user 0) (set! users 0) (set! check-names (make-table)) (set! keep-names (make-table))
  (set! bindings '()) (set! start-up (make-table))
  (set! arities (make-table))
  (set! constant-words '()) (set! direct-names (make-table)) (set! leaf-names (make-table)))

;; Indent the code of the procedures by the depth of its braces, so that nobody who
;; emits a line has to know how deep it is. Only the ends of a line count: one that
;; starts with } closes a block, one that ends with { opens one. Labels stand out by
;; two columns; preprocessor lines and comments stay as they are. Beyond column 60 there are no
;; more spaces: a `cond' of n clauses would take n^2.
(define (emit-indented code start end)
  (define (byte-is? i c) (= (byte-ref code i) (char->integer c)))
  (define (margin n) (if (< n 0) 0 (if (< n 60) n 60)))        ; `min' and `max' make lists, for each line
  (define (first-non-blank i stop)
    (if (and (< i stop) (byte-is? i #\space)) (first-non-blank (+ i 1) stop) i))
  (let loop ((start start) (depth 0))
    (when (< start end)
      (let* ((stop (or (string-index code #\newline start) end))
             (from (first-non-blank start stop)))
        (cond ((or (= from stop) (byte-is? from #\#) (byte-is? from #\/))
               (emit (substring code start stop) "\n")
               (loop (+ stop 1) depth))
              (else
               (let ((depth (if (byte-is? from #\}) (- depth 1) depth)))
                 (emit (make-string (margin (- (* 4 depth) (if (byte-is? (- stop 1) #\:) 2 0))) 32)
                       (substring code from stop) "\n")
                 (loop (+ stop 1) (if (byte-is? (- stop 1) #\{) (+ depth 1) depth)))))))))

(define (emit-words a)                   ; four in a line
  (define n (array-size a))
  (let loop ((i 0))
    (when (< i n)
      (let ((word (vector-ref (array-words a) i)) (first? (= (remainder i 4) 0)))
        (if (assembler-data?)
            (emit (if first? "\n    \".quad " ",") (word-asm word) (if (or (= (remainder i 4) 3) (= i (- n 1))) "\\n\"" ""))
            (emit (if first? "\n    " "") (if (cells?) (data-word-c word) (word-c word)) ", ")))
      (loop (+ i 1)))))

;; linkage: nothing for a whole program. For code that is linked to a system with the
;; library (runtime/c/module.c): the name of this module; or if it is a program,
;; the list of the names of modules it needs, in the order in which they run.
(define (generate-c checked out . linkage)
  (define program (believed checked))    ; src/improve.scm: promises have served
  (reset-backend!)
  (set! target c-target)
  (set! for-module? (pair? linkage))
  (set! c-image (new-image (cadr program) for-module?))
  (forget-inlined!)
  (set! c-out (open-output-string))
  (for-each (lambda (n)
              (if (table-has? linked-names n) (error "the library defines this twice:" n))
              (if (not (runtime-procedure? n))
                  (table-set! linked-names n (make-named (unique-name (string-append "f_" (procedure-c-name n))) #f #f #t 0 0))))
            library-procedures)
  (for-each (lambda (p)                  ; before segments and all else that gets the names that are left
              (named-procedure (cadr p))
              (table-set! arities (cadr p) (and (not (cadddr p)) (length (caddr p)))))
            (remove low? (cddr program)))
  (procedure-name '%trap)                ; vm.h expects them
  (procedure-name '%main)
  (for-each low-procedure-c '(%hash-bytes %find-symbol))
  (find-direct-procedures! (remove low? (cddr program)))
  (find-leaves! (if (or steps? count-tests? (not leaves?)) '() (remove low? (cddr program))))
  (find-doubles! (if (or steps? count-tests?) '() (remove low? (cddr program))))
  (let* ((procs (remove low? (cddr program))) (labels (map cdr procs))
         (parts (code-parts (lambda () (emit-host-segments (if for-module? (used-host-functions program) host-functions)))
                            (append (if (divided?) (start-up-first procs) procs)
                                    (if for-module? '()
                                        (map (lambda (n) (list 'label n)) (remove (lambda (n) (assq n labels)) (table-keys (image-statics c-image))))))))
         (code (get-output-string c-out))
         (low (filter low? (cddr program)))
         (low-definitions (begin
                            (for-each note-low-procedure! low)
                            (with-needs (lambda () (emitted (lambda () (emit-low-definitions low)))))))
         (data (with-needs (lambda () (emitted (lambda () (emit-data linkage)))))))
    (define (prologue-c)                 ; what each part sees before vm.h, and what decides about the macros there
      (string-append (host-prologue-c) (if generational? "#define GENERATIONAL 1\n" "") (if (cells?) "#define STATIC_CELLS\n" "") (if (divided?) "#define DIVIDED\n" "")))
    (define (emit-hashed needed data pieces)
      (define (text) (emit-part needed data code pieces))
      (if for-module?
          (let ((text (emitted text)))
            (set! part-hashes (cons (content-hash (string-append (prologue-c) text)) part-hashes))
            (emit text))
          (text)))
    (set! part-hashes '())
    (set! part-count (if (null? (cdr parts)) 1 (+ (length parts) 1)))     ; the last one has the low-level procedures
    (set! c-out out)
    (emit "/* PARTS=" part-count ". Generated by the compiler. The macros are explained in runtime/c/vm.h. */\n"
          (prologue-c) "#include \"vm.h\"\n" (if (host-code-used?) "#include \"hostcall.h\"\n\n" "\n"))
    (if (not for-module?) (for-each (lambda (i) (emit "PIECE_DATA(" (+ i 1) ");\n")) (iota (image-piece c-image))))
    (if (and for-module? (cells?)) (emit "BYTES(data, 0);\n"))     ; elsewhere PIECE_DATA says so
    (if (= part-count 1)
        (emit-hashed (all-needed (append (car low-definitions) (car data) (append-map cadr (car parts)))) (string-append (cdr low-definitions) (cdr data)) (car parts))
        (let* ((none (map (lambda (p) "") parts)) (texts (cons (cdr data) (append none (list (cdr low-definitions)))))
               (needs (cons (car data) (append (map (lambda (p) (append-map cadr p)) parts) (list (car low-definitions))))) (parts (cons '() (append parts '(())))))
          (for-each (lambda (i text p needed)
                      (emit "\n#if IN_PART(" i ")\n")
                      (emit-hashed needed text p)
                      (emit "\n#endif\n"))
                    (iota (length parts)) texts parts (map all-needed needs))))))

;; The part with the data. It changes nearly always, so there is no code in it.
(define (emit-data linkage)
  (define (emit-array array)
    (when (or (> (array-size array) 0) for-module?)
      (emit "\n" (cadr (assq (array-name array) '((data "DATA") (symbols "SYMBOLS") (names "NAMES") (info "INFO"))))
            (if (assembler-data?) "_ASM(" "(") (array-piece array) (if (assembler-data?) "," ") = {"))
      (emit-words array)
      (emit (cond ((assembler-data?) ");\n") (for-module? "\n    0};\n") (else "\n    };\n")))))     ; never empty
  (define places '())                    ; in assembler: text for one statement, as gcc takes 0.3 s for our 12,000
  (define (place-is place array i)
    (if (assembler-data?)
        (set! places (cons (string-append "\n    \"PLACE_IS " (named-c place) "," array "+" (number->string (* 8 i)) "\\n\"") places))
        (emit "PLACE_IS(" (named-c place) ", " array ", " i ");\n")))
  (define (places-of-constants array)
    (for-each (lambda (e) (if (not (symbol? (cdr e))) (place-is (cdr e) (array-c array) (car e)))) (table->list (array-places array))))
  ;; In a module, a symbol that no code mentions is not there: `eval' in the host would not find these.
  (if for-module? (for-each (lambda (name) (image-symbol! c-image name)) kept-names))
  (if (and library-symbols (not for-module?))
      (let ((others (remove of-the-library? (table-keys (image-symbols c-image)))))
        (if (pair? others) (error "not from the source of the library, but from the compiler:" others))))
  (emit "\n")
  (if for-module? (emit "#pragma GCC visibility push(hidden)\nPIECE_DATA(0);\n#pragma GCC visibility pop\n"))         ; they refer to each other
  (if (and native-note native-object?)
      (emit "__attribute__((used, section(\".tower_note\"))) static const char tower_object_note[] = {"
            (string-append* (map (lambda (c) (string-append (number->string (char->integer c)) ",")) (string->list native-note)))
            "0};\n"))
  (if (and native-note (not native-object?) (pair? linkage))
      (emit "__attribute__((used, visibility(\"default\"))) const char " (if native-module? "tower_module_note" "tower_host_note") "[] = {"
            (string-append* (map (lambda (c) (string-append (number->string (char->integer c)) ",")) (string->list native-note)))
            "0};\n"))
  (for-each emit-array (reverse (image-arrays c-image)))
  (if (not (divided?)) (emit-rows)
      (begin (emit "\nEVERYTHING(")
             (for-each (lambda (name) (if (label-only? name) (emit (value-label name) ", "))) (table-keys (image-statics c-image)))
             (for-each (lambda (a) (if (and (eq? (array-name a) 'info) (> (array-size a) 0)) (emit (array-c a) ", "))) (image-arrays c-image))
             (emit "everything);\n")))
  (let ((symbols (table->list (image-symbols c-image))))         ; ((symbol . word) ...)
    (when for-module?
      (emit "\nword symbols[] = {\n")
      (for-each (lambda (e) (emit "    " (word-c (cdr e)) ",\n")) symbols)
      (emit "    0};\n" (module-table-c (car linkage)) "\n"))
    (for-each (lambda (e i)
                (let ((place (table-ref symbol-names (car e) #f)) (w (cdr e)))
                  (if place (if (own-symbol? (car e)) (place-is place (array-c (cadddr w)) (cadr w)) (place-is place "symbols" i)))))
              symbols (iota (length symbols))))
  (for-each places-of-constants (image-arrays c-image))
  (if (pair? places) (begin (emit "\nPLACES_ASM(") (for-each emit (reverse places)) (emit ");\n"))))
;; Of each low-level procedure, one part has an external definition, for the runtime.
(define (emit-low-definitions low)
  (emit "\n")
  (for-each (lambda (p)
              (let* ((e (named-low-procedure (cadr p))) (prototype (named-declaration e)))
                (need! e)
                (emit "extern" (substring prototype 6 (string-length prototype)))))      ; not inline
            low))
;; data0, or names17: not like names_17, which could be a variable, in whose scope places are used.
(define (array-c a)
  (string-append (symbol->string (array-name a)) (number->string (array-piece a))))

(define (module-table-c linkage)
  (define (name module) (string-append "module_" (exact-c-name module) (if generational? "_generational" "")))       ; see LINKED_MODULES in vm.h
  (if (symbol? linkage)
      (string-append "MODULE(" (name linkage)
                     (if (host-code-used?)
                         (string-append ", &first_host_type, " (number->string host-type-count)
                                        ", &first_host_export, " (number->string host-export-count))
                         "")
                     ");\n")
      (string-append (string-append* (map (lambda (m) (string-append "extern struct module " (name m) ";\n")) linkage))
                     "static MODULE(this_module);\nLINKED_MODULES("
                     (commas (map (lambda (n) (string-append "&" n)) (append (map name linkage) '("this_module")))) ");\n")))

;; Unlike c-name, never the same for different symbols.
(define (exact-c-name symbol)
  (string-append*
   (map (lambda (c) (if (or (char-alphabetic? c) (char-numeric? c)) (string c) (string-append "_" (hex (char->integer c) 2) "_")))
        (string->list (symbol->string symbol)))))
