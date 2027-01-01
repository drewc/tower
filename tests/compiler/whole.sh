#!/bin/sh
# Programs with --whole, where the compiler knows which kinds of objects there can be (src/kinds.scm; docs/TYPES.md, "Kinds that nobody makes"), and
# analyzes the library with the program. They must do what they do with `tower run'. TOWER_CHECK_TYPES: the program tests what the compiler claims.
# `make check-long' runs all of the R7RS suite so: tests/r7rs/run.sh --whole
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd)
tmp=$(mktemp -d) || exit 1; trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM
failed=0; export OPT=-O0
fail() { echo "whole.sh, $*: FAILED"; failed=1; }
cp "$here"/whole/*.scm "$tmp" && cd "$tmp" || exit 1
for f in *.scm; do
    name=$(basename "$f" .scm); in=$here/whole/$name.in; [ -f "$in" ] || in=/dev/null
    "$root/bin/tower" run "$f" <"$in" >"$tmp/out" 2>&1; cmp -s "$tmp/out" "$here/whole/$name.expected" || { fail "$name, tower run"; diff "$tmp/out" "$here/whole/$name.expected"; }
    for check in "" 1; do
        TOWER_CHECK_TYPES=$check "$root/bin/tower" --whole "$f" -o "$tmp/$name" >"$tmp/said" 2>&1 || { fail "$name is not compiled"; cat "$tmp/said"; continue; }
        "$here/../limited-run" 60 "$tmp/$name" <"$in" >"$tmp/out" 2>&1; cmp -s "$tmp/out" "$here/whole/$name.expected" || { fail "$name $check"; diff "$tmp/out" "$here/whole/$name.expected"; }
    done
done
# A program that makes no flonum contains nothing about their digits, one that reads numbers does.
lines() { "$root/bin/tower" --whole "$1.scm" -c -o "$tmp/$1.c" && wc -l <"$tmp/$1.c"; }
[ $((2 * $(lines hello))) -lt "$(lines late)" ] || fail "hello has $(lines hello) lines of C, late $(lines late)"
[ $failed = 0 ] && echo "whole programs: ok"
exit $failed
