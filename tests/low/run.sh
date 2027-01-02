#!/bin/sh
# Test low-level procedures (docs/LOWLEVEL.md): every operation, also with the heap
# checked and with sanitizers, the C code in several parts, `tower run', the REPL,
# the virtual machine in examples/, modules, and programs that must be refused.
#
#     run.sh            check
#     run.sh --accept   what the REPL and the example print now becomes the expected output
export TOWER_LANGUAGE=core              # of files without imports
here=$(cd "$(dirname "$0")" && pwd)
root=$here/../..
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM                  # with the line above: clean up then, too
failed=0
fail() { failed=$((failed + 1)); echo "FAILED: $1"; head -20 "$tmp/out"; }
expect() {                              # file: compare the output with it
    if [ "$accept" ]; then cp "$tmp/out" "$here/$1"
    else diff "$here/$1" "$tmp/out" >"$tmp/diff" || { cp "$tmp/diff" "$tmp/out"; fail "$1"; }; fi
}
[ "$1" = --accept ] && accept=1

# ---- Programs that work

export ASAN_OPTIONS=detect_leaks=0      # what is alive at the end is not released
export UBSAN_OPTIONS=halt_on_error=1
export TSAN_OPTIONS="suppressions=$here/../threads/tsan.supp"
timeout 120 "$root/bin/tower" -c "$here/operations.scm" -o "$tmp/operations.c" || exit 1
for flags in "-O2" "-O1 -DCHECK_HEAP -DBLOCK_BYTES=32768" "-O0" "-O1 -g -fsanitize=address,undefined" "-O1 -g -fsanitize=thread"; do
    case $QUICK$flags in yes-O2|-*) ;; *) continue ;; esac
    if [ "$flags" = -O2 ]; then OPT=-O2 "$root/bin/tower" "$tmp/operations.c" -o "$tmp/operations"     # from the store of objects, if it is there
    else ${CC:-gcc} -std=gnu2x -w -I"$root/runtime/c" $flags "$tmp/operations.c" "$root"/runtime/c/*.c -o "$tmp/operations" -lpthread -lm -ldl; fi &&
        timeout 120 "$tmp/operations" >"$tmp/out" 2>&1 || fail "operations, $flags"
done
timeout 120 "$root/bin/tower" run "$here/operations.scm" >"$tmp/out" 2>&1 || fail "tower run operations.scm"
[ "$QUICK" ] && exit $((failed > 0))    # in `make check': only this
# In several parts. With -O0 nothing is inlined: each part needs the external definitions.
{ echo "(export-library)"; cat "$here/operations.scm"; } >"$tmp/large.scm"
timeout 60 "$root/bin/tower" -c "$tmp/large.scm" -o "$tmp/large.c" >"$tmp/out" 2>&1 &&
    JOBS=2 OPT=-O0 timeout 300 "$root/bin/tower" "$tmp/large.c" -o "$tmp/large" >"$tmp/out" 2>&1 &&
    "$tmp/large" >"$tmp/out" 2>&1 || fail "operations in several parts"
grep -q '^#if IN_PART(' "$tmp/large.c" || fail "large.scm is compiled in one part"
# All parts with one command, as somebody would who has only the C files
timeout 300 ${CC:-gcc} -std=gnu2x -O0 -w -fno-math-errno -I"$root/runtime/c" "$tmp/large.c" "$root"/runtime/c/*.c -lpthread -lm -ldl -o "$tmp/large" >"$tmp/out" 2>&1 &&
    "$tmp/large" >"$tmp/out" 2>&1 || fail "all parts compiled at once"
echo "low: operations done"

timeout 600 "$root/bin/tower" "$root/examples/vm.scm" -o "$tmp/vm" >"$tmp/out" 2>&1 &&
    { "$tmp/vm" manual; "$tmp/vm" code; "$tmp/vm" 10000; } >"$tmp/out" 2>&1 || fail "vm.scm"
expect vm.expected
echo "low: example done"

# In modules: the whole program at once, each module by itself, and loaded into a running system.
export TOWER_CACHE="$tmp/cache"
mkdir "$TOWER_CACHE"
main="$here/modules/main.scm"
{ JOBS=2 OPT=-O0 timeout 300 "$root/bin/tower" --whole "$main" -o "$tmp/whole" && "$tmp/whole" &&
  JOBS=2 OPT=-O0 timeout 600 "$root/bin/tower" "$main" -o "$tmp/separate" 2>"$tmp/errors" && "$tmp/separate" &&
  timeout 120 "$root/bin/tower" run "$main"; } >"$tmp/out" 2>&1 || fail "modules"
expect modules.expected
echo "low: modules done"

# Not compared: messages of the C compiler (on stderr), times, backtraces, the numbers of variables.
(cd "$root" && timeout 120 bin/tower <tests/low/repl.in 2>/dev/null) |
    sed -e 's/ in [0-9]* ms$//' -e '/^  [0-9]* in /d' -e 's/[.][0-9][0-9][0-9][0-9]*//g' >"$tmp/out"
