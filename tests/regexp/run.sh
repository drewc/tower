#!/bin/sh
# Regular expressions (docs/REGEXP.md).
#
# cases.scm        what the document promises, as a whole program; with a module, dates.scm
# repl.in          in the REPL
# constant.scm     what `specialize' leaves of a constant pattern
# people.scm       what nobody mentions is dropped only if it is of the library
# names.scm        a module's macros that use them, in a program with the same names: finder.scm
# limits.py        a pattern with too many states, and the module again, compiled separately
# compare.py       random patterns and texts, compared with Python's re, with `tower run'. More: compare.py first count
# Who does not use them pays nothing: the same C as without them.
# bench.py         is not a test, but makes the table in the document
export TOWER_LANGUAGE=core              # of files without imports
cd "$(dirname "$0")/../.." || exit 1
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM                  # with the line above: clean up then, too
export OPT=${OPT:--O0} JOBS=${JOBS:-2}
failures=0
ok() { if [ $? = 0 ]; then echo "$1: ok"; else echo "$1: FAILED"; failures=1; fi; }

{ bin/tower --whole tests/regexp/cases.scm -o "$tmp/cases" && timeout 60 "$tmp/cases"; }; ok "cases"
timeout 120 build/tower-compiler --repl < tests/regexp/repl.in 2>&1 | sed 's/^\(> compiled \).*/\1.../' | diff tests/regexp/repl.out -; ok "REPL"
{ timeout 120 bin/tower debug tests/regexp/people.scm x < tests/regexp/people.in 2>&1 | grep '^1> *[("]'
  (echo ',load "tests/regexp/people.scm"'; cat tests/regexp/people.in) | timeout 120 build/tower-compiler --repl 2>&1 | grep '^1*> *[("]'
} | sed 's/^[1> ]*//' > "$tmp/people"
printf '"state 7"\n"cc"\n("a" "b")\n"state 7"\n"cc"\n("a" "b")\n' | diff - "$tmp/people"; ok "procedures that only people call, debugger and REPL"
bin/tower --whole -c tests/regexp/people.scm -o "$tmp/people.c" && grep -q "step" "$tmp/people.c" && ! grep -q show_state "$tmp/people.c" && ! grep -q regexp_split "$tmp/people.c"
ok "what cannot run is not in an executable"
{ timeout 60 bin/tower run tests/regexp/names.scm; bin/tower tests/regexp/names.scm -o "$tmp/names" && timeout 60 "$tmp/names"; } > "$tmp/names.out" 2>&1
printf '3-14 bb (a b c) (1-2 3-4)\n(my-search 1 2) my date cc\n%.0s' 1 2 | diff - "$tmp/names.out"; ok "macros of a module"
echo '(print "hi")' > "$tmp/without.scm"
(echo '(include-library "regexp")'; cat "$tmp/without.scm") > "$tmp/with.scm"
for name in with without; do       # variables have numbers, which differ
    bin/tower -c "$tmp/$name.scm" -o "$tmp/$name.c"; sed 's/_[0-9][0-9]*//g' "$tmp/$name.c" > "$tmp/$name"
done
cmp "$tmp/with" "$tmp/without"; ok "costs nothing if not used"
bin/tower -c tests/regexp/constant.scm -o "$tmp/constant.c" --explain > "$tmp/constant" 2>&1
grep -q "^specialized in word" "$tmp/constant" && ! grep "really makes\|%re-find\|cons \|vector-\|list-" "$tmp/constant"; ok "a constant is code"
tests/regexp/limits.py "$tmp"; ok "limits"
timeout 300 tests/regexp/compare.py 1 "${COUNT:-25}" "$tmp"; ok "random patterns"
[ $failures = 0 ] && echo "regular expressions: all tests passed"
exit $failures
