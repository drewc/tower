;;; js-decimals.scm -- numbers to text for the JavaScript back end (--js), in place of lib/decimals.scm.
;;;
;;; There are no untagged words in memory for JavaScript, so the Schubfach printer does not apply: flonums are printed by
;;; %flonum->string (Burger-Dybvig, lib/numbers.scm) and written into strings byte by byte.

(define (%number-into! s start x)
  (let ((t (if (fixnum? x) (%fixnum->string x 10) (%flonum->string x))))
    (let loop ((i 0))
      (if (< i (string-length t))
          (begin (byte-set! s (+ start i) (byte-ref t i)) (loop (+ i 1)))))
    (+ start (string-length t))))

(define (%number->bytes x) (if (fixnum? x) (%fixnum->string x 10) (%flonum->string x)))
