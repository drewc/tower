;; (tower compiler), (tower ast) and (tower ir): docs/COMPILER-LIBRARY.md. Prints nothing but what is wrong, and at the end how many tests there were.
;; tower run library.scm directory file ...: the files are compiled, the directory is for what is written.
(import (scheme base) (scheme write) (scheme eval) (scheme file) (scheme process-context) (srfi 18) (tower compiler) (tower ast) (tower ir))

(define directory (cadr (command-line)))
(define files (cddr (command-line)))
(define count 0)
(define (test name expected found)
  (set! count (+ count 1))
  (if (not (equal? expected found))
      (begin (display name) (display ": ") (write found) (display " instead of ") (write expected) (newline))))
(define-syntax message-of
  (syntax-rules () ((_ e) (guard (c ((error-object? c) (error-object-message c))) e "no error"))))
(define (text program) (let ((port (open-output-string))) (write-program program port) (get-output-string port)))
(define (c source . passes) (apply compile-to 'c source passes))
(define (in name) (string-append directory "/" name))

(define forms
  '((import (scheme base) (scheme write))
    (define-record-type point (make-point x y) point? (x point-x) (y point-y))
    (define (sum l) (let loop ((l l) (n 0)) (if (pair? l) (loop (cdr l) (+ n (* 2 (car l)))) n)))
    (define (each f l) (if (pair? l) (cons (f (car l)) (each f (cdr l))) '()))
    (display "sum: ") (write (sum (each (lambda (p) (point-x p)) (list (make-point 1 2) (make-point 3.5 4)))))
    (write '#(1 "two" #\3 4/5 six)) (newline)))
(define plain (c forms))

;; ---- The same input gives the same bytes, whatever was compiled before
(define first (map c files))
(test "again, in another order" first (reverse (map c (reverse files))))
(for-each (lambda (stage)
            (for-each (lambda (file n) (call-with-output-file (in (string-append (number->string n) "." (symbol->string stage))) (lambda (port) (write-program (compile-to stage file) port))))
                      files '(1 2 3 4 5 6 7 8 9)))
          '(core optimized lowered ir))       ; run.sh compares them with those of the command line
(test "after an error" "program: bad syntax:" (message-of (c '((import (scheme base)) (if)))))
(test "not disturbed by it" plain (c forms))
(let ((threads (map (lambda (file) (thread-start! (make-thread (lambda () (c file))))) files)))
  (test "in several threads" first (map thread-join! threads)))

;; ---- A program goes on from each stage, more than once, and as text
(for-each (lambda (stage)
            (let* ((p (compile-to stage forms)) (before (text p)))
              (test stage plain (c p))
              (test (list stage "once more") plain (c p))
              (test (list stage "has not changed") before (text p))
              (test (list stage "is at") stage (program-stage p))))
          '(core optimized lowered ir))
(for-each (lambda (stage)
            (let ((p (compile-to stage forms)))
              (call-with-output-file (in "text") (lambda (port) (write-program p port)))
              (let ((again (read-program stage (in "text"))))
                (test (list stage "read") (text (compile-to stage forms)) (if (eq? stage 'core) (text again) (text (compile-to 'ir again)))))))
          '(core))
(call-with-output-file (in "text") (lambda (port) (write-program (compile-to 'ir forms) port)))
(compile-file (read-program 'ir (in "text")) (in "from-text"))       ; run.sh runs it

;; ---- Passes
(define (nested p)                       ; the compiler does not run now
  (c '((import (scheme base)) (define-syntax a (syntax-rules () ((_ x) (vector x)))) (a 1)))
  (eval '(let-syntax ((b (syntax-rules () ((_ x) (list x))))) (b 2)) (environment '(scheme base)))
  p)
(define (same-ast p) (ast-map (lambda (x) x) p))
(define (same-ir p) (ir-map (lambda (x) x) p))
(test "passes that change nothing" plain
      (c forms `(after core ,nested ,same-ast) `(after optimized ,nested ,same-ast) `(after lowered ,nested ,same-ir) `(after ir ,nested ,same-ir)))
(define order '())
(define (noting name) (lambda (p) (set! order (cons (list name (program-stage p)) order)) p))
(c forms `(after ir ,(noting 1)) `(after core ,(noting 2) ,(noting 3)) `(after ir ,(noting 4)))
(test "order" '((2 core) (3 core) (1 ir) (4 ir)) (reverse order))

(define (unbound p) (program-with-items p (cons (new-variable 'x) (program-items p))))
(define (no-main p) (program-with-procedures p (remove-main (program-procedures p))))
(define (remove-main l) (cond ((null? l) '()) ((eq? (ir-procedure-label (car l)) '%main) (cdr l)) (else (cons (car l) (remove-main (cdr l))))))
(define (no-program p) 42)
(define (wrong-operation p) (ir-map (lambda (x) (if (ir-operation? x) (make-ir-operation 'no-such-thing) x)) p))
(define (wrong-count p) (ast-map (lambda (x) (if (and (ast-operation? x) (eq? (ast-operation-name x) 'car)) (make-ast-operation 'car) x)) p))
(define (starts? s start) (if (and (>= (string-length s) (string-length start)) (string=? (string-copy s 0 (string-length start)) start)) start s))
(define (test-start start found) (test start start (starts? found start)))
(test-start "the pass unbound, after core: not the core language: a variable is used where it is not bound:" (message-of (c forms `(after core ,unbound))))
(test-start "the pass unbound, after optimized: not the core language: a variable" (message-of (c forms `(after optimized ,unbound))))
(test-start "the pass wrong-count, after core: not the core language: wrong number of operands:" (message-of (c forms `(after core ,wrong-count))))
(test-start "the pass no-main, after lowered: IR error: no %main" (message-of (c forms `(after lowered ,no-main))))
(test-start "the pass no-main, after ir: IR error: no %main" (message-of (c forms `(after ir ,no-main))))
(test-start "the pass wrong-operation, after ir: IR error: " (message-of (c forms `(after ir ,wrong-operation))))
(test-start "the pass no-program, after ir: it has to return a program" (message-of (c forms `(after ir ,no-program))))
(test-start "car: not a pair:" (message-of (c forms `(after ir ,(lambda (p) (car '()))))))
(test-start "a pass is " (message-of (c forms `(after nothing ,nested))))
(test-start "this program is past the stage core" (message-of (compile-to 'core (compile-to 'ir forms))))
(test-start "not one of core, optimized, lowered, ir and c" (message-of (compile-to 'object forms)))
(test "not disturbed by all this" plain (c forms))

;; ---- Nodes
(define x (new-variable 'x))
(define node (make-ast-if (make-ast-operation 'pair? x) (make-ast-operation 'car x) (make-ast-constant 1)))
(test "parts" '((prim pair? x) #t #f) (list (let ((l (ast->data (ast-if-test node)))) (list (car l) (cadr l) 'x)) (eq? x (car (ast-operation-operands (ast-if-then node)))) (ast-call? node)))
(test "map" ''2 (ast->data (ast-if-else (ast-map (lambda (n) (if (ast-constant? n) (make-ast-constant (+ 1 (ast-constant-value n))) n)) node))))
(test "data" (ast->data node) (ast->data (data->ast (ast->data node))))
(test-start "make-ast-if: test, a node, cannot be" (message-of (make-ast-if 1 2 3)))
(test-start "make-ast-if: missing:" (message-of (make-ast-if node)))
(test-start "ast-call-operator: not a node of this kind" (message-of (ast-call-operator node)))
(define label (new-label 'again))
(test "operations have their name in front" '(car #t #t #f)
      (let ((o (make-ir-operation 'car x))) (list (ir-operation-name o) (ir-operation? o) (label? label) (ir-operation? (make-ir-goto label)))))

;; ---- From no source
(define f (new-variable 'f))
(define leave (new-variable 'exit))
(define by-hand
  (make-program 'ir
    (list (make-ir-procedure '%main '() #f 0
            (make-ir-let f (make-ir-global (library-global '(scheme write) 'write))
              (make-ir-call #f f (list ''42)
                (make-ir-let leave (make-ir-global 'exit) (make-ir-tail-call leave (list ''0)))))))))
(compile-file by-hand (in "by-hand"))
(test-start "this program, after ir: IR error: %main: it has clauses"
            (message-of (c (make-program 'ir (list (make-ir-procedure '%main '() #f 0 (make-ir-tail-call (make-ir-known (library-global '(scheme write) 'write)) (list ''42))))))))
(test-start "for programs that the compiler runs" (let ((m (message-of (c '((import (tower compiler))))))) (if (< (string-length m) 9) m (string-copy m 9))))

(write count) (display " tests") (newline)
