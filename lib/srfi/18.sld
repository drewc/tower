;;; SRFI 18: threads with time limits, mutexes and condition variables. Marc Feeley, 2001. The names, and what they promise, are those of
;;; that document; Gambit's lib/_thread.scm, also by Marc Feeley, shows how to do it for one processor.
;;;
;;; These are the threads of (tower threads), on all processors: a program may use both. What the SRFI adds is here: mutexes
;;; that know their owner, or have none, and are `abandoned' if it ends; and a thread that is created before it starts.
;;;
;;; The mutex of this library has one of lib/threads.scm inside, whose state is its own: #f, an owner or (owner . queue). The owner may
;;; also be 'not-owned; and 'abandoned means that it is free, and that the next one shall know. Whoever is woken is the owner already.
;;; If the owner before has ended, there is 'abandoned in the slot of the one who is woken. A mutex whose owner has ended is abandoned, whatever it
;;; says: only one that others wait for is in the list of what its owner may own (see %own!), so locking and unlocking costs no bookkeeping.
(define-library (srfi 18)
  (export current-thread thread? make-thread thread-name thread-specific thread-specific-set! thread-start! thread-yield!
          thread-sleep! thread-terminate! thread-join!
          mutex? make-mutex mutex-name mutex-specific mutex-specific-set! mutex-state mutex-lock! mutex-unlock!
          condition-variable? make-condition-variable condition-variable-name condition-variable-specific
          condition-variable-specific-set! condition-variable-signal! condition-variable-broadcast!
          current-time time? time->seconds seconds->time
          current-exception-handler with-exception-handler raise
          join-timeout-exception? abandoned-mutex-exception? terminated-thread-exception? uncaught-exception?
          uncaught-exception-reason)
  (import (scheme base) (scheme time) (scheme case-lambda)
          (rename (tower threads) (thread-terminate! terminate!))
          (prefix (only (tower core) %clock %deadline %yield %wait-until %late? %wait-for-end %enter-mutex! %abandon! %abandon-all! %own! %unlock! %queue-add %no-queue
                        %record-word-cas! %self self-specific set-self-specific! %begin-thread! %r7-new-thread %handlers
                        %terminated thread-ok? thread-result thread-waiting thread-slot set-thread-slot! new-mutex mutex-state
                        new-waiting-room waiting-room-queue notify-one! notify-all!)
                  t:))
  (begin
    ;; ---- Time

    (define-record-type time (seconds->time seconds) time? (seconds time->seconds))
    (define (current-time) (seconds->time (current-second)))
    ;; A limit is a time, or a number of seconds from now, or #f. -> nanoseconds as %clock counts them, or #f
    (define (until limit)
      (cond ((not limit) #f)
            ((time? limit) (+ (t:%clock) (nanoseconds (- (time->seconds limit) (current-second)))))
            ((real? limit) (if (> limit 0) (t:%deadline (nanoseconds limit)) 0))         ; 0: long ago; the clock is not asked
            (else (error "not a time limit" limit))))
    (define (nanoseconds seconds) (exact (floor (* 1e9 (max -1e9 (min 1e9 seconds))))))         ; 30 years are enough
    (define (first l) (if (pair? l) (car l) #f))

    ;; ---- Threads

    (define-record-type join-timeout-exception (make-join-timeout) join-timeout-exception?)
    (define-record-type abandoned-mutex-exception (make-abandoned) abandoned-mutex-exception?)
    (define-record-type uncaught-exception (make-uncaught reason) uncaught-exception? (reason uncaught-exception-reason))
    (define-record-type terminated-thread-exception (make-terminated) terminated-thread-exception?)

    (define (make-thread thunk . name) (t:%r7-new-thread thunk name))
    (define (thread-start! t)
      (if (not (t:%begin-thread! t)) (error "thread-start!: it has been started before" t))
      t)
    (define (thread-specific t) (t:self-specific (t:%self t)))
    (define (thread-specific-set! t x) (t:set-self-specific! (t:%self t) x))
    (define (thread-yield!) (thread-yield) (if #f #f))
    (define (thread-sleep! limit)
      (if (not limit) (error "thread-sleep!: for how long?" limit))
      (sleep (if (time? limit) (max 0 (- (time->seconds limit) (current-second))) (max 0 limit))))
    ;; When this returns, t has ended, and its clean-up is done.
    (define (thread-terminate! t)
      (terminate! t)
      (t:%wait-for-end t #f)
      (t:%abandon-all! t))
    (define (thread-join! t . l)
      (cond ((not (t:%wait-for-end t (until (first l)))) (if (and (pair? l) (pair? (cdr l))) (cadr l) (raise (make-join-timeout))))
            ((begin (t:%abandon-all! t) #f))    ; so that this is done when we return
            ((t:thread-ok? t) (t:thread-result t))
            ((eq? (t:thread-result t) t:%terminated) (raise (make-terminated)))
            (else (raise (make-uncaught (t:thread-result t))))))

    (define (current-exception-handler) (let ((l (t:%handlers))) (if (pair? l) (car l) raise)))

    ;; ---- Mutexes

    (define-record-type mutex (new-mutex inner name specific) mutex?
      (inner inner) (name mutex-name) (specific mutex-specific mutex-specific-set!))
    (define (make-mutex . name) (new-mutex (t:new-mutex) (first name) #f))
    (define (mutex-state mutex)
      (let* ((s (t:mutex-state (inner mutex))) (owner (if (pair? s) (car s) s)))
        (cond ((not owner) 'not-abandoned) ((dead? owner) 'abandoned) (else owner))))

    (define (cas! m old new) (t:%record-word-cas! m 1 old new))
    (define (free? s) (or (not s) (eq? s 'abandoned)))
    (define (dead? o) (and (thread? o) (eq? (t:thread-waiting o) #t)))  ; o: a state
    ;; Who holds it is told, now that somebody waits.
    (define (own-holder! m)
      (let ((s (t:mutex-state m)))
        (if (pair? s) (let ((o (car s))) (if (and (thread? o) (not (t:%own! o m))) (t:%abandon! o m))))))
    ;; Lock m for owner, a thread or 'not-owned. -> 'locked; or 'abandoned: the same, but the owner before has ended; or 'late.
    (define (take! m me owner until)
      (define (enter me)                ; what %wait-until calls when our stack is saved
        (if (t:%enter-mutex! m me) (begin (own-holder! m) #t)
            (let ((s (t:mutex-state m)))
              (cond ((and (free? s) (cas! m s owner)) (or s 'locked))
                    ((and (dead? s) (cas! m s owner)) 'abandoned)
                    (else (enter me))))))
      (let ((s (t:mutex-state m)))
        (cond ((free? s) (if (cas! m s owner) (or s 'locked) (take! m me owner until)))
              ((dead? s) (if (cas! m s owner) 'abandoned (take! m me owner until)))
              ((t:%late? until) 'late)
              (else
               (t:%own! me m)           ; what is handed over to us is in our list
               (t:set-thread-slot! me #f)
               (let ((r (t:%wait-until m enter until)))
                 (cond ((eq? r 'again) (take! m me owner until))
                       ((symbol? r) r)
                       (else            ; it is ours
                        (let ((abandoned? (eq? (t:thread-slot me) 'abandoned)))
                          (t:set-thread-slot! me #f)
                          (if (not (eq? owner me)) (begin (give! m me owner) (own-holder! m)))
                          (if abandoned? 'abandoned 'locked)))))))))
    (define (give! m from to)
      (let ((s (t:mutex-state m)))
        (if (eq? from (if (pair? s) (car s) s))
            (or (cas! m s (if (pair? s) (cons to (cdr s)) to)) (give! m from to)))))

    ;; Without a limit or an owner it is us and, as a rule, nobody has it: one step. With clauses of their own, no list is made.
    (define mutex-lock!
      (case-lambda
        ((mutex)
         (let ((m (inner mutex)) (me (current-thread)))
           (or (cas! m #f me) (locked (take! m me me #f)))))
        ((mutex . l)
         (let* ((m (inner mutex)) (me (current-thread)) (limit (until (car l)))
                (owner (if (pair? (cdr l)) (or (cadr l) 'not-owned) me)))
           (locked (take! m me owner limit))))))
    (define (locked r)                  ; what take! has answered
      (cond ((eq? r 'late) #f)
            ((eq? r 'abandoned) (raise (make-abandoned)))
            (else #t)))

    (define mutex-unlock!
      (case-lambda
        ((mutex) (t:%unlock! (inner mutex)) #t)
        ((mutex c . l) (if c (wait-in! (room c) (inner mutex) (until (first l))) (begin (t:%unlock! (inner mutex)) #t)))))

    ;; ---- Condition variables

    (define-record-type condition-variable (new-condition-variable room name specific) condition-variable?
      (room room) (name condition-variable-name) (specific condition-variable-specific condition-variable-specific-set!))
    (define (make-condition-variable . name) (new-condition-variable (t:new-waiting-room) (first name) #f))
    (define (condition-variable-signal! c) (t:notify-one! (room c)) (if #f #f))
    (define (condition-variable-broadcast! c) (t:notify-all! (room c)) (if #f #f))

    ;; Unlock m and wait: nobody can signal in between without waking us. #f if time was over. m stays unlocked.
    (define (wait-in! room m until)
      (define (enter me)
        (let ((q (t:waiting-room-queue room)))
          (cond ((t:%record-word-cas! room 1 q (t:%queue-add q me)) (t:%unlock! m) #t)
                (else (enter me)))))
      (if (t:%late? until)
          (begin (t:%unlock! m) #f)
          ;; Woken for another reason, such as an interruption: that is allowed, as the program tests in a loop what it waits for.
          (not (and (eq? (t:%wait-until room enter until) 'again) (t:%late? until)))))))
