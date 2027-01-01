#!/bin/sh
# Record programs and replay them; go back in time in the debugger.
#
#     run.sh            check
#     run.sh --accept   the current output of the debugger becomes the expected one
export TOWER_LANGUAGE=core              # of files without imports
cd "$(dirname "$0")/../.." || exit 1
[ "$TOWER_REPLAY" ] || make -s build/tower-replay || exit 1
make -s build/tower-r7rs-replay || exit 1                    # here, as the limit below is for replays: gcc needs more

# A replay that goes wrong can use much memory, and there are copies of it: where systemd can
# do it, all of them together get no more than 1 GB.
if [ ! "$LIMITED" ] && systemd-run --user --scope -q true 2>/dev/null; then
    LIMITED=1 exec systemd-run --user --scope -q -p MemoryMax=1000M -p MemorySwapMax=0 timeout 900 "$0" "$@"
fi
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM                  # with the line above: clean up then, too
failures=0
fail() { echo "FAILED: $*"; failures=1; }

# Threads, slow input, the clock, timeouts: each replay prints the same, the clock included.
# (`tower replay' checks the time of each system call, and all output, by itself.)
: > "$tmp/recorded"
{ while ! grep -q ready "$tmp/recorded"; do sleep 0.02; done; for i in 1 2 3; do echo "line $i"; sleep 0.05; done; } |
    timeout 60 bin/tower record -o "$tmp/log" tests/replay/threads.scm > "$tmp/recorded" 2>&1
grep -q '^counter: ' "$tmp/recorded" || { fail "threads.scm"; cat "$tmp/recorded"; }
for i in $(seq 20); do
    timeout 60 bin/tower replay "$tmp/log" > "$tmp/replayed" 2>&1 < /dev/null || fail "replay $i"
    cmp -s "$tmp/recorded" "$tmp/replayed" || { fail "replay $i is different"; diff "$tmp/recorded" "$tmp/replayed" | head -5; break; }
done
echo "replay: threads done"

# Interruptions, a limited wait for input, and a module: the first time, it is compiled before the run
# starts, and not when that is replayed.
rm -rf tests/replay/.tower
for seed in 1 2 3; do
    sleep 1 | timeout 60 bin/tower record -s $seed -o "$tmp/log" tests/replay/interrupt.scm > "$tmp/recorded" 2>&1
    grep -q '^clock: ' "$tmp/recorded" || { fail "interrupt.scm, seed $seed"; cat "$tmp/recorded"; }
    for i in 1 2 3; do
        timeout 60 bin/tower replay "$tmp/log" > "$tmp/replayed" 2>&1 < /dev/null || fail "interrupt.scm, seed $seed: replay"
        cmp "$tmp/recorded" "$tmp/replayed" || fail "interrupt.scm, seed $seed: another result"
    done
done
echo "replay: interrupt done"

# Too little memory, noticed by collections that are elsewhere the next time: here, as there is more.
TOWER_MEMORY=200 timeout 60 bin/tower record -s 1 -o "$tmp/log" tests/replay/memory.scm > "$tmp/recorded" 2>&1
[ "$(grep -c ': memory$' "$tmp/recorded")" = 3 ] || { fail "memory.scm"; cat "$tmp/recorded"; }
for m in 200 300; do
    TOWER_MEMORY=$m timeout 60 bin/tower replay "$tmp/log" > "$tmp/replayed" 2>&1 || fail "memory.scm: replay"
    cmp "$tmp/recorded" "$tmp/replayed" || fail "memory.scm: another result"
done
# If the errors do not help, the program ends: there, and not where a replay collects.
TOWER_MEMORY=100 timeout 60 bin/tower record -s 1 -o "$tmp/log" tests/replay/exhausted.scm > "$tmp/recorded" 2>&1
[ $? = 70 ] && grep -q '^error 2: memory' "$tmp/recorded" && grep -q '^fatal: out of memory' "$tmp/recorded" || { fail "exhausted.scm"; cat "$tmp/recorded"; }
for m in 100 200 1000; do
    TOWER_MEMORY=$m timeout 60 bin/tower replay "$tmp/log" > "$tmp/replayed" 2>&1; [ $? = 70 ] || fail "exhausted.scm: status"
    cmp "$tmp/recorded" "$tmp/replayed" || fail "exhausted.scm: another result"
