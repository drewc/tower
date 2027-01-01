;;; Side modules (docs/SIDE-MODULES.md): this program is compiled with --with-modules, the files in modules/ as modules for it, and the
;;; output must be modules.out. The argument is the directory with the .wasm files of the modules.
(import (scheme base) (scheme write) (scheme process-context) (only (tower core) %load-module))

(define (load name)
  (let ((found (%load-module (string->utf8 (string-append (cadr (command-line)) "/" name ".wasm")))))
    (if (symbol? found) (begin (display "not loaded") (newline))
        (for-each (lambda (run) (run)) found))))
(define (twice x) (* 2 x))                                              ; called by the module
(define kept (list 'program "string" 1.5))                              ; read by it
(define (churn n)                                                       ; many collections
  (let loop ((i 0) (l '())) (if (< i n) (loop (+ i 1) (if (= (remainder i 1000) 0) '() (cons (make-vector 4 i) l))) (length l))))
(define (call-with f) (+ 1 (f 4)))
(define (program-many a1 a2 a3 a4 a5 a6 a7 a8 a9 a10 a11 a12 a13 a14 a15 a16 a17 a18 a19 a20 a21 a22 a23 a24 a25 a26 a27 a28 a29 a30 a31 a32 a33 a34 a35 a36 a37 a38 a39 a40)
  (+ (* 1 a1) (* 2 a2) (* 3 a3) (* 4 a4) (* 5 a5) (* 6 a6) (* 7 a7) (* 8 a8) (* 9 a9) (* 10 a10) (* 11 a11) (* 12 a12) (* 13 a13) (* 14 a14) (* 15 a15) (* 16 a16) (* 17 a17) (* 18 a18) (* 19 a19) (* 20 a20) (* 21 a21) (* 22 a22) (* 23 a23) (* 24 a24) (* 25 a25) (* 26 a26) (* 27 a27) (* 28 a28) (* 29 a29) (* 30 a30) (* 31 a31) (* 32 a32) (* 33 a33) (* 34 a34) (* 35 a35) (* 36 a36) (* 37 a37) (* 38 a38) (* 39 a39) (* 40 a40)))
                                                                        ; called by the module
;; Symbols in the program's constants; the modules have the same ones in theirs, and take these.
(define words '(alpha beta #(gamma (delta . alpha))))
(define (kind-of x) (case x ((alpha) 1) ((beta gamma) 2) (else 3)))

(load "no-such-module")
(load "foreign")                                                        ; a module for another program: refused
(load "side")
(load "side")                                                           ; once only
(churn 2000000)
(display (side-procedure 20)) (newline)
(side-check)
(churn 2000000)
(side-check)                                                            ; what the module keeps has been moved, and is still there
(display (call-with side-square)) (newline)                             ; a closure of the module, called by the program
(display (map side-square (list 1 2 3))) (newline)
(load "second")                                                         ; it uses the first one
(second-check)
(display (list (side-many 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40) (apply side-many (list 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40)) (side-calls-many 100)))   ; 40 arguments, both ways
(newline)
(symbols-check)
(display (list (eq? (car words) (car side-words)) (eq? (string->symbol "epsilon") (cadr side-words)) (map kind-of side-words))) (newline)
(side-outer 1)                                                          ; an error in the module: its backtrace
