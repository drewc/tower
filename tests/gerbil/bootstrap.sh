#!/bin/sh
# The bootstrap of Gerbil 0.19 with Tower in place of Gambit. Gerbil is written in Gerbil, and unchanged here; its bootstrap/ has the Scheme that its
# compiler made of an earlier version of itself.
#
#   1. Tower compiles this Scheme as it is, with its option --gambit and gambit.sld for what it wants from Gambit: the first Gerbil.
#   2. The first Gerbil runs the first stage of Gerbil's own build, its scripts build-builtin-ssxi.ss and build1.ss, which compile Gerbil's runtime, expander
#      and compiler from their sources: the first output. If Gambit has built Gerbil there, too, then we compare with what this has given.
#   3. Tower compiles the first output: the second Gerbil. It does the same, from the first output alone. The second output must be the first one, byte for byte.
#
#     GERBIL=directory bootstrap.sh [output]     a checkout of Gerbil 0.19, which is only read; it does nothing without one. See docs/GERBIL.md.
#     STEPS="std tests" GERBIL=directory bootstrap.sh output     some steps, in an output that already has the results of the steps before them.
#
# Where the build calls gsc for machine code, nothing happens: what Tower compiles is the Scheme. OPT: the options of the C compiler, -O0 if not set.
# ENGINE=node, or another one: the first Gerbil is compiled to WebAssembly, too, and makes the first output again in that engine.
# STD=1: the second Gerbil also compiles Gerbil's library, std/, and with ENGINE the one in WebAssembly does, with the same result.
# TESTS=1: with STD; and the tests of the library run, in a Gerbil that has its modules with C inside, which gets libsqlite3, libssl, libcrypto, libz and libutil,
# and with ENGINE those that Gerbil has for JavaScript, on the library compiled for it. std-test.txt names those that fail. NODE_MODULES: where @sqlite.org is.
# Seven minutes and 3 GB; with ENGINE three more. The library takes another ten, and ten again in an engine; its tests ten natively, and thirty in an engine.
#
# STEPS: a list of steps, run in this order: gerbil (gerbil1, output1, gerbil2, output2, the fixed point), wasm (gerbil1 in ENGINE, the same output1),
# std (the library), std-wasm (the library in ENGINE, the same), install (gerbil3, gxrun, installed/, gxexec; the library moves to lib-C), tests (the tests
# of the library, natively), js (the library for JavaScript, and gerbil2 in ENGINE), tests-js (the tests of that). Without STEPS: what STD, TESTS and ENGINE ask for.
# TEST_OPTIONS: for std-test.py, such as "-j 4 -s 1/3". Each step needs the results of the steps before it in the same output.
[ -f "$GERBIL/src/bootstrap/gerbil/runtime/mop~0.scm" ] || { echo "Bootstrap of Gerbil: not tested, set GERBIL to a checkout of version 0.19: see docs/GERBIL.md"; exit 0; }
GERBIL=$(cd "$GERBIL" && pwd); here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd)
if [ -n "$1" ]; then mkdir -p "$1"; tmp=$(cd "$1" && pwd)
else mkdir -p "$root/build"; tmp=$(mktemp -d "$root/build/gerbil.XXXXXX"); trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM; fi
[ -z "$TESTS" ] || STD=1
fail() { echo "Bootstrap of Gerbil: FAILED: $1"; [ ! -f "$2" ] || { grep -v ': warning: ' "$2" | head -n 20; echo ...; tail -n 20 "$2"; }; exit 1; }
mkdir -p "$tmp/home" "$tmp/src"; [ -d "$tmp/src/gerbil" ] || cp -r "$GERBIL/src/gerbil" "$GERBIL/src/build" "$tmp/src" || fail "no sources of Gerbil in $GERBIL/src"
# This file is made by Gerbil's build.sh, with Gambit: src/build/build-version.scm.
[ -f "$tmp/src/gerbil/runtime/version.ss" ] || echo '(def (gerbil-version-string) "v0.19")' > "$tmp/src/gerbil/runtime/version.ss"
export OPT="${OPT:--O0}" GERBIL_PATH="$tmp/home" GERBIL_HOME="$tmp/none" GERBIL_STAGE0="$tmp/none" GERBIL_GSC=true

