;;; Expressions about whole vectors of flonums, those of (srfi 160 f64). In them, the name of a vector stands for its element:
;;;
;;;     (each (x y) (+ (* a x) y))          a new vector: a x + y for each element x of the vector x, and y of y in the same place
;;;     (each! r (x y) (+ (* a x) y))       the same into the vector r, which may be x or y; its value is r
;;;     (sum (x y) (* x y))                 the sum over all places: here the dot product
;;;
;;; With examples and rules: docs/VECTORS.md.
;;;
;;; In place of the name of a vector there can be (name expression). All must have the same length.
;;;
;;; However long the expression is, this is one loop, and there are no vectors in between; what is not about elements, as a here, is the same for all.
;;; The sum may be computed in any order, see (declare (any-order)) in docs/HINTS.md: its last digits are not those of a loop.
(define-library (tower vectors)
  (export each each! sum)
  (import (scheme base) (tower declare) (srfi 160 f64))
  (begin

    (define-syntax each!
      (syntax-rules () ((_ r (v ...) e) (gather into (r e) () v ...))))
    (define-syntax each
      (syntax-rules () ((_ (v ...) e) (gather anew (e) () v ...))))
    (define-syntax sum
      (syntax-rules () ((_ (v ...) e) (gather total (e) () v ...))))

    ;; (then arguments (element vector) ...), where each vector is a variable
    (define-syntax gather
      (syntax-rules ()
        ((_ then arguments (b ...)) (then arguments b ...))
        ((_ then arguments (b ...) (x e) v ...) (let ((t e)) (gather then arguments (b ... (x t)) v ...)))
        ((_ then arguments (b ...) x v ...) (gather then arguments (b ... (x x)) v ...))))

    (define-syntax into
      (syntax-rules ()
        ((_ (r e) (x v) ...)
         (let* ((to r) (n (f64vector-length to)))
           (same-length! n v) ...
           (do ((i 0 (+ i 1))) ((= i n) to)
             (f64vector-set! to i (let ((x (f64vector-ref v i)) ...) e)))))))
    (define-syntax anew
      (syntax-rules () ((_ (e) (x v) (y w) ...) (into ((make-f64vector (f64vector-length v)) e) (x v) (y w) ...))))
    (define-syntax total
      (syntax-rules ()
        ((_ (e) (x v) (y w) ...)
         (let ((n (f64vector-length v)))
           (same-length! n w) ...
           (do ((i 0 (+ i 1))
                (s 0.0 (let ((element (let ((x (f64vector-ref v i)) (y (f64vector-ref w i)) ...) e)))
                         (declare (any-order))
                         (+ s element))))
               ((= i n) s))))))

    (define (same-length! n v)
      (if (not (= n (f64vector-length v))) (error "vectors of different lengths" n (f64vector-length v))))))
