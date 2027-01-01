;; The back end for JavaScript: IR -> the text of a script, with the runtime, runtime/js/tower.js, in front. How it works: runtime/js/AGENTS.md.
;;
;; A procedure becomes several functions without parameters: one for its entry, one for each place a call returns to, and one for
;; each join or loop that is reached from another of these. Each returns the next function to run (there are no tail calls in most
;; engines), with the arguments in registers. Frames are on our own stack: the saved values, then the function that takes them.

(define js-procs (make-table))           ; label of a procedure of the program -> (params rest?)
(define js-names (make-table))           ; label -> name of its function
(define js-general (make-table))         ; label -> name of its function for any number of arguments
(define js-closures (make-table))        ; label -> name of its static closure
(define js-symbols (make-table))         ; symbol -> name of its constant
(define js-constants (make-table))       ; expression -> name of the constant that has its value
(define js-closure-labels (make-table))  ; label -> #t: closures of it are made
(define js-symbol-list '())              ; the last one first
(define js-constant-list '())            ; ((name . expression) ...), the last one first
(define js-runtime-used '())             ; labels of procedures of the runtime that the program mentions
(define js-low (make-table))             ; name of a low-level procedure -> (name of its function, parameter types, result type)
(define js-low-mode? #f)                 ; writing one: doubles and words are numbers, and nothing is boxed
(define js-described '())                ; ((label . name of the constant) ...): what `%closure-parts' says
(define js-todo '())                     ; functions still to be written: procedures without arguments
(define js-count 0)
(define js-out #f)                       ; the port that functions are written to

(define (js-new-name prefix)
  (set! js-count (+ js-count 1))
  (string-append prefix (number->string js-count)))
(define (js-emit . strings) (for-each (lambda (s) (write-string s js-out)) strings))
(define js-variables (make-table))       ; id of a variable -> its name, the same short ones in each procedure: they compress better
(define (js-later! thunk)                ; with the names of the procedure that asks for it
  (let ((variables js-variables))
    (set! js-todo (cons (lambda () (set! js-variables variables) (thunk)) js-todo))))
(define (js-join strings) (string-join strings ","))

;; ---- Names and constants ---------------------------------------------------------------------------

(define (js-mangle name)
  (let ((s (symbol-name name)))
    (string-append*
     (map (lambda (c)
            (cond ((or (char-alphabetic? c) (char-numeric? c)) (string c))
                  ((char=? c #\-) "_")
                  (else (string-append "_" (number->string (char->integer c) 16)))))
          (string->list s)))))

(define (js-hex2 b) (string-append (if (< b 16) "0" "") (number->string b 16)))
(define (js-quoted s)                    ; a string of bytes, one character each
  (string-append
   "\""
   (string-append*
    (map (lambda (i)
           (let ((b (byte-ref s i)))
             (if (and (>= b 32) (< b 127) (not (= b 34)) (not (= b 92))) (string (integer->char b)) (string-append "\\x" (js-hex2 b)))))
         (iota (string-length s))))
   "\""))

(define (js-symbol s)
  (or (table-ref js-symbols s #f)
      (let ((name (js-new-name "s")))
        (table-set! js-symbols s name)
        (set! js-symbol-list (cons s js-symbol-list))
        name)))

(define (js-hoist expression)
  (or (table-ref js-constants expression #f)
      (let ((name (js-new-name "k")))
        (table-set! js-constants expression name)
        (set! js-constant-list (cons (cons name expression) js-constant-list))
        name)))

(define (js-double x)
  (cond ((nan? x) "NaN")
        ((infinite? x) (if (> x 0.) "Infinity" "-Infinity"))
        (else (number->string x))))

(define (js-datum d)                     ; an expression for the constant d, a name or a literal
  (cond ((eq? d #t) "true")
        ((eq? d #f) "false")
        ((null? d) "$nil")
        ((fixnum? d)
         (if (and (<= d 9007199254740991) (>= d -9007199254740991))
             (if (< d 0) (string-append "(" (number->string d) ")") (number->string d))
             (js-hoist (string-append (number->string d) "n"))))
        ((flonum? d) (js-hoist (string-append "new $F(" (js-double d) ")")))
        ((bignum? d) (js-hoist (string-append (exact:number->string d) "n")))
        ((ratio? d) (js-hoist (string-append "new $Q(" (js-datum (%numerator d)) "," (js-datum (%denominator d)) ")")))
        ((symbol? d) (js-symbol d))
        ((string? d) (js-hoist (string-append "$str(" (js-quoted d) ")")))
        ((char? d) (js-hoist (string-append "$ch(" (number->string (char->integer d)) ")")))
        ((pair? d) (let* ((a (js-datum (car d))) (b (js-datum (cdr d)))) (js-hoist (string-append "new $P(" a "," b ")"))))
        ((vector? d) (js-hoist (string-append "[" (js-join (map js-datum (vector->list d))) "]")))
        ((f64vector? d)
         (js-hoist (string-append "new Float64Array([" (js-join (map (lambda (i) (js-double (f64vector-ref d i))) (iota (f64vector-length d)))) "])")))
        ((%special? d) (js-hoist (string-append "$special(" (number->string (%special-number d)) ")")))
        ((void? d) "$void")
        ((eof-object? d) "$eof")
        (else (error "JavaScript back end: a constant of an unknown kind:" d))))

(define (js-var v)
  (or (table-ref js-variables (var-id v) #f)
      (let ((name (string-append "x" (number->string (+ (table-count js-variables) 1)))))
        (table-set! js-variables (var-id v) name)
        name)))
;; A variable that is held as a double (see improve.scm) always has a raw number here: in locals, parameters, registers and frames.
;; It gets a box where it is used as a word. A raw number that got out as a word would silently be a fixnum, so all uses
;; go through `js-atom' (a word) or `js-raw' (a double); `js-var' only declares, assigns, pushes and pops.
(define (js-flo? v) (and (not js-low-mode?) (record? v) (flonum-var? v)))
(define (js-parenthesized text) (if (string-prefix? "-" text) (string-append "(" text ")") text))
(define (js-atom a)
  (cond ((record? a) (if (js-flo? a) (string-append "new $F(" (js-var a) ")") (js-var a)))
        ((and js-low-mode? (eq? (car a) 'quote))
         (let ((d (cadr a)))
           (js-parenthesized (cond ((flonum? d) (js-double d)) ((fixnum? d) (number->string d)) (else (js-datum d))))))
        ((eq? (car a) 'quote) (js-datum (cadr a)))
        ((eq? (car a) 'proc) (js-static-closure (cadr a)))
        (else (error "JavaScript back end: not an atom:" a))))
(define (js-raw a)                       ; the atom as a double
  (cond (js-low-mode? (js-atom a))
        ((record? a) (if (flonum-var? a) (js-var a) (string-append (js-var a) ".v")))
        (else (let ((d (cadr a)))        ; another constant: a test before has failed, this is not reached
                (cond ((flonum? d) (js-parenthesized (js-double d))) ((fixnum? d) (js-parenthesized (number->string d))) (else "0"))))))
(define (js-for v a) (if (js-flo? v) (js-raw a) (js-atom a)))     ; the value of a to assign to v

;; ---- Procedures and closures --------------------------------------------------------------------------

(define (js-function label)              ; the name of the function for a direct call
  (or (table-ref js-names label #f)
      (let ((name (if (table-has? js-procs label) (js-new-name "f") (string-append "R_" (js-mangle label)))))
        (if (not (table-has? js-procs label)) (set! js-runtime-used (cons label js-runtime-used)))
        (table-set! js-names label name)
        name)))

(define (js-general-function label clauses)      ; clauses: ((required rest? label) ...)
  (or (table-ref js-general label #f)
      (let ((name (js-new-name "g")))
        (table-set! js-general label name)
        (js-later!
         (lambda ()
           (js-emit "function " name "(){")
           (for-each (lambda (c)
                       (let ((n (number->string (car c))) (f (js-function (caddr c))))
                         (if (cadr c)
                             (js-emit "if($argc>=" n "){$rest(" n ");return " f ";}")
                             (js-emit "if($argc===" n ")return " f ";"))))
                     clauses)
           (js-emit "$arity();}\n")))
        name)))

;; The first three arguments of new $C: code, number of arguments it takes, code for any number.
(define (js-closure-code label)
  (define (same g) (string-append g ",-1," g))
  (define (fixed f n) (string-append f "," (number->string n) ",$arity"))
  (table-set! js-closure-labels label #t)
  (let ((entries (table-ref clause-entries label #f)) (proc (table-ref js-procs label #f)))
    (cond (entries
           (let ((g (js-general-function label entries)) (usual (usual-clause label)))
             (if usual (string-append (js-function (caddr usual)) "," (number->string (car usual)) "," g) (same g))))
          ((eq? label 'apply) (set! js-runtime-used (cons label js-runtime-used)) (same "$apply_general"))
          ((not proc) (fixed (js-function label) (cadr (assq label runtime-procedures))))
          ((cadr proc) (same (js-general-function label (list (list (- (length (car proc)) 1) #t label)))))
          (else (fixed (js-function label) (length (car proc)))))))

(define (js-static-closure label)
  (or (table-ref js-closures label #f)
      (let ((name (js-hoist (string-append "new $C(" (js-closure-code label) ")"))))
        (table-set! js-closures label name)
        name)))

;; ---- Operations --------------------------------------------------------------------------------------

;; op -> the expression, with $1, $2... for the operands. Those that test give true or false.
(define js-primitive-templates (make-table))
(for-each
 (lambda (e) (table-set! js-primitive-templates (car e) (cadr e)))
 '((cons "new $P($1,$2)") (car "$car($1)") (cdr "$cdr($1)") (%car "$1.a") (%cdr "$1.d")
   (set-car! "$setcar($1,$2)") (set-cdr! "$setcdr($1,$2)") (%set-car! "$1.a=$2") (%set-cdr! "$1.d=$2")
   (%open-pair "new $P($1,$open)") (%open? "$1.d===$open")
   (eq? "$1===$2") (pair? "$1 instanceof $P") (null? "$1===$nil") (fixnum? "$isfix($1)") (flonum? "$1 instanceof $F")
   (char? "$1 instanceof $Ch") (symbol? "$1 instanceof $Sy") (string? "$isstr($1)") (vector? "Array.isArray($1)")
   (procedure? "$1 instanceof $C") (record? "$1 instanceof $R") (f64vector? "$isfv($1)")
   (bignum? "$isbig($1)") (ratio? "$1 instanceof $Q") (%flcomplex? "false")
   (%ratio "new $Q($1,$2)") (%numerator "$1.n") (%denominator "$1.d")
   (%negative-bignum? "$1<0") (%digit-count "$digits($1)") (%digit-ref "$digit($1,$2)")
   (+ "$add($1,$2)") (- "$sub($1,$2)") (* "$mul($1,$2)") (/ "$div($1,$2)") (%negate "$neg($1,$2)")
   (%any+ "$add($1,$2)") (%any- "$sub($1,$2)") (%any* "$mul($1,$2)")
   (= "$eq($1,$2)") (< "$lt($1,$2)") (> "$gt($1,$2)") (<= "$le($1,$2)") (>= "$ge($1,$2)")
   (%fx+ "$add($1,$2)") (%fx- "$sub($1,$2)") (%fx* "$mul($1,$2)") (%fxnegate "$neg($1,$2)")
   (%fx= "$1===$2") (%fx< "$1<$2") (%fx> "$1>$2") (%fx<= "$1<=$2") (%fx>= "$1>=$2")
   (quotient "$quot($1,$2)") (remainder "$rem($1,$2)") (%fxquotient "$quot($1,$2)") (%fxremainder "$rem($1,$2)")
   (bitwise-and "$and($1,$2)") (bitwise-or "$ior($1,$2)") (bitwise-xor "$xor($1,$2)")
   (%fxand "$and($1,$2)") (%fxor "$ior($1,$2)") (%fxxor "$xor($1,$2)")
   (shift-left "$shl($1,$2)") (shift-right "$shr($1,$2)") (%shift-left "$shl($1,$2)") (%shift-right "$shr($1,$2)")
   (wrap+ "$wadd($1,$2)") (wrap- "$wsub($1,$2)") (wrap* "$wmul($1,$2)")
   (%wrap+ "$wadd($1,$2)") (%wrap- "$wsub($1,$2)") (%wrap* "$wmul($1,$2)")
   (%sum-fits? "$sumfits($1,$2)") (%difference-fits? "$difffits($1,$2)") (%product-fits? "$prodfits($1,$2)")
   (%fx-sum-fits? "$sumfits($1,$2)") (%fx-difference-fits? "$difffits($1,$2)") (%fx-product-fits? "$prodfits($1,$2)")
   (%index? "$index($1,$2)")
   (%vector-index? "(Array.isArray($1)&&$index($2,$1.length))") (%bytes-index? "($isstr($1)&&$index($2,$1.length))")
   (%special? "$1 instanceof $Sp") (%special "$special($1)") (%special-number "$1.n")
   (char->integer "$chi($1)") (%char->integer "$1.c") (integer->char "$ich($1)") (%integer->char "$ch($1)")
   (string-length "$slen($1)") (%string-length "$1.length") (byte-ref "$bref($1,$2)") (%byte-ref "$bref($1,$2)") (%byte "$1[$2]")
   (byte-set! "$bset($1,$2,$3)") (%byte-set! "$bset($1,$2,$3)") (%set-byte! "$1[$2]=$3")
   (vector-length "$vlen($1)") (%vector-length "$1.length") (vector-ref "$vref($1,$2)") (%vector-ref "$vref($1,$2)") (%element "$1[$2]")
   (vector-set! "$vset($1,$2,$3)") (%vector-set! "$vset($1,$2,$3)") (%set-element! "$1[$2]=$3")
   (f64vector-length "$flen($1)") (%f64vector-length "$1.length")
   
   (symbol-value "$symval($1)") (set-symbol-value! "$setsym($1,$2)") (symbol-bound? "$bound($1)")
   (symbol-name "$symname($1)") (symbol-hash "$symhash($1)")
   (%record? "$isrec($1,$2)") (%record-ref "$1.f[$2]") (%record-word "$1.f[$2]") (%record-set! "$1.f[$2]=$3")
   (%set-record-word! "$1.f[$2]=$3")
   (void "$void") (eof-object "$eof") (%dynamic "$dyn") (%set-dynamic! "$dyn=$1") (%dynamic-binding "$binding($1)")
   (%thread "$thread") (%set-thread! "$thread=$1") (%record-cas! "$cas($1,$2,$3,$4)") (%record-word-cas! "$cas($1,$2,$3,$4)")
   (cell "new $B($1)") (cell-ref "$1.v") (cell-set! "$1.v=$2")))

;; Operations on doubles: op -> (kind template), where %1 is an operand as a double and $1 as a word. kind d: the result is a
;; double; w: it is a word.
(define js-flo-templates (make-table))
(for-each
 (lambda (e) (table-set! js-flo-templates (car e) (cdr e)))
 '((%fl+ d "%1+%2") (%fl- d "%1-%2") (%fl* d "%1*%2") (%fl*alone d "%1*%2") (%fl/ d "%1/%2")
   (%flsqrt d "Math.sqrt(%1)") (%flfloor d "Math.floor(%1)") (%flonum d "%1")
   (%fixnum->flonum d "Number($1)") (fixnum->flonum d "$tofl($1)") (make-flonum d "$mkfl($1,$2)")
   (f64vector-ref d "$fref($1,$2)") (%f64vector-ref d "$fref($1,$2)") (%f64-element d "$1[$2]")
   (%record-ref-flonum d "$1.e[$2]")
   (%fl= w "%1===%2") (%fl< w "%1<%2") (%fl> w "%1>%2") (%fl<= w "%1<=%2") (%fl>= w "%1>=%2") (%root? w "%1===%1")
   (%f64vector-store! w "$fstore($1,$2,%3)") (%f64vector-set! w "$fstore($1,$2,%3)") (%set-f64-element! w "$1[$2]=%3")
   (%record-set-flonum! w "$1.e[$2]=%3")))

;; In a low-level procedure doubles and words are numbers. A word of a fixnum is 8 times its value, as with C.
(define js-low-templates (make-table))
(for-each
 (lambda (e) (table-set! js-low-templates (car e) (cadr e)))
 '((%fl+ "$1+$2") (%fl- "$1-$2") (%fl* "$1*$2") (%fl*alone "$1*$2") (%fl/ "$1/$2") (%flsqrt "Math.sqrt($1)") (%flfloor "Math.floor($1)")
   (%fl= "$1===$2") (%fl< "$1<$2") (%fl> "$1>$2") (%fl<= "$1<=$2") (%fl>= "$1>=$2")
   (value->word "$1*8") (word->value "$1/8") (double->word "Math.trunc($1)+0") (word->double "$1")
   (%word+ "$1+$2") (%word- "$1-$2") (%word* "$1*$2") (%word-and "$and($1,$2)") (%word-shift-right "$shr($1,$2)")
   (%word= "$1===$2") (%word< "$1<$2") (%word> "$1>$2") (%word<= "$1<=$2") (%word>= "$1>=$2")))

;; These say something to a debugger, a profiler or a collector, of which we have none here; %uninterrupted to threads, neither.
(define js-ignored '(%blame! %note-caller! %line %unchecked %inlining %uninterrupted %in-order! %hold! %let-go!))

(define (js-fill template operands)      ; replaces $1 ... $9 by words and %1 ... %9 by doubles; other $ are names of the runtime
  (let ((n (string-length template)))
    (let loop ((i 0) (start 0) (parts '()))
      (cond ((= i n) (string-append* (reverse (cons (substring template start n) parts))))
            ((and (memv (byte-ref template i) '(36 37)) (< (+ i 1) n) (< 48 (byte-ref template (+ i 1))) (< (byte-ref template (+ i 1)) 58))
             (loop (+ i 2) (+ i 2)
                   (let* ((convert (if (= (byte-ref template i) 37) js-raw js-atom))
                          (operand (convert (list-ref operands (- (byte-ref template (+ i 1)) 49))))
                          ;; 1.f is no JavaScript
                          (operand (if (and (< (+ i 2) n) (= (byte-ref template (+ i 2)) 46) (char-numeric? (string-ref operand 0)))
                                       (string-append "(" operand ")") operand)))
                     (cons operand (cons (substring template start i) parts)))))
            (else (loop (+ i 1) start parts))))))

;; The operations that are done on doubles, or not by their templates above: -> (kind . expression), or #f.
(define (js-flo-operation op args into)
  (define (double? a) (double-atom? a))
  (define (any-double?) (and (pair? args) (pair? (cdr args)) (or (double? (car args)) (double? (cadr args)))))
  (define (operand a other first)        ; of arithmetic with doubles: a word is converted, or traps
    (if (double? a) (js-raw a)
        (string-append "$nd(\"" (symbol->string op) "\"," (js-atom a) "," (js-raw other) "," (if first "true" "false") ")")))
  (define (binary operator)
    (let ((a (car args)) (b (cadr args)))
      (string-append (operand a b #t) operator (operand b a #f))))
  (define (checked)                      ; the operand, with a test unless it is known to be a double
    (if (double? (car args)) (js-raw (car args)) (string-append "$fl(\"" (symbol->string op) "\"," (js-atom (car args)) ")")))
  (case op
    ((+ - * /)
     (cond ((any-double?) (cons 'd (binary (symbol->string op))))
           ((eq? into 'double)
            (cons 'd (js-fill (case op ((+) "$dadd($1,$2)") ((-) "$dsub($1,$2)") ((*) "$dmul($1,$2)") (else "$ddiv($1,$2)")) args)))
           (else #f)))
    ((%negate) (and (double? (cadr args)) (cons 'd (string-append "-" (js-raw (cadr args))))))
    ((= < > <= >=) (and (any-double?) (cons 'w (binary (if (eq? op '=) "===" (symbol->string op))))))
    ((eq?)
     (let ((a (car args)) (b (cadr args)))
       (cond ((and (double? a) (double? b)) (cons 'w (string-append "Object.is(" (js-raw a) "," (js-raw b) ")")))
             ((double? a) (cons 'w (string-append "$eqfl(" (js-atom b) "," (js-raw a) ")")))
             ((double? b) (cons 'w (string-append "$eqfl(" (js-atom a) "," (js-raw b) ")")))
             (else #f))))
    ((%promised-flonum)
     (let ((a (car args)))
       (cons 'd (if (or (double? a) (not (record? a))) (js-raw a) (js-fill "$num($1)" args)))))
    ((flsqrt) (cons 'd (string-append "Math.sqrt(" (checked) ")")))
    ((flfloor) (cons 'd (string-append "Math.floor(" (checked) ")")))
    ((flonum->fixnum) (cons 'w (string-append "$tofix(" (checked) ")")))
    ((flonum-high) (cons 'w (string-append "$high(" (checked) ")")))
    ((flonum-low) (cons 'w (string-append "$low(" (checked) ")")))
    ((%need-flonum) (cons 'd (if (double? (car args)) (js-raw (car args)) (js-fill "$needfl($1,$2).v" args))))
    ((f64vector-set!)
     (cons 'w (js-fill (if (double? (caddr args)) "$fstore($1,$2,%3)" "$fset($1,$2,$3)") args)))
    (else (let ((e (table-ref js-flo-templates op #f))) (and e (cons (car e) (js-fill (cadr e) args)))))))

;; into: what the value is for: 'word, 'double, or #f: nothing. -> an expression, or #f if nothing is to be done
(define (js-operation s into)
  (define (result kind text)
    (cond ((eq? kind 'd) (if (eq? into 'word) (string-append "new $F(" text ")") text))
          ((eq? into 'double) (string-append "$num(" text ")"))
          (else text)))
  (if (or (record? s) (memq (car s) '(quote proc)))
      (if (eq? into 'double) (js-raw s) (js-atom s))
      (let ((op (car s)) (args (cdr s)))
        (define (operands) (map js-atom args))
        (cond
         ((table-ref js-low op #f) => (lambda (low)
                                        (result (if (eq? (caddr low) 'double) 'd 'w) (js-low-call low args))))
         (js-low-mode?
          (let ((t (table-ref js-low-templates op #f)))
            (if t (js-fill t args) (string-append "$missing(\"the low-level operation " (symbol->string op) "\")"))))
         ((js-flo-operation op args into) => (lambda (r) (result (car r) (cdr r))))
         ((table-ref js-primitive-templates op #f) => (lambda (t) (result 'w (js-fill t args))))
         ((memq op js-ignored) #f)
         (else
          (result 'w
           (case op
            ((self) "$self")
            ((free) (string-append "$self.e[" (number->string (car args)) "]"))
            ((global) (string-append "$glob(" (js-symbol (car args)) ")"))
            ((%global) (string-append (js-symbol (car args)) ".v"))
            ((set-global!) (string-append (js-symbol (car args)) ".v=" (js-atom (cadr args))))
            ((closure)
             (string-append "new $C(" (js-closure-code (car args)) ",[" (js-join (map js-atom (cdr args))) "])"))
            ((closure-set!)
             (string-append (js-atom (car args)) ".e[" (number->string (cadr args)) "]=" (js-atom (caddr args))))
            ((vector) (string-append "[" (js-join (operands)) "]"))
            ((%record) (string-append "new $R([" (js-join (operands)) "])"))
            ((%record-with-flonums)     ; the doubles have an array of their own, with zeros in front, so that the numbers of the
             (let* ((n (cadar args)) (k (- (length args) n 1)))    ; fields are those of the C target
               (string-append "new $R([" (js-join (map js-atom (list-head (cdr args) k))) "],["
                              (js-join (append (map (lambda (i) "0") (iota (+ k 1))) (map js-raw (list-tail (cdr args) k)))) "])")))
            (else (string-append "$missing(\"the operation " (symbol->string op) "\")")))))))))

;; A low-level procedure takes and gives numbers where C has doubles.
(define (js-low-call low args)
  (string-append (car low) "("
                 (js-join (map (lambda (type a) (if (eq? type 'double) (js-raw a) (js-atom a))) (cadr low) args))
                 ")"))

(define (js-write-low-procedure! p)
  (match p
    ((_ name params result body)
     (set! js-low-mode? #t)
     (set! js-variables (make-table))
     (js-emit "function " (car (table-ref js-low name #f)) "(" (js-join (map (lambda (p) (js-var (car p))) params)) "){")
     (js-emit-procedure body)
     (js-emit "}\n")
     (set! js-low-mode? #f))))

;; ---- Segments ------------------------------------------------------------------------------------------

;; Which joins and loops are reached from a function other than the one they are in? Those become functions of their own.
(define (js-find-functions body)         ; -> table: id of a label -> #t
  (define marked (make-table))
  (let again ()
    (define homes (make-table))
    (define segments 0)
    (define changed? #f)
    (define (next!) (set! segments (+ segments 1)) segments)
    (define (walk t here)
      (case (car t)
        ((let) (walk (cadddr t) here))
        ((do) (walk (caddr t) here))
        ((call) (walk (list-ref t 4) (next!)))
        ((if) (walk (caddr t) here) (walk (cadddr t) here))
        ((join) (match t
                  ((_ j params after body)
                   (table-set! homes (label-id j) here)
                   (walk body here)
                   (walk after (if (table-ref marked (label-id j) #f) (next!) here)))))
        ((loop) (match t
                  ((_ l params inits body . more)
                   (let ((there (if (table-ref marked (label-id l) #f) (next!) here)))
                     (table-set! homes (label-id l) there)
                     (walk body there)))))
        ((goto) (let ((id (label-id (cadr t))))
                  (if (and (not (= (table-ref homes id #f) here)) (not (table-ref marked id #f)))
                      (begin (table-set! marked id #t) (set! changed? #t)))))))
    (walk body 0)
    (if changed? (again)))
  marked)

(define (js-register i)
  (if (< i 8) (string-append "a" (number->string i)) (string-append "X[" (number->string i) "]")))
(define (js-load-registers values)
  (for-each (lambda (v i) (js-emit (js-register i) "=" v ";")) values (iota (length values))))
(define (js-declare names values)
  (if (pair? names) (js-emit "let " (js-join (map (lambda (n v) (string-append n "=" v)) names values)) ";")))
(define (js-pops vars)                   ; what was pushed in this order
  (js-declare (map js-var (reverse vars)) (map (lambda (v) "$S.pop()") vars)))
(define (js-push names)
  (if (pair? names) (js-emit "$S.push(" (js-join names) ");")))

;; The functions of one procedure. here: the loops whose body this function is in, so that a goto is `continue'.
(define (js-emit-procedure body)
  (define marked (js-find-functions body))
  (define labels (make-table))           ; id -> (name loop? params)
  (define (label-function? l) (table-ref marked (label-id l) #f))
  (define (label-name! l loop? params)
    (let ((name (js-new-name (if loop? "L" "J"))))
      (table-set! labels (label-id l) (list name loop? params))
      name))
  (define (go-to-function l args)        ; push what it needs, and pass the arguments
    (let ((name (car (table-ref labels (label-id l) #f))))
      (js-push (map js-var (label-info l)))
      (js-load-registers (map js-for (caddr (table-ref labels (label-id l) #f)) args))
      (js-emit "return " name ";")))
  (define (label-function! name l params body loop?)
    (js-later!
     (lambda ()
       (js-emit "function " name "(){")
       (js-pops (label-info l))
       (js-declare (map js-var params) (map js-register (iota (length params))))
       (if loop?
           (begin (js-emit name ":for(;;){") (emit body (list (label-id l)) #f) (js-emit "}"))
           (emit body '() #f))
       (js-emit "}\n"))))
  (define (statement s)
    (let ((e (js-operation s #f)))
      (if e (js-emit e ";"))))
  (define (condition c)
    (cond ((js-flo? c) "true")
          ((or (record? c) (memq (car c) '(quote proc))) (string-append (js-atom c) "!==false"))
          (else (js-operation c 'word))))
  (define (target f n)                   ; after the registers are loaded
    (cond ((and (pair? f) (eq? (car f) 'known))
           (if (pair? (cddr f)) (js-emit "$self=" (js-atom (caddr f)) ";"))
           (js-emit "return " (js-function (cadr f)) ";"))
          (else
           (let ((a (if (and (pair? f) (eq? (car f) 'unchecked)) (cadr f) f)))
             (js-emit "return $call(" (js-atom a) "," (number->string n) ");")))))
  (define (emit t here entry?)
    (case (car t)
      ((let)
       (let* ((v (cadr t)) (s (caddr t)))
         (if (and (not entry?) (pair? s) (memq (car s) '(self free)))
             (error "JavaScript back end: the closure is not known here:" s))
         (let ((e (js-operation s (cond ((not v) #f) ((js-flo? v) 'double) (else 'word)))))
           (cond ((and v e) (js-emit "let " (js-var v) "=" e ";"))
                 (v (js-emit "let " (js-var v) "=$void;"))
                 (e (js-emit e ";")))))
       (emit (cadddr t) here entry?))
      ((do) (statement (cadr t)) (emit (caddr t) here entry?))
      ((return) (if js-low-mode? (js-emit "return " (js-atom (cadr t)) ";") (js-emit "$v=" (js-atom (cadr t)) ";return $S.pop();")))
      ((if)
       (js-emit "if(" (condition (cadr t)) "){")
       (emit (caddr t) here entry?)
       (js-emit "}else{")
       (emit (cadddr t) here entry?)
       (js-emit "}"))
      ((tail)
       (let ((f (cadr t)) (args (map js-atom (caddr t))))
         (js-load-registers args)
         (target f (length args))))
      ((call)
       (let* ((x (cadr t)) (f (caddr t)) (args (map js-atom (cadddr t))) (rest (list-ref t 4)) (live (list-ref t 5))
              (name (js-new-name "r")))
         (js-push (append (map js-var live) (list name)))
         (js-load-registers args)
         (target f (length args))
         (js-later!
          (lambda ()
            (js-emit "function " name "(){")
            (js-pops live)
            (if x (js-emit "let " (js-var x) (if (js-flo? x) "=$num($v);" "=$v;")))
            (emit rest '() #f)
            (js-emit "}\n")))))
      ((join)
       (match t
         ((_ j params after body)
          (let ((name (label-name! j #f params)))
            (if (label-function? j)
                (begin (label-function! name j params after #f)
                       (emit body here entry?))
                (begin
                  (if (pair? params) (js-emit "let " (js-join (map js-var params)) ";"))
                  (js-emit name ":{")
                  (emit body here entry?)
                  (js-emit "}")
                  (emit after here entry?)))))))
      ((loop)
       (match t
         ((_ l params inits body . more)
          (let ((name (label-name! l #t params)))
            (if (label-function? l)
                (begin (label-function! name l params body #t)
                       (go-to-function l inits))
                (begin
                  (js-declare (map js-var params) (map js-for params inits))
                  (js-emit name ":for(;;){")
                  (emit body here entry?)
                  (js-emit "}")))))))
      ((goto)
       (let* ((l (cadr t)) (args (cddr t)) (info (table-ref labels (label-id l) #f))
              (name (car info)) (loop? (cadr info)) (params (caddr info)))
         (if (and (label-function? l) (not (and loop? (memv (label-id l) here))))
             (go-to-function l args)
             ;; All at once: through temporaries if an argument reads a parameter that was just assigned. A move:
             ;; (parameter value variable-that-the-value-reads).
             (let* ((moves (filter (lambda (m) (not (equal? (car m) (cadr m))))
                                   (map (lambda (p a) (list (js-var p) (js-for p a) (and (record? a) (js-var a)))) params args)))
                    (clash? (let check ((l moves) (written '()))
                              (and (pair? l) (or (member (caddr (car l)) written) (check (cdr l) (cons (car (car l)) written)))))))
               (if clash?
                   (let ((temporaries (map (lambda (m) (js-new-name "t")) moves)))
                     (js-declare temporaries (map cadr moves))
                     (for-each (lambda (m t) (js-emit (car m) "=" t ";")) moves temporaries))
                   (for-each (lambda (m) (js-emit (car m) "=" (cadr m) ";")) moves))
               (js-emit (if loop? "continue " "break ") name ";")))))
      (else (error "JavaScript back end: unknown expression" (car t)))))
  (emit body '() #t))

(define (js-description info)            ; #(name parameters captured position source), as lib/debug.scm has it
  (js-datum (vector (or (car info) 'lambda) (cadr info) (caddr info) (car (cadddr info)) (and include-source? (cdr (cadddr info))))))

(define (js-write-procedure! proc)
  (match proc
    ((_ label params rest? nfree body info)
     (set! js-described (cons (cons label (js-description info)) js-described))
     (if (not (table-ref clause-entries label #f))       ; nobody calls that directly
         (let ((body (annotate body)) (name (js-function label)))
           (set! js-variables (make-table))
           (expand-labels! body)
           (js-emit "function " name "(){")
           (js-declare (map js-var params)
                       (map (lambda (p i) (if (js-flo? p) (string-append "$num(" (js-register i) ")") (js-register i)))
                            params (iota (length params))))
           (js-emit-procedure body)
           (js-emit "}\n"))))))

;; ---- The program -------------------------------------------------------------------------------------

;; The runtime without the lines that are only a comment, and without indentation.
(define (js-runtime-text)
  (let* ((text (read-file (string-append library-directory "../runtime/js/tower.js"))))
    (string-append*
     (map (lambda (line)
            (let ((l (string-trim line)))
              (if (or (= (string-length l) 0) (string-prefix? "//" l)) "" (string-append l "\n"))))
          (string-split text #\newline)))))

(define (js-generate checked port)
  (define program (believed checked))    ; src/improve.scm: promises have served
  (define procs (remove low? (cddr program)))
  (define lows (filter low? (cddr program)))
  (define runtime (js-runtime-text))
  (set! js-procs (make-table)) (set! js-names (make-table)) (set! js-general (make-table)) (set! js-closures (make-table))
  (set! js-symbols (make-table)) (set! js-constants (make-table)) (set! js-symbol-list '()) (set! js-constant-list '())
  (set! js-runtime-used '()) (set! js-todo '()) (set! js-count 0)
  (set! js-out (open-output-string))
  (set! js-low (make-table)) (set! js-closure-labels (make-table)) (set! js-described '()) (set! js-low-mode? #f)
  (for-each (lambda (p) (table-set! js-low (cadr p) (list (string-append "p_" (js-mangle (cadr p))) (map cadr (caddr p)) (cadddr p)))) lows)
  (for-each js-write-low-procedure! lows)
  (for-each (lambda (p) (table-set! js-procs (cadr p) (list (caddr p) (cadddr p)))) procs)
  (for-each js-write-procedure! procs)
  (let ((statics (map (lambda (s)
                        (let ((value (if (pair? (cdr s)) (js-datum (cadr (cdr s))) (js-static-closure (cdr s)))))
                          (string-append (js-symbol (car s)) ".v=" value ";\n")))
                      (cadr program)))
        (main (js-function '%main))
        (trap (js-function '%trap)))
    (let drain ()
      (when (pair? js-todo)
        (let ((write! (car js-todo))) (set! js-todo (cdr js-todo)) (write!) (drain))))
    ;; Procedures of the runtime that are used as values of their variables.
    (let ((globals
      (map (lambda (s) (string-append (js-symbol s) ".v=" (js-static-closure s) ";\n"))
           (filter (lambda (s) (and (assq s runtime-procedures) (not (assq s (cadr program))))) (reverse js-symbol-list)))))
    (let drain ()
      (when (pair? js-todo)
        (let ((write! (car js-todo))) (set! js-todo (cdr js-todo)) (write!) (drain))))
    ;; All is in one function, which a page calls (see the runtime).
    (write-string "(function $program($given){\n" port)
    (write-string runtime port)
    (write-string (get-output-string js-out) port)
    (for-each (lambda (label)
                (let ((name (table-ref js-names label #f)))
                  (if (and name (not (string-search runtime (string-append "function " name "("))))
                      (write-string (string-append "function " name "(){$missing(" (js-quoted (symbol-name label)) ");}\n") port))))
              (delete-duplicates js-runtime-used))
    (for-each (lambda (s) (write-string (string-append "const " (table-ref js-symbols s #f) "=$sym(" (js-quoted (symbol-name s)) ");\n") port))
              (reverse js-symbol-list))
    (for-each (lambda (c) (write-string (string-append "const " (car c) "=" (cdr c) ";\n") port)) (reverse js-constant-list))
    (for-each (lambda (s) (write-string s port)) (append statics globals))
    ;; A description is on the function that only closures of its procedure have.
    (for-each (lambda (d)
                (let ((general (table-ref js-general (car d) #f)))
                  (write-string (string-append (or general (js-function (car d))) ".i=" (cdr d) ";\n") port)))
              (filter (lambda (d) (table-has? js-closure-labels (car d))) (reverse js-described)))
    (write-string (string-append "$run(" main "," trap ");\n})();\n") port))))

(set! js-writer js-generate)
