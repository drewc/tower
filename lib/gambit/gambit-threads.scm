;;; gambit-threads.scm -- part of gambit.sld: threads, their groups and mailboxes, mutexes, condition variables, time.
;;;
;;; The threads are those of the core (lib/threads.scm), with what Gambit adds in a structure of its type beside each: groups, mailboxes, states that say
;; what a thread waits for. Mutexes and condition variables are one structure each, whose field 1 is the state of a mutex or the queue of a waiting
;; room of the core: it runs the procedures whose names start with % on them, too. An uncontended lock is one compare-and-swap. From (srfi 18), here
;; with the prefix s:, there is mostly the time. A mailbox is laid out as Gambit's (lib/_thread.scm, Marc Feeley), as std/actor/interaction.ss takes
;; it apart.

;; ---- Time: seconds since 1970
(define-own-structure macro-type-time type:time (new-time seconds) time? (1 time-seconds set-time-seconds!))
(define (current-time) (new-time (current-second)))
(define (time->seconds t) (if (time? t) (time-seconds t) (raise-type-error (macro-type-time) 'time->seconds (list t) 1)))
(define (seconds->time s) (new-time (inexact s)))
(define (|##current-time-point|) (inexact (current-second)))
(define (timeout->time x) (if (time? x) x (new-time (+ (current-second) x))))
(define (limit-of x)                      ; of a time, a number of seconds from now, or #f. Relative ones are made absolute, as we may wait several times
  (cond ((or (not x) (absent? x)) #f)
        ((time? x) (s:seconds->time (+ (time-seconds x) .001)))         ; the clock of JavaScript counts whole milliseconds: after the wait it must show this time
        ((real? x) (s:seconds->time (+ (current-second) x)))
        (else (raise-type-error 'absrel-time-or-false 'timeout (list x) 1))))
(define (absent? x) (eq? x absent))
(define (check-limit type who arguments i x)
  (if (and x (not (real? x)) (not (time? x)) (not (absent? x))) (raise-type-error type who arguments i)))
(define (given l default) (if (and (pair? l) (not (absent? (car l)))) (car l) default))
(define (but-first l) (if (pair? l) (cdr l) '()))

;; ---- Groups
(define-own-structure macro-type-tgroup type:tgroup (new-group name parent specific groups threads) thread-group? (1 thread-group-name set-thread-group-name!)
  (2 thread-group-parent set-thread-group-parent!) (3 thread-group-specific thread-group-specific-set!) (4 group-groups set-group-groups!) (5 group-threads set-group-threads!))
;; The threads of a group are a ring through the threads themselves, around one that is none, in the order they started: a server has a thread for
;; each connection, so adding and removing must not look through them. The lock is one word, taken while nobody interrupts us.
(define groups-lock (%record 'lock #f))
(define-syntax with-groups
  (syntax-rules ()
    ((_ e ...) (begin (%hold!) (let spin () (if (not (%record-word-cas! groups-lock 1 #f #t)) (spin))) e ... (if (not (%record-word-cas! groups-lock 1 #t #f)) (error "the lock of the groups")) (%let-go!)))))     ; a swap whose value is unused is dropped
(define (new-ring) (let ((r (%record #f #f #f #f #f #f #f #f #f #f #f #f #f #f #f #f))) (%set-record-word! r 14 r) (%set-record-word! r 15 r) r))
(define-syntax prev-of (syntax-rules () ((_ t) (|##vector-ref| t 14))))
(define-syntax next-of (syntax-rules () ((_ t) (|##vector-ref| t 15))))
(define (join-group! t)
  (let ((r (|##vector-ref| (field t 3) 5)))               ; the ring of its group
    (with-groups (let ((last (prev-of r))) (%set-record-word! t 14 last) (%set-record-word! t 15 r) (%set-record-word! last 15 t) (%set-record-word! r 14 t)))))
(define (leave-group! t)
  (if (next-of t)
      (with-groups (let ((p (prev-of t)) (n (next-of t))) (%set-record-word! p 15 n) (%set-record-word! n 14 p) (%set-record-word! t 14 #f) (%set-record-word! t 15 #f)))))
(define (ring->list r)                    ; with the lock: a thread that ends takes itself out
  (let ((all '())) (with-groups (let loop ((t (prev-of r))) (if (not (eq? t r)) (begin (set! all (cons t all)) (loop (prev-of t)))))) all))
(define (group-of who arguments i x)      ; checked before the lock of the groups is taken
  (if (not (thread-group? x)) (raise-type-error (macro-type-tgroup) who arguments i))
  x)
(define primordial-group #f)              ; made when something first needs a thread; a program without threads has none
(define |##primordial-thread| #f)
(define (primordial-pair!)
  (if (not primordial-group)
      (let ((g (new-group 'primordial #f #f '() (new-ring))))
        (set! primordial-group g)
        (set! |##primordial-thread| (make-thread-of #f 'primordial g #f 'running))
        (join-group! |##primordial-thread|))))
(define (the-primordial-group) (primordial-pair!) primordial-group)
(define (the-primordial-thread) (primordial-pair!) |##primordial-thread|)
(define (make-thread-group . l)
  (let* ((parent (given (but-first l) (thread-thread-group (current-thread))))
         (parent (and parent (group-of make-thread-group l 2 parent))) (g (new-group (given l #f) parent #f '() (new-ring))))
    (if parent (with-groups (set-group-groups! parent (cons g (group-groups parent)))))
    g))
(define (thread-group->thread-group-list g) (reverse (group-groups g)))
(define (thread-group->thread-list g)
  (if (not (thread-group? g)) (raise-type-error (macro-type-tgroup) thread-group->thread-list (list g) 1))
  (ring->list (group-threads g)))
(define (thread-group->thread-group-vector g) (list->vector (thread-group->thread-group-list g)))
(define (thread-group->thread-vector g) (list->vector (thread-group->thread-list g)))

;; ---- Threads. end: 'new, 'ready, 'running, and at last 'normal, 'raised or 'terminated; result: what it returned or raised.
;; `running' is the thread of the core, #f before there is one; its result, which it needs only at its end, holds ours until then.
(define-own-structure macro-type-thread type:thread (new-thread thunk name group running actor mailbox specific end result leave waiting limit condvar prev next) thread?
  (1 thread-thunk set-thread-thunk!) (2 thread-name set-thread-name!) (3 thread-thread-group set-thread-group!) (4 thread-running set-thread-running!)
  (5 thread-actor set-thread-actor!) (6 macro-thread-mailbox set-thread-mailbox!) (7 thread-specific thread-specific-set!) (8 thread-end set-thread-end!)
  (9 thread-result set-thread-result!) (10 thread-leave set-thread-leave!) (11 thread-waiting set-thread-waiting!) (12 thread-limit set-thread-limit!)
  (13 thread-condvar set-thread-condvar!) (14 thread-prev set-thread-prev!) (15 thread-next set-thread-next!))
;; Where making, starting, ending and joining a thread read and write a field of a thread that they know to be one: no test, no call.
(define-syntax field (syntax-rules () ((_ t i) (|##vector-ref| t i))))
(define-syntax field! (syntax-rules () ((_ t i x) (%set-record-word! t i x))))
(define-syntax running-of (syntax-rules () ((_ t) (field t 4))))
(define-syntax end-of (syntax-rules () ((_ t) (field t 8))))
(define (make-thread-of thunk name group actor end) (new-thread thunk name group #f actor #f (|##void|) end #f #f #f #f #f #f #f))
(define (current-thread) (let ((s (%thread))) (or (and s (|##vector-ref| s 5)) (the-primordial-thread))))       ; 5: the result of a thread of the core

;; Tower makes threads when somebody first asks for the current one, and from then on locks its ports: so we ask only when a second one is wanted
(define (primordial!)
  (let ((pt (the-primordial-thread)))
    (if (not (running-of pt))
        (let ((s (s:current-thread))) (t:set-thread-result! s pt) (field! pt 4 s)))))
(define (core-thread) (primordial!) (%thread))       ; ours, as the core knows it

(define (make-thread-in thunk name group)
  (let ((t (make-thread-of thunk name group #f 'ready)))
    (join-group! t)                       ; as in Gambit, from now on it is in its group
    (tower-thread! t)                     ; now: it inherits the parameters of this moment, and may be given a mutex before it starts
    t))
(define (make-thread-for who thunk l)     ; l: [name group more ...]
  (if (not (procedure? thunk)) (raise-type-error 'PROCEDURE who (cons thunk l) 1))
  (make-thread-in thunk (given l (|##void|)) (group-of who (cons thunk l) 3 (given (but-first l) (field (current-thread) 3)))))
(define make-thread                       ; thunk [name group]
  (case-lambda
    ((thunk) (if (not (procedure? thunk)) (raise-type-error 'PROCEDURE make-thread (list thunk) 1))
             (make-thread-in thunk (|##void|) (field (current-thread) 3)))
    ((thunk . l) (make-thread-for make-thread thunk l))))
;; No name: Tower keeps a list of those that have one, and each new one looks through it
(define (tower-thread! t)
  (or (running-of t)
      (begin (primordial!)
             (let ((s (t:%new-thread (lambda () (run-thread t)) '() leave-winds t:%report-failure)))
               (t:set-thread-pending! s 'new) (t:set-thread-result! s t) (field! t 4 s) s))))
(define (leave-winds) (t:%rewind! (t:%winds) '()))
(define (make-root-thread thunk . l) (make-thread-for make-root-thread thunk l))
(define (construct-actor-thread state locals) (make-thread-of #f #f (the-primordial-group) (vector state locals) 'new))
(define (thread-init! t thunk . l)
  (if (not (thread? t)) (raise-type-error 'THREAD thread-init! (cons t (cons thunk l)) 1))
  (let ((group (group-of thread-init! (cons t (cons thunk l)) 4 (given (but-first l) (field (current-thread) 3)))))
    (set-thread-thunk! t thunk) (set-thread-name! t (given l (|##void|))) (set-thread-group! t group) (set-thread-end! t 'ready))
  t)
(define (over? t) (let ((end (end-of t))) (or (eq? end 'normal) (eq? end 'raised) (eq? end 'terminated))))
(define (macro-thread-end-condvar t)     ; #f when it is over. Whoever joins a thread waits for this, says `thread-state'
  (if (not (thread? t)) (raise-type-error 'THREAD 'macro-thread-end-condvar (list t) 1))
  (and (not (over? t)) (or (thread-condvar t) (begin (set-thread-condvar! t (make-condition-variable)) (thread-condvar t)))))
(define (finish! t end result)
  (if (not (over? t))
      (begin
        (field! t 9 result) (field! t 11 #f) (field! t 8 end) (field! t 10 #f)
        (leave-group! t))))

(define (thread-type-name) 'THREAD)
(define-syntax check
  (syntax-rules () ((_ test? type who x i arguments ...) (if (not (test? x)) (raise-type-error (type) who (list x arguments ...) i)))))
(define (thread-start! t)
  (check thread? thread-type-name thread-start! t 1)
  (if (not (eq? (end-of t) 'ready))
      (raise (make-gambit-exception (if (eq? (end-of t) 'new) 'uninitialized-thread-exception 'started-thread-exception) 'procedure thread-start! 'arguments (list t))))
  (let ((s (tower-thread! t)))
    (if (not (next-of t)) (join-group! t))           ; made otherwise than by `make-thread'
    (field! t 8 'running)
    (t:%begin-thread! s)
    t))
;; It ends by returning, or by (leave! t how) from anywhere in it, how being (end . result): then its stack is left where it is, as the core does
;; with a thread that fails, and like Gambit we run no `after' of `dynamic-wind' (but for a graft). `thread-leave' is the dynamic state that it began with, while it
;; runs: no winds, the parameters of when it was made, and outside of its own handlers that of the primordial thread. How may also be a thunk,
;; grafted on its last continuation: it runs in that state, and may leave once more.
(define (leave! t how)
  (if (procedure? how) (t:%rewind! (t:%winds) '()))       ; to go there, as a continuation does, the afters run; to end otherwise, they do not
  (%set-dynamic! (thread-leave t))
  (let ((how (if (procedure? how) (cons 'normal (how)) how)))
    (finish! t (car how) (cdr how))
    (t:%end-thread (%thread) #t t)))       ; the result of the core's thread stays ours
(define (run-thread t)
  (let* ((d (%dynamic))                    ; its first entry: the handlers that the core has just bound
         (base (cons '(#t) (cons (cons 'handlers (cons base-handler (cdr (car d)))) d))))
    (field! t 10 base)
    (%set-dynamic! base))
  (finish! t 'normal ((field t 1)))
  t)
(define (base-handler x) (|##primordial-exception-handler| x))
(define (|##thread-end-with-uncaught-exception!| x)
  (let* ((t (current-thread)) (leave (thread-leave t))) (if leave (leave! t (cons 'raised x)) (|##repl-exception-handler-hook| x #f))))
(define (|##primordial-exception-handler| x) (if primordial-hook (primordial-hook x |##thread-end-with-uncaught-exception!|) (|##thread-end-with-uncaught-exception!| x)))

(define (interrupt! t thunk) (if (not (over? t)) (t:thread-interrupt! (thread-running t) thunk)))
(define (thread-interrupt! t . thunk)     ; -> what the thunk returns there; #f if t ends before that
  (let ((thunk (given thunk (lambda () #f))) (m (s:make-mutex)) (c (s:make-condition-variable)) (answer #f))
    (if (eq? t (current-thread)) (begin (thunk) (|##void|))
        (begin
          (interrupt! t (lambda () (let ((x (thunk))) (s:mutex-lock! m) (set! answer (list x)) (s:mutex-unlock! m) (s:condition-variable-signal! c))))
          (let loop ()
            (s:mutex-lock! m)
            (cond (answer (s:mutex-unlock! m) (car answer))
                  ((over? t) (s:mutex-unlock! m) #f)
                  (else (s:mutex-unlock! m c .1) (loop))))))))
;; Tower ends a thread by calling its handler, and those of Gerbil would take that for an error. So it leaves by itself.
(define (thread-terminate! t)
  (check thread? thread-type-name thread-terminate! t 1)
  (cond ((over? t) #f)
        ((eq? t (current-thread)) (if (thread-leave t) (leave! t (cons 'terminated #f)) (exit 0)))
        ((not (eq? (thread-end t) 'running))        ; the core ends it too: its mutexes are abandoned
         (finish! t 'terminated #f) (if (thread-running t) (s:thread-terminate! (thread-running t))))
        (else (interrupt! t (lambda () (if (thread-leave t) (leave! t (cons 'terminated #f))
                                        (begin (finish! t 'terminated #f) (t:%end-thread (%thread) #t t)))))     ; it has hardly begun
              (wait-for-end t #f)))
  (|##void|))

;; While it waits, a thread says for what.
(define-syntax waiting
  (syntax-rules ()
    ((_ what limit form)
     (let ((t (current-thread))) (%set-record-word! t 12 limit) (%set-record-word! t 11 what) (let ((r form)) (%set-record-word! t 11 #f) (%set-record-word! t 12 #f) r)))))
(define late (list 'late))
(define (after-end s) (if (t:thread-more s) (t:%abandon-all! s)))       ; that this is done when we return
(define (until-of limit) (and limit (t:%from-now (max 0 (- (s:time->seconds limit) (current-second))))))       ; nanoseconds, as the core counts
(define (wait-for-end t limit)            ; #f if it was too late
  (cond ((over? t) #t)
        ((eq? (end-of t) 'running)
         (let ((s (running-of t))) (and (waiting t limit (t:%wait-for-end s (until-of limit))) (begin (after-end s) #t))))
        ((and limit (>= (current-second) (s:time->seconds limit))) #f)
        (else (s:thread-sleep! .01) (wait-for-end t limit))))         ; it has not been started yet
(define (join-failed t arguments kind . fields) (raise (apply make-gambit-exception kind 'procedure thread-join! 'arguments arguments fields)))
(define (joined t arguments)              ; t is over: its result, or why it has none
  (case (end-of t)
    ((normal) (field t 9))
    ((raised) (join-failed t arguments 'uncaught-exception 'reason (field t 9)))
    (else (join-failed t arguments 'terminated-thread-exception))))
(define thread-join!                      ; t [timeout [value]]
  (case-lambda
    ((t) (if (not (thread? t)) (raise-type-error 'THREAD thread-join! (list t) 1))
         (wait-for-end t #f)
         (if (eq? (end-of t) 'normal) (field t 9) (joined t (list t))))
    ((t . l)
     (if (not (thread? t)) (raise-type-error 'THREAD thread-join! (cons t l) 1))
     (check-limit '|#f or REAL or TIME object| thread-join! (cons t l) 2 (car l))
     (cond ((wait-for-end t (limit-of (car l))) (joined t (cons t l)))
           ((and (pair? (cdr l)) (not (absent? (cadr l)))) (cadr l))
           (else (join-failed t (cons t l) 'join-timeout-exception))))))
(define (thread-sleep! x)
  (if (not (or (real? x) (time? x))) (raise-type-error '|REAL or TIME object| thread-sleep! (list x) 1))
  (let ((limit (limit-of x))) (waiting #f limit (s:thread-sleep! limit)) (|##void|)))
(define (thread-yield!) (t:thread-yield) (|##void|))
(define (|##thread-yield!|) (t:thread-yield))
(define (|##thread-deadlock-action!|) (error "deadlock"))
(define (|##thread-abandoned-mutex-action!|) #f)
(define (macro-current-thread) (current-thread))
(define (macro-check-initialized-thread . l) (error "a macro of Gambit" 'macro-check-initialized-thread))
(define (actor-thread? x) (and (thread? x) (thread-actor x) #t))
(define (actor-thread-state t) (vector-ref (thread-actor t) 0))
(define (actor-thread-state-set! t x) (vector-set! (thread-actor t) 0 x))
(define (actor-thread-locals t) (vector-ref (thread-actor t) 1))
(define (actor-thread-locals-set! t x) (vector-set! (thread-actor t) 1 x))

(define-record-type <thread-state> (new-state kind value limit) thread-state? (kind state-kind) (value state-value) (limit state-limit))
(define (thread-state t)
  (if (not (thread? t)) (raise-type-error 'THREAD thread-state (list t) 1))
  (let ((end (thread-end t)) (what (thread-waiting t)) (limit (thread-limit t)))
    (cond ((not (eq? end 'running)) (new-state end (thread-result t) #f))
          ((or what limit) (new-state 'waiting (if (thread? what) (macro-thread-end-condvar what) what) limit))
          (else (new-state 'running #f #f)))))
(define (thread-state-is kind) (lambda (s) (and (thread-state? s) (eq? (state-kind s) kind))))
(define (thread-state-uninitialized? s) ((thread-state-is 'new) s))
(define (thread-state-initialized? s) ((thread-state-is 'ready) s))
(define (thread-state-running? s) ((thread-state-is 'running) s))
(define (thread-state-waiting? s) ((thread-state-is 'waiting) s))
(define (thread-state-normally-terminated? s) ((thread-state-is 'normal) s))
(define (thread-state-abnormally-terminated? s) (and (thread-state? s) (memq (state-kind s) '(raised terminated)) #t))
(define (thread-state-name s)
  (cdr (assq (state-kind s) '((new . "thread-state-uninitialized") (ready . "thread-state-initialized") (running . "thread-state-running") (waiting . "thread-state-waiting")
                              (normal . "thread-state-normally-terminated") (raised . "thread-state-abnormally-terminated") (terminated . "thread-state-abnormally-terminated")))))
(define (thread-state-waiting-for s) (state-value s))
(define (thread-state-waiting-timeout s) (and (state-limit s) (new-time (s:time->seconds (state-limit s)))))
(define (thread-state-normally-terminated-result s) (state-value s))
(define (thread-state-abnormally-terminated-reason s)
  (if (eq? (state-kind s) 'raised) (state-value s) (make-gambit-exception 'terminated-thread-exception 'procedure thread-terminate! 'arguments '())))

;; ---- Mutexes and condition variables
;; The state of a mutex: #f: free; a thread of the core, or #t for the first before there are others: locked by it; 'not-owned; (owner . queue): and
;; these wait; 'abandoned. A mutex whose owner has ended is abandoned, whatever it says: only one that others wait for is in the list of what its owner
;; may own (see %own!), so that locking and unlocking costs no bookkeeping.
(define-own-structure macro-type-mutex type:mutex (new-mutex state name specific) mutex? (1 state-of set-state-of!) (2 mutex-name set-mutex-name!)
  (3 mutex-specific mutex-specific-set!))
(define-own-structure macro-type-condvar type:condvar (new-condition-variable queue name specific) condition-variable?
  (1 queue-of set-queue-of!) (2 condition-variable-name set-condition-variable-name!) (3 condition-variable-specific condition-variable-specific-set!))
(define (make-mutex . name) (new-mutex #f (given name (|##void|)) #f))
(define (make-condition-variable . name) (new-condition-variable t:%no-queue (given name (|##void|)) #f))
(t:%adopt! mutex? condition-variable?)

(define-syntax state-word (syntax-rules () ((_ m) (|##vector-ref| m 1))))
(define-syntax cas! (syntax-rules () ((_ m old new) (%record-word-cas! m 1 old new))))
(define (free? s) (or (not s) (eq? s 'abandoned)))
(define (dead? o) (and (not (boolean? o)) (not (symbol? o)) (not (pair? o)) (eq? (|##vector-ref| o 3) #t)))      ; o: a state; 3: who waits for its end
;; Lock m, which is free or has an owner that has ended, for owner. -> 'locked, 'abandoned, or #f if it is neither
(define (grab! m owner)
  (let ((s (state-word m)))
    (cond ((free? s) (if (cas! m s owner) (or s 'locked) (grab! m owner)))
          ((dead? s) (if (cas! m s owner) 'abandoned (grab! m owner)))
          (else #f))))
;; Who holds it is told, now that somebody waits.
(define (own-holder! m)
  (let ((s (state-word m)))
    (if (pair? s)
        (let ((o (car s))) (if (not (or (boolean? o) (symbol? o) (t:%own! o m))) (t:%abandon! o m))))))
;; Somebody else holds m: wait until it is ours, the core thread `me', and hand it to owner. -> 'locked, 'abandoned or 'late. As `take!' of (srfi 18).
(define (lock-later! m me owner until)
  (define (enter me)                ; what %wait-until calls when our stack is saved
    (if (t:%enter-mutex! m me) (begin (own-holder! m) #t)
        (or (grab! m owner) (enter me))))
  (define (give!)
    (let ((s (state-word m)))
      (if (eq? me (if (pair? s) (car s) s))
          (if (not (cas! m s (if (pair? s) (cons owner (cdr s)) owner))) (give!)))))
  (or (grab! m owner)
      (if (t:%late? until) 'late
          (begin
            (t:%own! me m)          ; what is handed over to us is in our list
            (t:set-thread-slot! me #f)
            (let ((r (t:%wait-until m enter until)))
              (cond ((eq? r 'again) (lock-later! m me owner until))
                    ((symbol? r) r)
                    (else            ; it is ours
                     (let ((abandoned? (eq? (t:thread-slot me) 'abandoned)))
                       (t:set-thread-slot! me #f)
                       (if (not (eq? owner me)) (begin (give!) (own-holder! m)))
                       (if abandoned? 'abandoned 'locked))))))))) 
(define (raise-abandoned) (raise (make-gambit-exception 'abandoned-mutex-exception 'procedure mutex-lock! 'arguments '())))
;; The cases that are not one compare-and-swap. limit: #f or a time; owner: a thread of the core or 'not-owned
(define (lock! m limit owner)
  (let* ((me (core-thread))
         (r (cond ((and limit (eq? (mutex-state m) 'abandoned) (t:%late? (until-of limit))) 'late)     ; as Gambit: not even that, if time is up
                  ((grab! m owner))
                  (else (waiting m limit (lock-later! m me owner (until-of limit)))))))
    (cond ((eq? r 'late) #f)
          ((eq? r 'abandoned) (raise-abandoned))
          (else #t))))
(define (lock-slow! m) (check mutex? macro-type-mutex mutex-lock! m 1) (lock! m #f (core-thread)))
(define (unlock-slow! m) (check mutex? macro-type-mutex mutex-unlock! m 1) (t:%unlock! m))
(define-syntax lock-fast! (syntax-rules () ((_ m) (or (and (mutex? m) (cas! m #f (or (%thread) #t))) (lock-slow! m)))))
(define-syntax unlock-fast! (syntax-rules () ((_ m) (if (not (and (mutex? m) (cas! m (or (%thread) #t) #f))) (unlock-slow! m)))))
(define mutex-lock!                       ; m [timeout [owner]]
  (case-lambda
    ((m) (lock-fast! m) #t)
    ((m . l) (check mutex? macro-type-mutex mutex-lock! m 1 (car l))
             (check-limit '|#f or REAL or TIME object| mutex-lock! (cons m l) 2 (car l))
             (primordial!)
             (let ((limit (limit-of (car l))) (owner (given (cdr l) (current-thread))))
               (lock! m limit (or (and owner (thread-running owner)) 'not-owned))))))
(define mutex-unlock!                     ; m [condition variable [timeout]]
  (case-lambda
    ((m) (unlock-fast! m) (|##void|))
    ((m . l) (check mutex? macro-type-mutex mutex-unlock! m 1 (car l))
             (let ((c (car l)))
               (if c (let ((limit (limit-of (given (cdr l) #f))))
                       (if (not (condition-variable? c)) (raise-type-error (macro-type-condvar) mutex-unlock! (cons m l) 2))
                       (wait-in! c m limit))
                   (begin (unlock-fast! m) (|##void|)))))))
;; Unlock m and wait: nobody can signal in between without waking us. #f if time was over. m stays unlocked.
(define (wait-in! c m limit)
  (define (enter me)
    (let ((q (queue-of c)))
      (if (%record-word-cas! c 1 q (t:%queue-add q me)) (begin (t:%unlock! m) #t) (enter me))))
  (primordial!)
  (let ((until (until-of limit)))
    (if (t:%late? until)
        (begin (t:%unlock! m) #f)
        ;; Woken for another reason, such as an interruption: that is allowed, as the program tests in a loop what it waits for.
        (not (and (eq? (waiting c limit (t:%wait-until c enter until)) 'again) (t:%late? until))))))
(define (macro-mutex-lock! m limit owner) (mutex-lock! m limit owner))     ; std/actor/interaction.ss, when gerbil-smp
(define (macro-mutex-unlock! m) (mutex-unlock! m))
(define (mutex-state m)
  (check mutex? macro-type-mutex mutex-state m 1)
  (let* ((s (state-word m)) (o (if (pair? s) (car s) s)))
    (cond ((not o) 'not-abandoned)
          ((symbol? o) o)
          ((eq? o #t) (the-primordial-thread))
          ((dead? o) 'abandoned)
          (else (or (t:thread-result o) (the-primordial-thread))))))     ; who has not been told is the first
;; Who is woken does not wait any more, also before it runs: `thread-state' tells that. All have the same priority here, so it is the first.
(define (woken! s)
  (let ((t (|##vector-ref| s 5))) (if t (begin (field! t 11 #f) (field! t 12 #f)))))
(define (first-of q) (if (pair? (car q)) (caar q) (let last ((l (cdr q))) (if (pair? (cdr l)) (last (cdr l)) (car l)))))
(define (condition-variable-signal! c)
  (check condition-variable? macro-type-condvar condition-variable-signal! c 1)
  (let ((q (|##vector-ref| c 1)))
    (if (not (t:%queue-empty? q)) (begin (woken! (first-of q)) (t:%notify-one! c))))
  (|##void|))
(define (condition-variable-broadcast! c)
  (check condition-variable? macro-type-condvar condition-variable-broadcast! c 1)
  (let ((q (queue-of c)))
    (if (not (t:%queue-empty? q)) (begin (for-each woken! (car q)) (for-each woken! (cdr q)) (t:%notify-all! c))))
  (|##void|))

;; ---- A queue is a pair: its last pair, and the list. The empty one is its own last pair.
(define (macro-make-fifo) (let ((f (cons '() '()))) (set-car! f f) f))
(define-same (macro-fifo-next cdr) (macro-fifo-next-set! set-cdr!) (macro-fifo-tail car) (macro-fifo-tail-set! set-car!) (macro-fifo-elem car) (macro-fifo-elem-set! set-car!)
  (macro-fifo->list cdr))
(define (macro-fifo-insert-at-tail! f x) (let ((p (list x))) (set-cdr! (car f) p) (set-car! f p)))

;; ---- Mailboxes. The cursor is the pair before the message that thread-mailbox-next has given, or #f.
(define-record-type mailbox (new-mailbox mutex condvar fifo cursor) macro-mailbox?
  (mutex macro-mailbox-mutex) (condvar macro-mailbox-condvar) (fifo macro-mailbox-fifo) (cursor macro-mailbox-cursor macro-mailbox-cursor-set!))
(define mailboxes-lock #f)                 ; made at the first use
(define (mailboxes-lock!) (or mailboxes-lock (begin (set! mailboxes-lock (t:new-mutex)) mailboxes-lock)))
(define-syntax mailbox-of (syntax-rules () ((_ t) (or (field t 6) (|##thread-mailbox-get!| t)))))     ; t: a thread
(define (|##thread-mailbox-get!| t)
  (or (macro-thread-mailbox t)
      (begin
        (t:mutex-lock! (mailboxes-lock!))
        (if (not (macro-thread-mailbox t)) (set-thread-mailbox! t (new-mailbox (make-mutex) (make-condition-variable) (macro-make-fifo) #f)))
        (t:mutex-unlock! (mailboxes-lock!))
        (macro-thread-mailbox t))))
(define (thread-send t message)
  (if (not (thread? t)) (raise-type-error 'THREAD thread-send (list t message) 1))
  (let ((m (mailbox-of t)))
    (lock-fast! (macro-mailbox-mutex m))
    (macro-fifo-insert-at-tail! (macro-mailbox-fifo m) message)
    (unlock-fast! (macro-mailbox-mutex m))
    (condition-variable-signal! (macro-mailbox-condvar m))))
(define (take-out! m before)              ; the message after this pair
  (let ((rest (cddr before)))
    (set-cdr! before rest)
    (if (null? rest) (set-car! (macro-mailbox-fifo m) before))
    (macro-mailbox-cursor-set! m #f)))
(define (next-message who take? l)        ; [timeout [value]]
  (let ((m (mailbox-of (current-thread))) (limit (and (pair? l) (limit-of (car l)))))
    (let loop ()
      (lock-fast! (macro-mailbox-mutex m))
      (let* ((cursor (macro-mailbox-cursor m)) (before (if cursor (cdr cursor) (macro-mailbox-fifo m))))
        (cond ((pair? (cdr before))
               (let ((message (cadr before)))
                 (if take? (take-out! m before) (macro-mailbox-cursor-set! m before))
                 (unlock-fast! (macro-mailbox-mutex m))
                 message))
              ((mutex-unlock! (macro-mailbox-mutex m) (macro-mailbox-condvar m) (and limit (new-time (s:time->seconds limit)))) (loop))
              ((and (pair? l) (pair? (cdr l)) (not (absent? (cadr l)))) (cadr l))
              (else (raise (make-gambit-exception 'mailbox-receive-timeout-exception 'procedure who 'arguments l))))))))
(define thread-receive (case-lambda (() (next-message thread-receive #t '())) (l (next-message thread-receive #t l))))
(define (thread-mailbox-next . l) (next-message thread-mailbox-next #f l))
(define (thread-mailbox-rewind) (macro-mailbox-cursor-set! (|##thread-mailbox-get!| (current-thread)) #f) (|##void|))
(define (thread-mailbox-extract-and-rewind)
  (let ((m (|##thread-mailbox-get!| (current-thread))))
    (mutex-lock! (macro-mailbox-mutex m))
    (if (macro-mailbox-cursor m) (take-out! m (macro-mailbox-cursor m)))
    (mutex-unlock! (macro-mailbox-mutex m))
    (|##void|)))
(define-same (|##thread-send| thread-send) (|##seconds->time| seconds->time) (|##thread-interrupt!| thread-interrupt!) (|##thread-sleep!| thread-sleep!) (|##thread-start!| thread-start!)
  (|##thread-join!| thread-join!) (|##thread-terminate!| thread-terminate!) (|##thread-state| thread-state) (|##mutex-state| mutex-state) (|##current-thread| current-thread)
  (|##time?| time?) (|##current-time| current-time) (|##time->seconds| time->seconds) (|##make-thread| make-thread) (|##make-mutex| make-mutex) (|##timeout->time| timeout->time))
