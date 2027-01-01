#!/bin/sh
# Do the primitives give on each target what the table of cases says? README.md here has more.
#
#     tests/targets/run.sh              C, WebAssembly, and C with the generational collector; one of them: tests/part targets wasm
#
# ENGINE="deno run -A" for another engine for WebAssembly than node. `make check' has the first two, `make check-long' the third.
export TOWER_LANGUAGE=core
cd "$(dirname "$0")/../.." || exit 1
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
cases="python3 tests/targets/cases.py"
failed=0
$cases --program "$tmp/cases.scm" || exit 1
compare() {                             # target command ...: what it prints, against the table
    target=$1; shift
    timeout 60 "$@" >"$tmp/out" 2>"$tmp/err"; status=$?
    if $cases --check "$tmp/out" >"$tmp/log" && [ $status = 0 ]; then echo "primitives, $target: $(cat "$tmp/log")"
    else failed=1; echo "primitives, $target: FAILED, status $status"; cat "$tmp/log"; tail -n 5 "$tmp/err"; fi
}
in_c() {                                # target: compiled by way of C
    if bin/tower "$tmp/cases.scm" -o "$tmp/cases" 2>"$tmp/err"; then compare "$1" "$tmp/cases"
    else failed=1; echo "primitives, $1: FAILED, the program does not compile"; tail -n 20 "$tmp/err"; fi
}

#@ c
$cases --forgotten || failed=1
bin/tower --to segments "$tmp/cases.scm" -o "$tmp/segments" && $cases --arrived "$tmp/segments" || failed=1
OPT=-O1; export OPT                     # half the time of -O2, which the last part has
in_c C

#@ wasm
engine=${ENGINE:-node}
if ! command -v ${engine%% *} >/dev/null; then echo "primitives, WebAssembly: not tested, there is no $engine"
elif build/tower-compiler "$tmp/cases.scm" --library lib/ --wasm -o "$tmp/cases.wasm" 2>"$tmp/err"; then compare "WebAssembly" $engine runtime/wasm/tower.js "$tmp/cases.wasm"
else failed=1; echo "primitives, WebAssembly: FAILED, the program does not compile"; tail -n 20 "$tmp/err"; fi

#@ generational long
TOWER_GC=generational; export TOWER_GC
in_c "C with the generational collector"

#@end
exit $failed
