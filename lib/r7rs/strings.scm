;;; strings.scm -- strings of characters, and symbols.
;;;
;;; The strings of the core are sequences of bytes. In R7RS programs they play
;;; the part of bytevectors, and what the program calls a string is a `text': a
;;; record that points to the characters, which are
;;;
;;;   - a core string, one byte per character, if all of them are below 256; or
;;;   - a vector of characters.
;;;
;;; So string-ref takes constant time, and most strings are compact. Storing a
;;; larger character in a string of the first kind converts it to the second.
;;; Text goes to and comes from the outside as UTF-8.

(define-record text chars)

;; The name of a symbol must never change: the symbol would be in the table of symbols under a wrong hash. But to copy it
;; each time that symbol->string is called would be a waste. So the result is a constant text, with the same characters:
;; a record of type text with one more field. Who reads need not know; who changes a text asks %check-variable first.
;; Chez Scheme, too, returns the name itself, which cannot be changed.
(define (%constant-text chars) (%record %type:text chars #t))
(define-layout (text-object value 2) (header word) (type value) (chars value))
(define-primitive (%constant? (t value)) value (= (unsigned-shift-right (text-object-header t) 16) 3))
(define (%check-variable t who)
  (cond ((not (text? t)) (%wrong who "not a string" t)) ((%constant? t) (%wrong who "this string is constant" t))))

(define-layout (pair-object value 1) (head value) (tail value))
(define-primitive (code->char (n word)) value (word->value (+ (shift-left n 8) (value->word #\nul))))
(define-primitive (%record-of-type? (x value) (type value)) value
  (if (= (bitwise-and (value->word x) 7) 2)
      (if (= (bitwise-and (text-object-header x) #x1F00) #x300) (eq? (text-object-type x) type) #f)
      #f))

;;; ---------------------------------------------------------------- Sequences of characters

(define (%chars-length chars) (if (string? chars) (string-length chars) (vector-length chars)))
(define (%chars-ref chars i) (if (string? chars) (integer->char (byte-ref chars i)) (vector-ref chars i)))

(define (%widen chars)
  (let ((v (make-vector (string-length chars) #\nul)))
    (do ((i 0 (+ i 1))) ((= i (string-length chars)) v)
      (vector-set! v i (integer->char (byte-ref chars i))))))

(define (%text-length t) (%chars-length (text-chars t)))

;; Copy characters start to end of `from' to position `at' of the text `to'.
(define (%text-copy! to at from start end)
  (let ((chars (text-chars from)))
    (if (and (vector? chars) (string? (text-chars to))) (set-text-chars! to (%widen (text-chars to))))
    (let ((dst (text-chars to)))
      (cond ((vector? chars) (vector-copy! dst at chars start (- end start)))
            ((string? dst) (string-copy! dst at chars start (- end start)))
            (else
             (do ((i start (+ i 1)) (j at (+ j 1))) ((= i end))
               (vector-set! dst j (integer->char (byte-ref chars i)))))))))

(define (%subtext t start end)
  (let ((chars (text-chars t))) (make-text (if (string? chars) (substring chars start end) (subvector chars start end)))))

;;; ---------------------------------------------------------------- UTF-8

;; See utf-8.scm. What it gets is a copy, which it returns if there is nothing to convert.
(define (utf8->text bytes) (%utf8-range->text bytes 0 (string-length bytes)))
;; The strings of a program: #(name bytes name bytes ...), from `texts-together' in src/optimize.scm.
(define (%define-texts! v)
  (do ((i 0 (+ i 2))) ((= i (vector-length v))) (%set-variable! (vector-ref v i) (utf8->text (vector-ref v (+ i 1))))))
