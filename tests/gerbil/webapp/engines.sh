#!/bin/sh
# The tests of pages in one engine after another, in two steps, so that the machine with the browser needs no Tower and no Gerbil, only node and python:
#     engines.sh build out          compiles the pages into out (needs make; GERBIL and GERBIL_DOC, as test.sh, for the web app)
#     engines.sh run out browser    runs them (browser: see ../browser.js) and measures how long the web app takes to show itself
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../../.." && pwd); gerbil=$here/..
step=$1; mkdir -p "$2"; out=$(cd "$2" && pwd)
case $step in
build)
    set -e
    cp "$gerbil"/js-input.scm "$gerbil"/js-page-ahead.scm "$gerbil"/js-page-files.files "$out"
    cd "$out"
    tower() { "$root/build/tower-r7rs" --gambit "$@" --library "$root/lib/" --wasm 2>warnings || { grep -v ': warning' warnings | head; exit 1; }; }
    tower js-input.scm -o js-input.wasm
    tower js-page-ahead.scm --files js-page-files.files --cold-record -o p.wasm
    TOWER_PROFILE=p.names node "$root/runtime/wasm/tower.js" p.wasm >/dev/null
    tower js-page-ahead.scm --files js-page-files.files --cold p.names -o p.wasm
    if [ -n "$GERBIL" ] && [ -d "$GERBIL_DOC" ]; then sh "$here/build.sh" "$GERBIL_DOC" "$out/web" >web.log 2>&1 || { grep -v ': warning' web.log | tail -30; exit 1; }
    else echo "the web app: not built, set GERBIL and GERBIL_DOC"; fi
    ;;
run)
    browser=$3; status=0
    same() {                    # name expected command ...
        name=$1 expected=$2; shift 2
        if "$@" >"$out/said" 2>&1 && cmp -s "$out/said" "$expected"; then echo "$name in $browser: ok"
        else echo "$name in $browser: FAILED"; cat "$out/said"; status=1; fi
    }
    printf 'one click: first second\ninput served\n' >"$out/input.want"
    same "clicks in order and between callbacks" "$out/input.want" node "$gerbil/js-input.js" "$root/runtime/wasm/tower.js" "$out/js-input" "$browser"
    same "files of an import ahead" "$gerbil/js-page-ahead.out" node "$gerbil/js-page-ahead.js" "$root/runtime/wasm/tower.js" "$out/p" "$browser"
    if [ -f "$out/web/app.wasm" ]; then
        same "the program of imports/, where code from strings is forbidden," "$here/imports.out" python3 -I "$here/page.py" "$root/runtime/wasm/tower.js" "$out/web" "$browser" imports
        if python3 -I "$here/page.py" "$root/runtime/wasm/tower.js" "$out/web" "$browser" >"$out/said" 2>&1; then echo "the web app in $browser: ok"
        else echo "the web app in $browser: FAILED"; status=1; fi
        cat "$out/said"
        node "$here/measure.js" "$root/runtime/wasm/tower.js" "$out/web" "$browser" 9 || status=1
    fi
    exit $status
    ;;
*) echo "usage: engines.sh build out | run out browser" >&2; exit 64 ;;
esac
