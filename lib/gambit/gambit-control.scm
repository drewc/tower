;;; gambit-control.scm -- part of gambit.sld: parameters, continuations, exceptions, threads.

;; ---- Parameters: (p) is the value, (p x) changes it. (p %convert x) is what Tower's `parameterize' calls.
(define (make-parameter value . converter)
  (let* ((convert (if (pair? converter) (car converter) (lambda (x) x))) (global (list (convert value))))
    (define p
      (case-lambda
        (() (let ((b (%dynamic-binding p))) (if b (cdr b) (car global))))
        ((x) (let ((b (%dynamic-binding p)) (x (convert x))) (if b (set-cdr! b x) (set-car! global x))))
        ((mark x) (convert x))))
    p))
(define (|##parameterize1| p x thunk) (%with-binding p (p %convert x) thunk))

;; ---- Continuations. What we call one is a procedure that takes a thunk to call there.
(define (call/cc f)
  (r7:call/cc (lambda (k) (f (case-lambda ((x) (k x)) (l (k (apply values l))))))))
(define (call-with-current-continuation f) (call/cc f))
(define-record-type continuation (make-continuation go stack) continuation? (go continuation-go) (stack continuation-stack))      ; stack: what says where it is
(define (|##continuation-capture| f) (core:call/cc (lambda (stack) ((r7:call/cc (lambda (k) (lambda () (f (make-continuation k stack)))))))))
(define (continuation-capture f) (|##continuation-capture| f))
(define (|##continuation-graft| k f . arguments) ((continuation-go k) (lambda () (apply f arguments))))
(define (|##continuation-next| k) k)
(define (|##continuation-last| k)         ; where the thread began: Gerbil goes there to unwind the stack before a thread ends with an exception
  (let ((t (current-thread))) (if (thread-leave t) (make-continuation (lambda (how) (leave! t how)) (continuation-stack k)) k)))
(define (display-continuation-backtrace k . options)     ; [port ...]; one line for each frame that Tower knows of, its number first as in Gambit
  (let ((port (if (pair? options) (car options) (current-output-port))))
    (let loop ((l (continuation-frames (continuation-stack k))) (i 0))
      (if (and (pair? l) (< i 20))
          (let ((name (frame-name (car l))) (position (frame-position (car l))))
            (write i port) (write-string "  " port) (write-string (symbol->string (or name 'lambda)) port)
            (if position (begin (write-string "  " port) (write-string (text position) port)))
            (newline port) (loop (cdr l) (+ i 1)))
          (if (= i 0) (write-string "0  (no frames are known)\n" port))))))

;; ---- Exceptions of Gambit: a kind and fields. Conditions of Tower are translated when somebody asks.
(define-record-type gambit-exception (new-exception kind fields) gambit-exception? (kind exception-kind) (fields exception-fields))
;; Gambit's own procedures that raise, which code that is shared with other back ends calls (Gernel's kernel leaves): a handler may return
;; As Gambit's, they leave #!absent out of the arguments that they report, and arg-id still counts it. Gambit does that in the list
;; that it is given; the caller's list stays here as it is.
(define (%gambit-present arguments)
  (if (memq (|##absent-object|) arguments)
      (let loop ((l arguments))
        (cond ((null? l) '()) ((eq? (car l) (|##absent-object|)) (loop (cdr l))) (else (cons (car l) (loop (cdr l))))))
      arguments))
(define (|##raise-type-exception| arg-id type-id procedure arguments)
  (raise-continuable (make-gambit-exception 'type-exception 'arg-id arg-id 'type-id type-id 'procedure procedure 'arguments (%gambit-present arguments))))
(define (|##raise-range-exception| arg-id procedure . arguments)
  (raise-continuable (make-gambit-exception 'range-exception 'arg-id arg-id 'procedure procedure 'arguments (%gambit-present arguments))))

(define (|##eof-object|) (eof-object))

(define (make-gambit-exception kind . fields)
  (new-exception kind (let loop ((l fields)) (if (null? l) '() (cons (cons (car l) (cadr l)) (loop (cddr l)))))))
(define (macro-exception? x) (or (gambit-exception? x) (condition? x) (s:abandoned-mutex-exception? x)))
(define (text x) (if (bytevector? x) (r7:utf8->string x) x))
(define (translated x)
  (if (or (gambit-exception? x) (s:abandoned-mutex-exception? x)) (if (gambit-exception? x) x (make-gambit-exception 'abandoned-mutex-exception 'procedure 'mutex-lock! 'arguments '()))
      (let ((kind (condition-kind x)) (irritants (condition-irritants x)))
        (case kind
          ((unbound) (make-gambit-exception 'unbound-global-exception 'code #f 'rte #f 'variable (car irritants)))
          ((call) (make-gambit-exception 'nonprocedure-operator-exception 'operator (car irritants) 'arguments '() 'code #f 'rte #f))
          ((arity) (make-gambit-exception 'wrong-number-of-arguments-exception 'procedure (car irritants) 'arguments (cdr irritants)))
          ((file) (make-gambit-exception 'no-such-file-or-directory-exception 'procedure 'open 'arguments irritants))
          ((memory) (make-gambit-exception 'heap-overflow-exception))
          ((error) (or (error-of-library (text (condition-message x)) irritants) (make-gambit-exception 'error-exception 'message (text (condition-message x)) 'parameters irritants)))
          ((read syntax) (make-gambit-exception 'error-exception 'message (text (condition-message x)) 'parameters irritants))      ; syntax: from `eval'
          (else                           ; the kind is the primitive that failed
           (let* ((m (text (condition-message x))) (n (string-length m)) (k (+ (string-length (symbol->string kind)) 2)) (m (if (< k n) (substring m k (- n 1)) m)))     ; "car: not a pair:"
             (cond ((diagnosis kind m irritants))
                   ((host-problem? m) (make-gambit-exception 'cfun-conversion-exception 'procedure kind 'arguments irritants 'code #f 'message m))
                   ((string=? m "division by zero") (make-gambit-exception 'divide-by-zero-exception 'procedure kind 'arguments irritants))
                   ((string=? m "index out of range") (make-gambit-exception 'range-exception 'arg-id 2 'procedure kind 'arguments irritants))
                   ((assoc m '(("not a number" . NUMBER) ("not both numbers" . NUMBER) ("not a pair" . PAIR) ("not a list" . LIST) ("not a string" . STRING) ("not a symbol" . SYMBOL)
                               ("not a vector" . VECTOR) ("not an index" . INDEX) ("not a character" . CHARACTER) ("not an integer" . INTEGER) ("not a byte" . EXACT-INTEGER) ("not both fixnums" . FIXNUM)))
                    => (lambda (p) (if (eq? (cdr p) 'INDEX)     ; Gambit says which kind of number an index is, and it is the second argument
                                       (make-gambit-exception 'type-exception 'arg-id 2 'type-id 'EXACT-INTEGER 'procedure kind 'arguments irritants)
                                       (make-gambit-exception 'type-exception 'arg-id (wrong-one (cdr p) irritants) 'type-id (cdr p) 'procedure kind 'arguments irritants))))
                   ((error-of-library (string-append (symbol->string kind) ": " m) irritants))
                   (else (make-gambit-exception 'error-exception 'message (string-append (symbol->string kind) ": " m) 'parameters irritants)))))))))
;; Gambit's own diagnosis of a call that one of our procedures refused: its checks in its order, from what we say is wrong and the operands that the
;; message shows. Only asked for after an error, so with --cold it is in the cold file; where that has not come, as in a synchronous call from
;; JavaScript, what we say stands.
(define (diagnosis who what operands) (with-exception-catcher (lambda (e) #f) (lambda () (gambit-diagnosis who what operands))))
(define (gambit-diagnosis kind what operands)
  (define who (let ((s (symbol->string kind))) (if (prefix? "r7:" s) (string->symbol (substring s 3 (string-length s))) kind)))
  (define (refuse kind i . type)
    (apply make-gambit-exception kind 'arg-id i 'procedure who 'arguments operands (if (pair? type) (list 'type-id (car type)) '())))
  (define (whole? x) (and (integer? x) (exact? x)))
  (define (bad-type i type) (refuse 'type-exception i type))
  (define (out i) (refuse 'range-exception i))
  (define (index i x) (if (whole? x) (out i) (bad-type i 'EXACT-INTEGER)))      ; an index that we refused
  (define (range i)                     ; start and end, the arguments i and i + 1; %range-size is the length that they are for
    (let ((start (car operands)) (end (cadr operands)))
      (cond ((not (whole? start)) (bad-type i 'EXACT-INTEGER))
            ((not (<= 0 start %range-size)) (out i))
            (else (index (+ i 1) end)))))
  (case who
    ((vector-ref vector-set!)           ; the vector and the index
     (and (pair? operands) (pair? (cdr operands)) (vector? (car operands)) (index 2 (cadr operands))))
    ((make-vector) (and (pair? operands) (index 1 (car operands))))
    ((vector-copy) (and (equal? what "start or end out of range") (range 2)))
    (else #f)))
(define (error-of-library m irritants)    ; the procedures of R7RS say what is wrong in words: "string-ref: not an index of"
  (let* ((m (if (string? m) m "")) (at (|##string-contains| m ": " 0)) (who (and at (string->symbol (substring m 0 at)))) (what (if at (substring m (+ at 2) (string-length m)) "")))
    (define (range i) (make-gambit-exception 'range-exception 'arg-id i 'procedure who 'arguments irritants))
    (define (type i id) (make-gambit-exception 'type-exception 'arg-id i 'type-id id 'procedure who 'arguments irritants))
    (cond ((diagnosis who what irritants))
          ((and (string=? what "not the number of a character") (pair? irritants) (not (and (integer? (car irritants)) (exact? (car irritants))))) (type 1 'EXACT-INTEGER))
          ((member what '("not an index of" "start or end out of range")) (range 2))
          ((member what '("not a length" "not the number of a character")) (range 1))
          ((member what '("there is no such part in")) (type 1 'PAIR))
          ((string=? what "not a bytevector") (type 1 'U8VECTOR))
          ((string=? what "not an open textual input port") (type (if (eq? who 'read-string) 2 1) 'character-input-port))
          ((string=? what "not an open textual output port") (if (eq? who 'newline) (type 1 'object-output-port) (type 2 'character-output-port)))
          ((string=? what "not an open binary input port") (type 1 'byte-input-port))
          ((string=? what "not an open binary output port") (type 2 'byte-output-port))
          ((string=? what "not a port") (type 1 'PORT))
          ((string=? what "not an output port") (type 1 '|OUTPUT PORT|))
          ((string=? what "not of type keyword") (type 1 'KEYWORD))
          ((string=? what "the last argument is not a list") (type (max 2 (length irritants)) 'LIST))
          ((and (string=? what "not possible for this number") (pair? irritants)) (if (eq? who 'arithmetic-shift) (type 2 'EXACT-INTEGER) (range 1)))
          ((and (string=? what "bad argument") (memq who '(f64vector-ref f64vector-set! f64vector-length)) (pair? irritants))
           (cond ((not (f64vector? (car irritants))) (type 1 'F64VECTOR)) ((and (pair? (cdr irritants)) (fixnum? (cadr irritants)) (< -1 (cadr irritants) (f64vector-length (car irritants)))) (type 3 'FLONUM))
                 (else (range 2))))
          (else #f))))
(define (host-problem? m)                 ; what lib/host.scm says when C does not get what it wants, or gives us what it may not
  (define (says? text) (|##string-contains| m text 0))
  (or (says? " is not of type ") (says? " does not fit in a fixnum") (says? " has been released") (says? " is null, and its type")))
(define (wrong-one type arguments)
  (let ((ok? (case type ((NUMBER INTEGER FIXNUM) number?) (else (lambda (x) #f)))))
    (let loop ((l arguments) (i 1)) (cond ((or (null? l) (null? (cdr l))) i) ((ok? (car l)) (loop (cdr l) (+ i 1))) (else i)))))
(define (exception-kind? x kind) (and (macro-exception? x) (eq? (exception-kind (translated x)) kind)))
(define (exception-field x field) (let ((f (assq field (exception-fields (translated x))))) (if f (cdr f) (error "exception without this field:" field x))))

(define (|##raise| x) (raise x))
(define (|##with-exception-handler| handler thunk) (with-exception-handler handler thunk))
;; What `raise' would call now, as it would call it: with the handlers outside of it. Gerbil keeps it and calls it later, somewhere else.
(define (current-exception-handler)
  (let ((l (%handlers))) (if (pair? l) (lambda (x) (%with-binding 'handlers (cdr l) (lambda () ((car l) x)))) |##primordial-exception-handler|)))
(define (|##raise-wrong-number-of-arguments-exception| f arguments)
  (raise (make-gambit-exception 'wrong-number-of-arguments-exception 'procedure f 'arguments arguments)))
(define (|##raise-expression-parsing-exception| kind source . parameters)
  (raise (make-gambit-exception 'expression-parsing-exception 'kind kind 'source source 'parameters parameters)))
(define (raise-type-error type who arguments position)
  (raise (make-gambit-exception 'type-exception 'arg-id position 'type-id type 'procedure who 'arguments arguments)))

(define (plain-name name)                 ; (gambit)n:fx+ is fx+ to others
  (and (symbol? name)
       (let* ((s (symbol->string name)) (s (if (prefix? "(gambit)" s) (substring s 8 (string-length s)) s))) (string->symbol (if (prefix? "n:" s) (substring s 2 (string-length s)) s)))))
(define (type-text type)
  (case type
    ((EXACT-INTEGER exact-integer) "Exact INTEGER") ((character-input-port) "Character INPUT PORT") ((character-output-port) "Character OUTPUT PORT") ((object-input-port) "Object INPUT PORT")
    ((object-output-port) "Object OUTPUT PORT") ((byte-input-port) "Byte INPUT PORT") ((byte-output-port) "Byte OUTPUT PORT")
    ;; as Gambit's own ids, which shared code gives to ##raise-type-exception
    ((vector) "VECTOR") ((string) "STRING") ((u8vector) "U8VECTOR") ((char) "CHARACTER") ((list) "LIST") ((pair) "PAIR") ((procedure) "PROCEDURE") ((fixnum) "FIXNUM")
    ((symbol) "SYMBOL") ((real) "REAL") ((flonum) "FLONUM") ((number) "NUMBER") ((port) "PORT") ((keyword) "KEYWORD")
    ((mutable) "MUTABLE object") ((exact-unsigned-int8) "Unsigned 8 bit exact INTEGER") ((exact-signed-int8) "Signed 8 bit exact INTEGER")
    (else type)))
;; an argument's position, or (position . name)
(define (argument-text id) (if (pair? id) (string-append (number->string (car id)) ", " (symbol->string (cdr id))) id))
;; The texts of the reader's errors. They come with the reader (gambit-read.scm): without one there is no such error.
(define datum-parsing-messages '())
(define (|##default-display-exception| x port)
  (define (show-call f arguments)         ; as an expression: a procedure by its name, constants quoted
    (define (show x) (if (or (symbol? x) (pair? x) (null? x) (procedure? x) (|##structure?| x)) (display "'" port)) (write x port))
    (display "(" port)
    (let ((name (if (procedure? f) (plain-name (procedure-name f)) f))) (if (symbol? name) (display name port) (write f port)))
    (for-each (lambda (a) (display " " port) (show a)) arguments) (display ")\n" port))
  (define (call text) (say text "\n") (show-call (ref 'procedure) (ref 'arguments)))
  (define (say . l) (for-each (lambda (x) (display x port)) l))
  (define ref (lambda (f) (exception-field x f)))
  (if (not (macro-exception? x))
      (begin (say "This object was raised: ") (write x port) (newline port))
      (let ((x (translated x)))
        (case (exception-kind x)
          ((error-exception)
           (display (ref 'message) port) (for-each (lambda (i) (display " " port) (write i port)) (ref 'parameters)) (newline port))
          ((wrong-number-of-arguments-exception) (say "Wrong number of arguments passed to procedure\n")
           (show-call (ref 'procedure) (if (list? (ref 'arguments)) (ref 'arguments) '())))      ; Tower only knows how many
          ((nonprocedure-operator-exception) (say "Operator is not a PROCEDURE\n") (show-call (ref 'operator) (ref 'arguments)))
          ((unbound-global-exception) (say "Unbound variable: " (ref 'variable) "\n"))
          ((unbound-key-exception) (call "Unbound key"))
          ((divide-by-zero-exception) (call "Divide by zero")) ((fixnum-overflow-exception) (call "FIXNUM overflow"))
          ((range-exception) (say "(Argument " (argument-text (ref 'arg-id)) ") ") (call "Out of range"))
          ((invalid-utf8-encoding-exception) (say "Invalid UTF-8 encoding\n")) ((unbound-os-environment-variable-exception) (call "Unbound OS environment variable"))
          ((file-exists-exception) (call "File exists")) ((permission-denied-exception) (call "Permission denied")) ((started-thread-exception) (call "Thread is started"))
          ((unknown-keyword-argument-exception) (call "Unknown keyword argument passed to procedure")) ((uninitialized-thread-exception) (call "Thread is not initialized")) ((join-timeout-exception) (call "'thread-join!' timed out")) ((mailbox-receive-timeout-exception) (call "mailbox receive timed out"))
          ((terminated-thread-exception) (call "Thread is terminated")) ((abandoned-mutex-exception) (say "MUTEX was abandoned\n"))
          ((datum-parsing-exception)
           (say (cond ((assq (ref 'kind) datum-parsing-messages) => cdr) (else (ref 'kind))))
           (for-each (lambda (x) (say " ") (write x port)) (ref 'parameters)) (say "\n"))
          ((uncaught-exception) (say "Uncaught exception: ") (write (ref 'reason) port) (say "\n") (show-call (ref 'procedure) (ref 'arguments)))
          ((no-such-file-or-directory-exception) (say "No such file or directory\n") (show-call (ref 'procedure) (ref 'arguments)))
          ((type-exception)
           (let ((type (ref 'type-id)))
             (say "(Argument " (argument-text (ref 'arg-id)) ") ")
             (if (|##type?| type) (say "Instance of ") #f)
             (if (|##type?| type) (begin (write type port) (say " expected\n")) (say (type-text type) " expected\n"))
             (show-call (ref 'procedure) (ref 'arguments))))
          (else (say (exception-kind x) ": ") (write (exception-fields x) port) (newline port))))))
(define display-exception-hook |##default-display-exception|)
(define (|##display-exception-hook-set!| f) (set! display-exception-hook f))
(define (|##display-exception-in-context| x k port) (write-string "*** ERROR IN (console) -- " port) (display-exception-hook x port))
(define primordial-hook #f)
;; As Gambit calls it for what nobody handles, also outside of ##run-main: Gerbil writes its messages there.
(define (|##primordial-exception-handler-hook-set!| f)
  (set! primordial-hook f)
  (%set-uncaught-first! (lambda (x) (|##primordial-exception-handler| x))))
(define (|##repl-exception-handler-hook| x continue)  ; the first thread takes the program along; another one only ends, and who joins it gets to know
  (if (and continue (thread-leave (current-thread)))
      (continue x)
      (begin
        (force-output)
        (display-exception-hook x (current-error-port))
        (force-output (current-error-port))
        (exit 70))))
;; As for Gambit, writing to a broken pipe fails, and unless TOWER_CORES=n says otherwise there is one processor: Gerbil's library takes for
;; granted that threads do not run at the same time, and that they share what OpenSSL keeps for each thread of the system.
;; `processors' is in gambit-data.scm.
(host-declare (c "#include <signal.h>") (wasm ""))
(define-host (ignore-broken-pipes) int (c "signal(SIGPIPE, SIG_IGN); return 0;") (wasm "0"))
(define broken-pipes-ignored (ignore-broken-pipes))
(define (|##run-main| thunk) (with-exception-handler |##primordial-exception-handler| thunk))
(define (err-code->string n) (if (eqv? n -1) "No such file or directory" "error of the system"))
