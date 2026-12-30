#!/bin/sh
# The back end for WebAssembly: do programs print the same as those made by way of C?
#
#     tests/wasm/run.sh [engine ...]        by default: node. Others: "deno run -A", gjs, "/path/to/jsc", "tests/wasm/browser.py chromium", the same with firefox
#
# Needs a build (make), and says nothing about what is missing there: docs/BACKENDS.md.
export TOWER_LANGUAGE=core
cd "$(dirname "$0")/../.." || exit 1
[ $# = 0 ] && set -- node
loader=${LOADER:-runtime/wasm/tower.js}
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

check() {                               # check program argument engine ...
    program=$1 size=$2 out=$tmp/$(basename "$1" .scm) compiler=tower-compiler options=--core switches=; shift 2
    case $program in
        tests/r7rs/*) compiler=tower-r7rs options=-O0 ;;
        tests/wasm/numbers.scm|tests/wasm/host.scm|tests/wasm/eval.scm) compiler=tower-r7rs options="-O0 --whole" ;;       # backtraces show how much
        tests/wasm/no-eval.scm) compiler=tower-r7rs options="-O0 --whole --no-eval --short-backtraces --keep tests/wasm/no-eval.keep" switches="--no-eval --no-function-names --short-backtraces --keep tests/wasm/no-eval.keep" ;;
        tests/wasm/small.scm) compiler=tower-r7rs options="-O0 --whole" switches=--small ;;      # --small on one side only: the same?
        tests/wasm/small-c.scm) compiler=tower-r7rs options="-O0 --whole --small" ;;
        tests/wasm/backtraces.scm) options="--core --whole" ;;                                      # has been inlined
    esac
    case $compiler in *r7rs) unset TOWER_LANGUAGE ;; esac                       # we are in a process of our own
    case $options in -O0*) options=${options#-O0}; export OPT=-O0 ;; esac
    build/$compiler "$program" --library lib/ --wasm $switches -o "$out.wasm" 2>"$out.log" &&
        bin/tower $options "$program" -o "$out" 2>>"$out.log" || { echo "$program: does not compile"; tail -n 5 "$out.log"; : >"$tmp/failed"; return; }
    timeout 60 "$out" $size >"$out.want" 2>&1; echo "status $?" >>"$out.want"
    for engine; do
        case $engine in *jsc) end=-- ;; *) end= ;; esac
        case $program,$engine in                      # that shell knows no directories, and says itself that there is no such file
            tests/wasm/files.scm,*jsc|tests/wasm/host.scm,*jsc|tests/r7rs/6.11-exceptions.scm,*jsc) continue ;;
            tests/wasm/host.scm,*browser.py*) continue ;;                                    # no /usr there
            tests/wasm/files.scm,*browser.py*)                                               # there, all files are in memory
                mkdir "$tmp/here" 2>/dev/null; : >"$tmp/here/file"
                engine=$(echo "$engine" | sed "s|browser.py|& -f Makefile -f src -f lib -f docs -f bench -f tests/wasm -f $tmp/here|") ;;
        esac
        timeout 60 $engine "$loader" $end "$out.wasm" $size >"$out.got" 2>&1; echo "status $?" >>"$out.got"
        case $engine in *jsc) sed -i '/^Exception: Error: the program ends with status /{s/.*status /status /;q}' "$out.got" ;; esac       # its own is always 3
        if cmp -s "$out.want" "$out.got"; then echo "$program, $engine: ok"
        else echo "$program, $engine: FAILED"; diff "$out.want" "$out.got" | head -n 10 | cut -c 1-300; : >"$tmp/failed"; fi
    done
}

# Is what comes in what the file says?
same() {
    [ -f "$1" ] || { echo "$1: no expected output"; return 1; }
    cat >"$tmp/said"
    cmp -s "$tmp/said" "$1" || { diff "$1" "$tmp/said" | head -n 10 | cut -c 1-300; return 1; }
}

jobs=0
while read -r program size; do
    check "$program" "$size" "$@" </dev/null &
    jobs=$((jobs + 1)); [ $((jobs % ${JOBS:-4})) = 0 ] && wait
done <<END
bench/ack.scm 5
bench/binary-trees.scm 8
bench/bytecode.scm 1000
bench/closures.scm 1000
bench/fannkuch.scm 7
bench/fib.scm 20
bench/list-ops.scm 100
bench/mandelbrot.scm 50
bench/matmul.scm 30
bench/nbody.scm 1000
bench/nqueens.scm 6
bench/quicksort.scm 1000
bench/sha256.scm 1000
bench/sieve.scm 10000
bench/spectral-norm.scm 30
bench/word-count.scm 1000
tests/compiler/exits.scm
tests/compiler/facts.scm
tests/compiler/macro-names.scm
tests/compiler/places.scm
tests/compiler/scopes.scm
tests/compiler/unwinding.scm
tests/lib/test-base.scm
tests/lib/test-clauses.scm
tests/lib/test-errors.scm
tests/lib/test-eval.scm
tests/lib/test-hash.scm
tests/lib/test-macros.scm
tests/lib/test-numbers.scm
tests/wasm/collector.scm
tests/wasm/threads.scm
tests/wasm/files.scm $tmp
tests/wasm/backtraces.scm
tests/wasm/numbers.scm
tests/wasm/host.scm
tests/wasm/eval.scm
tests/wasm/no-eval.scm
tests/wasm/small.scm
tests/wasm/small-c.scm
tests/r7rs/4.3-macros.scm
tests/r7rs/5-structure.scm
tests/r7rs/6.10-control.scm
tests/r7rs/6.11-exceptions.scm
tests/r7rs/6.2-complex.scm
tests/r7rs/6.2-numbers.scm
tests/r7rs/6.7-strings.scm
tests/r7rs/tower-eval.scm
tests/r7rs/tower-tables.scm
END
wait

# These have their output in a file. Without memory: 4 GB is all that a program can have here. With JavaScript: C has none.
for name in memory javascript; do
    build/tower-compiler tests/wasm/$name.scm --library lib/ --wasm -o "$tmp/$name.wasm" || : >"$tmp/failed"
    for engine; do
        case $engine in *jsc) end=-- ;; *) end= ;; esac
        case $name,$engine in javascript,*jsc) continue ;; esac                  # that shell has no timers
        if timeout 60 $engine "$loader" $end "$tmp/$name.wasm" 2>&1 | same tests/wasm/$name.out; then echo "tests/wasm/$name.scm, $engine: ok"
        else echo "tests/wasm/$name.scm, $engine: FAILED"; : >"$tmp/failed"; fi
    done
done
# Programs with js bodies, which C cannot run: their output is in a file. Node, and node as a page, and the others that import modules.
for test in js js-r7rs js-objects js-promise js-callbacks js-output js-yield js-breathe js-texts js-sync js-library; do
    compiler=tower-compiler; case $test in js-r7rs|js-library) compiler=tower-r7rs ;; esac
    build/$compiler tests/wasm/$test.scm --library lib/ --wasm -o "$tmp/$test.wasm" && [ -s "$tmp/$test.js" ] || { echo "tests/wasm/$test.scm: does not compile"; : >"$tmp/failed"; continue; }
    for engine; do
        case $engine in *jsc|*browser.py*) continue ;; esac
        if { timeout 60 $engine "$loader" "$tmp/$test.wasm" 2>&1; echo "status $?"; } | same tests/wasm/$test.out; then echo "tests/wasm/$test.scm, $engine: ok"
        else echo "tests/wasm/$test.scm, $engine: FAILED"; : >"$tmp/failed"; fi
        [ "$engine" = node ] || continue
        if { timeout 60 node tests/wasm/page.js "$loader" "$tmp/$test.wasm" 2>&1; echo "status $?"; } | same tests/wasm/$test.out; then echo "tests/wasm/$test.scm, as in a page: ok"
        else echo "tests/wasm/$test.scm, as in a page: FAILED"; : >"$tmp/failed"; fi
    done
done
# After the end of the program, a sync function throws. Only as in a page: in node, the process ends with the program.
for engine; do
    [ "$engine" = node ] || continue
    if build/tower-compiler tests/wasm/js-ended.scm --library lib/ --wasm -o "$tmp/ended.wasm" && { timeout 60 node tests/wasm/page.js "$loader" "$tmp/ended.wasm" 2>&1; echo "status $?"; } | same tests/wasm/js-ended.out
    then echo "tests/wasm/js-ended.scm, as in a page: ok"; else echo "tests/wasm/js-ended.scm, as in a page: FAILED"; : >"$tmp/failed"; fi
done
# A file that is not ready in a procedure that JavaScript calls: a pipe with nothing in it for a while
for engine; do
    [ "$engine" = node ] || continue
    if build/tower-compiler tests/wasm/js-unready.scm --library lib/ --wasm -o "$tmp/unready.wasm" && { { sleep 2; echo late; } | { timeout 60 node "$loader" "$tmp/unready.wasm" 2>&1; echo "status $?"; }; } | same tests/wasm/js-unready.out
    then echo "tests/wasm/js-unready.scm, node: ok"; else echo "tests/wasm/js-unready.scm, node: FAILED"; : >"$tmp/failed"; fi
done
# Calls that wait while their functions are collected
for engine; do
    [ "$engine" = node ] || continue
    if build/tower-compiler tests/wasm/js-events.scm --library lib/ --wasm -o "$tmp/events.wasm" && { timeout 60 node --expose-gc "$loader" "$tmp/events.wasm" 2>&1; echo "status $?"; } | same tests/wasm/js-events.out
    then echo "tests/wasm/js-events.scm, node: ok"; else echo "tests/wasm/js-events.scm, node: FAILED"; : >"$tmp/failed"; fi
done
# Threads that events start, with a heartbeat of the program's own
if build/tower-compiler tests/wasm/heartbeat.scm --library lib/ --wasm -o "$tmp/heartbeat.wasm" && { timeout 60 node runtime/wasm/tower.js "$tmp/heartbeat.wasm" 2>&1; echo "status $?"; } | same tests/wasm/heartbeat.out
then echo "tests/wasm/heartbeat.scm, node: ok"; else echo "tests/wasm/heartbeat.scm, node: FAILED"; : >"$tmp/failed"; fi
# cond-expand (compilation-target ...): one program, both targets
for engine; do
    [ "$engine" = node ] || continue
    if build/tower-r7rs tests/wasm/cond-expand.scm --library lib/ --wasm -o "$tmp/ce.wasm" && { timeout 60 node "$loader" "$tmp/ce.wasm" 2>&1; echo "status $?"; } | same tests/wasm/cond-expand.out
    then echo "tests/wasm/cond-expand.scm, WebAssembly: ok"; else echo "tests/wasm/cond-expand.scm, WebAssembly: FAILED"; : >"$tmp/failed"; fi
    if bin/tower tests/wasm/cond-expand.scm -o "$tmp/ce" && { "$tmp/ce" 2>&1; echo "status $?"; } | same tests/wasm/cond-expand.c.out
    then echo "tests/wasm/cond-expand.scm, C: ok"; else echo "tests/wasm/cond-expand.scm, C: FAILED"; : >"$tmp/failed"; fi
    printf '(import (scheme base))\n(cond-expand (,#t 1))\n' >"$tmp/pure.scm"
    case $(bin/tower --r7rs "$tmp/pure.scm" -o "$tmp/pure" 2>&1) in *"an extension of Tower"*) echo "cond-expand with a comma, --r7rs: refused: ok" ;; *) echo "cond-expand with a comma, --r7rs: FAILED"; : >"$tmp/failed" ;; esac
done
# Bodies of another program are refused; and a program without them has no .js
for engine; do
    [ "$engine" = node ] && [ -s "$tmp/js.js" ] && [ -s "$tmp/js-r7rs.js" ] || continue
    cp "$tmp/js.js" "$tmp/right.js"; cp "$tmp/js-r7rs.js" "$tmp/js.js"
    got=$(node "$loader" "$tmp/js.wasm" 2>&1; echo "status $?")
    case $got in *"does not belong to this program"*"status 70") echo "js bodies of another program: ok" ;; *) echo "js bodies of another program: FAILED"; echo "$got"; : >"$tmp/failed" ;; esac
    cp "$tmp/right.js" "$tmp/js.js"
    if [ -e "$tmp/threads.wasm" ] && [ ! -e "$tmp/threads.js" ]; then echo "no .js without js bodies: ok"; else echo "no .js without js bodies: FAILED"; : >"$tmp/failed"; fi
done
# In a page nobody can sleep: the program leaves while its threads wait, and comes back.
for engine; do
    [ "$engine" = node ] || continue
    if [ -e "$tmp/threads.wasm" ] && [ "$(timeout 60 node tests/wasm/page.js "$loader" "$tmp/threads.wasm" 2>&1; echo "status $?")" = "$(cat "$tmp/threads.want")" ]
    then echo "tests/wasm/threads.scm, as in a page: ok"; else echo "tests/wasm/threads.scm, as in a page: FAILED"; : >"$tmp/failed"; fi
done
# bin/tower --wasm, with and without imports and -o, and tower run --wasm: these run in node
for engine; do
    [ "$engine" = node ] || continue
    printf '(import (scheme base) (scheme write) (scheme process-context))\n(write (cdr (command-line))) (newline) (exit 3)\n' >"$tmp/arguments.scm"
    printf '(define (f x) (* x x))\n(display (f 7)) (newline)\n' >"$tmp/square.scm"
    echo '(print (+ 1 2))' >"$tmp/core.scm"
    got=$(here=$PWD && cd "$tmp" && "$here/bin/tower" --wasm arguments.scm && node "$here/$loader" arguments.wasm a 'b c'; echo "status $?"
          "$here/bin/tower" square.scm --wasm -o other.wasm && node "$here/$loader" other.wasm
          "$here/bin/tower" --core --wasm core.scm && node "$here/$loader" core.wasm
          "$here/bin/tower" run --wasm arguments.scm d; echo "status $?"
          "$here/bin/tower" --core run --wasm core.scm)
    want=$(printf '("a" "b c")\nstatus 3\n49\n3\n("d")\nstatus 3\n3')
    if [ "$got" = "$want" ]; then echo "bin/tower --wasm: ok"; else echo "bin/tower --wasm: FAILED"; echo "$got"; : >"$tmp/failed"; fi
done
# --backtraces: separate prints what full does, and what none does without its file. The numbers of a build are written N.
for engine; do
    [ "$engine" = node ] || continue
    for kind in full separate none; do
        build/tower-r7rs tests/wasm/debug-file.scm --library lib/ --wasm --backtraces $kind -o "$tmp/debug-$kind.wasm" 2>"$tmp/debug.log" &&
            TOWER_LANGUAGE=core build/tower-compiler tests/wasm/debug-file-js.scm --library lib/ --wasm --backtraces $kind -o "$tmp/debugjs-$kind.wasm" 2>>"$tmp/debug.log" ||
            { echo "tests/wasm/debug-file.scm: does not compile"; : >"$tmp/failed"; }
    done
    said() { { timeout 60 node "$@" 2>&1; echo "status $?"; } | sed 's/#-\{0,1\}[0-9]\{1,\}/#N/g'; }
    debug() {                           # name expected program loader ...
        name=$1 want=$2 program=$3; shift 3
        if said "$@" "$program" | same tests/wasm/$want.out; then echo "tests/wasm/$name: ok"; else echo "tests/wasm/$name: FAILED"; : >"$tmp/failed"; fi
    }
    debug "debug-file.scm, full" debug-file.full "$tmp/debug-full.wasm" "$loader"
    debug "debug-file.scm, separate" debug-file.full "$tmp/debug-separate.wasm" "$loader"
    debug "debug-file.scm, none" debug-file.none "$tmp/debug-none.wasm" "$loader"
    debug "debug-file-js.scm, full" debug-file-js.full "$tmp/debugjs-full.wasm" "$loader"
    debug "debug-file-js.scm, separate" debug-file-js.full "$tmp/debugjs-separate.wasm" "$loader"
    debug "debug-file-js.scm, none" debug-file-js.none "$tmp/debugjs-none.wasm" "$loader"
    # as in a page, the file cannot be waited for during a call that answers at once
    debug "debug-file-js.scm, separate, as in a page" debug-file-js.none "$tmp/debugjs-separate.wasm" tests/wasm/page.js "$loader"
    printf 'tower-debug 0\n' >"$tmp/debug-separate.debug"
    # the cold file and the file of the descriptions at once
    build/tower-r7rs tests/wasm/debug-file.scm --library lib/ --wasm --backtraces separate --cold-record -o "$tmp/debug-record.wasm" 2>>"$tmp/debug.log" &&
        TOWER_PROFILE="$tmp/debug-profile" node "$loader" "$tmp/debug-record.wasm" >/dev/null 2>&1
    build/tower-r7rs tests/wasm/debug-file.scm --library lib/ --wasm --backtraces separate --cold "$tmp/debug-profile" -o "$tmp/debug-cold.wasm" 2>>"$tmp/debug.log"
    debug "debug-file.scm, separate and --cold" debug-file.full "$tmp/debug-cold.wasm" "$loader"
    debug "debug-file.scm, the file of another build" debug-file.none "$tmp/debug-separate.wasm" "$loader"
    rm "$tmp/debug-separate.debug"
    debug "debug-file.scm, no file" debug-file.none "$tmp/debug-separate.wasm" "$loader"
done
# The files name no directory of the machine that built them (the names of files in them: docs/BACKENDS.md), and --path-map says what
# they name instead. The program includes a file by its full name, and lies outside of the current directory.
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/paths/secret/inner; mkdir -p "$d" "$tmp/paths/out" || exit 1
    cat >"$d/part.scm" <<'PART'
(define (inner x) (+ 1 (car x)))
(define-host (twice (n int)) int (js "return 2 * n;"))
PART
    cat >"$d/prog.scm" <<PROG
(import (scheme base) (scheme write) (tower host))
(include "$d/part.scm")
(define (outer x) (+ 1 (inner x)))
(write (twice 21))
(newline)
(write (guard (e (#t 'caught)) (outer 5)))
(newline)
PROG
    paths() { build/tower-r7rs "$d/prog.scm" --library "$PWD/lib/" --wasm --backtraces separate "$@" 2>>"$tmp/paths.log"; }
    out=$tmp/paths/out
    paths --cold-record -o "$out/record.wasm" && TOWER_PROFILE="$tmp/paths/profile" node "$loader" "$out/record.wasm" >/dev/null &&
        rm "$out"/record* && paths --cold "$tmp/paths/profile" -o "$out/prog.wasm" || exit 1
    for dir in "$PWD" "$HOME" "$tmp"; do
        [ ${#dir} -gt 1 ] && grep -r -l -a -F "$dir" "$out" && { echo "names $dir"; exit 1; }
    done
    grep -q -a -F 'inner/part.scm:1' "$out"/prog*debug* || { echo "not inner/part.scm"; exit 1; }
    rm "$out"/*
    paths --path-map "$tmp/=elsewhere/" --path-map "$tmp/paths/secret/=src/" -o "$out/prog.wasm" || exit 1
    grep -q -a -F 'src/inner/part.scm:1' "$out"/prog*debug* || { echo "not src/inner/part.scm"; exit 1; }
    ! grep -r -a -q -F "$tmp" "$out"
) >"$tmp/paths.said" 2>&1 && echo "tests/wasm: no directories of the build in the files: ok" ||
    { echo "tests/wasm: no directories of the build in the files: FAILED"; cat "$tmp/paths.said"; tail -n 5 "$tmp/paths.log"; : >"$tmp/failed"; }

# --hashed-names: the files of a build are named by one digest, find each other, and NAME.json says what they are
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/hashed; mkdir -p "$d" &&
        build/tower-r7rs tests/wasm/cold.scm --library lib/ --wasm --backtraces separate --cold "$tmp/cold/profile" --hashed-names -o "$d/p.wasm" 2>"$tmp/hashed.log" || exit 1
    main=$(sed -n 's/^{"program": "\([^"]*\)".*/\1/p' "$d/p.json"); h=${main%.wasm}
    [ ! -e "$d/p.wasm" ] && [ -f "$d/$main" ] && [ -f "$d/$h.cold.wasm" ] && [ -f "$d/$h.debug" ] || { ls "$d"; exit 1; }
    node "$loader" "$tmp/cold/one.wasm" all >"$d/want" 2>&1; want=$?
    timeout 60 node "$loader" "$d/$main" all >"$d/got" 2>&1
    [ $? = $want ] && cmp -s "$d/want" "$d/got" || { diff "$d/want" "$d/got"; exit 1; }
    build/tower-r7rs tests/wasm/js-r7rs.scm --library lib/ --wasm --hashed-names -o "$d/js.wasm" 2>>"$tmp/hashed.log" || exit 1
    main=$(sed -n 's/^{"program": "\([^"]*\)".*/\1/p' "$d/js.json")
    [ -f "$d/${main%.wasm}.js" ] && { timeout 60 node "$loader" "$d/$main" 2>&1; echo "status $?"; } >"$d/got" && cmp -s "$d/got" tests/wasm/js-r7rs.out || { ls "$d"; head "$d/got"; exit 1; }
) >"$tmp/hashed.said" 2>&1 && echo "tests/wasm: --hashed-names: ok" || { echo "tests/wasm: --hashed-names: FAILED"; cat "$tmp/hashed.said"; tail -n 5 "$tmp/hashed.log"; : >"$tmp/failed"; }

# Side modules (docs/SIDE-MODULES.md): a program that loads more of itself. C has other modules, so the output is in a file.
(
    unset TOWER_LANGUAGE
    build/tower-r7rs tests/wasm/modules.scm --library lib/ --wasm --with-modules -o "$tmp/modules.wasm" 2>"$tmp/modules.log" || exit 1
    for m in side second; do
        build/tower-r7rs tests/wasm/modules/$m.scm --library lib/ --wasm --base "$tmp/modules.wasm" -o "$tmp/$m.wasm" 2>>"$tmp/modules.log" || exit 1
    done
    if build/tower-r7rs tests/wasm/modules/collides.scm --library lib/ --wasm --base "$tmp/modules.wasm" -o "$tmp/collides.wasm" 2>>"$tmp/modules.log"; then exit 1; fi
    # another program, which assigns a variable: its modules do not fit
    build/tower-r7rs tests/wasm/modules/other.scm --library lib/ --wasm --with-modules -o "$tmp/other.wasm" 2>>"$tmp/modules.log" &&
        build/tower-r7rs tests/wasm/modules/second.scm --library lib/ --wasm --base "$tmp/other.wasm" -o "$tmp/foreign.wasm" 2>>"$tmp/modules.log" || exit 1
    # modules that are fetched while threads run: a program of its own, so modules of its own
    mkdir -p "$tmp/fetch" &&
        build/tower-r7rs tests/wasm/fetch.scm --library lib/ --wasm --with-modules -o "$tmp/fetch.wasm" 2>>"$tmp/modules.log" || exit 1
    for m in side second; do
        build/tower-r7rs tests/wasm/modules/$m.scm --library lib/ --wasm --base "$tmp/fetch.wasm" -o "$tmp/fetch/$m.wasm" 2>>"$tmp/modules.log" || exit 1
    done
    cp "$tmp/foreign.wasm" "$tmp/fetch/foreign.wasm"
    # --keep: the program again, with what its modules say that they need of its libraries and nothing more
    command -v node >/dev/null || exit 0
    mkdir -p "$tmp/kept" && cp "$tmp/foreign.wasm" "$tmp/kept/" || exit 1
    node -e 'for (const f of process.argv.slice(1)) for (const s of WebAssembly.Module.customSections(new WebAssembly.Module(require("fs").readFileSync(f)), "needs")) process.stdout.write(Buffer.from(s))' \
        "$tmp/side.wasm" "$tmp/second.wasm" | sort -u >"$tmp/kept.list" &&
        build/tower-r7rs tests/wasm/modules.scm --library lib/ --wasm --with-modules --keep "$tmp/kept.list" -o "$tmp/kept.wasm" 2>>"$tmp/modules.log" || exit 1
    for m in side second; do
        build/tower-r7rs tests/wasm/modules/$m.scm --library lib/ --wasm --base "$tmp/kept.wasm" -o "$tmp/kept/$m.wasm" 2>>"$tmp/modules.log" || exit 1
    done
    # a list that lacks what a module needs stops the build of the module
    head -n 1 "$tmp/kept.list" >"$tmp/short.list" &&
        build/tower-r7rs tests/wasm/modules.scm --library lib/ --wasm --with-modules --keep "$tmp/short.list" -o "$tmp/short.wasm" 2>>"$tmp/modules.log" || exit 1
    if build/tower-r7rs tests/wasm/modules/side.scm --library lib/ --wasm --base "$tmp/short.wasm" -o "$tmp/lacks.wasm" 2>>"$tmp/modules.log"; then exit 1; fi
) || { echo "tests/wasm/modules.scm: does not compile"; tail -n 5 "$tmp/modules.log"; : >"$tmp/failed"; }
for engine; do
    case $engine in *jsc|*browser.py*) continue ;; esac                  # those cannot read the files of the modules yet
    if timeout 60 $engine "$loader" "$tmp/modules.wasm" "$tmp" 2>&1 | cmp -s - tests/wasm/modules.out; then echo "tests/wasm/modules.scm, $engine: ok"
    else echo "tests/wasm/modules.scm, $engine: FAILED"; : >"$tmp/failed"; fi
    if [ -f "$tmp/kept.wasm" ]; then
        if timeout 60 $engine "$loader" "$tmp/kept.wasm" "$tmp/kept" 2>&1 | cmp -s - tests/wasm/modules.out; then echo "tests/wasm/modules.scm with --keep, $engine: ok"
        else echo "tests/wasm/modules.scm with --keep, $engine: FAILED"; : >"$tmp/failed"; fi
    fi
    if timeout 60 $engine "$loader" "$tmp/fetch.wasm" "$tmp/fetch" 2>&1 | { cat; echo "status 0"; } | cmp -s - tests/wasm/fetch.out; then echo "tests/wasm/fetch.scm, $engine: ok"
    else echo "tests/wasm/fetch.scm, $engine: FAILED"; : >"$tmp/failed"; fi
    [ "$engine" = node ] || continue
    if timeout 60 node tests/wasm/page.js "$loader" "$tmp/fetch.wasm" "$tmp/fetch" 2>&1 | { cat; echo "status 0"; } | cmp -s - tests/wasm/fetch.out; then echo "tests/wasm/fetch.scm, as in a page: ok"
    else echo "tests/wasm/fetch.scm, as in a page: FAILED"; : >"$tmp/failed"; fi
