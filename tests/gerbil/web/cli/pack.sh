#!/bin/sh
# GERBIL=directory pack.sh OUT: the packages gerbil-web and create-gerbil-web as tarballs in OUT, for trying it; nothing is published. It carries the Scheme sources of
# Gerbil's runtime and std until gerbil-scheme ships them.
set -e
[ -n "$GERBIL" ] || { echo "pack.sh: set GERBIL to the directory of the sources of Gerbil"; exit 1; }
here=$(cd "$(dirname "$0")" && pwd); mkdir -p "$1"; out=$(cd "$1" && pwd)
tmp=$(mktemp -d "$out/pack.XXXXXX"); trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM
cp "$here/package.json" "$here/../web.mjs" "$here/../gxc.mjs" "$here/../gxc-driver.ss" "$here/../gxc-paths.cjs" "$tmp/"
cp -r "$GERBIL/src/bootstrap/gerbil/runtime" "$tmp/runtime"
cp -r "$GERBIL/src/std" "$tmp/std"
(cd "$here/../create" && npm pack --silent --pack-destination "$out")
cd "$tmp" && npm pack --silent --pack-destination "$out"