make_gerbil() {                         # name, directory with gerbil/: its Scheme becomes the program $tmp/name. $more: further modules, their files; $with: options; $start: what it does
    l=$2/gerbil; mkdir -p "$tmp/$1.d"
    set -- "$1"
    for m in gambit util table control system c3 mop mop-system-classes error interface hash thread readtable repl loader init; do set -- "$@" "$l/runtime/$m~0.scm"; done
    for m in ast common stx index core top module compile root stxcase bootstrap init; do set -- "$@" "$l/expander/$m~0.scm"; done
    for m in base method contract compile inference optimize-base optimize-xform optimize-flow optimize-lift optimize-top optimize-spec optimize-ann optimize-loop \
        optimize-predicates optimize-proof optimize-inference optimize-arithmetic optimize-call optimize driver ssxi; do set -- "$@" "$l/compiler/$m~0.scm"; done
    n=$1; shift; set -- "$@" $more
    program "$@" "$here/$start.scm" > "$tmp/$n.d/gerbil.scm"
    compile "$n"
}
compile() {                             # name: $tmp/name.d/gerbil.scm becomes $tmp/name
    n=$1
    (cd "$tmp/$n.d" && "${TOWER:-$root/bin/tower}" --gambit gerbil.scm $with -o "$tmp/$n") > "$tmp/log" 2>&1 || fail "tower" "$tmp/log"
}
program() {                             # files: a program that includes them, and then does what gxc -exe does for a main procedure
    for f; do echo "(include \"$f\")"; done
    # the modules that are in the program, as the loader names them, so that it does not load them again: those of Gerbil and of its library
    inside=$(printf '%s\n' "$@" | sed -n -e 's|\(~0\)\{0,1\}\.scm$||' -e 's|^.*/\(std/.*\)$|"\1"|p' -e 's|^.*/\(gerbil/runtime/[^/]*\)$|"\1"|p' \
        -e 's|^.*/\(gerbil/expander/[^/]*\)$|"\1"|p' -e 's|^.*/\(gerbil/compiler/[^/]*\)$|"\1"|p' | tr '\n' ' ')
    echo "(##run-main (lambda () (gerbil-runtime-init! '($inside\"gerbil/runtime\" \"gerbil/expander\" \"gerbil/compiler\")) (apply start#main (cdr (command-line)))))"
}
build() {                               # gerbil, where the modules are that it loads, output: what src/build.sh calls "compiling gerbil core"
    rm -rf "$3"; mkdir -p "$3/lib/gerbil" "$3/lib/static"
    (cd "$tmp/src" && export GERBIL_LOADPATH="$2" GERBIL_BUILD_PREFIX="$3" GERBIL_BUILTIN_SSXI="$3/lib/gerbil/builtin.ssxi" &&
        "$1" ./build/build-builtin-ssxi.ss && "$1" ./build/build1.ss) > "$tmp/log" 2>&1 || fail "$1" "$tmp/log"
}

make_wasm() {                           # name: this Gerbil in WebAssembly, and a command $tmp/name-wasm that runs it with ENGINE; $before: options for the engine
    (cd "$tmp/$1.d" && "$root/build/tower-r7rs" --gambit gerbil.scm --library "$root/lib/" --wasm -o "$tmp/$1.wasm") > "$tmp/log" 2>&1 || fail "tower --wasm" "$tmp/log"
    case $ENGINE in *jsc) end=-- ;; *) end= ;; esac
    mkdir -p "$tmp/js"; cp "$root/runtime/wasm/tower.js" "$tmp/js"
    printf '#!/bin/sh\nexec %s "%s" %s "%s" "$@"\n' "$ENGINE $before" "$tmp/js/tower.js" "$end" "$tmp/$1.wasm" > "$tmp/$1-wasm"; chmod +x "$tmp/$1-wasm"
}

std() {                                 # gerbil, output. A process for 50 modules: for all of them, the 4 GB of WebAssembly are not enough
    rm -rf "$2"; mkdir -p "$2/lib"
    # for JavaScript, Gerbil's own modules are in its lib too: a process may use those for C and for JavaScript (expander/module.ss)
    [ "$TARGET" != js ] || cp -r "$tmp/output1/lib/gerbil" "$2/lib" || fail "no modules of Gerbil in $tmp/output1"
    (cd "$tmp/src/std" && export GERBIL_BUILD_PREFIX="$2" GERBIL_LOADPATH="$2/lib:$tmp/output1/lib:$tmp/src" &&
        "$1" tower-std.ss > "$tmp/modules" && python3 -I "$here/order.py" . < "$tmp/modules" > "$tmp/order" && [ -s "$tmp/order" ] &&
        xargs -n 50 sh -c 'MODULES="$*" exec "$0" tower-std.ss' "$1" < "$tmp/order") > "$tmp/log" 2>&1 || fail "$1, the library" "$tmp/log"
}
more= with= before= start=start

