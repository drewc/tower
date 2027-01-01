;;; The cold file and a sync function that JavaScript calls when the program is not in a call (--cold): it cannot wait either. If the file can be
;;; had at once it is loaded; else JavaScript gets an error that names what is needed, and the program goes on. No define-host here calls back.
;;; The length of the argument is the number: recorded with "r", which does not come to the cold procedures. What this prints is in
;;; cold-sync.out, and in cold-sync.later.out where the file cannot be had at once.
(define-host (keep (f (function (int) int sync))) void (js "globalThis.kept = f;"))
(define-host (turn (n int)) (promise string)
  (js "await new Promise(ok => setTimeout(ok, 1)); try { return String(globalThis.kept(n)); } catch (e) { return e.message.split('\\n')[0]; }"))

(define (warm x) (+ x 1))
(define (cold-one x) (let loop ((i 0) (a 0)) (if (< i x) (loop (+ i 1) (+ a 10)) a)))
(define (cold-two x) (let loop ((i 0) (a 0)) (if (< i x) (loop (+ i 1) (+ a 100)) a)))
(define (pick x) (if (> x 5) (cold-one x) (warm x)))

(define (show x) (write x) (newline))
(keep (lambda (n) (pick n)))
(define n (string-length (car (command-line))))
(show (turn n))                         ; with 8, cold-one is the first that is needed of the second file
(if (> n 5) (show (cold-two 3)))        ; outside a call we can wait
(show (turn n))
(exit 0)
