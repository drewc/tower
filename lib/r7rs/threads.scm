;;; threads.scm -- (tower threads): the threads of the core for R7RS programs.
;;;
;;; Channels, mutexes and conditions are those of lib/threads.scm, as they are.
;;; What differs is what surrounds the body of a thread: exceptions, dynamic-wind
;;; and numbers are those of R7RS.

;; A thread inherits parameters, among them the current ports. It is not inside of
;; the calls to dynamic-wind that its parent is in: to leave those is up to the
;; parent. An exception that nobody handles leaves its own, and ends it.
(define (r7:spawn thunk . name) (%r7-spawn thunk name %report-failure))
(define (%r7-spawn thunk name report) (let ((t (%r7-thread thunk name report))) (%ready! t) t))
(define (%r7-new-thread thunk name)     ; it begins with `%begin-thread!'
  (let ((t (%r7-thread thunk name %report-failure))) (set-thread-pending! t 'new) t))
(define (%r7-thread thunk name report)
  (%with-binding #t '()                 ; the key of the winds, see control.scm
    (lambda ()
      (let ((outside (%dynamic)))
        (%new-thread thunk name
          (lambda ()
            (%rewind! (%winds) '())     ; an `after' that fails has been taken off already
            ;; The handlers of this thread, not those of its parent.
            (let ((handlers (%handlers)))
              (%set-dynamic! (cons (cons 'handlers handlers) outside))))
          report)))))

(define (%report-failure t x)
  (r7:write-string (utf8->text (string-append (%failure-title t) (%exception->string x) "\n"
                                              (%frames->string (%without-threads (%without-control (call/cc error-frames))))))
                   (r7:current-error-port)))

;; Time limits: seconds can be any real number here.
(define (%limit l) (if (and (pair? l) (car l)) (%from-now (r7:inexact (car l))) #f))
(define (%otherwise l) (if (and (pair? l) (pair? (cdr l))) (cadr l) #f))

(define (r7:thread-join t . limit)
  (cond ((not (%wait-for-end t (%limit limit))) (%otherwise limit))
        ((thread-ok? t) (thread-result t))
        ((eq? (thread-result t) %terminated) (r7:error "thread-join: it has been ended by thread-terminate!:" t))
        (else (%with-binding 'failed-thread t (lambda () (r7:raise (thread-result t)))))))
(define (r7:touch t . limit) (if (null? limit) (r7:thread-join t) (apply r7:thread-join t limit)))

(define (r7:mutex-lock! m . limit)
  (cond ((null? limit) (%lock! m)) ((%record-word-cas! m 1 #f (or (%thread) #t)) #t) (else (%lock-until! m (%limit limit)))))
(define (r7:channel-send! c x . limit)
  (cond ((null? limit) (%send! c x)) ((%try-send c x) #t) (else (%send-until! c x (%limit limit)))))
(define (r7:channel-receive! c . limit)
  (cond ((null? limit) (%receive! c)) ((%try-receive c (current-thread)) (%received (current-thread)))
        (else (%receive-until! c (%limit limit) (%otherwise limit)))))

;; f is applied like by `map', each time in a thread of its own. An error is reported, or handled,
;; only here: see `%spawn-helper'.
(define (r7:parallel-map f . lists)
  (map r7:thread-join
       (apply map (lambda args (%r7-spawn (lambda () (apply f args)) '() %keep-failure)) lists)))

(define (r7:sleep seconds) (sleep (r7:inexact seconds)))

;; Unlocks also when the thunk is left by an exception or a continuation, and locks again
;; when a continuation enters it again. An interruption may raise an exception anywhere in
;; here: so we lock and unlock inside of what is a call to dynamic-wind (see control.scm), and
;; `after' looks at what is left to do. The first time, `before' has nothing to do.
(define (%call-with-mutex m thunk)
  (let ((%entered #f) (%outside (%dynamic)))
    (%set-dynamic! (%inside (cons (vector (lambda () (if %entered (%keep! m))) (lambda () (%release! m)) %outside) (%winds))))
    (%lock! m)
    (set! %entered #t)
    (let ((result (thunk)))
      (mutex-unlock! m)
      (%set-dynamic! %outside)
      result)))

;; The mutex is not ours while we wait. Whoever makes us leave from here, by an exception
;; or a continuation, will find it locked, as those inside of `with-mutex' expect.
(define (r7:wait-in! room m . limit)
  (if (null? limit)
      (r7:dynamic-wind (lambda () #f) (lambda () (%wait-in! room m)) (lambda () (%keep! m)))
      (let ((until (%limit limit)))
        (r7:dynamic-wind (lambda () #f) (lambda () (if until (%wait-in-until! room m until) (%wait-in! room m))) (lambda () (%keep! m))))))

(define (r7:thread-receive . limit) (apply r7:channel-receive! (%mail (current-thread)) limit))
