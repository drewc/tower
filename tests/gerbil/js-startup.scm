;;; js-startup.scm: the top levels of a program let the event loop have turns, though it has made no thread: timers come while they run, and a page can
;;; be painted. What this prints is in js-startup.out. known-texts.sh runs it.
(declare (extended-bindings))
(##inline-host-statement "globalThis.ticks = 0; const tick = () => { if (++globalThis.ticks < 50) setTimeout(tick, 0); }; setTimeout(tick, 0);")
(define (ticks) (##inline-host-expression "globalThis.ticks"))
(define (turns step)                            ; did turns of the event loop come in 200 ms of (step)? one each 8 ms or so
  (let ((before (ticks)) (end (+ (real-time) .2)))
    (let loop () (if (< (real-time) end) (begin (step) (loop))))
    (> (- (ticks) before) 3)))
(write (list 'allocating (turns (lambda () (vector-length (make-vector 1000 0))))))
(newline)
