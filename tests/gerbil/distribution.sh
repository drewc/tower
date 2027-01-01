#!/bin/sh
# All of Gerbil 0.19, unchanged, with Tower in place of Gambit: what its src/build.sh makes, by the same scripts of Gerbil, one after the other. The
# stand-ins for gsc and gcc (gsc, gcc) make machine code with Tower: programs, and for each module an extension that `gxi' loads.
#
#     GERBIL=directory distribution.sh OUTPUT [STAGE ...]    a checkout of Gerbil 0.19, which is only read. See docs/GERBIL.md.
#
#   boot     tests/gerbil/bootstrap.sh: the Gerbil that Gerbil has compiled, up to the fixed point
#   core     its runtime, expander and compiler as machine code, and bin/gerbil, which is all of gxi, gxc and the other commands
#   stdlib, lang, tools     the library, the languages, the commands, each module as machine code as soon as it is translated
#   test     Gerbil's own tests, with gxtest: test.py
#
# Without a stage: all of them. OUTPUT/build is then what an installation has. JOBS: processes at once.
usage() { sed -n '2,/^[^#]/s/^# \{0,1\}//p' "$0"; exit 64; }
[ -n "$1" ] && [ -f "$GERBIL/src/std/build-spec.ss" ] || usage
GERBIL=$(cd "$GERBIL" && pwd); here=$(cd "$(dirname "$0")" && pwd); mkdir -p "$1"; out=$(cd "$1" && pwd); shift
[ $# -gt 0 ] || set -- boot core stdlib lang tools test
jobs=${JOBS:-$(nproc)}; build=$out/build; unset JOBS GERBIL_HOME
export OPT="${OPT:--O1}" GERBIL_PREFIX="$out/installed" GERBIL_SOURCE="$out/src" GERBIL_BUILD_PREFIX="$build" GERBIL_GSC="$here/gsc" GERBIL_GCC="$here/gcc" \
    GERBIL_PATH="$out/home" GERBIL_GXC="$build/bin/gxc" GERBIL_LOADPATH="$build/lib" GERBIL_BUILD_CORES="$jobs" GERBIL_TOWER_FOR="$build/bin/gerbil"
stage() {
    case $1 in
        boot) GERBIL=$GERBIL "$here/bootstrap.sh" "$out/boot" ;;
        core)
            mkdir -p "$build/bin" "$build/lib" "$out/home" &&
            for d in src doc dist; do [ ! -d "$GERBIL/$d" ] || [ -d "$out/$d" ] || cp -r "$GERBIL/$d" "$out" || return; done &&
            cp "$out/boot/src/gerbil/runtime/version.ss" "$out/src/gerbil/runtime" && cp -r "$out/boot/output2/lib/." "$build/lib" && : > "$build/lib/_gambit#.scm" &&
            (cd "$out/src" && GERBIL_HOME=$build GERBIL_STAGE0=$build "$out/boot/gerbil2" ./build/build-bach.ss) &&
            (cd "$build/bin" && ln -sf gerbil gxi && ln -sf gerbil gxc) && cp "$out"/src/gerbil/interactive/*.ss "$build/lib" &&
            find "$build/lib/gerbil" -name '*.scm' -print0 | JOBS=1 xargs -0 -n 1 -P "$jobs" "$here/gsc" ;;
        stdlib|lang|tools)
            d=$1; [ "$d" = stdlib ] && d=std
            (cd "$out/src/$d" && export PATH="$build/bin:$PATH" JOBS=1 && gxi ./build.ss) || return
            [ "$1" = tools ] || return 0
            for t in "$out"/src/tools/gx*.ss; do case $t in *-test.ss) ;; *) ln -sf gerbil "$build/bin/$(basename "$t" .ss)" ;; esac; done ;;
        test) export PATH="$build/bin:$PATH"; python3 -I "$here/test.py" "$out" "$jobs" ;;
        *) usage ;;
    esac
}
for s; do
    start=$(date +%s)
    if stage "$s" > "$out/$s.log" 2>&1; then echo "Gerbil on Tower: $s: ok, $(($(date +%s) - start)) s"
    else echo "Gerbil on Tower: $s: FAILED after $(($(date +%s) - start)) s: $out/$s.log"; tail -15 "$out/$s.log"; exit 1; fi
done
