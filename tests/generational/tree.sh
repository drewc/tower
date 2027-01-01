#!/bin/sh
# Makes build/generational, or brings it up to date: a copy of our tree where all is for the generational collector, so that the suites of the
# other collector run in it as they are. The compilers in it are those that `tower --gc=generational run' uses, and the runtime
# is compiled for it also by tests that call gcc themselves. Several may want it at once: the first makes it.
cd "$(dirname "$0")/../.." || exit 1
root=$(pwd) tree=$(pwd)/build/generational parts="bin src lib runtime tests tools bench examples docs seed"
mkdir -p "$tree/build"
exec 9>build/generational.lock; flock 9
[ -e "$tree/made" ] && [ -z "$(find $parts Makefile VERSION README.md build/version build/stage2.c build/tower-*-generational build/runtime-generational.a \
    \( -name .tower -o -name __pycache__ \) -prune -o -type f -newer "$tree/made" -print | head -n 1)" ] && exit
rm -f "$tree/made"; touch "$tree/started"
for d in $parts; do rm -rf "${tree:?}/$d"; cp -rp "$d" "$tree/$d" || exit 1; done
cp -p Makefile README.md VERSION "$tree"
find "$tree" -name .tower -prune -exec rm -rf {} +
{ echo '#define GENERATIONAL 1'; cat runtime/c/word.h; } >"$tree/runtime/c/word.h"
touch -r runtime/c/word.h "$tree/runtime/c/word.h"
sed -i 's|\.tower/stack|.tower/generational/stack|' "$tree/docs/TUTORIAL.md"       # where compiled modules are
for f in seed version about stage2.c r7rs.c; do cp -p "build/$f" "$tree/build/$f"; done
for f in compiler r7rs; do cp -p "build/tower-$f-generational" "$tree/build/tower-$f"; done
# With the object files, or else each bin/tower there would make them and the archive again, while others use it
cp -p build/*.generational.o "$tree/build/"
for f in runtime runtime-generational; do cp -p build/runtime-generational.a "$tree/build/$f.a"; done
# The library is compiled now, so that no test finds the message about it in the output of its program
echo '(import (scheme base) (scheme write)) (display 1)' >"$tree/build/first.scm"; echo '(print 1)' >"$tree/build/core.scm"
unset OPT CFLAGS LDFLAGS TOWER_COMPILER; export TOWER_GC=generational
"$tree/bin/tower" "$tree/build/first.scm" -o "$tree/build/first" 9>&- && "$tree/bin/tower" --core "$tree/build/core.scm" -o "$tree/build/first" 9>&- || exit 1
mv "$tree/started" "$tree/made"
