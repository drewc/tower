#!/bin/sh
# Programs with Gerbil's runtime in several files (--cold, --files) at --level small: they start, and print what they print in one file. Needs a
# build, node, and GERBIL, a checkout of Gerbil, for the sources of its runtime; without it, nothing is done.
[ -f "$GERBIL/src/bootstrap/gerbil/runtime/mop~0.scm" ] || { echo "Gerbil programs in several files: not tested, set GERBIL"; exit 0; }
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd); gerbil=$(cd "$GERBIL" && pwd)
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM
cd "$tmp" || exit 1
runtime() {
    for m in gambit util table control system c3 mop mop-system-classes error interface hash thread readtable repl loader init; do
        echo "(include \"$gerbil/src/bootstrap/gerbil/runtime/$m~0.scm\")"
    done
    echo "(gerbil-runtime-init! '(\"gerbil/runtime\"))"
}
# Two lines of Gerbil
{ runtime; echo '(displayln "hello")'; } > two.scm
# An app of which a part is in a file of its own. 'a-name-and-a-text is a symbol of the first file and, as a string, a text of that part only.
{
    echo '(include "gambit-modules.scm")'; runtime
    cat <<'END'
(define (backwards s) (string->symbol (list->string (reverse (string->list s)))))
(displayln (symbol->string 'a-name-and-a-text))
(defined-later-check)
(%gambit-module "part" "part" () ()
  (define (f) (list (string-length "a-name-and-a-text") (eq? 'only-the-part-quotes-it (backwards "ti-setouq-trap-eht-ylno"))
                    (eq? 'a-name-and-a-text (backwards "txet-a-dna-eman-a")) 'only-the-part-quotes-it))
  (displayln (f)))
(set! %gambit-load-file (lambda (name) (%gambit-wasm-load-file (string->utf8 name))))
(%gambit-files! "part" '("part"))
(define before (backwards "ti-setouq-trap-eht-ylno"))
(%gambit-run-module! "part")
(displayln (eq? before (backwards "ti-setouq-trap-eht-ylno")) " " (symbol->string before))
END
} | sed 's/^(defined-later-check)$//' > app.scm
printf 'file part\nunit part part\n' > app.files
build() { "$root/build/tower-r7rs" --gambit "$@" --library "$root/lib/" --wasm --level small 2> log || { grep -v ': warning' log | head; return 1; }; }
check() {       # name, what is said, then switches of the split build
    name=$1 want=$2; shift 2
    grep -v '%gambit-load-file\|%gambit-files!' $name.scm > one.scm      # in one file, there is nothing to load
    build one.scm -o one.wasm && timeout 120 node "$root/runtime/wasm/tower.js" one.wasm > want 2>&1 &&
        build $name.scm "$@" -o split.wasm && timeout 120 node "$root/runtime/wasm/tower.js" split.wasm > got 2>&1 && cmp -s want got && grep -q "$want" got &&
        TOWER_COLD_ASYNC=1 timeout 120 node "$root/runtime/wasm/tower.js" split.wasm > got 2>&1 && cmp -s want got &&
        echo "Gerbil, $name in several files: ok" || { echo "Gerbil, $name in several files: FAILED"; diff want got | head -c 1500; head -c 1500 want; exit 1; }
    rm -f ./*.wasm got want
}
check two hello --cold "$here/cold-runtime.txt"
check app '#t only-the-part-quotes-it' --cold "$here/cold-runtime.txt" --files app.files
