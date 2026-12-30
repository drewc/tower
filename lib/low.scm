;;; low.scm -- the parts of the library that work on words (docs/LOWLEVEL.md).
;;;
;;; What string comparison, hashing and copying do in memory, described once for all
;;; targets with memory. Only the compiler loads this file: the seed interpreter and
;;; other systems that run the compiler have these procedures already. The runtime of
;;; the C target calls %hash-bytes and %find-symbol (runtime/c/system.c).

;;; ---------------------------------------------------------------- Abstractions

;; (for (i from to) body ...): i is from, from + 1... as long as it is less than `to'.
;; (for (p from to step) ...) counts in larger steps.
(define-macro (for range . body)
  (let ((i (car range)) (from (cadr range)) (step (if (pair? (cdddr range)) (cadddr range) 1))
        (to (gensym "end")) (next (gensym "for")))
    `(let ((,to ,(caddr range)))
       (let ,next ((,i ,from))
         (if (< ,i ,to) (begin ,@body (,next (+ ,i ,step))))))))

;; A layout gives names to words in memory:
;;
;;     (define-layout (pair-object value 1) (head value) (tail value))
;;
;; describes what a value with tag 1 points to, or for (name word 0) what is at an
;; address: fields of 8 bytes one after the other. It defines (pair-object-head p) and
;; (set-pair-object-head! p x) for fields that are a word, a value or a double. A field
;; of type `address' is where the rest begins, of any length: just (string-object-bytes s).
(define-macro (define-layout reference . fields)
  (let ((name (car reference)) (type (cadr reference)) (tag (caddr reference)))
    `(begin
       ,@(let loop ((l fields) (offset (- tag)))
           (if (null? l) '()
               (let* ((field (caar l)) (of (cadar l))
                      (base (if (eq? type 'value) '(value->word p) 'p))
                      (place (cond ((< offset 0) `(- ,base ,(- offset))) ((= offset 0) base) (else `(+ ,base ,offset))))
                      (get (symbol-append name '- field)) (set (symbol-append 'set- name '- field '!)))
                 (append
                  (case of
                    ((address) `((define-primitive (,get (p ,type)) word ,place)))
                    ((word) `((define-primitive (,get (p ,type)) word (load ,place))
                              (define-primitive (,set (p ,type) (x word)) void (store! ,place x))))
                    ((value) `((define-primitive (,get (p ,type)) value (word->value (load ,place)))
                               (define-primitive (,set (p ,type) (x value)) void (store-value! ,place (value->word x)))))
                    ((double) `((define-primitive (,get (p ,type)) double (load-double ,place))
                                (define-primitive (,set (p ,type) (x double)) void (store-double! ,place x))))
                    (else (error "define-layout: fields are of type word, value, double or address, not" of)))
                  (loop (cdr l) (+ offset 8)))))))))

;;; ---------------------------------------------------------------- How values look

;; See docs/VALUES.md.
(define-layout (string-object value 2) (header word) (bytes address))
(define-layout (symbol-object value 2) (header word) (value value) (name value) (hash word))

(define-primitive (fixnum->word (x value)) word (shift-right (value->word x) 3))
(define-primitive (word->fixnum (n word)) value (word->value (shift-left n 3)))
(define-primitive (string-object-length (s value)) word (unsigned-shift-right (string-object-header s) 16))

;;; ---------------------------------------------------------------- Strings

;; FNV-1a with 32 bits, of which 29 are kept: for a name in ASCII this is the hash that Gambit gives the symbol, so (gambit) takes it from the
;; symbol. Bit 29 says that there are bytes beyond ASCII: Gambit's hash is of the characters, and is computed then. The seed has the same.
(define-primitive (%hash-bytes (p word) (n word)) word
  (let ((h 2166136261) (high 0))
    (for (i 0 n)
      (set! high (bitwise-or high (load-byte (+ p i))))
      (set! h (bitwise-and (* (bitwise-xor h (load-byte (+ p i))) 16777619) 4294967295)))
    (bitwise-or (bitwise-and h 536870911) (shift-left (bitwise-and high 128) 22))))

(define-primitive (%string-hash (s value)) value
  (word->fixnum (%hash-bytes (string-object-bytes s) (string-object-length s))))

(define-primitive (%same-bytes? (p word) (q word) (n word)) value
  (let loop ((i 0))
    (cond ((= i n) #t)
          ((= (load-byte (+ p i)) (load-byte (+ q i))) (loop (+ i 1)))
          (else #f))))

;; Whole words at a time: the header contains the length, and the padding is always zero.
(define-primitive (%string=? (a value) (b value)) value
  (if (= (string-object-header a) (string-object-header b))
      (let ((p (string-object-bytes a)) (q (string-object-bytes b)) (n (string-object-length a)))
        (let loop ((i 0))
          (cond ((>= i n) #t)
                ((= (load (+ p i)) (load (+ q i))) (loop (+ i 8)))
                (else #f))))
      #f))

(define-primitive (%string-copy! (to value) (to-start value) (from value) (from-start value) (count value)) void
  (copy-bytes! (+ (string-object-bytes to) (fixnum->word to-start))
               (+ (string-object-bytes from) (fixnum->word from-start))
               (fixnum->word count)))

;; The first position from i to end where there is a byte b, or end. Eight bytes at a time:
;; x has a zero byte where the word has b, and only then a bit is left at the end of
;; (x - 01..01) & ~x & 80..80.
(define-primitive (%find-from (p word) (b word) (i word) (end word)) word
  (let* ((ones #x0101010101010101) (bs (* ones b)))
    (let loop ((i i))
      (cond ((>= i end) end)
            ((and (= (bitwise-and i 7) 0) (<= (+ i 8) end)
                  (let ((x (bitwise-xor (load (+ p i)) bs)))
                    (= (bitwise-and (bitwise-and (- x ones) (bitwise-xor x -1)) (shift-left ones 7)) 0)))
             (loop (+ i 8)))
            ((= (load-byte (+ p i)) b) i)
            (else (loop (+ i 1)))))))

(define-primitive (%find-in-string (s value) (b value) (start value) (end value)) value
  (let* ((end (fixnum->word end)) (i (%find-from (string-object-bytes s) (fixnum->word b) (fixnum->word start) end)))
    (if (< i end) (word->fixnum i) #f)))

;; The procedures for everybody check their arguments, in the ordinary language.

(define (string-hash s) (if (string? s) (%string-hash s) (%trap 'string-hash s #f)))
(define (string=? a b)
  (if (if (string? a) (string? b) #f) (%string=? a b) (%trap 'string=? a b)))

(define (%find-byte s b start end)
  (if (and (string? s) (fixnum? b) (fixnum? start) (<= 0 start) (fixnum? end) (<= end (string-length s)))
      (%find-in-string s b start end)
      (%trap '%find-byte s start)))

(define (%range? s start count)          ; count is not negative
  (and (string? s) (fixnum? start) (<= 0 start) (<= count (- (string-length s) start))))
(define (string-copy! to to-start from from-start count)
  (if (and (fixnum? count) (<= 0 count) (%range? to to-start count) (%range? from from-start count))
      (%string-copy! to to-start from from-start count)
      (%trap 'string-copy! to from)))

;;; ---------------------------------------------------------------- Symbols

;; The table of symbols is an array of mask + 1 words, a power of 2: symbols, or 0.
;; Returns the address of the word that holds the symbol with this name of n bytes, or
;; of the free one where it belongs.
(define-primitive (%find-symbol (table word) (mask word) (name word) (n word) (hash word)) word
  (let loop ((i hash))
    (let* ((place (+ table (* 8 (bitwise-and i mask)))) (s (word->value (load place))))
      (if (or (= (value->word s) 0)
              (and (= (symbol-object-hash s) (value->word (word->fixnum hash)))
                   (= (string-object-length (symbol-object-name s)) n)
                   (%same-bytes? (string-object-bytes (symbol-object-name s)) name n)))
          place
          (loop (+ i 1))))))

;;; ---------------------------------------------------------------- Numbers in bytes

;; The double or float whose bytes begin at byte k of a string or bytevector, in the order of the machine. No checks: k is a fixnum, and all bytes
;; are inside. For libraries: tests/gerbil/gambit-inline.scm.
(define-primitive (%bytes-address (b value)) value (word->fixnum (string-object-bytes b)))
(define-primitive (%bytes-double (b value) (k value)) double (load-double (+ (string-object-bytes b) (fixnum->word k))))
(define-primitive (%set-bytes-double! (b value) (k value) (x double)) void (store-double! (+ (string-object-bytes b) (fixnum->word k)) x))
(define-primitive (%bytes-float (b value) (k value)) double (load-float (+ (string-object-bytes b) (fixnum->word k))))
(define-primitive (%set-bytes-float! (b value) (k value) (x double)) void (store-float! (+ (string-object-bytes b) (fixnum->word k)) x))
