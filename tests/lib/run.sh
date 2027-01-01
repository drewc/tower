#!/bin/sh
# Test the library:
#
#     tests/lib/run.sh [-f] ["command that runs programs"]
#
# The command is given a program and its arguments. By default the program is
# compiled. With -f, do more: long runs, many random cases.
export TOWER_LANGUAGE=core              # of files without imports

here=$(cd "$(dirname "$0")" && pwd)
full= numbers=1000 fuzz=3000 limit=600
if [ "$1" = -f ]; then full=full numbers=20000 fuzz=100000 limit=1800; shift; fi
runner=${1:-$here/../../tools/compile-and-run}
[ "$QUICK" ] && runner="$here/../../bin/tower run"      # in `make check': the library that is there already
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM                  # with the line above: clean up then, too
failed=0

# Tests run a few at a time, each writing to its own file; `report` prints the
# results in order. The first run of a program also compiles it, so programs used
# several times come first once.
jobs=0
job() {                                 # job command arg...: start it
    jobs=$((jobs + 1))
    mkdir "$tmp/$jobs"
    ( export JOBS=1; out=$tmp/$jobs; "$@" >"$out/report" 2>&1 || : >"$out/failed" ) &
    [ $((jobs % ${JOBS:-4})) = 0 ] && wait
}
report() {
    wait
    for i in $(seq $jobs); do
        cat "$tmp/$i/report"
        [ -e "$tmp/$i/failed" ] && failed=$((failed + 1))
    done
}

run() {                                 # run test arg...
    test=$1; shift
    printf '%-14s' "$test"
    # $runner is unquoted: it may have arguments of its own
    timeout $limit $runner "$here/$test.scm" "$@" $full >"$out/out" 2>&1
    status=$?
    if [ $status = 0 ]; then
        tail -n 1 "$out/out"
    else
        [ $status = 124 ] && echo "TIMEOUT after $limit s" || echo "FAILED, status $status"
        tail -n 40 "$out/out" | sed 's/^/    /'
        return 1
    fi
}

# Ways to end a program: expected status, output, first line of the errors (a
# backtrace may follow).
ending() {
    printf '%-14s' "ending"
    timeout $limit $runner "$here/ending.scm" "$1" >"$out/out" 2>"$out/err"
    status=$?
    if [ "$status" = "$2" ] && [ "$(cat "$out/out")" = "$3" ] && [ "$(grep -v ": warning: " "$out/err" | head -n 1)" = "$4" ]; then
        echo "$1: ok"
    else
        echo "$1: FAILED, status $status, output: $(cat "$out/out"), errors: $(cat "$out/err")"
        return 1
    fi
}

numbers_file=
if command -v python3 >/dev/null; then
    python3 "$here/gen-numbers.py" $numbers >"$tmp/numbers"
    numbers_file=$tmp/numbers
else
    echo "python3 not found: no comparison with its conversions of numbers"
fi

job run test-macros
job run test-case-lambda
job run test-dynamic
job run test-clauses
job run test-base
job run test-hash
job run test-errors
mkdir "$tmp/io"
job run test-io "$tmp/io"
job run test-files "$tmp/io"
job run test-eval
job run test-flonums
job run test-numbers $numbers_file
job run fuzz-reader $fuzz 1
job ending normally 0 "some output" ""
wait
job run fuzz-reader $fuzz 2
job ending exit 3 "some output" ""
job ending error 70 "some output" 'error: it failed: (1 "two")'
job ending trap 70 "some output" "error: car: not a pair: 5"
[ "$QUICK" ] || job ending twice 70 "some output" "error: "      # it replaces a procedure of the library: only possible if that is compiled with it
job ending hook 9 "some output" "my hook: it failed:"
report

[ $failed = 0 ] && echo "library: all tests passed" || { echo "library: $failed test programs failed"; exit 1; }
