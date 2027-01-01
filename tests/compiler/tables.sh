#!/bin/sh
# tables.sh COMMAND ...: what a program is given as data must not become code. A call with many constants gets a list made from one vector (`arguments->list'
# in src/optimize.scm), and all strings together are one table (`texts-together'); before, 10000 numbers kept gcc busy for more than seven minutes.
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
failed=0
numbers=$(seq -s ' ' 0 1999)
cat > "$tmp/a.scm" <<END
(import (scheme base) (scheme write))
(define (keep . l) (set-car! l 'mine) l)                ; each call has a list of its own
(define g (vector-ref (vector keep) 0))
(define (table) (g $numbers))
(define (first-two a b . l) (list a b (length l) (car l)))
(define a (table)) (define b (table)) (set-car! (cdr b) 'changed)
(write (list (length a) (car a) (cadr a) (cadr b) (apply + (cdr a))))
(write (first-two (car '(x)) (string #\y) $numbers))
(let ((v (vector $numbers)) (l (list $numbers)))
  (vector-set! v 0 'new) (write (list (vector-length v) (vector-ref v 0) (vector-ref v 1999) (length l) (list-ref l 1000))))
(write (max $numbers))
END
{ echo "(vector-for-each (lambda (s) (write (string-length s))) (vector "; for i in $(seq 1 200); do echo "\"text $i é\""; done; echo "))"; } >> "$tmp/a.scm"
"$@" "$tmp/a.scm" -c -o "$tmp/a.c" || { echo "FAILED: tables: does not compile"; exit 1; }
"$@" "$tmp/a.scm" -o "$tmp/a" && "$tmp/a" > "$tmp/out"
{ printf '(2000 mine 1 changed 1999000)(x "y" 2000 0)(2000 new 1999 2000 1000)1999'; for i in $(seq 1 200); do printf %s $((7 + ${#i})); done; } > "$tmp/wanted"
cmp "$tmp/out" "$tmp/wanted" || { echo "FAILED: tables: another output"; failed=1; }
conses=$(grep -c 'CONS(' "$tmp/a.c") calls=$(grep -c '^SEGMENT(f__main_r' "$tmp/a.c")
[ "$conses" -lt 1500 ] || { echo "FAILED: tables: $conses pairs are made one by one"; failed=1; }
[ "$calls" -lt 100 ] || { echo "FAILED: tables: $calls calls when the program starts"; failed=1; }
[ $failed = 0 ] && echo "tables: ok"
exit $failed
