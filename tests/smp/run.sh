#!/bin/sh
# Threads on several processors: is what they do right, or have we only been lucky? The programs here check histories, sums and orders, not
# just that they end. Each runs on 1, 2, 3 and 16 processors; with tiny blocks, so that there are collections all the time; with sanitizers; and
# with a runtime that does not look for what was overlooked. Then the tests are tested: mistakes are planted in a copy of the runtime
# and of the library, and each must be found by the program named with it.
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM                  # with the line above: clean up then, too
limited=$here/../limited-run             # as timeout, but it says where a program was that hangs
cc="${CC:-gcc} -std=gnu2x -w -I$root/runtime/c"
failed=0
fail() { failed=$((failed + 1)); echo "FAILED: $1"; grep -v '^ok' "$tmp/out" | cut -c1-1000 | head -n 30; }
language() { case $1 in states|control) echo --tower ;; *) echo --core ;; esac; }
sources() { for p; do "$root/bin/tower" $(language $p) -c "$here/$p.scm" -o "$tmp/$p.c" || exit 1; done; }
# runtime NAME FLAGS: all of it, in one object. program NAME FLAGS PROGRAM: linked with that runtime.
runtime() { $cc $2 -r -nostdlib "$root"/runtime/c/*.c -o "$tmp/runtime-$1.o"; }
program() { $cc $2 "$tmp/$3.c" "$tmp/runtime-$1.o" -o "$tmp/$3-$1" -lpthread -lm -ldl; }
# run PROGRAM VARIANT CORES SCALE [seconds]
run() {
    TOWER_CORES=$3 "$limited" ${5:-120} "$tmp/$1-$2" $4 >"$tmp/out" 2>&1 && grep -q "^$1: done" "$tmp/out" && ! grep -q 'Sanitizer' "$tmp/out" ||
        fail "$1, $2, $3 processors"
}
all="histories parking waking objects states control timers"
# Always wake somebody, and nobody looks for what was overlooked; and queues that grow all the time. The usual runtime wakes others only where that pays, so
# there threads are seldom stolen, and mistakes in how they are would not be seen.
eager="-DNO_SECOND_LOOK -DFIRST_SIZE=4"

#@ quick
# In `make check': the usual runtime. Seconds.
for p in $all; do "$root/bin/tower" $(language $p) "$here/$p.scm" -o "$tmp/$p-plain" & done; wait
for p in $all; do for cores in 1 3 16; do run $p plain $cores 1; done; done
echo "smp: quick tests done"

#@ variants long
sources $all
runtime plain -O2; runtime tiny "-O2 -DBLOCK_BYTES=32768 $eager" & runtime hurried "-O2 -DTICK=20000 $eager" & runtime strict "-O2 $eager" & runtime checked "-O1 -DCHECK_HEAP -DBLOCK_BYTES=65536" & wait
runtime addresses "-O1 -g -fsanitize=address,undefined -DBLOCK_BYTES=65536 $eager" & runtime races "-O1 -g -fsanitize=thread $eager" &
runtime races-usual "-O1 -g -fsanitize=thread" & wait
for p in $all; do
    program plain -O1 $p & program tiny "-O1 -DBLOCK_BYTES=32768" $p & program strict -O1 $p & program hurried -O1 $p & wait
    program checked "-O1 -DCHECK_HEAP -DBLOCK_BYTES=65536" $p & program addresses "-O1 -g -fsanitize=address,undefined -DBLOCK_BYTES=65536" $p &
    program races "-O1 -g -fsanitize=thread" $p & wait
    $cc -fsanitize=thread "$tmp/$p.c" -O1 -g "$tmp/runtime-races-usual.o" -o "$tmp/$p-races-usual" -lpthread -lm -ldl || exit 1
done
for v in plain:10 tiny:3 strict:10 hurried:3 checked:1 addresses:1 races:1 races-usual:1; do
    for p in $all; do for cores in 1 2 3 16; do run $p ${v%:*} $cores ${v#*:} 600; done; done
    echo "smp: ${v%:*} done"
done
# Many more processes than processors: threads of the system stop anywhere, for milliseconds.
for p in $all; do
    for i in $(seq 40); do { TOWER_CORES=$((i % 5 + 2)) "$limited" 600 "$tmp/$p-strict" 1 >"$tmp/out.$i" 2>&1 && grep -q "^$p: done" "$tmp/out.$i" || echo $i; } & done >"$tmp/failures"
    wait
    [ ! -s "$tmp/failures" ] || { cp "$tmp/out.$(head -n 1 "$tmp/failures")" "$tmp/out"; fail "$p, 40 at once"; }
done
echo "smp: crowded done"

#@ mistakes long
# mistake NAME PROGRAM FLAGS CORES SCALE FILE SED: with this mistake, the program must fail, or hang, in one of 20 runs.
# no_mistake NAME PROGRAM FLAGS CORES SCALE: the same program, flags, cores, scale and time without any: 20 runs must be right, or what is found says nothing.
# It hangs if it has said nothing new for so many seconds, not if it takes long: on a machine with much else to do, waking.scm needs 100 times as long.
seconds=90
watched() {
    TOWER_CORES=$2 "$1/program" $3 >"$1/out" 2>&1 & pid=$!
    size=-1 quiet=0
    while kill -0 $pid 2>/dev/null; do
        sleep .1; now=$(wc -c <"$1/out")
        if [ $now != $size ]; then size=$now quiet=0; else quiet=$((quiet + 1)); fi
        [ $quiet -lt $((seconds * 10)) ] || { kill -9 $pid; wait $pid 2>/dev/null; return 124; }
    done
    wait $pid
}
right() { watched "$1" $2 $3; status=$?; [ $status = 0 ] && grep -q "^$4: done" "$1/out" && ! grep -q Sanitizer "$1/out"; }
why() { [ $status = 124 ] && echo "it hangs" || grep -v '^ok\|^===' "$1/out" | head -n 1 | cut -c1-160; }
try() {
    d=$tmp/$1; mkdir -p "$d"; cp -r "$root/runtime/c" "$d/c"; from=$tmp/$2.c
    if [ -n "$6" ]; then
        case $6 in *.scm) cp -r "$root/lib" "$d/lib"; file=$d/lib/$6 original=$root/lib/$6 ;; *) file=$d/c/$6 original=$root/runtime/c/$6 ;; esac
        sed -i "$7" "$file"
        if cmp -s "$file" "$original"; then echo "FAILED: cannot make the mistake $1"; return; fi
        case $6 in *.scm)
            compiler=tower-compiler; [ $(language $2) = --core ] || compiler=tower-r7rs
            from=$d/program.c; "$root/build/$compiler" "$here/$2.scm" --library "$d/lib/" -o "$from" || { echo "FAILED: the mistake $1 does not compile"; return; } ;;
        esac
    fi
    ${CC:-gcc} -std=gnu2x -w -I"$d/c" $3 "$from" "$d"/c/*.c -o "$d/program" -lpthread -lm -ldl || { echo "FAILED: the mistake $1 does not compile"; return; }
    for i in $(seq 20); do
        if ! right "$d" $4 $5 $2; then
            [ -n "$6" ] && echo "found the mistake $1 in run $i: $(why "$d")" || echo "FAILED: $1, without a mistake, run $i: $(why "$d")"
            return
        fi
    done
    [ -n "$6" ] && echo "FAILED: nothing finds the mistake $1" || echo "$1: right without a mistake"
}
mistake() {
    [ -z "$ONLY" ] || case " $ONLY " in *" $1 "*) ;; *) return ;; esac
    { try "$@" >"$tmp/said.$1" 2>&1; rm -rf "$tmp/$1"; } & said="$said $1" running=$((running + 1))
    [ $running -lt ${JOBS:-3} ] || finish
}
no_mistake() { mistake "$@"; }
finish() { wait; for n in $said; do cat "$tmp/said.$n"; failed=$((failed + $(grep -c '^FAILED' "$tmp/said.$n"))); done; said= running=0; }
running=0 said=
sources $all
races="-O1 -g -fsanitize=thread -DTICK=20000 $eager" strict="-O1 $eager" tiny="-O1 -DBLOCK_BYTES=32768 $eager" hurried="-O1 -DTICK=20000 $eager"
no_mistake waking-3 waking "$strict" 3 50; no_mistake waking-16 waking "$strict" 16 50; no_mistake waking-hurried waking "$hurried" 3 40
no_mistake parking-3 parking "$strict" 3 2; no_mistake parking-16 parking "$strict" 16 2; no_mistake parking-tiny parking "$tiny" 3 2
no_mistake parking-hurried parking "$hurried" 16 2; no_mistake parking-races parking "$races" 16 1; no_mistake objects-races objects "$races" 16 1; no_mistake histories-3 histories "$strict" 3 2
no_mistake states-16 states "$strict" 16 8; no_mistake control-3 control "$strict" 3 2; no_mistake timers-3 timers -O1 3 2
# A processor that adds a thread may see that all are busy, while the one that goes to sleep does not see the thread, if it looks before the thread is in the
# queue. That is what the fence in wake_somebody is for. To leave out the fence itself is a mistake that nothing here finds: on x86, in 300000 tries, the
# processor never did it by itself. So this does what the processor may do, with a microsecond in between: it shows that a wake-up lost there would be seen, no more.
mistake looks-too-early waking "$strict" 3 400 scheduler.c '/^SEGMENT(rt_readyX)/,/^}/{s/^    start_scheduler();/&  int early_ = __atomic_load_n(\&searching, 0) || __atomic_load_n(\&idle, 0); for (int i_ = 0; i_ < 30; i_++) __builtin_ia32_pause();/; s/^        wake_for_ours(&vm);/        if (early_) wake_for_ours(\&vm);/}'
mistake no-last-look waking "$strict" 3 50 scheduler.c 's/__atomic_load_n(&vm.ready, __ATOMIC_ACQUIRE) || some_wait();/__atomic_load_n(\&vm.ready, __ATOMIC_ACQUIRE) != NULL;/'
mistake nobody-woken waking "$strict" 3 50 scheduler.c 's/^        wake_for_ours(&vm);$/        ;/'
mistake last-searcher-silent waking "$strict" 16 50 scheduler.c 's/^    if (thread && !others) wake_for_ours(P);.*$//'
mistake silent-after-the-last-look waking "$hurried" 3 40 scheduler.c 's/if (thread && again && some_wait()) wake_for_ours(P);//'
mistake watchman-not-told parking "$strict" 3 2 scheduler.c 's/if (when < watch_until) wake_watchman();/;/'
# The queues.
mistake taken-twice parking "$strict" 16 2 scheduler.c 's/if (__atomic_compare_exchange_n(&q->head, &head, head + 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE))/if (__atomic_store_n(\&q->head, head + 1, __ATOMIC_RELEASE), 1)/'
# (Not in the list: to add a thread with a relaxed store of the tail. The thread sanitizer sees an order all the same, by way of the field `resume' of the thread,
# and x86 never does what it would allow. It takes a machine with another memory model.)
mistake ring-freed parking "$races" 16 1 scheduler.c 's/^    __atomic_store_n(&q->ring, larger, __ATOMIC_RELEASE);$/&  larger->older = r->older; free(r);/'
mistake shared-without-lock parking "$races" 16 1 scheduler.c '/^static void add_shared/,/^}/s/pthread_mutex_\(un\)*lock(&shared_lock);//'
mistake sleepers-without-lock parking "$races" 16 1 scheduler.c '/^SEGMENT(rt_sleep_until)/,/^}/s/pthread_mutex_\(un\)*lock(&idle_lock);//'
mistake sleepers-not-kept parking "$tiny" 3 2 scheduler.c 's/for (size_t i = 0; i < sleeper_count; i++) visit(&sleepers\[i\].thread);//'
mistake runs-while-leaving parking "$hurried" 16 2 scheduler.c 's/vm.leaving = ON_THE_WAY;/vm.leaving = 0;/; s/LET_GO(ON_THE_WAY);/vm.leaving = 0;/'
# Objects that others can see before they are complete.
mistake store-does-not-release objects "$races" 16 1 vm.h 's/^# define STORE(place, v)  __atomic_store_n(&(place), (v), __ATOMIC_RELEASE)/# define STORE(place, v)  __atomic_store_n(\&(place), (v), __ATOMIC_RELAXED)/'
mistake swap-does-not-release objects "$races" 16 1 vm.h 's/&old, new, 0, __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE/\&old, new, 0, __ATOMIC_RELAXED, __ATOMIC_RELAXED/'
mistake too-early timers -O1 3 2 system.c "s/RETURN(BOOL((sword)REPLAYED('c', clock_ns()) >= UNFIX(a1)));/RETURN(BOOL((sword)REPLAYED('c', clock_ns()) + 100000 >= UNFIX(a1)));/"
# The library.
mistake over-before-the-result parking "$strict" 16 2 threads.scm 's/^  (set-thread-result! t result)$//; s/^  (if (thread-more t) (%abandon-all! t)))        ; there may.*$/  (set-thread-result! t result) (if (thread-more t) (%abandon-all! t)))/'
mistake last-come-first-served histories "$strict" 3 2 threads.scm 's/^(define (%queue-add q x) .*$/(define (%queue-add q x) (cons (cons x (car q)) (cdr q)))/'
mistake sender-not-admitted parking "$strict" 3 2 threads.scm 's/(if sender (%admit-sender c))/#f/'
mistake some-not-notified parking "$strict" 3 2 threads.scm 's/(for-each %ready! (reverse (cdr state)))/#f/'
mistake unlocked-without-looking parking "$strict" 16 2 threads.scm "s/(if (not (and state (not (pair? state)) (%record-word-cas! m 1 state #f)))/(if (not (and state (not (pair? state)) (begin (set-mutex-state! m #f) #t)))/"
mistake waits-after-unlocking parking "$strict" 16 2 threads.scm 's/^          (begin (mutex-unlock! m) #t)$/          #t/; s/(leave-to! room) (enter me)))        ; to be/(mutex-unlock! m) (enter me)))        ; to be/'
mistake looks-only-once states "$strict" 16 8 threads.scm 's/^  (if (thread-more t) (%abandon-all! t)))        ; there may.*$/)/'
mistake ends-the-other-thread control "$strict" 3 2 threads.scm 's/(%end-thread (%thread) #t result)/(%end-thread t #t result)/'
mistake keeps-parameters control "$strict" 3 2 threads.scm 's/^                      (%set-dynamic! dynamic)$//'
finish
#@end

[ $failed = 0 ] && echo "smp: all tests passed"
exit $((failed > 0))
