#!/bin/sh
# Test threads: the same program on 1, 3 and all cores; with tiny blocks, so that
# there are collections all the time, and the heap checked at each; and with
# sanitizers. With -f, repeat each many times.
export TOWER_LANGUAGE=core              # of files without imports
here=$(cd "$(dirname "$0")" && pwd)
root=$here/../..
rounds=2; [ "$1" = -f ] && rounds=30
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM                  # with the line above: clean up then, too
for program in past past-18; do         # limits that are over: a mistake waits for ever
    language=core; [ $program = past ] || language=
    TOWER_LANGUAGE=$language OPT=-O0 "$root/bin/tower" "$here/$program.scm" -o "$tmp/$program" || exit 1
    for cores in 1 3; do
        TOWER_CORES=$cores "$here/../limited-run" 20 "$tmp/$program" >"$tmp/out" 2>&1 || { echo "FAILED: $program, cores: $cores"; tail -n 20 "$tmp/out"; exit 1; }
    done
done
"$root/bin/tower" -c "$here/stress.scm" -o "$tmp/stress.c" || exit 1
if [ "$QUICK" ]; then                   # in `make check': only this, and what is above
    OPT=-O1 "$root/bin/tower" "$tmp/stress.c" -o "$tmp/stress" || exit 1
    for cores in 1 3 ""; do
        TOWER_CORES=$cores "$here/../limited-run" 100 "$tmp/stress" >"$tmp/out" 2>&1 || { echo "FAILED: stress, cores: ${cores:-all}"; tail -n 20 "$tmp/out"; exit 1; }
    done
    echo "threads: the quick test passed"; exit 0
fi
"$root/bin/tower" -c "$here/input.scm" -o "$tmp/input.c" || exit 1
"$root/bin/tower" -c "$here/start.scm" -o "$tmp/start.c" || exit 1
"$root/bin/tower" -c "$here/ports.scm" -o "$tmp/ports.c" || exit 1
"$root/bin/tower" -c "$here/cleanup.scm" -o "$tmp/cleanup.c" || exit 1
"$root/bin/tower" -c "$here/seeing.scm" -o "$tmp/seeing.c" || exit 1
"$root/bin/tower" -c "$here/old.scm" -o "$tmp/old.c" || exit 1
"$root/bin/tower" -c "$here/constants.scm" -o "$tmp/constants.c" || exit 1
"$root/bin/tower" -c "$here/fair.scm" -o "$tmp/fair.c" || exit 1
"$root/bin/tower" -c "$here/priorities.scm" -o "$tmp/priorities.c" || exit 1
"$root/bin/tower" -c "$here/tables.scm" -o "$tmp/tables.c" || exit 1
"$root/bin/tower" -c "$here/records.scm" -o "$tmp/records.c" && [ "$(grep -c '[^_]RECORD_DOUBLE' "$tmp/records.c")" -ge 7 ] ||
    { echo "FAILED: records.scm does not compile, or not all of its 7 fields are raw"; exit 1; }

