;;; interrupt.scm -- make a thread do something else, whatever it is doing.
;;;
;;; Of use for control-C in the REPL, to report a deadlock where the main thread is
;;; waiting, or to end a thread. The system provides (see runtime/c/):
;;;
;;;     (%poke t)            if t is running, it shall look at its pending field, soon
;;;     (%cancel-sleep t)    take t out of those that sleep; #f if it was not there
;;;     (%cancel-wait-for-fd fd t)     the same for those that wait for a file
;;;
;;; and calls what it finds in the pending field, at the next space test. So we
;;; only have to put it there, and to wake the thread if it is waiting.
;;;
;;; This file has a name of its own so that backtraces can leave out its frames.

;; A thread that is busy with an output port shall finish that first. Its pending field
;; is then a list: %busy, or what to call afterwards, the last first, and %busy.
(define %busy '(busy))
(define (%not-busy! t)
  (let ((l (thread-pending t)))
    (if (%record-word-cas! t %thread:pending l #f)
        (let loop ((l l)) (if (not (eq? l %busy)) (begin (loop (cdr l)) ((car l)))))
        (%not-busy! t))))
;; Is t busy? Then it will call f.
(define (%when-not-busy! t f)
  (let ((l (thread-pending t)))
    (and (pair? l) (or (%record-word-cas! t %thread:pending l (cons f l)) (%when-not-busy! t f)))))

;; Make thread t call (f) soon, on top of whatever it is doing, even if it is
;; waiting. If f returns, t goes on, or waits, as before; if f leaves by an error or a
;; continuation, that is what t does. Returns #f if t has ended, or not begun.
;; While t cleans up, an error that leaves f has to wait: see below.
(define (thread-interrupt! t f) (%interrupt! t (lambda () (if (%late) (try f %raise-or-keep) (f)))))

;; There may be a value in the slot of t, which it has been given but has not taken yet.
(define (%interrupt! t f)
  (define (interruption) (let ((slot (thread-slot t))) (f) (set-thread-slot! t slot)))
  (define (ask)                         ; whole: or our end could leave t asleep, with a request
    (%hold!)
    (let ((done? (%record-word-cas! t %thread:pending #f interruption)))
      (if done? (begin (%poke t) (%wake-early! t)))
      (%let-go!)
      done?))
  (cond ((%when-not-busy! t f) #t)
        ((eq? t (%thread)) (f) #t)
        ((ask) #t)
        ((eq? (thread-waiting t) #t) #f)
        ((eq? (thread-pending t) 'new) #f)
        ((%thread) (%spin) (%interrupt! t f))     ; it has not started, or another one comes first
        (else #f)))

;; End thread t, as an error does that nobody handles, but no handler of the program is asked. The clean-up is done, as far as `leave' of
;; the thread knows it: for `with-cleanup' of the core that is a handler, so this is only for R7RS programs.
(define %terminated (vector 'terminated-thread))
(define (%end-now)                      ; go on with the outermost handler, that of %spawn. The main thread has none.
  (let last ((l (%handlers)))
    (cond ((null? l) (%exit 70))
          ((eq? (cdr l) l) (%set-dynamic! (cons (cons 'handlers l) (%dynamic))) ((car l) %terminated))
          (else (last (cdr l))))))
(define (thread-terminate! t)           ; #f if it had ended
  (or (and (%record-word-cas! t %thread:pending 'new 'closed) (begin (%hold!) (%has-ended! t #f %terminated) (%let-go!) #t))
      (thread-raise! t %terminated)))

;; Raise c in thread t.
(define (thread-raise! t c) (%interrupt! t (lambda () (%raise-or-keep c))))

;;; ---------------------------------------------------------------- Clean-up

;; What must be done before an error may go on, such as unlocking a mutex, must not be cut short,
;; or left out, by the next error that another thread sends. While a thread cleans up, there is a
;; binding (thread . late) in its dynamic state, late being () or a list of the last error that came.
;; An error must wait there. All else that `thread-interrupt!' calls does its work at once: control-C,
;; or the debugger. And the report of a deadlock does not wait, since then the clean-up would never end.
;;
;; The dynamic state changes in one step. So there is no moment between the body and its clean-up,
;; or between the clean-up and what follows, in which an error would find neither.

;; Call (f) in the dynamic state `during', cleaning up; then go on in the state `next'.
(define (%clean-up during f next)
  (let ((late (cons (%thread) '())))
    (%set-dynamic! (cons late during))
    (f)
    (%set-dynamic! next)
    (if (pair? (cdr late)) (%raise-late! late))))
;; Raise the error that we have kept; or if this clean-up was a part of another, that one keeps it.
(define (%raise-late! late)
  (let ((c (cadr late)) (outer (%late)))
    (set-cdr! late '())                 ; dynamic-wind of R7RS uses the binding twice
    (if outer (if (not (equal? (cdr outer) (list %terminated))) (set-cdr! outer (list c))) (if (eq? c %terminated) (%end-now) (raise c)))))

;; Our binding, or #f if we are not cleaning up. A thread inherits the dynamic state of its parent, but
;; does not clean up for it. That of the main thread may be from before there were threads.
(define (%late) (%late-in (%dynamic) (%thread)))
(define (%late-in state t) (or (assq t state) (and (eq? t %main-thread) (assq #f state))))
;; Is t cleaning up? Only known if it is waiting or ready to run: then the state is in its stack, a continuation,
;; where a record has its type.
(define (%cleaning-up? t)
  (let ((k (thread-resume t)))
    (cond ((eq? t (%thread)) (%late))
          ((or (not k) (procedure? k)) #f)
          (else (%late-in (%record-ref (if (vector? k) (vector-ref k 0) k) 0) t)))))
;; To keep an error must be quick: if others send them faster than that, one comes on top of the other.
(define (%raise-or-keep c) (%raise-late! (list #f c)))

;;; ---------------------------------------------------------------- Waking a thread early

;; If t is waiting, take it out of the state of what it waits for, and wake it: `%wait'
;; returns 'again. It may have been woken by somebody else just now, or not be there yet;
;; then we do nothing: it will find what is pending by itself. The caller holds interruptions
;; of its own back.
(define (%wake-early! t)
  (define (leave! x)
    (cond ((or (mutex? x) (%other-mutex? x)) (%leave-mutex! x t))
          ((channel? x) (%leave-channel! x t))
          ((choice? x) (and (%claim! x) (begin (%stop-timer! x) (%decide! x #f #f #t) #t)))
          ((thread? x) (%leave-thread! x t))
          ((or (waiting-room? x) (%other-room? x)) (%leave-room! x t))
          ((fixnum? x) (%cancel-wait-for-fd x t))
          ((eq? x 'time) (%cancel-sleep t))
          ((timed? x) (and (leave! (timed-what x)) (begin (%cancel-sleep (timed-timer x)) #t)))
          (else #f)))
  (if (leave! (thread-waits-for t))
      (begin (set-thread-waits-for! t 'again) (%ready! t))))

;; Each takes t out of a state, unless it is not there: then returns #f.
(define (%queue-member? t q) (or (memq t (car q)) (memq t (cdr q))))
(define (%queue-without t q)
  (define (others l) (filter (lambda (x) (not (eq? x t))) l))
  (cons (others (car q)) (others (cdr q))))
(define (%leave-mutex! m t)
  (let ((state (%state m)))
    (cond ((not (and (pair? state) (%queue-member? t (cdr state)))) #f)
          ((let ((q (%queue-without t (cdr state))))
             (%record-word-cas! m 1 state (if (%queue-empty? q) (car state) (cons (car state) q))))
           (if (and %ranking (thread? (car state))) ((%ranking-ref 2) (car state)))
           #t)
          (else (%leave-mutex! m t)))))
(define (%leave-room! room t)
  (let ((q (%state room)))
    (cond ((not (%queue-member? t q)) #f)
          ((%record-word-cas! room 1 q (%queue-without t q)))
          (else (%leave-room! room t)))))
(define (%leave-thread! other t)
  (let ((waiting (thread-waiting other)))
    (cond ((not (and (pair? waiting) (memq t waiting))) #f)
          ((%record-word-cas! other %thread:waiting waiting (filter (lambda (x) (not (eq? x t))) waiting)))
          (else (%leave-thread! other t)))))
(define (%leave-channel! c t)
  (let* ((s (channel-state c)) (senders (vector-ref s 2)) (receivers (vector-ref s 3)))
    (cond ((not (or (%queue-member? t senders) (%queue-member? t receivers))) #f)
          ((%channel-cas! c s (vector-ref s 0) (vector-ref s 1) (%queue-without t senders) (%queue-without t receivers)
                          (vector-ref s 4)))
          (else (%leave-channel! c t)))))

;; Called by a processor when all threads wait for each other: that is an error of the
;; main thread, where it is waiting. If its handler returns, it goes on waiting.
;; Returns #f if we cannot interrupt it: then the program ends. If it were busy, it would never
;; look at our request, and we would come back here for ever; but see `%claim'.
(define (%report-deadlock)
  (and %main-thread
       (not (pair? (thread-pending %main-thread)))
       (%interrupt! %main-thread
         (lambda ()
           (if (pair? (registry-threads %registry))         ; asked first, as a program without threads need not contain what follows
               (for-each (lambda (t) (if (not (eq? t %main-thread)) (%show-thread t stderr))) (named-threads)))
           (%signal-trap 'deadlock #t #f)))))
