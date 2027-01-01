;;; control.scm -- multiple values, dynamic-wind, exceptions, parameters, promises.

;;; ---------------------------------------------------------------- Multiple values

;; As in lib/base.scm.
(define (r7:values . l) (%list->values l))
(define (r7:call-with-values producer consumer) (call-with-values producer consumer))

;;; ---------------------------------------------------------------- Continuations

;; The calls to dynamic-wind that we are inside of, innermost first, each as a
;; vector #(before after dynamic-state). The list is a dynamic binding, like
;; handlers and parameters, but its key is #t: only_bindings in runtime/c/control.c looks for it. The state is that of the call to dynamic-wind: in
;; it, `before' and `after' are to be run.
(define (%winds) (let ((b (%dynamic-binding #t))) (if b (cdr b) '())))
(define (%winds-in state) (let ((b (assq #t state))) (if b (cdr b) '())))

;; Both run whole, and `after' runs if `before' has: errors that other threads send have to wait
;; (see lib/interrupt.scm). This may become a part of a procedure of the program, whose backtraces do not
;; show variables like %late.
(define (r7:dynamic-wind before thunk after)
  (let* ((%outside (%dynamic)) (%late (cons (%thread) '())) (%cleaning-up (cons %late %outside)))
    (%set-dynamic! %cleaning-up)        ; as %clean-up, but with one binding for both
    (before)
    (%set-dynamic! (%inside (cons (vector (%downward before) (%downward after) %outside) (%winds))))
    (if (pair? (cdr %late)) (%raise-late! %late))
    (let ((result (thunk)))
      (%set-dynamic! %cleaning-up)
      (after)
      (%set-dynamic! %outside)
      (if (pair? (cdr %late)) (%raise-late! %late))
      result)))
(define (%inside winds) (cons (cons #t winds) (vector-ref (car winds) 2)))

;; The winds are part of the dynamic state. If that is still the same, and there is one value, as is usual, the
;; runtime goes to k by itself. Otherwise it calls this, state being that in which k was made. If the compiler has
;; made a jump of k (analyze-exit in src/lower.scm), k is #f, and the jump comes after this.
(define (%go-to k values state)
  (let ((value (%list->values values)))
    (if k (%leave k state (lambda () value))
        (begin (%leave-winds! (%winds) (%winds-in state)) (%set-dynamic! state) value))))

;; Call (f) at k, a continuation or an exit, in its dynamic state, after what must run on the way. `after' runs on the
;; stack that we leave, and `before' on that which we enter. So each is on a stack that is inside of the call of its
;; dynamic-wind, and an exit of a handler that is in force there will find its mark.
(define (%leave k state f)
  (let ((shared (%leave-winds! (%winds) (%winds-in state))))
    (if (eq? shared (%winds-in state)) (%call-at k f)
        (%call-at k (lambda () (%enter-winds! (%winds-in state) shared) (%set-dynamic! state) (f))))))
(define (r7:call/cc f) (%call/cc-or f %go-to))
(define (r7:call-with-current-continuation f) (r7:call/cc f))

;; Leave the winds of `from' that are not in `to', innermost first, then enter
;; those of `to' that are not in `from', outermost first. Both lists share a tail.
(define (%rewind! from to) (%enter-winds! to (%leave-winds! from to)))
(define (%leave-winds! from to)          ; the value is what they share
  (define (tail? l of) (or (eq? l of) (and (pair? of) (tail? l (cdr of)))))
  (define (drop l n) (if (> n 0) (drop (cdr l) (- n 1)) l))
  (define (common a b) (if (eq? a b) a (common (cdr a) (cdr b))))
  (define (leave l shared)
    (when (not (eq? l shared))
      (let ((outside (vector-ref (car l) 2))) (%clean-up outside (vector-ref (car l) 1) outside))
      (leave (cdr l) shared)))
  (let ((shared (if (tail? to from) to          ; the usual case: only out, or not at all
                    (let ((excess (- (length from) (length to)))) (common (drop from excess) (drop to (- excess)))))))
    (leave from shared)
    shared))
(define (%enter-winds! l shared)
  (when (not (eq? l shared))
    (%enter-winds! (cdr l) shared)
    (%clean-up (vector-ref (car l) 2) (vector-ref (car l) 0) (%inside l))))

;;; ---------------------------------------------------------------- Exceptions

;; The handlers are those of the core (lib/errors.scm). The core's `raise' is
;; raise-continuable: it returns what the handler returns.
(define (r7:with-exception-handler handler thunk)
  (%procedure handler 'with-exception-handler)
  (with-handler handler thunk))
(define (r7:raise-continuable x) (raise x))

(define (r7:raise x)
  (let ((result (raise x)))
    (if (and %returned (eq? x %returned)) result
        ;; The handler returned: that is an error, for the handlers outside of it.
        (%with-binding 'handlers (cdr (%handlers))
          (lambda () (r7:raise (make-condition 'returned "handler returned from raise:" (list x))))))))
(define %returned #f)                    ; what the debugger lets us return from: ,return in src/repl.scm

(define (r7:error message . irritants) (r7:raise (make-condition 'error message irritants)))
(define (%only-for-syntax . arguments)   ; see `at-run-time' in src/r7rs-compile.scm
  (error "syntax objects exist only while a program is expanded: in transformers, and in define-for-syntax"))

(define (r7:error-object? x) (condition? x))
(define (r7:error-object-message c)
  (let ((message (if (condition? c) (condition-message c) (%wrong 'error-object-message "not an error object" c))))
    (if (string? message) (utf8->text message) message))) ; core strings are from the core's errors
(define (r7:error-object-irritants c)
  (if (condition? c) (condition-irritants c) (%wrong 'error-object-irritants "not an error object" c)))
(define (r7:read-error? x) (and (condition? x) (eq? (condition-kind x) 'read)))
(define (r7:file-error? x) (and (condition? x) (eq? (condition-kind x) 'file)))

;; (guard (e clause ...) body ...) is (%exit-to (lambda (k) (%guarded k (lambda () body ...) (lambda (e) (cond clause ...)))) #f), where the cond
;; returns a thunk for the expressions of the first clause that fits, or #f. These thunks run in the place and the dynamic
;; state of the guard; and so do the tests, by R7RS, and to raise again we go back to that of the raise. But if there is no
;; dynamic-wind in between, nobody can tell on which stack the tests run. So they do on that of the raise, where
;; we are: there is nothing to come back to, and we leave only for a clause that fits.
;; What the macro writes is all that each guard needs of its own. `%guarded' must not become a part of the procedures with
;; guards: that would be 7 KB of C for each, for a few instructions less. The optimizer does not see lambdas behind %downward, so it
;; has no reason for it.
(define (%guarded k body handle)
  (let ((outside (%dynamic)))
    (with-handler
     (lambda (x)
       (let ((here (%dynamic)))
         (cond ((or (not (eq? (%winds-in here) (%winds-in outside))) (%no-room? x))
                ((r7:call/cc
                  (lambda (return)
                    (%leave k outside
                            (%downward (lambda () ((or (handle x) (lambda () (return (lambda () (raise x)))))))))))))
               (else
                (%set-dynamic! outside)
                (let ((then (handle x)))
                  (if then (%call-at k then)
                      (begin (%set-dynamic! here) (raise x))))))))
     body)))
;; Has memory run out? Then the tests get the room of all that we leave.
(define (%no-room? x) (and (condition? x) (eq? (condition-kind x) 'memory)))

(define %hidden-prefixes '("main:" "r7:" "exact:")) ; for the names of variables: see src/r7rs-compile.scm

;; What happens to an exception that nobody handles. A program for Gambit may say what, with its primordial exception handler: it is asked
;; first, once (%set-uncaught-first!, lib/errors.scm); if it returns, we report the exception ourselves.
(define (r7:uncaught x)
  (let ((first %uncaught-first))
    (if first (begin (set! %uncaught-first #f) (first x))))
  (set! %uncaught (lambda (x) (%exit 70)))    ; if reporting fails too
  (let ((frames (%whole-stack x (%without-control (call/cc error-frames)))))
    (%end-with-error (lambda () (r7:report x) (show-frames frames stderr)))))

(define (%without-control frames) (filter (lambda (f) (not (%frame-from? f '("lib/r7rs/control.scm")))) frames))
(define (r7:report x) (write-string (string-append "error: " (%exception->string x) "\n") stderr))

(define (%exception->string x)          ; of the core
  (let ((port (open-output-string)))
    (cond ((condition? x)
           (%write-datum (r7:error-object-message x) port #f)
           (for-each (lambda (i) (write-char #\space port) (%write-datum i port #t)) (%irritants-to-show x)))
          (else (write-string "uncaught exception: " port) (%write-datum x port #t)))
    (get-output-string port)))

;;; ---------------------------------------------------------------- Parameters

(define (r7:make-parameter value . converter) (apply make-parameter value converter))

(define (%parameterize-one parameter value thunk) (%with-binding parameter (parameter %convert value) thunk))
;; bindings: ((parameter . value) ...)
(define (%parameterize bindings thunk)
  (let ((saved (%dynamic))
        (new (map (lambda (b) (cons (car b) ((car b) %convert (cdr b)))) bindings)))
    (%set-dynamic! (append new saved))
    (let ((result (thunk)))
      (%set-dynamic! saved)
      result)))

;;; ---------------------------------------------------------------- Promises

;; A promise has a box, which promises that depend on each other come to share, as
;; in the report. In the box is a pair (done? . value or thunk), never changed but
;; replaced, in one step: so several threads can force the same promise. If they
;; do so at the same time, each may compute the value; the first one counts.
(define-record promise box)
(define-record promise-box state)

(define (%new-promise done? x) (make-promise (make-promise-box (cons done? x))))
(define (%delay-force thunk) (%new-promise #f thunk))
(define (%eager value) (%new-promise #t value))
(define (r7:make-promise x) (if (promise? x) x (%eager x)))
(define (r7:promise? x) (promise? x))

(define (r7:force p)
  (if (not (promise? p))
      p
      (let loop ()
        (let ((state (promise-box-state (promise-box p))))
          (if (car state)
              (cdr state)
              (let ((next ((cdr state))) (box (promise-box p)))
                ;; Unless the thunk has forced p itself, or another thread has:
                (if (%record-word-cas! box 1 state (promise-box-state (promise-box next)))
                    (set-promise-box! next box))
                (loop)))))))
