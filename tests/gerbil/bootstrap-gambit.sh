#!/bin/sh
# The bootstrap of bootstrap.sh with Gambit, to compare the time: GERBIL=directory TIMES=file bootstrap-gambit.sh output
# MEASURE: a command that runs the longest part of `generate', such as /usr/bin/time -a -o file -f %M, for its memory.
# GERBIL: a Gerbil after ./configure and make, or only make boot, which builds the Gambit in it; only read. The steps are those of Gerbil's src/build.sh, stage0 and the
# Scheme of stage1, and twice, as in bootstrap.sh:
#   make      gsc and gcc compile Scheme that Gerbil's compiler has made (build0.scm, as many at once as there are processors): a Gerbil
#   generate  this Gerbil compiles runtime, expander, compiler and core to Scheme; `true' stands in for gsc, as in bootstrap.sh
set -e
here=$(cd "$(dirname "$0")" && pwd); trap 's=$?; [ $s = 0 ] || tail -n 30 "$tmp/log"' EXIT
GERBIL=$(cd "$GERBIL" && pwd); mkdir -p "$1"; tmp=$(cd "$1" && pwd); g=$GERBIL/build
mkdir -p "$tmp/home" "$tmp/src"; cp -r "$GERBIL/src/gerbil" "$GERBIL/src/build" "$tmp/src"; cd "$tmp/src"
[ -f gerbil/runtime/version.ss ] || echo '(def (gerbil-version-string) "v0.19")' > gerbil/runtime/version.ss     # as bootstrap.sh does
gcc -O2 -o boot-gxi gerbil/boot-gxi.c
export PATH="$g/bin:$PATH" GERBIL_BUILD_PREFIX="$g" GERBIL_PATH="$tmp/home" GAMBOPT="~~bin=$g/bin,~~lib=$g/lib,~~include=$g/include"
gsi=$GERBIL/bootstrap/bin/gsi; [ -x "$gsi" ] || gsi=$GERBIL/src/gambit/gsi/gsi
make_gerbil() {                         # name, directory with gerbil/
    mkdir -p "$tmp/$1/lib" "$tmp/$1/bin"; cp -R "$2/gerbil" "$tmp/$1/lib"; find "$tmp/$1/lib" -name '*.scm' > .build.stage0
    GERBIL_GSC="$g/bin/gsc" GERBIL_BUILD_CORES="${JOBS:-$(nproc)}" CORCXXFLAGS_GAMBUILD="$(gambuild-C CORCXXFLAGS_GAMBUILD) -mno-vzeroupper" \
        "$gsi" ./build/build0.scm > "$tmp/log" 2>&1
    cp gerbil/boot/*.scm "$tmp/$1/lib"; cp boot-gxi "$gsi" "$tmp/$1/bin"
}
build() {                               # name, output
    mkdir -p "$2/lib/gerbil" "$2/lib/static"
    (export GERBIL_HOME="$tmp/$1" GERBIL_STAGE0="$tmp/$1" GERBIL_LOADPATH="$tmp/$1/lib" GERBIL_GSC=true GERBIL_BUILD_PREFIX="$2" \
        GERBIL_BUILTIN_SSXI="$2/lib/gerbil/builtin.ssxi" GERBIL_GSI="$tmp/$1/bin/gsi"
     "$tmp/$1/bin/boot-gxi" ./build/build-builtin-ssxi.ss && $MEASURE "$tmp/$1/bin/boot-gxi" ./build/build1.ss) > "$tmp/log" 2>&1
}
. "$here/timed.sh"
timed make1 make_gerbil gerbil1 "$GERBIL/src/bootstrap"
timed generate1 build gerbil1 "$tmp/output1"
timed make2 make_gerbil gerbil2 "$tmp/output1/lib"
timed generate2 build gerbil2 "$tmp/output2"
diff -r "$tmp/output1/lib" "$tmp/output2/lib" > "$tmp/log" || { echo "Bootstrap of Gerbil with Gambit: FAILED: the second output is not the first one"; head "$tmp/log"; exit 1; }
echo "Bootstrap of Gerbil with Gambit: ok, a fixed point: $(find "$tmp/output1/lib" -type f | wc -l) files"
