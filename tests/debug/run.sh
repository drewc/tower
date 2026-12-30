#!/bin/sh
# Backtraces, descriptions and the REPL: compare what they print with *.expected.
#
#     run.sh            check; its parts: ../part debug
#     run.sh --accept   the current output becomes the expected one
export TOWER_LANGUAGE=core              # of files without imports
cd "$(dirname "$0")/../.." || exit 1
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM                  # with the line above: clean up then, too
failures=0

check() {   # name; compares $tmp/name with the expected output, without line numbers of the library
    sed -i -E 's/(lib\/[a-z0-9\/]*\.scm):[0-9]+/\1:N/g' "$tmp/$1"
    if [ "$accept" ]; then cp "$tmp/$1" "tests/debug/$1.expected"
    elif diff "tests/debug/$1.expected" "$tmp/$1"; then echo "$1: ok"
    else echo "$1: FAILED"; failures=1; fi
}
[ "$1" = --accept ] && accept=1

#@ programs
for name in backtrace inlined captured names deadlock entered; do
    bin/tower tests/debug/$name.scm -o "$tmp/program" || exit 1
    timeout 120 "$tmp/program" > "$tmp/$name" 2>&1
    check $name
done
# Too much memory, in a program and in the REPL. (How deep it was does not matter.)
bin/tower tests/debug/memory.scm -o "$tmp/program" || exit 1
TOWER_MEMORY=400 timeout 120 "$tmp/program" 2>&1 | sed -E 's/n = -?[0-9.]+/n = N/' > "$tmp/memory"
check memory
TOWER_MEMORY=400 timeout 120 build/tower-compiler --repl < tests/debug/memory.in 2>&1 | sed -E 's/n = -?[0-9.]+/n = N/' > "$tmp/memory-repl"
check memory-repl
LIMITS="72 280" LIMITS_ALONE=340 tests/debug/limits.sh || failures=1
#@ limits long
# Eleven seconds for ten limits. What only the others find: a mistake of the collector that depends on how much there is left
tests/debug/limits.sh || failures=1
#@ run
# also when run without making an executable; it is known by a path, here
timeout 120 bin/tower run tests/debug/run.scm one "two words" > "$tmp/run" 2>&1; echo "status $?" >> "$tmp/run"
check run
# ... and in the debugger
for name in debug interrupt; do
    timeout 120 bin/tower debug tests/debug/$name.scm < tests/debug/$name.in > "$tmp/$name" 2>&1; echo "status $?" >> "$tmp/$name"
    check $name
done
#@ profiler
# The profiler: which procedures and lines take more than a tenth of the time?
timeout 120 bin/tower profile tests/debug/profile.scm 2>&1 |
    awk '/%/ { if ($1 + 0 > 7) print "own", $3, $4; else if ($2 + 0 > 9) print "all", $3, $4 }' | LC_ALL=C sort > "$tmp/profile"
check profile
# The same as stacks. Are all well-formed? Two of the lines, compared: one has three times as much work, and some 250 samples show between 2.5 and 4 times:
timeout 120 bin/tower profile -o "$tmp/stacks" tests/debug/profile.scm > /dev/null 2>&1
awk '!/^[^ ;]+( \([^ ;]*\))?(;[^ ;]+( \([^ ;]*\))?)* [0-9]+$/ { print "bad: " $0 }
     /profile.scm:16\);work / { first += $NF } /profile.scm:17\);work / { second += $NF }
     END { print (second > 0 && first > 1.5 * second && first < 6 * second) ? "good" : first " " second }' "$tmp/stacks" > "$tmp/profile-stacks"
check profile-stacks
# ... and in the REPL, where we look at the inner procedure and its first call
timeout 120 build/tower-compiler --repl < tests/debug/profile-repl.in 2>&1 |
    awk '/%/ { if ($2 + 0 > 90 && /fib|typed:4/) print "most", $3, $4; next } { gsub(/[0-9]+ samples?/, "N samples"); sub(/ in [0-9]* ms$/, ""); print }' > "$tmp/profile-repl"
check profile-repl
#@ repl
timeout 120 build/tower-compiler --repl < tests/debug/repl.in > "$tmp/repl" 2>&1
check repl
# Mistakes in what is typed; short forms of things of the library
timeout 120 build/tower-compiler --repl < tests/debug/mistakes.in > "$tmp/mistakes" 2>&1
# files to load first, of which one does not exist and one fails
for compiler in tower-compiler tower-r7rs; do
    timeout 120 build/$compiler --repl nosuch.scm tests/debug/loaded.scm < tests/debug/loaded.in 2>&1; echo "status $?"
done > "$tmp/loaded"
check loaded
check mistakes
if command -v python3 > /dev/null; then
    TOWER_EDITOR=no timeout 120 python3 tests/debug/control-c.py build/tower-compiler --repl > "$tmp/control-c" 2>&1
    check control-c
