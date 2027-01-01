#!/bin/sh
# The back end for WebAssembly: do programs print the same as those made by way of C?
#
#     tests/wasm/run.sh [engine ...]        by default: node. Others: "deno run -A", gjs, "/path/to/jsc", "tests/wasm/browser.py chromium", the same with firefox
#
# With QUICK=yes, for `make check', without the benchmarks and some of R7RS.
# Needs a build (make), and says nothing about what is missing there: docs/BACKENDS.md.
export TOWER_LANGUAGE=core
cd "$(dirname "$0")/../.." || exit 1
if [ $# = 0 ]; then command -v node >/dev/null || { echo "WebAssembly: not tested, there is no node"; exit 0; }; set -- node; fi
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
        else echo "$program, $engine: FAILED"; diff "$out.want" "$out.got" | head -n 10 | cut -c 1-300 | sed "s|^|FAILED $program: |"; : >"$tmp/failed"; fi
    done
}

# Is what comes in what the file says? Each line of a difference says FAILED too: a log that shows only such lines shows them.
same() {
    [ -f "$1" ] || { echo "$1: no expected output"; return 1; }
    cat >"$tmp/said"
    cmp -s "$tmp/said" "$1" || { diff "$1" "$tmp/said" | head -n 10 | cut -c 1-300 | sed "s|^|FAILED $1: |"; return 1; }
}

build/tower-compiler --library lib/ --run tests/wasm/operations.scm || : >"$tmp/failed"

