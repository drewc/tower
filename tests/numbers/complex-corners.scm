;; Arithmetic on complex numbers at zeros, infinities, nans, and where something overflows. There are three ways to compute the same:
;; %on-parts of lib/r7rs/complex.scm, with any kinds of parts; the operation called as a value; and in line, where the compiler
;; keeps the parts as doubles (src/complex.scm). All must agree, also in the signs of zeros. With an argument, prints all results.
(import (scheme base) (scheme complex) (scheme inexact) (scheme write) (scheme process-context) (srfi 69) (only (tower core) %on-parts spawn thread-join))

(define print? (pair? (cdr (command-line))))
(define wrong 0)
(define count 0)
(define (same? a b) (or (eqv? a b) (and (number? a) (number? b) (same-part? (real-part a) (real-part b)) (same-part? (imag-part a) (imag-part b)))))
(define (same-part? x y) (or (eqv? x y) (and (nan? x) (nan? y) (inexact? x) (inexact? y))))    ; nans have signs, too
(define (check what a b . results)
  (set! count (+ count 1))
  (when print? (write (list what a b (car results))) (newline))
  (when (not (and (same? (car results) (cadr results)) (same? (car results) (car (cddr results)))))
    (set! wrong (+ wrong 1))
    (write (list "WRONG:" what a b results)) (newline)))

