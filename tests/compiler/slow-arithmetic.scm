;; Calls of slow arithmetic push their frame without a space test: see segment-cost in src/segments.scm. Here
;; those frames are as large as that allows, and right before them a segment takes as much as it may without
;; asking. To be run with -DCHECK_HEAP and small blocks.
(exact-numbers)

;; (define (name x l) ...): n variables from the list l, then a list of so many, made without a test between, then sums that
;; are no fixnums if x is large, while all variables are live. Another procedure makes a list of everything: if
;; this one did, it would have to ask for more, and that hides the mistakes we look for.
(define-macro (define-large name n made)
  (let ((vars (map (lambda (i) (string->symbol (string-append "v" (number->string i)))) (iota n)))
        (collect (symbol-append name '-collect)))
    `(begin
       (define ,collect #f)              ; assigned, and so never inlined
       (set! ,collect (lambda (a b c new ,@vars) (list a b c new ,@vars)))
       (define (,name x l)
         (let* ,(append-map (lambda (v) `((,v (car l)) (l (cdr l)))) vars)
           (let* ((new (list ,@(list-head vars made))) (a (+ x v0)) (b (+ a x)) (c (- b v1)))
             (,collect a b c new ,@vars)))))))

(define-large large-frame 220 110)      ; 220 words for the list, 224 for the frame
(define-large larger-frame 245 110)     ; too large to go without a test
(define-large small-frame 3 1)

(define big 1152921504606846975)        ; the largest fixnum
(define (test f n x)
  (let* ((l (iota n)) (r (f x l)))
    (if (not (and (= (car r) x) (= (cadr r) (* 2 x)) (= (caddr r) (- (* 2 x) 1))
                  (equal? (list-tail r 4) l) (equal? (cadddr r) (list-head l (min n (length (cadddr r)))))))
        (error "wrong result" x r))))
(define (repeat n)
  (when (> n 0)
    (for-each (lambda (x) (test large-frame 220 x) (test larger-frame 245 x) (test small-frame 3 x))
              (list 1 big (* big big) 1.5 (- big)))
    (repeat (- n 1))))
(repeat (if (pair? (command-line)) (string->number (car (command-line))) 300))
(print "slow arithmetic: all good\n")
