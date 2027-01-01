;; Static strings and the names of static symbols are not in a program for WebAssembly as they are in memory: of each, the file has its
;; length and its characters, and where it goes, and one loop writes the header, the record and the pointers when the file is loaded ($unpack in
;; src/wasm-runtime.scm). The addresses are those of the image, so code has them as constants, as before. That is half the bytes of such a
;; file after brotli. Of what is written this way:
;;   a text     its bytes and its record, of 2 or 3 words: [header][type][bytes][#t, if it is a constant]
;;   a symbol   its name and its record: [header][unbound][name][0]; one that already has a value stays as it is
;; Zeros stay in their places, which the data segments leave out.
;;
;; A file's run is in a buffer behind the data, which the collector never looks at: 8 words of 32 bits, the count, the type of texts, and
;; where each of five streams goes on (kinds, gaps of the bytes, gaps of the records, lengths, characters), then the streams. The numbers are
;; LEB128; a gap is in words, signed (zigzag). The first file unpacks its run in _start; the cold file, in its start function, so that nothing
;; can run between its data and the loop, and the buffer can be the same.

(define (wasm-pack? ) (not (or wasm-with-modules? wasm-side-module)))
(define wasm-packed-runs (vector))       ; of each file but the first: its run, or #f
(define wasm-packed-address 0)           ; where all runs go

;; The run of the entries l, to be at address `at': a string. Zeros take their places in s, the data.
(define (wasm-pack-run s type l at)
  (define streams (map (lambda (i) (wasm-new-bytes)) (iota 5)))
  (define (signed n) (if (< n 0) (- (* -2 n) 1) (* 2 n)))
  (define (length-of bytes)              ; the header of bytes has their number above its 16 lowest bits
    (+ (byte-ref s (+ bytes 2)) (* 256 (byte-ref s (+ bytes 3))) (* 65536 (byte-ref s (+ bytes 4))) (* 16777216 (byte-ref s (+ bytes 5)))))
  (define (clear! from to) (let loop ((i from)) (when (< i to) (byte-set! s i 0) (loop (+ i 1)))))
  (let loop ((l (sort l (lambda (a b) (< (vector-ref a 2) (vector-ref b 2))))) (cursor 0) (symbol 0))
    (if (pair? l)
        (let* ((e (car l)) (kind (vector-ref e 0)) (record (vector-ref e 1)) (bytes (vector-ref e 2))
               (n (length-of bytes)) (end (+ bytes 8 (* 8 (quotient (+ n 7) 8))))
               (record-end (+ record (case kind ((0) 24) (else 32)))))
          (wasm-put-unsigned! (list-ref streams 0) kind)
          (wasm-put-unsigned! (list-ref streams 1) (signed (quotient (- bytes cursor) 8)))
          (wasm-put-unsigned! (list-ref streams 2) (signed (quotient (- record (if (= kind 2) symbol end)) 8)))
          (wasm-put-unsigned! (list-ref streams 3) n)
          (let copy ((i 0)) (when (< i n) (wasm-put-byte! (list-ref streams 4) (byte-ref s (+ bytes 8 i))) (copy (+ i 1))))
          (clear! bytes end) (clear! record record-end)
          (loop (cdr l) end (if (= kind 2) record-end symbol)))))
  (let ((out (wasm-new-bytes)))
    (define (put32! n) (let loop ((i 0) (n n)) (when (< i 4) (wasm-put-byte! out (bitwise-and n 255)) (loop (+ i 1) (quotient n 256)))))
    (put32! (length l)) (put32! (or type 0))
    (let loop ((streams streams) (from (+ at 32)) (k 0))
      (if (< k 5)
          (begin (put32! from) (loop (cdr streams) (+ from (wasm-bytes-fill (car streams))) (+ k 1)))))
    (put32! 0)
    (for-each (lambda (b) (wasm-put-bytes! out b)) streams)
    (let pad () (when (not (= 0 (remainder (wasm-bytes-fill out) 8))) (wasm-put-byte! out 0) (pad)))
    (substring (wasm-bytes-string out) 0 (wasm-bytes-fill out))))

;; Takes them out of data, appends the run of the first file and room for that of the cold one. Returns the address of the run, 0 for none.
;; cold: the ranges of words of data that move to other files, ((first end . file) ...).
(define (wasm-pack! data symbols cold)
  (define s (wasm-bytes-string data))
  (define (u32 at) (+ (byte-ref s at) (* 256 (byte-ref s (+ at 1))) (* 65536 (byte-ref s (+ at 2))) (* 16777216 (byte-ref s (+ at 3)))))
  (define (word at) (+ (u32 at) (* 4294967296 (u32 (+ at 4)))))
  (define (pointer at) (- (word at) 2 wasm-base))        ; where the word at `at' points to
  (define (file at) (let ((r (find (lambda (r) (and (>= at (* 8 (car r))) (< at (* 8 (cadr r))))) cold))) (if r (cddr r) 0)))
  (define files (+ 1 (apply max 0 (map cddr cold))))
  (define taken (make-table))            ; the offsets of bytes that have their entry
  (define type #f)
  (define entries (make-vector files '()))      ; of each file: #(kind record bytes)
  (define (add! kind record bytes)
    (if (and (>= bytes 0) (< bytes (string-length s)) (= (byte-ref s bytes) 13) (= (byte-ref s (+ bytes 1)) 16)
             (not (table-ref taken bytes #f)) (= (file record) (file bytes)))
        (begin (table-set! taken bytes #t)
               (vector-set! entries (file record) (cons (vector kind record bytes) (vector-ref entries (file record)))))))
  (for-each (lambda (text)               ; (the pointer to the record . the pointer to the bytes)
              (let* ((record (* 8 (cadr (car text)))) (bytes (* 8 (cadr (cdr text)))) (constant? (= (word record) #x3030D)))
                (if (and (or constant? (= (word record) #x2030D)) (= (pointer (+ record 16)) bytes)
                         (or (not constant?) (= (word (+ record 24)) #x15))
                         (or (not type) (= type (word (+ record 8)))))
                    (begin (set! type (word (+ record 8)))
                           (add! (if constant? 1 0) record bytes)))))
            image-texts)
  (for-each (lambda (w)
              (let ((record (* 8 (cadr w))))
                (if (and (= (word record) #x3040D) (= (word (+ record 8)) #x55) (= (word (+ record 24)) 0) (= (bitwise-and (word (+ record 16)) 7) 2))
                    (add! 2 record (pointer (+ record 16))))))
            symbols)
  (set! wasm-packed-runs (make-vector files #f))
  (if (every null? (vector->list entries)) 0
      (let* ((offset (wasm-bytes-fill data)) (at (+ wasm-base offset))
             (runs (map (lambda (l) (and (pair? l) (wasm-pack-run s type l at))) (vector->list entries)))
             (first (or (car runs) (wasm-pack-run s type '() at)))
             (room (apply max (map (lambda (r) (if r (string-length r) 0)) (cons first (cdr runs))))))
        (set! wasm-packed-address at)
        (let loop ((l (cdr runs)) (n 1)) (when (pair? l) (vector-set! wasm-packed-runs n (car l)) (loop (cdr l) (+ n 1))))
        (let loop ((i 0)) (when (< i (string-length first)) (wasm-put-byte! data (byte-ref first i)) (loop (+ i 1))))
        (let loop ((i (string-length first))) (when (< i room) (wasm-put-byte! data 0) (loop (+ i 1))))
        at)))
