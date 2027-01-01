;;; threads.scm -- green threads, and ways for them to work together.
;;;
;;; Threads are cheap: a record and as much stack as they use. They run on all
;;; cores, are interrupted after some milliseconds, and cost little to switch.
;;; The system provides (see runtime/c/scheduler.c):
;;;
;;;     (%thread)            the current thread, #f if there is only one
;;;     (%suspend f)         save the current thread, call (f thread); if f
;;;                          returns, go on
;;;     (%schedule)          run another thread, forgetting the current stack
;;;     (%ready! t)          t may run again
;;;     (%record-word-cas! r i old new)
;;;                          if field i of r is `old', make it `new', in one step
;;;     (%hold!) (%let-go!)  between these, the current thread is not interrupted
;;;
;;; Everything here is made of these. The pattern is always the same: the state
;;; of a mutex, channel... is one field, holding immutable data. To change it,
;;; compute the new state from the old, then compare-and-swap; if somebody was
;;; faster, start over. A thread that has to wait makes itself part of the state,
;;; inside of `%suspend' (see `%wait'), so that whoever wakes it finds its stack
;;; saved. Whoever takes it out of the state, and nobody else, makes it ready.
;;;
;;; What a thread does to the state of others happens whole. An interruption may raise
;;; an error anywhere: if that ended us after we have taken a thread out of a queue, and before we
;;; make it ready, it would sleep forever. So `%hold!' goes before the swap, and `%let-go!' after
;;; `%ready!'. In between, nothing may wait, fail, or call procedures of the user.

(define-record thread
  resume        ; how to go on: known to the runtime, must be first
  slot          ; a value passed between a waiting thread and the one waking it
  waiting       ; list of the threads waiting for the end of this one; then #t
  ok?           ; did it end normally?
  result        ; its value; or the object raised
  name
  pending       ; what `thread-interrupt!' wants it to call; 'closed or 'reported if it is too early
                ; or too late; a pair if it has to wait. Known to the runtime
  waits-for     ; a mutex, channel, thread...: see `%wait'. Known to the runtime
  more)         ; #f, or a record `self'

(define %thread:waiting 3)              ; numbers of fields
(define %thread:pending 7)
(define %thread:more 9)

;; What only some threads have
(define-record self
  owned         ; mutexes of (srfi 18) that it may own; then #t, when it has ended
  specific      ; what the program puts there: thread-specific of (srfi 18)
  mail          ; #f, or a channel: see `thread-send'
  base rank boost quantum lent)         ; its priority: see priorities.scm. Known to the runtime
