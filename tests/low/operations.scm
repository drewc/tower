;; Low-level procedures (docs/LOWLEVEL.md): every operation, compared with what the
;; ordinary language computes.

(define checks 0)
(define failures 0)
(define (check what got expected)
  (set! checks (+ checks 1))
  (when (not (equal? got expected))
    (set! failures (+ failures 1))
    (print "FAILED: " what " gives " got ", not " expected)))

;; ---- Words

;; An operation on two words as a primitive on two fixnums. The results are compared
;; modulo 2^61, as fixnums have no more bits.
(define-macro (define-on-fixnums name op)
  `(define-primitive (,name (a value) (b value)) value
     (word->fixnum (,op (fixnum->word a) (fixnum->word b)))))
(define-macro (define-test-on-fixnums name op)
  `(define-primitive (,name (a value) (b value)) value (,op (fixnum->word a) (fixnum->word b))))

(define-on-fixnums word+ +)
(define-on-fixnums word- -)
(define-on-fixnums word* *)
(define-on-fixnums word-quotient quotient)
(define-on-fixnums word-remainder remainder)
(define-on-fixnums word-and bitwise-and)
(define-on-fixnums word-or bitwise-or)
(define-on-fixnums word-xor bitwise-xor)
(define-on-fixnums word-shift-left shift-left)
(define-on-fixnums word-shift-right shift-right)
(define-test-on-fixnums word= =)
(define-test-on-fixnums word< <)
(define-test-on-fixnums word> >)
(define-test-on-fixnums word<= <=)
(define-test-on-fixnums word>= >=)
(define-test-on-fixnums word-eq? eq?)
(define-test-on-fixnums word-unsigned< unsigned<)

