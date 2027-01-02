#!/bin/sh
# Run the operations on threads, and their clean-up, under all schedules, up to some number of them. Then
# put old bugs back, in a copy, and see that they are found: those of scheduler.c. With -f
# (`make explore'): hundreds of times more schedules, and also the bugs of the library.
export TOWER_LANGUAGE=core              # of files without imports
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
runs=300 programs=25 bugs=c optimize=-O0
[ "$1" = -f ] && runs=100000 programs=1000 bugs=all optimize=-O1
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM                  # with the line above: clean up then, too
failed=0
[ -f "$root/build/explore.a" ] || make -s -C "$root" build/explore.a || exit 1

# An explored program that goes wrong can use much memory. Its heap is limited to 512 MB
# (runtime/c/heap.c); where systemd can do it, so is all the rest.
limited() {
    if systemd-run --user --scope -q true 2>/dev/null; then
        systemd-run --user --scope -q -p MemoryMax=1000M -p MemorySwapMax=0 timeout $((runs / 10 + 120)) "$@"
    else
        timeout $((runs / 10 + 120)) "$@"
    fi
}

cc="${CC:-gcc} -std=gnu2x -w $optimize -DEXPLORE -I$root/runtime/c"
object() {                              # name program library: to be linked with explore.a
    "$root/build/tower-compiler" --steps "$here/$2.scm" --library "$3" -o "$tmp/$1.c" && $cc -c "$tmp/$1.c" -o "$tmp/$1.o"
}
link() { $cc "$@" "$root/build/explore.a" -lpthread -lm -ldl; }
object operations operations "$root/lib/" & object reduction reduction "$root/lib/" & wait
object channels channels "$root/lib/" & object cleanup cleanup "$root/lib/" & wait
link "$tmp/operations.o" -o "$tmp/operations" && link "$tmp/reduction.o" -o "$tmp/reduction" &&
    link "$tmp/channels.o" -o "$tmp/channels" && link "$tmp/cleanup.o" -o "$tmp/cleanup" || exit 1
for test in "operations $runs" "cleanup $((runs * 10))" "reduction $programs" "channels $programs 0 $runs"; do
    limited "$tmp/"$test >"$tmp/out" 2>&1 || { failed=$((failed + 1)); echo "FAILED: $test"; head -c 20000 "$tmp/out"; }
    [ "$1" = -f ] && cat "$tmp/out"
    case $test in operations*|cleanup*) echo "${test%% *}: $(grep -c ': ok' "$tmp/out") checks passed, $(grep -c 'ok: all schedules, in' "$tmp/out") of them under all schedules" ;; *) tail -n 1 "$tmp/out" ;; esac
done

# The report: the lines of the library may change, and the time.
(cd "$here" && "$root/build/tower-compiler" --steps count.scm --library "$root/lib/" -o "$tmp/count.c") &&
    $cc -c "$tmp/count.c" -o "$tmp/count.o" && link "$tmp/count.o" -o "$tmp/count" || exit 1
limited "$tmp/count" 2>&1 | sed 's/([0-9]* ms)/(N ms)/; s#\(lib/[a-z0-9/]*\.scm\):[0-9]*#\1#' >"$tmp/out"
if diff "$here/count.expected" "$tmp/out"; then echo "report: ok"
else failed=$((failed + 1)); echo "FAILED: the report has changed"; fi

# The same for R7RS programs.
(cd "$here" && OPT=$optimize "$root/bin/tower" explore --tower scheme.scm) 2>&1 |
    sed 's/([0-9]* ms)/(N ms)/; s#\(lib/[a-z0-9/]*\.scm\):[0-9]*#\1#' >"$tmp/out"
if diff "$here/scheme.expected" "$tmp/out"; then echo "R7RS: ok"
else failed=$((failed + 1)); echo "FAILED: the report of scheme.scm has changed"; fi

