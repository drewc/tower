#!/bin/sh
# page.sh: the tutorial's app in a chromium without a window (test-web.mjs), from the Scheme that is ready: no gxc runs. Needs make, node, and GERBIL,
# the sources of a Gerbil of the branch gerbil-web (src/bootstrap, src/tutorial); a browser: $BROWSER, by default chromium.
set -e
here=$(cd "$(dirname "$0")" && pwd); web=$here/..; root=$(cd "$web/../../.." && pwd)
[ -n "$GERBIL" ] || { echo "page.sh: set GERBIL"; exit 1; }
GERBIL=$(cd "$GERBIL" && pwd)
work=$(mktemp -d) || exit 1; trap 'rm -rf "$work"' EXIT; trap 'exit 1' HUP INT TERM
(cd "$root" && bin/tower --wasm --core --strict --level small src/r7rs-main.scm -o "$work/compiler.wasm")
SCM=$here/scm GERBIL=$GERBIL sh "$web/wasm.sh" "$work/wasm"
GERBIL=$GERBIL sh "$web/npm/build.sh" "$work/wasm" "$work/compiler.wasm"
cp -r "$here/modules" "$here/std" "$work"; cp -r "$GERBIL/src/bootstrap/gerbil/runtime" "$work/runtime"
node "$here/page.mjs" "$web/npm" "$work" "$GERBIL/src/tutorial/webapp" "$work/page"
node "$web/test-web.mjs" "$work/page" "${BROWSER:-chromium}"
