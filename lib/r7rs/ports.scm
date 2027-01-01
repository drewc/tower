;;; ports.scm -- ports.
;;;
;;; A port of R7RS is a record around one of the core (lib/output.scm,
;;; lib/input.scm), which has the buffer and knows about UTF-8. We add what is
;;; textual or binary, open or closed, and the current ports as parameters.
;;;
;;; Reading or writing a single character or byte must cost little. So a port has a field that answers all
;;; questions at once: is it open, and is an operation done when the buffer has changed? Then buffers.scm does it.

(define-record port
  core                                  ; an input-port or output-port of the core
  textual?
  open?
  quick                                 ; %quick-kind, or #f if the port is closed, or flushed by each operation; see read-line
  reader)                               ; the state of `read' (read.scm), once it has been used

(define-macro (%quick-kind input? textual?) `(if ,input? (if ,textual? 1 2) (if ,textual? 3 4)))
(define (%new-port core textual?)
  (make-port core textual? #t (if (%flushed-at-once? core) #f (%quick-kind (input-port? core) textual?)) #f))

(define %stdin (%new-port stdin #t))
(define %stdout (%new-port stdout #t))
(define %stderr (%new-port stderr #t))

(define r7:current-input-port (make-parameter %stdin))
(define r7:current-output-port (make-parameter %stdout))
(define r7:current-error-port (make-parameter %stderr))

(define (r7:port? x) (port? x))
(define (r7:input-port? x) (and (port? x) (input-port? (port-core x))))
(define (r7:output-port? x) (and (port? x) (output-port? (port-core x))))
(define (r7:textual-port? x) (and (port? x) (port-textual? x)))
(define (r7:binary-port? x) (and (port? x) (not (port-textual? x))))
(define (r7:input-port-open? p) (if (r7:input-port? p) (port-open? p) (%wrong 'input-port-open? "not an input port" p)))
(define (r7:output-port-open? p) (if (r7:output-port? p) (port-open? p) (%wrong 'output-port-open? "not an output port" p)))

;; The values of the parameters, without calling them.
(define-macro (%dynamic-value key default) `(let ((%b (%dynamic-binding ,key))) (if %b (%cdr %b) ,default)))
(define-macro (%current-input) '(%dynamic-value r7:current-input-port %stdin))
(define-macro (%current-output) '(%dynamic-value r7:current-output-port %stdout))

;; The core port of p, after checking that it is what operation `who' needs.
(define (%input p textual? who)
  (if (and (r7:input-port? p) (eq? (port-textual? p) textual?) (port-open? p))
      (begin (if (eq? (port-quick p) 'after-return) (%drop-newline! p)) (port-core p))
      (if textual? (%wrong who "not an open textual input port" p) (%wrong who "not an open binary input port" p))))
(define (%output p textual? who)
  (if (and (r7:output-port? p) (eq? (port-textual? p) textual?) (port-open? p)) (port-core p)
      (if textual? (%wrong who "not an open textual output port" p) (%wrong who "not an open binary output port" p))))

;; The same if it is also quick; else #f, whatever p is.
(define-macro (%quick-input p textual?) `(%quick-core ,p (%quick-kind #t ,textual?) %type:port))
(define-macro (%quick-output p textual?) `(%quick-core ,p (%quick-kind #f ,textual?) %type:port))

;;; ---------------------------------------------------------------- Files

(define (%r7-file-error message path error) (r7:raise (%file-condition message path error)))

(define (%open-file path mode)          ; the name in UTF-8 -> file descriptor
  (let ((fd (%open path mode)))
    (if (< fd 0) (%r7-file-error (if (= mode 0) "cannot open file:" "cannot write file:") (utf8->text path) fd) fd)))

(define (%open-input-port path textual? who)
  (let ((path (%utf8 path who))) (%new-port (%make-input path (%open-file path 0) (make-string 4096 0) 0) textual?)))
(define (%open-output-port path textual? who)
  (let ((path (%utf8 path who))) (%new-port (%open-port (%open-file path 1) path) textual?)))

(define (r7:open-input-file path) (%open-input-port path #t 'open-input-file))
(define (r7:open-binary-input-file path) (%open-input-port path #f 'open-binary-input-file))
(define (r7:open-output-file path) (%open-output-port path #t 'open-output-file))
(define (r7:open-binary-output-file path) (%open-output-port path #f 'open-binary-output-file))

;; Of several threads that close it, one does. Another one that is still writing cannot reach a file that
;; gets the same number: see `close-output-port'.
(define (r7:close-port p)
  (if (not (port? p)) (%wrong 'close-port "not a port" p))
  (set-port-quick! p #f)
  (when (%record-word-cas! p %port:open? #t #f) (close-port (port-core p))))
(define %port:open? 3)
(define (r7:close-input-port p) (if (r7:input-port? p) (r7:close-port p) (%wrong 'close-input-port "not an input port" p)))
(define (r7:close-output-port p) (if (r7:output-port? p) (r7:close-port p) (%wrong 'close-output-port "not an output port" p)))

(define (r7:call-with-port p f)
  (let ((result (f p)))
    (r7:close-port p)
    result))
(define (r7:call-with-input-file path f) (r7:call-with-port (%open-input-port path #t 'call-with-input-file) f))
(define (r7:call-with-output-file path f) (r7:call-with-port (%open-output-port path #t 'call-with-output-file) f))
(define (%with-current-port parameter port thunk)
  (r7:call-with-port port (lambda (p) (%parameterize-one parameter p thunk))))
(define (r7:with-input-from-file path thunk)
  (%with-current-port r7:current-input-port (%open-input-port path #t 'with-input-from-file) thunk))
(define (r7:with-output-to-file path thunk)
  (%with-current-port r7:current-output-port (%open-output-port path #t 'with-output-to-file) thunk))

;; What cannot be read for another reason than not being there does exist.
(define (r7:file-exists? path)
  (let ((fd (%open (%utf8 path 'file-exists?) 0)))
    (if (>= fd 0) (%close fd))
    (not (memv fd '(-2 -20)))))         ; ENOENT, ENOTDIR
(define (r7:delete-file path)
  (let ((result (%change-files 0 (%utf8 path 'delete-file) "")))
    (if (< result 0) (%r7-file-error "cannot delete file:" path result))))

;;; ---------------------------------------------------------------- Strings and bytevectors

(define (r7:open-input-string t) (%new-port (open-input-string (%utf8 t 'open-input-string)) #t))
(define (%open-accumulator textual?) (%new-port (open-output-string) textual?))
(define (r7:open-output-string) (%open-accumulator #t))
(define (r7:get-output-string p) (%bytes->text (%accumulated p #t 'get-output-string)))
(define (r7:open-input-bytevector b)
  (%new-port (open-input-string (%bytes b 'open-input-bytevector)) #f))
(define (r7:open-output-bytevector) (%open-accumulator #f))
(define (r7:get-output-bytevector p) (%accumulated p #f 'get-output-bytevector))

(define (%accumulated p textual? who)
  (if (and (r7:output-port? p) (eq? (port-textual? p) textual?) (not (output-port-fd (port-core p))))
      (get-output-string (port-core p))
      (if textual? (%wrong who "not a port from open-output-string" p) (%wrong who "not a port from open-output-bytevector" p))))

;;; ---------------------------------------------------------------- Input

;; The case with a port is all that a loop over a file executes: a few tests. So what is rare is a procedure of its own.
(define r7:read-char
  (case-lambda (() (r7:read-char (%current-input)))
               ((p) (let ((in (%quick-input p #t))) (or (and in (%take-char! in)) (%read-char-slowly p))))))
(define (%read-char-slowly p) (read-char (%input p #t 'read-char)))
(define r7:peek-char
  (case-lambda (() (r7:peek-char (%current-input)))
               ((p) (let ((in (%quick-input p #t))) (or (and in (%next-char in)) (%peek-char-slowly p))))))
(define (%peek-char-slowly p) (peek-char (%input p #t 'peek-char)))
(define r7:read-u8
  (case-lambda (() (r7:read-u8 (%current-input)))
               ((p) (let ((in (%quick-input p #f))) (or (and in (%take-byte! in)) (%read-u8-slowly p))))))
(define (%read-u8-slowly p) (read-byte (%input p #f 'read-u8)))
(define r7:peek-u8
  (case-lambda (() (r7:peek-u8 (%current-input)))
               ((p) (let ((in (%quick-input p #f))) (or (and in (%next-byte in)) (%peek-u8-slowly p))))))
(define (%peek-u8-slowly p) (peek-byte (%input p #f 'peek-u8)))

(define (r7:char-ready? . l)
  (let ((p (if (pair? l) (car l) (%current-input))))
    (and (or (not (and (port? p) (eq? (port-quick p) 'after-return))) (%input-ready? (port-core p)))
         (%input-ready? (%input p #t 'char-ready?)))))
(define (r7:u8-ready? . l) (%input-ready? (%input (if (pair? l) (car l) (%current-input)) #f 'u8-ready?)))
(define (%input-ready? port)
  (or (< (input-port-pos port) (input-port-end port))
      (not (input-port-fd port))
      (%ready? (input-port-fd port))))

;; LF, CR, or CR and LF end a line. If the buffer ends with the CR, then to look whether there is an LF could wait for
;; someone who waits for us. So the port is not quick until the next operation, which drops this LF in %input.
(define r7:read-line
  (case-lambda
    (() (r7:read-line (%current-input)))
    ((p)
     (let ((port (%input p #t 'read-line)))
       (if (< (%peek port 0) 0)
           (eof-object)
           (let ((line (%take port (%line-size port 0))))
             (if (< (input-port-pos port) (input-port-end port))
                 (let ((return? (eq? (%peek port 0) 13)))
                   (%skip! port)
                   (cond ((not return?))
                         ((< (input-port-pos port) (input-port-end port)) (if (eq? (%peek port 0) 10) (%skip! port)))
                         ((input-port-fd port) (set-port-quick! p 'after-return)))))
             (%bytes->text line)))))))
(define (%line-size port k)             ; in bytes, up to its end or that of the file; the first k are no end
  (or (%bytes-in-line port k)
      (let ((k (- (input-port-end port) (input-port-pos port)))) (if (%refill! port) (%line-size port k) k))))
(define (%drop-newline! p)
  (let ((port (port-core p)))
    (set-port-quick! p (%quick-kind #t #t))
    (if (eq? (%peek port 0) 10) (%skip! port))))

(define (r7:read-string k . l)
  (let ((port (%input (if (pair? l) (car l) (%current-input)) #t 'read-string)))
    (cond ((not (and (fixnum? k) (>= k 0))) (%wrong 'read-string "not a length" k))
          ((= k 0) (make-text (make-string 0 0)))
          ((< (%peek port 0) 0) (eof-object))
          (else (%bytes->text (%read-chars port k '()))))))

;; The bytes of the next k characters, or of all that there are; before: pieces read already, the last first.
(define (%read-chars port k before)
  (if (or (= k 0) (< (%peek port 0) 0))
      (if (and (pair? before) (null? (cdr before))) (car before) (string-append* (reverse before)))
      (let* ((n (%bytes-of-chars port k)) (piece (%take-lines port (if (= n 0) (%char-size port) n))))
        (%read-chars port (- k (abs (%utf8-count piece))) (cons piece before)))))

;; As %take, for bytes that may contain newlines.
(define (%take-lines port n)
  (let* ((pos (input-port-pos port)) (piece (%take port n)))
    (let loop ((i 0))
      (let ((i (%find-byte piece 10 i n)))
        (when i
          (set-input-port-line! port (+ (input-port-line port) 1))
          (set-input-port-line-start! port (+ pos i 1))
          (loop (+ i 1)))))
    piece))

(define (r7:read-bytevector k . p)
  (let* ((b (make-string (%length k 'read-bytevector) 0)) (n (r7:read-bytevector! b (if (pair? p) (car p) (%current-input)))))
    (cond ((eof-object? n) n) ((= n k) b) (else (substring b 0 n)))))

(define (%bytes-read start i) (if (= i start) (eof-object) (- i start)))      ; at the end of the file
(define (r7:read-bytevector! b . more)
  (let ((port (%input (if (pair? more) (car more) (%current-input)) #f 'read-bytevector!)))
    (%with-range 'read-bytevector! (if (pair? more) (cdr more) '()) (string-length (%bytes b 'read-bytevector!))
      (lambda (start end)
        (let loop ((i start))
          (let ((n (min (- end i) (- (input-port-end port) (input-port-pos port)))))
            (cond ((= i end) (- i start))
                  ((> n 0)              ; what is in the buffer
                   (string-copy! b i (input-port-buffer port) (input-port-pos port) n)
                   (%advance! port n)
                   (loop (+ i n)))
                  ((and (input-port-fd port) (>= (- end i) (string-length (input-port-buffer port))))     ; as much as that, or more: not by way of the buffer
                   (%wait-to-read port)
                   (if (= (input-port-pos port) (input-port-end port))     ; still
                       (let ((n (%read (input-port-fd port) b i (- end i))))
                         (cond ((< n 0) (%file-error "cannot read file:" (input-port-name port) n)) ((= n 0) (%bytes-read start i)) (else (loop (+ i n)))))
                       (loop i)))
                  ((%refill! port) (loop i))
                  (else (%bytes-read start i)))))))))

;;; ---------------------------------------------------------------- Output

;; Put a character, or a byte if not textual?, into the buffer of a quick port; #f if that is not all there is to
;; do. As soon as there are several threads, one has to claim the port, as for all output. If nobody else has it, that
;; is one step here, and another one to give it back: nobody interrupts us in between, so we need not say that we are busy.
(define-macro (%put-quickly! out x textual?)
  `(if (%thread) (%put-alone! ,out ,x ,textual?) (%add! ,out ,x ,textual?)))
(define (%put-alone! out x textual?)
  (%hold!)
  (let* ((mutex (output-port-mutex out)) (me (%thread))
         (done? (and (%record-word-cas! mutex 1 #f me)
                     (let ((done? (%add! out x textual?)))
                       (if (not (%record-word-cas! mutex 1 me #f)) (mutex-unlock! mutex)) ; somebody waits for it
                       done?))))
    (%let-go!)
    done?))

(define r7:write-char
  (case-lambda ((c) (r7:write-char c (%current-output)))
               ((c p) (let ((out (%quick-output p #t))) (if (not (and out (%put-quickly! out c #t))) (%write-char-slowly c p))))))
(define (%write-char-slowly c p) (%code c 'write-char) (write-char c (%output p #t 'write-char)))
(define r7:newline
  (case-lambda (() (r7:newline (%current-output)))
               ((p) (let ((out (%quick-output p #t))) (if (not (and out (%put-quickly! out #\newline #t))) (%newline-slowly p))))))
(define (%newline-slowly p) (newline (%output p #t 'newline)))
(define r7:write-u8
  (case-lambda ((b) (r7:write-u8 b (%current-output)))
               ((b p) (let ((out (%quick-output p #f))) (if (not (and out (%put-quickly! out b #f))) (%write-u8-slowly b p))))))
(define (%write-u8-slowly b p) (write-byte (%byte b 'write-u8) (%output p #f 'write-u8)))


(define r7:write-string
  (case-lambda
    ((t) (r7:write-string t (%current-output)))
    ((t p)
     (let ((chars (%chars t 'write-string)) (out (%quick-output p #t)))
       (if (not (and out (string? chars) (not (%thread)) (%add-ascii! out chars)))
           (%write-part t 0 (%chars-length chars) (%output p #t 'write-string)))))
    ((t p . range)
     (let ((port (%output p #t 'write-string)))
       (%with-range 'write-string range (%chars-length (%chars t 'write-string)) (lambda (start end) (%write-part t start end port)))))))
(define (%write-part t start end port)
  (let* ((chars (text-chars t)) (ascii? (and (string? chars) (%ascii-bytes? chars start end)))
         (bytes (if ascii? chars (%text-range->utf8 t start end)))) ; before we claim the port, as this can fail
    (%claim-port port)
    (if ascii? (%put-range bytes start end port) (%put-range bytes 0 (string-length bytes) port))
    (%done port)))

;; %put-substring and %put-byte, quickly if there is room. c is an ASCII character.
(define (%put-range s start end port)
  (if (not (%add-bytes! port s start end)) (%put-substring s start end port)))
(define (%put-ascii c port)
  (if (not (%add! port c #t)) (%put-byte (char->integer c) port)))

(define (r7:write-bytevector b . l)
  (let ((port (%output (if (pair? l) (car l) (%current-output)) #f 'write-bytevector)))
    (%with-range 'write-bytevector (if (pair? l) (cdr l) '()) (string-length (%bytes b 'write-bytevector))
      (lambda (start end) (%claim-port port) (%put-substring b start end port) (%done port)))))

(define (r7:flush-output-port . l)
  (let ((p (if (pair? l) (car l) (%current-output))))
    (flush-output (%output p (or (not (port? p)) (port-textual? p)) 'flush-output-port))))