expect repl.expected
# The low-level procedures of the library are there from the start: nothing to compile.
echo '(list (string=? "a" "a") (string->symbol "b"))' | CC=false timeout 60 "$root/bin/tower" >"$tmp/out" 2>&1
grep -q '(#t b)' "$tmp/out" || fail "the REPL needs a C compiler"
echo "low: REPL done"

# ---- Programs that must be refused

number=0
refused() {                             # message; the program is on the standard input
    number=$((number + 1))
    cat >"$tmp/e.scm"
    timeout 60 "$root/bin/tower" run "$tmp/e.scm" >"$tmp/out" 2>&1 </dev/null
    status=$?
    [ $status = 65 ] && grep -qF -- "$1" "$tmp/out" || fail "error $number: status $status, expected 65 and: $1"
}

refused 'no such operation: (+ value word)' <<'X'
(define-primitive (f (x value)) value (+ x 1))
X
refused 'no such operation: (+ double word)' <<'X'
(define-primitive (f (x double)) double (+ x 1))
X
refused 'no such operation: (* wide word)' <<'X'
(define-primitive (f (x value)) value (word->fixnum (low-word (* (wide* 3 4) 5))))
X
refused 'no such operation: (load value)' <<'X'
(define-primitive (f (x value)) value (word->fixnum (load x)))
X
refused 'the result should be of type value not word' <<'X'
(define-primitive (f (x value)) value (value->word x))
X
refused 'set! changes the type of a variable' <<'X'
(define-primitive (f (x value)) value (let ((n 0)) (set! n x) (word->fixnum n)))
X
refused 'a loop variable changes its type' <<'X'
(define-primitive (f (x value)) value (let loop ((n 0)) (if (= n 0) (loop x) #t)))
X
refused 'always true, as only #f is false' <<'X'
(define-primitive (f (x word)) word (if x 1 2))
X
refused 'low-level procedures can only call operations on words and each other: (cons x x)' <<'X'
(define-primitive (f (x value)) value (cons x x))
X
refused 'low-level procedures can only call operations on words and each other: (g x)' <<'X'
(define (g x) x)
(define-primitive (f (x value)) value (g x))
X
refused 'a low-level procedure has only its own variables, not' <<'X'
(define limit 10)
(define-primitive (f (x value)) value limit)
X
refused 'words are only for low-level procedures' <<'X'
(define-primitive (f (x word)) word (+ x 1))
(print (f 1))
X
refused 'define-primitive' <<'X'
(define-primitive (f (x integer)) value #t)
X
refused 'define-primitive' <<'X'
(define-primitive (car (x value)) value x)
X
refused 'define-primitive' <<'X'
(define-primitive (f (x value)) value (lambda () x))
X
refused 'define-primitive' <<'X'
(define-primitive (f (x value)) value (define (g y) (if (< y 1) 0 (+ 1 (g (- y 1))))) (word->fixnum (* 2 (g (g 1)))))
X
refused 'low-level procedures can only call operations on words and each other: (twice x)' <<X
(use "$here/modules/bits.scm")
(define-primitive (f (x word)) word (twice x))
X
refused 'words are only for low-level procedures' <<X
(use "$here/modules/bits.scm")
(print (popcount 3))
X
refused 'words are only for low-level procedures' <<X
(use "$here/modules/bits.scm")
(print (map popcount '(3)))
X
refused 'e.scm:2: define-primitive: no such operation: (+ value word)' <<'X'

(define-primitive (f (x value)) value (+ x 1))
X
refused 'e.scm:2: define-primitive: no such operation: (+ word value)' <<'X'
(exact-numbers)
(define-primitive (f (x value)) value (word->fixnum (+ (fixnum->word x) #xFFFFFFFFFFFFFFFFFF)))
X
echo "low: $number errors done"

[ $failed = 0 ] && echo "low: all tests passed"
exit $((failed > 0))
