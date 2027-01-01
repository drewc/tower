;; Static data: turns the constants of a program into words of memory, laid out
;; as in docs/VALUES.md. Shared by all back ends with that layout.
;;
;; There are several arrays, so that the garbage collector need not look at all of them:
;;   data     pairs and vectors from the program, which can be changed: may refer to the heap
;;   symbols  symbols, nothing else: only their values, the global variables, can refer to the heap
;;   names    strings and numbers
;;   info     what nobody can change: descriptions of procedures, and closures without variables
;; Each is a sequence of words, and each of these one of:
;;   (raw high low)            64 bits, as two 32-bit halves
;;   (pointer index tag array) the address of word `index` of that array, plus tag
;;   (code label)              the code address of a procedure
;; In a module they have the number 0, and `data' and `info' refer to symbols that are found when it is loaded. The library has new arrays for
;; each of its pieces, numbered from 1: see docs/RUNTIME.md. What is there already is not made again. (WebAssembly has one array for all: `one?'.)

(define-record array name piece words size places)     ; places: index -> named, see place-c; or symbol
(define-record image data symbols-array names info arrays piece symbols strings closures statics)       ; piece: the number of the last one

(define image-texts '())                  ; (the pointer to a text's record . the pointer to its bytes), for src/wasm-pack.scm
(define (new-image statics for-module? . one?)
  (set! image-texts '())
  (let* ((t (make-table)) (data (new-array 'data 0)) (one? (and (pair? one?) (car one?)))
         (img (make-image data data data data (if one? (list data) '()) (if (and for-module? (not one?)) -1 0) (make-table) (make-table) (make-table) t)))
    (for-each (lambda (s) (table-set! t (car s) (cdr s))) statics)
    (if (not one?) (new-piece! img))
    img))
(define (image-of-module? img) (= (image-piece img) 0))
(define (new-array name piece) (make-array name piece (make-vector 64 #f) 0 (make-table)))
(define (new-piece! img)
  (define (new! name)
    (let ((a (new-array name (image-piece img)))) (set-image-arrays! img (cons a (image-arrays img))) a))
  (set-image-piece! img (+ (image-piece img) 1))
  (set-image-data! img (new! 'data))
  (set-image-symbols-array! img (new! 'symbols))
  (set-image-names! img (new! 'names))
  (set-image-info! img (new! 'info)))

;; --cold for WebAssembly: where the objects of an array begin, the last one first, so that each can go to one file or the other. #f: not noted.
(define image-noted-array #f)
(define image-starts '())

;; Reserve n words; returns the index of the first.
(define (array-allocate! a n)
  (let* ((start (array-size a)) (end (+ start n)))
    (let grow ()
      (if (> end (vector-length (array-words a)))
          (begin (set-array-words! a (vector-grow (array-words a) (* 2 (vector-length (array-words a)))))
                 (grow))))
    (set-array-size! a end)
    (if (eq? a image-noted-array) (set! image-starts (cons start image-starts)))
    start))
(define (array-put! a i w) (vector-set! (array-words a) i w))
(define (pointer-to a index tag) (list 'pointer index tag a))

(define (raw high low) (list 'raw high low))
(define (header-word kind count)
  (raw (shift-right count 16) (bitwise-or (shift-left (bitwise-and count 65535) 16) (shift-left kind 8) 13)))
(define (constant-word byte) (raw 0 byte))
(define (fixnum-word n) (raw (bitwise-and (shift-right n 29) #xFFFFFFFF) (shift-left (bitwise-and n #x1FFFFFFF) 3)))

(define false-word (constant-word #x05))
(define true-word (constant-word #x15))
(define nil-word (constant-word #x25))
(define void-word (constant-word #x35))
(define eof-word (constant-word #x45))
(define unbound-word (constant-word #x55))
(define clauses-word (constant-word #x75))

;; The word representing any constant, adding what it points to to the image: pairs and
;; vectors to the array a.
(define (image-constant! img a d)
  (cond ((pair? d) (image-list! img a d))
        ((vector? d) (image-object! a 2 (map (lambda (e) (image-constant! img a e)) (vector->list d))))
        ((fixnum? d) (fixnum-word d))
        ((eq? d #f) false-word)
        ((eq? d #t) true-word)
        ((null? d) nil-word)
        ((eq? d (void)) void-word)
        ((eq? d (eof-object)) eof-word)
        ((char? d) (raw (shift-right (char->integer d) 24)
                        (bitwise-or (shift-left (bitwise-and (char->integer d) #xFFFFFF) 8) #x85)))
        ((%special? d) (raw 0 (bitwise-or (shift-left (%special-number d) 8) #xA5)))
        ((flonum? d) (flonum-word img d))
        ((symbol? d)
         (cond ((eq? a image-described-array) (image-described-word! img d))
               (else (if image-names-later? (table-set! image-mentioned d #t)) (image-symbol! img d))))
        ((string? d) (if (and image-described-strings (eq? a image-described-array)) (image-described-string! img a d) (image-string! img d)))
        ((or (bignum? d) (ratio? d)) (image-number! img d))
        ((%flcomplex? d) (image-object! (image-names img) 21 (map (lambda (x) (raw (flonum-high x) (flonum-low x))) (list (%flreal d) (%flimag d)))))
        (else (image-other-constant img a d))))
;; What the front end can make static data of besides: see %static-constant in r7rs-compile.scm.
(define image-other-constant (lambda (img a d) (error "cannot put this in static data" d)))

;; WebAssembly, with the descriptions in a file of their own: their strings are in their array, a, not among those of the program.
(define image-described-strings #f)     ; then a table: string -> its word
(define (image-described-string! img a s)
  (or (table-ref image-described-strings s #f)
      (let* ((before (image-names img)) (word (begin (set-image-names! img a) (image-new-string! img s))))
        (set-image-names! img before)
        (table-set! image-described-strings s word)
        word)))

(define (image-object! a kind words)     ; words: a list; may only be called with finished words
  (let ((start (array-allocate! a (+ 1 (length words)))))
    (array-put! a start (header-word kind (length words)))
    (let loop ((i (+ start 1)) (l words))
      (if (pair? l) (begin (array-put! a i (car l)) (loop (+ i 1) (cdr l)))))
    (pointer-to a start 2)))

(define (image-list! img a d)            ; iterative along the list
  (let ((first (array-allocate! a 2)))
    (let loop ((at first) (d d))
      (array-put! a at (image-constant! img a (car d)))
      (if (pair? (cdr d))
          (let ((next (array-allocate! a 2)))
            (array-put! a (+ at 1) (pointer-to a next 1))
            (loop next (cdr d)))
          (array-put! a (+ at 1) (image-constant! img a (cdr d)))))
    (pointer-to a first 1)))

(define (image-string! img s)
  (or (table-ref (image-strings img) s #f)
      (let ((result (image-new-string! img s)))
        (table-set! (image-strings img) s result)
        result)))
(define (image-new-string! img s)        ; one that no other object refers to
      (let* ((n (string-length s)) (words (quotient (+ n 7) 8)) (a (image-names img))
             (start (array-allocate! a (+ 1 words))) (result (pointer-to a start 2)))
        (define (half i)                 ; 4 bytes, little endian
          (let loop ((k 3) (acc 0))
            (if (< k 0) acc
                (loop (- k 1) (+ (* acc 256) (if (< (+ i k) n) (byte-ref s (+ i k)) 0))))))
        (array-put! a start (header-word 16 n))
        (let loop ((w 0))
          (if (< w words)
              (begin (array-put! a (+ start 1 w) (raw (half (+ (* 8 w) 4)) (half (* 8 w)))) (loop (+ w 1)))))
        result))

;; [header][value][name][hash]. The value is a procedure's closure if the name is one of `statics', but only in
;; a module: elsewhere it is stored when the program starts, see `bind-variable!' in backend-c.scm.
;; WebAssembly with --no-eval: a symbol that only stands for a global variable needs no name, as nothing can ask
;; for it by one. Who names a symbol as a value is noted, and names are given at the end (see backend-wasm.scm).
(define image-names-later? #f)
(define image-mentioned (make-table))
(define image-unnamed '())              ; ((symbol array . start) ...), the symbols that wait for their name
;; WebAssembly: a symbol that only descriptions name is no symbol of the image, but a string, from which the program makes the symbol when it
;; starts (see _start in wasm-runtime.scm). Until the end it is not known which these are, so a description gets a word whose place is set then.
(define image-described-array #f)       ; where descriptions are, if so
(define image-described (make-table))   ; symbol -> that word
(define image-described-symbols '())    ; its keys, latest first: tables have no order
(define (image-described-word! img s)
  (or (table-ref image-described s #f)
      (let ((word (pointer-to (image-data img) 0 2)))
        (table-set! image-described s word)
        (set! image-described-symbols (cons s image-described-symbols))
        word)))

(define (image-symbol! img s)
  (or (table-ref (image-symbols img) s #f)
      (let* ((a (image-symbols-array img)) (start (array-allocate! a 4)) (result (pointer-to a start 2)))
        (table-set! (image-symbols img) s result)
        (if (not (image-of-module? img)) (table-set! (array-places a) start s))
        (array-put! a start (header-word 4 3))
        (array-put! a (+ start 1)
                    (let ((label (and (image-of-module? img) (table-ref (image-statics img) s #f))))
                      (if label (image-closure! img label) unbound-word)))
        (array-put! a (+ start 2) (if image-names-later?
                                      (begin (set! image-unnamed (cons (cons* s a start) image-unnamed)) (fixnum-word 0))
                                      (image-string! img (symbol-name s))))
        (array-put! a (+ start 3) (fixnum-word (symbol-hash s)))
        result)))

;; The closure of a procedure without free variables. For one with clauses see CLOSURE_CODE in runtime/c/word.h.
(define array-of-closures #f)            ; if they are not to be in `info': for WebAssembly
(define (image-closure! img label)
  (or (table-ref (image-closures img) label #f)
      (let ((c (image-object! (or array-of-closures (image-info img)) (closure-kind (taken-by label)) (closure-words label))))
        (table-set! (image-closures img) label c)
        c)))

;; Integers of any size, and ratios: see docs/NUMBERS.md.
(define (image-number! img d)
  (if (ratio? d)
      (image-object! (image-names img) 7 (map (lambda (n) (image-constant! img #f n)) (list (%numerator d) (%denominator d))))
      (image-object! (image-names img) (if (%negative-bignum? d) 19 18)
                     (map (lambda (i) (fixnum-word (%digit-ref d i))) (iota (%digit-count d))))))

;; Doubles whose exponent can serve as tag fit in a word, others get a box.
(define (flonum-word img d)
  (let* ((high (flonum-high d)) (low (flonum-low d)) (top (bitwise-and (shift-right high 28) 7)))
    (if (memq top '(0 3 4))
        (let ((high (+ high #x30000000)))
          (raw (bitwise-or (bitwise-and (shift-left high 4) #xFFFFFFFF) (shift-right low 28))
               (bitwise-or (bitwise-and (shift-left low 4) #xFFFFFFFF) (shift-right high 28))))
        (image-object! (image-names img) 17 (list (raw high low))))))
