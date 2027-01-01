;;; js.scm -- what programs for WebAssembly do with the answers of js bodies. docs/HOST-JS.md; the compiler's part is
;;; src/host-js.scm. Only the procedures that a program uses become a part of it.

;; A string of the core, which is bytes: in R7RS programs that name means another thing.
(define (%js-string? x) (string? x))

;; A promise is waited for as a file is, by its number, far above those of files: the loader answers poll_oneoff. So other threads run, and in a page the
;; page.
(define (%js-await number)
  (if (not (%js-settled? number))
      (begin (wait-for-input (+ #x1000000 number)) (%js-await number))))

;; Strings and bytes: JavaScript has kept them under a number, 0 for null. Threads may switch while we make room.
(define (%js-answer number)
  (if (eq? number 0)
      #f
      (let ((s (make-string (%js-length number) 0)))
        (%js-take! number s)
        s)))

;; Objects of JavaScript are host values: their address is the number of their slot there, 0 once released. This is the type that is anything; see
;; define-host-type for others.
(define %type:js (%record #t 'js '(address) (lambda (it) (%js-release it))))
(define (%js-any? x) (if (host-value? x) (not (host-released? x)) #f))
(define (%js-object? x type) (if (%record? x type) (not (eq? (%record-word x 1) 0)) #f))

;; What was thrown, where an error of a js body is: an object, or #f. Such a condition has one field more, which nothing else looks at and nothing prints.
(define (js-error-object c)
  (if (and (condition? c) (%js-carries? c)) (%record-word c 4) #f))

;; where: #(procedure). slot: of what has just been thrown. It was taken at once: another thread's call may throw too. If it is what we have thrown
;; in a callback, that error itself goes on. The body's procedure raises what we return, so that backtraces name it.
(define (%js-failure where slot)
  (let ((own (%js-own slot)))
    (if (eq? own 0)
        (let* ((object (%js-adopt slot (%record %type:js 0)))          ; #f for slot 0: a result of the wrong type, nothing was thrown
               (message (%js-answer (%js-message slot)))
               (name (vector-ref where 0))
               (text (string-append (symbol-name name) ": " message)))
          (if object (%record %type:condition name text '() object) (make-condition name text '())))
        (cdr (assv own %js-thrown)))))

;; ---------------------------------------------------------------- Procedures that JavaScript holds

;; The loader calls them by number. During a call that is by the export _back, which runs %js-back; later, their events are taken by a thread of ours,
;; which waits for them as for a file.
(define %js-pumping #f)
(define (%js-function procedure invoker signature)
  (if (not %js-pumping) (%js-start))
  (%js-forget-dropped)
  (%js-procedure procedure invoker signature))
(define (%js-forget-dropped) (if (not (eq? (%js-dropped) 0)) (%js-forget-dropped)))
;; The parameters and ports of a sync function that is called while no thread runs; its own handlers are those of %js-back
(define %js-dynamic '())
(define (%js-start)
  (set! %js-pumping #t)
  (set! %js-dynamic (filter (lambda (b) (not (eq? (car b) 'handlers))) (%dynamic)))
  (%js-set-dispatcher! %js-back)
  (if (not %js-release-hooked)
      (let ((signal %signal-trap))
        (set! %js-release-hooked #t)
        ;; What the runtime refuses in callbacks says all in its text
        (set! %signal-trap (lambda (op a b) (if (and (string? op) (or (string-prefix? "a " op) (string=? op "would block in a synchronous call"))) (raise (make-condition 'declaration op '())) (signal op a b))))))
  (set! %js-finished (new-channel 1))
  (spawn %js-pump))
(define %js-release-hooked #f)
;; What host-release! is in a program that may give JavaScript a procedure. The program assigns it (see js-preparing in src/host-js.scm): what the
;; library assigns itself, the compiler does not see, and calls of the program would go to the old one.
(define (%js-releasing release)
  (lambda (x) (if (procedure? x) (begin (%js-forget x) (if #f #f)) (release x))))

;; The end of a program that may have given JavaScript a procedure: it goes on while JavaScript holds one, until (exit).
(define %js-finished #f)
(define (%js-linger)
  (if %js-pumping
      (begin (%js-flush)
             (%js-lingers!)                  ; from here on, a JavaScript that has nothing left to do ends the program well
             (channel-receive! %js-finished)
             (%js-linger))))
(define (%js-flush)                      ; what events print is seen when we wait for the next
  (flush-output stdout)
  (flush-output stderr)
  (%flush-files flush-output))

;; What errors in callbacks were, so that the call that they come out of raises the same: ((number . condition) ...), the latest first
(define %js-thrown '())
(define %js-throws 0)
(define (%js-back id)
  (if (%thread) (%js-back-on-top id) (%js-back-idle id)))
;; A sync function, while the program has returned: see _sync in src/host-js.scm, which also forgets the thread afterwards
(define (%js-back-idle id)
  (%set-dynamic! %js-dynamic)
  (%set-thread! (make-thread #f #f '() #f #f 'js-sync #f #f #f))
  (%js-back-on-top id)
  ;; Without waiting: an error would leave the port claimed by this thread, which ends here
  (set! %js-callbacks 1)
  (try %js-flush (lambda (c) #f))
  (set! %js-callbacks 0))
(define (%js-back-on-top id)
  (let ((call (%js-frame))
        (outer %js-callbacks))
    (set! %js-callbacks (+ outer 1))
    (try (lambda () (((%js-invoker id) (%js-held id) call)))
         (lambda (c)
           (set! %js-callbacks outer)
           (set! %js-throws (+ %js-throws 1))
           (set! %js-thrown (cons (cons %js-throws c) (if (> (length %js-thrown) 15) (list-head %js-thrown 15) %js-thrown)))
           (%js-threw %js-throws (%js-text c))))
    (set! %js-callbacks outer)))
;; What JavaScript is told of an error. An error in making that text would be one outside of the callback. With --cold the printer may be in
;; the second file, which a call from JavaScript cannot wait for: then the text is a short one, made here, and the full one is written to the
;; console when the file has come. JavaScript's error keeps the condition, which a handler that gets it later can print in full.
(define (%js-text c)
  (try (lambda () (condition->string c))
       (lambda (e)
         (if (%js-not-there? e)
             (let ((short (%js-short-text c)))
               (%js-full-text-later c short)
               short)
             "an error that cannot be printed"))))
(define (%js-not-there? e)               ; the error of %cold-wait in lib/cold.scm
  (and (condition? e) (string? (condition-message e))
       (string=? (condition-message e) "the cold part of the program is not there yet, and a procedure that JavaScript calls during a call cannot wait for it; needed by:")))
;; The message, and of the irritants those that need no printer. Anything else is named by its type. Strings of an R7RS program are records
;; named text (lib/r7rs/strings.scm), which hold a string, or a vector of characters if they are not all in Latin-1.
(define (%js-text-chars x)
  (and (record? x) (record? (%record-ref x 0)) (eq? (%record-word (%record-ref x 0) 1) 'text)
       (let ((chars (%record-ref x 1)))
         (if (string? chars) chars
             (list->string (map (lambda (c) (if (< (char->integer c) 128) c #\?)) (vector->list chars)))))))
(define (%js-short-text c)
  (if (condition? c)
      (let loop ((l (if (eq? (condition-kind c) 'arity) '() (condition-irritants c)))
                 (text (or (%js-plain (condition-message c)) (%js-short-datum (condition-message c)))))
        (if (pair? l) (loop (cdr l) (string-append text " " (%js-short-datum (car l)))) text))
      (%js-short-datum c)))
(define (%js-plain x) (if (string? x) x (%js-text-chars x)))
(define (%js-short-datum x)
  (cond ((%js-plain x) (string-append "\"" (%js-plain x) "\""))
        ((symbol? x) (symbol-name x))
        ((fixnum? x) (%js-short-fixnum x))
        ((boolean? x) (if x "#t" "#f"))
        ((null? x) "()")
        ((pair? x) "#<list>")
        ((vector? x) "#<vector>")
        ((flonum? x) "#<flonum>")
        ((char? x) "#<char>")
        ((procedure? x) "#<procedure>")
        (else "#<object>")))
(define (%js-short-fixnum n)             ; negative digits, so that the least fixnum needs no other number
  (let loop ((m (if (< n 0) n (- n))) (digits '()))
    (let ((digits (cons (string-ref "0123456789" (- (remainder m 10))) digits)))
      (if (< m -9)
          (loop (quotient m 10) digits)
          (list->string (if (< n 0) (cons #\- digits) digits))))))
;; Once for each short text. The thread is no call from JavaScript: it can wait for the file.
(define %js-told '())
(define (%js-full-text-later c short)
  (if (not (member short %js-told))
      (begin
        (set! %js-told (cons short (if (> (length %js-told) 15) (list-head %js-told 15) %js-told)))
        (spawn (lambda ()
                 (try (lambda ()
                        (let ((full (condition->string c)))
                          (if (not (string=? full short))
                              (begin (write-string (string-append "an error in a call from JavaScript, in full: " full "\n") stderr)
                                     (flush-output stderr)))))
                      (lambda (e) #f)))))))

;; Events, and promises to be given: each in a new thread. -1: JavaScript holds nothing of ours anymore.
(define (%js-pump)
  (%js-flush)
  (wait-for-input #x2000000)
  (let next ()
    (let ((id (%js-event)))
      (cond ((< id 0) (set! %js-pumping #f) (channel-send! %js-finished #t))
            ((= id 0) (%js-pump))
            (else
             ;; Taken at once: host-release! by another thread would empty the table's entry
             (let* ((invoker (%js-invoker id)) (procedure (%js-held id)) (call (%js-frame)))
               (%js-run-event invoker procedure call))
             (next))))))
(define (%js-run-event invoker procedure call)
  (let* ((failed (lambda (c) (if (not (%js-rejected call (%js-text c))) (raise c)))))
    (try (lambda ()                       ; the arguments are converted here, the procedure runs in its thread
           (let ((run (invoker procedure call)))
             ;; It runs without a turn of the event loop until it waits: see $breath-due in src/wasm-runtime.scm
             (spawn (lambda () (%js-hold!) (try run failed)))))
         failed)))
