;; What runs the cases of cases.py and prints what they give; it knows no answers. The program is this file and what cases.py writes behind it.
;;
;; Each line of output is the result of one case. It comes from the first form of the operation; other forms (see cases.py) are only mentioned if
;; they give something else. Numbers are printed by the bits, as printing flonums is not what is tested here.

;; ---- Operands: data in the program, so that the compiler does not know what the operations get. New ones for each call, as some are changed.

(define-record point x y)
(define-record other x)
;; (define-record spot name at size), where the last two are raw doubles. src/places.scm would make this of it, but not in a program that also uses
;; set-symbol-value!. So we write what it makes: field 2 is the header of the doubles.
(define spot-type (%record (%record-word (make-point 1 2) 0) 'spot '(name (at . 3) (size . 4))))
(define (make-spot name at size) (%record-with-flonums 2 spot-type name (%promised-flonum at) (%promised-flonum size)))
(define (spot? x) (%record? x spot-type))
(define (spot-name s) (%record-word s 1))
(define (spot-at s) (%record-ref-flonum s 3))
(define (spot-size s) (%record-ref-flonum s 4))
(define (set-spot-at! s x) (%record-set-flonum! s 3 (%promised-flonum x)))
(define (set-spot-size! s x) (%record-set-flonum! s 4 (%promised-flonum x)))
(define (increment x) (+ x 1))

(define (operand d)
  (if (not (pair? d)) d
      (let ((l (cdr d)))
        (case (car d)
          ((f) (make-flonum (car l) (cadr l)))
          ((string) (let ((s (make-string (length l) 0))) (let loop ((i 0) (l l)) (if (pair? l) (begin (byte-set! s i (car l)) (loop (+ i 1) (cdr l))) s))))
          ((vector) (list->vector (map operand l)))
          ((doubles) (let ((v (make-f64vector (length l) 0.))) (let loop ((i 0) (l l)) (if (pair? l) (begin (f64vector-set! v i (operand (car l))) (loop (+ i 1) (cdr l))) v))))
          ((pair) (cons (operand (car l)) (operand (cadr l))))
          ((point) (make-point (operand (car l)) (operand (cadr l))))
          ((spot) (make-spot (operand (car l)) (%promised-flonum (operand (cadr l))) (%promised-flonum (operand (caddr l)))))
          ((complex) (%flcomplex (%promised-flonum (operand (car l))) (%promised-flonum (operand (cadr l)))))
          ((ratio) (%ratio (car l) (cadr l)))
          ((bignum) (let ((b (%make-digits (length l)))) (let loop ((i 0) (l l)) (if (pair? l) (begin (%digit-set! b i (car l)) (loop (+ i 1) (cdr l))) b))))
          ((char) (integer->char (car l)))
          ((procedure) increment)
          ((void) (void))
          ((eof) (eof-object))
          ((quote) (car l))
          (else (error "no such operand:" d))))))

;; ---- Results

(define (halves high low) (cons halves (cons high low)))       ; a double, taken apart where it was computed

