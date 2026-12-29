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
;; Closures say how many arguments their code takes: see CLOSURE_CODE in runtime/c/word.h. This is that number, or #f: then
;; the code tests it. Of a procedure with clauses, it is that of a clause, if possible.
(define max-taken 6)                     ; MAX_TAKEN
(define arities (make-table))            ; label -> number of parameters, or #f if there is a rest parameter
(define (taken-by label)
  (define (few n) (and n (<= n max-taken) n))
  (cond ((usual-clause label) => car)
        ((table-ref clause-entries label #f) #f)         ; all have rest parameters, or come after one that takes the same
        ((eq? label 'apply) #f)
        ((assq label runtime-procedures) => (lambda (p) (few (cadr p))))
        ((table-has? arities label) (few (table-ref arities label #f)))
        (else (error "closure of an unknown procedure:" label))))
;; The clause for the usual calls: for two arguments, if any number is possible, as for +; else the first, without optional ones.
(define (usual-clause label)             ; (required rest? label), or #f
  (let* ((clauses (or (table-ref clause-entries label #f) '()))
         (first? (lambda (c) (eq? c (find (lambda (d) (or (= (car d) (car c)) (and (cadr d) (< (car d) (car c))))) clauses))))      ; the first that takes this number
         (l (filter (lambda (c) (and (not (cadr c)) (<= (car c) max-taken) (first? c))) clauses)))
    (and (pair? l)
         (or (and (any cadr clauses) (find (lambda (c) (= (car c) 2)) l)) (car l)))))
(define with-clauses '())                ; variables of this procedure that hold a closure made by it whose variables come after these words
(define (closure-size s)                 ; (closure label variable ...): in the heap
  (+ (length s) (if (usual-clause (cadr s)) 2 0)))
(define clause? #f)                      ; is this procedure a clause of another, and uses its closure?
(define (closure-kind n) (if n (+ 1 (shift-left (+ n 1) 5)) 1))
(define (closure-words label)            ; of a closure without free variables
  (let ((clause (usual-clause label)))
    (if clause (list (list 'code (caddr clause)) clauses-word (list 'other-code label)) (list (list 'code label)))))
(define (closure-entry label)            ; what a closure points to
  (need! (if (or (taken-by label) (table-ref clause-entries label #f)) (named-procedure label) (named-check label))))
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
(define global-prefixes '("f_" "d_" "l_" "p_" "c_" "h_" "k_" "s_" "v_" "rt_"))
(define (local-name name id)
  (or (table-ref local-names id #f)
      (let* ((s (c-name name)) (x (if (any (lambda (p) (string-prefix? p s)) global-prefixes) (string-append "v_" s) s))
             (n (+ (table-ref local-names x 0) 1)) (c (string-append x "_" (number->string n))))
        (table-set! local-names x n)
        (table-set! local-names id c)
        c)))
(define (var-c v) (local-name (var-name v) (var-id v)))
(define (label-c l) (local-name (label-name l) (label-id l)))

;; ---- Constants -------------------------------------------------------------------------

(define c-image #f)
(define (info-constant! d) (image-constant! c-image (image-info c-image) d))
;; symbol -> named: s_x, the place written as SYM(x)
(define symbol-names (make-table))
(define (symbol-c macro s)
  (let ((place (need! (named-in symbol-names s
                        (lambda (s) (image-symbol! c-image s) (new-place (string-append "s_" (c-name s))))))))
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
        (else (place-c (shared-constant d)))))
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
(define (place-c w)
  (if (eq? (car w) 'pointer)
      (let ((place (named-in (array-places (cadddr w)) (cadr w)
                     (lambda (index)
                       (new-place (string-append "k" (substring this-procedure 1 (string-length this-procedure)) "_" (number->string (next-place))))))))
        (string-append (if (= (caddr w) 1) "PAIR_IN(" "OBJECT_IN(") (need! place) ")"))
      (word-c w)))
(define for-module? #f)
(define place-count 0)                   ; in this procedure
(define (next-place) (set! place-count (+ place-count 1)) place-count)

;; ... and in the data.
(define (word-c w)
  (match w
    (('pointer index tag array)
     (if (eq? (array-name array) 'symbols)
         (symbol-c "SYM" (table-ref (array-places array) index #f))
         (string-append (cadr (assq (array-name array)
                                    (if (= tag 1) '((data "PAIR(") (info "INFO_PAIR("))
                                        '((data "OBJECT_AT(") (names "NAME_AT(") (info "INFO_AT(")))))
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
(define (declare-c v) (string-append (type-c v) " " (var-c v)))
(define (as-variable v a) (without-parentheses (if (flonum-var? v) (atom-double-c a) (atom-c a))))

;; ---- Operations --------------------------------------------------------------------------------

(define this-info #f)                    ; the description of this procedure: a word of the image
(define this-description '())            ; its elements, as static data; one of them may be the whole source
(define info-by-line '())                ; ((line . the description with this line, a word of the image) ...)
(define next-call-line #f)               ; what %line said, or #f
(define blamed "")                       ; the same in C, or what %blame! put in its place; or an origin
(define blamed-first "")                 ; what it is at the start of the segment

(define (trap-c op a b)
  (if current-stop (stop-c)              ; and do it again: see direct.scm
      (string-append "TRAP(" (blamed-c) ", " op ", " a ", " b ")")))
(define (blamed-c) (if (pair? blamed) (place-c (origin-data blamed #f)) blamed))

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
(define (blame-origin! origin)           ; for one operation. Returns what `blamed' was
  (let ((before blamed)) (if (pair? origin) (set! blamed origin)) before))

;; Fixed templates: $1 $2 $3 are the operands as words, #1 #2 as doubles.
(define op-templates
  (let ((t (make-table)))
    (for-each (lambda (e) (table-set! t (car e) (cdr e)))
      '(;; (op result check template). result: w word, d double, t test, n nothing
        (%car w #f "CAR($1)") (%cdr w #f "CDR($1)")
        (car w "IS_PAIR($1)" "CAR($1)") (cdr w "IS_PAIR($1)" "CDR($1)")
        (%set-car! n #f "STORE(CAR($1), $2)") (%set-cdr! n #f "STORE(CDR($1), $2)")
        (set-car! n "IS_PAIR($1)" "STORE(CAR($1), $2)") (set-cdr! n "IS_PAIR($1)" "STORE(CDR($1), $2)")
        (eq? t #f "$1 == $2") (pair? t #f "IS_PAIR($1)") (null? t #f "$1 == NIL") (%open? t #f "CDR($1) == vm.open_end")
        (fixnum? t #f "IS_FIXNUM($1)") (flonum? t #f "IS_FLONUM($1)") (char? t #f "IS_CHAR($1)") (%special? t #f "IS_SPECIAL($1)")
        (%special w #f "MAKE_SPECIAL(UNFIX($1))") (%special-number w #f "FIX(SPECIAL_NUMBER($1))")
        (symbol? t #f "IS_SYMBOL($1)") (string? t #f "IS_STRING($1)") (vector? t #f "IS_VECTOR($1)")
        (procedure? t #f "IS_CLOSURE($1)") (record? t #f "IS_RECORD($1)")
        (quotient w "BOTH_FIXNUMS($1, $2) && $2 != 0 && !QUOTIENT_OVERFLOWS($1, $2)" "FIX_QUOTIENT($1, $2)")
        (remainder w "BOTH_FIXNUMS($1, $2) && $2 != 0" "FIX_REMAINDER($1, $2)")
        (%fxquotient w #f "FIX_QUOTIENT($1, $2)") (%fxremainder w #f "FIX_REMAINDER($1, $2)")
        (bitwise-and w "BOTH_FIXNUMS($1, $2)" "$1 & $2") (%fxand w #f "$1 & $2")
        (bitwise-or w "BOTH_FIXNUMS($1, $2)" "$1 | $2") (%fxor w #f "$1 | $2")
        (bitwise-xor w "BOTH_FIXNUMS($1, $2)" "$1 ^ $2") (%fxxor w #f "$1 ^ $2")
        (shift-left w "BOTH_FIXNUMS($1, $2) && SHIFT_OK($2)" "SHIFT_LEFT($1, $2)")
        (shift-right w "BOTH_FIXNUMS($1, $2) && SHIFT_OK($2)" "SHIFT_RIGHT($1, $2)")
        (%shift-left w #f "SHIFT_LEFT($1, $2)") (%shift-right w #f "SHIFT_RIGHT($1, $2)")
        (%wrap+ w #f "$1 + $2") (%wrap- w #f "$1 - $2") (%wrap* w #f "(word)UNFIX($1) * $2")
        (wrap+ w "BOTH_FIXNUMS($1, $2)" "$1 + $2") (wrap- w "BOTH_FIXNUMS($1, $2)" "$1 - $2")
        (wrap* w "BOTH_FIXNUMS($1, $2)" "(word)UNFIX($1) * $2")
        (%fx= t #f "$1 == $2") (%fx< t #f "(sword)$1 < (sword)$2") (%fx> t #f "(sword)$1 > (sword)$2")
        (%fx<= t #f "(sword)$1 <= (sword)$2") (%fx>= t #f "(sword)$1 >= (sword)$2")
        (bignum? t #f "IS_BIGNUM($1)") (ratio? t #f "IS_RATIO($1)")
        (%numerator w #f "OBJECT_FIELD($1, 1)") (%denominator w #f "OBJECT_FIELD($1, 2)")
        (%digit-count w #f "FIX(COUNT_OF($1))") (%negative-bignum? t #f "KIND_OF($1) == KIND_NEGATIVE")
        (%digit-ref w #f "ELEMENT_AT($1, $2)") (%digit-set! n #f "ELEMENT_AT($1, $2) = $3")
        (%index? t #f "IS_FIXNUM($1) && (word)$1 < (word)$2")
        (%sum-fits? t #f "BOTH_FIXNUMS($1, $2) && !FIX_ADD_OVERFLOWS($1, $2, &(word){0})")
        (%difference-fits? t #f "BOTH_FIXNUMS($1, $2) && !FIX_SUB_OVERFLOWS($1, $2, &(word){0})")
        (%product-fits? t #f "BOTH_FIXNUMS($1, $2) && !FIX_MUL_OVERFLOWS($1, $2, &(word){0})")
        (%fx-sum-fits? t #f "!FIX_ADD_OVERFLOWS($1, $2, &(word){0})")
        (%fx-difference-fits? t #f "!FIX_SUB_OVERFLOWS($1, $2, &(word){0})")
        (%fx-product-fits? t #f "!FIX_MUL_OVERFLOWS($1, $2, &(word){0})")
        (%fl+ d #f "#1 + #2") (%fl- d #f "#1 - #2") (%fl* d #f "#1 * #2") (%fl/ d #f "#1 / #2")
        (%fl= t #f "#1 == #2") (%fl< t #f "#1 < #2") (%fl> t #f "#1 > #2")
        (%fl<= t #f "#1 <= #2") (%fl>= t #f "#1 >= #2") (%root? t #f "#1 == #1") ; is (flsqrt #2) a number?
        (fixnum->flonum d "IS_FIXNUM($1)" "(double)UNFIX($1)")
        (flonum->fixnum w "IS_FLONUM($1) && FITS_FIXNUM(#1)" "FIX((sword)#1)")
        (%flonum d #f "#1") (%promised-flonum d #f "#1") (%fixnum->flonum d #f "(double)UNFIX($1)") (%flsqrt d #f "__builtin_sqrt(#1)") (%flfloor d #f "__builtin_floor(#1)")
        (flsqrt d "IS_FLONUM($1)" "__builtin_sqrt(#1)") (flfloor d "IS_FLONUM($1)" "__builtin_floor(#1)")
        (%need-flonum d "IS_FLONUM($1)" "#1")
        (%flcomplex? t #f "IS_COMPLEX($1)") (%flreal d #f "complex_part($1, 1)") (%flimag d #f "complex_part($1, 2)")
        (%flquotient-real d #f "quotient_real(#1, #2, #3, #4)") (%flquotient-imag d #f "quotient_imag(#1, #2, #3, #4)")
        (%flmagnitude d #f "complex_magnitude(#1, #2)")
        (flonum-high w "IS_FLONUM($1)" "FLONUM_HIGH(#1)") (flonum-low w "IS_FLONUM($1)" "FLONUM_LOW(#1)")
        (make-flonum d "BOTH_FIXNUMS($1, $2) && HALF_OK($1) && HALF_OK($2)" "MAKE_DOUBLE($1, $2)")
        (char->integer w "IS_CHAR($1)" "FIX(CHAR_CODE($1))")
        (%char->integer w #f "FIX(CHAR_CODE($1))") (%integer->char w #f "MAKE_CHAR(UNFIX($1))")
        (integer->char w "IS_FIXNUM($1) && $1 <= FIX(CHAR_MAX_CODE)" "MAKE_CHAR(UNFIX($1))")
        (string-length w "IS_STRING($1)" "FIX(STRING_LENGTH($1))") (%string-length w #f "FIX(STRING_LENGTH($1))")
        (byte-ref w "IS_STRING($1) && IS_FIXNUM($2) && UNFIX($2) >= 0 && (word)UNFIX($2) < STRING_LENGTH($1)" "FIX(BYTE_AT($1, $2))")
        (%byte-ref w "(word)$2 < FIX(STRING_LENGTH($1))" "FIX(BYTE_AT($1, $2))")
        (byte-set! n "IS_STRING($1) && IS_FIXNUM($2) && (word)$2 < FIX(STRING_LENGTH($1)) && BYTE_OK($3)" "BYTE_AT($1, $2) = (unsigned char)UNFIX($3)")
        (%byte-set! n "(word)$2 < FIX(STRING_LENGTH($1)) && $3 <= FIX(255)" "BYTE_AT($1, $2) = (unsigned char)UNFIX($3)")
        (vector-length w "IS_VECTOR($1)" "FIX(COUNT_OF($1))") (%vector-length w #f "FIX(COUNT_OF($1))")
        (vector-ref w "IS_VECTOR($1) && INDEX_OK($1, $2)" "ELEMENT_AT($1, $2)")
        (%vector-ref w "(word)$2 < HEADER_COUNT_FIX(HEADER_OF($1))" "ELEMENT_AT($1, $2)")
        (vector-set! n "IS_VECTOR($1) && INDEX_OK($1, $2)" "STORE(ELEMENT_AT($1, $2), $3)")
        (%vector-set! n "(word)$2 < HEADER_COUNT_FIX(HEADER_OF($1))" "STORE(ELEMENT_AT($1, $2), $3)")
        (%byte w #f "FIX(BYTE_AT($1, $2))") (%set-byte! n #f "BYTE_AT($1, $2) = (unsigned char)UNFIX($3)") (%element w #f "ELEMENT_AT($1, $2)") (%set-element! n #f "STORE(ELEMENT_AT($1, $2), $3)")
        (f64vector? t #f "IS_DOUBLES($1)")
        (f64vector-length w "IS_DOUBLES($1)" "FIX(COUNT_OF($1))") (%f64vector-length w #f "FIX(COUNT_OF($1))")
        (f64vector-ref d "IS_DOUBLES($1) && INDEX_OK($1, $2)" "DOUBLE_ELEMENT($1, $2)")
        (%f64vector-ref d "(word)$2 < HEADER_COUNT_FIX(HEADER_OF($1))" "DOUBLE_ELEMENT($1, $2)") (%f64-element d #f "DOUBLE_ELEMENT($1, $2)")
        (f64vector-set! n "IS_DOUBLES($1) && INDEX_OK($1, $2) && IS_FLONUM($3)" "SET_DOUBLE_ELEMENT($1, $2, #3)")
        (%f64vector-store! n "IS_DOUBLES($1) && INDEX_OK($1, $2)" "SET_DOUBLE_ELEMENT($1, $2, #3)")
        (%f64vector-set! n "(word)$2 < HEADER_COUNT_FIX(HEADER_OF($1))" "SET_DOUBLE_ELEMENT($1, $2, #3)")
        (%set-f64-element! n #f "SET_DOUBLE_ELEMENT($1, $2, #3)")
        (symbol-value w "IS_SYMBOL($1) && SYMBOL_VALUE($1) != UNBOUND" "SYMBOL_VALUE($1)")
        (set-symbol-value! n "IS_SYMBOL($1)" "STORE(SYMBOL_VALUE($1), $2)")
        (symbol-bound? t "IS_SYMBOL($1)" "SYMBOL_VALUE($1) != UNBOUND")
        (symbol-name w "IS_SYMBOL($1)" "SYMBOL_NAME($1)") (symbol-hash w "IS_SYMBOL($1)" "SYMBOL_HASH($1)")
        (%record? t #f "IS_RECORD($1) && RECORD_TYPE($1) == $2")
        (void w #f "VOID") (eof-object w #f "EOFVAL")
        (%thread w #f "vm.thread") (%set-thread! n #f "__atomic_store_n(&vm.thread, $1, __ATOMIC_RELAXED)")
        (%record-ref-flonum d #f "RECORD_DOUBLE($1, UNFIX($2))")
        (%record-set-flonum! n #f "SET_RECORD_DOUBLE($1, UNFIX($2), #3)")
        (%record-cas! t #f "RECORD_CAS($1, UNFIX($2), $3, $4)") (%record-word-cas! t #f "RECORD_CAS($1, UNFIX($2), $3, $4)")
        (%hold! n #f "HOLD()") (%let-go! n #f "LET_GO(HELD)")
        (%dynamic w #f "vm.dynamic") (%set-dynamic! n #f "vm.dynamic = $1")
        (%note-caller! n #f "NOTE_CALLER($1)")
        (cell-ref w #f "CELL_VALUE($1)") (cell-set! n #f "STORE(CELL_VALUE($1), $2)")
        (self w #f "self")
        (%stopped? t #f "$1 == STOPPED")

        ;; Words, in low-level procedures
        (%word+ w #f "$1 + $2") (%word- w #f "$1 - $2") (%word* w #f "$1 * $2")
        (%word-quotient w #f "WORD_QUOTIENT($1, $2)") (%word-remainder w #f "WORD_REMAINDER($1, $2)")
        (%word-and w #f "$1 & $2") (%word-or w #f "$1 | $2") (%word-xor w #f "$1 ^ $2")
        (%word-shift-left w #f "(word)$1 << $2") (%word-shift-right w #f "WORD_SHIFT_RIGHT($1, $2)")
        (unsigned-shift-right w #f "(word)$1 >> $2") (unsigned< t #f "(word)$1 < (word)$2")
        (%word= t #f "$1 == $2") (%word< t #f "(sword)$1 < (sword)$2") (%word> t #f "(sword)$1 > (sword)$2")
        (%word<= t #f "(sword)$1 <= (sword)$2") (%word>= t #f "(sword)$1 >= (sword)$2")
        (word->double d #f "(double)(sword)$1") (double->word w #f "(word)(sword)#1")
        (value->word w #f "$1") (word->value w #f "$1")
        (count-leading-zeros w #f "(word)__builtin_clzl($1)") (count-trailing-zeros w #f "(word)__builtin_ctzl($1)")
        (wide* w #f "(wide)(word)$1 * (word)$2") (word->wide w #f "(wide)(word)$1") ; (word), as -1 is an int in C
        (%wide+ w #f "$1 + $2") (%wide- w #f "$1 - $2") (%wide+word w #f "$1 + (word)$2") (%wide-word w #f "$1 - (word)$2")
        (%wide-shift-left w #f "$1 << $2") (%wide-shift-right w #f "$1 >> $2") (%wide< t #f "$1 < $2") (low-word w #f "(word)$1") (high-word w #f "(word)($1 >> 64)")
        (%wide-quotient w #f "(word)($1 / (word)$2)")
        (load w #f "WORD_AT($1)") (store! n #f "WORD_AT($1) = $2") (store-value! n #f "WORD_AT($1) = $2")
        (load-byte w #f "BYTE_AT_ADDRESS($1)") (store-byte! n #f "BYTE_AT_ADDRESS($1) = $2")
        (load-double d #f "DOUBLE_AT($1)") (store-double! n #f "DOUBLE_AT($1) = #2")
        (copy-bytes! n #f "memmove((void *)$1, (void *)$2, $3)")))
    t))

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
(define (memv-char? c) (or (char=? c #\$) (char=? c #\#)))

;; For the generational collector (docs/GENERATIONS.md), generated code marks the place where it stores a pointer: STORE in vm.h. If we
;; know that the value, the last argument, is none, there is another macro for it. bin/tower sets TOWER_GC for all processes of a compilation.
(define generational? #f)
(define (choose-collector!)
  (set! generational? (equal? (environment-variable "TOWER_GC") "generational"))
  (if generational? (table-set! op-templates 'store-value! '(n #f "STORE_VALUE_AT($1, $2)"))))
(define (store-template template args)
  (if (not (and generational? (string-prefix? "STORE(" template))) template
      (let* ((v (last args)) (n (string-length template)) (place (substring template 6 (- n 3))) (value (substring template (- n 2) n)))
        (cond ((no-pointer? v) (string-append "STORE_UNMARKED(" place "$" value))
              ((and (record? v) (flonum-var? v)) (string-append "STORE_DOUBLE(" place "#" value))
              (else template)))))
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

;; By zero, or too large?
(define (blame-division-c op a b)
  (string-append "QUOTIENT_OVERFLOWS(" (atom-c a) ", " (atom-c b) ") ? " (constant-c 'overflow) " : " (constant-c op)))

;; The operation as the program knows it, for error messages.
(define (blame-c op args)
  (case op
    ((%vector-ref) (constant-c 'vector-ref))
    ((%byte-ref) (constant-c 'byte-ref))
    ((%vector-set!) (constant-c 'vector-set!))
    ((%f64vector-ref) (constant-c 'f64vector-ref))
    ((%f64vector-store! %f64vector-set!) (constant-c 'f64vector-set!))
    ((%byte-set!) (constant-c 'byte-set!))
    ((quotient) (blame-division-c op (car args) (cadr args)))
    ((symbol-value)
     (string-append "IS_SYMBOL(" (atom-c (car args)) ") ? " (constant-c 'unbound) " : " (constant-c op)))
    (else (constant-c op))))

(define (emit-check op check args)
  (if (memq op '(symbol-value set-symbol-value! symbol-bound?)) (keep! (and (not (record? (car args))) (cadr (car args)))))
  (if check
      (emit "    if (UNLIKELY(!(" (fill check args) "))) "
            (trap-c (blame-c op args) (atom-c (car args)) (if (pair? (cdr args)) (atom-c (cadr args)) "FALSE")) ";\n")))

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
                           (blame-division-c op a b)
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

;; Emit code for x = s; x may be #f.
(define (emit-op x s)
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
      (emit "    word " name "; " (if current-stop "WITH_HP(" "") "OBJECT(" name ", " kind ", " n ")" (if current-stop ")" "") ";")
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
          (emit-check op (cadr e) args)
          (if (eq? (car e) 'n)
              (emit "    " (fill (store-template (caddr e) args) args) ";\n")
              (result (car e) (fill (caddr e) args)))))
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
       ((leaf-op? s) (result 'w (leaf-call-c (car args) (cdr args))))
       (else
        (case op
          ((cons) (let ((r (if x (var-c x) (string-append "r" (number->string (next-temporary))))))
                    (emit "    word " r "; " (if current-stop "WITH_HP(" "") "CONS(" r ", " (atom-c (car args)) ", " (atom-c (cadr args)) ")"
                          (if current-stop ")" "") ";\n")))
          ((%open-pair) (let ((r (if x (var-c x) (string-append "r" (number->string (next-temporary))))))
                          (emit "    word " r "; " (if current-stop "WITH_HP(" "") "CONS(" r ", " (atom-c (car args)) ", vm.open_end)" (if current-stop ")" "") ";\n")))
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
(define (condition-c s)
  (cond ((atom? s) (string-append (atom-c s) " != FALSE"))
        ((assq (car s) comparison-ops) (emit-comparison s))
        (else
         (let ((e (table-ref op-templates (car s) #f)))
           (emit-check (car s) (cadr e) (cdr s))
           (fill (caddr e) (cdr s))))))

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

;; ---- Segments --------------------------------------------------------------------------------------

;; Segments still to be generated for the current procedure: (name kind variables body)
(define pending '())
(define requested '())                   ; those that come after them, latest first
(define this-procedure "")               ; C name
(define return-points '())               ; ((call credit . name) ...): identity of a call -> its return segment
(define segment-count 0)
(define label-segments '())              ; ((label . name) ...) already requested
(define label-code '())                  ; ((label loop? params . body) ...) of all labels seen
(define (know-label! l loop? params body)
  (set! label-code (cons (cons l (cons loop? (cons params body))) label-code)))
(define inline-labels '())               ; ((label . used?) ...): C labels in the current function

(define debug-entries '())               ; rows of the code table: (named info saved)
(define (info-with line)
  (if (not (assv line info-by-line))
      (set! info-by-line (cons (cons line (image-object! (image-info c-image) 2 (append this-description (list (info-constant! line)))))
                               info-by-line)))
  (cdr (assv line info-by-line)))
(define (add-debug-entry! name vars line origin)
  (define info (data-word-c (origin-data origin line)))
  (set! debug-entries (cons (list (new-named name #f) info (data-word-c (info-constant! (map names-in-frame vars)))) debug-entries)))
;; Of a pack: ((name . place in the closure) ...), which `%saved-variables' in lib/debug.scm knows
(define (names-in-frame v)
  (if (pack? v) (append-map (lambda (e) (if (eq? (cadr e) 'free) (list (cons (name-for-people (car e)) (caddr e))) '())) (pack-vars v))
      (name-for-people v)))
(define (fetch-captured! pack) (if pack (for-each (lambda (e) (emit-op (car e) (cdr e))) (pack-vars pack))))

(define usual-frame 32)                  ; words: see RESERVE in vm.h
(define credit #f)                       ; what is left for segments that are returned to; #f: this one has tested
(define (credit-behind t)                ; for the call t. Slow arithmetic always tests.
  (let ((frame (+ 1 (length (list-ref t 5)))))
    (if (or (not credit) (rarely-called? (caddr t))) frame (min frame credit))))

(define (new-segment suffix) (new-named (unique-name (string-append this-procedure "_" suffix)) #f))
(define (new-segment-name suffix) (need! (new-segment suffix)))      ; a procedure is never divided: it needs a declaration only here

;; Space: at most how many words does a segment take, on the heap and on the
;; stack? If that is 0 it needs no space test. (For procedures, see `place-tests'.)
(define (segment-cost t)
  (case (car t)
    ((let) (+ (operation-cost (cadr t) (caddr t)) (segment-cost (cadddr t))))
    ((do) (+ (operation-cost #f (cadr t)) (segment-cost (caddr t))))
    ((call) (if (untested-call? t) 0 (- (call-cost t) (if heap-only? (+ 1 (length (list-ref t 5))) 0))))
    ((tail) (+ (passing (length (caddr t))) (boxes (caddr t))))
    ((return) (boxes (cdr t)))
    ((goto) (+ (passing (+ (length (cddr t)) (length (label-info (cadr t))))) (boxes (cddr t)) (boxes (label-info (cadr t)))))
    ((if) (+ (operation-cost #f (cadr t)) (max (segment-cost (caddr t)) (segment-cost (cadddr t)))))
    ((join) (+ (cost-after (cadr t) (cadddr t)) (segment-cost (list-ref t 4))))
    ((loop) (+ (passing (+ (length (cadddr t)) (length (label-info (cadr t)))))
               (boxes (cadddr t)) (boxes (caddr t)) (boxes (label-info (cadr t))) (segment-cost (list-ref t 4))))
    (else 0)))
(define (call-cost t) (+ 1 (length (list-ref t 5)) (passing (length (cadddr t))) (boxes (cadddr t)) (boxes (list-ref t 5))))
(define (untested-call? t) (and (rarely-called? (caddr t)) (<= (call-cost t) free-space)))
(define join-costs (make-table))         ; id of a label -> cost, which we need for each segment before it
(define join-heaps (make-table))         ; the same without frames
(define (cost-after j code)
  (let ((known (if heap-only? join-heaps join-costs)))
    (or (table-ref known (label-id j) #f)
        (let ((cost (segment-cost code))) (table-set! known (label-id j) cost) cost))))
(define heap-only? #f)                   ; do not count the frames of calls?
(define (segment-heap t) (set! heap-only? #t) (let ((n (segment-cost t))) (set! heap-only? #f) n))

;; If the segment we jump to has no space, it saves its arguments in a frame. The
;; reserve allows for 255 of them.
(define (passing n) (if (<= n max-arguments) 0 n))
(define max-arguments 255)               ; MAX_ARGS in vm.h
(define max-passed 4000)                 ; MAX_PASSED

;; A segment that is returned to needs no test either if it takes no more on the heap than its credit, and has a
;; frame of usual size. The credit is what the frame it pops gives back (its size is the length of vars: the return
;; address replaces the result). For what the heap gets, the stack must give up as much, or else the space would shrink
;; with each return from a deep recursion. But frames take turns at the same place: however many calls a procedure
;; makes one after the other, all it takes on the stack is its largest frame. So the reserve allows for one such frame
;; (`usual-frame'), and we need not ask again before each. A segment that relied on its credit passes on what is left
;; of it to those behind its own calls: together they must get along with the smallest of these frames. Behind a test
;; the count starts afresh. Such a segment cannot be part of a cycle without a test: somebody must push the first frame
;; each time, starting from the entry of a procedure, which tests before that.
;;
;; Chez Scheme, too, tests once in a procedure for all frames of usual size: M. Flatt and R. K. Dybvig, Compiler and
;; Runtime Support for Continuation Marks, PLDI 2020. There heap and stack are apart, so it needs no credit.
;;
;; Nor does a call of slow arithmetic count, unless its frame is very large: it is rare, and the usual path shall not
;; pay for it. The procedure that is called tests instead, always. Until then we have taken at most twice
;; `free-space', which the reserve allows for.
;;
;; The test of a procedure is where it is needed: `(do (%test) ...)' in its body. A way through it that takes no
;; space and just returns makes none; so procedures whose usual case is that return at once. If the test fails,
;; the procedure starts again with its arguments. So nothing may have happened before it that one could notice:
;; only operations without effect, that allocate nothing. And there must be a test in every cycle of calls, or
;; other threads could wait forever. A cycle pushes frames, or consists of tail calls: both are behind a test, or
;; call slow arithmetic, which makes one. (Procedures of the runtime just return, except for apply.) `check-tests' in ir-check.scm proves this of the result.
;;
;; Inspired by Chez Scheme (R. K. Dybvig and others), which tests only on the ways that make a call: seen in the code that
;; version 10.4.1 generates. OCaml 5 leaves the test out of leaf functions with small frames: K. C. Sivaramakrishnan
;; and others, Retrofitting Effect Handlers onto OCaml, PLDI 2021, section 5.2.
;;
;; Two kinds of procedures test first of all: those with a rest parameter, as its list was allocated relying on it,
;; and slow arithmetic, as its callers did not test (see above).
(define (tests-first? label rest?)
  (or rest? (table-has? clauses-with-rest label) (rarely-called? (list 'known label))))
(define (place-tests body)
  (define (test t) (list 'do '(%test) t))
  (define (finish kind t) (if (eq? kind 'needed) (test t) t))
  ;; k gets what t is, and t with tests inside: `never' needs any, or it is `needed' before t, or they are `inside'.
  (define (place t k)
    (define (after s rest rebuild)
      (place rest (lambda (kind new)
                    (cond ((or (eq? kind 'needed) (> (operation-cost #f s) 0)) (k 'needed t))
                          ((eq? kind 'never) (k 'never t))
                          ((repeatable? s) (k 'inside (rebuild new)))
                          (else (k 'needed t))))))
    (define (just-returns? . costs) (if (every (lambda (n) (= n 0)) costs) (k 'never t) (k 'needed t)))
    (case (car t)
      ((let) (if (> (operation-cost (cadr t) (caddr t)) 0) (k 'needed t)
                 (after (caddr t) (cadddr t) (lambda (new) (cons 'let (cons (cadr t) (cons (caddr t) (cons new (cddddr t)))))))))
      ((do) (after (cadr t) (caddr t) (lambda (new) (cons 'do (cons (cadr t) (cons new (cdddr t)))))))
      ((if)
       (place (caddr t)
              (lambda (kind1 yes)
                (place (cadddr t)
                       (lambda (kind2 no)
                         (cond ((or (> (operation-cost #f (cadr t)) 0) (and (eq? kind1 'needed) (eq? kind2 'needed))) (k 'needed t))
                               ((and (eq? kind1 'never) (eq? kind2 'never)) (k 'never t))
                               ((repeatable? (cadr t))
                                (k 'inside (cons 'if (cons (cadr t) (cons (finish kind1 yes) (cons (finish kind2 no) (cddddr t)))))))
                               (else (k 'needed t))))))))
      ((join)                            ; if all ways to it only decide something, the test can be behind it
       (place (cadddr t)
              (lambda (kind1 after)
                (place (list-ref t 4)
                       (lambda (kind2 body)
                         (cond ((and (eq? kind2 'inside) (leaf-attempt? (list-ref t 4)))
                                (k 'inside (list 'join (cadr t) (caddr t) (finish kind1 after) body)))
                               ((not (eq? kind2 'never)) (k 'needed t))
                               ((eq? kind1 'never) (k 'never t))
                               ((only-decides? (list-ref t 4))
                                (k 'inside (list 'join (cadr t) (caddr t) (finish kind1 after) (list-ref t 4))))
                               (else (k 'needed t))))))))
      ((loop) (place (list-ref t 4) (lambda (kind _) (k (if (and (eq? kind 'never) (= (segment-cost t) 0)) 'never 'needed) t))))   ; it tests itself
      ((return) (just-returns? (segment-cost t)))
      ((goto) (just-returns? (boxes (cddr t))))
      ((tail) (if (tests-or-returns? (cadr t)) (just-returns? (segment-cost t)) (k 'needed t)))
      ((call) (k (if (untested-call? t) 'never 'needed) t))
      (else (k 'needed t))))
  (place body finish))
;; Does this procedure make a test, or return, before it calls anything? That of %trap, which is called as if a primitive
;; had failed (`emit-call'), is shown by check-tests like that of all others: so it must not count on this for itself.
(define (tests-or-returns? f)
  (and (pair? f) (eq? (car f) 'known)
       (or (rarely-called? f) (eq? (cadr f) '%trap) (and (not (eq? (cadr f) 'apply)) (runtime-procedure? (cadr f))))))
(define (only-decides? t)
  (case (car t)
    ((let) (and (repeatable? (caddr t)) (only-decides? (cadddr t))))
    ((do) (and (repeatable? (cadr t)) (only-decides? (caddr t))))
    ((if) (and (repeatable? (cadr t)) (only-decides? (caddr t)) (only-decides? (cadddr t))))
    ((join) (and (only-decides? (cadddr t)) (only-decides? (list-ref t 4))))
    ((goto return) #t)
    (else #f)))
(define (repeatable? s)                  ; can s be done twice without anybody noticing? (%line and %blame! are for us)
  (or (atom? s) (memq (car s) '(free self global %global cell-ref %line %blame!)) (op-flag? (car s) 'pure) (op-flag? (car s) 'fails)))

(define (operation-cost x s)             ; for x = s
  (define (result) (if (and x (flonum-var? x)) 0 2))
  (cond ((atom? s) (boxes (list s)))
        ((op-flag? (car s) 'test) (if (or (arithmetic? (car s)) (flonum-op? (car s))) 0 (boxes (cdr s))))
        ((eq? (car s) '%flcomplex) 3)
        ((or (arithmetic? (car s)) (flonum-op? (car s))) (result))
        ((find-host-function (car s)) => (lambda (f) (+ (boxes (cdr s)) (host-call-words f))))
        (else (+ (boxes (stored-as-words s))
                 (case (car s)
                   ((cons cell %open-pair) 2)
                   ((closure) (closure-size s))
                   ((vector %record %record-with-flonums %ratio) (length s))
                   ((%note-caller!) 2)
                   (else (if (op-flag? (car s) 'alloc) (result) 0)))))))

;; The operands of s that it needs as words, not as doubles.
(define (stored-as-words s)
  (case (car s)
    ((%record-set-flonum! %f64vector-store! %f64vector-set! %set-f64-element!) (list-head (cdr s) 2))
    ((%record-with-flonums) (list-head (cddr s) (- (length (cddr s)) (cadr (cadr s)))))
    (else (cdr s))))

;; A flonum held as a C double becomes a word again where it is stored or
;; passed. If its exponent is extreme, this takes a box: 2 words.
(define (boxes atoms)
  (fold-left (lambda (n a) (if (and (var? a) (flonum-var? a)) (+ n 2) n)) 0 atoms))

;; What the space tests of the current segment must ask for. All of them, also
;; those of loops, use the total: any code of the segment may come next.
(define extra-space 0)
(define free-space 240)                  ; needs no asking: see RESERVE in vm.h
(define (set-extra-space! cost) (set! extra-space (if (<= cost free-space) 0 cost)))

;; Does going around a loop use space? What it takes to leave it does not count:
;; the test at the start of the segment has made sure of that. targets: the labels
;; from this loop inwards, with their parameters. A double that is passed to one
;; that is a word may need a box.
(define (iteration-allocates? t targets)
  (define (allocates? t) (iteration-allocates? t targets))
  (define (boxes-for? params args)
    (any (lambda (m) (and (not (flonum-var? (car m))) (> (boxes (cdr m)) 0))) (map list params args)))
  (case (car t)
    ((let) (or (> (operation-cost (cadr t) (caddr t)) 0) (allocates? (cadddr t))))
    ((do) (or (> (operation-cost #f (cadr t)) 0) (allocates? (caddr t))))
    ((if) (or (> (operation-cost #f (cadr t)) 0) (allocates? (caddr t)) (allocates? (cadddr t))))
    ((goto) (let ((target (assq (cadr t) targets))) (and target (boxes-for? (cdr target) (cddr t)))))
    ((join) (or (allocates? (cadddr t))
                (iteration-allocates? (list-ref t 4) (cons (cons (cadr t) (caddr t)) targets))))
    ((loop) (or (boxes-for? (caddr t) (cadddr t))
                (iteration-allocates? (list-ref t 4) (cons (cons (cadr t) (caddr t)) targets))))
    (else #f)))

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

;; Arithmetic on numbers of any size is, most of the time, on small ones, and done in line;
;; calls of these procedures are for the others. A segment is rare if it is only reached by
;; returning from one of them, or from a call that is made because a leaf has met such a case (`rare-fallback?'). Then what follows a join point is not repeated there, but
;; jumped to. If it were, a sequence of n operations would take n^2 / 2 times the code of one.
(define rare? #f)                        ; is the current segment rare?
;; In a segment that is returned to from a call made because a leaf has stopped, or from a rare one, leaves are not tried. So it has no
;; more than what comes before the next call: the rest is in the segment of that. With leaves, each has all that follows, and n calls
;; make n^2 / 2 times the C. Such a segment is rare too, unless the call is in a loop: leaves that often stop are called there
;; (bench/real/squeeze.scm: 1% more instructions without the copies). See `rarity' in `return-segment'.
(define plain-calls? #f)
;; So would n `cond's in one body that call something: after each call, a segment goes on at a join
;; point. It repeats what follows, which GCC can then compile knowing what has happened before: a loop
;; that starts there is faster. But if the segments of a procedure have repeated many operations
;; together, each one repeats only some more, and then jumps, unless little is left. The segments with
;; which procedures and loops start are written only once, and have all. docs/PERFORMANCE.md says how
;; these numbers were chosen.
(define freely-repeated 1000)            ; operations, in a procedure
(define most-repeated 25)                ; after that, in a segment
(define little 10)
(define repeated #f)                     ; operations in this segment so far, or #f: they do not matter
(define repeated-before 0)               ; in the other segments of this procedure
(define (repeat? j code)                 ; what follows join point j
  (or (memq j leaf-joins)                ; there is little of it: see leaves.scm
      (not (or rare? (and repeated (> repeated most-repeated) (> (+ repeated-before repeated) freely-repeated)
                          (more-than? little code (+ little 1)))))))
(define (more-than? n t call) (< (left-of n t call) 0))      ; does this tail expression have more than n operations?
(define (left-of n t call)               ; n less its operations, or something below 0. A call or loop counts as so many.
  (define (left n t)
    (if (< n 0) n
        (case (car t)
          ((let) (left (- n 1) (cadddr t)))
          ((do) (left (- n 1) (caddr t)))
          ((if) (left (left (- n 1) (caddr t)) (cadddr t)))
          ((join) (left (left n (cadddr t)) (list-ref t 4)))
          ((loop call) (left (- n call) (list-ref t 4)))
          (else (- n 1)))))
  (left n t))
(define (rarely-called? f)
  (and (pair? f) (eq? (car f) 'known)
       (let ((name (symbol->string (cadr f))))
         (or (string-prefix? "%exact" name) (string-prefix? "exact:" name)))))

(define (generate-segments!)
  (if (and (null? pending) (pair? requested)) (begin (set! pending (reverse requested)) (set! requested '())))
  (if (pair? pending)
      (let ((s (car pending)))
        (set! pending (cdr pending))
        (set! inline-labels '()) (set! copies '())
        (match s
          ((name kind vars body is-rare?)
           (set! rare? (eq? is-rare? #t))     ; or 'fallback: see `plain-calls?'
           (set! plain-calls? (and is-rare? (eq? kind 'return)))
           (set! copies? (and (not rare?) (not count-tests?)))
           (set! this-segment name) (set! frame-again? #f) (set! polled? #f)
           (set! known-procedures '())
           (set! repeated-before (+ repeated-before (or repeated 0)))
           (set! repeated (if (memq kind '(return join)) 0 #f))
           (emit "\nSEGMENT(" name ") {\n")
           (set! credit #f)
           (set! emit-test! void)        ; tests inside the body are for the first segment: the others make theirs at the start
           (set! blamed (place-c this-info)) (set! blamed-first blamed)
           (case kind
             ((entry tested-entry join)
              (enter-with vars)
              (let ((cost (segment-cost body)))
                (set-extra-space! cost)
                (set! emit-test! (lambda () (emit-entry-poll name vars #f (eq? kind 'join)) (set! known-entry name)))
                (if (or (eq? kind 'tested-entry) (and (eq? kind 'join) (> cost 0))) (emit-test!))
                (if (eq? kind 'join) (set! emit-test! void)))
              (emit-with-copies vars body))
             ((loop)                     ; body: (label params . code)
              (enter-with vars)
              (set-extra-space! (segment-cost (cddr body)))
              (emit-entry-poll name vars (label-line (car body)) #t)
              (own-label! (car body))
              (emit-copies vars (emitted (lambda () (emit-loop-body (car body) (cadr body) (cddr body))))))
             ((return)                   ; vars: (result . saved), body: (credit known . code)
              (if (car vars)
                  (emit "    " (declare-c (car vars)) " = " (if (flonum-var? (car vars)) "flonum_value(a1)" "a1") ";\n"))
              (set! known-procedures (cadr body))
              (let ((cost (segment-cost (cddr body))) (left (- (car body) (segment-heap (cddr body)))))
                (set-extra-space! cost)
                (set! credit (and (>= left 0) (or (<= cost usual-frame) (<= cost (car body))) left))
                (set! given-credit (and credit (car body)))
                (cond ((= cost 0) #f)
                      (credit (emit "    UNTESTED_RETURN(" cost ");\n"))
                      (else (set! polled? #t) (emit "    POLL_RETURN(" extra-space ");\n"))))
              (set! still-saved (unchanged-in (cddr body) (cdr vars)))
              (let loop ((l (cdr vars)) (i 1))
                (cond ((null? l) #f)
                      ((pack? (car l)) (emit "    self = SAVED(" i ");\n") (fetch-captured! (car l)) (loop (cdr l) (+ i 1)))
                      (else
                       (emit "    " (declare-c (car l)) " = "
                             (if (flonum-var? (car l)) "flonum_value(" "(") "SAVED(" i "));\n")
                       (loop (cdr l) (+ i 1)))))
              (let ((code (emitted (lambda ()
                                     (emit "    POP_FRAME(" (length (cdr vars)) ");\n")
                                     (emit-with-copies vars (cddr body))))))
                (if (and frame-again? (not still-saved)) (emit "    word returned_to = sp[0];\n"))
                (emit code))))
           (emit "}\n") (forget-labels!)))
        (generate-segments!))))

;; A turn of a loop that calls something would be two segments: the one that the call returns to would jump to that of the loop, with all
;; variables in registers and `vm.more', and this would push the same frame again. Instead, the segment has a copy of the body of the loop: behind its
;; own code, with a label, so that it is there once for all ways that lead to it; and the same for what follows a join. The next call of the
;; same procedure at the same place returns to this very segment: so a turn is one segment. Its frame is where the last one was: gcc sees that a variable that has not changed
;; is there already (which is why the test for interrupts must not look like something that changes memory: vm.h).
;;
;; The test: a loop needs one in each turn. If a turn allocates nothing, and its frames have the usual size, it is enough to look
;; for interrupts, as the frames take turns at the same place (see `usual-frame'). Else it tests for space, and the credit starts afresh.
(define copies? #f)                      ; may this segment have any?
(define copies '())                      ; labels of those not yet written, the last one first
(define freely-copied 1000)              ; operations, in a procedure
(define freely-copied-in-library 150)
(define left-to-copy 0)
(define (copy? l code)
  (let ((left (- left-to-copy (segment-size code))))
    (and copies? (>= left 0)
         (begin (set! left-to-copy left) #t))))
;; Can a copy of this body do without a test for space?
(define (needs-no-space? body loop?)
  (let ((cost (segment-cost body)))
    (and (= (segment-heap body) 0) (<= cost usual-frame) (or (not credit) (and (<= cost credit) (or (not loop?) (= credit given-credit)))))))
;; If l can be copied into this segment, it will be: then it is one of inline-labels.
(define (copy-label? l)
  (and (not low-level?) (copy? l (cddr (cdr (assq l label-code))))
       (begin (own-label! l)
              (set! copies (cons l copies))
              (set! inline-labels (append inline-labels (list (cons l #t))))
              #t)))
;; A procedure that calls itself and then goes on by itself, as (begin (walk (car t)) (walk (cdr t))), is a loop for the segments behind
;; the first call: this label stands for all of the body. The loop's own segment is the first of the procedure, which is as before. If the body
;; takes space, that is better: it tests only on the ways that need it (`place-tests').
(define self-label #f)
(define self-procedure #f)               ; (known label)
(define self-segment #f)
(define (know-self! label segment params body)
  (set! self-label (new-label 'again #f))
  (set! self-procedure (list 'known label))
  (set! self-segment segment)
  (set-label-info! self-label '())
  (set! label-segments (cons (cons self-label segment) label-segments))
  (know-label! self-label #t params body))
(define (segment-size t)                 ; operations of the segment, without what follows its calls
  (case (car t)
    ((let) (+ 1 (segment-size (cadddr t))))
    ((do) (+ 1 (segment-size (caddr t))))
    ((if) (+ 1 (segment-size (caddr t)) (segment-size (cadddr t))))
    ((join) (+ (segment-size (cadddr t)) (segment-size (list-ref t 4))))
    ((loop) (+ 1 (segment-size (list-ref t 4))))
    (else 1)))
(define (emit-with-copies vars t) (emit-copies vars (emitted (lambda () (emit-tail t)))))
(define (emit-copies vars code)          ; vars: those that the segment has declared; code: C, its own
  (define (declared-for l) (filter (lambda (p) (not (memq p vars))) (cadr (cdr (assq l label-code)))))
  (define given credit) (define known known-procedures)
  (let loop ((all '()) (texts '()))
    (if (pair? copies)
        (let ((l (car copies)))
          (set! copies (cdr copies))
          (set! credit given)
          ;; Those that are bound inside of a loop are others in the next turn.
          (set! known-procedures (filter (lambda (f) (memq f (label-info l))) known))
          (let ((text (emitted (lambda () (emit-copy l (cdr (assq l label-code)))))))
            (loop (cons l all) (cons text texts))))
        (begin
          (for-each (lambda (l) (for-each (lambda (p) (emit "    " (declare-c p) ";\n")) (declared-for l))) all)
          (emit (if (pair? all) "    {\n" "") code (if (pair? all) "    }\n" ""))
          (for-each emit (reverse texts))))))
(define (emit-copy l code)               ; code: (loop? params . body)
  (define body (cddr code))
  (define cost (segment-cost body))
  (define free? (needs-no-space? body (car code)))
  (emit "  " (label-c l) ":\n")
  (set-extra-space! cost)
  (if (not free?) (set! credit #f))
  (when (if free? (and (car code) (not (and polled? (once-in-segment? l)))) (> cost 0))
    (emit "    if (!" (if free? "NO_INTERRUPT" (string-append "SPACE_FOR(" (number->string extra-space) ")")) ") {\n")
    (jump-to-label-segment l (cadr code))
    (emit "    }\n"))
  (let ((before repeated))
    (set! repeated #f)
    (if (car code) (emit-rounds l (cadr code) body (lambda () (emit-tail body)))
        (begin (emit "    {\n") (emit-tail body) (emit "    }\n")))
    (set! repeated before)))
;; Can the copy of l be reached from itself without a call in between? If not, the test with which the segment has started is enough.
(define polled? #f)                      ; did it, with one that looks for interrupts?
(define (once-in-segment? l)
  (let ((again? #f))
    (for-each-here (lambda (t) (if (and (eq? (car t) 'goto) (eq? (cadr t) l)) (set! again? #t))) (cddr (cdr (assq l label-code))))
    (not again?)))
;; f gets all parts of tail expression t, and of the code of all labels that it can go to, without what follows calls: so all that a
;; segment with t may have.
(define (for-each-here f t)
  (let ((seen '()))
    (define (look t)
      (case (car t)
        ((let) (f t) (look (cadddr t)))
        ((do) (f t) (look (caddr t)))
        ((if) (f t) (look (caddr t)) (look (cadddr t)))
        ((join) (f t) (look (cadddr t)) (look (list-ref t 4)))
        ((loop) (f t) (look (list-ref t 4)))
        ((goto)
         (f t)
         (let ((code (and (not (memq (cadr t) seen)) (assq (cadr t) label-code))))      ; the others are in t
           (when code (set! seen (cons (cadr t) seen)) (look (cddr (cdr code))))))
        ((tail) (if (and self-label (equal? (cadr t) self-procedure)) (look (cons 'goto (cons self-label (caddr t)))) (f t)))
        (else (f t))))
    (look t)))
;; Those of vars, which a segment with the code t has found in its frame, that nothing in it changes. If it pushes the same frame again, they are
;; there already, as nothing is written to where it was; except by a host function, which can call us back: then #f.
(define (unchanged-in t vars)
  (define changed '())
  (define host? #f)
  (define (change! x) (set! changed (cons x changed)))
  (define (operation! s) (if (and (pair? s) (find-host-function (car s))) (set! host? #t)))
  (for-each-here (lambda (t)
                   (case (car t)
                     ((let) (change! (cadr t)) (operation! (caddr t)))
                     ((do if) (operation! (cadr t)))
                     ((join loop) (for-each change! (caddr t)))
                     ((goto) (let ((code (assq (cadr t) label-code)))
                               (if code (for-each (lambda (p a) (if (not (eq? p a)) (change! p))) (cadr (cdr code)) (cddr t)))))))
                 t)
  (and (not host?) (filter (lambda (v) (not (memq v changed))) vars)))
(define still-saved #f)                  ; for the current segment

(define given-credit #f)                 ; that of the segment, before its own code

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

(define this-segment "")
(define frame-again? #f)                 ; does it push again the frame that it has popped?
(define known-procedures '())            ; variables that hold procedures: they have been called already

;; What is known so after each call: ((call variable ...) ...)
(define called-before '())
(define (note-called! t known)
  (case (car t)
    ((let) (note-called! (cadddr t) known))
    ((do) (note-called! (caddr t) known))
    ((if) (note-called! (caddr t) known) (note-called! (cadddr t) known))
    ((join) (note-called! (cadddr t) known) (note-called! (list-ref t 4) known))
    ((loop) (note-called! (list-ref t 4) known))
    ((call) (let ((known (if (and (record? (caddr t)) (not (memq (caddr t) known))) (cons (caddr t) known) known)))
              (if (pair? known) (set! called-before (cons (cons t known) called-before)))
              (note-called! (list-ref t 4) known)))
    (else #f)))
(define (known-after t) (let ((e (assq t called-before))) (if e (cdr e) '())))

;; To record and replay runs, the tests that a program passes are counted: see REPLAY in
;; vm.h. Those of loops and joins are not, and need another name.
(define count-tests? #f)

;; If the test fails, the variables are saved in a frame (rt_retry in control.c):
;; name them, for debuggers. Only the first segment of a closure reads `self'.
(define closure? #f)                     ; has this procedure captured variables?
(define emit-test! #f)                   ; makes the test of the current segment
(define known-entry #f)                  ; it can be at several places, but the debugger needs to know it once
(define (emit-entry-poll name vars line label?)
  (define pack (pack-of vars))           ; in `self', not among the arguments
  (define arguments (if pack (remove pack? vars) vars))
  (if (not (eq? name known-entry)) (add-debug-entry! name (if pack (cons pack arguments) arguments) line '()))
  (emit "    " (if (and label? count-tests?) "LABEL_" ""))
  (let ((count (string-append (number->string (length arguments)) (if (or pack (and closure? (not label?))) " | WITH_SELF" ""))))
    (if (= extra-space 0)
        (emit "POLL(" name ", " count ");\n")
        (emit "POLL_MORE(" name ", " count ", " extra-space ");\n"))))

(define (request-segment! name kind vars body rare?)
  (set! requested (cons (list name kind vars body rare?) requested)))

;; The segment for a join or loop, for jumps from other segments. Its
;; variables: parameters, then whatever is live there.
(define (label-segment l)
  (let ((known (assq l label-segments)))
    (if known (cdr known)
        (let* ((code (cdr (assq l label-code))) (name (new-segment-name (label-c l))))
          (set! label-segments (cons (cons l name) label-segments))
          (request-segment! name (if (car code) 'loop 'join)
                            (append (cadr code) (label-info l))
                            (if (car code) (cons l (cdr code)) (cddr code))
                            (and rare? (not (car code))))
          name))))

(define (jump-to-label-segment l args)
  (emit-jump (label-segment l) (if (pack-of (label-info l)) "self" "UNUSED") (label-arguments l args)))
(define (label-arguments l args) (append (map atom-c args) (map atom-c (remove pack? (label-info l)))))      ; those that are not in `self'

;; ---- Tail expressions --------------------------------------------------------------------------------

(define (emit-tail t)
  (if repeated (set! repeated (+ repeated 1)))
  (case (car t)
    ((let) (cond ((and plain-calls? (leaf-attempt? t)) (emit-tail (caddr (cadddr t))))
                 (else
                  (if (not (and low-level? (becomes-expression? t)))
                      (let ((before (blame-origin! (cddddr t)))) (emit-op (cadr t) (caddr t)) (set! blamed before)))
                  (emit-tail (cadddr t)))))
    ((do)
     (cond ((eq? (car (cadr t)) '%blame!)  ; until the end of the segment, or of this branch
            (let ((before blamed))
              (set! blamed (atom-c (cadr (cadr t))))
              (emit-tail (caddr t))
              (set! blamed before)))
           ((eq? (car (cadr t)) '%line)
            (let ((where (cadr (cadr t)))) (set! next-call-line (and (constant? where) (cadr where))))
            (emit-tail (caddr t)))
           ((eq? (car (cadr t)) '%test) (emit-test!) (emit-tail (caddr t)))
           (else (let ((before (blame-origin! (cdddr t)))) (emit-op #f (cadr t)) (set! blamed before))
                 (emit-tail (caddr t)))))
    ((return) (if low-level? (emit-low-return (cadr t)) (emit "    RETURN(" (atom-c (cadr t)) ");\n")))
    ((if)
     (let loop ((t t) (start "    if ("))
       (let* ((before (blame-origin! (cddddr t))) (c (condition-c (cadr t))))
         (set! blamed before)
         (emit start c ") {\n") (emit-tail (caddr t)))
       (if (and low-level? (eq? (car (cadddr t)) 'if))      ; elsewhere, conditions can need statements
           (loop (cadddr t) "    } else if (")
           (begin (emit "    } else {\n") (emit-tail (cadddr t)) (emit "    }\n")))))
    ((tail)
     (if (and self-label (not (eq? this-segment self-segment)) (equal? (cadr t) self-procedure) (or (assq self-label inline-labels) (and (needs-no-space? (cddr (cdr (assq self-label label-code))) #t) (copy-label? self-label))))
         (emit-tail (cons 'goto (cons self-label (caddr t))))
         (let ((before (blame-origin! (cdddr t)))) (emit-call (cadr t) (caddr t)) (set! blamed before))))
    ((call)                              ; the frame says already who is to blame if this is no procedure, unless %blame! knows better
     (emit-frame t)
     (let ((before blamed)) (if (eq? blamed blamed-first) (set! blamed "FALSE")) (emit-call (caddr t) (cadddr t)) (set! blamed before)))
    ((join)
     (match t
       ((_ j params after body)
        (know-label! j #f params after)
        (let ((entry (cons j #f)))
          (set! inline-labels (cons entry inline-labels))
          (with-own-label j
            (lambda ()
              (for-each (lambda (p) (emit "    " (declare-c p) ";\n")) (needed params))
              (emit "    {\n") (emit-tail body) (emit "    }\n")
              (set! inline-labels (delete-entry entry inline-labels))
              (if (cdr entry)
                  (begin (emit "  " (label-c j) ":;\n")
                         (if (repeat? j after) (emit-tail after) (jump-to-label-segment j params))))))))))
    ((loop)
     (match t
       ((_ l params inits body)
        (know-label! l #t params body)
        (if (or rare? (and (loops-after-call? l body) (not (copy? l body))))
            (jump-to-label-segment l inits)
            (begin
              (for-each (lambda (p a) (emit "    " (declare-c p) " = " (as-variable p a) ";\n")) params inits)
              (with-own-label l (lambda () (emit-loop-body l params body))))))))
    ((goto)
     (let* ((l (cadr t)) (entry (assq l inline-labels)))
       (if (and (not entry) (copy-label? l)) (set! entry (assq l inline-labels)))
       (if entry
           (begin
             (set-cdr! entry #t)
             (assign-parallel (cadr (cdr (assq l label-code))) (cddr t))
             (emit "    goto " (round-label l) ";\n"))
           (jump-to-label-segment l (cddr t)))))))

(define (delete-entry entry l) (if (eq? (car l) entry) (cdr l) (cons (car l) (delete-entry entry (cdr l)))))

;; The first time around needs no test: the space it takes is part of segment-cost, for which the segment has
;; tested, or the loop around this one in this turn; and what comes before it is done only once. (When
;; the tests are counted, that would depend on whether we come from above or start again: see REPLAY in vm.h.)
(define (emit-loop-body l params body)
  (let ((entry (cons l #f)) (entered (string-append (label-c l) "_entered")))
    (set! inline-labels (cons entry inline-labels))
    (if (not (or low-level? count-tests?))
        (let ((plan (counted-loop l params body)))
          (if plan (emit-fast-rounds l params plan entered (string-append "goto " (label-c l) ";")))
          (emit "    goto " entered ";\n")))
    (emit "  " (label-c l) ":\n")
    ;; To let others run, leave this function and start again in the loop's own.
    (if (not low-level?)
        (begin
          (emit "    if (!" (if (iteration-allocates? body (list (cons l params))) (string-append "SPACE_FOR(" (number->string extra-space) ")") "NO_INTERRUPT")
                ") {\n")
          (jump-to-label-segment l params)
          (emit "    }\n")))
    (if (not (or low-level? count-tests?)) (emit "  " entered ":\n"))
    (emit-rounds l params body (lambda () (emit-tail body)))
    (set! inline-labels (delete-entry entry inline-labels))))

;; In a tiny loop, as in `assq', the test for interruptions is a sixth of the work. So its body is there several times, one after the
;; other, and only the last one goes back to the test. The other bodies end with a jump to the next: `next-round'.
;; Not if it allocates: the test is for the space of one round.
(define rounds-per-test 4)
(define tiny-loop 12)                    ; operations
(define next-round #f)                   ; (label . C label), or #f
(define (round-label l) (if (next-round? l) (cdr next-round) (label-c l)))
(define (next-round? l) (and next-round (eq? (car next-round) l)))
(define (emit-rounds l params body emit-body)   ; the body of loop l
  (define (tiny? t)
    (and (not (more-than? tiny-loop t (+ tiny-loop 1)))
         (not (some-part? (lambda (t) (memq (car t) '(join loop call))) t))
         (some-part? (lambda (t) (eq? (car t) 'goto)) t)))
  (let ((before repeated))
    (if (and (not low-level?) (not count-tests?) (not rare?) (tiny? body)
             (not (iteration-allocates? body (list (cons l params)))))
        (do ((k 2 (+ k 1))) ((> k rounds-per-test))
          (let ((next (string-append (label-c l) "_" (number->string k))))
            (set! next-round (cons l next))
            (emit "    {\n") (emit-body) (emit "    }\n  " next ":;\n"))))
    (set! next-round #f)
    (set! repeated before)
    (emit "    {\n") (emit-body) (emit "    }\n")))

;; Does some path of the loop go through a call before starting over? Then a segment of its own is where each
;; turn starts. Calls of slow arithmetic do not count: after these, one jumps to that segment, but the usual
;; turns are made where the loop was entered, with its variables in C variables.
(define (loops-after-call? l t)
  (let walk ((t t) (called #f))
    (case (car t)
      ((let) (walk (cadddr t) called))
      ((do) (walk (caddr t) called))
      ((call) (walk (list-ref t 4) (or called (usual-call? t))))
      ((if) (or (walk (caddr t) called) (walk (cadddr t) called)))
      ((join) (or (walk (list-ref t 4) called)
                  ;; Conservative: the join may be reached after a call.
                  (walk (cadddr t) (or called (contains-call? (list-ref t 4))))))
      ((loop) (walk (list-ref t 4) (or called (contains-call? (list-ref t 4)))))
      ((goto) (and called (eq? (cadr t) l)))
      (else #f))))
(define (usual-call? t) (and (eq? (car t) 'call) (not (rarely-called? (caddr t))) (not (leaf-fallback? (caddr t)))))
(define (contains-call? t) (some-part? usual-call? t))

;; Is (test? p) true for t or a tail expression p inside of it?
(define (some-part? test? t)
  (define (some? t) (some-part? test? t))
  (or (test? t)
      (case (car t)
        ((let) (some? (cadddr t)))
        ((do) (some? (caddr t)))
        ((call loop) (some? (list-ref t 4)))
        ((if) (or (some? (caddr t)) (some? (cadddr t))))
        ((join) (or (some? (cadddr t)) (some? (list-ref t 4))))
        (else #f))))

;; params = args, as if all at once.
(define (assign-parallel params args)
  (let* ((moves (filter (lambda (m) (not (or (eq? (car m) (cadr m)) (null? (needed (list (car m))))))) (map list params args)))
         (clash? (let loop ((l moves) (written '()))
                   (and (pair? l) (or (any (lambda (x) (memq x written)) (variables-read (cadr (car l))))
                                      (loop (cdr l) (cons (car (car l)) written)))))))
    (if clash?
        (begin
          (emit "    {")
          (for-each (lambda (m) (emit " " (declare-c (car m)) "_new = "
                                      (as-variable (car m) (cadr m)) ";")) moves)
          (for-each (lambda (m) (emit " " (var-c (car m)) " = " (var-c (car m)) "_new;")) moves)
          (emit " }\n"))
        (for-each (lambda (m) (emit "    " (var-c (car m)) " = " (as-variable (car m) (cadr m)) ";\n")) moves))))

;; ---- Calls ------------------------------------------------------------------------------------------------

;; Push the frame for (call x F args T live).
(define (emit-frame t)
  (let ((live (list-ref t 5)) (back (return-segment t)))
    (set! next-call-line #f)
    (let ((values (map atom-c live)))    ; flonums may be boxed: before moving sp
      (cond ((untested-call? t) (emit "    RARE_FRAME(" (length live) ", " back ");"))
            ((eq? back this-segment)
             (set! frame-again? #t)
             (emit "    " (if still-saved "SAME_FRAME(" "FRAME_AGAIN(") (length live) ", " back ");")
             (if still-saved (set! values (map (lambda (x v) (and (not (if (pack? x) (any pack? still-saved) (memq x still-saved))) v)) live values))))
            (else (emit "    FRAME(" (length live) ", " back ");")))
      (emit-saved values)
      (emit "\n"))))
(define (emit-saved values)
  (let loop ((l values) (i 1))
    (when (pair? l)
      (if (car l) (emit " SAVED(" i ") = " (car l) ";"))         ; #f: it is there
      (loop (cdr l) (+ i 1)))))
;; The name of the segment it returns to.
(define (return-segment t)
  (define left (credit-behind t))
  ;; If t is in several segments, one that it returns to may have counted on more than this one has left.
  (or (let find ((l return-points))
        (and (pair? l) (if (and (eq? (car (car l)) t) (<= (cadr (car l)) left)) (cddr (car l)) (find (cdr l)))))
      (let ((back (new-segment-name (string-append "r" (number->string (next-segment))))) (live (list-ref t 5)))
        (set! return-points (cons (cons t (cons left back)) return-points))
        (add-debug-entry! back live next-call-line (cdr (cdr (cddddr t))))
        (let* ((rest (list-ref t 4))
               (rarity (cond ((or (rarely-called? (caddr t)) (rare-fallback? (caddr t))) #t)
                             ((memq (caddr t) loop-fallbacks) 'fallback)
                             (else (leaf-fallback? (caddr t)))))
               (code (and (eq? (car rest) 'goto) (memq (cadr rest) leaf-joins) (cdr (assq (cadr rest) label-code)))))
          (if code                       ; the segment has what follows the join itself
              (request-segment! back 'return (cons (and (pair? (cadr code)) (car (cadr code))) live) (cons left (cons (known-after t) (cddr code))) rarity)
              (request-segment! back 'return (cons (cadr t) live) (cons left (cons (known-after t) rest)) rarity)))
        back)))
(define (next-segment) (set! segment-count (+ segment-count 1)) segment-count)

(define (emit-call f args)
  (let ((values (map atom-c args)))
    (cond ((equal? f '(known %trap))        ; with a frame that says where
           (emit "    " (apply trap-c values) ";\n"))
          ((equal? f '(known %exit-to))    ; its mark says where, if this is a tail call; so guards leave a trace
           (emit-jump (procedure-name '%exit-to) (blamed-c) values))
          ((and (pair? f) (eq? (car f) 'known))
           (emit-jump (procedure-name (cadr f)) (if (pair? (cddr f)) (atom-c (caddr f)) "UNUSED") values))
          (else
           (let* ((unchecked? (and (pair? f) (eq? (car f) 'unchecked))) (fc (atom-c (if unchecked? (cadr f) f))))
             (if (> (length args) max-arguments) (error "call with more than 255 arguments in" this-procedure))
             (let* ((n (length args)) (count (number->string n)) (few? (<= n max-taken)))
               (emit-more values)
               (when few?
                 (emit "    if (LIKELY(" (if (or unchecked? (memq f known-procedures)) "PROCEDURE_" "") "TAKES(" fc ", " count "))) ")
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

(define (low? p) (eq? (car p) 'low))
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
     (set! plain-calls? #f)
     (set! repeated #f)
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
         (let* ((e (table-ref op-templates (car s) #f)) (text (fill (caddr e) (cdr s))))
           (cond ((eq? (car e) 't) (string-append "BOOL(" text ")"))
                 ((and (memv (string-ref (caddr e) 0) '(#\$ #\# #\()) (not (string=? (caddr e) "$1"))) (string-append "(" text ")"))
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
       (set! return-points '())
       (set! label-segments '())
       (set! label-code '())
       (set! with-clauses '()) (set! clause? (table-has? clause-of label)) (set! captured-by-all (if clause? nfree 0))
       (set! rare? #f)
       (set! plain-calls? #f)
       (set! left-to-copy (if (let ((place (car (cadddr info)))) (and place (in-library? place))) freely-copied-in-library freely-copied))
       (table-clear! join-costs)
       (table-clear! join-heaps)
       (set! repeated #f)
       (set! repeated-before 0)
       (set! segment-count 0)
       (forget-local-names!)
       (emit "\n\n/* " (comment-text label (cadr info)) " */\n")
       (let ((clauses (table-ref clause-entries label #f)) (before debug-entries))
         (define (describe! e) (set! debug-entries (cons (list e (data-word-c this-info) "D_FALSE") debug-entries)))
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
    (if (tests-first? label rest?)
        (begin (set! called-before '()) (note-called! body '())
               (request-segment! (need! entry) 'tested-entry params body #f))
        (let ((tested (place-tests body)))
          (check-tests label tested)
          (set! called-before '()) (note-called! tested '())
          (request-segment! (need! entry) 'entry params tested #f)))
    (if direct                           ; it calls other direct functions, not leaves
        (emit-direct-procedure name label entry params closure? (annotate-live plain)))
    (if (and (not direct) (not rest?) (not closure?)) (know-self! label (need! entry) params body))
    (generate-segments!)
    (set! self-label #f)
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
    (when (pair? rows)
      (emit "\n" macro "(" (image-piece c-image) ") = {\n")
      (for-each (lambda (row) (emit "    {" (string-join row ", ") "},\n")) (reverse rows))
      (emit "};\n")))
  (emit-table "ROWS" (map (lambda (e) (cons (need! (car e)) (cdr e))) debug-entries))
  (emit-table "BINDINGS" (map (lambda (b) (map word-c b)) bindings))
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
  (set! debug-entries '()) (set! segment-count 0) (set! needs '())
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

;; The same as an initializer of a word of the static data, a `cell' of vm.h: without casts, for which GCC takes much memory.
(define (data-word-c w)
  (if (eq? (car w) 'pointer)
      (string-append (cadr (assq (array-name (cadddr w))
                                 (if (= (caddr w) 1) '((data "D_PAIR(") (info "D_IPAIR("))
                                     '((data "D_OBJECT(") (symbols "D_SYMBOL(") (names "D_NAME(") (info "D_INFO(")))))
                     (number->string (array-piece (cadddr w))) ", " (number->string (cadr w)) ")")
      (let ((c (word-c w)))
        (if (member c '("FALSE" "TRUE" "NIL" "VOID" "EOFVAL" "UNBOUND" "CLAUSES")) (string-append "D_" c) (string-append "{" c "}")))))
(define (emit-words a)                   ; four in a line
  (let loop ((i 0))
    (when (< i (array-size a))
      (if (= (remainder i 4) 0) (emit "\n    "))
      (emit (data-word-c (vector-ref (array-words a) i)) ", ")
      (loop (+ i 1)))))

;; linkage: nothing for a whole program. For code that is linked to a system with the
;; library (runtime/c/module.c): the name of this module; or if it is a program,
;; the list of the names of modules it needs, in the order in which they run.
(define (generate-c checked out . linkage)
  (define program (believed checked))    ; src/improve.scm: promises have served
  (reset-backend!)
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
  ;; None if steps are explored, or the tests of segments are a clock: see docs/REPLAY.md.
  (find-direct-procedures! (if (or steps? count-tests?) '() (remove low? (cddr program))))
  (find-leaves! (if (or steps? count-tests? (not leaves?)) '() (remove low? (cddr program))))
  (let* ((procs (remove low? (cddr program))) (labels (map cdr procs))
         (parts (code-parts (lambda () (emit-host-segments (if for-module? (used-host-functions program) host-functions)))
                            (append (if (divided?) (start-up-first procs) procs)
                                    (if for-module? '()
                                        (map (lambda (n) (list 'label n)) (remove (lambda (n) (assq n labels)) (table-keys (image-statics c-image))))))))
         (code (get-output-string c-out))
         (low (filter low? (cddr program)))
         (data (begin
                 (for-each note-low-procedure! low)
                 (with-needs (lambda () (emitted (lambda () (emit-data low linkage))))))))
    (define (emit-hashed needed data pieces)
      (define (text) (emit-part needed data code pieces))
      (if for-module?
          (let ((text (emitted text)))
            (set! part-hashes (cons (content-hash (string-append (host-prologue-c) text)) part-hashes))
            (emit text))
          (text)))
    (set! part-hashes '())
    (set! part-count (length parts))
    (set! c-out out)
    (emit "/* PARTS=" part-count ". Generated by the compiler. The macros are explained in runtime/c/vm.h. */\n"
          (host-prologue-c)
          (if generational? "#define GENERATIONAL 1\n" "") (if (divided?) "#define DIVIDED\n" "") "#include \"vm.h\"\n" (if (host-code-used?) "#include \"hostcall.h\"\n\n" "\n"))
    (if (not for-module?) (for-each (lambda (i) (emit "PIECE_DATA(" (+ i 1) ");\n")) (iota (image-piece c-image))))
    (if (= part-count 1)
        (emit-hashed (all-needed (append (car data) (append-map cadr (car parts)))) (cdr data) (car parts))
        (let ((parts (cons '() parts)) (needs (cons (car data) (map (lambda (p) (append-map cadr p)) parts))))      ; the first one has no code
          (for-each (lambda (i p needed)
                      (emit "\n#if IN_PART(" i ")\n")
                      (emit-hashed needed (if (= i 0) (cdr data) "") p)
                      (emit "\n#endif\n"))
                    (iota (length parts)) parts (map all-needed needs))))))

;; The part with the data. It has one external definition of each low-level procedure too, for the runtime.
(define (emit-data low linkage)
  (define (emit-array array)
    (when (or (> (array-size array) 0) for-module?)
      (emit "\n" (cadr (assq (array-name array) '((data "DATA(") (symbols "SYMBOLS(") (names "NAMES(") (info "INFO("))))
            (array-piece array) ") = {")
      (emit-words array)
      (emit (if for-module? "\n    0};\n" "\n    };\n"))))     ; its only array, never empty
  (define (place-is place array i) (emit "PLACE_IS(" (named-c place) ", " array ", " i ");\n"))
  (define (places-of-constants array)
    (for-each (lambda (e) (if (not (symbol? (cdr e))) (place-is (cdr e) (array-c array) (car e)))) (table->list (array-places array))))
  ;; In a module, a symbol that no code mentions is not there: `eval' in the host would not find these.
  (if for-module? (for-each (lambda (name) (image-symbol! c-image name)) kept-names))
  (if (and library-symbols (not for-module?))
      (let ((others (remove of-the-library? (table-keys (image-symbols c-image)))))
        (if (pair? others) (error "not from the source of the library, but from the compiler:" others))))
  (emit "\n")
  (if for-module? (emit "BYTES(data, 0);\n"))     ; elsewhere PIECE_DATA says so
  (for-each (lambda (p)
              (let* ((e (named-low-procedure (cadr p))) (prototype (named-declaration e)))
                (need! e)
                (emit "extern" (substring prototype 6 (string-length prototype)))))      ; not inline
            low)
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
  (for-each places-of-constants (image-arrays c-image)))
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
