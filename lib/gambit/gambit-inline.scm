;;; gambit-inline.scm -- part of gambit.sld: what stands for the known texts of JavaScript, gambit-known.scm. Each procedure does what its text does
;;; for the arguments that Gerbil gives it; with any other, or where there is no JavaScript, the text runs as before (js-inline-expression).

;; A number as JavaScript gets it: a fixnum beyond 32 bits is a BigInt there, so it is not one of these.
(define (js-int? x) (and (fixnum? x) (<= -2147483648 x 2147483647)))
(define (bytes-at? v k n) (and (bytevector? v) (fixnum? k) (<= 0 k) (<= k (- (bytevector-length v) n)) (= (in-javascript?) 1)))
;; What JavaScript returns: a NaN loses its sign and payload on the way
(define (js-flonum x) (if (= x x) x +nan.0))

(define (|%js:float-ref| text v k)
  (if (bytes-at? v k 4) (js-flonum (%bytes-float v k)) (js-inline-expression text v k)))
(define (|%js:double-ref| text v k)
  (if (bytes-at? v k 8) (js-flonum (%bytes-double v k)) (js-inline-expression text v k)))
;; A NaN is written as JavaScript's own, with these bytes
(define js-nan-float (bytevector 0 0 192 127))
(define js-nan-double (bytevector 0 0 0 0 0 0 248 127))
(define (|%js:float-set!| text v k x)
  (cond ((not (and (bytes-at? v k 4) (or (flonum? x) (js-int? x)))) (js-inline-statement text v k x))
        ((= x x) (%set-bytes-float! v k (inexact x)) (|##void|))
        (else (bytevector-copy! v k js-nan-float) (|##void|))))
(define (|%js:double-set!| text v k x)
  (cond ((not (and (bytes-at? v k 8) (or (flonum? x) (js-int? x)))) (js-inline-statement text v k x))
        ((= x x) (%set-bytes-double! v k (inexact x)) (|##void|))
        (else (bytevector-copy! v k js-nan-double) (|##void|))))

;; Math.imul keeps the low 32 bits of the product, and the mask the low 29 of these
(define (|%js:fnv| text h b)
  (if (and (js-int? h) (js-int? b) (= (in-javascript?) 1))
      (|##fxand| (|##fx*| (|##fxand| (|##fxxor| h b) #x1fffffff) 16777619) #x1fffffff)
      (js-inline-expression text h b)))

;; The symbol or keyword of this name if there is one, else #f, as in Gambit: nothing is made. (The text run as JavaScript finds every name.)
(define (|%js:symbol| text s) (if (and (string? s) (= (in-javascript?) 1)) (|##find-interned-symbol| s) (js-inline-expression text s)))
(define (|%js:keyword| text s) (if (and (string? s) (= (in-javascript?) 1)) (|##find-interned-keyword| s) (js-inline-expression text s)))

(define (|%js:memcmp| text a b)
  (if (and (bytevector? a) (bytevector? b) (= (in-javascript?) 1))
      (let ((n (bytevector-length a)))
        (if (not (= n (bytevector-length b))) 1
            (let loop ((i 0) (r 0))
              (if (= i n) r (loop (+ i 1) (bitwise-ior r (bitwise-xor (bytevector-u8-ref a i) (bytevector-u8-ref b i))))))))
      (js-inline-expression text a b)))

;; "x instanceof Foreign && ...": nothing but an object of JavaScript is one
(define (|%js:of-object| text x . more)
  (if (and (not (js-foreign? x)) (= (in-javascript?) 1)) #f (apply js-inline-expression text x more)))

;; Below 2^29 either way, the result is a fixnum; above, the bridge gives a flonum, and does so again
(define (|%js:int-ref| text v)
  (if (bytes-at? v 0 4)
      (let ((top (bytevector-u8-ref v 3)))
        (let ((n (+ (bytevector-u8-ref v 0) (* 256 (bytevector-u8-ref v 1)) (* 65536 (bytevector-u8-ref v 2)) (* 16777216 (if (< top 128) top (- top 256))))))
          (if (<= -536870912 n 536870911) n (inexact n))))
      (js-inline-expression text v)))

;; ---- Any other text written in the program: it is a body of prog.js (gambit-syntax.sld), which takes its arguments from the loader and gives it the
;; result. See `texts' in runtime/wasm/tower.js.
(cond-expand
  (,(compilation-target? js)
   (define-host (text-open) int (js "return globalThis.tower$text.open();"))
   (define-host (text-int (f int) (x int)) void (js "globalThis.tower$text.arg(f, x);"))
   (define-host (text-double (f int) (x double)) void (js "globalThis.tower$text.arg(f, new globalThis.tower$text.names.Flonum(x));"))
   (define-host (text-bool (f int) (x bool)) void (js "globalThis.tower$text.arg(f, x);"))
   (define-host (text-string (f int) (x string)) void (js "globalThis.tower$text.string(f, x);"))
   (define-host (text-object (f int) (x js)) void (js "globalThis.tower$text.object(f, x);"))
   (define-host (text-stored (f int) (x int)) void (js "globalThis.tower$text.argStored(f, x);"))
   (define-host (text-bytes (f int) (i int) (p uint32) (n uint32)) void (js "globalThis.tower$text.bytes(f, i, p, n);"))
   (define-host (text-kind (f int)) int (js "return globalThis.tower$text.kind(f);"))
   (define-host (text-int-result (f int)) int (js "return globalThis.tower$text.int(f);"))
   (define-host (text-double-result (f int)) double (js "return globalThis.tower$text.double(f);"))
   (define-host (text-string-result (f int)) string (js "return globalThis.tower$text.text(f);"))
   (define-host (text-result (f int)) int (js "return globalThis.tower$text.result(f);"))
   (define-host (javascript-text (number int) (f int)) void (js "tower$texts[number](f);"))
   (define-host (javascript-text* (number int) (f int)) void calls-back (js "tower$texts[number](f);"))

   (define (simple? x) (or (and (fixnum? x) (<= -2147483648 x 2147483647)) (flonum? x) (boolean? x) (string? x) (bytevector? x) (js-foreign? x)))
   (define (all-simple? l) (or (null? l) (and (simple? (car l)) (all-simple? (cdr l)))))
   ;; number: of the text's function in prog.js (js-function, docs/HOST-JS.md), which javascript-text runs, or javascript-text*, with the flag
   ;; calls-back, for when JavaScript may call us during it
   (define (js-run-text number . arguments)
     (let ((stored (if (all-simple? arguments) '() (map (lambda (x) (and (not (simple? x)) (js-store x))) arguments)))
           (f (text-open))
           (bytes? #f))
       (do ((l arguments (cdr l)) (s stored (if (null? s) s (cdr s)))) ((null? l))
         (let ((x (car l)))
           (cond ((and (pair? s) (car s)) (text-stored f (car (car s))))
                 ((fixnum? x) (text-int f x))
                 ((flonum? x) (text-double f x))
                 ((boolean? x) (text-bool f x))
                 ((string? x) (text-string f x))
                 ((js-foreign? x) (text-object f x))
                 (else (set! bytes? #t) (text-int f 0)))))   ; bytes, below: their place is taken
       (run-frame (if (and js-sync-used (not bytes?)) javascript-text* javascript-text) number f (if bytes? arguments '()) stored)))
   (define (keep-bytevectors l) (cond ((null? l) '()) ((bytevector? (car l)) (cons (car l) (keep-bytevectors (cdr l)))) (else (keep-bytevectors (cdr l)))))
   ;; Addresses of bytes last, and then nothing may be allocated, by any thread, until the text has run: the collector moves objects
   ;; The vectors that JavaScript may write to: those of the stored arguments, and then the bytevectors
   (define (vectors-of stored arguments)
     (let loop ((s stored))
       (cond ((null? s) (keep-bytevectors arguments))
             ((car s) (append (cdr (car s)) (loop (cdr s))))
             (else (loop (cdr s))))))
   (define (run-frame call number f arguments stored)
     (declare (not interrupts-enabled))
     (do ((l arguments (cdr l)) (i 0 (+ i 1))) ((null? l))
       (if (bytevector? (car l)) (text-bytes f i (%bytes-address (car l)) (bytevector-length (car l)))))
     (call number f)
     (let ((kind (let ((kind (text-kind f)))
                   (if (= kind 9) (begin (js-send (vector #t 3 f) (vectors-of stored arguments)) (text-kind f)) kind))))
       (cond ((= kind 1) (text-int-result f))
             ((= kind 2) (text-double-result f))
             ((= kind 3) #t)
             ((= kind 4) #f)
             ((= kind 5) (|##void|))
             ((= kind 6) (text-string-result f))
             ((= kind 7) (error (text-string-result f)))
             ((= kind 8)                                                ; a function of (js ...) gave a promise: we wait
              (js-send (vector #t 2 (text-result f)) (vectors-of stored arguments)))
             (else (js-send (vector #t 1 (text-result f)) (vectors-of stored arguments)))))))
  (else (define (js-run-text number . arguments) (error "there is no JavaScript here"))))

;; std/js: js-sync. Its bridge is made of Gambit's insides: we have our own, and recognize the two texts.
(define |%js:sync-marker| (list 'js-sync))
(define (|%js:sync-bridge| text . ignored) |%js:sync-marker|)
(define (|%js:apply-foreign| text f x)
  (if (eq? f |%js:sync-marker|) (js-make-sync x) (js-inline-expression text f x)))
