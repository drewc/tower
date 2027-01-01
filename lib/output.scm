;;; output.scm -- output ports and the printer.
;;;
;;; An output port is a buffer and what to do when it is full: write it to a
;;; file descriptor, or for string ports (fd is #f) grow it. The optional port
;;; argument of all procedures defaults to (current-output).

(define-record output-port name fd buffer fill mutex)       ; name: for messages

(define (%open-fd fd name) (make-output-port name fd (make-string 4096 0) 0 (new-mutex)))

;; Flushed by each operation: stderr, and stdout if it is a terminal.
(define stdout (%open-fd 1 "stdout"))
(define stderr (%open-fd 2 "stderr"))
(define %at-terminal? (%terminal? 1))

(define (current-output) (%dynamic-ref 'output stdout))
(define (with-output-to port thunk) (%with-binding 'output port thunk))

(define (with-output-to-string thunk)
  (let ((port (open-output-string)))
    (with-output-to port thunk)
    (get-output-string port)))

;;; ---------------------------------------------------------------- Files and strings

;; The system could not do something with a file; error: its number, positive or negative.
;; For example: cannot open file: "x" (No such file or directory)
;; The reason is a list of words, that all printers show in the same way.
(define (%file-condition message path error)
  (make-condition 'file message (list path (map string->symbol (string-split (symbol-name (%error-text error)) #\space)))))
(define (%file-error message path error) (raise (%file-condition message path error)))

(define (open-output-file path) (%open-output path 1))
(define (open-output-executable path) (%open-output path 2))

(define (%open-output path mode)
  (let ((fd (%open path mode)))
    (if (< fd 0) (%file-error "cannot write file:" path fd) (%open-port fd path))))

;; Those of files that are open: the end of the program flushes them. Several threads may
;; change the list, so it is in a record; see %record-word-cas!. With a type of its own: src/places.scm must see that what is
;; stored there goes to no record of the program.
(define-record %open-files ports)
(define %open-ports (make-%open-files '()))
(define %host-output (cons stdout %open-ports))         ; what to write if host code crashes: see runtime/c/host.c
(define (%change-open-ports! f)
  (let* ((old (%open-files-ports %open-ports)) (new (f old)))
    (cond ((not (%thread)) (set-%open-files-ports! %open-ports new))
          ((not (%record-word-cas! %open-ports 1 old new)) (%change-open-ports! f)))))

(define (%open-port fd name)
  (let ((port (%open-fd fd name)))
    (%change-open-ports! (lambda (l) (cons port l)))
    port))

(define (close-output-port port)
  (let ((fd (output-port-fd port)))
    (if fd (%forget-port! port))
    (%claim-port port)
    (%flush port)
    ;; What another thread still writes must not go to the next file with this number: -1 is never one.
    (if fd (set-output-port-fd! port -1))
    (%unclaim port)
    (if fd (%close fd))))

;; Call f with a port that writes to the file, and close it when f returns.
(define (call-with-output-file path f)
  (let* ((port (open-output-file path)) (value (f port)))
    (close-output-port port)
    value))

(define (open-output-string) (make-output-port "string" #f (make-string 64 0) 0 (new-mutex)))

(define (get-output-string port)
  (%claim (list port))
  (let ((s (substring (output-port-buffer port) 0 (output-port-fill port))))
    (%unclaim port)
    s))

;;; ---------------------------------------------------------------- Buffering

(define (flush-output . port)
  (let ((port (%claim port))) (%flush port) (%unclaim port)))

(define (%flush port)
  (when (output-port-fd port)
    (let ((n (output-port-fill port)))
      (set-output-port-fill! port 0)    ; first, so that an error does not repeat
      (%write-all port (output-port-buffer port) 0 n))))

;; Write n bytes of s from i on: the system may take them in several bites.
(define (%write-all port s i n)
  (when (> n 0)
    (if (%js-may-suspend?) (%wait-for (output-port-fd port) #t #f))
    (let ((written (%write (output-port-fd port) s i n)))
      (if (> written 0)
          (%write-all port s (+ i written) (- n written))
          (begin (%unclaim port) (%file-error "cannot write file:" (output-port-name port) written))))))

;; Make room for n more bytes; n is at most the size of a file's buffer.
(define (%reserve! port n)
  (let ((buffer (output-port-buffer port)) (fill (output-port-fill port)))
    (when (> (+ fill n) (string-length buffer))
      (if (output-port-fd port)
          (%flush port)
          (let ((new (make-string (* 2 (+ fill n)) 0)))
            (string-copy! new 0 buffer 0 fill)
            (set-output-port-buffer! port new))))))

(define (%put-byte b port)
  (%reserve! port 1)
  (let ((fill (output-port-fill port)))
    (byte-set! (output-port-buffer port) fill b)
    (set-output-port-fill! port (+ fill 1))))

(define (%put-string s port) (%put-substring s 0 (string-length s) port))

(define (%put-substring s start end port)
  (let ((n (- end start)))
    (if (and (output-port-fd port) (> n (string-length (output-port-buffer port))))
        (begin (%flush port) (%write-all port s start n))
        (begin
          (%reserve! port n)
          (let ((fill (output-port-fill port)))
            (string-copy! (output-port-buffer port) fill s start n)
            (set-output-port-fill! port (+ fill n)))))))

(define (%put-char c port)
  (let ((n (char->integer c)))
    (if (< n 128)
        (%put-byte n port)
        (begin
          (%reserve! port 4)
          (set-output-port-fill! port
            (%utf8-put! (output-port-buffer port) (output-port-fill port) c))))))

;;; ---------------------------------------------------------------- Public procedures

;; The port to use, given the optional argument. If there are several threads, a
;; port is claimed by one until the operation is done, so that what is written by
;; one call stays together. Whoever has claimed it is busy (see interrupt.scm): what
;; `thread-interrupt!' calls may never return, or print to the same port.
;;
;; Nothing may fail while we have it, or it would never be free again. So arguments are
;; checked before; and a write error first gives it back. Nor do we wait for anything but
;; the system. So a port cannot be part of a deadlock.
(define (%claim l) (%claim-port (if (pair? l) (car l) (current-output))))
(define (%claim-port port)
  (if (%thread) (%lock-port (output-port-mutex port) (%thread)))
  port)
(define (%lock-port mutex me)
  (let ((f (thread-pending me)))
    (cond ((procedure? f)               ; somebody has just asked
           (if (%record-word-cas! me %thread:pending f #f) (f))
           (%lock-port mutex me))
          ((or f (%record-word-cas! me %thread:pending #f %busy)) (%lock! mutex))           ; f: 'closed, and stays so
          (else (%lock-port mutex me)))))

;; If we have claimed it, that is: an interruption may have started the first thread.
(define (%unclaim port)
  (when (and (%thread) (%mine? (output-port-mutex port)))
    (mutex-unlock! (output-port-mutex port))
    (if (pair? (thread-pending (%thread))) (%not-busy! (%thread)))))
(define (%done port)
  (when (%flushed-at-once? port) (%flush port))
  (%unclaim port))
(define (%flushed-at-once? port) (or (eq? port stderr) (and %at-terminal? (eq? port stdout))))

;; Errors in arguments come first, before other threads would have to wait.
(define (write-byte b . port)
  (check-arg (lambda (b) (and (fixnum? b) (<= 0 b) (<= b 255))) b 'write-byte)
  (let ((port (%claim port))) (%put-byte b port) (%done port)))
(define (write-char c . port)
  (check-arg char? c 'write-char)
  (let ((port (%claim port))) (%put-char c port) (%done port)))
(define (write-string s . port)
  (check-arg string? s 'write-string)
  (let ((port (%claim port))) (%put-string s port) (%done port)))
(define (newline . port)
  (let ((port (%claim port))) (%put-byte 10 port) (%done port)))

(define (display x . port)
  (let ((port (%claim port))) (%print x port #f %no-limit %no-limit) (%done port)))
(define (write x . port)
  (let ((port (%claim port))) (%print x port #t %no-limit %no-limit) (%done port)))

;; Like write, but data nested deeper than depth, and the elements of a list or
;; vector after the first `length', are shown as `...'. Safe on circular data.
(define (write-limited x port depth length)
  (check-arg fixnum? depth 'write-limited)
  (check-arg fixnum? length 'write-limited)
  (%claim (list port))
  (%print x port #t depth length)
  (%done port))

;; Display the arguments one after the other, then a newline.
(define (print . l)
  (let ((port (%claim '())))
    (for-each (lambda (x) (%print x port #f %no-limit %no-limit)) l)
    (%put-byte 10 port)
    (%done port)))

;; When the program ends normally or calls exit, call f, the latest one first.
(define %exit-procedures '())
(define (at-exit f) (set! %exit-procedures (cons f %exit-procedures)))

;; Flush all ports and leave.
(define (exit . code)
  (let loop ()
    (when (pair? %exit-procedures)
      (let ((f (car %exit-procedures)))
        (set! %exit-procedures (cdr %exit-procedures))
        (f)
        (loop))))
  (flush-output stdout)
  (flush-output stderr)
  (%flush-files flush-output)
  (%exit (if (pair? code) (car code) 0)))

;; Each only once, even if that fails and we come here again.
(define (%flush-files flush)
  (let ((ports (%open-files-ports %open-ports)))
    (when (pair? ports)
      (%forget-port! (car ports))
      (flush (car ports))
      (%flush-files flush))))
(define (%forget-port! port)
  (%change-open-ports! (lambda (l) (remove (lambda (p) (eq? p port)) l))))

;;; ---------------------------------------------------------------- Printer

(define %no-limit 1000000000000)

;; A symbol, between bars if the reader would take its name for something else.
(define (%write-name name port)
  (define n (string-length name))
  (if (%plain-name? name n) (%put-string name port)
      (begin
        (%put-byte 124 port)
        (let loop ((i 0))
          (when (< i n)
            (let ((b (byte-ref name i)))
              (if (or (eq? b 124) (eq? b 92)) (%put-byte 92 port))
              (%put-byte b port))
            (loop (+ i 1))))
        (%put-byte 124 port))))
(define (%plain-name? name n)
  (define (digit? b) (and (<= 48 b) (<= b 57)))
  (define (number? digits?)                 ; Perhaps. It has only bytes that numbers have; 1+ and - are none.
    (let ((b (byte-ref name (- n 1)))) (and digits? (or (digit? b) (eq? b 46)))))
  (and (< 0 n)
       (not (eq? (byte-ref name 0) 35))     ; #
       (not (member name '("." "+inf.0" "-inf.0" "+nan.0" "-nan.0")))
       (let loop ((i 0) (digits? #f) (numeric? #t))
         (if (= i n) (not (and numeric? (number? digits?)))
             (let ((b (byte-ref name i)))
               (cond ((or (%byte-is? b %delimiter) (memv b '(44 96 124))) #f)      ; , ` |
                     ((digit? b) (loop (+ i 1) #t numeric?))
                     (else (loop (+ i 1) digits? (and numeric? (or (memv b '(43 45 46 47)) (and digits? (memv b '(69 101)))) #t)))))))))      ; + - . / E e

;; `slashify?' distinguishes write from display.
(define (%print x port slashify? depth length)
  (cond ((string? x) (if slashify? (%write-string-literal x port (< depth 1000000)) (%put-string x port)))
        ((symbol? x) (if slashify? (%write-name (symbol-name x) port) (%put-string (symbol-name x) port)))
        ((fixnum? x) (%print-fixnum x port))
        ((pair? x)
         (cond ((<= depth 0) (%put-string "..." port))
               ((%abbreviation x)
                => (lambda (prefix)
                     (%put-string prefix port)
                     (%print (cadr x) port slashify? depth length)))
               (else (%print-list x port slashify? (- depth 1) length))))
        ((null? x) (%put-string "()" port))
        ((char? x) (if slashify? (%write-char-literal x port) (%put-char x port)))
        ((eq? x #t) (%put-string "#t" port))
        ((eq? x #f) (%put-string "#f" port))
        ((flonum? x)
         ;; The seed interpreter cannot run %number-into! (its word primitives are unbound), and
         ;; this writer prints the compiler's own errors: Burger-Dybvig in numbers.scm, which the
         ;; seed runs, keeps them coming. The R7RS writer has %number-into!, and so the saving.
         (%put-string (%flonum->string x) port))
        ((vector? x)
         (if (<= depth 0)
             (%put-string "..." port)
             (%print-vector x port slashify? (- depth 1) length)))
        ((record? x) (%print-record x port depth length))
        ((procedure? x)
         (%put-string (if (< depth 1000000) (procedure->string x) "#<procedure>") port))
        ((void? x) (%put-string "#<void>" port))
        ((eof-object? x) (%put-string "#<eof>" port))
        ((%special? x) (%put-string "#!" port) (%put-string (%special-name x) port))
        ((f64vector? x)
         (%put-string "#f64" port)
         (%print (%f64vector->list x) port slashify? depth length))
        (else (%put-string (or (%other->string x) "#<unknown>") port))))
(define (%f64vector->list v)
  (let loop ((i (- (f64vector-length v) 1)) (l '())) (if (< i 0) l (loop (- i 1) (cons (f64vector-ref v i) l)))))
;; The special objects by number. They are constants of Gambit, which Gerbil uses: a program that is read in Gambit's way has them, see
;; docs/LANGUAGE.md. #!eof and #!void are no such ones, but the end of a file and what (void) returns.
(define %special-names '#(optional rest key unbound unbound2 absent script none unused deleted missing-argument))
(define (%special-name x)
  (let ((n (%special-number x))) (if (< n (vector-length %special-names)) (symbol-name (vector-ref %special-names n)) "special")))
(define (%named-special name)            ; a symbol; or #f
  (let loop ((i 0))
    (cond ((= i (vector-length %special-names)) #f) ((eq? (vector-ref %special-names i) name) (%special i)) (else (loop (+ i 1))))))
(define (%other->string x) #f)          ; for exact numbers: see lib/exact.scm

;; The digits, by recursion. We work on negative numbers, as the absolute value
;; of the smallest fixnum is not a fixnum.
(define (%print-fixnum n port)
  (define (digits n)                    ; n <= 0
    (when (< n -9) (digits (quotient n 10)))
    (%put-byte (- 48 (remainder n 10)) port))
  (if (< n 0)
      (begin (%put-byte 45 port) (digits n))
      (digits (- n))))

(define (%print-list x port slashify? depth length)
  (%put-byte 40 port)
  (let loop ((x x) (left length))
    (if (<= left 0)
        (%put-string "..." port)
        (begin
          (%print (car x) port slashify? depth length)
          (let ((rest (cdr x)))
            (cond ((pair? rest) (%put-byte 32 port) (loop rest (- left 1)))
                  ((null? rest))
                  (else
                   (%put-string " . " port)
                   (%print rest port slashify? depth length)))))))
  (%put-byte 41 port))

;; The prefix ' for x = (quote y), and so on; or #f.
(define (%abbreviation x)
  (and (symbol? (car x)) (pair? (cdr x)) (null? (cddr x))
       (case (car x)
         ((quote) "'")
         ((quasiquote) "`")
         ((unquote) (if (%starts-with-at? (cadr x)) #f ",")) ; ,@x means something else
         ((unquote-splicing) ",@")
         (else #f))))

(define (%starts-with-at? x)
  (and (symbol? x) (string-prefix? "@" (symbol-name x))))

(define (%print-vector v port slashify? depth length)
  (%put-string "#(" port)
  (let ((n (vector-length v)))
    (let loop ((i 0))
      (when (< i n)
        (when (> i 0) (%put-byte 32 port))
        (if (>= i length)
            (%put-string "..." port)
            (begin
              (%print (vector-ref v i) port slashify? depth length)
              (loop (+ i 1)))))))
  (%put-byte 41 port))

;; #<point x: 1 y: 2>. Records cannot be read back, and in practice are often
;; part of cycles: so limits always apply below a record.
(define (%print-whole-record r port depth length)
  (let ((type (%record-ref r 0)) (depth (min depth 3)) (length (min length 12)))
    (cond ((<= depth 0) (%put-string "#<...>" port))
          ((%type-descriptor? type)
           (%put-string "#<" port)
           (%put-string (symbol-name (%record-word type 1)) port)
           (for-each (lambda (field)
                       (%put-byte 32 port)
                       (%put-string (symbol-name (car field)) port)
                       (%put-string ": " port)
                       (%print (cdr field) port #t (- depth 1) length))
                     (%record-fields r))
           (%put-byte 62 port))
          ((%type-descriptor? r)
           (%put-string "#<type " port)
           (%put-string (symbol-name (%record-word r 1)) port)
           (%put-byte 62 port))
          (else (%put-string "#<record>" port)))))

;; With a limit, output is for a person who wants to know which one it is.
(define (%print-record x port depth length)
  (let ((short (if (< depth 1000000) (%short-form x) #f)))
    (if short
        (begin (%put-string "#<" port) (%put-string short port) (%put-byte 62 port))
        (%print-whole-record x port depth length))))

;; Things that have a name are shown by name, and those of the library by what matters about
;; them; #f for others. (`describe' shows all the fields.)
(define (%short-form x)
  (cond ((%record-name x)
         => (lambda (name)
              (string-append (symbol-name (%record-word (%record-ref x 0) 1)) " " (if (symbol? name) (symbol-name name) name))))
        (else (%library-form x))))
(define (%library-form x)
  (cond ((hash-table? x)
         (let ((n (hash-table-count x))) (string-append "table " (number->string n) (if (= n 1) " entry" " entries"))))
        ((input-port? x) (string-append "input-port " (input-port-name x)))
        ((output-port? x) (string-append "output-port " (output-port-name x)))
        ((thread? x)
         (cond ((thread-name x) (string-append "thread " (%name->string (thread-name x))))
               ((not (eq? (thread-waiting x) #t)) "thread")
               ((thread-ok? x) "thread, has ended")
               (else "thread, ended by an error")))
        ((mutex? x)
         (let ((owner (mutex-owner x)))
           (cond ((not owner) "mutex, free")
                 ((and (thread? owner) (thread-name owner)) (string-append "mutex held by " (%name->string (thread-name owner))))
                 (else "mutex, locked"))))
        ((channel? x)
         (let ((state (channel-state x)))
           (string-append (if (vector-ref state 4) "channel with " "closed channel with ") (number->string (vector-ref state 1))
                          (if (eq? (vector-ref state 1) 1) " item" " items"))))
        ((waiting-room? x) "waiting-room")
        (else #f)))
(define (%record-name x)
  (let ((type (%record-ref x 0)))
    (if (%type-descriptor? type)
        (let* ((field (assq 'name (%record-fields x))) (name (if field (cdr field) #f)))
          (if (or (symbol? name) (string? name)) name #f))
        #f)))

;; ((name . value) ...), for a record of any type. See define-record.
(define (%record-fields r)
  (let loop ((l (%record-word (%record-ref r 0) 2)) (i 1))
    (cond ((not (pair? l)) '())
          ((pair? (car l)) (cons (cons (caar l) (%record-ref-flonum r (cdar l))) (loop (cdr l) i)))
          (else (cons (cons (car l) (%record-word r i)) (loop (cdr l) (+ i 1)))))))

;; Made by define-record: a record of type #f. Or by define-host-type: of type #t.
(define (%type-descriptor? x)
  (and (record? x) (let ((type (%record-ref x 0))) (or (eq? type #f) (eq? type #t)))))

;;; ---------------------------------------------------------------- Literals

(define %char-names
  '((#\space . "space") (#\newline . "newline") (#\tab . "tab") (#\return . "return")
    (#\nul . "nul")))

(define (%write-char-literal c port)
  (%put-string "#\\" port)
  (let ((name (assq c %char-names)) (n (char->integer c)))
    (cond (name (%put-string (cdr name) port))
          ((and (< 32 n) (< n 127)) (%put-byte n port))
          (else (%put-byte 120 port) (%put-string (number->string n 16) port)))))

;; Control characters, and bytes that are not UTF-8, are escaped. The rest is
;; copied in runs.
;; people?: of many zeros at the end, as in a buffer, show one.
(define (%write-string-literal s port people?)
  (let* ((size (string-length s))
         (used (if people? (let loop ((i size)) (if (and (> i 0) (eq? (byte-ref s (- i 1)) 0)) (loop (- i 1)) i)) size))
         (end (if (> (- size used) 4) used size)))
    (%put-byte 34 port)
    (let loop ((start 0) (i 0))         ; bytes from start to i are still to be output
      (if (= i end)
          (%put-substring s start end port)
          (let ((size (%utf8-size s i)))
            (let ((escape (if (= size 1) (%string-escape (byte-ref s i)) #f)))
              (if escape
                  (begin
                    (%put-substring s start i port)
                    (%put-string escape port)
                    (loop (+ i 1) (+ i 1)))
                  (loop start (+ i size)))))))
    (if (< end size) (%put-string "\\0..." port))
    (%put-byte 34 port)))

(define (%string-escape b)
  (case b
    ((34) "\\\"")
    ((92) "\\\\")
    ((10) "\\n")
    ((9) "\\t")
    ((13) "\\r")
    ((0) "\\0")
    (else
     (if (and (<= 32 b) (< b 127))
         #f
         (string-append "\\x" (number->string b 16) ";")))))
