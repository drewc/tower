#!/bin/sh
# make install, from a copy of the sources as another project has them; then the copy and the prefix are moved away. The installed
# compiler must do its work from the new place, in another directory, and neither it nor what it writes may say where it was built or
# installed. Builds the compiler once more: some minutes. Its directory stays in TMPDIR, which for make is build/tmp.
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd -P)
tmp=$(mktemp -d) || exit 1; tmp=$(cd "$tmp" && pwd -P)
trap 'chmod -R u+rwX "$tmp"' EXIT; trap 'exit 1' HUP INT TERM
fail() { echo "install: FAILED: $1 (in $tmp)"; [ ! -f "$2" ] || tail -20 "$2"; exit 1; }

src=$tmp/project/src/tower; mkdir -p "$src" "$tmp/tmp"
(cd "$root" && cp -R Makefile VERSION COPYRIGHT LICENSE-* bin lib runtime seed src tools "$src") || fail "cannot copy the sources"
env -u MAKEFLAGS -u MFLAGS -u MAKELEVEL TMPDIR="$tmp/tmp" make -C "$src" -j"${JOBS:-2}" install PREFIX="$tmp/first" > "$tmp/log" 2>&1 || fail "make install" "$tmp/log"
# The sources are no longer where they were built, and the prefix is copied elsewhere, as an installer may, which does not keep the times
# of files, and the first one moved away
mv "$tmp/project" "$tmp/gone-project" && cp -R "$tmp/first" "$tmp/moved" && mv "$tmp/first" "$tmp/gone-prefix" || fail "cannot move"
chmod -R a-w "$tmp/moved" "$tmp/gone-prefix" "$tmp/gone-project"
chmod a-rwx "$tmp/gone-prefix" "$tmp/gone-project"
prefix=$tmp/moved
# No file may name the place where it was made or first put, nor the sources that we come from
nowhere() { ! grep -rlaF -e "$tmp/first" -e "$tmp/project" -e "$root/lib" -e "$root/build/tower" -e "$root/runtime" "$@" > "$tmp/log" || fail "these name a directory of the build" "$tmp/log"; }
nowhere "$prefix"

mkdir "$tmp/work"; cd "$tmp/work" || exit 1
export TMPDIR="$tmp/tmp" TOWER_CACHE="$tmp/cache"
unset TOWER_COMPILER TOWER_LANGUAGE TOWER_GC
cat > part.scm <<'END'
(define (second #!optional (x 2)) x)
END
cat > program.scm <<'END'
(include "part.scm")
(define t (make-table))
(table-set! t key: (##car (list (second) 1)))
(println "installed " (table-ref t key:) " " (second 3))
END
echo "installed 2 3" > expected

"$prefix/bin/tower" --gambit --wasm program.scm -o a.wasm > log 2>&1 || fail "tower --wasm" log
"$prefix/bin/tower-r7rs" --gambit program.scm --wasm -o b.wasm > log 2>&1 || fail "tower-r7rs --wasm" log
PATH="$prefix/bin:$PATH" tower-r7rs --gambit program.scm --wasm --small -o c.wasm > log 2>&1 || fail "tower-r7rs, found in PATH" log
cmp a.wasm b.wasm || fail "tower and tower-r7rs write different modules"
nowhere a.wasm b.wasm c.wasm
if command -v node > /dev/null; then
    for m in a c; do node "$prefix/lib/tower/runtime/wasm/tower.js" $m.wasm > out 2>&1 && cmp -s out expected || fail "$m.wasm does not do what it should" out; done
else echo "install: the modules were not run, there is no node"; fi
# The library (gambit) as installed, and as a copy next to the program, give the same module
mkdir copy; cp part.scm program.scm "$prefix"/lib/tower/lib/gambit/* copy; chmod -R u+w copy
(cd copy && "$prefix/bin/tower-r7rs" --gambit program.scm --wasm -o b.wasm) > log 2>&1 || fail "with a copy of the library" log
cmp b.wasm copy/b.wasm || fail "other module with a copy of the library next to the program"

"$prefix/bin/tower" --gambit program.scm -o program > log 2>&1 || fail "tower" log
./program > out 2>&1 && cmp -s out expected || fail "the executable does not do what it should" out
# A program with eval contains lib/r7rs/eval.scm, which includes files of the compiler's own sources
cat > eval.scm <<'END'
(import (scheme base) (scheme write) (scheme eval))
(write (eval '(+ 1 2) (environment '(scheme base))))
(newline)
END
"$prefix/bin/tower-r7rs" eval.scm --wasm -o e.wasm > log 2>&1 || fail "a program with eval, --wasm" log
if command -v node > /dev/null; then
    [ "$(node "$prefix/lib/tower/runtime/wasm/tower.js" e.wasm 2>&1)" = 3 ] || fail "eval in e.wasm does not do what it should"
fi
"$prefix/bin/tower" eval.scm -o e > log 2>&1 || fail "a program with eval" log
[ "$(./e)" = 3 ] || fail "eval in the executable does not do what it should"
# For JavaScript the compiler reads runtime/js, and for large integers lib/js-integers.scm. Only the compiler itself has --js, not bin/tower.
cat > big.scm <<'END'
(exact-numbers)
(define (factorial n) (if (= n 0) 1 (* n (factorial (- n 1)))))
(display "installed ") (display (factorial 25)) (newline)
END
"$prefix/lib/tower/build/tower-compiler" big.scm --library "$prefix/lib/tower/lib/" --js -o big.js > log 2>&1 || fail "tower-compiler --js" log
nowhere big.js
if command -v node > /dev/null; then
    [ "$(node big.js 2>&1)" = "installed 15511210043330985984000000" ] || fail "big.js does not do what it should"
else echo "install: the script was not run, there is no node"; fi
echo "install: ok"
