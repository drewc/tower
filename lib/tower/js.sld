;;; (tower js): JavaScript that is known only when the program runs. Written with `js' bodies of define-host, see docs/HOST-JS.md.
;;;
;;; Values are converted by what they are. To JavaScript: a string, a character or a symbol to a string; an exact integer to a number,
;;; or a BigInt if a number cannot hold it; another real to a number; a boolean; a bytevector to a Uint8Array, a copy; a list or a
;;; vector to an array; a procedure to a function; a `js' object to itself. From JavaScript: a string; a number, as an exact integer if
;;; it is a whole number that a number holds exactly; a BigInt; a boolean; null and undefined to #f; anything else is a `js' object.
(define-library (tower js)
  (export js-global js-ref js-set! js-call js-function js-procedure js-await)
  (import (scheme base) (tower host))
  (cond-expand
    (,(compilation-target? js)
     (begin
       (define-host (%global (name string)) (maybe js) (js "globalThis[name]"))
       (define-host (%ref (o js) (k js)) (maybe js) calls-back (js "o[k]"))
       (define-host (%set! (o js) (k js) (v (maybe js))) void calls-back (js "o[k] = v;"))
       (define-host (%method (o js) (name string) (args js)) (maybe js) calls-back (js "o[name](...args)"))
       (define-host (%apply (f js) (args js)) (maybe js) calls-back (js "f(...args)"))
       (define-host (%compile (text string)) js (js "new Function('return (' + text + '\\n)')()"))
       (define-host (%function (f (function (js) (maybe js)))) js (js "(...a) => f(a)"))
       (define-host (%await (p js)) (promise (maybe js)) (js "return p;"))
       (define-host (%array) js (js "[]"))
       (define-host (%push! (a js) (v (maybe js))) void (js "a.push(v);"))
       (define-host (%length (a js)) int (js "a.length"))
       (define-host (%at (a js) (i int)) (maybe js) (js "a[i]"))
       (define-host (%string (s string)) js (js "s"))
       (define-host (%boolean (b bool)) js (js "b"))
       (define-host (%integer (n int64)) js (js "Number.isSafeInteger(Number(n)) ? Number(n) : n"))
       (define-host (%number (x double)) js (js "x"))
       (define-host (%bytes (b bytes)) js (js "b"))
       (define-host (%kind (v js)) int
         (js "typeof v === 'string' ? 0 : typeof v === 'boolean' ? 1 : Number.isSafeInteger(v) && !Object.is(v, -0) ? 2 : typeof v === 'number' ? 3 : typeof v === 'bigint' ? 4 : 5"))
       (define-host (%as-string (v js)) string (js "v"))
       (define-host (%as-boolean (v js)) bool (js "v"))
       (define-host (%as-integer (v js)) int64 (js "BigInt(v)"))
       (define-host (%as-number (v js)) double (js "v"))

       (define (list->js l)
         (let ((a (%array)))
           (for-each (lambda (x) (%push! a (->js x))) l)
           a))
       ;; #f is JavaScript's false; what has no value, as (if #f #f), is undefined
       (define (->js x)
         (cond ((string? x) (%string x))
               ((boolean? x) (%boolean x))
               ((exact-integer? x) (%integer x))
               ((real? x) (%number (inexact x)))
               ((char? x) (%string (string x)))
               ((symbol? x) (%string (symbol->string x)))
               ((bytevector? x) (%bytes x))
               ((procedure? x) (js-procedure x))
               ((or (pair? x) (null? x)) (list->js x))
               ((vector? x) (list->js (vector->list x)))
               ((eq? x (if #f #f)) #f)
               (else x)))                ; a `js' object; anything else is refused by the body that gets it
       (define (from v)
         (if (not v)
             #f
             (case (%kind v)
               ((0) (%as-string v))
               ((1) (%as-boolean v))
               ((2 4) (%as-integer v))
               ((3) (%as-number v))
               (else v))))
       (define (arguments a)
         (let loop ((i (- (%length a) 1)) (l '()))
           (if (< i 0) l (loop (- i 1) (cons (from (%at a i)) l)))))

       ;; A function of JavaScript that calls f with its arguments: to give the same one twice, as to removeEventListener
       (define (js-procedure f) (%function (lambda (a) (->js (apply f (arguments a))))))
       (define (js-global name) (from (%global name)))
       (define (js-ref object key) (from (%ref (->js object) (->js key))))
       (define (js-set! object key value) (%set! (->js object) (->js key) (->js value)))
       (define (js-call object name . args) (from (%method (->js object) name (list->js args))))
       ;; From the text of a function; the page must allow that (Content-Security-Policy)
       (define (js-function text)
         (let ((f (%compile text)))
           (lambda args (from (%apply f (list->js args))))))
       (define (js-await promise) (from (%await promise)))))
    (else
     (begin (syntax-error "(tower js) is only for programs compiled for WebAssembly")))))
