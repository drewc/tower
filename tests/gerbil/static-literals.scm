;;; The strings and keywords of a program for WebAssembly are static data (src/r7rs-compile.scm): in Gambit mode a literal string can be changed,
;;; and one that gets a character above 255 points into the heap from then on, which the collector has to follow; keywords are found by name.
;;; With an argument, procedures run that the record of --cold did not see. Gambit prints the same.
(define (show . l) (for-each (lambda (x) (write x) (display " ")) l) (newline))
(define kept #f)
(define (churn n) (if (> n 0) (begin (set! kept (make-vector 1000 n)) (churn (- n 1)))))
;; A keyword that is looked up, without being made, before anything else asks for one
(define found (##find-interned-keyword "first-asked"))
(show (eq? found first-asked:) (##find-interned-keyword "nobody-wrote-this"))

(define (change s) (string-set! s 0 (integer->char 955)) s)
(define (lit) "alpha")
(define quoted '("gamma" ("delta" . 5) #("eps") zeta: "eta"))
(change (lit))
(for-each change (list (car quoted) (car (cadr quoted)) (vector-ref (caddr quoted) 0)))
(churn 100000) (##gc)
(show (lit) quoted (eq? (cadddr quoted) (string->keyword (string-append "ze" "ta"))))

;; Keywords that are made while the program runs
(define (f #!key a b) (list a b))
(show (apply f (list (string->keyword (string-append "" "b")) 2)))
(define (g) (keyword-hash hashed:))
(show (= (g) (keyword-hash (string->keyword (string-append "hash" "ed")))) (= (##symbol-hash hashed:) (g)))

;; What only the second file of --cold has
(define (late n)
  (let loop ((i 0))
    (if (< i n) (loop (+ i 1)) (list lonely: "cold literal" '("in a cold list") (keyword-hash lonely:)))))
(define procedures (vector late))
(if (> (length (command-line)) 1)
    (let ((before (##find-interned-keyword "lonely")))          ; the procedure has not run yet
      (let ((r ((vector-ref procedures 0) 3)))
        (change (cadr r))
        (change (car (caddr r)))
        (churn 100000) (##gc)
        (show ((vector-ref procedures 0) 3))
        (show (eq? before (car r)) (eq? (car r) (string->keyword "lonely")) (= (cadddr r) (keyword-hash (string->keyword (string-append "lone" "ly"))))))))
