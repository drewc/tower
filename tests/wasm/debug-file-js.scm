;;; As debug-file.scm, for errors during a call from JavaScript that answers at once: nothing can be waited for then. The language is that of
;;; Tower (run.sh).
(define-host (keep (f (function (int) int sync))) void (js "globalThis.kept = f;"))
(define-host (call-kept) string calls-back
  (js "try { return 'value ' + globalThis.kept(1); } catch (e) { return e.message.split('\\n')[0]; }"))
(define (two a b) a)
(define (show x) (display x) (newline) (flush-output stdout))
(keep (lambda (n) (apply two (list n))))
(show (call-kept))
(show (call-kept))
