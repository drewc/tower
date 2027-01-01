#!/bin/sh
# Test the compiler: first the programs that were once compiled wrongly, run by
# the seed and compiled, also with the checks of the runtime; then about a hundred
# random programs, and 2000 in R7RS that need no C compiler; the tests that remain in loops; the closures and calls that inlining leaves; the size of the C for long procedures, and of ordinary programs. To look for new bugs: make fuzz.
export TOWER_LANGUAGE=core              # of files without imports
here=$(cd "$(dirname "$0")" && pwd)
root=$here/../..
export JOBS="${JOBS:-3}"
set -e

# A program that is compiled wrongly may do anything. For each: 10 minutes with
# compilation, 2 GB, and 1 MB of output.
if command -v python3 >/dev/null; then limited="$here/fuzz/limited.py 600 2000"
else limited="timeout 600"; fi

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM                  # with the line above: clean up then, too
python() { if command -v python3 >/dev/null; then python3 "$@"; else echo "python3 not found: $1 left out"; fi; }

#@ regressions-seed
$limited "$root/build/seed" "$here/regressions.scm"
#@ scopes-seed
$limited "$root/build/seed" "$here/scopes.scm"               # the parts of the expander for R7RS
#@ scopes
$limited "$root/tools/compile-and-run" "$here/scopes.scm"
#@ test-case-lambda-seed
$limited "$root/build/seed" "$here/../lib/test-case-lambda.scm"
#@ regressions long
$limited "$root/tools/compile-and-run" "$here/regressions.scm"
#@ regressions-checked long
CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=131072" OPT=-O1 $limited "$root/tools/compile-and-run" "$here/regressions.scm"
#@ whole
"$here/whole.sh"                                            # programs with --whole, where kinds of objects are missing
#@ facts-seed
$limited "$root/build/seed" "$here/facts.scm"
#@ facts
$limited "$root/tools/compile-and-run" "$here/facts.scm"
#@ exits-seed
$limited "$root/build/seed" "$here/exits.scm"                 # 1000 turns: its memory grows with their square
#@ exits
$limited "$root/tools/compile-and-run" "$here/exits.scm" 1000000
#@ exits-checked long
CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768" OPT=-O1 $limited "$root/tools/compile-and-run" "$here/exits.scm" 100000
#@ unwinding
$limited "$root/tools/compile-and-run" "$here/unwinding.scm"
#@ unwinding-checked long
CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768" OPT=-O1 $limited "$root/tools/compile-and-run" "$here/unwinding.scm" 20000
#@ places
$limited "$root/tools/compile-and-run" "$here/places.scm"
#@ places-checked long
TOWER_CHECK_TYPES=1 CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768" OPT=-O1 $limited "$root/tools/compile-and-run" "$here/places.scm"
#@ in-place-seed
$limited "$root/build/seed" "$here/in-place.scm"
#@ in-place
$limited "$root/tools/compile-and-run" "$here/in-place.scm" 1000000
#@ in-place-ir
python "$here/in-place.py"                               # what is gone, and what stays
#@ in-place-checked long
TOWER_CHECK_TYPES=1 CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768" OPT=-O1 $limited "$root/tools/compile-and-run" "$here/in-place.scm" 5000
#@ direct
$limited "$root/tools/compile-and-run" "$here/direct.scm"
#@ direct-checked long
CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768" OPT=-O1 $limited "$root/tools/compile-and-run" "$here/direct.scm" 20000
#@ direct-stopped
# every nth test that can stop a direct function does: docs/DIRECT.md
stopped() { OPTIONS=--whole TOWER_STOPS=1 CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768 -DSTOP_EVERY=$1" OPT=-O0 $limited "$root/tools/compile-and-run" "$here/direct.scm"; }
stopped 1
#@ direct-stopped-often long
stopped() { OPTIONS=--whole TOWER_STOPS=1 CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768 -DSTOP_EVERY=$1" OPT=-O0 $limited "$root/tools/compile-and-run" "$here/direct.scm"; }
for n in 2 3 7 101; do stopped $n; done
#@ doubles
$limited "$root/tools/compile-and-run" "$here/doubles.scm"
#@ doubles-checked long
# blocks of 32768 bytes are too small for direct functions with doubles: they would never run (TRY_DIRECT_BOXING in runtime/c/vm.h)
CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=131072" OPT=-O1 $limited "$root/tools/compile-and-run" "$here/doubles.scm" 20000
#@ doubles-stopped
OPTIONS=--whole TOWER_STOPS=1 CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=131072 -DSTOP_EVERY=3" OPT=-O0 $limited "$root/tools/compile-and-run" "$here/doubles.scm" 2000
#@ doubles-stopped-often long
stopped() { OPTIONS=--whole TOWER_STOPS=1 CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=131072 -DSTOP_EVERY=$1" OPT=-O0 $limited "$root/tools/compile-and-run" "$here/doubles.scm" 2000; }
for n in 1 2 7 101; do stopped $n; done
#@ leaves
$limited "$root/tools/compile-and-run" "$here/leaves.scm"
#@ leaves-checked long
CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768" OPT=-O1 $limited "$root/tools/compile-and-run" "$here/leaves.scm" 5000
#@ calls
$limited "$root/tools/compile-and-run" "$here/calls.scm"
#@ calls-checked
CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768" OPT=-O1 $limited "$root/tools/compile-and-run" "$here/calls.scm" 2000
#@ again
$limited "$root/tools/compile-and-run" "$here/again.scm"
#@ again-checked
for options in "" --small; do
    OPTIONS=$options CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768" OPT=-O1 $limited "$root/tools/compile-and-run" "$here/again.scm" 3000
done
#@ clauses
$limited "$root/tools/compile-and-run" "$here/clauses.scm" 20000
#@ clauses-checked
for cores in 1 3 16; do
    CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768" OPT=-O1 TOWER_CORES=$cores $limited "$root/tools/compile-and-run" "$here/clauses.scm" 2000
done
#@ lists
$limited "$root/tools/compile-and-run" "$here/lists.scm" 20000
#@ lists-checked
for cores in 1 3 16; do
    CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768" OPT=-O1 TOWER_CORES=$cores $limited "$root/tools/compile-and-run" "$here/lists.scm" 2000
done
#@ still
CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768" OPT=-O1 "$root/bin/tower" --whole "$here/still.scm" -o "$tmp/still"
for cores in 1 4; do TOWER_CORES=$cores $limited "$tmp/still" 1500; done
#@ slow-arithmetic-checked long
CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768" OPT=-O1 $limited "$root/tools/compile-and-run" "$here/slow-arithmetic.scm"
#@ lazy-tests-checked
CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768" OPT=-O1 $limited "$root/tools/compile-and-run" "$here/lazy-tests.scm"
#@ lazy-tests
$limited "$root/tools/compile-and-run" "$here/lazy-tests.scm"
#@ resumed
$limited "$root/tools/compile-and-run" "$here/resumed.scm"
for cores in 1 3; do OPTIONS=--small TOWER_CORES=$cores $limited "$root/tools/compile-and-run" "$here/resumed.scm"; done
#@ resumed-checked
for cores in 1 3 16; do
    OPTIONS=--small CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768" OPT=-O1 TOWER_CORES=$cores $limited "$root/tools/compile-and-run" "$here/resumed.scm" 20000
done
#@ small-checked
# With --small, less is copied: other segments, other tests
( export OPTIONS=--small CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768" OPT=-O1
$limited "$root/tools/compile-and-run" "$here/lists.scm" 2000
$limited "$root/tools/compile-and-run" "$here/calls.scm" 2000
$limited "$root/tools/compile-and-run" "$here/leaves.scm" 5000
$limited "$root/tools/compile-and-run" "$here/direct.scm" 20000
$limited "$root/tools/compile-and-run" "$here/lazy-tests.scm" )
#@ macro-names
"$root/build/seed" "$root/src/main.scm" "$here/macro-names.scm" --library "$root/lib/" -o "$tmp/seed.c"
"$root/build/tower-compiler" "$here/macro-names.scm" --library "$root/lib/" -o "$tmp/compiled.c"
cmp "$tmp/seed.c" "$tmp/compiled.c"
[ "$($limited "$root/tools/compile-and-run" "$here/macro-names.scm")" = "(6 ((1 . 2)) (3 4) #t)" ]
#@ ir-again
# The IR is written, read, and compiled: that must give the same C. A program with many kinds of operations, and two in R7RS
again() { "$root/build/$1" "$2" --library "$root/lib/" -o "$tmp/direct.c"; TOWER_IR_AGAIN=1 "$root/build/$1" "$2" --library "$root/lib/" -o "$tmp/again.c"; cmp "$tmp/direct.c" "$tmp/again.c"; }
again tower-compiler "$here/places.scm"; again tower-r7rs "$root/tests/r7rs/tower-counted-loops.scm"
again tower-r7rs "$root/tests/r7rs/6.2-complex.scm"
# For the other collector the back end asks for more: the types of what is stored
( export TOWER_GC=generational; again tower-compiler "$here/places.scm"; again tower-r7rs "$root/tests/r7rs/tower-counted-loops.scm" )
echo "the IR, written and read: the same C"
#@ counted-tests
# A replay counts the tests of generated code. A call that returned to one segment with a test and to one without, depending on where it was made, would
# make the count of a run that is observed another one: then the compiler stops.
for options in "" --small; do
    "$root/build/tower-compiler" $options "$here/calls.scm" --library "$root/lib/" --replay-build -o "$tmp/counted.c"
    "$root/build/tower-compiler" $options "$root/src/main.scm" --library "$root/lib/" --replay-build -o "$tmp/counted.c"
done
echo "tests that are counted: the same on all ways"
#@ library
# (tower compiler): several compilations in one process, passes; and the same as from the command line
set -- "$root/tests/r7rs/6.2-inline.scm" "$root/tests/r7rs/4.3-macros.scm" "$root/tests/r7rs/5-structure.scm"
TOWER_LANGUAGE=tower "$root/bin/tower" run "$here/library.scm" "$tmp" "$@"
n=1; for file; do
    for stage in core optimized lowered ir; do
        TOWER_LANGUAGE=tower "$root/bin/tower" --to $stage "$file" -o "$tmp/printed"
        cmp "$tmp/printed" "$tmp/$n.$stage"
    done
    n=$((n + 1))
done
[ "$("$tmp/by-hand")" = 42 ]
"$tmp/from-text"
echo '(display "never")' >"$tmp/simple.scm"
! CC=no-such-cc TOWER_LANGUAGE=tower "$root/bin/tower" run "$tmp/simple.scm" >"$tmp/message" 2>&1
grep "^error: there is no C compiler: no-such-cc cannot be found" "$tmp/message"
#@ segments
# --to segments: a loop that calls something goes round in the segment behind the call, which finds f where it was
# (`there'). Each test of an operation is a form of its own, and made once: %car needs none after that of %cdr
cat >"$tmp/sum-of.scm" <<'END'
(define (sum-of f l) (let loop ((l l) (sum 0)) (if (null? l) sum (loop (cdr l) (%fx+ sum (f (car l)))))))
(define fs (list vector-length car))
(for-each (lambda (f) (print (sum-of f (list (vector 1) (vector 2))))) fs)
END
"$root/bin/tower" --core --to segments "$tmp/sum-of.scm" | sed -n '/^(segments sum-of/,$p' | sed 's/\.[0-9][0-9]*//g' >"$tmp/segments"
cmp "$tmp/segments" - <<'END'
(segments sum-of
  ((start entry) (f l) (frame) (space 0) (loop loop (l sum) (l '0) (if (null? l) (return sum) (do (%check ((pair? l)) cdr l #f) (let .t (%cdr l) (let .t (%car l) (call .v f (.t) r1 (frame sum .t f)))))) (no-test) ()))
  ((r1 return) (.v) (frame sum .t f) (credit 1) (let .t (%fx+ sum .v) (goto loop .t .t)) (copy loop (l sum) (no-test) (if (null? l) (return sum) (do (%check ((pair? l)) cdr l #f) (let .t (%cdr l) (let .t (%car l) (call .v (unchecked f) (.t) r1 (frame sum .t (there f))))))))))
END
#@ ir-again-compiler long
# The compiler itself, 7 s. What it has and the others have not: more of the same kinds
again() { "$root/build/$1" "$2" --library "$root/lib/" -o "$tmp/direct.c"; TOWER_IR_AGAIN=1 "$root/build/$1" "$2" --library "$root/lib/" -o "$tmp/again.c"; cmp "$tmp/direct.c" "$tmp/again.c"; }
again tower-compiler "$root/src/main.scm"
#@ raw-fields
"$here/raw-fields.sh" "$root/bin/tower"
#@ tables
"$here/tables.sh" "$root/bin/tower"
#@ records
python "$here/records.py"
#@ checks
python "$here/checks.py"
#@ polls
python "$here/polls.py"
#@ declare
python "$here/declare.py"
#@ inline
python "$here/inline.py"
#@ counts
"$here/counts.sh"
#@ ranges long
python "$here/fuzz/ranges.py" --count 2
#@ sizes long
python "$here/sizes.py"
#@ test_limits
python "$here/fuzz/test_limits.py"
#@ planted
python "$here/fuzz/planted.py" --check      # is the code still there that it replaces?
#@ fuzz-gc-eval long
python "$here/fuzz/fuzz.py" --build "$tmp/fuzz" --first 0 --count 120 --batch 30 --jobs "$JOBS" --modes gc,eval
#@ fuzz-r7rs-eval
python "$here/fuzz/fuzz.py" --build "$tmp/fuzz" --first 0 --count 2000 --batch 200 --jobs "$JOBS" --modes r7rs-eval
#@ fuzz-control-r7rs-eval long
python "$here/fuzz/fuzz.py" --build "$tmp/fuzz" --control --first 0 --count 1000 --batch 200 --jobs "$JOBS" --modes r7rs-eval
#@ fuzz-control-r7rs-separate long
python "$here/fuzz/fuzz.py" --build "$tmp/fuzz" --control --first 0 --count 100 --batch 50 --jobs "$JOBS" --modes r7rs-separate
#@ fuzz-records-gc long
TOWER_CHECK_TYPES=1 python "$here/fuzz/fuzz.py" --build "$tmp/fuzz" --records --first 0 --count 120 --batch 30 --jobs "$JOBS" --modes gc
#@ fuzz-direct-gc long
python "$here/fuzz/fuzz.py" --build "$tmp/fuzz" --direct --first 0 --count 60 --batch 30 --jobs "$JOBS" --modes gc
#@ fuzz-direct-stops long
python "$here/fuzz/fuzz.py" --build "$tmp/fuzz" --direct --first 5000 --count 60 --batch 30 --jobs "$JOBS" --modes stops-1,stops-3
#@ fuzz-direct-wide long
python "$here/fuzz/fuzz.py" --build "$tmp/fuzz" --direct --first 10000 --count 60 --batch 30 --jobs "$JOBS" --modes wide,wide-stops-1,wide-stops-3
#@ unsafe long
python "$here/fuzz/unsafe.py" --first 1000 --count 200
