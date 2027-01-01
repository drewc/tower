#!/bin/sh
# Memory may end at any moment, also while an earlier error still holds much of it: so try several limits. Each result
# must be right or an error; the program must go on (status 0), and stay within the limit but for its own 40 MB.
#
#     limits.sh [compiler]
cd "$(dirname "$0")/../.." || exit 1
compiler=${1:-build/tower-compiler} tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT
failures=0
# How many errors there are, and so how many levels the REPL has at the end, may change with every megabyte.
try() { session limits 2 "$@"; session limits-wide 1 "$@"; }
session() {   # input, errors at least, megabytes; the rest is for env
    input=$1 least=$2 limit=$3; shift 3
    env TOWER_MEMORY="$limit" "$@" "$compiler" --library lib/ --repl < tests/debug/$input.in > "$tmp" 2>&1 &
    # Whoever ignores the limit could take all the memory of the machine: watch it, for at most a minute.
    tenths=0 pid=$!
    while used=$(awk '/^VmRSS/ { print int($2 / 1024) }' /proc/$pid/status 2>/dev/null) && [ "$used" ]; do
        [ "$used" -lt $((limit + 200)) ] && [ $tenths -lt 600 ] || kill -9 $pid
        sleep 0.1; tenths=$((tenths + 1))
    done
    wait $pid; status=$?
    awk -v status=$status -v least=$least -v most=$((limit + 40)) '
        { sub(/^([0-9]*> )+/, "") }
        /^error: out of memory$/ { errors++ }
        /^error/ && !/^error: out of memory$/ || /^fatal/ { print; bad = 1 }
        /^[0-9]+$/ { if ($0 !~ /^(1001|10001|50001|100001)$/) { print "wrong: " $0; bad = 1 } }
        /^peak/ { for (i = 2; i <= NF; i++) if ($i ~ /^[0-9]+$/) peak = $i / 1024 }
        END { if (peak > most) print "used MB: " peak
              exit bad || status || errors < least || !peak || peak > most }' "$tmp" ||
        { echo "limits: FAILED, $input at $limit MB $*, status $status"; failures=1; }
}
# Places where an earlier collector failed, each in one of its ways (docs/RUNTIME.md says what the limit means).
# At 64 MB there are only 23 blocks to fill (on 16 processors): whether what comes after the second error finds room for a third depends on a block more or less
# at a collection. The version before 27 December ended at 80, and went on at 64; now it is the other way round.
for limit in ${LIMITS:-72 100 200 280 400 560 680}; do try $limit; done
for limit in ${LIMITS_ALONE:-220 340 620}; do try $limit TOWER_CORES=1; done
[ $failures = 0 ] && echo "limits: ok"
exit $failures