done

# eval when it is first used (--eval-on-demand): the second file is made of the same program, and brought in by the run itself. In one file and
# split (--cold, from a run that evaluates), then a call of eval inside a call from JavaScript, and a second file of another build.
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    program() {         # $1: source, $2: directory, $3: the name of the second file as built, then switches
        source=$1; to=$2; second=$3; shift 3
        build/tower-r7rs "$source" --library lib/ --wasm --eval-on-demand eval-demand.eval.wasm "$@" -o "$to/eval-demand.wasm" 2>>"$tmp/eval.log" &&
            build/tower-r7rs "$source" --library lib/ --wasm --base "$to/eval-demand.wasm" -o "$to/$second" 2>>"$tmp/eval.log"
    }
    same() { rm -f "$1/eval-demand.eval.wasm"; (timeout 60 node "$loader" "$1/eval-demand.wasm" "$1" 2>&1) | cmp -s - tests/wasm/eval-demand.out; }
    d=$tmp/eval-demand; mkdir -p "$d/record" "$d/split" "$d/callback" "$d/other" || exit 1
    program tests/wasm/eval-demand.scm "$d" eval-demand.hold && same "$d" || exit 1
    program tests/wasm/eval-demand.scm "$d/record" eval-demand.hold --cold-record &&
        TOWER_PROFILE="$d/profile" timeout 60 node "$loader" "$d/record/eval-demand.wasm" "$d/record" >/dev/null 2>&1
    program tests/wasm/eval-demand.scm "$d/split" eval-demand.hold --cold "$d/profile" && same "$d/split" || exit 1
    c=$d/callback
    build/tower-r7rs tests/wasm/eval-demand-callback.scm --library lib/ --wasm --eval-on-demand c.eval.wasm -o "$c/c.wasm" 2>>"$tmp/eval.log" &&
        build/tower-r7rs tests/wasm/eval-demand-callback.scm --library lib/ --wasm --base "$c/c.wasm" -o "$c/c.eval.wasm" 2>>"$tmp/eval.log" || exit 1
    timeout 60 node "$loader" "$c/c.wasm" 2>&1 | cmp -s - tests/wasm/eval-demand-callback.out || exit 1
    sed 's/(\* n n)/(+ n n)/g' tests/wasm/eval-demand-callback.scm >"$d/other/c.scm"
    build/tower-r7rs "$d/other/c.scm" --library lib/ --wasm --eval-on-demand c.eval.wasm -o "$d/other/c.wasm" 2>>"$tmp/eval.log" &&
        build/tower-r7rs "$d/other/c.scm" --library lib/ --wasm --base "$d/other/c.wasm" -o "$c/c.eval.wasm" 2>>"$tmp/eval.log" || exit 1
    timeout 60 node "$loader" "$c/c.wasm" 2>&1 >"$c/refused" 2>&1
    grep -q "a module cannot be loaded" "$c/refused"
) && echo "tests/wasm/eval-demand.scm: ok" || { echo "tests/wasm/eval-demand.scm: FAILED"; tail -n 5 "$tmp/eval.log"; : >"$tmp/failed"; }

