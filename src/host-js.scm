;; JavaScript as a host: the (js "...") bodies of define-host, in programs for WebAssembly. docs/HOST-JS.md.
;;
;; The compiler writes the bodies next to prog.wasm, into prog.js, as ordinary functions: so a page needs no `new Function'. prog.wasm imports them from a
;; module whose name holds a hash of prog.js, so that files that do not belong together are refused. The loader, runtime/wasm/tower.js, gives prog.js what it
;; cannot do alone: to read and to answer in our memory, which no body ever sees.
;;
;; A call is a primitive, %js:N, between checks and conversions written here in Scheme. What JavaScript cannot give in one word, strings and bytes, is kept
;; under a number: the program asks how long it is, makes room, and has it copied, as threads may switch in between (lib/js.scm).

(define-record js-function
  number name
  params                                 ; ((name . type) ...)
  result
  kind                                   ; name expression statements
  text file line
  calls-back)                            ; may the body call a procedure of ours while it runs?

(define js-functions '())                ; in reverse order
;; The types (function (T ...) R) of parameters, (number T ... R): each has its imports, cNaI for the I-th argument and cNr for the result
(define js-signatures '())

;; In a program that loads modules, and in a module, each file of JavaScript is compiled alone, and they share the loader's tables. So what is
;; a count in a program by itself is there a number made of what it stands for, the same in every file.
(define (js-shared?) (and (or wasm-with-modules? wasm-side-module) #t))
(define (js-hash s limit) (modulo (content-hash s) limit))

;; A type of define-host-type, or `js', number 0, which is anything: class, release: text, or ""
(define-record js-type name number class release)
(define js-types (list (make-js-type 'js 0 "" "")))
(define (js-find-type base) (find (lambda (t) (eq? (js-type-name t) base)) js-types))
(define (js-descriptor t) (symbol-append '%type: (js-type-name t)))

;; ---- How a body is read ----------------------------------------------------------------------------------------

;; A dotted name is applied to the parameters. A text with `;' or the word `return' is statements. All else is an expression.
(define (js-text-kind s)
  (let ((n (string-length s)))
    (define (part? c) (or (char-alphabetic? c) (char-numeric? c) (char=? c #\_) (char=? c #\$)))
    (define (every-char? ok?) (let loop ((i 0)) (or (= i n) (and (ok? (string-ref s i)) (loop (+ i 1))))))
    (define (return-at? i)
      (and (<= (+ i 6) n) (string=? (substring s i (+ i 6)) "return")
           (or (= i 0) (not (or (part? (string-ref s (- i 1))) (char=? (string-ref s (- i 1)) #\.))))
           (or (= (+ i 6) n) (not (part? (string-ref s (+ i 6)))))))
    (cond ((and (> n 0) (not (char-numeric? (string-ref s 0))) (not (char=? (string-ref s 0) #\.))
                (every-char? (lambda (c) (or (part? c) (char=? c #\.)))))
           'name)
          (else
           (let loop ((i 0) (inside #f))          ; inside: the quote that will end this string
             (cond ((>= i n) 'expression)
                   (inside (let ((c (string-ref s i))) (loop (+ i (if (char=? c #\\) 2 1)) (if (char=? c inside) #f inside))))
                   (else (let ((c (string-ref s i)))
                           (cond ((or (char=? c #\") (char=? c #\') (char=? c #\`)) (loop (+ i 1) c))
                                 ((or (char=? c #\;) (return-at? i)) 'statements)
                                 (else (loop (+ i 1) #f)))))))))))

(define js-reserved
  '("arguments" "await" "break" "case" "catch" "class" "const" "continue" "debugger" "default" "delete" "do" "else" "enum" "eval" "export" "extends" "false"
    "finally" "for" "function" "if" "implements" "import" "in" "instanceof" "interface" "let" "new" "null" "package" "private" "protected" "public" "return"
    "static" "super" "switch" "this" "throw" "true" "try" "typeof" "var" "void" "while" "with" "yield"))
(define (js-parameter name)
  (let ((s (symbol->string name)))
    (define (ok? i) (let ((c (string-ref s i))) (or (char-alphabetic? c) (char=? c #\_) (char=? c #\$) (and (> i 0) (char-numeric? c)))))
    (if (not (and (let loop ((i 0)) (or (= i (string-length s)) (and (ok? i) (loop (+ i 1))))) (not (member s js-reserved))))
        (error "this parameter of a host function is not a name in JavaScript, use another:" name))
    s))

;; ---- Types -------------------------------------------------------------------------------------------------------

;; (type low high): numbers that are a `number' there, and those that are a BigInt. #f: any fixnum
(define js-numbers
  '((int -2147483648 2147483647) (unsigned 0 4294967295) (int8 -128 127) (int16 -32768 32767) (int32 -2147483648 2147483647)
    (uint8 0 255) (uint16 0 65535) (uint32 0 4294967295) (ssize #f #f) (size 0 #f)))
(define js-big-numbers '((long #f #f) (int64 #f #f) (uint64 0 #f)))

(define (js-text-type? base) (memq base '(string bytes buffer)))
;; A result (promise T): the body is async, the call returns the number of the promise, and a second import, %js:Nw, gives what it was settled with.
(define (js-promise? type) (type-is? type 'promise))
(define (js-settled-type type) (if (js-promise? type) (cadr type) type))
(define (js-buffer? p) (let ((t (cdr p))) (eq? (if (type-is? t 'maybe) (cadr t) t) 'buffer)))
;; Is the call made in two steps? The first returns a number, under which the loader keeps the answer: for a promise, and for a body that calls back,
;; during which much may happen.
(define (js-two-step? f) (or (js-function-calls-back f) (js-promise? (js-function-result f))))
(define (js-check-type type result? form)
  (if (js-function-type? type)
      (begin
        (if result? (host-error "a js body cannot return a function yet, in" form))
        (for-each (lambda (t) (if (js-function-type? t) (host-error "a procedure cannot take one, in" form)) (js-check-type t #t form)) (cadr (js-base type)))
        (let ((r (caddr (js-base type))))
          (if (or (js-function-type? r) (js-promise? r) (js-buffer-type? r)) (host-error "a procedure for JavaScript cannot return that, in" form))
          (if (not (eq? r 'void)) (js-check-type r #f form))))
      (js-check-value-type type result? form)))
(define (js-base type) (if (type-is? type 'maybe) (cadr type) type))
(define (js-function-type? type) (type-is? (js-base type) 'function))
;; (function (T ...) R sync): what JavaScript gets also answers at once when the program is not in a call
(define (js-sync-type? type) (and (memq 'sync (cdddr (js-base type))) #t))
;; A program that may give JavaScript a procedure: what comes before it, and before the exit at its end
(define (js-gives-procedures?)
  (any (lambda (f) (any (lambda (p) (js-function-type? (cdr p))) (js-function-params f))) js-functions))
(define (js-preparing)
  (if (js-gives-procedures?) '((set-global! host-release! (call (global %js-releasing) (global host-release!)))) '()))
(define (js-lingering) (if (js-gives-procedures?) '((call (global %js-linger))) '()))
(define (js-buffer-type? type) (eq? (js-base type) 'buffer))
(define (js-check-value-type type result? form)
  (let* ((type (if result? (js-settled-type type) type)) (base (if (type-is? type 'maybe) (cadr type) type)))
    (if (not (or (assq base js-numbers) (assq base js-big-numbers) (memq base '(double float bool char char32 string bytes buffer))
                 (js-find-type base) (and result? (eq? type 'void))))
        (host-error (string-append "host type " (with-output-to-string (lambda () (write type))) " is not possible with a js body yet, in") form))))

;; Is v acceptable? The same as for C; strings may hold a 0.
(define (js-check type v trap)
  (let ((base (if (type-is? type 'maybe) (cadr type) type)))
    (define (unless-ok ok) `(if ,ok ,v ,trap))
    (define (integer low high)
      (unless-ok (cond (high `(if (fixnum? ,v) (if (>= ,v ,low) (<= ,v ,high) #f) #f))
                       (low `(if (fixnum? ,v) (>= ,v ,low) #f))
                       (else `(fixnum? ,v)))))
    (define check
      (cond ((assq base js-numbers) => (lambda (e) (integer (cadr e) (caddr e))))
            ((assq base js-big-numbers) => (lambda (e) (integer (cadr e) (caddr e))))
            ((js-find-type base) => (lambda (t) (unless-ok (if (eq? base 'js) `(%js-any? ,v) `(%js-object? ,v ,(js-descriptor t))))))
            (else (case base
                    ((double float) `(if (flonum? ,v) ,v (if (fixnum? ,v) (fixnum->flonum ,v) ,trap)))
                    ((bool) v)
                    ((char) (unless-ok `(if (char? ,v) (< (char->integer ,v) 256) #f)))
                    ((char32) (unless-ok `(char? ,v)))
                    (else (unless-ok `(%js-string? ,v)))))))   ; a string of the core: see lib/js.scm
    (if (type-is? type 'maybe) `(if ,v ,check #f) check)))

;; ---- The primitive: how operands go there, and what comes back ----------------------------------------------------

;; -> ((letter . tree) ...), the wasm parameters for the i-th operand
(define (js-operands type i)
  (let* ((base (if (type-is? type 'maybe) (cadr type) type))
         (word `($n ,i)) (address `(i32.wrap_i64 ,word)))
    (cond ((type-is? base 'function)      ; the number of the procedure, a fixnum from %js-function; 0 for #f
           (let ((number `(i32.wrap_i64 ,(wasm-unfix word))))
             (list (cons "i" (if (type-is? type 'maybe) `(choose i (i64.eq ,word (l #x05)) (i 0) ,number) number)))))
          ((js-find-type base)            ; the slot of the object, which its record holds: 0 for #f
           (let ((slot `(i32.wrap_i64 ,(wasm-unfix `(i64.load 14 (i32.wrap_i64 ,word))))))
             (list (cons "i" (if (type-is? type 'maybe) `(choose i (i64.eq ,word (l #x05)) (i 0) ,slot) slot)))))
          ((assq base js-numbers) (list (cons "D" `(f64.convert_i64_s ,(wasm-unfix word)))))
          ((assq base js-big-numbers) (list (cons "L" (wasm-unfix word))))
          ((js-text-type? base)           ; where the bytes are, and how many: -1 for #f
           (let ((length `(i32.wrap_i64 (i64.shr_u (i64.load 0 (i32.sub ,address (i 2))) (l 16)))))
             (list (cons "i" `(i32.add ,address (i 6)))
                   (cons "i" (if (type-is? type 'maybe) `(choose i (i64.eq ,word (l #x05)) (i -1) ,length) length)))))
          (else (case base
                  ((double float) (list (cons "D" `(%n ,i))))
                  ((bool) (list (cons "i" `(i64.ne ,word (l #x05)))))
                  (else (list (cons "i" `(i32.wrap_i64 (i64.shr_u ,word (l 8)))))))))))

;; -> (letter of the wasm result, template kind, what the compiler knows of the value, tree of the word or double from the call)
(define (js-result type)
  (let ((base (if (type-is? type 'maybe) (cadr type) type)))
    (cond ((eq? base 'void) (list "" 'n 'none (lambda (call) call)))
          ((assq base js-numbers) (list "D" 'w 'fix (lambda (call) (wasm-fix `(i64.trunc_f64_s ,call)))))
          ((assq base js-big-numbers) (list "L" 'w 'fix (lambda (call) (wasm-fix call))))
          ((js-find-type base) (list "i" 'w 'fix (lambda (call) (wasm-fix `(i64.extend_i32_u ,call)))))           ; the slot of the object
          ((js-text-type? base) (list "i" 'w 'fix (lambda (call) (wasm-fix `(i64.extend_i32_u ,call)))))       ; the number of the answer
          (else (case base
                  ((double float) (list "D" 'd 'flo (lambda (call) call)))
                  ((bool) (list "i" 't 'bool (lambda (call) call)))
                  (else (list "i" 'w 'char (lambda (call) `(i64.or (i64.shl (i64.extend_i32_u ,call) (l 8)) (l #x85))))))))))

;; ---- The expansion ---------------------------------------------------------------------------------------------------

(define (js-op n) (string->symbol (string-append "%js:" (if (number? n) (number->string n) n))))

(define (js-same-function params result kind text calls-back)
  (find (lambda (f) (and (eq? kind (js-function-kind f)) (eq? calls-back (js-function-calls-back f)) (equal? text (js-function-text f))
                         (equal? params (js-function-params f)) (equal? result (js-function-result f))))
        js-functions))
(define (js-add-function! name params result kind body calls-back)
  ;; The same body with the same types is one function, however often it is written
  (let ((same (js-same-function params result kind (host-code-text body) calls-back)))
    (if same
        (js-function-number same)
        (js-new-function! name params result kind body calls-back))))
(define (js-new-function! name params result kind body calls-back)
  (let* ((f (make-js-function (length js-functions) name params result kind (host-code-text body) (host-code-file body) (host-code-line body) calls-back))
         (n (js-function-number f)))
    (if (eq? kind 'name) #f (for-each (lambda (p) (js-parameter (car p))) params))
    (set! js-functions (cons f js-functions))
    (cond (calls-back (add-runtime-procedure! (js-op n) (length params)))      ; it needs our stack and heap: see `js-runtime-functions'
          (else (add-primitive! (js-op n) (length params) (if (js-two-step? f) 'fix (caddr (js-result result))))))
    (if (js-two-step? f)
        (add-primitive! (js-wait-op n) (+ 1 (length (filter js-buffer? params))) (caddr (js-result (js-settled-type result)))))
    n))
(define (js-wait-op n) (js-op (string-append (number->string n) "w")))

;; (define-host-constant name (js-function (parameter ...)) (js "...")): a function of prog.js, in the table tower$texts, where a body finds it by
;; its number, which is the value of name. So many texts of one shape need one define-host between them, which takes the number, and nothing of
;; their own in prog.wasm. The same text is one function.
(define js-texts '())                   ; in reverse order: the functions, as JavaScript
(define js-text-numbers (make-table))
(define (js-add-text! params body)
  (let* ((text (host-code-text body))
         (list (string-append "(" (string-join (map js-parameter params) ", ") ")"))
         (function (case (js-text-kind text)
                     ((expression) (string-append list " => (\n" text "\n)"))
                     (else (string-append "function " list " {\n" text "\n}")))))
    (or (table-ref js-text-numbers function #f)
        (let ((n (if (js-shared?) (js-hash function 2147483647) (table-count js-text-numbers))))
          (table-set! js-text-numbers function n)
          (set! js-texts (cons function js-texts))
          n))))

;; The number of the signature of a parameter (function (T ...) R), with its operations
(define (js-signature-number types)
  (cond ((find (lambda (s) (equal? (cdr s) types)) js-signatures) => car)
        (else
         (let* ((k (length js-signatures)) (result (list-ref types (- (length types) 1))) (n (- (length types) 1)))
           (set! js-signatures (cons (cons k types) js-signatures))
           (for-each (lambda (i) (add-primitive! (js-argument-op k i) 0 (caddr (js-result (list-ref types i))))) (iota n))
           (add-primitive! (js-result-op k) (if (eq? result 'void) 1 2) 'none)
           k))))
(define (js-argument-op k i) (js-op (string-append "c" (number->string k) "a" (number->string i))))
(define (js-result-op k) (js-op (string-append "c" (number->string k) "r")))

;; Under which the loader holds a procedure that is given to JavaScript: its signature, and whether it is sync. (It is part of a key of 53 bits.)
(define (js-signature-kind types sync?)
  (let ((k (js-signature-number types)))
    (+ (* 2 (if (js-shared?) (js-hash (with-output-to-string (lambda () (write types))) 524288) k)) (if sync? 1 0))))

;; What the dispatcher of lib/js.scm calls, with the procedure and the number of the call: it takes the arguments, and returns what calls the procedure
(define (js-invoker name type)
  (let* ((args (cadr type)) (result (caddr type))
         (k (js-signature-number (append args (list result))))
         (names (map (lambda (i) (js-op (string-append "c" (number->string i)))) (iota (length args))))
         (procedure (js-op "procedure")) (call (js-op "call")) (value (js-op "value")) (x (js-op "x"))
         (failed `(raise (%js-failure '#(,name) (%js-error))))
         (applied (cons procedure names)))
    `(lambda (,procedure ,call)
       (let* ,(map (lambda (v t i) (list v (from-host t (js-answer t (list (js-argument-op k i)) failed)))) names args (iota (length args)))
         (lambda ()
           ,(if (eq? result 'void)
                `(begin ,applied (,(js-result-op k) ,call))
                `(let* ((,value ,applied)
                        (,x ,(js-check result (to-host name 'result result value) `(%trap 'host-argument ,value '#(,name result ,result)))))
                   (,(js-result-op k) ,call ,x))))))))

;; The definition's parameters and body. constant?: the text is an expression, whatever it looks like.
(define (js-expand-function form name params result bodies constant? calls-back)
  (js-check-type result #t form)
  (for-each (lambda (p) (js-check-type (cdr p) #f form)) params)
  (let* ((body (js-select-body bodies form))
         (kind (let ((kind (js-text-kind (host-code-text body))))
                 ;; As in C, the name of a parameter is that parameter; here also what begins with it, as s.length
                 (if (and (eq? kind 'name) (or constant? (assq (string->symbol (car (string-split (host-code-text body) "."))) params)))
                     'expression
                     kind)))
         (number (js-add-function! name params result kind body calls-back))
         (indices (iota (length params)))
         (given (map (lambda (i) (js-op (string-append "p" (number->string i)))) indices))
         (values (map (lambda (p v)
                        (let ((trap `(%trap 'host-argument ,v '#(,name ,(car p) ,(cdr p)))))
                          (if (js-function-type? (cdr p))
                              (let* ((type (js-base (cdr p)))
                                     (number `(if (procedure? ,v)
                                                  (%js-function ,v ,(js-invoker name type)     ; its kind: the signature, and whether it is sync
                                                                ,(js-signature-kind (append (cadr type) (list (caddr type))) (js-sync-type? type)))
                                                  ,trap)))
                                (if (type-is? (cdr p) 'maybe) `(if ,v ,number #f) number))
                              (js-check (cdr p) (to-host name (car p) (cdr p) v) trap))))
                      params given))
         (checked (map (lambda (i) (js-op (string-append "a" (number->string i)))) indices))
         (call (cons (js-op number) checked))
         (failed `(raise (%js-failure '#(,name) (%js-error)))))     ; what was thrown is taken before the call: threads may switch at it
    (list given
          `(let ,(map list checked values)
             ,(if (or calls-back (js-promise? result))
                  (let* ((ticket (js-op "t"))
                         (buffers (js-append-map* (lambda (p v) (if (js-buffer? p) (list v) '())) params checked))
                         (take (cons (js-wait-op number) (cons ticket buffers))))
                    ;; After a body that calls back, no thread may switch until we have looked: %js-done
                    `(let ((,ticket ,call))
                       (if (%js-failed?)
                           ,(if calls-back `(let ((,(js-op "e") (%js-error))) (%js-done) (raise (%js-failure '#(,name) ,(js-op "e")))) failed)
                           (begin ,@(if (js-promise? result) (append (if calls-back '((%js-done)) '()) `((%js-await ,ticket))) '())
                                  ,(if (and calls-back (not (js-promise? result)))
                                       `(begin ,(js-answer result take `(begin (%js-done) ,failed) '(%js-done)))
                                       (js-answer (js-settled-type result) take failed))))))
                  (js-answer result call failed))))))

;; What a call returns, or raises. after: what to do once nothing can get lost if threads switch
(define (js-answer result call failed . after)
  (define (then value)
    (cond ((null? after) value)
          ((eq? value (js-op "r")) `(begin ,(car after) ,value))
          (else `(let ((,(js-op "v") ,value)) ,(car after) ,(js-op "v")))))
  (if (eq? result 'void)
      `(begin ,call (if (%js-failed?) ,failed ,(then '(if #f #f))))
      (let* ((base (if (type-is? result 'maybe) (cadr result) result))
             (answer (js-op "r"))
             (rest (lambda (value) `(let ((,answer ,call)) (if (%js-failed?) ,failed ,value)))))
        (cond ((js-text-type? base) (rest (if (null? after) `(%js-answer ,answer) `(begin ,(car after) (%js-answer ,answer)))))
              ((js-find-type base)    ; its record is made before the call, so that nothing can come between: see $js-adopt
               => (lambda (t)
                    `(let ((,(js-op "f") (%record ,(js-descriptor t) 0)))
                       ,(rest (then `(%js-adopt ,answer ,(js-op "f")))))))
              (else (rest (then answer)))))))

;; (define-host-type name (js "Class") [(release (js "text"))]). The class may be "", or a name that is no class: then there is nothing to check.
(define (js-expand-type form)
  (let* ((name (car form))
         (release? (lambda (x) (and (pair? x) (eq? (car x) 'release))))
         (release (find release? (cdr form)))
         (class (host-code-text (js-select-body (filter (lambda (x) (not (release? x))) (cdr form)) form)))
         (release (if release (host-code-text (js-select-body (cdr release) form)) ""))
         (number (+ host-type-count 1)))
    (host-syntax (not (type-value name)) "this host type exists already:" form)
    (host-syntax (< number 256) "too many host types:" form)
    (set! host-type-count number)
    (set! host-types (cons (make-host-type name #f #f number) host-types))
    (let ((t (make-js-type name (if (js-shared?) (+ 256 (js-hash (symbol->string name) 1073741824)) number) class release)))
      (set! js-types (cons t js-types))
      `(begin
         ;; Assigned, not defined: a definition that a macro of R7RS makes is renamed, and define-host names the descriptor as it is.
         (set! ,(js-descriptor t) (%record #t ',name '(address) (lambda (it) (%js-release it))))
         (define (,(theirs (symbol-append name '?)) x) (%record? x ,(js-descriptor t)))))))

(define (js-select-body bodies form)
  (let ((target host-target))
    (set! host-target 'js)
    (let ((body (select-body bodies form)))
      (set! host-target target)
      body)))

;; ---- For the back end ------------------------------------------------------------------------------------------------

(define (js-append-map* f a b) (apply append (map f a b)))

;; What the program asks of the loader besides the bodies: see lib/js.scm
(define js-runtime-imports '(("take" . "ii>") ("length" . "i>i") ("error" . ">i") ("message" . "i>i") ("drop" . "i>") ("settled" . "i>i")
                             ("procedure" . "ii>i") ("moved" . "ii>") ("frame" . ">i") ("event" . ">i") ("own" . "i>i") ("threw" . "iii>") ("rejected" . "iii>i")
                             ("forget" . "i>i") ("dropped" . ">i")))

(define (js-parameter-letters f)
  (string-append* (js-append-map* (lambda (p i) (map car (js-operands (cdr p) i))) (js-function-params f) (iota (length (js-function-params f))))))
(define (js-signature f)
  (string-append (js-parameter-letters f) ">" (if (js-two-step? f) "i" (car (js-result (js-function-result f))))))
(define (js-wait-signature f)
  (string-append "i" (string-append* (map (lambda (p) "i") (filter js-buffer? (js-function-params f)))) ">" (car (js-result (js-settled-type (js-function-result f))))))
(define (js-result-operands type)        ; of cNr: the value, as a parameter of this type
  (if (eq? type 'void) '() (js-operands type 1)))
(define (js-signature-imports s)
  (let* ((k (car s)) (types (cdr s)) (n (- (length types) 1)) (result (list-ref types n)))
    (append (map (lambda (i) (cons (js-argument-op k i) (string-append ">" (car (js-result (list-ref types i)))))) (iota n))
            (list (cons (js-result-op k) (string-append "i" (string-append* (map car (js-result-operands result))) ">"))))))

;; Is the program's side of the bridge to JavaScript needed? Where modules can be loaded, a module may bring bodies to a program that has none.
(define (js-bridged?) (or (pair? js-functions) (and wasm-with-modules? #t)))

;; (name . signature) of the imports of the module that is being written: none without js bodies
(define (js-imports)
  (if (not (js-bridged?)) '()
      (let ((l (reverse js-functions)))
        (append (map (lambda (f) (cons (js-op (js-function-number f)) (js-signature f))) l)
                (map (lambda (f) (cons (js-wait-op (js-function-number f)) (js-wait-signature f))) (filter js-two-step? l))
                (append-map js-signature-imports (reverse js-signatures))
                (map (lambda (i) (cons (js-op (car i)) (cdr i))) js-runtime-imports)))))

(define (js-import-place name)          ; (module . field), or #f
  (let ((s (symbol->string name)))
    (and (string-prefix? "%js:" s) (cons (js-module-name) (substring s 4 (string-length s))))))

(define (js-templates)
  (define none? (not (js-bridged?)))      ; then what lib/js.scm does is never reached
  (define (runtime name kind tree otherwise) (list name kind (if none? otherwise tree)))
  (define (call-template op result operands)
    (list op (cadr result) ((cadddr result) `(call ,op ,@operands))))
  (define (start f)
    (call-template (js-op (js-function-number f))
                   (if (js-two-step? f) (list "i" 'w 'fix (lambda (call) (wasm-fix `(i64.extend_i32_u ,call)))) (js-result (js-function-result f)))
                   (js-append-map* (lambda (p i) (map cdr (js-operands (cdr p) i))) (js-function-params f) (iota (length (js-function-params f))))))
  (define (wait f)                      ; operands: the number of the answer, and the buffers, to be copied back where they are now
    (call-template (js-wait-op (js-function-number f)) (js-result (js-settled-type (js-function-result f)))
                   (cons `(i32.wrap_i64 ,(wasm-unfix '($n 0)))
                         (map (lambda (i) `(i32.add (i32.wrap_i64 ($n ,(+ i 1))) (i 6))) (iota (length (filter js-buffer? (js-function-params f))))))))
  (append
   (map start (remove js-function-calls-back js-functions))
   (map wait (filter js-two-step? js-functions))
   (append-map (lambda (s)
                  (let* ((k (car s)) (types (cdr s)) (n (- (length types) 1)) (result (list-ref types n)))
                    (cons (call-template (js-result-op k) (js-result 'void)
                                         (cons `(i32.wrap_i64 ,(wasm-unfix '($n 0))) (map cdr (js-result-operands result))))
                          (map (lambda (i) (call-template (js-argument-op k i) (js-result (list-ref types i)) '())) (iota n)))))
                js-signatures)
   (list (runtime '%js-failed? 't `(i32.load 0 (i ,wasm-raised)) '(i 0))
         (runtime '%js-error 'w (wasm-fix `(i64.extend_i32_u (call ,(js-op "error")))) '(l 5))
         (runtime '%js-length 'w (wasm-fix `(i64.extend_i32_u (call ,(js-op "length") (i32.wrap_i64 ,(wasm-unfix '$1))))) '(l 5))
         (runtime '%js-message 'w (wasm-fix `(i64.extend_i32_u (call ,(js-op "message") (i32.wrap_i64 ,(wasm-unfix '$1))))) '(l 5))
         (runtime '%js-settled? 't `(call ,(js-op "settled") (i32.wrap_i64 ,(wasm-unfix '$1))) '(i 1))
         (runtime '%js-take! 'n `(call ,(js-op "take") (i32.wrap_i64 ,(wasm-unfix '$1)) (i32.add (i32.wrap_i64 $2) (i 6))) '(seq))
         (runtime '%js-adopt 'w `(call $js-adopt (i32.wrap_i64 ,(wasm-unfix '$1)) $2) '(l 5))
         (runtime '%js-release 'n '(call $js-release $1) '(seq))
         (runtime '%js-hold! 'n '(global.set held (global.get thread)) '(seq))        ; see $breath-due
         (runtime '%js-lingers! 'n '(global.set lingers (i 1)) '(seq))            ; see %js-linger
         (runtime '%js-done 'n '(global.set inside (i32.sub (global.get inside) (i 1))) '(seq))
         (runtime '%js-procedure 'w `(call $js-procedure $1 $2 (i32.wrap_i64 ,(wasm-unfix '$3))) '(l 5))
         (runtime '%js-held 'w `(call $js-entry (i32.wrap_i64 ,(wasm-unfix '$1)) (i 0)) '(l 5))
         (runtime '%js-invoker 'w `(call $js-entry (i32.wrap_i64 ,(wasm-unfix '$1)) (i 8)) '(l 5))
         (runtime '%js-set-dispatcher! 'n '(call $js-store (i 0) $1 (l 0)) '(seq))
         (runtime '%js-frame 'w (wasm-fix `(i64.extend_i32_u (call ,(js-op "frame")))) '(l 5))
         (runtime '%js-event 'w (wasm-fix `(i64.extend_i32_s (call ,(js-op "event")))) '(l 5))
         (runtime '%js-own 'w (wasm-fix `(i64.extend_i32_u (call ,(js-op "own") (i32.wrap_i64 ,(wasm-unfix '$1))))) '(l 5))
         (runtime '%js-threw 'n `(call ,(js-op "threw") (i32.wrap_i64 ,(wasm-unfix '$1)) (i32.add (i32.wrap_i64 $2) (i 6))
                                        (i32.wrap_i64 (i64.shr_u (i64.load 0 (i32.sub (i32.wrap_i64 $2) (i 2))) (l 16)))) '(seq))
         (runtime '%js-rejected 't `(call ,(js-op "rejected") (i32.wrap_i64 ,(wasm-unfix '$1)) (i32.add (i32.wrap_i64 $2) (i 6))
                                          (i32.wrap_i64 (i64.shr_u (i64.load 0 (i32.sub (i32.wrap_i64 $2) (i 2))) (l 16)))) '(i 0))
         (runtime '%js-forget 'n '(call $js-forget $1) '(seq))
         (runtime '%js-dropped 'w (wasm-fix `(i64.extend_i32_u (call $js-dropped))) '(l 5))
         ;; Has this record a field 4?
         (list '%js-carries? 't '(i64.gt_u (i64.shr_u (i64.load 0 (i32.sub (i32.wrap_i64 $1) (i 2))) (l 16)) (l 4))))))

(add-primitive! '%js-failed? 0 'bool)
(add-primitive! '%js-error 0 'fix)
(add-primitive! '%js-length 1 'fix)
(add-primitive! '%js-take! 2 'none)
(add-primitive! '%js-message 1 'fix)
(add-primitive! '%js-settled? 1 'bool)
(add-primitive! '%js-adopt 2 'any)
(add-primitive! '%js-release 1 'none)
(add-primitive! '%js-carries? 1 'bool)
(add-primitive! '%js-done 0 'none)
(add-primitive! '%js-hold! 0 'none)
(add-primitive! '%js-lingers! 0 'none)
(add-primitive! '%js-procedure 3 'fix)
(add-primitive! '%js-held 1 'any)
(add-primitive! '%js-invoker 1 'any)
(add-primitive! '%js-set-dispatcher! 1 'none)
(add-primitive! '%js-frame 0 'fix)
(add-primitive! '%js-event 0 'fix)
(add-primitive! '%js-own 1 'fix)
(add-primitive! '%js-threw 2 'none)
(add-primitive! '%js-rejected 2 'bool)
(add-primitive! '%js-forget 1 'none)
(add-primitive! '%js-dropped 0 'fix)

;; A procedure of ours that runs for JavaScript, during a call: it must come back the way it was called. So it must not wait; and a continuation
;; from outside of it must not be called inside.
(define (js-error-operation text . self) (wasm-trap text (if (pair? self) (car self) 'self) '(l 5)))
(define (js-no-waiting . self) `((if (global.get depth) (,(apply js-error-operation "would block in a synchronous call" self)))))
;; An exit inside a callback must not leave it. A capture moves the top of the stack, so the height of a frame says nothing: $cut looks for the
;; frame of $back-end on its way to the mark, and answers 1 if it comes to it first.
(define (js-staying) `((if (i32.and (i32.ne (global.get depth) (i 0)) (i64.eq (i64.load 0 p) (code $back-end))) ((return (i 1))))))
(define (js-left to) `((if (i32.eq ,to (i 1)) (,(js-error-operation "a callback cannot be left by a continuation")))))
;; A continuation keeps the number of the callback that it was made in, 0 outside of all of them; the frame of $back-end has that of the one around.
(define (js-this-callback) (wasm-fix '(i64.extend_i32_u (global.get wasm-callback))))
(define (js-no-continuing k)
  `((if (i32.and (i32.ne (global.get depth) (i 0)) (i64.ne ,(wasm-field-of k 3) ,(js-this-callback)))
        (,(js-error-operation "a continuation cannot be called inside a callback")))))
;; The export _back: JavaScript calls the procedure of this number, during a call. $back-end returns to it.
;; The export _sync: it calls a sync function while the program has returned from _start or _resume. All threads are saved then, and the stack is
;; empty. We run on it, in a thread of our own (see %js-back), and no other runs. What the procedure allocates is above `kept', which moves up.
(define (js-entry-functions)
  `((_sync ((id i)) "" ()
      (global.set idle (i 1))
      (global.set back-sp (global.get high)) (global.set back-hp (global.get kept))
      (return_call _back id))
    (_back ((id i)) "" ((sp i) (hp i))
      (set sp (global.get back-sp)) (set hp (global.get back-hp))
      (global.set depth (i32.add (global.get depth) (i 1)))
      ,(wasm-push-frame '$back-end (js-this-callback))
      (global.set wasm-callbacks (i32.add (global.get wasm-callbacks) (i 1)))
      (global.set wasm-callback (global.get wasm-callbacks))
      (return_call $call-1 sp hp (call $js-entry (i 0) (i 0)) ,(wasm-fix '(i64.extend_i32_u id))))
    (segment $back-end ()
      (if (i32.eqz (global.get depth)) (,(wasm-trap 'callback-over '(l 5) '(l 5))))
      (global.set wasm-callback (i32.wrap_i64 (i64.shr_u ,(wasm-saved 1) (l 3))))
      ,(wasm-pop-frame 1)
      (global.set depth (i32.sub (global.get depth) (i 1)))
      (global.set back-sp sp) (global.set back-hp hp)
      (if (i32.and (global.get idle) (i32.eqz (global.get depth)))       ; back to what $schedule has left
          ((global.set idle (i 0)) (global.set kept hp) (global.set thread (l 5)) (global.set dynamic (l #x25))))
      (return))))

;; The names of those of them that start a body with calls-back: one for each such body of this file
(define (js-starting-functions)
  (map (lambda (f) (symbol-append '$ (js-op (js-function-number f)))) (filter js-function-calls-back js-functions)))
;; What the runtime has for objects, src/wasm-runtime.scm: the table at `handles', [address][bytes][new since the last collection][how many may be new].
;; Entry n is the record that stands for the object in slot n, or 0. The collector does not look there: an object that nobody else refers to is gone, and
;; its slot is emptied. So the same object has the same record, and `eq?' works.
(define (js-runtime-functions)
  (define at `(i32.add (i32.load 0 (i ,wasm-handles)) (i32.shl slot (i 3))))
  (define (procedure-entry id at) `(i32.add (i32.load 0 (i ,wasm-procedures)) (i32.add (i32.shl ,id (i 4)) ,at)))
  ;; A call of a body that calls back: the body's procedures run on our stack and allocate in our heap, above what is there now. So we publish where
  ;; both are, and take them back afterwards: a collection moves them.
  (define (starting f)
    (let* ((n (js-function-number f)) (params (js-function-params f))
           (names (map (lambda (i) (string->symbol (string-append "p" (number->string i)))) (iota (length params)))))
      (define (fill x)
        (cond ((not (pair? x)) x)
              ((eq? (car x) '$n) (list-ref names (cadr x)))
              ((eq? (car x) '%n) (wasm-flonum-value (list-ref names (cadr x))))
              ((memq (car x) '(l i d)) x)
              (else (map fill x))))
      `(procedure (,(js-op n) ,@names) ((r i))
         (global.set back-sp sp) (global.set back-hp hp)
         (global.set inside (i32.add (global.get inside) (i 1)))
         (set r (call ,(js-op n) ,@(js-append-map* (lambda (p i) (map (lambda (o) (fill (cdr o))) (js-operands (cdr p) i))) params (iota (length params)))))
         (set sp (global.get back-sp)) (set hp (global.get back-hp))
         ,(wasm-return-word (wasm-fix '(i64.extend_i32_u r))))))
  `(,@(map starting (filter js-function-calls-back js-functions))
    ;; The procedures that JavaScript holds, and what calls them, by number; number 0: the dispatcher. They are roots: see $collect
    ($js-store ((n i) (procedure L) (invoker L)) "" ((bytes i) (new i) (p i))
      (set bytes (i32.load 4 (i ,wasm-procedures)))
      (if (i32.ge_u (i32.shl n (i 4)) bytes)
          ((set new (i32.add (i32.shl n (i 5)) (i 1024)))
           (set p (call $place new))
           (memory.copy p (i32.load 0 (i ,wasm-procedures)) bytes)
           (i32.store 0 (i ,wasm-procedures) p) (i32.store 4 (i ,wasm-procedures) new)))
      (i64.store 0 ,(procedure-entry 'n '(i 0)) procedure)
      (i64.store 0 ,(procedure-entry 'n '(i 8)) invoker)
      (return))
    ($js-entry ((n i) (at i)) "L" () (return (i64.load 0 ,(procedure-entry 'n 'at))))
    ($js-procedure ((procedure L) (invoker L) (kind i)) "L" ((n i))       ; the number of a procedure: the same one for the same procedure and signature
      (set n (call ,(js-op "procedure") (i32.wrap_i64 procedure) kind))
      (call $js-store n procedure invoker)
      (return ,(wasm-fix '(i64.extend_i32_u n))))
    ($js-forget ((procedure L)) "" ((n i))                                  ; host-release!, under every signature it was given with
      (block done (loop again
        (set n (call ,(js-op "forget") (i32.wrap_i64 procedure)))
        (if (i32.eqz n) ((br done)))
        (call $js-store n (l 0) (l 0))
        (br again)))
      (return))
    ($js-dropped () "i" ((n i))                                              ; JavaScript has dropped the function of this number: 0 if none
      (set n (call ,(js-op "dropped")))
      (if n ((call $js-store n (l 0) (l 0))))
      (return n))
    ($js-adopt ((slot i) (fresh L)) "L" ((p i) (w L) (bytes i) (new i))         ; the record of the slot; if it has none, fresh
      (if (i32.eqz slot) ((return (l #x05))))
      (set bytes (i32.load 4 (i ,wasm-handles)))
      (if (i32.ge_u (i32.shl slot (i 3)) bytes)
          ((set new (i32.add (i32.shl slot (i 4)) (i 4096)))
           (set p (call $place new))
           (memory.copy p (i32.load 0 (i ,wasm-handles)) bytes)
           (i32.store 0 (i ,wasm-handles) p) (i32.store 4 (i ,wasm-handles) new)))
      (set p ,at)
      (set w (i64.load 0 p))
      (if (i64.ne w (l 0)) ((return w)))
      (i64.store 14 (i32.wrap_i64 fresh) ,(wasm-fix '(i64.extend_i32_u slot)))
      (i64.store 0 p fresh)
      (set new (i32.add (i32.load 8 (i ,wasm-handles)) (i 1)))
      (i32.store 8 (i ,wasm-handles) new)
      ;; Many new objects: collect at the next test for space, so that the dead ones do not stay.
      (if (i32.gt_u new (choose i (i32.gt_u (i32.load 12 (i ,wasm-handles)) (i ,js-crowd)) (i32.load 12 (i ,wasm-handles)) (i ,js-crowd)))
          ((global.set crowded (i 1)) ,wasm-alarm))
      (return fresh))
    ($js-release ((record L)) "" ((slot i))
      (set slot (i32.wrap_i64 ,(wasm-unfix '(i64.load 14 (i32.wrap_i64 record)))))
      (if (i32.eqz slot) ((return)))
      (i64.store 14 (i32.wrap_i64 record) (l 0))
      (i64.store 0 ,at (l 0))
      (call ,(js-op "drop") slot)
      (return))
    ($js-sweep ((from L) (from-end L)) "" ((slot i) (end i) (w L) (a L) (first L) (alive i))   ; after all that can be reached has been copied
      (set end (i32.shr_u (i32.load 4 (i ,wasm-handles)) (i 3)))
      (block done (loop again
        (if (i32.ge_u slot end) ((br done)))
        (set w (i64.load 0 ,at))
        (if (i64.ne w (l 0))
            ((set a (i64.sub w (l 2)))
             (if (i32.and (i64.ge_u a from) (i64.lt_u a from-end))
                 ((set first (i64.load 0 (i32.wrap_i64 a)))
                  (if (i64.eq (i64.and first (l 255)) (l #x65))
                      ((i64.store 0 ,at (i64.add (i64.shr_u first (l 8)) (l 2))) (set alive (i32.add alive (i 1))))
                      ((i64.store 0 ,at (l 0)) (call ,(js-op "drop") slot))))
                 ((set alive (i32.add alive (i 1)))))))
        (set slot (i32.add slot (i 1)))
        (br again)))
      (i32.store 8 (i ,wasm-handles) (i 0))
      (i32.store 12 (i ,wasm-handles) alive)
      (return))))
(define js-crowd 10000)

;; ---- prog.js ----------------------------------------------------------------------------------------------------------

;; The body as a function of its own, which sees only its parameters and what is global
(define (js-body f)
  (let* ((n (js-function-number f)) (text (js-function-text f)) (kind (js-function-kind f))
         (params (if (eq? kind 'name)
                     (map (lambda (i) (string-append "p" (number->string i))) (iota (length (js-function-params f))))
                     (map (lambda (p) (js-parameter (car p))) (js-function-params f))))
         (list (string-append "(" (string-join params ", ") ")")))
    (string-append
     "// " (symbol->string (js-function-name f)) ", " (mapped-path (js-function-file f))
     (if (js-function-line f) (string-append ":" (number->string (js-function-line f))) "") "\n"
     "const tower$" (number->string n) " = " (if (js-promise? (js-function-result f)) "async " "")
     (case kind
       ((name) (string-append list " => " text list ";\n"))
       ((expression) (string-append list " => (\n" text "\n);\n"))
       (else (string-append "function " list " {\n" text "\n};\n"))))))

;; What goes between wasm and the body: values converted, the exceptions caught, and buffers copied back
;; The answer of the body, held by the expression v, checked and on its way to the program
(define (js-convert type v)
  (let ((base (if (type-is? type 'maybe) (cadr type) type))
        (maybe (if (type-is? type 'maybe) "true" "false"))
        (range (lambda (e) (string-append (if (cadr e) (number->string (cadr e)) "null") ", " (if (caddr e) (number->string (caddr e)) "null")))))
    (cond ((eq? base 'void) (string-append v ";"))
          ((js-find-type base)
           => (lambda (t)
                (let ((n (number->string (js-type-number t))))
                  (string-append "return rt.keep(" v ", " n ", " (if (equal? (js-type-class t) "") "null" (string-append "tower$class" n)) ", " maybe
                                 ", \"" (symbol->string base) "\");"))))
          ((assq base js-numbers) => (lambda (e) (string-append "return rt.int(" v ", " (range e) ", \"" (symbol->string base) "\");")))
          ((assq base js-big-numbers) => (lambda (e) (string-append "return rt.big(" v ", " (range e) ", \"" (symbol->string base) "\");")))
          (else (case base
                  ((double float) (string-append "return rt.double(" v ");"))
                  ((bool) (string-append "return rt.bool(" v ");"))
                  ((char) (string-append "return rt.char(" v ", 255);"))
                  ((char32) (string-append "return rt.char(" v ", 1114111);"))
                  ((string) (string-append "return rt.keepString(" v ", " maybe ");"))
                  (else (string-append "return rt.keepBytes(" v ", " maybe ");")))))))

;; One import, which returns a value of this wasm type. answer: statements; they are inside of a try, and `after' is done in any case.
(define (js-wrapper name in letter before answer after)
  (string-append "    \"" name "\": (" (string-join in ", ") ") => { "
                 (string-append* (map (lambda (s) (string-append s " ")) before))
                 "try { " answer " } catch (e) { rt.fail(e); " (cond ((equal? letter "") "") ((equal? letter "L") "return 0n; ") (else "return 0; ")) "}"
                 (if (null? after) "" (string-append " finally { " (string-join after " ") " }"))
                 " },\n"))

;; A value of ours, of this type, from the imports' parameters a (and n, for where a text ends): the expression that JavaScript gets
(define (js-given type a n)
  (let ((b (js-base type)))
    (cond ((eq? b 'string) (string-append "rt.string(" a ", " n ")"))
          ((eq? b 'bytes) (string-append "rt.bytes(" a ", " n ")"))
          ((js-find-type b) (string-append "rt.object(" a ")"))
          ((type-is? b 'function)
           (let ((types (append (cadr b) (list (caddr b)))))
             (string-append "rt.function(" a ", " (if (eq? (caddr b) 'void) "false" "true") (if (js-sync-type? b) ", true" "") ")")))
          ((eq? b 'bool) (string-append a " !== 0"))
          ((memq b '(char char32)) (string-append "String.fromCodePoint(" a ")"))
          (else a))))

(define (js-glue f)
  (let* ((params (js-function-params f)) (result (js-function-result f)) (settled (js-settled-type result))
         (number (number->string (js-function-number f)))
         (in '()) (given '()) (before '()) (after '()) (buffers '()))
    (for-each
     (lambda (p i)
       (let* ((type (cdr p)) (b (js-base type)) (i (number->string i)) (a (string-append "a" i)) (n (string-append "n" i)))
         (set! in (append in (if (js-text-type? b) (list a n) (list a))))
         (if (eq? b 'buffer)
             (begin (set! before (append before (list (string-append "const b" i " = rt.bytes(" a ", " n ");"))))
                    (set! after (append after (list (string-append "rt.back(b" i ", " a ");"))))
                    (set! buffers (append buffers (list (string-append "b" i))))
                    (set! given (append given (list (string-append "b" i)))))
             (set! given (append given (list (js-given type a n)))))))
     params (iota (length params)))
    (let ((call (string-append "tower$" number "(" (string-join given ", ") ")")))
      (if (not (js-two-step? f))
          (js-wrapper number in (car (js-result result)) before (js-convert result call) after)
          ;; The answer is kept until the program takes it. Buffers go back then, to where they are then.
          (let ((back (map (lambda (i) (string-append "q" (number->string i))) (iota (length buffers))))
                (kept (string-append "[" (string-join buffers ", ") "]")))
            (string-append
             (js-wrapper number in "i" before
                         (string-append "return rt." (if (js-promise? result) "promise" "answered") "("
                                        (if (js-function-calls-back f) (string-append "rt.during(() => " call ")") call) ", " kept ");")
                         '())
             (js-wrapper (string-append number "w") (cons "t" back) (car (js-result settled)) '()
                         (string-append "const s = rt.settled(t); "
                                        (string-append* (map (lambda (q i) (string-append "rt.back(s.buffers[" (number->string i) "], " q "); "))
                                                             back (iota (length back))))
                                        "if (s.failed) throw s.error; " (js-convert settled "s.value"))
                         '())))))))

;; The imports of a signature: the arguments of the current call, and its result
(define (js-signature-glue s)
  (let* ((k (number->string (car s))) (types (cdr s)) (n (- (length types) 1)) (result (list-ref types n)))
    (string-append
     (string-append* (map (lambda (i)
                            (js-wrapper (string-append "c" k "a" (number->string i)) '() (car (js-result (list-ref types i))) '()
                                        (js-convert (list-ref types i) (string-append "rt.argument(" (number->string i) ")")) '()))
                          (iota n)))
     (js-wrapper (string-append "c" k "r") (cons "c" (if (eq? result 'void) '() (if (js-text-type? (js-base result)) '("a1" "n1") '("a1")))) "" '()
                 (string-append "rt.result(c, " (if (eq? result 'void) "undefined" (js-given result "a1" "n1")) ");") '()))))

(define (js-type-text t)
  (let ((n (number->string (js-type-number t))) (name (symbol->string (js-type-name t))) (class (js-type-class t)) (release (js-type-release t)))
    (string-append
     (if (equal? class "") ""
         (string-append "// " name "\nconst tower$class" n " = x => { const c = (\n" class "\n); return typeof c !== \"function\" || x instanceof c; };\n"))
     (if (equal? release "") ""
         (string-append "// releases a " name "\nconst tower$release" n
                        (case (js-text-kind release)
                          ((name) (string-append " = it => " release "(it);\n"))
                          ((expression) (string-append " = it => (\n" release "\n);\n"))
                          (else (string-append " = function (it) {\n" release "\n};\n"))))))))
(define (js-code)
  (let ((l (reverse js-functions)) (types (reverse js-types)))
    (string-append (string-append* (map js-type-text types)) (string-append* (map js-body l))
                   (cond ((js-shared?) "let tower$texts;\n")          ; one table for all files, the loader's
                         ((null? js-texts) "")
                         (else (string-append "const tower$texts = [\n" (string-append* (map (lambda (t) (string-append t ",\n")) (reverse js-texts))) "];\n")))
                   "\nexport default rt => {\n"
                   (if (js-shared?)
                       (string-append "    tower$texts = Object.assign(rt.texts, {\n"
                                      (string-append* (map (lambda (t) (string-append (number->string (table-ref js-text-numbers t #f)) ": " t ",\n")) (reverse js-texts)))
                                      "    });\n")
                       "")
                   (string-append* (map (lambda (t) (let ((n (number->string (js-type-number t))))
                                                      (if (equal? (js-type-release t) "") "" (string-append "    rt.release(" n ", tower$release" n ");\n"))))
                                        types))
                   "    return {\n" (string-append* (map js-glue l)) (string-append* (map js-signature-glue (reverse js-signatures))) "    };\n};\n")))
(define (js-module-name) (string-append "js:" (number->string (bitwise-and (content-hash (js-code)) #xFFFFFFFFFFFFFFF) 16)))

;; A body may want a static import, which must stand at the top of a module. It writes that between the lines `/*tower-import' and `*/' of a
;; comment, with what it exports; those go into a file of their own, program.imports.js, which program.js imports as tower$imported.
(define (js-static-imports code)
  (let ((open "/*tower-import\n") (close "\n*/") (n (string-length code)))
    (define (find word from)
      (let ((k (string-length word)))
        (let loop ((i from)) (cond ((> (+ i k) n) #f) ((string=? (substring code i (+ i k)) word) i) (else (loop (+ i 1)))))))
    (let loop ((from 0) (found '()))
      (let* ((a (find open from)) (b (and a (find close a))))
        (if b
            (loop b (cons (substring code (+ a (string-length open)) b) found))
            (reverse found))))))
(define (js-imports-file-name output)
  (let ((js (js-file-name output))) (string-append (substring js 0 (- (string-length js) 3)) ".imports.js")))
(define (js-file imports)               ; the name of the file of static imports, or #f
  (string-append "// Written by Tower next to the .wasm file: the js bodies of the program, and what converts for them. runtime/wasm/tower.js loads both.\n"
                 (if imports (string-append "import * as tower$imported from \"./" (js-base-name imports) "\";\n") "")
                 ;; a module's file says that it has begun to run: tower.js never asks again for one that has (import() fails for both)
                 (if wasm-side-module "(globalThis.towerBodiesRan ||= new Set()).add(import.meta.url);\n" "")
                 (js-code)
                 "const tower$module = \"" (js-module-name) "\";\nexport { tower$module as module };\n"))

;; prog.wasm -> prog.js
(define (js-base-name path)
  (let loop ((i (- (string-length path) 1)))
    (cond ((< i 0) path) ((char=? (string-ref path i) #\/) (substring path (+ i 1) (string-length path))) (else (loop (- i 1))))))
(define (js-file-name output)
  (let ((n (string-length output)))
    (string-append (if (and (> n 5) (string=? (substring output (- n 5) n) ".wasm")) (substring output 0 (- n 5)) output) ".js")))
(define (js-writes-file?) (or (pair? js-functions) wasm-with-modules? (and wasm-side-module (pair? js-texts))))
(define (js-write-file output)
  (if (js-writes-file?)
      (if output
          (let ((imports (js-static-imports (js-code))))
            (if (pair? imports)
                (write-file (wasm-note-file! (js-imports-file-name output))
                            (string-append "// Written by Tower: the static imports of the program's JavaScript, which program.js imports. A bundler builds it like any other file.\n"
                                           (string-append* (map (lambda (s) (string-append s "\n")) imports)))))
            (write-file (wasm-note-file! (js-file-name output)) (js-file (and (pair? imports) (js-imports-file-name output)))))
          (error "a program with js bodies is two files: give the name of the first with -o"))))
