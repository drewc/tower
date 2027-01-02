;;; Usage: test-files.scm directory-for-temporary-files
(include "check.scm")

(define top (path-join (car (append (delete "full" (command-line)) '("/tmp"))) "tower-test-files"))
(define (at name) (path-join top name))
(run-program "rm" "-rf" top)

;;; ---------------------------------------------------------------- Names

(check (map (lambda (l) (apply path-join l)) '(("a" "b") ("a/" "b") ("" "b") ("a" "/b") ("/" "b"))) '("a/b" "a/b" "b" "/b" "/b"))
(check (map path-directory '("a/b/c" "c" "/a" "a/" "")) '("a/b" "." "/" "a" "."))
(check (map path-file '("a/b/c" "c" "/a" "a/" "")) '("c" "c" "a" "" ""))

;;; ---------------------------------------------------------------- Files and directories

(check-error (list-directory top) (string-append "cannot read directory: \"" top "\" (No such file or directory)"))
(check-error (make-directory (at "a/b")) "/a/b\" (No such file or directory)")
(make-directories (at "a/b"))
(make-directories (at "a/b"))                              ; nothing to do
(check (list-directory top) '("a"))
(check-error (make-directory (at "a")) "(File exists)")
(write-file (at "a/z") "12345")
(write-file (at "a/b/x") "")
(write-file (at ".hidden") "")
(check (list-directory (at "a")) '("b" "z"))
(check (list-files top) '(".hidden" "a/b/x" "a/z"))
(check (list-files top (lambda (p) (not (string-prefix? "." p)))) '("a/b/x" "a/z"))
(check (list-files top (lambda (p) (not (string=? p "a/b")))) '(".hidden" "a/z"))
(check-error (make-directories (at "a/z")) "(File exists)")
(check-error (make-directories (at "a/z/y")) "/a/z\" (File exists)")
(check-error (list-directory (at "a/z")) "(Not a directory)")

(check (map file-type (list top (at "a/z") (at "none") (at "a/z/none") "/dev/null")) '(directory file #f #f other))
(check (map file-exists? (list top (at "a/z") (at "none"))) '(#t #t #f))
(check (map file-size (list (at "a/z") (at "a/b/x") (at "none"))) '(5 0 #f))
(check (file-time (at "none")) #f)
(check (< 1.7e9 (file-time (at "a/z")) ) #t)
(check (begin (run-program "touch" "-d" "2001-09-09T01:46:40.25Z" (at "a/z")) (file-time (at "a/z"))) 1000000000.25)

(rename-file (at "a/z") (at "y"))
(check (read-file (at "y")) "12345")
(check (call-with-output-file (at "y") (lambda (p) (write-string "one\ntwo" p) 'value)) 'value)
(check (call-with-input-file (at "y") (lambda (p) (list (read-line p) (read-line p)))) '("one" "two"))
(check-error (call-with-input-file (at "none") read-line) "cannot open file: ")
(check-error (rename-file (at "a/z") (at "y")) "cannot rename file: ")
(check-error (delete-directory (at "a/b")) "cannot delete directory: ")
(delete-file (at "a/b/x"))
(delete-directory (at "a/b"))
(check (list-directory (at "a")) '())
(check-error (delete-file (at "a/b/x")) "cannot delete file: ")
(check-error (delete-file "a\0;b") "(Invalid argument)")
(check-error (delete-file 5) "delete-file: bad argument: 5")
(check-error (file-type (make-string 5000 97)) "(File name too long)")
(check-error (open-input-file (at "none")) "/none\" (No such file or directory)")
(check-error (open-output-file top) "(Is a directory)")
(check-error (read-file top) "cannot read file: ")
(check (try (lambda () (read-file "none")) condition-kind) 'file)

;; Many: names of all lengths, and collections in between
(define names (map (lambda (i) (string-append (make-string (+ 1 (remainder i 200)) 98) (number->string i))) (iota 2000)))
(make-directory (at "many"))
(for-each (lambda (n) (write-file (at (string-append "many/" n)) "")) names)
(check (equal? (list-directory (at "many")) (sort names string<?)) #t)

;;; ---------------------------------------------------------------- Environment and other programs

(check (string? (environment-variable "PATH")) #t)
(check (environment-variable "NO_SUCH_VARIABLE_") #f)
(check (file-type (program-directory)) 'directory)

(check (run-program "true") 0)
(check (run-program "sh" "-c" "exit 7") 7)
(check (run-program "sh" "-c" "kill -9 $$") 137)
(check-error (run-program "no-such-program") "cannot run program: \"no-such-program\" (No such file or directory)")
(check-error (run-program "/etc/passwd") "(Permission denied)")
(check-error (run-program "echo" 5) "run-program: bad argument: 5")
(check-error (program-output "echo" "a\0;b") "(Invalid argument)")
(check (program-output "printf" "%s|" "a b" "$HOME" "" "'\"*") '(0 "a b|$HOME||'\"*|"))
(check (program-output "sh" "-c" "echo some; exit 3") '(3 "some\n"))
(check (match (program-output "seq" "100000") ((status s) (list status (string-length s)))) '(0 588895))
;; Several at once, by threads that also wait for each other
(check (parallel-map (lambda (i) (cadr (program-output "sh" "-c" (string-append "sleep 0.1; echo " (number->string i))))) (iota 20))
       (map (lambda (i) (string-append (number->string i) "\n")) (iota 20)))
;; however few processors there are
(check (parallel-map (lambda (i) (run-program "sh" "-c" (string-append "sleep 0.1; exit " (number->string i)))) (iota 20)) (iota 20))
;; No descriptors are left.
(define (descriptors) (length (list-directory "/proc/self/fd")))
(define before (descriptors))
(for-each (lambda (i) (program-output "true") (list-directory top) (try (lambda () (program-output "no-such-program")) condition-kind)) (iota 20))
(check (descriptors) before)

(check (run-program "rm" "-r" top) 0)
(finish)
