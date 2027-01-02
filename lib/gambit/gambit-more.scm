;;; gambit-more.scm -- part of gambit.sld: what the library of Gerbil (std) asks for and Gerbil itself does not. Mostly other names.

;; ---- Numbers
(define-syntax define-flonum-operation    ; none: what it gives without arguments, or #f if that is an error, as a lambda without the clause says it
  (syntax-rules ()
    ((_ name op #f) (define name (case-lambda ((a b) (if (and (flonum? a) (flonum? b)) (op a b) (all-flonums 'name a b)))
                                              ((a . l) (apply all-flonums 'name a l) (apply op a l)))))
    ((_ name op none) (define name (case-lambda ((a b) (if (and (flonum? a) (flonum? b)) (op a b) (all-flonums 'name a b)))
                                                (() none)
                                                ((a . l) (apply all-flonums 'name a l) (apply op a l)))))))
(define-syntax define-flonum-operations
  (syntax-rules () ((_ (name op none) ...) (begin (define-flonum-operation name op none) ...))))
(define-flonum-operations (fl+ + 0.) (fl- - #f) (fl* * 1.) (fl/ / #f) (fl< < #t) (fl<= <= #t) (fl> > #t) (fl>= >= #t) (fl= = #t) (flmax max #f) (flmin min #f))
(define-syntax define-flonum-functions
  (syntax-rules () ((_ (name op) ...) (begin (define (name x) (if (flonum? x) (op x) (all-flonums 'name x))) ...))))
(define (|##flsqrt| x) (if (< x 0.) +nan.0 (sqrt x)))
(define-flonum-functions (flfloor floor) (flceiling ceiling) (flround round) (fltruncate truncate) (flabs abs) (flsqrt |##flsqrt|) (flfinite? finite?) (flinfinite? infinite?) (flnan? nan?)
  (flzero? zero?) (flpositive? positive?) (flnegative? negative?) (flexp exp) (fllog (lambda (x) (if (< x 0.) +nan.0 (if libm? (libm:log x) (log x))))))
(define-same
  (|##flfloor| floor) (|##flceiling| ceiling) (|##flround| round) (|##fltruncate| truncate)
  (|##flabs| abs) (|##flmax| max) (|##flmin| min) (|##flfinite?| finite?) (|##flinfinite?| infinite?) (|##flnan?| nan?) (|##flzero?| zero?) (|##flpositive?| positive?)
  (|##flnegative?| negative?) (|##fixnum->flonum| inexact) (exact->inexact inexact)
  (|##cpxnum-real| real-part) (|##cpxnum-imag| imag-part) (|##ratnum-numerator| numerator) (|##ratnum-denominator| denominator)
  (|##first-set-bit| first-set-bit) (|##bitwise-not| bitwise-not) (|##bitwise-xor| bitwise-xor))
;; Gambit's ## operations on flonums, unchecked as there: Tower's own flonum instructions, so that a loop keeps its flonums out of boxes
(define-syntax define-unchecked-flonum-sums
  (syntax-rules ()
    ((_ (name op zero) ...)
     (begin (define name (case-lambda ((a b) (declare (flonum) (not safe)) (op a b)) ((a b c) (declare (flonum) (not safe)) (op (op a b) c))
                                      ((a) a) (() zero) ((a b . l) (apply name (name a b) l)))) ...))))
(define-unchecked-flonum-sums (|##fl+| + 0.) (|##fl*| * 1.))
(define-syntax define-unchecked-flonum-differences
  (syntax-rules ()
    ((_ (name op alone) ...)
     (begin (define name (case-lambda ((a b) (declare (flonum) (not safe)) (op a b)) ((a) (alone a)) ((a b . l) (apply name (name a b) l)))) ...))))
(define (|##flnegate| a) (declare (flonum) (not safe)) (* -1. a))
(define (|##flinverse| a) (declare (flonum) (not safe)) (/ 1. a))
(define-unchecked-flonum-differences (|##fl-| - |##flnegate|) (|##fl/| / |##flinverse|))
(define-syntax define-unchecked-flonum-tests
  (syntax-rules ()
    ((_ (name op) ...)
     (begin (define name (case-lambda ((a b) (declare (flonum) (not safe)) (op a b)) ((a) #t) (() #t)
                                      ((a b . l) (let ((rest (apply name b l))) (and (name a b) rest))))) ...))))
(define-unchecked-flonum-tests (|##fl<| <) (|##fl<=| <=) (|##fl>=| >=) (|##fl=| =))
(define (fixnum->flonum n) (if (fixnum? n) (inexact n) (all-fixnums 'fixnum->flonum n)))
(define (|##flonum->fixnum| x) (exact (truncate x)))
(define (|##exact-int->string| n . radix) (apply r7:number->string n radix))
(define (fxlength n) (all-fixnums 'fxlength n) (integer-length n))
(define (fxabs n) (all-fixnums 'fxabs n) (let ((n (abs n))) (if (fixnum? n) n (overflow 'fxabs (- n)))))
(define (|##fxwraparithmetic-shift-left| n k) ; what is left of it in 62 bits
  (let ((x (integer:and (integer:shift n k) (- (expt 2 61) 1)))) (if (> x |##max-fixnum|) (- x (expt 2 61)) x)))
(define (integer-sqrt n) (exact-integer 'integer-sqrt n (list n) 1) (if (< n 0) (out-of-range 1 'integer-sqrt n)) (r7:call-with-values (lambda () (r7:exact-integer-sqrt n)) (lambda (root rest) root)))
(define (ceiling-quotient a b) (if (eqv? b 0) (divided-by-zero 'ceiling-quotient a b)) (- (floor-quotient (- a) b)))
(define (ceiling-remainder a b) (if (eqv? b 0) (divided-by-zero 'ceiling-remainder a b)) (- a (* b (ceiling-quotient a b))))
(define (round-quotient a b) (if (eqv? b 0) (divided-by-zero 'round-quotient a b)) (round (/ a b)))
(define (round/ a b) (let ((q (round-quotient a b))) (values q (- a (* b q)))))
(define (extract-bit-field size position n) (integer:and (integer:shift n (- position)) (- (integer:shift 1 size) 1)))
(define (clear-bit-field size position n) (- n (integer:shift (extract-bit-field size position n) position)))
(define (replace-bit-field size position new n) (integer:ior (clear-bit-field size position n) (integer:shift (extract-bit-field size 0 new) position)))
(define (test-bit-field? size position n) (not (= 0 (extract-bit-field size position n))))

;; Several values are one object here, as in Gambit; R7RS and the SRFIs return real ones.
(define (one-object f) (lambda l (r7:call-with-values (lambda () (apply f l)) values)))
(define floor/ (lambda l (r7:call-with-values (lambda () (apply r7:floor/ l)) values)))
(define truncate/ (lambda l (r7:call-with-values (lambda () (apply r7:truncate/ l)) values)))
(define exact-integer-sqrt (lambda l (r7:call-with-values (lambda () (apply r7:exact-integer-sqrt l)) values)))
(define partition (lambda l (r7:call-with-values (lambda () (apply r1:partition l)) values)))
(define partition! (lambda l (r7:call-with-values (lambda () (apply r1:partition! l)) values)))
(define split-at (lambda l (r7:call-with-values (lambda () (apply r1:split-at l)) values)))
(define split-at! (lambda l (r7:call-with-values (lambda () (apply r1:split-at! l)) values)))
(define car+cdr (lambda l (r7:call-with-values (lambda () (apply r1:car+cdr l)) values)))

;; ---- Characters and strings
(define string-contains |##string-contains|)
(define (common-length same? n m at-a at-b) (let loop ((i 0)) (if (and (< i n) (< i m) (same? (at-a i) (at-b i))) (loop (+ i 1)) i)))
(define (string-prefix-by same?)
  (lambda (a b) (common-length same? (string-length a) (string-length b) (lambda (i) (string-ref a i)) (lambda (i) (string-ref b i)))))
(define (string-suffix-by same?)
  (lambda (a b) (let ((n (string-length a)) (m (string-length b))) (common-length same? n m (lambda (i) (string-ref a (- n i 1))) (lambda (i) (string-ref b (- m i 1)))))))
(define (string-prefix-length a b) ((string-prefix-by char=?) a b))
(define (string-prefix-length-ci a b) ((string-prefix-by char-ci=?) a b))
(define (string-suffix-length a b) ((string-suffix-by char=?) a b))
(define (string-suffix-length-ci a b) ((string-suffix-by char-ci=?) a b))
(define (string-prefix-ci? a b) (= (string-prefix-length-ci a b) (string-length a)))
(define (string-suffix-ci? a b) (= (string-suffix-length-ci a b) (string-length a)))
(define (string=?-hash s) (hash-of-text s))
(define (string-ci=?-hash s) (hash-of-text (string-foldcase s)))
(define (substring-fill! s start end c) (string-fill! s c start end))
(define (subvector-fill! v start end x) (vector-fill! v x start end))
(define (vector-cas! v i new old)
  (if (not (vector? v)) (raise-type-error 'VECTOR 'vector-cas! (list v i new old) 1))
  (check-index i (vector-length v) 'vector-cas! (list v i new old))
  (|##vector-cas!| v i new old))
(define (readtable? x) (|##structure-instance-of?| x (|##type-id| (macro-type-readtable))))
(define (thread-base-priority t) (if (thread? t) 0. (raise-type-error 'THREAD 'thread-base-priority (list t) 1)))      ; all have the same here
(define (|##unbound?| x) (or (eq? x |#!unbound|) (eq? x |#!unbound2|)))
(define (|##flonum?| x) (flonum? x))
(define (continuation-graft k f . arguments) (apply |##continuation-graft| k f arguments))
(define (continuation-return k . l) (|##continuation-graft| k (lambda () (apply values l))))
(define-same (|##continuation-return| continuation-return) (|##read| read))
(define (between l separator) (if (or (null? l) (null? (cdr l))) l (cons (car l) (cons separator (between (cdr l) separator)))))
(define (string-concatenate l . separator) (apply string-append (if (pair? separator) (between l (car separator)) l)))
(define |##string-shrink!| string-shrink!)
(define (system-type-string) "x86_64-pc-linux-gnu")
(define (|##string->utf8-length| s start end)
  (let loop ((i start) (n 0)) (if (>= i end) n (loop (+ i 1) (let ((c (char->integer (string-ref s i)))) (+ n (cond ((< c 128) 1) ((< c 2048) 2) ((< c 65536) 3) (else 4))))))))
(define (|##find-interned-symbol| s) (%interned-symbol (string->utf8 s)))       ; #f if there is none, and none is made
(define (|##procedure-name| f) (procedure-name f))
(define-same (|##char-ci<?| char-ci<?) (|##caar| caar) (|##cdar| cdar) (|##cddr| cddr) (|##caddr| caddr) (|##cdddr| cdddr))

;; ---- Vectors
(define-host (set-length (x any) (n int)) any (c "((unsigned long *)(x - 2))[0] = (((unsigned long *)(x - 2))[0] & 0xFFFFUL) | (unsigned long)n << 16;" "return x;")
  (wasm "(begin (%set-length! x n) x)"))
(define (shrink! who x length n)
  (if (not (and (fixnum? n) (<= 0 n length))) (raise (make-gambit-exception 'range-exception 'arg-id 2 'procedure who 'arguments (list x n))))
  (set-length x n))
(define (u8vector-shrink! v n)            ; bytes are compared 8 at a time, so those after the end have to be 0, as in a new one
  (let ((length (bytevector-length v)))
    (if (and (fixnum? n) (<= 0 n length)) (do ((i n (+ i 1))) ((or (= i length) (= (modulo i 8) 0))) (bytevector-u8-set! v i 0)))
    (shrink! 'u8vector-shrink! v length n)))
(define (vector-shrink! v n) (shrink! 'vector-shrink! v (vector-length v) n))
(define (bytevector-fill! v x . part)
  (let ((end (if (and (pair? part) (pair? (cdr part))) (cadr part) (bytevector-length v)))) (do ((i (if (pair? part) (car part) 0) (+ i 1))) ((>= i end) (|##void|)) (bytevector-u8-set! v i x))))
(define-same (|##u8vector-shrink!| u8vector-shrink!) (|##vector-shrink!| vector-shrink!) (u8vector-copy bytevector-copy) (u8vector-copy! bytevector-copy!) (u8vector-fill! bytevector-fill!)
  (|##u8vector-copy!| bytevector-copy!) (|##u8vector-fill!| bytevector-fill!) (|##u8vector->list| u8vector->list) (|##u8vector| bytevector)
  (|##f64vector-set!| f64vector-set!) (|##make-f64vector| make-f64vector) (|##f64vector| f64vector) (|##vector-fill!| vector-fill!))
(define (subu8vector-fill! v start end x) (bytevector-fill! v x start end))
(define (u8vector-swap! v i j) (let ((x (bytevector-u8-ref v i))) (bytevector-u8-set! v i (bytevector-u8-ref v j)) (bytevector-u8-set! v j x)))
(define (u8vector-concatenate l . separator) (apply bytevector-append (if (pair? separator) (between l (car separator)) l)))
(define (|##fifo->u8vector| fifo start end) (bytevector-copy (apply bytevector-append (macro-fifo->list fifo)) start end))
(define (|##fifo->string| fifo start end) (substring (apply string-append (macro-fifo->list fifo)) start end))
(define (|##make-values| n . fill) (set-kind (make-vector n (if (pair? fill) (car fill) 0)) 8))
(define (|##values-set!| x i v) (|##vector-set!| x i v))
(define (|##table-ref| t k . default) (apply table-ref t k default))
(define (|##table-set!| t k . v) (apply table-set! t k v))

;; ---- Input and output
(define (r7-port port) (if (pair? port) (car port) (current-input-port)))
(define (read-subu8vector v start end . port)         ; -> how many
  (let ((n (if (= start end) 0 (read-bytevector! v (r7-port port) start end)))) (if (eof-object? n) 0 n)))
(define |##read-subu8vector| read-subu8vector)
(define (write-subu8vector v start end . port) (write-bytevector v (if (pair? port) (car port) (current-output-port)) start end) (- end start))
(define |##write-subu8vector| write-subu8vector)
(define (read-substring s start end . port)         ; [port [need]]: does not wait for more than it needs
  (let* ((need (if (and (pair? port) (pair? (cdr port))) (cadr port) (- end start))) (port (r7-port port)))
    (define (waits? i) (and (>= (- i start) need) (source? port) (source-more port) (>= (source-at port) (source-end port)) (>= (source-char-at port) (source-char-end port))))
    (let loop ((i start)) (if (and (< i end) (not (waits? i))) (let ((c (read-char port))) (if (eof-object? c) (- i start) (begin (string-set! s i c) (loop (+ i 1))))) (- i start)))))
(define (with-output-to-string . l)       ; [what it begins with] thunk
  (let ((port (open-output-string)))
    (if (and (pair? (cdr l)) (string? (car l))) (write-string (car l) port))
    (with-output-to-port port (if (pair? (cdr l)) (cadr l) (car l)))
    (get-output-string port)))
(define (call-with-input-u8vector x f) (f (open-input-u8vector x)))
(define (call-with-output-u8vector . l) (let ((port (open-output-u8vector))) ((if (pair? (cdr l)) (cadr l) (car l)) port) (get-output-u8vector port)))
(define port: (string->keyword "port"))
(define (|##print-aux| x . port)         ; as `print' writes: the elements of lists and vectors one after the other
  (let ((port (if (pair? port) (car port) (current-output-port))))
    (let each ((x x))
      (cond ((null? x) #f) ((pair? x) (each (car x)) (each (cdr x))) ((vector? x) (vector-for-each each x)) (else (display x port))))
    (|##void|)))
(define (print . l)
  (if (and (pair? l) (eq? (car l) port:)) (|##print-aux| (cddr l) (cadr l)) (|##print-aux| l)))
(define (println . l) (apply print l) (apply newline (if (and (pair? l) (eq? (car l) port:)) (list (cadr l)) '())))
(define (input-port-line port) (+ 1 (macro-character-port-rlines port)))
(define (input-port-column port) (+ 1 (- (macro-character-port-rchars port) (macro-character-port-rcurline port))))
(define (input-port-char-position port) (macro-character-port-rchars port))
(define (input-port-characters-buffered port) (if (source? port) (+ (- (source-char-end port) (source-char-at port)) (if (byte-port? port) 0 (- (source-end port) (source-at port)))) 0))
(define (read-file-u8vector path)
  (let* ((port (open-binary-input-file (path-of path))) (x (let loop ((l '())) (let ((b (read-bytevector 65536 port))) (if (eof-object? b) (apply bytevector-append (reverse l)) (loop (cons b l)))))))
    (r7:close-port port) x))
(define (write-file-u8vector path x) (let ((port (open-binary-output-file (path-of path)))) (write-bytevector x port) (r7:close-port port) (|##void|)))
(define (write-file-string path x) (write-file-u8vector path (string->utf8 x)))
(define (write-file-string-list path l) (write-file-string path (apply string-append (map (lambda (s) (string-append s "\n")) l))))

;; ---- Files and the machine
(define ignore-hidden: (string->keyword "ignore-hidden"))
(define (directory-files . path)          ; its names; or the settings (path: "x" ignore-hidden: #f)
  (let* ((settings (if (pair? path) (car path) (current-directory))) (hidden? (if (pair? settings) (memq (option ignore-hidden: settings #t) '(#f dot-and-dot-dot)) #f)) (path (path-of settings)))
    (check-file (= (file-stat path 1 0) #x4000) 'directory-files path)
    (let ((l (map utf8->string (list-directory (string->utf8 (at path)))))) (if hidden? l (remove (lambda (s) (char=? (string-ref s 0) #\.)) l)))))
(define (delete-directory path) (check-file (= 0 (remove-path path)) 'delete-directory path))
(define (|##delete-directory| path . raise?) (delete-directory path))     ; what Gerbil's delete-directory calls
(define (create-symbolic-link from to) (|##create-symbolic-link| from to))
(define (|##delete-file-or-directory| path . l) (apply delete-file-or-directory path l))
(define (shell-command command . capture?)
  (let ((capture? (and (pair? capture?) (car capture?))))
    (cond ((and (= (in-javascript?) 1) (not (js-processes))) (if capture? (error "shell-command: its output cannot be had" command)) (* 256 (|##shell-command| command)))
          (else (let* ((p (open-process (list path: "/bin/sh" arguments: (list "-c" command) (string->keyword "stdin-redirection") #f (string->keyword "stdout-redirection") capture?)))
                       (text (if capture? (read-line p #f) #f)) (status (process-status p)))
                  (close-port p)
                  (if capture? (cons status (if (string? text) text "")) status))))))
(define (host-name) (let ((s (if (file-exists? "/proc/sys/kernel/hostname") (read-file-string "/proc/sys/kernel/hostname") "localhost\n"))) (substring s 0 (- (string-length s) 1))))
(host-declare (c "#include <pwd.h>" "#include <string.h>" "#include <unistd.h>" "static char *login_name(void) { struct passwd *p = getpwuid(geteuid()); return p ? strdup(p->pw_name) : NULL; }") (wasm ""))
(define-host (login-name) (maybe (owned string)) (c "login_name()") (wasm "#f"))
(define (user-name)                       ; of the password file, as Gambit has it, and not of the environment, which in a container says nothing
  (or (login-name) (if (= (in-javascript?) 1) (getenv "USER" "user") (raise (make-gambit-exception 'os-exception 'procedure user-name 'arguments '() 'message #f 'code -2)))))
(define-same (|##host-name| host-name) (|##user-name| user-name)
  (|##file-info-device| file-info-device) (|##file-info-inode| file-info-inode) (|##file-info-number-of-links| file-info-number-of-links) (|##file-info-owner| file-info-owner)
  (|##file-info-group| file-info-group) (|##file-info-creation-time| file-info-creation-time) (|##file-info-last-access-time| file-info-last-access-time) (|##file-info-last-change-time| file-info-last-change-time) (|##file-last-access-and-modification-times-set!| file-last-access-and-modification-times-set!) (|##system-version| system-version)
  (|##serial-number->object| serial-number->object) (|##object->serial-number| object->serial-number) (|##setenv| setenv))

;; ---- The rest
(define (abort x) (raise x))
(define (current-thread-group) (thread-thread-group (current-thread)))
(define (|##current-exception-handler|) (current-exception-handler))
(define (|##check-heap-limit|) #f)
(define (|##os-path-normalize-directory| path) (if (or (not path) (= (file-stat path 1 0) #x4000)) (path-append (or (and path (path-normalize path)) first-directory) "") -1))
(define (|##cpu-count|) 1)
;; The processors: those of Tower's scheduler, each by its number. That scheduler moves threads to who is free and pins none, so `##thread-pin!'
;; does nothing: what is pinned runs, but not necessarily there.
(define (|##current-vm-processor-count|) processors)
(define (|##processor| i) i)
(define (|##thread-pin!| thread processor) (|##void|))
(define heartbeat .01)                    ; how often Gambit lets another thread run, 0 for never: Tower has its own way
(define (|##get-heartbeat-interval!| v i) (f64vector-set! v i heartbeat))
(define (|##set-heartbeat-interval!| x) (set! heartbeat (if (negative? x) 0. x)))

;; What Gambit calls at each beat, by name. The usual one is the scheduler of Tower. If a program sets another (an app may set void, so
;; that threads take turns only where one waits), that is called instead, and nobody wakes or switches while a thread is ready: as in
;; Gambit for JavaScript, whose compiled code finds the procedure by its name. Native Gambit keeps the first one.
(define (|##thread-heartbeat!|) (%gambit-beat))
(define current-heartbeat |##thread-heartbeat!|)
(define (set-heartbeat! f)
  (set! current-heartbeat f)
  (%gambit-heartbeat! (if (eq? f |##thread-heartbeat!|) #f f)))
(define (|##os-err-code->string| n) (err-code->string n))
(define (|##port-name-set!| port f) #f)
(define (|##tty-mode-set!| port . l) #f)
;; A global variable is its symbol. One can be there without a value, if somebody has made it: then ##global-var? is true, and ##global-var-ref gives #!unbound.
(define made-variables #f)                 ; made at the first use: a program that makes no global variable has none
(define class-variables #f)
(define (made-variables!) (or made-variables (begin (set! made-variables (make-hash-table eq?)) made-variables)))
(define (class-variables!) (or class-variables (begin (set! class-variables (make-hash-table eq?)) class-variables)))
(define (|##make-global-var| name) (hash-table-set! (made-variables!) name #t) name)
(define (|##global-var-set!| name value)
  (if (eq? name '|##thread-heartbeat!|) (set-heartbeat! value) (evaluate (list 'define name (list 'quote value))))
  (|##void|))
(define (|##foreign?| x) (foreign? x))
(define (|##box| x) (box x))
;; The variables of classes, which the compiler names here when a program looks them up without eval (with-class-variables in src/r7rs-compile.scm).
(define (%gambit-class-variable! name get) (hash-table-set! (class-variables!) name get))
;; With --no-eval there is nothing to look a name up in but that table: other names are not there for ##global-var?, and ##global-var-ref
;; gets the error of eval.
(cond-expand
  (no-eval (define (|##global-var?| name) (or (eq? name '|##thread-heartbeat!|) (and made-variables (hash-table-ref/default made-variables name #f)) (if (and class-variables (hash-table-ref/default class-variables name #f)) #t #f)))
           (define (|##global-var-ref| name)
             (cond ((eq? name '|##thread-heartbeat!|) current-heartbeat)
                   ((and class-variables (hash-table-ref/default class-variables name #f)) => (lambda (get) (get)))
                   (else (evaluate name)))))
  (else (define (|##global-var?| name) (or (eq? name '|##thread-heartbeat!|) (and made-variables (hash-table-ref/default made-variables name #f)) (guard (x (#t #f)) (evaluate name) #t)))
        (define (|##global-var-ref| name) (if (eq? name '|##thread-heartbeat!|) current-heartbeat (guard (x (#t |#!unbound|)) (evaluate name))))))
;; A foreign object is one of JavaScript (gambit-js.scm) or one of C: c-define-type makes a type of Tower for each type that a program defines, and says here how it is called.
(define host-types '())                   ; (predicate . tags) of each
(define (register-host-type! test? tags) (set! host-types (cons (cons test? tags) host-types)))
(define (foreign? x) (or (js-foreign? x) (host-value? x) (child? x)))
(define (foreign-released? x) (cond ((child? x) (and (child-status x) #t)) (else (host-released? x))))
(define (foreign-release! x)
  (if (not (or (child? x) (host-released? x))) (host-release! x))
  (|##void|))
(define (foreign-address x) (if (child? x) (child-pid x) (host-address x)))
;; C can give a foreign object other tags, ___FOREIGN_TAGS_FIELD: std/ffi of Gerbil does. They are kept beside it, as long as it is.
(define retagged #f)
(define (foreign-retag! x tags)
  (if (not retagged) (set! retagged (make-table weak-keys: #t)))
  (table-set! retagged x tags)
  x)
(define (foreign-tag-list x) (list x))
(define (foreign-tags x)
  (and (host-value? x)
       (or (and retagged (table-ref retagged x #f))
           (let loop ((l host-types)) (cond ((null? l) #f) (((caar l) x) (cdar l)) (else (loop (cdr l))))))))
;; Integers of 64 bits are two halves on the way, the upper one with the sign, and lists of strings are their bytes with a 0 after each.
(define (ffi-high n) (let ((h (floor-quotient n 4294967296))) (if (> h 2147483647) (- h 4294967296) h)))
(define (ffi-low n) (floor-remainder n 4294967296))
(define (ffi-whole l) (+ (* (car l) 4294967296) (cadr l)))
(define (ffi-strings l)
  (for-each (lambda (s) (if (|##string-contains| s "\x0;" 0) (raise (make-gambit-exception 'cfun-conversion-exception 'procedure 'ffi-strings 'arguments l 'code #f 'message #f)))) l)
  (apply bytevector-append (map (lambda (s) (string->utf8 (string-append s "\x0;"))) l)))
(define-same (|##foreign-release!| foreign-release!) (|##foreign-released?| foreign-released?) (|##foreign-tags| foreign-tags))
(define (|##locat-start-position| x) (vector-ref x 1))
(define (|##locat-end-position| x) (vector-ref x 2))
(define (|##path->container| path) path)
(define-record-type will (new-will testator action) will? (testator will-testator set-testator!) (action will-action))   ; Never executed by itself: it keeps its testator
(define (make-will testator action) (new-will testator action))
(define (will-execute! w) (let ((x (will-testator w))) (if x (begin (set-testator! w #f) ((will-action w) x))) (|##void|)))
(define-same (|##will?| will?) (|##will-testator| will-testator) (|##make-will| make-will) (|##will-execute!| will-execute!))

;; ---- Sets of characters: the first and last of each range, in order. These are the characters of punctuation in Unicode 16.0.0 (categories P*).
(define-record-type char-set (new-char-set ranges) char-set? (ranges char-set-ranges))
(define (char-set-contains? s c)
  (let* ((v (char-set-ranges s)) (n (char->integer c)))
    (let loop ((low 0) (high (quotient (vector-length v) 2)))
      (and (< low high)
           (let ((middle (quotient (+ low high) 2)))
             (cond ((< n (vector-ref v (* 2 middle))) (loop low middle)) ((> n (vector-ref v (+ 1 (* 2 middle)))) (loop (+ middle 1) high)) (else #t)))))))
(define char-set:punctuation
  (new-char-set '#(33 35 37 42 44 47 58 59 63 64 91 93 95 95 123 123 125 125 161 161 167 167 171 171 182 183 187 187 191 191 894 894 903 903 1370 1375 1417 1418 1470
                   1470 1472 1472 1475 1475 1478 1478 1523 1524 1545 1546 1548 1549 1563 1563 1565 1567 1642 1645 1748 1748 1792 1805 2039 2041 2096 2110 2142 2142 2404
                   2405 2416 2416 2557 2557 2678 2678 2800 2800 3191 3191 3204 3204 3572 3572 3663 3663 3674 3675 3844 3858 3860 3860 3898 3901 3973 3973 4048 4052 4057
                   4058 4170 4175 4347 4347 4960 4968 5120 5120 5742 5742 5787 5788 5867 5869 5941 5942 6100 6102 6104 6106 6144 6154 6468 6469 6686 6687 6816 6822 6824
                   6829 6990 6991 7002 7008 7037 7039 7164 7167 7227 7231 7294 7295 7360 7367 7379 7379 8208 8231 8240 8259 8261 8273 8275 8286 8317 8318 8333 8334 8968
                   8971 9001 9002 10088 10101 10181 10182 10214 10223 10627 10648 10712 10715 10748 10749 11513 11516 11518 11519 11632 11632 11776 11822 11824 11855
                   11858 11869 12289 12291 12296 12305 12308 12319 12336 12336 12349 12349 12448 12448 12539 12539 42238 42239 42509 42511 42611 42611 42622 42622 42738
                   42743 43124 43127 43214 43215 43256 43258 43260 43260 43310 43311 43359 43359 43457 43469 43486 43487 43612 43615 43742 43743 43760 43761 44011 44011
                   64830 64831 65040 65049 65072 65106 65108 65121 65123 65123 65128 65128 65130 65131 65281 65283 65285 65290 65292 65295 65306 65307 65311 65312 65339
                   65341 65343 65343 65371 65371 65373 65373 65375 65381 65792 65794 66463 66463 66512 66512 66927 66927 67671 67671 67871 67871 67903 67903 68176 68184
                   68223 68223 68336 68342 68409 68415 68505 68508 68974 68974 69293 69293 69461 69465 69510 69513 69703 69709 69819 69820 69822 69825 69952 69955 70004
                   70005 70085 70088 70093 70093 70107 70107 70109 70111 70200 70205 70313 70313 70612 70613 70615 70616 70731 70735 70746 70747 70749 70749 70854 70854
                   71105 71127 71233 71235 71264 71276 71353 71353 71484 71486 71739 71739 72004 72006 72162 72162 72255 72262 72346 72348 72350 72354 72448 72457 72673
                   72673 72769 72773 72816 72817 73463 73464 73539 73551 73727 73727 74864 74868 77809 77810 92782 92783 92917 92917 92983 92987 92996 92996 93549 93551
                   93847 93850 94178 94178 113823 113823 121479 121483 124415 124415 125278 125279)))

;; ---- Random numbers from a source of one's own: a box with the state of a linear congruential generator, not for secrets
(define-record-type random-source (new-random-source state) random-source? (state random-source-state-ref random-source-state-set!))
(define (make-random-source) (new-random-source 1))
(define default-random-source (new-random-source 88172645463325252))
(define (random-source-pseudo-randomize! source i j) (random-source-state-set! source (+ 1 (* 1000003 i) j)))
(define (random-source-randomize! source) (random-source-state-set! source (modulo (+ (* 1000003 (random-source-state-ref source)) (exact (floor (* 1e6 (current-second))))) 18446744073709551616)))
(define (random-source-make-integers source)
  (lambda (n)
    (let loop ((x 0) (range 1))
      (if (< range (* n 65536))
          (let ((state (modulo (+ (* (random-source-state-ref source) 6364136223846793005) 1442695040888963407) 18446744073709551616)))
            (random-source-state-set! source state)
            (loop (+ (* x 4294967296) (quotient state 4294967296)) (* range 4294967296)))
          (modulo x n)))))
(define (random-u8vector n) (let ((v (make-bytevector n 0))) (do ((i 0 (+ i 1))) ((= i n) v) (bytevector-u8-set! v i (random-integer 256)))))
(define (open-directory x)               ; a port that `read' gets the names from
  (bytes->source (string->utf8 (call-with-output-string (lambda (port) (for-each (lambda (name) (write name port) (newline port)) (directory-files x))))) '(directory)))
(define (input-port-timeout-set! port timeout . thunk) (|##void|))      ; whoever waits here waits until there is something
(define (output-port-timeout-set! port timeout . thunk) (|##void|))
(define (open-u8vector-pipe . settings)  ; an input port and an output port: whoever reads takes what has been written, or waits for it
  (let ((in (bytes->source (bytevector) '(bytes))) (out (open-output-u8vector)))
    (set-source-more! in
      (lambda ()
        (let loop ()
          (let* ((open? (|##vector-ref| out 3)) (b (get-output-u8vector out)))
            (cond ((> (bytevector-length b) 0)
                   (set-source-bytes! in (bytevector-append (bytevector-copy (source-bytes in) 0 (source-end in)) b))     ; all of it, so that places stay what they are
                   (set-source-end! in (bytevector-length (source-bytes in))) #t)
                  (open? (thread-sleep! .001) (loop))
                  (else #f))))))
    (values in out)))
;; ---- Raw devices: a file descriptor that std/os reads and writes by itself, and asks us only to wait for. Opening one cannot fail here, so there are
;; no settings to check; the device is the descriptor in a list, as a number would be an error.
(define (make-raw . fields) (let ((p (|##make-structure| (macro-type-raw-device-port) 21))) (for-each (lambda (i x) (|##vector-set!| p i x)) '(4 16 17 18 19 20) fields) p))
(define (raw-device-port? x) (and (|##structure?| x) (eq? (|##vector-ref| x 0) (macro-type-raw-device-port))))
(define (|##make-psettings| direction allowed defaults fail succeed) (succeed direction))
(define (|##psettings->device-flags| settings) settings)
(define (|##os-device-open-raw-from-fd| fd flags) (list fd))
(define (|##make-raw-device-port| direction device type id specific)      ; direction: 1 in, 2 out, 3 both
  (make-raw (lambda (port) id) (and (not (= direction 2)) (vector 'io-condvar (car device) #f)) (and (not (= direction 1)) (vector 'io-condvar (car device) #t)) type id specific))
(define (macro-raw-device-port-rdevice-condvar p) (|##vector-ref| p 16))
(define (macro-raw-device-port-wdevice-condvar p) (|##vector-ref| p 17))
(define (macro-raw-device-port-type p) (|##vector-ref| p 18))
(define (macro-raw-device-port-id p) (|##vector-ref| p 19))
(define (macro-raw-device-port-specific p) (|##vector-ref| p 20))
(define (|##wait-for-io!| condvar until)   ; until: a point in time, #t for ever, #f not at all. #f if that was too soon
  (if (and until (< (vector-ref condvar 1) 0)) (thread-sleep! .01))      ; a process, where the system has no file for it
  (and until
       (or (< (vector-ref condvar 1) 0)
        (let ((wait (if (vector-ref condvar 2) wait-for-output wait-for-input)) (fd (vector-ref condvar 1)) (limit (and (real? until) (s:seconds->time until))))
         (waiting condvar limit (if limit (wait fd (max 0 (- until (current-second)))) (wait fd)))))))
(host-declare (c "int poll_close(int);") (wasm ""))
(define-host (os:close-descriptor (fd int)) int (c "poll_close(fd)") (wasm "(%close fd)"))  ; and wake whoever waits for it
(define (close-raw-device! p)
  (let ((condvar (or (|##vector-ref| p 16) (|##vector-ref| p 17))))
    (if condvar (begin (|##vector-set!| p 16 #f) (|##vector-set!| p 17 #f) (close-descriptor (vector-ref condvar 1)))) (|##void|)))

;; ---- Child processes for std/os/process, whose own C code calls fork_child and gets the number of the process, or a negative one for an error; c-lambda has that
;; made an object by `process-device'. The system has a file that can be read when a process has ended, so waiting for one is like waiting for input.
(host-declare (c "#include <errno.h>" "#include <signal.h>" "#include <unistd.h>" "#include <sys/syscall.h>" "#include <sys/wait.h>"
                 "static word fork_child(void (*child)(void *), void *context) {"
                 "    sigset_t all, before; sigfillset(&all); pthread_sigmask(SIG_SETMASK, &all, &before);"
                 "    pid_t pid = fork(); int error = errno;"
                 "    if (pid == 0) child(context), _exit(127);"
                 "    pthread_sigmask(SIG_SETMASK, &before, NULL);"
                 "    return FIX(pid < 0 ? -error : pid);"
                 "}") (wasm ""))
(define-host (|##os-device-process-fork-function|) long (c "return (long)fork_child;") (wasm "#f"))
(define-host (open-child (pid int)) int
  (c "#ifdef SYS_pidfd_open" "return syscall(SYS_pidfd_open, pid, 0);" "#else" "return -1;" "#endif") (wasm "-1"))
(define-host (os:child-ended (pid int)) int (c "int status; pid_t r = waitpid(pid, &status, WNOHANG); return r == pid ? status : r < 0 && errno != EINTR ? -errno : -1000000;") (wasm "-1000000"))
(define-host (os:signal-child (pid int) (signal int)) int (c "return kill(pid, signal) && errno != ESRCH ? -errno : 0;") (wasm "0"))
(define-record-type child (new-child pid fd status) child? (pid child-pid) (fd child-fd set-child-fd!) (status child-status set-child-status!))
(define (process-device pid) (if (< pid 0) pid (new-child pid (open-child pid) #f)))
(define (|##os-device-process-pid| x) (child-pid x))
(define (|##os-device-process-signal| x signal) (if (child-status x) 0 (signal-child (child-pid x) signal)))
(define (|##os-device-process-status| x)   ; #f while it runs
  (if (not (child-status x))
      (let ((status (child-ended (child-pid x))))
        (if (not (= status -1000000)) (begin (set-child-status! x status) (if (>= (child-fd x) 0) (close-descriptor (child-fd x))) (set-child-fd! x -1)))))
  (child-status x))
(define (|##make-io-condvar-for-event| x) (vector 'io-condvar (child-fd x) #f))

;; ---- Processes as ports: what is read is a source that gets more from a pipe, what is written is collected in a port of its own, and goes into another pipe
;; with force-output. JavaScript has only programs that run to their end meanwhile, and write where we do.
(host-declare (c "#include <fcntl.h>" "#include <string.h>" "extern char **environ;"
  "struct launch { char **argv, **env; const char *directory; int fd[3], report; };"
  "static void launch(void *context) {"
  "    struct launch *l = context; int e;"
  "    for (int i = 0; i < 3; i++) if (l->fd[i] >= 0 && dup2(l->fd[i], i) < 0) goto fail;"
  "    if (l->directory[0] && chdir(l->directory)) goto fail;"
  "    for (int i = 1; i < NSIG; i++) signal(i, SIG_DFL);"
  "    sigset_t none; sigemptyset(&none); sigprocmask(SIG_SETMASK, &none, NULL);"
  "    if (l->env) environ = l->env;"
  "    execvp(l->argv[0], l->argv);"
  "fail: e = errno; (void)!write(l->report, &e, sizeof e);"
  "}"
  "static char **strings_of(const char *bytes, size_t size) {"
  "    size_t n = 0; for (size_t i = 0; i < size; i++) n += !bytes[i];"
  "    char **a = malloc((n + 1) * sizeof *a); if (!a) abort();"
  "    for (size_t i = 0; i < n; i++) a[i] = (char *)bytes, bytes += strlen(bytes) + 1;"
  "    a[n] = NULL; return a;"
  "}"
  "static int high(int fd) { int r = fcntl(fd, F_DUPFD_CLOEXEC, 3); int e = errno; close(fd); errno = e; return r; }"
  "static int make_pipe(int p[2]) { return pipe(p) || (p[0] = high(p[0])) < 0 || (p[1] = high(p[1])) < 0 ? -1 : 0; }") (wasm ""))
;; redirect: 1 its input, 2 its output, 4 what it says about errors. pid is negative for an error
(define-host (os:launch-process (arguments bytes) (environment bytes) (own int) (directory string) (redirect int)) (list (pid int) (to int) (from int))
  (c "int in[2] = { -1, -1 }, out[2] = { -1, -1 }, report[2] = { -1, -1 }, error = 0; word r = FIX(-1);"
     "struct launch l = { strings_of((const char *)arguments, arguments_length), own ? strings_of((const char *)environment, environment_length) : NULL, directory, { -1, -1, -1 }, -1 };"
     "if (make_pipe(report) || ((redirect & 1) && make_pipe(in)) || ((redirect & 6) && make_pipe(out))) error = errno;"
     "else {"
     "    l.fd[0] = in[0]; l.fd[1] = redirect & 2 ? out[1] : -1; l.fd[2] = redirect & 4 ? out[1] : -1; l.report = report[1];"
     "    r = fork_child(launch, &l); if (UNFIX(r) < 0) error = -UNFIX(r);"
     "}"
     "if (report[1] >= 0) close(report[1]);"
     "if (in[0] >= 0) close(in[0]);"
     "if (out[1] >= 0) close(out[1]);"
     "int e; if (!error && read(report[0], &e, sizeof e) == sizeof e) { error = e; waitpid(UNFIX(r), NULL, 0); }"
     "if (report[0] >= 0) close(report[0]);"
     "if (error) { if (in[1] >= 0) close(in[1]); if (out[0] >= 0) close(out[0]); in[1] = out[0] = -1; }"
     "if (in[1] >= 0) fcntl(in[1], F_SETFL, O_NONBLOCK);"
     "free(l.argv); free(l.env);"
     "*pid = error ? -error : (int)UNFIX(r); *to = in[1]; *from = out[0];") (wasm "(list -1 -1 -1)"))
(define-host (os:read-descriptor (fd int) (b bytes) (size int)) int (c "ssize_t n = read(fd, (void *)b, size); return n < 0 ? -errno : n;") (wasm "-1"))
(define-host (os:write-descriptor (fd int) (b bytes) (start int) (size int)) int
  (c "ssize_t n = write(fd, (const char *)b + start, size); return n >= 0 ? n : errno == EAGAIN || errno == EINTR ? 0 : -errno;") (wasm "-1"))
(define (open-process x) (start-process x 3 'open-process))
(define (open-input-process x) (let ((p (start-process x 1 'open-input-process))) (close-output-port p) p))
(define (open-output-process x) (let ((p (start-process x 2 'open-output-process))) (close-input-port p) p))
(define (with-process open)
  (lambda (x f) (let* ((p (open x)) (result (f p))) (close-port p) (process-status p) result)))
(define (call-with-input-process x f) ((with-process open-input-process) x f))     ; no call at load: that makes what it mentions not inlinable
(define (call-with-output-process x f) ((with-process open-output-process) x f))
(define (start-process x direction who)
  (let* ((l (if (string? x) (list path: x) x)) (path (option path: l "")) (arguments (option arguments: l '())))
    (define (redirected? name default bit) (if (option (string->keyword name) l default) bit 0))
    (if (and (= (in-javascript?) 1) (not (js-processes)))
        (new-process (if (equal? path "true") 0 (* 256 (apply run-program (map string->utf8 (cons path arguments))))))
        (let ((environment (setting "environment" l)) (directory (setting "directory" l)))
          (if (setting "pseudo-terminal" l) (error "a process with a terminal of its own is not supported; there is std/os/process" path))
          (force-output)
          (let* ((r (launch-process (ffi-strings (cons path arguments)) (if environment (ffi-strings environment) (bytevector)) (if environment 1 0) (if directory (path-expand directory) "")
                                    (+ (redirected? "stdin-redirection" #t 1) (redirected? "stdout-redirection" #t 2) (redirected? "stderr-redirection" #f 4))))
                 (pid (car r)))
            (if (< pid 0) (raise (if (= pid -2) (make-gambit-exception 'no-such-file-or-directory-exception 'procedure who 'arguments (list x))
                                     (make-gambit-exception 'os-exception 'procedure who 'arguments (list x) 'message #f 'code pid))))
            (let ((p (bytes->source (bytevector) (cons 'process (cons path arguments)))))
              (set-source-child! p (process-device pid)) (set-source-out! p (open-output-u8vector)) (set-source-to! p (cadr r)) (set-source-from! p (caddr r))
              (set-source-more! p (lambda () (more-of-process p)))
              p))))))
(define (crlf? p) (let ((n (source-name p))) (and (pair? n) (pair? (cdr n)) (eq? (cadr n) 'cr-lf))))       ; a TCP port with eol-encoding: 'cr-lf
(define (without-returns b n)             ; the first n of the bytes, without carriage returns
  (let loop ((l '()) (i 0)) (if (= i n) (apply bytevector (reverse l)) (loop (if (= (bytevector-u8-ref b i) 13) l (cons (bytevector-u8-ref b i) l)) (+ i 1)))))
(define (with-returns b)
  (let loop ((l '()) (i (- (bytevector-length b) 1)))
    (if (< i 0) (apply bytevector l) (let ((x (bytevector-u8-ref b i))) (loop (if (= x 10) (cons 13 (cons 10 l)) (cons x l)) (- i 1))))))
(define (more-of-process p)
  (let ((fd (source-from p)))
    (and (>= fd 0)
         (let ((b (make-bytevector 65536 0)))
           (wait-for-input fd)
           (let ((n (if (= (source-from p) fd) (read-descriptor fd b 65536) 0)))
             (cond ((> n 0) (let ((new (if (crlf? p) (without-returns b n) (bytevector-copy b 0 n))))
                              (set-source-bytes! p (bytevector-append (bytevector-copy (source-bytes p) 0 (source-end p)) new))
                              (set-source-end! p (+ (source-end p) (bytevector-length new))) #t))
                   (else #f)))))))
(define (send-to-process p)
  (let* ((b (get-output-u8vector (source-out p))) (b (if (crlf? p) (with-returns b) b)) (end (bytevector-length b)))
    (if (and (procedure? (source-to p)) (> end 0)) ((source-to p) b))       ; a pipe in the program, see open-string-pipe
    (let loop ((start 0))
      (let ((fd (source-to p)))
        (if (and (< start end) (number? fd) (>= fd 0))
            (let ((n (begin (wait-for-output fd) (write-descriptor fd b start (- end start)))))
              (if (< n 0) (raise (make-gambit-exception 'os-exception 'procedure 'force-output 'arguments (list p) 'message #f 'code n))) (loop (+ start n))))))
    (|##void|)))
(define (close-to-process! p)
  (let ((fd (source-to p)))
    (if (procedure? fd) (begin (send-to-process p) (fd #f)))
    (if (and (number? fd) (>= fd 0)) (begin (guard (x (#t #f)) (send-to-process p)) (set-source-to! p -1) (close-descriptor fd))) (|##void|)))
(define (close-from-process! p) (let ((fd (source-from p))) (if (>= fd 0) (begin (set-source-from! p -1) (close-descriptor fd))) (|##void|)))
(define (close-process! p) (close-to-process! p) (close-from-process! p))
(define (|##port-device| p)            ; only a process has a device here
  (if (and (source? p) (source-child p)) (source-child p) (error "##port-device: not the port of a child process" p)))
(define (process-pid p) (if (process? p) 0 (child-pid (source-child p))))
(define (process-status p . l)             ; [timeout [what to return then]]; as wait() of Unix has it
  (if (process? p) (process-status-of p)
      (let* ((x (source-child p)) (given (given l #f)) (until (if given (if (time? given) (time-seconds given) (+ (current-second) given)) #t)))
        (let loop ()
          (or (|##os-device-process-status| x)
              (if (and (real? until) (>= (current-second) until))
                  (if (pair? (cdr l)) (cadr l) (raise (make-gambit-exception 'unterminated-process-exception 'procedure 'process-status 'arguments (cons p l))))
                  (begin (|##wait-for-io!| (|##make-io-condvar-for-event| x) until) (loop))))))))
(define (|##open-predefined| direction name fd . settings)      ; a port for a descriptor that stays open when the port is closed
  (let ((p (bytes->source (bytevector) name)) (own (copy-descriptor fd)))
    (if (odd? direction) (begin (set-source-from! p own) (set-source-more! p (lambda () (more-of-process p)))) (set-source-from! p -1))
    (if (> direction 1) (begin (set-source-out! p (open-output-u8vector)) (set-source-to! p (if (odd? direction) (copy-descriptor fd) own))) (set-source-to! p -1))
    (set-source-child! p (new-child 0 -1 0)) p))
(define (|##open-procedure-port| name read write)   ; not Gambit's. read: () => the next bytes, empty at the end; write: (bytes); either may be #f
  (let ((p (bytes->source (bytevector) name)))
    (if read
        (set-source-more! p (lambda ()
                              (let* ((new (read)) (n (bytevector-length new)))
                                (and (> n 0)
                                     (begin (set-source-bytes! p (bytevector-append (bytevector-copy (source-bytes p) 0 (source-end p)) new))
                                            (set-source-end! p (+ (source-end p) n)) #t))))))
    (if write (set-source-out! p (open-output-u8vector)))
    (set-source-to! p (if write (lambda (bytes) (if bytes (write bytes))) -1))   ; #f when it is closed
    (set-source-from! p -1)
    (set-source-child! p (new-child 0 -1 0))       ; so that close-port sends what is left
    p))
(define-host (copy-descriptor (fd int)) int (c "fcntl(fd, F_DUPFD_CLOEXEC, 3)") (wasm "-1"))
;; Users
(host-declare (c "#include <pwd.h>" "#include <stdio.h>"
  "static char *user(const char *name) {"
  "    struct passwd *p = getpwnam(name); char *text = NULL;"
  "    if (p && asprintf(&text, \"%u:%u:%s:%s\", (unsigned)p->pw_uid, (unsigned)p->pw_gid, p->pw_dir, p->pw_shell) < 0) text = NULL;"
  "    return text;"
  "}") (wasm ""))
(define-host (user-text (name string)) (maybe (owned string)) (c "user(name)") (wasm "#f"))
(define-record-type user-info (new-user-info name uid gid home shell) user-info? (name user-info-name) (uid user-info-uid) (gid user-info-gid) (home user-info-home) (shell user-info-shell))
(define (user-info name)
  (let ((text (user-text name)))
    (if (not text) (raise (make-gambit-exception 'os-exception 'procedure 'user-info 'arguments (list name) 'message #f 'code -2)))
    (let* ((port (open-input-string text)) (uid (read-line port #\:)) (gid (read-line port #\:)) (home (read-line port #\:)) (shell (read-line port #f)))
      (new-user-info name (string->number uid) (string->number gid) home (if (string? shell) shell "")))))
(define (|##gc|)                         ; Tower collects when space runs out, so use it up
  (let ((n (%gc-count))) (let loop ((last #f)) (if (= n (%gc-count)) (loop (make-bytevector 65536 0)) (|##void|)))))
