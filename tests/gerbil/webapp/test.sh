#!/bin/sh
# The forms of :std/js, in node, and the tutorial's web app in a page of chromium. Needs make, GERBIL, a built checkout of Gerbil, and GERBIL_DOC, one of
# gerbil-doc; a browser for the pages: $BROWSER, by default chromium (see ../browser.js). Without one of the two it does nothing.
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../../.." && pwd)
[ -n "$GERBIL" ] && [ -d "$GERBIL_DOC" ] || { echo "Web app of Gerbil's tutorial: not tested, set GERBIL and GERBIL_DOC"; exit 0; }
work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' EXIT; trap 'exit 1' HUP INT TERM
GERBIL=$(cd "$GERBIL" && pwd) sh "$here/build.sh" "$GERBIL_DOC" "$work" > "$work/log" 2>&1 || { grep -v ': warning' "$work/log" | tail -30; exit 1; }
if timeout 60 node "$root/runtime/wasm/tower.js" "$work/forms.wasm" | cmp -s - "$here/forms.out"; then echo "the forms of std/js: ok"
else echo "the forms of std/js: FAILED"; timeout 60 node "$root/runtime/wasm/tower.js" "$work/forms.wasm"; exit 1; fi
if timeout 60 node "$root/runtime/wasm/tower.js" "$work/imports.wasm" | cmp -s - "$here/imports.out"; then echo "js-import and import-js: ok"
else echo "js-import and import-js: FAILED"; timeout 60 node "$root/runtime/wasm/tower.js" "$work/imports.wasm"; exit 1; fi
BROWSER=${BROWSER:-chromium}
if [ "$BROWSER" = webkit ] || [ "$BROWSER" = safari ] || command -v "$BROWSER" > /dev/null; then
    if python3 -I "$here/page.py" "$root/runtime/wasm/tower.js" "$work" "$BROWSER" imports > "$work/page" && cmp -s "$work/page" "$here/imports.out"
    then echo "the same in $BROWSER, where code from strings is forbidden: ok"
    else echo "the same in $BROWSER: FAILED"; cat "$work/page"; exit 1; fi
    python3 -I "$here/page.py" "$root/runtime/wasm/tower.js" "$work" "$BROWSER" > "$work/page" && echo "the web app in $BROWSER: ok" || { echo "the web app in $BROWSER: FAILED"; cat "$work/page"; exit 1; }
    # One 503 for each program's later files: they are asked for again. And the page is left while such a file is on its way
    late() { name=$1; shift; env "$@" python3 -I "$here/page.py" "$root/runtime/wasm/tower.js" "$work" "$BROWSER" $page > "$work/page" 2> "$work/asked" &&
        grep -q '^asked for /' "$work/asked" || { echo "$name in $BROWSER: FAILED"; cat "$work/page" "$work/asked"; exit 1; }; echo "$name in $BROWSER: ok"; }
    page=; late "the web app, its second file not to be had at once," HUNT_FAIL=1 HUNT_DELAY=300
    ! grep -q 'cannot be loaded' "$work/page" || { cat "$work/page"; exit 1; }
    late "the web app, left while its second file comes," HUNT_LEAVE=1 HUNT_DELAY=3000
    page=imports; late "files of imports that are late, one not to be had at once," HUNT_FAIL=1 HUNT_DELAY=300
    cmp -s "$work/page" "$here/imports.out" || { cat "$work/page"; exit 1; }
else
    echo "skipped: no browser (the web app in a page)"
fi
# The app's start waits for no second file, with our list and with an older one of what ran
GERBIL=$GERBIL GERBIL_DOC=$GERBIL_DOC sh "$here/../web-start.sh" check || [ $? = 3 ]