(define numbers
  (append '(0 1 -1 2 -2 3 7 -7 8 255 256 -256 4294967295 4294967296 -4294967296 1152921504606846975 -1152921504606846976)
          (let loop ((i 0) (x 12345) (l '()))
            (if (= i 40) l (loop (+ i 1) (wrap+ (wrap* x 6364136223846793) 1442695040888963) (cons (shift-right x (remainder i 61)) l))))))

(define (compare name f g ok?)
  (for-each (lambda (a) (for-each (lambda (b) (if (ok? a b) (check (list name a b) (f a b) (g a b)))) numbers)) numbers))
(define (always a b) #t)
(define (divisor? a b) (not (or (= b 0) (= b -1))))
(define (count? a b) (<= 0 b 60))

(compare '+ word+ wrap+ always)
(compare '- word- wrap- always)
(compare '* word* wrap* always)
(compare 'quotient word-quotient quotient divisor?)
(compare 'remainder word-remainder remainder divisor?)
(compare 'bitwise-and word-and bitwise-and always)
(compare 'bitwise-or word-or bitwise-or always)
(compare 'bitwise-xor word-xor bitwise-xor always)
(compare 'shift-left word-shift-left shift-left count?)
(compare 'shift-right word-shift-right shift-right count?)
(compare '= word= = always)
(compare 'eq? word-eq? = always)
(compare '< word< < always)
(compare '> word> > always)
(compare '<= word<= <= always)
(compare '>= word>= >= always)
(compare 'unsigned< word-unsigned< (lambda (a b) (if (< a 0) (and (< b 0) (< a b)) (or (< b 0) (< a b)))) always)

;; 64 bits, not 61.
(define-primitive (top-bit) value (word->fixnum (unsigned-shift-right (shift-left 1 63) 60)))
(check 'top-bit (top-bit) 8)
(define-primitive (minus (a value)) value (word->fixnum (- (fixnum->word a))))
(check 'minus (map minus '(0 5 -5)) '(0 -5 5))

;; ---- Two words

;; Compared with lists of digits in base 2^20, the first one first. Digit i of x, which is of type wide:
(define-macro (digit-20 x i) `(word->fixnum (bitwise-and (low-word (unsigned-shift-right ,x (* 20 (fixnum->word ,i)))) 1048575)))
(define-primitive (wide-product (a value) (b value) (i value)) value (digit-20 (wide* (fixnum->word a) (fixnum->word b)) i))
(define-primitive (wide-sum (a value) (b value) (i value)) value ; a b + b b + a, a loop with a variable that is wide
  (let ((a (fixnum->word a)) (b (fixnum->word b)))
    (let loop ((s (word->wide a)) (n 0) (x a))
      (if (< n 2) (loop (+ s (wide* x b)) (+ n 1) b) (digit-20 s i)))))
(define-primitive (wide-difference (a value) (b value) (i value)) value ; a b + a - b - a b + b
  (let* ((a (fixnum->word a)) (b (fixnum->word b)) (p (wide* a b))) (digit-20 (+ (- (- (+ p a) b) p) b) i)))
(define-primitive (wide-shifted (a value) (n value) (i value)) value (digit-20 (shift-left (word->wide (fixnum->word a)) (fixnum->word n)) i))
(define-primitive (wide-quotient (a value) (b value) (r value)) value
  (word->fixnum (quotient (+ (wide* (fixnum->word a) (fixnum->word b)) (fixnum->word r)) (fixnum->word b))))
(define-primitive (wide-less? (a value) (b value) (c value) (d value)) value
  (< (wide* (fixnum->word a) (fixnum->word b)) (wide* (fixnum->word c) (fixnum->word d))))
(define-primitive (high-of-product (a value)) value (word->fixnum (high-word (wide* (fixnum->word a) -1)))) ; words have no sign here
(define-primitive (high-of-sum (a value)) value (word->fixnum (high-word (+ (word->wide (fixnum->word a)) -1))))
(define-primitive (high-of-difference (a value)) value (word->fixnum (high-word (- (wide* (fixnum->word a) -1) (word->wide -1)))))
(define-primitive (zeros-before (a value)) value (word->fixnum (count-leading-zeros (fixnum->word a))))
(define-primitive (zeros-after (a value)) value (word->fixnum (count-trailing-zeros (fixnum->word a))))

(define (digits-20 n) (map (lambda (i) (if (< i 3) (bitwise-and (shift-right n (* 20 i)) 1048575) 0)) (iota 6)))
(define (carried l) (let loop ((l l) (carry 0)) (if (null? l) '() (let ((x (+ (car l) carry))) (cons (bitwise-and x 1048575) (loop (cdr l) (shift-right x 20)))))))
(define (slow-product a b)
  (let ((x (digits-20 a)) (y (digits-20 b)))
    (carried (map (lambda (k) (apply + (map (lambda (i) (* (list-ref x i) (list-ref y (- k i)))) (iota (+ k 1))))) (iota 6)))))
(define (slow-sum . l) (carried (apply map + l)))
(define (slow-less? x y) (let loop ((x (reverse x)) (y (reverse y))) (cond ((null? x) #f) ((= (car x) (car y)) (loop (cdr x) (cdr y))) (else (< (car x) (car y))))))
(define (all-digits f) (map f (iota 6)))

(define naturals (filter (lambda (n) (>= n 0)) numbers))
(define small-naturals (map (lambda (n) (shift-right n 2)) naturals))  ; so that sums of products have 120 bits
(for-each (lambda (a)
            (for-each (lambda (b)
                        (check (list 'wide* a b) (all-digits (lambda (i) (wide-product a b i))) (slow-product a b))
                        (check (list 'wide-less? a b) (wide-less? a a a b) (slow-less? (slow-product a a) (slow-product a b)))
                        (if (> b 0) (check (list 'wide-quotient a b) (wide-quotient a b (- b 1)) a)))
                      naturals)
            (check (list 'high-word a) (high-of-product a) (if (= a 0) 0 (- a 1)))
            (check (list 'high-word a) (high-of-sum a) (if (= a 0) 0 1))
            (check (list 'high-word a) (if (= a 0) 0 (high-of-difference a)) (max 0 (- a 2)))
            (for-each (lambda (n) (check (list 'wide-shift a n) (all-digits (lambda (i) (wide-shifted a n i))) (slow-product a (shift-left 1 n)))) '(0 1 19 59)))
          naturals)
(for-each (lambda (a)
            (for-each (lambda (b)
                        (check (list 'wide+ a b) (all-digits (lambda (i) (wide-sum a b i))) (slow-sum (slow-product a b) (slow-product b b) (digits-20 a)))
                        (check (list 'wide- a b) (all-digits (lambda (i) (wide-difference a b i))) (digits-20 a)))
                      small-naturals))
          small-naturals)
(for-each (lambda (i)
            (check (list 'count-leading-zeros i) (zeros-before (shift-left 1 i)) (- 63 i))
            (check (list 'count-trailing-zeros i) (zeros-after (bitwise-or (shift-left 1 i) (shift-left 1 59))) i))
          (iota 60))

;; ---- Doubles

(define-primitive (length-of (x double) (y double)) double (flsqrt (+ (* x x) (* y y))))
(define-primitive (combine (x double) (y double)) double (flfloor (- (/ x y) (- x))))
(define-primitive (double-order (x double) (y double)) value
  (word->fixnum (cond ((< x y) -1) ((> x y) 1) ((= x y) 0) (else 2))))
(define-primitive (halves (n value)) double (/ (word->double (fixnum->word n)) 2.))
(define-primitive (truncated (x double)) value (word->fixnum (double->word x)))
(check 'length-of (length-of 3. 4.) 5.)
(check 'combine (combine 7. 2.) 10.)
(check 'double-order (map (lambda (y) (double-order 1.5 y)) '(2. 1. 1.5 +nan.0)) '(-1 1 0 2))
(check 'halves (map halves '(5 -5)) '(2.5 -2.5))
(check 'truncated (map truncated '(2.9 -2.9)) '(2 -2))
(check 'sum (let loop ((i 0) (sum 0.)) (if (= i 1000) sum (loop (+ i 1) (+ sum (length-of (halves 6) 4.))))) 5000.)

;; ---- Memory

(define-layout (cells value 2) (header word) (count word) (ratio double) (what value) (rest address))

(define memory (make-string 64 0))
(define-primitive (fill-cells! (m value) (n value) (x double) (v value)) void
  (set-cells-count! m (fixnum->word n))
  (set-cells-ratio! m x)
  (set-cells-what! m v)
  (store-byte! (cells-rest m) 200)
  (store-byte! (+ (cells-rest m) 1) (+ 256 7)))          ; the low 8 bits
(define-primitive (cells-as-fixnum (m value)) value (word->fixnum (cells-count m)))
(fill-cells! memory 1234567 0.75 #\x)
(check 'count (cells-as-fixnum memory) 1234567)
(check 'ratio (cells-ratio memory) 0.75)
(check 'what (cells-what memory) #\x)
(check 'bytes (map (lambda (i) (byte-ref memory i)) '(0 1 2 3 24 25 26)) '(135 214 18 0 200 7 0))

(define-primitive (move! (s value) (to value) (from value) (n value)) void
  (let ((p (string-object-bytes s)))
    (copy-bytes! (+ p (fixnum->word to)) (+ p (fixnum->word from)) (fixnum->word n))))
(define text (string-append "abcdefgh" ""))
(move! text 2 0 5)
(check 'move-up text "ababcdeh")
(move! text 0 2 5)
(check 'move-down text "abcdedeh")

;; ---- Control

;; Assignments and nested loops.
(define-primitive (count-pairs (n value) (step value)) value
  (let ((count 0) (n (fixnum->word n)))
    (for (i 0 n)
      (for (j 0 i (fixnum->word step))
        (if (= (remainder (+ i j) 3) 0) (set! count (+ count 1)))))
    (word->fixnum count)))
(define (count-pairs* n step)
  (let loop ((i 0) (j 0) (count 0))
    (cond ((= i n) count)
          ((>= j i) (loop (+ i 1) 0 count))
          (else (loop i (+ j step) (if (= (remainder (+ i j) 3) 0) (+ count 1) count))))))
(check 'count-pairs (map (lambda (n) (count-pairs n 1)) '(0 1 2 10 100)) (map (lambda (n) (count-pairs* n 1)) '(0 1 2 10 100)))
(check 'count-pairs (count-pairs 100 7) (count-pairs* 100 7))

;; Parallel assignment of loop variables, also of those that are read in the same step.
(define-primitive (fibonacci (n value)) value
  (let loop ((n (fixnum->word n)) (a 0) (b 1))
    (if (= n 0) (word->fixnum a) (loop (- n 1) b (+ a b)))))
(check 'fibonacci (map fibonacci '(0 1 2 10 50)) '(0 1 1 55 12586269025))

;; What is read before a store is not read after it.
(define-primitive (exchange! (s value)) value
  (let* ((p (string-object-bytes s)) (a (load-byte p)) (b (+ (load-byte (+ p 1)) 0)))
    (store-byte! p b)
    (store-byte! (+ p 1) a)
    (word->fixnum (+ a b))))
(define two (string-append "xy" ""))
(check 'exchange! (list (exchange! two) two) (list (+ 120 121) "yx"))
(define-primitive (later (n value)) value
  (let* ((x (fixnum->word n)) (before x))
    (set! x (+ x 1))
    (word->fixnum (- (* 10 x) before))))
(check 'later (later 5) 55)

;; Recursion, and an `if' whose value nobody needs.
(define-primitive (factorial-of (n word)) word (if (< n 2) 1 (* n (factorial-of (- n 1)))))
(define-primitive (factorial (n value)) value
  (if (< (fixnum->word n) 0) (if (eq? n #f) 5 #f) 7.5)
  (word->fixnum (factorial-of (fixnum->word n))))
(check 'factorial (map factorial '(0 1 5 15)) '(1 1 120 1307674368000))

(define-primitive (classify (n value)) value
  (case (fixnum->word n)
    ((0 1 2) 'small)
    ((-1) "negative")
    (else (if (and (> (fixnum->word n) 10) (not (= (fixnum->word n) 12))) '(large) #\?))))
(check 'classify (map classify '(0 2 -1 5 12 13)) '(small small "negative" #\? #\? (large)))

;; In direct functions (docs/DIRECT.md). They start a segment again if a double needs a box;
;; then the effect must not happen twice.
(define counter (make-string 1 0))
(define-primitive (count-up! (s value)) double
  (let ((p (string-object-bytes s))) (store-byte! p (+ (load-byte p) 1)) 1e300))
(define (leaves n) (if (= n 0) (count-up! counter) (begin (leaves (- n 1)) (leaves (- n 1)))))
(check 'leaves (list (leaves 6) (byte-ref counter 0)) '(1e300 64))
(define-primitive (next-word (n value)) value (word->fixnum (+ (fixnum->word n) 1)))
(define (count-leaves n) (if (= n 0) (next-word n) (+ (count-leaves (- n 1)) (count-leaves (- n 1)))))
(check 'count-leaves (count-leaves 15) 32768)

;; ---- The strings of the library

(define (slow-equal? a b)
  (and (= (string-length a) (string-length b))
       (let loop ((i 0)) (or (= i (string-length a)) (and (= (byte-ref a i) (byte-ref b i)) (loop (+ i 1)))))))
(define (slow-hash s)
  (let loop ((i 0) (h 2166136261) (high 0))
    (if (= i (string-length s)) (bitwise-or (bitwise-and h 536870911) (shift-left (bitwise-and high 128) 22))
        (loop (+ i 1) (bitwise-and (* (bitwise-xor h (byte-ref s i)) 16777619) 4294967295) (bitwise-or high (byte-ref s i))))))
(for-each (lambda (n)                    ; names of one character: hashes differ, and so do their low bits, mostly
            (let ((hashes (map (lambda (i) (string-hash (list->string (map integer->char (list 228 (+ 128 (quotient i 64)) (+ 128 (remainder i 64))))))) (iota n))))
              (check (list 'different-hashes n) (length (delete-duplicates hashes)) n)))
          '(64 1000))
(define strings
  (append-map (lambda (n)
                (let ((s (make-string n 200)))
                  (cons s (map (lambda (i) (let ((s (string-append s ""))) (byte-set! s i 1) s)) (iota n)))))
              (iota 20)))
(for-each (lambda (a)
            (check (list 'string-hash a) (string-hash a) (slow-hash a))
            (check (list 'string->symbol a) (eq? (string->symbol a) (string->symbol (string-append a ""))) #t)
            (check (list 'symbol-hash a) (symbol-hash (string->symbol a)) (slow-hash a))
            (for-each (lambda (b) (check (list 'string=? a b) (string=? a b) (slow-equal? a b))) strings))
          strings)

(define (failure thunk) (try thunk (lambda (c) 'failed)))
(define (slow-find s b start end) (cond ((>= start end) #f) ((= (byte-ref s start) b) start) (else (slow-find s b (+ start 1) end))))
(for-each (lambda (s)
            (for-each (lambda (b)
                        (for-each (lambda (start)
                                    (for-each (lambda (end) (check (list '%find-byte s b start end) (%find-byte s b start end) (slow-find s b start end)))
                                              (iota (+ (string-length s) 1))))
                                  (iota (+ (string-length s) 2))))
                      '(0 1 72 200 201)))
          (filter (lambda (s) (< (string-length s) 18)) strings))
(check '%find-byte (map (lambda (l) (failure (lambda () (apply %find-byte l))))
                        '((a 97 0 1) ("abc" #\a 0 3) ("abc" 97 -1 3) ("abc" 97 0 4) ("abc" 97 0. 3) ("abc" 97 0 -1) ("abc" 353 0 3) ("abc" 98 4 3)))
       '(failed failed failed failed failed #f #f #f))
(check 'string-copy!
       (map (lambda (l) (let ((s (make-string 4 65))) (failure (lambda () (apply string-copy! (cons s l)) s))))
            '((0 "xyz" 0 3) (1 "xyz" 0 3) (4 "" 0 0) (2 "xyz" 0 3) (-1 "xyz" 0 1) (0 "xyz" 2 2) (0 "xyz" 0 -1) (0 5 0 1) (0 "xyz" 0 1.)))
       '("xyzA" "Axyz" "AAAA" failed failed failed failed failed failed))
(check 'errors (map failure (list (lambda () (string=? "a" 1)) (lambda () (string=? 'a "a")) (lambda () (string-hash 'a)))) '(failed failed failed))

(print checks " checks, " failures " failures")
(exit (if (= failures 0) 0 1))
