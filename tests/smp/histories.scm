;; What threads did to a shared object, with the times, must have an explanation: an order in which each operation happens at once, somewhere
;; between its call and its return, and gives what it gave (Herlihy and Wing, Linearizability, 1990). Many short histories, of all operations
;; on channels, mailboxes, mutexes, conditions and compare-and-swap, are recorded and then checked, by trying the orders
;; (Wing and Gong, Testing and verifying concurrent objects, 1993), with a memory of what was tried before (Lowe, 2017).
;;
;; This is stronger than to count what has arrived: that a value came out of a channel in the wrong order, or that a
;; receiver was told that nothing is there when there was something all the time, shows only here.
;;
;; The times are those of the clock, and not of a counter that all threads change: that would order what it is to test.
(include "common.scm")

;; An operation that has ended: name, argument, result, when it began, when it was over.
(define-record op name argument result from to)
(define (record name argument thunk)
  (let* ((from (%clock)) (result (thunk))) (make-op name argument result from (%clock))))

;; (step state op) -> list of the states after op, if it can give this result in this state; else ().
(define (explained? history initial step)
  (let* ((ops (list->vector history)) (n (vector-length ops)) (seen (make-table)) (all (- (expt 2 n) 1)))
    (define (done? set i) (= 1 (remainder (quotient set (expt 2 i)) 2)))
    ;; Can i be the next? Not if another one, which is still to come, was over before i began.
    (define (possible? set i)
      (let loop ((j 0))
        (or (= j n) (and (or (done? set j) (>= (op-to (vector-ref ops j)) (op-from (vector-ref ops i)))) (loop (+ j 1))))))
    (let try-from ((set 0) (state initial))
      (or (= set all)
          (let ((key (cons set state)))
            (and (not (table-has? seen key))
                 (begin
                   (table-set! seen key #t)
                   (let loop ((i 0))
                     (and (< i n)
                          (or (and (not (done? set i)) (possible? set i)
                                   (any (lambda (next) (try-from (+ set (expt 2 i)) next)) (step state (vector-ref ops i))))
                              (loop (+ i 1))))))))))))

(define (show-history l)
  (let ((start (fold-left min (op-from (car l)) (map op-from l))))
    (map (lambda (o) (list (op-name o) (op-argument o) '-> (op-result o) (- (op-from o) start) '- (- (op-to o) start))) l)))

;; rounds times: (new) makes an object; threads threads do (one object random number) operations times each; -> an operation.
;; An operation is an op, or a list of them.
;; They begin at the same time, as nearly as possible: those that are ready wait for the last one, turning.
(define (explore name rounds threads operations new one initial step)
  (let loop ((round 0))
    (if (= round rounds)
        (check name 'explained 'explained)
        (let* ((object (new)) (here (make-cell 0))
               (l (all-of threads
                    (lambda (t)
                      (let ((random (new-random (+ (* round 64) t))))
                        (add! here 1)
                        (let wait ((i 0)) (if (< (add! here 0) threads) (begin (if (= 0 (remainder i 100)) (thread-yield)) (wait (+ i 1)))))
                        (let more ((i 0) (l '()))
                          (if (= i operations) (reverse l)
                              (begin (if (= 0 (random 3)) (work (random 200)))
                                     (let ((o (one object random (+ (* t 100) i)))) (more (+ i 1) (if (pair? o) (append (reverse o) l) (cons o l)))))))))))
               (history (apply append l)))
          (if (explained? history initial step) (loop (+ round 1))
              (check (string-append name ", round " (number->string round)) (show-history history) 'explained))))))

;; ---- Channels: a queue with room for so many

(define (channel-step capacity)
  (lambda (state o)                     ; state: the values, the first of them first
    (case (op-name o)
      ((send) (if (op-result o)
                  (if (< (length state) capacity) (list (append state (list (op-argument o)))) '())
                  (if (>= (length state) capacity) (list state) '())))
      ((receive) (if (eq? (op-result o) 'nothing)
                     (if (null? state) (list state) '())
                     (if (and (pair? state) (equal? (car state) (op-result o))) (list (cdr state)) '()))))))

;; Without waiting, or for a moment only: so every round ends, whatever they do.
(define (channel-operation c random value)
  (let ((limit (if (= 0 (random 2)) 0 1e-5)))
    (case (random 5)
      ((0 1) (record 'send value (lambda () (channel-send! c value limit))))
      ((2) (record 'send value (lambda () (select ((send c value) #t) ((timeout limit) #f)))))
      ((3) (record 'receive #f (lambda () (select ((receive x c) x) ((timeout limit) 'nothing)))))
      (else (record 'receive #f (lambda () (channel-receive! c limit 'nothing)))))))

(for-each (lambda (capacity)
            (explore (string-append "channel with room for " (number->string capacity)) (* 300 scale) 4 4
                     (lambda () (new-channel capacity)) channel-operation '() (channel-step capacity)))
          '(1 2 5))

;; Without room, a sender and a receiver meet, so a value that was sent is received at a time when both were there. A pair of operations is
;; one step: here we only demand that both intervals have a time in common, that nothing is lost, and nothing comes twice.
(let loop ((round 0))
  (define (overlap? a b) (and (<= (op-from a) (op-to b)) (<= (op-from b) (op-to a))))
  (if (= round (* 300 scale)) (check "channel without room" 'explained 'explained)
      (let* ((c (new-channel 0))
             (l (apply append (all-of 4 (lambda (t) (let ((random (new-random (+ (* 64 round) t))))
                                                      (map (lambda (i) (channel-operation c random (+ (* 100 t) i))) (iota 6)))))))
             (sent (filter (lambda (o) (and (eq? (op-name o) 'send) (op-result o))) l))
             (received (filter (lambda (o) (and (eq? (op-name o) 'receive) (not (eq? (op-result o) 'nothing)))) l)))
        (if (and (= (length sent) (length received))
                 (every (lambda (r) (let ((s (filter (lambda (s) (eqv? (op-argument s) (op-result r))) sent)))
                                      (and (= (length s) 1) (overlap? (car s) r)))) received)
                 (every (lambda (s) (= 1 (length (filter (lambda (r) (eqv? (op-argument s) (op-result r))) received)))) sent))
            (loop (+ round 1))
            (check (string-append "channel without room, round " (number->string round)) (show-history l) 'explained)))))

;; ---- A mailbox: a queue that never is full; only its thread receives

(let loop ((round 0))
  (if (= round (* 300 scale)) (check "mailbox" 'explained 'explained)
      (let* ((me (current-thread))
             (others (map (lambda (t) (spawn (lambda () (map (lambda (i) (record 'send (+ (* 100 t) i) (lambda () (thread-send me (+ (* 100 t) i)) #t))) (iota 4)))))
                          (iota 3)))
             (ours (map (lambda (i) (record 'receive #f (lambda () (thread-receive (if (= 0 (remainder i 3)) 1e-5 0) 'nothing)))) (iota 6)))
             (l (append (apply append (map thread-join others)) ours))
             ;; What is left comes out now: this is part of the history.
             (rest (let more ((l '())) (let ((o (record 'receive #f (lambda () (thread-receive 0 'nothing)))))
                                         (if (eq? (op-result o) 'nothing) (reverse (cons o l)) (more (cons o l)))))))
        (if (explained? (append l rest) '() (channel-step 1000000)) (loop (+ round 1))
            (check (string-append "mailbox, round " (number->string round)) (show-history (append l rest)) 'explained)))))

;; ---- A mutex: free or not; and a register that it protects

(explore "mutex" (* 300 scale) 4 3
  new-mutex
  ;; That a try fails needs somebody who has it at that time: also with a limit, as the last look comes after it.
  (lambda (m random i)
    (let* ((limit (case (random 3) ((0) 0) ((1) 1e-5) (else 1))) (lock (record 'lock i (lambda () (mutex-lock! m limit)))))
      (if (op-result lock)
          (begin (work (random 100)) (list lock (record 'unlock i (lambda () (mutex-unlock! m) #t))))
          lock)))
  'free
  (lambda (state o)
    (cond ((eq? (op-name o) 'unlock) (if (eq? state 'locked) '(free) '()))
          ((op-result o) (if (eq? state 'free) '(locked) '()))
          (else (if (eq? state 'locked) '(locked) '())))))

(let ((m (new-mutex)) (inside 0) (wrong (make-cell 0)))         ; never two; and what the last one wrote is seen by the next one
  (define count (vector 0 '() 0.))
  (all-of 16 (lambda (t)
               (let ((random (new-random t)))
                 (times (* 3000 scale)
                   (lambda (i)
                     (if (or (> (random 4) 0) (not (mutex-lock! m (if (= 0 (random 2)) 0 1e-6)))) (mutex-lock! m))
                     (if (not (= inside 0)) (add! wrong 1))
                     (set! inside 1)
                     (if (not (= (vector-ref count 0) (length (vector-ref count 1)) (vector-ref count 2))) (add! wrong 1))
                     (vector-set! count 0 (+ (vector-ref count 0) 1))
                     (vector-set! count 1 (if (= 0 (remainder (vector-ref count 0) 50)) '() (cons i (vector-ref count 1))))
                     (if (null? (vector-ref count 1)) (vector-set! count 0 0))
                     (vector-set! count 2 (exact->inexact (vector-ref count 0)))
                     (if (= 0 (random 100)) (thread-yield))
                     (set! inside 0)
                     (mutex-unlock! m))))))
  (check "mutex: one at a time, and sees what the last one did" (cell-value wrong) 0))

;; ---- Compare-and-swap, reading and writing of a field

(explore "field of a record" (* 500 scale) 4 5
  (lambda () (make-cell 0))
  (lambda (c random i)
    (let ((old (random 3)) (new (random 3)))
      ;; An operation is over when the others can see it, not when its processor has gone on: on ARM a store may still wait
      ;; there when the clock is read. So a fence before the end, and before the beginning, too.
      (define (fenced thunk) (lambda () (%in-order!) (let ((result (thunk))) (%in-order!) result)))
      (case (random 4)
        ((0) (record 'write new (fenced (lambda () (set-cell-value! c new)))))
        ((1 2) (record 'cas (cons old new) (fenced (lambda () (%record-cas! c 1 old new)))))
        (else (record 'read #f (fenced (lambda () (cell-value c))))))))
  0
  (lambda (state o)
    (case (op-name o)
      ((write) (list (op-argument o)))
      ((read) (if (eqv? state (op-result o)) (list state) '()))
      (else (if (eqv? state (car (op-argument o)))
                (if (op-result o) (list (cdr (op-argument o))) '())
                (if (op-result o) '() (list state)))))))

(finish-checks "histories")
