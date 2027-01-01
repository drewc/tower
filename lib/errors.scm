;;; errors.scm -- conditions, handlers, and the %trap entry point.
;;;
;;; The handlers in force are a list, innermost first, kept in the dynamic state
;;; (see dynamic.scm): so each thread has its own, and continuations restore
;;; them. A handler is called at the point of the error, on top of its stack,
;;; and with only the handlers outside of it in force. If it returns, so does
;;; the call to `error' or `raise'; but errors in primitives cannot be resumed.
;;; To unwind the stack instead is the business of `try'.

(define-record condition
  kind          ; error (from `error'), read (syntax error), overflow, memory, unbound,
                ; call, arity; or the name of the primitive that failed
  message       ; a string
  irritants)    ; list of objects

;; Who is asked first about an exception that nobody handles, in Scheme: see lib/r7rs/control.scm
(define %uncaught-first #f)
(define (%set-uncaught-first! handler) (set! %uncaught-first handler))
(define (%handlers) (%dynamic-ref 'handlers '()))

;;; ---------------------------------------------------------------- Signalling

;; Pass any object, usually a condition, to the innermost handler.
(define (raise c)
  (let ((handlers (%handlers)))
    (if (null? handlers)
        (%uncaught c)
        (%with-binding 'handlers (cdr handlers) (lambda () ((car handlers) c))))))

(define (error message . irritants)
  (raise (make-condition 'error message irritants)))

;; Called by the implementation when a primitive fails. Does not return: compiled
;; code has nowhere to put another result. If the handler does return, that is an
;; error too, for the handlers outside of it.
(define (%trap op a b)
  (if (and (eq? op 'deadlock) (not a) (%report-deadlock)) (%schedule))
  (%signal-trap op a b)
  (let ((outer (if (pair? (%handlers)) (cdr (%handlers)) '()))
        (c (make-condition 'returned "handler returned from an error in" (list (if (symbol? op) (%without-prefix op) b)))))
    (%with-binding 'handlers outer (lambda () (raise c)))
    (%uncaught c)))

;; op is the name of what failed, or a text that says all. Or it is a number, or the type of a record: then a procedure of R7RS or an accessor
;; has looked at its operand a itself, and b is its name. (No constant that has both the name and a text: programs would
;; contain all of these.)
(define (%signal-trap op a b)
  (define (named text) (make-condition b (string-append (symbol-name b) ": " text ":") (list a)))
  (if (and (eq? op 'deadlock) (not a) (pair? (registry-threads %registry))) (show-threads stderr))
  (raise (cond ((fixnum? op) (named (vector-ref %operand-texts op)))
               ((record? op) (named (string-append "not of type " (symbol-name (%record-word op 1)))))
               ((string? op) (make-condition 'declaration op (if b (list a b) (list a))))      ; src/declare.scm
               ((memq op '(host-argument host-null host-overflow)) (%host-condition op a b))
               (else (make-condition (%without-prefix op) (%trap-message op a b) (%trap-irritants op a b))))))
(define %range-size 0)                   ; of the sequence whose start or end was last refused: lib/r7rs/operands.scm
(define %operand-texts '#())             ; R7RS programs have another, and more rules: lib/r7rs/operands.scm
(define %more-operand-rules '())

;; Every program carries what follows, so it is short: a table instead of code, and texts, as each
;; symbol would cost more than its name.
(define %trap-messages
  '((overflow . "fixnum overflow:") (unbound . "unbound variable:") (call . "not a procedure:")
    (memory . "out of memory: no room for an object of so many MB:")
    (deadlock . "deadlock: all threads are waiting for each other")
    (host-depth . "too many host calls inside of each other")
    (callback-over . "the callback this continuation belongs to has ended")
    (exit-over . "the call that this continuation leaves has ended")))

(define (%trap-message op a b)
  (cond ((eq? op 'arity) (%arity-message a b))
        ((eq? op '%need-flonum)          ; see flonum-call? in src/improve.scm
         (string-append (%operation-name b) ": a complex number where the compiler expected a flonum; import (scheme complex), or use tower --r7rs, to allow this:"))
        ((and (eq? op 'memory) (not a)) "out of memory")
        ((assq op %trap-messages) => cdr)
        ((string-prefix? "output-port-" (symbol-name op)) "not an output port:")        ; the frame says who wanted one
        (else (string-append (%operation-name op) ": " (%what-is-wrong op a b) ":"))))

;; b is #f for operations with one operand; but it may also be the second one.
(define (%trap-irritants op a b)
  (cond ((memq op '(deadlock host-depth callback-over exit-over)) '())
        ((eq? op 'memory) (if a (list a) '()))
        ((eq? op 'unbound) (list (%without-prefix a)))
        ((or (memq op '(call %need-flonum)) (not (or b (eq? op 'arity) (%second-operand? (%operand-rule op) a)))) (list a))
        (else (list a b))))

;; Global variables of a program may have a prefix that keeps them apart from the library's.
(define %hidden-prefixes '("run:" "program:"))       ; see src/run.scm and compile.scm; and lib/r7rs/control.scm
(define (%without-prefix name)
  (let* ((s (symbol-name name)) (prefix (find (lambda (p) (string-prefix? p s)) %hidden-prefixes)))
    (if prefix (string->symbol (substring s (string-length prefix) (string-length s))) name)))

;; Also those of lib/exact.scm, which not every program has.
(define (%whole? x) (or (fixnum? x) (bignum? x)))
(define (%number? x) (or (%whole? x) (flonum? x) (ratio? x)))

;; What to say about the operands of these operations. A text; or
;;   (kind no yes)         if the operand is not of this kind, and if it is
;;   (kind no one both)    the same for two operands: if there is only one and it is not; if
;;                         not both are; if both are
;;   index                 see %what-is-wrong
;;   (two text)            there are always two operands
(define %operand-rules
  '(("not a pair" . " car cdr set-car! set-cdr! ")
    ("not a list" . " length append reverse map for-each append-map filter fold-left fold-right sort list->vector ")
    ("the last argument is not a list" . " apply ")
    (index . " vector-ref vector-set! byte-ref byte-set! ")
    ((number "not a number" "not both numbers" "not both fixnums or flonums") . " + - * / = < > <= >= ")
    ((whole "not an integer" "not both fixnums" "not both fixnums")
     . " quotient remainder modulo floor-quotient floor-remainder truncate-quotient truncate-remainder floor/ truncate/ bitwise-and bitwise-or bitwise-xor ")
    ("not a symbol" . " symbol-name symbol-value set-symbol-value! symbol-bound? symbol-hash ")
    ("not a string" . " string-length string-hash string-append string-copy string->list string-upcase string-downcase string-index string-search string-trim string-prefix? string-suffix? ")
    ((string "not a string" "an empty string") . " string-split string-replace ")
    ((string "not a string" "index out of range") . " substring ")
    ("not both strings" . " string=? ")
    ("not a vector" . " vector-length ")
    ("not a character" . " char->integer ")
    ("not the number of a character" . " integer->char ")
    ((fixnum "not both fixnums" "not both fixnums" "cannot shift by so many bits") . " shift-left shift-right ")
    ("not both fixnums" . " wrap+ wrap- wrap* ")
    ((number "not a number" "the result is too large") . " expt ")
    ((number "not a number" "not possible for this number")
     . " zero? positive? negative? sqrt exp log sin cos tan asin acos atan real-part imag-part magnitude angle
          max min abs rationalize exact inexact exact->inexact inexact->exact exact? inexact? finite? infinite? nan? floor ceiling round truncate numerator denominator ")
    ((whole "not an integer" "not possible for this number")
     . " gcd lcm odd? even? bitwise-not integer-length bit-count arithmetic-shift bit-set? exact-integer-sqrt ")
    ((number "not a number" "not possible with this radix") . " number->string ")
    ("not possible with this radix" . " string->number ")))
(define (%operand-rule op)
  (let ((name (string-append " " (symbol-name op) " ")))
    (define (among rules) (find (lambda (rule) (string-search (cdr rule) name)) rules))
    (cond ((or (among %more-operand-rules) (among %operand-rules)) => car) (else "bad argument"))))
(define (%of-kind? kind x)
  (case kind ((number) (%number? x)) ((whole) (%whole? x)) ((fixnum) (fixnum? x)) (else (string? x))))
(define (%second-operand? rule a)        ; is there one, even if it is #f?
  (cond ((string? rule) (string-prefix? "not both" rule))
        ((and (pair? rule) (eq? (car rule) 'two)) #t)
        ((pair? rule) (and (pair? (cdddr rule)) (or (eq? (car rule) 'fixnum) (%of-kind? (car rule) a))))
        (else #t)))

;; These are known to programs by other names, for which the library has procedures; and what is
;; left of those after inlining is only the primitive.
(define (%operation-name op)
  (cond ((assq op '((byte-ref . "string-ref/byte-ref") (byte-set! . "string-set!/byte-set!") (symbol-name . "symbol->string/symbol-name"))) => cdr)
        (else (symbol-name (%without-prefix op)))))         ; r7:substring is ours, see lib/r7rs/operands.scm

;; The operations on exact numbers check one operand after the other.
(define (%what-is-wrong op a b)
  (define (index what size)
    (cond ((not size) what)
          ((not (fixnum? b)) "not an index")
          ((or (< b 0) (>= b size)) "index out of range")
          (else "not a byte, for this place")))
  (let ((rule (%operand-rule op)))
    (cond ((and (eq? op 'apply) (list? b)) "too many arguments")     ; a list, and yet refused: WebAssembly has room for about a million
          ((string? rule) rule)
          ((and (pair? rule) (eq? (car rule) 'two)) (cadr rule))
          ((symbol? rule)
           (if (memq op '(vector-ref vector-set!))
               (index "not a vector" (and (vector? a) (vector-length a)))
               (index "not a string" (and (string? a) (string-length a)))))
          (else
           (let ((ok? (%of-kind? (car rule) a)) (texts (cdr rule)))
             (cond ((if (eq? op 'expt) (eq? a 0) (and ok? (eq? b 0) (memq op '(/ quotient remainder modulo floor-quotient floor-remainder truncate-quotient truncate-remainder floor/ truncate/))))
                    "division by zero")
                   ((null? (cddr texts)) (if ok? (cadr texts) (car texts)))
                   ((not (or ok? b)) (car texts))
                   ((and ok? (%of-kind? (car rule) b)) (caddr texts))
                   (else (cadr texts))))))))

(define (%arity-message f got)
  (define (required p n) (if (pair? p) (required (cdr p) (+ n 1)) n))
  (define (at-least p) (if (pair? p) (at-least (cdr p)) (if (null? p) "" "at least ")))
  ;; With q = (a b . more), nobody needs to know that there is (a b c), too.
  (define (covers? q p) (and (not (list? q)) (list? p) (<= (required q 0) (required p 0))))
  (define (takes p)
    (let ((n (required p 0)))
      (string-append (at-least p) (number->string n) (if (= n 1) " argument" " arguments")
                     (if (null? p) "" (with-output-to-string (lambda () (write-char #\space) (write-limited p (current-output) 4 12)))))))
  (string-append "wrong number of arguments: " (procedure->string f)
                 (if (%description f)
                     (let* ((p (%part f 1)) (all (if (%clauses? p) p (list p))))
                       (string-append " takes "
                                      (string-join (%map1 takes (filter (lambda (p) (not (any (lambda (q) (covers? q p)) all))) all)) ", or ")
                                      ","))
                     "")
                 " got " (number->string got)))

;;; ---------------------------------------------------------------- Handling

;; A handler is only called while (thunk) runs: a dynamic state is only in force on a stack that is inside of the call
;; that has set it. The compiler takes the word of %downward for that, see src/downward.scm.
(define (with-handler handler thunk)
  (%with-binding 'handlers (cons (%downward handler) (%handlers)) thunk))

;; The value of (thunk) or, if it signals c, of (handler c), called after
;; unwinding to here, in tail position. The continuation k is an exit, see runtime/c/control.c: only the
;; handler has it, which is in force only while (thunk) runs.
(define (try thunk handler)
  (%exit-to (lambda (k) (with-handler (lambda (c) (%call-at k (%downward (lambda () (handler c))))) thunk)) #f))

;; The value of (thunk). If an error leaves it, call (f) before anything else happens: see `%clean-up' in
;; interrupt.scm. This is done on top of the stack that failed. The handler is also the one outside
;; of itself: so an error that comes before it cleans up starts it again.
(define (%on-error thunk f)
  (let ((outside (%dynamic)))
    (%exit-to
     (lambda (k)
       (let ((handlers (list (%downward (lambda (c) (%clean-up outside f outside) (%call-at k (lambda () (raise c))))))))
         (set-cdr! handlers handlers)
         (%with-binding 'handlers handlers thunk)))
     #f)))

;; The value of (thunk). When it has one, or an error leaves it, call (f), once and whole. An error that
;; another thread sends may come just before (thunk).
(define (with-cleanup thunk f)
  (let ((outside (%dynamic)))
    (%on-error (lambda () (let ((value (thunk))) (%clean-up outside f outside) value)) f)))

;;; ---------------------------------------------------------------- Reporting

;; One line of bounded size, whatever the irritants: "message irritant ...".
(define (condition->string c)
  (let ((port (open-output-string)))
    (cond ((condition? c)
           (display (condition-message c) port)
           (for-each (lambda (x) (write-char #\space port) (write-limited x port 4 12))
                     (%irritants-to-show c)))
          (else (write-limited c port 4 12)))
    (get-output-string port)))

;; Some are part of the message already.
(define (%irritants-to-show c) (if (eq? (condition-kind c) 'arity) '() (condition-irritants c)))

;; What to do with a condition that no handler takes. A program can replace it,
;; say to enter a debugger: the stack is still that of the error.
(define (%uncaught c)
  ;; Should something fail that is not in a `try', leave without another attempt.
  (set! %uncaught (lambda (c) (%exit 70)))
  (let ((frames (%whole-stack c (call/cc error-frames))))
    (%end-with-error (lambda () (%report-error "error: " c frames)))))

;; Files are to be complete, even if nobody can read the report.
(define (%end-with-error report)
  (define (attempt f) (try f (lambda (c) #f)))
  (attempt (lambda () (flush-output stdout)))
  (attempt report)
  (%flush-files (lambda (port)
                  (try (lambda () (flush-output port))
                       (lambda (c) (attempt (lambda () (%report-error "error: " c '())))))))
  (%exit 70))

;; In one piece, as other threads may be doing the same. What fails is left out.
(define (%report-error title c frames)
  (write-string (string-append title (%if-possible (lambda () (condition->string c))) "\n" (%frames->string frames)) stderr))
(define (%frames->string frames)
  (%if-possible (lambda () (with-output-to-string (lambda () (show-frames frames (current-output)))))))
(define (%if-possible thunk) (try thunk (lambda (c) "")))
