#!/bin/sh
# GERBIL=directory build.sh link compiler.wasm: dist/ of the package, from the folder that ../wasm.sh filled and Tower's compiler as WebAssembly
# (bin/tower --wasm --core --strict --level small src/r7rs-main.scm -o compiler.wasm: 8.7 MB, against 13.4, and as fast). Nothing is published.
# GERBIL: the sources of Gerbil whose runtime ships. The list of what the first file need not have (--cold) is made with it: its names are what the
# compiler makes, with the numbers of one run of gxc, and another build of the same sources has others.
set -e
[ -n "$GERBIL" ] || { echo "build.sh: set GERBIL to the directory of the sources of the Gerbil that ships"; exit 1; }
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../../../.." && pwd); dist=$here/dist
rm -rf "$dist"; mkdir -p "$dist/link" "$dist/work"
cp "$1/link.wasm" "$1/link.cold.wasm" "$dist/link/"
cp "$1/link.js" "$dist/link/link.mjs"                       # its JavaScript bodies
cp "$2" "$dist/compiler.wasm"
cp "$root/runtime/wasm/tower.js" "$dist/tower.js"
cp "$root/runtime/wasm/tower.js" "$dist/link/tower.js"          # a second instance of the loader, for link.wasm
cp "$root/runtime/wasm/compiler.mjs" "$dist/"
cp -r "$root/lib" "$dist/lib"
mkdir "$dist/src" "$dist/build"                                 # for programs with eval
cp "$root"/src/*.scm "$dist/src/"; cp "$root/build/version" "$dist/build/"
cold=$(mktemp -d "$root/build/cold.XXXXXX"); trap 'rm -rf "$cold"' EXIT; trap 'exit 1' HUP INT TERM
sh "$here/../../cold-list.sh" "$cold"
cp "$cold/cold-runtime-web.txt" "$dist/cold.txt"
cp "$cold/hot-runtime-web.txt" "$dist/hot.txt"
echo '{"type": "commonjs"}' > "$dist/package.json"
