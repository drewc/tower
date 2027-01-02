;;; gambit-eval.scm -- part of gambit.sld: eval and load, code with places ("source"), files, and small procedures that the compiler of Gerbil uses.
;;; `eval' is Tower's. The forms that only Gambit has come from (gambit-syntax), which the program has to contain.

;; ---- Source: a datum with its place. Gambit's expander can be replaced: the hook gets a source, and returns what is to be compiled.
(define-record-type source (|##make-source| code locat) |##source?| (code |##source-code|) (locat |##source-locat|))
(define (|##sourcify| x place) (if (|##source?| x) x (|##make-source| x (and (|##source?| place) (|##source-locat| place)))))
(define (|##desourcify| x)
  (cond ((|##source?| x) (|##desourcify| (|##source-code| x)))
        ((pair? x) (let ((a (|##desourcify| (car x))) (d (|##desourcify| (cdr x)))) (if (and (eq? a (car x)) (eq? d (cdr x))) x (cons a d))))
        ((and (vector? x) (let any-source? ((i 0)) (and (< i (vector-length x)) (or (not (eq? (|##desourcify| (vector-ref x i)) (vector-ref x i))) (any-source? (+ i 1))))))
         (vector-map |##desourcify| x))
        (else x)))
;; What `eval' gets: without places, but (this-source-file) is a macro of Gambit that asks for its own. Each node looks at no more than its own head:
;; to take the places off a whole tree at every node of it took a sixth of the start of Gerbil's compiler.
(define (|##source-strip| x) (if (|##source?| x) (|##source-code| x) x))
(define (|##deconstruct-call| source size f)      ; f gets the arguments of a form of `size' elements, or of at least -size
  (let* ((code (|##source-strip| source)) (n (and (list? code) (length code))))
    (if (or (not n) (if (> size 0) (not (= n size)) (< n (- size)))) (|##raise-expression-parsing-exception| 'ill-formed-special-form source) (apply f (cdr code)))))
(define (code-of x)
  (define (file-of-call x)
    (and (|##source?| x) (let ((code (|##source-code| x))) (and (pair? code) (eq? (|##source-strip| (car code)) 'this-source-file) (null? (|##source-strip| (cdr code)))))
         (let ((locat (or (|##source-locat| x) (let ((f (car (|##source-code| x)))) (and (|##source?| f) (|##source-locat| f)))))) (and locat (|##container->path| (|##locat-container| locat))))))
  (cond ((file-of-call x))
        ((|##source?| x) (code-of (|##source-code| x)))
        ((pair? x) (let ((head (|##source-strip| (car x))))
                     (cond ((eq? head 'six.infix) (six-expand-all (|##desourcify| x)))
                           ((eq? head 'quote) (|##desourcify| x))
                           (else (cons (code-of (car x)) (code-of (cdr x)))))))
        (else (|##desourcify| x))))
(define expand-source #f)
(define (|##expand-source-set!| f) (set! expand-source f))
(define macro-descr #f)
(define (|##macro-descr-set!| f) (set! macro-descr f))
(define (|##make-macro-descr| syntax? size expander source) (vector syntax? size expander source))
(define |##interaction-cte| #f)
(define (|##shape| source x size) #t)
(define (|##form-size| parameters)
  (let loop ((l (|##desourcify| parameters)) (n 1)) (cond ((pair? l) (loop (cdr l) (+ n 1))) ((null? l) n) (else (- n)))))

(define top-level #f)
(define (evaluate x)
  (if (not top-level)
      (let ((e (interaction-environment))) (r7:eval '(import (gambit-syntax)) e) (set! top-level e)))        ; not before it is ready: threads
  (r7:eval (code-of x) top-level))
(define (|##eval| x . environment)
  (evaluate (if expand-source (expand-source (|##sourcify| x #f)) x)))
(define (|##eval-top| x environment) (|##eval| x))
(define (eval x . environment) (|##eval| x))
;; A module may use a procedure before its definition: `implement' refers to methods that come later. Gambit compiles a module as a whole, (declare (block)),
;; where its procedures and constants are there from the beginning. So if a form that is evaluated at once mentions a later one, that is defined first.
(define (load-with eval-form path)
  (let* ((port (open-input-file path))
         (forms (let loop ((l '())) (let ((x (read port))) (if (eof-object? x) (begin (close-port port) (reverse l)) (loop (add-parts x l))))))
         (later (make-hash-table eq?)))   ; from the names of procedures to their definitions
    (define (procedure-of x) (and (pair? x) (eq? (car x) 'define) (= (length x) 3) (symbol? (cadr x)) (pair? (caddr x)) (memq (car (caddr x)) '(lambda case-lambda quote)) (cadr x)))
    (define (mention x)
      (cond ((pair? x) (if (not (memq (car x) '(lambda case-lambda quote))) (let loop ((x x)) (if (pair? x) (begin (mention (car x)) (loop (cdr x)))))))
            ((and (symbol? x) (hash-table-ref/default later x #f)) => (lambda (definition) (hash-table-delete! later x) (eval-form definition)))))
    (for-each (lambda (x) (let ((name (procedure-of x))) (if name (hash-table-set! later name x)))) forms)
    (for-each (lambda (x)
                (let ((name (procedure-of x)))
                  (cond ((not name) (mention x) (eval-form x))
                        ((hash-table-ref/default later name #f) (hash-table-delete! later name) (eval-form x)))))
              forms)
    (path-expand path)))
(define (add-parts x l)                   ; the parts of `begin' one by one, before those in l
  (if (and (pair? x) (eq? (car x) 'begin) (list? x)) (fold add-parts l (cdr x)) (cons x l)))
;; An "object file", x.o1, x.o2 and so on, is the Scheme that Gerbil's compiler made: see gsc.sh. No hook of the expander is for it.
(define (object-file? path) (let ((e (path-extension path))) (and (prefix? ".o" e) (string->number (substring e 2 (string-length e))) #t)))
;; A shared object that tower --loadable-module made (docs/MODULES.md), known by its first bytes, is linked into the program: never read as Scheme.
(define (shared-object? path)             ; ELF; Mach-O later
  (and (|##file-exists?| path)
       (let* ((port (open-binary-input-file path)) (start (read-bytevector 4 port)))
         (close-port port)
         (equal? start #u8(127 69 76 70)))))
(define (load-shared path)
  (let ((path (path-expand path)))
    (%load-native (string->utf8 path))
    path))
;; With --no-eval no form of a file can be evaluated, so loading one only raises the error that says that: nothing that reads and sorts forms is needed.
(cond-expand
  (no-eval (define (load path . settings) (if (shared-object? path) (load-shared path) (r7:load path)))
           (define (|##load| path . settings) (load path)))
  (else (define (load path . settings) (if (shared-object? path) (load-shared path) (load-with (if (object-file? path) evaluate |##eval|) path)))
        (define (|##load| path . settings) (if (shared-object? path) (load-shared path) (load-with evaluate path)))))

;; ---- Files. A path may be a list of settings, as (path: "x" permissions: 420).
(define path: (string->keyword "path"))
(define append: (string->keyword "append"))
(define (path-of x) (if (pair? x) (option path: x #f) x))
(host-declare (c "#include <sys/stat.h>" "#include <unistd.h>" "#include <stdio.h>" "#include <stdlib.h>" "#include <errno.h>"
  "static long file_stat(const char *path, int follow, int what) {"
  "    struct stat s;"
  "    if ((follow ? stat(path, &s) : lstat(path, &s)) != 0) return -errno;"
  "    switch (what) { case 0: return s.st_mode & S_IFMT; case 1: return s.st_mode & 07777; case 2: return s.st_size;"
  "                    case 3: return s.st_mtim.tv_sec; case 4: return s.st_mtim.tv_nsec;"
  "                    case 5: return s.st_dev; case 6: return s.st_ino; case 7: return s.st_nlink; case 8: return s.st_uid; case 9: return s.st_gid;"
  "                    case 10: return s.st_atim.tv_sec; default: return s.st_ctim.tv_sec; }"
  "}") (wasm ""))
(define-host (os:file-stat (path string) (follow int) (what int)) long (c "file_stat")
  (wasm "(%file-status path what follow)"))
(host-declare (c "#include <fcntl.h>") (wasm ""))
(define-host (os:set-file-times (path string) (asec long) (ansec int) (msec long) (mnsec int)) int
  (c "struct timespec t[2] = {{asec, ansec}, {msec, mnsec}}; return utimensat(AT_FDCWD, path, t, 0) < 0 ? -errno : 0;")
  (wasm "(if (and (fixnum? asec) (fixnum? ansec) (fixnum? msec) (fixnum? mnsec)) (%set-file-times path (+ (* asec 1000000) (quotient ansec 1000)) (+ (* msec 1000000) (quotient mnsec 1000))) -22)"))
(define-host (os:make-directory (path string) (mode int)) int (c "mkdir(path, mode) ? -errno : 0") (wasm "(%change-files 2 path \"\")"))
(define-host (os:make-file (path string) (mode int) (new int)) int       ; 0, or a negative number for the error
  (c "int fd = open(path, O_WRONLY | O_CREAT | O_CLOEXEC | (new ? O_EXCL : 0), mode); if (fd < 0) return -errno; close(fd); return 0;")
  (wasm "(if (and (= new 1) (>= (%file-status path 0 1) 0)) -17 0)"))
(define-host (os:rename-path (from string) (to string)) int (c "rename(from, to)") (wasm "(%change-files 3 from to)"))
(define-host (os:link-path (from string) (to string)) int (c "symlink(from, to)") (wasm "(%change-files 4 from to)"))
(define-host (os:remove-path (path string)) int (c "remove(path)") (wasm "(let ((n (%change-files 0 path \"\"))) (if (= n 0) 0 (%change-files 1 path \"\")))"))
(define-host (os:real-path (path string)) (maybe (owned string)) (c "realpath(path, NULL)") (wasm "(let ((r (%real-path path))) (if (fixnum? r) #f r))"))
(define-host (os:getpid) int (c "getpid()") (wasm "1"))
(define-host (os:getppid) int (c "getppid()") (wasm "0"))
;; The engine's own, where it has them: node, deno, bun. A page is one process, and has 1, with no parent.
(define (|##os-getpid|) (if (= (in-javascript?) 1) (js-pid) (os:getpid)))
(define (|##os-getppid|) (if (= (in-javascript?) 1) (js-ppid) (os:getppid)))
;; Gambit takes a relative path from `current-directory', a parameter; the system from the directory where the program began.
(define (at path) (if (or (= 0 (string-length path)) (slash? (string-ref path 0)) (eq? (current-directory) first-directory)) path (path-append (current-directory) path)))
(define (file-stat path follow what) (os:file-stat (at path) follow what))
(define (make-directory path mode) (if (= (in-javascript?) 1) (js-make-directory (at path) mode) (os:make-directory (at path) mode)))
(define (make-file path mode new) (if (= (in-javascript?) 1) (js-make-file (at path) mode new) (os:make-file (at path) mode new)))
(define (rename-path from to) (os:rename-path (at from) (at to)))
(define (link-path from to) (os:link-path from (at to)))
(define (remove-path path) (os:remove-path (at path)))
(define (real-path path) (os:real-path (at path)))
(define (file-exists? path . chase?) (r7:file-exists? (at path)))
(define (open-binary-input-file path) (r7:open-binary-input-file (at path)))
(define (open-binary-output-file path) (r7:open-binary-output-file (at path)))
(define (no-such-file procedure . arguments)
  (raise (make-gambit-exception 'no-such-file-or-directory-exception 'procedure procedure 'arguments arguments)))
;; One path for each file: links are followed in its directory, which must be there, but not if the file itself is one; a directory has a slash at the end. Gerbil tells modules apart by it.
(define (path-normalize path . options)
  ;; As Gambit's: a directory is realpath and has a slash at the end; a path that does not exist raises (path-maybe-normalize falls back to path-simplify).
  (define (real path)
    (let ((r (real-path path))) (and r (= (file-stat r 1 0) #x4000) (path-append r ""))))
  (define (absolute path)
    (or (real path)
        (let ((name (path-strip-directory path)) (directory (real (path-directory path))))
          (check-file (and directory (not (member name '("" "." "..")))) 'path-normalize path)
          (string-append directory name))))
  (let* ((relative? (and (pair? options) (car options))) (origin (if (and (pair? options) (pair? (cdr options)) (cadr options)) (path-expand (cadr options)) (current-directory)))
         (path (absolute (path-expand path origin))))
    (if relative? (let ((o (absolute (path-append origin "")))) (if (prefix? o path) (substring path (string-length o) (string-length path)) path)) path)))
(define-host (system-directory) (maybe (owned string)) (c "getcwd(NULL, 0)") (wasm "#f"))
(define (directory-now) (path-append (or (system-directory) (environment-value "PWD") "/") ""))
(define first-directory (directory-now))
(define (directory-parameter) (make-parameter first-directory (lambda (path) (if (eq? path first-directory) path (path-normalize path)))))
(define current-directory (directory-parameter))
;; A program that goes on in another process (%gambit-checkpoint) is not where it was, and has the environment of that process
(define (%gambit-restored!)
  (set! first-directory (directory-now))
  (set! current-directory (directory-parameter))
  (set! changed-environment '())
  (set! start-jiffy #f))
(define (check-file ok? procedure . arguments) (if (not ok?) (apply no-such-file procedure arguments)))
(define-record-type <file-info> (new-file-info type mode size time more) file-info? (type file-info-type) (mode file-info-mode) (size file-info-size) (time file-info-last-modification-time) (more file-info-more))
(define (file-info path . chase?)
  (let* ((follow (if (or (null? chase?) (car chase?)) 1 0)) (get (lambda (what) (file-stat path follow what))) (kind (get 0)))
    (check-system kind 'file-info path)
    (let* ((more (or (js-file-details (at path) follow) (map get '(1 0 5 6 7 8 9 10 11)))) (kind (cadr more)))
      (new-file-info (case kind ((#x8000) 'regular) ((#x4000) 'directory) ((#xa000) 'symbolic-link) ((#x2000) 'character-special) ((#x6000) 'block-special) ((#x1000) 'fifo) (else 'socket))
                     (car more) (get 2) (new-time (+ (get 3) (/ (get 4) 1e9))) (cddr more)))))
(define (file-info-device i) (list-ref (file-info-more i) 0))
(define (file-info-inode i) (list-ref (file-info-more i) 1))
(define (file-info-number-of-links i) (list-ref (file-info-more i) 2))
(define (file-info-owner i) (list-ref (file-info-more i) 3))
(define (file-info-group i) (list-ref (file-info-more i) 4))
(define (file-info-last-access-time i) (new-time (inexact (list-ref (file-info-more i) 5))))
(define (file-info-last-change-time i) (new-time (inexact (list-ref (file-info-more i) 6))))
(define (file-info-creation-time i) (file-info-last-change-time i))
(define (file-info-attributes i) 0)
(define-same (|##file-info| file-info) (|##file-info-type| file-info-type) (|##file-info-mode| file-info-mode) (|##file-info-size| file-info-size)
  (|##file-info-last-modification-time| file-info-last-modification-time))
(define (file-type path) (check-system (file-stat path 1 0) 'file-type path) (file-info-type (file-info path)))
(define (file-size path) (check-system (file-stat path 1 0) 'file-size path) (file-info-size (file-info path)))
(define (check-system code procedure . arguments)      ; a negative code is an error of the system
  (if (< code 0)
      (raise (case code
               ((-1 -2) (make-gambit-exception 'no-such-file-or-directory-exception 'procedure procedure 'arguments arguments))
               ((-17) (make-gambit-exception 'file-exists-exception 'procedure procedure 'arguments arguments))
               ((-13) (make-gambit-exception 'permission-denied-exception 'procedure procedure 'arguments arguments))
               (else (make-gambit-exception 'os-exception 'procedure procedure 'arguments arguments 'message #f 'code code))))))
(define permissions: (string->keyword "permissions"))
(define create: (string->keyword "create"))
(define (create-directory x) (check-system (make-directory (path-of x) (if (pair? x) (option permissions: x #o777) #o777)) create-directory x))
(define (rename-file from to . replace?) (check-file (= 0 (rename-path from to)) 'rename-file from to))
(define (|##rename-file| from to . replace?) (rename-file from to))
(define (|##create-symbolic-link| from to) (check-file (= 0 (link-path from to)) 'create-symbolic-link from to))
(define (delete-file path) (check-file (= 0 (remove-path path)) 'delete-file path))
(define (|##delete-file| path) (delete-file path))
(define (delete-file-or-directory path . recursively?)
  (if (and (pair? recursively?) (car recursively?) (= (file-stat path 0 0) #x4000))
      (for-each (lambda (name) (delete-file-or-directory (path-append path name) #t)) (map utf8->string (list-directory (string->utf8 (at path))))))
  (delete-file path))
(define (copy-file from to)
  (check-file (file-exists? from) 'copy-file from to)
  (let ((in (open-binary-input-file from)) (out (open-binary-output-file to)))
    (let loop () (let ((b (read-bytevector 65536 in))) (if (not (eof-object? b)) (begin (write-bytevector b out) (loop)))))
    (close-input-port in)
    (close-output-port out)))
(define (|##copy-file| from to) (copy-file from to))
(define (open-output-file x)             ; append: write again what is there
  (let* ((path (path-of x)) (old (if (and (pair? x) (option append: x #f) (file-exists? path)) (read-file-u8vector path) #f))
         (create (if (pair? x) (option create: x 'maybe) 'maybe))
         (port (begin (if (not create) (check-file (file-exists? path) open-output-file x) (check-system (make-file path (if (pair? x) (option permissions: x #o666) #o666) (if (eq? create #t) 1 0)) open-output-file x))
                      (r7:open-output-file (at path)))))
    (if old (write-bytevector old port))
    port))
(define (call-with-output-file x f)
  (let* ((port (open-output-file x)) (result (f port))) (close-output-port port) result))
(define (|##call-with-output-file| x f) (call-with-output-file x f))
(define arguments: (string->keyword "arguments"))
(define-record-type process (new-process status) process? (status process-status-of))    ; of WebAssembly, see gambit-more.scm: it has ended when `open-process' returns
(define (|##shell-command| command) (run-program (string->utf8 "sh") (string->utf8 "-c") (string->utf8 command)))

;; ---- Lists, strings, numbers
(define (remq x l) (filter (lambda (y) (not (eq? x y))) l))
(define (take l n) (if (= n 0) '() (cons (car l) (take (cdr l) (- n 1)))))
(define (drop-right l n) (take l (- (length l) n)))
(define (|##last| l) (last l))
(define (|##list->values| l) (apply values l))
(define (string-prefix? p s) (prefix? p s))
(define (string-suffix? p s) (let ((n (string-length s)) (m (string-length p))) (and (<= m n) (string=? p (substring s (- n m) n)))))
(define (|##string-prefix?| p s) (string-prefix? p s))
(define (|##string-suffix?| p s) (string-suffix? p s))
(define (|##string-contains| s part . start)     ; where, or #f
  (let ((n (string-length s)) (m (string-length part)))
    (let loop ((i (if (pair? start) (car start) 0))) (cond ((> (+ i m) n) #f) ((string=? part (substring s i (+ i m))) i) (else (loop (+ i 1)))))))
(define (|##string-set!| s i c) (string-set! s i c))
(define (|##char=?| a b) (char=? a b))
(define (|##gensym| . prefix) (apply gensym prefix))
(define (|##fxmax| a . l) (apply max a l))
(define (|##least-fixnum|) |##min-fixnum|)
(define (|##cpxnum?| x) (and (number? x) (not (real? x))))
(define (|##ratnum?| x) (and (rational? x) (exact? x) (not (integer? x))))
;; Gerbil asks before every store: what it stores into is told apart where it asks, the rest by a call
(define (immutable? x) (or (symbol? x) (keyword? x) (number? x) (|##special?| x)))
(define (|##mutable?| x) (if (vector? x) #t (if (f64vector? x) #t (if (bytevector? x) #t (not (immutable? x))))))
(define (inexact->exact x) (exact x))
(define (bitwise-and . l) (apply integer:and l))
(define (bitwise-ior . l) (apply integer:ior l))
(define (arithmetic-shift n k) (integer:shift n k))

;; Only loaded files ask for these.
(define (|##box?| x) (box? x))
(define (|##unbox| x) (unbox x))
(define (with-input-from-port port thunk) (|##parameterize1| current-input-port port thunk))
(define (with-output-to-port port thunk) (|##parameterize1| current-output-port port thunk))
(define (with-input-from-string s thunk) (with-input-from-port (open-input-string s) thunk))
(define (with-input-from-file path thunk)
  (let* ((port (open-input-file (path-of path))) (result (with-input-from-port port thunk))) (close-port port) result))
(define (read-file-string path) (let ((s (call-with-input-file path (lambda (port) (read-line port #f))))) (if (eof-object? s) "" s)))
(define (read-file-string-list path)      ; its lines
  (call-with-input-file path (lambda (port) (let loop ((l '())) (let ((line (read-line port))) (if (eof-object? line) (reverse l) (loop (cons line l))))))))

;; The addresses of a computer, as u8vectors.
(host-declare (c "#include <netdb.h>" "#include <netinet/in.h>" "#include <sys/socket.h>"
  "static char *look_up(const char *host) {"              ; a letter for each half byte, those of version 6 only if there are no others, as Gambit has them
  "    struct addrinfo ask = { .ai_socktype = SOCK_STREAM }, *all; size_t n = 0;"
  "    if (getaddrinfo(host, NULL, &ask, &all)) return NULL;"
  "    for (struct addrinfo *a = all; a; a = a->ai_next) n++;"
  "    char *text = malloc(n * 33 + 1), *p = text;"
  "    for (int family = 0; text && family < 2 && p == text; family++)"
  "        for (struct addrinfo *a = all; a; a = a->ai_next) {"
  "            if (a->ai_family != (family ? AF_INET6 : AF_INET)) continue;"
  "            const unsigned char *b = family ? (void *)&((struct sockaddr_in6 *)a->ai_addr)->sin6_addr : (void *)&((struct sockaddr_in *)a->ai_addr)->sin_addr;"
  "            for (int i = 0; i < (family ? 16 : 4); i++) *p++ = 'a' + (b[i] >> 4), *p++ = 'a' + (b[i] & 15);"
  "            *p++ = '.';"
  "        }"
  "    if (text) *p = 0;"
  "    freeaddrinfo(all); return text;"
  "}") (wasm ""))
(define-host (look-up (host string)) (maybe (owned string)) (c "look_up(host)") (wasm "#f"))
(define-record-type host-info (new-host-info name aliases addresses) host-info? (name host-info-name) (aliases host-info-aliases) (addresses host-info-addresses))
(define (host-info host)
  (if (not (string? host)) (raise-type-error 'string host-info (list host) 1))
  (let ((text (look-up host)))
    (if (not text) (raise (make-gambit-exception 'os-exception 'procedure host-info 'arguments (list host) 'message #f 'code -2)))
    (new-host-info host '()
      (let loop ((l (string->list text)) (bytes '()) (all '()))
        (define (half c) (- (char->integer c) 97))
        (cond ((null? l) (reverse all))
              ((eqv? (car l) #\.) (loop (cdr l) '() (cons (apply bytevector (reverse bytes)) all)))
              (else (loop (cddr l) (cons (+ (* 16 (half (car l))) (half (cadr l))) bytes) all)))))))
;; What the user names on the command line: with places, so that errors and (this-source-file) have them.
(define (|##load-module-or-file| path . l)
  (let ((r (|##read-all-as-a-begin-expr-from-path| (path-expand path) (current-readtable) (lambda (re x) (if (eof-object? x) x (|##make-source| x (|##readenv->locat| re)))) (lambda (re x) (|##source-code| x)))))
    (if (vector? r) (for-each |##eval| (cdr (|##source-code| (vector-ref r 1)))) (no-such-file 'load path))))
