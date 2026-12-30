#!/bin/sh
# Are the procedures of gambit-inline.scm, and the texts in prog.js, the same as the JavaScript that they stand for? Needs a build (make) and node.
cd "$(dirname "$0")" || exit 1
root=$(cd ../.. && pwd); tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM
cp gambit*.s* known-texts.scm texts-two.scm texts-csp.scm texts-eval.scm js-forms.scm js-memory.scm js-race.scm js-heap.scm js-turns.scm js-input.scm js-await.scm js-bytes.scm js-modules.scm js-startup.scm "$tmp"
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
# When callbacks run, and that timers and, in a page, input still get their turns
(cd "$tmp" && "$root/build/tower-r7rs" --gambit js-turns.scm --library "$root/lib/" --wasm -o js-turns.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
turns() { timeout 60 node "$root/runtime/wasm/tower.js" "$tmp/js-turns.wasm" 2>&1; }
if turns | cmp -s - js-turns.out; then echo "callbacks in order, timers between them: ok"
else echo "callbacks in order, timers between them: FAILED"; turns; exit 1; fi
if command -v chromium > /dev/null; then
    (cd "$tmp" && "$root/build/tower-r7rs" --gambit js-input.scm --library "$root/lib/" --wasm -o js-input.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
    input=$(timeout 90 node "$root/tests/gerbil/js-input.js" "$root/runtime/wasm/tower.js" "$tmp/js-input")
    case $input in "one click: first second
input served") echo "clicks in chromium, in order and between callbacks: ok" ;; *) echo "clicks in chromium: FAILED"; echo "$input"; exit 1 ;; esac
fi
# The modules of an app, run when they are imported
(cd "$tmp" && "$root/build/tower-r7rs" --gambit js-modules.scm --library "$root/lib/" --wasm -o js-modules.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
modules() { timeout 60 node "$root/runtime/wasm/tower.js" "$tmp/js-modules.wasm" 2>&1; }
if modules | cmp -s - js-modules.out; then echo "modules of an app: ok"
else echo "modules of an app: FAILED"; modules; exit 1; fi
# The event loop has turns while the top levels run
(cd "$tmp" && "$root/build/tower-r7rs" --gambit js-startup.scm --library "$root/lib/" --wasm -o js-startup.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
startup() { timeout 60 node "$root/runtime/wasm/tower.js" "$tmp/js-startup.wasm" 2>&1; }
if startup | cmp -s - js-startup.out; then echo "turns while the program starts: ok"
else echo "turns while the program starts: FAILED"; startup; exit 1; fi
# What JavaScript and the program hold of each other is released, and only then
(cd "$tmp" && "$root/build/tower-r7rs" --gambit js-memory.scm --library "$root/lib/" --wasm -o js-memory.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
if timeout 300 node --max-old-space-size=200 "$root/runtime/wasm/tower.js" "$tmp/js-memory.wasm" >"$tmp/memory.out" 2>&1; then echo "what JavaScript holds is released: ok"
else echo "what JavaScript holds is released: FAILED"; tail -n 5 "$tmp/memory.out"; exit 1; fi
(cd "$tmp" && "$root/build/tower-r7rs" --gambit js-race.scm --library "$root/lib/" --wasm -o js-race.wasm 2>warnings) || { cat "$tmp/warnings"; exit 1; }
race=$(timeout 300 node --expose-gc "$root/runtime/wasm/tower.js" "$tmp/js-race.wasm" 2>&1)
case $race in "wrong: 0") echo "a value sent again while JavaScript drops it: ok" ;; *) echo "a value sent again while JavaScript drops it: FAILED"; echo "$race" | tail -n 5; exit 1 ;; esac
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
