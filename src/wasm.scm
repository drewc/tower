;; An assembler for WebAssembly: from S-expressions to the bytes of a module. No other program is needed.
;;
;; The code is written as trees, operands inside of their operation, as in the text format of WebAssembly:
;;
;;     (i64.add (local.get 3) (i64.const 1))
;;
;; What is shorter or different here:
;;     x                       a symbol: the local variable of that name, in a function written by hand
;;     (i n) (l n)             i32.const, i64.const
;;     (l (fix n))             the word of the fixnum n;  (l (raw high low)): two halves of 32 bits
;;     (d x)                   f64.const, x is a flonum
;;     (set x e)               local.set
;;     (set-both x y e)        the two results of e: the first becomes x
;;     (if c (s ...) (s ...))  statements;  (choose type c a b): the same with a value
;;     (block l s ...) (loop l s ...) (br l) (br_table (l ...) l e)     l: any object, compared with eq?
;;     (call f e ...) (return_call f e ...)      f: a function, or the name of one
;;     (return_call_indirect signature e ... index)
;;     (T.load offset address) (T.store offset address value)
;; A signature is a string, such as "iiL>L": parameters, >, results; i is i32, L is i64, D is f64.

;; ---- Bytes ------------------------------------------------------------------------------

(define-record wasm-bytes string fill)
(define (wasm-new-bytes) (make-wasm-bytes (make-string 256 0) 0))
(define (wasm-bytes-reserve! b n)
  (let ((need (+ (wasm-bytes-fill b) n)) (size (string-length (wasm-bytes-string b))))
    (if (> need size)
        (let ((new (make-string (* 2 need) 0)))
          (string-copy! new 0 (wasm-bytes-string b) 0 (wasm-bytes-fill b))
          (set-wasm-bytes-string! b new)))))
(define (wasm-put-byte! b x)
  (wasm-bytes-reserve! b 1)
  (byte-set! (wasm-bytes-string b) (wasm-bytes-fill b) x)
  (set-wasm-bytes-fill! b (+ (wasm-bytes-fill b) 1)))
(define (wasm-put-string! b s) (wasm-put-part! b s (string-length s)))
(define (wasm-put-part! b s n)
  (wasm-bytes-reserve! b n)
  (string-copy! (wasm-bytes-string b) (wasm-bytes-fill b) s 0 n)
  (set-wasm-bytes-fill! b (+ (wasm-bytes-fill b) n)))
(define (wasm-put-bytes! b other) (wasm-put-part! b (wasm-bytes-string other) (wasm-bytes-fill other)))

(define (wasm-put-unsigned! b n)              ; LEB128
  (if (< n 128) (wasm-put-byte! b n)
      (begin (wasm-put-byte! b (bitwise-or 128 (bitwise-and n 127))) (wasm-put-unsigned! b (shift-right n 7)))))
(define (wasm-put-signed! b n)
  (let ((low (bitwise-and n 127)) (rest (shift-right n 7)))
    (if (= rest (if (< low 64) 0 -1)) (wasm-put-byte! b low)
        (begin (wasm-put-byte! b (bitwise-or 128 low)) (wasm-put-signed! b rest)))))
;; The same for the word of the fixnum n, 8 n, which may be no fixnum itself...
(define (wasm-put-signed-fix! b n)
  (let ((low (shift-left (bitwise-and n 15) 3)) (rest (shift-right n 4)))
    (if (= rest (if (< low 64) 0 -1)) (wasm-put-byte! b low)
        (begin (wasm-put-byte! b (bitwise-or 128 low)) (wasm-put-signed! b rest)))))
