;;; gambit-syntax.sld -- the forms of Gambit that Scheme does not have, as macros, for code that a program loads or evaluates.
;;; Parameters after #!optional and #!rest, declarations, calls marked ##fast-call. What they mean is in Gambit's manual; the macros are ours.
;;; The reader of (gambit) gives objects for #!optional and the like; like keywords, they are constants for `eval'.
(define-library (gambit-syntax)
  (export lambda define declare include define-macro |##fast-call| |##meta-info| |##namespace| namespace define-structure c-declare c-initialize c-define-type c-lambda define-cond-expand-feature define-type %gambit-define-type define-type-of-thread |##c-code| |##c-module| c-define
          |##inline-host-expression| |##inline-host-statement| |##host-eval| |##host-exec| |##host-decl| host-eval host-exec host-decl
          macro-vector-slot macro-struct-slot macro-force-vars macro-auto-force macro-no-force macro-no-check macro-if-auto-forcing macro-if-s8vector macro-if-s16vector macro-if-u16vector macro-if-s32vector macro-if-u32vector macro-if-s64vector macro-if-u64vector macro-if-f32vector)
  (import (except (scheme base) define lambda include) (rename (only (scheme base) define lambda include) (define r7:define) (lambda r7:lambda) (include r7:include))
          (scheme case-lambda) (scheme char) (scheme cxr) (tower host) (tower syntax) (rename (only (tower declare) declare) (declare tower:declare)) (only (tower core) %named-special %keyword? %string->keyword %keyword->string))
  (begin
;; What a list of parameters says: #(required optional keys rest early?). optional and keys: (name default) ...; rest: a name or #f;
    ;; early?: it stands before #!key, and gets the keywords, too.
    (define-for-syntax mark?
      (r7:lambda (x name) (eq? x (%named-special name))))
    (define-for-syntax split-parameters
      (r7:lambda (parameters)
        (let loop ((l parameters) (required '()) (optional '()) (keys '()) (rest #f) (early? #f) (state 'required))
          (r7:define (result rest) (vector (reverse required) (reverse optional) (reverse keys) rest early?))
          (syntax-case l ()
            (() (result rest))
            ((x . more)
             (let ((d (syntax->datum #'x)))
               (r7:define (with-default) (if (pair? d) #'x #'(x #f)))
               (cond ((mark? d 'optional) (loop #'more required optional keys rest early? 'optional))
                     ((mark? d 'key) (loop #'more required optional keys rest (and rest #t) 'keys))
                     ((mark? d 'rest) (loop #'more required optional keys rest early? 'rest))
                     ((eq? state 'required) (loop #'more (cons #'x required) optional keys rest early? state))
                     ((eq? state 'optional) (loop #'more required (cons (with-default) optional) keys rest early? state))
                     ((eq? state 'keys) (loop #'more required optional (cons (with-default) keys) rest early? state))
                     (else (loop #'more required optional keys #'x early? state)))))
            (tail (result #'tail))))))
    (define-for-syntax marked?
      (r7:lambda (parameters)
        (let loop ((l (syntax->datum parameters)))
          (and (pair? l) (or (mark? (car l) 'optional) (mark? (car l) 'rest) (mark? (car l) 'key) (loop (cdr l)))))))
    ;; A procedure with all parameters, `worker', and one clause for each number of optional arguments, which adds the defaults: these may use the
    ;; parameters before them. Of parameters that are marked: #(parameters-of-the-worker clauses).
    (define-for-syntax optional-clauses
      (r7:lambda (parameters worker)
        (let* ((p (split-parameters parameters)) (required (vector-ref p 0)) (optional (vector-ref p 1)) (keys (vector-ref p 2)) (rest (vector-ref p 3)) (early? (vector-ref p 4))
               (names (r7:lambda (l) (map (r7:lambda (o) (syntax-case o () ((name default) #'name))) l)))
               (every (append required (names optional) (names keys) (if rest (list rest) '())))
               (clause               ; k: how many optional arguments there are
                (r7:lambda (k)
                  (let* ((given (append required (let loop ((l (names optional)) (k k)) (if (= k 0) '() (cons (car l) (loop (cdr l) (- k 1))))))) (missing (list-tail optional k)) (last? (null? missing)))
                    (with-syntax (((all ...) every) ((default ...) (append missing keys)) ((key ...) keys) (worker worker))
                      (cond ((and last? (pair? keys))
                             (with-syntax ((formals (append given #'arguments)) (rest (or rest #'left)) (kind (cond ((not rest) #'none) (early? #'early) (else #'late))))
                               #'(formals (with-keywords arguments kind rest (key ...) (worker all ...)))))
                            ((and last? rest) (with-syntax ((formals (append given rest))) #'(formals (worker all ...))))
                            (else (with-syntax ((formals given) (rest (or rest #'left))) #'(formals (let* ((rest '()) default ...) (worker all ...)))))))))))
          (let loop ((k (length optional)) (clauses '()))
            (if (>= k 0) (loop (- k 1) (cons (clause k) clauses)) (vector every clauses))))))
    (define-for-syntax only-rest?          ; then it is a procedure as Scheme has it
      (r7:lambda (parameters)
        (let ((p (split-parameters parameters))) (and (null? (vector-ref p 1)) (null? (vector-ref p 2))))))
    (define-for-syntax plain-formals
      (r7:lambda (parameters) (let ((p (split-parameters parameters))) (append (vector-ref p 0) (or (vector-ref p 3) '())))))
    (define-syntax lambda
      (r7:lambda (x)
        (syntax-case x ()
          ((_ parameters . body)
           (cond ((not (marked? #'parameters)) #'(r7:lambda parameters . body))
                 ((only-rest? #'parameters) (with-syntax ((formals (plain-formals #'parameters))) #'(r7:lambda formals . body)))
                 (else
                  (let ((p (optional-clauses #'parameters #'worker)))
                    (with-syntax (((all ...) (vector-ref p 0)) ((clause ...) (vector-ref p 1)))
                      #'(let ((worker (r7:lambda (all ...) . body))) (case-lambda clause ...))))))))))
;; The keywords and their values stand first among the arguments; what comes after them is for a rest parameter, or an error. The first of two counts.
    (define-syntax with-keywords
      (syntax-rules (early)
        ((_ given early rest ((name default) ...) call)
         (let* ((rest given) (name (keyword-argument given 'name (r7:lambda () default))) ...) call))
        ((_ given kind rest ((name default) ...) call)
         (let ((left (after-keywords given '(name ...) 'kind)))
           (let* ((name (keyword-argument given 'name (r7:lambda () default))) ... (rest left)) call)))))
    (r7:define (keyword-argument given name default)
      (let ((key (%string->keyword (symbol->string name))))
        (let loop ((l given))
          (cond ((not (and (pair? l) (%keyword? (car l)) (pair? (cdr l)))) (default)) ((eq? (car l) key) (cadr l)) (else (loop (cddr l)))))))
    (r7:define (after-keywords given names kind)
      (let loop ((l given))
        (cond ((and (pair? l) (%keyword? (car l)) (pair? (cdr l)))
               (if (memq (string->symbol (%keyword->string (car l))) names) (loop (cddr l)) (error "Unknown keyword argument passed to procedure" (car l))))
              ((and (pair? l) (eq? kind 'none)) (error (if (%keyword? (car l)) "Keyword without a value passed to procedure" "Keyword argument expected") (car l)))
              (else l))))
    ;; A definition of such a procedure makes two, so that the calls of the worker are calls of a known procedure. Its name is not one that the
    ;; macro makes up: `eval' numbers those, and would take that of the compiled program.
    (define-syntax define
      (r7:lambda (x)
        (syntax-case x (lambda c-lambda)
          ((_ (name . parameters) . body) #'(define name (lambda parameters . body)))
          ((_ name (lambda parameters . body))
           (and (marked? #'parameters) (not (only-rest? #'parameters)))
           (let* ((worker (datum->syntax #'name (string->symbol (string-append (symbol->string (syntax->datum #'name)) " all"))))
                  (p (optional-clauses #'parameters worker)))
             (with-syntax ((worker worker) ((all ...) (vector-ref p 0)) ((clause ...) (vector-ref p 1)))
               #'(begin (r7:define worker (r7:lambda (all ...) . body)) (r7:define name (case-lambda clause ...))))))
          ((_ name (c-lambda parameters result code)) #'(c-define name parameters result code))
          ((_ name) #'(r7:define name #f))
          ((_ name value) #'(r7:define name value)))))
    ;; Only one of Gambit's declarations changes what a program does here: the others ask for what we decide ourselves.
    (define-syntax declare
      (syntax-rules (not interrupts-enabled)
        ((_) (begin))
        ((_ (interrupts-enabled) d ...) (begin (tower:declare (interrupts-enabled)) (declare d ...)))
        ((_ (not interrupts-enabled) d ...) (begin (tower:declare (not interrupts-enabled)) (declare d ...)))
        ((_ other d ...) (declare d ...))))
    ;; (gambit) has what Gambit's _gambit#.scm defines (see gambit/_gambit#.scm), so that including it adds nothing: also by the
    ;; path that path-expand makes of ~~lib/, which is of no file here. No Gambit needs to be installed.
    (define-for-syntax gambit-sharp?
      (r7:lambda (name)
        (and (string? name)
             (let ((end (string-length name)) (tail "/lib/_gambit#.scm"))
               (or (string=? name "~~lib/_gambit#.scm")
                   (and (> end (string-length tail)) (string=? (substring name (- end (string-length tail)) end) tail)))))))
    (define-syntax include
      (r7:lambda (x)
        (syntax-case x ()
          ((_ name) (gambit-sharp? (syntax->datum #'name)) #'(begin))
          ((_ file ...) #'(r7:include file ...)))))
;; Gambit's namespace, as far as programs need it here: a name that it lists can also be called with the prefix before it, as
    ;; std/ffi does. The definitions keep their short names, so two modules can't each have their own: docs/R7RS.md. An empty prefix, "##",
    ;; a prefix without names and the renaming form (new old) change nothing.
    (define-for-syntax full-name-alias
      (r7:lambda (short)
        (make-variable-transformer
         (r7:lambda (x)
           (syntax-case x (set!)
             ((set! _ value) #`(set! #,short value))
             ((_ . arguments) #`(#,short . arguments))
             (_ short))))))
    (define-for-syntax full-name-aliases
      (r7:lambda (clause)
        (syntax-case clause ()
          ((prefix name ...)
           (let ((p (syntax->datum #'prefix)))
             (if (and (string? p) (> (string-length p) 0) (not (string=? p "##")))   ; ##: Gambit's own primitives
                 (map (r7:lambda (name)
                        (with-syntax ((name name)
                                      (full (datum->syntax name (string->symbol (string-append p (symbol->string (syntax->datum name)))))))
                          #'(define-syntax full (full-name-alias #'name))))
                      (let loop ((l (syntax->list #'(name ...))))
                        (cond ((null? l) '()) ((identifier? (car l)) (cons (car l) (loop (cdr l)))) (else (loop (cdr l))))))
                 '()))))))
    (define-syntax |##namespace|
      (r7:lambda (x)
        (syntax-case x ()
          ((_ clause ...) #`(begin #,@(apply append (map full-name-aliases (syntax->list #'(clause ...)))))))))
    (define-syntax namespace (syntax-rules () ((_ clause ...) (|##namespace| clause ...))))
    )
  (include "_gambit-syntax#.scm")
  ;; JavaScript written as text. A text that we know becomes a call of our own procedure; any other goes to JavaScript.
  (include "gambit-known.scm")
  (begin
    (define-for-syntax known-or          ; the name of the procedure for this text, or `run'
      (r7:lambda (code run)
        (let* ((datum (syntax->datum code))
               (text (if (and (pair? datum) (eq? (car datum) 'quote) (pair? (cdr datum))) (cadr datum) datum))
               (known (and (string? text) (assoc text known-texts))))
          (if known (cdr known) run))))
    ;; The text as a body of define-host, as tower.js would compile it (@1@ is the first argument, @name@ something of the loader), or #f if it wants
    ;; what we do not have: then JavaScript compiles it when it runs, and says so.
    (define-for-syntax text-names '("scm2host" "host2scm" "foreign2host" "host2foreign" "Flonum" "Foreign" "os_fs" "os_encode_error" "symbol_table" "keyword_table" "Pair" "ScmString" "ScmKeyword" "ScmSymbol"))
    (define-for-syntax text-body
      (r7:lambda (text statement? . called)       ; called: of a function of (js ...), whose promise is waited for
        (let ((n (string-length text)))
          (r7:define (at i c) (let loop ((i i)) (cond ((= i n) #f) ((char=? (string-ref text i) c) i) (else (loop (+ i 1))))))
          (r7:define (digits? s) (let loop ((i 0)) (or (= i (string-length s)) (and (char-numeric? (string-ref s i)) (loop (+ i 1))))))
          (r7:define (has? word) (let loop ((i 0)) (and (<= (+ i (string-length word)) n) (or (string=? (substring text i (+ i (string-length word))) word) (loop (+ i 1))))))
          ;; JavaScript has `await' only in an async function, and a body with one elsewhere would keep all of prog.js from loading. So we take it only where
          ;; the text is a whole file (include-js), which has such functions. `import(' finds a module from the file that asks: for us that is tower.js,
          ;; as when JavaScript compiles the text, so it asks tower.js.
          (r7:define file? (let ((head "@host2foreign@(\n")) (and (> n (string-length head)) (string=? (substring text 0 (string-length head)) head))))
          (r7:define (name-char? c) (or (char-alphabetic? c) (char-numeric? c) (memv c '(#\_ #\$ #\.))))
          ;; The end of a literal at i with the name of a module that $import would leave to import(), a bare name or an address, and a `)' after it; else #f
          (r7:define (bare code i)
            (let ((end (string-length code)))
              (define (starts? k word) (and (<= (+ k (string-length word)) end) (string=? (substring code k (+ k (string-length word))) word)))
              (and (< i end) (memv (string-ref code i) '(#\" #\'))
                   (not (or (starts? (+ i 1) "gerbil:") (starts? (+ i 1) "./") (starts? (+ i 1) "../")))
                   (let loop ((j (+ i 1)))
                     (cond ((or (>= j end) (memv (string-ref code j) '(#\\ #\newline))) #f)
                           ((char=? (string-ref code j) (string-ref code i)) (and (starts? (+ j 1) ")") (+ j 1)))
                           (else (loop (+ j 1))))))))
          ;; Code with $import( for each import(, or #f if it has none. For a bare name the import() stays, as a second argument: a bundler sees it, and it
          ;; finds the module from prog.js, where packages are
          (r7:define (imports code)
            (let ((end (string-length code)))
              (let loop ((i 0) (from 0) (parts '()))
                (cond ((> (+ i 7) end) (and (pair? parts) (apply string-append (reverse (cons (substring code from end) parts)))))
                      ((and (string=? (substring code i (+ i 7)) "import(") (or (= i 0) (not (name-char? (string-ref code (- i 1))))))
                       (let ((after (bare code (+ i 7))))
                         (if after
                             (let ((name (substring code (+ i 7) after)))
                               (loop (+ after 1) (+ after 1)
                                     (cons (string-append "$import(" name ", () => import(" name "))") (cons (substring code from i) parts))))
                             (loop (+ i 7) i (cons "$" (cons (substring code from i) parts))))))
                      (else (loop (+ i 1) from parts))))))
          (and (or (not (has? "await")) (and file? (has? "async")))
               (let loop ((i 0) (parts '()) (used '()))
                 (let* ((open (at i #\@)) (close (and open (at (+ open 1) #\@))))
                   (if (not close)
                       (let* ((plain (apply string-append (reverse (cons (substring text i n) parts))))
                              (importing (imports plain))
                              (code (or importing plain)))
                         (apply string-append
                                (append (list "const t = globalThis.tower$text, frame = t.frame(f), $a = frame.args;\n" (if importing "const $import = t.import;\n" "")
                                              (if (has? "foreign(") "const foreign = t.foreign;\n" ""))
                                        (map (r7:lambda (name) (string-append "const $" name " = t.names." name ";\n")) used)
                                        (list (if (null? called) "try { t.put(frame, (() => {" "try { t.called(frame, (() => {") (if statement? "\n" " return (\n") code (if statement? "\n" "\n);") "})()); } catch (e) { t.fail(frame, e); }"))))
                       (let* ((name (substring text (+ open 1) close))
                              (parts (cons (substring text i open) parts))
                              (next (+ close 1)))
                         (cond ((string=? name "") (loop next (cons "@" parts) used))
                               ((digits? name) (loop next (cons (string-append "$a[" (number->string (- (string->number name) 1)) "]") parts) used))
                               ((member name '("elems" "slots" "codes")) (loop next (cons name parts) used))
                               ((member name text-names) (loop next (cons (string-append "$" name) parts) (if (member name used) used (cons name used))))
                               (else #f))))))))))
    ;; The body of std/js's (js "...") and its like: (descr) is a box with the text of a function. If its parameters are plain names, the
    ;; text that calls it; else #f.
    (define-for-syntax plain-call
      (r7:lambda (code)
        (let ((n (string-length code)))
          (r7:define (at? i word) (and (<= (+ i (string-length word)) n) (string=? (substring code i (+ i (string-length word))) word)))
          (r7:define (has? word) (let loop ((i 0)) (and (< i n) (or (at? i word) (loop (+ i 1))))))
          (r7:define (escaped) (let loop ((i (- n 1)) (l '())) (if (< i 0) (apply string-append l)
                                 (loop (- i 1) (cons (if (char=? (string-ref code i) #\@) "@@" (string (string-ref code i))) l)))))
          (and (not (has? "await")) (> n 1) (char=? (string-ref code 0) #\()
               (let loop ((i (if (at? 0 "((") 2 1)) (count 0) (in-name? #f))
                 (and (< i n)
                      (let ((c (string-ref code i)))
                        (cond ((or (char-alphabetic? c) (char-numeric? c) (memv c '(#\_ #\$))) (loop (+ i 1) (if in-name? count (+ count 1)) #t))
                              ((memv c '(#\, #\space)) (loop (+ i 1) count #f))
                              ((at? i ") => ")
                               (let args ((k count) (l '()))
                                 (if (= k 0)
                                     (string-append "((" (escaped) "\n)("      ; not host2scm: what waits converts, and a promise must reach it
                                                    (apply string-append (if (null? l) '() (cons (car l) (map (r7:lambda (a) (string-append ", " a)) (cdr l))))) "))")
                                     (args (- k 1) (cons (string-append "@scm2host@(@" (number->string k) "@)") l)))))
                              (else #f)))))))))
    ;; The same for a function with a rest parameter, such as those of js-call: it is applied to what there is. Else #f.
    (define-for-syntax variadic-call
      (r7:lambda (code)
        (let ((n (string-length code)))
          (r7:define (at? i word) (and (<= (+ i (string-length word)) n) (string=? (substring code i (+ i (string-length word))) word)))
          (r7:define (has? word) (let loop ((i 0)) (and (< i n) (or (at? i word) (loop (+ i 1))))))
          (r7:define (escaped) (let loop ((i (- n 1)) (l '())) (if (< i 0) (apply string-append l)
                                 (loop (- i 1) (cons (if (char=? (string-ref code i) #\@) "@@" (string (string-ref code i))) l)))))
          (and (not (has? "await")) (> n 1) (char=? (string-ref code 0) #\()
               (let loop ((i 1) (rest? #f))        ; plain names, and `...' before the last
                 (and (< i n)
                      (let ((c (string-ref code i)))
                        (cond ((at? i "...") (and (not rest?) (loop (+ i 3) #t)))
                              ((or (char-alphabetic? c) (char-numeric? c) (memv c '(#\_ #\$ #\space))) (loop (+ i 1) rest?))
                              ((char=? c #\,) (and (not rest?) (loop (+ i 1) rest?)))
                              ((at? i ") => ") (and rest? (string-append "((" (escaped) "\n)(...$a.map(@scm2host@)))")))
                              (else #f)))))))))
    ;; What is in the box, if the argument is a constant box: the compiler reads #&x as (|#&| x), and `eval' gets a box
    (define-for-syntax quoted-box
      (r7:lambda (argument)
        (let ((datum (syntax->datum argument)))
          (and (pair? datum) (eq? (car datum) 'quote) (pair? (cdr datum))
               (let ((x (cadr datum)))
                 (cond ((and (pair? x) (eq? (car x) '|#&|) (pair? (cdr x))) (cadr x))
                       (else #f)))))))
    (define-for-syntax expand-host-function
      (r7:lambda (k argument slow)
        (let* ((quoted (quoted-box argument))
               (code (and quoted (string? quoted) quoted)))
          (and code
               (let* ((call (or (plain-call code) (variadic-call code)))
                      (body (and call (text-body call #f 'called))))
                 (if body (cons 'call body) (cons 'value (string-append "return (" code "\n);"))))))))
    ;; The procedure of the text in such a box: the macro's templates, so that their names mean what they mean here
    (define-for-syntax host-function-procedure
      (r7:lambda (k made)
        (with-syntax ((body (datum->syntax k (cdr made))))
          (if (eq? (car made) 'call)
              (with-syntax ((runner (datum->syntax k 'js-run-text)) (arguments (datum->syntax k 'arguments)))
                #'(let ()
                    (define-host-constant number (js-function (f)) (js body))
                    (lambda arguments (apply runner number arguments))))
              (with-syntax ((procedure (datum->syntax k 'js-procedure)))
                #'(let () (define-host (javascript-function) js (js body)) (procedure (javascript-function))))))))
    ;; The bridge of js-sync and the call of it: they use Gambit's scheduler
    (define-for-syntax needs-gambit?
      (r7:lambda (text)
        (r7:define (at? i word) (and (<= (+ i (string-length word)) (string-length text)) (string=? (substring text i (+ i (string-length word))) word)))
        (or (at? 0 "@foreign2host@(@1@)(")
            (let loop ((i 0)) (and (< i (string-length text)) (or (at? i "_thread_save") (loop (+ i 1))))))))
    (define-for-syntax expand-text
      (r7:lambda (x run statement?)
        (syntax-case x ()
          ((k code argument ...)
           (let* ((datum (syntax->datum #'code))
                  (text (if (and (pair? datum) (eq? (car datum) 'quote) (pair? (cdr datum))) (cadr datum) datum))
                  (bridge? (and (string? text) (> (string-length text) 40) (string=? (substring text 0 40) "(function (idle, boundary, refuse, fail,")))
                  (known (and (string? text) (assoc text known-texts)))
                  (arguments (syntax->list #'(argument ...)))
                  (constant-box (and (= (length arguments) 1) (quoted-box (car arguments))))
                  (function (and (equal? text "/*host-function*/@1@") constant-box (expand-host-function #'k (car arguments) run)))
                  (body (and (not known) (not bridge?) (not function) (string? text) (text-body text statement?))))
             ;; A text of std/js's js-sync that is not recognised any more would run as JavaScript and fail there, so the build says so
             (if (and (not known) (not bridge?) (string? text) (needs-gambit? text))
                 (write-string (string-append "warning: a text of JavaScript that needs Gambit's runtime is not one that we know (see gambit-known.scm): "
                                              (substring text 0 (min 60 (string-length text))) "\n")
                               (current-error-port)))
             (cond (function
                    (with-syntax ((function (host-function-procedure #'k function)) (in (datum->syntax #'k constant-box)) (slow (datum->syntax #'k run))
                                  (box (datum->syntax #'k 'box)) (unbox (datum->syntax #'k 'unbox)) (set-box! (datum->syntax #'k 'set-box!)))
                      ;; one box for the place, as a constant is
                      #'(cond-expand
                          ((compilation-target (_)) (slow code (box 'in)))
                          (,(compilation-target? js) (let ((cell '#(#f)))
                                                       ;; The box holds the procedure from the start: its text is in prog.js, and need not be here too
                                                       (or (vector-ref cell 0)
                                                           (let ((b (box function))) (vector-set! cell 0 b) b))))
                          (else (slow code (box 'in))))))
                   (bridge? (with-syntax ((procedure (datum->syntax #'k '|%js:sync-bridge|))) #'(procedure code argument ...)))
                   (known (with-syntax ((procedure (datum->syntax #'k (cdr known)))) #'(procedure code argument ...)))
                   (body (with-syntax ((body (datum->syntax #'k body)) (runner (datum->syntax #'k 'js-run-text)) (slow (datum->syntax #'k run)))
                           ;; (compilation-target (_)) asks whether this is expanded for `eval', where a define-host only fails.
                           #'(cond-expand
                               ((compilation-target (_)) (slow code argument ...))
                               (,(compilation-target? js) (let () (define-host-constant number (js-function (f)) (js body))
                                                                   (runner number argument ...)))
                               (else (slow code argument ...)))))
                   (else (with-syntax ((slow (datum->syntax #'k run))) #'(slow code argument ...))))))
          (k (identifier? #'k) (datum->syntax #'k run)))))
    (define-syntax |##inline-host-expression| (r7:lambda (x) (expand-text x 'js-inline-expression #f)))
    (define-syntax |##inline-host-statement| (r7:lambda (x) (expand-text x (quote js-inline-statement) #t)))
    ;; ---- Gambit's forms for a string of JavaScript, in which @1@ is the first argument after it. An argument is converted once, however often the
    ;; string names it: the string becomes the body of a function of them. What is written in the program is in prog.js, like the texts above.
    (define-for-syntax host-form            ; (text . numbers): the string with names for @N@, and the @...@ that pass the arguments
      (r7:lambda (text count)
        (let loop ((i 0) (out '()) (from 0))
          (cond ((= i (string-length text)) (apply string-append (reverse (cons (substring text from i) out))))
                ((and (char=? (string-ref text i) #\@)
                      (let digits ((j (+ i 1)))
                        (cond ((= j (string-length text)) #f)
                              ((char-numeric? (string-ref text j)) (digits (+ j 1)))
                              ((and (char=? (string-ref text j) #\@) (> j (+ i 1))) j)
                              (else #f))))
                 => (r7:lambda (j) (loop (+ j 1) (cons (string-append "__arg" (substring text (+ i 1) j)) (cons (substring text from i) out)) (+ j 1))))
                (else (loop (+ i 1) out from))))))
    (define-for-syntax host-arguments       ; "__arg1,__arg2" and "@scm2host@(@1@),@scm2host@(@2@)"
      (r7:lambda (count before after)
        (let loop ((i count) (out ""))
          (if (= i 0) out
              (loop (- i 1) (string-append before (number->string i) after (if (= (string-length out) 0) "" ",") out))))))
    (define-for-syntax expand-host-form
      (r7:lambda (x begins middle ends run)
        (syntax-case x ()
          ((k text argument ...)
           (string? (syntax->datum #'text))
           (let ((count (length (syntax->list #'(argument ...)))))
             (with-syntax ((code (datum->syntax #'k (string-append begins "((" (host-arguments count "__arg" "") ") => " middle
                                                                      (host-form (syntax->datum #'text) count) ends
                                                                      "(" (host-arguments count "@scm2host@(@" "@)") ")" (if (string=? begins "") ";" ")"))))
                           (run (datum->syntax #'k run)))
               #'(run code argument ...)))))))
    ;; The names without ## are the same macros, not macros that use those: what a form expands to is found where it is written
    (define-for-syntax host-eval-form (r7:lambda (x) (expand-host-form x "@host2scm@(" "(" "\n))" '|##inline-host-expression|)))
    (define-for-syntax host-exec-form (r7:lambda (x) (expand-host-form x "" "{ " "\n })" '|##inline-host-statement|)))
    ;; A declaration is for all texts that follow: the string is run among the globals, when the program comes to the form
    (define-for-syntax host-decl-form
      (r7:lambda (x)
        (syntax-case x ()
          ((k text)
           (string? (syntax->datum #'text))
           (with-syntax ((declare-it (datum->syntax #'k 'js-host-declare))) #'(declare-it text))))))
    (define-syntax |##host-eval| host-eval-form)
    (define-syntax |##host-exec| host-exec-form)
    (define-syntax |##host-decl| host-decl-form)
    (define-syntax host-eval host-eval-form)
    (define-syntax host-exec host-exec-form)
    (define-syntax host-decl host-decl-form))
  ;; The C interface. In what `eval' gets, (tower host) makes procedures that fail when called, as Gambit for JavaScript does. A declaration
  ;; of the library, so that the file is read now: the program that evaluates has its forms, and needs no file.
  (include "gambit-c.scm")
  (begin
    (define-syntax define-cond-expand-feature (syntax-rules () ((_ . any) (begin))))
    (define-syntax define-type-of-thread (syntax-rules () ((_ . any) (begin))))       ; (gambit) has what it would define
    (define-syntax |##meta-info| (syntax-rules () ((_ . any) (begin))))
    (define-syntax |##fast-call| (syntax-rules () ((_ f x ...) (f x ...))))
    ;; (define-type name option ... field ...) as Gambit's lib/_nonstd.scm reads it: id:, extender:, constructor: (a name, a name with fields, or #f), copier:,
    ;; predicate:, prefix:, type-exhibitor:, implementer:, opaque:, macros:, and printable:, read-only:, equality-skip:, no-functional-setter: and their opposites,
    ;; for the fields after them or for one field, which may name its getter, setter and functional setter and have init:. The accessors are procedures, also where
    ;; Gambit makes macros; constant-constructor: is not there. define-structure above knows none of this.
    (define-for-syntax gambit-type-field-options
      '(("printable" -2 0) ("unprintable" -2 1) ("read-write" -3 0) ("read-only" -3 2) ("equality-test" -5 0) ("equality-skip" -5 4)
        ("functional-setter" -17 0) ("no-functional-setter" -17 16)))
    (define-for-syntax (gambit-parse-type-arguments args bad)      ; -> (flags . fields); a field: (name flags init getter setter functional-setter), #t for the usual name
      (r7:define (option-of x) (and (%keyword? x) (assoc (%keyword->string x) gambit-type-field-options)))
      (r7:define (apply-option options o) (+ (car (cddr o)) (clear options (- -1 (cadr o)))))
      (r7:define (clear options bits)                       ; options without the bits of the mask
        (let loop ((bit 1) (r 0) (o options))
          (if (= o 0) r (loop (* bit 2) (if (and (odd? o) (not (odd? (quotient bits bit)))) (+ r bit) r) (quotient o 2)))))
      (r7:define (field name getter setter fsetter options rest)
        (let loop ((rest rest) (options options) (init #f))
          (cond ((null? rest)
                 (list name options init getter (if (odd? (quotient options 2)) #f setter) (if (odd? (quotient options 16)) #f fsetter)))
                ((and (%keyword? (car rest)) (string=? (%keyword->string (car rest)) "init") (pair? (cdr rest)))
                 (loop (cddr rest) (if (odd? (quotient options 8)) options (+ options 8)) (cadr rest)))
                ((option-of (car rest)) => (r7:lambda (o) (loop (cdr rest) (apply-option options o) init)))
                (else (bad)))))
      (r7:define (accessors name options rest)              ; (name getter [setter [functional-setter]] option ...): what is not named is not there
        (if (and (pair? rest) (symbol? (car rest)))
            (let* ((getter (car rest)) (rest (cdr rest))
                   (setter? (and (pair? rest) (or (symbol? (car rest)) (not (car rest))))) (setter (and setter? (car rest))) (rest (if setter? (cdr rest) rest))
                   (fsetter? (and setter? (pair? rest) (or (symbol? (car rest)) (not (car rest))))) (fsetter (and fsetter? (car rest))) (rest (if fsetter? (cdr rest) rest))
                   (options (clear options 18))
                   (options (+ options (if setter 0 2) (if fsetter 0 16))))
              (field name getter setter fsetter options rest))
            (field name #t #t #t options rest)))
      (let loop ((l args) (options 0) (flags '()) (fields '()))
        (cond ((null? l) (cons flags (reverse fields)))
              ((symbol? (car l)) (loop (cdr l) options flags (cons (field (car l) #t #t #t options '()) fields)))
              ((and (pair? (car l)) (symbol? (car (car l)))) (loop (cdr l) options flags (cons (accessors (car (car l)) options (cdr (car l))) fields)))
              ((option-of (car l)) => (r7:lambda (o) (loop (cdr l) (apply-option options o) flags fields)))
              ((%keyword? (car l))
               (let ((name (%keyword->string (car l))))
                 (cond ((member name '("opaque" "macros")) (loop (cdr l) options (cons (cons name #t) flags) fields))
                       ((and (member name '("id" "extender" "constructor" "copier" "predicate" "prefix" "type-exhibitor" "implementer")) (pair? (cdr l)))
                        (loop (cddr l) options (cons (cons name (cadr l)) flags) fields))
                       (else (bad)))))
              (else (bad)))))
    (define-syntax %gambit-define-type           ; the type of name, below super, whose fields are `inherited' as (name flags init)
      (r7:lambda (x)
        (syntax-case x ()
          ((k super inherited name argument ...)
           (let* ((parsed (gambit-parse-type-arguments (syntax->datum #'(argument ...)) (r7:lambda () (syntax-violation 'define-type "Ill-formed special form" x))))
                  (flags (car parsed)) (own (cdr parsed)) (before (syntax->datum #'inherited))
                  (at (datum->syntax #'name 'here)))
             (r7:define (id symbol) (datum->syntax #'name symbol))
             (r7:define (joined . parts) (id (string->symbol (apply string-append (map (r7:lambda (p) (if (string? p) p (symbol->string p))) parts)))))
             (r7:define (flag key default) (cond ((assoc key flags) => cdr) (else (default))))
             (r7:define (none) #f)
             (let* ((plain (syntax->datum #'name))
                    (prefix (flag "prefix" (r7:lambda () '||)))
                    (identity (flag "id" none))
                    (extender (flag "extender" none))
                    (constructor (flag "constructor" (r7:lambda () (string->symbol (string-append (symbol->string prefix) "make-" (symbol->string plain))))))
                    (copier (flag "copier" (r7:lambda () (and constructor (string->symbol (string-append (symbol->string prefix) (symbol->string plain) "-copy"))))))
                    (predicate (flag "predicate" (r7:lambda () (string->symbol (string-append (symbol->string prefix) (symbol->string plain) "?")))))
                    (all (append before (map (r7:lambda (f) (list (car f) (cadr f) (car (cddr f)))) own)))
                    (type (joined "##type-" plain))
                    (description (string-append "##type-" (number->string (length all)) "-" (symbol->string (or identity plain))))
                    (parameters (if (pair? constructor) (cdr constructor)
                                    (let loop ((l all)) (cond ((null? l) '()) ((odd? (quotient (cadr (car l)) 8)) (loop (cdr l))) (else (cons (car (car l)) (loop (cdr l))))))))
                    (bits (+ (if (assoc "opaque" flags) 1 0) (if extender 2 0) (if (assoc "macros" flags) 4 0) (if constructor 8 0) (if identity 16 0)))
                    (make-type (datum->syntax #'name '|##structure|)) (ref (datum->syntax #'name '|##structure-ref|)) (put (datum->syntax #'name '|##structure-set!|))
                    (copy (datum->syntax #'name '|##structure-copy|)) (of-type (datum->syntax #'name '|##structure-instance-of?|)) (type-id (datum->syntax #'name '|##type-id|))
                    (type-type (datum->syntax #'name '|##type-type|))
                    (symbol-of (datum->syntax #'name (if identity 'string->symbol 'string->uninterned-symbol))))
               (r7:define (own-definitions l index)
                 (if (null? l) '()
                     (let* ((f (car l)) (getter (list-ref f 3)) (setter (list-ref f 4)) (fsetter (list-ref f 5)))
                       (r7:define (the given suffix) (if (eq? given #t) (joined prefix plain "-" (car f) suffix) (id given)))
                       (append
                        (if getter (with-syntax ((get (the getter "")) (i index) (type type) (ref ref))
                                     (list #'(define (get x) (ref x i type get)))) '())
                        (if setter (with-syntax ((set (the setter "-set!")) (i index) (type type) (put put))
                                     (list #'(define (set x v) (put x v i type set)))) '())
                        (if fsetter (with-syntax ((set (the fsetter "-set")) (i index) (type type) (put put) (ref ref) (copy copy))
                                      (list #'(define (set x v) (ref x i type set) (let ((y (copy x))) (put y v i type set) y)))) '())
                        (own-definitions (cdr l) (+ index 1))))))
               (with-syntax ((type type) (description description) (symbol-of symbol-of) (bits bits) (quoted-name (id plain)) (make-type make-type) (type-type type-type)
                             (described (datum->syntax #'k (list->vector (apply append (map (r7:lambda (f) (list (car f) (cadr f) (car (cddr f)))) own))))))
                 (with-syntax (((definition ...)
                                (append
                                 (list #'(define type (make-type type-type (symbol-of description) 'quoted-name bits super 'described)))
                                 (if constructor
                                     (with-syntax ((make (id (if (pair? constructor) (car constructor) constructor)))
                                                   ((parameter ...) (map id parameters))
                                                   ((value ...) (map (r7:lambda (f) (if (memq (car f) parameters) (id (car f)) (datum->syntax #'k (list 'quote (car (cddr f)))))) all)))
                                       (list #'(define (make parameter ...) (make-type type value ...))))
                                     '())
                                 (if predicate
                                     (with-syntax ((test (id predicate)) (of-type of-type) (type-id type-id))
                                       (list #'(define (test x) (of-type x (type-id type)))))
                                     '())
                                 (if copier
                                     (with-syntax ((copy-it (id copier)) (copy copy) (of-type of-type) (type-id type-id) (ref ref))
                                       (list #'(define (copy-it x) (if (not (of-type x (type-id type))) (ref x 0 type copy-it)) (copy x))))
                                     '())
                                 (own-definitions own (+ 1 (length before)))
                                 (cond ((flag "type-exhibitor" none) => (r7:lambda (e) (with-syntax ((exhibit (id e))) (list #'(define (exhibit) type))))) (else '()))
                                 (cond ((flag "implementer" none) => (r7:lambda (e) (with-syntax ((implement (id e))) (list #'(define-syntax implement (syntax-rules () ((_) (begin))))))))
                                       (else '()))
                                 (if extender
                                     (with-syntax ((extend (id extender)) (fields (datum->syntax #'k all)) (define-below (datum->syntax #'k '%gambit-define-type)))
                                       (list #'(define-syntax extend (syntax-rules () ((_ . arguments) (define-below type fields . arguments))))))
                                     '()))))
                   #'(begin definition ...)))))))))
    (define-syntax define-type
      (syntax-rules ()
        ((_ name argument ...) (%gambit-define-type #f () name argument ...))))
    ;; (define-structure name field ...): make-name, name?, name-field and name-field-set!. The type is made as those of (gambit) are; its names are the user's.
    (define-syntax define-structure
      (r7:lambda (x)
        (syntax-case x ()
          ((k name field ...)
           (let* ((named (r7:lambda parts (datum->syntax #'name (string->symbol (apply string-append (map (r7:lambda (p) (if (string? p) p (symbol->string (syntax->datum p)))) parts))))))
                  (fields (syntax->list #'(field ...))))
             (with-syntax ((type (named "##type-" #'name)) (make (named "make-" #'name)) (test (named #'name "?"))
                           ((get ...) (map (r7:lambda (f) (named #'name "-" f)) fields))
                           ((set ...) (map (r7:lambda (f) (named #'name "-" f "-set!")) fields))
                           ((i ...) (let loop ((l fields) (i 1)) (if (null? l) '() (cons i (loop (cdr l) (+ i 1))))))
                           ((described ...) (apply append (map (r7:lambda (f) (list f 0 #f)) fields)))
                           (make-type (datum->syntax #'k '|##structure|)) (of-type (datum->syntax #'k '|##structure-instance-of?|)) (type-type (datum->syntax #'k '|##type-type|))
                           (ref (datum->syntax #'k '|##structure-ref|)) (put (datum->syntax #'k '|##structure-set!|)) (new-id (datum->syntax #'k 'gensym)) (type-id (datum->syntax #'k '|##type-id|)))
               #'(begin
                   (define type (let ((id (new-id 'name))) (make-type type-type id 'name 8 #f '#(described ...))))
                   (define (make field ...) (make-type type field ...))
                   (define (test x) (of-type x (type-id type)))
                   (define (get x) (ref x i type get)) ...
                   (define (set x v) (put x v i type set)) ...)))))))))
