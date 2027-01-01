;;; js-stuck.scm: JavaScript holds a procedure of ours and will never call it, while the program still waits for something. That is no good end: status 70,
;;; and it says so (tests/wasm/run.sh).
(define-host (keep! (f (function () void))) void (js "globalThis.kept = f;"))
(keep! (lambda () #f))
(display "waiting") (newline)
(channel-receive! (new-channel))
(display "not reached") (newline)
