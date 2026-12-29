#!/bin/sh
# Are the procedures of gambit-inline.scm, and the texts in prog.js, the same as the JavaScript that they stand for? Needs a build (make) and node.
cd "$(dirname "$0")" || exit 1
root=$(cd ../.. && pwd); tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM
cp gambit*.s* known-texts.scm texts-two.scm texts-csp.scm texts-eval.scm js-forms.scm js-memory.scm js-race.scm "$tmp"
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
