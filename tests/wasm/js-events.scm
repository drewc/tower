;;; Later calls of procedures that nothing else holds, and of released ones. run.sh runs this with node --expose-gc, so that
;;; functions are collected while their calls wait. What this prints is in js-events.out.
(define-host (one-shot (f (function (int) void)) (n int)) void (js "setTimeout(() => { f(n); f = null; globalThis.gc?.(); }, 1);"))
(define-host (collect) void (js "globalThis.gc?.();"))
(define-host (held) int (js "globalThis.towerFunctions()"))
(define-host (ask-later (f (function (int) int))) void (js "setTimeout(() => { globalThis.answer = f(1); globalThis.queued = true; }, 1);"))
(define-host (queued?) bool (js "globalThis.queued === true"))
(define-host (answer) (promise string) (js "return globalThis.answer.then(v => 'got ' + v, e => e.message);"))
(define-host (keep-a (f (function (int) void))) void (js "globalThis.a = f;"))
(define-host (keep-b (f (function (int) int))) void (js "globalThis.b = f;"))
(define-host (call-both) string calls-back (js "return [globalThis.a, globalThis.b].map(f => { try { f(1); return 'ran'; } catch (e) { return e.message; } }).join('; ');"))

(define (show . l) (for-each (lambda (x) (write x) (display " ")) l) (newline))

;; Many, while another thread is busy: the one that takes the events gets its turn late
(define got 0)
(define sum 0)
(define busy (spawn (lambda () (let spin () (if (< got 200) (spin))))))
(do ((i 0 (+ i 1))) ((= i 200))
  (one-shot (lambda (n) (set! got (+ got 1)) (set! sum (+ sum n i))) i))
(thread-join busy)
(show got sum)
(do ((i 0 (+ i 1))) ((or (= i 100) (< (held) 20))) (collect) (sleep 0.01))
(show (< (held) 20))

;; A promise is settled while the only thread that is ready keeps busy
(define-host (soon) (promise int) (js "await new Promise(done => setTimeout(done, 1)); return 7;"))
(define seven #f)
(spawn (lambda () (set! seven (soon))))
(let spin () (if (not seven) (spin)))
(show seven)

;; And while one, then two threads, do nothing but give way
(define (yielding n)
  (define there #f)
  (spawn (lambda () (set! there (soon))))
  (for-each thread-join
            (map (lambda (i) (spawn (lambda () (let again () (if (not there) (begin (thread-yield) (again)))))))
                 (iota n)))
  there)
(show (yielding 1) (yielding 2))

;; Released while its call waits: the promise is rejected
(define (handler n) (* n 2))
(ask-later handler)
(let spin () (if (not (queued?)) (spin)))
(host-release! handler)
(show (answer))

;; Released: under every signature it was given with
(define (both n) n)
(keep-a both)
(keep-b both)
(host-release! both)
(show (call-both))
(exit 0)
