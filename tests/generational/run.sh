#!/bin/sh
# The generational collector (docs/GENERATIONS.md): `tower --gc=generational', then the suites of the other collector once more, as they are, in
# a copy of our tree where all is for this one (tree.sh). All of it: run.sh; `make check' has only the first two parts, and
# `make check-long' the others; one of them: tests/part generational r7rs
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
tree=$root/build/generational
cd "$root" || exit 1
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM                  # with the line above: clean up then, too
failed=0
inside() {                              # command ...: run it in the copy, which is made when it is needed
    sh "$here/tree.sh" || { failed=1; return; }
    ( cd "$tree" && TOWER_GC=generational TOWER_COMPILER="$tree/build/tower-compiler" "$@" ) || { failed=1; echo "FAILED, with the generational collector: $*"; }
}

#@ own long
sh "$here/own.sh" || failed=1

#@ marks long
# Old objects of all kinds, changed in all ways by several threads, in small blocks; and the loops that mark a list only when they are entered.
# Each collection first looks whether a mark is missing.
for p in threads/old threads/records generational/lists; do
    f=tests/$p.scm p=${p#*/}
    { TOWER_GC=generational build/tower-compiler "$f" --library lib/ -o "$tmp/$p.c" &&
        gcc -std=gnu2x -w -O1 -DGENERATIONAL=1 -DCHECK_HEAP -DBLOCK_BYTES=65536 -Iruntime/c "$tmp/$p.c" runtime/c/*.c -o "$tmp/$p" -lm -lpthread -ldl; } &
done; wait
for p in old records lists; do for cores in 1 3 ""; do
    TOWER_CORES=$cores tests/limited-run 300 "$tmp/$p" 2 >"$tmp/out" 2>&1 || { failed=1; echo "FAILED: marks, $p, cores: ${cores:-all}"; tail -n 20 "$tmp/out"; }
done; done
[ $failed = 0 ] && echo "marks of the generational collector: ok"

#@ compiler-itself long
# compiled for this collector, with the heap checked, it still writes the same
{ inside build/tower-compiler src/main.scm --library lib/ -o "$tmp/generational.c" &&
    TOWER_GC=generational build/tower-compiler src/main.scm --library lib/ -o "$tmp/copying.c" && cmp "$tmp/generational.c" "$tmp/copying.c" &&
    inside env CFLAGS="-DCHECK_HEAP -DBLOCK_BYTES=262144" OPT=-O1 bin/tower "$tmp/generational.c" -o "$tmp/checked" &&
    "$tmp/checked" --small src/main.scm --library lib/ -o "$tmp/again.c" && cmp "$tmp/again.c" build/stage1.c && echo "the compiler itself: ok"; } || failed=1

#@ fuzz long
inside python3 tests/compiler/fuzz/fuzz.py --first 0 --count 90 --batch 30 --jobs 1 --modes gc,eval
inside env TOWER_CHECK_TYPES=1 python3 tests/compiler/fuzz/fuzz.py --records --first 0 --count 360 --batch 30 --jobs 1 --modes gc
inside python3 tests/compiler/fuzz/fuzz.py --control --first 0 --count 100 --batch 50 --jobs 1 --modes r7rs-separate

#@ programs long
{ bench/run.py --check --timeout 600 -i c-O2,tower-generational && bench/control/run.py --check --system tower,generational &&
    bench/real/run.py --small --system tower,generational; } || failed=1

#@ threads long
inside tests/threads/run.sh

#@ compiler long
inside tests/compiler/run.sh

#@ modules long
inside tests/modules/run.sh

#@ r7rs long
inside tests/r7rs/run.sh

#@ host long
inside tests/host/run.sh

#@ numbers long
inside tests/numbers/run.sh

#@ low long
inside tests/low/run.sh
inside tests/lib/run.sh

#@ debug long
inside tests/debug/run.sh

#@ specialize long
inside tests/specialize/run.sh
inside tests/regexp/run.sh

#@ examples long
inside tests/examples/run.sh

#@ projects long
inside tests/projects/run.sh

#@ cli long
# Not `arguments' and `languages': they also record, replay and explore, which only the copying collector can.
for part in $(tests/part cli; tests/part cli --long); do case $part in arguments|languages) ;; *) inside tests/part cli "$part" ;; esac; done

#@ tutorial long
inside tests/tutorial/run.py

#@end
exit $failed
