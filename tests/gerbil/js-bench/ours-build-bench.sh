#!/bin/sh
# ours-build-bench.sh <tower-root> <output-dir>: the benchmark for Tower in WebAssembly, the same bench.scm, with its driver
# drv_ours.scm. Needs `make` in <tower-root> first (build/tower-r7rs). Result: <output-dir>/program.wasm, run with node
# runtime/wasm/tower.js program.wasm <name> <repetitions>.
set -eu
root=$(cd "$1" && pwd); out=$2; here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$out"; out=$(cd "$out" && pwd)
for f in "$root"/tests/gerbil/gambit*.scm "$root"/tests/gerbil/gambit*.sld "$root"/tests/gerbil/names.txt; do cp "$f" "$out"; done
cp "$here/bench.scm" "$here/drv_ours.scm" "$out"
cd "$out"
python3 -I "$root/tests/gerbil/convert.py" -main bench#main -names names.txt gambit.sld bench.scm drv_ours.scm |
    sed "s/(gerbil-runtime-init! '([^)]*)) //" > gerbil.scm
"$root/build/tower-r7rs" gerbil.scm --library "$root/lib/" --wasm -o program.wasm
ls -l program.wasm