done
printf ',back\nerrors\n,q\n' | TOWER_MEMORY=100 timeout 60 bin/tower debug --replay "$tmp/log" > "$tmp/replayed" 2>&1
[ "$(grep -c '^fatal: out of memory\| in grow (' "$tmp/replayed")" = 3 ] || { fail "exhausted.scm: debug"; cat "$tmp/replayed"; }
echo "replay: memory done"

# Files and other programs: the replay does without them, and changes nothing.
mkdir "$tmp/files"; echo 1 > "$tmp/files/one"; echo 22 > "$tmp/files/two"
timeout 60 bin/tower record -s 1 -o "$tmp/log" tests/replay/files.scm "$tmp/files" > "$tmp/recorded" 2>&1
grep -q '^status: 3 (137 x' "$tmp/recorded" && [ -f "$tmp/files/a/b/three" ] && [ ! -e "$tmp/files/two" ] &&
    [ "$(grep -c '^files: \|^sizes: (2 3)\|^contents: (0 1$\|^cannot \|^program: replay' "$tmp/recorded")" = 8 ] || { fail "files.scm"; cat "$tmp/recorded"; }
for i in 1 2; do                        # with other files there; without the directory
    if [ $i = 1 ]; then echo 333 > "$tmp/files/two"; before=$(ls -lR --full-time "$tmp/files"); else rm -r "$tmp/files"; before=; fi
    timeout 60 bin/tower replay "$tmp/log" > "$tmp/replayed" 2>&1 || fail "files.scm: replay $i"
    cmp "$tmp/recorded" "$tmp/replayed" || fail "files.scm: another result"
    [ "$(ls -lR --full-time "$tmp/files" 2>/dev/null)" = "$before" ] || fail "files.scm: the replay has changed files"
done
echo "replay: files done"

# A program with a race: some seeds fail, some do not; and each run is the same again.
good=0 bad=0
for seed in 1 2 3 4 5 6; do
    timeout 60 bin/tower record -s $seed -o "$tmp/log$seed" tests/replay/race.scm > "$tmp/recorded" 2>&1
    status=$?
    if [ $status = 0 ]; then good=$((good + 1)); else bad=$((bad + 1)); fi
    timeout 60 bin/tower replay "$tmp/log$seed" > "$tmp/replayed" 2>&1
    [ $? = $status ] && cmp -s "$tmp/recorded" "$tmp/replayed" || fail "race, seed $seed: another result"
done
[ $good -gt 0 ] && [ $bad -gt 0 ] || fail "race: $good good and $bad bad runs, I expected both"
echo "replay: race done"