# The second file of --eval-on-demand in two: what a recording of evals did not call is in the rest.
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/eval-parts; mkdir -p "$d/record" "$d/split" || exit 1
    build() { build/tower-r7rs tests/wasm/eval-parts.scm --library lib/ --wasm "$@" 2>>"$tmp/parts.log"; }
    build --eval-on-demand eval-parts.eval.wasm -o "$d/record/eval-parts.wasm" &&
        build --base "$d/record/eval-parts.wasm" --eval-record -o "$d/record/eval-parts.eval.wasm" &&
        timeout 60 node "$loader" "$d/record/eval-parts.wasm" record >"$d/ran" && sed 1,2d "$d/ran" >"$d/evals" || exit 1
    build --eval-on-demand eval-parts.eval.wasm -o "$d/split/eval-parts.wasm" &&
        build --base "$d/split/eval-parts.wasm" --eval-profile "$d/evals" -o "$d/split/eval-parts.eval.wasm" &&
        build --base "$d/split/eval-parts.wasm" --eval-profile "$d/evals" --eval-rest -o "$d/split/eval-parts.eval.rest.wasm" || exit 1
    mv "$d/split/eval-parts.eval.rest.wasm" "$d/split/eval-parts.hold"
    timeout 60 node "$loader" "$d/split/eval-parts.wasm" "$d/split" 2>&1 | cmp -s - tests/wasm/eval-parts.out
) && echo "tests/wasm/eval-parts.scm: ok" || { echo "tests/wasm/eval-parts.scm: FAILED"; tail -n 5 "$tmp/parts.log"; : >"$tmp/failed"; }

