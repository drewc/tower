#!/bin/sh
# Programs in Gerbil, translated to Scheme by its own compiler gxc, and then compiled by Tower, not by Gambit, with Gerbil's runtime (35,000
# lines of generated Scheme) with its option --gambit, and gambit.sld, which has what they want from Gambit. They must print what they print with Gambit: `expected'.
#
#     GERBIL=directory run.sh                    the sources of Gerbil 0.19, built there by its build.sh; it does nothing without them
#     GERBIL=directory run.sh --times [n]        and compare the times with the programs made by its Gambit; n: how much work, 3
#
# GAMBIT: the directory with bin/gsc, if it is not $GERBIL/build. GXC: the compiler, if it is not $GERBIL/build/bin/gxc.
# TOWER: another bin/tower. Compiling takes two minutes and 1.7 GB.
bootstrap=$GERBIL/src/bootstrap/gerbil
[ -f "$bootstrap/runtime/mop~0.scm" ] || { echo "Gerbil: not tested, set GERBIL to the directory of its sources, version 0.19"; exit 0; }
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd)
gambit=${GAMBIT:-$GERBIL/build} gxc=${GXC:-$GERBIL/build/bin/gxc}
mkdir -p "$root/build"; tmp=$(mktemp -d "$root/build/gerbil.XXXXXX"); trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM
times= n=3; [ "$1" != --times ] || { times=1; n=${2:-3}; }
fail() { echo "Gerbil: FAILED: $1"; [ ! -f "$2" ] || head -20 "$2"; exit 1; }
programs="records tables match macros strings"
cp "$here"/programs/*.ss "$here"/gambit*.s* "$tmp"; cd "$tmp" || exit 1
mkdir home; GERBIL_HOME=${GERBIL_HOME:-$gambit} GERBIL_PATH=$tmp/home "$gxc" -S -s -d "$tmp" runtime.ss records.ss tables.ss match.ss macros.ss strings.ss > log 2>&1 || fail "gxc" log
cat > all.scm <<'END'
(define all#main (lambda (name . arguments)
  (apply (case (string->symbol name)
           ((records) records#main) ((tables) tables#main) ((match) match#main) ((macros) macros#main) ((strings) strings#main) (else runtime#main))
         arguments)))
END
set --
for m in gambit util table control system c3 mop mop-system-classes error interface hash thread readtable repl loader init; do set -- "$@" "$bootstrap/runtime/$m~0.scm"; done
for p in runtime $programs; do set -- "$@" "$tmp/$p~0.scm"; done
{
    for f; do echo "(include \"$f\")"; done           # then what gxc -exe does for a main procedure
    echo "(include \"all.scm\")"
    echo "(##run-main (lambda () (gerbil-runtime-init! '(\"gerbil/runtime\")) (apply all#main (cdr (command-line)))))"
} > gerbil.scm
"${TOWER:-$root/bin/tower}" --gambit gerbil.scm -o tower > log 2>&1 || fail "tower" log
{ ./tower runtime; for p in $programs; do timeout 60 ./tower $p 1; done; } > output 2>&1
cmp -s output "$here/expected" || { diff output "$here/expected" > log; fail "other results" log; }
echo "Gerbil: ok, $(wc -l < output) lines of results"
[ -z "$times" ] || . "$here/times.sh"