(define %self:owned 1)
(define %self:mail 3)
(define %self:lent 8)
(define (%self t)
  (or (thread-more t)
      (let ((new (make-self '() #f #f #f #f #f #f '()))) (if (%record-word-cas! t %thread:more #f new) new (thread-more t)))))

;; #f, or a vector: %highest-first, %lend!, %rerank! and %inherit! of priorities.scm. So programs without priorities do not contain these.
(define %ranking #f)
(define (%ranking-ref i) (vector-ref %ranking i))

(define %main-thread #f)
(define (current-thread)
  (or (%thread)
      (let ((t (make-thread #f #f '() #f #f 'main #f #f #f)))
        (set! %main-thread t)
        (%set-thread! t)
        t)))

;; Run (thunk) in a new thread. It inherits parameters and current ports, but
;; not error handlers: those belong to the stack of the parent. An error that nobody
;; handles ends the thread.
(define (spawn thunk . name) (%spawn thunk name (lambda () #f) %report-thread-error))
;; For an error that nobody handles, on top of the stack that failed: first (leave), again if that raises
;; an error itself, so it must have less to do each time; then, once, (report thread error).
(define (%spawn thunk name leave report)
  (let ((t (%new-thread thunk name leave report))) (%ready! t) t))
(define (%new-thread thunk name leave report)
  (let* ((parent (current-thread))      ; from now on there are threads
         (t (make-thread #f #f '() #f #f (if (pair? name) (car name) #f) 'closed #f #f))
         (handlers (letrec ((failed (lambda (c) (%fail-thread c leave report)))) (list failed)))     ; a name for %without-threads
         (dynamic (cons (cons 'handlers handlers) (%dynamic))))
    (set-cdr! handlers handlers)        ; see %fail-thread
    (if (and (pair? name) (car name)) (begin (%register! parent) (%register! t)))     ; with #f it would never be taken out again
    (letrec ((start (lambda ()          ; has a name for %without-threads
                      (%set-dynamic! dynamic)
                      (set-thread-pending! t #f) ; now it can handle interruptions
                      (let ((result (thunk))) (%end-thread (%thread) #t result)))))      ; perhaps not t: see %end-thread
      (set-thread-resume! t start))
    (if %ranking ((%ranking-ref 3) t parent))
    t))
;; For a thread that shall start later: until then, 'new is pending. Can it start now, for the first time?
(define (%begin-thread! t) (and (%record-word-cas! t %thread:pending 'new 'closed) (begin (%ready! t) #t)))

(define (%report-thread-error t c)
  (%report-error (%failure-title t) c (%without-threads (call/cc error-frames))))
(define (%failure-title t)
  (string-append "error in thread" (if (thread-name t) (string-append " " (%name->string (thread-name t))) "") ": "))

;; A thread for somebody who will join it: an error is reported, or handled, only there. We keep a
;; procedure that returns the frames of the stack that failed, for %whole-stack.
(define (%spawn-helper thunk) (%spawn thunk '() (lambda () #f) %keep-failure))
(define (%keep-failure t c)
  (let ((inner (%origin c)))
    (call/cc (lambda (k) (set-thread-resume! t (lambda () (append (inner) (%without-threads (error-frames k)))))))))
;; If c came out of such a thread, by `thread-join': that procedure.
(define (%origin c)
  (let ((t (%dynamic-ref 'failed-thread #f)))
    (if (and t (eq? c (thread-result t)) (procedure? (thread-resume t))) (thread-resume t) (lambda () '()))))
;; frames: of our stack, where c has been raised
(define (%whole-stack c frames)
  (let ((origin ((%origin c)))) (if (null? origin) frames (append origin (%without-threads frames)))))
;; A lambda of this file may be the one in `parallel-map', with the procedure of the program inlined.
(define (%without-threads frames)
  (filter (lambda (f) (or (eq? (or (frame-name f) 'lambda) 'lambda) (not (%frame-from? f '("lib/threads.scm" "lib/r7rs/threads.scm"))))) frames))

;; The three that follow are for our own thread, t, and do not return. That is the one that comes to its end here, and not always the one
;; that has begun there: a continuation captured in one thread may be called in another one, also if the first has ended. What
;; remains to be done is then done by the one that calls it, also to end.
;; An interruption that has arrived comes first; none can come later.
(define (%end-thread t ok? result)
  (let loop ()
    (let ((f (thread-pending t)))
      (if (not (%record-word-cas! t %thread:pending f (if (procedure? f) #f 'closed)))
          (loop)
          (if (procedure? f) (begin (f) (loop))))))
  (%finish-thread t ok? result))

;; The outermost handler of a thread. Outside of it there is itself again, so whatever goes
;; wrong here, or is raised by an interruption, comes back here, and not to the program. The
;; latest error counts. While (leave) waits, we can still be told of things: it cleans up, so errors
;; are kept until it is done.
(define (%fail-thread c leave report)
  (define t (%thread))
  (if (eq? (thread-pending t) 'reported) (%finish-thread t #f c))
  (leave)
  (let close ()
    (let ((f (thread-pending t)))
      (cond ((not (%record-word-cas! t %thread:pending f 'reported)) (close))
            (else (if (not (eq? c %terminated)) (report t c))
                  (if (procedure? f) (f))         ; it had arrived before
                  (%finish-thread t #f c))))))

;; Only once: nothing can fail here, and we hold interruptions back until we are gone, or a
;; signal handler that raises an error would bring us back here.
(define (%finish-thread t ok? result) (%hold!) (%has-ended! t ok? result) (%schedule))
(define (%has-ended! t ok? result)
  (if (thread-more t) (%abandon-all! t))
  (set-thread-ok?! t ok?)
  (set-thread-result! t result)
  (if (thread-name t) (%unregister! t))
  (let loop ()
    (let ((waiting (thread-waiting t)))
      (if (%record-word-cas! t %thread:waiting waiting #t)
          (for-each %ready! (reverse waiting))  ; who came first goes first
          (loop))))
  (%in-order!)
  (if (thread-more t) (%abandon-all! t)))        ; there may be a list now: see %own!

(define (%name->string x) (with-output-to-string (lambda () (display x))))

;; Wait until t has ended. Returns its value, or raises what ended it. (thread-join t seconds x): x, if that takes longer; without x, #f.
(define (thread-join t . limit)
  (cond ((not (%wait-for-end t (%until limit))) (if (pair? (cdr limit)) (cadr limit) #f))
        ((thread-ok? t) (thread-result t))
        (else (%with-binding 'failed-thread t (lambda () (raise (thread-result t)))))))
(define (%wait-for-end t until)         ; #f if it has not ended by then
  (define (enter me)                    ; #f if there is no need to
    (let ((waiting (thread-waiting t)))
      (cond ((eq? waiting #t) #f)
            ((%record-word-cas! t %thread:waiting waiting (cons me waiting)))
            (else (enter me)))))
  (cond ((eq? (thread-waiting t) #t) (%in-order!) #t)     ; then its result is there, too: see IN_ORDER in runtime/c/vm.h
        ((%late? until) #f)
        ((eq? (%wait-until t enter until) 'again) (%wait-for-end t until))
        (else #t)))

;; Wait for x. (enter me) makes the current thread part of the state of x and returns #t,
;; or returns something else at once: then there is no need to wait, and this is the
;; value. Otherwise, when woken, returns 'again if it was only to serve an interruption
;; (see interrupt.scm): then x does not know about us any longer, and we must start over.
(define (%wait x enter)
  (current-thread)
  (%suspend
    (lambda (me)
      (set-thread-waits-for! me x)
      (let ((value (enter me)))
        ;; From here on, somebody else may already be running `me'.
        (cond ((not (eq? value #t)) (set-thread-waits-for! me #f) value)
              (else (%in-order!)        ; those who interrupt us first say so in `pending', then look here
                    (if (procedure? (thread-pending me)) (%wake-early! me)) (%schedule)))))))

(define (thread-yield) (if (%thread) (%yield) #f))

;;; ---------------------------------------------------------------- Time limits

;; Whatever waits takes a number of seconds as another argument, after which it gives up. It tries first, so 0 means: only if it can
;; be done at once. #f is no limit.
;;
;; Such a wait has a timer: a thread that sleeps until then, and has only this to do: take the one that waits out of the state
;; of what it waits for, as an interruption does. So `%wait' returns 'again, and the one that waited looks at the clock. That is all
;; there is to it: a timer that comes too late, when its thread has been woken by somebody else and already waits for something else,
;; makes that wait start over, and does no harm. Whether time is up only the clock decides.
(define-record timed what timer)        ; what a thread waits for, with a limit

(define (%wait-until x enter until) (if until (%wait-no-longer x enter until) (%wait x enter)))  ; until: in nanoseconds, or #f. Small: to be inlined
(define (%wait-no-longer x enter until)
  (let* ((me (current-thread)) (timer (make-thread (lambda () (%hold!) (%wake-early! me) (%schedule)) #f '() #f #f #f #f #f #f)))
    (let ((woken (%wait (make-timed x timer)
                   (lambda (me)
                     (%sleep-until timer until)
                     (let ((value (enter me)))
                       ;; The timer may have come before we were there.
                       (if (and (eq? value #t) (%late? until)) (%wake-early! me))
                       value)))))
      (%cancel-sleep timer)
      woken)))
;; To read the clock can take longer than the rest of the operation: see %deadline in runtime/c/system.c. So first we try, and look at the clock only
;; if we have to wait. 0 is a time long ago, for limits that are over at once.
(define (%late? until) (%in-order!) (and until (or (eq? until 0) (%passed? until))))
(define (%until limit) (if (and (pair? limit) (car limit)) (%from-now (car limit)) #f))    ; limit: the rest of the arguments

;; In a loop that waits for a change made by another thread; and any of 0 ... n - 1.
;; When schedules are explored (explore.scm), these are other procedures.
(define (%spin) (thread-yield))
(define (%any n) (%any-of n))

(define (%from-now seconds)             ; at most 15 years
  (if (> seconds 0) (%deadline (inexact->exact (floor (* (min seconds 500000000) 1000000000)))) 0))

(define (sleep seconds) (if (> seconds 0) (%sleep (%from-now seconds)) (begin (thread-yield) (void))))
(define (%sleep until)
  (let loop () (if (eq? (%wait 'time (lambda (me) (%sleep-until me until) #t)) 'again) (loop))))

;;; ---------------------------------------------------------------- Files

;; Let others run until there is something to read from the file descriptor fd, or
;; room to write to it; or until so many seconds have passed: then the result is #f.
;; Rarely, it is #t in vain: be prepared to wait again. For host code; ports do this
;; by themselves. Best called after an operation that does not wait has failed: if something is there already, this takes longer than to try.
;; Before input and output, where there are threads, we wait for the file, so that the others run. Not while a procedure of ours runs for
;; JavaScript (lib/js.scm), which cannot wait: then we try, and it is an error only if the file is not ready.
(define %js-callbacks 0)
(define (%js-may-suspend?) (and (%thread) (eq? %js-callbacks 0)))
(define (wait-for-input fd . seconds) (%wait-for fd 0 (if (pair? seconds) (%from-now (car seconds)) #f)))
(define (wait-for-output fd . seconds) (%wait-for fd 1 (if (pair? seconds) (%from-now (car seconds)) #f)))
;; write?: #f or #t; or 0 or 1, if that was just tried in vain.
(define (%wait-for fd write? until)
  (let ((woken (%wait fd (lambda (me) (or (%wait-for-fd fd (if (eq? until 0) (or (eq? write? #t) (eq? write? 1)) write?) me until) 'ready)))))
    (if (eq? woken 'again)
        (%wait-for fd write? until)
        (or (eq? woken 'ready) (eq? woken fd)))))       ; else the time was over

;;; ---------------------------------------------------------------- Who is there?

;; The threads that have a name, and the main one. The others would cost time to
;; keep track of; and a thread that waits for something nobody else knows can
;; simply be collected as garbage.
(define-record registry threads)
(define %registry (make-registry '()))

(define (%register! t)
  (let ((l (registry-threads %registry)))
    (if (not (or (memq t l) (%record-word-cas! %registry 1 l (cons t l)))) (%register! t))))
(define (%unregister! t)
  (let ((l (registry-threads %registry)))
    (if (not (%record-word-cas! %registry 1 l (filter (lambda (x) (not (eq? x t))) l))) (%unregister! t))))

(define (named-threads) (reverse (registry-threads %registry)))

;; The frames of a thread that is waiting or ready to run, innermost first; '()
;; if it is running, or has ended.
(define (thread-frames t)
  (let ((k (thread-resume t)))
    (cond ((or (not k) (procedure? k)) '())
          ((vector? k) (%frames-of (vector-ref k 0) %enough-frames))     ; it waits inside a host callback
          (else (%frames-of k %enough-frames)))))

;; Show what all named threads are doing.
(define (show-threads . port)
  (let ((port (if (pair? port) (car port) (current-output))))
    (for-each (lambda (t) (%show-thread t port)) (named-threads))))
(define (%show-thread t port)
  (let ((frames (filter (lambda (f) (not (%frame-from? f '("lib/dynamic.scm" "lib/errors.scm")))) (thread-frames t))))
    (write-string (string-append "thread " (%name->string (thread-name t)) (if (%cleaning-up? t) " (cleaning up)" "")
                                 (cond ((eq? t (%thread)) ": this one")
                                       ((thread-waits-for t) (string-append " waits for " (%waits-for-what t) ":"))
                                       ((null? frames) ": running, or about to")
                                       (else ": ready to run"))
                                 "\n")
                  port)
    (show-frames frames port)))

(define (%waits-for-what t)
  (let* ((x (thread-waits-for t)) (x (if (timed? x) (timed-what x) x)))
    (define (named what x) (string-append what (if (thread-name x) (%name->string (thread-name x)) "without a name")))
    (cond ((thread? x) (named "the end of thread " x))
          ((or (mutex? x) (%other-mutex? x)) (let ((owner (%owner x))) (if (thread? owner) (named "a mutex held by thread " owner) "a mutex")))
          ((channel? x) "a channel")
          ((choice? x) "one of several channels")
          ((or (waiting-room? x) (%other-room? x)) "a notification")
          ((fixnum? x) (string-append "file descriptor " (number->string x)))
          (else "some time to pass"))))

;;; ---------------------------------------------------------------- Futures

;; (future e): e, computed by another thread; (touch f) waits for its value.
(define-macro (future . body) `((%library spawn) (lambda () ,@body)))
(define (touch f . limit) (apply thread-join f limit))

;; (parallel e ...): the list of the values, computed at the same time.
(define-macro (parallel . l)
  `(%parallel ((%library list) ,@(map (lambda (e) `(lambda () ,e)) l))))

(define (parallel-map f l) (%parallel (map (lambda (x) (lambda () (f x))) l)))
(define (%parallel thunks) (map thread-join (map %spawn-helper thunks)))

;;; ---------------------------------------------------------------- Queues

;; Immutable, first in first out: (front . back), back being in reverse order.
;; Adding and removing take constant time on average.
(define %no-queue '(() . ()))
(define (%queue-empty? q) (and (null? (car q)) (null? (cdr q))))
(define (%queue-add q x) (cons (car q) (cons x (cdr q))))
;; The same queue, if it is not empty, with a front that is not empty.
(define (%queue-ready q) (if (null? (car q)) (cons (reverse (cdr q)) '()) q))
(define (%queue-first q) (caar q))      ; of a ready queue
(define (%threads-ready q) (if %ranking (%by-rank q) (%queue-ready q)))
(define (%by-rank q) ((%ranking-ref 0) q))
(define (%queue-rest q) (cons (cdar q) (cdr q)))

;;; ---------------------------------------------------------------- Mutexes

(define-record mutex
  state)        ; #f: free; a thread: locked by it; (thread . queue): and these wait

(define (new-mutex) (make-mutex #f))
;; The procedures whose names start with % take any record whose field 1 is such a state, or for a waiting room such a queue: a library may
;; have locks of another shape. It says which they are, so that they can be interrupted while they wait: see `%wake-early!'.
(define (%state m) (%record-word m 1))      ; a word, never a raw double; and not a field of a type that the compiler knows: raw fields stay possible
(define (%other-mutex? x) #f)
(define (%other-room? x) #f)
(define (%adopt! mutex? room?) (set! %other-mutex? mutex?) (set! %other-room? room?))
;; Who holds it? What was locked before there were threads (#t) belongs to the main thread.
(define (mutex-owner m) (%holder (mutex-state m)))
(define (%owner m) (%holder (%state m)))
(define (%holder state)
  (let ((owner (if (pair? state) (car state) state)))
    (if (eq? owner #t) (or %main-thread #t) owner)))
(define (%mine? m) (eq? (mutex-owner m) (or (%thread) #t)))
;; For those who clean up after an error, and cannot know how far we had got.
(define (%keep! m) (if (not (%mine? m)) (%lock! m)))
(define (%release! m) (%hold!) (if (%mine? m) (mutex-unlock! m)) (%let-go!))

;; Let `me' wait for m; what `enter' of %wait does. #f if m is free by now.
(define (%enter-mutex! m me)
  (let ((state (%state m)))
    (cond ((or (not state) (eq? state 'abandoned)) #f)
          ((%record-word-cas! m 1 state (if (pair? state) (cons (car state) (%queue-add (cdr state) me)) (cons state (%queue-add %no-queue me))))
           (if %ranking ((%ranking-ref 1) m))
           #t)
          (else (%enter-mutex! m me)))))

;; #t once we have it, or #f if the time is over. Without a limit it is `%lock!', so that programs which only print do not contain time limits.
(define (mutex-lock! m . limit)
  (cond ((null? limit) (%lock! m))
        ((%record-word-cas! m 1 #f (or (%thread) #t)) #t)
        (else (%lock-until! m (%until limit)))))
(define (%lock! m) (or (%record-word-cas! m 1 #f (or (%thread) #t)) (%lock-later! m)))
(define (%lock-later! m)
  (or (not (eq? (%wait m (lambda (me) (%lock-or-enter! m me))) 'again))
      (%record-word-cas! m 1 #f (%thread))
      (%lock-later! m)))
(define (%lock-until! m until)
  (cond ((%record-word-cas! m 1 #f (or (%thread) #t)) #t)
        ((%late? until) #f)
        ((eq? (%wait-until m (lambda (me) (%lock-or-enter! m me)) until) 'again) (%lock-until! m until))
        (else #t)))
(define (%lock-or-enter! m me)          ; #f if we got it after all
  (cond ((%enter-mutex! m me) #t)
        ((%record-word-cas! m 1 #f me) #f)
        (else (%lock-or-enter! m me))))

;; If somebody waits, the mutex becomes theirs without being free in between.
(define (mutex-unlock! m)
  (let ((state (mutex-state m)))
    (if (not (and state (not (pair? state)) (%record-word-cas! m 1 state #f)))     ; as a rule, nobody waits
        (if (not (%unlock! m)) (error "mutex-unlock!: not locked")))))
(define (%unlock! m)                    ; #f if it is not locked
  (let ((state (%state m)))
    (cond ((not state) #f)
          ((pair? state) (or (%hand-over! m state #f) (%unlock! m)))
          ((%record-word-cas! m 1 state #f))
          (else (%unlock! m)))))
;; To the first of those who wait; or #f, if the state is another one by now. If abandoned?, tell them so.
(define (%hand-over! m state abandoned?)
  (let* ((q (%threads-ready (cdr state))) (next (%queue-first q)) (rest (%queue-rest q)))
    (%hold!)
    (let ((ours? (%record-word-cas! m 1 state (if (%queue-empty? rest) next (cons next rest)))))
      (if ours?
          (begin
            (if abandoned? (set-thread-slot! next 'abandoned))
            (if %ranking (begin (if (not (%queue-empty? rest)) ((%ranking-ref 1) m)) (if (thread? (car state)) ((%ranking-ref 2) (car state)))))
            (%ready! next)))
      (%let-go!)
      ours?)))

;; The mutexes of (srfi 18) are abandoned when the thread that owns them ends. So each thread has a list of those that it may own: there
;; can be others in it, as it is not told if somebody else unlocks them, and does not look at the list when it unlocks one itself.
;; It takes them out when it puts another one in. For t: may own m from now on? #f if it has ended.
(define (%own! t m)
  (let* ((self (%self t)) (l (self-owned self)))
    (cond ((or (%ending? l) (eq? (thread-waiting t) #t)) #f)
          ((and (pair? l) (eq? (car l) m)) #t)
          ((%record-word-cas! self %self:owned l
             (cons m (if (eq? t (%thread)) (filter (lambda (x) (and (not (eq? x m)) (eq? t (%owner x)))) l) l)))
           (%in-order!)
           (not (eq? (thread-waiting t) #t)))    ; it ends just now: either it looks at the list after this, or we see it
          (else (%own! t m)))))
;; t ends, or has ended. First its list is closed: (ending mutex ...). Whoever gives it a mutex sees that, or is seen in the list. When all are
;; abandoned, the list is #t. Others know that t is over a moment before it looks at the list for the last time: so whoever has waited
;; for its end calls this as well.
(define (%abandon-all! t)
  (let* ((self (thread-more t)) (l (if self (self-owned self) #t)))
    (cond ((eq? l #t))
          ((%ending? l)
           (for-each (lambda (m) (%abandon! t m)) (cdr l))
           (if (not (%record-word-cas! self %self:owned l #t)) #t))      ; else somebody else has done it
          ((%record-word-cas! self %self:owned l (cons 'ending l)) (%abandon-all! t))
          (else (%abandon-all! t)))))
(define (%ending? l) (or (eq? l #t) (and (pair? l) (eq? (car l) 'ending))))
(define (%abandon! t m)                 ; if t owns it
  (let ((state (%state m)))
    (if (eq? t (if (pair? state) (car state) state))
        (or (if (pair? state) (%hand-over! m state #t) (%record-word-cas! m 1 state 'abandoned))
            (%abandon! t m)))))

;; The value of the body, evaluated while holding m. An error releases it, wherever it
;; happens: an interruption may raise one before we have the mutex, or while the body
;; waits for a notification without it.
;; The body stays where it is in the program, so that a report of a deadlock names its lines.
(define-macro (with-mutex m . body)
  (let ((mutex (gensym "mutex")) (value (gensym "value")))
    `(let ((,mutex ,m))
       ((%library %on-error)
        (lambda ()
          ((%library %lock!) ,mutex)
          (let ((,value (let () ,@body))) ((%library mutex-unlock!) ,mutex) ,value))
        (lambda () ((%library %release!) ,mutex))))))
(define (call-with-mutex m thunk)
  (%on-error (lambda ()
               (%lock! m)
               (let ((value (thunk))) (mutex-unlock! m) value))
             (lambda () (%release! m))))

;;; ---------------------------------------------------------------- Conditions

(define-record waiting-room queue)      ; what others call a condition variable

(define (new-waiting-room) (make-waiting-room %no-queue))

;; Release m and wait to be notified, then take m again. As usual, test what you
;; are waiting for in a loop. We have m again also if an error makes us leave. #f if the time was over, else #t.
(define (wait-in! room m . limit)
  (let ((until (%until limit)))
    (%on-error (lambda () (if until (%wait-in-until! room m until) (%wait-in! room m))) (lambda () (%keep! m)))))
(define (%wait-in! room m)
  ;; As soon as we are in the room, somebody can wake us, and we may run elsewhere before
  ;; we have got to unlocking m here. So we stop being its owner before that.
  (define (leave-to! owner)
    (let ((state (mutex-state m)))
      (if (not (%record-word-cas! m 1 state (if (pair? state) (cons owner (cdr state)) owner))) (leave-to! owner))))
  (define (enter me)
    (let ((q (waiting-room-queue room)))
      (if (%record-word-cas! room 1 q (%queue-add q me))
          (begin (mutex-unlock! m) #t)
          (enter me))))
  (if (not (%mine? m)) (error "wait-in!: this thread has not locked the mutex"))
  (%wait room (lambda (me) (leave-to! room) (enter me)))        ; to be woken for another reason does no harm
  (%lock! m))                           ; #t
(define (%wait-in-until! room m until)  ; the same, with a timer: see %wait-no-longer
  (define (leave-to! owner)
    (let ((state (mutex-state m)))
      (if (not (%record-word-cas! m 1 state (if (pair? state) (cons owner (cdr state)) owner))) (leave-to! owner))))
  (define (enter me)
    (let ((q (waiting-room-queue room)))
      (if (%record-word-cas! room 1 q (%queue-add q me))
          (begin (mutex-unlock! m) #t)
          (enter me))))
  (if (not (%mine? m)) (error "wait-in!: this thread has not locked the mutex"))
  (let ((late? (and (eq? (%wait-no-longer room (lambda (me) (leave-to! room) (enter me)) until) 'again) (%late? until))))
    (%lock! m)
    (not late?)))

(define (notify-one! room) (if (not (waiting-room? room)) (waiting-room-queue room)) (%notify-one! room))     ; that fails
(define (%notify-one! room)
  (let ((state (%state room)))
    (if (not (%queue-empty? state))
        (let ((q (%threads-ready state)))
          (%hold!)
          (if (%record-word-cas! room 1 state (%queue-rest q))
              (begin (%ready! (%queue-first q)) (%let-go!))
              (begin (%let-go!) (%notify-one! room)))))))

(define (notify-all! room) (if (not (waiting-room? room)) (waiting-room-queue room)) (%notify-all! room))
(define (%notify-all! room)
  (let ((state (%state room)))
    (%hold!)
    (if (%record-word-cas! room 1 state %no-queue)
        (begin (for-each %ready! (car state))
               (for-each %ready! (reverse (cdr state)))
               (%let-go!))
        (begin (%let-go!) (%notify-all! room)))))

;;; ---------------------------------------------------------------- Channels

;; A channel carries values from senders to receivers. Up to `capacity' values
;; can be on their way; beyond, senders wait. With capacity 0, sender and
;; receiver meet.
(define-record channel state capacity)

;; Its state is an immutable vector:
;;     items      queue of the values on their way
;;     count      their number
;;     senders    queue of waiting threads, the value being in their slot
;;     receivers  queue of waiting threads
;;     open?
(define (new-channel . capacity)
  (make-channel (vector %no-queue 0 %no-queue %no-queue #t) (if (pair? capacity) (car capacity) 0)))

(define (%channel-cas! c old items count senders receivers open?)
  (%record-word-cas! c 1 old (vector items count senders receivers open?)))

;; What waits in these queues is a thread or, for `select', an offer: "I would take
;; a value here (or give this one), unless something else happens first". Offers of
;; one `select' share a choice, and the first to claim it decides. An offer whose
;; choice is made is dead; it is dropped when met.
(define-record offer choice clause value)
(define-record choice
  thread
  made?         ; claimed by changing this from #f to #t
  clause        ; the winner; then its thread goes on. #f if there is none, see %wake-early!
  value         ; what it received
  again?        ; nothing happened yet, but now that clause is possible: try again
  timer)        ; a thread that sleeps until it is too late, or #f
(define (%stop-timer! choice) (if (choice-timer choice) (%cancel-sleep (choice-timer choice))))
(define (%claim! choice) (%record-word-cas! choice 2 #f #t))
(define (%decide! choice clause value again?)    ; by the one who claimed it
  (set-choice-clause! choice clause)
  (set-choice-value! choice value)
  (set-choice-again?! choice again?))

;; w was waiting and has been removed from its queue. Tell it that this is done,
;; the value being what it receives. #f if it was dead. The caller holds interruptions back,
;; from before it takes w out of the queue.
(define (%complete! w value)
  (cond ((thread? w) (set-thread-slot! w value) (%ready! w) #t)
        ((%claim! (offer-choice w))
         (%decide! (offer-choice w) (offer-clause w) value #f)
         (%ready! (choice-thread (offer-choice w)))
         #t)
        (else #f)))

;; Send x if that is possible without waiting. Was it?
(define (%try-send c x)
  (let* ((s (channel-state c)) (items (vector-ref s 0)) (count (vector-ref s 1))
         (senders (vector-ref s 2)) (receivers (vector-ref s 3)))
    (cond ((not (vector-ref s 4)) (error "channel-send!: channel is closed"))
          ((not (%queue-empty? receivers))
           (let ((q (%threads-ready receivers)))
             (%hold!)
             (let ((done? (and (%channel-cas! c s items count senders (%queue-rest q) #t)
                               (%complete! (%queue-first q) x))))
               (%let-go!)
               (or done? (%try-send c x)))))
          ((< count (channel-capacity c))
           (or (%channel-cas! c s (%queue-add items x) (+ count 1) senders receivers #t)
               (%try-send c x)))
          (else #f))))

;; Is there anything in q that w could meet? Offers of one choice cannot.
(define (%partners? q w)
  (define (partner? x)
    (not (and (offer? x) (offer? w) (eq? (offer-choice x) (offer-choice w)))))
  (if (%queue-empty? q) #f (or (any partner? (car q)) (any partner? (cdr q)))))

;; w waits until its value can be sent. #f if waiting is not necessary.
(define (%enter-senders! c w)
  (let ((s (channel-state c)))
    (cond ((or (not (vector-ref s 4)) (%partners? (vector-ref s 3) w)
               (< (vector-ref s 1) (channel-capacity c)))
           #f)
          ((%channel-cas! c s (vector-ref s 0) (vector-ref s 1) (%queue-add (vector-ref s 2) w) (vector-ref s 3) #t))
          (else (%enter-senders! c w)))))

;; #t, or #f if the time is over: then x has not been sent.
(define (channel-send! c x . limit)
  (cond ((null? limit) (%send! c x)) ((%try-send c x) #t) (else (%send-until! c x (%until limit)))))
(define (%send! c x)
  (define (enter me) (set-thread-slot! me x) (or (%enter-senders! c me) 'again))
  (cond ((%try-send c x) #t)
        ((eq? (%wait c enter) 'again) (%send! c x))
        (else #t)))
(define (%send-until! c x until)
  (define (enter me) (set-thread-slot! me x) (or (%enter-senders! c me) 'again))
  (cond ((%try-send c x) #t)
        ((%late? until) #f)
        ((eq? (%wait-until c enter until) 'again) (%send-until! c x until))
        (else #t)))

;; Receive a value if that is possible without waiting: leaves it in the slot of
;; `me' and returns #t.
(define (%try-receive c me)
  (let* ((s (channel-state c)) (items (vector-ref s 0)) (count (vector-ref s 1))
         (senders (vector-ref s 2)) (receivers (vector-ref s 3)) (open? (vector-ref s 4))
         (q (if (%queue-empty? senders) #f (%threads-ready senders))) (sender (if q (%queue-first q) #f)))
    (define (got value) (set-thread-slot! me value) #t)
    (cond ((and sender (thread? sender))
           ;; Take the first value; this sender's becomes the last.
           (let ((all (%queue-ready (%queue-add items (thread-slot sender)))))
             (%hold!)
             (if (%channel-cas! c s (%queue-rest all) count (%queue-rest q) receivers open?)
                 (begin (%ready! sender) (%let-go!) (got (%queue-first all)))
                 (begin (%let-go!) (%try-receive c me)))))
          ((> count 0)
           (let ((items (%queue-ready items)))
             (%hold!)
             (if (%channel-cas! c s (%queue-rest items) (- count 1) senders receivers open?)
                 (begin (if sender (%admit-sender c)) (%let-go!) (got (%queue-first items)))
                 (begin (%let-go!) (%try-receive c me)))))
          (sender                       ; an offer, and no value before it
           (%hold!)
           (let ((done? (and (%channel-cas! c s items count (%queue-rest q) receivers open?)
                             (%complete! sender #f))))
             (%let-go!)
             (if done? (got (offer-value sender)) (%try-receive c me))))
          ((not open?) (got (eof-object)))
          (else #f))))

;; There is room in the channel now, and somebody may be waiting for that. The
;; value of an offer cannot be moved and its choice claimed in one step, so we
;; claim the choice and let its thread send the value. The caller holds interruptions back.
(define (%admit-sender c)
  (let* ((s (channel-state c)) (senders (vector-ref s 2)) (count (vector-ref s 1)))
    (if (and (< count (channel-capacity c)) (not (%queue-empty? senders)))
        (let* ((q (%threads-ready senders)) (w (%queue-first q)) (thread? (thread? w)))
          (cond ((not (%channel-cas! c s (if thread? (%queue-add (vector-ref s 0) (thread-slot w)) (vector-ref s 0))
                                     (if thread? (+ count 1) count) (%queue-rest q) (vector-ref s 3) (vector-ref s 4)))
                 (%admit-sender c))
                (thread? (%ready! w))
                ((%claim! (offer-choice w))
                 (%decide! (offer-choice w) (offer-clause w) #f #t)
                 (%ready! (choice-thread (offer-choice w))))
                (else (%admit-sender c)))))))

(define (%enter-receivers! c w)
  (let ((s (channel-state c)))
    (cond ((or (not (vector-ref s 4)) (%partners? (vector-ref s 2) w) (> (vector-ref s 1) 0)) #f)
          ((%channel-cas! c s (vector-ref s 0) 0 (vector-ref s 2) (%queue-add (vector-ref s 3) w) #t))
          (else (%enter-receivers! c w)))))

;; The next value; the end-of-file object if the channel is closed and empty. (channel-receive! c seconds x): x if none
;; comes in time; without x, #f.
(define (channel-receive! c . limit)
  (cond ((null? limit) (%receive! c))
        ((%try-receive c (current-thread)) (%received (current-thread)))
        (else (%receive-until! c (%until limit) (if (pair? (cdr limit)) (cadr limit) #f)))))
(define (%receive! c)
  (define (enter me) (or (%enter-receivers! c me) 'again))
  (let ((me (current-thread)))
    (if (and (not (%try-receive c me)) (eq? (%wait c enter) 'again))
        (%receive! c)
        (%received me))))
(define (%received me) (let ((value (thread-slot me))) (set-thread-slot! me #f) value))
(define (%receive-until! c until otherwise)
  (define (enter me) (or (%enter-receivers! c me) 'again))
  (let ((me (current-thread)))
    (cond ((%try-receive c me) (%received me))
          ((%late? until) otherwise)
          ((eq? (%wait-until c enter until) 'again) (%receive-until! c until otherwise))
          (else (%received me)))))

;; No more values will be sent. Those on their way can still be received.
(define (channel-close! c)
  (let* ((s (channel-state c)) (receivers (vector-ref s 3)))
    (%hold!)
    (if (%channel-cas! c s (vector-ref s 0) (vector-ref s 1) (vector-ref s 2) %no-queue #f)
        (begin (for-each (lambda (w) (%complete! w (eof-object)))
                         (append (car receivers) (reverse (cdr receivers))))
               (%let-go!))
        (begin (%let-go!) (channel-close! c)))))

;; Call f on each value received, until the channel is closed.
(define (channel-for-each f c)
  (let ((x (channel-receive! c)))
    (if (not (eof-object? x)) (begin (f x) (channel-for-each f c)))))

;;; ---------------------------------------------------------------- Select

;; Do the first of these that is possible, and evaluate what follows it:
;;
;;     (select
;;       ((receive x channel) e ...)
;;       ((send channel value) e ...)
;;       ((timeout seconds) e ...)     ; nothing was possible for so long
;;       (else e ...))                 ; nothing is possible now
;;
;; If several are possible, any of them may be chosen.
(define-macro (select . clauses)
  (let ((chosen (gensym)) (operations '()) (limit #f) (else? #f))
    (define (operation! e) (set! operations (cons e operations)) (- (length operations) 1))
    (let ((cases
           (map (lambda (clause)
                  (match clause
                    ((('receive x c) . body)
                     `((,(operation! `(cons ,c #f))) (let ((,x (cdr ,chosen))) (void) . ,body)))
                    ((('send c value) . body)
                     `((,(operation! `(cons ,c ((%library list) ,value)))) (void) . ,body))
                    ((('timeout seconds) . body) (set! limit seconds) `((timeout) (void) . ,body))
                    (('else . body) (set! else? #t) `((else) (void) . ,body))
                    (_ (error "select: bad clause" clause))))
                clauses)))
      `(let ((,chosen (%select (vector . ,(reverse operations)) ,limit ,else?)))
         (case (car ,chosen) . ,cases)))))

;; operations: (channel . #f) to receive, (channel value) to send. Returns the
;; number of the one done, or timeout or else; with the value received.
(define (%select operations seconds else?)
  (define me (current-thread))
  (define n (vector-length operations))
  (define until #f)                     ; known when we have to wait

  (define (try-one i)
    (let* ((o (vector-ref operations i)) (c (car o)))
      (cond ((cdr o) (if (%try-send c (cadr o)) (cons i #f) #f))
            ((%try-receive c me)
             (let ((value (thread-slot me))) (set-thread-slot! me #f) (cons i value)))
            (else #f))))
  (define (try-all i left)
    (cond ((= left 0) #f)
          ((try-one i))
          (else (try-all (if (= (+ i 1) n) 0 (+ i 1)) (- left 1)))))

  ;; Make an offer for each operation. If one is possible after all, we claim our
  ;; own choice, unless somebody was faster, and start over. Returns #t if we have to wait.
  (define (make-offers choice)
    (let loop ((i 0))
      (cond ((or (= i n) (choice-made? choice)) #t)
            ((let ((o (vector-ref operations i)))
               (if (cdr o)
                   (%enter-senders! (car o) (make-offer choice i (cadr o)))
                   (%enter-receivers! (car o) (make-offer choice i #f))))
             ;; If the choice was made meanwhile, our thread may have cleaned the
             ;; queues before this offer was there.
             (if (choice-made? choice) (%withdraw! (car (vector-ref operations i)) choice))
             (loop (+ i 1)))
            ((%claim! choice) (%decide! choice i #f #t) #f)
            (else #t))))
  ;; Its timer is a thread that has only this to do.
  (define (new-timer choice)
    (make-thread (lambda ()
                   (if (%claim! choice)
                       (begin (%decide! choice 'timeout #f #f) (%ready! me)))
                   (%schedule))
                 #f '() #f #f #f #f #f #f))
  (define (wait)
    (let ((choice (make-choice me #f #f #f #f #f)))
      (if until (set-choice-timer! choice (new-timer choice)))
      ;; The timer may wake us at once: so it, too, starts once our stack is saved.
      (%wait choice (lambda (me) (if until (%sleep-until (choice-timer choice) until)) (make-offers choice)))
      (%stop-timer! choice)
      (let loop ((i 0)) (if (< i n) (begin (%withdraw! (car (vector-ref operations i)) choice) (loop (+ i 1)))))
      (if (choice-again? choice)
          (or (if (choice-clause choice) (try-one (choice-clause choice)) #f) (go))       ; this one first: we were asked to
          (cons (choice-clause choice) (choice-value choice)))))
  (define (go)
    (cond ((if (= n 0) #f (try-all (%any n) n)))
          (else? '(else))
          ((%late? until) '(timeout))
          (else (wait))))
  (or (if (= n 0) #f (try-all (%any n) n))
      (begin (if seconds (set! until (%from-now seconds))) (go))))

;; Remove offers that are dead, now that their choice is made.
(define (%withdraw! c choice)
  (define (alive l) (filter (lambda (w) (not (and (offer? w) (eq? (offer-choice w) choice)))) l))
  (define (clean q) (if (%queue-empty? q) q (cons (alive (car q)) (alive (cdr q)))))
  (let ((s (channel-state c)))
    (if (not (%channel-cas! c s (vector-ref s 0) (vector-ref s 1) (clean (vector-ref s 2)) (clean (vector-ref s 3))
                            (vector-ref s 4)))
        (%withdraw! c choice))))

;;; ---------------------------------------------------------------- Mailboxes

;; Each thread has a channel of its own, without a limit, from the first time that somebody uses it. After Gambit's thread-send and
;; thread-receive (Marc Feeley, lib/_thread.scm), which has them from Termite and Erlang.
(define (%mail t)
  (let ((self (%self t)))
    (or (self-mail self)
        (let ((new (new-channel 1000000000000))) (if (%record-word-cas! self %self:mail #f new) new (self-mail self))))))
(define (thread-send t x) (channel-send! (%mail t) x))
(define (thread-receive . limit) (apply channel-receive! (%mail (current-thread)) limit))
