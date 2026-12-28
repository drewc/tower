#!/bin/sh
# upstream-build-bench.sh <gerbil-root> <output-dir>: compiles bench.scm and drv_g.scm for JavaScript with upstream's gsc, and
# links them as upstream's build.sh links its programs (program_js and hide_names from names.sh). Result: <output-dir>/bench.js.
set -eu
root=$(cd "$1" && pwd); out=$2; here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$out"; out=$(cd "$out" && pwd)
cp "$here/bench.scm" "$here/drv_g.scm" "$out"
cd "$out"
prelude='(##include "~~lib/_gambit#.scm")'
for f in bench drv_g; do
    "$root/run.sh" gsc -target js -prelude "$prelude" -c -o "$f.js" "$f.scm"
done
"$root/run.sh" gsc -target js -link -o main_.js bench.js drv_g.js
gambit_src="$root/src/gerbil/js/gambit/gambit-scheme/src"
gambit_js="$("$root/run.sh" gsc -i -e '(display (path-expand "~~lib/_gambit.js"))')"
link_js="$out/main_.js"
. "$root/src/gerbil/js/gambit/gambit-scheme/names.sh"
program_js bench.js drv_g.js > bench.global.js
hide_names bench.global.js "" > bench.js
rm bench.global.js
ls -l bench.js
