#!/bin/sh
# Does tools/count-checks compile a program with libraries, whose procedures have names such as (srfi 69)hash-table-ref,
# and does it say in which procedure a test is? The program must do the same as without it.
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d) && trap 'rm -rf "$tmp"' EXIT || exit 1
cat >"$tmp/table.scm" <<'END'
(import (scheme base) (scheme write) (srfi 1) (srfi 69))
(define table (make-hash-table equal?))
(define (note! k) (hash-table-set! table k (+ 1 (hash-table-ref/default table k 0))))
(for-each note! (iota 100))
(for-each note! (iota 50))
(write (fold + 0 (map (lambda (k) (hash-table-ref table k (lambda () 1000))) (iota 101))))
END
OPT=-O0 "$root/tools/count-checks" -o "$tmp/table" "$tmp/table.scm" 2>"$tmp/errors" || { echo "count-checks: not compiled"; head -5 "$tmp/errors"; exit 1; }
[ "$(TOWER_CORES=1 CHECKS="$tmp/checks" "$tmp/table")" = 1150 ] || { echo "count-checks: another result"; exit 1; }
# Each of the 150 calls asks whether it got a table. (hash-table-ref itself is inlined.)
awk -F'\t' '$9 == "(srfi 69)hash-table-ref/default" && $2 >= 150 { found = 1 } END { exit !found }' "$tmp/checks" ||
    { echo "count-checks: no test in (srfi 69)hash-table-ref/default"; cut -f9 "$tmp/checks" | sort | uniq -c | sort -rn | head; exit 1; }
echo "count-checks: ok"
