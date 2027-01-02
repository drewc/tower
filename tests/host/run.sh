#!/bin/sh
# Test the host interface: programs that must work, on 1, 3 and all cores, with
# tiny blocks and the heap checked at each collection, and with sanitizers; then
# programs that must be refused by the compiler, or stopped by the runtime.
#
#     run.sh            check
#     run.sh --accept   what the REPL prints now becomes the expected output
export TOWER_LANGUAGE=core              # of files without imports
here=$(cd "$(dirname "$0")" && pwd)
root=$here/../..
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM                  # with the line above: clean up then, too
failed=0
fail() {                                # what ../limited-run says comes last
    failed=$((failed + 1)); echo "FAILED: $1"
    sed '/^limited-run:/,$d' "$tmp/out" | head -20; sed -n '/^limited-run:/,$p' "$tmp/out"
}

# ---- Programs that work

variant() {                             # name flags
    ${CC:-gcc} -std=gnu2x -w -I"$root/runtime/c" $2 "$tmp/$program.c" "$root"/runtime/c/*.c -o "$tmp/$1" -lpthread -lm -ldl
}
export TSAN_OPTIONS="suppressions=$here/../threads/tsan.supp"
export ASAN_OPTIONS=detect_leaks=0      # what is alive at the end is not released
export UBSAN_OPTIONS=halt_on_error=1
programs="types callbacks threads" variants="plain checked addresses races"
[ "$QUICK" ] && programs="types callbacks" variants=plain
for program in $programs; do
    timeout 600 "$root/bin/tower" -c "$here/$program.scm" -o "$tmp/$program.c" || exit 1
    rm -f "$tmp/plain" "$tmp/checked" "$tmp/addresses" "$tmp/races"
    OPT=-O2 "$root/bin/tower" "$tmp/$program.c" -o "$tmp/plain" &       # from the store of objects, if it is there; the others are for one gcc
    [ "$QUICK" ] || variant checked "-O1 -DCHECK_HEAP -DBLOCK_BYTES=32768" &
    [ "$QUICK" ] || variant addresses "-O1 -g -fsanitize=address,undefined" &
    [ "$QUICK" ] || variant races "-O1 -g -fsanitize=thread" &
    wait
    for v in $variants; do
        for cores in 1 3 ""; do
            TOWER_CORES=$cores "$here/../limited-run" 120 "$tmp/$v" >"$tmp/out" 2>&1 </dev/null || fail "$program, $v, cores: ${cores:-all}"
        done
    done
    echo "host: $program done"
done

[ "$QUICK" ] && exit $((failed > 0))    # in `make check': only this

# The C code in several parts.
JOBS=2 timeout 600 "$root/bin/tower" --whole "$here/parts.scm" -o "$tmp/parts" >"$tmp/out" 2>&1 && "$tmp/parts" >"$tmp/out" 2>&1 || fail "parts"
timeout 600 "$root/bin/tower" -c "$here/parts.scm" -o "$tmp/parts.c" && grep -q '^#if IN_PART(' "$tmp/parts.c" || fail "parts.scm is compiled in one part"

# The examples.
example() { timeout 600 "$root/bin/tower" "$root/examples/$1.scm" -o "$tmp/$1" >"$tmp/out" 2>&1; }
example sort && printf 'pear\nfig\napple\n' | "$tmp/sort" | tr '\n' ' ' >"$tmp/out" && grep -q '^apple fig pear $' "$tmp/out" || fail "sort.scm"
example http || fail "http.scm"
if command -v python3 >/dev/null; then
    "$tmp/http" 0 1 >"$tmp/address" 2>&1 & server=$!
    timeout 60 python3 "$here/http-clients.py" "$tmp/address" >"$tmp/out" 2>&1 || fail "http.scm, clients"
    kill $server
fi
if [ -f /usr/include/zlib.h ]; then
    example gzip && "$tmp/gzip" <"$here/types.scm" | gunzip | cmp - "$here/types.scm" >"$tmp/out" 2>&1 || fail "gzip.scm"
fi
echo "host: examples done"

# In the REPL. Messages of the C compiler (on stderr) and times are not compared.
(cd "$root" && timeout 600 bin/tower <tests/host/repl.in 2>/dev/null) | sed 's/ in [0-9]* ms$//' >"$tmp/out"
if [ "$1" = --accept ]; then cp "$tmp/out" "$here/repl.expected"
else diff "$here/repl.expected" "$tmp/out" >"$tmp/diff" || { cp "$tmp/diff" "$tmp/out"; fail "repl.in"; }; fi
echo "host: REPL done"

# ---- Errors

# Run the program on the standard input, compare status and message.
number=0
try() {                                 # status message
    number=$((number + 1))
    { cat; echo; echo '(write-string "It reached the end.")'; } > "$tmp/e.scm"
    timeout 600 "$root/bin/tower" run "$tmp/e.scm" >"$tmp/out" 2>&1 </dev/null
    status=$?
    [ $status = "$1" ] && grep -qF -- "$2" "$tmp/out" && ! grep -q '^It reached' "$tmp/out" ||
        fail "error $number: status $status, expected $1 and: $2"
}
stops() { try "$1" "$2"; }              # status message
refused() { try 65 "$1"; }              # message; the status of all mistakes found by the compiler

. "$here/errors.sh"
echo "host: $number errors done"

[ $failed = 0 ] && echo "host: all tests passed"
exit $((failed > 0))
