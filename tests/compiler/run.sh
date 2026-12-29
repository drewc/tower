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
#@ direct
$limited "$root/tools/compile-and-run" "$here/direct.scm"
#@ direct-checked long
CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768" OPT=-O1 $limited "$root/tools/compile-and-run" "$here/direct.scm" 20000
#@ leaves
$limited "$root/tools/compile-and-run" "$here/leaves.scm"
#@ leaves-checked long
CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768" OPT=-O1 $limited "$root/tools/compile-and-run" "$here/leaves.scm" 5000
#@ calls
$limited "$root/tools/compile-and-run" "$here/calls.scm"
#@ calls-checked
CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768" OPT=-O1 $limited "$root/tools/compile-and-run" "$here/calls.scm" 2000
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
#@ slow-arithmetic-checked long
CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768" OPT=-O1 $limited "$root/tools/compile-and-run" "$here/slow-arithmetic.scm"
#@ lazy-tests-checked
CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=32768" OPT=-O1 $limited "$root/tools/compile-and-run" "$here/lazy-tests.scm"
#@ lazy-tests
$limited "$root/tools/compile-and-run" "$here/lazy-tests.scm"
#@ macro-names
"$root/build/seed" "$root/src/main.scm" "$here/macro-names.scm" --library "$root/lib/" -o "$tmp/seed.c"
"$root/build/tower-compiler" "$here/macro-names.scm" --library "$root/lib/" -o "$tmp/compiled.c"
cmp "$tmp/seed.c" "$tmp/compiled.c"
[ "$($limited "$root/tools/compile-and-run" "$here/macro-names.scm")" = "(6 ((1 . 2)) (3 4) #t)" ]
#@ ir-again
# The IR is written, read, and compiled: that must give the same C. The compiler, a program with many kinds of operations, and one in R7RS
again() { "$root/build/$1" "$2" --library "$root/lib/" -o "$tmp/direct.c"; TOWER_IR_AGAIN=1 "$root/build/$1" "$2" --library "$root/lib/" -o "$tmp/again.c"; cmp "$tmp/direct.c" "$tmp/again.c"; }
again tower-compiler "$root/src/main.scm"; again tower-compiler "$here/places.scm"; again tower-r7rs "$root/tests/r7rs/tower-counted-loops.scm"
again tower-r7rs "$root/tests/r7rs/6.2-complex.scm"
echo "the IR, written and read: the same C"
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
#@ unsafe long
python "$here/fuzz/unsafe.py" --first 1000 --count 200
