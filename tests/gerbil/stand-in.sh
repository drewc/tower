#!/bin/sh
# The stand-in for Gambit by itself, without Gerbil: some 20 s with gcc.
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd)
tmp=$(mktemp -d) || exit 1; trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM
cp "$here"/gambit*.s* "$here/gambit.h" "$here/stand-in.scm" "$tmp" && cd "$tmp" || exit 1
OPT="${OPT:--O0}" "$root/bin/tower" stand-in.scm -o stand-in > log 2>&1 || { echo "stand-in: FAILED: it does not compile"; grep -v warning log | head -20; exit 1; }
TOWER_MEMORY=300 "$here/../limited-run" 100 ./stand-in || { echo "stand-in: FAILED"; exit 1; }
