#!/bin/sh
# The start of a web app of Gerbil, in a browser: the tutorial's, with sync.ss (webapp/build.sh).
#
#     web-start.sh record [OUT]   writes web-start.txt anew (OUT: that file elsewhere): the procedures that the start runs. cold-list.sh, which
#                                 makes the lists from it, calls this at each release.
#     web-start.sh check          the start waits for no second file: with tests/gerbil/cold-runtime-web.txt, and with a list of what ran
#                                 that an app would have from an older release, without procedures which have since come to the library.
#
# Needs a build, node, GERBIL (a built checkout of Gerbil), GERBIL_DOC (one of gerbil-doc) and a browser ($BROWSER, chromium).
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd); step=$1
fail() { echo "the start of a web app: FAILED, $*"; exit 1; }
[ -x "$GERBIL/build/bin/gxi" ] && [ -d "$GERBIL_DOC/src/tutorial/webapp" ] && command -v "${BROWSER:-chromium}" >/dev/null ||
    { echo "the start of a web app: not tested, set GERBIL, GERBIL_DOC and BROWSER"; exit 3; }
[ "$step" != record ] || { out=${2:-$here/web-start.txt}; out=$(cd "$(dirname "$out")" && pwd)/$(basename "$out"); }
work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' EXIT; trap 'exit 1' HUP INT TERM
GERBIL=$(cd "$GERBIL" && pwd) sh "$here/webapp/build.sh" "$(cd "$GERBIL_DOC" && pwd)" "$work" > "$work/log" 2>&1 || { grep -v ': warning' "$work/log" | tail -30; exit 1; }
cd "$work" || exit 1
build() { name=$1; shift                   # as an app is shipped, but for the names of the procedures
    "$root/build/tower-r7rs" --gambit app.scm --library "$root/lib/" --wasm --no-eval --short-backtraces --small --backtraces separate --no-function-names "$@" \
        -o "$name.wasm" 2> "$name.log" || { grep -v ': warning' "$name.log" | head; fail "no build"; }; }
run() { node "$here/web-start.js" "$root/runtime/wasm/tower.js" "$1" "$work"; }
build record --cold-record
run record > ran || fail "no recording"
case $step in
record)
    grep -v '^!\{0,1\}%main\($\|/lambda\)' ran | sed 's/^!//' | sort -u > "$out"
    echo "$out: $(wc -l < "$out") procedures" ;;
check)
    check() { build "$1" --cold "$2"; run "$1" > said || fail "the app does not start ($3)"
        [ ! -s said ] || { head said; fail "$(wc -l < said) waits ($3)"; }; }
    check now "$here/cold-runtime-web.txt" "our list"
    # what ran, without procedures that lib/cold-starts.txt has to stand in for
    grep -v '(gambit)directory-parameter$\|(gambit)js-procedure/lambda' ran > older
    check old older "a list of what ran, recorded before some procedures were there"
    echo "the start of a web app: ok, no waits"
    # The same program is split the same, however its source is laid out (other-layout.py, on each included file). A number that stood for a
    # description was taken for an address, and as they fell out, data stayed in the first file that only the second needs, among them once a
    # JavaScript text of 4K for child processes. A program as large as this one has such numbers. Its first file was 1,200 bytes apart then.
    mkdir moved; : > moved.scm; n=0
    while IFS= read -r line; do
        case $line in
        '(include "/'*) n=$((n + 1)); f=${line#'(include "'}; f=${f%'")'}; mkdir "moved/$n"; to=moved/$n/${f##*/}  # --cold's list knows files by name
            python3 -I "$here/other-layout.py" "$f" > "$to"; echo "(include \"$to\")" >> moved.scm ;;
        *) printf '%s\n' "$line" >> moved.scm ;;
        esac
    done < app.scm
    [ $n -gt 10 ] || fail "layout: found only $n included files"
    small() { "$root/build/tower-r7rs" --gambit app.scm --library "$root/lib/" --wasm --no-eval --level small --cold "$here/cold-runtime-web.txt" \
        -o "$1.wasm" 2> "$1.log" || { grep -v ': warning' "$1.log" | head; fail "no build"; }; }
    small as-is
    mv app.scm app.as-is; mv moved.scm app.scm; small moved; mv app.as-is app.scm
    ! grep -q "node:child_process')" as-is.wasm || fail "the text for child processes is in the first file"
    apart=$(($(wc -c < as-is.wasm) - $(wc -c < moved.wasm)))
    [ "${apart#-}" -lt 400 ] || fail "the first file of the app differs by $apart bytes with the layout of its source"
    echo "the split of a web app, whatever its layout: ok ($apart bytes apart)" ;;
*) fail "usage: web-start.sh record [OUT] | check" ;;
esac