# A bug: its name, a check that must find it, the file, what to change there, by sed; the program, if not operations.
bug() {
    case $bugs/$3 in all/*|c/*.c) ;; *) return ;; esac
    if [ "$3" = scheduler.c ]; then
        sed "$4" "$root/runtime/c/$3" >"$tmp/$3"
        ! cmp -s "$tmp/$3" "$root/runtime/c/$3" && $cc -c "$tmp/$3" -o "$tmp/bug.o" && link "$tmp/operations.o" "$tmp/bug.o" -o "$tmp/bug"
    else
        rm -rf "$tmp/lib"; cp -r "$root/lib" "$tmp/" && sed -i "$4" "$tmp/lib/$3"
        ! cmp -s "$tmp/lib/$3" "$root/lib/$3" && object bug "${5:-operations}" "$tmp/lib/" && link "$tmp/bug.o" -o "$tmp/bug"
    fi || { failed=$((failed + 1)); echo "FAILED: cannot put back the bug $1"; return; }
    start=$(date +%s%N)
    limited "$tmp/bug" 100000 "$2" >"$tmp/out" 2>&1
    ms=$((($(date +%s%N) - start) / 1000000))
    [ -z "$KEEP" ] || cp "$tmp/out" "$KEEP/$1"
    if grep -q "BAD SCHEDULE" "$tmp/out"; then
        echo "found the bug $1 in $ms ms: $(grep -m 1 'BAD SCHEDULE' "$tmp/out" | cut -c1-200)"
    else
        failed=$((failed + 1)); echo "FAILED: the bug $1 was not found"; tail -n 5 "$tmp/out"
    fi
}

# A request that came while interruptions were held back was forgotten.
bug forgotten "need not wait" scheduler.c \
    's/^    INTERRUPT_SELF();$//'
# A thread that is woken does not look whether it is to be interrupted.
bug no-look "raise: ends a wait for a value" scheduler.c \
    's/^    if (IS_CLOSURE(.*THREAD_PENDING(a1).*INTERRUPT_SELF();$//'
# The time slice of a processor that was leaving its thread could end.
bug leaving "time slices" scheduler.c \
    's|vm.leaving = ON_THE_WAY;|vm.leaving = 0;|; s|LET_GO(ON_THE_WAY);|vm.leaving = 0;|'
# One who waits enters the queue, but does not look whether it is to be interrupted.
bug no-look-back "raise: ends a wait for a value" threads.scm \
    's|(if (procedure? (thread-pending me)) (%wake-early! me))||'
# The timer of an operation with a time limit came before its thread was in the queue: that has to look at the clock once more.
bug time-passed "never free" threads.scm \
    's|(if (and (eq? value #t) (%late? until)) (%wake-early! me))||'
# select: the timer started before the stack of its thread was saved.
bug timer-too-early "select: timeout" threads.scm \
    's|(%wait choice (lambda (me) (if until (%sleep-until (choice-timer choice) until)) (make-offers choice)))|(if until (%sleep-until (choice-timer choice) until)) (%wait choice (lambda (me) (make-offers choice)))|'
# select: an offer made just after the choice stayed in the queue.
bug offer-left "select: timeout" threads.scm \
    's|(if (choice-made? choice) (%withdraw! .*$||'
# The owner of a mutex kept the priority of those who had waited for it: when it had handed the mutex over, or they had given up.
bug kept-priority "who gets the mutex" threads.scm \
    's|(if (thread? (car state)) ((%ranking-ref 2) (car state)))|#f|'
bug kept-after-limit "who gives up" interrupt.scm \
    's|(if (and %ranking (thread? (car state))) ((%ranking-ref 2) (car state)))|#f|'
# An interruption could come before a new thread had its handlers.
bug too-early "raise: ends a thread that waits" threads.scm \
    "s|(if (pair? name) (car name) #f) 'closed #f #f)|(if (pair? name) (car name) #f) #f #f #f)|"
# wait-in! was in the room, but still owned the mutex: it was released twice.
bug released-twice "for a notification" threads.scm \
    's|(leave-to! room) (enter me)|(enter me)|; s|(lambda () (%keep! m))|(lambda () #f)|'
# An interruption that receives a value overwrote the one that its thread had been given.
bug slot-used-twice "just given" interrupt.scm \
    's|(f) (set-thread-slot! t slot)|(f)|'

# An error ended a sender that had taken the receiver out of the queue, but not woken it.
bug half-done "hands over" threads.scm \
    's|(%hold!)||; s|(%let-go!)|(void)|'
# The second error for a thread came while the first was being handled: it reached the program.
bug second-error "two errors" threads.scm \
    's|(set-cdr! handlers handlers).*$||'
# The second error found the handlers outside of a clean-up that had not begun.
bug clean-up-skipped "with-mutex" errors.scm \
    's|(set-cdr! handlers handlers)|(set-cdr! handlers (%handlers))|' cleanup
# The second error left a clean-up that had begun.
bug clean-up-cut-short "with-cleanup" interrupt.scm \
    's|(if outer (if (not (equal? (cdr outer) (list %terminated))) (set-cdr! outer (list c))) \(.*\))$|\1|' cleanup

[ $failed = 0 ] && echo "schedules: all tests passed"
exit $((failed > 0))
