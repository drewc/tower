;;; --cold and an error in a sync function before the printer has come: JavaScript gets a short text at once, and the console the full one
;;; later. Recorded with "r", which raises nothing.
(define-host (keep (f (function (int) int sync))) void (js "globalThis.kept = f;"))
(define-host (turn (n int)) (promise string)
  (js "await new Promise(ok => setTimeout(ok, 1)); try { return String(globalThis.kept(n)); } catch (e) { return e.message.split('\\n')[0]; }"))
(define (bad x) (error "no good:" x "a text" 'name -12 (vector 1.5) 2.5))
(keep (lambda (n) (if (> n 1) (bad n) n)))
(define n (string-length (car (command-line))))
(define (show x) (write x) (newline))
(show (turn n))
(show (turn n))
(show (turn 1))
