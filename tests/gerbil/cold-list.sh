#!/bin/sh
# Writes tests/gerbil/cold-runtime.txt and cold-runtime-web.txt anew: the procedures of Gerbil's runtime and of our (gambit) that a program of two lines does not call,
# for --cold. After a new Gerbil, or changes of gambit.sld, the names no longer fit, and the build warns.
#
#     GERBIL=directory cold-list.sh [OUT]   the sources of Gerbil; `make gerbil-cold-list'
#
# OUT: the directory that gets the two lists, in place of this one: a build that ships another Gerbil makes its own.
[ -f "$GERBIL/src/bootstrap/gerbil/runtime/mop~0.scm" ] || { echo "cold-list.sh: set GERBIL to the directory of its sources"; exit 1; }
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd)
mkdir -p "${1:-$here}"; out=$(cd "${1:-$here}" && pwd)
tmp=$(mktemp -d "$root/build/cold-list.XXXXXX"); trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM
cd "$tmp" || exit 1
{
    for m in gambit util table control system c3 mop mop-system-classes error interface hash thread readtable repl loader init; do
        echo "(include \"$GERBIL/src/bootstrap/gerbil/runtime/$m~0.scm\")"
    done
    echo "(##run-main (lambda () (gerbil-runtime-init! '(\"gerbil/runtime\")) (displayln \"hello\")))"
} > two.scm
options="--gambit two.scm --library $root/lib/ --wasm --no-eval --short-backtraces --small --backtraces separate"
# cold-keep.txt: procedures of (gambit) that this program does not mention. Without --keep the record would not have them, and they could not be
# named cold, so that a program with `eval' would have them in its first file.
"$root/build/tower-r7rs" $options --no-function-names --cold-record --keep "$here/cold-keep.txt" -o record.wasm 2> log || { grep -v ': warning' log | head; exit 1; }
TOWER_PROFILE=$tmp/profile node "$root/runtime/wasm/tower.js" record.wasm > out || { cat out; exit 1; }
# Every procedure as a list names it: the record file's section "profile", of which the run wrote those that ran.
node -e 'const fs = require("node:fs"), m = new WebAssembly.Module(fs.readFileSync("record.wasm"));
         process.stdout.write(Buffer.from(WebAssembly.Module.customSections(m, "profile")[0]))' | grep -v '^%main$' | sort -u > names
[ -s names ] || { echo "cold-list.sh: no names in record.wasm"; exit 1; }
sed 's/^!//' profile | sort -u > ran
comm -23 names ran | sed 's/^/-/' > "$out/cold-runtime.txt"
# For a web app, whose start runs more of the runtime (web-start.txt, recorded from the tutorial's): a page must not wait for the cold file.
# A name of web-start.txt that is here is that procedure. One that is not, as its numbers are of another Gerbil, makes all of its key hot.
key() { sed 's/^!//; s| [0-9]*/[0-9]*.*$||'; }
# web-start.txt is recorded anew from the tutorial's app in a browser, where that can be done: web-start.sh needs a built Gerbil ($GERBIL_BUILT,
# else $GERBIL), gerbil-doc ($GERBIL_DOC) and a browser. Else the one that is here is used.
web=$here/web-start.txt
if GERBIL=${GERBIL_BUILT:-$GERBIL} sh "$here/web-start.sh" record "$tmp/web-start.txt" > web.log; then
    web=$tmp/web-start.txt; [ -n "$1" ] || cp "$web" "$here/web-start.txt"
else
    [ $? = 3 ] || { cat web.log; exit 1; }
    echo "cold-list.sh: web-start.txt is not recorded anew (GERBIL_BUILT, GERBIL_DOC, a browser)"
fi
sed 's/^!//' "$web" | sort -u > started
comm -23 started names | key | sort -u > starts
{ cat ran; comm -12 started names; awk 'NR == FNR { said[$0] = 1; next } { k = $0; sub(" [0-9]+/[0-9]+.*$", "", k); if (k in said) print }' starts names; } | sed 's/^!//' | sort -u > hot
lost=$(key < names | sort -u | comm -13 - starts | wc -l)
[ "$lost" -eq 0 ] || echo "warning: $web: $lost names not found in this Gerbil's runtime (its own app's procedures are among them)"
comm -23 names hot | sed 's/^/-/' > "$out/cold-runtime-web.txt"
# for a build that ships link(): what that list keeps in the first file by name, to be added to an app's own list of what ran
[ -z "$1" ] || { grep -v '^%main' hot || true; } > "$out/hot-runtime-web.txt"
# What ran, as keys, for lists of what ran which were recorded before a procedure was there: see wasm-read-profile. Not the top level's
# lambdas, which are those of each program.
starts_file=${1:+$out/cold-starts.txt}; starts_file=${starts_file:-$root/lib/cold-starts.txt}
grep -v '^%main' hot | key | sort -u > "$starts_file"
echo "$out/cold-runtime.txt: $(wc -l < "$out/cold-runtime.txt") of $(wc -l < names) procedures are cold"
