#!/bin/sh
# build.sh gerbil-js work: the table app in its forms, into work/site/FORM/ (each a page of its own). gerbil-js: a checkout of Gerbil that is built with
# --enable-targets=js and has its packages of JavaScript built (src/gerbil/js/README.md), and vite in its src/tutorial/webapp; it is only read. Needs a
# build of Tower (make), node, python3.
#     tower, tower-small     table.ss compiled by gxc for the target js, and that by Tower for WebAssembly (--no-eval), at the default level and at --level small;
#                            split with a recording (the recording: node measure.mjs record, which this runs when a browser is there)
#     gerbil-js              table.ss as Gerbil ships it: gerbil-loader and vite
#     javascript             table.js, minified
set -e
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../../.." && pwd)
GERBIL=$(cd "${1:?usage: build.sh gerbil-js work}" && pwd); mkdir -p "$2"; work=$(cd "$2" && pwd)
doc=$GERBIL/src/tutorial/webapp
esbuild=$(ls -d "$GERBIL"/src/gerbil/js/gerbil-scheme/node_modules/.bin/esbuild "$doc"/node_modules/.bin/esbuild 2>/dev/null | head -1)
[ -n "$esbuild" ] || esbuild="pnpm dlx esbuild@0.25.0"
minify() { $esbuild "$1" --minify --format=esm --outfile="$2" --log-level=warning; }
site=$work/site; rm -rf "$site"; mkdir -p "$site/javascript" "$site/tower" "$site/tower-small" "$site/gerbil-js" "$work/src" "$work/out" "$work/home" "$work/std/src"

# ---- by hand
page() { sed "s|<!--script-->|$2|" "$here/index.html" > "$1/index.html"; }
minify "$here/table.js" "$site/javascript/app.js"
page "$site/javascript" '<script type="module" src="app.js"></script>'

# ---- Gerbil as it ships it
w=$work/vite; rm -rf "$w"; mkdir -p "$w/node_modules" "$w/src"
ln -s "$GERBIL/src/gerbil/js/gerbil-loader" "$w/node_modules/gerbil-loader"; ln -s "$GERBIL/src/gerbil/js/gerbil-scheme" "$w/node_modules/gerbil-scheme"
ln -s "$(readlink -f "$doc/node_modules/vite")" "$w/node_modules/vite"
cp "$here/table.ss" "$w/src"; echo "import './table.ss'" > "$w/src/main.js"
page "$w" '<script type="module" src="./src/main.js"></script>'
printf '%s\n' "import { defineConfig } from 'vite'" "import gerbil from 'gerbil-loader/vite'" "export default defineConfig({ base: './', plugins: [gerbil()], build: { reportCompressedSize: false } })" > "$w/vite.config.js"
echo '{ "private": true, "type": "module" }' > "$w/package.json"
(cd "$w" && GERBIL_LOADER_CACHE="$work/loader-cache" node node_modules/vite/bin/vite.js build --outDir "$site/gerbil-js" --emptyOutDir > "$work/vite.log" 2>&1) || { tail -30 "$work/vite.log"; exit 1; }

# ---- Tower: as ../webapp/build.sh does it
export GERBIL_HOME="$GERBIL/build" GERBIL_GSC=true GERBIL_PATH="$work/home"
[ -d "$work/std/src/std" ] || cp -r "$GERBIL/src/std" "$work/std/src"; cp "$here/../std.ss" "$work/std/src/std/tower-std.ss"
export GERBIL_BUILD_PREFIX="$work/std" GERBIL_LOADPATH="$work/std/lib:$work/std/src"
m=js
while [ -n "$m" ]; do
    (cd "$work/std/src/std" && TARGET=js MODULES="$m" "$GERBIL_HOME/bin/gxi" tower-std.ss > "$work/std.log" 2>&1) || { tail -20 "$work/std.log"; exit 1; }
    m=$(python3 -I "$here/../link.py" "$work/std/lib" std/js 2>&1 >/dev/null | sed -n 's|^no module std/\([^ ]*\) in .*|\1|p')
done
rm -rf "$work/js-home"; mkdir -p "$work/js-home/lib"
for f in "$GERBIL"/build/lib/*; do [ "${f##*/}" = std ] || ln -s "$f" "$work/js-home/lib/"; done
cp -rs "$GERBIL/build/lib/std" "$work/js-home/lib/std"; rm -f "$work"/js-home/lib/std/js[.~]*; cp "$work"/std/lib/std/js[.~]* "$work/js-home/lib/std/"
cp "$here/table.ss" "$work/src"
printf '%s\n' '(import :gerbil/compiler)' "(compile-module \"table.ss\" [output-dir: \"$work/out\" optimize: #t target: 'js keep-scm: #t generate-ssxi: #t invoke-gsc: #f gsc-options: []])" > "$work/src/compile.ss"
(cd "$work/src" && unset GERBIL_BUILD_PREFIX && GERBIL_HOME="$work/js-home" GERBIL_LOADPATH="$work/out" "$GERBIL/build/bin/gxi" compile.ss > "$work/compile.log" 2>&1) || { tail -20 "$work/compile.log"; exit 1; }
cd "$work"
runtime=""
for m in gambit util table control system c3 mop mop-system-classes error interface hash thread readtable repl loader init; do runtime="$runtime $GERBIL/src/bootstrap/gerbil/runtime/$m~0.scm"; done
runtime="$runtime $(python3 -I "$here/../link.py" "$work/std/lib" std/js)"
inside=$(printf '%s\n' $runtime | sed -n -e 's|\(~0\)\{0,1\}\.scm$||' -e 's|^.*/\(std/.*\)$|"\1"|p' -e 's|^.*/\(gerbil/runtime/[^/]*\)$|"\1"|p' | tr '\n' ' ')
{
    for f in $runtime; do echo "(include \"$f\")"; done
    echo "(gerbil-runtime-init! '($inside\"gerbil/runtime\"))"
    python3 -I "$here/../modules.py" "$work/out" "$work/src" "$work" table
} > app.scm
tower() { out=$1; shift; "$root/build/tower-r7rs" --gambit app.scm --library "$root/lib/" --wasm --no-eval "$@" -o "$out/app.wasm" 2> warnings || { grep -v ': warning' warnings | head; exit 1; }; }
shell='<script src="tower.js"></script><script type="module">import * as js from "./app.js"; tower("app.wasm", { js, measure: f => { globalThis.towerMeasure = f; } });</script>'
for level in tower tower-small; do
    switches=; [ $level = tower ] || switches="--level small"
    r=$work/record-$level; rm -rf "$r"; mkdir -p "$r"
    tower "$r" $switches --cold-record
    cp "$root/runtime/wasm/tower.js" "$r"; page "$r" "$shell"
    node "$here/measure.mjs" record "$r" "$work/$level.names"
    tower "$site/$level" $switches --cold "$work/$level.names"
    minify "$root/runtime/wasm/tower.js" "$site/$level/tower.js"
    minify "$site/$level/app.js" "$site/$level/app.min.js"; mv "$site/$level/app.min.js" "$site/$level/app.js"
    page "$site/$level" "$shell"
done