;; ... and for any 64 bits.
(define (wasm-put-signed-raw! b high low)
  (let loop ((high (if (>= high #x80000000) (- high #x100000000) high)) (low low))
    (if (= high (if (< low #x80000000) 0 -1))
        (wasm-put-signed! b (if (= high 0) low (- low #x100000000)))
        (begin (wasm-put-byte! b (bitwise-or 128 (bitwise-and low 127)))
               (loop (shift-right high 7) (bitwise-or (shift-right low 7) (shift-left (bitwise-and high 127) 25)))))))
(define (wasm-put-word! b high low)           ; 8 bytes, the lowest first
  (define (half n) (for-each (lambda (s) (wasm-put-byte! b (bitwise-and (shift-right n s) 255))) '(0 8 16 24)))
  (half low) (half high))
(define (wasm-put-name! b s) (wasm-put-unsigned! b (string-length s)) (wasm-put-string! b s))

;; ---- Functions and types --------------------------------------------------------------------

(define-record wasm-function
  name                                   ; a string, for people: profilers and backtraces of the engine show it
  signature
  index
  slot                                   ; in the table for indirect calls, or #f
  code)                                  ; bytes

(define wasm-functions '())              ; the last one first
(define wasm-function-count 0)
(define wasm-imports '())                ; ((name . signature) ...)
(define (wasm-import-place name) #f)    ; (module . field) of an import that is not of WASI: set by backend-wasm.scm
(define wasm-types (make-table))         ; signature -> index
(define wasm-type-list '())
(define wasm-slots '())                  ; functions in the table, the last one first
(define wasm-slot-count 1)               ; 0 is none
(define wasm-globals '())                ; ((name type value mutable?) ...) in order

(define (wasm-reset-assembler! imports globals)
  (set! wasm-imports imports) (set! wasm-globals globals)
  (set! wasm-functions '()) (set! wasm-function-count (length imports))
  (set! wasm-types (make-table)) (set! wasm-type-list '())
  (set! wasm-slots '()) (set! wasm-slot-count 1))

(define (wasm-type-index signature)
  (or (table-ref wasm-types signature #f)
      (let ((n (length wasm-type-list)))
        (table-set! wasm-types signature n)
        (set! wasm-type-list (cons signature wasm-type-list))
        n)))
(define (wasm-new-function name signature)
  (let ((f (make-wasm-function name signature wasm-function-count #f #f)))
    (set! wasm-function-count (+ wasm-function-count 1))
    (set! wasm-functions (cons f wasm-functions))
    f))
(define (wasm-slot-of f)
  (or (wasm-function-slot f)
      (let ((n wasm-slot-count))
        (set-wasm-function-slot! f n)
        (set! wasm-slot-count (+ n 1))
        (set! wasm-slots (cons f wasm-slots))
        n)))

(define (wasm-value-type c) (case c ((#\i i) #x7F) ((#\L L) #x7E) ((#\D D) #x7C) (else (error "no such type in WebAssembly:" c))))

;; ---- Code ----------------------------------------------------------------------------------------

(define wasm-operations                  ; operands, then the operation
  (let ((t (make-table)))
    (for-each (lambda (e) (table-set! t (car e) (cdr e)))
      '((unreachable 0) (return 15) (drop 26) (select 27)
        (i32.eqz 69) (i32.eq 70) (i32.ne 71) (i32.lt_s 72) (i32.lt_u 73) (i32.gt_s 74) (i32.gt_u 75) (i32.le_s 76) (i32.le_u 77) (i32.ge_s 78) (i32.ge_u 79)
        (i64.eqz 80) (i64.eq 81) (i64.ne 82) (i64.lt_s 83) (i64.lt_u 84) (i64.gt_s 85) (i64.gt_u 86) (i64.le_s 87) (i64.le_u 88) (i64.ge_s 89) (i64.ge_u 90)
        (f64.eq 97) (f64.ne 98) (f64.lt 99) (f64.gt 100) (f64.le 101) (f64.ge 102)
        (i32.add 106) (i32.sub 107) (i32.mul 108) (i32.div_u 110) (i32.rem_u 112) (i32.and 113) (i32.or 114) (i32.xor 115) (i32.shl 116) (i32.shr_s 117) (i32.shr_u 118)
        (i64.clz 121) (i64.ctz 122) (i64.add 124) (i64.sub 125) (i64.mul 126) (i64.div_s 127) (i64.div_u 128) (i64.rem_s 129) (i64.rem_u 130)
        (i64.and 131) (i64.or 132) (i64.xor 133) (i64.shl 134) (i64.shr_s 135) (i64.shr_u 136) (i64.rotl 137) (i64.rotr 138)
        (f64.abs 153) (f64.neg 154) (f64.floor 156) (f64.sqrt 159) (f64.add 160) (f64.sub 161) (f64.mul 162) (f64.div 163)
        (i32.wrap_i64 167) (i64.trunc_f64_s 176) (i64.extend_i32_u 173) (i64.extend_i32_s 172) (f64.convert_i64_s 185)
        (i64.reinterpret_f64 189) (f64.reinterpret_i64 191) (f32.demote_f64 182) (f64.promote_f32 187)
        (memory.size 63 0) (memory.grow 64 0) (memory.copy 252 10 0 0) (memory.fill 252 11 0)))
    t))
(define wasm-memory-operations                ; (name code alignment)
  '((i32.load 40 2) (i64.load 41 3) (f64.load 43 3) (f32.load 42 2) (i32.load8_u 45 0) (i64.load8_u 49 0) (i64.load32_u 53 2)
    (i32.store 54 2) (i64.store 55 3) (f64.store 57 3) (f32.store 56 2) (i32.store8 58 0) (i64.store8 60 0)))

(define wasm-asm-code #f)                     ; the function being assembled
(define wasm-asm-labels '())                  ; around the current place, innermost first
(define wasm-asm-locals '())                  ; ((name . index) ...), if it is written by hand
(define wasm-asm-special (make-table))        ; what others add: name -> f, which gets the tree and returns another one
(define wasm-function-named #f)               ; name -> function, set by backend-wasm.scm
;; A side module (wasm-module.scm) learns only at the end which functions it imports, and so what number each function has: calls
;; then keep a place of five bytes, filled in by `wasm-number-functions!'. #f: the numbers are known when a function is made.
(define wasm-late-calls #f)              ; ((bytes position . function) ...)

(define (wasm-byte! x) (wasm-put-byte! wasm-asm-code x))
(define (wasm-unsigned! n) (wasm-put-unsigned! wasm-asm-code n))
(define (wasm-the-function f) (if (or (symbol? f) (pair? f)) (wasm-function-named f) f))
(define (wasm-local-index x) (if (fixnum? x) x (cdr (or (assq x wasm-asm-locals) (error "no such variable in a function of the runtime:" x)))))
(define (wasm-label-depth l) (or (list-index (lambda (x) (eq? x l)) wasm-asm-labels) (error "WebAssembly: a jump to a label that is not around it:" l)))
(define (wasm-asm-all l) (for-each wasm-asm l))
(define (wasm-asm-inside l statements)
  (set! wasm-asm-labels (cons l wasm-asm-labels))
  (wasm-asm-all statements)
  (set! wasm-asm-labels (cdr wasm-asm-labels)))

;; No function of ours takes more than wasm-max-parameters in WebAssembly, `sp' and `hp' among them. V8 12.4 on arm64 (node 22, Chrome 124) ends the
;; process when it compiles a return_call whose callee takes some 33 parameters more than the caller (is_int9, in LiftoffAssembler::PrepareTailCall).
;; The arguments beyond go through memory: the caller stores them, and the callee's first instructions take them into locals that have the
;; numbers which the parameters would have had, before anything can allocate, so the collector need not know of the place. It is the end of `more'
;; (wasm-runtime.scm): like that, it is of one instance, as is all of the memory.
(define wasm-max-parameters 26)
(define wasm-spill-slots 1024)                 ; at the end of `more'; `apply' stops before them: see $length-to-pass
(define (wasm-spill-at i) (+ wasm-more-base (* 8 (+ (- wasm-max-more wasm-spill-slots) (- i wasm-max-parameters)))))   ; of parameter i
(define (wasm-parameters signature) (string-index signature #\>))
(define (wasm-spill-access! type store? i)     ; the address, 0, is on the stack
  (wasm-byte! (case type ((#\i) (if store? 54 40)) ((#\L) (if store? 55 41)) (else (if store? 57 43))))
  (wasm-byte! (if (eqv? type #\i) 2 3))
  (wasm-unsigned! (wasm-spill-at i)))
;; The arguments of a call of a function of `signature', the last ones into memory, each as soon as it is evaluated.
;; Nothing may call while they are: a callee that made a call with many arguments of its own, or JavaScript that called
;; back into Scheme, would write over the places. The back end never emits a call there: it calls procedures of Scheme
;; by return_call alone, and what a call of the runtime returns is put into a local by a statement of its own.
;; wasm-storing-arguments is true while such arguments are written, and then a call is an error.
(define wasm-storing-arguments #f)
(define (wasm-asm-arguments signature arguments)
  (if (<= (wasm-parameters signature) wasm-max-parameters)
      (wasm-asm-all arguments)
      (begin
        (if (> (- (wasm-parameters signature) wasm-max-parameters) wasm-spill-slots) (error "WebAssembly: too many parameters:" signature))
        (if (< (length arguments) (wasm-parameters signature)) (error "WebAssembly: a call without all of its arguments:" signature))
        (set! wasm-storing-arguments #t)
        (let loop ((l arguments) (i 0))
          (cond ((= i (wasm-parameters signature)) (wasm-asm-all l) (set! wasm-storing-arguments #f))     ; the index of return_call_indirect
                ((< i wasm-max-parameters) (wasm-asm (car l)) (loop (cdr l) (+ i 1)))
                (else (wasm-byte! 65) (wasm-byte! 0) (wasm-asm (car l)) (wasm-spill-access! (string-ref signature i) #t i)
                      (loop (cdr l) (+ i 1))))))))

(define (wasm-asm x)
  (cond
   ((symbol? x) (wasm-byte! 32) (wasm-unsigned! (wasm-local-index x)))
   ((table-ref wasm-operations (car x) #f) => (lambda (codes) (wasm-asm-all (cdr x)) (for-each wasm-byte! codes)))
   ((assq (car x) wasm-memory-operations) =>
    (lambda (e) (wasm-asm-all (cddr x)) (wasm-byte! (cadr e)) (wasm-unsigned! (caddr e)) (wasm-unsigned! (cadr x))))
   (else
    (case (car x)
      ((local.get) (wasm-byte! 32) (wasm-unsigned! (cadr x)))
      ((set) (wasm-asm (caddr x)) (wasm-byte! 33) (wasm-unsigned! (wasm-local-index (cadr x))))
      ((set-both) (wasm-asm (cadddr x)) (for-each (lambda (y) (wasm-byte! 33) (wasm-unsigned! (wasm-local-index y))) (list (caddr x) (cadr x))))
      ((global.get) (wasm-byte! 35) (wasm-unsigned! (wasm-global-index (cadr x))))
      ((global.set) (wasm-asm (caddr x)) (wasm-byte! 36) (wasm-unsigned! (wasm-global-index (cadr x))))
      ((i) (wasm-byte! 65) (wasm-put-signed! wasm-asm-code (cadr x))
       (if (and wasm-note-calls (> (cadr x) 0)) (set! wasm-asm-refs (cons (cadr x) wasm-asm-refs))))
      ((l) (wasm-byte! 66) (wasm-put-literal! wasm-asm-code (cadr x))
       (if wasm-note-calls (wasm-note-literal! (cadr x))))
      ((d) (wasm-byte! 68) (wasm-put-word! wasm-asm-code (flonum-high (cadr x)) (flonum-low (cadr x))))
      ((block) (wasm-byte! 2) (wasm-byte! 64) (wasm-asm-inside (cadr x) (cddr x)) (wasm-byte! 11))
      ((loop) (wasm-byte! 3) (wasm-byte! 64) (wasm-asm-inside (cadr x) (cddr x)) (wasm-byte! 11))
      ((if)
       (wasm-asm (cadr x)) (wasm-byte! 4) (wasm-byte! 64)
       (wasm-asm-inside #f (caddr x))
       (when (and (pair? (cdddr x)) (pair? (cadddr x))) (wasm-byte! 5) (wasm-asm-inside #f (cadddr x)))
       (wasm-byte! 11))
      ((choose)
       (wasm-asm (caddr x)) (wasm-byte! 4) (wasm-byte! (wasm-value-type (cadr x)))
       (wasm-asm-inside #f (list (cadddr x))) (wasm-byte! 5) (wasm-asm-inside #f (cddddr x)) (wasm-byte! 11))
      ((br) (wasm-byte! 12) (wasm-unsigned! (wasm-label-depth (cadr x))))
      ((br_table)
       (wasm-asm (cadddr x)) (wasm-byte! 14) (wasm-unsigned! (length (cadr x)))
       (for-each (lambda (l) (wasm-unsigned! (wasm-label-depth l))) (cadr x)) (wasm-unsigned! (wasm-label-depth (caddr x))))
      ((call return_call)
       (if wasm-storing-arguments (error "WebAssembly: a call among the arguments of a call with many of them:" x))
       (let* ((f (cadr x))
              (i (and (symbol? f) (list-index (lambda (e) (eq? (car e) f)) wasm-imports)))
              ;; What is of the host, JavaScript or WASI, takes all of its parameters; a tail call of such a one with many is made a call.
              (of-host? (or i (wasm-import-place (string->symbol (wasm-function-name (wasm-the-function f))))))
              (signature (if i (cdr (list-ref wasm-imports i)) (wasm-function-signature (wasm-the-function f))))
              (long-host? (and of-host? (> (wasm-parameters signature) wasm-max-parameters))))
         (if of-host? (wasm-asm-all (cddr x)) (wasm-asm-arguments signature (cddr x)))
         (wasm-byte! (if (or (eq? (car x) 'call) long-host?) 16 18))
         (begin
           (cond (i (wasm-unsigned! i))
                 (wasm-late-calls
                  (set! wasm-late-calls (cons (cons wasm-asm-code (cons (wasm-bytes-fill wasm-asm-code) (wasm-the-function f))) wasm-late-calls))
                  (for-each wasm-byte! '(128 128 128 128 0)))
                 (else (wasm-unsigned! (wasm-function-index (wasm-the-function f)))))
           (if (and long-host? (eq? (car x) 'return_call)) (wasm-byte! 15)))))
      ((return_call_indirect) (wasm-asm-arguments (cadr x) (cddr x)) (wasm-byte! 19) (wasm-unsigned! (wasm-type-index (cadr x))) (wasm-byte! 0))
      ((seq) (wasm-asm-all (cdr x)))
      (else (let ((f (table-ref wasm-asm-special (car x) #f)))
              (if f (wasm-asm (f x)) (error "no such operation in WebAssembly:" x))))))))

;; --cold: what a function's code may refer to: an address of static data, as a number, or a slot of the table, as -1 - its number. A word
;; that has a slot in it then says so: (fix n slot), (raw high low slot). Of other numbers we take those that could be a pointer.
(define wasm-asm-refs '())
(define (wasm-note-literal! n)
  (cond ((fixnum? n) (if (and (> n 0) (not (= (remainder n 8) 0))) (set! wasm-asm-refs (cons n wasm-asm-refs))))
        ((eq? (car n) 'fix) (if (pair? (cddr n)) (set! wasm-asm-refs (cons (- -1 (caddr n)) wasm-asm-refs))))
        ((pair? (cdddr n)) (set! wasm-asm-refs (cons (- -1 (cadddr n)) wasm-asm-refs)))))

(define (wasm-put-literal! b n)
  (cond ((fixnum? n) (wasm-put-signed! b n))
        ((eq? (car n) 'fix) (wasm-put-signed-fix! b (cadr n)))
        (else (wasm-put-signed-raw! b (cadr n) (caddr n)))))
(define (wasm-global-index name)              ; a number stands for itself: a module's globals have no names
  (if (fixnum? name) name (or (list-index (lambda (g) (eq? (car g) name)) wasm-globals) (error "WebAssembly: no such global:" name))))

;; imported: functions in the order of their numbers, which come first; defined: the others. Then the calls know whom they call.
(define (wasm-number-functions! imported defined)
  (for-each set-wasm-function-index! imported (iota (length imported)))
  (for-each set-wasm-function-index! defined (map (lambda (i) (+ i (length imported))) (iota (length defined))))
  (for-each (lambda (l)
              (let ((string (wasm-bytes-string (car l))) (position (cadr l)) (n (wasm-function-index (cddr l))))
                (let loop ((i 0))
                  (when (< i 5)
                    (byte-set! string (+ position i) (bitwise-or (if (< i 4) 128 0) (bitwise-and (shift-right n (* 7 i)) 127)))
                    (loop (+ i 1))))))
            wasm-late-calls))

(define (wasm-type-runs types)               ; ((n . type) ...)
  (if (null? types) '()
      (let ((rest (wasm-type-runs (cdr types))))
        (if (and (pair? rest) (= (cdr (car rest)) (car types)))
            (cons (cons (+ (car (car rest)) 1) (car types)) (cdr rest))
            (cons (cons 1 (car types)) rest)))))

;; locals: their types, after the parameters. names: of all, or '().
(define wasm-prologue #f)                 ; --cold-record: f -> statements that come first in it
(define wasm-note-calls #f)               ; with --cold: f and the late calls before it was assembled
(define (wasm-define-function! f locals names statements)
  (define code (wasm-new-bytes))
  (define calls-before wasm-late-calls)
  ;; The parameters beyond wasm-max-parameters are the first locals, so that all keep their numbers.
  (define signature (wasm-function-signature f))
  (define spilled (if (> (wasm-parameters signature) wasm-max-parameters)
                      (list-tail (string->list (substring signature 0 (wasm-parameters signature))) wasm-max-parameters)
                      '()))
  ;; Locals are declared as runs, (how many, of what type): equal neighbours are one.
  (let ((runs (wasm-type-runs (map wasm-value-type (append spilled locals)))))
    (wasm-put-unsigned! code (length runs))
    (for-each (lambda (run) (wasm-put-unsigned! code (car run)) (wasm-put-byte! code (cdr run))) runs))
  (set! wasm-asm-code code) (set! wasm-asm-labels '()) (set! wasm-asm-refs '())
  (set! wasm-asm-locals (map cons names (iota (length names))))
  (for-each (lambda (t i)
              (wasm-byte! 65) (wasm-byte! 0) (wasm-spill-access! t #f i) (wasm-byte! 33) (wasm-unsigned! i))
            spilled (iota (length spilled) wasm-max-parameters))
  (if wasm-prologue (wasm-asm-all (wasm-prologue f)))
  (wasm-asm-all statements)
  (wasm-byte! 0)                              ; unreachable: all ways end before
  (wasm-byte! 11)
  (set-wasm-function-code! f code)
  (if wasm-note-calls (wasm-note-calls f calls-before)))

;; ---- The module -------------------------------------------------------------------------------------

(define wasm-function-names? #t)         ; --no-function-names: without the section "name"
;; data: bytes for the memory, from address `base'. exports: ((name kind index) ...), kind 0: function, 1: table, 2: memory, 3: global.
;; custom: ((name . string) ...), sections for the loader and the compiler.
;; The data has long runs of zeros, where something has been taken out of it: it is written around them.
(define wasm-sparse-data #f)
(define wasm-start-function #f)          ; the index of the function that runs when the module is instantiated, or #f
(define (wasm-write port base data pages exports custom)
  (wasm-write-sections port
    (map (lambda (e) (let ((place (or (wasm-import-place (car e)) (cons "wasi_snapshot_preview1" (symbol->string (car e))))))
                       (list (car place) (cdr place) 0 (cdr e))))
         wasm-imports)
    (reverse wasm-functions) wasm-slot-count pages
    (map (lambda (g) (list (car g) (cadr g) (caddr g) #t)) wasm-globals)
    exports '(i 1) (reverse wasm-slots) (if wasm-sparse-data 'segments (list 'i base))
    (if wasm-sparse-data (wasm-data-segments (wasm-bytes-string data) 0 (wasm-bytes-fill data)) data) custom))

;; imports: ((module name kind what) ...); what: a signature for a function (0), (type mutable?) for a global (3), #f for the table (1)
;; and the memory (2). slots, pages: of a table and a memory of our own, or #f if they are imported.
;; globals: ((name type value mutable?) ...). An address is (i n), or (global k) if it is known only when the module is loaded.
(define (wasm-write-sections port imports functions slots pages globals exports element-at elements data-at data custom)
  (define out (wasm-new-bytes))
  (define (section id f)
    (let ((b (wasm-new-bytes))) (f b) (wasm-put-byte! out id) (wasm-put-unsigned! out (wasm-bytes-fill b)) (wasm-put-bytes! out b)))
  (define (many b l f) (wasm-put-unsigned! b (length l)) (for-each f l))
  (define types (map (lambda (f) (wasm-type-index (wasm-function-signature f))) functions))      ; before the types are written
  ;; A function of the host with many parameters has a type of its own, marked with `!': it is written whole.
  (define import-types (map (lambda (e)
                              (and (= (caddr e) 0)
                                   (wasm-type-index (if (and (not (member (car e) (list "base" "main"))) (> (wasm-parameters (cadddr e)) wasm-max-parameters))   ; "base", "main": the program
                                                        (string-append (cadddr e) "!")
                                                        (cadddr e)))))
                            imports))
  (define (put-type! b signature)
    (let* ((whole? (char=? (string-ref signature (- (string-length signature) 1)) #\!))
           (n (wasm-parameters signature))
           (l (string->list (if whole? (substring signature 0 (- (string-length signature) 1)) signature))))
      (define (put-types! l) (many b l (lambda (c) (wasm-put-byte! b (wasm-value-type c)))))
      (wasm-put-byte! b 96)
      (put-types! (list-head l (if whole? n (min n wasm-max-parameters))))
      (put-types! (list-tail l (+ n 1)))))
  (define (put-at! b at)
    (if (eq? (car at) 'i) (begin (wasm-put-byte! b 65) (wasm-put-signed! b (cadr at))) (begin (wasm-put-byte! b 35) (wasm-put-unsigned! b (cadr at))))
    (wasm-put-byte! b 11))
  (wasm-put-word! out 1 #x6D736100)           ; "\0asm", version 1
  (section 1 (lambda (b) (many b (reverse wasm-type-list) (lambda (s) (put-type! b s)))))
  (section 2 (lambda (b)
               (wasm-put-unsigned! b (length imports))
               (for-each (lambda (e t)
                           (wasm-put-name! b (car e)) (wasm-put-name! b (cadr e)) (wasm-put-byte! b (caddr e))
                           (case (caddr e)
                             ((0) (wasm-put-unsigned! b t))
                             ((1) (wasm-put-byte! b #x70) (wasm-put-byte! b 0) (wasm-put-unsigned! b 0))        ; funcref, at least 0
                             ((2) (wasm-put-byte! b 0) (wasm-put-unsigned! b 0))
                             (else (wasm-put-byte! b (wasm-value-type (car (cadddr e)))) (wasm-put-byte! b (if (cadr (cadddr e)) 1 0)))))
                         imports import-types)))
  (section 3 (lambda (b) (many b types (lambda (t) (wasm-put-unsigned! b t)))))
  (if slots (section 4 (lambda (b) (wasm-put-byte! b 1) (wasm-put-byte! b #x70) (wasm-put-byte! b 0) (wasm-put-unsigned! b slots))))
  (if pages (section 5 (lambda (b) (wasm-put-byte! b 1) (wasm-put-byte! b 0) (wasm-put-unsigned! b pages))))
  (section 6 (lambda (b)
               (many b globals
                     (lambda (g)
                       (let ((type (cadr g)) (value (caddr g)))
                         (wasm-put-byte! b (wasm-value-type type)) (wasm-put-byte! b (if (cadddr g) 1 0))
                         (wasm-put-byte! b (if (eq? type 'i) 65 66)) (wasm-put-literal! b value) (wasm-put-byte! b 11))))))
  (section 7 (lambda (b) (many b exports (lambda (e) (wasm-put-name! b (car e)) (wasm-put-byte! b (cadr e)) (wasm-put-unsigned! b (caddr e))))))
  (if wasm-start-function (section 8 (lambda (b) (wasm-put-unsigned! b wasm-start-function))))
  (section 9 (lambda (b)                          ; element-at #f: elements is a list of segments (slot . functions)
               (define (segment at functions)
                 (wasm-put-byte! b 0) (put-at! b at)
                 (many b functions (lambda (f) (wasm-put-unsigned! b (wasm-function-index f)))))
               (if element-at
                   (begin (wasm-put-byte! b 1) (segment element-at elements))
                   (many b elements (lambda (s) (segment (list 'i (car s)) (cdr s)))))))
  (section 10 (lambda (b)
                (many b functions
                      (lambda (f) (wasm-put-unsigned! b (wasm-bytes-fill (wasm-function-code f))) (wasm-put-bytes! b (wasm-function-code f))))))
  (cond ((eq? data-at 'segments)          ; data: ((address . string of bytes) ...)
         (if (pair? data)
             (section 11 (lambda (b)
                           (many b data (lambda (s) (wasm-put-byte! b 0) (put-at! b (list 'i (car s))) (wasm-put-name! b (cdr s))))))))
        (data (section 11 (lambda (b)
                            (wasm-put-byte! b 1) (wasm-put-byte! b 0) (put-at! b data-at)
                            (wasm-put-unsigned! b (wasm-bytes-fill data)) (wasm-put-bytes! b data)))))
  (for-each (lambda (c) (section 0 (lambda (b) (wasm-put-name! b (car c)) (wasm-put-string! b (cdr c))))) custom)
  (if wasm-function-names?
      (section 0 (lambda (b)
                   (wasm-put-name! b "name")
                   (let ((names (wasm-new-bytes))
                         (imported (if wasm-late-calls (map cadr (filter (lambda (e) (= (caddr e) 0)) imports)) '())))  ; those of WASI never had names here
                     (wasm-put-unsigned! names (+ (length imported) (length functions)))
                     (for-each (lambda (name i) (wasm-put-unsigned! names i) (wasm-put-name! names name)) imported (iota (length imported)))
                     (for-each (lambda (f) (wasm-put-unsigned! names (wasm-function-index f)) (wasm-put-name! names (wasm-function-name f))) functions)
                     (wasm-put-byte! b 1) (wasm-put-unsigned! b (wasm-bytes-fill names)) (wasm-put-bytes! b names)))))
  (write-string (substring (wasm-bytes-string out) 0 (wasm-bytes-fill out)) port))
