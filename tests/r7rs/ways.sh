#!/bin/sh
# The examples of the report and the tests of its rules (2-7-examples.scm, *-rules.scm) in other ways than compiled as one program,
# as run.sh does: with `load', which gives the forms to `eval' one by one; typed into the REPL; and as pure R7RS, with --r7rs.
# The answers have to be the same. Prints what run.sh expects from a section.   ways.sh [file...]
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
passed=0 failed=0
export OPT=-O0 TOWER_TEST=yes
cd "$here" || exit 1                     # where `eval' finds the library (check)
printf '(import (scheme base) (scheme load) (scheme process-context))\n(load (list-ref (command-line) 2))\n' >"$tmp/load.scm"

[ $# = 0 ] && set -- 2-7-examples.scm *-rules.scm
for file in "$@"; do
    for way in load repl r7rs; do
        rm -rf "$tmp/files"; mkdir "$tmp/files"
        export TOWER_TEST_DIRECTORY="$tmp/files"
        case $way in
            load) timeout 300 "$root/bin/tower" run "$tmp/load.scm" "$tmp/files" "$file" </dev/null ;;
            repl) timeout 300 "$root/bin/tower" <"$file" ;;
            r7rs) timeout 300 "$root/bin/tower" --r7rs run "$file" "$tmp/files" </dev/null ;;
        esac >"$tmp/out" 2>&1
        counts=$(sed -n 's/^.*\(^\|[^0-9]\)\([0-9][0-9]*\) passed, [0-9]* known deviations, \([0-9]*\) failed$/\2 \3/p' "$tmp/out")
        if [ -n "$counts" ]; then
            passed=$((passed + ${counts% *})) failed=$((failed + ${counts#* }))
            [ "${counts#* }" = 0 ] || { echo "$file, $way:"; grep -a -A 2 '  FAILED' "$tmp/out"; }
        else
            failed=$((failed + 1))
            echo "$file, $way: did not finish"; tail -n 8 "$tmp/out"
        fi
    done
done
echo "$passed passed, 0 known deviations, $failed failed"