jobs=0
while read -r program size; do
    case $QUICK$program in yesbench/*|yestests/r7rs/[45]*|yestests/r7rs/6.[27]*|yestests/r7rs/tower-tables*) continue ;; esac      # most of the time goes to gcc, for the C to compare with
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
tests/compiler/calls.scm
tests/compiler/exits.scm
tests/compiler/direct.scm 20000
tests/compiler/doubles.scm 20000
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
tests/wasm/rounds.scm
tests/wasm/deep.scm 1000000
tests/wasm/threads.scm
tests/threads/priorities.scm
tests/wasm/files.scm $tmp
tests/wasm/backtraces.scm
tests/wasm/numbers.scm
tests/wasm/host.scm
tests/wasm/eval.scm
tests/wasm/no-eval.scm
tests/wasm/apply-limit.scm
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
for test in js js-r7rs js-objects js-promise js-callbacks js-output js-yield js-breathe js-callback-guard js-handler js-texts js-sync js-library js-places; do
    compiler=tower-compiler; case $test in js-r7rs|js-library|js-callback-guard|js-places) compiler=tower-r7rs ;; esac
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
# Procedures of 27, 40 and 130 arguments, which go partly through memory: as C has them, in one file and with a cold one, and no function takes
# more than 26 parameters
for engine; do
    [ "$engine" = node ] || continue
    many=$tmp/many
    ( unset TOWER_LANGUAGE
      build/tower-r7rs tests/wasm/many-parameters.scm --library lib/ --wasm -o "$many.wasm" && OPT=-O0 bin/tower tests/wasm/many-parameters.scm -o "$many" &&
      build/tower-r7rs tests/wasm/many-parameters.scm --library lib/ --wasm --cold-record -o "$many-record.wasm" &&
      : >"$many.names" && build/tower-r7rs tests/wasm/many-parameters.scm --library lib/ --wasm --cold "$many.names" -o "$many-cold.wasm" ) >"$many.log" 2>&1
    if [ -x "$many" ] && "$many" >"$many.want" && timeout 60 node "$loader" "$many.wasm" | cmp -s - "$many.want" &&
        timeout 60 node "$loader" "$many-cold.wasm" | cmp -s - "$many.want" && node tests/wasm/parameters.js "$many.wasm" "$many-cold.wasm" "$many-cold.cold.wasm" >/dev/null
    then echo "tests/wasm/many-parameters.scm, node: ok"; else echo "tests/wasm/many-parameters.scm, node: FAILED"; tail -n 5 "$many.log"; : >"$tmp/failed"; fi
done
# A program that waits for what cannot come is no good end, also while JavaScript holds one of its procedures
for engine; do
    [ "$engine" = node ] || continue
    build/tower-compiler tests/wasm/js-stuck.scm --library lib/ --wasm -o "$tmp/stuck.wasm" || { echo "tests/wasm/js-stuck.scm: does not compile"; : >"$tmp/failed"; continue; }
    got=$(timeout 60 node "$loader" "$tmp/stuck.wasm" 2>&1; echo "status $?")
    case $got in "waiting"*"which has nothing left to do"*"status 70") echo "tests/wasm/js-stuck.scm, node: ok" ;; *) echo "tests/wasm/js-stuck.scm, node: FAILED"; echo "$got"; : >"$tmp/failed" ;; esac
done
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
# Direct functions (docs/DIRECT.md) that stop now and then: every nth test fails that can stop one. Programs of the fuzzer, too, compared with the seed
for n in 1 3 7; do
    for program in direct doubles deep; do
        [ -e "$tmp/$program.want" ] || continue
        case $program in direct) source=tests/compiler/direct.scm size=20000 ;; doubles) source=tests/compiler/doubles.scm size=20000 ;; *) source=tests/wasm/deep.scm size=1000000 ;; esac
        TOWER_STOPS=$n build/tower-compiler $source --library lib/ --wasm -o "$tmp/$program-$n.wasm" || : >"$tmp/failed"
        for engine; do
            case $engine in *jsc) end=-- ;; *) end= ;; esac
            { timeout 60 $engine "$loader" $end "$tmp/$program-$n.wasm" $size 2>&1; echo "status $?"; } | sed '/^Exception: Error: the program ends with status /d' >"$tmp/$program-$n.got"
            if cmp -s "$tmp/$program.want" "$tmp/$program-$n.got"; then echo "$source, every $n. test stops, $engine: ok"
            else echo "$source, every $n. test stops, $engine: FAILED"; diff "$tmp/$program.want" "$tmp/$program-$n.got" | head -n 10 | cut -c 1-300; : >"$tmp/failed"; fi
        done
    done
done
if command -v python3 node >/dev/null; then
    for kind in --direct --records; do
        python3 tests/compiler/fuzz/fuzz.py --build "$tmp/fuzz" $kind --first 0 --count 90 --batch 30 --jobs "${JOBS:-4}" --modes wasm,wasm-stops-1,wasm-stops-3,wasm-stops-7 || : >"$tmp/failed"
    done
fi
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

# --level small: the same output, also with little memory; eval is left out if the program does not evaluate; later options override it
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/level; mkdir -p "$d" || exit 1
    build() { build/tower-r7rs "$@" --library lib/ --wasm 2>"$d/said"; }
    build tests/wasm/level-small.scm -o "$d/default.wasm" && build tests/wasm/level-small.scm --level small -o "$d/small.wasm" || { cat "$d/said"; exit 1; }
    ! grep -q 'level small' "$d/said" || { cat "$d/said"; exit 1; }
    for f in default small; do
        { timeout 120 node --wasm-max-mem-pages=2048 "$loader" "$d/$f.wasm" 2>&1; echo "status $?"; } >"$d/$f.out"
    done
    cmp -s "$d/default.out" "$d/small.out" && grep -q '^end' "$d/small.out" && grep -q '^no more memory' "$d/small.out" ||
        { diff "$d/default.out" "$d/small.out"; cat "$d/small.out"; exit 1; }
    [ $(wc -c <"$d/small.wasm") -lt $(wc -c <"$d/default.wasm") ] && [ -f "$d/small.debug" ] || { ls -l "$d"; exit 1; }
    build tests/wasm/debug-file.scm --level small -o "$d/eval.wasm" && grep -q 'level small: eval stays' "$d/said" || { cat "$d/said"; exit 1; }
    { timeout 60 node "$loader" "$d/eval.wasm" 2>&1; echo "status $?"; } | sed 's/#-\{0,1\}[0-9]\{1,\}/#N/g' | same tests/wasm/debug-file.full.out || exit 1
    build tests/wasm/level-small.scm --level small --backtraces full -o "$d/full.wasm" && [ ! -e "$d/full.debug" ] || { echo "--backtraces full does not override"; exit 1; }
    # a program for Gambit: every file that it includes counts, not only its own, and what none names is an error that says why
    mkdir -p "$d/g/lib" || exit 1
    echo '(define (mod-run x) (eval x))' >"$d/g/lib/std__calc.scm"
    printf '(include "lib/std__calc.scm")\n(display (mod-run (quote (+ 40 2))))(newline)\n' >"$d/g/uses.scm"
    printf '(display ((##global-var-ref (string->symbol (string-append "ev" "al"))) 1))(newline)\n' >"$d/g/hidden.scm"
    printf '(display "no eval")(newline)\n' >"$d/g/none.scm"
    for p in uses hidden none; do
        build/tower-r7rs --gambit "$d/g/$p.scm" --library lib/ --wasm --level small -o "$d/g/$p.wasm" 2>"$d/g/$p.said" || { grep -v ': warning' "$d/g/$p.said" | head; exit 1; }
    done
    grep -q 'eval stays in the program, which names it in std/calc (`eval' "$d/g/uses.said" && [ "$(timeout 60 node "$loader" "$d/g/uses.wasm" 2>&1)" = 42 ] || { grep -v ': warning' "$d/g/uses.said"; exit 1; }
    ! grep -q 'level small' "$d/g/none.said" && [ $(wc -c <"$d/g/none.wasm") -lt $(wc -c <"$d/g/uses.wasm") ] && [ "$(timeout 60 node "$loader" "$d/g/none.wasm" 2>&1)" = "no eval" ] || exit 1
    timeout 60 node "$loader" "$d/g/hidden.wasm" >"$d/g/hidden.out" 2>&1; [ $? != 0 ] && grep -q 'compiled with --no-eval, it cannot evaluate' "$d/g/hidden.out" || { cat "$d/g/hidden.out"; exit 1; }
    ! build/tower-r7rs tests/wasm/level-small.scm --level small --library lib/ -o "$d/native.c" 2>"$d/said" && grep -q 'is for --wasm' "$d/said" || { cat "$d/said"; exit 1; }
) >"$tmp/level.said" 2>&1 && echo "tests/wasm: --level small: ok" || { echo "tests/wasm: --level small: FAILED"; cat "$tmp/level.said"; : >"$tmp/failed"; }

# js bodies in a program that loads modules and in its modules, each with its .js beside it; in node, and as in a page
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/modules-js; mkdir -p "$d" || exit 1
    build/tower-r7rs tests/wasm/modules-js.scm --library lib/ --wasm --with-modules -o "$d/base.wasm" 2>"$d/log" &&
        build/tower-r7rs tests/wasm/modules/js.scm --library lib/ --wasm --base "$d/base.wasm" -o "$d/js.wasm" 2>>"$d/log" &&
        build/tower-r7rs tests/wasm/modules/js-error.scm --library lib/ --wasm --base "$d/base.wasm" -o "$d/js-error.wasm" 2>>"$d/log" || exit 1
    timeout 60 node "$loader" "$d/base.wasm" "$d" | diff tests/wasm/modules-js.out - || exit 1
    timeout 60 node --no-warnings tests/wasm/page.js "$loader" "$d/base.wasm" "$d" | diff tests/wasm/modules-js.out - || exit 1
    # a module that cannot be had at first is asked for again
    TOWER_FAIL_WHAT='/js[^/]*\.wasm$' TOWER_FAIL_FETCH=1 TOWER_FAIL_STATUS=503 TOWER_FETCHES=1 timeout 60 node --no-warnings tests/wasm/page.js "$loader" "$d/base.wasm" "$d" >"$d/got" 2>"$d/asked" &&
        diff tests/wasm/modules-js.out "$d/got" && [ "$(grep -c '^fetched ' "$d/asked")" -ge 2 ] || { cat "$d/asked"; exit 1; }
    # in a real page, where import() loads the script file: tried again after a 503, never run twice (BROWSER; without one, not tested)
    if command -v "${BROWSER:-chromium}" >/dev/null; then python3 -I tests/wasm/bodies-retry.py "${BROWSER:-chromium}" "$d" "$PWD/tests/wasm/modules-js.out" || exit 1
    else : >"$d/no-browser"; fi
) >"$tmp/modules-js.said" 2>&1 && echo "tests/wasm/modules-js.scm: ok" || { echo "tests/wasm/modules-js.scm: FAILED"; head -20 "$tmp/modules-js.said"; tail -n 5 "$tmp/modules-js/log"; : >"$tmp/failed"; }
if [ -e "$tmp/modules-js/no-browser" ]; then echo "skipped: no browser (tests/wasm/bodies-retry.py)"
elif command -v "${BROWSER:-chromium}" >/dev/null; then echo "tests/wasm/bodies-retry.py in ${BROWSER:-chromium}: run"; fi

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

# An error that nobody handles goes to the handler that a program for Gambit has set
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/uncaught; mkdir -p "$d" &&
        build/tower-r7rs --gambit tests/gerbil/uncaught.scm --library lib/ --wasm -o "$d/uncaught.wasm" 2>"$d/log" || exit 1
    { node "$loader" "$d/uncaught.wasm"; echo "status $?"; } 2>&1 | same tests/gerbil/uncaught.out
) && echo "tests/gerbil/uncaught.scm: ok" || { echo "tests/gerbil/uncaught.scm: FAILED"; tail -n 5 "$tmp/uncaught/log"; : >"$tmp/failed"; }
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
# The first procedure that needs the cold file: its arguments are there after the wait, also those of rest and optional parameters, which are
# not in registers. Each procedure alone is in the cold file once, for the first call decides.
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/cold-args; mkdir -p "$d" && : >"$d/log"
    build/tower-r7rs tests/wasm/cold-args.scm --library lib/ --wasm --cold-record -o "$d/record.wasm" 2>>"$d/log" &&
        TOWER_PROFILE="$d/profile" node "$loader" "$d/record.wasm" >"$d/want" || exit 1
    n=0
    while read -r p; do
        case $p in -* | %main | %main/*) continue ;; esac
        n=$((n + 1)); echo "-$p" >"$d/one"
        build/tower-r7rs tests/wasm/cold-args.scm --library lib/ --wasm --cold "$d/one" -o "$d/one.wasm" 2>>"$d/log" &&
            TOWER_COLD_ASYNC=1 timeout 60 node "$loader" "$d/one.wasm" >"$d/got" 2>&1 </dev/null && cmp -s "$d/want" "$d/got" ||
            { echo "$p, in the cold file:"; diff "$d/want" "$d/got"; exit 1; }
    done <"$d/profile"
    [ $n -ge 40 ] || { echo "only $n procedures tried"; exit 1; }
) && echo "tests/wasm/cold-args.scm: ok" || { echo "tests/wasm/cold-args.scm: FAILED"; : >"$tmp/failed"; }
# The file fails while what the printer is made of is still being set up: the loader says which file, and why
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/cold-start; mkdir -p "$d" && echo '(import (scheme base) (scheme write)) (display 1)' >"$d/a.scm" &&
        build/tower-r7rs "$d/a.scm" --library lib/ --wasm --cold-record -o "$d/record.wasm" 2>"$d/log" &&
        TOWER_PROFILE="$d/profile" node "$loader" "$d/record.wasm" >/dev/null &&
        { cat "$d/profile"; grep '^%main/add!' "$d/profile" | sed 's/^/-/'; } >"$d/list" &&
        build/tower-r7rs "$d/a.scm" --library lib/ --wasm --cold "$d/list" -o "$d/a.wasm" 2>>"$d/log" || exit 1
    TOWER_FAIL_FETCH=1 TOWER_RETRIES=0 timeout 60 node tests/wasm/page.js "$loader" "$d/a.wasm" >"$d/got" 2>&1
    [ $? = 70 ] && grep -q "cold part of the program could not be loaded: the connection is lost" "$d/got" || { cat "$d/got"; exit 1; }
    # asked for again, twice: whoever waits shares the attempts
    cat >"$d/b.scm" <<'END'
(import (scheme base) (scheme write) (scheme process-context) (srfi 18))
(define (cold x) (+ x 1))
(define (run n) (make-thread (lambda () (cold n))))
(if (pair? (cdr (command-line))) (let ((a (run 1)) (b (run 2))) (thread-start! a) (thread-start! b) (write (list (thread-join! a) (thread-join! b)))))
END
    build/tower-r7rs "$d/b.scm" --library lib/ --wasm --cold-record -o "$d/record.wasm" 2>>"$d/log" && TOWER_PROFILE="$d/profile" node "$loader" "$d/record.wasm" >/dev/null &&
        build/tower-r7rs "$d/b.scm" --library lib/ --wasm --cold "$d/profile" -o "$d/b.wasm" 2>>"$d/log" || exit 1
    try() {     # status, what is printed, how often the file is asked for, then the failures
        status=$1 want=$2 fetches=$3; shift 3
        env "$@" TOWER_FETCHES=1 TOWER_LAZY=1 timeout 60 node tests/wasm/page.js "$loader" "$d/b.wasm" go >"$d/got" 2>&1
        [ $? = $status ] && grep -qF "$want" "$d/got" && [ "$(grep -c '^fetched ' "$d/got")" = "$fetches" ] || { echo "$*:"; cat "$d/got"; exit 1; }
        [ $status != 0 ] || ! grep -q "cannot be loaded" "$d/got" || { echo "$*:"; cat "$d/got"; exit 1; }
    }
    try 0 '(2 3)' 2 TOWER_FAIL_FETCH=1
    try 0 '(2 3)' 3 TOWER_FAIL_FETCH=2 TOWER_FAIL_STATUS=503
    try 70 "the cold part of the program cannot be loaded" 4 TOWER_FAIL_FETCH=3
    try 70 "the cold part of the program cannot be loaded: 503 Not Now" 6 TOWER_FAIL_FETCH=9 TOWER_FAIL_STATUS=503
    try 70 "the cold part of the program cannot be loaded" 2 TOWER_FAIL_FETCH=1 TOWER_FAIL_STATUS=404
    try 70 "the cold part of the program cannot be loaded" 2 TOWER_FAIL_FETCH=1 TOWER_FAIL_STATUS=garbage
    # the program's own file, when the page gives its address
    main='/b\.wasm$'
    try 0 '(2 3)' 2 TOWER_ADDRESS=1 TOWER_FAIL_WHAT="$main" TOWER_FAIL_FETCH=1 TOWER_FAIL_STATUS=503
    try 70 "404 Not Now" 1 TOWER_ADDRESS=1 TOWER_FAIL_WHAT="$main" TOWER_FAIL_FETCH=1 TOWER_FAIL_STATUS=404
) && echo "tests/wasm: a failed fetch while the program starts is told: ok" || { echo "tests/wasm: a failed fetch while the program starts is told: FAILED"; : >"$tmp/failed"; }
# A list of --cold on another build of the program: its names are without numbers, so other numbers of gxc lose nothing; where the program has
# another number of procedures of one name than the list, it says so, and what may have run stays in the first file.
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/cold-names; mkdir -p "$d" &&
        build() { build/tower-r7rs "$1" --library lib/ --wasm $2 $3 -o "$4" 2>"$d/said"; } &&
        build tests/wasm/cold-names.scm --cold-record "" "$d/record.wasm" &&
        TOWER_PROFILE="$d/profile" node "$loader" "$d/record.wasm" all >/dev/null || exit 1
    grep -q '10[12]%_' "$d/profile" && exit 1
    mkdir -p "$d/renumbered" "$d/grown" &&
        sed 's/101%_/505%_/g; s/102%_/606%_/g' tests/wasm/cold-names.scm >"$d/renumbered/cold-names.scm" &&
    sed 's/^;; added$/(define more (list (lambda (x) (- x 1))))(show ((car more) 1))/' "$d/renumbered/cold-names.scm" >"$d/grown/cold-names.scm"
    build "$d/renumbered/cold-names.scm" --cold "$d/profile" "$d/renumbered.wasm" || exit 1
    grep -q "names not found\|another number" "$d/said" && exit 1
    [ "$(node "$loader" "$d/renumbered.wasm" all | tr '\n' ' ')" = "8111 (4 8 12)12 " ] || exit 1
    build "$d/grown/cold-names.scm" --cold "$d/profile" "$d/grown.wasm" && grep -q "another number" "$d/said" &&
        [ "$(node "$loader" "$d/grown.wasm" all | tr '\n' ' ')" = "0 8111 (4 8 12)12 " ]
) && echo "tests/wasm/cold-names.scm: ok" || { echo "tests/wasm/cold-names.scm: FAILED"; : >"$tmp/failed"; }
# Names of global variables that --no-eval leaves out, in one file and with --cold: the program sees what it sees with them
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/names; mkdir -p "$d" &&
        build/tower-r7rs tests/wasm/names.scm --library lib/ --wasm -o "$d/all.wasm" 2>"$d/log" &&
        build/tower-r7rs tests/wasm/names.scm --library lib/ --wasm --no-eval -o "$d/one.wasm" 2>>"$d/log" &&
        build/tower-r7rs tests/wasm/names.scm --library lib/ --wasm --no-eval --backtraces separate --cold-record -o "$d/record.wasm" 2>>"$d/log" &&
        TOWER_PROFILE="$d/profile" node "$loader" "$d/record.wasm" >/dev/null &&
        build/tower-r7rs tests/wasm/names.scm --library lib/ --wasm --no-eval --backtraces separate --cold "$d/profile" -o "$d/split.wasm" 2>>"$d/log" || exit 1
    node "$loader" "$d/all.wasm" again >"$d/want" 2>&1 || exit 1
    for built in one split; do
        timeout 60 node "$loader" "$d/$built.wasm" again >"$d/got" 2>&1 && cmp -s "$d/want" "$d/got" || { diff "$d/want" "$d/got"; exit 1; }
    done
    TOWER_COLD_ASYNC=1 timeout 60 node "$loader" "$d/split.wasm" again >"$d/got" 2>&1 && cmp -s "$d/want" "$d/got" || { diff "$d/want" "$d/got"; exit 1; }
    ! cat "$d/one.wasm" "$d/split.wasm" "$d/split.cold.wasm" | grep -aq the-unnamed-global || { echo "the name is there"; exit 1; }
    grep -aq the-unnamed-global "$d/all.wasm"
) >"$tmp/names.said" 2>&1 && echo "tests/wasm/names.scm: ok" || { echo "tests/wasm/names.scm: FAILED"; cat "$tmp/names.said"; tail -n 5 "$tmp/names/log"; : >"$tmp/failed"; }
# eval in a file of the build (--lazy-eval): the same answers as with all in one file; a file that is missing, two threads at once, and a call
# from JavaScript where the file cannot be had at once
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/lazy-eval; mkdir -p "$d" || exit 1
    : >"$d/files"
    lazy() { build/tower-r7rs "$1" --library lib/ --wasm --lazy-eval --files "$d/files" -o "$d/$2.wasm" 2>>"$d/log"; }
    # without --files or --cold, an empty list is implied
    plain() { source=$1; to=$2; shift 2; build/tower-r7rs "$source" --library lib/ --wasm --lazy-eval "$@" -o "$d/$to.wasm" 2>>"$d/log"; }
    # a program of many parts: in one file and split (--cold, from a run that evaluates), also one that loads modules
    for how in "" --with-modules; do
        p=$d/program$how; mkdir -p "$p/record" "$p/split" || exit 1
        plain tests/wasm/lazy-eval-program.scm "program$how/program" $how && mv "$p/program.eval.wasm" "$p/lazy-eval-program.hold" || exit 1
        timeout 60 node "$loader" "$p/program.wasm" "$p" 2>&1 | diff tests/wasm/lazy-eval-program.out - || exit 1
        # a recording has all in one file; the program still looks for the one to bring in
        plain tests/wasm/lazy-eval-program.scm "program$how/record/program" $how --cold-record && : >"$p/record/lazy-eval-program.hold" || exit 1
        TOWER_PROFILE="$p/profile" timeout 60 node "$loader" "$p/record/program.wasm" "$p/record" >/dev/null 2>&1
        plain tests/wasm/lazy-eval-program.scm "program$how/split/program" $how --cold "$p/profile" &&
            mv "$p/split/program.eval.wasm" "$p/split/lazy-eval-program.hold" || exit 1
        timeout 60 node "$loader" "$p/split/program.wasm" "$p/split" 2>&1 | diff tests/wasm/lazy-eval-program.out - || exit 1
    done
    # a module that calls eval, in a program that evaluates
    m=$d/module; mkdir -p "$m" || exit 1
    plain tests/wasm/lazy-eval-base.scm module/base --with-modules &&
        build/tower-r7rs tests/wasm/modules/evaluates.scm --library lib/ --wasm --base "$m/base.wasm" -o "$m/evaluates.wasm" 2>>"$d/log" || exit 1
    timeout 60 node "$loader" "$m/base.wasm" "$m" 2>&1 | diff tests/wasm/lazy-eval-base.out - || exit 1
    for t in lazy-eval-names lazy-eval-all-names; do
        build/tower-r7rs tests/wasm/$t.scm --library lib/ --wasm -o "$d/one.wasm" 2>>"$d/log" && lazy tests/wasm/$t.scm $t || exit 1
        timeout 60 node "$loader" "$d/one.wasm" >"$d/want" 2>/dev/null || exit 1
        timeout 60 node "$loader" "$d/$t.wasm" 2>/dev/null | diff "$d/want" - || exit 1
    done
    lazy tests/wasm/lazy-eval.scm lazy-eval && mv "$d/lazy-eval.eval.wasm" "$d/lazy-eval.hold" || exit 1
    timeout 60 node "$loader" "$d/lazy-eval.wasm" "$d" | diff tests/wasm/lazy-eval.out - || exit 1
    lazy tests/wasm/lazy-eval-callback.scm callback || exit 1
    timeout 60 node "$loader" "$d/callback.wasm" | diff tests/wasm/lazy-eval-callback.out - || exit 1
    TOWER_COLD_ASYNC=1 timeout 60 node "$loader" "$d/callback.wasm" 2>/dev/null | diff tests/wasm/lazy-eval-callback.later.out - || exit 1
    # the file of another build is refused
    mkdir -p "$d/other" && sed 's/(\* n n)/(+ n n)/g' tests/wasm/lazy-eval-callback.scm >"$d/other/c.scm" || exit 1
    lazy "$d/other/c.scm" other/c && cp "$d/other/c.eval.wasm" "$d/callback.eval.wasm" || exit 1
    timeout 60 node "$loader" "$d/callback.wasm" 2>&1 | grep -q "of another build" || exit 1
) >"$tmp/lazy-eval.said" 2>&1 && echo "tests/wasm/lazy-eval.scm: ok" || { echo "tests/wasm/lazy-eval.scm: FAILED"; head -30 "$tmp/lazy-eval.said"; tail -n 5 "$tmp/lazy-eval/log"; : >"$tmp/failed"; }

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
# A list of --cold keeps its names by the file they come from: the lambdas of the top level have one key in every file, and with one more in one
# file only that file's are in doubt, and what ran stays in the first file.
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/cold-files; mkdir -p "$d" || exit 1
    for f in a b; do printf '(define %s (vector (lambda () "%s1") (lambda () "%s2") (lambda () "%s3") (lambda () "%s4")))\n' $f $f $f $f $f >"$d/part-$f.scm"; done
    printf '%s\n' '(include "part-a.scm")' '(include "part-b.scm")' '(define (show v k) (write ((vector-ref v k))) (newline))' \
        '(show a 1) (show b 2)' '(if (string=? (cadr (command-line)) "all") (begin (show a 0) (show a 3) (show b 0) (show b 3)))' >"$d/p.scm"
    build() { build/tower-r7rs "$d/p.scm" --library lib/ --wasm --no-eval "$@"; }
    build --cold-record -o "$d/record.wasm" 2>"$d/log" && TOWER_PROFILE="$d/profile" node "$loader" "$d/record.wasm" few >/dev/null &&
        build --cold "$d/profile" -o "$d/split.wasm" 2>>"$d/log" && ! grep -q 'another number' "$d/log" || { cat "$d/log"; exit 1; }
    # one more lambda, before those of part-b
    { echo '(define b0 (list (lambda () "b0")))'; cat "$d/part-b.scm"; } >"$d/more" && cp "$d/more" "$d/part-b.scm"
    build -o "$d/one.wasm" 2>>"$d/log" && build --cold "$d/profile" -o "$d/split.wasm" 2>"$d/said" &&
        grep 'another number' "$d/said" | grep -q 'part-b.scm' && ! grep -q 'part-a.scm' "$d/said" || { cat "$d/said"; exit 1; }
    node "$loader" "$d/one.wasm" all >"$d/want" && node "$loader" "$d/split.wasm" all >"$d/got" && cmp -s "$d/want" "$d/got" || { cat "$d/got"; exit 1; }
    mv "$d/split.cold.wasm" "$d/hidden" && node "$loader" "$d/one.wasm" few >"$d/want" && node "$loader" "$d/split.wasm" few >"$d/got" 2>&1 &&
        cmp -s "$d/want" "$d/got" || { cat "$d/got"; exit 1; }
    # and what did not run is still in the second file
    ! node "$loader" "$d/split.wasm" all >"$d/got" 2>&1 || exit 1
) >"$tmp/cold-files.said" 2>&1 && echo "tests/wasm: cold lists by file: ok" || { echo "tests/wasm: cold lists by file: FAILED"; cat "$tmp/cold-files.said"; : >"$tmp/failed"; }
# Big constant tables, which are in the second file unless a start reads them
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/cold-tables; mkdir -p "$d" &&
        build/tower-r7rs tests/wasm/cold-tables.scm --library lib/ --wasm --no-eval -o "$d/one.wasm" 2>"$d/log" &&
        build/tower-r7rs tests/wasm/cold-tables.scm --library lib/ --wasm --no-eval --cold-record -o "$d/record.wasm" 2>>"$d/log" &&
        TOWER_PROFILE="$d/profile" node "$loader" "$d/record.wasm" 123456789 >/dev/null &&
        build/tower-r7rs tests/wasm/cold-tables.scm --library lib/ --wasm --no-eval --cold "$d/profile" -o "$d/split.wasm" 2>>"$d/log" || exit 1
    for use in 1 2 3 4 5 6 7; do
        for arg in $(printf '%0*d' $use 0) $(printf '%0*d' $((use + 10)) 0); do
            timeout 60 node "$loader" "$d/one.wasm" "$arg" >"$d/want" 2>&1 &&
                timeout 60 node "$loader" "$d/split.wasm" "$arg" >"$d/got" 2>&1 && cmp -s "$d/want" "$d/got" || { echo "$arg"; cat "$d/got"; exit 1; }
        done
        # as part of the program it may also wait for the file
        TOWER_COLD_ASYNC=1 timeout 60 node "$loader" "$d/split.wasm" "$arg" >"$d/got" 2>&1 && cmp -s "$d/want" "$d/got" || { echo "waiting: $arg"; cat "$d/got"; exit 1; }
    done
) >"$tmp/cold-tables.said" 2>&1 && echo "tests/wasm/cold-tables.scm, split: ok" || { echo "tests/wasm/cold-tables.scm, split: FAILED"; cat "$tmp/cold-tables.said"; tail -n 5 "$tmp/cold-tables/log"; : >"$tmp/failed"; }
# Files that a build before left beside the first one go, those of an older one are named, and no other file is touched
(
    d=$tmp/leftovers; mkdir -p "$d" || exit 1
    for p in a:one b:two; do echo "(define (f n) (if (= n 0) \"${p#*:}\" (f (- n 1)))) (display (f 3))" >"$d/${p%:*}.scm"; done
    split() { build/tower-r7rs "$d/$1.scm" --library lib/ --wasm --cold "$d/list" -o "$d/$2.wasm" >>"$d/log" 2>&1; }
    echo '-main:f' >"$d/list"
    split a app && [ -f "$d/app.cold.wasm" ] && cp "$d/app.cold.wasm" "$d/app.older.wasm" &&
        split b app.other && : >"$d/app.notes.wasm" && : >"$d/app.txt" || exit 1
    build/tower-r7rs "$d/b.scm" --library lib/ --wasm -o "$d/app.wasm" >"$d/said" 2>&1 || exit 1
    [ ! -e "$d/app.cold.wasm" ] && grep -q "removed.*app.cold.wasm" "$d/said" && grep -q "other builds.*app.older.wasm" "$d/said" &&
        [ -f "$d/app.older.wasm" ] && [ -f "$d/app.other.wasm" ] && [ -f "$d/app.other.cold.wasm" ] && [ -f "$d/app.notes.wasm" ] && [ -f "$d/app.txt" ] &&
        ! grep -q "app.other" "$d/said" || exit 1
    # One that cannot be read does not fail the build
    : >"$d/app.locked.wasm" && chmod 000 "$d/app.locked.wasm" &&
        build/tower-r7rs "$d/b.scm" --library lib/ --wasm -o "$d/app.wasm" >"$d/said" 2>&1 || exit 1
    # Two builds at once in one folder, of names of which one begins with the other: each keeps its files
    for i in 1 2 3; do
        split a app & one=$!; split b app.other & two=$!
        wait $one && wait $two && [ -f "$d/app.cold.wasm" ] && [ -f "$d/app.other.cold.wasm" ] || { echo "two builds at once"; exit 1; }
    done
) && echo "tests/wasm: leftovers of a build: ok" || { echo "tests/wasm: leftovers of a build: FAILED"; cat "$tmp/leftovers/said" "$tmp/leftovers/log"; : >"$tmp/failed"; }
# Static strings and symbols, which a loop writes when a file is loaded: in one file and in two, the same as made by way of C
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/packed; mkdir -p "$d" &&
        build/tower-r7rs tests/wasm/packed.scm --library lib/ --wasm -o "$d/one.wasm" 2>"$d/log" &&
        bin/tower tests/wasm/packed.scm -o "$d/c" 2>>"$d/log" && "$d/c" all >"$d/want" &&
        build/tower-r7rs tests/wasm/packed.scm --library lib/ --wasm --cold-record -o "$d/record.wasm" 2>>"$d/log" &&
        TOWER_PROFILE="$d/profile" node "$loader" "$d/record.wasm" >/dev/null &&
        build/tower-r7rs tests/wasm/packed.scm --library lib/ --wasm --cold "$d/profile" -o "$d/split.wasm" 2>>"$d/log" || exit 1
    for how in "node $loader $d/one.wasm" "node $loader $d/split.wasm" "env TOWER_COLD_ASYNC=1 node $loader $d/split.wasm" "node tests/wasm/page.js $loader $d/split.wasm"; do
        timeout 60 $how all 2>&1 | cmp -s "$d/want" - || exit 1
    done
) && echo "tests/wasm/packed.scm: ok" || { echo "tests/wasm/packed.scm: FAILED"; tail -n 5 "$tmp/packed/log"; : >"$tmp/failed"; }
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
# More than 127 files: what a stub says of its file and slot is then past 2^31
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/many-files; mkdir -p "$d" && : >"$d/files" &&
        { echo "(import (scheme base) (scheme write) (only (tower core) %gambit-unit))"
          for i in $(seq 1 140); do
              echo "(%gambit-unit \"u$i\" (define (f$i x) (if (< x 0) (f$i (- x)) (+ x $i))))"; printf 'file f%s\nunit u%s f%s\n' $i $i $i >>"$d/files"
          done
          echo "(define sum 0)"
          for i in $(seq 1 140); do echo "(set! sum ((%gambit-unit \"u$i\" (lambda (x) (f$i x))) sum))"; done
          echo "(write sum) (newline)"; } >"$d/many.scm" &&
        build/tower-r7rs "$d/many.scm" --library lib/ --wasm --files "$d/files" -o "$d/many.wasm" 2>"$d/log" && [ -s "$d/many.f140.wasm" ] &&
        build/tower-r7rs "$d/many.scm" --library lib/ --wasm --cold-record -o "$d/record.wasm" 2>>"$d/log" &&
        TOWER_PROFILE="$d/profile" node "$loader" "$d/record.wasm" >/dev/null && grep -v 'main:f1[34]' "$d/profile" >"$d/seen" &&
        build/tower-r7rs "$d/many.scm" --library lib/ --wasm --files "$d/files" --cold "$d/seen" -o "$d/both.wasm" 2>>"$d/log" &&
        for f in many both; do [ "$(timeout 60 node "$loader" "$d/$f.wasm")" = 9870 ] || exit 1; done
) && echo "tests/wasm/many-files: ok" || { echo "tests/wasm/many-files: FAILED"; cat "$tmp/many-files/log"; : >"$tmp/failed"; }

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
    # an error: the same backtrace, from the descriptions, in the split program as in one file
    build/tower-r7rs tests/wasm/page-files.scm --library lib/ --wasm -o "$d/one.wasm" 2>>"$d/log" || exit 1
    node "$loader" "$d/one.wasm" x >"$d/want" 2>&1; [ $? = 70 ] && grep -q fails-here "$d/want" || exit 1
    node "$loader" "$d/split.wasm" x >"$d/got" 2>&1; [ $? = 70 ] && cmp -s "$d/want" "$d/got" || { diff "$d/want" "$d/got" | head; exit 1; }
    # no call keeps the five bytes that it had while it was assembled
    node tests/wasm/short-calls.js "$d/split.wasm" "$d/split.x.wasm" "$d/both.wasm" "$d/both.cold.wasm" || exit 1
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
    [ "$(TOWER_FAIL_FETCH=1 TOWER_RETRIES=0 timeout 60 node tests/wasm/page.js "$loader" "$d/split.wasm" go 2>&1)" = "the cold part of the program cannot be loaded
8" ] || exit 1
    [ "$(TOWER_FAIL_FETCH=1 TOWER_RETRIES=0 timeout 60 node tests/wasm/page.js "$loader" "$d/split.wasm" idle 2>&1)" = "42
8" ] || exit 1
    [ "$(TOWER_LAZY=1 TOWER_FAIL_FETCH=1 TOWER_RETRIES=0 timeout 60 node tests/wasm/page.js "$loader" "$d/split.wasm" go 2>&1)" = "the cold part of the program cannot be loaded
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
# the same in a page that does not have the file yet: it is loaded then, while the request that is under way is held back (BROWSER)
if command -v node >/dev/null && command -v "${BROWSER:-chromium}" >/dev/null; then (
    unset TOWER_LANGUAGE
    d=$tmp/cold-page; mkdir -p "$d" &&
        build/tower-r7rs tests/wasm/cold-page.scm --library lib/ --wasm --cold-record -o "$d/record.wasm" 2>"$d/log" &&
        TOWER_PROFILE="$d/profile" node "$loader" "$d/record.wasm" r >/dev/null &&
        build/tower-r7rs tests/wasm/cold-page.scm --library lib/ --wasm --files tests/wasm/cold-page.files --cold "$d/profile" -o "$d/split.wasm" 2>>"$d/log" || exit 1
    for c in held busy 404 cache; do python3 -I tests/wasm/cold-page.py "${BROWSER:-chromium}" "$d" tests/wasm/cold-page.out $c || exit 1; done
) && echo "tests/wasm/cold-page.scm in ${BROWSER:-chromium}: ok" || { echo "tests/wasm/cold-page.scm in ${BROWSER:-chromium}: FAILED"; : >"$tmp/failed"; }
else echo "skipped: no browser (tests/wasm/cold-page.py)"; fi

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
# The text of an error in a sync function before the printer is there: short at once, in full when the file has come. "bad" is put among
# the hot: the run that records raises nothing.
command -v node >/dev/null && (
    unset TOWER_LANGUAGE
    d=$tmp/cold-text; mkdir -p "$d" &&
        build/tower-compiler tests/wasm/cold-text.scm --library lib/ --wasm --cold-record -o "$d/record.wasm" 2>"$d/log" &&
        TOWER_PROFILE="$d/profile" node "$loader" "$d/record.wasm" r >/dev/null && echo bad >>"$d/profile" &&
        build/tower-compiler tests/wasm/cold-text.scm --library lib/ --wasm --cold "$d/profile" -o "$d/split.wasm" 2>>"$d/log" || exit 1
    { timeout 60 node "$loader" "$d/split.wasm" alluvial 2>&1; echo "status $?"; } | same tests/wasm/cold-text.out || exit 1
    TOWER_COLD_ASYNC=1 timeout 60 node "$loader" "$d/split.wasm" alluvial >"$d/got" 2>&1 || exit 1
    grep -q '^an error in a call from JavaScript, in full: no good: 8 "a text" name -12 #(1.5) 2.5$' "$d/got" || exit 1     # once, and when the
    [ "$(grep -c '^an error in a call' "$d/got")" = 1 ] || exit 1                                                       # file has come
    # the second call may find the file there, on a slow machine: then its text is the full one
    grep -q '#<flonum>"$' "$d/got" || exit 1
    { grep -v '^an error in a call' "$d/got" | sed 's/#(1.5) 2.5"$/#<vector> #<flonum>"/' | uniq; echo "status 0"; } | same tests/wasm/cold-text.later.out || exit 1
    rm "$d/split.cold.wasm"
    { TOWER_COLD_ASYNC=1 timeout 60 node "$loader" "$d/split.wasm" alluvial 2>&1; echo "status $?"; } | same tests/wasm/cold-text.gone.out
) && echo "tests/wasm/cold-text.scm, split: ok" || { echo "tests/wasm/cold-text.scm, split: FAILED"; : >"$tmp/failed"; }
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
    status=0 start=$(date +%s); timeout 120 $command "$loader" $end "$tmp/tower.wasm" src/main.scm --library lib/ --wasm -o "$again" || status=$?
    if [ $status = 0 ] && cmp "$tmp/tower.wasm" "$tmp/again.wasm"
    then echo "the compiler by itself, $engine: ok"; else echo "the compiler by itself, $engine: FAILED, status $status after $(($(date +%s) - start)) s"; : >"$tmp/failed"; fi
    rm -f "$tmp/again.wasm"
done

# The hunt for bugs in programs in several files (hunt.py): the same few cases each time. Longer hunts are run by hand
if command -v node >/dev/null && command -v python3 >/dev/null; then
    if GERBIL= python3 tests/wasm/hunt.py --seed 1 --cases 20 --seconds 600 --jobs 2 >"$tmp/hunt.said" 2>&1; then echo "tests/wasm/hunt.py: ok"
    else echo "tests/wasm/hunt.py: FAILED"; head -c 3000 "$tmp/hunt.said"; : >"$tmp/failed"; fi
fi

# Checkpoints (runtime/wasm/snapshot.mjs), and the list of what tower.js keeps
if command -v node >/dev/null; then node tests/wasm/snapshot.mjs || : >"$tmp/failed"; fi

[ ! -e "$tmp/failed" ]