step_gerbil() {                         # gerbil1, output1, gerbil2, output2: the fixed point
    make_gerbil gerbil1 "$GERBIL/src/bootstrap"
    build "$tmp/gerbil1" "$GERBIL/src/bootstrap" "$tmp/output0"
    make_gerbil gerbil1b "$tmp/output0/lib"
    build "$tmp/gerbil1b" "$tmp/output0/lib" "$tmp/output1"
    files=$(find "$tmp/output1/lib" -type f | wc -l)
    gambit=$GERBIL/build/lib/gerbil/compiler/driver~0.scm
    if [ -f "$gambit" ] && [ -n "$(find "$GERBIL/src/gerbil/runtime" "$GERBIL/src/gerbil/expander" "$GERBIL/src/gerbil/compiler" -name '*.ss' -newer "$gambit" | head -n 1)" ]; then
        echo "Bootstrap of Gerbil: not compared with Gambit, whose build in $GERBIL is older than the sources"
    elif [ -f "$gambit" ]; then
        python3 -I "$here/same.py" -common "$GERBIL/build/lib" "$tmp/output1/lib" > "$tmp/log" || fail "other output than with Gambit" "$tmp/log"
        echo "Bootstrap of Gerbil: the same $files files as with Gambit"
    fi
    make_gerbil gerbil2 "$tmp/output1/lib"
    build "$tmp/gerbil2" "$tmp/output1/lib" "$tmp/output2"
    diff -r "$tmp/output1/lib" "$tmp/output2/lib" > "$tmp/log" || fail "the second output is not the first one" "$tmp/log"
    echo "Bootstrap of Gerbil: ok, a fixed point: $files files"
}

step_wasm() {                           # gerbil1 in ENGINE makes the same output1
    [ -n "$ENGINE" ] || fail "wasm needs ENGINE"
    files=$(find "$tmp/output1/lib" -type f | wc -l)
    make_wasm gerbil1
    build "$tmp/gerbil1-wasm" "$GERBIL/src/bootstrap" "$tmp/output-wasm"
    diff -r "$tmp/output0/lib" "$tmp/output-wasm/lib" > "$tmp/log" || fail "other output in WebAssembly" "$tmp/log"
    echo "Bootstrap of Gerbil: the same $files files in WebAssembly, $ENGINE"
}

step_std() {                            # the library, natively, by gerbil2
    [ -d "$tmp/src/std" ] || cp -r "$GERBIL/src/std" "$tmp/src" || fail "no library in $GERBIL/src"
    cp "$here/std.ss" "$tmp/src/std/tower-std.ss" || fail "no library in $GERBIL/src"
    std "$tmp/gerbil2" "$tmp/std"
    modules=$(grep -c "^module " "$tmp/modules") files=$(find "$tmp/std/lib" -type f | wc -l)
    echo "Library of Gerbil: ok, $modules modules, $files files"
}

step_std_wasm() {                       # the library in ENGINE, the same as the native one
    [ -n "$ENGINE" ] || fail "std-wasm needs ENGINE"
    make_wasm gerbil2                   # the compiler that made std: src/bootstrap is older than the sources here
    std "$tmp/gerbil2-wasm" "$tmp/std-wasm"
    files=$(find "$tmp/std/lib" -type f | wc -l)
    diff -r "$tmp/std/lib" "$tmp/std-wasm/lib" > "$tmp/log" || fail "another library in WebAssembly" "$tmp/log"
    echo "Library of Gerbil: the same $files files in WebAssembly, $ENGINE"
}

