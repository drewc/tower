;;; input.scm -- input ports.
;;;
;;; An input port is a buffer, refilled from a file descriptor. For a string
;;; port (fd is #f) the buffer is the string itself, and is never refilled.
;;; Ports count lines, for the benefit of the reader's error messages. The
;;; optional port argument of all procedures defaults to stdin.

(define-record input-port
  name          ; for messages
  fd buffer
  pos end       ; what remains to be read is buffer[pos, end)
  line          ; number of the current line, from 1
  line-start)   ; its position in the buffer; negative if it has scrolled out

(define (%make-input name fd buffer end) (make-input-port name fd buffer 0 end 1 0))

(define (open-input-string s) (%make-input "string" #f s (string-length s)))

(define (open-input-file path)
  (%make-input path (%open-to-read path) (make-string 4096 0) 0))

(define (%open-to-read path)
  (let ((fd (%open path 0)))
    (if (< fd 0) (%file-error "cannot open file:" path fd) fd)))

(define stdin (%make-input "stdin" 0 (make-string 4096 0) 0))

(define (close-input-port port)
  (let ((fd (input-port-fd port)))
    (when fd
      (set-input-port-fd! port -1)      ; the next file that is opened can have this number
      (%close fd))))

;; Call f with a port that reads the file, and close it when f returns.
(define (call-with-input-file path f)
  (let* ((port (open-input-file path)) (value (f port)))
    (close-input-port port)
    value))

(define (close-port port)
  (if (input-port? port) (close-input-port port) (close-output-port port)))

(define (%input-or-stdin l) (if (pair? l) (car l) stdin))

;;; ---------------------------------------------------------------- Buffering

(define (%wait-to-read port) (if (and (%thread) (input-port-fd port)) (%wait-for (input-port-fd port) #f #f)))

;; Read more bytes after those in the buffer, keeping what is unread. Return #f
;; at the end of the file.
(define (%refill! port)
  (if (and (%js-may-suspend?) (input-port-fd port)) (%wait-to-read port))  ; first: an interruption may read, too
  (if (not (input-port-fd port))
      #f
      (let ((buffer (input-port-buffer port)) (pos (input-port-pos port)))
        (let ((unread (- (input-port-end port) pos)) (size (string-length buffer)))
          ;; Slide to the start of the buffer. Grow it if more than half is unread; or if the last read has filled it, so that a large file
          ;; is read in large pieces, and a small one or a terminal needs no more than at first.
          (let ((new (if (or (> (* 2 unread) size) (and (= (input-port-end port) size) (< size 65536))) (make-string (* 2 size) 0) buffer)))
            (string-copy! new 0 buffer pos unread)
            (set-input-port-buffer! port new)
            (set-input-port-pos! port 0)
            (set-input-port-end! port unread)
            (set-input-port-line-start! port (- (input-port-line-start port) pos))
            (let ((n (%read (input-port-fd port) new unread (- (string-length new) unread))))
              (cond ((< n 0) (%file-error "cannot read file:" (input-port-name port) n))
                    ((= n 0) #f)
                    (else (set-input-port-end! port (+ unread n)) #t))))))))

;; The byte k positions ahead, or -1 at the end of the file.
(define (%peek port k)
  (let ((i (+ (input-port-pos port) k)))
    (cond ((< i (input-port-end port)) (byte-ref (input-port-buffer port) i))
          ((%refill! port) (%peek port k))
          (else -1))))

;; What a byte is to the reader, as a set of bits.
(define %delimiter 1)                   ; whitespace or ()[]";'|
(define %not-space 2)
(define %in-string 4)                   ; not to be copied blindly: " \ and ends of lines
(define %in-symbol 8)                   ; the same between bars: | \ and ends of lines

(define %byte-classes
  (let ((classes (make-string 256 %not-space)))
    (define (add! bits bytes)
      (for-each (lambda (b) (byte-set! classes b (bitwise-or bits (byte-ref classes b)))) bytes))
    (byte-set! classes 32 0)
    (add! %delimiter '(9 10 11 12 13 32 34 39 40 41 59 91 93 124))
    (add! %in-string '(10 13 34 92))
    (add! %in-symbol '(10 13 92 124))
    classes))

(define (%byte-is? b class) (not (eq? 0 (bitwise-and class (byte-ref %byte-classes b)))))

;; The smallest n >= k such that the byte n positions ahead belongs to `class',
;; or is the end of the file. Most of the input goes through this loop.
(define (%span port k class)
  (let ((buffer (input-port-buffer port)) (pos (input-port-pos port)) (end (input-port-end port)))
    (let loop ((i (+ pos k)))
      (cond ((< i end) (if (%byte-is? (byte-ref buffer i) class) (- i pos) (loop (+ i 1))))
            ((%refill! port) (%span port (- i pos) class))
            (else (- i pos))))))

;; How many bytes remain before the end of the line, or of the file; k of them have been seen.
(define (%line-length port k)
  (let* ((pos (input-port-pos port)) (end (input-port-end port)) (i (%find-byte (input-port-buffer port) 10 (+ pos k) end)))
    (cond (i (- i pos)) ((%refill! port) (%line-length port (- end pos))) (else (- end pos)))))

;; Consume a byte, which %peek has shown to exist.
(define (%skip! port)
  (let ((pos (input-port-pos port)))
    (set-input-port-pos! port (+ pos 1))
    (when (eq? (byte-ref (input-port-buffer port) pos) 10)
      (set-input-port-line! port (+ (input-port-line port) 1))
      (set-input-port-line-start! port (+ pos 1)))))

;; Consume and return the next k bytes, already seen by %peek. They must not
;; contain a newline, as we do not look at them.
(define (%take port k)
  (let ((pos (input-port-pos port)))
    (%advance! port k)
    (substring (input-port-buffer port) pos (+ pos k))))

(define (%advance! port k)
  (set-input-port-pos! port (+ (input-port-pos port) k)))

(define (input-port-column port)        ; of the next byte, from 1
  (+ 1 (- (input-port-pos port) (input-port-line-start port))))

;;; ---------------------------------------------------------------- Reading

(define (peek-byte . port)
  (let ((b (%peek (%input-or-stdin port) 0)))
    (if (< b 0) (eof-object) b)))

(define (read-byte . port)
  (let ((port (%input-or-stdin port)))
    (let ((b (%peek port 0)))
      (if (< b 0) (eof-object) (begin (%skip! port) b)))))

(define (peek-char . port) (%peek-char (%input-or-stdin port)))

(define (%peek-char port)
  (let ((b (%peek port 0)))
    (cond ((< b 0) (eof-object))
          ((< b 128) (integer->char b))
          (else
           (let ((size (%char-size port))) ; first, as it can move the buffer
             (%utf8-ref (input-port-buffer port) (input-port-pos port) size))))))

(define (read-char . port)
  (let ((port (%input-or-stdin port)))
    (let ((c (%peek-char port)))
      (cond ((eof-object? c))
            ((eq? c #\newline) (%skip! port))
            (else (%advance! port (%char-size port))))
      c)))

;; Size in bytes of the next character, which exists.
(define (%char-size port)
  (if (< (%peek port 0) 128)
      1
      (begin
        (%peek port 3)                  ; get it whole in the buffer
        (let ((size (%utf8-size (input-port-buffer port) (input-port-pos port))))
          ;; A truncated character at the end of the file could be completed by
          ;; the garbage that follows in the buffer.
          (if (> (+ (input-port-pos port) size) (input-port-end port)) 1 size)))))

;; The next line without its newline, or eof.
(define (read-line . port)
  (let ((port (%input-or-stdin port)))
    (if (< (%peek port 0) 0)
        (eof-object)
        (let ((line (%take port (%line-length port 0))))
          (if (>= (%peek port 0) 0) (%skip! port))
          line))))

;; All that remains, as a string.
(define (read-all . port)
  (let ((port (%input-or-stdin port)))
    (if (%refill! port)
        (read-all port)
        (%take port (- (input-port-end port) (input-port-pos port))))))

;;; ---------------------------------------------------------------- Whole files

(define (read-file path)
  (let ((port (open-input-file path)))
    (let ((s (read-all port)))
      (close-port port)
      s)))

(define (write-file path s)
  (let ((port (open-output-file path)))
    (write-string s port)
    (close-port port)))
