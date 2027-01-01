#!/bin/sh
# wasm.sh OUT: link.ss and web.ss, compiled by gxc for the target js and then by Tower for WebAssembly: OUT/link.wasm and OUT/link.cold.wasm, a program
# that node runs as the command is run natively: node runtime/wasm/tower.js OUT/link.wasm argument ... No Gambit is in it. Needs make, GERBIL_HOME, GERBIL.
set -e
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../../.." && pwd); mkdir -p "$1"; out=$(cd "$1" && pwd)
: "${GERBIL:=$(dirname "$GERBIL_HOME")}"
# SCM=directory: link.ss and web.ss are compiled already (smoke/scm): then no Gerbil is run, and GERBIL is only for the sources of its runtime
if [ -n "$SCM" ]; then
    mkdir -p "$out/scm"; cp -r "$SCM"/. "$out/scm/"
else
: "${GERBIL_HOME:?set GERBIL_HOME}"
mkdir -p "$out/scm" "$out/home"
cat > "$out/compile.ss" <<END
(import :gerbil/compiler)
(for-each (lambda (m) (compile-module m [output-dir: "$out/scm" optimize: #t target: 'js keep-scm: #t generate-ssxi: #t invoke-gsc: #f gsc-options: []]))
          '("$here/link.ss" "$here/web.ss"))
END
GERBIL_PATH="$out/home" GERBIL_LOADPATH="$out/scm" GERBIL_GSC=true "$GERBIL_HOME/bin/gxi" "$out/compile.ss"
fi
{
    for m in gambit util table control system c3 mop mop-system-classes error interface hash thread readtable repl loader init; do
        echo "(include \"$GERBIL/src/bootstrap/gerbil/runtime/$m~0.scm\")"
    done
    echo "(include \"$out/scm/gerbil-web/link~0.scm\")"
    echo "(include \"$out/scm/gerbil-web/web~0.scm\")"
    echo "(##run-main (lambda () (gerbil-runtime-init! '(\"gerbil/runtime\")) (apply gerbil-web/web#main (cdr (command-line)))))"
} > "$out/link.scm"
cd "$out" && "$root/build/tower-r7rs" --gambit link.scm --library "$root/lib/" --wasm --level small --cold "$here/../cold-runtime.txt" -o link.wasm 2> warnings \
    || { grep -v ': warning' warnings | head; exit 1; }
