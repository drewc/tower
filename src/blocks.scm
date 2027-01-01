;; Blocks: how a procedure is cut into segments, for all back ends. See docs/LOWER-IR.md.

;; ---- Frames --------------------------------------------------------------------------
;;
;; A variable that is needed after several calls stays at one place of our stack from the first of them to the last. The place is counted from the
;; bottom of the frame, where the frame of the caller is: so it does not matter that the frames of a procedure are not all of one size.
;; What is there already is not stored again, and what a segment does not use is not loaded.
;;
;; Annotates the calls: in (call x F args T live . origin), live becomes the frame, a list of what is in it from the top to the bottom: the variables, and `hole'
;; where one was that is not needed any more. Something must be written there, else the collector would keep what it held alive.
;; And (label-info l) becomes such a frame, for jumps to l from other segments: only its parameters are passed in registers.
(define hole ''0)
(define (hole? x) (eq? x hole))

;; Two packs (live.scm) stand for the same word.
(define (place-key x) (if (pack? x) 'closure (var-id x)))
;; When is a variable needed for the last time? The number of the last call that saves it, in the order of the text.
(define (last-calls t)
  (define last-call (make-table))
  (define n 0)
  (some-part? (lambda (t)
                (when (eq? (car t) 'call)
                  (set! n (+ n 1))
                  (for-each (lambda (x) (table-set! last-call (place-key x) n)) (list-ref t 5)))
                #f)
              t)
  last-call)

(define (place-in-frames! t)
  (define last-call (last-calls t))
  (define at-label '())                  ; ((label . the frame of the first jump to it) ...)
  (define (later? x y) (> (table-ref last-call (place-key x) 0) (table-ref last-call (place-key y) 0)))
  (define (find x live) (if (pack? x) (or (pack-of live) hole) (if (memq x live) x hole)))
  ;; The frame for a call that needs the variables `live', if there is `frame' from the last one.
  (define (next-frame frame live)
    (define kept (let drop ((l (map (lambda (x) (find x live)) frame))) (if (and (pair? l) (hole? (car l))) (drop (cdr l)) l)))
    (define new (sort (filter (lambda (x) (not (memq x kept))) live) later?))      ; needed longest first
    (define (fill l)                     ; from the bottom
      (if (null? l) '()
          (let ((below (fill (cdr l))))
            (if (and (hole? (car l)) (pair? new)) (let ((x (car new))) (set! new (cdr new)) (cons x below))
                (cons (car l) below)))))
    (let ((filled (fill kept)))
      (let ((holes (length (filter hole? filled))))
        (if (and (> holes 0) (> holes (quotient (length filled) 2))) (next-frame '() live)
            (append (reverse new) filled)))))
  (define (at-label! l frame)
    (set-label-info! l (next-frame frame (label-info l)))
    (label-info l))
  (define (walk t frame)
    (case (car t)
      ((let) (walk (cadddr t) frame))
      ((do) (walk (caddr t) frame))
      ((if) (walk (caddr t) frame) (walk (cadddr t) frame))
      ((call) (let ((frame (next-frame frame (list-ref t 5))))
                (set-car! (list-tail t 5) frame)
                (walk (list-ref t 4) frame)))
      ((join) (walk (list-ref t 4) frame)
              (walk (cadddr t) (at-label! (cadr t) (let ((e (assq (cadr t) at-label))) (if e (cdr e) frame)))))
      ((loop) (walk (list-ref t 4) (at-label! (cadr t) frame)))
      ((goto) (if (and (pair? frame) (not (assq (cadr t) at-label))) (set! at-label (cons (cons (cadr t) frame) at-label))))))
  (walk t '()))
