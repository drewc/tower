;; The back end for WebAssembly: IR -> the bytes of a module, by wasm.scm. No C compiler, no assembler and no linker takes part.
;;
;; It has the shape of the back end for C. A procedure becomes several functions ("segments") that tail-call each other: one for its
;; entry, one for each place a call returns to, and one for each loop or join point that is reached from another segment.
;; Frames are on our own stack, in memory, and look like those of runtime/c: so continuations are what they are there.
;; Values are the same words, too (docs/VALUES.md); only a code address is a number in the table of functions, 8 * n, plus the tag in frames.
;;
;; What differs: any number of arguments are parameters, if the procedure is known or says that it takes so many; and the variables of
;; a loop or join, too, doubles as doubles. Where neither is the case, arguments are in memory, `more', and the number of them in argc.
;;
;; The analysis is that of the C back end: where tests for space are (`place-tests', `segment-cost'), what is live, and how closures look.
;; If such a test fails, the arguments of the function are saved in a frame, and it starts again after the collection: `wasm-retry-function'.
;; Nothing may have happened before it. A loop that tests jumps to a function of its own to do so.

(define wasm? #f)                        ; --wasm: this is the back end

;; ---- Functions ------------------------------------------------------------------------------------------

(define wasm-entries (make-table))       ; label of a procedure -> function, with the arguments as parameters
(define wasm-general (make-table))       ; the same, for calls with the arguments in `more'
(define wasm-named (make-table))         ; name -> function: of the runtime, and low-level procedures
(define wasm-runtime '())                ; ((name parameters result variables . statements) ...)
(define wasm-todo '())                   ; what remains to be written: procedures without arguments
(define missing-in-wasm '())             ; names, for a note to the user
(define wasm-rest-labels (make-table))        ; label -> does it have a rest parameter?
(define wasm-parameter-counts (make-table))   ; label -> number of parameters, with that

(define (wasm-later! f) (set! wasm-todo (cons f wasm-todo)))
(define (wasm-procedure-signature n) (string-append "iiL" (make-string n 76) ">"))         ; sp hp self argument ...

(define (wasm-entry-function label)
  (or (table-ref wasm-entries label #f)
      (and wasm-side-module (table-ref wasm-base-entries label #f)      ; the program's: imported; WebAssembly checks that it takes as many
           (let ((f (wasm-new-import (string-append "entry:" (symbol->string label)) (wasm-procedure-signature (table-ref wasm-base-entries label #f)))))
             (table-set! wasm-entries label f)
             f))
      (if (table-has? wasm-parameter-counts label)
          (let ((f (wasm-new-function (symbol->string label) (wasm-procedure-signature (table-ref wasm-parameter-counts label #f)))))
            (table-set! wasm-entries label f)
            f)
          (wasm-runtime-function (symbol-append '$ label)))))
;; What the runtime does not have yet ends the program when it is called, and not when it is compiled: the library mentions more than a program uses.
(define (wasm-runtime-function name)
  (or (table-ref wasm-named name #f)
      (and wasm-side-module (assq name (js-imports))          ; a body in the program's .js, which a module's code asks for as the program does
           (let ((f (wasm-new-import (symbol->string name) (cdr (assq name (js-imports))))))
             (table-set! wasm-named name f)
             f))
      (let* ((e (assq name wasm-runtime)) (label (string->symbol (substring (symbol->string name) 1 (string-length (symbol->string name))))) (known (assq label runtime-procedures))
             ;; A module compiles the procedures that call its own bodies with calls-back; the others it has from the program.
             (imported? (and wasm-side-module (not (memq name (js-starting-functions)))))
             (f ((if imported? wasm-new-import wasm-new-function) (symbol->string name)
                              (cond (e (string-append (list->string (map (lambda (p) (string-ref (symbol->string (cadr p)) 0)) (cadr e))) ">" (caddr e)))
                                    (known (wasm-procedure-signature (cadr known)))
                                    (else (error "not in the runtime for WebAssembly:" name))))))
        (table-set! wasm-named name f)
        (if (not imported?) (wasm-later! (lambda ()                              ; else it is the program's
                  (set! wasm-asm-test (and e (wasm-runtime-test f e)))
                  (if e (let ((variables (append (cadr e) (cadddr e))))
                          (wasm-define-function! f (map cadr (cadddr e)) (map car variables) (cddddr e)))
                      (wasm-define-function! f '() '() (list (wasm-missing (symbol->string label))))))))
        f)))
;; How a function written by hand tests for space, a procedure: bytes -> tree. It must have the parameters of one of the three kinds.
(define wasm-asm-test #f)
(define (wasm-runtime-test f e)
  (lambda (bytes quiet-test?)         ; quiet: see emit-space-test
    (define parameters (map car (cadr e)))
    `(if ,(if quiet-test? (wasm-no-room? bytes) (wasm-test-fails? bytes))
         (,@(if quiet-test? '((global.set quiet (i 1))) '())
          ,(cond ((equal? parameters '(sp hp x)) `(return_call $retry-return sp hp x ,bytes))
                 ((equal? parameters '(sp hp self)) (if (assq (string->symbol (substring (wasm-function-name f) 1 (string-length (wasm-function-name f)))) runtime-procedures)
                                                        (wasm-retry-tree f 'sp 'hp parameters bytes)
                                                        `(return_call $retry-general sp hp self ,(wasm-slot-literal (wasm-slot-of f)) ,bytes)))
                 (else (wasm-retry-tree f 'sp 'hp parameters bytes)))))))

;; For each signature two functions. One saves the arguments, and the number of the function that got them, in a frame
;;     [the other one] [number of the function] [self] [argument] ...
;; and collects; the other one takes them out again and calls that function.
(define wasm-retries (make-table))       ; signature -> function
(define wasm-restarts (make-table))      ; signature -> the other one
(define (wasm-retry-tree f sp hp parameters bytes)      ; parameters: trees, the first two are sp and hp
  `(return_call ,(wasm-retry-function (wasm-function-signature f)) ,sp ,hp ,@(cddr parameters) ,(wasm-code-word (wasm-slot-literal (wasm-slot-of f)) (* 8 (wasm-slot-of f))) ,bytes))
(define (wasm-types-behind-hp signature) (list-tail (string->list (substring signature 0 (- (string-length signature) 1))) 2))
(define (wasm-retry-function signature)
  (or (table-ref wasm-retries signature #f)
      (let* ((n (string-length signature)) (types (wasm-types-behind-hp signature)) (k (length types)) (size (* 8 (+ k 2)))
             (save (wasm-new-function (string-append "retry " signature) (string-append (substring signature 0 (- n 1)) "Li>")))
             (restart (wasm-restart-function signature)))
        (table-set! wasm-retries signature save)
        (wasm-later! (lambda ()
          (define parameters (append '(#f #f) (map (lambda (t) #f) types) '(#f #f)))
          (wasm-write-function! save parameters
            (lambda ()
              (define words (map (lambda (t i) (if (char=? t #\D) (wasm-boxed `(local.get ,(+ i 2))) `(local.get ,(+ i 2)))) types (iota k)))
              (wasm-set-local! wasm-sp `(i32.sub ,wasm-sp (i ,size)))
              (wasm-out! `(i64.store 0 ,wasm-sp ,(wasm-frame-word restart)))
              (wasm-out! `(i64.store 8 ,wasm-sp (local.get ,(+ k 2))))
              (for-each (lambda (w i) (wasm-out! `(i64.store ,(* 8 (+ i 2)) ,wasm-sp ,w))) words (iota k))
              (wasm-out! `(return_call $pause ,wasm-sp ,wasm-hp (local.get ,(+ k 3))))))))
        save)))
(define (wasm-restart-function signature)
  (or (table-ref wasm-restarts signature #f)
      (let* ((types (wasm-types-behind-hp signature)) (k (length types)) (size (* 8 (+ k 2))) (restart (wasm-new-function (string-append "restart " signature) "iiL>")))
        (table-set! wasm-restarts signature restart)
        (wasm-later! (lambda ()
          (wasm-write-function! restart '(#f #f #f)
            (lambda ()
              (define f (wasm-in-local 'i (wasm-slot-in `(i64.load 8 ,wasm-sp))))
              (define values (map (lambda (t i)
                                    (let ((w (wasm-in-local 'L `(i64.load ,(* 8 (+ i 2)) ,wasm-sp)))) (if (char=? t #\D) (wasm-in-local 'D (wasm-flonum-value w)) w)))
                                  types (iota k)))
              (wasm-set-local! wasm-sp `(i32.add ,wasm-sp (i ,size)))
              (wasm-out! `(return_call_indirect ,signature ,wasm-sp ,wasm-hp ,@values ,f))))))
        restart)))

(define (wasm-missing what)
  (set! missing-in-wasm (cons what missing-in-wasm))
  `(call $fatal-string (constant ,(string-append "fatal: not in the runtime for WebAssembly yet: " what "\n"))))

;; For calls that do not know what they call: `code' in a closure, or `other-code' (docs/VALUES.md).
(define (wasm-general-function label)
  (or (table-ref wasm-general label #f)
      (if (eq? label 'apply) (wasm-runtime-function '$apply-many)
          (let ((f (wasm-new-function (string-append (symbol->string label) " (any arguments)") "iiL>")))
            (table-set! wasm-general label f)
            (wasm-later! (lambda () (wasm-define-function! f '(L) '(sp hp self rest)
                                 (append (map (lambda (c) (wasm-try-clause (car c) (cadr c) (caddr c)))
                                              (or (table-ref clause-entries label #f)
                                                  (let ((n (table-ref wasm-parameter-counts label (cadr (or (assq label runtime-procedures) '(#f 0))))) (rest? (table-ref wasm-rest-labels label #f)))
                                                    (list (list (if rest? (- n 1) n) rest? label)))))
                                         '((return_call $wrong-arguments sp hp self))))))
            f))))
(define (wasm-try-clause n rest? label)       ; n: required
  (define arguments (map wasm-more-argument (iota n)))
  (if rest?
      `(if (i32.ge_u (global.get argc) (i ,n))
           ((set rest (call $rest-list sp hp (i ,n)))
            (return_call ,(wasm-entry-function label) sp (i32.add hp (i32.shl (i32.sub (global.get argc) (i ,n)) (i 4))) self ,@arguments rest)))
      `(if (i32.eq (global.get argc) (i ,n)) ((return_call ,(wasm-entry-function label) sp hp self ,@arguments)))))

(define (wasm-closure-code-slot label)        ; what `(code label)' stands for in a closure
  (wasm-slot-of (if (taken-by label) (wasm-entry-function label) (wasm-general-function label))))

;; ---- Data ------------------------------------------------------------------------------------------------------

(define (wasm-word-tree w)                    ; a word of the image, as src/image.scm describes it
  (match w
    (('raw high low) `(l (raw ,high ,low)))
    (('pointer index tag array) (if wasm-side-module (wasm-module-pointer index tag array) `(l ,(+ (if (eq? array wasm-info) wasm-info-place wasm-base) (* 8 index) tag))))
    (('code label) (let ((n (wasm-closure-code-slot label))) (wasm-code-word (wasm-slot-literal n) (* 8 n))))
    (('other-code label) (let ((n (wasm-slot-of (wasm-general-function label)))) (wasm-code-word (wasm-slot-literal n) (* 8 n))))))
;; The number of a slot, as code has it. With --cold it says that it is one (see wasm-note-literal!).
(define (wasm-slot-literal n) (if wasm-note-calls `(l (fix ,n ,n)) `(l (fix ,n))))
;; The word of a slot, as frames have it.
(define (wasm-slot-word slot) (wasm-code-word (wasm-frame-literal slot) (+ 4 (* 8 slot))))
(define (wasm-frame-literal n) (let ((word (+ 4 (* 8 n)))) (if wasm-note-calls `(l (raw 0 ,word ,n)) `(l ,word))))
(define (wasm-frame-word f) (wasm-slot-word (wasm-slot-of f)))
;; Under --no-eval, a global variable that the program assigns and that it names in no other way needs no name (see image-names-later? in
;; image.scm). One that it never assigns keeps it, for the message that says it is unbound.
(define wasm-assigned (make-table))
(define (wasm-nameless? s) (and image-names-later? (table-ref wasm-assigned s #f) (not (table-ref image-mentioned s #f))))
;; The words that stand for symbols in descriptions: see image-described-word! in image.scm. The strings are one after the other.
(define wasm-names-from 0) (define wasm-names-to 0)
(define (wasm-resolve-described!)
  (define strings '())
  (for-each (lambda (s)
              (let ((word (table-ref image-described s #f)) (symbol (table-ref (image-symbols c-image) s #f)))
                (if symbol
                    (begin (table-set! image-mentioned s #t) (set-car! (cdr word) (cadr symbol)))
                    (set! strings (cons (cons s word) strings)))))
            image-described-symbols)
  (set! image-described-symbols '())
  ;; Where the strings are, in words: of the program's data, or of the descriptions if these are apart
  (let ((before (image-names c-image))
        (array (if (wasm-debug-apart?) wasm-info (image-data c-image))))
    (if (wasm-debug-apart?) (set-image-names! c-image wasm-info))
    (set! wasm-names-from (array-size array))
    (for-each (lambda (e)            ; the word becomes (pointer index 2 array), of the string
                (set-car! (cdr (cdr e)) (cadr (image-new-string! c-image (symbol->string (car e)))))
                (set-car! (cdddr (cdr e)) array))
              strings)
    (set! wasm-names-to (array-size array))
    (set-image-names! c-image before)))
;; With --cold and --files, which file has which of the data is decided before the names are given. A name is then a string of its own: one that
;; is there already may be in another file, and string->symbol, symbol->string and the errors need the names from the start. wasm-pack! checks.
(define (wasm-name-symbols!)
  (for-each (lambda (u)
              (array-put! (cadr u) (+ (cddr u) 2)
                          (cond ((wasm-nameless? (car u)) (image-string! c-image "(a name that --no-eval left out)"))
                                ((wasm-splitting?) (image-new-string! c-image (symbol->string (car u))))
                                (else (image-string! c-image (symbol->string (car u)))))))
            image-unnamed)
  (set! image-unnamed '()))
(define (wasm-constant-tree d)
  (cond ((fixnum? d) (if low-level? `(l ,d) `(l (fix ,d))))
        (else (wasm-word-tree (shared-constant d)))))
(define (wasm-global-place s)
  (if wasm-side-module `(i32.add ,(wasm-module-symbol (cadr (image-symbol! c-image s))) (i 8))
      `(i ,(+ wasm-base 8 (* 8 (cadr (image-symbol! c-image s)))))))

(define (wasm-add-operations!)           ; those of the runtime's trees that need this file
  (define (named x) (if (pair? x) (set! wasm-rooted (cons (cadr x) wasm-rooted))) (wasm-function-named x))  ; a procedure that the runtime calls
  (table-set! wasm-asm-special 'constant (lambda (x) (wasm-constant-tree (cadr x))))
  (table-set! wasm-asm-special 'test-space (lambda (x) (wasm-asm-test (cadr x) #f)))
  (table-set! wasm-asm-special 'test-space-quiet (lambda (x) (wasm-asm-test (cadr x) #t)))
  (table-set! wasm-asm-special 'start-over (lambda (x) (car (caddr (wasm-asm-test (cadr x) #f)))))        ; without a test: see $pause
  (table-set! wasm-asm-special 'code (lambda (x) (wasm-frame-literal (wasm-slot-of (named (cadr x))))))
  (table-set! wasm-asm-special 'entry (lambda (x) (wasm-slot-literal (wasm-slot-of (named (cadr x)))))))

;; ---- For debuggers ----------------------------------------------------------------------------------------------

;; Descriptions of procedures and places, as src/backend-c.scm makes them, are in an array of their own. It stands behind the others, and the
;; collector never looks at it. As its place is known only at the end, a frame has the index of a description, in a constant with the byte #xB5;
;; what else can stand there is up to %blame!. The code table has two numbers for each function in the table for indirect calls: the addresses of a description
;; and of the names of what is in its frame, or 0. The first is 1 for those that start a function again after a test (`wasm-retry-function').
(define wasm-info #f)                    ; the array
(define wasm-info-place 0)                    ; its address, at last
(define wasm-debug-entries '())          ; ((function description names) ...): words of the image, or #f
(define wasm-descriptions (make-table))  ; label -> description
(define wasm-no-names #f)                     ; the word for '()
(define (wasm-among-descriptions f)           ; what f makes in the image's `info' goes there
  (let ((before (image-info c-image)))
    (set-image-info! c-image wasm-info)
    (let ((result (f))) (set-image-info! c-image before) result)))
(define (wasm-note-function! f description names) (set! wasm-debug-entries (cons (list f description names) wasm-debug-entries)))
;; Many frames hold variables of the same names: one list for all of them. Nothing changes them.
(define wasm-frame-name-words (make-table))       ; the list, written, as a symbol -> its word
(define (wasm-names-constant! names)
  (let ((key (string->symbol (with-output-to-string (lambda () (write names))))))
    (or (table-ref wasm-frame-name-words key #f)
        (let ((word (info-constant! names))) (table-set! wasm-frame-name-words key word) word))))
(define (wasm-note-frame! f vars line origin)
  (if wasm-quiet? (wasm-note-function! f this-info wasm-no-names)
      (wasm-among-descriptions (lambda () (wasm-note-function! f (origin-data origin line) (wasm-names-constant! (names-of-frame vars)))))))
;; --lazy-eval: the descriptions are all in the first file, and those of the eval file's procedures, which show only how eval works inside,
;; would be most of them. So they share one that says nothing.
(define wasm-quiet? #f)                  ; is this procedure one of those?
(define wasm-quiet-description #f)
(define (wasm-describe! label info)
  (set! wasm-quiet? (and wasm-lazy-unit (equal? (table-ref procedure-units (symbol->string label) #f) wasm-lazy-unit)))
  (cond ((not wasm-quiet?) (wasm-among-descriptions (lambda () (describe-procedure! info))))
        (wasm-quiet-description (set! this-info wasm-quiet-description) (set! info-by-line '()))
        (else (wasm-among-descriptions (lambda () (describe-procedure! (list 'eval (cadr info) (caddr info) (cons #f #f)))))
              (set! wasm-quiet-description this-info))))

;; Who is to blame, a word: `blamed' as src/settle.scm says it.
(define (wasm-blamed-tree)
  ;; A (raw ...) literal: it is no address, though it may look like one, and wasm-note-literal! must not take it for one. Else data that
  ;; only another file needs stays in the first, or does not, as the numbers of the descriptions fall out.
  (define (description word) (if wasm-side-module (wasm-module-description (cadr word)) `(l (raw 0 ,(+ (* 256 (cadr word)) #xB5)))))
  (cond ((null? blamed) (description this-info))
        ((not blamed) '(l 5))
        ((eq? (car blamed) 'value) (wasm-word-of (cadr blamed)))
        (else (description (wasm-among-descriptions (lambda () (origin-data blamed #f)))))))

(define (wasm-code-table-rows)                ; one for each slot: (description . names), words of the image; (1 . 0); or #f
  (define rows (make-vector wasm-slot-count #f))
  (define (row! f description names) (if (wasm-function-slot f) (vector-set! rows (wasm-function-slot f) (cons description names))))
  (for-each (lambda (e) (row! (cdr e) 1 0)) (table->list wasm-restarts))
  (for-each (lambda (e) (let ((d (table-ref wasm-descriptions (car e) #f))) (if d (row! (cdr e) d wasm-no-names)))) (table->list wasm-general))
  (for-each (lambda (e) (row! (car e) (cadr e) (caddr e))) wasm-debug-entries)
  rows)
(define (wasm-code-table data)                ; puts it there. Returns how many functions it is for
  (define rows (wasm-code-table-rows))
  (define (place word) (match word (('pointer index tag _) (+ wasm-info-place (* 8 index) tag)) (('raw _ low) low) (_ 0)))
  (for-each (lambda (r)
              (cond ((not r) (wasm-put-word! data 0 0))
                    ((eq? (car r) 1) (wasm-put-word! data 0 1))
                    (else (wasm-put-word! data (place (cdr r)) (place (car r))))))
            (vector->list rows))
  (vector-length rows))

;; The descriptions and the code table, the bytes of data from `from' to `to', leave the program: zeros stay in their place, which the
;; program does not look at until it has them again. Writes them beside the program, unless they are to be left out; returns the custom section
;; "debug" that says which file and where its bytes belong.
(define (wasm-debug-apart! data from to)
  (define bytes (substring (wasm-bytes-string data) from to))
  (define digest (number->string (bitwise-and (content-hash bytes) #xffffffffffff) 16))
  (let loop ((i from)) (when (< i to) (byte-set! (wasm-bytes-string data) i 0) (loop (+ i 1))))
  (if (eq? wasm-debug 'file)
      (let ((out (open-output-file (wasm-note-file! (string-append (if (string-suffix? ".wasm" wasm-output-name)
                                                                       (substring wasm-output-name 0 (- (string-length wasm-output-name) 5))
                                                                       wasm-output-name)
                                                                   ".debug")))))
        (write-string (string-append "tower-debug " digest "\n") out)
        (write-string bytes out)
        (close-output-port out)))
  (if (eq? wasm-debug 'file)
      (wasm-custom-section "debug" (string-append digest " " (number->string (+ wasm-base from))))
      #f))

;; ---- The current function -------------------------------------------------------------------------------------------

(define wasm-statements '())                  ; the last one first
(define (wasm-out! tree) (set! wasm-statements (cons tree wasm-statements)))
(define (wasm-collected f)                     ; what f puts out, as a list
  (let ((before wasm-statements))
    (set! wasm-statements '()) (f)
    (let ((result (reverse wasm-statements))) (set! wasm-statements before) result)))

(define wasm-local-types '())                 ; of the variables that are no parameters, the last one first
(define wasm-local-count 0)                   ; with the parameters
(define wasm-local-places (make-table))       ; id of a variable -> tree
(define wasm-self-tree #f)
(define (wasm-new-local type)
  (set! wasm-local-types (cons type wasm-local-types))
  (set! wasm-local-count (+ wasm-local-count 1))
  `(local.get ,(- wasm-local-count 1)))
;; A variable of 128 bits is two locals, (wide low high), and so is its value.
(define (wasm-new-variable type) (if (eq? type 'W) (let* ((low (wasm-new-local 'L)) (high (wasm-new-local 'L))) (list 'wide low high)) (wasm-new-local type)))
(define (wasm-set-local! place tree)
  (if (eq? (car place) 'wide)
      (begin (wasm-out! `(set ,(cadr (cadr place)) ,(cadr tree))) (wasm-out! `(set ,(cadr (caddr place)) ,(caddr tree))))
      (wasm-out! `(set ,(cadr place) ,tree))))
(define (wasm-in-local type tree) (let ((x (wasm-new-variable type))) (wasm-set-local! x tree) x))
(define (wasm-tree-type v) (cond ((flonum-var? v) 'D) ((and low-level? (member (var-type v) '(wide (cell wide)))) 'W) (else 'L)))
(define (wasm-local-of v)
  (or (table-ref wasm-local-places (var-id v) #f)
      (let ((x (wasm-new-variable (wasm-tree-type v)))) (table-set! wasm-local-places (var-id v) x) x)))

(define wasm-sp '(local.get 0))
(define wasm-hp '(local.get 1))
(define (wasm-hp-moves! n) (wasm-set-local! wasm-hp `(i32.add ,wasm-hp (i ,n))))

(define wasm-this-function #f)
(define wasm-returned-to? #f)                 ; is it one that a call returns to?

;; Write a function whose parameters are sp, hp, and then these: variables, or #f. body: puts out its statements.
(define (wasm-write-function! f parameters body)
  (set! wasm-statements '()) (set! wasm-local-types '()) (set! blamed '())
  (set! wasm-local-places (make-table)) (set! wasm-local-count 0)
  (set! wasm-this-function f) (set! wasm-returned-to? (and (= (length parameters) 3) (eq? (caddr parameters) 'value)))
  (for-each (lambda (p) (if p (table-set! wasm-local-places (if (var? p) (var-id p) p) `(local.get ,wasm-local-count))) (set! wasm-local-count (+ wasm-local-count 1))) parameters)
  (let ((code (wasm-collected body))) (wasm-define-function! f (reverse wasm-local-types) '() code)))

;; ---- Numbers ------------------------------------------------------------------------------------------------------------

(define (wasm-flonum-word? w) `(i32.and (i32.shr_u (i -926365496) ,(wasm-address w)) (i 1)))        ; bit w & 31 of #xC8C8C8C8
(define (wasm-flonum-tree? w) `(choose i ,(wasm-flonum-word? w) (i 1) ,(wasm-kind? w 17)))
(define (wasm-unboxed w) `(f64.reinterpret_i64 (i64.rotr (i64.sub ,w (l 3)) (l 4))))
(define (wasm-flonum-value w) `(choose D ,(wasm-flonum-word? w) ,(wasm-unboxed w) (f64.load 6 ,(wasm-address w))))
(define (wasm-number-value w) `(choose D ,(wasm-tag? w 0) (f64.convert_i64_s ,(wasm-unfix w)) ,(wasm-flonum-value w)))
(define (wasm-number-word? w) `(choose i ,(wasm-tag? w 0) (i 1) ,(wasm-flonum-tree? w)))
(define (wasm-boxed x)                        ; the word of a double; it may need a box, if its exponent is extreme. A direct function stops then
  (let ((x (if (eq? (car x) 'local.get) x (wasm-in-local 'D x))) (w (wasm-new-local 'L)))
    (wasm-set-local! w `(i64.add (i64.rotl (i64.reinterpret_f64 ,x) (l 4)) (l 3)))
    (wasm-out! `(if (i32.eqz ,(wasm-flonum-word? w))
               ,(if wasm-stop (list (wasm-stop-tree)) (wasm-collected (lambda ()
                            (wasm-out! `(i64.store 0 ,wasm-hp (l ,(+ 65536 (* 256 17) 13))))
                            (wasm-out! `(f64.store 8 ,wasm-hp ,x))
                            (wasm-set-local! w (wasm-object-at wasm-hp))
                            (wasm-hp-moves! 16))))))
    w))

;; An atom as a word, or as a double. These trees have no effects, and may be written several times.
(define (wasm-word-of a)
  (cond ((pack? a) wasm-self-tree)
        ((record? a) (if (flonum-var? a) (wasm-boxed (wasm-local-of a)) (wasm-local-of a)))
        ((eq? (car a) 'proc)
         (if (and wasm-side-module (not (table-has? wasm-parameter-counts (cadr a))))      ; the program's: the value of the variable
             `(i64.load 0 ,(wasm-global-place (cadr a)))
             (wasm-word-tree (image-closure! c-image (cadr a)))))
        (else (wasm-constant-tree (cadr a)))))
(define (wasm-double-of a)
  (cond ((record? a) (if (flonum-var? a) (wasm-local-of a) (wasm-flonum-value (wasm-local-of a))))
        (else `(d ,(if (flonum? (cadr a)) (cadr a) 0.)))))
(define (wasm-value-for v a) (if (flonum-var? v) (wasm-double-of a) (wasm-word-of a)))

(define (wasm-both-fixnums a b)
  (define (constant-fixnum? w) (and (eq? (car w) 'l) (pair? (cadr w)) (eq? (car (cadr w)) 'fix)))
  (cond ((constant-fixnum? a) (wasm-tag? b 0)) ((constant-fixnum? b) (wasm-tag? a 0)) (else (wasm-tag? `(i64.or ,a ,b) 0))))

;; r = a op b for the words of fixnums; if that does not fit, what `failed' puts out.
(define (wasm-emit-fixnum-operation r op a b failed)
  (case op
    ((+) (wasm-set-local! r `(i64.add ,a ,b))
         (wasm-out! `(if (i64.lt_s (i64.and (i64.xor ,a ,r) (i64.xor ,b ,r)) (l 0)) ,(wasm-collected failed))))
    ((-) (wasm-set-local! r `(i64.sub ,a ,b))
         (wasm-out! `(if (i64.lt_s (i64.and (i64.xor ,a ,b) (i64.xor ,a ,r)) (l 0)) ,(wasm-collected failed))))
    (else
     (let ((x (wasm-in-local 'L (wasm-unfix a))))
       (wasm-out! `(if ,(wasm-product-overflows x b) ,(wasm-collected failed)))
       (wasm-set-local! r `(i64.mul ,x ,b))))))
(define (wasm-product-overflows x b)          ; two factors of 32 bits always fit
  `(choose i (i64.eqz (i64.shr_u (i64.or (i64.add ,x (l #x80000000)) (i64.add ,b (l #x80000000))) (l 32))) (i 0) (call $product-overflows ,x ,b)))

(define (wasm-emit-trap op a b)               ; op: a tree. A direct function stops, and a segment does it again
  (wasm-out! (if wasm-stop (wasm-stop-tree) `(return_call ,(wasm-runtime-function '$trap) ,wasm-sp ,wasm-hp ,(wasm-blamed-tree) ,op ,a ,b))))
(define (wasm-check! c failed) (wasm-out! `(if (i32.eqz ,c) ,(wasm-collected failed))))

;; --level small: operands that are no two fixnums go to a function of the runtime (wasm-slow-arithmetic), but not where the result or an
;; operand is known to be a flonum: that is what numeric loops are made of. In the procedures of the program it stays inline, too: there it
;; is a small part of the code, and the flonums that come out of records and vectors are not known to be any (bench/nbody.scm was 40%
;; slower). Not in a module for the side, which would have to import them.
(define wasm-slow-calls? #f)             ; --level small
(define wasm-in-program? #f)             ; is the procedure that is written one of the program's, not of the library?
(define (wasm-slow-calls-here?) (and wasm-slow-calls? (not wasm-in-program?) (not low-level?) (not wasm-side-module)))

;; The operands of generic arithmetic as doubles.
(define (wasm-operand-double a failed)
  (if (double-atom? a) (wasm-double-of a)
      (let ((w (wasm-word-of a)) (x (wasm-new-local 'D)))
        (wasm-out! `(if ,(wasm-flonum-word? w) ,(wasm-collected (lambda () (wasm-set-local! x (wasm-unboxed w))))
                   ,(wasm-collected (lambda () (wasm-check! (wasm-number-word? w) failed) (wasm-set-local! x (wasm-number-value w))))))
        x)))

(define (wasm-emit-arithmetic x op a b)       ; op: + - * / %negate; x: variable or #f
  (define name (if (eq? op '%negate) '- op))
  (define double? (and x (flonum-var? x)))
  (define r (if x (wasm-local-of x) (wasm-new-local 'L)))
  (define double-op (cdr (assq op '((+ . f64.add) (- . f64.sub) (* . f64.mul) (%negate . f64.mul) (/ . f64.div)))))
  (define (fail what)                    ; the program only knows (- b)
    (if (eq? op '%negate) (wasm-emit-trap (wasm-constant-tree what) (wasm-word-of b) '(l 5)) (wasm-emit-trap (wasm-constant-tree what) (wasm-word-of a) (wasm-word-of b))))
  (define (on-doubles)
    (let* ((p (wasm-operand-double a (lambda () (fail name)))) (q (wasm-operand-double b (lambda () (fail name)))))
      (wasm-set-local! r (if double? (list double-op p q) (wasm-boxed (list double-op p q))))))
  (if (or (double-atom? a) (double-atom? b)) (on-doubles)
      (let ((va (wasm-word-of a)) (vb (wasm-word-of b)))
        (define (on-fixnums)
          (let ((n (if double? (wasm-new-local 'L) r)))
            (define (finish!) (if double? (wasm-set-local! r `(f64.convert_i64_s ,(wasm-unfix n)))))
            (cond ((eq? op '/)
                   (wasm-out! `(if (i64.eqz ,vb) ,(wasm-collected (lambda () (fail '/)))))
                   (wasm-out! `(if ,(wasm-quotient-overflows va vb) ,(wasm-collected (lambda () (fail 'overflow)))))
                   (wasm-out! `(if (i64.eqz (i64.rem_s ,va ,vb))
                              ,(wasm-collected (lambda () (wasm-set-local! n (wasm-fix `(i64.div_s ,va ,vb))) (finish!)))
                              ,(wasm-collected (lambda ()
                                           (let ((q `(f64.div (f64.convert_i64_s ,(wasm-unfix va)) (f64.convert_i64_s ,(wasm-unfix vb)))))
                                             (wasm-set-local! r (if double? q (wasm-boxed q)))))))))
                  (else (wasm-emit-fixnum-operation n op va vb (lambda () (fail 'overflow))) (finish!)))))
        (define (by-helper)
          (define helper (cdr (assq op '((+ . $slow-add) (- . $slow-subtract) (* . $slow-multiply) (/ . $slow-divide) (%negate . $slow-multiply)))))
          (wasm-set-local! r `(call ,(wasm-runtime-function helper) ,wasm-hp ,va ,vb))
          (wasm-out! `(if (i64.eqz ,r) ,(wasm-collected (lambda () (fail name)))))
          (wasm-set-local! wasm-hp `(i32.add ,wasm-hp (i32.shl (i64.eq ,r ,(wasm-object-at wasm-hp)) (i 4)))))
        (cond ((and wasm-stop (not (eq? op '/)))      ; a direct function has only one of the ways: src/direct.scm, `Flonums'
               (wasm-check! (if double? (wasm-both (wasm-flonum-tree? va) (wasm-flonum-tree? vb)) (wasm-both-fixnums va vb)) (lambda () (fail name)))
               (if double? (wasm-set-local! r (list double-op (wasm-flonum-value va) (wasm-flonum-value vb))) (on-fixnums)))
              (else (wasm-out! `(if ,(wasm-both-fixnums va vb) ,(wasm-collected on-fixnums)
                                ,(wasm-collected (if (and (not double?) (not wasm-stop) (wasm-slow-calls-here?)) by-helper on-doubles)))))))))
(define (wasm-quotient-overflows a b) (wasm-both `(i64.eq ,b (l (fix -1))) `(i64.eq ,a (l (raw #x80000000 0)))))

(define (wasm-emit-comparison-tree s)         ; -> i32
  (define a (cadr s)) (define b (caddr s))
  (define (operation type) (cdr (assq (car s) (if (eq? type 'D) '((= . f64.eq) (< . f64.lt) (> . f64.gt) (<= . f64.le) (>= . f64.ge))
                                                  '((= . i64.eq) (< . i64.lt_s) (> . i64.gt_s) (<= . i64.le_s) (>= . i64.ge_s))))))
  (define (fail) (wasm-emit-trap (wasm-constant-tree (car s)) (wasm-word-of a) (wasm-word-of b)))
  (define (on-doubles) (let* ((p (wasm-operand-double a fail)) (q (wasm-operand-double b fail))) (list (operation 'D) p q)))
  (define (either)
    (let ((va (wasm-word-of a)) (vb (wasm-word-of b)) (c (wasm-new-local 'i)))
      (define (by-helper)
        (define helper (cdr (assq (car s) '((= . $slow-equal) (< . $slow-less) (> . $slow-greater) (<= . $slow-not-greater) (>= . $slow-not-less)))))
        (wasm-set-local! c `(call ,(wasm-runtime-function helper) ,va ,vb))
        (wasm-out! `(if (i32.eq ,c (i 2)) ,(wasm-collected fail))))
      (wasm-out! `(if ,(wasm-both-fixnums va vb) ,(wasm-collected (lambda () (wasm-set-local! c (list (operation 'L) va vb))))
                 ,(wasm-collected (if (wasm-slow-calls-here?) by-helper (lambda () (wasm-set-local! c (on-doubles)))))))
      c))
  (cond ((or (double-atom? a) (double-atom? b)) (on-doubles))
        (wasm-stop (let ((va (wasm-word-of a)) (vb (wasm-word-of b))) (wasm-check! (wasm-both-fixnums va vb) fail) (list (operation 'L) va vb)))
        (else (either))))

;; ---- Operations ----------------------------------------------------------------------------------------------------------------

;; Those that are a tree: (op result tree). result: w word, d double, t test (i32), n nothing. $1 is an operand as a word, %1 as a double.
;; What is tested before, src/settle.scm has put there; how, stands here, too. An index is a fixnum, so 8 times itself: the address of a word.
(define wasm-templates (make-table))     ; operation or test -> (result tree)
(define (wasm-add-templates! l)
  (for-each (lambda (e) (table-set! wasm-templates (car e) (cdr e))) l)
  (share-lines! wasm-templates))
(define (wasm-define-templates!)
  (define word-at `(i32.wrap_i64 (i64.add $1 $2)))              ; element $2 of $1, less 6
  (define byte-at `(i32.wrap_i64 (i64.add $1 ,(wasm-unfix '$2))))
  (define length (wasm-fix (wasm-count-of '$1)))
  (define in-range `(i64.lt_u $1 ,(wasm-fix (wasm-count-of '$2))))
  (define (shifted-right) `(i64.and (i64.shr_s $1 ,(wasm-unfix '$2)) (l -8)))
  (wasm-add-templates!
   `((%fixnums? t ,(wasm-tag? '(i64.or $1 $2) 0)) (%divisor? t (i64.ne $1 (l 0))) (%quotient-fits? t (i32.eqz ,(wasm-quotient-overflows '$1 '$2)))
     (%shift-count? t (i64.le_u $1 (l 480))) (%fits-fixnum? t ,(wasm-both '(f64.ge %1 (d -1152921504606846976.)) '(f64.lt %1 (d 1152921504606846976.))))
     (%half? t (i64.le_u $1 (l 34359738360))) (%code-point? t (i64.le_u $1 (l ,(* 8 #x10FFFF))))
     (%index-of? t ,(wasm-both (wasm-tag? '$1 0) in-range)) (%index-in? t ,in-range) (%byte? t ,(wasm-both (wasm-tag? '$1 0) '(i64.le_u $1 (l 2040)))) (%small? t (i64.le_u $1 (l 2040)))
     (%bound? t (i64.ne (i64.load 6 (i32.wrap_i64 $1)) (l #x55)))
     (%quotient-overflows? t ,(wasm-quotient-overflows '$1 '$2))
     (%car w (i64.load 0 (i32.sub (i32.wrap_i64 $1) (i 1)))) (%cdr w (i64.load 7 (i32.wrap_i64 $1)))
     (car w (i64.load 0 (i32.sub (i32.wrap_i64 $1) (i 1)))) (cdr w (i64.load 7 (i32.wrap_i64 $1)))
     (%set-car! n (i64.store 0 (i32.sub (i32.wrap_i64 $1) (i 1)) $2)) (%set-cdr! n (i64.store 7 (i32.wrap_i64 $1) $2))
     (set-car! n (i64.store 0 (i32.sub (i32.wrap_i64 $1) (i 1)) $2)) (set-cdr! n (i64.store 7 (i32.wrap_i64 $1) $2))
     (eq? t (i64.eq $1 $2)) (pair? t ,(wasm-tag? '$1 1)) (null? t (i64.eq $1 (l #x25)))
     (%open? t (i64.eq (i64.load 7 (i32.wrap_i64 $1)) (global.get open-end)))
     (fixnum? t ,(wasm-tag? '$1 0)) (flonum? t ,(wasm-flonum-tree? '$1)) (char? t (i64.eq (i64.and $1 (l 255)) (l #x85)))
     (%special? t (i64.eq (i64.and $1 (l 255)) (l #xA5))) (%special w (i64.or (i64.shl $1 (l 5)) (l #xA5))) (%special-number w ,(wasm-fix '(i64.shr_u $1 (l 8))))
     (symbol? t ,(wasm-kind? '$1 4)) (string? t ,(wasm-kind? '$1 16)) (vector? t ,(wasm-kind? '$1 2)) (record? t ,(wasm-kind? '$1 3))
     (procedure? t ,(wasm-closure-word? '$1)) (f64vector? t ,(wasm-kind? '$1 20)) (ratio? t ,(wasm-kind? '$1 7)) (%flcomplex? t ,(wasm-kind? '$1 21))
     (bignum? t (choose i ,(wasm-tag? '$1 2) (i32.eq (i32.and ,(wasm-kind-byte '$1) (i -2)) (i 18)) (i 0)))
     ;; Fixnums
     (quotient w ,(wasm-fix '(i64.div_s $1 $2)))
     (remainder w (i64.rem_s $1 $2))
     (%fxquotient w ,(wasm-fix '(i64.div_s $1 $2))) (%fxremainder w (i64.rem_s $1 $2))
     (bitwise-and w (i64.and $1 $2)) (bitwise-or w (i64.or $1 $2)) (bitwise-xor w (i64.xor $1 $2))
     (%fxand w (i64.and $1 $2)) (%fxor w (i64.or $1 $2)) (%fxxor w (i64.xor $1 $2))
     (shift-left w (i64.shl $1 ,(wasm-unfix '$2))) (shift-right w ,(shifted-right))
     (%shift-left w (i64.shl $1 ,(wasm-unfix '$2))) (%shift-right w ,(shifted-right))
     (wrap+ w (i64.add $1 $2)) (wrap- w (i64.sub $1 $2)) (wrap* w (i64.mul ,(wasm-unfix '$1) $2))
     (%wrap+ w (i64.add $1 $2)) (%wrap- w (i64.sub $1 $2)) (%wrap* w (i64.mul ,(wasm-unfix '$1) $2))
     (%fx= t (i64.eq $1 $2)) (%fx< t (i64.lt_s $1 $2)) (%fx> t (i64.gt_s $1 $2)) (%fx<= t (i64.le_s $1 $2)) (%fx>= t (i64.ge_s $1 $2))
     (%index? t ,(wasm-both (wasm-tag? '$1 0) '(i64.lt_u $1 $2)))
     ;; Flonums
     ,@(map (lambda (op tree) (list op 'd tree))
            '(%fl+ %fl- %fl* %fl*alone %fl/ %flonum %promised-flonum %any-order %fixnum->flonum %flsqrt %flfloor)
            `((f64.add %1 %2) (f64.sub %1 %2) (f64.mul %1 %2) (f64.mul %1 %2) (f64.div %1 %2) %1 %1 %1 (f64.convert_i64_s ,(wasm-unfix '$1)) (f64.sqrt %1) (f64.floor %1)))
     (%fl= t (f64.eq %1 %2)) (%fl< t (f64.lt %1 %2)) (%fl> t (f64.gt %1 %2)) (%fl<= t (f64.le %1 %2)) (%fl>= t (f64.ge %1 %2)) (%root? t (f64.eq %1 %1))
     (fixnum->flonum d (f64.convert_i64_s ,(wasm-unfix '$1)))
     (flonum->fixnum w ,(wasm-fix '(i64.trunc_f64_s %1)))
     (flsqrt d (f64.sqrt %1)) (flfloor d (f64.floor %1)) (%need-flonum d %1)
     (flonum-high w ,(wasm-fix '(i64.shr_u (i64.reinterpret_f64 %1) (l 32))))
     (flonum-low w ,(wasm-fix '(i64.and (i64.reinterpret_f64 %1) (l #xFFFFFFFF))))
     (make-flonum d (f64.reinterpret_i64 (i64.or (i64.shl ,(wasm-unfix '$1) (l 32)) ,(wasm-unfix '$2))))
     (%flreal d (f64.load 6 (i32.wrap_i64 $1))) (%flimag d (f64.load 14 (i32.wrap_i64 $1)))
     (%flquotient-real d (call $quotient-real %1 %2 %3 %4)) (%flquotient-imag d (call $quotient-real %2 (f64.neg %1) %3 %4))
     (%flmagnitude d (call $magnitude %1 %2))
     ;; Characters and strings
     (char->integer w ,(wasm-fix '(i64.shr_u $1 (l 8)))) (%char->integer w ,(wasm-fix '(i64.shr_u $1 (l 8))))
     (integer->char w (i64.or (i64.shl $1 (l 5)) (l #x85)))
     (%integer->char w (i64.or (i64.shl $1 (l 5)) (l #x85)))
     (string-length w ,length) (%string-length w ,length)
     (byte-ref w ,(wasm-fix `(i64.load8_u 6 ,byte-at))) (%byte-ref w ,(wasm-fix `(i64.load8_u 6 ,byte-at))) (%byte w ,(wasm-fix `(i64.load8_u 6 ,byte-at)))
     (byte-set! n (i64.store8 6 ,byte-at ,(wasm-unfix '$3)))
     (%byte-set! n (i64.store8 6 ,byte-at ,(wasm-unfix '$3))) (%set-byte! n (i64.store8 6 ,byte-at ,(wasm-unfix '$3)))
     ;; Vectors
     (vector-length w ,length) (%vector-length w ,length)
     ,@(map (lambda (name kind) (list name 't (wasm-both (wasm-kind? '$1 kind) (wasm-both (wasm-tag? '$2 0) `(i64.lt_u $2 ,(wasm-fix (wasm-count-of '$1)))))))
            '(%vector-index? %bytes-index?) '(2 16))
     (vector-ref w (i64.load 6 ,word-at)) (%vector-ref w (i64.load 6 ,word-at)) (%element w (i64.load 6 ,word-at))
     (vector-set! n (i64.store 6 ,word-at $3)) (%vector-set! n (i64.store 6 ,word-at $3)) (%set-element! n (i64.store 6 ,word-at $3))
     (f64vector-length w ,length) (%f64vector-length w ,length)
     (f64vector-ref d (f64.load 6 ,word-at)) (%f64vector-ref d (f64.load 6 ,word-at)) (%f64-element d (f64.load 6 ,word-at))
     (f64vector-set! n (f64.store 6 ,word-at %3)) (%f64vector-store! n (f64.store 6 ,word-at %3))
     (%f64vector-set! n (f64.store 6 ,word-at %3)) (%set-f64-element! n (f64.store 6 ,word-at %3))
     ;; Symbols and records
     (%kind-of w (choose L ,(wasm-tag? '$1 2) ,(wasm-fix `(i64.extend_i32_u ,(wasm-kind-byte '$1))) (l 0)))
     (%set-kind! n (i32.store8 0 (i32.sub (i32.wrap_i64 $1) (i 1)) (i32.wrap_i64 ,(wasm-unfix '$2))))
     (%set-length! n (i32.store 0 (i32.wrap_i64 $1) (i32.wrap_i64 ,(wasm-unfix '$2))))      ; an object's address is that of its header + 2, and there the length begins
     (symbol-value w (i64.load 6 (i32.wrap_i64 $1)))
     (set-symbol-value! n (i64.store 6 (i32.wrap_i64 $1) $2)) (%set-variable! n (i64.store 6 (i32.wrap_i64 $1) $2))
     (symbol-bound? t (i64.ne (i64.load 6 (i32.wrap_i64 $1)) (l #x55)))
     (symbol-name w (i64.load 14 (i32.wrap_i64 $1))) (symbol-hash w (i64.load 22 (i32.wrap_i64 $1)))
     (%record? t ,(wasm-both (wasm-kind? '$1 3) '(i64.eq (i64.load 6 (i32.wrap_i64 $1)) $2)))
     (%record-ref w (i64.load 6 ,word-at)) (%record-word w (i64.load 6 ,word-at))
     (%record-set! n (i64.store 6 ,word-at $3)) (%set-record-word! n (i64.store 6 ,word-at $3))
     (%record-ref-flonum d (f64.load 6 ,word-at)) (%record-set-flonum! n (f64.store 6 ,word-at %3))
     (void w (l #x35)) (eof-object w (l #x45))
     (%dynamic w (global.get dynamic)) (%set-dynamic! n (global.set dynamic $1)) (%dynamic-binding w (call $dynamic-binding $1))
     (%thread w (global.get thread)) (%set-thread! n (global.set thread $1))
     (%hold! n (global.set leaving (i32.add (global.get leaving) (i 2)))) (%let-go! n (call $let-go (i 2))) (%unchecked n (seq)) (%inlining n (seq)) (%uninterrupted n (seq))
     (%in-order! n (seq))              ; one thread of the engine: it is
     (cell-ref w (i64.load 6 (i32.wrap_i64 $1))) (cell-set! n (i64.store 6 (i32.wrap_i64 $1) $2))
     ;; Integers of any size
     (%numerator w (i64.load 6 (i32.wrap_i64 $1))) (%denominator w (i64.load 14 (i32.wrap_i64 $1)))
     (%digit-count w ,length) (%negative-bignum? t (i32.eq ,(wasm-kind-byte '$1) (i 19)))
     (%digit-ref w (i64.load 6 ,word-at)) (%digit-set! n (i64.store 6 ,word-at $3))
     ;; Words, in low-level procedures
     (%word+ w (i64.add $1 $2)) (%word- w (i64.sub $1 $2)) (%word* w (i64.mul $1 $2)) (%word-quotient w (i64.div_s $1 $2)) (%word-remainder w (i64.rem_s $1 $2))
     (%word-and w (i64.and $1 $2)) (%word-or w (i64.or $1 $2)) (%word-xor w (i64.xor $1 $2))
     (%word-shift-left w (i64.shl $1 $2)) (%word-shift-right w (i64.shr_s $1 $2)) (unsigned-shift-right w (i64.shr_u $1 $2)) (unsigned< t (i64.lt_u $1 $2))
     (%word= t (i64.eq $1 $2)) (%word< t (i64.lt_s $1 $2)) (%word> t (i64.gt_s $1 $2)) (%word<= t (i64.le_s $1 $2)) (%word>= t (i64.ge_s $1 $2))
     (word->double d (f64.convert_i64_s $1)) (double->word w (i64.trunc_f64_s %1)) (value->word w $1) (word->value w $1)
     (count-leading-zeros w (i64.clz $1)) (count-trailing-zeros w (i64.ctz $1))
     (load w (i64.load 0 (i32.wrap_i64 $1))) (store! n (i64.store 0 (i32.wrap_i64 $1) $2)) (store-value! n (i64.store 0 (i32.wrap_i64 $1) $2))
     (load-byte w (i64.load8_u 0 (i32.wrap_i64 $1))) (store-byte! n (i64.store8 0 (i32.wrap_i64 $1) $2))
     (load-double d (f64.load 0 (i32.wrap_i64 $1))) (store-double! n (f64.store 0 (i32.wrap_i64 $1) %2))
     (load-float d (f64.promote_f32 (f32.load 0 (i32.wrap_i64 $1)))) (store-float! n (f32.store 0 (i32.wrap_i64 $1) (f32.demote_f64 %2)))
     (copy-bytes! n (memory.copy (i32.wrap_i64 $1) (i32.wrap_i64 $2) (i32.wrap_i64 $3))))))

;; The operands of a tree filled in. words, doubles: vectors with their trees, made when they are first needed, as a double may need a box.
(define (wasm-tree-filler args)
  (define n (length args))
  (define words (make-vector n #f)) (define doubles (make-vector n #f))
  (define (operand v i make) (or (vector-ref v i) (begin (vector-set! v i (make (list-ref args i))) (vector-ref v i))))
  (define (fill-in x)
    (cond ((pair? x) (case (car x)
                       ((l i d) x)
                       (($n) (operand words (cadr x) wasm-word-of))          ; any operand, by its number: see host-js.scm
                       ((%n) (operand doubles (cadr x) wasm-double-of))
                       (else (map fill-in x))))
          ((symbol? x)
           (case x
             (($1) (operand words 0 wasm-word-of)) (($2) (operand words 1 wasm-word-of)) (($3) (operand words 2 wasm-word-of))
             ((%1) (operand doubles 0 wasm-double-of)) ((%2) (operand doubles 1 wasm-double-of)) ((%3) (operand doubles 2 wasm-double-of)) ((%4) (operand doubles 3 wasm-double-of))
             (else x)))
          (else x)))
  fill-in)

(define (wasm-blame-tree blame)               ; the operation as the program knows it
  (if (symbol? blame) (wasm-constant-tree blame)
      `(select ,(wasm-constant-tree (cadr blame)) ,(wasm-constant-tree (caddr blame)) ,(wasm-test-tree (car blame)))))
(define (wasm-test-tree test) ((wasm-tree-filler (cdr test)) (cadr (table-ref wasm-templates (car test) #f))))
(define (wasm-emit-check! tests blame a b)
  (wasm-check! (let ((trees (map wasm-test-tree tests))) (if (pair? trees) (apply wasm-both trees) trees))
               (lambda () (wasm-emit-trap (wasm-blame-tree blame) (wasm-word-of a) (if b (wasm-word-of b) '(l 5))))))

(define (wasm-store-result! x kind tree)      ; x may be #f: then nobody needs it
  (when x
    (wasm-set-local! (wasm-local-of x)
      (case kind
        ((d) (if (flonum-var? x) tree (wasm-boxed tree)))
        ((t) `(select (l #x15) (l #x05) ,tree))
        (else (if (flonum-var? x) (wasm-flonum-value (wasm-in-local 'L tree)) tree))))))

(define (wasm-emit-object! x header trees)    ; trees: words or doubles for the fields; none of them has effects
  (if (and (eq? (car header) 'l) (not (= (quotient (cadr header) 65536) (length trees)))) (error "WebAssembly back end: a wrong header" header trees))
  (wasm-out! `(i64.store 0 ,wasm-hp ,header))
  (for-each (lambda (t k) (wasm-out! (if (and (pair? t) (eq? (car t) 'double)) `(f64.store ,(* 8 (+ k 1)) ,wasm-hp ,(cadr t)) `(i64.store ,(* 8 (+ k 1)) ,wasm-hp ,t))))
            trees (iota (length trees)))
  (if x (wasm-set-local! (wasm-local-of x) (wasm-object-at wasm-hp)))
  (wasm-hp-moves! (* 8 (+ 1 (length trees)))))
(define (wasm-object-header kind n) `(l ,(+ (* 65536 n) (* 256 kind) 13)))

(define (wasm-template-tree op args) ((wasm-tree-filler args) (cadr (table-ref wasm-templates op #f))))

;; Operations on 128 bits without signs, for lib/digit-loops.scm. Operands and results are locals, or (wide low high) of such.
(define wasm-wide-operations '(wide* word->wide %wide+ %wide- %wide+word %wide-word low-word high-word %wide-shift-left %wide-shift-right %wide-quotient))
(define (wasm-wide-less a b)
  `(choose i (i64.eq ,(caddr a) ,(caddr b)) (i64.lt_u ,(cadr a) ,(cadr b)) (i64.lt_u ,(caddr a) ,(caddr b))))
(define (wasm-wide-operation op args)
  (define a (car args)) (define b (and (pair? (cdr args)) (cadr args)))
  (define (word tree) (wasm-in-local 'L tree))
  (define (half w) `(i64.and ,w (l #xFFFFFFFF))) (define (upper w) `(i64.shr_u ,w (l 32)))
  (define (sum a low high) (let ((s (word `(i64.add ,(cadr a) ,low)))) (list 'wide s (word `(i64.add (i64.add ,(caddr a) ,high) (i64.extend_i32_u (i64.lt_u ,s ,low)))))))
  (define (difference a low high)
    (list 'wide (word `(i64.sub ,(cadr a) ,low)) (word `(i64.sub (i64.sub ,(caddr a) ,high) (i64.extend_i32_u (i64.lt_u ,(cadr a) ,low))))))
  (define (constant w) (and (eq? (car w) 'l) (fixnum? (cadr w)) (cadr w)))
  (define (shifted near far towards back) ; the half that bits come from, the one they go to
    (let ((n (constant b)))
      (cond ((not n) (let ((far* (word `(,towards ,far ,b))) (come (word `(,back (,back ,near (l 1)) (i64.xor (i64.and ,b (l 63)) (l 63))))) (moved (word `(,towards ,near ,b))))
                       (define long? (wasm-in-local 'i `(i32.wrap_i64 (i64.and ,b (l 64)))))     ; shifts of WebAssembly are modulo 64
                       (cons (word `(select (l 0) ,moved ,long?)) (word `(select ,moved (i64.or ,far* ,come) ,long?)))))
            ((= n 0) (cons near far))
            ((< n 64) (cons (word `(,towards ,near (l ,n))) (word `(i64.or (,towards ,far (l ,n)) (,back ,near (l ,(- 64 n)))))))
            (else (cons '(l 0) (word `(,towards ,near (l ,(- n 64)))))))))
  (case op
    ((wide*)
     (let* ((a0 (word (half a))) (a1 (word (upper a))) (b0 (word (half b))) (b1 (word (upper b)))
            (t (word `(i64.add (i64.mul ,a1 ,b0) ,(upper `(i64.mul ,a0 ,b0))))) (u (word `(i64.add (i64.mul ,a0 ,b1) ,(half t)))))
       (list 'wide (word `(i64.mul ,a ,b)) (word `(i64.add (i64.add (i64.mul ,a1 ,b1) ,(upper t)) ,(upper u))))))
    ((word->wide) (list 'wide a '(l 0)))
    ((%wide+) (sum a (cadr b) (caddr b))) ((%wide+word) (sum a b '(l 0)))
    ((%wide-) (difference a (cadr b) (caddr b))) ((%wide-word) (difference a b '(l 0)))
    ((low-word) (cadr a)) ((high-word) (caddr a))
    ((%wide-shift-left) (let ((s (shifted (cadr a) (caddr a) 'i64.shl 'i64.shr_u))) (list 'wide (car s) (cdr s))))
    ((%wide-shift-right) (let ((s (shifted (caddr a) (cadr a) 'i64.shr_u 'i64.shl))) (list 'wide (cdr s) (car s))))
    (else `(call $wide-quotient ,(cadr a) ,(caddr a) ,b))))

(define (wasm-emit-operation x s)             ; x = s
  (define (object kind args) (let ((words (map wasm-word-of args))) (wasm-emit-object! x (wasm-object-header kind (length words)) words)))
  (if (atom? s) (if x (wasm-set-local! (wasm-local-of x) (wasm-value-for x s)))
      (let ((op (car s)) (args (cdr s)))
        (cond
         ((and low-level? (memq op '(cell cell-ref cell-set!)))      ; a cell is a local variable
          (if (eq? op 'cell-set!) (wasm-set-local! (wasm-local-of (car args)) (wasm-value-for (car args) (cadr args)))
              (if x (wasm-set-local! (wasm-local-of x) (wasm-value-for x (car args))))))
         ((find-low-procedure op) =>
          (lambda (p)
            (let ((call `(call ,op ,@(append-map (lambda (e)        ; ((name . type) . argument)
                                                   (case (cdr (car e)) ((double) (list (wasm-double-of (cdr e)))) ((wide) (cdr (wasm-word-of (cdr e)))) (else (list (wasm-word-of (cdr e))))))
                                                 (map cons (low-procedure-params p) args)))))
              (case (low-procedure-result p)
                ((void) (wasm-out! call) (if x (wasm-set-local! (wasm-local-of x) '(l #x35))))
                (else (if x (wasm-store-result! x (if (eq? (low-procedure-result p) 'double) 'd 'w) call) (wasm-out! (list 'drop call))))))))
         ((memq op wasm-wide-operations) (let ((value (wasm-wide-operation op (map wasm-word-of args)))) (if x (wasm-set-local! (wasm-local-of x) value))))
         ((table-ref wasm-templates op #f) =>
          (lambda (e) (let ((tree (wasm-template-tree op args))) (cond ((eq? (car e) 'n) (wasm-out! tree))
                                                                 ((and (not x) (js-import-place op)) (wasm-out! (list 'drop tree)))     ; the call must be made
                                                                 (else (wasm-store-result! x (car e) tree))))))
         ((memq op '(+ - * / %negate)) (wasm-emit-arithmetic x op (car args) (cadr args)))
         ((assq op '((%fx+ + . +) (%fx- - . -) (%fx* * . *) (%fxnegate * . %negate))) =>
          (lambda (e)
            (let ((a (wasm-word-of (car args))) (b (wasm-word-of (cadr args))))
              (wasm-emit-fixnum-operation (if x (wasm-local-of x) (wasm-new-local 'L)) (cadr e) a b
                (lambda () (if (eq? (cddr e) '%negate) (wasm-emit-trap (wasm-constant-tree 'overflow) b '(l 5)) (wasm-emit-trap (wasm-constant-tree 'overflow) a b)))))))
         ((memq op '(= < > <= >=)) (wasm-store-result! x 't (wasm-emit-comparison-tree s)))
         ((memq op '(%wide< %sum-fits? %difference-fits? %product-fits? %fx-sum-fits? %fx-difference-fits? %fx-product-fits? %record-cas! %record-word-cas!))
          (wasm-store-result! x 't (wasm-emit-condition s)))
         (else
          (case op
            ((cons %open-pair)
             (let ((a (wasm-word-of (car args))) (b (if (eq? op 'cons) (wasm-word-of (cadr args)) '(global.get open-end))))
               (wasm-out! `(i64.store 0 ,wasm-hp ,a)) (wasm-out! `(i64.store 8 ,wasm-hp ,b))
               (if x (wasm-set-local! (wasm-local-of x) `(i64.extend_i32_u (i32.or ,wasm-hp (i 1)))))
               (wasm-hp-moves! 16)))
            ((vector) (object 2 args)) ((%record) (object 3 args)) ((cell) (object 6 args)) ((%ratio) (object 7 args))
            ((%record-with-flonums)      ; the doubles are an object inside of the record
             (let* ((n (cadar args)) (k (- (length args) n 1)) (words (map wasm-word-of (list-head (cdr args) k))))
               (wasm-emit-object! x (wasm-object-header 3 (length args))
                             (append words (list (wasm-object-header 17 n)) (map (lambda (a) (list 'double (wasm-double-of a))) (list-tail (cdr args) k))))))
            ((%flcomplex) (wasm-emit-object! x (wasm-object-header 21 2) (map (lambda (a) (list 'double (wasm-double-of a))) args)))
            ((closure)
             (let ((words (append (map wasm-word-tree (closure-words (car args))) (map wasm-word-of (cdr args)))))
               (if (usual-clause (car args)) (set! with-clauses (cons x with-clauses)))
               (wasm-emit-object! x (wasm-object-header (closure-kind (taken-by (car args))) (length words)) words)))
            ((closure-set!)
             (wasm-out! (wasm-set-field (wasm-word-of (car args)) (+ 2 (cadr args) (if (memq (car args) with-clauses) 2 0)) (wasm-word-of (caddr args)))))
            ((free) (wasm-store-result! x 'w (wasm-field-of wasm-self-tree (+ 2 (car args) (if clause? 2 0)))))
            ((self) (wasm-store-result! x 'w wasm-self-tree))
            ((%global) (wasm-store-result! x 'w `(i64.load 0 ,(wasm-global-place (car args)))))
            ((global)
             (let ((w (wasm-in-local 'L `(i64.load 0 ,(wasm-global-place (car args))))))
               (wasm-out! `(if (i64.eq ,w (l #x55)) ,(wasm-collected (lambda () (wasm-emit-trap (wasm-constant-tree 'unbound) (wasm-constant-tree (car args)) '(l 5))))))
               (wasm-store-result! x 'w w)))
            ((%note-caller!) (wasm-set-local! wasm-sp `(call $note-caller ,wasm-sp ,(wasm-word-of (car args)))))
            ((set-global!) (table-set! wasm-assigned (car args) #t) (let ((w (wasm-word-of (cadr args)))) (wasm-out! `(i64.store 0 ,(wasm-global-place (car args)) ,w))))
            (else (wasm-out! (wasm-missing (string-append "the operation " (symbol->string op)))))))))))

(define (wasm-emit-condition s)               ; -> i32
  (cond ((atom? s) `(i64.ne ,(wasm-word-of s) (l 5)))
        ((memq (car s) '(= < > <= >=)) (wasm-emit-comparison-tree s))
        ((eq? (car s) '%wide<) (wasm-wide-less (wasm-word-of (cadr s)) (wasm-word-of (caddr s))))
        ((memq (car s) '(%record-cas! %record-word-cas!))      ; only one processor
         (let* ((words (map wasm-word-of (cdr s))) (place (wasm-in-local 'i `(i32.wrap_i64 (i64.add ,(car words) ,(cadr words)))))
                (c (wasm-in-local 'i `(i64.eq (i64.load 6 ,place) ,(caddr words)))))
           (wasm-out! `(if ,c ((i64.store 6 ,place ,(cadddr words)))))
           c))
        ((assq (car s) '((%sum-fits? + . #t) (%difference-fits? - . #t) (%product-fits? * . #t) (%fx-sum-fits? + . #f) (%fx-difference-fits? - . #f) (%fx-product-fits? * . #f))) =>
         (lambda (e)
           (let ((a (wasm-word-of (cadr s))) (b (wasm-word-of (caddr s))) (c (wasm-new-local 'i)))
             (define (test)
               (wasm-set-local! c '(i 1))
               (wasm-emit-fixnum-operation (wasm-new-local 'L) (cadr e) a b (lambda () (wasm-set-local! c '(i 0)))))
             (if (cddr e) (begin (wasm-set-local! c '(i 0)) (wasm-out! `(if ,(wasm-both-fixnums a b) ,(wasm-collected test)))) (test))
             c)))
        ((table-ref wasm-templates (car s) #f) (wasm-template-tree (car s) (cdr s)))
        (else (wasm-out! (wasm-missing (string-append "the operation " (symbol->string (car s))))) '(i 0))))

;; ---- Segments --------------------------------------------------------------------------------------------------------------------

;; What a segment is, what it saves and where it tests, src/cut.scm has decided (docs/LOWER-IR.md). Here it becomes a function: that of an entry gets self and
;; the arguments, one that is returned to the result, and the others their parameters. What else they need is on the stack.
(define wasm-procedure-name "")
(define (wasm-segment-function s)             ; a segment gets it when it is mentioned first
  (or (segment-name s)
      (let* ((l (segment-label s)) (params (segment-params s))
             (f (if l (wasm-new-function (string-append wasm-procedure-name " " (symbol->string (ir-name l)))
                                         (string-append "ii" (string-append* (map (lambda (v) (symbol->string (wasm-tree-type v))) params)) ">"))
                    (wasm-new-function (string-append wasm-procedure-name " return " (number->string (segment-number s))) "iiL>"))))
        (set-segment-name! s f)
        (if l (wasm-note-frame! f (append params (segment-frame s)) (and (eq? (segment-kind s) 'loop) (label-line l)) '()))
        f)))
(define (wasm-return-function s line origin)
  (or (segment-name s) (let ((f (wasm-segment-function s))) (wasm-note-frame! f (segment-frame s) line origin) f)))

(define (wasm-write-segment! s)
  (define kind (segment-kind s))
  (define params (segment-params s))
  (define frame (segment-frame s))
  (define first (if (eq? kind 'return) 1 0))      ; above is where to return to
  (define (place i) `(i64.load ,(* 8 (+ i first)) ,wasm-sp))
  (define (used? v) (table-ref wasm-local-places (var-id v) #f))
  (wasm-write-function! (wasm-segment-function s) (case kind ((entry) (append '(#f #f #f) params)) ((return) '(#f #f value)) (else (append '(#f #f) params)))
    (lambda ()
      (set! this-segment s) (set! quiet? (segment-quiet s))
      (wasm-bind-self! (cond ((eq? kind 'entry) '(local.get 2)) ((any pack? frame) (wasm-new-local 'L)) (else #f)))
      (if (eq? kind 'entry)
          (for-each (lambda (p i) (if (flonum-var? p) (wasm-set-local! (begin (table-delete! wasm-local-places (var-id p)) (wasm-local-of p)) (wasm-flonum-value `(local.get ,(+ i 3))))))
                    params (iota (length params))))
      (match (segment-test s)
        (('space n) (wasm-emit-space-test n))      ; the frame is still there if this function is called again
        (_ (if (and (segment-interrupts? s) wasm-threaded?) (wasm-emit-space-test 0))))
      (if (and (eq? kind 'return) (car params)) (wasm-store-result! (car params) 'w '(local.get 2)))
      (let ((code (wasm-collected (lambda () (wasm-emit-tail-tree (segment-body s))))))      ; now we know what it uses
        (for-each (lambda (v i)
                    (cond ((hole? v))
                          ((pack? v) (wasm-set-local! wasm-self-tree (place i))
                                     (for-each (lambda (e) (if (used? (car e)) (wasm-emit-operation (car e) (cdr e)))) (pack-vars v)))
                          ((used? v) (wasm-store-result! v 'w (place i)))))
                  frame (iota (length frame)))
        (if (not (eq? kind 'entry)) (if (> (+ first (length frame)) 0) (wasm-set-local! wasm-sp `(i32.add ,wasm-sp (i ,(* 8 (+ first (length frame))))))))
        (for-each wasm-out! code)))))

;; Push what is not there yet: values are trees, or #f. where: the slot of the function that is returned to, 'same if it is there, or #f
(define (wasm-stores stores) (map (lambda (a) (and a (wasm-word-of a))) stores))
(define (wasm-push! values where)
  (define first (if where 1 0))
  (if (> (+ first (length values)) 0) (wasm-set-local! wasm-sp `(i32.sub ,wasm-sp (i ,(* 8 (+ first (length values)))))))
  (if (fixnum? where) (wasm-out! `(i64.store 0 ,wasm-sp ,(wasm-slot-word where))))
  (for-each (lambda (w i) (if w (wasm-out! `(i64.store ,(* 8 (+ i first)) ,wasm-sp ,w)))) values (iota (length values))))
(define (wasm-jump-to-segment s stores args)
  (let ((f (wasm-segment-function s)) (values (wasm-stores stores)) (trees (map wasm-value-for (segment-params s) args)))
    (wasm-push! values #f)
    (wasm-out! `(return_call ,f ,wasm-sp ,wasm-hp ,@trees))))

(define wasm-threaded? #f)                    ; can the program start threads? Then each test brings the next alarm nearer, and loops that need no space test, too
(define (wasm-emit-tick!) (if wasm-threaded? (wasm-out! '(global.set limit (i32.add (global.get limit) (i 16))))))
(define (wasm-space-lacks? words)
  (define limit (if quiet? `(i ,wasm-reserve) '(global.get limit)))
  `(i32.lt_s (i32.sub ,wasm-sp ,wasm-hp) ,(if (= words 0) limit `(i32.add ,limit (i ,(* 8 words))))))       ; words: beyond the reserve
(define (wasm-emit-space-test words)          ; before anything has happened: the parameters are still what they were
  ;; In quiet code (see backend-c.scm) the test looks only for room, not at `limit', which an alarm makes huge; $pause is told.
  (if (not quiet?) (wasm-emit-tick!))
  (wasm-out! `(if ,(wasm-space-lacks? words)
             (,@(if quiet? '((global.set quiet (i 1))) '())
              ,(if wasm-returned-to? `(return_call $retry-return ,wasm-sp ,wasm-hp (local.get 2) (i ,(* 8 words)))
                   (wasm-retry-tree wasm-this-function wasm-sp wasm-hp
                               (map (lambda (i) `(local.get ,i)) (iota (- (string-length (wasm-function-signature wasm-this-function)) 1)))
                               `(i ,(* 8 words))))))))
(define (wasm-bind-self! place) (set! wasm-self-tree place))

(define (wasm-emit-tail-tree t)
  (case (car t)
    ((let) (set! blamed (cddddr t)) (wasm-emit-operation (cadr t) (caddr t)) (wasm-emit-tail-tree (cadddr t)))
    ((do)
     (match (cadr t)
       (('%check tests blame a b) (set! blamed (cdddr t)) (wasm-emit-check! tests blame a b))
       (('%space n) (wasm-emit-space-test n))
       (s (set! blamed (cdddr t)) (wasm-emit-operation #f s)))
     (wasm-emit-tail-tree (caddr t)))
    ((return)
     (if low-level? (wasm-out! (case this-result ((void) '(return)) ((double) `(return ,(wasm-double-of (cadr t)))) (else `(return ,(wasm-word-of (cadr t))))))
         (let ((w (wasm-word-of (cadr t))))
           (wasm-out! `(return_call_indirect "iiL>" ,wasm-sp ,wasm-hp ,w (i32.shr_u (i32.load 0 ,wasm-sp) (i 3)))))))
    ((if)
     (set! blamed (cddddr t))
     (let ((c (wasm-emit-condition (cadr t))))
       (wasm-out! `(if ,c ,(wasm-collected (lambda () (wasm-emit-tail-tree (caddr t)))) ,(wasm-collected (lambda () (wasm-emit-tail-tree (cadddr t))))))))
    ((tail) (set! blamed (cdddr t)) (wasm-emit-jump-tree (cadr t) (wasm-call-arguments (cadr t) (caddr t))))
    ((call)
     (match t
       ((_ x f args back (how rare? . stores) who line . origin)
        (let* ((values (wasm-stores stores)) (trees (wasm-call-arguments f args)) (function (wasm-return-function back line origin)))
          (wasm-push! values (if (eq? how 'same) 'same (wasm-slot-of function)))
          (set! blamed who)
          (wasm-emit-jump-tree f trees)))))
    ((join)
     (match t
       ((_ j params after body)
        (know-label! j #f params after)
        (if (eq? (car after) 'nowhere) (wasm-emit-tail-tree body)
            (begin
              (wasm-out! `(block ,j ,@(wasm-collected (lambda () (wasm-emit-tail-tree body)))))
              (wasm-emit-tail-tree after))))))
    ((loop)
     (match t
       ((_ l params inits body . again)
        (know-label! l #t params body)
        (if inits (wasm-assign-all! params inits))
        (wasm-emit-loop l params body (and (pair? again) (car again))))))
    ((goto) (wasm-assign-all! (cadr (cdr (assq (cadr t) label-code))) (cddr t)) (wasm-out! `(br ,(cadr t))))
    ((jump) (wasm-jump-to-segment (cadr t) (caddr t) (cdddr t)))
    (else (error "WebAssembly back end: unknown expression" (car t)))))

(define (wasm-emit-loop l params body poll)        ; poll: see settle.scm. Without threads nobody interrupts, and a loop that takes no space needs no test
  (define outer quiet?)
  (set! quiet? (label-quiet? l))
  (wasm-out! `(loop ,l ,@(wasm-collected (lambda ()
     (when (and poll (or (car poll) wasm-threaded?))
       (if (not quiet?) (wasm-emit-tick!))
       (wasm-out! `(if ,(wasm-space-lacks? (or (car poll) 0)) ,(wasm-collected (lambda () (wasm-emit-tail-tree (cdr poll)))))))
     (wasm-emit-tail-tree body)))))
  (set! quiet? outer))

(define (wasm-assign-all! params args)        ; as if all at once
  (define all (moves-for params args list)) (define moves (cdr all)) (define clash? (car all))
  (define trees (map (lambda (m) (wasm-value-for (car m) (cadr m))) moves))
  (define values (if clash? (map (lambda (m t) (wasm-in-local (wasm-tree-type (car m)) t)) moves trees) trees))
  (for-each (lambda (m t) (wasm-set-local! (wasm-local-of (car m)) t)) moves values))

;; ---- Calls -------------------------------------------------------------------------------------------------------------------------------

(define (wasm-call-arguments f args)          ; (closure argument ...)
  (define closure
    (cond ((and (pair? f) (memq (car f) '(known blamed))) (if (pair? (cddr f)) (wasm-word-of (caddr f)) '(l 5)))
          (else (wasm-word-of (if (and (pair? f) (eq? (car f) 'unchecked)) (cadr f) f)))))
  (let ((words (map wasm-word-of args))) (cons closure words)))
(define (wasm-emit-jump-tree f trees)
  (if (and (pair? f) (memq (car f) '(known blamed)))
      (wasm-out! `(return_call ,(if (eq? (cadr f) '%trap) (wasm-runtime-function '$trap) (wasm-entry-function (cadr f)))
                               ,wasm-sp ,wasm-hp ,(if (eq? (car f) 'blamed) (wasm-blamed-tree) (car trees)) ,@(cdr trees)))
      (let* ((closure (car trees)) (n (length (cdr trees))))
        (if (<= n max-taken)
            (wasm-out! `(if ,(wasm-takes-exactly? closure n) ((return_call_indirect ,(wasm-procedure-signature n) ,wasm-sp ,wasm-hp ,@trees ,(wasm-slot-in (wasm-field-of closure 1)))))))
        (for-each (lambda (w i) (wasm-out! `(i64.store ,(+ wasm-more-base (* 8 i)) (i 0) ,w))) (cdr trees) (iota n))
        (wasm-out! `(global.set argc (i ,n)))
        (wasm-out! `(global.set who ,(wasm-blamed-tree)))
        (wasm-out! `(return_call $call-other ,wasm-sp ,wasm-hp ,closure)))))

;; ---- Procedures ------------------------------------------------------------------------------------------------------------------------------

(define (wasm-write-procedure! proc)
  (match proc
    ((_ label params rest? nfree body info)
     (set! wasm-procedure-name (symbol->string label))
     (set! wasm-in-program? (let ((place (car (cadddr info)))) (and place (not (in-library? place)) #t)))
     (start-cut! 0) (set! label-code '())
     (set! with-clauses '()) (set! clause? (table-has? clause-of label)) (set! captured-by-all (if clause? nfree 0))
     (table-clear! join-costs) (table-clear! join-heaps)
     (set! credit #f)
     (wasm-describe! label info)
     (table-set! wasm-descriptions label this-info)
     (if (not (table-ref clause-entries label #f))         ; nobody calls that directly
         (let* ((plain body) (body (annotate-live body)) (f (wasm-entry-function label)) (direct (direct-version label))
                (start (if (eq? direct 'entry) (wasm-new-function (string-append wasm-procedure-name " slow") (wasm-function-signature f)) f)))      ; direct-wasm.scm writes f
           (define first? (tests-first? label rest?))
           (define tested (if first? body (place-tests body)))
           (if (not first?) (check-tests label tested))
           (wasm-note-frame! f params #f '())
           (if (not (eq? start f)) (wasm-note-frame! start params #f '()))
           (let ((s (request-entry! params tested first?)))
             (set-segment-name! s start)
             (if direct (wasm-prepare-direct! label params (> nfree 0) s body plain)))
           (for-each wasm-write-segment! (finished-segments label)))))))

(define (wasm-write-low-procedure! p f)
  (match p
    ((_ name params result body)
     (set! low-level? #t) (set! this-result result) (set! label-code '())
     (set! wasm-statements '()) (set! wasm-local-types '()) (set! wasm-local-places (make-table)) (set! wasm-local-count 0)
     (for-each (lambda (p)
                 (define (next!) (set! wasm-local-count (+ wasm-local-count 1)) `(local.get ,(- wasm-local-count 1)))
                 (table-set! wasm-local-places (var-id (car p)) (if (eq? (cadr p) 'wide) (let* ((low (next!)) (high (next!))) (list 'wide low high)) (next!))))
               params)
     (let ((code (if (eq? result 'wide) (list (wasm-missing (symbol->string name)))
                     (wasm-collected (lambda () (wasm-emit-tail-tree body))))))
       (wasm-define-function! f (reverse wasm-local-types) '() code))
     (set! low-level? #f))))
(define (wasm-low-signature params result)
  (define (letter type) (case type ((double) "D") ((wide) "LL") (else "L")))
  (string-append (string-append* (map (lambda (p) (letter (cadr p))) params)) ">" (if (eq? result 'void) "" (letter result))))

;; ---- The whole program ----------------------------------------------------------------------------------------------------------------------------

(define (wasm-generate checked port)
  (define program (believed checked))    ; src/improve.scm: promises have served
  (define all (cddr program)) (define procs (remove low? all))
  (define candidates (make-table))        ; --cold: the names of the program's procedures
  (set! wasm-threaded? (or wasm-with-modules? (if wasm-side-module #t #f) (any (lambda (p) (memq (cadr p) '(%new-thread %new-thread/start-1))) procs)))
  (reset-backend!)
  (set! target wasm-target) (set! for-module? #f)
  (set! stop-often? (let ((n (environment-variable "TOWER_STOPS"))) (and n (string->number n))))      ; every nth test
  (set! c-image (new-image (cadr program) #t #t))          ; one array for all but descriptions
  (set! array-of-closures (image-data c-image))
  (set! image-noted-array (and (wasm-moving?) (image-data c-image))) (set! image-starts '())
  (forget-inlined!)
  (set! image-names-later? (and no-eval? (not wasm-with-modules?) (not wasm-side-module) (not wasm-lazy-unit)))
  (set! image-mentioned (make-table)) (set! image-unnamed '()) (set! wasm-assigned (make-table))
  (set! image-described (make-table)) (set! image-described-symbols '()) (set! wasm-names-from 0) (set! wasm-names-to 0)
  (set! image-described-array #f)
  (set! wasm-info (new-array 'info 0)) (set! wasm-debug-entries '()) (set! wasm-descriptions (make-table)) (set! wasm-restarts (make-table))
  (set! wasm-frame-name-words (make-table))
  (if (not (or wasm-with-modules? wasm-side-module)) (set! image-described-array wasm-info))
  (set! image-described-strings (and (wasm-debug-apart?) (make-table)))
  (set! wasm-no-names (wasm-among-descriptions (lambda () (info-constant! '()))))
  (set! wasm-quiet? #f) (set! wasm-quiet-description #f)
  (set! wasm-entries (make-table)) (set! wasm-general (make-table)) (set! wasm-named (make-table))
  (set! wasm-rest-labels (make-table)) (set! wasm-parameter-counts (make-table)) (set! wasm-retries (make-table))
  (set! wasm-todo '()) (set! missing-in-wasm '()) (set! low-level? #f)
  (for-each (lambda (p)
              (table-set! arities (cadr p) (and (not (cadddr p)) (length (caddr p))))
              (table-set! wasm-rest-labels (cadr p) (cadddr p))
              (table-set! wasm-parameter-counts (cadr p) (length (caddr p))))
            procs)
  (set! wasm-import-place js-import-place)
  (wasm-reset-assembler! (if wasm-side-module '() (append wasm-system-calls (js-imports))) (wasm-runtime-globals 0 0 0 0 0 0 0 0))
  (set! wasm-late-calls (if (wasm-moving?) '() #f))
  (set! wasm-prologue #f) (set! wasm-note-calls #f)
  (if (wasm-splitting?)
      (begin
        (wasm-cold-reset!)
        (set! wasm-globals (append wasm-globals (wasm-cold-globals 0)))
        (for-each (lambda (p) (table-set! candidates (symbol->string (cadr p)) #t)) procs)
        (if wasm-cold-record?
            (set! wasm-prologue (lambda (f) (wasm-record-statements candidates (wasm-function-name f))))
            (set! wasm-note-calls wasm-note-calls!))))
  (if (wasm-debug-apart?) (set! wasm-globals (append wasm-globals (wasm-debug-globals))))
  (if (wasm-pack?) (begin (set! wasm-globals (append wasm-globals (wasm-packed-globals 0)))))
  (if wasm-side-module (wasm-start-side-module!))
  (wasm-add-operations!)
  (wasm-define-templates!)
  (wasm-add-templates! (js-templates))
  (set! wasm-runtime (wasm-make-runtime))
  (set! wasm-function-named wasm-runtime-function)
  (table-set! wasm-asm-special 'procedure (lambda (x) (error "not a value:" x)))
  (for-each (lambda (p)
              (let ((f (wasm-new-function (symbol->string (cadr p)) (wasm-low-signature (caddr p) (cadddr p)))))
                (table-set! wasm-named (cadr p) f)
                (wasm-later! (lambda () (wasm-write-low-procedure! p f)))))
            (filter low? all))
  (set! wasm-function-named (lambda (name) (if (pair? name) (wasm-entry-function (cadr name)) (wasm-runtime-function name))))
  (find-direct-procedures! procs)
  (set! wasm-directs '()) (set! wasm-directs-by-label (make-table)) (set! wasm-direct-functions (make-table)) (set! wasm-stops (make-table)) (set! wasm-pauses '())
  (for-each wasm-write-procedure! procs)
  (set! wasm-directs (reverse wasm-directs))
  (for-each wasm-write-direct! wasm-directs)
  (for-each (lambda (d) (if (eq? (direct-version (wasm-direct-label d)) 'entry) (wasm-write-direct-entry! d))) wasm-directs)
  (for-each (lambda (s) (image-symbol! c-image (car s))) (cadr program))      ; a program may ask for these by a name that it computes
  (if wasm-side-module (wasm-finish-side-module! port)
  (let ((start (wasm-runtime-function '_start)) (resume (wasm-runtime-function '_resume))
        (back (and (pair? js-signatures) (wasm-runtime-function '_back)))
        (sync (and (pair? js-signatures) (wasm-runtime-function '_sync))))
    (if wasm-with-modules? (wasm-keep-all-runtime!))
    (if (wasm-moving?) (begin (wasm-runtime-function '$wasm-cold-now) (wasm-runtime-function '$cold-general) (wasm-entry-function '%cold-wait)))
    (wasm-run-todo!)
    (let* ((split (if (wasm-moving?)
                      (begin
                        ;; all closures of the data, so that all slots that others hold are known
                        (let again ((size -1))
                          (let ((now (array-size (image-data c-image))))
                            (when (or (pair? wasm-todo) (not (= size now)))
                              (let loop ((i 0)) (when (< i now) (wasm-word-tree (vector-ref (array-words (image-data c-image)) i)) (loop (+ i 1))))
                              (wasm-run-todo!)
                              (again now))))
                        (wasm-make-stubs! (wasm-cold-procedures candidates procs (reverse wasm-functions)
                                            (lambda (f) (or (table-ref wasm-named (string->symbol (wasm-function-name f)) #f)
                                                            (string-prefix? "retry " (wasm-function-name f)) (string-prefix? "restart " (wasm-function-name f)))))
                                          ;; what modules import by name
                                          (if wasm-with-modules? (map (lambda (e) (wasm-entry-function (car e))) (wasm-exported-entries)) '())))
                      #f))
           (array (image-data c-image)) (data (wasm-new-bytes))
           (debug-section #f) (packed-at 0))
      ;; Closures in the data can be the only ones to mention a function; so words are made until there is nothing new.
      (define (words)
        (for-each (lambda (s) (array-put! (cadddr s) (+ (cadr s) 3) (fixnum-word 0)))      ; the hashes: see $adopt-symbol
                  (map cdr (table->list (image-symbols c-image))))
        (let loop ((i 0) (l '())) (if (< i (array-size array)) (loop (+ i 1) (cons (wasm-word-tree (vector-ref (array-words array) i)) l)) (reverse l))))
      (define trees
        (let again ()
          (let ((size (array-size array)) (l (words)))
            (if (and (null? wasm-todo) (= size (array-size array)))
              (if (and (null? image-unnamed) (null? image-described-symbols))
                  l
                  (begin (if (pair? image-described-symbols) (wasm-resolve-described!)) (wasm-name-symbols!) (again)))
                (begin
                  (let loop () (when (pair? wasm-todo) (let ((write! (car wasm-todo))) (set! wasm-todo (cdr wasm-todo)) (write!) (loop))))
                  (again))))))
      (define all-symbols              ; those of the table: without a name, nobody looks for one
        (map cdr (filter (lambda (s) (not (wasm-nameless? (car s))))
                         (table->list (image-symbols c-image)))))
      (define (put-tree! t)
        (match (cadr t)
          (('raw high low) (wasm-put-word! data high low))
          (('fix n) (wasm-put-word! data 0 (* 8 n)))
          (('fix n slot) (wasm-put-word! data 0 (* 8 n)))
          (('raw high low slot) (wasm-put-word! data high low))
          (n (wasm-put-word! data 0 n))))
      (for-each put-tree! trees)
      (if split
          (wasm-check-pointers! split (array-words array) (array-size array)
                                (append all-symbols (map (lambda (i) (vector-ref (array-words wasm-info) i)) (iota (array-size wasm-info))))
                                wasm-functions))
      (let ((end (+ wasm-base (* 8 (length trees)))) (n (length all-symbols)))
        (for-each (lambda (w) (put-tree! (wasm-word-tree w))) all-symbols)
        (set! wasm-info-place (+ end (* 8 n)))
        (let loop ((i 0)) (when (< i (array-size wasm-info)) (put-tree! (wasm-word-tree (vector-ref (array-words wasm-info) i))) (loop (+ i 1))))
        (let* ((table (+ wasm-info-place (* 8 (array-size wasm-info)))) (functions (wasm-code-table data))
               (record (+ table (* 8 functions)))
               (record-bytes (if wasm-cold-record? (* 8 (quotient (+ (length wasm-recorded) 7) 8)) 0)))
          (if (wasm-debug-apart?) (set! debug-section (wasm-debug-apart! data (- wasm-info-place wasm-base) (wasm-bytes-fill data))))
          (let loop ((i 0)) (when (< i (quotient record-bytes 8)) (wasm-put-word! data 0 0) (loop (+ i 1))))
          (if (wasm-pack?) (set! packed-at (wasm-pack! data all-symbols (if split (cadddr split) '()))))
          (let ((names-base (if (wasm-debug-apart?) wasm-info-place wasm-base)))
            (set! wasm-globals (wasm-runtime-globals (+ wasm-base (wasm-bytes-fill data)) end n wasm-info-place table functions
                                                     (+ names-base (* 8 wasm-names-from)) (+ names-base (* 8 wasm-names-to)))))
          (if (wasm-splitting?) (set! wasm-globals (append wasm-globals (wasm-cold-globals record))))
          (if (wasm-debug-apart?) (set! wasm-globals (append wasm-globals (wasm-debug-globals))))
          (if (wasm-pack?) (set! wasm-globals (append wasm-globals (wasm-packed-globals packed-at))))
          (set! wasm-globals (append wasm-globals (reverse wasm-pauses)))      ; direct functions: after the others added before they were written
          (if (wasm-splitting?) (set! wasm-globals (append wasm-globals (wasm-there-globals))))
          (if (or (wasm-debug-apart?) (not (= packed-at 0))) (set! wasm-sparse-data #t))))
      (if (and wasm-snapshot? (or split wasm-with-modules?)) (error "--snapshot is for a program in one file"))
      (for-each (lambda (g)          ; see wasm-snapshot-saved; `there' globals are those of a program in several files
                  (if (and (not split) (not wasm-with-modules?) (not wasm-side-module)
                           (not (memq (car g) wasm-snapshot-saved)) (not (memq (car g) wasm-snapshot-reset))
                           (not (string-prefix? "pause " (symbol->string (car g)))))
                      (error "a global that --snapshot neither saves nor resets, see wasm-runtime.scm:" (car g))))
                wasm-globals)
      (let ((pages (+ 1 (quotient (+ wasm-base (wasm-bytes-fill data)) 65536)))
            (entry-points (lambda () (append (list (list "_start" 0 (wasm-function-index start)) (list "_resume" 0 (wasm-function-index resume)) (list "memory" 2 0))
                                             ;; for who measures (the option measure of tower.js)
                                             (map (lambda (name global) (list name 3 (wasm-global-index global)))
                                                  '("wasm-live" "wasm-collections" "wasm-space") '(live collections size))
                                             ;; for the loader, which has its own turns: see $breath-due
                                             (if (js-bridged?)
                                                 (map (lambda (g) (list (symbol->string g) 3 (wasm-global-index g))) '(held long-breath))
                                                 '())
                                             ;; for the loader: has the program come to its end? see %js-linger
                                             (if (js-bridged?) (list (list "lingers" 3 (wasm-global-index 'lingers))) '())
                                             (if back (list (list "_back" 0 (wasm-function-index back)) (list "_sync" 0 (wasm-function-index sync))) '())
                                             (if wasm-snapshot?
                                                 (map (lambda (g) (list (string-append "=" (symbol->string (car g))) 3 (wasm-global-index (car g))))
                                                      (filter (lambda (g) (memq (car g) wasm-snapshot-saved)) wasm-globals))
                                                 '())))))
      (if split
          (wasm-write-split split port data pages (if wasm-with-modules? wasm-program-exports entry-points) (if wasm-with-modules? (wasm-program-sections) '()))
      (wasm-write port wasm-base data pages
                  (let ((l (if wasm-with-modules? (wasm-program-exports) (entry-points))))
                    (if wasm-cold-record?
                        (wasm-distinct-exports (cons (list "wasm-profile" 3 (wasm-global-index 'wasm-profile)) l))
                        l))
                  (append (if wasm-with-modules? (wasm-program-sections) '())
                          (if wasm-cold-record?
                              (list (cons "profile" (wasm-recorded-lines)))
                              '()))))
      (if debug-section (write-string debug-section port)))))))
