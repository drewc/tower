;;; A function (function (T ...) R sync) that JavaScript keeps beyond the end of the program: it throws, and does not enter it again. What this
;;; prints as a page is in js-ended.out.
(define-host (later (f (function (int) int sync))) void (js "setTimeout(() => { try { f(1); console.log('entered'); } catch (e) { console.log(e.message); } }, 20);"))
(later (lambda (n) n))
(write 'end) (newline)
(exit 0)
