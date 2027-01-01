;;; With --cold the compiler makes a big constant table a procedure, so that a table that no start reads is in the second file, also when the procedure
;;; that would read it is in the first: ASCII does not come to the tables of unicode.scm. Whichever use is the first of the second file gives the
;;; right answer, also inside a sync function that JavaScript calls when the program is not in a call. The length of the argument says which use:
;;; 1 to 7 inside such a function, 11 to 17 as part of the program. What a run prints is compared with the program in one file.
(define-host (keep (f (function (int) string sync))) void (js "globalThis.kept = f;"))
(define-host (turn (n int)) (promise string)
  (js "await new Promise(ok => setTimeout(ok, 1)); try { return globalThis.kept(n); } catch (e) { return e.message.split('\\n')[0]; }"))

(define (use k)
  (case k
    ((1) (string (char-upcase (string-ref "é" 0))))
    ((2) (if (char-alphabetic? (string-ref "λ" 0)) "letter" "not a letter"))
    ((3) (if (string-ci=? "ÉCOLE" "école") "same" "not the same"))
    ((4) (number->string (exp 1.5)))
    ((5) (number->string (log 10.5)))
    ((6) (number->string (sin 1e22)))
    ((7) (number->string (atan .5)))
    ;; what a start does: the procedures of ASCII run, and read no table
    (else (string (char-upcase #\a) (if (char-alphabetic? #\b) #\y #\n)))))

(define (show x) (write x) (newline))
(keep (lambda (n) (use n)))
(define n (string-length (cadr (command-line))))
(show (use 0))
(if (< n 10) (show (turn n)) (show (use (- n 10))))
(exit 0)
