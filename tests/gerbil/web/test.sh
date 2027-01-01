#!/bin/sh
# test.sh WORK [WASM]: link.ss against modules.py, byte for byte; with WASM, a folder that wasm.sh has filled, also link.wasm in node. WORK: a folder that ../webapp/build.sh has filled. Needs GERBIL_HOME and python3.
here=$(cd "$(dirname "$0")" && pwd); work=$(cd "$1" && pwd); wasm=${2:+$(cd "$2" && pwd)}; : "${GERBIL_HOME:?set GERBIL_HOME}"; : "${GERBIL:=$(dirname "$GERBIL_HOME")}"
tmp=$(mktemp -d) || exit 1; trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM
export GERBIL_PATH="$tmp/home"
# compiled by gxc, without a C compiler: what it makes is loaded as it is
GERBIL_GSC=true GERBIL_LOADPATH="$tmp/lib" "$GERBIL_HOME/bin/gxc" -d "$tmp/lib" -O "$here/link.ss" "$here/web.ss" >"$tmp/log" 2>&1 || { cat "$tmp/log"; exit 1; }
printf '(import :gerbil-web/web)\n(export main)\n' >"$tmp/run.ss"
web() { GERBIL_LOADPATH="$tmp/lib" "$GERBIL_HOME/bin/gxi" "$tmp/run.ss" "$@"; }
runtime=$GERBIL/src/bootstrap/gerbil/runtime
head=""
for m in gambit util table control system c3 mop mop-system-classes error interface hash thread readtable repl loader init; do head="$head(include \"$runtime/$m~0.scm\")
"; done
failed=0
check() {               # name source module ...
    name=$1 source=$2; shift 2
    for merge in "" 100 none; do
        rm -f "$tmp"/ref.* "$tmp"/got.*
        a=""; b=""; [ "$merge" = none ] || { a="--files $tmp/ref"; b="--files $tmp/got"; }
        [ -z "$merge" ] || [ "$merge" = none ] || { a="$a --merge $merge"; b="$b --merge $merge"; }
        { printf %s "$head"; python3 -I "$here/../modules.py" --std "$work/std/lib" $a "$work/out" "$source" "$work" "$@"; } >"$tmp/ref.scm" 2>/dev/null
        web $b "$work/out" "$work/std/lib" "$source" "$work" "$runtime" "$@" >"$tmp/got.scm" 2>"$tmp/err"
        for e in scm files files.json; do
            [ -f "$tmp/ref.$e" ] || continue
            cmp -s "$tmp/ref.$e" "$tmp/got.$e" || { echo "$name, merge '$merge', .$e: differs"; diff "$tmp/ref.$e" "$tmp/got.$e" | grep "^[<>]" | head -8 | cut -c1-300; head -3 "$tmp/err"; failed=1; }
        done
        if [ -n "$wasm" ]; then
            # the same arguments, with its files beside these under the name node
            rm -f "$tmp"/node.*
            node "$here/../../../runtime/wasm/tower.js" "$wasm/link.wasm" $(echo "$b" | sed "s|$tmp/got|$tmp/node|") \
                "$work/out" "$work/std/lib" "$source" "$work" "$runtime" "$@" >"$tmp/node.scm" 2>"$tmp/err"
            for e in scm files files.json; do
                [ -f "$tmp/got.$e" ] || continue
                cmp -s "$tmp/got.$e" "$tmp/node.$e" || { echo "$name, merge '$merge', .$e in WebAssembly: differs"; head -5 "$tmp/err" | cut -c1-300; diff "$tmp/got.$e" "$tmp/node.$e" | grep "^[<>]" | head -8 | cut -c1-300; failed=1; }
            done
        fi
        echo "$name ${merge:-default}: $(wc -c <"$tmp/ref.scm") bytes, $(grep -c '^unit ' "$tmp/ref.files" 2>/dev/null) units"
    done
}
check tutorial "$work/src" element counter todo sync
check forms "$work/src" forms
check two-page "$work/imports" app/main
[ $failed = 0 ] && echo "link.ss gives modules.py's bytes${wasm:+, natively and as WebAssembly}" || { echo "link.ss: FAILED"; exit 1; }
