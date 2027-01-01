;; What remains to be decided in segments, for all back ends: segments -> segments. After this, a back end finds out nothing about a program: it
;; writes what stands there. See docs/UNIVERSAL-BACKEND.md. The forms of src/cut.scm become:
;;
;;   (do (%check (test ...) blame a b) T . who)       if one of the tests fails: an error, of the operation `blame' with these operands (b may be #f)
;;   (let x s T . who), (do s T . who), (if c T U . who)     no operation makes a test of its own any more, but for arithmetic, which has several ways
;;   (tail F args . who)
;;   (call x F args SEGMENT (how rare? store ...) who line . origin)    the frame. how: new; again, where this segment had this frame before; or same,
;;                                          if what it returns to is there as well. store: what to put there, or #f if it is there. line: of the source
;;   (jump SEGMENT (store ...) a ...)
;;   (loop l params inits body poll home rounds fast)    rounds: so many copies of the body for each test. fast: rounds without tests, or #f: counted.scm
;;   poll: (n . (jump ...)), or #f
;;
;; A test is (name a ...): checks.scm. blame: a name, or (test name name), for an operation that can fail in two ways.
;; F, what is called: a variable, that must be tested; (unchecked f), which is a procedure; (known label), (known label closure); (blamed label), a
;; procedure that is not told its closure but who is to blame.
;; who, if something fails here: () this procedure; (spot ...), a place that was inlined: `placed' in lower.scm; (value a), as a says; in a call also #f: nobody,
;; the frame says it.
;; There are no %blame! and %line any more.

(define (settle-segments! segments)
  (set! line-to-come #f)
  (for-each settle-segment! segments)
  segments)
(define line-to-come #f)                 ; of the next call in the text

(define (settle-segment! s)
  (when (segment-body s)
    (set-segment-body! s (settle (segment-body s) s '() (segment-known s)))
    (for-each (lambda (c)
                (define body (tail-copy-body c))
                (define loop? (car (cdr (assq (tail-copy-label c) label-code))))
                (set-tail-copy-rounds! c (if loop? (rounds-for-test (tail-copy-label c) (tail-copy-params c) body (segment-rare? s)) 1))
                (set-tail-copy-poll! c (settled-poll (tail-copy-poll c) (tail-copy-params c) s))
                (set-tail-copy-body! c (settle body s '() (tail-copy-known c))))
              (segment-copies s))))

;; t is in segment s. who: see above. known: variables that hold procedures.
(define (settle t s who known)
  (define (go t) (settle t s who known))
  (define (tested operation who then)    ; what comes before it, then `then'
    (let ((check (check-of operation))) (if check (cons* 'do check then who) then)))
  (define (who-at origin) (if (pair? origin) origin who))
  (case (car t)
    ((let) (let ((who (who-at (cddddr t)))) (tested (caddr t) who (cons* 'let (cadr t) (without-tests (caddr t)) (go (cadddr t)) who))))
    ((do)
     (let ((operation (cadr t)))
       (case (car operation)
         ((%blame!) (settle (caddr t) s (list 'value (cadr operation)) known))
         ((%line) (set! line-to-come (and (constant? (cadr operation)) (cadr (cadr operation)))) (go (caddr t)))
         ((%space %self) (cons* 'do operation (go (caddr t)) '()))
         (else (let ((who (who-at (cdddr t)))) (tested operation who (cons* 'do (without-tests operation) (go (caddr t)) who)))))))
    ((if) (let* ((who (who-at (cddddr t))) (yes (go (caddr t))) (no (go (cadddr t)))) (tested (cadr t) who (cons* 'if (without-tests (cadr t)) yes no who))))
    ((tail) (cons* 'tail (settled-callee (cadr t) known) (caddr t) (who-at (cdddr t))))
    ((call)
     (let* ((back (list-ref t 4)) (again? (eq? back s)) (line line-to-come))
       (set! line-to-come #f)
       (cons* 'call (cadr t) (settled-callee (caddr t) known) (cadddr t) back
              (cons* (cond ((not again?) 'new) ((segment-kept s) 'same) (else 'again)) (untested-call? t) (frame-stores (list-ref t 5) s))
              (if (null? who) #f who) line (list-tail t 6))))
    ((jump) (settled-jump (cadr t) (cddr t) s))
    ((join) (let* ((body (go (list-ref t 4))) (after (go (cadddr t)))) (list 'join (cadr t) (caddr t) after body)))
    ((loop)
     (match t
       ((_ l params inits body poll home)
        (let ((rounds (rounds-for-test l params body (segment-rare? s)))
              (fast (and (target-is? 'counted-loops 'yes) (not count-tests?) (counted-loop l params body))))
          (list 'loop l params inits (go body) (settled-poll poll params s) home rounds fast)))))
    (else t)))

(define (settled-callee f known)
  (cond ((record? f) (if (memq f known) (list 'unchecked f) f))
        ((member f '((known %trap) (known %exit-to))) (cons 'blamed (cdr f)))
        (else f)))
;; To segment `to' from s. In a poll, too: to let others run, or to get space, a loop goes on in another segment.
(define (settled-jump to args s) (cons* 'jump to (frame-stores (segment-frame to) s) args))
(define (settled-poll poll params s) (and poll (cons (car poll) (settled-jump (cdr poll) params s))))
;; What must be stored to have this frame, if s has found its own at the same place.
(define (frame-stores frame s)
  (let loop ((l frame) (n (- (length frame) 1)))
    (if (null? l) '() (cons (and (not (in-place? (car l) n s)) (car l)) (loop (cdr l) (- n 1))))))

;; In a tiny loop, as in `assq', the test for interruptions is a sixth of the work. So its body is there several times, one after the
;; other, and only the last one goes back to the test. Not if it allocates: the test is for the space of one round.
(define rounds-in-large #t)              ; #f with --small
(define tiny-loop 12)                    ; operations
(define (rounds-for-test l params body rare?)
  (define n (target-answer 'rounds))
  (define (tiny? t)
    (and (not (more-than? tiny-loop t (+ tiny-loop 1)))
         (not (some-part? (lambda (t) (memq (car t) '(join loop call))) t))
         (some-part? (lambda (t) (and (eq? (car t) 'goto) (eq? (cadr t) l))) t)))       ; there may be no list to go through
  (if (and (> n 1) rounds-in-large (not low-level?) (not count-tests?) (not rare?) (tiny? body)
           (not (iteration-allocates? body (list (cons l params)))))
      n 1))

;; What must happen for (l a ...) to go to the label l, whose parameters are params: ((parameter value) ...), one after the other if nobody reads a parameter that
;; has been written; else as if all at once, and the first element is #t.
(define (moves-for params args reads)    ; reads: which variables does this value read?
  (let ((moves (filter (lambda (m) (not (or (eq? (car m) (cadr m)) (and low-level? (= (var-refs (car m)) 0))))) (map list params args))))
    (cons (let loop ((l moves) (written '()))
            (and (pair? l) (or (any (lambda (x) (memq x written)) (reads (cadr (car l)))) (loop (cdr l) (cons (car (car l)) written)))))
          moves)))