(define (%bytes->text bytes) (make-text (%utf8->chars bytes)))    ; if nobody else has these bytes
(define (text->utf8 t) (%utf8 t 'string->utf8))
(define (%utf8 t who) (let ((chars (%chars t who))) (%chars-range->utf8 chars 0 (%chars-length chars))))

;; A sequence that the end of the range cuts off is not well-formed.
(define (%utf8-range->text bytes start end) (make-text (%utf8->chars (substring bytes start end))))
(define (%text-range->utf8 t start end) (%chars-range->utf8 (text-chars t) start end))
(define (%chars-range->utf8 chars start end)
  (%chars->utf8 (if (string? chars) (substring chars start end) (subvector chars start end))))

(define (r7:utf8->string bytes . range)
  (%with-range 'utf8->string range (string-length (%bytes bytes 'utf8->string))
    (lambda (start end) (%utf8-range->text bytes start end))))
(define (r7:string->utf8 t . range)
  (%with-range 'string->utf8 range (%chars-length (%chars t 'string->utf8))
    (lambda (start end) (%text-range->utf8 t start end))))

;;; ---------------------------------------------------------------- Basic operations

(define (r7:string? x) (text? x))
(define (r7:string-length t) (%chars-length (%chars t 'string-length)))
(define (r7:string-ref t i)
  (let ((chars (%chars t 'string-ref)))
    (if (string? chars)
        (integer->char (byte-ref chars (%index i (string-length chars) t 'string-ref)))
        (vector-ref chars (%index i (vector-length chars) t 'string-ref)))))

(define (r7:string-set! t i c)
  (let ((chars (%chars t 'string-set!)) (n (%code c 'string-set!)))
    (cond ((%constant? t) (%check-variable t 'string-set!))
          ((vector? chars) (vector-set! chars (%index i (vector-length chars) t 'string-set!) c))
          ((< n 256) (byte-set! chars (%index i (string-length chars) t 'string-set!) n))
          (else (set-text-chars! t (%widen chars)) (r7:string-set! t i c)))))

(define (r7:make-string n . fill)
  (let ((code (if (pair? fill) (%code (car fill) 'make-string) 32)))
    (make-text (let ((n (%length n 'make-string))) (if (< code 256) (make-string n code) (make-vector n (car fill)))))))

(define (r7:string . chars) (%list->text chars 'string))
(define (r7:list->string chars) (%list->text chars 'list->string))

(define (%list->text l who)
  (let measure ((r l) (n 0))
    (let ((k (%latin-list-length r)))
      (cond ((not k)
             (if (not (list? l)) (%wrong who "not a list" l))
             (for-each (lambda (c) (%code c who)) l)
             (make-text (list->vector l)))
            ((>= k 0)
             (let ((s (make-string (+ n k) 0)))
               (let fill ((r l) (i 0)) (if (< i (+ n k)) (fill (%fill-from-list! s i r) (+ i 4096)) (make-text s)))))
            ((and (= n 0) (not (list? l))) (%wrong who "not a list" l)) ; it could be circular
            (else (measure (list-tail r 4096) (+ n 4096)))))))

;; Others wait for the collector while a primitive works, so these do 4096 pairs at a time. The length of a list of
;; characters below 256; -1 if it has more pairs than that; #f if something else is in it, or at its end.
(define-primitive (%latin-list-length (l value)) value
  (let loop ((l l) (n 0) (all 0))
    (cond ((= (bitwise-and (value->word l) 7) 1)
           (if (< n 4096)
               (loop (pair-object-tail l) (+ n 1) (bitwise-or all (bitwise-xor (value->word (pair-object-head l)) (value->word #\nul))))
               (if (= (bitwise-and all (bitwise-xor #xFF00 -1)) 0) (word->fixnum -1) #f)))
          ((and (eq? l '()) (= (bitwise-and all (bitwise-xor #xFF00 -1)) 0)) (word->fixnum n))
          (else #f))))
;; Characters go to the bytes of s from i on; the result is the rest of the list. Another thread may change the list
;; meanwhile, so do not trust its length.
(define-primitive (%fill-from-list! (s value) (i value) (l value)) value
  (let* ((start (+ (string-object-bytes s) (fixnum->word i))) (end (+ (string-object-bytes s) (string-object-length s)))
         (end (if (< (+ start 4096) end) (+ start 4096) end)))
    (let loop ((l l) (p start))
      (if (and (< p end) (= (bitwise-and (value->word l) 7) 1))
          (begin (store-byte! p (shift-right (value->word (pair-object-head l)) 8)) (loop (pair-object-tail l) (+ p 1)))
          l))))

;; UNCHECKED: byte i of the string s as a character.
(define-primitive (%latin-ref (s value) (i value)) value (code->char (load-byte (+ (string-object-bytes s) (fixnum->word i)))))

(define (%text->list t start end)       ; the range has been checked, and what we get here never gets shorter
  (let ((chars (text-chars t)))
    (if (string? chars)
        (let loop ((i end) (l '())) (if (eq? i start) l (let ((i (- i 1))) (loop i (cons (%latin-ref chars i) l)))))
        (let loop ((i (- end 1)) (l '())) (if (< i start) l (loop (- i 1) (cons (vector-ref chars i) l)))))))

(define (%all-characters t who) (%text->list t 0 (%chars-length (%chars t who))))
(define r7:string->list
  (case-lambda
    ((t) (%all-characters t 'string->list))
    ((t . range)
     (%with-range 'string->list range (%chars-length (%chars t 'string->list)) (lambda (start end) (%text->list t start end))))))
;; Nearly all are strings of bytes, for which everything is here; the rest has procedures of its own.
;; If t is a text of one byte for each character, its string, else #f. What is done with that string stays right when another
;; thread puts a wide character into t.
(define-primitive (%byte-chars (t value) (type value)) value
  (if (and (= (bitwise-and (value->word t) 7) 2) (= (bitwise-and (text-object-header t) #x1F00) #x300) (eq? (text-object-type t) type))
      (let ((s (text-object-chars t))) (if (= (bitwise-and (string-object-header s) #x1F00) #x1000) s #f))
      #f))
;; If this is a range of the string s, of at most 1024 bytes, then 2048 * start + length, else #f. With that, %short-subtext makes
;; the new text and its string in one step.
(define-primitive (%short-range (s value) (start value) (end value)) value
  (if (= (bitwise-and (bitwise-or (value->word start) (value->word end)) 7) 0)
      (let ((start (fixnum->word start)) (end (fixnum->word end)))
        (if (and (<= 0 start) (<= start end) (<= end (string-object-length s)) (<= (- end start) 1024))
            (word->fixnum (+ (* start 2048) (- end start)))
            #f))
      #f))
(define-primitive (%short-strings? (s value) (u value)) value
  (<= (+ (string-object-length s) (string-object-length u)) 1024))
(define (r7:substring t start end)
  (let* ((s (%byte-chars t %type:text)) (range (and s (%short-range s start end))))
    (if range (%short-subtext s range %type:text) (%any-substring t start end))))
(define (%any-substring t start end)
  (let ((chars (%chars t 'substring)))
    (if (and (string? chars) (fixnum? start) (fixnum? end) (<= 0 start end (string-length chars)))
        (make-text (substring chars start end))
        (%wide-substring t chars start end))))
(define (%wide-substring t chars start end)
  (if (and (fixnum? start) (fixnum? end) (<= 0 start end (%chars-length chars)))
      (%subtext t start end)
      (%trap-in 'substring start end)))
(define r7:string-copy
  (case-lambda
    ((t) (let ((chars (%chars t 'string-copy)))
           (if (string? chars) (make-text (substring chars 0 (string-length chars))) (%subtext t 0 (%chars-length chars)))))
    ((t . range)
     (%with-range 'string-copy range (%chars-length (%chars t 'string-copy)) (lambda (start end) (%subtext t start end))))))

(define (r7:string-copy! to at from . range)
  (%check-variable to 'string-copy!)
  (%with-range 'string-copy! range (%chars-length (%chars from 'string-copy!))
    (lambda (start end)
      (if (not (and (fixnum? at) (<= 0 at (- (%chars-length (%chars to 'string-copy!)) (- end start)))))
          (%wrong 'string-copy! "so many characters do not fit at" at))
      (%text-copy! to at from start end))))

(define (r7:string-fill! t c . range)
  (%check-variable t 'string-fill!)
  (%with-range 'string-fill! range (%text-length t)
    (lambda (start end) (do ((i start (+ i 1))) ((= i end)) (r7:string-set! t i c)))))

(define r7:string-append
  (case-lambda
    ((a b)
     (let ((s (%byte-chars a %type:text)) (u (%byte-chars b %type:text)))
       (if (and s u (%short-strings? s u))
           (%short-append s u %type:text)
           (let ((x (%chars a 'string-append)) (y (%chars b 'string-append)))
             (if (and (string? x) (string? y))
                 (make-text (%string-append x y))
                 (%append-texts (list a b)))))))
    ((a b c)                            ; if they are short, to copy two of them twice is less work
     (let ((x (%chars a 'string-append)) (y (%chars b 'string-append)) (z (%chars c 'string-append)))
       (if (and (string? x) (string? y) (string? z) (< (+ (string-length y) (string-length z)) 1000))
           (make-text (%string-append x (%string-append y z)))
           (%append-texts (list a b c)))))
    (l (%append-texts l))))
(define (%append-texts l)
  (let ((r (make-text (make-string (let length ((l l) (n 0))
                                     (if (pair? l) (let ((t (car l))) (length (cdr l) (+ n (%chars-length (%chars t 'string-append))))) n))
                                   0))))
    (let copy ((l l) (at 0))
      (if (pair? l)
          (let ((n (%text-length (car l)))) (%text-copy! r at (car l) 0 n) (copy (cdr l) (+ at n)))
          r))))

(define (r7:string->vector t . range)
  (%with-range 'string->vector range (%chars-length (%chars t 'string->vector))
    (lambda (start end) (list->vector (%text->list t start end)))))
(define (r7:vector->string v . range)
  (%with-range 'vector->string range (vector-length (%vector v 'vector->string))
    (lambda (start end) (%list->text (vector->list (subvector v start end)) 'vector->string))))

;; f gets the characters at the same position of all strings, up to the end of
;; the shortest.
(define r7:string-for-each
  (case-lambda
    ((f t)
     (let ((n (%chars-length (%chars t 'string-for-each))))
       (let loop ((i 0)) (when (< i n) (f (r7:string-ref t i)) (loop (+ i 1))))))
    ((f t . more) (apply for-each f (map (lambda (t) (%all-characters t 'string-for-each)) (cons t more))))))
;; By way of a list: if a continuation of f is called again, the results of before must be unchanged.
(define r7:string-map
  (case-lambda
    ((f t)
     (let ((n (%chars-length (%chars t 'string-map))))
       (let loop ((i 0) (l '())) (if (< i n) (loop (+ i 1) (cons (f (r7:string-ref t i)) l)) (%list->text (reverse l) 'string-map)))))
    ((f t . more)
     (%list->text (apply map f (map (lambda (t) (%all-characters t 'string-map)) (cons t more))) 'string-map))))

;;; ---------------------------------------------------------------- Comparison

;; The same of a string of the core. Its padding is always zero, and its length is in the code from the start.
(define-primitive (%hash-words (s value)) value
  (let* ((p (string-object-bytes s)) (n (string-object-length s)) (end (+ p n)))
    (let loop ((p p) (h n))
      (if (< p end)
          (let ((h (* (bitwise-xor h (load p)) #x9E3779B97F4A7C5))) (loop (+ p 8) (bitwise-xor h (unsigned-shift-right h 32))))
          (word->fixnum (bitwise-and h #xFFFFFFFFFFFFFFF))))))

;; Do two texts have the same characters? 0 if one of them is no text or its characters are a vector. The padding of
;; strings is always zero, so they are equal if their headers, which have the length, and all words are.
(define-primitive (%same-texts (a value) (b value) (type value)) value
  (if (if (%record-of-type? a type) (%record-of-type? b type) #f)
      (let* ((x (text-object-chars a)) (y (text-object-chars b)) (h (string-object-header x)) (g (string-object-header y)))
        (cond ((eq? x y) #t)
              ((not (= (bitwise-and h #x1F00) #x1000)) (word->fixnum 0))
              ((= h g)                  ; so y is a string, too
               (let* ((p (string-object-bytes x)) (q (string-object-bytes y)) (end (+ p (unsigned-shift-right h 16))))
                 (let loop ((p p) (q q))
                   (cond ((>= p end) #t) ((= (load p) (load q)) (loop (+ p 8) (+ q 8))) (else #f)))))
              ((= (bitwise-and g #x1F00) #x1000) #f)
              (else (word->fixnum 0))))
      (word->fixnum 0)))
(define (%text=? a b)
  (let ((same (%same-texts a b %type:text)))
    (if (eq? same 0) (eq? 0 (%text-chars-order (%chars a 'string=?) (%chars b 'string=?))) same)))

;; A code of the text t for tables, or #f if it is no text or its characters are a vector. It takes 8 bytes at a time; as a
;; product carries nothing down, the high half is brought to the low one after each, as MurmurHash (Austin Appleby) does.
(define-primitive (%hash-text (t value) (type value)) value
  (if (and (= (bitwise-and (value->word t) 7) 2) (= (bitwise-and (text-object-header t) #x1F00) #x300) (eq? (text-object-type t) type)
           (= (bitwise-and (string-object-header (text-object-chars t)) #x1F00) #x1000))
      (%hash-words (text-object-chars t))
      #f))
;; -1, 0 or 1: by code points, a proper prefix first.
(define-primitive (%bytes-order (a value) (b value)) value
  (let* ((m (string-object-length a)) (n (string-object-length b)) (end (if (< m n) m n))
         (p (string-object-bytes a)) (q (string-object-bytes b)))
    (let loop ((i 0))
      (if (< i end)
          (let ((x (load-byte (+ p i))) (y (load-byte (+ q i))))
            (if (= x y) (loop (+ i 1)) (word->fixnum (if (< x y) -1 1))))
          (word->fixnum (if (= m n) 0 (if (< m n) -1 1)))))))
(define (%text-chars-order x y) (if (and (string? x) (string? y)) (%bytes-order x y) (%chars-order x y)))
(define (%chars-order x y)
  (let ((nx (%chars-length x)) (ny (%chars-length y)))
    (let loop ((i 0))
      (cond ((= i nx) (if (= i ny) 0 -1))
            ((= i ny) 1)
            (else
             (let ((cx (%chars-ref x i)) (cy (%chars-ref y i)))
               (cond ((eq? cx cy) (loop (+ i 1))) ((char<? cx cy) -1) (else 1))))))))

(define-macro (%define-string-comparison op)
  (let ((name (symbol-append "r7:string" op "?")) (ci (symbol-append "r7:string-ci" op "?"))
        (two (lambda (a b)
               (let ((who `',(symbol-append "string" op "?")))
                 (if (eq? op '=) `(%text=? ,a ,b) `(,op (%text-chars-order (%chars ,a ,who) (%chars ,b ,who)) 0))))))
    `(begin
       (define ,name (case-lambda ((a b) ,(two 'a 'b)) ((a . l) (%chain (lambda (a b) ,(two 'a 'b)) a l))))
       (define (,ci a . l)
         (let ((fold (lambda (t) (%fold-text t ',(symbol-append "string-ci" op "?"))))) (apply ,name (fold a) (map fold l)))))))
(%define-string-comparison =)
(%define-string-comparison <)
(%define-string-comparison >)
(%define-string-comparison <=)
(%define-string-comparison >=)

;;; ---------------------------------------------------------------- Case

;; The text t with `change' added to all bytes from low to high, or #f if not all of it is ASCII.
(define (%convert-ascii t low high change who)
  (let ((chars (%chars t who)))
    (if (and (string? chars) (%ascii-bytes? chars 0 (string-length chars)))
        (let ((r (string-copy chars)))
          (let loop ((i 0))
            (if (< i (string-length r)) (begin (%change-bytes! r i low high change) (loop (+ i 65536))) (make-text r))))
        #f)))
;; The bytes of s from i on, but at most 65536: others wait for the collector while a primitive works.
(define-primitive (%change-bytes! (s value) (i value) (low value) (high value) (change value)) void
  (let* ((start (+ (string-object-bytes s) (fixnum->word i))) (end (+ (string-object-bytes s) (string-object-length s)))
         (end (if (< (+ start 65536) end) (+ start 65536) end))
         (low (fixnum->word low)) (high (fixnum->word high)) (change (fixnum->word change)))
    (let loop ((p start))
      (when (< p end)
        (let ((b (load-byte p))) (if (and (>= b low) (<= b high)) (store-byte! p (+ b change))))
        (loop (+ p 1))))))

;; Convert the characters one by one, except those that become several.
(define (%convert-case t convert expansions who)
  (%list->text
   (append-map (lambda (c)
                 (if (%ascii? c)
                     (list (convert c))
                     (let ((l (memv (char->integer c) expansions)))
                       (if l (string->list (cadr l)) (list (convert c))))))
               (%all-characters t who))
   who))

(define (r7:string-upcase t)
  (or (%convert-ascii t 97 122 -32 'string-upcase)
      (%convert-case t r7:char-upcase (vector->list %upper-expansions) 'string-upcase)))
(define (r7:string-foldcase t) (%fold-text t 'string-foldcase))
(define (%fold-text t who)
  (or (%convert-ascii t 65 90 32 who) (%convert-case t r7:char-foldcase (vector->list %folded-expansions) who)))

;; A capital sigma that ends a word becomes a final sigma; and a capital I with a dot gets two characters.
(define (r7:string-downcase t) (or (%convert-ascii t 65 90 32 'string-downcase) (%downcase t)))
(define (%downcase t)
  (define (convert l after-letter?)
    (if (null? l)
        '()
        (let ((c (car l)))
          (define (then . new) (append new (convert (cdr l) (r7:char-alphabetic? c))))
          (cond ((eq? c #\x130) (then #\i #\x307))
                ((and (eq? c #\x3A3) after-letter? (not (and (pair? (cdr l)) (r7:char-alphabetic? (cadr l)))))
                 (then #\x3C2))
                (else (then (r7:char-downcase c)))))))
  (%list->text (convert (%all-characters t 'string-downcase) #f) 'string-downcase))

;;; ---------------------------------------------------------------- Symbols and numbers

(define (r7:symbol->string s)
  (%constant-text (%utf8->chars (if (symbol? s) (symbol-name s) (%wrong 'symbol->string "not a symbol" s)))))
(define (r7:string->symbol t)           ; string->symbol copies the name if the symbol is new
  (let ((chars (%chars t 'string->symbol)))
    (string->symbol (if (and (string? chars) (%ascii-bytes? chars 0 (string-length chars))) chars (text->utf8 t)))))
(define-macro (%define-equal name type? text)
  `(define ,(symbol-append "r7:" name)
     (case-lambda
       ((a b) (if (,type? a) (if (,type? b) (eq? a b) (%wrong ',name ,text b)) (%wrong ',name ,text a)))
       ((a . l)
        (for-each (lambda (b) (if (not (,type? b)) (%wrong ',name ,text b))) (cons a l))
        (every (lambda (b) (eq? a b)) l)))))
(%define-equal symbol=? symbol? "not a symbol")
(%define-equal boolean=? boolean? "not a boolean")

(define r7:number->string
  (case-lambda
    ((x) (if (%quick-number? x) (make-text (%number->bytes x)) (r7:number->string x 10)))
    ((x radix) (let ((radix (%radix (list radix) 'number->string x)))
                 (make-text (cond ((%complex? x) (%complex-arithmetic 'number->string x radix))
                                  ((and (or (fixnum? x) (flonum? x)) (= radix 10)) (%number->bytes x))
                                  ((or (fixnum? x) (flonum? x) (bignum? x) (ratio? x)) (exact:number->string x radix))
                                  (else (%trap 'number->string x radix))))))))
(define (r7:string->number t . radix)
  (let ((chars (%chars t 'string->number)) (radix (if (pair? radix) (%radix radix 'string->number t) 10)))
    (or (and (eq? radix 10) (string? chars) (%parse-short chars 0 (string-length chars)))
        (%parse-any-number (text->utf8 t) radix))))
