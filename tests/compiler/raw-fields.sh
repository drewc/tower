#!/bin/sh
# raw-fields.sh COMMAND ...: fields that only get flonums are raw doubles (docs/FLONUMS.md), also if the test that makes sure of it ends in a
# procedure that does not return: `tower --to ir' must name %record-ref-flonum. And the type of a record is tested as rarely if code that runs before
# its definition mentions a user of it as if the type came first (`types-first' in src/optimize.scm). COMMAND compiles, such as bin/tower.
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
failed=0
try() {                                 # language, how the test ends, wanted: yes or no
    case $1 in
    core) echo "(define-record one it) (define flo? flonum?) (define show print)" ;;
    tower) echo "(import (scheme base) (tower declare) (scheme process-context) (scheme write))
                (define-record-type one (make-one it) one? (it one-it set-one-it!)) (define flo? flonum?) (define (show x) (display x))" ;;
    esac > "$tmp/a.scm"
    cat >> "$tmp/a.scm" <<END
(define (sure x) (if (flo? x) x $2))
(define v (vector 1.5 2.5))
(define (change! o) (set-one-it! o (+ (one-it o) 1.0)) o)
(do ((i 0 (+ i 1))) ((= i 2)) (show (one-it (change! (make-one (sure (vector-ref v i)))))))
END
    language=$1 ending=$2 wanted=$3
    TOWER_LANGUAGE=$language $compile --to ir "$tmp/a.scm" > "$tmp/ir" || { echo "FAILED: does not compile: $language, $ending"; failed=1; return; }
    if grep -q '%record-ref-flonum' "$tmp/ir"; then found=yes; else found=no; fi
    [ $found = $wanted ] || { echo "FAILED: raw field: $found instead of $wanted, $language, $ending"; failed=1; }
}
compile=$*
try core '0.0' yes
try core '(exit 1)' yes
try core "'none" no
try tower '0.0' yes
try tower '(exit 1)' yes
try tower '(error "not a flonum:" x)' yes
try tower '(raise x)' yes
try tower "'none" no
tests() {                               # what comes before the type, what after it: how many tests of a type are in the IR
    cat > "$tmp/a.scm" <<END
(import (scheme base) (scheme write))
$1
(define-record-type cursor (make at line) cursor? (at at set-at!) (line line set-line!))
$2
(define (next! s) (set-at! s (+ (at s) 1)) (set-line! s (+ (line s) 1)) (at s))
(define c (make 0 0))
(do ((i 0 (+ i 1))) ((= i 10)) ((vector-ref table 0) c))
(display (line c))
END
    $compile --to ir "$tmp/a.scm" | grep -o '%record?' | wc -l
}
table='(define table (vector-map (lambda (x) x) (vector (lambda (s) (next! s)))))'
before=$(tests "$table" "") after=$(tests "" "$table")
[ "$before" = "$after" ] || { echo "FAILED: $before tests of a type instead of $after if a table comes before it"; failed=1; }
# A whole program with its library: one copy of code for a constant, where no way is taken that reads a record, is enough to lose all raw fields (src/thread.scm)
TOWER_LANGUAGE=core $compile -c "$(dirname "$0")/../threads/records.scm" -o "$tmp/records.c"
[ "$(grep -c '[^_]RECORD_DOUBLE' "$tmp/records.c")" -ge 7 ] || { echo "FAILED: no raw fields in tests/threads/records.scm, compiled with its library"; failed=1; }
[ $failed = 0 ] && echo "raw fields: ok"
exit $failed
