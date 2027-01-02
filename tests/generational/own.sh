#!/bin/sh
# What is only about the choice of the collector: that nothing gets mixed, that every way to run a program works, and that the objects that
# need it are marked.
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
tower=$root/bin/tower
export TOWER_LANGUAGE=core
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
cd "$tmp" || exit 1
failed=0
try() {                                 # status text command...
    status=$1 text=$2; shift 2
    timeout 600 "$@" >out 2>&1 </dev/null; got=$?
    [ $got = "$status" ] && { [ -z "$text" ] || grep -qF -- "$text" out; } && return
    failed=$((failed + 1)); echo "FAILED: $*: status $got, expected $status and: $text"; head -20 out
}

# ---- Every way to say it, and to run a program. A program with a module; it says itself what it is, by the statistics.
echo '(export twice changed) (define kept (list 1 2)) (define (changed x) (set-car! kept x) (car kept)) (define (twice x) (* 2 x))' >module.scm
echo '(use "module.scm") (define (make n) (if (= n 0) 0 (begin (changed (make-vector 100 n)) (make (- n 1))))) (make 200000) (print (twice 21) (vector-ref (changed (vector 5)) 0))' >main.scm
echo '(import (scheme base) (scheme write)) (let loop ((i 0) (l 0)) (if (< i 1000000) (loop (+ i 1) (list i)) (display l)))' >r7rs.scm
export TOWER_STATS=1
for how in "--gc=generational main.scm" "--gc=generational --whole main.scm" "main.scm --gc=generational" "--gc=generational r7rs.scm"; do
    try 0 "" "$tower" $how -o generational
    try 0 "generations: " ./generational
done
export TOWER_GC=generational
try 0 "" "$tower" main.scm -o generational
try 0 "generations: " ./generational
try 0 "" "$tower" --gc=copying main.scm -o copying
try 0 "425" ./copying
! grep -q generations: out || { failed=$((failed + 1)); echo "FAILED: --gc=copying"; }
unset TOWER_GC
for how in "--gc=generational run" "run --gc=generational" "debug --gc=generational" "profile --gc=generational" "--gc=generational --safe run"; do
    try 0 "generations: " "$tower" $how main.scm
    grep -q 425 out || { failed=$((failed + 1)); echo "FAILED: $how"; cat out; }
done
try 0 "generations: " "$tower" run --gc=generational r7rs.scm
echo '(define (f x) (list x 1)) ,compile
(f 2)' | "$tower" --gc=generational >out 2>&1; grep -q '(2 1)' out && grep -q 'compiled 1 procedure' out && grep -q generations: out || { failed=$((failed + 1)); echo "FAILED: the REPL"; cat out; }
unset TOWER_STATS
try 0 "GENERATIONAL 1" "$tower" --gc=generational -c main.scm
try 0 "" "$tower" --gc=generational -c main.scm -o main.c
try 0 "" "$tower" main.c -o from-c              # the C code says it
try 0 "425" ./from-c

# ---- A list that grows at its end while we go along it, and nobody holds its start; but a frame did, when the stack was captured. The rest of that
# piece of the stack is needed to the end: without_old_frames in heap.c drops the frame. A million elements with 100 bytes each do not fit into 40 MB.
cat >stream.scm <<'END'
(define (make-next n) (let ((v (make-vector 10 n))) (list n v)))
(define (next! s) (let ((new (make-next (+ (car s) 1)))) (set-cdr! (cdr s) new) new))
(define (follow s n) (if (= n 0) (car s) (follow (next! s) (- n 1))))
(define (deep n) (if (= n 0) (follow (make-next 0) 1000000) (+ 1 (deep (- n 1)))))
(print (deep 10))
END
try 0 "" "$tower" --gc=generational stream.scm -o stream
try 0 1000010 env TOWER_MEMORY=40 TOWER_CORES=1 ./stream

# ---- What is refused
try 64 "copying or generational, not fast" "$tower" --gc=fast main.scm
try 64 "TOWER_GC is fast" env TOWER_GC=fast "$tower" main.scm
try 64 "only with the copying collector" "$tower" --gc=generational record main.scm
try 64 "only with the copying collector" "$tower" --gc=generational explore main.scm
# A running program that loads code for the other one
try 65 "undefined symbol: card_of_generational_collector" env TOWER_GC=generational "$root/build/tower-compiler" --library "$root/lib/" --run main.scm
try 65 "another garbage collector" env TOWER_GC= "$root/build/tower-compiler-generational" --library "$root/lib/" --run main.scm
# The linker, without bin/tower, in both directions: C without marks would run with the generational runtime, and lose objects now and then.
# Modules, too: their program would do nothing. And what fits is accepted, so that we do not see just any mistake.
refuses() {                             # text file.c... : it says that, and makes no program
    text=$1; shift
    rm -f mixed
    if gcc -std=gnu2x -w -I"$root/runtime/c" "$@" -o mixed -lm -lpthread -ldl >out 2>&1 || ! grep -qF -- "$text" out; then
        failed=$((failed + 1)); echo "FAILED: linked, or without the words $text: $*"; head -20 out
    fi
}
try 0 "" env TOWER_GC= "$tower" -c main.scm -o plain.c
printf '#include "vm.h"\nLINKED_MODULES(0);\n' >modules.c
refuses "undefined reference to \`f__main'" main.c "$root/build/runtime.a"
refuses "undefined reference to \`f__main_generational'" plain.c "$root/build/runtime-generational.a"
refuses "multiple definition of \`linked_modules'" main.c modules.c "$root/build/runtime-generational.a"
try 0 "" gcc -std=gnu2x -w -I"$root/runtime/c" main.c "$root/build/runtime-generational.a" -o fits -lm -lpthread -ldl
try 0 "generations: " env TOWER_STATS=1 ./fits

[ $failed = 0 ] && echo "the choice of the collector: ok"
exit $failed
