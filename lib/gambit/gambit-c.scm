;;; gambit-c.scm -- part of gambit-syntax.sld: c-declare, c-define-type, c-lambda, c-initialize and ##c-code of Gambit as the forms of (tower host),
;;; see docs/HOST.md. What Gambit's macros mean for our values is in the text below. All modules of a program come into one file of C, one after the other:
;;; so a type has its name for all of them, and a static function or a macro that another module has, too, is renamed.
(define-for-syntax gambit.h
  "/* gambit.h -- the macros that C code in Gerbil programs uses (Gambit's include/gambit.h.in, Marc Feeley), for the values of Tower: runtime/c/word.h.
   Integers there are fixnums, strings of bytes are bytevectors, and what is a pointer to the data of an object is so only until something is allocated. */
#include <errno.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
typedef word ___SCMOBJ;
typedef uint64_t ___U64;
typedef sword ___WORD;
typedef unsigned char ___U8;
typedef int64_t ___S64;
typedef double ___F64;
#define ___FIX(n) FIX(n)
#define ___INT(w) UNFIX(w)
#define ___FIXNUMP(w) IS_FIXNUM(w)
#define ___CAST(type, x) ((type)(x))
/* An s64vector is a record of its kind and a bytevector, see gambit-vectors.scm. */
#define ___BODY_AS(w, tag) ((void *)(IS_RECORD(w) ? STRING_BYTES(RECORD_REF(w, 2)) : STRING_BYTES(w)))
#define ___tSUBTYPED 1
#define ___U8VECTORSIZE(w) STRING_LENGTH(w)
#define ___U8VECTORLENGTH(w) FIX(STRING_LENGTH(w))
#define ___F64UNBOX(w) flonum_value(w)
#define ___F64BOX(x) (x)          /* the procedure has a result of type double then */
/* An element of an f64vector, whose doubles are behind its header. The index is a fixnum object, the value a double. */
#define ___F64VECTORREF(v, i) (((double *)STRING_BYTES(v))[UNFIX(i)])
#define ___F64VECTORSET(v, i, x) (((double *)STRING_BYTES(v))[UNFIX(i)] = (x))
#define ___FOREIGN_PTR_FIELD(w) ((void *)UNFIX(IS_FIXNUM(w) ? (w) : RECORD_REF(w, 1)))      /* a number is the address itself */
#define ___FAL FALSE
/* A foreign object is a record whose type descriptor is of type #t, see lib/host.scm. Of the subtypes of Gambit's objects only that one is told apart. */
#define ___sFOREIGN 18
#define ___SUBTYPED_HEADER(w) (w)
#define ___HD_SUBTYPE(w) (IS_RECORD(w) && IS_RECORD(RECORD_TYPE(w)) && RECORD_TYPE(RECORD_TYPE(w)) == TRUE ? ___sFOREIGN : 0)
#define ___TRU TRUE
#define ___VOID VOID
#define ___CHR(c) ((word)(c) << 8 | CHAR_BYTE)
#define ___NO_ERR 0
#define ___EXT(name) name
#define ___release_scmobj(x) ((void)(x))
#if __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__
#define ___LITTLE_ENDIAN 1
#else
#define ___BIG_ENDIAN 1
#endif
static void ___no_release(void *p) { (void)p; }   /* foreign-release! is allowed for all types */
/* A list of strings comes as their bytes, each with a 0 at its end; here is the array that C wants, with a null pointer after the last. It is
   not on the stack: the body is inlined into procedures that make tail calls, which gcc can't with an array of unknown size there. */
static inline void ___free_strings(char ***strings) { free(*strings); }
#define ___STRINGS(name, bytes, size) \\
    size_t name##_n = 0; for (size_t i = 0; i < size; i++) name##_n += !bytes[i]; \\
    char **name __attribute__((cleanup(___free_strings))) = malloc((name##_n + 1) * sizeof *name); if (!name) abort(); \\
    { char *p = (char *)bytes; for (size_t i = 0; i < name##_n; i++) { name[i] = p; p += strlen(p) + 1; } } name[name##_n] = 0
")

(define-for-syntax ffi-types '())        ; ((name . C type) ...) of c-define-type
(define-for-syntax ffi-declared '())     ; the texts of c-declare
(define-for-syntax ffi-functions '())    ; ((name . module) ...), static ones
(define-for-syntax ffi-renamed '())      ; ((name . new name) ...), in the module that is being expanded
(define-for-syntax ffi-module 0)
(define-for-syntax ffi-count 0)
(define-for-syntax ffi-header? #f)
(define-for-syntax ffi-next (r7:lambda () (set! ffi-count (+ ffi-count 1)) ffi-count))
(define-for-syntax ffi-header            ; before the first C of the program
  (r7:lambda () (if ffi-header? '() (begin (set! ffi-header? #t) (list (with-syntax ((text gambit.h)) #'(host-declare (c text))))))))

;; ---- C as text ----
(define-for-syntax word-char? (r7:lambda (c) (or (char-alphabetic? c) (char-numeric? c) (char=? c #\_))))
(define-for-syntax map-words             ; (f word) takes the place of each identifier or number
  (r7:lambda (f text)
    (let ((n (string-length text)) (out (open-output-string)))
      (let loop ((i 0))
        (if (< i n)
            (if (word-char? (string-ref text i))
                (let end ((j (+ i 1)))
                  (if (and (< j n) (word-char? (string-ref text j))) (end (+ j 1))
                      (begin (write-string (f (substring text i j)) out) (loop j))))
                (begin (write-char (string-ref text i) out) (loop (+ i 1))))
            (get-output-string out))))))
(define-for-syntax renamed
  (r7:lambda (text)
    (if (null? ffi-renamed) text
        (map-words (r7:lambda (w) (let ((p (assoc w ffi-renamed))) (if p (cdr p) w))) text))))
(define-for-syntax contains?
  (r7:lambda (text part)
    (let ((n (string-length text)) (m (string-length part)))
      (let loop ((i 0)) (and (<= (+ i m) n) (or (string=? (substring text i (+ i m)) part) (loop (+ i 1))))))))
(define-for-syntax lines
  (r7:lambda (text)
    (let loop ((i (- (string-length text) 1)) (end (string-length text)) (out '()))
      (cond ((< i 0) (cons (substring text 0 end) out))
            ((char=? (string-ref text i) #\newline) (loop (- i 1) i (cons (substring text (+ i 1) end) out)))
            (else (loop (- i 1) end out))))))
(define-for-syntax skip-blanks (r7:lambda (s i) (if (and (< i (string-length s)) (char-whitespace? (string-ref s i))) (skip-blanks s (+ i 1)) i)))
(define-for-syntax word-at               ; the identifier that begins at i, or ""
  (r7:lambda (s i) (let end ((j i)) (if (and (< j (string-length s)) (word-char? (string-ref s j))) (end (+ j 1)) (substring s i j)))))
(define-for-syntax defined-macro         ; of a line `#define name', the name, if it begins with a small letter; or #f
  (r7:lambda (line)
    (let ((i (skip-blanks line 0)))
      (and (< i (string-length line)) (char=? (string-ref line i) #\#)
           (let ((j (skip-blanks line (+ i 1))))
             (and (string=? (word-at line j) "define")
                  (let ((name (word-at line (skip-blanks line (+ j 6)))))
                    (and (> (string-length name) 0) (char-lower-case? (string-ref name 0)) name))))))))
(define-for-syntax static-function       ; of text from `static' on, the name of the function that is defined there, or #f
  (r7:lambda (s)
    (let ((n (string-length s)))
      (let head ((i 6) (name #f))
        (cond ((= i n) #f)
              ((memv (string-ref s i) '(#\; #\{ #\} #\=)) #f)
              ((char=? (string-ref s i) #\()
               (and name
                    (let body ((j (+ i 1)) (last #\())
                      (cond ((= j n) #f)
                            ((char=? (string-ref s j) #\{) (and (char=? last #\)) name))
                            ((memv (string-ref s j) '(#\; #\})) #f)
                            (else (body (+ j 1) (if (char-whitespace? (string-ref s j)) last (string-ref s j))))))))
              ((word-char? (string-ref s i)) (let ((w (word-at s i))) (head (+ i (string-length w)) w)))
              (else (head (+ i 1) name)))))))
(define-for-syntax directive              ; of a line `#word name', (word . name); or #f
  (r7:lambda (line)
    (let ((i (skip-blanks line 0)))
      (and (< i (string-length line)) (char=? (string-ref line i) #\#)
           (let* ((j (skip-blanks line (+ i 1))) (word (word-at line j)))
             (cons word (word-at line (skip-blanks line (+ j (string-length word))))))))))
(define-for-syntax blank-or-comment?
  (r7:lambda (line)
    (let ((i (skip-blanks line 0)))
      (or (= i (string-length line)) (and (< (+ i 1) (string-length line)) (char=? (string-ref line i) #\/) (memv (string-ref line (+ i 1)) '(#\/ #\*)))))))
(define-for-syntax include-guarded?       ; is all of the text between `#ifndef X' `#define X' and the `#endif' that ends it?
  (r7:lambda (text)
    (let before ((l (lines text)) (guard #f) (depth 0))
      (and (pair? l)
           (let* ((d (directive (car l))) (word (if d (car d) "")))
             (cond ((= depth 0) (cond ((string=? word "ifndef") (before (cdr l) (cdr d) 1))
                                      ((blank-or-comment? (car l)) (before (cdr l) guard 0))
                                      ;; the lines of a comment before the guard
                                      ((and (not d) (not (contains? (car l) ";")) (not (contains? (car l) "{"))) (before (cdr l) guard 0))
                                      (else #f)))
                   (guard (and (string=? word "define") (string=? (cdr d) guard) (before (cdr l) #f depth)))
                   ((member word '("if" "ifdef" "ifndef")) (before (cdr l) #f (+ depth 1)))
                   ((string=? word "endif")
                    (if (> depth 1) (before (cdr l) #f (- depth 1))
                        (let after ((l (cdr l))) (or (null? l) (and (blank-or-comment? (car l)) (after (cdr l)))))))
                   (else (before (cdr l) #f depth))))))))
(define-for-syntax ffi-guarded '())       ; (text . renames) of the guarded texts that we have seen
(define-for-syntax note-names            ; what a c-declare defines that another module has, too, gets a name of its own
  (r7:lambda (text)
    (define guarded? (include-guarded? text))
    (define again? (and guarded? (assoc text ffi-guarded)))   ; the C compiler takes only the first: its names are ours
    (define before ffi-renamed)
    (if again? (set! ffi-renamed (append (cdr again?) ffi-renamed)))
    (let loop ((l (lines text)) (rest text))
      (if (pair? l)
          (let ((line (car l)))
            (if (and (> (string-length line) 6) (string=? (substring line 0 6) "static") (not (word-char? (string-ref line 6))))
                (let* ((name (and (not (contains? text "#ifndef ___GERBIL_FFI")) (not again?) (static-function rest)))    ; with that guard, or again under a guard of their own, they are the same everywhere
                       (there (and name (assoc name ffi-functions))))
                  (cond ((not name))
                        ((not there) (set! ffi-functions (cons (cons name ffi-module) ffi-functions)))
                        ((not (= (cdr there) ffi-module))
                         (set! ffi-renamed (cons (cons name (string-append name "_" (number->string (ffi-next)))) ffi-renamed))))))
            (let ((macro (defined-macro line)))       ; a macro is for its module: one of Gerbil's tests has its own `kill'
              (if (and macro (not (assoc macro ffi-renamed)))
                  (set! ffi-renamed (cons (cons macro (string-append macro "_" (number->string (ffi-next)))) ffi-renamed))))
            (loop (cdr l) (if (pair? (cdr l)) (substring rest (+ (string-length line) 1) (string-length rest)) "")))))
    (if (and guarded? (not again?))
        (set! ffi-guarded (cons (cons text (let new ((l ffi-renamed)) (if (eq? l before) '() (cons (car l) (new (cdr l))))))
                                ffi-guarded)))))

;; ---- Types ----
(define-for-syntax ffi-same
  '((scheme-object . any) (int . int) (unsigned-int . unsigned) (long . long) (unsigned-long . unsigned-long) (size_t . size) (ssize_t . ssize) (int8 . int8) (unsigned-int8 . uint8)
    (int16 . int16) (unsigned-int16 . uint16) (int32 . int32) (unsigned-int32 . uint32) (double . double) (float . float) (bool . bool) (void . void)))
(define-for-syntax ffi-wide '((int64 . "int64_t") (unsigned-int64 . "uint64_t") (unsigned-long . "unsigned long") (long-long . "long long") (unsigned-long-long . "unsigned long long")))      ; may need more than the 61 bits of a fixnum: two halves
(define-for-syntax ffi-c
  '((pointer . "void *") (scheme-object . "word") (unsigned-int . "unsigned") (unsigned-long . "unsigned long") (int8 . "int8_t") (unsigned-int8 . "uint8_t") (int16 . "int16_t")
    (unsigned-int16 . "uint16_t") (int32 . "int32_t") (unsigned-int32 . "uint32_t") (int64 . "int64_t") (unsigned-int64 . "uint64_t") (long-long . "long long")
    (unsigned-long-long . "unsigned long long")))
(define-for-syntax string-type? (r7:lambda (t) (memq t '(char-string UTF-8-string nonnull-char-string nonnull-UTF-8-string))))
(define-for-syntax list-type? (r7:lambda (t) (memq t '(nonnull-UTF-8-string-list nonnull-char-string-list))))
(define-for-syntax host-type             ; of a parameter or result that needs nothing more
  (r7:lambda (t)
    (cond ((assq t ffi-same) => cdr)
          ((string-type? t) (if (contains? (symbol->string t) "nonnull") 'string '(maybe string)))
          (else (list 'maybe t)))))
(define-for-syntax c-type
  (r7:lambda (t)
    (cond ((string-type? t) "const char *") ((list-type? t) "char **") ((assq t ffi-types) => cdr) ((assq t ffi-c) => cdr) (else (symbol->string t)))))

;; ---- The procedure of a c-lambda ----
(define-for-syntax returns               ; ___return is a statement in Gambit's C
  (r7:lambda (code)
    (let ((n (string-length code)))
      (let loop ((i 0) (out '()) (from 0))
        (cond ((>= i n) (apply string-append (reverse (cons (substring code from n) out))))
              ((and (<= (+ i 9) n) (string=? (substring code i (+ i 9)) "___return"))
               (let ((j (skip-blanks code (+ i 9))))
                 (cond ((and (< j n) (char=? (string-ref code j) #\()) (loop (+ j 1) (cons "return (" (cons (substring code from i) out)) (+ j 1)))
                       ((and (< j n) (char=? (string-ref code j) #\;)) (loop (+ j 1) (cons "return;" (cons (substring code from i) out)) (+ j 1)))
                       (else (loop (+ i 9) out from)))))
              (else (loop (+ i 1) out from)))))))
(define-for-syntax arguments-of          ; "___arg1, ___arg2": the names that the C code has
  (r7:lambda (n f)
    (let loop ((i n) (out ""))
      (if (= i 0) out
          (loop (- i 1) (string-append (f i) (if (string=? out "") "" ", ") out))))))
(define-for-syntax numbered (r7:lambda (prefix i) (string-append prefix (number->string i))))

;; (c-lambda parameters result code), as forms: the last one is the procedure, which is `name' if that is all it takes; declarations before it.
;; Two c-lambdas of std/ffi build Gambit's own objects; they are procedures here.
(define-for-syntax of-gambit-objects
  (r7:lambda (x name code)
    (cond ((contains? code "___FOREIGN_TAGS_FIELD(___arg1) = ___arg2;")
           (with-syntax ((name name) (retag (datum->syntax x 'foreign-retag!))) #'((r7:define name retag))))
          ((contains? code "___make_pair)(0, ___arg1, ___NUL)")
           (with-syntax ((name name) (make (datum->syntax x 'foreign-tag-list))) #'((r7:define name make))))
          (else #f))))
(define-for-syntax c-lambda-forms
  (r7:lambda (x name parameters result code)
    (or (of-gambit-objects x name code)
    (let* ((n (length parameters))
           (code (map-words (r7:lambda (w) (if (and (> (string-length w) 6) (string=? (substring w 0 6) "___ARG") (char-numeric? (string-ref w 6))) (string-append "___arg" (substring w 6 (string-length w))) w))
                            (renamed code)))
           (code (let loop ((i 0))           ; only the name of a function of C
                   (cond ((= i (string-length code))
                          (let ((call (string-append code "(" (arguments-of n (r7:lambda (i) (numbered "___arg" i))) ");")))
                            (if (or (= i 0) (eq? result 'void)) call (string-append "return " call))))
                         ((word-char? (string-ref code i)) (loop (+ i 1)))
                         (else code)))))
      (define formals '())
      (define names '())
      (define given '())
      (define before "")
      (define plain #t)
      ;; A pointer type written where the type goes: a result has a type of its own, a parameter takes any pointer.
      (define written
        (and (pair? result) (eq? (car result) 'pointer)
             (let ((own (datum->syntax x (string->symbol (numbered "pointer " (ffi-next))))) (type (datum->syntax x result)))
               (set! result (syntax->datum own))
               (with-syntax ((own own) (type type)) #'(c-define-type own type)))))
      (set! parameters (map (r7:lambda (t) (if (and (pair? t) (eq? (car t) 'pointer)) 'pointer t)) parameters))
      (define (add! . l) (set! formals (append formals l)))
      (let loop ((l parameters) (i 1))
        (when (pair? l)
          (let* ((t (car l)) (a (numbered "___arg" i)) (v (datum->syntax x (string->symbol (numbered "a" i)))))
            (set! names (append names (list v)))
            (cond ((assq t ffi-wide) =>
                   (r7:lambda (w)
                     (set! plain #f)
                     (add! (list (string->symbol (string-append a "_high")) 'int64) (list (string->symbol (string-append a "_low")) 'uint32))
                     (set! before (string-append before (cdr w) " " a " = (" (cdr w) ")((uint64_t)" a "_high << 32 | " a "_low); "))
                     (set! given (append given (with-syntax ((v v) (high (datum->syntax x 'ffi-high)) (low (datum->syntax x 'ffi-low))) (list #'(high v) #'(low v)))))))
                  ((list-type? t)
                   (set! plain #f)
                   (add! (list (string->symbol (string-append a "_strings")) 'bytes))
                   (set! before (string-append before "___STRINGS(" a ", " a "_strings, " a "_strings_length); "))
                   (set! given (append given (list (with-syntax ((v v) (strings (datum->syntax x 'ffi-strings))) #'(strings v))))))
                  (else
                   (add! (list (string->symbol a) (host-type t)))
                   (set! given (append given (list v))))))
          (loop (cdr l) (+ i 1))))
      (let* ((code (if (contains? code "___result") (string-append (c-type result) " ___result; " code " return ___result;") code))
             (wide (assq result ffi-wide))
             (process (contains? code "gerbil_process_fork_fn"))         ; the result is a process, or the number of an error
             (k (ffi-next))
             (declarations '())
             (type (if wide '(list (high int64) (low uint32)) (host-type result)))
             (code
              (if wide
                  (let ((c (cdr wide)) (own (numbered "___code_" k)))
                    (set! plain #f)
                    (set! declarations
                          (list (with-syntax ((text (string-append "static " c " " own "("
                                                                   (let loop ((l parameters) (i 1) (out ""))
                                                                     (if (null? l) out
                                                                         (loop (cdr l) (+ i 1) (string-append out (if (= i 1) "" ", ") (c-type (car l)) " " (numbered "___arg" i)))))
                                                                   ") { " (returns code) " }")))
                                  #'(host-declare (c text)))))
                    (string-append c " r = " own "(" (arguments-of n (r7:lambda (i) (numbered "___arg" i))) "); *high = (int64_t)(("
                                   (if (member c '("int64_t" "long long")) "int64_t" "uint64_t") ")r >> 32); *low = (uint32_t)r;"))
                  (returns code)))
             (code (let ((all (string-append before code)))
                     (if (contains? all ";") all (string-append all ";"))))
             (own (if (and plain (not process)) name (datum->syntax x (string->symbol (numbered "c-lambda " k))))))
        (define host
          (with-syntax ((own own) (formals (datum->syntax x formals)) (type (datum->syntax x type)) (code code))
            #'(define-host (own . formals) type (c code))))
        (if written (set! declarations (cons written declarations)))
        (if (and plain (not process))
            (append declarations (list host))
            (let ((call (with-syntax ((own own) ((part ...) given)) #'(own part ...))))
              (append declarations
                      (list host
                            (with-syntax ((name name) (formals names)
                                          (body (cond (wide (with-syntax ((whole (datum->syntax x 'ffi-whole)) (call call)) #'(whole call)))
                                                      (process (with-syntax ((device (datum->syntax x 'process-device)) (call call)) #'(device call)))
                                                      (else call))))
                              #'(r7:define name (r7:lambda formals body))))))))))))

;; ---- The forms ----
(define-syntax c-declare
  (r7:lambda (x)
    (syntax-case x ()
      ((_ text)
       (let* ((given (syntax->datum #'text)))
         (note-names given)
         (let ((text (renamed given)))
           (if (member text ffi-declared) #'(begin)
               (begin (set! ffi-declared (cons text ffi-declared))
                      (with-syntax (((header ...) (ffi-header)) (text text)) #'(begin header ... (host-declare (c text))))))))))))
;; (c-define-type name "C") or (c-define-type name* (pointer name (tag ...) ["release"]))
(define-syntax c-define-type
  (r7:lambda (x)
    (syntax-case x ()
      ((_ name type . _)
       (let ((n (syntax->datum #'name)) (t (syntax->datum #'type)))
         (cond ((assq n ffi-types) #'(begin))
               ((string? t) (set! ffi-types (cons (cons n (renamed t)) ffi-types)) #'(begin))
               (else
                (let* ((base (cadr t)) (c (string-append (cond ((string? base) (renamed base)) ((assq base ffi-types) => cdr) (else (symbol->string base))) "*"))
                       (release (if (> (length t) 3) (renamed (cadddr t)) "___no_release")))
                  (set! ffi-types (cons (cons n c) ffi-types))
                  (with-syntax (((header ...) (ffi-header)) (ctext c) (free release) (tags (datum->syntax #'name (caddr t))) (register (datum->syntax #'name 'register-host-type!))
                                (predicate (datum->syntax #'name (string->symbol (string-append (symbol->string n) "?")))) (of (datum->syntax #'name n)))
                    #'(begin header ... (define-host-type of (c ctext) (release (c free))) (register predicate 'tags))))))))))) 
(define-syntax c-initialize
  (r7:lambda (x)
    (syntax-case x ()
      ((k text)
       (with-syntax (((header ...) (ffi-header)) (code (string-append (renamed (syntax->datum #'text)) ";"))
                     (start (datum->syntax #'k (string->symbol (numbered "start " (ffi-next))))))
         #'(begin header ... (define-host (start) void (c code) at-load) (start)))))))
;; (c-define name parameters result code): what (define name (c-lambda ...)) is.
(define-syntax c-define
  (r7:lambda (x)
    (syntax-case x ()
      ((_ name parameters result code)
       (with-syntax (((header ...) (ffi-header)))
         (with-syntax (((form ...) (c-lambda-forms #'name #'name (syntax->datum #'parameters) (syntax->datum #'result) (syntax->datum #'code))))
           #'(begin header ... form ...)))))))
(define-syntax c-lambda
  (r7:lambda (x)
    (syntax-case x ()
      ((k parameters result code)
       (with-syntax ((own (datum->syntax #'k (string->symbol (numbered "c-lambda of " (ffi-next))))))
         (with-syntax (((form ...) (c-lambda-forms #'own #'own (syntax->datum #'parameters) (syntax->datum #'result) (syntax->datum #'code))) ((header ...) (ffi-header)))
           #'(let () header ... form ... own)))))))
;; (##c-code "code" x ...): what asks for the tags of Gambit's values gets what we have; anything else is C.
(define-syntax |##c-code|
  (r7:lambda (x)
    (syntax-case x (quote)
      ((k (quote code) argument ...) #'(k code argument ...))
      ((k code argument ...)
       (let ((text (renamed (syntax->datum #'code))))
         (if (or (contains? text "___TB") (contains? text "___FLONUM_SELF_TAGGING_TAGS") (contains? text "___USE_2_TAG_BITS") (contains? text "___tSTRUCTURE"))
             #'2
             (let ((boxed (contains? text "___F64BOX")) (n (length #'(argument ...))))
               (with-syntax ((own (datum->syntax #'k (string->symbol (numbered "##c-code " (ffi-next)))))
                             (formals (datum->syntax #'k (let loop ((i n) (out '())) (if (= i 0) out (loop (- i 1) (cons (list (string->symbol (numbered "___ARG" i)) 'any) out))))))
                             (type (datum->syntax #'k (if boxed 'double 'any)))
                             (body (string-append (if boxed "double ___RESULT = 0" "word ___RESULT = VOID") ";\n" text "\nreturn ___RESULT;"))
                             ((header ...) (ffi-header)))
                 (if (= n 0)     ; asked for while the module is loaded, as constants are: 0 where there is no C
                     #'(let () header ... (define-host (own) type (c body) at-load) (own))
                     #'(let () header ... (define-host (own . formals) type (c body)) (own argument ...)))))))))))
;; What follows is another file: src/r7rs.scm puts this in front of one that has C.
(define-syntax |##c-module|
  (r7:lambda (x)
    (set! ffi-module (+ ffi-module 1))
    (set! ffi-renamed '())
    (syntax-case x ()
      ((_ number) (if (< ffi-count 100000) (set! ffi-count (* 100000 (syntax->datum #'number))))))
    #'(begin)))
