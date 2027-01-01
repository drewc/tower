;;; dynamic.scm -- dynamic binding.
;;;
;;; The system provides one word of state per thread, (%dynamic), which
;;; continuations capture and restore. We keep there a list of bindings
;;; (key . value), innermost first. A key is a symbol for the library's own
;;; bindings, or a parameter object.

(define (%dynamic-ref key default)
  (let ((binding (%dynamic-binding key)))
    (if binding (cdr binding) default)))

(define (%with-binding key value thunk)
  (let ((saved (%dynamic)))
    (%set-dynamic! (cons (cons key value) saved))
    (let ((result (thunk)))
      (%set-dynamic! saved)
      result)))

;; A parameter p is a procedure: (p) is its value. The converter applies to the
;; initial value and to those given to parameterize, which obtains it by calling
;; (p %convert v).
(define (make-parameter value . converter)
  (let ((convert (if (pair? converter) (car converter) (lambda (x) x))))
    (let ((value (convert value)))
      (define p (case-lambda (() (%dynamic-ref p value)) ((_ new) (convert new))))
      p)))

(define %convert '(convert))

;; (parameterize ((p v) ...) body ...). All values are computed before binding.
(define-macro (parameterize bindings . body)
  (let loop ((l bindings) (evaluate '()) (code `(let () ,@body)))
    (if (null? l)
        `(let* ,(reverse evaluate) ,code)
        (let ((p (gensym)) (v (gensym)))
          (loop (cdr l)
                `((,v (,p %convert ,(cadr (car l)))) (,p ,(car (car l))) ,@evaluate)
                `(%with-binding ,p ,v (lambda () ,code)))))))
