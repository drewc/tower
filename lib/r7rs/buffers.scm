;;; buffers.scm -- the next character, byte or token, if the buffer of a port has it, or has room for it.
;;;
;;; Most of what programs read and write one by one does: these low-level procedures (docs/LOWLEVEL.md) take or put
;;; it in one step. If there is more to do they return #f, and have changed nothing: then ports.scm goes on with the
;;; procedures of the core, which know about files, longer buffers and other threads.
;;;
;;; They fetch the buffer from the port once, and look at its size, too, not only at the positions in it. So if two threads
;;; use an input port at the same time without a mutex, characters may be read twice or lost, but no other memory is touched,
;;; even if one of them just puts a longer buffer in place.

(define-layout (input-buffer value 2) (header word) (type value) (name value) (fd value) (bytes value)
  (pos value) (end value) (line value) (line-start value))
(define-layout (output-buffer value 2) (header word) (type value) (name value) (fd value) (bytes value) (fill value))

;; Of a port as in ports.scm. Is p one, and quick for operations of this kind? Then the core, else #f, whatever p is.
;; Its type is a record, too: %type:port.
(define-layout (port-object value 2) (header word) (type value) (core value) (textual? value) (open? value) (quick value))
(define-primitive (%quick-core (p value) (kind value) (port-type value)) value
  (if (and (eq? (%record-of-type? p port-type) #t) (eq? (port-object-quick p) kind)) (port-object-core p) #f))

;;; ---------------------------------------------------------------- Input

;; What is unread in `bytes', the buffer of `in'.
(define-primitive (%unread-start (in value) (bytes value)) word
  (+ (string-object-bytes bytes) (fixnum->word (input-buffer-pos in))))
(define-primitive (%unread-end (in value) (bytes value)) word
  (let* ((end (fixnum->word (input-buffer-end in))) (size (string-object-length bytes)))
    (+ (string-object-bytes bytes) (if (< end size) end size))))

;; Go on behind the next n bytes, the first of which is b; the others are no newlines.
(define-primitive (%pass! (in value) (n word) (b word)) void
  (let ((pos (word->fixnum (+ (fixnum->word (input-buffer-pos in)) n))))
    (set-input-buffer-pos! in pos)
    (if (= b 10)
        (begin
          (set-input-buffer-line! in (word->fixnum (+ (fixnum->word (input-buffer-line in)) 1)))
          (set-input-buffer-line-start! in pos)))))

(define-primitive (%next-byte (in value)) value
  (let* ((bytes (input-buffer-bytes in)) (p (%unread-start in bytes)))
    (if (< p (%unread-end in bytes)) (word->fixnum (load-byte p)) #f)))
(define-primitive (%take-byte! (in value)) value
  (let* ((bytes (input-buffer-bytes in)) (p (%unread-start in bytes)))
    (if (< p (%unread-end in bytes)) (let ((b (load-byte p))) (%pass! in 1 b) (word->fixnum b)) #f)))

;; The next character as 8 * code + number of bytes, as from %utf8-at, or 0. The longest ones have 4 bytes: with
;; fewer in the buffer, one that is not ASCII may go on after the next refill.
(define-primitive (%char-ahead (in value)) word
  (let* ((bytes (input-buffer-bytes in)) (p (%unread-start in bytes)) (end (%unread-end in bytes)))
    (if (< p end)
        (let ((b (load-byte p)))
          (if (< b #x80) (+ (* b 8) 1) (if (<= (+ p 4) end) (%utf8-at p end) 0)))
        0)))
(define-primitive (%next-char (in value)) value
  (let ((c (%char-ahead in))) (if (= c 0) #f (code->char (shift-right c 3)))))
(define-primitive (%take-char! (in value)) value
  (let* ((c (%char-ahead in)) (n (shift-right c 3)))
    (if (= c 0) #f (begin (%pass! in (bitwise-and c 7) n) (code->char n)))))

;; How many bytes at the start of what is unread are at most k whole characters, and all of them, or as many as are
;; certain to be whole?
(define-primitive (%bytes-of-chars (in value) (k value)) value
  (let* ((bytes (input-buffer-bytes in)) (start (%unread-start in bytes)) (end (%unread-end in bytes)))
    (let loop ((p start) (k (fixnum->word k)))
      (if (and (> k 0) (< p end) (or (< (load-byte p) #x80) (<= (+ p 4) end)))
          (loop (if (< (load-byte p) #x80) (+ p 1) (+ p (bitwise-and (%utf8-at p end) 7))) (- k 1))
          (word->fixnum (- p start))))))

;; How many unread bytes come before the first LF or CR that is not one of the next k? #f if the buffer ends before.
;; Eight bytes at a time if none of them is below 14: only then no bit is left at the end of (x - 14..14) & ~x & 80..80.
(define-primitive (%bytes-in-line (in value) (k value)) value
  (let* ((bytes (input-buffer-bytes in)) (start (%unread-start in bytes)) (end (%unread-end in bytes)) (ones #x0101010101010101))
    (let loop ((p (+ start (fixnum->word k))))
      (cond ((>= p end) #f)
            ((and (= (bitwise-and p 7) 0) (<= (+ p 8) end)
                  (let ((x (load p)))
                    (= (bitwise-and (bitwise-and (- x (* ones 14)) (bitwise-xor x -1)) (shift-left ones 7)) 0)))
             (loop (+ p 8)))
            (else
             (let ((b (load-byte p)))
               (if (or (= b 10) (= b 13)) (word->fixnum (- p start)) (loop (+ p 1)))))))))

;; For `read'. Skip blanks, and return the byte that comes next; or #f if the buffer ends before.
(define-primitive (%skip-spaces! (in value)) value
  (let* ((bytes (input-buffer-bytes in)) (end (%unread-end in bytes)))
    (let loop ((p (%unread-start in bytes)))
      (if (< p end)
          (let ((b (load-byte p)))
            (if (or (= b 32) (unsigned< (- b 9) 5))
                (begin (%pass! in 1 b) (loop (+ p 1)))
                (word->fixnum b)))
          #f))))

;; How many bytes come before the first of this class (lib/input.scm), which is not one of the next k? #f if the
;; buffer ends before.
(define-primitive (%before (in value) (k value) (class value) (classes value)) value
  (let* ((bytes (input-buffer-bytes in)) (start (%unread-start in bytes)) (end (%unread-end in bytes))
         (class (fixnum->word class)))
    (let loop ((p (+ start (fixnum->word k))))
      (cond ((>= p end) #f)
            ((= (bitwise-and (load-byte (+ (string-object-bytes classes) (load-byte p))) class) 0) (loop (+ p 1)))
            (else (word->fixnum (- p start)))))))

;;; ---------------------------------------------------------------- Short numbers

;; Digits only, at most 18, from start to end in s: the integer, else #f. This is about bytes that ordinary code has
;; found: start and end are in s.
(define-primitive (%short-integer (s value) (start value) (end value)) value
  (let* ((bytes (string-object-bytes s)) (first (+ bytes (fixnum->word start))) (end (+ bytes (fixnum->word end))))
    (if (and (< first end) (<= (- end first) 18))
        (let loop ((p first) (n 0))
          (if (< p end)
              (let ((d (- (load-byte p) 48))) (if (unsigned< d 10) (loop (+ p 1) (+ (* n 10) d)) #f))
              (word->fixnum n)))
        #f)))

;; At most 15 digits, perhaps with a point among them and an exponent behind them: n * 10^e as 64 n + e + 22, or #f, also
;; if e is not in -22..22.
(define-primitive (%scaled (n word) (e word)) value
  (if (unsigned< (+ e 22) 45) (word->fixnum (+ (* n 64) (+ e 22))) #f))
(define-primitive (%short-decimal (s value) (start value) (end value)) value
  (let* ((bytes (string-object-bytes s)) (first (+ bytes (fixnum->word start))) (end (+ bytes (fixnum->word end))))
    (let digits ((p first) (n 0) (point 0)) ; the address behind the point, or 0
      (let* ((b (if (< p end) (load-byte p) 0)) (d (- b 48)))
        (cond ((unsigned< d 10) (digits (+ p 1) (+ (* n 10) d) point)) ; too large with too many digits: see below
              ((and (= b 46) (= point 0)) (digits (+ p 1) n (+ p 1)))
              (else
               (let ((count (- (- p first) (if (= point 0) 0 1))) (places (if (= point 0) 0 (- p point))))
                 (cond ((or (= count 0) (> count 15)) #f)
                       ((= p end) (%scaled n (- 0 places)))
                       ((= (bitwise-or b 32) 101) ; e or E
                        (let* ((sign (if (< (+ p 1) end) (load-byte (+ p 1)) 0))
                               (first (if (or (= sign 43) (= sign 45)) (+ p 2) (+ p 1))))
                          (if (or (= first end) (> (- end first) 3)) #f
                              (let exponent ((p first) (e 0))
                                (if (< p end)
                                    (let ((d (- (load-byte p) 48)))
                                      (if (unsigned< d 10) (exponent (+ p 1) (+ (* e 10) d)) #f))
                                    (%scaled n (- (if (= sign 45) (- 0 e) e) places)))))))
                       (else #f)))))))))

;; What the bytes of s from start to end are in radix 10, if it is a number as most are; else #f: it may be another one.
(define (%parse-short s start end)
  (if (and (< start end) (<= end (string-length s)))
      (let* ((sign (byte-ref s start)) (first (if (or (eq? sign 43) (eq? sign 45)) (+ start 1) start)))
        (define (signed x) (if (eq? sign 45) (- x) x))
        (cond ((%short-integer s first end) => signed)
              ((%short-decimal s first end)
               => (lambda (x)
                    ;; Both are exact as flonums, so there is one rounding, to the nearest one.
                    (let ((n (fixnum->flonum (shift-right x 6))) (e (- (bitwise-and x 63) 22)))
                      (signed (if (< e 0) (/ n (vector-ref %powers-of-10 (- e))) (* n (vector-ref %powers-of-10 e)))))))
              (else #f)))
      #f))

;;; ---------------------------------------------------------------- Output

;; Put x behind what is in the buffer: an ASCII character if the port is textual, else a byte. If it is anything
;; else, or there is no room, the result is #f. No other values have these bits.
(define-primitive (%add! (out value) (x value) (textual? value)) value
  (let* ((n (if (eq? textual? #t) (- (value->word x) (value->word #\nul)) (value->word x)))
         (bytes (output-buffer-bytes out)) (fill (fixnum->word (output-buffer-fill out))))
    (if (and (= (bitwise-and n (if (eq? textual? #t) -32513 -2041)) 0) (< fill (string-object-length bytes)))
        (begin
          (store-byte! (+ (string-object-bytes bytes) fill) (shift-right n (if (eq? textual? #t) 8 3)))
          (set-output-buffer-fill! out (word->fixnum (+ fill 1)))
          #t)
        #f)))

;; Put the bytes of s from start to end, which are there, behind what is in the buffer; #f if there is no room.
(define-primitive (%add-bytes! (out value) (s value) (start value) (end value)) value
  (let* ((bytes (output-buffer-bytes out)) (fill (fixnum->word (output-buffer-fill out)))
         (start (fixnum->word start)) (n (- (fixnum->word end) start)))
    (if (<= (+ fill n) (string-object-length bytes))
        (begin
          (copy-bytes! (+ (string-object-bytes bytes) fill) (+ (string-object-bytes s) start) n)
          (set-output-buffer-fill! out (word->fixnum (+ fill n)))
          #t)
        #f)))

;; The same for all of s, if every byte is ASCII; else #f. Strings are padded with zeros to whole words.
(define-primitive (%add-ascii! (out value) (s value)) value
  (let* ((bytes (output-buffer-bytes out)) (fill (fixnum->word (output-buffer-fill out)))
         (n (string-object-length s)) (start (string-object-bytes s)) (end (+ start n)))
    (if (<= (+ fill n) (string-object-length bytes))
        (let loop ((p start))
          (cond ((>= p end)
                 (copy-bytes! (+ (string-object-bytes bytes) fill) start n)
                 (set-output-buffer-fill! out (word->fixnum (+ fill n)))
                 #t)
                ((= (bitwise-and (load p) (shift-left #x0101010101010101 7)) 0) (loop (+ p 8)))
                (else #f)))
        #f)))

(define-primitive (%room? (out value) (n value)) value ; for n more bytes
  (<= (+ (fixnum->word (output-buffer-fill out)) (fixnum->word n)) (string-object-length (output-buffer-bytes out))))

;; The first index from start to end where the byte of s belongs to this class, or end. classes: a string of 256 bytes,
;; for each byte the bits of its classes.
(define-primitive (%find-class (s value) (start value) (end value) (class value) (classes value)) value
  (let ((bytes (string-object-bytes s)) (classes (string-object-bytes classes)) (class (fixnum->word class)) (end (fixnum->word end)))
    (let loop ((i (fixnum->word start)))
      (if (and (< i end) (= (bitwise-and (load-byte (+ classes (load-byte (+ bytes i)))) class) 0))
          (loop (+ i 1))
          (word->fixnum i)))))
