#!/bin/sh
# build.sh OUT: Gerbil's expander and compiler as one WebAssembly program that starts from a checkpoint (OUT/gxc.wasm and gxc.js), with all that it
# needs to run under node or bun: Tower's loader, the compiled core of Gerbil (OUT/lib/gerbil), the sources of std (OUT/std) and, for gerbil web to link
# into an app, the runtime as Gerbil's bootstrap has it (OUT/runtime). gerbil web's --gxc OUT.
# Nothing of it is published. Needs build/tower-r7rs, and of a built Gerbil:
#   GERBIL    its tree; or one by one:
#   LIBGERBIL build/lib/gerbil: what gxc made of the runtime, expander and compiler, and the interfaces of the core
#   STD       src/std
#   SIX       src/gambit/lib/_six/six-expand.scm
#   RUNTIME   src/bootstrap/gerbil/runtime
#   LOCATEJS  src/gerbil/js/gerbil-scheme/src/compile.js, if it has LOCATE, which finds the places of errors; else gxc-driver.ss has its own
set -e
[ -n "$1" ] || { echo "usage: GERBIL=tree build.sh OUT"; exit 1; }
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../../.." && pwd); mkdir -p "$1"; out=$(cd "$1" && pwd)
LIBGERBIL=$(cd "${LIBGERBIL:-$GERBIL/build/lib/gerbil}" && pwd); STD=$(cd "${STD:-$GERBIL/src/std}" && pwd); SIX=${SIX:-$GERBIL/src/gambit/lib/_six/six-expand.scm}
RUNTIME=$(cd "${RUNTIME:-$GERBIL/src/bootstrap/gerbil/runtime}" && pwd)
[ -f "$SIX" ] || { echo "build.sh: no six-expand.scm at $SIX"; exit 1; }

# the program: the modules in the order of their loading, the expander of the infix syntax, and the start (../gxc-start.scm)
work=$(mktemp -d "$root/build/gxc.XXXXXX"); trap 'rm -rf "$work"' EXIT; trap 'exit 1' HUP INT TERM
modules=
for m in gambit util table control system c3 mop mop-system-classes error interface hash thread readtable repl loader init; do modules="$modules runtime/$m"; done
for m in ast common stx index core top module compile root stxcase bootstrap init; do modules="$modules expander/$m"; done
for m in base method contract compile inference optimize-base optimize-xform optimize-flow optimize-lift optimize-top optimize-spec optimize-ann \
         optimize-loop optimize-predicates optimize-proof optimize-inference optimize-arithmetic optimize-call optimize driver ssxi; do modules="$modules compiler/$m"; done
# js: in a Gerbil that writes JavaScript itself; the list has to know every module that there is, or the program misses one without a word
[ -f "$LIBGERBIL/compiler/js~0.scm" ] && modules=$(echo "$modules" | sed 's| compiler/compile | compiler/compile compiler/js |')
for f in "$LIBGERBIL"/expander/*~0.scm "$LIBGERBIL"/compiler/*~0.scm; do
    m=${f#"$LIBGERBIL/"}; m=${m%~0.scm}
    case "$modules " in *" $m "*) ;; *) echo "build.sh: $m is a module that the list here does not know"; exit 1;; esac
done
sh "$here/six.sh" "$SIX" > "$work/six-expand.scm"
names=
for m in $modules; do
    [ -f "$LIBGERBIL/$m~0.scm" ] || { echo "build.sh: $LIBGERBIL/$m~0.scm is not there"; exit 1; }
    echo "(include \"$LIBGERBIL/$m~0.scm\")" >> "$work/gerbil.scm"
    names="$names \"gerbil/$m\""
done
{
    echo "(include \"six-expand.scm\")"
    echo "(include \"$here/../gxc-start.scm\")"
    echo "(##run-main (lambda () (gerbil-runtime-init! '($names \"gerbil/runtime\" \"gerbil/expander\" \"gerbil/compiler\")) (apply start#main (cdr (command-line)))))"
} >> "$work/gerbil.scm"
(cd "$work" && "$root/build/tower-r7rs" --snapshot --gambit gerbil.scm --library "$root/lib/" --wasm -o "$out/gxc.wasm" 2> warnings) \
    || { grep -v ': warning' "$work/warnings" | head -20; exit 1; }

cp "$root/runtime/wasm/tower.js" "$root/runtime/wasm/snapshot.mjs" "$here/../std-test-locks.js" "$here/pool.mjs" "$here/../web/gxc-driver.ss" "$out"
# the core: interfaces and the Scheme of the modules, no native code; std: its sources, without the tests
rm -rf "$out/lib" "$out/std" "$out/runtime"; mkdir -p "$out/lib/gerbil" "$out/std"
cp -r "$RUNTIME" "$out/runtime"
# LOCATE, the text of a template string: the same code as the JavaScript way's, with names that Tower has not got put by what they are
LOCATEJS=${LOCATEJS:-${GERBIL:+$GERBIL/src/gerbil/js/gerbil-scheme/src/compile.js}}
rm -f "$out/locate.scm"
if [ -n "$LOCATEJS" ] && grep -q '^const LOCATE = `$' "$LOCATEJS" 2>/dev/null; then
    awk '/^const LOCATE = `$/ { on = 1; next } on && sub(/`;$/, "") { print; exit } on' "$LOCATEJS" \
        | sed 's/##with-exception-catcher/with-exception-catcher/g; s/(##position->filepos (\(##locat-start-position locat\)))/(\1)/' > "$out/locate.scm"
fi
# for npm pack; no "type": gxc.js is a module and std-test-locks.js is not
echo '{ "name": "gerbil-gxc", "version": "0.0.0", "private": true }' > "$out/package.json"
(cd "$LIBGERBIL" && find . -type f \( -name '*.ssi' -o -name '*.ssxi' -o -name '*.scm' \) | tar -cf - -T -) | tar -xf - -C "$out/lib/gerbil"
(cd "$STD" && find . \( -name test -o -name tests \) -prune -o -type f \( -name '*.ss' ! -name '*-test.ss' -o -name '*.scm' -o -name '*.js' -o -name gerbil.pkg \) -print | tar -cf - -T -) | tar -xf - -C "$out/std"
# the code of the compiler is in the program: what a build reads of the core is its interfaces, the code for macros and that of the other modules
find "$out/lib/gerbil/compiler" \( -name '*~0.scm' -o -name '*~0~types.scm' \) -delete
sh "$here/missing.sh" "$out" "$LIBGERBIL" || exit 1
ls -l "$out/gxc.wasm"
