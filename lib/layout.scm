;;; layout.scm -- names for the words of values in memory, shared by low.scm and decimals.scm (docs/VALUES.md).
;;;
;;; The rest of the low-level library is in lib/low.scm; the core printer lib/decimals.scm needs the string layout
;;; before it, and low.scm is loaded after the rest of the core library.

;; A layout gives names to words in memory:
;;
;;     (define-layout (pair-object value 1) (head value) (tail value))
;;
;; describes what a value with tag 1 points to, or for (name word 0) what is at an
;; address: fields of 8 bytes one after the other. It defines (pair-object-head p) and
;; (set-pair-object-head! p x) for fields that are a word, a value or a double. A field
;; of type `address' is where the rest begins, of any length: just (string-object-bytes s).
(define-macro (define-layout reference . fields)
  (let ((name (car reference)) (type (cadr reference)) (tag (caddr reference)))
    `(begin
       ,@(let loop ((l fields) (offset (- tag)))
           (if (null? l) '()
               (let* ((field (caar l)) (of (cadar l))
                      (base (if (eq? type 'value) '(value->word p) 'p))
                      (place (cond ((< offset 0) `(- ,base ,(- offset))) ((= offset 0) base) (else `(+ ,base ,offset))))
                      (get (symbol-append name '- field)) (set (symbol-append 'set- name '- field '!)))
                 (append
                  (case of
                    ((address) `((define-primitive (,get (p ,type)) word ,place)))
                    ((word) `((define-primitive (,get (p ,type)) word (load ,place))
                              (define-primitive (,set (p ,type) (x word)) void (store! ,place x))))
                    ((value) `((define-primitive (,get (p ,type)) value (word->value (load ,place)))
                               (define-primitive (,set (p ,type) (x value)) void (store-value! ,place (value->word x)))))
                    ((double) `((define-primitive (,get (p ,type)) double (load-double ,place))
                                (define-primitive (,set (p ,type) (x double)) void (store-double! ,place x))))
                    (else (error "define-layout: fields are of type word, value, double or address, not" of)))
                  (loop (cdr l) (+ offset 8)))))))))

;;; ---------------------------------------------------------------- How values look

;; See docs/VALUES.md.
(define-layout (string-object value 2) (header word) (bytes address))
(define-layout (symbol-object value 2) (header word) (value value) (name value) (hash word))

(define-primitive (fixnum->word (x value)) word (shift-right (value->word x) 3))
(define-primitive (word->fixnum (n word)) value (word->value (shift-left n 3)))
(define-primitive (string-object-length (s value)) word (unsigned-shift-right (string-object-header s) 16))
