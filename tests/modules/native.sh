#!/bin/sh
# Modules compiled by themselves and loaded into a running program: tower --with-modules, tower --loadable-module (docs/MODULES.md). Their sources are
# gone when they are loaded, and most have C of their own: what runs is the shared object.
cd "$(dirname "$0")" || exit 1
here=$(pwd); tower=$(cd ../.. && pwd)/bin/tower
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM
cp -r native/* "$tmp"; cd "$tmp" || exit 1
fail() { echo "native modules: FAILED: $*"; exit 1; }
quiet() { "$@" >log 2>&1 || { cat log; fail "$*"; }; }
module() { out=$1; shift; quiet "$tower" --loadable-module "$out.scm" -o "$out.so" "$@"; rm "$out.scm"; }

quiet ${CC:-gcc} -shared -fPIC -o libthird.so third.c     # a library of C that only one module needs
quiet "$tower" --with-modules host.scm -o host
for m in a b one two fits clash raises slow; do module $m; done
module third --cc-option -DEXTRA=4 extra.c --ld-option "-L$tmp" --ld-option "-Wl,-rpath,$tmp" --ld-option -lthird
mv libthird.so libthird.away
# For a program of another build: one character of the note changed, in place
cp fits.so fits.good; LC_ALL=C sed 's/tower-abi:./tower-abi:!/' fits.good >other.so
cmp -s fits.good other.so && fail "the note of a module has no tower-abi"
quiet "$tower" --gambit --loadable-module loaded.scm -o loaded.so --cc-option -DUNUSED=1; rm loaded.scm
quiet "$tower" --gambit --loadable-module assigned.scm -o assigned.so; rm assigned.scm
for m in a/z b/z; do module $m --gambit; done
OPT=-O1 quiet "$tower" --gambit --with-modules gambit.scm -o gambit     # all of (gambit): -O1, or gcc takes over 3 GB
# Linked into an executable, with the (gambit) object; block.scm declares (block): as Gambit, what it defines is its own
for m in block order; do quiet "$tower" --gambit --loadable-module $m.scm -o $m.o; rm $m.scm; done
quiet "$tower" --gambit linked.scm block.o order.o -o linked
# One namespace, as in Gambit: what a later module defines again of (gambit), an earlier one sees; (gambit)'s own calls keep its own
for m in names-early names-later; do quiet "$tower" --gambit --loadable-module $m.scm -o $m.o; rm $m.scm; done
quiet "$tower" --gambit names.scm names-early.o names-later.o -o names
./host >out 2>&1; status=$?
quiet "$tower" plain.scm -o plain
./plain >>out 2>&1
./gambit >>out 2>&1
./linked >>out 2>&1
./names >>out 2>&1
sed "s/$("$tower" --native-abi)/ABI/g; s/![0-9a-f]\{15\}/OTHER/; s|$tmp|DIR|g" out >got
[ $status = 0 ] || { cat got; fail "the program ends with $status"; }
diff "$here/native.expected" got || fail "not what native.expected says"
echo "native modules: ok"
