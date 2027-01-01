#!/bin/sh
# Programs that load others in machine code: docs/EXTENSIONS.md
#
#     run.sh
here=$(cd "$(dirname "$0")" && pwd)
PATH=$here/../../bin:$PATH
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
cp -r "$here/shop" "$tmp" && cd "$tmp" || exit 1
failed=0 number=0

expect() {                              # what command...      its output must be the standard input
    what=$1; shift; number=$((number + 1)); cat >expected
    timeout 300 "$@" >out 2>&1; echo "status $?" >>out
    cmp -s expected out || { failed=$((failed + 1)); echo "FAILED: $what"; diff expected out; }
}

cat >main.scm <<'END'
(import (scheme base) (scheme write) (scheme load) (scheme process-context) (scheme eval) (scheme repl) (scheme read) (shop stock))
(define rate 2)
(define (hook x) x) (if (= rate 7) (set! hook 1))
(define fixed 5)
(define (report) (for-each display (list "total " (total) ", hook 5 = " (hook 5) "\n")))
(define env (interaction-environment))
(add! (make-item "book" 10))
(report)
(for-each (lambda (x) (guard (e (#t (display "error: ") (display (error-object-message e)) (for-each (lambda (x) (display " ") (write x)) (error-object-irritants e)) (newline)))
                        (if (char=? (string-ref x 0) #\() (begin (write (eval (read (open-input-string x)) env)) (newline)) (load x))))
          (cdr (command-line)))
(report)
END
# It uses a library of the program and changes its state; has a record, a macro, constants of all kinds; sets variables of the program.
cat >one.scm <<'END'
(import (scheme base) (scheme write) (shop stock))
(define-record-type point (make-point x y) point? (x px) (y py))
(define-syntax twice (syntax-rules () ((_ e) (let ((t e)) (* 2 t)))))
(add! (make-item "pen" (* rate 3)))
(set! hook (lambda (x) (* x 100)))
(define greeting "from one")
(define (greet) greeting)
(define (unused) '("nobody" "wants" "this"))
(for-each (lambda (x) (write x) (display " "))
  (list (greet) (px (make-point 3 4)) (item? (make-item "a" 1)) (map item-name items) '("a" #(1 "b")) 12345678901234567890 "\x3bb;" (twice (string-length greeting))))
(newline)
END
# It sees what the first one has defined, and has constants with the same names inside.
cat >two.scm <<'END'
(import (scheme base) (scheme write) (shop stock))
(display (list "two sees" (greet) "text of two" (total))) (newline)
(define greeting "from two")
(display (greet)) (newline)
END
echo '(import (scheme base) (scheme write)) (define (late) (car (nowhere 1))) (display "three") (newline) (late)' >three.scm
echo '(import (scheme base)) (set! fixed 6)' >four.scm
echo '(import (scheme base)) (define (in-five x) (from-eval x))' >five.scm

tower main.scm --extensible -o main || exit 1
for x in one two three four five; do tower --extension $x.scm || exit 1 & done; wait

expect 'two extensions' ./main one.so ./two.so <<'END'
total 10, hook 5 = 5
"from one" 3 #t ("pen" "book") ("a" #(1 "b")) 12345678901234567890 "λ" 16 
(two sees from one text of two 16)
from two
total 16, hook 5 = 500
status 0
END
expect 'eval and extensions see each other' ./main one.so '(greet)' '(begin (define (from-eval x) (list x (greet))) 1)' five.so '(in-five 1)' '(begin (define (greet) "new") 2)' '(in-five 2)' <<'END'
total 10, hook 5 = 5
"from one" 3 #t ("pen" "book") ("a" #(1 "b")) 12345678901234567890 "λ" 16 
"from one"
1
(1 "from one")
2
(2 "new")
total 16, hook 5 = 500
status 0
END
expect 'the same again: it runs again' ./main one.so one.so <<'END'
total 10, hook 5 = 5
"from one" 3 #t ("pen" "book") ("a" #(1 "b")) 12345678901234567890 "λ" 16 
"from one" 3 #t ("pen" "pen" "book") ("a" #(1 "b")) 12345678901234567890 "λ" 16 
total 22, hook 5 = 500
status 0
END
expect 'a name that nobody defines' ./main three.so <<'END'
total 10, hook 5 = 5
three
error: unbound variable: nowhere
total 10, hook 5 = 5
status 0
END
./main four.so >out 2>&1; number=$((number + 1)); grep -q 'fixed' out || { failed=$((failed + 1)); echo 'FAILED: a constant of the program is assigned'; cat out; }
expect 'tower run' tower run main.scm one.so <<'END'
total 10, hook 5 = 5
"from one" 3 #t ("pen" "book") ("a" #(1 "b")) 12345678901234567890 "λ" 16 
total 16, hook 5 = 500
status 0
END
[ $(wc -c <one.so) -lt 200000 ] || { failed=$((failed + 1)); echo "FAILED: one.so has $(wc -c <one.so) bytes"; }

[ $failed = 0 ] && echo "extensions: $number tests passed" || { echo "extensions: $failed of $number FAILED"; exit 1; }
