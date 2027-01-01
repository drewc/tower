#!/bin/sh
# The modules of a program are compiled side by side as far as they do not use each other (compile-modules-ahead! in src/run.scm): nothing else
# may be different. Here a and b use base, main uses a, b and warns; the messages must come in the order of the program.
here=$(cd "$(dirname "$0")" && pwd); tower=$(cd "$here/../.." && pwd)/bin/tower
export TOWER_LANGUAGE=core OPT="${OPT--O0}"; unset TOWER_CACHE
tmp=$(mktemp -d) || exit 1; trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM
cd "$tmp" || exit 1
failed=0; fail() { echo "ahead.sh, $*: FAILED"; failed=1; }
says() { printf '%s\n' "$2" | diff - out || fail "$1"; }
echo '(export base) (define (base x) (* x 2))' >base.scm
echo '(use "base.scm") (export a) (define (a) (base 1)) (define (f) (nosuch-a))' >a.scm
echo '(use "base.scm") (export b) (define (b) (base 2)) (define (f) (nosuch-b))' >b.scm
echo '(export warns) (define (warns) 3) (define (f) (nosuch-w))' >warns.scm
echo '(use "a.scm") (use "b.scm") (use "warns.scm") (print (+ (a) (b) (warns)))' >main.scm
warnings='a.scm:1: warning: unbound variable: nosuch-a
b.scm:1: warning: unbound variable: nosuch-b
warns.scm:1: warning: unbound variable: nosuch-w'
"$tower" run main.scm >out 2>&1;      says "the first time" "$warnings
9"
"$tower" run main.scm >out 2>&1;      says "again" 9
modules=$(dirname "$(find .tower -name a.o)")
before=$(ls -i $modules/a.o $modules/b.o $modules/base.o); echo '(define (more) 1)' >>warns.scm
"$tower" run main.scm >out 2>&1;      says "one is changed" 'warns.scm:1: warning: unbound variable: nosuch-w
9'
[ "$before" = "$(ls -i $modules/a.o $modules/b.o $modules/base.o)" ] || fail "one is changed: others were compiled again"
# What a and b know of base changes; with JOBS=1, too
sed -i 's/x 2/x 3/' base.scm
JOBS=1 "$tower" run main.scm >out 2>&1;  tail -n 1 out >last; mv last out; says "base is changed" 12
# An error is reported once, after the warnings. That of warns.scm comes first: it uses nothing, like b, of which we cannot read what it uses; these are
# compiled together, and then no others, so that one need not wait for the message. a is compiled when it is its turn, before b.
echo '(export b) (define (b)' >b.scm; rm -rf .tower
"$tower" run main.scm >out 2>&1 && fail "an error: status"
says "an error" 'warns.scm:1: warning: unbound variable: nosuch-w
a.scm:1: warning: unbound variable: nosuch-a
error: b.scm:1:12: end of file in the list that starts here
error: main.scm:1: cannot compile this module (use "b.scm")'
# Modules that use each other
echo '(use "b.scm") (export a) (define (a) 1)' >a.scm; echo '(use "a.scm") (export b) (define (b) 2)' >b.scm
"$tower" run main.scm >out 2>&1 && fail "a circle: status"
grep -q 'use each other' out || { fail "a circle"; cat out; }
[ $failed = 0 ] && echo "modules side by side: ok"
exit $failed
