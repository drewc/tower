;;; (function (T ...) R sync): a function of JavaScript that answers at once, during a call and also when the program is not in one.
;;; JavaScript keeps them and calls them in timers, when the program has returned. What this prints is in js-sync.out.
(define-host (keep (name string) (f (function (int) int sync))) void (js "(globalThis.kept ||= {})[name] = f;"))
(define-host (keep-text (f (function (string) string sync))) void (js "globalThis.text = f;"))
(define-host (keep-void (name string) (f (function () void sync))) void (js "(globalThis.kept ||= {})[name] = f;"))
(define-host (keep-compare (f (function (int int) int sync))) void (js "globalThis.compare = f;"))
(define-host (keep-event (f (function (int) int))) void (js "globalThis.later = f;"))
(define-host (keep-deep (f (function (int) int sync))) void (js "globalThis.deep = f;"))
(define-host (forget-host (name string)) void (js "delete globalThis.kept[name];"))
(define-host (call-kept (name string) (n int)) int calls-back (js "globalThis.kept[name](n)"))
(define-host (same (f (function (int) int sync)) (g (function (int) int))) bool (js "f === g"))
;; What JavaScript does on its own turn: the program waits for the promise, so it is not in a call then
(define-host (turn (code string)) (promise string)
  (js "await new Promise(ok => setTimeout(ok, 1)); const out = []; const log = x => out.push(String(x));
       const fails = f => { try { return 'value ' + f(); } catch (e) { return e.message.split('\\n')[0]; } };
       await new Function('log', 'fails', 'return (async () => {' + code + '})()')(log, fails); return out.join(' | ');"))

(define (show . l) (for-each (lambda (x) (write x) (display " ")) l) (newline) (flush-output stdout))
(define depth (make-parameter 'outer))
(define count 0)
(keep "double" (lambda (n) (set! count (+ count 1)) (* 2 n)))
(show (turn "log(kept.double(21)); log(kept.double(1) + kept.double(2));"))
(show count)
(keep-text (lambda (s) (string-append s "? " (symbol->string (depth)) " " (symbol->string (thread-name (current-thread))))))
;; Written, but not yet flushed, when it is entered, with the thread that flushes waiting already: the port is not left claimed
(display "buffered: ")
(show (turn "log(text('héllo'));"))
(keep-compare (lambda (a b) (- a b)))
(show (turn "log([3, 1, 2, 9, 4].sort(compare).join(' '));"))
;; Errors are thrown in JavaScript, and the program goes on
(keep "fail" (lambda (n) (error "no" n)))
(keep "raise" (lambda (n) (raise 'boom)))
(show (turn "log(fails(() => kept.fail(1))); log(fails(() => kept.raise(1))); log(kept.double(4));"))
(keep "try" (lambda (n) (try (lambda () (error "caught" n)) (lambda (c) (car (condition-irritants c))))))
(show (turn "log(kept.try(5));"))
;; Waiting is an error
(define channel (new-channel))
(define mutex (new-mutex))
(define holder (spawn (lambda () (mutex-lock! mutex) (channel-receive! channel) (mutex-unlock! mutex) 'done)))
(sleep 0.001)
(keep "sleep" (lambda (n) (sleep 0.01) n))
(keep "receive" (lambda (n) (channel-receive! (new-channel)) n))
(keep "lock" (lambda (n) (mutex-lock! mutex) n))
(keep "join" (lambda (n) (thread-join holder) n))
(keep "yield" (lambda (n) (thread-yield) n))
(show (turn "for (const name of ['sleep', 'receive', 'lock', 'join', 'yield']) log(fails(() => kept[name](3)));"))
;; A free mutex can be taken
(define free (new-mutex))
(keep "free" (lambda (n) (mutex-lock! free) (mutex-unlock! free) n))
(show (turn "log(kept.free(1) + kept.free(1));"))
;; Threads that it makes or wakes run at the next turn, not inside
(define ran '())
(keep "start" (lambda (n) (spawn (lambda () (set! ran (cons n ran)))) (length ran)))
(show (turn "log(kept.start(1)); log(kept.start(2));"))
(show (reverse ran))
(keep "wake" (lambda (n) (channel-send! channel n) n))
(show (turn "log(kept.wake(7));"))
(show (thread-join holder))
;; Nested: JavaScript calls us, we call it, it calls us
(keep "inner" (lambda (n) (+ n 1)))
(keep "outer" (lambda (n) (* 10 (call-kept "inner" n))))
(show (turn "log(kept.outer(1));"))
(keep-deep (lambda (n) (if (= n 0) 0 (+ 1 (call-kept "again" (- n 1))))))
(keep "again" (lambda (n) (if (= n 0) 0 (+ 1 (call-kept "again" (- n 1))))))
(show (turn "log(deep(50));"))
;; Collections while we are entered this way: what the program holds moves
(define (build n) (if (= n 0) '() (cons (make-string 100 97) (build (- n 1)))))
(define held (build 100))
(keep "build" (lambda (n) (let loop ((i 0) (total 0)) (if (= i n) total (loop (+ i 1) (+ total (length (build 10000))))))))
(show (turn "log(kept.build(200)); log(kept.build(100)); log(kept.double(8));"))
(show (length held) (length (build 1000)))
;; During a call it is the same as a function without sync, and it is another function
(define (inc n) (+ n 1))
(keep "during" inc)
(show (call-kept "during" 1) (same inc inc))
;; And an event is as before: a promise, in a thread that may wait
(keep-event (lambda (n) (sleep 0.001) (* n n)))
(show (turn "const p = later(6); log(typeof p.then); log(await p);"))
;; Time per call
(keep "one" (lambda (n) n))
(show (turn "let n = 0; const t = Date.now(); for (let i = 0; i < 100000; i++) n += kept.one(1); const per = (Date.now() - t) / 100000; if (globalThis.process?.env.TOWER_TIMES) console.error((per * 1e6).toFixed(0) + ' ns a call'); log(n);"))
;; Released
(host-release! inc)
(show (turn "log(fails(() => kept.during(1)));"))
;; JavaScript still holds functions: in some engines the program would wait for them for ever
(exit 0)
