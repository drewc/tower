#!/bin/sh
# missing.sh OUT LIBGERBIL: the ## names that the Scheme of Gerbil's runtime, expander and compiler and the sources of :std call and that the image OUT
# has not got, or has only as a procedure that says so when it is called (gambit-missing.scm). A name that known-missing.txt does not list is an
# error: it is found here, not on a user's machine. UPDATE=1 adds the new ones to the list, after someone has looked at them. Needs node.
here=$(cd "$(dirname "$0")" && pwd); out=$(cd "$1" && pwd); lib=$(cd "$2" && pwd)
work=$(mktemp -d) || exit 1; trap 'rm -rf "$work"' EXIT; trap 'exit 1' HUP INT TERM
export LC_ALL=C
{ cat "$lib"/runtime/*~0.scm "$lib"/expander/*~0.scm "$lib"/compiler/*~0.scm; find "$out/std" -name '*.ss' -exec cat {} +; } |
    grep -oh '##[^][()|"'\''`,; ]\{1,\}' | grep -v '\\' | sort -u > "$work/called"
{
    echo '(for-each (lambda (name)'
    echo '            (with-catch (lambda (e) (display name) (newline)) (lambda () (eval name))))'
    echo "          '($(sed 's/.*/|&|/' "$work/called" | tr '\n' ' ')))"
    echo '(display "PROBED") (newline)'
} > "$work/probe.ss"
GERBIL_PATH=$work/home GERBIL_HOME=$out GERBIL_GSC=true node --stack-size=50000 --require "$out/std-test-locks.js" "$out/snapshot.mjs" "$work/snapshot" \
    "$out/gxc.wasm" "$work/probe.ss" < /dev/null > "$work/said" 2> "$work/err" || true
grep -q '^PROBED$' "$work/said" || { echo "missing.sh: the image did not answer"; tail -5 "$work/said" "$work/err"; exit 1; }
# those that are there only to say that they are not
sed -n '/^(define-missing/,$p' "$here/../../../lib/gambit/gambit-missing.scm" | grep -o '(|##[^|]*|' | tr -d '(|' | sort -u > "$work/stubs"
{ grep '^##' "$work/said"; comm -12 "$work/called" "$work/stubs"; } | sort -u > "$work/missing"
# a line of the list is a name, and after it, if it helps, why it may be missing
touch "$here/known-missing.txt"
new=$(sed 's/ .*//' "$here/known-missing.txt" | sort -u | comm -23 "$work/missing" -)
if [ -n "$new" ] && [ -n "$UPDATE" ]; then echo "$new" | sort -u - "$here/known-missing.txt" -o "$here/known-missing.txt"
elif [ -n "$new" ]; then echo "missing.sh: FAILED: called by this Gerbil, not in the image, and not in known-missing.txt:"; echo "$new"; exit 1; fi
echo "missing.sh: ok, $(wc -l < "$work/missing") names that are called are not in the image, all known"
