#!/bin/sh
# Exact numbers: what programs can rely on, then many random numbers compared with
# Python's. Also run by `tower run' and by the REPL; with several threads; with the checks
# of the runtime and tiny blocks, so that there are collections all the time; and with
# sanitizers. With -f, more and larger numbers.
export TOWER_LANGUAGE=core              # of files without imports
here=$(cd "$(dirname "$0")" && pwd)
root=$here/../..
count=600 rounds=1 largest=701
[ "$1" = -f ] && count=5000 rounds=5 largest=5000
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM                  # with the line above: clean up then, too
failed=0
fail() { failed=1; echo "FAILED: $1${2:+, status $2}"; }     # status 124: the time limit

c() { [ -e "$tmp/$1.c" ] || "$root/bin/tower" -c "$here/$1.scm" -o "$tmp/$1.c" || exit 1; }
variant() {                             # name flags program
    c $3
    ${CC:-gcc} -std=gnu2x -w -I"$root/runtime/c" $2 "$tmp/$3.c" "$root"/runtime/c/*.c -o "$tmp/$1" -lpthread -lm -ldl || exit 1
}
run() { timeout 300 "$tmp/$1" >"$tmp/out" 2>&1 || { fail "$1${2:+, cores: $2}" $?; tail -n 20 "$tmp/out"; }; }
all_cores() { for cores in 1 3 ""; do TOWER_CORES=$cores run $1 ${cores:-all}; done; echo "numbers: $1 done"; }
export TSAN_OPTIONS="suppressions=$root/tests/threads/tsan.supp"
compared() {                            # program seed count largest
    command -v python3 >/dev/null || { echo "python3 not found: nothing to compare with"; return; }
    timeout 600 python3 "$here/compare.py" "$tmp/$1" $2 $3 $4 || fail "$1, seed $2" $?
}
tiny="-O1 -DBLOCK_BYTES=32768 -DCHECK_HEAP"

three_ways() {                          # program sanitizer
    TOWER_CHECK_TYPES=1 "$root/bin/tower" -c "$here/$1.scm" -o "$tmp/$1.c" && "$root/bin/tower" "$here/$1.scm" -o "$tmp/$1-separate" || exit 1
    variant $1-tiny "$tiny" $1; variant $1-sanitizer "-O1 -g $2" $1
    for v in $1-tiny $1-separate $1-sanitizer; do run $v; done
}

# Each variant takes GCC up to 600 MB.
#@ plain long
variant plain -O2 numbers; all_cores plain
#@ tiny long
variant tiny "$tiny" numbers; all_cores tiny
#@ addresses long
variant addresses "-O1 -g -fsanitize=address,undefined" numbers; all_cores addresses
#@ races long
variant races "-O1 -g -fsanitize=thread" numbers; all_cores races
#@ elementary
variant elementary -O2 elementary; run elementary
#@ elementary-fused long
# The same bits if the C compiler may fuse products and sums
variant elementary-fused "-O3 -march=native -ffp-contract=fast" elementary; run elementary-fused
#@ elementary-tables
if command -v python3 >/dev/null; then python3 "$here/elementary.py" >"$tmp/out" 2>&1 || { fail elementary.py $?; cat "$tmp/out"; }; fi
#@ flonums long
variant flonums -O2 flonums; run flonums
"$root/bin/tower" -s "$here/flonums.scm" -o "$tmp/flonums-separate" || exit 1
run flonums-separate
#@ flonums-tiny long
variant flonums-tiny "$tiny" flonums; run flonums-tiny
#@ forms long
"$root/bin/tower" -s "$here/space.scm" -o "$tmp/space" || exit 1
[ "$(TOWER_MEMORY=60 TOWER_CORES=1 timeout 60 "$tmp/space" 2>&1)" = "691841200716869941505 2361183241434822606848 0" ] || fail "a loop needs more and more memory"
timeout 300 "$root/bin/tower" run "$here/numbers.scm" >"$tmp/out" 2>&1 || { fail "tower run" $?; tail -n 20 "$tmp/out"; }
timeout 60 "$root/bin/tower" <"$here/repl.in" >"$tmp/raw" 2>&1; status=$?
sed 's/ in [0-9]* ms$//' "$tmp/raw" >"$tmp/repl"
[ "$1" = --accept ] && cp "$tmp/repl" "$here/repl.expected"
diff "$here/repl.expected" "$tmp/repl" || fail REPL $status
# Without the form there are no such numbers; and it must come first.
printf '(print (quote 1/2)) (print (symbol? (quote 1/2)))' >"$tmp/core.scm"
[ "$("$root/bin/tower" run "$tmp/core.scm" | tr '\n' ' ')" = "1/2 #t " ] || fail "1/2 in a program without exact numbers"
# A module without them can call, by itself or inlined, what the library with them replaces.
mkdir "$tmp/hooks"; echo '(export same?) (define (same? a b) (%same-number? a b))' >"$tmp/hooks/m.scm"
echo '(exact-numbers) (use "m.scm") (print (same? 1/2 1/2) (same? 1/2 1/3))' >"$tmp/hooks/main.scm"
[ "$("$root/bin/tower" run "$tmp/hooks/main.scm" 2>&1)" = "#t#f" ] || fail "a module without exact numbers in a program with them"
printf '(define x 1)\n(exact-numbers)\n' >"$tmp/late.scm"
"$root/bin/tower" -c "$tmp/late.scm" -o "$tmp/late.c" 2>&1 | grep -q "must be the first form" || fail "(exact-numbers) in the middle"
# Warnings know the names that the form brings, and their arguments; without it, they are unbound.
uses='(define (f) (exact-integer-sqrt 5)) (define (g) (exact-integer-sqrt 1 2)) (define (h) (nosuch 1/2)) (define (square) 1) (square)'
for form in '(exact-numbers)' ''; do echo "$form $uses" >"$tmp/uses.scm"; "$root/bin/tower" -c "$tmp/uses.scm" -o "$tmp/uses.c" 2>&1 | sed 's/^.*warning: //'; done >"$tmp/out"
diff - "$tmp/out" <<'END' || fail "warnings"
exact-integer-sqrt takes 1 argument, here it gets 2
unbound variable: nosuch
unbound variable: exact-integer-sqrt
unbound variable: nosuch
unbound variable: 1/2
END
# In the debugger, what is typed has the numbers of the program, and its variables.
echo "(exact-numbers) (define (square x) (list 'mine x)) (define (f x) (list (error \"stop\") x)) (f (expt 2 70))" >"$tmp/stop.scm"
printf '(* x x)\n(square 1/2)\n(exact-integer-sqrt x)\n' | "$root/bin/tower" debug "$tmp/stop.scm" 2>&1 | grep '^[0-9]*> ' | tr '\n' ' ' >"$tmp/out"
grep -qF '1> 1393796574908163946345982392040522594123776 1> (mine 1/2) 1> (34359738368 . 0)' "$tmp/out" || { fail "debugger"; cat "$tmp/out"; }
echo "numbers: run and REPL done"
#@ calculator long
variant calculator -O2 calculator
for seed in $(seq $rounds); do compared calculator $seed $count $largest; done
#@ calculator-r7rs long
variant calculator-r7rs -O1 calculator-r7rs
for seed in $(seq $rounds); do compared calculator-r7rs $seed $count $largest; done
#@ calculator-tiny long
variant calculator-tiny "$tiny" calculator
compared calculator-tiny 100 $((count / 4)) 300
#@ complex
# Complex numbers: in a program that imports (scheme complex), where a flonum loop may meet them
"$root/bin/tower" "$here/complex.scm" -o "$tmp/complex" || exit 1
for seed in $(seq $rounds); do
    ! command -v python3 >/dev/null || timeout 600 python3 "$here/complex.py" "$seed" "$((count / 4))" "$tmp/complex" || fail "complex numbers, seed $seed" $?
done
# Corners: three ways to compute the same; kernels: a transform and a polynomial, with complex and with real numbers. Also with
# tiny blocks, with what src/places.scm claims tested, and with the library compiled before; and with sanitizers.
#@ complex-corners long
three_ways complex-corners "-fsanitize=thread"       # it has threads
#@ complex-kernels long
three_ways complex-kernels "-fsanitize=address,undefined -fno-sanitize=float-divide-by-zero"
#@end
[ $failed = 0 ] && echo "numbers: all tests passed"
exit $failed
