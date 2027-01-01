;; Which kinds of objects are there at all? For places.scm and improve.scm. docs/TYPES.md, "Kinds that nobody makes".
;;
;; The library can print, compare and hash whatever there is: flonums, ratios, integers of any size, hash tables. Most programs make only a few of these. If
;; no code that can run makes a bignum, then (bignum? x) is false for every x, and what is behind that test is not needed,
;; nor what only that would call.
;;
;; That is one more question for the search in places.scm: we suppose that nothing is made; each operation that makes something, on a path that can be taken,
;; wakes the procedures that have asked for this kind. Many kinds are only made by code that has one already, so it matters that we start with none.
;; It is for objects of all kinds what D. F. Bacon and P. F. Sweeney, Fast static analysis of C++ virtual function calls (1996), do for classes.
;;
;; Only for an executable made with --whole, without `eval': else there is code that we do not see.

(define kinds? #f)                       ; do we know?
(define kinds (make-table))              ; a type of `counted-kinds', or the number of the variable for a descriptor -> slot: any if there are such objects
(define counted-kinds '(flo bignum ratio complex doubles))
(define (forget-kinds! known?)
  (set! kinds? known?)
  (set! unread (make-table))
  (set! kinds (make-table)))

(define (kind-key type) (if (var? type) (var-id type) type))
(define (kind-slot type)
  (let ((key (kind-key type)))
    (or (table-ref kinds key #f) (let ((p (new-slot 'none))) (table-set! kinds key p) p))))

;; Is it certain that no object has this type, one of `counted-kinds' or the descriptor of a record?
(define (none-exists? type)
  (and kinds? (or (var? type) (memq type counted-kinds))
       (eq? (read-slot (kind-slot type)) 'none)
       (or (not (var? type)) (eq? (read-slot (kind-slot 'every-record)) 'none))))
(define (exists! type) (if (and kinds? searching?) (add-to-place! (kind-slot type) 'any)))
(define (all-exist!) (for-each exists! (cons 'every-record counted-kinds)))

;; An operation may make something.
(define (note-made! s)
  (when kinds?
    (case (car s)
      ((/) (exists! 'flo))
      ((%ratio) (exists! 'ratio))
      ((%record) (let ((type (descriptor (cadr s)))) (cond (type (exists! type)) ((not (constant? (cadr s))) (exists! 'every-record)))))
      (else
       (case (let ((p (primitive (car s)))) (and p (primitive-result p)))
         ((flo) (if (not (eq? (car s) '%record-ref-flonum)) (exists! 'flo)))      ; that one was there before
         ((complex) (exists! 'complex) (exists! 'flo))
         ((any) (let ((low (find-low-procedure (car s)))) (if (or (find-host-function (car s)) (and low (not (in-library? (low-procedure-file low))))) (all-exist!)))))))))

;; So may a call of the runtime. (What gets a descriptor from us, as %make-record: see `note-constant!' and look-at-values! in places.scm.)
(define (note-made-by-runtime! label)
  (when kinds?
    (case label
      ((%make-digits %new-digits) (exists! 'bignum))
      ((%integer+ %integer- %integer* %integer-quotient %integer-remainder %integer-gcd %integer-shift %integer-bits %integer-power
        %integer-sqrt %power-modulo %text->integer)
       (if js-target? (exists! 'bignum)))                                        ; those of JavaScript: lib/js-integers.scm
      ((make-f64vector) (exists! 'doubles) (exists! 'flo))
      ((%load-module) (all-exist!)))))

(define (note-constant! d)               ; it is mentioned by code that can run
  (let look ((d d))
    (cond ((pair? d) (look (car d)) (look (cdr d)))
          ((vector? d) (for-each look (vector->list d)))
          ((symbol? d) #f) ((fixnum? d) #f)
          ((flonum? d) (exists! 'flo))
          ((bignum? d) (exists! 'bignum))
          ((ratio? d) (exists! 'ratio) (look (%numerator d)) (look (%denominator d)))
          ((%flcomplex? d) (exists! 'complex) (exists! 'flo)))))

;; Tables of the library, as that of the powers of 10, are values of global variables that few programs read. They count when somebody does.
(define unread (make-table))             ; global variable -> the constants that it may have, or #f: it has been read
(define (later! name a)                  ; the variable gets the atom a
  (and kinds? (not (record? a)) (eq? (car a) 'quote) (table-ref global-slots name #f)
       (let ((constants (table-ref unread name '()))) (and constants (begin (table-set! unread name (cons a constants)) #t)))))
(define (note-read! name)
  (let ((constants (table-ref unread name '())))
    (when (and kinds? constants)
      (table-set! unread name #f)
      (for-each (lambda (a) (note-constant! (cadr a))) constants))))