(define values-of-parts '(0. -0. 1. -1. .1 -2.5 3e200 -1e-200 5e-324 +inf.0 -inf.0 +nan.0))
(define reals (append values-of-parts '(0 1 -1 2 7 -3 1152921504606846975 123456789012345678901234567890 1/3)))

(define (as-boolean x) (if (eq? x 0) #t (if (eq? x 1) #f x)))
(define-syntax in-line
  (syntax-rules ()
    ((_ op) (vector 'op op
                    (lambda (x y u v) (let ((a (make-rectangular x y)) (b (make-rectangular u v))) (op a b)))
                    (lambda (x y u) (let ((a (make-rectangular x y))) (op a u)))
                    (lambda (x u v) (let ((b (make-rectangular u v))) (op x b)))
                    (lambda (a b) (op a b))))))
(define operations (list (in-line +) (in-line -) (in-line *) (in-line /) (in-line =)))
(define (reference op x y u v) (let ((r (%on-parts op x y u v))) (if (eq? op '=) (as-boolean r) r)))

(define (for-all f . lists)
  (let loop ((ls lists) (args '()))
    (if (null? ls) (apply f (reverse args)) (for-each (lambda (x) (loop (cdr ls) (cons x args))) (car ls)))))

(for-each
 (lambda (o)
   (let ((name (vector-ref o 0)) (op (vector-ref o 1)) (cc (vector-ref o 2)) (cr (vector-ref o 3)) (rc (vector-ref o 4)) (any (vector-ref o 5)))
     (for-all (lambda (x y u v)
                (let ((a (make-rectangular x y)) (b (make-rectangular u v)))
                  (check name a b (reference name x y u v) (op a b) (cc x y u v))
                  (check name a b (reference name x y u v) (op a b) (any a b))))
              values-of-parts values-of-parts values-of-parts values-of-parts)
     (for-all (lambda (x y u)
                (let ((a (make-rectangular x y)))
                  (check name a u (reference name x y u 0) (op a u) (cr x y u))
                  (check name a u (reference name x y u 0) (op a u) (any a u))
                  (check name u a (reference name u 0 x y) (op u a) (rc u x y))))
              values-of-parts values-of-parts reals)))
 operations)

(define (negated x y) (- (make-rectangular x y)))
(define (doubled x y) (let ((z (make-rectangular x y))) (+ z z 1 (* 2 z))))
(define (is-zero? x y) (zero? (make-rectangular x y)))
(for-all (lambda (x y)
           (let ((z (make-rectangular x y)))
             (check '- z #f (%on-parts '- 0 0 x y) (apply - (list z)) (negated x y))
             (check 'zero? z #f (and (= x 0) (= y 0)) (apply zero? (list z)) (is-zero? x y))
             (check 'inexact z #f z (inexact z) (inexact (make-rectangular x y)))
             (check 'sum z #f (apply + (list (apply + (list z z)) 1 (apply * (list 2 z)))) (doubled x y) (doubled x y))
             (check 'magnitude z #f
                    (cond ((or (infinite? x) (infinite? y)) +inf.0) ((or (nan? x) (nan? y)) +nan.0) (else
                        (let* ((a (abs x)) (b (abs y)) (l (if (< a b) b a)) (s (if (< a b) a b))) (if (= l 0.) 0. (let ((q (/ s l))) (* l (sqrt (+ 1. (* q q)))))))))
                    (apply magnitude (list z)) (magnitude (make-rectangular x y)))))
         values-of-parts values-of-parts)

;; Loops and joins where the variables are complex numbers, but not all the time or not everywhere.
(define (power z n) (let loop ((i 0) (p 1)) (if (= i n) p (loop (+ i 1) (* p z)))))
(define (kept z n) (let loop ((i 0) (p z) (l '())) (if (= i n) l (loop (+ i 1) (+ (* p z) .5) (if (odd? i) (cons p l) l)))))
(define (swapped a b n) (let loop ((i 0) (a a) (b b)) (if (= i n) (list a b) (loop (+ i 1) b (- a b)))))
(define (chosen z flag) (let ((w (if flag (* z z) (vector-ref (vector z) 0)))) (cons w (real-part w))))
(define (escaping z n) (let loop ((i 0) (p (* z 1.))) (if (= i n) (lambda () p) (loop (+ i 1) (* p p)))))
(define (until-large z) (let loop ((w z) (i 0)) (if (or (= i 100) (> (magnitude w) 2.)) (values w i) (loop (+ (* w w) z) (+ i 1)))))
(define-syntax expect (syntax-rules () ((_ e value) (let ((r e)) (set! count (+ count 1)) (if (not (equal? r value)) (begin (set! wrong (+ wrong 1)) (write (list "WRONG:" 'e r)) (newline)))))))
(expect (power 0.+1.i 6) -1.+0.i)
(expect (power +i 6) -1)
(expect (power 2. 6) 64.)
(expect (kept 0.+1.i 5) '(1.+.5i -.5+0.i))
(expect (swapped 1.+1.i 2.+0.i 3) '(3.-1.i -4.+2.i))
(expect (list (chosen 1.+2.i #t) (chosen 1.+2.i #f) (chosen 3 #t)) '((-3.+4.i . -3.) (1.+2.i . 1.) (9 . 9)))
(expect ((escaping 0.+2.i 2)) 16.-0.i)
(expect (call-with-values (lambda () (until-large 1.+1.i)) list) '(1.+3.i 1))
(expect (call/cc (lambda (k) (with-exception-handler (lambda (e) (k 'error)) (lambda () (+ (* 1.+1.i 2.) 'a))))) 'error)
(expect (call/cc (lambda (k) (with-exception-handler (lambda (e) (k 'error)) (lambda () (< (* 1.+1.i 2.) 1))))) 'error)
(expect (let ((v (make-vector 3 1.+1.i))) (vector-set! v 1 (* (vector-ref v 0) (vector-ref v 2))) v) #(1.+1.i 0.+2.i 1.+1.i))
(expect (list (eqv? 1.+0.i 1.) (equal? 1.+0.i (make-rectangular 1. 0.)) (eqv? 1.+0.i 1.-0.i) (eqv? 1.+0.i 1+0.i)) '(#f #t #f #f))

;; What asks for the kind of an object: hash tables, exactness, text, `eq?' of parts that are the same.
(expect (let ((t (make-hash-table equal?)))
          (hash-table-set! t 1.5+2.i 'a) (hash-table-set! t 1+2i 'b) (hash-table-set! t (list 1.+0.i) 'c)
          (map (lambda (k) (hash-table-ref/default t k #f)) (list (make-rectangular 1.5 2.) (make-rectangular 1 2) (list (+ .5+0.i .5)) 1.5-2.i 1.+2.i)))
        '(a b c #f #f))
(expect (list (exact 1.5+2.i) (inexact 1+2i) (exact? 1.+2.i) (inexact? 1.+2.i) (exact? 1+2i) (inexact? 1+2.i)) '(3/2+2i 1.+2.i #f #t #t #t))
(expect (map number->string (list 1.5-2.i -0.+0.i (make-rectangular 0 1.) 1e300+1e-300i)) '("1.5-2.0i" "-0.0+0.0i" "+1.0i" "1.0e300+1.0e-300i"))
(expect (map (lambda (z) (list (complex? z) (real? z) (number? z) (finite? z) (nan? z))) (list 1.+2.i +inf.0+2.i 1.+nan.0i)) '((#t #f #t #t #f) (#t #f #t #f #f) (#t #f #t #f #t)))

;; Loops over vectors of them (src/counted.scm): what is stored needs space, in each round.
(define (scale! v z) (do ((i 0 (+ i 1))) ((= i (vector-length v)) v) (vector-set! v i (* z (vector-ref v i)))))
(define (total v) (do ((i 0 (+ i 1)) (s 0.+0.i (+ s (vector-ref v i)))) ((= i (vector-length v)) s)))
(let ((v (vector-map (lambda (x) (make-rectangular x 1.)) (make-vector 3000 2.))))
  (do ((k 0 (+ k 1))) ((= k 400)) (scale! v 0.+1.i))
  (expect (list (vector-ref v 0) (vector-ref v 2999) (total v)) '(2.+1.i 2.+1.i 6000.+3000.i)))

;; Several threads make such numbers, and the collector moves them.
(define (work k) (let loop ((i 0) (z (make-rectangular 1. (inexact k))) (l '())) (if (= i 30000) (list z (length l)) (loop (+ i 1) (* z 0.+1.i) (if (= 0 (modulo i 10)) (cons z (if (= 0 (modulo i 1000)) '() l)) l)))))
(expect (let ((threads (map (lambda (k) (spawn (lambda () (work k)))) '(1 2 3 4 5 6)))) (map thread-join threads))
        (map (lambda (k) (list (make-rectangular 1. (inexact k)) 100)) '(1 2 3 4 5 6)))

(display count) (display " results, ") (display wrong) (display " wrong") (newline)
(exit (if (= wrong 0) 0 1))
