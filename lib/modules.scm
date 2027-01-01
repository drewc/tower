;;; modules.scm -- modules loaded into a running program: run each once; a thread that asks for one that another is running waits.
;;; What fetches and links them is in modules-wasm.scm or modules-native.scm.

(define %imports '())                   ; (path . #(thread mutex done?)) of those that run or have run
(define %imports-lock (new-mutex))

(define (%import-module path)
  (mutex-lock! %imports-lock)
  (let ((entry (assoc path %imports)))
    (if entry
        (let ((state (cdr entry)))
          (mutex-unlock! %imports-lock)
          (if (not (or (vector-ref state 2) (eq? (vector-ref state 0) (current-thread))))
              (begin (mutex-lock! (vector-ref state 1))
                     (mutex-unlock! (vector-ref state 1))
                     (%import-module path))))           ; if it failed, we try again
        (let ((state (vector (current-thread) (new-mutex) #f)))
          (mutex-lock! (vector-ref state 1))
          (set! %imports (cons (cons path state) %imports))
          (mutex-unlock! %imports-lock)
          (%on-error
           (lambda ()
             (%await-module path)       ; again: a fetch that failed is told once
             (let ((found (%link-module path)))
               (if (symbol? found) (error "a module cannot be loaded:" (%load-error found)))
               (for-each (lambda (run) (run)) found)
               (vector-set! state 2 #t))
             (mutex-unlock! (vector-ref state 1)))
           (lambda ()                   ; so that it can be tried again
             (set! %imports (%without state %imports))
             (mutex-unlock! (vector-ref state 1))))))))
(define (%without state l)
  (cond ((null? l) '())
        ((eq? (cdr (car l)) state) (cdr l))
        (else (cons (car l) (%without state (cdr l))))))
