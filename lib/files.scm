;;; files.scm -- the file system, the environment, and other programs.
;;;
;;; What the system refuses is an error of kind `file', whose message has the name of
;;; the file and the reason. Names are strings of bytes, as everywhere; relative ones
;;; start from the current directory.

(define (%check-path path who) (check-arg string? path who))

;; The result of an operation, unless it is an error of the system.
(define (%checked result message path)
  (if (and (fixnum? result) (< result 0)) (%file-error message path result) result))

(define (%change what path to message)
  (%checked (%change-files what path to) message path)
  (void))

;;; ---------------------------------------------------------------- Files

(define (delete-file path)
  (%change 0 (%check-path path 'delete-file) "" "cannot delete file:"))
(define (delete-directory path)         ; it must be empty
  (%change 1 (%check-path path 'delete-directory) "" "cannot delete directory:"))
(define (make-directory path)
  (%change 2 (%check-path path 'make-directory) "" "cannot make directory:"))
;; Replaces a file with the new name, in one step.
(define (rename-file from to)
  (%change 3 (%check-path from 'rename-file) (%check-path to 'rename-file) "cannot rename file:"))

;; With those above it, unless they are there already.
(define (make-directories path)
  (unless (eq? (file-type path) 'directory)
    (let ((above (path-directory path)))
      (if (not (string=? above path)) (make-directories above)))
    ;; Somebody else may be doing the same.
    (let ((result (%change-files 2 path "")))
      (if (not (eq? (file-type path) 'directory))
          (%file-error "cannot make directory:" path (if (= result 0) -2 result))))))

;; These are #f if there is no such file. Symbolic links are followed.
(define (file-type path)                ; file, directory or other
  (let ((n (%status path 0 'file-type))) (and n (case n ((#x8000) 'file) ((#x4000) 'directory) (else 'other)))))
(define (file-exists? path) (if (file-type path) #t #f))
(define (file-size path) (%status path 2 'file-size))
(define (file-time path)                ; of the last change: seconds since 1970, a flonum
  (let ((sec (%status path 3 'file-time))) (and sec (+ sec (/ (%status path 4 'file-time) 1e9)))))

(define (%status path what who)
  (let ((n (%file-status (%check-path path who) what 1)))
    (if (or (= n -2) (= n -20))         ; ENOENT, ENOTDIR
        #f
        (%checked n "cannot find out about file:" path))))

;;; ---------------------------------------------------------------- Directories

;; The names in a directory, sorted, without "." and "..".
(define (list-directory path)
  (let ((d (%checked (%open-directory (%check-path path 'list-directory)) "cannot read directory:" path)))
    (let loop ((names '()))
      (let ((name (%next-entry d)))
        (cond ((not (string? name))
               (%checked name "cannot read directory:" path)
               (sort names string<?))
              ((or (string=? name ".") (string=? name "..")) (loop names))
              (else (loop (cons name names))))))))

;; All files below a directory, as seen from there, sorted. If there is a procedure keep?,
;; leave out the files and directories for which it is false.
(define (list-files directory . keep?)
  (define (below prefix)
    (append-map
     (lambda (name)
       (let ((path (path-join prefix name)))
         (cond ((not (or (null? keep?) ((car keep?) path))) '())
               ((eq? (file-type (path-join directory path)) 'directory) (below path))
               (else (list path)))))
     (list-directory (if (string=? prefix "") directory (path-join directory prefix)))))
  (below ""))

;;; ---------------------------------------------------------------- Names

(define (path-join directory path)
  (cond ((or (string=? directory "") (string-prefix? "/" path)) path)
        ((string-suffix? "/" directory) (string-append directory path))
        (else (string-append directory "/" path))))

;; "a/b/c" -> "a/b" and "c";  "c" -> "." and "c";  "/a" -> "/" and "a"
(define (path-directory path)
  (let ((i (%last-slash path)))
    (cond ((not i) ".")
          ((= i 0) "/")
          (else (substring path 0 i)))))
(define (path-file path)
  (let ((i (%last-slash path)))
    (if i (substring path (+ i 1) (string-length path)) path)))
(define (%last-slash path)
  (let loop ((i (- (string-length path) 1)))
    (cond ((< i 0) #f) ((= (byte-ref path i) 47) i) (else (loop (- i 1))))))

;;; ---------------------------------------------------------------- This program, and others

;; The value of a variable of the environment, or #f.
(define (environment-variable name)
  (let* ((start (string-append (check-arg string? name 'environment-variable) "="))
         (entry (find (lambda (s) (string-prefix? start s)) (string-split (read-file "/proc/self/environ") #\nul))))
    (and entry (substring entry (string-length start) (string-length entry)))))

;; Where the program is: the source, for `tower run', which calls %set-program!; else the executable.
(define %program #f)
(define (%set-program! path) (set! %program path))
(define (program-directory)
  (let ((path (or %program "/proc/self/exe")))
    (path-directory (%checked (%real-path path) "cannot find file:" path))))

;; Run another program, found as the shell does, but without a shell: arguments are passed as
;; they are. It shares our input and output. Returns its status: 0 means success; if a
;; signal has ended it, 128 + the signal.
(define (run-program program . arguments)
  (%finish-program (%start (cons program arguments) #f 'run-program)))

;; The same, but returns (status output).
(define (program-output program . arguments)
  (let* ((started (%start (cons program arguments) #t 'program-output))
         (port (%make-input program (caddr started) (make-string 4096 0) 0))
         (output (read-all port)))
    (close-port port)
    (list (%finish-program started) output)))

;; Returns a list: the process, a file descriptor that can be read when it has ended, and
;; if output?, one for what it writes.
(define (%start words output? who)
  (for-each (lambda (w) (check-arg string? w who)) words)
  (flush-output stdout)                 ; what we have written comes first
  (%checked (%start-program words output?) "cannot run program:" (car words)))

;; Only when it has ended do we make the system wait for it, so other threads can go on.
(define (%finish-program started)
  (let ((ended (cadr started)))
    (if (and (%js-may-suspend?) (>= ended 0)) (%wait-for ended #f #f))
    (let ((status (%wait-for-program (car started))))
      (if (>= ended 0) (%close ended))
      status)))