(define (show x)
  (cond ((fixnum? x) (write-string (number->string x)))
        ((flonum? x) (show-halves (flonum-high x) (flonum-low x)))
        ((and (pair? x) (eq? (car x) halves)) (show-halves (cadr x) (cddr x)))
        ((eq? x #t) (write-string "#t"))
        ((eq? x #f) (write-string "#f"))
        ((null? x) (write-string "()"))
        ((eq? x (void)) (write-string "void"))
        ((eq? x (eof-object)) (write-string "eof"))
        ((char? x) (write-string "char:") (show (char->integer x)))
        ((symbol? x) (write-string (symbol-name x)))
        ((string? x) (write-string "string:") (show-all (map (lambda (i) (byte-ref x i)) (iota (string-length x)))))
        ((pair? x) (write-string "(") (show (car x)) (write-string " . ") (show (cdr x)) (write-string ")"))
        ((vector? x) (write-string "vector:") (show-all (vector->list x)))
        ((f64vector? x) (write-string "doubles:") (show-all (map (lambda (i) (f64vector-ref x i)) (iota (f64vector-length x)))))
        ((point? x) (write-string "point:") (show-all (list (point-x x) (point-y x))))
        ((spot? x) (write-string "spot:") (show-all (list (spot-name x) (spot-at x) (spot-size x))))
        ((%flcomplex? x) (write-string "complex:") (show-all (list (%flreal x) (%flimag x))))
        ((ratio? x) (write-string "ratio:") (show-all (list (%numerator x) (%denominator x))))
        ((bignum? x) (write-string "bignum"))
        ((procedure? x) (write-string "procedure"))
        (else (write-string "?"))))
(define (show-all l) (write-string "[") (for-each (lambda (x) (show x) (write-string " ")) l) (write-string "]"))
(define (show-halves high low)           ; a nan is a nan: which one, differs from machine to machine
  (if (and (= (bitwise-and high #x7FF00000) #x7FF00000) (not (= 0 (bitwise-or (bitwise-and high #xFFFFF) low)))) (write-string "nan")
      (begin (write-string "f") (show high) (write-string ":") (show low))))

(define (text-of thunk)                  ; what it returns, or the error, as a text
  (let ((x (try (lambda () (cons #t (thunk))) (lambda (c) (cons #f c)))))
    (with-output-to-string
      (lambda ()
        (if (car x) (show (cdr x))
            (let ((c (cdr x)))
              (write-string "error ") (write-string (symbol-name (condition-kind c))) (write-string " ") (write-string (condition-message c))
              (for-each (lambda (x) (write-string " ") (show x)) (condition-irritants c))))))))

;; ---- Cases

(define block #f)                        ; assigned, so that nobody puts it in place of its 460 calls
(set! block (lambda (name run) (write-string "# ") (write-string name) (newline) (run)))

;; forms: (name . procedure) ...
(define (run-case forms data)
  (let ((first (text-of (lambda () (apply (cdr (car forms)) (map operand data))))))
    (write-string first)
    (for-each (lambda (form)
                (let ((text (text-of (lambda () (apply (cdr form) (map operand data))))))
                  (when (not (string=? first text)) (write-string " | ") (write-string (car form)) (write-string ": ") (write-string text))))
              (cdr forms))
    (newline)))
(define (each forms . cases) (for-each (lambda (data) (run-case forms data)) cases))
(define (cross forms as bs) (for-each (lambda (a) (for-each (lambda (b) (run-case forms (list a b))) bs)) as))
(define (folded . thunks) (for-each (lambda (f) (run-case (list (cons "" f)) '())) thunks))
(define (products forms as bs) (for-each (lambda (a) (for-each (lambda (b) (run-case forms (append a b))) bs)) as))
(define (known f n operands)             ; f has n constants in its code; the first operand says which
  (for-each (lambda (data) (for-each (lambda (k) (run-case (list (cons "" (lambda (a) (f k a)))) (list data))) (iota n))) operands))

;; ---- Words. Operands and results are in memory, in two strings; tables have them as halves, the high one first.

(define in (make-string 64 0))
(define out (make-string 4096 0))
(define (put! s place high low)
  (let loop ((i 0) (n low))
    (when (< i 8)
      (byte-set! s (+ place i) (bitwise-and n 255))
      (loop (+ i 1) (if (= i 3) high (shift-right n 8))))))
(define (get s place)                    ; 32 bits
  (+ (byte-ref s place) (shift-left (byte-ref s (+ place 1)) 8) (shift-left (byte-ref s (+ place 2)) 16) (shift-left (byte-ref s (+ place 3)) 24)))
(define (show-word place) (show-halves* (get out (+ place 4)) (get out place)))
(define (show-halves* high low) (write-string "w") (show high) (write-string ":") (show low))
(define (low-text f data kind)
  (let loop ((l (apply append data)) (place 0)) (when (pair? l) (put! in place (car l) (cadr l)) (loop (cddr l) (+ place 8))))
  (put! out 0 0 0) (put! out 8 0 0)
  (let ((value (f in out)))
    (with-output-to-string
      (lambda ()
        (case kind
          ((word) (show-word 0))
          ((double) (show-halves (get out 4) (get out 0)))
          ((wide) (show-word 8) (write-string " ") (show-word 0))
          (else (show value)))))))
(define (low forms kind . cases)
  (for-each (lambda (data)
              (let ((first (low-text (cdr (car forms)) data kind)))
                (write-string first)
                (for-each (lambda (form)
                            (let ((text (low-text (cdr form) data kind)))
                              (when (not (string=? first text)) (write-string " | ") (write-string (car form)) (write-string ": ") (write-string text))))
                          (cdr forms))
                (newline)))
            cases))
(define (low-cross forms kind as bs) (for-each (lambda (a) (for-each (lambda (b) (low forms kind (list a b))) bs)) as))
(define (low-known f n kind cases)       ; it has constants in its code, and puts n results into out
  (define size (if (eq? kind 'wide) 16 8))
  (for-each (lambda (data)
              (low-text f data 'word)
              (for-each (lambda (i)
                          (let ((place (* size i)))
                            (case kind
                              ((double) (show-halves (get out (+ place 4)) (get out place)))
                              ((wide) (show-word (+ place 8)) (write-string " ") (show-word place))
                              (else (show-word place)))
                            (newline)))
                        (iota n)))
            cases))

(define-macro (flo high low) (make-flonum high low))           ; a constant
