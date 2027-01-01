;; Side modules: a program in WebAssembly loads more of itself. docs/SIDE-MODULES.md is the design.
;;
;; A program that modules can be loaded into (--with-modules) exports its memory, its table of functions, the globals and all
;; functions of the runtime, and keeps all of the library. A module (--base program.wasm) imports them. It does not know any address
;; of the program, nor of another module: so it is one file for all programs with the same interface.
;;
;; A module's static data are put where the program's `$place' says, and its functions into new slots of the table. Both are
;; imported globals, which cost nothing in hot code. What is left to do is done by its function `_load', which it exports:
;; it adds these addresses to its data, looks up its symbols, tells the collector about its data and the debugger about its code,
;; and returns the closure that runs its top-level forms. The lists of places that it goes through are kept as differences from the place
;; before: they are long, and so compress to a tenth.

;; ---- The program -----------------------------------------------------------------------------------------------------

(define wasm-program-assigned '())           ; variables that the program assigns after their definition: a module may not take them
(define wasm-program-libraries '())          ; ((name . hash) ...): the libraries that it contains, and what was in them
(define wasm-program-own-names '())              ; what it defines itself, but names with a #: a module may not take these by accident

(define (wasm-runtime-names)                     ; what is for js bodies only if the program has some
  (remove (let ((of-js (if (not (js-bridged?)) (map car (js-runtime-functions)) '()))) (lambda (name) (memq name of-js)))
          (delete-duplicates (append (map car wasm-runtime) (map (lambda (p) (symbol-append '$ (car p))) runtime-procedures)))))
(define (wasm-keep-all-runtime!) (for-each wasm-runtime-function (wasm-runtime-names)))

;; What a module is compiled for, and only fits: the compiler and Tower's library, the globals and functions of the runtime, the
;; program's libraries, and what it assigns. Not what else the program does: so modules need not be compiled again when that changes.
(define (wasm-interface-hash)
  (content-hash (with-output-to-string
                 (lambda ()
                   (write (list (read-file (string-append library-directory "../build/version"))
                                (map (lambda (g) (list (car g) (cadr g))) wasm-globals)
                                (map (lambda (name) (wasm-function-signature (wasm-runtime-function name))) (wasm-runtime-names))
                                (list wasm-more-base wasm-base wasm-modules-table)
                                wasm-program-assigned wasm-program-libraries wasm-program-own-names))))))
;; (name . number of parameters) of the procedures of the library that have code here: modules call them as what they import.
(define (wasm-exported-entries)
  (map (lambda (name) (cons name (table-ref wasm-parameter-counts name #f)))
       (filter (lambda (name) (and (table-ref wasm-entries name #f) (table-ref wasm-parameter-counts name #f))) wasm-library-entries)))
(define (wasm-program-exports)
  (append (map (lambda (e) (list (string-append "entry:" (symbol->string (car e))) 0 (wasm-function-index (wasm-entry-function (car e))))) (wasm-exported-entries))
          (list (list "memory" 2 0) (list "funcref" 1 0))
          (map (lambda (g i) (list (symbol->string (car g)) 3 i)) wasm-globals (iota (length wasm-globals)))
          (map (lambda (name) (list (symbol->string name) 0 (wasm-function-index (wasm-runtime-function name)))) (wasm-runtime-names))))
(define (wasm-program-sections)
  (define interface
    (with-output-to-string
     (lambda () (write (append (list 'tower-base (wasm-interface-hash) wasm-program-assigned wasm-program-libraries wasm-program-own-names
                                     (map (lambda (e) (cons (symbol->string (car e)) (cdr e))) (wasm-exported-entries))
                                     (and (pair? names-to-keep) (map symbol->string names-to-keep))))))))
  (list (cons "tower" interface)))

;; The section "tower" of a program, as a datum. Names of entries are strings: one may start with ##.
(define (wasm-read-interface path)
  (define bytes (read-file path))
  (define position 8)
  (define (byte!) (let ((b (byte-ref bytes position))) (set! position (+ position 1)) b))
  (define (number!) (let ((b (byte!))) (if (< b 128) b (+ (- b 128) (* 128 (number!))))))
  (let loop ()
    (if (>= position (string-length bytes)) (error "not a program that modules can be loaded into (--with-modules):" path))
    (let* ((id (byte!)) (size (number!)) (end (+ position size)))
      (if (and (= id 0) (let ((n (number!))) (let ((name (substring bytes position (+ position n)))) (set! position (+ position n)) (string=? name "tower"))))
          (let ((l (cdr (read (open-input-string (substring bytes position end))))))
            l)
          (begin (set! position end) (loop))))))

;; ---- A module ------------------------------------------------------------------------------------------------------------

(define wasm-module-imports '())             ; functions of the program that it calls, the last one first
(define wasm-module-symbols (make-table))    ; index of a symbol in the data -> the number of its global
(define wasm-module-symbol-list '())         ; those indices, the last one first
(define wasm-module-interface #f)            ; the program's: (hash assigned libraries names)

(define (wasm-new-import name signature)
  (let ((f (make-wasm-function name signature #f #f #f)))
    (set! wasm-module-imports (cons f wasm-module-imports))
    f))
(define (wasm-start-side-module!)
  (set! wasm-late-calls '()) (set! wasm-slot-count 0)        ; slots are counted from where the loader puts them
  (set! wasm-module-imports '()) (set! wasm-module-symbols (make-table)) (set! wasm-module-symbol-list '())
  (set! wasm-globals (append wasm-globals '((data-base i 0 #f) (data64 L 0 #f) (table-base i 0 #f) (code64 L 0 #f) (blame L 0 #t)))))

;; Trees for what a module does not know when it is compiled.
(define (wasm-code-word tree n) (if wasm-side-module `(i64.add (global.get code64) (l ,n)) tree))        ; n: 8 * slot, plus the tag in frames
(define (wasm-module-description n) `(i64.add (global.get blame) (l ,(* 256 n))))
(define (wasm-symbol-at? array index tag) (and (= tag 2) (equal? (vector-ref (array-words array) index) (header-word 4 3))))
(define (wasm-module-symbol index)           ; the address of the symbol that is there in our data, or in its place
  `(global.get ,(or (table-ref wasm-module-symbols index #f)
                    (let ((g (+ (length wasm-globals) (table-count wasm-module-symbols))))
                      (table-set! wasm-module-symbols index g)
                      (set! wasm-module-symbol-list (cons index wasm-module-symbol-list))
                      g))))
(define (wasm-module-pointer index tag array)
  (cond ((eq? array wasm-info) (error "WebAssembly: code cannot point to a description"))
        ((wasm-symbol-at? array index tag) `(i64.extend_i32_u (i32.add ,(wasm-module-symbol index) (i ,tag))))
        (else `(i64.add (global.get data64) (l ,(+ (* 8 index) tag))))))

;; The data: what the program's has, then descriptions and the code table, and what `_load' works with: where addresses of the
;; data are (u32 each), where words of slots are, where pointers to symbols are and which (two u32), and where the symbols'
;; addresses are put.
(define (wasm-finish-side-module! port)
  (define data-array (image-data c-image))
  (define main (image-closure! c-image '%main))
  (define data (wasm-new-bytes))
  (define pointers '())                 ; byte positions
  (define codes '())
  (define symbol-uses '())              ; (position . index of the symbol)
  (define (array->list a) (let loop ((i (- (array-size a) 1)) (l '())) (if (< i 0) l (loop (- i 1) (cons (vector-ref (array-words a) i) l)))))
  (define (entry-of w)                  ; of a word of the image: a slot is found, which may give more to do
    (match w
      (('code label) (list 'slot (wasm-closure-code-slot label)))
      (('other-code label) (list 'slot (wasm-slot-of (wasm-general-function label))))
      (_ w)))
  (define (drain!) (when (pair? wasm-todo) (let ((write! (car wasm-todo))) (set! wasm-todo (cdr wasm-todo)) (write!) (drain!))))
  (define entries
    (let again ()
      (drain!)
      (let* ((size (array-size data-array)) (l (map entry-of (array->list data-array))))
        (if (and (null? wasm-todo) (= size (array-size data-array))) l (again)))))
  (define infos (array->list wasm-info))
  (define info-offset (* 8 (length entries)))
  (define (offset-of array index tag) (+ (if (eq? array wasm-info) info-offset 0) (* 8 index) tag))
  (define (put-entry! w)
    (define position (wasm-bytes-fill data))
    (match w
      (('raw high low) (wasm-put-word! data high low))
      (('slot n) (set! codes (cons position codes)) (wasm-put-word! data 0 (* 8 n)))
      (('pointer index tag array)
       (if (and (not (eq? array wasm-info)) (wasm-symbol-at? array index tag))
           (begin (wasm-module-symbol index) (set! symbol-uses (cons (cons position index) symbol-uses)) (wasm-put-word! data 0 0))
           (begin (set! pointers (cons position pointers)) (wasm-put-word! data 0 (offset-of array index tag)))))))
  (for-each put-entry! entries)
  (for-each put-entry! infos)
  (for-each (lambda (s) (wasm-module-symbol (cadr s))) (map cdr (table->list (image-symbols c-image))))       ; those that nobody mentions, too
  (let ((code-table-offset (wasm-bytes-fill data)) (rows (wasm-code-table-rows)))
    (define (half word)                 ; of a row, at the current position plus `at'
      (lambda (at)
        (match word
          (('pointer index tag array) (set! pointers (cons (+ (wasm-bytes-fill data) at) pointers)) (offset-of array index tag))
          (('raw _ low) low)
          (_ 0))))
    (for-each (lambda (r)
                (cond ((not r) (wasm-put-word! data 0 0))
                      ((eq? (car r) 1) (wasm-put-word! data 0 1))
                      (else (let* ((description ((half (car r)) 0)) (names ((half (cdr r)) 4))) (wasm-put-word! data names description)))))
              (vector->list rows))
    (let* ((symbols (reverse wasm-module-symbol-list))
           (numbers (let ((t (make-table))) (for-each (lambda (index k) (table-set! t index k)) symbols (iota (length symbols))) t))
           (pointers-offset (wasm-bytes-fill data))
           (codes-offset (+ pointers-offset (* 4 (length pointers))))
           (uses-offset (+ codes-offset (* 4 (length codes))))
           (linked-offset (+ uses-offset (* 8 (length symbol-uses))))
           (words (append (wasm-differences (reverse pointers) 0) (wasm-differences (reverse codes) 0)
                          (let ((uses (reverse symbol-uses)))     ; where a symbol is used, and which: the two in turns
                            (let both ((at (wasm-differences (map car uses) 0))
                                       (of (wasm-differences (map (lambda (u) (+ linked-offset (* 4 (table-ref numbers (cdr u) #f)))) uses) 0)))
                              (if (null? at) '() (cons (car at) (cons (car of) (both (cdr at) (cdr of)))))))
                          (wasm-differences (map (lambda (index) (* 8 index)) symbols) 0))))       ; where the symbols are; then their addresses
      (let loop ((l words))
        (when (pair? l)
          (wasm-put-word! data (if (pair? (cdr l)) (cadr l) 0) (car l))
          (loop (if (pair? (cdr l)) (cddr l) '()))))
      (wasm-write-module! port data
                     (list (length entries) (vector-length rows) code-table-offset (+ (* 8 (cadr main)) 2) info-offset
                           pointers-offset (length pointers) codes-offset (length codes) uses-offset (length symbol-uses) linked-offset
                           (length symbols))))))

;; Each number less the one before it, as 32 bits.
(define (wasm-differences l before)
  (if (null? l) '() (cons (bitwise-and (- (car l) before) #xffffffff) (wasm-differences (cdr l) (car l)))))

;; The function `_load', and all the rest of the module. layout: the list above.
(define (wasm-write-module! port data layout)
  (define data-words (list-ref layout 0))
  (define slot-count (list-ref layout 1))
  (define code-table-offset (list-ref layout 2))
  (define main-offset (list-ref layout 3))
  (define info-offset (list-ref layout 4))
  (define pointers-offset (list-ref layout 5))
  (define pointer-count (list-ref layout 6))
  (define codes-offset (list-ref layout 7))
  (define code-count (list-ref layout 8))
  (define uses-offset (list-ref layout 9))
  (define use-count (list-ref layout 10))
  (define linked-offset (list-ref layout 11))
  (define symbol-count (list-ref layout 12))
  (define load (wasm-new-function "_load" ">L"))
  (define (data-at offset) `(i32.add (global.get data-base) (i ,offset)))
  (define (over offset count size statements)      ; i goes through a list of the data
    (let ((done (list 'done)) (again (list 'again)))
      `((set i ,(data-at offset))
        (set end (i32.add i (i ,(* size count))))
        (block ,done (loop ,again
          (if (i32.ge_u i end) ((br ,done)))
          ,@statements
          (set i (i32.add i (i ,size)))
          (br ,again))))))
  (define (add-to offset count what)    ; to each u32 whose position is in the list
    (cons '(set p (global.get data-base))
          (over offset count 4 `((set p (i32.add p (i32.load 0 i)))
                                 (i32.store 0 p (i32.add (i32.load 0 p) ,what))))))
  (define statements
    `((global.set blame (i64.add (i64.shl (i64.extend_i32_u (i32.shr_u (i32.sub ,(data-at info-offset) (global.get descriptions)) (i 3))) (l 8)) (l #xB5)))
      ,@(add-to pointers-offset pointer-count '(global.get data-base))
      ,@(add-to codes-offset code-count '(i32.shl (global.get table-base) (i 3)))
      ;; The symbols; then what points to them. A global can only be set by its number, so that is one instruction for each.
      (set q (global.get data-base))
      ,@(over linked-offset symbol-count 4
              `((set q (i32.add q (i32.load 0 i)))
                (i32.store 0 i (call $link-symbol q))))
      ,@(map (lambda (k) `(global.set ,(+ (length wasm-globals) k) (i32.load ,(+ linked-offset (* 4 k)) (global.get data-base))))
             (iota symbol-count))
      (set p (global.get data-base))
      (set q (global.get data-base))
      ,@(over uses-offset use-count 8
              `((set p (i32.add p (i32.load 0 i)))
                (set q (i32.add q (i32.load 4 i)))
                (i32.store 0 p (i32.add (i32.load 0 q) (i 2)))))
      (call $register-module (global.get data-base) ,(data-at (* 8 data-words)) (global.get table-base) (i ,slot-count) ,(data-at code-table-offset))
      (return (i64.extend_i32_u ,(data-at main-offset)))))
  (wasm-define-function! load '(i i i i) '(i end p q) statements)
  (let ((imported (reverse wasm-module-imports)) (defined (reverse wasm-functions))
        (given (list-tail wasm-globals (- (length wasm-globals) 5))) (runtime (list-head wasm-globals (- (length wasm-globals) 5))))
    (wasm-number-functions! imported defined)
    (wasm-write-sections port
      (append (list (list "base" "memory" 2 #f) (list "base" "funcref" 1 #f))
              (map (lambda (g) (list "base" (symbol->string (car g)) 3 (list (cadr g) #t))) runtime)
              (map (lambda (g) (list "module" (symbol->string (car g)) 3 (list (cadr g) #f))) (list-head given 4))
              (map (lambda (f)
                     (let ((place (wasm-import-place (string->symbol (wasm-function-name f)))))    ; a js body: from where the program has it
                       (list (if place (car place) "base") (if place (cdr place) (wasm-function-name f)) 0 (wasm-function-signature f))))
                   imported))
      defined #f #f
      (cons (list 'blame 'L 0 #t) (map (lambda (k) (list #f 'i 0 #t)) (iota symbol-count)))
      (list (list "_load" 0 (wasm-function-index load)))
      (list 'global (wasm-global-index 'table-base)) (reverse wasm-slots)
      (list 'global (wasm-global-index 'data-base)) data
      (list (cons "tower" (with-output-to-string
                           ;; A module with a .js of its own says so: it need not import from it, as when it only gives the program's bodies its texts.
                           (lambda () (write (append (list 'tower-module (car wasm-module-interface) (wasm-bytes-fill data) slot-count)
                                                     (if (js-writes-file?) (list (js-module-name)) '()))))))
            (cons "needs" (string-append* (map (lambda (name) (string-append (symbol->string name) "\n")) wasm-module-needs)))))))