fi
# The variables of interpreted procedures, wherever the error is; tail calls stay proper
timeout 120 build/tower-compiler --repl < tests/debug/evaluated.in > "$tmp/evaluated" 2>&1
check evaluated
# Traces and advice; also of native code, in the debugger
timeout 120 build/tower-compiler --repl < tests/debug/trace.in 2>&1 | sed 's/ in [0-9]* ms$//' > "$tmp/trace"
check trace
timeout 120 bin/tower debug -t mean -t sum tests/debug/debug.scm < tests/debug/trace-native.in > "$tmp/trace-native" 2>&1
check trace-native
#@ breakpoints
# Breakpoints, going on step by step
timeout 120 build/tower-compiler --repl < tests/debug/break.in > "$tmp/break" 2>&1
check break
timeout 120 bin/tower debug -b mean -b debug.scm:4 tests/debug/debug.scm < tests/debug/break-native.in > "$tmp/break-native" 2>&1
check break-native
# Threads stop too, one after the other; at the end of the input, they and the program end.
timeout 120 bin/tower debug -b triple tests/debug/threads.scm < tests/debug/threads.in > "$tmp/threads" 2>&1
echo "exit status $?" >> "$tmp/threads"
check threads
# An error in a thread of parallel-map: where it was. It is not reported if it is handled.
timeout 120 bin/tower run tests/debug/threads.scm > "$tmp/threads-native" 2>&1
check threads-native
#@ modules
# All that with modules: compiled separately, in the REPL; from source, in the debugger. The
# profiler shows their lines in both.
cp -r tests/debug/modules "$tmp/program-modules"
here=$PWD
(cd "$tmp/program-modules" && timeout 120 "$here/bin/tower" < "$here/tests/debug/modules.in") > "$tmp/modules" 2>&1
check modules
(cd "$tmp/program-modules" && timeout 120 "$here/bin/tower" debug -b shapes.scm:14 -t shapes#side main.scm < "$here/tests/debug/modules-native.in") > "$tmp/modules-native" 2>&1
check modules-native
(cd "$tmp/program-modules" && timeout 120 "$here/bin/tower" profile main.scm long 2>&1) |
    awk '/%/ { if ($2 + 0 > 9) print $3, $4 }' | LC_ALL=C sort > "$tmp/modules-profile"
check modules-profile
#@ native
# Deadlocks, threads that are interrupted, errors one cannot return to
timeout 120 build/tower-compiler --repl < tests/debug/waiting.in > "$tmp/waiting" 2>&1; echo "status $?" >> "$tmp/waiting"
check waiting
timeout 120 bin/tower < tests/debug/native.in 2>&1 | sed 's/ in [0-9]* ms$//' > "$tmp/native"
check native
# Compiling some procedures only, (time e), machine code: of that only whether it is there
for language in --core --tower; do
    timeout 120 bin/tower $language < tests/debug/commands.in 2>&1 |
        sed -E 's/ in [0-9]+ ms$//; s/^    .*(real time|cpu time|no collections|bytes allocated|page faults| per run).*/    N \1/; /^ +[0-9a-f]+:\t/d; /^\t\t\t[0-9a-f]+: R_/d; /^$/d; s/^[> ]*[0-9a-f]{16} /machine code: /' | uniq |
        awk 'function flush(  i, j, t) { for (i = 2; i <= n; i++) for (j = i; j > 1 && l[j] < l[j - 1]; j--) { t = l[j]; l[j] = l[j - 1]; l[j - 1] = t }
                                       for (i = 1; i <= n; i++) print l[i]; n = 0 }
             /^machine code: / { l[++n] = $0; next } { flush(); print } END { flush() }'    # C compilers lay out functions in other orders
done > "$tmp/commands"
check commands
#@ editor
if command -v python3 > /dev/null; then timeout 120 python3 tests/debug/editor.py || failures=1; timeout 120 python3 tests/debug/reload.py && echo "reload: ok" || { echo "reload: FAILED"; failures=1; }; fi
# without the numbers of variables in the IR, which change with the library
timeout 120 bin/tower < tests/debug/compiled.in 2>&1 | sed -E 's/([a-z?])\.[0-9]+/\1/g' > "$tmp/compiled"
check compiled
#@ r7rs
# R7RS programs; (stack) is a library of the program, found next to it, or where we are.
OPT=-O1 timeout 120 bin/tower debug -t report tests/debug/r7rs-debug.scm < tests/debug/r7rs-debug.in > "$tmp/r7rs-debug" 2>&1; echo "status $?" >> "$tmp/r7rs-debug"
check r7rs-debug
OPT=-O1 timeout 120 bin/tower debug tests/debug/redefined.scm < tests/debug/redefined.in > "$tmp/redefined" 2>&1; echo "status $?" >> "$tmp/redefined"
check redefined
OPT=-O1 timeout 120 bin/tower debug -b report tests/debug/r7rs-step.scm < tests/debug/r7rs-step.in > "$tmp/r7rs-step" 2>&1; echo "status $?" >> "$tmp/r7rs-step"
check r7rs-step
(cd tests/debug && timeout 120 ../../bin/tower --tower < r7rs-repl.in; echo "status $?") 2>&1 | sed 's/ in [0-9]* ms$//' > "$tmp/r7rs-repl"
check r7rs-repl
#@end
[ $failures = 0 ] && echo "debugging: all tests passed"
exit $failures
