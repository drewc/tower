;;; cold.scm -- the cold file of a program (--cold, docs/SIDE-MODULES.md): a thread that needs it and finds that it is not there yet waits for
;;; it, while the others run. Only programs for WebAssembly that are split have it.

;; Called by the stub of the procedure in this slot (src/wasm-cold.scm), and returns when the file is there. After an error a later call fetches
;; again. While the error is being reported, or handled by a handler that is still within it, a second failure ends the program (tower.js).
(define (%cold-wait slot)
  (let ((n (%wasm-cold-load slot (if (%dynamic-ref 'wasm-cold-told #f) 1 0))))    ; the number of a promise is waited for as a file is
    (cond ((symbol? n)                   ; we run for a call from JavaScript, which cannot wait: the name of the procedure
           (%wasm-cold-error slot
                             "the cold part of the program is not there yet, and a procedure that JavaScript calls during a call cannot wait for it; needed by:"
                             (symbol->string n)))
          ((> n 0) (wait-for-input (+ #x1000000 n)) (%cold-wait slot))
          ((= n -2) (%wasm-cold-error slot "the cold part is of another build"))
          ((< n 0) (%wasm-cold-error slot "the cold part of the program cannot be loaded")))))
;; A handler that returns lets us try once more, still within the error.
(define (%wasm-cold-error slot . message)
  (%with-binding 'wasm-cold-told #t (lambda () (apply error message) (%cold-wait slot))))
