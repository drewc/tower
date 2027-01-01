#!/bin/sh
# Every procedure that the start of Gerbil's runtime calls, alone in the cold file, which comes with a wait (TOWER_COLD_ASYNC): the program starts.
# The first call that needs the file decides, so one build with many procedures there does not show this. Some 370 builds of a second or two:
# JOBS at a time (4). Needs a build, node, and GERBIL, a checkout of Gerbil.
[ -f "$GERBIL/src/bootstrap/gerbil/runtime/mop~0.scm" ] || { echo "Gerbil, each procedure in the cold file: not tested, set GERBIL"; exit 0; }
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd); gerbil=$(cd "$GERBIL" && pwd)
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM
cd "$tmp" || exit 1
{
    for m in gambit util table control system c3 mop mop-system-classes error interface hash thread readtable repl loader init; do
        echo "(include \"$gerbil/src/bootstrap/gerbil/runtime/$m~0.scm\")"
    done
    echo "(gerbil-runtime-init! '(\"gerbil/runtime\"))(displayln \"hello\")"
} > start.scm
cat > one.sh <<'E2'
root=$1 n=$2
"$root/build/tower-r7rs" --gambit start.scm --library "$root/lib/" --wasm --level small --cold "name$n" -o "p$n.wasm" 2> "log$n" &&
    [ "$(TOWER_COLD_ASYNC=1 timeout 120 node "$root/runtime/wasm/tower.js" "p$n.wasm" 2>&1 | tee "got$n")" = hello ] ||
    { echo "$(cat "name$n"): $(head -n 1 "got$n" 2>/dev/null)" >> failed; }
rm -f "p$n".*
E2
"$root/build/tower-r7rs" --gambit start.scm --library "$root/lib/" --wasm --level small --cold-record -o record.wasm 2> log &&
    TOWER_PROFILE=$tmp/profile node "$root/runtime/wasm/tower.js" record.wasm > /dev/null || { echo "Gerbil, each procedure in the cold file: FAILED"; head log; exit 1; }
n=0
while read -r p; do case $p in -*) ;; *) n=$((n + 1)); echo "-$p" > "name$n" ;; esac; done < profile
[ $n -gt 100 ] || { echo "Gerbil, each procedure in the cold file: FAILED, only $n in the recording"; exit 1; }
seq 1 $n | xargs -P "${JOBS:-4}" -n 1 sh one.sh "$root"
if [ -f failed ]; then echo "Gerbil, each procedure in the cold file: FAILED"; sort failed | head -n 40; exit 1; fi
echo "Gerbil, each procedure in the cold file: ok, $n of them"