variant() {                             # name flags [program]
    ${CC:-gcc} -std=gnu2x -w -I"$root/runtime/c" $2 "$tmp/${3:-stress}.c" "$root"/runtime/c/*.c -o "$tmp/$1" -lpthread -lm -ldl
}
variant plain -O2 &
variant tiny "-O2 -DBLOCK_BYTES=32768" &
variant checked "-O1 -DCHECK_HEAP -DBLOCK_BYTES=65536" &
variant addresses "-O1 -g -fsanitize=address,undefined" &
variant races "-O1 -g -fsanitize=thread" &
variant start "-O2 -DBLOCK_BYTES=32768" start &
variant input-plain -O2 input &
variant input-races "-O1 -g -fsanitize=thread" input &
variant ports-tiny "-O2 -DBLOCK_BYTES=32768" ports &
variant ports-races "-O1 -g -fsanitize=thread" ports &
variant cleanup-tiny "-O2 -DBLOCK_BYTES=32768" cleanup &
variant cleanup-races "-O1 -g -fsanitize=thread" cleanup &
variant seeing -O2 seeing &
variant tables-tiny "-O2 -DBLOCK_BYTES=32768" tables &
wait
variant fair-tiny "-O2 -DBLOCK_BYTES=32768" fair &
variant fair-races "-O1 -g -fsanitize=thread" fair &
variant records-plain -O2 records &
variant records-tiny "-O2 -DBLOCK_BYTES=32768" records &
wait
variant records-checked "-O1 -DCHECK_HEAP -DBLOCK_BYTES=65536" records &
variant records-addresses "-O1 -g -fsanitize=address,undefined -DBLOCK_BYTES=65536" records &
variant records-races "-O1 -g -fsanitize=thread" records &
wait
variant old-plain -O2 old &
variant old-tiny "-O2 -DBLOCK_BYTES=32768" old &
wait
variant old-checked "-O1 -DCHECK_HEAP -DBLOCK_BYTES=65536" old &
variant old-addresses "-O1 -g -fsanitize=address,undefined -DBLOCK_BYTES=65536" old &
variant old-races "-O1 -g -fsanitize=thread" old &
wait
variant constants-plain -O2 constants &
variant constants-tiny "-O2 -DBLOCK_BYTES=32768" constants &
wait
variant constants-checked "-O1 -DCHECK_HEAP -DBLOCK_BYTES=65536" constants &
variant constants-addresses "-O1 -g -fsanitize=address,undefined -DBLOCK_BYTES=65536" constants &
variant constants-races "-O1 -g -fsanitize=thread" constants &
wait
variant priorities-tiny "-O2 -DBLOCK_BYTES=32768" priorities &
variant priorities-checked "-O1 -DCHECK_HEAP -DBLOCK_BYTES=65536" priorities &
variant priorities-addresses "-O1 -g -fsanitize=address,undefined -DBLOCK_BYTES=65536" priorities &
variant priorities-races "-O1 -g -fsanitize=thread" priorities &
wait

export TSAN_OPTIONS="suppressions=$here/tsan.supp"
limited=$here/../limited-run             # as timeout, but it says where a program was that hangs
# What it says comes last; of the rest, the first lines are enough.
show() { sed '/^limited-run:/,$d' "$1" | grep -v '^ok' | head -20; sed -n '/^limited-run:/,$p' "$1"; }
failed=0
for v in plain tiny checked addresses races ports-tiny ports-races cleanup-tiny cleanup-races; do
    for cores in 1 3 ""; do
        for i in $(seq $rounds); do
            if ! TOWER_CORES=$cores "$limited" 600 "$tmp/$v" >"$tmp/out" 2>&1; then
                failed=$((failed + 1))
                echo "FAILED: $v, cores: ${cores:-all}"
                echo "the last test that passed: $(grep '^ok' "$tmp/out" | tail -n 1)"
                show "$tmp/out"
            fi
            case $v in checked|addresses|*races) break ;; esac
        done
    done
    echo "threads: $v done"
done
# Raw doubles in records that look like pointers and headers; old objects that are changed; constants that are. More rounds where that is quick, as with many
# processors there are few collections.
for v in records-plain records-tiny records-checked records-addresses records-races old-plain old-tiny old-checked old-addresses old-races \
    constants-plain constants-tiny constants-checked constants-addresses constants-races; do
    scale=2; case $v in *plain|*tiny) scale=10 ;; esac
    for cores in 1 3 ""; do
        if ! TOWER_CORES=$cores "$limited" 600 "$tmp/$v" $scale >"$tmp/out" 2>&1; then
            failed=$((failed + 1)); echo "FAILED: $v, cores: ${cores:-all}"; show "$tmp/out"
        fi
    done
    echo "threads: $v done"
done
for cores in 1 2 3 ""; do
    TOWER_CORES=$cores "$limited" 20 "$tmp/seeing" >"$tmp/out" 2>&1 && [ "$(grep -c ' seen$' "$tmp/out")" = 5 ] ||
        { failed=$((failed + 1)); echo "FAILED: seeing, cores: ${cores:-all}"; show "$tmp/out"; }
done
echo "threads: seeing done"
# Threads that change a table without a mutex: every call ends.
for cores in 1 3 ""; do
    TOWER_CORES=$cores "$limited" 100 "$tmp/tables-tiny" >"$tmp/out" 2>&1 && [ "$(grep -c '^ok ' "$tmp/out")" = 2 ] ||
        { failed=$((failed + 1)); echo "FAILED: tables, cores: ${cores:-all}"; show "$tmp/out"; }
done
echo "threads: tables done"
# Nobody starves: if somebody does, this does not end.
for v in fair-tiny fair-races; do
    for cores in 1 3 ""; do
        TOWER_CORES=$cores "$limited" 300 "$tmp/$v" >"$tmp/out" 2>&1 && grep -q '^fair: done' "$tmp/out" ||
            { failed=$((failed + 1)); echo "FAILED: $v, cores: ${cores:-all}"; show "$tmp/out"; }
    done
    echo "threads: $v done"
done
# With priorities, all is different: one heap for all processors. If a thread that is to run first does not, this may not end.
for v in priorities-tiny priorities-checked priorities-addresses priorities-races; do
    for cores in 1 3 ""; do
        for i in $(seq $rounds); do
            TOWER_CORES=$cores "$limited" 300 "$tmp/$v" >"$tmp/out" 2>&1 && grep -q '^priorities: done' "$tmp/out" ||
                { failed=$((failed + 1)); echo "FAILED: $v, cores: ${cores:-all}"; show "$tmp/out"; }
        done
    done
    echo "threads: $v done"
done
# While the processors start: many processes at once, more than there are cores,
# so that some start late. (A collection could go wrong then, in one run of 500.)
starts() {                              # number
    for i in $(seq $((rounds * 20))); do
        TOWER_CORES=3 "$limited" 600 "$tmp/start" >"$tmp/start.$1.$i" 2>&1 || echo "$tmp/start.$1.$i"
    done
}
for i in $(seq 40); do starts $i & done >"$tmp/failures"
wait
if [ -s "$tmp/failures" ]; then
    failed=$((failed + 1)); echo "FAILED: start, $(wc -l <"$tmp/failures") of $((rounds * 800)) runs"
    show "$(head -n 1 "$tmp/failures")"
fi
echo "threads: start done"
# While one thread waits for slow input, the others go on.
for v in input-plain input-races; do
    for cores in 1 4; do
        for i in 1 2 3; do echo "line $i"; sleep 0.4; done | TOWER_CORES=$cores "$limited" 600 "$tmp/$v" >"$tmp/out" 2>&1
        if [ "$(tail -n 2 "$tmp/out" | tr '\n' ' ')" != "lines: 3 ticks: many " ]; then
            failed=$((failed + 1)); echo "FAILED: $v, cores: $cores"; show "$tmp/out"
        fi
    done
    echo "threads: $v done"
done
# If one hangs, we want to know where: this one waits for a line.
sleep 3 | "$limited" 1 "$tmp/input-plain" >"$tmp/out" 2>&1
[ $? = 124 ] && { grep -q '^idle .* processor_count' "$tmp/out" && grep -q '^1 thread: .*main' "$tmp/out" || grep -q '^gdb cannot' "$tmp/out"; } ||
    { failed=$((failed + 1)); echo "FAILED: limited-run"; show "$tmp/out"; }
# gdb finds the callers of a direct function by the tables in .debug_frame (vm.h). This one is more than 100 calls deep most of the time, and
# limited-run shows 16; but it can be near the start of the tree, and then all callers must be there, up to main.
cat >"$tmp/deep.scm" <<'END'
(define (walk t) (if (pair? t) (+ (walk (car t)) (walk (cdr t))) t))
(define (make n) (if (= n 0) 1 (cons (make (- n 1)) (make (- n 1)))))
(define (below n t) (if (= n 0) t (below (- n 1) (cons t 0))))
(define tree (below 100 (make 18)))
(define (forever n) (if (= n (walk tree)) (forever n) (print "wrong")))
(forever 262144)
END
"$root/bin/tower" "$tmp/deep.scm" -o "$tmp/deep" && "$limited" 1 "$tmp/deep" >"$tmp/out" 2>&1
[ $? = 124 ] && { grep -q '^gdb cannot' "$tmp/out" || [ "$(grep -o 'd_walk' "$tmp/out" | wc -l)" -gt 10 ] || grep -q '^1 thread: d_walk .*< main' "$tmp/out"; } ||
    { failed=$((failed + 1)); echo "FAILED: callers"; show "$tmp/out"; }
# The only thread there ever was waits.
echo '(channel-receive! (new-channel))' >"$tmp/alone.scm"
"$root/bin/tower" "$tmp/alone.scm" -o "$tmp/alone" && "$limited" 600 "$tmp/alone" >"$tmp/out" 2>&1
grep -q '^error: deadlock' "$tmp/out" || { failed=$((failed + 1)); echo "FAILED: alone"; show "$tmp/out"; }
# The main thread cannot be told of a deadlock while it is busy printing. That cannot happen
# unless somebody takes the mutex of a port, as here; once, this went round and round.
cat >"$tmp/busy.scm" <<'END'
(define port (open-output-file "/dev/null"))
(thread-join (spawn (lambda () (mutex-lock! (output-port-mutex port)))))
(write-string "x" port)
END
"$root/bin/tower" "$tmp/busy.scm" -o "$tmp/busy" && "$limited" 20 "$tmp/busy" >"$tmp/out" 2>&1
[ $? = 70 ] && grep -q '^error: deadlock' "$tmp/out" || { failed=$((failed + 1)); echo "FAILED: busy"; show "$tmp/out"; }

# A clean-up that waits for ever is a deadlock as well: also if errors are kept until it is done.
for clean_up in "(with-cleanup (lambda () (car 1)) wait)" \
    "(let ((t (spawn (lambda () (with-cleanup (lambda () 1) wait)) 'sleeper))) (sleep .01) (thread-raise! t 'a) (thread-raise! t 'b) (thread-join t))"; do
    echo "(define (wait) (channel-receive! (new-channel))) $clean_up" >"$tmp/waits.scm"
    "$root/bin/tower" "$tmp/waits.scm" -o "$tmp/waits" && "$limited" 20 "$tmp/waits" >"$tmp/out" 2>&1
    [ $? = 70 ] && grep -q '^error: deadlock' "$tmp/out" && { [ "$clean_up" = "${clean_up#*sleeper}" ] || grep -q '^thread sleeper (cleaning up) waits for a channel' "$tmp/out"; } ||
        { failed=$((failed + 1)); echo "FAILED: $clean_up"; show "$tmp/out"; }
done

[ $failed = 0 ] && echo "threads: all tests passed"
exit $((failed > 0))
