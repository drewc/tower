#!/bin/sh
# build.sh gerbil-doc work: the web app of Gerbil's tutorial (gerbil-doc/src/tutorial/webapp), its sources unchanged, compiled by gxc for the target js and by
# Tower for WebAssembly: work/app.wasm and work/app.js; and forms.ss here, work/forms.wasm, which node runs. Needs make, GERBIL (a checkout of Gerbil that is built) and work, which this fills.
set -e
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../../.." && pwd); doc=$1; mkdir -p "$2"; work=$(cd "$2" && pwd)
: "${GERBIL:?set GERBIL}"
mkdir -p "$work/src" "$work/out" "$work/home" "$work/std/src"
cp "$doc"/src/tutorial/webapp/src/*.ss "$here/forms.ss" "$here/sync.ss" "$work/src"; cp "$doc"/src/tutorial/webapp/public/tips.json "$work"
export GERBIL_HOME="$GERBIL/build" GERBIL_GSC=true GERBIL_PATH="$work/home"
# std/js and what it needs, for the target js
[ -d "$work/std/src/std" ] || cp -r "$GERBIL/src/std" "$work/std/src"; cp "$here/../std.ss" "$work/std/src/std/tower-std.ss"
export GERBIL_BUILD_PREFIX="$work/std" GERBIL_LOADPATH="$work/std/lib:$work/std/src"
m=js
while [ -n "$m" ]; do
    (cd "$work/std/src/std" && TARGET=js MODULES="$m" "$GERBIL_HOME/bin/gxi" tower-std.ss)
    m=$(python3 -I "$here/../link.py" "$work/std/lib" std/js 2>&1 >/dev/null | sed -n 's|^no module std/\([^ ]*\) in .*|\1|p')
done
# The app, against std/js of the target js: what its macros make is decided when std/js is compiled. So we compile with a Gerbil home that has that one.
# six.infix wants Gambit's expander of SIX, which the compiler does not load by itself.
rm -rf "$work/js-home"; mkdir -p "$work/js-home/lib"
for f in "$GERBIL"/build/lib/*; do [ "${f##*/}" = std ] || ln -s "$f" "$work/js-home/lib/"; done
cp -rs "$GERBIL/build/lib/std" "$work/js-home/lib/std"; rm -f "$work"/js-home/lib/std/js[.~]*; cp "$work"/std/lib/std/js[.~]* "$work/js-home/lib/std/"
gambit=$GERBIL/src/gambit
"$GERBIL/build/bin/gsc" "-:~~lib=$gambit/lib,~~include=$gambit/include,~~bin=$gambit/bin" -dynamic -o "$work/six-expand.o1" "$gambit/lib/_six/six-expand.scm"
cat > "$work/src/compile.ss" <<END
(load "$work/six-expand.o1")
(import :gerbil/compiler)
(for-each (lambda (m) (compile-module m [output-dir: "$work/out" optimize: #t target: 'js keep-scm: #t generate-ssxi: #t invoke-gsc: #f gsc-options: []]))
          '("element.ss" "counter.ss" "todo.ss" "forms.ss" "sync.ss"))
END
(cd "$work/src" && unset GERBIL_BUILD_PREFIX && GERBIL_HOME="$work/js-home" GERBIL_LOADPATH="$work/out" "$GERBIL/build/bin/gxi" compile.ss)
# std/js compiled for C makes each (js ...) of the app an error, and the app stops at its start (see the options in ../std.ss)
! grep -q 'JavaScript is only in the js target' "$work/out/static/element.scm" || { echo "build.sh: FAILED, std/js was not compiled for the target js"; exit 1; }
# A second app, of the package app: what js-import and import-js ask of it (imports/)
rm -rf "$work/imports" "$work/imports-other" "$work/tower-js"; cp -r "$here/imports" "$here/imports-other" "$work"
cat > "$work/imports/compile.ss" <<END
(import :gerbil/compiler)
(for-each (lambda (m) (compile-module m [output-dir: "$work/out" optimize: #t target: 'js keep-scm: #t generate-ssxi: #t invoke-gsc: #f gsc-options: []]))
          '("say.ss" "pages/shared.ss" "pages/one.ss" "pages/two.ss" "pages/bad.ss" "pages/three.ss" "pages/four.ss" "main.ss" "$work/imports-other/words.ss"))
END
(cd "$work/imports" && unset GERBIL_BUILD_PREFIX && GERBIL_HOME="$work/js-home" GERBIL_LOADPATH="$work/out" "$GERBIL/build/bin/gxi" compile.ss)
cd "$work"
runtime=""
for m in gambit util table control system c3 mop mop-system-classes error interface hash thread readtable repl loader init; do runtime="$runtime $GERBIL/src/bootstrap/gerbil/runtime/$m~0.scm"; done
runtime="$runtime $(python3 -I "$here/../link.py" "$work/std/lib" std/js)"
inside=$(printf '%s\n' $runtime | sed -n -e 's|\(~0\)\{0,1\}\.scm$||' -e 's|^.*/\(std/.*\)$|"\1"|p' -e 's|^.*/\(gerbil/runtime/[^/]*\)$|"\1"|p' | tr '\n' ' ')
program() {             # name source module ...: the runtime and std/js, which start, and then the modules of the app, as a main.js imports them;
    name=$1 source=$2; shift 2      # source: where their files are, for the paths that they import
    files=; [ $name != imports ] || files="--files $name"             # what only an import needs is in files of its own, which a page fetches then
    {
        for f in $runtime; do echo "(include \"$f\")"; done
        echo "(gerbil-runtime-init! '($inside\"gerbil/runtime\"))"
        python3 -I "$here/../modules.py" $files "$work/out" "$source" "$work" "$@"
    } > $name.scm
    cold=; [ $name != app ] || cold="--cold $here/../cold-runtime-web.txt"        # the app in two files, of which a page fetches the second later
    "$root/build/tower-r7rs" --gambit $name.scm --library "$root/lib/" --wasm $cold ${files:+$files.files} -o $name.wasm 2> warnings || { grep -v ': warning' warnings | head; exit 1; }
    ls -l $name.wasm $name.js $(ls $name.imports.js 2>/dev/null)
}
program app "$work/src" element counter todo sync
program forms "$work/src" forms
program imports "$work/imports:$work/imports-other" app/main
