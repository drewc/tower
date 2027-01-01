;;; body.scm -- what is measured about threads: see README.md. The same text for Tower and Gambit; tower.scm and gambit.scm
;;; say what start, finish, pass, nap, now, post... are there. Go's version is go.go.
;;;
;;;     program measurement argument ...      prints lines: what, number, unit

(define (times n f) (let loop ((i 0)) (if (< i n) (begin (f i) (loop (+ i 1))))))
(define (list-of n f) (let loop ((i (- n 1)) (l '())) (if (< i 0) l (loop (- i 1) (cons (f i) l)))))
(define (say what x unit)
  (display what) (display "|") (display (if (exact? x) x (/ (round (* 1000. x)) 1000.))) (display "|") (display unit) (newline))
(define (cost what n thunk)             ; of one of n
  (let ((start (now))) (thunk) (say what (/ (* 1e9 (- (now) start)) n) "ns")))

(define (fib n) (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))
(define (memory)                        ; kilobytes that the process has in memory
  (let* ((p (open-input-file "/proc/self/statm")) (all (read p)) (resident (read p)))
    (close-input-port p) (* 4 resident)))

;; Sorted by merging: neither has a sort in its standard library.
(define (sorted l)
  (define (merge a b)
    (let loop ((a a) (b b) (r '()))
      (cond ((null? a) (append (reverse r) b)) ((null? b) (append (reverse r) a))
            ((<= (car a) (car b)) (loop (cdr a) b (cons (car a) r)))
            (else (loop a (cdr b) (cons (car b) r))))))
  (let ((n (length l)))
    (if (< n 2) l
        (let loop ((i 0) (a '()) (l l))
          (if (< i (quotient n 2)) (loop (+ i 1) (cons (car l) a) (cdr l)) (merge (sorted a) (sorted l)))))))
(define (delays what l)                 ; l: seconds
  (let* ((v (list->vector (sorted l))) (n (vector-length v)))
    (define (at q) (* 1e6 (vector-ref v (min (- n 1) (exact (floor (* q n)))))))
    (say (string-append what ", median") (at .5) "us")
    (say (string-append what ", 99%") (at .99) "us")
    (say (string-append what ", worst") (at 1) "us")))

;; Threads that compute until told to stop, and count what they have done; one unit is some microseconds.
(define go-on? #t)
(define (compute) (let loop ((n 0)) (if go-on? (begin (fib 12) (loop (+ n 1))) n)))
(define (shares what l)                 ; l: what equal threads have got
  (let ((mean (/ (apply + l) (length l))))
    (say (string-append what ", least") (/ (* 100. (apply min l)) mean) "%")
    (say (string-append what ", most") (/ (* 100. (apply max l)) mean) "%")))

(define (measure what cores)
  (case what
    ;; ---- Costs
    ((create) (cost "create and join" 200000 (lambda () (times 200000 (lambda (i) (finish (start (lambda () i))))))))
    ((yield)
     (cost "yield, two threads" 1000000
       (lambda ()
         (let ((l (list-of 2 (lambda (i) (start (lambda () (times 500000 (lambda (i) (pass)))))))))
           (for-each finish l)))))
    ((mutex)
     (let ((m (new-lock)))
       (cost "mutex, lock and unlock" 5000000 (lambda () (times 5000000 (lambda (i) (lock! m) (unlock! m)))))))
    ((contended)                        ; 4 threads, a short section, some work outside
     (let ((m (new-lock)) (count 0))
       (cost "mutex, 4 threads want it" 400000
         (lambda ()
           (for-each finish
             (list-of 4 (lambda (i) (start (lambda () (times 100000 (lambda (i) (lock! m) (set! count (+ count 1)) (unlock! m) (fib 5))))))))))
       (if (not (= count 400000)) (error "a mutex does not exclude" count))))
    ((hand-over)                        ; each has to wait for the other, always
     (let ((m (new-lock)) (room (new-condition)) (turn 0))
       (define (play me)
         (times 200000 (lambda (i)
                         (lock! m)
                         (let loop () (if (not (= turn me)) (begin (wait-for room m) (loop))))
                         (set! turn (- 1 turn))
                         (signal! room)
                         (unlock! m))))
       (cost "condition variable, there and back" 200000
         (lambda () (for-each finish (list-of 2 (lambda (i) (start (lambda () (play i))))))))))
    ((ping-pong)
     (let ((there (new-post 0)) (back (new-post 0)))
       (cost "message, there and back" 200000
         (lambda ()
           (let ((t (start (lambda () (times 200000 (lambda (i) (put! back (get! there))))))))
             (times 200000 (lambda (i) (put! there i) (get! back)))
             (finish t))))))
    ((consumers)
     (let ((p (new-post 100)))
       (cost "one producer, 4 consumers, room for 100" 400000
         (lambda ()
           (let ((l (list-of 4 (lambda (i) (start (lambda () (times 100000 (lambda (i) (get! p)))))))))
             (times 400000 (lambda (i) (put! p i)))
             (for-each finish l))))))
    ((sleepers)                         ; the runner measures the CPU time
     (let* ((n 100000) (begin-at (+ 1.5 (now)))
            (l (list-of n (lambda (i)
                            (start (lambda ()
                                     (let ((until (+ begin-at (/ (modulo (* i 7919) n) (exact->inexact n)))))
                                       (nap (- until (now)))
                                       (- (now) until)))))))
            (late (map finish l)))
       (delays "100000 sleepers, too late" late)))
    ((memory)
     (let* ((n 100000) (before (memory)) (m (new-lock)) (room (new-condition)) (waiting 0)
            (l (list-of n (lambda (i)
                            (start (lambda ()
                                     (lock! m)
                                     (set! waiting (+ waiting 1))
                                     (wait-for room m)))))))
       (let loop () (if (< waiting n) (begin (nap .01) (loop))))
       (collect!)
       (say "memory of a waiting thread" (quotient (* 1024 (- (memory) before)) n) "bytes")))      ; they wait for ever
    ((speed)                            ; the runner compares the numbers of cores
     (let ((start-time (now)))
       (for-each finish (list-of 256 (lambda (i) (start (lambda () (fib 27))))))
       (say "256 times fib 27" (* 1000 (- (now) start-time)) "ms")))
    ((fork)                             ; a tree of threads, each with little to do
     (cost "tree of 2^17 threads, each some 5 us" 131071
       (lambda () (let grow ((d 16)) (if (= d 0) (fib 12) (let ((t (start (lambda () (grow (- d 1)))))) (fib 12) (grow (- d 1)) (finish t)))))))
    ;; ---- Many threads, and those that wait
    ((many million)                     ; more than fit into the cache; all are started, then all joined
     (let ((n (if (eq? what 'many) 100000 1000000)))
       (cost (if (eq? what 'many) "start 10^5, then join them" "start 10^6, then join them") n
         (lambda () (for-each finish (list-of n (lambda (i) (start (lambda () i)))))))))
    ((running)                          ; who joins has to wait, always
     (cost "join a thread that still runs" 200000
       (lambda () (times 200000 (lambda (i) (finish (start (lambda () (pass) (pass) i))))))))
    ((herd throng)                      ; the stacks of 10^5 threads do not fit into the cache
     (let* ((n (if (eq? what 'herd) 1000 100000)) (turns (quotient 1000000 n)))
       (cost (if (eq? what 'herd) "yield, 1000 threads" "yield, 10^5 threads") 1000000
         (lambda () (for-each finish (list-of n (lambda (i) (start (lambda () (times turns (lambda (i) (pass))))))))))))
    ((deep)                             ; who yields is 1000 calls deep, and returns from 10 of them each time
     (cost "yield with a deep stack" 400000
       (lambda ()
         (define (down n) (if (= n 0) (begin (times 200000 (lambda (i) (climb 10))) 0) (+ 1 (down (- n 1)))))
         (define (climb n) (if (= n 0) (begin (pass) 0) (+ 1 (climb (- n 1)))))
         (for-each finish (list-of 2 (lambda (i) (start (lambda () (down 1000)))))))))
    ((ring)                             ; 1000 threads, each passes on what it gets to the next
     (let* ((n 1000) (posts (list->vector (list-of n (lambda (i) (new-post 0))))))
       (cost "a ring of 1000 threads, each step" 1000000
         (lambda ()
           (let ((l (list-of n (lambda (i)
                      (start (lambda ()
                        (times 1000 (lambda (j) (let ((x (get! (vector-ref posts i))))
                          (if (< x 999999) (put! (vector-ref posts (modulo (+ i 1) n)) (+ x 1))))))))))))
             (put! (vector-ref posts 0) 0)
             (for-each finish l))))))
    ((mail)                             ; thread-send and thread-receive, there and back
     (cost "mailboxes, there and back" 200000
       (lambda ()
         (let* ((me (current-thread))
                (t (start (lambda () (times 200000 (lambda (i) (send-to! me (receive!))))))))
           (times 200000 (lambda (i) (send-to! t i) (receive!)))
           (finish t)))))
    ((flood)                            ; messages that wait
     (cost "10^6 messages to one mailbox, then receive them" 1000000
       (lambda () (let ((me (current-thread))) (times 1000000 (lambda (i) (send-to! me i))) (times 1000000 (lambda (i) (receive!)))))))
    ((limits)                           ; with a time limit that is never reached; and one that is over at once
     (let ((m (new-lock)))
       (cost "mutex, with a time limit" 1000000 (lambda () (times 1000000 (lambda (i) (lock-within! m 10) (unlock! m)))))
       (cost "receive, nothing there, limit 0" 1000000 (lambda () (times 1000000 (lambda (i) (receive-within! 0))))))
     (let ((t #f) (me (current-thread)))
       (cost "mailboxes, there and back, with a time limit" 200000
         (lambda ()
           (set! t (start (lambda () (times 200000 (lambda (i) (send-to! me (receive-within! 10)))))))
           (times 200000 (lambda (i) (send-to! t i) (receive-within! 10)))
           (finish t)))))
    ((naps)                             ; many short ones
     (cost "10^4 threads sleep 10 times for no time" 100000
       (lambda () (for-each finish (list-of 10000 (lambda (i) (start (lambda () (times 10 (lambda (j) (nap 0)))))))))))
    ((crowded)                          ; 1000 threads want one mutex, whose owner yields
     (let ((m (new-lock)) (count 0))
       (cost "mutex, 1000 threads wait for it" 200000
         (lambda ()
           (for-each finish (list-of 1000 (lambda (i) (start (lambda () (times 200 (lambda (j) (lock! m) (set! count (+ count 1)) (pass) (unlock! m))))))))))
       (if (not (= count 200000)) (error "a mutex does not exclude" count))))
    ((broadcast)                        ; 1000 threads wait for each round
     (let ((m (new-lock)) (room (new-condition)) (round 0) (here 0) (n 1000))
       (cost "1000 threads meet, each arrival" 200000
         (lambda ()
           (for-each finish
             (list-of n (lambda (i)
               (start (lambda ()
                 (times 200 (lambda (j)
                   (lock! m)
                   (set! here (+ here 1))
                   (if (= here n) (begin (set! here 0) (set! round (+ round 1)) (signal-all! room))
                       (let loop () (if (= round j) (begin (wait-for room m) (loop)))))
                   (unlock! m))))))))))))
    ;; ---- Delays, while 2 times as many threads as processors compute
    ((wake)
     (let ((l (list-of (* 2 cores) (lambda (i) (start compute)))))
       (nap .1)
       (delays "wake every ms, others compute"
         (let loop ((i 0) (late '()))
           (if (= i 500) late
               (let ((until (+ (now) .001))) (nap .001) (loop (+ i 1) (cons (- (now) until) late))))))
       (set! go-on? #f)
       (for-each finish l)))
    ((answer)                           ; a client asks every ms; the time until it has the answer
     (let ((l (list-of (* 2 cores) (lambda (i) (start compute)))) (ask (new-post 0)) (answer (new-post 0)))
       (let ((server (start (lambda () (times 500 (lambda (i) (put! answer (get! ask))))))))
         (nap .1)
         (delays "answer, others compute"
           (let loop ((i 0) (late '()))
             (if (= i 500) late
                 (begin (nap .001) (let ((start (now))) (put! ask i) (get! answer) (loop (+ i 1) (cons (- (now) start) late)))))))
         (set! go-on? #f)
         (finish server)
         (for-each finish l))))
    ;; ---- Fairness
    ((equal)                            ; a third more threads than processors, or the like
     (let ((l (list-of (+ cores 1 (quotient cores 3)) (lambda (i) (start compute)))))
       (nap 2) (set! go-on? #f)
       (shares "equal threads that compute" (map finish l))))
    ((mixed)                            ; as many that compute as that yield all the time; alone: how much do they do without those?
     (let* ((alone (let ((l (list-of cores (lambda (i) (start compute))))) (nap .5) (set! go-on? #f) (apply + (map finish l))))
            (count (lambda () (let loop ((n 0)) (if go-on? (begin (pass) (loop (+ n 1))) n))))
            (l (begin (set! go-on? #t) (list-of cores (lambda (i) (start compute)))))
            (l2 (list-of cores (lambda (i) (start count)))))
       (nap 1.5) (set! go-on? #f)
       (say "computing beside as many that yield, share" (/ (* 100. (apply + (map finish l))) (* 3 alone)) "%")
       (say "yields beside as many that compute" (/ (apply + (map finish l2)) 1.5 cores) "per second")))
    ((crowd)                            ; more threads than any queue has room for; all yield
     (let* ((n 3000) (counts (make-vector n 0)) (count (lambda (i) (let loop () (if go-on? (begin (vector-set! counts i (+ 1 (vector-ref counts i))) (pass) (loop))))))
            (l (list-of n (lambda (i) (start (lambda () (count i)))))))
       (nap 2) (set! go-on? #f)
       (for-each finish l)
       (shares "3000 threads that yield" (vector->list counts))))
    (else (error "measure what?" what))))
(let ((l (cdr (command-line)))) (measure (string->symbol (car l)) (string->number (cadr l))))
