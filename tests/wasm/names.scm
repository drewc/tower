;;; names.scm: --no-eval leaves out the names of the global variables that the program assigns and never names as symbols, with --cold, too.
;;; What a program can see of symbols is as before: each name is one symbol, also when the code that quotes it comes later, and an error says
;;; which variable is unbound. run.sh splits it and looks for the name of the-unnamed-global in what it wrote.
(import (scheme base) (scheme write) (scheme process-context))
(define (backwards s) (string->symbol (list->string (reverse (string->list s)))))     ; a symbol that no constant is
(define (show . l) (for-each write l) (newline))
(define (early) (+ counter 1))
(guard (e (#t (show (error-object-message e) (error-object-irritants e))
              (show (eq? (car (error-object-irritants e)) (backwards "retnuoc")))))
  (show (early)))
(define counter 0)
(set! counter 41)
(show (early))

(define the-unnamed-global 1)
(set! the-unnamed-global (+ the-unnamed-global (length (command-line))))
(define quoted-later 2)
(set! quoted-later (+ quoted-later (length (command-line))))
(define before-1 (backwards "labolg-demannu-eht"))
(define before-2 (backwards "retal-detouq"))
(define before-3 (backwards "dloc-eht-ni-ylno"))
(show (symbol->string 'a-name-and-a-text))
(define (late)                          ; in the second file
  (show "a-name-and-a-text" (string-length "a-name-and-a-text"))     ; a text that is here only, and the same as a symbol's name
  (show (eq? before-2 'quoted-later) (eq? before-3 'only-in-the-cold) (eq? (backwards "retal-detouq") 'quoted-later))
  (show 'quoted-later 'only-in-the-cold (symbol->string (backwards "retal-detouq"))))
(if (> (length (command-line)) 1) (late))
(show (eq? before-1 (backwards "labolg-demannu-eht")) (symbol->string before-1) before-2 before-3)
(show (> the-unnamed-global 1) (> quoted-later 2))
