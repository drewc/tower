;;; A function that JavaScript calls while the program is in a call needs a part that is not there yet, in a page (tests/wasm/cold-page.py): it is
;;; loaded then, and the program does not notice. cold-sync.scm is the same without a page. The server holds back the second file, so it is on its
;;; way all along; /release lets it arrive. pick is recorded with "r", which comes to nothing else.
(import (scheme base) (scheme write) (scheme process-context) (tower host) (tower threads) (srfi 18) (only (tower core) %gambit-unit))
(define-host (keep (f (function (int) int sync))) void (js "globalThis.kept = f;"))
(define-host (call (n int)) (promise string)
  (js "await new Promise(ok => setTimeout(ok, 50)); globalThis.busy?.(); const t = performance.now(); try { return String(globalThis.kept(n)); } catch (e) { return e.message.split('\\n')[0]; } finally { globalThis.timed?.(performance.now() - t); }"))
(define-host (release) (promise int) (js "try { await fetch('/release', { method: 'POST' }); await new Promise(ok => setTimeout(ok, 1000)); } catch {} return 0;"))

(define (warm x) (+ x 1))
(define (bump x) (let ((v '#(100 0)))                                           ; data of the second file, changed: not zero
                   (do ((i 0 (+ i 1))) ((= i x) (vector-ref v 0)) (vector-set! v 0 (+ (vector-ref v 0) 1)))))
(define (other x) (let loop ((i 0) (a 0)) (if (< i x) (loop (+ i 1) (+ a 100)) a)))
(%gambit-unit "p1" (define (paged x) (let loop ((i 0) (l (list (quote in-a-page-file) x))) (if (< i x) (loop (+ i 1) l) l))))
(define ops (list bump))                                                  ; called through this, so not inlined into pick
(define (pick x) (if (> x 5) (list ((car ops) x) (paged x)) (warm x)))

(define (show x) (write x) (newline))
(keep (lambda (n) (string-length (let ((o (open-output-string))) (write (pick n) o) (let ((s (get-output-string o))) (show s) s)))))
;; recorded with "r", which runs all of this but what the second file is to have
(define record? (string=? (cadr (command-line)) "r"))
(if record? (paged 0))
(define n (if record? 1 8))
;; a thread that waits for the file goes on when somebody else loads it
(let ((waiter (thread-start! (make-thread (if record? (lambda () 0) (lambda () (other 3)))))))
  (thread-yield!)
  (show (call n))
  (show (thread-join! waiter))
  (show (call n))
  (release)
  (show (call n)))
(exit 0)
