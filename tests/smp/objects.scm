;; Objects made by one thread and read by others: complete, whatever way they came, also while threads are created and end and the
;; collector runs. x86 keeps the order of stores by itself; so mistakes in memory order show under the thread sanitizer (run.sh), which knows
;; only the order that the C promises, and on other processors.
(include "common.scm")

;; An object whose content tells whether it is whole: a tree with a sum, a record, a string, a vector, a flonum in a box...
(define-record package number tree text numbers sum)
(define (make-tree d n) (if (= d 0) n (cons (make-tree (- d 1) (* 2 n)) (make-tree (- d 1) (+ 1 (* 2 n))))))
(define (tree-sum t) (if (pair? t) (+ (tree-sum (car t)) (tree-sum (cdr t))) t))
(define (new-package n)
  (let ((t (make-tree 4 n))) (make-package n t (number->string n) (vector n (list n) (* 1. n)) (tree-sum t))))
(define (whole? p)
  (let ((n (package-number p)))
    (and (= (tree-sum (package-tree p)) (package-sum p)) (string=? (package-text p) (number->string n))
         (let ((v (package-numbers p))) (and (= (vector-ref v 0) n) (= (car (vector-ref v 1)) n) (= (vector-ref v 2) n))))))

;; Without any lock, readers see what is there now, an older one or a newer one: but it is whole, and never gets older again.
(define (publish name put! get)
  (let* ((go-on? #t) (n (* 3000 scale))
         (readers (map (lambda (i) (spawn (lambda ()
                                     (let loop ((last 0) (bad 0) (backwards 0))
                                       (let* ((p (get)) (ok? (whole? p)) (number (package-number p))
                                              (bad (if ok? bad (+ bad 1))) (backwards (if (< number last) (+ backwards 1) backwards)))
                                         (if (and go-on? (< number n)) (begin (if (= 0 (remainder number 64)) (thread-yield)) (loop number bad backwards)) (list bad backwards)))))))
                       (iota 4))))
    (let loop ((i 1)) (if (<= i n) (begin (put! (new-package i)) (if (= 0 (remainder i 256)) (thread-yield)) (loop (+ i 1)))))
    (let ((l (map (lambda (t) (thread-join t 60 'hangs)) readers)))
      (check (string-append "whole objects through " name) l '((0 0) (0 0) (0 0) (0 0))))))
(define variable (new-package 0))
(publish "a variable" (lambda (p) (set! variable p)) (lambda () variable))
(let ((pair (cons (new-package 0) 0))) (publish "a pair" (lambda (p) (set-car! pair p)) (lambda () (car pair))))
(let ((v (make-vector 10 (new-package 0)))) (publish "a vector" (lambda (p) (vector-set! v 7 p)) (lambda () (vector-ref v 7))))
(let ((c (make-cell (new-package 0)))) (publish "a field" (lambda (p) (set-cell-value! c p)) (lambda () (cell-value c))))
(let ((c (make-cell (new-package 0))))
  (publish "compare-and-swap" (lambda (p) (let ((old (cell-value c))) (if (not (%record-cas! c 1 old p)) (error "nobody else writes")))) (lambda () (cell-value c))))
(let ((captured (new-package 0))) (publish "a captured variable" (lambda (p) (set! captured p)) (lambda () captured)))

;; Atomic addition by many; each number is given out once.
(let* ((c (make-cell 0)) (n (* 5000 scale))
       (l (all-of 8 (lambda (t) (let loop ((i 0) (last -1) (s 0)) (if (= i n) s (let ((x (add! c 1))) (if (<= x last) (error "a number came twice" x)) (loop (+ i 1) x (+ s x))))))))
       (all (* 8 n)))
  (check "atomic addition" (list (cell-value c) (sum l)) (list all (quotient (* all (- all 1)) 2))))
;; A stack without locks: push and pop by compare-and-swap (Treiber, 1986). The collector keeps an address from being used again too soon (ABA).
(let ((stack (make-cell '())) (n (* 2000 scale)))
  (define (push! x) (let ((l (cell-value stack))) (if (not (%record-cas! stack 1 l (cons x l))) (push! x))))
  (define (pop!) (let ((l (cell-value stack))) (cond ((null? l) #f) ((%record-cas! stack 1 l (cdr l)) (car l)) (else (pop!)))))
  (let ((got (all-of 8 (lambda (t) (let loop ((i 0) (s 0) (count 0))
                                     (if (= i n) (cons s count)
                                         (begin (push! (list (+ i (* t n))))
                                                (if (= 0 (remainder i 3)) (work 30))
                                                (let ((x (pop!))) (loop (+ i 1) (if x (+ s (car x)) s) (if x (+ count 1) count))))))))))
    (let ((rest (let loop ((l '())) (let ((x (pop!))) (if x (loop (cons (car x) l)) l)))) (all (* 8 n)))
      (check "a stack without locks" (list (+ (sum (map car got)) (sum rest)) (+ (sum (map cdr got)) (length rest))) (list (quotient (* all (- all 1)) 2) all)))))

;; Threads are started by threads, end, and are garbage; meanwhile all exchange packages. What is received is whole, each once.
(define (market threads packages)
  (let ((c (new-channel 8)) (bad (make-cell 0)) (total (make-cell 0)) (count (make-cell 0)))
    (define (seller t i) (if (< i packages) (begin (channel-send! c (new-package (+ i (* t packages))))
                                                    ;; Each lives for some messages only: the next one goes on.
                                                    (if (= 0 (remainder i 7)) (spawn (lambda () (seller t (+ i 1)))) (seller t (+ i 1))))
                             (channel-send! c #f)))
    (define (buyer)
      (let ((p (channel-receive! c)))
        (if p (begin (if (not (whole? p)) (add! bad 1)) (add! total (package-number p)) (add! count 1)
                     (if (= 0 (remainder (package-number p) 5)) (thread-join (spawn buyer)) (buyer))))))
    (times threads (lambda (t) (spawn (lambda () (seller t 0)))))
    (all-of threads (lambda (t) (buyer)))
    (let ((all (* threads packages))) (equal? (list (cell-value bad) (cell-value count) (cell-value total)) (list 0 all (quotient (* all (- all 1)) 2))))))
(check "a market of short-lived threads" (map (lambda (n) (market n (* 300 scale))) '(1 3 10 40)) '(#t #t #t #t))

;; Threads that wait while the collector moves everything they have on their stacks.
(let* ((gate (new-channel)) (n (* 500 scale))
       (l (map (lambda (i) (spawn (lambda () (let ((p (new-package i)) (q (list (new-package (+ i 1)))))
                                                (define (down d) (if (= d 0) (begin (channel-receive! gate) 0) (let ((x (list d))) (+ (down (- d 1)) (car x)))))
                                                (and (= (down (remainder i 50)) (quotient (* (remainder i 50) (+ 1 (remainder i 50))) 2)) (whole? p) (whole? (car q)))))))
               (iota n))))
  (all-of 4 (lambda (t) (times (* 1000 scale) (lambda (i) (new-package i)))))
  (channel-close! gate)
  (check "stacks of waiting threads" (every (lambda (x) x) (map thread-join l)) #t))
;; Many threads started at once, by one, while others are awake already and take them out of its queue as they come: no lock is taken between that a thread
;; is made and that it runs elsewhere, so only the order of the queue itself says that it is complete. Each has an object made for it just before.
(define (burst n)
  (let ((threads (let loop ((i 0) (l '()))
                   (if (= i n) l (loop (+ i 1) (cons (let ((x (vector i (* 2 i) (list i)))) (spawn (lambda () (+ (vector-ref x 0) (vector-ref x 1) (car (vector-ref x 2)))))) l))))))
    (sum (map thread-join threads))))
(check "threads started in bursts" (map (lambda (i) (burst 2000)) (iota (* 5 scale))) (map (lambda (i) (* 4 (quotient (* 2000 1999) 2))) (iota (* 5 scale))))
(finish-checks "objects")
