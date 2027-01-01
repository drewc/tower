;;; debugfile.scm -- the descriptions of a program are in a file of their own, or nowhere (--backtraces separate or none). Only programs for
;;; WebAssembly that are built so have this, in place of debughere.scm.

;; Before the descriptions are read: fetch them, while the other threads run. Without them a backtrace has numbers: see %stack-frame in
;; src/wasm-runtime.scm.
(define (%debug-wanted!)
  (let ((n (%wasm-debug-load)))          ; the number of a promise is waited for as a file is
    (if (> n 0) (begin (wait-for-input (+ #x1000000 n)) (%debug-wanted!)))))
