#!/bin/sh
# Test the seed interpreter. Usage: tests/seed/run.sh [--accept]
#
#   golden/*.scm   programs, with their expected output and exit status in *.out
#   errors.txt     small wrong programs, with the message they must produce
#
# Golden tests run with the optimized build, and, except for the big one, with
# a build that has ASan and UBSan, collecting garbage at *every* opportunity.
# If Gambit is there, it must agree. --accept rewrites the .out files (review
# them!).

here=$(cd "$(dirname "$0")" && pwd)
root=$here/../..
build=$root/build/seed-tests
failures=0
count=0

mkdir -p "$build"
flags="-std=gnu11 -Wall -Wextra -Werror"
made=$({ echo "${CC:-gcc} $flags"; ${CC:-gcc} -v; cat "$root/seed/seed.c" "$0"; } 2>&1 | sha256sum)
if [ "$made" != "$(cat "$build/made" 2>/dev/null)" ]; then      # neither the seed nor gcc is what it was last time
    rm -f "$build/made"
    ${CC:-gcc} $flags -O2 -o "$build/seed" "$root/seed/seed.c" -lm || exit 1
    ${CC:-gcc} $flags -O1 -g -fsanitize=address,undefined -fno-sanitize-recover=all -o "$build/seed-asan" "$root/seed/seed.c" -lm || exit 1
    echo "$made" >"$build/made"
fi

# check label expected-file actual-file
check() {
    count=$((count + 1))
    if ! cmp -s "$2" "$3"; then
        failures=$((failures + 1))
        echo "FAIL: $1"
        diff -a "$2" "$3" | head -10
    fi
}

# run command...  prints everything the command prints, then its exit status
run() {
    "$@" 2>&1
    echo "[exit $?]"
}

cd "$here/golden" || exit 1
for test in *.scm; do
    name=${test%.scm}
    args="a $build/tmp-file x"
    run "$build/seed" "$test" $args > "$build/$name.out"
    if [ "$1" = --accept ]; then cp "$build/$name.out" "$name.out"; continue; fi
    check "$name" "$name.out" "$build/$name.out"
    [ "$name" = big ] && continue
    SEED_GC_STRESS=0 run "$build/seed-asan" "$test" $args > "$build/$name.stress"
    check "$name (ASan, GC stress)" "$name.out" "$build/$name.stress"
    case $name in seed-only) continue;; esac
    if command -v gsi > /dev/null; then
        run gsi "$root/tests/gambit/run.scm" "$PWD/$test" $args > "$build/$name.gambit"
        check "$name (Gambit)" "$name.out" "$build/$name.gambit"
    fi
done

# One wrong program per line:  program => first line of stderr
mkdir -p "$build/errors"
cd "$build/errors" || exit 1
grep -v '^# ' "$here/errors.txt" | while IFS= read -r line; do
    printf '%b' "${line% => *}" > p
    printf '%s\n[exit 70]\n' "${line##* => }" > expected
    for seed in seed seed-asan; do
        SEED_GC_STRESS=0 "../$seed" p 2> stderr
        status=$?
        { head -n 1 stderr; echo "[exit $status]"; } > actual
        cmp -s expected actual || { echo "FAIL: $line"; echo "$seed:"; cat actual; }
    done
done > ../errors.log
cat ../errors.log
count=$((count + $(grep -vc '^# ' "$here/errors.txt")))
failures=$((failures + $(grep -c '^FAIL' ../errors.log)))

echo "seed: $count tests, $failures failures"
[ "$failures" = 0 ]
