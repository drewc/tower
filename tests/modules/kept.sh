#!/bin/sh
# An R7RS program that has not changed is not compiled again: `tower run' loads name.run.so, `tower prog.scm' links nothing.
# And whatever it depends on makes it old: a file it reads, one that was not there, a macro that could look at anything.
# No clock: what is made again is another file, with another inode.
here=$(cd "$(dirname "$0")" && pwd); tower=$(cd "$here/../.." && pwd)/bin/tower
unset TOWER_CACHE TOWER_LANGUAGE
tmp=$(mktemp -d) || exit 1; trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM
failed=0; export OPT="${OPT--O0}"
fail() { echo "kept.sh, $*: FAILED"; failed=1; }
id() { find .tower -name "$1" -exec ls -i {} + 2>/dev/null | cut -d' ' -f1; }
# is NAME OUTPUT kept|made: run main.scm; is this printed, and was it there already?
is() {
    before=$(id main.run.so); out=$("$tower" run main.scm x 2>&1); after=$(id main.run.so)
    [ "$out" = "$2" ] || fail "$1: \"$out\", not \"$2\""
    [ -n "$after" ] || fail "$1: nothing is kept"
    if [ "$before" = "$after" ]; then how=kept; else how=made; fi
    [ $how = $3 ] || fail "$1: $how, not $3"
}
mkdir -p "$tmp/p/src/a" "$tmp/p/src/part" && cd "$tmp/p/src" || exit 1
cat >main.scm <<'END'
(import (scheme base) (scheme write) (scheme eval) (scheme process-context) (a one) (a three))
(include "part/text.scm")
(write (list one two text (cdr (command-line)) (eval '(let-values (((q r) (floor/ 7 2))) (list q r)) (environment '(scheme base)))))
(newline)
END
echo '(define-library (a one) (export one) (import (scheme base)) (begin (define one 1)))' >a/one.sld
cat >a/three.sld <<'END'
(define-library (a three) (export two) (import (scheme base))
  (cond-expand ((library (a two)) (import (a two))) (else (begin (define two 'none)))))
END
echo '(define text "t")' >part/text.scm
is "the first time" '(1 none "t" ("x") (3 1))' made
is "again" '(1 none "t" ("x") (3 1))' kept
is "again" '(1 none "t" ("x") (3 1))' kept
sed -i 's/one 1/one 11/' a/one.sld;                       is "a library" '(11 none "t" ("x") (3 1))' made
echo '(define text "u")' >part/text.scm;                  is "an included file" '(11 none "u" ("x") (3 1))' made
echo '(define-library (a two) (export two) (import (scheme base)) (begin (define two 2)))' >a/two.sld
is "a library that was not there" '(11 2 "u" ("x") (3 1))' made
is "again" '(11 2 "u" ("x") (3 1))' kept
rm a/two.sld;                                             is "a library that is gone" '(11 none "u" ("x") (3 1))' made
# A project above it decides where libraries are.
mkdir -p ../../other/src/a; echo '(define-library (a two) (export two) (import (scheme base)) (begin (define two 22)))' >../../other/src/a/two.sld
echo '(project a)' >../../other/project.scm
printf '(project p (uses (a (path "../other"))))\n' >../project.scm
is "a project that was not there" '(11 22 "u" ("x") (3 1))' made
is "again" '(11 22 "u" ("x") (3 1))' kept
sed -i 's/two 22/two 23/' ../../other/src/a/two.sld;      is "a library of another project" '(11 23 "u" ("x") (3 1))' made
# In another directory, but the same file: what is absent there is absent here.
cd "$tmp"; before=$(find p -name main.run.so -exec ls -i {} +)
[ "$("$tower" run p/src/main.scm)" = '(11 23 "u" () (3 1))' ] || fail "from another directory"
# The executable: nothing is linked again.
cd "$tmp/p/src"; "$tower" main.scm -o prog && a=$(ls -i prog) && "$tower" main.scm -o prog && [ "$a" = "$(ls -i prog)" ] && [ "$(./prog x)" = '(11 23 "u" ("x") (3 1))' ] || fail "an executable"
echo '(define text "v")' >part/text.scm; "$tower" main.scm -o prog; [ "$(./prog)" = '(11 23 "v" () (3 1))' ] || fail "an executable, changed"
# A macro that may look at anything when it is expanded: never kept.
cat >reads.scm <<'END'
(import (scheme base) (scheme write) (scheme read) (scheme file) (tower syntax))
(define-syntax now (lambda (x) (datum->syntax x (call-with-input-file "value" read))))
(write (now))
END
echo 1 >value; a=$("$tower" run reads.scm 2>&1); echo 2 >value; b=$("$tower" run reads.scm 2>&1)
[ "$a $b" = "1 2" ] || fail "a macro that reads a file: $a $b"
[ -z "$(find .tower -name reads.run)" ] || fail "a macro that reads a file: kept"
# A small program, of one part, and no store: gcc makes name.run.so from the C in one step.
(
    unset TOWER_STORE OPT CFLAGS; mkdir small && cd small || exit 1
    [ "$TOWER_GC" = generational ] && kept=.tower/generational || kept=.tower        # `variant' in src/run.scm
    echo '(import (scheme base) (scheme write) (twice)) (write (twice (lambda (x) (+ x 1)) 40))' >s.scm
    echo '(define-library (twice) (export twice) (import (scheme base)) (begin (define (twice f x) (f (f x)))))' >twice.sld
    [ "$("$tower" run s.scm)" = 42 ] && a=$(ls -i $kept/s.run.so) && [ "$("$tower" run s.scm)" = 42 ] && [ "$a" = "$(ls -i $kept/s.run.so)" ] || fail "one part"
    sed -i 's/40/41/' s.scm; [ "$("$tower" run s.scm)" = 43 ] || fail "one part, changed"
    [ "$(ls -A $kept | tr '\n' ' ')" = 's.run s.run.c s.run.so ' ] || fail "one part, but there is $(ls -A $kept)"
    [ $failed = 0 ]
) || failed=1
[ $failed = 0 ] && echo "programs that are kept: ok"
exit $failed