# A loop without end, control-C, and what it was doing.
cat > "$tmp/hangs.scm" <<'END'
(define (collatz n) (if (= n 1) 'done (collatz (if (even? n) (quotient n 2) (+ (* 3 n) 5)))))
(print "start") (flush-output)
(collatz 27)
END
timeout 60 bin/tower record -o "$tmp/log" "$tmp/hangs.scm" > "$tmp/recorded" 2>&1 & recorder=$!
for i in $(seq 100); do grep -q . "$tmp/recorded" && break; sleep 0.1; done
sleep 0.5
pkill -INT -P $recorder         # not timeout itself: sh lets it ignore the signal
wait $recorder; [ $? = 130 ] || fail "control-C: status"
printf ',back 3\n,q\n' | timeout 60 bin/tower debug --replay "$tmp/log" > "$tmp/replayed" 2>&1
[ "$(grep -c 'in collatz (.*): n = ' "$tmp/replayed")" = 2 ] || { fail "control-C"; cat "$tmp/replayed"; }

# Looking at each step must not change the run: search it from its start, then go on to its end.
# This one ends with a deadlock, and its error is printed by a loop that also ends in a joining place.
for seed in 1 2 3 4; do
    timeout 60 bin/tower record -s $seed -o "$tmp/log" tests/replay/deadlock.scm > "$tmp/recorded" 2>&1
    printf ',back 1\n,back 4\n,when x\n,go\n,q\n' | timeout 60 bin/tower debug --replay "$tmp/log" > "$tmp/replayed" 2>&1
    [ "$(grep -c '^error: deadlock' "$tmp/replayed")" = 2 ] && ! grep -q 'not the run' "$tmp/replayed" ||
        { fail "deadlock, seed $seed"; cat "$tmp/replayed"; }
done
# While somebody looks at it, the program stands still: at that time its main thread sleeps, and it must not go on, and end the
# program, while the debugger itself sleeps for longer.
printf ',back 1\n(sleep 0.1)\n(+ 20 22)\n,q\n' | timeout 60 bin/tower debug --replay "$tmp/log" > "$tmp/replayed" 2>&1
grep -q '> 42$' "$tmp/replayed" || { fail "the program goes on in the debugger"; cat "$tmp/replayed"; }
echo "replay: deadlock done"

# The debugger. The times of the steps change with the library, and the numbers of its lines.
timeout 60 bin/tower record -s 1 -o "$tmp/log" tests/replay/back.scm > "$tmp/recorded" 2>&1
timeout 120 bin/tower debug --replay "$tmp/log" < tests/replay/back.in 2>&1 | 
    sed 's/at time [0-9]*/at time T/; s#\(lib/[a-z0-9]*\.scm\):[0-9]*#\1#g' > "$tmp/back"
if [ "$1" = --accept ]; then cp "$tmp/back" tests/replay/back.expected
elif diff tests/replay/back.expected "$tmp/back"; then echo "replay: back done"
else fail back; fi

# A program in R7RS: another compiler, accessors with any name, and what is typed is read by another reader.
timeout 60 bin/tower record --tower -s 1 -o "$tmp/log" tests/replay/scheme.scm > "$tmp/recorded" 2>&1
[ $? = 70 ] && grep -q '^error: overdrawn "ann" -5' "$tmp/recorded" || { fail "scheme.scm"; cat "$tmp/recorded"; }
for i in 1 2 3; do
    timeout 60 bin/tower replay "$tmp/log" > "$tmp/replayed" 2>&1 < /dev/null; [ $? = 70 ] || fail "scheme.scm: status of replay"
    cmp "$tmp/recorded" "$tmp/replayed" || { fail "scheme.scm: another result"; head -20 "$tmp/replayed"; }
done
timeout 120 bin/tower debug --replay "$tmp/log" < tests/replay/scheme.in 2>&1 |
    sed 's/\b[0-9]\{12,18\}\b/N/g; s/at time [0-9]*/at time T/; s#\(lib/[a-z0-9/]*\.scm\):[0-9]*#\1#g' > "$tmp/scheme"
if [ "$1" = --accept ]; then cp "$tmp/scheme" tests/replay/scheme.expected
elif diff tests/replay/scheme.expected "$tmp/scheme"; then echo "replay: scheme done"
else fail scheme; fi

# To follow a field, objects must be at the same addresses in a run that is observed, also where a region is just full. With another environment, that is
# elsewhere: once, one of 10 sizes showed the field of a neighbour. Three at a time, as each takes 250 MB with its copies: see MemoryMax above.
for size in 40 80 120 160 200 240 280 320 360 400 440 480; do
    PADDING=$(head -c $size /dev/zero | tr '\0' x) timeout 120 bin/tower debug --replay "$tmp/log" < tests/replay/scheme.in 2>&1 | grep 'is still' > "$tmp/padded.$size" &
    [ $((size % 120)) != 0 ] || wait
done
wait
grep 'is still' tests/replay/scheme.expected > "$tmp/unpadded"
for f in "$tmp"/padded.*; do cmp -s "$tmp/unpadded" "$f" || { fail "scheme.scm, with ${f##*.} more bytes in the environment"; cat "$f"; }; done

timeout 60 bin/tower record -o "$tmp/log" tests/replay/captured.scm > "$tmp/recorded" 2>&1
printf ',when n\n,q\n' | timeout 60 bin/tower debug --replay "$tmp/log" > "$tmp/replayed" 2>&1
grep -q 'n is still 5 here' "$tmp/replayed" && [ "$(grep -c 'd = 4' "$tmp/replayed")" = 1 ] || { fail "captured variable"; cat "$tmp/replayed"; }

[ $failures = 0 ] && echo "replay: all tests passed"
exit $failures