# The cold file (--cold): recorded from a run that does little, then what was not run is called. The same output as in one file, when the second
# file can be had at once, and when it has to be waited for.
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    mkdir -p "$tmp/cold" &&
        build/tower-r7rs tests/wasm/cold.scm --library lib/ --wasm -o "$tmp/cold/one.wasm" 2>"$tmp/cold.log" &&
        build/tower-r7rs tests/wasm/cold.scm --library lib/ --wasm --cold-record -o "$tmp/cold/record.wasm" 2>>"$tmp/cold.log" &&
        TOWER_PROFILE="$tmp/cold/profile" node "$loader" "$tmp/cold/record.wasm" >/dev/null &&
        build/tower-r7rs tests/wasm/cold.scm --library lib/ --wasm --cold "$tmp/cold/profile" -o "$tmp/cold/split.wasm" 2>>"$tmp/cold.log" || exit 1
    printf 'no-such-procedure\n' >"$tmp/cold/stale"
    if build/tower-r7rs tests/wasm/cold.scm --library lib/ --wasm --cold "$tmp/cold/stale" -o "$tmp/cold/stale.wasm" 2>>"$tmp/cold.log"; then exit 1; fi
    # part of the list is stale: it says how much, and goes on
    cat "$tmp/cold/profile" "$tmp/cold/stale" >"$tmp/cold/partly"
    build/tower-r7rs tests/wasm/cold.scm --library lib/ --wasm --cold "$tmp/cold/partly" -o "$tmp/cold/partly.wasm" 2>"$tmp/cold/said" &&
        grep -q "1 of [0-9]* names not found" "$tmp/cold/said" || exit 1
    node "$loader" "$tmp/cold/one.wasm" all >"$tmp/cold/want" 2>&1; want=$?
    for how in "node $loader" "env TOWER_COLD_ASYNC=1 node $loader" "node tests/wasm/page.js $loader"; do
        timeout 60 $how "$tmp/cold/split.wasm" all >"$tmp/cold/got" 2>&1
        [ $? = $want ] && cmp -s "$tmp/cold/want" "$tmp/cold/got" || exit 1
    done
    # the second file is not there: the program ends and says why
    mv "$tmp/cold/split.cold.wasm" "$tmp/cold/hidden" || exit 1
    timeout 60 node "$loader" "$tmp/cold/split.wasm" all >"$tmp/cold/got" 2>&1
    [ $? = 70 ] && grep -q "cold part of the program cannot be loaded" "$tmp/cold/got" || exit 1
) && echo "tests/wasm/cold.scm, split: ok" || { echo "tests/wasm/cold.scm, split: FAILED"; tail -n 5 "$tmp/cold.log"; : >"$tmp/failed"; }
# The two files say what build they are: a second file of another build is refused, though it would link. With the digest in its name too.
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/cold-build; mkdir -p "$d" && sed 's/(+ x n)/(+ x n 1)/' tests/wasm/cold.scm >"$d/changed.scm" && ! cmp -s tests/wasm/cold.scm "$d/changed.scm" &&
        build/tower-r7rs "$d/changed.scm" --library lib/ --wasm --cold "$tmp/cold/profile" -o "$d/changed.wasm" 2>"$d/log" &&
        cp "$tmp/cold/split.wasm" "$d/split.wasm" && cp "$d/changed.cold.wasm" "$d/split.cold.wasm" || exit 1
    for how in "node $loader" "node tests/wasm/page.js $loader"; do
        timeout 60 $how "$d/split.wasm" all >"$d/got" 2>&1
        [ $? = 70 ] && grep -q "cold part is of another build" "$d/got" || exit 1
    done
    build/tower-r7rs tests/wasm/cold.scm --library lib/ --wasm --cold "$tmp/cold/profile" --cold-digest-name -o "$d/named.wasm" 2>>"$d/log" &&
        [ "$(ls "$d" | grep -c '^named\.cold\.[0-9a-f]*\.wasm$')" = 1 ] || exit 1
    node "$loader" "$tmp/cold/one.wasm" all >"$d/want" 2>&1; want=$?
    for how in "node $loader" "node tests/wasm/page.js $loader"; do
        timeout 60 $how "$d/named.wasm" all >"$d/got" 2>&1
        [ $? = $want ] && cmp -s "$d/want" "$d/got" || exit 1
    done
) && echo "tests/wasm/cold.scm, builds of the two files: ok" || { echo "tests/wasm/cold.scm, builds of the two files: FAILED"; : >"$tmp/failed"; }
# The static data of cold procedures is in the second file. Whatever the list says -- what a short run saw, nothing, or that with one of its
# procedures forced out -- the output is that of one file, when the second file can be had at once and when it has to be waited for.
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/cold-data; mkdir -p "$d" &&
        build/tower-r7rs tests/wasm/cold-data.scm --library lib/ --wasm -o "$d/one.wasm" 2>"$d/log" &&
        build/tower-r7rs tests/wasm/cold-data.scm --library lib/ --wasm --cold-record -o "$d/record.wasm" 2>>"$d/log" &&
        TOWER_PROFILE="$d/short" node "$loader" "$d/record.wasm" >/dev/null && : >"$d/empty" &&
        { cat "$d/short"; echo "-main:churn"; } >"$d/forced" &&
        node "$loader" "$d/one.wasm" all >"$d/want" || exit 1
    for list in short empty forced; do
        build/tower-r7rs tests/wasm/cold-data.scm --library lib/ --wasm --cold "$d/$list" -o "$d/$list.wasm" 2>>"$d/log" || exit 1
        for how in "node $loader" "env TOWER_COLD_ASYNC=1 node $loader"; do
            timeout 60 $how "$d/$list.wasm" all 2>&1 | cmp -s "$d/want" - || exit 1
        done
    done
) && echo "tests/wasm/cold-data.scm: ok" || { echo "tests/wasm/cold-data.scm: FAILED"; tail -n 5 "$tmp/cold-data/log"; : >"$tmp/failed"; }
# Strings and keywords as static data: changed, collected, looked up by name; with one file and with the cold procedures in a second one
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/static-literals; mkdir -p "$d" &&
        build/tower-r7rs --gambit tests/gerbil/static-literals.scm --library lib/ --wasm -o "$d/one.wasm" 2>"$d/log" &&
        build/tower-r7rs --gambit tests/gerbil/static-literals.scm --library lib/ --wasm --cold-record -o "$d/record.wasm" 2>>"$d/log" &&
        TOWER_PROFILE="$d/profile" node "$loader" "$d/record.wasm" >/dev/null &&
        build/tower-r7rs --gambit tests/gerbil/static-literals.scm --library lib/ --wasm --cold "$d/profile" -o "$d/split.wasm" 2>>"$d/log" || exit 1
    node "$loader" "$d/one.wasm" x | same tests/gerbil/static-literals.out || exit 1
    for how in "node $loader" "env TOWER_COLD_ASYNC=1 node $loader"; do
        timeout 60 $how "$d/split.wasm" x | same tests/gerbil/static-literals.out || exit 1
    done
) && echo "tests/gerbil/static-literals.scm: ok" || { echo "tests/gerbil/static-literals.scm: FAILED"; tail -n 5 "$tmp/static-literals/log"; : >"$tmp/failed"; }
# Files of their own for units (--files): the same output as in one file, when they can be had at once and when waited for; with --cold, too, where
# the second unit was not recorded; and without one of them an error
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/page-files; mkdir -p "$d" &&
        build/tower-r7rs tests/wasm/page-files.scm --library lib/ --wasm --files tests/wasm/page-files.files -o "$d/split.wasm" 2>"$d/log" &&
        [ -s "$d/split.x.wasm" ] && [ -s "$d/split.y.wasm" ] &&
        build/tower-r7rs tests/wasm/page-files.scm --library lib/ --wasm --cold-record -o "$d/record.wasm" 2>>"$d/log" &&
        TOWER_PROFILE="$d/profile" node "$loader" "$d/record.wasm" >/dev/null && grep -v 'main:two\|main:loop2' "$d/profile" >"$d/seen" &&
        build/tower-r7rs tests/wasm/page-files.scm --library lib/ --wasm --files tests/wasm/page-files.files --cold "$d/seen" -o "$d/both.wasm" 2>>"$d/log" &&
        [ -s "$d/both.y.cold.wasm" ] || exit 1
    for f in split both; do
        for how in "node $loader" "env TOWER_COLD_ASYNC=1 node $loader"; do
            timeout 60 $how "$d/$f.wasm" | same tests/wasm/page-files.out || exit 1
        done
    done
    rm "$d/split.y.wasm"
    timeout 60 node "$loader" "$d/split.wasm" >/dev/null 2>"$d/err"; [ $? = 70 ] && grep -q 'cannot be loaded' "$d/err" || exit 1
) && echo "tests/wasm/page-files.scm: ok" || { echo "tests/wasm/page-files.scm: FAILED"; tail -n 5 "$tmp/page-files/log"; : >"$tmp/failed"; }
# A fetch of the second file that fails once: an error, and the next call fetches again. A page fetches it at once: a failure that nobody waits for is no error. With TOWER_LAZY it fetches when needed.
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/cold-retry; mkdir -p "$d" &&
        build/tower-r7rs tests/wasm/cold-retry.scm --library lib/ --wasm --cold-record -o "$d/record.wasm" 2>"$d/log" &&
        TOWER_PROFILE="$d/profile" node "$loader" "$d/record.wasm" record >/dev/null &&
        build/tower-r7rs tests/wasm/cold-retry.scm --library lib/ --wasm --cold "$d/profile" -o "$d/split.wasm" 2>>"$d/log" || exit 1
    [ "$(TOWER_FAIL_FETCH=1 timeout 60 node tests/wasm/page.js "$loader" "$d/split.wasm" go 2>&1)" = "the cold part of the program cannot be loaded
8" ] || exit 1
    [ "$(TOWER_FAIL_FETCH=1 timeout 60 node tests/wasm/page.js "$loader" "$d/split.wasm" idle 2>&1)" = "42
8" ] || exit 1
    [ "$(TOWER_LAZY=1 TOWER_FAIL_FETCH=1 timeout 60 node tests/wasm/page.js "$loader" "$d/split.wasm" go 2>&1)" = "the cold part of the program cannot be loaded
8" ] || exit 1
    TOWER_TRACE=1 timeout 60 node tests/wasm/page.js "$loader" "$d/split.wasm" go >/dev/null 2>"$d/trace" && grep -q '^cold: wait .*cold-one' "$d/trace" &&
        [ "$(grep -c '^cold: fetch' "$d/trace")" = 1 ] || exit 1
    # the second file of a changed build, with the same procedures: an error that can be caught, each time
    sed 's/(+ a 2)/(+ a 3)/' tests/wasm/cold-retry.scm >"$d/changed.scm" && ! cmp -s tests/wasm/cold-retry.scm "$d/changed.scm" &&
        build/tower-r7rs "$d/changed.scm" --library lib/ --wasm --cold "$d/profile" -o "$d/changed.wasm" 2>>"$d/log" &&
        cp "$d/changed.cold.wasm" "$d/split.cold.wasm" || exit 1
    for how in "node $loader" "node tests/wasm/page.js $loader"; do
        [ "$(timeout 60 $how "$d/split.wasm" go 2>&1)" = "the cold part is of another build
the cold part is of another build" ] || exit 1
    done
) && echo "tests/wasm/cold-retry.scm: ok" || { echo "tests/wasm/cold-retry.scm: FAILED"; : >"$tmp/failed"; }
# A call from JavaScript cannot wait for the second file: loaded at once it gives what one file gives, else an error that names what is needed.
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/cold-callback; mkdir -p "$d" &&
        build/tower-compiler tests/wasm/cold-callback.scm --library lib/ --wasm --cold-record -o "$d/record.wasm" 2>"$d/log" &&
        TOWER_PROFILE="$d/profile" node "$loader" "$d/record.wasm" r >/dev/null &&
        build/tower-compiler tests/wasm/cold-callback.scm --library lib/ --wasm --cold "$d/profile" -o "$d/split.wasm" 2>>"$d/log" || exit 1
    [ "$(timeout 60 node "$loader" "$d/split.wasm" alluvial 2>&1)" = "80
300
80" ] || exit 1
    TOWER_COLD_ASYNC=1 timeout 60 node "$loader" "$d/split.wasm" alluvial >"$d/got" 2>&1 && grep -q 'needed by: .*cold-one' "$d/got" &&
        [ "$(tail -n 2 "$d/got")" = "300
80" ] || exit 1
) && echo "tests/wasm/cold-callback.scm, split: ok" || { echo "tests/wasm/cold-callback.scm, split: FAILED"; : >"$tmp/failed"; }

# The same for a sync function that is called when the program is not in a call
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/cold-sync; mkdir -p "$d" &&
        build/tower-compiler tests/wasm/cold-sync.scm --library lib/ --wasm --cold-record -o "$d/record.wasm" 2>"$d/log" &&
        TOWER_PROFILE="$d/profile" node "$loader" "$d/record.wasm" r >/dev/null &&
        build/tower-compiler tests/wasm/cold-sync.scm --library lib/ --wasm --cold "$d/profile" -o "$d/split.wasm" 2>>"$d/log" || exit 1
    { timeout 60 node "$loader" "$d/split.wasm" alluvial 2>&1; echo "status $?"; } | same tests/wasm/cold-sync.out || exit 1
    { TOWER_COLD_ASYNC=1 timeout 60 node "$loader" "$d/split.wasm" alluvial 2>&1; echo "status $?"; } | same tests/wasm/cold-sync.later.out
) && echo "tests/wasm/cold-sync.scm, split: ok" || { echo "tests/wasm/cold-sync.scm, split: FAILED"; : >"$tmp/failed"; }

# Sync functions that a timer calls while the second file may not be there: errors go to JavaScript. The record's "!" beats the list's "-".
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/cold-fire; mkdir -p "$d" &&
        build/tower-r7rs tests/wasm/cold-fire.scm --library lib/ --wasm --cold-record -o "$d/record.wasm" 2>"$d/log" &&
        TOWER_PROFILE="$d/profile" node "$loader" "$d/record.wasm" r >/dev/null && grep -q '^!main:cold-three$' "$d/profile" && echo -main:cold-three >>"$d/profile" &&
        build/tower-r7rs tests/wasm/cold-fire.scm --library lib/ --wasm --cold "$d/profile" -o "$d/split.wasm" 2>>"$d/log" || exit 1
    { timeout 60 node "$loader" "$d/split.wasm" alluvial 2>&1; echo "status $?"; } | same tests/wasm/cold-fire.out || exit 1
    { TOWER_COLD_ASYNC=1 timeout 60 node "$loader" "$d/split.wasm" alluvial 2>"$d/err"; echo "status $?"; } | same tests/wasm/cold-fire.later.out && grep -q 'needs main:cold-one' "$d/err"
) && echo "tests/wasm/cold-fire.scm, split: ok" || { echo "tests/wasm/cold-fire.scm, split: FAILED"; : >"$tmp/failed"; }
# (exit) inside a sync function, in a page: the program is not entered again
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    build/tower-compiler tests/wasm/js-exit-inside.scm --library lib/ --wasm -o "$tmp/js-exit-inside.wasm" &&
        { timeout 60 node tests/wasm/page.js "$loader" "$tmp/js-exit-inside.wasm" 2>&1; echo "status $?"; } | same tests/wasm/js-exit-inside.out
) && echo "tests/wasm/js-exit-inside.scm: ok" || { echo "tests/wasm/js-exit-inside.scm: FAILED"; : >"$tmp/failed"; }

# The compiler, compiled to WebAssembly, compiles itself: the same bytes?
build/tower-compiler src/main.scm --library lib/ --wasm -o "$tmp/tower.wasm" || : >"$tmp/failed"
for engine; do
    case $engine in *jsc) end=-- ;; *) end= ;; esac
    again=$tmp/again.wasm command=$engine
    case $engine in *browser.py*) again=again.wasm command=$(echo "$engine" | sed "s|browser.py|& -f src -f lib -o $again=$tmp/$again|") ;; esac
    if timeout 120 $command "$loader" $end "$tmp/tower.wasm" src/main.scm --library lib/ --wasm -o "$again" && cmp "$tmp/tower.wasm" "$tmp/again.wasm"
    then echo "the compiler by itself, $engine: ok"; else echo "the compiler by itself, $engine: FAILED"; : >"$tmp/failed"; fi
    rm -f "$tmp/again.wasm"
done

[ ! -e "$tmp/failed" ]