step_install() {                        # gerbil3, with the library that has C inside (lib-C), gxrun, installed/ and gxexec
    [ -d "$tmp/lib-C" ] || mv "$tmp/std" "$tmp/lib-C"
    std=$tmp/lib-C/lib/std; home=$tmp/installed; bin=$home/bin; mkdir -p "$bin" "$home/lib"
    [ -d "$home/lib/gerbil" ] || cp -r "$tmp/output1/lib/gerbil" "$home/lib"; ln -sfn "$std" "$home/lib/std"     # for ~~bin and ~~lib
    with_c=$(cd "$std" && grep -rlE '\((c-declare|c-lambda|c-define-type|##c-code|c-initialize)' --include='*~0.scm' . | sed 's|^\./|std/|; s|~0\.scm$||' | grep -v '^std/debug/heap$' | sort)
    more=$(python3 -I "$here/link.py" "$tmp/lib-C/lib" $with_c) || fail "link.py"
    with="-lsqlite3 -lssl -lcrypto -lz -lutil"
    make_gerbil gerbil3 "$tmp/output1/lib"
    cp "$here/gsc.sh" "$bin/gsc"
    tool() {                            # name: this command of Gerbil, a script that gerbil3 runs
        sed "s|g[a-z]*-main.ss|$tmp/src/gerbil/&|" "$here/$1.ss" > "$tmp/$1.ss"
        printf '#!/bin/sh\n%sexec "%s" "%s" "$@"\n' "$2" "$tmp/gerbil3" "$tmp/$1.ss" > "$bin/$1"; chmod +x "$bin/$1"
    }
    tool gxi; tool gxc "GERBIL_GSC='$bin/gsc' "; cp "$bin/gxi" "$bin/gerbil"
    [ -d "$tmp/src/tools" ] || cp -r "$GERBIL/src/tools" "$tmp/src"
    GERBIL_HOME=$home "$bin/gxc" -S -s -d "$home/lib" "$tmp/src/tools/gxrun.ss" > "$tmp/log" 2>&1 || fail "gxrun.ss" "$tmp/log"
    # A server of the tests starts others, and does not wait long: with Gambit they are machine code. So here gxrun has their modules inside.
    more="$(python3 -I "$here/link.py" "$tmp/lib-C/lib" $with_c std/error std/cli/getopt std/ensemble/server/subserver) $home/lib/gerbil/tools/gxrun~0.scm" start=run
    make_gerbil gxrun "$tmp/output1/lib"
    more= with= start=start; ln -f "$tmp/gxrun" "$bin/gxrun"
    find "$std" -name '*.scm' ! -name '*~types.scm' | while read -r f; do ln -f "$f" "${f%.scm}.o1"; done        # what is installed has objects, see gsc.sh
    gcc -std=c11 -O2 "$GERBIL/src/tools/gxexec.c" -o "$bin/gxexec" || fail "gxexec.c"
}

step_tests() {                          # the tests of the library, natively
    status=0
    echo "Tests of Gerbil's library:"; "$here/std-test.py" $TEST_OPTIONS C "$tmp" "$tmp/gerbil3" $TEST_NAMES || status=1
    return $status
}

step_js() {                             # the library for JavaScript, and gerbil2 in ENGINE
    [ -n "$ENGINE" ] || fail "js needs ENGINE"
    TARGET=js std "$tmp/gerbil2" "$tmp/lib-js"
    case $ENGINE in *node) before="--stack-size=50000 --require $here/std-test-locks.js" ;; esac
    make_wasm gerbil2
    mkdir -p "$tmp/installed-js/bin"            # the gxi that tests start
    sed "s|g[a-z]*-main.ss|$tmp/src/gerbil/&|" "$here/gxi.ss" > "$tmp/gxi-js.ss"
    printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$tmp/gerbil2-wasm" "$tmp/gxi-js.ss" > "$tmp/installed-js/bin/gxi"; chmod +x "$tmp/installed-js/bin/gxi"
    modules=${NODE_MODULES:-$GERBIL/src/gerbil/js/gerbil-scheme/node_modules}; [ ! -d "$modules" ] || ln -sfn "$modules" "$tmp/js/node_modules"
}

step_tests_js() {                       # the tests of the library for JavaScript, in ENGINE
    [ -n "$ENGINE" ] || fail "tests-js needs ENGINE"
    status=0
    echo "Tests of Gerbil's library in WebAssembly, $ENGINE:"; "$here/std-test.py" $TEST_OPTIONS js "$tmp" "$tmp/gerbil2-wasm" || status=1
    return $status
}

steps=$STEPS
if [ -z "$steps" ]; then                # without STEPS: what the variables ask for
    steps=gerbil; [ -z "$ENGINE" ] || steps="$steps wasm"
    [ -z "$STD" ] || steps="$steps std"; [ -z "$STD" ] || [ -z "$ENGINE" ] || steps="$steps std-wasm"
    [ -z "$TESTS" ] || steps="$steps install tests"; [ -z "$TESTS" ] || [ -z "$ENGINE" ] || steps="$steps js tests-js"
fi
status=0
for step in $steps; do
    case $step in gerbil|wasm|std|std-wasm|install|tests|js|tests-js) ;; *) fail "there is no step $step" ;; esac
    "step_$(echo "$step" | tr - _)" || status=1
done
exit $status
