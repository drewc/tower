;;; debug.scm -- looking inside: procedures, stacks, any object.
;;;
;;; The compiler leaves a description of each procedure in the program, and of
;;; the variables in each frame of the stack. Procedures made by `eval-core' have
;;; one too (see eval.scm). A description is a vector:
;;;
;;;     #(name parameters captured position source)
;;;
;;; `captured' are the names of the variables the procedure has captured;
;;; position is "file:line"; source is there if the program was compiled with
;;; --source, or the procedure made by eval.
;;;
;;; What describes a place in the code can also be #(description outer): it is in a procedure
;;; that has been inlined, and outer describes, in the same way, where that was.

;;; ---------------------------------------------------------------- Procedures

;; (%debug-wanted!) comes before the descriptions are read: lib/debughere.scm, where they are in the program, or lib/debugfile.scm.
(define (%description f)                ; or #f; f may be one
  (if (vector? f) f (%description-of-closure f)))
(define (%description-of-closure f)
  (%debug-wanted!)
  (let* ((parts (%closure-parts f)) (disguised (%disguised parts)))
    (cond (disguised (car disguised))
          ((vector? (vector-ref parts 0)) (vector-ref parts 0))
          (else #f))))

;; Procedures made by `eval-core' or `advise' look like parts of the evaluator, or of
;; advice.scm. When these are used they add a procedure here, which gets the result of
;; %closure-parts, and returns (description . captured variables), or #f if it is none of its own.
(define %disguises '())
(define (%add-disguise! f) (if (not (memq f %disguises)) (set! %disguises (cons f %disguises))))
(define (%disguised parts)
  (let loop ((l %disguises)) (if (null? l) #f (or ((car l) parts) (loop (cdr l))))))

;; The same for frames; #f, or see %evaluated-frame in eval.scm.
(define %disguised-frame #f)

(define (%part f i) (let ((d (%description f))) (if d (vector-ref d i) #f)))

(define (procedure-name f)              ; a symbol; #f if it has none
  (%debug-wanted!)
  (let ((parts (if (vector? f) f (%closure-parts f))))
    (if (symbol? (vector-ref parts 0)) (vector-ref parts 0) (%part f 0))))
(define (procedure-parameters f) (%copy (%part f 1)))
(define (%clauses? params) (and (pair? params) (not (symbol? (car params)))))    ; those of a `case-lambda', a list of them
(define (procedure-position f) (%part f 3))
(define (procedure-source f) (%copy (%part f 4)))
;; Those of compiled procedures are in memory that cannot be written; callers get their own.
(define (%copy x)
  (cond ((pair? x) (cons (%copy (car x)) (%copy (cdr x))))
        ((vector? x) (list->vector (map %copy (vector->list x))))
        (else x)))

(define (procedure->string f)           ; for example "#<procedure fib math.scm:12>"
  (let ((name (procedure-name f)) (position (procedure-position f)))
    (string-append "#<procedure" (if name (string-append " " (symbol->string (%without-prefix name))) "")
                   (if position (string-append " " position) "") ">")))

;; The variables f has captured, with their values: ((name . value) ...)
(define (procedure-captured f)
  (let* ((parts (%closure-parts f)) (info (vector-ref parts 0)) (disguised (%disguised parts)))
    (cond (disguised (cdr disguised))
          ((vector? info) (map cons (vector-ref info 2) (cdr (vector->list parts))))
          (else '()))))

;;; ---------------------------------------------------------------- Stacks

;; A frame: a procedure waiting for a call to return. variables is a list
;; ((name . value) ...) of those it still needs.
(define-record frame info variables)
(define (frame-name f) (vector-ref (frame-info f) 0))
(define (frame-position f) (vector-ref (frame-info f) 3))

;; The frames of a continuation made by call/cc, innermost first.
(define (continuation-frames k) (%first-frames k #f))

(define (%first-frames k most)          ; most: how many at most, #f: all
  (let ((parts (%closure-parts k)))
    (if (eq? (vector-ref parts 0) 'continuation) (%frames-of (vector-ref parts 1) most) '())))

(define (%frames-of k most)             ; k: the object with the stack
  (define wanted (%debug-wanted!))
  (define (add shown f call)
    (if most (set! most (- most 1)))
    (cons shown (next f call)))
  (define (next f call) (frames (vector-ref f 3) (vector-ref f 2) call))
  (define (frames k i call)             ; call: what %disguised-frame said about the frame before
    (let* ((f (%stack-frame k i)) (info (and f (vector-ref f 0))) (seen (and info %disguised-frame (%disguised-frame f call))))
      (cond ((or (not f) (and most (<= most 0))) '())
            ((pair? seen) (add (cdr seen) f (car seen)))
            ((fixnum? info) (add (make-frame (vector (string->symbol (string-append "#" (number->string info))) '() '() #f #f) '()) f #f))
            ((or seen (not info)) (next f call))
            ((procedure? info)          ; was called with a wrong number of arguments
             (add (make-frame (or (%description info) (vector #f '() '() #f #f)) '()) f #f))
            (else (inlined info f)))))
  (define (inlined info f)               ; the variables are those of the procedure around all others
    (if (= (vector-length info) 2)
        (begin (if most (set! most (- most 1)))
               (cons (make-frame (vector-ref info 0) '()) (inlined (vector-ref info 1) f)))
        (add (make-frame info (%saved-variables f)) f #f)))
  (frames k 0 #f))

(define (%saved-variables f)            ; of what %stack-frame returns
  (let loop ((names (vector-ref f 1)) (i 6))
    (cond ((null? names) '())
          ((symbol? (car names)) (cons (cons (car names) (vector-ref f i)) (loop (cdr names) (+ i 1))))
          ((null? (car names)) (loop (cdr names) (+ i 1)))     ; what was there is not needed any more: src/blocks.scm
          (else                          ; the closure, and which of its variables were still needed: src/live.scm
           (let ((parts (%closure-parts (vector-ref f i))))
             (append (map (lambda (e) (cons (car e) (vector-ref parts (+ (cdr e) 1)))) (car names)) (loop (cdr names) (+ i 1))))))))

;;; ---------------------------------------------------------------- Showing

;; x as text of at most n characters
(define (%brief x n)
  (let ((s (with-output-to-string (lambda () (write-limited x (current-output) 3 8)))))
    (if (> (string-length s) n) (string-append (substring s 0 (- n 3)) "...") s)))

(define (%show-frame i f port)
  (write-string (string-append "  " (number->string i) " in " (symbol->string (or (frame-name f) 'lambda))) port)
  (if (frame-position f) (write-string (string-append " (" (frame-position f) ")") port))
  (let loop ((l (filter %worth-showing? (%parameters-first f))) (separator ": "))
    (if (pair? l)
        (begin (write-string (string-append separator (symbol->string (caar l)) " = " (%brief (cdar l) 60)) port)
               (loop (cdr l) ", "))))
  (newline port))

;; For people: the parameters as in the source, then the others. A frame has them in the order that costs least (src/blocks.scm).
(define (%parameters-first f)
  (let loop ((names (vector-ref (frame-info f) 1)) (rest (frame-variables f)))      ; names: also (x . more), or those of several clauses
    (cond ((null? names) rest)
          ((pair? names) (loop (car names) (loop (cdr names) rest)))
          (else (let ((of-this-name (filter (lambda (v) (eq? (car v) names)) rest)))
                  (append of-this-name (filter (lambda (v) (not (eq? (car v) names))) rest)))))))

;; Not a local procedure under its own name, nor one without a name, nor what has no value yet, nor
;; what only the library calls like this.
(define (%worth-showing? v)
  (not (or (eq? (cdr v) (void)) (string-prefix? "%" (symbol->string (car v))) (and (procedure? (cdr v)) (or (eq? (car v) '_) (eq? (procedure-name (cdr v)) (car v)))))))

(define (show-frames frames port)
  (let loop ((l frames) (i 0))
    (cond ((null? l) #f)
          ((and (>= i 12) (pair? (cdr l)))
           (let ((n (length l)))
             (write-string (string-append "  ... and " (if (< (+ i n) (- %enough-frames 100)) (number->string n) "many") " more\n") port)))
          (else (%show-frame i (car l) port) (loop (cdr l) (+ i 1))))))

;; The frames of k, without those of the machinery that signals and handles errors,
;; and of whoever started the program (src/run.scm).
(define %enough-frames 1000)            ; when memory has ended, there are a few MB for this list
;; Nobody else has this list, so we change it instead of making another one.
(define (error-frames k)
  (let ((all (cons #f (%first-frames k %enough-frames))))
    (let loop ((before all))
      (let ((l (cdr before)))
        (cond ((null? l) (cdr all))
              ((%frame-from? (car l) '("src/run.scm")) (set-cdr! before '()) (cdr all))
              ((%frame-from? (car l) '("lib/errors.scm" "lib/dynamic.scm" "lib/debug.scm" "lib/interrupt.scm" "lib/advice.scm"))
               (set-cdr! before (cdr l))
               (loop before))
              (else (loop l)))))))

(define (%frame-from? f files)
  (let ((position (frame-position f)))
    (and position (any (lambda (file) (string-prefix? file position)) files))))

;; Show where we are.
(define (backtrace) (show-frames (call/cc error-frames) (current-output)))

;; Everything there is to know about x.
(define (describe x)
  (define (field name value) (print "  " name " = " (%brief value 100)))
  (cond ((procedure? x)
         (print "procedure " (or (procedure-name x) "without a name")
                (if (procedure-parameters x) (string-append " " (%brief (procedure-parameters x) 60)) "")
                (if (procedure-position x) (string-append ", from " (procedure-position x)) ""))
         (for-each (lambda (v) (field (car v) (cdr v))) (procedure-captured x))
         (if (procedure-source x) (begin (write (procedure-source x)) (newline))))
        ((record? x)
         (let ((type (%record-ref x 0)))
           (print "record " (if (record? type) (%record-word type 1) type))
           (if (record? type)
               (for-each (lambda (f) (field (car f) (cdr f))) (%record-fields x)))))
        ((pair? x)
         (print (if (list? x) (string-append "list of " (number->string (length x))) "pair") ": " (%brief x 200)))
        ((vector? x)
         (print "vector of " (vector-length x))
         (let loop ((i 0)) (if (and (< i (vector-length x)) (< i 10)) (begin (field i (vector-ref x i)) (loop (+ i 1))))))
        ((string? x) (print "string of " (string-length x) " bytes: " (%brief x 200)))
        ((symbol? x)
         (print "symbol " x)
         (if (symbol-bound? x) (begin (write-string "its value: ") (describe (symbol-value x)))))
        (else
         (print (cond ((fixnum? x) "fixnum ") ((flonum? x) "flonum ") ((char? x) "character ") ((boolean? x) "boolean ")
                      (else (%kind-of-other x)))
                (%brief x 100)))))

;; For exact numbers: see lib/exact.scm.
(define (%kind-of-other x) "constant ")

;;; ---------------------------------------------------------------- Pretty printing

;; Write x on several lines if it is wider than 80 columns. How to lay out a form is
;; given by (style x): (n . indent) if the first n operands stay on the line of
;; the head, and others go below, indented; #f to align all operands.
(define (pretty-print x . options)       ; port, style
  (define port (if (pair? options) (car options) (current-output)))
  (define style (if (and (pair? options) (pair? (cdr options))) (cadr options) %source-style))
  (define (put s) (write-string s port))
  (define (text x) (let ((p (open-output-string))) (write x p) (get-output-string p)))
  ;; Write x at this column, followed by `closing' parentheses.
  (define (item x column closing)
    (let ((s (text x)))
      (cond ((or (not (pair? x)) (<= (+ column (string-length s) closing) 80)) (put s))
            ((and (eq? (car x) 'quote) (pair? (cdr x)) (null? (cddr x)))
             (put "'") (item (cadr x) (+ column 1) closing))
            (else
             (put "(")
             (let ((rule (and (symbol? (car x)) (style x))) (head (text (car x))))
               (cond (rule
                      (put head)
                      (operands (cdr x) (car rule) (+ column (string-length head) 2) (+ column (cdr rule)) closing))
                     ((and (symbol? (car x)) (pair? (cdr x)) (< (string-length head) 20))
                      (let ((below (+ column (string-length head) 2)))
                        (put head) (put " ") (item (cadr x) below 0) (below-each (cddr x) below closing)))
                     (else (item (car x) (+ column 1) 0) (below-each (cdr x) (+ column 1) closing))))
             (put ")")))))
  (define (operands l n column indent closing)
    (if (and (> n 0) (pair? l))
        (begin (put " ")
               (item (car l) column (if (pair? (cdr l)) 0 (+ closing 1)))
               (operands (cdr l) (- n 1) (+ column (string-length (text (car l))) 1) indent closing))
        (below-each l indent closing)))
  (define (below-each l column closing)
    (cond ((pair? l)
           (put "\n") (put (make-string column 32))
           (item (car l) column (if (pair? (cdr l)) 0 (+ closing 1)))
           (below-each (cdr l) column closing))
          ((not (null? l)) (put " . ") (put (text l)))))
  (item x 0 0)
  (put "\n"))

(define (%source-style x)
  (case (car x)
    ((define lambda when unless define-macro define-record match case let* letrec with-handler) '(1 . 2))
    ((let) (if (and (pair? (cdr x)) (symbol? (cadr x))) '(2 . 2) '(1 . 2)))
    ((begin) '(0 . 2))
    ((if) '(1 . 4))
    (else #f)))

;;; ---------------------------------------------------------------- Time

;; What (time e) in macros.scm and src/r7rs-syntax.scm stands for. Like Gambit, we say more than how long it took. The clock is read last before
;; the call and first after it, and what we do here allocates nothing that would be counted.
(define (%timed thunk show-form)
  (let* ((n (%gc-count)) (collecting (%usage 4)) (user (%usage 2)) (system (%usage 3)) (minor (%usage 5)) (major (%usage 6))
         (bytes (%usage 0)) (before (%usage 1)) (cpu (%usage 1)) (start (%clock)) (value (thunk))
         (real (- (%clock) start)) (cpu (max 0 (- (%usage 1) cpu (- cpu before))))         ; without what it takes to ask
         (bytes (- (%usage 0) bytes))
         (n (- (%gc-count) n)) (collecting (- (%usage 4) collecting)) (user (- (%usage 2) user)) (system (- (%usage 3) system))
         (minor (- (%usage 5) minor)) (major (- (%usage 6) major)))
    (define (line . l) (for-each (lambda (s) (write-string s stderr)) l) (newline stderr))
    (show-form)
    (newline stderr)
    (line "    " (%show-ns real) " real time")
    (line "    " (%show-ns cpu) " cpu time (" (%show-ns user) " user, " (%show-ns system) " system)")
    (line "    " (if (= n 0) "no collections" (string-append (number->string n) (if (= n 1) " collection, " " collections, ") (%show-ns collecting))))
    (line "    " (number->string bytes) " bytes allocated")
    (line "    " (number->string minor) " minor and " (number->string major) " major page faults")
    value))

;; 3 digits or more: 12 ns, 1.23 us, 12.3 us, 123 us, 1.23 ms ...
(define (%show-ns ns)
  (let loop ((unit 1) (names '(" ns" " us" " ms" " s")))
    (if (and (>= (quotient ns unit) 1000) (pair? (cdr names))) (loop (* unit 1000) (cdr names))
        (let* ((whole (quotient ns unit)) (digits (if (= unit 1) 0 (max 0 (- 3 (string-length (number->string whole))))))
               (fraction (number->string (+ 1000 (quotient (- ns (* whole unit)) (max 1 (quotient unit 1000)))))))
          (string-append (number->string whole) (if (= digits 0) "" (string-append "." (substring fraction 1 (+ 1 digits)))) (car names))))))

;; For ,bench: again and again for about a second, in rounds of at least 20 ms. Shows the mean, and the fastest round, that which was disturbed
;; least. Returns the value of the first run, which does not count: the caches are cold then.
(define (%bench thunk)
  (define (round n) (let ((start (%clock))) (let loop ((i n)) (if (> i 0) (begin (thunk) (loop (- i 1))))) (- (%clock) start)))
  (define (per n ns) (if (< ns (* 1000 n)) (string-append (number->string (quotient ns n)) "." (number->string (quotient (* 10 (remainder ns n)) n)) " ns")
                         (%show-ns (quotient ns n))))
  (let* ((value (thunk)) (size (let loop ((n 1)) (if (or (>= (round n) 20000000) (> n 1000000000)) n (loop (* 2 n)))))
         (collections (%gc-count)) (bytes (%usage 0)) (start (%clock)))
    (let loop ((rounds 0) (all 0) (fastest #f))
      (if (or (= rounds 0) (< (- (%clock) start) 1000000000))
          (let ((ns (round size))) (loop (+ rounds 1) (+ all ns) (if fastest (min fastest ns) ns)))
          (let ((runs (* rounds size)) (bytes (- (%usage 0) bytes)) (n (- (%gc-count) collections)))
            (write-string (string-append "    " (per runs all) " per run, " (per size fastest) " in the fastest of " (number->string rounds) " rounds; " (number->string runs) " runs\n    "
                                         (number->string (quotient bytes runs)) " bytes per run; " (number->string n) (if (= n 1) " collection\n" " collections\n")) stderr))))
    value))
