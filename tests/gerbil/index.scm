;; (The last line: other raw primitives that are the compiler's own.)
;; ##vector-index?, ##u8vector-index? and ##string-index?: true for the right kind with a fixnum from 0 to length - 1, false for
;; anything else, never an error. A raw ## access after a true answer. Run by known-texts.sh.
(define (answers yes v)
  (map (lambda (i) (if (yes v i) 1 0))
       (list 0 2 3 -1 1.0 1. 100000000000000000000 -100000000000000000000 #\a "0" #f)))
(define literal '#(a b c))
(for-each
 (lambda (yes things)
   (for-each (lambda (v) (write (answers yes v)) (newline)) things))
 (list (lambda (v i) (##vector-index? v i)) (lambda (v i) (##u8vector-index? v i)) (lambda (v i) (##string-index? v i)))
 (list (list literal (vector 1 2 3) (vector) "abc" (u8vector 1 2 3) 7 '(1 2 3) 'v)
       (list '#u8(1 2 3) (u8vector 1 2 3) (u8vector) (vector 1 2 3) "abc" 7 '(1 2 3))
       (list "abc" (make-string 3 #\x) (string #\λ #\b #\c) (string) (vector 1 2 3) (u8vector 1 2 3) 'abc)))
;; direct, on values the compiler cannot know
(define (at v i) (if (##vector-index? v i) (##vector-ref v i) 'no))
(define (byte v i) (if (##u8vector-index? v i) (##u8vector-ref v i) 'no))
(define (put! v i x) (if (##u8vector-index? v i) (begin (##u8vector-set! v i x) v) 'no))
(write (list (at literal 2) (at literal 3) (at literal -1) (at 7 0) (byte '#u8(7 8) 1) (byte '#u8(7 8) 2) (byte (vector 1) 0)
             (put! (u8vector 1 2) 1 255) (put! (u8vector 1 2) 2 0)))
(newline)
(write (list (##char? #\a) (##char? 1) (##bignum? 100000000000000000000) (##bignum? 1) (##bignum? 1.5) (##u8vector? '#u8(1)) (##u8vector? "a")
             (##u8vector-length '#u8(1 2)) (##vector-length (vector 1 2 3))))
(newline)
