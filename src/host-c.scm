;; The host interface for the C back end: see host.scm for what it is, and
;; runtime/c/hostcall.h for the macros used here.
;;
;; For (define-host (f (s string) (x int)) double (c "...")) we generate, in this order:
;;
;;   c_f_body      the text given, as the body of a C function with the parameters
;;                 as the program names them. (A name or expression is completed.)
;;   c_f           the same with parameters whose types need no declarations: a
;;                 string is an address and a length, all pointers are void *.
;;                 Often there is no difference, and so no separate c_f_body.
;;
;; These stand at the start of the file with whatever headers the program needs,
;; before our own: nothing there depends on how values are represented. Then:
;;
;;   a direct call     conversions and a call of c_f, in the middle of a segment
;;   other calls       a segment h_f, which checks the arguments, and a C function
;;                     call_f doing the conversions, the call, and what it takes
;;                     to block or be called back

(for-each (lambda (e) (table-set! op-templates (car e) (cdr e)))
  '((%host-set-type n "host_set_type(UNFIX($1), $2)")
    (%host-set-export n "host_set_export(UNFIX($1), $2)")
    (%host-watch n "host_watch($1)")))

;; What generate-c needs to know about a function: its C names.
(define-record c-function
  name          ; c_f
  id            ; c_f_id, the string that identifies it at run time
  segment       ; h_f, or #f if calls are direct
  separate?)    ; is there a c_f_body?

;; ---- Types ------------------------------------------------------------------------------

;; Integers: (name C-type lowest highest). The last two are C expressions, also
;; checked in our direction when the type is wider than a fixnum.
(define c-integers
  '((int "int" "INT_MIN" "INT_MAX") (unsigned "unsigned" "0" "UINT_MAX")
    (int8 "int8_t" "INT8_MIN" "INT8_MAX") (int16 "int16_t" "INT16_MIN" "INT16_MAX")
    (int32 "int32_t" "INT32_MIN" "INT32_MAX") (uint8 "uint8_t" "0" "UINT8_MAX")
    (uint16 "uint16_t" "0" "UINT16_MAX") (uint32 "uint32_t" "0" "UINT32_MAX")
    (long "long" "INT64_MIN" "INT64_MAX") (int64 "int64_t" "INT64_MIN" "INT64_MAX")
    (ssize "ssize_t" "INT64_MIN" "INT64_MAX")
    (size "size_t" "0" "INT64_MAX") (uint64 "uint64_t" "0" "INT64_MAX")))
