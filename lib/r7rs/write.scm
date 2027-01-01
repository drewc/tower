;;; write.scm -- from data to text.
;;;
;;; `write' and `display' label the pairs and vectors that belong to cycles, as
;;; in #0=(a . #0#), and `write-shared' all those met twice. Finding them takes
;;; a table of objects, so we first check that the datum is not simply a tree.

(define r7:write
  (case-lambda ((x) (r7:write x (%current-output))) ((x p) (%write-datum x (%output p #t 'write) #t))))
(define r7:display
  (case-lambda ((x) (r7:display x (%current-output))) ((x p) (%write-datum x (%output p #t 'display) #f))))
(define r7:write-shared
  (case-lambda
    ((x) (r7:write-shared x (%current-output)))
    ((x p) (let ((port (%output p #t 'write-shared))) (%write-labelled x port #t (%find-labels x #t -1))))))
(define r7:write-simple
  (case-lambda ((x) (r7:write-simple x (%current-output))) ((x p) (%write-labelled x (%output p #t 'write-simple) #t #f))))

(define (%write-datum x port slashify?)
  (%write-labelled x port slashify? (if (or (pair? x) (vector? x)) (%find-cycles x) #f)))

(define (%write-labelled x port slashify? labels)
  (%claim-port port)
  (%print-datum x port slashify? labels)
  (%done port))

;;; ---------------------------------------------------------------- Labels

;; n minus the number of pairs and vectors in x, seen as a tree, or 0 if there
;; are too many.
(define (%steps-left x n)
  (cond ((= n 0) 0)
        ((pair? x) (%steps-left (cdr x) (%steps-left (car x) (- n 1))))
        ((vector? x)
         (let loop ((i 0) (n (- n 1)))
           (if (= i (vector-length x)) n (loop (+ i 1) (%steps-left (vector-ref x i) n)))))
        (else n)))

;; The labels for `write'. Large data without cycles should not need a table, and small data with some, not many steps:
;; so we take turns, with more steps and larger tables each time, and in the end a table without a limit.
(define (%find-cycles x)
  (let loop ((steps 10000))
    (if (> (%steps-left x steps) 0) #f
        (let ((labels (%find-labels x #f (if (< steps 1000000) (quotient steps 100) -1))))
          (if (eq? labels 'unknown) (loop (* steps 10)) labels)))))

;; A table where the objects to label have the value `label'; or #f if there are
;; none; or `unknown' if there are `limit' objects or more. With `shared?', these are
;; all the objects met more than once, otherwise only those met again inside of themselves.
(define (%find-labels x shared? limit)
  (define table (make-identities))
  (define found? #f)
  (define left limit)                   ; never 0 if we start with -1
  (define (walk x)
    (if (and (or (pair? x) (vector? x)) (not (eq? left 0)))
        (let ((state (identity-ref table x #f)))
          (cond ((not state)
                 (identity-set! table x 'open)
                 (set! left (- left 1))
                 (if (pair? x)
                     (begin (walk (car x)) (walk (cdr x)))
                     (vector-for-each walk x))
                 (if (eq? (identity-ref table x #f) 'open) (identity-set! table x 'done)))
                ((or shared? (eq? state 'open))
                 (identity-set! table x 'label)
                 (set! found? #t))))))
  (walk x)
  (cond ((eq? left 0) 'unknown) (found? table) (else #f)))

;;; ---------------------------------------------------------------- Printer

;; slashify?: `literal for constants that %read-literal reads again.
;; labels: #f, or the table made by %find-labels. When we print an object to
;; label for the first time, its value becomes its number.
(define (%print-datum x port slashify? labels)
  (define next-label 0)
  (define (put s) (%put-range s 0 (string-length s) port))
  (define (labelled? x)
    (and labels (not (memq (identity-ref labels x 'done) '(open done)))))

  ;; Print the label of x. Is that all there is to print?
  (define (print-label x)
    (let ((label (if (labelled? x) (identity-ref labels x #f) #f)))
      (put (if label "#" ""))
      (cond ((fixnum? label) (put (%fixnum->string label 10)) (put "#") #t)
            (label
             (identity-set! labels x next-label)
             (put (%fixnum->string next-label 10))
             (put "=")
             (set! next-label (+ next-label 1))
             #f)
            (else #f))))

  (define (print x)
    (cond ((text? x) (%put-text x port slashify?))
          ((symbol? x) (if slashify? (%write-symbol x port) (put (symbol-name x))))
          ((%quick-number? x)
           (if (not (%room? port 32)) (%reserve! port 32))
           (set-output-port-fill! port (%number-into! (output-port-buffer port) (output-port-fill port) x)))
          ((char? x) (if slashify? (%write-character x port) (%put-char x port)))
          ((or (bignum? x) (ratio? x)) (put (exact:number->string x)))   ; pruned when no code makes one
          ((pair? x) (if (not (print-label x)) (print-pair x)))
          ((vector? x)
           (when (not (print-label x))
             (put "#(")
             (vector-for-each (separated print) x)
             (put ")")))
          ((string? x)
           (put "#u8(")
           (let ((print-byte (separated print)))
             (do ((i 0 (+ i 1))) ((= i (string-length x))) (print-byte (byte-ref x i))))
           (put ")"))
          ((f64vector? x) (put "#f64(") (for-each (separated print) (%f64vector->list x)) (put ")"))
          ((multiple? x) (for-each (separated print) (multiple-values x)))
          ((%complex? x) (put (%complex-arithmetic 'number->string x 10)))
          ((%keyword? x) (print-keyword (%keyword-text x)))
          ((and (%number-vector? x) (vector? (%number-vector-elements x)))
           (put (car (find (lambda (k) (eq? (cadr k) (%number-vector-kind x))) %number-vector-kinds)))
           (put "(") (vector-for-each (separated print) (%number-vector-elements x)) (put ")"))
          ((and (eq? slashify? 'literal) (or (eof-object? x) (void? x))) (put (if (eof-object? x) "#!eof" "#!void")))
          ((condition? x) (put "#<error ") (print (r7:error-object-message x)) (put ">"))
          ((record? x) (print-record x))
          (else (%print x port slashify? 1 1)))) ; constants and procedures: as in the core

  (define (print-keyword name)          ; foo: or |a b|:
    (cond ((eq? slashify? 'literal) (put "#:") (%put-text name port #t))
          (else (let ((bytes (text->utf8 name)))
                  (if (or (not slashify?) (%plain-symbol? bytes)) (put bytes) (%write-quoted bytes #\| %barred port))
                  (put ":")))))

  ;; f, with a space before each call but the first
  (define (separated f)
    (let ((first? #t))
      (lambda (x) (if first? (set! first? #f) (%put-ascii #\space port)) (f x))))

  (define (print-pair x)
    (let ((prefix (and (pair? (cdr x)) (not (labelled? (cdr x))) (%abbreviation x))))
      (cond (prefix (put prefix) (print (cadr x)))
            (else
             (%put-ascii #\( port)
             (print (car x))
             (let loop ((x (cdr x)))
               (cond ((null? x))
                     ((and (pair? x) (not (labelled? x))) (%put-ascii #\space port) (print (car x)) (loop (cdr x)))
                     (else (put " . ") (print x))))
             (%put-ascii #\) port)))))

  ;; #<point x: 1 y: ...>. What is inside is only shown if it is simple, as
  ;; records are often part of cycles.
  (define (print-record r)
    (let ((type (%record-ref r 0)) (short (%library-form (if (port? r) (port-core r) r))))
      (put "#<")
      (cond
        (short (put short))
        ((%type-descriptor? type)
         (put (symbol-name (%record-word type 1)))
         (for-each (lambda (field)
                     (put " ") (put (symbol-name (car field))) (put ": ")
                     (let ((v (cdr field)))
                       (if (or (pair? v) (vector? v) (string? v) (and (record? v) (not (text? v)) (not (r7:number? v))))
                           (put "...")
                           (print v))))
                   (%record-fields r)))
        ;; a structure of (gambit): its type is a record whose third word is the name
        ((and (record? type) (> (%vector-length type) 2) (record? (%record-ref type 0)) (symbol? (%record-ref type 2)))
         (put (symbol-name (%record-ref type 2))))
        (else (put "record type")))
      (put ">")))
  (print x))

;;; ---------------------------------------------------------------- For debuggers

;; In place of the core's %brief (lib/debug.scm): how values look in backtraces.
(define (%brief x n)
  (let ((port (open-output-string)))
    (%print-datum (%shortened x 3 8) port #t #f)
    (let ((s (utf8->text (get-output-string port))))
      (text->utf8 (if (> (r7:string-length s) n) (r7:string-append (r7:substring s 0 (- n 3)) (utf8->text "...")) s)))))

;; A copy of x, with ... for what is deeper or longer.
(define (%shortened x depth length)
  (define (elements l n)
    (cond ((and (= n 0) (pair? l)) '(...))
          ((pair? l) (cons (%shortened (car l) (- depth 1) length) (elements (cdr l) (- n 1))))
          ((null? l) '())
          (else (%shortened l (- depth 1) length))))
  (cond ((not (or (pair? x) (vector? x))) x)
        ((= depth 0) '...)
        ((pair? x) (elements x length))
        (else
         (let ((n (min length (vector-length x))))
           (list->vector (append (map (lambda (i) (%shortened (vector-ref x i) (- depth 1) length)) (iota n))
                                 (if (< n (vector-length x)) '(...) '())))))))

;;; ---------------------------------------------------------------- Literals

(define %character-names
  '((#\space . "space") (#\newline . "newline") (#\tab . "tab") (#\return . "return") (#\nul . "null")
    (#\x7 . "alarm") (#\x8 . "backspace") (#\x7F . "delete") (#\x1B . "escape")))

(define (%write-character c port)
  (%put-string "#\\" port)
  (let ((name (assq c %character-names)))
    (cond (name (%put-string (cdr name) port))
          ((< (char->integer c) 32)
           (%put-string "x" port)
           (%put-string (%fixnum->string (char->integer c) 16) port))
          (else (%put-char c port)))))

;; What is special in the text of data, for %find-class
(define %quoted 1)                      ; " or \ or a control character: in a string, it is written in another way
(define %barred 2)                      ; the same for a symbol between bars: |
(define %not-in-names 4)                ; a symbol with this byte needs bars. What is not ASCII has them: 6.13.3.
(define %text-classes
  (let ((classes (make-string 256 0)))
    (define (add! bits bytes) (for-each (lambda (b) (byte-set! classes b (bitwise-or bits (byte-ref classes b)))) bytes))
    (add! 7 (append (iota 32) '(92 127)))
    (add! %quoted '(34))
    (add! %barred '(124))
    (add! %not-in-names (append '(32 34 39 40 41 44 59 91 93 96 124) (map (lambda (i) (+ i 128)) (iota 128))))
    classes))

(define (%put-text t port slashify?)
  (let* ((chars (text-chars t)) (bytes (if (and (string? chars) (%ascii-bytes? chars 0 (string-length chars))) chars (text->utf8 t))))
    (if slashify? (%write-quoted bytes #\" %quoted port) (%put-range bytes 0 (string-length bytes) port))))

;; The bytes s between two quotes, which are the character `mark'. class: the bytes that are not just copied.
(define (%write-quoted s mark class port)
  (define end (string-length s))
  (%put-ascii mark port)
  (let loop ((start 0))
    (let ((i (%find-class s start end class %text-classes)))
      (%put-range s start i port)
      (when (< i end)
        (let ((escape (%escape (byte-ref s i)))) (%put-range escape 0 (string-length escape) port))
        (loop (+ i 1)))))
  (%put-ascii mark port))

(define (%escape b)
  (case b
    ((34) "\\\"") ((92) "\\\\") ((124) "\\|") ((7) "\\a") ((8) "\\b") ((9) "\\t") ((10) "\\n") ((13) "\\r")
    (else (string-append "\\x" (%fixnum->string b 16) ";"))))

(define (%write-symbol s port)
  (let ((name (symbol-name s)))
    (if (%plain-symbol? name) (%put-range name 0 (string-length name) port) (%write-quoted name #\| %barred port))))

;; Would the reader take these bytes for a number? This is what %parse-parts in complex.scm accepts, for a text that does not begin with #. That could
;; tell, too, but then each program that writes a symbol would contain all that makes numbers. tests/r7rs/number-symbols.scm compares them.
(define (%number-syntax? s)
  (let* ((end (string-length s)) (last (bitwise-or (byte-ref s (- end 1)) 32)))
    (cond ((%real-syntax? s 0 end) #t)
          ((and (> end 1) (eq? last 105)) ; which sign is it that begins the imaginary part? That of an exponent leaves something that is no number
           (let loop ((i (- end 2)))
             (cond ((< i 0) #f)
                   ((and (%sign? (byte-ref s i))
                         (or (eq? i 0) (%real-syntax? s 0 i))
                         (or (eq? i (- end 2)) (%real-syntax? s i (- end 1))))
                    #t)
                   (else (loop (- i 1))))))
          (else
           (let ((at (string-index s #\@)))
             (and at (%real-syntax? s 0 at) (%real-syntax? s (+ at 1) end)))))))
(define (%sign? byte) (or (eq? byte 43) (eq? byte 45)))

;; The same for a real number between start and end: %parse-number in lib/exact.scm. After an @, it can have prefixes.
(define (%real-syntax? s start end)
  (let loop ((i start) (radix 10) (radix? #f) (exactness #f))
    (define (prefixed new) (if radix? #f (loop (+ i 2) new #t exactness)))
    (if (and (>= (- end i) 2) (eq? (byte-ref s i) 35))
        (let ((letter (bitwise-or (byte-ref s (+ i 1)) 32)))
          (case letter
            ((120) (prefixed 16)) ((100) (prefixed 10)) ((111) (prefixed 8)) ((98) (prefixed 2))
            ((101 105) (if exactness #f (loop (+ i 2) radix radix? letter)))
            (else #f)))
        (%unsigned-syntax? s (if (and (< i end) (%sign? (byte-ref s i))) (+ i 1) i) i end radix (eq? exactness 101)))))
(define (%unsigned-syntax? s start sign end radix exact?) ; the sign is before start, if there is one
  (define (byte i) (if (< i end) (bitwise-or (byte-ref s i) 32) 0)) ; a letter in lower case; 46 and 47, . and /, stay what they are
  (define (after-digits i) (if (and (< i end) (%digit (byte i) radix)) (after-digits (+ i 1)) i))
  (define (exponent? i)
    (let ((first (if (and (< i end) (%sign? (byte-ref s i))) (+ i 1) i))) (and (< first end) (eq? (after-digits first) end))))
  (let ((i (after-digits start)))
    (cond ((eq? i end) (< start end))
          ((and (eq? (byte-ref s i) 47) (< start i)) ; a ratio, not of 0
           (and (< (+ i 1) end) (eq? (after-digits (+ i 1)) end)
                (let loop ((i (+ i 1))) (and (< i end) (or (not (eq? (byte-ref s i) 48)) (loop (+ i 1)))))))
          ((and (< sign start) (eq? (- end start) 5) (memv (byte start) '(105 110)))
           (and (not exact?) (eq? (byte (+ start 3)) 46) (eq? (byte-ref s (+ start 4)) 48)
                (let ((a (byte (+ start 1))) (b (byte (+ start 2)))) (if (eq? (byte start) 105) (and (eq? a 110) (eq? b 102)) (and (eq? a 97) (eq? b 110))))))
          ((not (eq? radix 10)) #f)
          ((eq? (byte-ref s i) 46)
           (let ((after (after-digits (+ i 1))))
             (and (< 1 (- after start)) (or (eq? after end) (and (eq? (byte after) 101) (exponent? (+ after 1)))))))
          (else (and (< start i) (eq? (byte i) 101) (exponent? (+ i 1)))))))

;; Would the reader take these bytes for a symbol, without bars around them?
(define (%plain-symbol? name)
  (let ((n (string-length name)))
    (and (> n 0)
         (eq? (%find-class name 0 n %not-in-names %text-classes) n)
         (case (byte-ref name 0)
           ((35) #f)
           ((43 45) (or (eq? n 1) (not (%number-syntax? name)))) ; only what starts like a number can be one
           ((46) (and (not (eq? n 1)) (not (%number-syntax? name))))
           ((48 49 50 51 52 53 54 55 56 57) (not (%number-syntax? name)))
           (else #t)))))
