#!/bin/sh
# TOWER_STORE=directory (see bin/tower), as make uses it: the objects of parts that are kept give the same executable
# as a build from nothing, after an edit, after undoing it, and with other options; and gcc runs only for the parts that differ, also
# in a program with another name, and for modules and what is compiled separately (src/run.scm).
#
#     parts.sh [tree]       ../compiler/fuzz/planted.py gives the tree, with a bug
export TOWER_LANGUAGE=core              # of files without imports
own=$(cd "$(dirname "$0")/../.." && pwd); root=$(cd "${1:-$own}" && pwd)
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM                  # with the line above: clean up then, too
cd "$tmp" || exit 1
failed=0
fail() { failed=$((failed + 1)); echo "FAILED: $1"; }

mkdir bin; real=$(command -v "${CC:-gcc}")
cat >bin/gcc <<END
#!/bin/sh
case "\$*" in *" -c "*) echo part >>"\$COUNT" ;; esac
PATH="$PATH" exec "$real" "\$@"          # its own PATH: ccache looks for gcc there, and must not find us
END
chmod +x bin/gcc; unset CC                # found by name: a new CC would be a reason to compile the library
export PATH="$tmp/bin:$PATH" COUNT="$tmp/count" OPT=-O0 JOBS=2
for o in -O0 -O1; do OPT=$o "$root/bin/tower" --archive plain >/dev/null || exit 1; done       # the library, with make's store: that is not what we test
unset TOWER_STORE TOWER_CACHE
build() { "$root/bin/tower" "$1.c" -o "$2"; }                              # a C file, an executable
again() { : >count; TOWER_STORE=$tmp/kept build "$1" "$2"; }

cat >old.scm <<'END'
(define (squares l) (map (lambda (x) (* x x)) l))
(print "squares:" (squares (list 1 2 3)))
END
sed 's/^(print/;; Lines move, and so do places in the data.\n(define (cubes l) (map (lambda (x) (* x x x)) l))\n(print (cubes (list 4 5)) "a new string" (quote new-symbol))\n&/' old.scm >new.scm
mkdir a b c
"$root/bin/tower" --whole -c old.scm -o a/p.c && "$root/bin/tower" --whole -c new.scm -o b/p.c || fail "does not compile"
build a/p old; build b/p new; OPT=-O1 build a/p optimized
[ "$(./new | head -n 1)" = '(64 125)a new stringnew-symbol' ] || fail "the program is wrong"

again a/p out; parts=$(wc -l <count)                     # with the runtime, if make has not made that yet
cmp old out || fail "from nothing"
[ "$parts" = "$(ls kept | wc -l)" ] && [ "$parts" -gt 4 ] || fail "$parts parts, but $(ls kept | wc -l) are kept"
again a/p out; cmp old out || fail "the same again"
[ ! -s count ] || fail "the same again, and gcc runs $(wc -l <count) times"
sed '1s/PARTS=/&1/' a/p.c >c/other.c; again c/other out     # the number of parts is no reason to compile the others again
cmp a/p.c c/other.c >/dev/null && fail "the first line does not say how many parts there are"
[ ! -s count ] || fail "another number of parts and another name, and gcc runs $(wc -l <count) times"; cmp old out || fail "another name"
again b/p out; cmp new out || fail "after an edit"
[ "$(wc -l <count)" -le 3 ] || fail "after an edit, $(wc -l <count) of $parts parts are compiled"
again a/p out; cmp old out || fail "after undoing it"
[ ! -s count ] || fail "after undoing it, and gcc runs $(wc -l <count) times"
OPT=-O1 again a/p out; cmp optimized out || fail "with another option"
echo 1 >broken; for f in kept/*; do cp broken "$f"; done; ( again a/p out ) >/dev/null 2>&1 && fail "objects are not taken from there"     # or else this test says nothing

# All of the headers that generated C can include are in the names of the objects: these four, see set_key in bin/tower, and compile-object
printf '#include "vm.h"\n#include "hostcall.h"\n' | gcc -std=gnu23 -MM -I"$root/runtime/c" -x c - | tr -s ' \\' '\n' | sed -n 's|.*/runtime/c/||p' | sort -u >headers
[ "$(tr '\n' ' ' <headers)" = "$(printf 'host.h\nhostcall.h\nvm.h\nword.h\n' | sort | tr '\n' ' ')" ] || { fail "other headers:"; cat headers; }

# Host code: kept too, but not if it includes a file of somebody else, or can tell when it is compiled
answer() { : >count; TOWER_STORE=$tmp/host "$root/bin/tower" --whole "$1.scm" -o answer -I"$tmp" && [ "$(./answer)" = "$2" ] || fail "host code: $1"; }
echo '(define-host (f) int (c "40 + 2")) (print (f))' >plain.scm; answer plain 42; answer plain 42
[ ! -s count ] || fail "host code again, and gcc runs $(wc -l <count) times"
echo '(host-declare (c "#include \"answer.h\"")) (define-host (f) int (c "ANSWER + 0")) (print (f))' >header.scm
echo '#define ANSWER 41' >answer.h; answer header 41; echo '#define ANSWER 42' >answer.h; answer header 42
echo '(host-declare (c "#if __has_include(\"new.h\")\n#define ANSWER 2\n#else\n#define ANSWER 1\n#endif")) (define-host (f) int (c "ANSWER + 0")) (print (f))' >maybe.scm
answer maybe 1; : >new.h; answer maybe 2
export TOWER_STORE=$tmp/unkept          # a program with warnings is compiled each time; but its parts are there
echo '(define (f) (nosuch)) (print 1)' >warned.scm; "$root/bin/tower" run warned.scm >/dev/null 2>&1; : >count; "$root/bin/tower" run warned.scm 2>&1 | grep -q nosuch || fail "no warning"
[ ! -s count ] || fail "a program with warnings again, and gcc runs $(wc -l <count) times"

# Separately compiled: two programs with the same module, in two directories, with other names
export TOWER_STORE=$tmp/modules
mkdir d e; echo '(export f) (define (f x) (list x "one"))' >d/m.scm; cp d/m.scm e/n.scm
echo '(use "m.scm") (print (f 1))' >d/main.scm; echo '(use "n.scm") (print (f 1))' >e/other.scm
"$root/bin/tower" d/main.scm -o first && : >count && rm -r d/.tower && "$root/bin/tower" d/main.scm -o second && cmp first second || fail "separately compiled"
[ ! -s count ] || fail "separately compiled again, and gcc runs $(wc -l <count) times"
OPT=-O1 "$root/bin/tower" d/main.scm -o other && [ -s count ] || fail "separately compiled with another option, and gcc does not run"
"$root/bin/tower" e/other.scm -o third && [ "$(./third)" = "$(./first)" ] || fail "another program"
"$own/tools/prune" "$TOWER_STORE" 0; [ -z "$(ls "$TOWER_STORE")" ] || fail "tools/prune leaves something"

[ $failed = 0 ] && echo "command line: parts that are kept ok"
exit $failed
