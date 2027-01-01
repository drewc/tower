#!/bin/sh
# Are the procedures of gambit-inline.scm, and the texts in prog.js, the same as the JavaScript that they stand for? Needs a build (make) and node.
cd "$(dirname "$0")" || exit 1
root=$(cd ../.. && pwd); tmp=$(mktemp -d) || exit 1
# The tests of pages run in $BROWSER (browser.js): chromium, unless it says firefox, webkit or safari
BROWSER=${BROWSER:-chromium}
pages=false
if [ "$BROWSER" = webkit ] || [ "$BROWSER" = safari ] || command -v "$BROWSER" > /dev/null; then pages=true; fi
$pages || echo "skipped: no browser (clicks, and files of an import ahead, in a page)"
trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM
cp known-texts.scm texts-two.scm texts-csp.scm texts-eval.scm js-forms.scm js-memory.scm js-race.scm js-wish.scm js-heap.scm js-turns.scm js-input.scm js-await.scm js-bytes.scm js-vectors.scm js-modules.scm js-page-files.scm js-page-files.files js-page-files.cold.out js-page-ahead.scm js-page-ahead.out js-import-names.scm index.scm cycles.scm class-variables.scm "$tmp"
(cd "$tmp" && "$root/build/tower-r7rs" --gambit known-texts.scm --library "$root/lib/" --wasm -o known-texts.wasm) || exit 1
out=$(node "$root/runtime/wasm/tower.js" "$tmp/known-texts.wasm"); status=$?
echo "$out" | tail -n 20
case $out in *"asked 0 different)") [ $status = 0 ] || exit 1 ;; *) exit 1 ;; esac
# The same program twice in one engine, with promises and threads
(cd "$tmp" && "$root/build/tower-r7rs" --gambit texts-two.scm --library "$root/lib/" --wasm -o texts-two.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
if timeout 60 node texts-two.js "$root/runtime/wasm/tower.js" "$tmp/texts-two.wasm" | cmp -s - texts-two.out; then echo "texts in two programs at once: ok"
else echo "texts in two programs at once: FAILED"; timeout 60 node texts-two.js "$root/runtime/wasm/tower.js" "$tmp/texts-two.wasm"; exit 1; fi
# Where code may not be made from strings
(cd "$tmp" && "$root/build/tower-r7rs" --gambit texts-csp.scm --library "$root/lib/" --wasm -o texts-csp.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
csp() { timeout 60 node --disallow-code-generation-from-strings "$root/runtime/wasm/tower.js" "$tmp/texts-csp.wasm" 2>&1; }
if csp | cmp -s - texts-csp.out; then echo "texts where code from strings is forbidden: ok"
else echo "texts where code from strings is forbidden: FAILED"; csp; exit 1; fi
# In what eval gets
(cd "$tmp" && "$root/build/tower-r7rs" --gambit texts-eval.scm --library "$root/lib/" --wasm -o texts-eval.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
evaluated() { timeout 60 node "$root/runtime/wasm/tower.js" "$tmp/texts-eval.wasm" 2>&1; }
if evaluated | cmp -s - texts-eval.out; then echo "texts under eval: ok"
else echo "texts under eval: FAILED"; evaluated; exit 1; fi
# What std/js stands on
(cd "$tmp" && "$root/build/tower-r7rs" --gambit js-forms.scm --library "$root/lib/" --wasm -o js-forms.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
forms() { timeout 60 node "$root/runtime/wasm/tower.js" "$tmp/js-forms.wasm" 2>&1; }
if forms | cmp -s - js-forms.out; then echo "functions, procedures and values of js forms: ok"
else echo "functions, procedures and values of js forms: FAILED"; forms; exit 1; fi
# Scheme data as texts see it
(cd "$tmp" && "$root/build/tower-r7rs" --gambit js-heap.scm --library "$root/lib/" --wasm -o js-heap.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
heap() { timeout 60 node "$root/runtime/wasm/tower.js" "$tmp/js-heap.wasm" 2>&1; }
if heap | cmp -s - js-heap.out; then echo "pairs, strings and symbols as texts see them: ok"
else echo "pairs, strings and symbols as texts see them: FAILED"; heap; exit 1; fi
# A function of a literal string waits for its promise
(cd "$tmp" && "$root/build/tower-r7rs" --gambit js-await.scm --library "$root/lib/" --wasm -o js-await.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
awaited() { timeout 60 node "$root/runtime/wasm/tower.js" "$tmp/js-await.wasm" 2>&1; }
if awaited | cmp -s - js-await.out; then echo "promises of js forms are waited for: ok"
else echo "promises of js forms are waited for: FAILED"; awaited; exit 1; fi
# A bytevector that JavaScript gets is an array of its own
(cd "$tmp" && "$root/build/tower-r7rs" --gambit js-bytes.scm --library "$root/lib/" --wasm -o js-bytes.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
given() { timeout 100 node "$root/runtime/wasm/tower.js" "$tmp/js-bytes.wasm" 2>&1; }
if given | cmp -s - js-bytes.out; then echo "bytevectors that JavaScript keeps and writes: ok"
else echo "bytevectors that JavaScript keeps and writes: FAILED"; given | cut -c 1-200; exit 1; fi
# What JavaScript writes to a vector of numbers comes back, also from inside lists and vectors; and with a function of js-sync, too
sed 's/^;; known-texts.sh runs this again.*/(define sync (|%js:apply-foreign| "" (|%js:sync-bridge| "") (lambda () 1)))/' "$tmp/js-vectors.scm" > "$tmp/js-vectors-sync.scm"
for f in js-vectors js-vectors-sync; do
    (cd "$tmp" && "$root/build/tower-r7rs" --gambit $f.scm --library "$root/lib/" --wasm -o $f.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
    written() { timeout 100 node "$root/runtime/wasm/tower.js" "$tmp/$f.wasm" 2>&1; }
    if written | cmp -s - js-vectors.out; then echo "what JavaScript writes to vectors ($f): ok"
    else echo "what JavaScript writes to vectors ($f): FAILED"; written | diff js-vectors.out - | head -20; exit 1; fi
done
# When callbacks run, and that timers and, in a page, input still get their turns
(cd "$tmp" && "$root/build/tower-r7rs" --gambit js-turns.scm --library "$root/lib/" --wasm -o js-turns.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
turns() { timeout 60 node "$root/runtime/wasm/tower.js" "$tmp/js-turns.wasm" 2>&1; }
if turns | cmp -s - js-turns.out; then echo "callbacks in order, timers between them: ok"
else echo "callbacks in order, timers between them: FAILED"; turns; exit 1; fi
if "$pages"; then
    (cd "$tmp" && "$root/build/tower-r7rs" --gambit js-input.scm --library "$root/lib/" --wasm -o js-input.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
    input=$(timeout 90 node "$root/tests/gerbil/js-input.js" "$root/runtime/wasm/tower.js" "$tmp/js-input" "$BROWSER")
    case $input in "one click: first second
input served") echo "clicks in $BROWSER, in order and between callbacks: ok" ;; *) echo "clicks in $BROWSER: FAILED"; echo "$input"; exit 1 ;; esac
fi
# The modules of an app, run when they are imported
(cd "$tmp" && "$root/build/tower-r7rs" --gambit js-modules.scm --library "$root/lib/" --wasm -o js-modules.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
modules() { timeout 60 node "$root/runtime/wasm/tower.js" "$tmp/js-modules.wasm" 2>&1; }
if modules | cmp -s - js-modules.out; then echo "modules of an app: ok"
else echo "modules of an app: FAILED"; modules; exit 1; fi
# An app in several files (modules.py --files)
(cd "$tmp" && "$root/build/tower-r7rs" --gambit js-page-files.scm --library "$root/lib/" --wasm --files js-page-files.files -o js-page-files.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
paged() { (cd "$tmp" && timeout 60 node "$root/runtime/wasm/tower.js" js-page-files.wasm 2>&1); }
if paged | cmp -s - js-page-files.out; then echo "an app in several files: ok"
else echo "an app in several files: FAILED"; paged; exit 1; fi
# Everything cold: the files of which nothing is hot are not written, only their cold ones, and an import finds that
: >"$tmp/nothing"
(cd "$tmp" && "$root/build/tower-r7rs" --gambit js-page-files.scm --library "$root/lib/" --wasm --files js-page-files.files --cold nothing -o js-page-files.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
if paged | cmp -s - js-page-files.cold.out; then echo "an app in several files, all cold: ok"
else echo "an app in several files, all cold: FAILED"; paged; exit 1; fi
# import() of a literal name: a bare one is in prog.js as written and finds a package from there, unless the option `imports' gives it
for p in tower-test-bare:bare @tower-test/scoped:scoped; do
    mkdir -p "$tmp/node_modules/${p%:*}" && echo '{"type": "module", "main": "index.js"}' >"$tmp/node_modules/${p%:*}/package.json"
    echo "export const word = \"${p#*:}\";" >"$tmp/node_modules/${p%:*}/index.js"
done
(cd "$tmp" && "$root/build/tower-r7rs" --gambit js-import-names.scm --library "$root/lib/" --wasm -o js-import-names.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
named() { timeout 60 node "$root/runtime/wasm/tower.js" "$tmp/js-import-names.wasm" 2>&1; }
if named | cmp -s - js-import-names.out; then echo "import() of bare and relative names: ok"
else echo "import() of bare and relative names: FAILED"; named; exit 1; fi
if grep -qF "() => import('tower-test-bare'))" "$tmp/js-import-names.js" && grep -qF '() => import("@tower-test/scoped"))' "$tmp/js-import-names.js" \
    && ! grep -qF "() => import('./tower.js')" "$tmp/js-import-names.js"; then echo "a bare name stays an import() in prog.js: ok"
else echo "a bare name stays an import() in prog.js: FAILED"; grep -F 'import(' "$tmp/js-import-names.js"; exit 1; fi
given=$(timeout 60 node js-import-names.js "$root/runtime/wasm/tower.js" "$tmp/js-import-names.wasm" 2>&1 | head -n 1)
if [ "$given" = '"given" "scoped" ' ]; then echo "the option imports wins: ok"; else echo "the option imports wins: FAILED: $given"; exit 1; fi
# In a page, a file's cold one is asked for with it, and tower.preload asks for the files of an import before it is made
if "$pages"; then
    (cd "$tmp" && "$root/build/tower-r7rs" --gambit js-page-ahead.scm --library "$root/lib/" --wasm --files js-page-files.files --cold-record -o p.wasm 2>warnings \
        && TOWER_PROFILE=p.names timeout 60 node "$root/runtime/wasm/tower.js" p.wasm >/dev/null \
        && "$root/build/tower-r7rs" --gambit js-page-ahead.scm --library "$root/lib/" --wasm --files js-page-files.files --cold p.names -o p.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
    ahead() { (cd "$tmp" && timeout 90 node "$root/tests/gerbil/js-page-ahead.js" "$root/runtime/wasm/tower.js" "$tmp/p" "$BROWSER" 2>&1); }
    if ahead | cmp -s - js-page-ahead.out; then echo "files of an import ahead, in $BROWSER: ok"
    else echo "files of an import ahead, in $BROWSER: FAILED"; ahead; exit 1; fi
fi
# What JavaScript and the program hold of each other is released, and only then
(cd "$tmp" && "$root/build/tower-r7rs" --gambit js-memory.scm --library "$root/lib/" --wasm -o js-memory.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
if timeout 300 node --max-old-space-size=200 "$root/runtime/wasm/tower.js" "$tmp/js-memory.wasm" >"$tmp/memory.out" 2>&1; then echo "what JavaScript holds is released: ok"
else echo "what JavaScript holds is released: FAILED"; tail -n 5 "$tmp/memory.out"; exit 1; fi
(cd "$tmp" && "$root/build/tower-r7rs" --gambit js-race.scm --library "$root/lib/" --wasm -o js-race.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
race=$(timeout 300 node --expose-gc "$root/runtime/wasm/tower.js" "$tmp/js-race.wasm" 2>&1); status=$?
case $status:$race in "0:wrong: 0") echo "a value sent again while JavaScript drops it: ok" ;; *) echo "a value sent again while JavaScript drops it: FAILED, status $status"; echo "$race" | tail -n 5; exit 1 ;; esac
# Asked to leave for JavaScript, then a breath before the scheduler has been there: nobody would wake a thread that sleeps afterwards
(cd "$tmp" && "$root/build/tower-r7rs" --gambit js-wish.scm --library "$root/lib/" --wasm -o js-wish.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
wished=$(timeout 60 node "$root/runtime/wasm/tower.js" "$tmp/js-wish.wasm" 2>&1); status=$?
case "$status:$wished" in "0:(slept slept slept slept slept)") echo "a sleeper after a breath is woken: ok" ;; *) echo "a sleeper after a breath is woken: FAILED, status $status: $wished"; exit 1 ;; esac
# What gambit.sld has for ##process-statistics, natively and in WebAssembly
cp statistics.scm "$tmp"
(cd "$tmp" && "$root/bin/tower" --gambit statistics.scm -o statistics 2>warnings && "$root/build/tower-r7rs" --gambit statistics.scm --library "$root/lib/" --wasm -o statistics.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
for said in "$("$tmp/statistics")" "$(timeout 60 node "$root/runtime/wasm/tower.js" "$tmp/statistics.wasm")"; do
    if [ "$said" = "(#t #t #t #t)" ]; then echo "##process-statistics: ok"; else echo "##process-statistics: FAILED: $said"; exit 1; fi
done
# A program's own ##thread-heartbeat!, natively and in WebAssembly: what Gambit prints, target js
cp heartbeat.scm "$tmp"
(cd "$tmp" && "$root/bin/tower" --gambit heartbeat.scm -o heartbeat 2>warnings && "$root/build/tower-r7rs" --gambit heartbeat.scm --library "$root/lib/" --wasm -o heartbeat.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
for said in "$(timeout 60 "$tmp/heartbeat")" "$(timeout 60 node "$root/runtime/wasm/tower.js" "$tmp/heartbeat.wasm")"; do
    if [ "$said" = "$(cat heartbeat.out)" ]; then echo "##thread-heartbeat!: ok"; else echo "##thread-heartbeat!: FAILED"; echo "$said" | diff heartbeat.out -; exit 1; fi
done
# Quoted boxes, natively and in WebAssembly: what Gambit prints
cp box-literal.scm "$tmp"
(cd "$tmp" && "$root/bin/tower" --gambit box-literal.scm -o box-literal 2>warnings && "$root/build/tower-r7rs" --gambit box-literal.scm --library "$root/lib/" --wasm -o box-literal.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
for said in "$(timeout 60 "$tmp/box-literal")" "$(timeout 60 node "$root/runtime/wasm/tower.js" "$tmp/box-literal.wasm")"; do
    if [ "$said" = "$(cat box-literal.out)" ]; then echo "quoted boxes: ok"; else echo "quoted boxes: FAILED"; echo "$said" | diff box-literal.out -; exit 1; fi
done
(cd "$tmp" && "$root/bin/tower" --gambit index.scm -o index 2>warnings && "$root/build/tower-r7rs" --gambit index.scm --library "$root/lib/" --wasm -o index.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
for said in "$(timeout 60 "$tmp/index")" "$(timeout 60 node "$root/runtime/wasm/tower.js" "$tmp/index.wasm")"; do
    if [ "$said" = "$(cat index.out)" ]; then echo "index predicates: ok"; else echo "index predicates: FAILED"; echo "$said" | diff index.out -; exit 1; fi
done
(cd "$tmp" && "$root/build/tower-r7rs" --gambit cycles.scm --library "$root/lib/" --wasm -o cycles.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
cycles() { timeout 20 node "$root/runtime/wasm/tower.js" "$tmp/cycles.wasm" 2>&1 | head -c 2000; }
if cycles | cmp -s - cycles.out; then echo "writing cycles: ok"; else echo "writing cycles: FAILED"; cycles | diff cycles.out -; exit 1; fi
(cd "$tmp" && "$root/build/tower-r7rs" --gambit class-variables.scm --library "$root/lib/" --wasm --no-eval -o class-variables.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
classes() { timeout 60 node "$root/runtime/wasm/tower.js" "$tmp/class-variables.wasm" 2>&1; }
if classes | cmp -s - class-variables.out; then echo "classes by name without eval: ok"; else echo "classes by name without eval: FAILED"; classes | diff class-variables.out -; exit 1; fi
