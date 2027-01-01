#!/bin/sh
# six.sh six-expand.scm: Gambit's lib/_six/six-expand.scm (the expander of the infix syntax, which :std/js uses), as one definition that the program of
# gxc includes: without what makes it a module of Gambit, with the three things of Gambit's kernel that it uses, and its record as a vector. To stdout.
set -e
awk '
BEGIN {
    print "(define _six/six-expand#six.infix-js-expand (let ()"
    print " (define (##source-strip x) (if (##source? x) (##source-code x) x))"
    print " (define (##deconstruct-call src size thunk)"
    print "   (let* ((args (cdr (##source-strip src))) (n (+ 1 (length args))))"
    print "     (if (if (> size 0) (= n size) (>= n (- size))) (apply thunk args) (##raise-expression-parsing-exception (quote ill-formed-special-form) src))))"
    print " (define (##print-aux x port)"
    print "   (cond ((pair? x) (##print-aux (car x) port) (##print-aux (cdr x) port))"
    print "         ((null? x)) (else (display x port))))"
}
/^\((##supply-module|##namespace|##include|declare)[ )]/ { dropped++; next }
/^\(define-type conversion-ctx$/ {
    n = 0
    while (n < 8 && (getline line) > 0) { gsub(/[ ()]/, "", line); field[n++] = line }
    args = field[0]; for (i = 1; i < n; i++) args = args " " field[i]
    print "(define (make-conversion-ctx " args ") (vector " args "))"
    for (i = 0; i < n; i++) print "(define (conversion-ctx-" field[i] " c) (vector-ref c " i ")) (define (conversion-ctx-" field[i] "-set! c v) (vector-set! c " i " v))"
    record = 1; next
}
{ print }
END {
    print "six.infix-js-expand))"
    if (!record || !dropped) { print "six.sh: this six-expand.scm is not the one that is known" > "/dev/stderr"; exit 1 }
}' "$1"