(define (wide? base) (memq base '(long int64 ssize size uint64)))
(define (unsigned-type? base) (memq base '(size uint64)))

;; The type as the text of the program sees it.
(define (c-type type)
  (let ((base (type-base type)))
    (cond ((type-is? type 'ref) (string-append "const " (c-type (cadr type)) " *"))
          ((assq base c-integers) => cadr)
          ((find-host-type* base) => (lambda (t) (host-code-text (host-type-body t))))
          (else (case base
                  ((double) "double") ((float) "float") ((bool) "bool") ((char) "char") ((char32) "uint32_t")
                  ((string) "const char *") ((bytes) "const unsigned char *") ((buffer) "unsigned char *")
                  ((pointer) "void *") ((any) "uint64_t") ((void) "void")
                  (else (error "C type of" type)))))))

;; Needing no declarations.
(define (neutral-type type)
  (cond ((memq (type-base type) '(string bytes buffer)) "const void *")
        ((pointer-type? (type-base type)) "void *")
        (else (c-type type))))
(define (neutral? type) (or (scalar-type? type) (memq type '(void any pointer))))

(define (type-number type)
  (if (eq? (type-base type) 'pointer) 0 (host-type-number (find-host-type (type-base type)))))

;; ---- Text ----------------------------------------------------------------------------------

;; Run (thunk) and return what it emits.
(define (emitted thunk)
  (let ((saved c-out))
    (set! c-out (open-output-string))
    (thunk)
    (let ((s (get-output-string c-out))) (set! c-out saved) s)))

(define (c-string-literal s)
  (string-append "\"" (string-join (string-split (string-join (string-split s #\\) "\\\\") #\") "\\\"") "\""))

(define (line-directive code)            ; so that the C compiler's messages refer to the program
  (if (host-code-line code)
      (string-append "#line " (number->string (host-code-line code)) " " (c-string-literal (host-code-file code)) "\n")
      generated-line))
(define generated-line "#line 1 \"generated code\"\n")

;; The name of a parameter in C: foo-bar is foo_bar, and `if', which C keeps for itself, is if_.
(define c-keywords
  '("auto" "break" "case" "char" "const" "continue" "default" "do" "double" "else" "enum" "extern" "float" "for"
    "goto" "if" "inline" "int" "long" "register" "restrict" "return" "short" "signed" "sizeof" "static" "struct"
    "switch" "typedef" "union" "unsigned" "void" "volatile" "while" "bool" "true" "false" "nullptr" "asm" "typeof"))
(define (parameter-c name)
  (let ((c (c-name name)))
    (if (member c c-keywords) (string-append c "_") c)))

;; Is the text just a name, an expression, or statements?
(define (c-text-kind s)
  (let ((n (string-length s)))
    (define (every-char? ok?) (let loop ((i 0)) (or (= i n) (and (ok? (string-ref s i)) (loop (+ i 1))))))
    (cond ((and (> n 0) (not (char-numeric? (string-ref s 0)))
                (every-char? (lambda (c) (or (char-alphabetic? c) (char-numeric? c) (char=? c #\_)))))
           'name)
          (else
           (let loop ((i 0) (inside #f)) ; inside: the quote that will end this string or character
             (if (>= i n) 'expression
                 (let ((c (string-ref s i)))
                   (cond (inside (loop (+ i (if (char=? c #\\) 2 1)) (if (char=? c inside) #f inside)))
                         ((or (char=? c #\") (char=? c #\')) (loop (+ i 1) c))
                         ((char=? c #\;) 'statements)
                         (else (loop (+ i 1) #f))))))))))

;; "type name", for any kind of parameter. A list, as some become two.
(define (c-parameter name type)
  (let ((c (parameter-c name)) (base (type-base type)))
    (cond ((type-is? base 'function)
           (list (string-append (c-type (caddr base)) " (*" c ")(" (c-parameter-types (cadr base)) ")")))
          ((memq base '(bytes buffer)) (list (string-append (c-type type) c) (string-append "size_t " c "_length")))
          (else (list (string-append (c-type type) " " c))))))
(define (c-parameter-types types) (if (null? types) "void" (commas (map c-type types))))
(define (or-void l) (if (null? l) "void" (commas l)))

(define (result-list f) (if (type-is? (host-function-result f) 'list) (cdr (host-function-result f)) #f))

;; ---- The host's side: at the start of the file -------------------------------------------------

(define (prepare-host-function! f)
  (let* ((name (unique-name (string-append "c_" (c-name (host-function-name f))))) (direct? (direct-call? f))
         (types (cons (host-function-result f) (map cdr (host-function-params f)))))
    (set-host-function-target! f
      (make-c-function name (unique-name (string-append name "_id"))
                       (if direct? #f (unique-name (string-append "h_" (c-name (host-function-name f)))))
                       (not (every neutral? types))))))
(define (c-of f) (host-function-target f))

;; Parameters of c_f, as (type . name).
(define (neutral-parameters f)
  (append-map
   (lambda (p)
     (let ((c (parameter-c (car p))) (base (type-base (cdr p))))
       (cond ((memq base '(string bytes buffer))
              (list (cons "const void *" (string-append c "_at")) (cons "size_t " (string-append c "_length"))))
             ((type-is? base 'function) (list (cons "bool " (string-append c "_given"))))
             ((neutral? (cdr p)) (list (cons (string-append (c-type (cdr p)) " ") c)))
             (else (list (cons "void *" (string-append c "_at")))))))
   (host-function-params f)))
(define (neutral-result f)
  (cond ((result-list f) (string-append "struct " (c-function-name (c-of f)) "_results"))
        ((eq? (type-base (host-function-result f)) 'bytes) "struct host_bytes")
        (else (neutral-type (host-function-result f)))))
(define (neutral-prototype f)
  (string-append "HOST_FUNCTION " (neutral-result f) " " (c-function-name (c-of f)) "("
                 (or-void (map (lambda (p) (string-append (car p) (cdr p))) (neutral-parameters f))) ")"))

;; The text of the program as the body of a function. A name is a function to call,
;; unless it is that of a parameter.
(define (emit-body code result arguments constant?)
  (let* ((text (host-code-text code)) (kind (if (or constant? (member text arguments)) 'expression (c-text-kind text)))
         (expression (if (eq? kind 'name) (string-append text "(" (commas arguments) ")") text)))
    (emit "{\n" (line-directive code)
          (cond ((eq? kind 'statements) text)
                ((eq? result 'void) (string-append expression ";"))
                (else (string-append "return " expression ";")))
          "\n" generated-line "}\n")))

(define (emit-host-function f)
  (let* ((c (c-of f)) (name (c-function-name c)) (params (host-function-params f)) (result (host-function-result f))
         (results (or (result-list f) '()))
         (body (string-append name "_body"))
         (arguments (append-map (lambda (p)
                                  (let ((c (parameter-c (car p))))
                                    (if (memq (type-base (cdr p)) '(bytes buffer)) (list c (string-append c "_length")) (list c))))
                                params))
         (outputs (map (lambda (r) (parameter-c (car r))) results))
         (direct? (not (c-function-segment c))))
    (define (emit-text)
      (emit-body (host-function-body f) (if (pair? results) 'void result) (append arguments outputs)
                 (memq 'constant (host-function-flags f))))
    (emit "\n/* " (comment-text (host-function-name f) (map car params)) " */\nconst char " (c-function-id c) "[] = "
          (c-string-literal (symbol->string (host-function-name f))) ";\n")
    (for-each (lambda (p) (if (type-is? (type-base (cdr p)) 'function) (emit-callback f p))) params)
    (cond
     ((not (c-function-separate? c)) (emit (neutral-prototype f) "\n") (emit-text))
     (else
      (emit "static inline "
            (cond ((pair? results) "void") ((eq? (type-base result) 'bytes) "struct host_bytes") (else (c-type result)))
            " " body "("
            (or-void (append (append-map (lambda (p) (c-parameter (car p) (cdr p))) params)
                             (map (lambda (r o) (string-append (c-type (cadr r)) " *" o)) results outputs)))
            ")\n")
      (emit-text)
      ;; In a direct call, copies of strings are made here, on the C stack: this must not be inlined
      ;; into a segment. In others they are made by call_f, as the result may be a part of them.
      (if (and direct? (any (lambda (p) (eq? (type-base (cdr p)) 'string)) params)) (emit "__attribute__((noinline)) "))
      (emit (neutral-prototype f) "\n{\n")
      (for-each (lambda (p)
                  (if (eq? (type-base (cdr p)) 'string)
                      (let ((c (parameter-c (car p))))
                        (if direct?
                            (emit "    HOST_STRING(" c ", " c "_at, " c "_length);\n")
                            (emit "    const char *" c " = " c "_at;\n")))))
                params)
      (for-each (lambda (r o) (emit "    " (c-type (cadr r)) " " o " = 0;\n")) results outputs)
      (let ((call (string-append body "("
                    (commas (append
                      (append-map
                        (lambda (p)
                          (let* ((c (parameter-c (car p))) (at (string-append c "_at")) (base (type-base (cdr p))))
                            (cond ((memq base '(bytes buffer)) (list (string-append "(" (c-type base) ")" at) (string-append c "_length")))
                                  ((type-is? base 'function) (list (string-append c "_given ? " name "_" c " : 0")))
                                  ((or (eq? base 'string) (neutral? (cdr p))) (list c))
                                  (else (list (string-append "(" (c-type base) ")" at))))))
                        params)
                      (map (lambda (o) (string-append "&" o)) outputs)))
                    ")")))
        (cond ((pair? results)
               (emit "    " call ";\n    return (" (neutral-result f) "){ "
                     (commas (map (lambda (r o) (if (neutral? (cadr r)) o (string-append "(void *)" o))) results outputs)) " };\n"))
              ((eq? result 'void) (emit "    " call ";\n"))
              ((or (neutral? result) (eq? (type-base result) 'bytes)) (emit "    return " call ";\n"))
              (else (emit "    return (void *)" call ";\n"))))
      (emit "}\n")))))

;; ---- Callbacks ---------------------------------------------------------------------------------------

;; A C function that runs a procedure: argument number `index` of host function f...
(define (emit-callback f param)
  (let ((type (type-base (cdr param))))
    (emit-runner "static " (string-append (c-function-name (c-of f)) "_" (parameter-c (car param)))
                 (string-append (c-function-id (c-of f)))
                 (car param) (cadr type) (caddr type) (if-escape-value (cdddr type))
                 (list-index (lambda (p) (eq? p param)) (host-function-params f)) 0)))

;; ... or one made with define-for-host.
(define (export-prototype e)
  (string-append (c-type (car (host-export-result e))) " " (host-code-text (host-export-body e)) "("
                 (c-parameter-types (map cdr (host-export-params e))) ")"))
(define (emit-export e)
  (emit "\n/* " (comment-text (host-export-name e) (map car (host-export-params e))) " */\n")
  (emit-runner "" (host-code-text (host-export-body e))
               (c-string-literal (symbol->string (host-export-name e)))
               (host-export-name e) (map cdr (host-export-params e)) (car (host-export-result e))
               (if-escape-value (cdr (host-export-result e))) -1 (host-export-number e)))

(define (emit-runner linkage name id part params result escape index export)
  (let ((names (map (lambda (i) (string-append "a" (number->string (+ i 1)))) (iota (length params)))) (void? (eq? result 'void)))
    (emit linkage (c-type result) " " name "("
          (or-void (map (lambda (t n) (string-append (c-type t) " " n)) params names)) ")\n{\n"
          "    static const struct host_where where = { " id ", " (c-string-literal (symbol->string part)) ", "
          (c-string-literal (with-output-to-string (lambda () (display result)))) " };\n"
          "    struct host_callback c;\n")
    (if (not void?) (emit "    " (c-type result) " r = 0;\n"))
    (emit "    if (host_enter(&c, &where, " index ", " export ")) {\n")
    (for-each (lambda (t n) (emit "        " (pass-c t n) ";\n")) params names)
    (emit "        host_run(&c);\n")
    (if (not void?) (emit "        r = " (take-c result) ";\n"))
    (emit "    }\n    " (if void? "" "if (!") "host_leave(&c, " (if escape "true" "false") ")" (if void? ";\n" ""))
    (if (not void?)
        (emit ") return " (if escape (escape-c (car escape)) "0") ";\n    return r;\n"))
    (emit "}\n")))

(define (escape-c value)
  (cond ((fixnum? value) (number->string value)) ((flonum? value) (double-c value)) ((eq? value #t) "1") (else "0")))

(define (pass-c type name)
  (let* ((ref? (type-is? type 'ref)) (base (type-base type)) (maybe (if (type-has? type 'maybe) ", true)" ", false)"))
         (value (if ref? (string-append "*" name) name)))
    (cond ((unsigned-type? base) (string-append "host_pass_unsigned(&c, " value ")"))
          ((assq base c-integers) (string-append "host_pass_int(&c, " value ")"))
          ((pointer-type? base)
           (string-append "host_pass_pointer(&c, (const void *)" name ", " (number->string (type-number base)) maybe))
          (else (case base
                  ((double float) (string-append "host_pass_double(&c, " value ")"))
                  ((bool) (string-append "host_pass_bool(&c, " value ")"))
                  ((char) (string-append "host_pass_char(&c, (unsigned char)" value ")"))
                  ((char32) (string-append "host_pass_char(&c, " value ")"))
                  ((string) (string-append "host_pass_string(&c, " name maybe))
                  (else (error "cannot pass" type)))))))

(define (take-c type)
  (let ((base (type-base type)))
    (cond ((assq base c-integers) =>
           (lambda (e) (string-append "host_take_int(&c, " (caddr e) ", " (cadddr e) ")")))
          ((pointer-type? base)
           (string-append "host_take_pointer(&c, " (number->string (type-number base))
                          (if (type-has? type 'maybe) ", true)" ", false)")))
          (else (case base
                  ((double float) "host_take_double(&c)")
                  ((bool) "host_take_bool(&c)")
                  ((char) "host_take_char(&c, 255)")
                  ((char32) "host_take_char(&c, 0x10FFFF)")
                  (else (error "cannot take" type)))))))

;; ---- The start of the file ---------------------------------------------------------------------------------

(define (release-name t) (string-append "host_release_" (number->string (host-type-number t))))

;; In a program in several parts, all host code is in part 0, as it may contain
;; variables; the others know only the prototypes, and calls are not inlined.
(define (host-prologue-c)
  (if (not (host-code-used?))
      (link-comment)
      (string-append (link-comment)
       (emitted
        (lambda ()
          (let ((functions (reverse emitted-host-functions)) (types (reverse host-types)))
            (emit "#define _GNU_SOURCE 1\n#include \"host.h\"\n\n#define HOST_FUNCTION " (if (= part-count 1) "static inline" "extern") "\n\n")
            (for-each (lambda (f)
                        (if (result-list f)
                            (emit (neutral-result f) " {"
                                  (string-append* (map (lambda (r) (string-append " " (neutral-type (cadr r)) " " (parameter-c (car r)) ";"))
                                                       (result-list f)))
                                  " };\n"))
                        (emit (neutral-prototype f) ";\nextern const char " (c-function-id (c-of f)) "[];\n"))
                      functions)
            (for-each (lambda (t) (if (host-type-release t) (emit "void " (release-name t) "(void *);\n"))) types)
            (emit "\n#if !defined(PART) || PART == 0\n")
            (if (or (or native-module? (pair? module-objects))        ; it has the declarations of the libraries, but not all that they are for
                    (any (lambda (f) (any (lambda (t) (eq? t 'any)) (cons (host-function-result f) (map cdr (host-function-params f)))))
                         functions))
                (emit "#include \"word.h\"\n"))
            (for-each (lambda (d) (emit (line-directive d) (host-code-text d) "\n")) (reverse host-declarations))
            (emit generated-line)
            (for-each (lambda (e) (emit (export-prototype e) ";\n")) (reverse host-exports))
            (for-each (lambda (t)
                        (if (host-type-release t)
                            (begin
                              (emit "\nvoid " (release-name t) "(void *it_at)\n{\n    " (c-type (host-type-name t)) " it = it_at;\n")
                              (emit-body (host-type-release t) 'void '("it") #f)
                              (emit "}\n"))))
                      types)
            (for-each emit-export (reverse host-exports))
            (for-each emit-host-function functions)
            (emit "#endif\n\n")))))))

;; For bin/tower: what to give to the C compiler and linker.
(define (link-comment)
  (if (null? host-links) ""
      (string-append "/* LINK=" (string-join (reverse host-links) " ") " */\n")))

;; ---- Our side: conversions ------------------------------------------------------------------------------------

(define (next-name) (string-append "h" (number->string (next-temporary))))

;; For the message if it crashes
(define (calling-c f)
  (let* ((code (host-function-body f)) (line (host-code-line code)))
    (string-append "HOST_CALLING("
                   (c-string-literal (string-append (symbol->string (host-function-name f)) " (" (host-code-file code)
                                                    (if line (string-append ":" (number->string line)) "") ")"))
                   ");\n")))

;; For error messages: #(procedure part type), as a constant.
(define (where-c f part type)
  (constant-c (vector (host-function-name f) part type)))

;; Is the word w (a C variable) acceptable as an argument of this type? #f if anything is.
(define (check-c type w)
  (let* ((base (type-base type))
         (check
          (cond ((assq base c-integers) => (lambda (e) (string-append "HOST_IS_INT(" w ", " (caddr e) ", " (cadddr e) ")")))
                ((pointer-type? base) (string-append "host_is(" w ", " (number->string (type-number base)) ")"))
                ((type-is? base 'function) (string-append "IS_CLOSURE(" w ")"))
                (else (case base
                        ((double float) (string-append "HOST_IS_DOUBLE(" w ")"))
                        ((char) (string-append "HOST_IS_CHAR(" w ", 255)"))
                        ((char32) (string-append "IS_CHAR(" w ")"))
                        ((string) (string-append "HOST_IS_STRING(" w ")"))
                        ((bytes buffer) (string-append "IS_STRING(" w ")"))
                        (else #f))))))
    (if (and check (type-has? type 'maybe)) (string-append "(" w " == FALSE || " check ")") check)))

;; An acceptable word as arguments of c_f: a list of C expressions.
(define (convert-c type w)
  (let ((base (type-base type)))
    (cond ((assq base c-integers) => (lambda (e) (list (string-append "(" (cadr e) ")UNFIX(" w ")"))))
          ((type-has? type 'consumed) (list (string-append "host_consume(" w ")")))
          ((pointer-type? base) (list (string-append "host_address(" w ")")))
          ((type-is? base 'function) (list (string-append w " != FALSE")))
          (else (case base
                  ((double float) (list (string-append "host_double(" w ")")))
                  ((bool) (list (string-append w " != FALSE")))
                  ((char char32) (list (string-append "CHAR_CODE(" w ")")))
                  ((string bytes buffer) (list (string-append "host_bytes_of(" w ")") (string-append "host_length_of(" w ")")))
                  (else (list w)))))))

;; The value of a result, held by the C variable c: (kind . expression) as in
;; op-templates, after emitting what must come first. fail: from a trap's
;; operation and value to a C statement that does not go on.
(define (emit-result f part type c fail)
  (let ((base (type-base type)))
    (define (check ok op value)
      (emit "    if (UNLIKELY(!(" ok "))) " (fail (constant-c op) value (where-c f part type)) ";\n"))
    (cond ((eq? type 'void) (cons 'w "VOID"))
          ((assq base c-integers)
           (if (wide? base)
               (check (if (unsigned-type? base)
                          (string-append c " <= (uint64_t)FIX_MAX")
                          (string-append c " >= FIX_MIN && " c " <= FIX_MAX"))
                      'host-overflow (string-append "flonum_encode((double)" c ")")))
           (cons 'w (string-append "FIX(" c ")")))
          ((pointer-type? base)
           (let ((v (next-name)) (maybe? (type-has? type 'maybe)) (t (find-host-type base)))
             (if (not maybe?) (check c 'host-null "FALSE"))
             (emit "    word " v " = FALSE;\n    if (" c ") { " v " = HOST_VALUE(" c ", " (type-number base) ");"
                   (if (and t (host-type-release t) (not (type-has? type 'borrowed)))
                       (string-append " host_manage(" v ", " (release-name t) ");")
                       "")
                   " }\n")
             (cons 'w v)))
          (else (case base
                  ((double float) (cons 'd c))
                  ((bool) (cons 't c))
                  ((char) (cons 'w (string-append "MAKE_CHAR((unsigned char)" c ")")))
                  ((char32) (cons 'w (string-append "MAKE_CHAR(" c ")")))
                  (else (cons 'w c)))))))

(define (as-word value)
  (case (car value)
    ((d) (string-append "FLO(" (cdr value) ")"))
    ((t) (string-append "BOOL(" (cdr value) ")"))
    (else (cdr value))))

;; The same for all results of f: the C variable c holds what c_f returned.
(define (emit-results f c fail)
  (if (not (result-list f))
      (emit-result f 'result (host-function-result f) c fail)
      (let* ((words (map (lambda (r)
                           (let ((w (next-name)))
                             (let ((value (emit-result f (car r) (cadr r) (string-append c "." (parameter-c (car r))) fail)))
                               (emit "    word " w " = " (as-word value) ";\n"))
                             w))
                         (result-list f)))
             (l (next-name)))
        (emit "    word " l " = NIL;\n")
        (for-each (lambda (w) (emit "    CONS(" l ", " w ", " l ");\n")) (reverse words))
        (cons 'w l))))

;; Words of memory a direct call may need, including boxes for its arguments.
(define (host-call-words f)
  (define (words type)
    (let ((base (type-base type)))
      (cond ((memq base '(double float)) 2) ((pointer-type? base) 3) (else 0))))
  (+ (* 2 (length (host-function-params f)))
     (if (result-list f)
         (fold-left (lambda (n r) (+ n 2 (words (cadr r)))) 0 (result-list f))
         (words (host-function-result f)))))

;; ---- Direct calls -----------------------------------------------------------------------------------------------

;; Emit a call in the middle of a segment; args are atoms. Returns (kind . expression).
(define (emit-host-call f args)
  (define (fail op value where) (trap-c op value where))
  (define (double? a)
    (if (record? a) (flonum-var? a) (and (eq? (car a) 'quote) (flonum? (cadr a)))))
  (let* ((converted
          (map (lambda (p a)
                 (let ((type (cdr p)))
                   (if (and (memq type '(double float)) (double? a))
                       (lambda () (list (atom-double-c a)))
                       (let* ((w (next-name)) (check (check-c type w)))
                         (emit "    word " w " = " (atom-c a) ";\n")
                         (if check
                             (emit "    if (UNLIKELY(!" check ")) "
                                   (trap-c (constant-c 'host-argument) w (where-c f (car p) type)) ";\n"))
                         (lambda () (convert-c type w))))))
               (host-function-params f) args))
         (call (string-append (c-function-name (c-of f)) "(" (commas (append-map (lambda (convert) (convert)) converted)) ")"))
         (c (next-name)))
    (if (not (memq 'constant (host-function-flags f))) (emit "    " (calling-c f)))
    (if (eq? (host-function-result f) 'void)
        (begin (emit "    " call ";\n") (cons 'w "VOID"))
        (begin (emit "    " (neutral-result f) " " c " = " call ";\n")
               (emit-results f c fail)))))

;; ---- Other calls -----------------------------------------------------------------------------------------------------

;; The functions for which we generate code. All those of a program, so that the C
;; compiler finds all mistakes; but in a module for the REPL, only those it uses.
(define emitted-host-functions '())
(define (used-host-functions program)
  (let ((used (make-table)))
    (let walk ((x program))
      (cond ((pair? x) (walk (car x)) (walk (cdr x)))
            ((symbol? x) (if (find-host-function x) (table-set! used x #t)))))
    (filter (lambda (f) (table-ref used (host-function-op f) #f)) host-functions)))

;; Called before any code is generated.
(define (emit-host-segments functions)
  (set! emitted-host-functions functions)
  (for-each
   (lambda (f)
     (prepare-host-function! f)
     (if (c-function-segment (c-of f)) (emit-host-segment f)))
   (reverse functions)))

(define (emit-host-segment f)
  (let* ((segment (c-function-segment (c-of f))) (params (host-function-params f)) (n (length params))
         (flags (host-function-flags f)) (guarded? (blocks-or-calls-back? flags)) (calls-back? (memq 'calls-back flags))
         (indices (iota n)) (types (map cdr params)) (result (host-function-result f)) (base (type-base result))
         (call (string-append "call_" segment)))
    (define (numbered prefix) (lambda (i) (string-append prefix (number->string i))))
    (define (value i) (string-append "value[" (number->string i) "]"))
    (define (bytes? type) (memq (type-base type) '(string bytes buffer)))
    (define (fail op v where) (string-append "{ result = host_fail(" op ", " v ", " where "); goto failed; }"))
    (table-set! procedure-names (host-function-op f) (new-named segment #f))
    (set! this-procedure (procedure-name (host-function-op f)))
    (set! place-count 0)
    (set! temporary-counter 0)
    (set! this-info (info-constant! (vector (host-function-name f) (map car params) '() #f)))
    (set! blamed '())

    ;; The call. While it blocks we may not look at our values, so all conversions come first.
    (emit "\n\n/* " (comment-text (host-function-name f) (map car params)) " */\n"
          "static __attribute__((noinline)) word " call "(" (or-void (map (lambda (i) (string-append "word " ((numbered "x") i))) indices)) ")\n{\n"
          "    word value[" (max n 1) "] = { " (commas (if (= n 0) '("0") (map (numbered "x") indices))) " }, result = UNBOUND;\n")
    (emit "    " (calling-c f))
    (if guarded?
        (emit "    struct host_call h;\n    host_begin(&h, " (c-function-id (c-of f)) ", value, " n ", "
              (string-join (append (if (memq 'blocking flags) '("HOST_BLOCKS") '()) (if calls-back? '("HOST_CALLS_BACK") '())) " | ")
              ");\n"))
    (let ((arguments
           (append-map (lambda (l) l) (map
            (lambda (i type)
              (cond ((bytes? type)
                     (let* ((pin ((numbered "pin") i))
                            (place (if guarded? (list (string-append pin ".at") (string-append pin ".length")) (convert-c type (value i)))))
                       (if guarded? (emit "    struct host_pin " pin " = host_pin(" (value i) ");\n"))
                       (cond ((eq? (type-base type) 'string)
                              (emit "    HOST_STRING(" ((numbered "s") i) ", " (commas place) ");\n")
                              (list ((numbered "s") i) (cadr place)))
                             (else place))))
                    (else
                     (emit "    " (if (type-is? (type-base type) 'function) "bool" (neutral-type type)) " " ((numbered "a") i) " = "
                           (car (convert-c type (value i))) ";\n")
                     (list ((numbered "a") i)))))
            indices types))))
      (if calls-back? (emit "    if (_setjmp(h.back) == 0) {\n"))
      (if guarded? (emit "    host_go(&h);\n"))
      (emit "    " (if (eq? result 'void) "" (string-append (neutral-result f) " r = "))
            (c-function-name (c-of f)) "(" (commas arguments) ");\n")
      (if guarded? (emit "    host_back(&h);\n    if (h.escape) goto failed;\n")))
    (cond ((memq base '(string bytes))
           (let ((at (if (eq? base 'string) "r" "r.at")) (length (if (eq? base 'string) "strlen(r)" "r.length"))
                 (owned (if (type-has? result 'owned) ", 1)" ", 0)")))
             (emit "    if (" at ") result = host_take_string(" at ", " length owned ";\n    else "
                   (if (type-has? result 'maybe) "result = FALSE"
                       (fail (constant-c 'host-null) "FALSE" (where-c f 'result result)))
                   ";\n")))
          (else
           (emit "    HOST_REGISTERS();\n")
           (emit "    result = " (as-word (emit-results f "r" fail)) ";\n    vm.hp = hp;\n")))
    (if calls-back? (emit "    }\n"))
    (emit "failed:\n")
    (if guarded?
        (begin
          (for-each (lambda (i type)
                      (if (bytes? type)
                          (emit "    host_unpin(&" ((numbered "pin") i) ", " (value i) ", "
                                (if (eq? (type-base type) 'buffer) "1" "0") ");\n")))
                    indices types)
          (emit "    return host_end(&h, result);\n}\n"))
        (emit "    return result;\n}\n"))

    ;; The segment.
    (if (> n max-taken) (emit "CHECKED(" segment ", " n ")\n"))
    (emit "SEGMENT(" segment ") {\n    POLL(" segment ", " n ");\n")
    (for-each (lambda (i type name)
                (let* ((x ((numbered "x") i)) (check (check-c type x)))
                  (emit "    word " x " = " (if (< i register-args) ((numbered "a") (+ i 1)) (string-append "MORE(" (number->string (+ i 1)) ")")) ";\n")
                  (if check
                      (emit "    if (UNLIKELY(!" check ")) "
                            (trap-c (constant-c 'host-argument) x (where-c f name type)) ";\n"))))
              indices types (map car params))
    (if calls-back?
        (emit "    if (UNLIKELY(!HOST_DEPTH_OK)) " (trap-c (constant-c 'host-depth) "FALSE" "FALSE") ";\n"))
    (emit "    HOST_SEGMENT(" call "(" (commas (map (numbered "x") indices)) "));\n}\n")))

;; ---- Structures ----------------------------------------------------------------------------------------------------------

;; What (define-host-struct name (c "struct s") (field type [(c "expression")]) ...) stands for.
;; fields: (name type expression or #f). A pointer in a structure may be null, and is not ours.
(define (host-struct-forms name struct fields)
  (define (place f) (string-append "it->" (or (caddr f) (parameter-c (car f)))))
  (define (type f) (if (scalar-type? (cadr f)) (cadr f) (list 'maybe (cadr f))))
  (define (result f)
    (cond ((scalar-type? (cadr f)) (cadr f))
          ((eq? (cadr f) 'pointer) '(maybe pointer))
          (else (list 'maybe (list 'borrowed (cadr f))))))
  `((define-host-type ,(theirs name) (c ,(string-append struct " *")) (release (c "free")))
    (define-host (,(theirs (symbol-append 'make- name)) ,@(map (lambda (f) (list (car f) (type f))) fields)) ,name
      (c ,(string-append struct " *it = calloc(1, sizeof *it);")
         ,(string-append "if (it) { "
                         (string-append* (map (lambda (f) (string-append (place f) " = " (parameter-c (car f)) "; ")) fields))
                         "}")
         "return it;"))
    ,@(append-map
       (lambda (f)
         `((define-host (,(theirs (symbol-append name '- (car f))) (it ,name)) ,(result f) (c ,(place f)))
           (define-host (,(theirs (symbol-append 'set- name '- (car f) '!)) (it ,name) (value ,(type f))) void
             (c ,(string-append (place f) " = value;")))))
       fields)))
