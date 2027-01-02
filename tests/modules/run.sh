#!/bin/sh
# Test modules (docs/MODULES.md): programs in several files, compiled at once and
# separately, run, and used in the REPL; what is compiled again after a change; that
# output is reproducible; mistakes; several compilers at the same time.
#
#     run.sh            check
#     run.sh --accept   the current output becomes the expected one
export TOWER_LANGUAGE=core              # of files without imports
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
tower=$root/bin/tower
tmp=$(mktemp -d) || exit 1
trap 'chmod -R u+w "$tmp"; rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM                  # with the line above: clean up then, too
unset TOWER_CACHE
[ "$TOWER_GC" = generational ] && modules=.tower/generational/core || modules=.tower/core      # where compiled modules are: `variant' in src/run.scm
# With another C compiler than gcc they are in a directory of its options below that one: ask where.
base=$modules
mkdir "$tmp/where" && cd "$tmp/where" && echo '(export a) (define a 1)' >a.scm && echo '(use "a.scm")' >main.scm && "$tower" run main.scm >/dev/null 2>&1 &&
    modules=$(dirname "$(find .tower -name a.interface)")
cd "$tmp"
failed=0
fail() { failed=$((failed + 1)); echo "FAILED: $1"; }

check() {   # name; compares $tmp/out with the expected output
    if [ "$accept" ]; then cp "$tmp/out" "$here/$1.expected"
    elif diff "$here/$1.expected" "$tmp/out"; then echo "modules: $1 ok"
    else fail "$1"; fi
}
kept() { touch before; sleep 0.02; "$@" >/dev/null 2>&1; [ -z "$(find . -name '*.so' -newer before -o -name '*.o' -newer before)" ]; }
expect() {  # what expected-output command...
    what=$1 expected=$2; shift 2; got=$("$@" 2>&1) && [ "$got" = "$expected" ] || fail "$what: $got instead of $expected"
}
both() { "$tower" -s "$@" -o p && ./p; }
[ "$1" = --accept ] && accept=1

for d in all trace host exact borrowed names mentions moved repl; do cp -r "$here/$d" "$tmp/$d"; done
rm -rf "$tmp"/*/.tower

#@ three-modes long
# ---- The same in the three modes

# Only the frame of check-node has its line or not: it is inlined, and separately compiled, what other modules
# know of it does not contain the line (`file-only' in src/modules.scm).
without_line() { sed -i 's/^\(  [0-9]* in check-node (check.scm\):4)$/\1)/' "$1"; }
# With --whole, the compiler also inlines across modules what is called in tail position: then its frame is a part of its caller's, and the backtrace of
# `trace' names both (docs/PIPELINE.md). So the frames of depth, which calls fold-tree in tail position, are there only then.
without_tail_calls() {
    sed -i -e '/^  [0-9]* in depth (tree.scm:8)$/d' -e '/^  4 in fold-tree (tree.scm:6)$/d' -e 's/^  [0-9]* in depth-of/  4 in depth-of/' -e 's/^  [0-9]* in %main$/  5 in %main/' "$1"
}

for d in all trace host exact borrowed names mentions moved; do
    cd "$tmp/$d"
    "$tower" --whole main.scm -o whole >"$tmp/out" 2>&1 && ./whole one "two words" >"$tmp/out" 2>&1; echo "status $?" >>"$tmp/out"
    without_line "$tmp/out"; [ $d = trace ] && without_tail_calls "$tmp/out"
    check $d
    "$tower" run main.scm one "two words" >run.out 2>&1; echo "status $?" >>run.out
    without_line run.out
    cmp run.out "$tmp/out" || fail "tower run, $d"
    "$tower" -s main.scm -o separate 2>"$tmp/log" && ./separate one "two words" >separate.out 2>&1; echo "status $?" >>separate.out
    without_line separate.out
    cmp separate.out "$tmp/out" || { fail "tower -s, $d"; cat "$tmp/log"; }
done

# What a module, or an R7RS library, does at top level when it starts (set!, vector-set!, a table): the same in all
# four, also if nobody else assigns or mentions the variable.
cp -r "$here/effects" "$tmp/effects"; cd "$tmp/effects"
for p in main r7rs; do
    r7rs=; [ $p = r7rs ] && r7rs=--tower
    "$tower" run $p.scm >run.out 2>&1
    "$tower" -s $p.scm -o separate >separate.out 2>&1 && ./separate >separate.out 2>&1
    "$tower" --whole $p.scm -o whole >whole.out 2>&1 && ./whole >whole.out 2>&1
    "$tower" $r7rs <$p.scm 2>&1 | grep -o '(assigned.*(hook 1))' >repl.out
    for how in run separate whole repl; do
        [ "$(cat $how.out)" = "(assigned assigned #(0 stored 0) ((more) 1) (hook 1))" ] || { fail "effects, $p, $how"; cat $how.out; }
    done
done

# Partial evaluation (docs/SPECIALIZE.md): in one file it is the same as always, and --explain says so
cd "$tmp"
cat >known.scm <<'END'
(define (power n x) (if (= n 0) 1 (* x (power (- n 1) x))))
(define cube (specialize power 3))
(print (cube 5))
END
"$tower" -s known.scm -o known --explain >out 2>&1; ./known >>out
sed 1d out | tr '\n' ' ' | grep -qF '(define (cube x) (* x (* x (* x 1)))) 125' || { fail "tower -s --explain"; cat out; }

# The library's procedures are called directly, in all three languages: `library-procedures` in src/compile.scm
echo "(print (list-tail '(1 2 3) 2))" >direct.scm
echo "(exact-numbers) (print (gcd 12 18))" >direct-exact.scm
echo "(import (scheme base) (scheme write)) (write (assoc 2 '((1 . 2) (2 . 3))))" >direct-r7rs.scm
for t in direct:list_tail direct-exact:_gcd direct-r7rs:r7__assoc__clause1; do
    "$tower" ${t%:*}.scm -o direct && ./direct >/dev/null && objdump -d direct |
        awk -v f="<f_${t#*:}>" '/^[0-9a-f]+ </ { main = $2 ~ "^<f__main" } main && $NF == f { found = 1 } END { exit !found }' ||
        fail "a direct call, ${t%:*}"
done

#@ repl
# ---- The REPL: redefinitions, changed files

cd "$tmp/repl" && "$tower" <repl.in 2>&1 | sed -E 's/ in [0-9]* ms$//; /^  [0-9]* in .*\(src\//d; s/((src|lib)\/[a-z0-9\/]*\.scm):[0-9]+/\1:N/g' >"$tmp/out"
check repl
cd "$tmp/borrowed" && "$tower" <repl.in 2>&1 | sed 's/ in [0-9]* ms$//' >"$tmp/out"
check exact-repl
cd "$tmp/names" && "$tower" <repl.in 2>&1 | sed 's/ in [0-9]* ms$//' >"$tmp/out"
check names-repl
cd "$tmp/mentions" && "$tower" <repl.in 2>&1 | sed 's/ in [0-9]* ms$//' >"$tmp/out"
check mentions-repl

#@ same-bytes
# ---- The same bytes in another directory, in another order, with other things there

(cd "$tmp/all" && "$tower" run main.scm >/dev/null 2>&1)
mkdir -p "$tmp/other/place" && cp -r "$here/all" "$tmp/other/place/all" && cd "$tmp/other/place/all" && rm -rf .tower
for f in shapes facade counter macros; do
    echo "(use \"$f.scm\")" >one.scm; "$tower" run one.scm >/dev/null 2>&1 || fail "$f alone"
done
"$tower" run main.scm >/dev/null 2>&1; rm -r $modules/one.*
for f in $(find . -path "*/.tower/*" -type f); do cmp "$f" "$tmp/all/$f" || fail "not reproducible: $f"; done
echo "modules: reproducible"

#@ again
# ---- What is compiled again

mkdir "$tmp/again" && cd "$tmp/again"
echo '(use "b.scm") (use "c.scm") (use "t.scm") (print (b 1) " " (c 1) " " (big 1) " " (text))' >main.scm
echo '(export a big) (include "part.scm") (define (a x) (+ x 1))' >a.scm
echo '(define (big x) (if (> x 100) (big (- x 1)) (list x x)))' >part.scm
echo '(use "a.scm") (export b) (define (b x) (a (a x)))' >b.scm
mkdir texts; echo one >texts/t.txt
echo '(export text) (define (text) (string-trim (include-string "texts/t.txt")))' >t.scm
echo '(use "a.scm") (export c big) (define (c x) (list (big x)))' >c.scm
as_from_nothing() {     # is all C what it would be if nothing had been compiled before?
    cp -r . ../nothing; rm -r ../nothing/.tower
    (cd ../nothing && "$tower" run main.scm >/dev/null 2>&1; for f in $modules/*.c; do cmp "$f" "../again/$f"; done); rm -r ../nothing
}
compiled() {   # what; runs main.scm and shows what has been compiled
    touch "$tmp/before"; sleep 0.02
    result=$("$tower" run main.scm 2>&1)
    echo "$1: $result; compiled:" $(find $base -name '*.parts' -prune -o \( -name '*.o' -o -name '*.run' \) -newer "$tmp/before" -print | sed 's/.*\///; s/\.[a-z]*$//' | sort)
}
{
    compiled "at first"
    compiled "nothing changed"
    touch a.scm;                                                           compiled "touched"
    sed -i 's/(define (a x)/ ( define  (a x) #| " |#/; $a ;; more' a.scm;  compiled "comments and blanks"
    sed -i '1i\\' a.scm;                                                   compiled "all one line further down"
    echo '(define (big x) (if (> x 100) (big (- x 1)) (list x 2)))' >part.scm;  compiled "a larger procedure, in an included file"
    sed -i 's/(+ x 1)/(+ x 10)/' a.scm;                                    compiled "a small procedure"; as_from_nothing
    sed -i 's/(a (a x))/(a x)/' b.scm;                                     compiled "b"
    echo "one ; more" >texts/t.txt;                                        compiled "an included text, after a semicolon"
    echo two >texts/t.txt;                                                 compiled "an included text"
    (export CFLAGS=-DNOTHING; compiled "other options")      # before a function, an older dash does not export it
    compiled "the first options"
    rm $modules/c.o;                                                         compiled "a file has disappeared"
    echo broken >$modules/b.interface;                                       compiled "a damaged interface"
    mv b.scm d.scm; echo '(export b) (define (b x) (quote b))' >b.scm;     compiled "another file"
} >"$tmp/out"
check again

# ---- Where the files go

mkdir "$tmp/fixed" "$tmp/cache" && cp -r "$tmp/again"/*.scm "$tmp/again/texts" "$tmp/fixed" && chmod a-w "$tmp/fixed" && cd "$tmp/fixed"
if [ "$(id -u)" != 0 ]; then
    "$tower" run main.scm >"$tmp/out" 2>&1 && fail "writes to a directory that cannot be written"
    grep -q 'cannot write.*TOWER_CACHE' "$tmp/out" || { fail "no advice about TOWER_CACHE"; cat "$tmp/out"; }
fi
export TOWER_CACHE="$tmp/cache/new directory"
"$tower" run main.scm >"$tmp/out" 2>&1; "$tower" -s main.scm -o "$tmp/cached" && "$tmp/cached" | cmp - "$tmp/out" || fail "TOWER_CACHE"
[ "$(ls "$TOWER_CACHE${modules#.tower}"/*.interface | wc -l)" = 4 ] || { fail "files in TOWER_CACHE"; ls "$TOWER_CACHE"; }
unset TOWER_CACHE
echo "modules: TOWER_CACHE ok"

# ---- Several compilers at the same time, from nothing and after changes

cd "$tmp/again" && "$tower" run main.scm >"$tmp/expected" 2>&1
for i in 1 2 3 4 5; do
    case $i in 1|2) rm -r .tower ;; *) echo ";; change $i" >>a.scm; echo ";; change $i" >>c.scm ;; esac
    for j in 1 2 3; do { "$tower" run main.scm >"$tmp/out.$j" 2>&1; } & done; wait
    for j in 1 2 3; do cmp "$tmp/out.$j" "$tmp/expected" || { fail "at the same time"; cat "$tmp/out.$j"; }; done
done
ls $modules | grep new && fail "directories left behind"
echo "modules: several compilers at the same time ok"

#@ variants
"$here/variants.sh" || failed=$((failed + 1))

#@ store-collectors
# Objects for the two garbage collectors from one store: none may be taken for the other, though the C of most parts differs in nothing but a line at the
# start of the file, which chooses other macros.
cd "$tmp"; mkdir collectors
{ echo '(export put)'; for i in $(seq 200); do echo "(define (put-$i x y) (set-car! x (cons y y)) (set-cdr! x (list y $i)) (put (car x) y))"; done; echo '(define (put x y) (if (pair? x) (put-1 x y) y))'; } >collectors/m.scm
for gc in copying generational; do
    TOWER_STORE=$tmp/store TOWER_GC=$gc "$root/build/tower-compiler" --library "$root/lib/" --module "$tmp/collectors/m.scm" || fail "store: $gc"
    echo $(ls store | wc -l) >>counts          # without the blanks that BSD's wc puts before
done
[ "$(echo $(cat counts))" = "$(head -n 1 counts) $((2 * $(head -n 1 counts)))" ] && [ "$(head -n 1 counts)" -gt 1 ] && echo "modules: one store for two collectors ok" ||
    fail "store: $(echo $(cat counts)) objects for one collector, and for both"

#@ long-path
# Many parts, in a directory with a long name: a command for sh is one argument, for which Linux allows 128 KB.
cd "$tmp"; long=$tmp/$(printf 'd%.0s' $(seq 200)); long=$long/$long/$long; long=$long/$long; mkdir -p "$long"
{ echo '(export put)'; for i in $(seq 700); do echo "(define (put-$i x y) (set-car! x (cons y y)) (set-cdr! x (list y $i)) (put (car x) y))"; done; echo '(define (put x y) (if (pair? x) (put-1 x y) y))'; } >"$long/m.scm"
OPT=-O0 TOWER_STORE=$long/store "$root/build/tower-compiler" --library "$root/lib/" --module "$long/m.scm" && echo "modules: $(ls "$long/store" | wc -l) parts in a path of ${#long} characters ok" ||
    fail "many parts in a long path"

#@ main-kept long
# ---- The main program is kept, too

mkdir -p "$tmp/main/sub" "$tmp/main/lib" && cd "$tmp/main"
twice() {   # what program argument...: the same output from what is compiled now and what is kept
    what=$1; shift
    "$tower" run "$@" >first 2>&1; "$tower" run "$@" >second 2>&1
    cmp first second || { fail "main program: $what"; cat first second; }
    cat first
}
echo '(export h) (define (h x) (list (quote h) x))' >lib/h.scm
echo '(use "../lib/h.scm") (export g) (define (g x) (h x))' >sub/g.scm
echo '(define (part) 1)' >part.scm
echo '(use "sub/g.scm") (include "part.scm") (print (part) (g (command-line)) (gensym))' >p.scm
{
    twice "arguments" p.scm one "two words"
    twice "other arguments" p.scm three
    echo '(define (part) 2)' >part.scm;             twice "an included file" p.scm
    sed -i 's/quote h/quote new/' lib/h.scm;        twice "a module of a module" p.scm
    echo '(define (f n) (if (= n 0) (car 1) (+ 1 (f (- n 1))))) (print (f 1))' >error.scm;     twice "the place of an error" error.scm
    (cd sub; "$tower" run ../error.scm 2>&1)
    echo '(define-macro (tiny text) (list (quote print) text))' >tiny.scm
    printf '#lang tiny\none' >language.scm;         twice "another language" language.scm
    printf '#lang tiny\n one' >language.scm;        twice "another language, blanks" language.scm
    printf '#lang tiny\ntwo' >tiny.txt; cp tiny.txt language.scm;    twice "another language, changed" language.scm
    sed -i 's/print) /print) 3 /' tiny.scm;         twice "the language changed" language.scm
    echo '(define (f) (nosuch)) (print 1)' >warning.scm;    twice "a warning" warning.scm
} >"$tmp/out"
check main
kept "$tower" run p.scm || fail "compiled again: run p.scm"
(cd sub; "$tower" run ../p.scm >/dev/null 2>&1; cd ..; mv sub/g.scm sub/g2.scm; "$tower" run p.scm >/dev/null 2>&1) && fail "a module has disappeared"
mv sub/g2.scm sub/g.scm
"$tower" -s p.scm -o p1 2>/dev/null; kept "$tower" -s p.scm -o p2 || fail "compiled again: -s p.scm"
cmp p1 p2 || fail "another executable from what was kept"

# The executable is kept, if it is still the same file, made from the same with the same options
linked() { touch before; sleep 0.02; "$@" >/dev/null 2>&1; [ -n "$(find . -name "p[12]" -newer before)" ]; }
"$tower" -s p.scm -o p1 2>/dev/null; linked "$tower" -s p.scm -o p1 && fail "linked again"
linked "$tower" -s p.scm -o p1 -DOTHER || fail "not linked: another option"
linked "$tower" -s p.scm -o p2 -DOTHER || fail "not linked: another name"
echo spoiled >p2; linked "$tower" -s p.scm -o p2 -DOTHER; cmp p1 p2 || fail "not linked: another file"
chmod -x p2; "$tower" -s p.scm -o p2 -DOTHER; [ -x p2 ] || fail "not linked: not executable"
rm p2; "$tower" -s p.scm -o p2 -DOTHER; cmp p1 p2 || fail "not linked: deleted"
sed -i 's/quote new/quote newer/' lib/h.scm; linked "$tower" -s p.scm -o p2 -DOTHER; ./p2 | grep -q newer || fail "not linked: a module has changed"

# A new version of the C compiler
mkdir compiler; printf '#!/bin/sh\nexec %s "$@"\n' "${CC:-gcc}" >compiler/mycc; chmod +x compiler/mycc; mycc() { CC=mycc PATH=$PWD/compiler:$PATH "$tower" run p.scm; }
mycc; kept mycc || fail "compiled again: the same compiler"
touch -d "2001-02-03" compiler/mycc; kept mycc && fail "a new C compiler: nothing compiled"; rm -r compiler

# Only the parts of a large module that have changed are compiled again
for i in $(seq 200); do echo "(define (f$i x) (if (= x 0) (list (quote s$i) \"text $i\") (cons $i (f$i (- x 1)))))"; done >large.scm
cp large.scm lib/large.scm; echo "(export $(seq -f f%.0f 200 | tr '\n' ' '))" >>lib/large.scm
echo '(use "lib/large.scm") (print (f1 1) (f77 1) (f199 2))' >l.scm
parts() {   # expected-number what: how many parts are new, that with the data among them?
    touch before; sleep 0.02; TOWER_STORE= "$tower" -s l.scm -o l1 2>/dev/null       # without a store they are next to the module
    n=$(find lib/$modules/large.parts -newer before -name '*.o' | wc -l); [ "$n" -le "$1" ] || fail "$n parts compiled: $2"
}
parts 100 "at first"; [ "$(ls lib/$modules/large.parts | wc -l)" -ge 6 ] || fail "a large module in few parts"
sed -i '3i ;; a comment' lib/large.scm;                 parts 1 "a comment"
sed -i 's/(f77 (- x 1))/(f77 (- x 1 0))/' lib/large.scm; parts 2 "a procedure"
echo '(define (unused x) (list x "unused"))' >>lib/large.scm; parts 2 "a new procedure"
# Where parts end depends on names, so a single insertion may be unlucky: five, with 2 new parts and the data at most, on average
total=0
for i in 20 60 100 140 180; do sed -i "${i}i (define (new$i x) (list \"new\" x x))" lib/large.scm; parts 6 "a new procedure at line $i"; total=$((total + n)); done
[ $total -le 15 ] || fail "$total parts compiled for five new procedures"
[ "$(./l1)" = '(1 s1 text 1)(77 s77 text 77)(199 199 s199 text 199)' ] || { fail "a large module"; ./l1; }

[ "$(id -u)" = 0 ] || { chmod a-w lib; echo '(print "read only")' >lib2.scm; mkdir ro; mv lib2.scm ro/; chmod a-w ro; [ "$("$tower" run ro/lib2.scm)" = "read only" ] || fail "a program in a directory that cannot be written"; chmod u+w lib ro; }

#@ headers
# ---- Headers, relative directories and objects; an interface and an object that do not belong together

mkdir -p "$tmp/headers/include dir" "$tmp/headers/libs" && cd "$tmp/headers"
echo '(export answer) (host-declare (c "#include \"mine.h\"")) (define-host (answer) int (c "ANSWER + 0"))' >m.scm
echo '(use "m.scm") (print (answer))' >main.scm
echo '(host-declare (c "#include \"mine.h\"\nint seven(void);")) (define-host (f) int (c "seven() + ANSWER")) (print (f))' >whole.scm
echo 'int seven(void) { return 7; }' >seven.c; ${CC:-gcc} -c seven.c -o seven.o; ar rcs libs/libseven.a seven.o
echo '#include "other.h"' >mine.h; echo '#define ANSWER 1' >other.h
expect "a header" 1 both main.scm -I.
echo '#define ANSWER 2' >other.h;                expect "a changed header" 2 both main.scm -I.
mv mine.h other.h 'include dir'; ln -s 'include dir' inc
expect "another relative directory" 2 both main.scm -Iinc
kept "$tower" -s main.scm -o p -Iinc || fail "compiled again: a module with a header"
rm -r .tower
mkdir 'include dir/deep' other; ln -s "$PWD/include dir/deep" other/link       # other/link/.. is the include dir, not other
expect "a directory behind a link" 2 both main.scm -Iother/link/..
kept "$tower" -s main.scm -o p -Iother/link/.. || fail "compiled again: a header behind a link"
options=$(ls -d $base/options-* | grep -vx "$modules")   # the only other one: see variant in src/run.scm
cp $options/m.interface m.interface; rm -r $options/m.*; "$tower" "$PWD/main.scm" -o p -Iother/link/..
cmp $options/m.interface m.interface || fail "the interface depends on how the main program was named"
expect "a relative object" 9 both whole.scm -Iinc seven.o
expect "a relative library" 9 both whole.scm -Iinc -Llibs -lseven
expect "the same in a whole program" 9 sh -c '"$0" --whole whole.scm -Iinc -Llibs -lseven -o p && ./p' "$tower"

echo '(export f) (define (f) 1)' >pair.scm; echo '(use "pair.scm") (define (g) (f)) (print (g) (list-tail (list f g) 2))' >pairs.scm
sed -i 's/(f) 1/(f) (print "one") 1/' pair.scm;  "$tower" -s pairs.scm -o p; cp $modules/pair.o one.o; cp $modules/pair.interface one.interface; cp pair.scm one.scm
sed -i 's/"one"/"two"/' pair.scm;                "$tower" -s pairs.scm -o p
cp $modules/pair.interface two.interface
cp one.o $modules/pair.o;                          expect "the object of another compiler" "two
1()" both pairs.scm
cp one.scm pair.scm; cp one.interface $modules/pair.interface; expect "the interface of another compiler" "one
1()" both pairs.scm

#@ symbols
# ---- A symbol is one object, whoever has it: the main program and modules, the library, or made at run time

mkdir -p "$tmp/symbols" && cd "$tmp/symbols"
cat >m.scm <<'end'
(export names total) (define total 7) (define (names) (list 'my-variable 'total 'nowhere-else))
end
cat >main.scm <<'end'
(use "m.scm") (define my-variable 5) (define x 'list) (define l (iota 100000))
(define (f) (set! my-variable (+ my-variable 1)) (list my-variable x 'my-variable total (eq? 'my-variable (string->symbol "my-variable")) (eq? 'new (string->symbol "new"))))
(define (allocate n) (if (> n 0) (begin (map (lambda (i) (cons i i)) l) (allocate (- n 1)))))
(print (f) (f) (map eq? (names) '(my-variable total nowhere-else)))
(set! my-variable (map (lambda (i) (cons i i)) l)) (allocate 40) (print (list-tail my-variable 99999))
end
symbols="(6 list my-variable 7 #t #t)(7 list my-variable 7 #t #t)(#t #t #t)
((99999 . 99999))"
expect "symbols" "$symbols" both main.scm
expect "symbols, tower run" "$symbols" "$tower" run main.scm
grep -q "[^_]GLOBAL(my_variable)" $modules/main.main.c || fail "a variable of the main program is not addressed directly"

#@ saved
# ---- A file saved while it is being compiled, here by a macro in it: that is an error, and the next time
# the new text counts. So the interface must not say that what was compiled is the new text.

mkdir "$tmp/saved" && cd "$tmp/saved"
echo '(define-macro (save file) (begin (%run-command (string-append "cp " file ".new " file ".scm")) 1))' >save.scm
echo '(use "m.scm") (print (answer) " " (part))' >main.scm
echo '(export answer part) (include "save.scm") (include "part.scm") (define (answer) (save "m"))' >m.scm
echo '(export answer part) (include "save.scm") (include "part.scm") (define (answer) 2)' >m.new
echo '(define (part) 1)' >part.scm
for i in 1 2; do "$tower" run main.scm; done >"$tmp/out" 2>&1
echo '(define (part) (save "part"))' >part.scm; echo '(define (part) 3)' >part.new      # the same with an included file
for i in 1 2; do "$tower" run main.scm; done >>"$tmp/out" 2>&1
check saved

#@ clauses long
# ---- case-lambda: its clauses are called directly, also from other modules, until the variable gets another value

mkdir "$tmp/clauses" && cd "$tmp/clauses"
cat >part.scm <<'end'
(define area (case-lambda ((a) (list 'square a (length (list a)))) ((a b) (if (eq? a 'cube) (map (lambda (x) (list x b)) (list a b b)) (list 'rectangle a b (length (list a b))))) ((a . l) (list 'more a l))))
end
echo "(export area change) (include \"part.scm\")
(define (change) 'no)" >m.scm
echo '(use "m.scm") (define (all) (list (area 1) (area 1 2) (area 1 2 3) (apply area (list 1 2)))) (print (all)) (print (change) (all))' >main.scm
cp m.scm first.scm; cp part.scm part1.scm
old='((square 1 1) (rectangle 1 2 2) (more 1 (2 3)) (rectangle 1 2 2))'
three() { expect "$1, tower run" "$2" "$tower" run main.scm; expect "$1, separate" "$2" both main.scm; expect "$1, whole" "$2" sh -c '"$0" --whole main.scm -o p && ./p' "$tower"; }
three "clauses" "$old
no$old"
direct() { grep -q 'area[A-Za-z0-9_]*clause2' $modules/main.main.c; }
direct || fail "a clause of another module is not called directly"
cp $modules/m.interface clauses.interface
# Now the module assigns it: then what counts is what the variable has
sed -i "s/^(define (change).*/(define (change) (set! area (lambda l (cons 'new l))) 'yes)/" m.scm
three "clauses, assigned" "$old
yes((new 1) (new 1 2) (new 1 2 3) (new 1 2))"
direct && fail "a clause of a variable that is assigned is called directly"
# The interface of before, which knows clauses, with a module that has none
cp first.scm m.scm; echo "(define area (lambda l (cons 'one l)))" >part.scm
"$tower" main.scm -o p >/dev/null 2>&1; cp clauses.interface $modules/m.interface
three "clauses, an old interface" "((one 1) (one 1 2) (one 1 2 3) (one 1 2))
no((one 1) (one 1 2) (one 1 2 3) (one 1 2))"
# And the other way round
cp $modules/m.interface one.interface; cp part1.scm part.scm; three "clauses again" "$old
no$old"
cp one.interface $modules/m.interface; three "clauses, an interface without them" "$old
no$old"
# Procedures of the library that a program uses only as values: the linker keeps what the program names, and leaves out
# the rest of the library.
echo "(display (map (lambda (p) (p 7 3)) (list + - * = < > <= >= min max bitwise-and bitwise-or bitwise-xor)))
(display (map (lambda (p) (p list '(1))) (list map (lambda (f l) (for-each f l) '())))) (display ((car (list append)) '(1) '(2)))
(display (map procedure? (list for-each /)))" >values.scm
"$tower" values.scm -o p >/dev/null 2>&1        # may have to compile the library first, and say so
expect "library procedures as values" "(10 4 21 #f #f #t #f #t 3 7 3 7 4)(((1)) ())(1 2)(#t #t)" both values.scm
echo "(import (scheme base) (scheme write))
(display (map (lambda (p) (p 7 3)) (list + - * / = < > <= >= min max gcd lcm)))
(define (apply-to-vector f v) ((car (list apply)) f (vector->list v)))
(display (map (lambda (p) (p list '#(1))) (list vector-map apply-to-vector)))
(display (map procedure? (list map for-each append vector-for-each vector-append symbol=? boolean=?)))" >values.scm
"$tower" values.scm -o p >/dev/null 2>&1
expect "library procedures of R7RS as values" "(10 4 21 7/3 #f #f #t #f #t 3 7 1 21)(#((1)) (1))(#t #t #t #t #t #t #t)" both values.scm
cp "$here/clauses.in" repl.in
"$tower" <repl.in 2>&1 | sed 's/ in [0-9]* ms$//' >"$tmp/out"
check clauses-repl

#@ mistakes
# ---- Mistakes: main.scm is the argument, m.scm the input

mkdir "$tmp/mistakes" && cd "$tmp/mistakes"
mkdir x; echo '(export f) (define (f) 1)' >x/m.scm
echo '(use "circle2.scm") (export)' >circle1.scm; echo '(use "circle1.scm") (export)' >circle2.scm
echo '(export f) (define (f) 1)' >other.scm; echo '(export g) (define (g) 1)' >'1.scm'
mistake() {
    cat >m.scm; echo "$1" >main.scm; echo "$1"
    "$tower" -c main.scm -o main.c >whole.out 2>&1 && echo "  ACCEPTED in whole"
    "$tower" run main.scm >run.out 2>&1 && echo "  ACCEPTED by run"
    sed 's/^/  /' whole.out
    head -1 run.out | cmp -s whole.out || { echo "  tower run:"; sed 's/^/  /' run.out; }
}
{
    mistake '(use "none.scm")' </dev/null
    mistake '(use m.scm)' </dev/null
    mistake '(use "m.scm") (f)' <<'M'
(define (f) 1)
M
    mistake '(use "m.scm" f g)' <<'M'
(export f) (define (f) 1) (define (g) 2)
M
    mistake '(use "m.scm") (f)' <<'M'
(export f g) (define (f) 1)
M
    mistake '(use "m.scm") (use "other.scm")' <<'M'
(export f) (define (f) 2)
M
    mistake '(use "circle1.scm")' </dev/null
    mistake '(use "m.scm") (use "x/m.scm" f)' <<'M'
(export g) (define (g) 2)
M
    mistake '(use "1.scm")' </dev/null
    mistake '(use "m.scm") (set! level 1)' <<'M'
(export level) (define level 0)
M
    mistake '(use "m.scm") (twice 1)' <<'M'
(use "other.scm") (export twice)
(define-macro (twice x) (list 'list (f) x))
M
    mistake '(define x 1) (exact-numbers)' </dev/null
    mistake '(define (let x) x)' </dev/null
    mistake '(use "m.scm") (print x)' <<'M'
(export x) (exact-numbers) (define x 1/2)
M
} >"$tmp/out"
check mistakes

# A circle is reported at its (use ...), also if a module still has an interface from before
mkdir "$tmp/circle" && cd "$tmp/circle"
echo '(export a) (define (a) 1)' >a.scm; echo '(use "a.scm") (export b) (define (b) (a))' >b.scm
echo '(use "a.scm") (use "b.scm") (print (b))' >main.scm
"$tower" run main.scm >"$tmp/out" 2>&1
echo '(use "b.scm") (export a) (define (a) 1)' >a.scm
"$tower" run main.scm 2>&1 | head -1 >>"$tmp/out"
printf '1\nerror: b.scm:1: modules use each other: a.scm b.scm a.scm (use "a.scm")\n' | diff - "$tmp/out" || fail "a circle with an old interface"
cd "$tmp/mistakes"

# What only warns: numbers of arguments, checked with the interface
echo '(export f) (define (f x) (if (> x 0) (f (- x 1)) x))' >m.scm; echo '(use "m.scm") (define (g) (f 1 2))' >main.scm
for how in 'run main.scm' '-c main.scm' '-s main.scm -o x'; do
    "$tower" $how 2>&1 | grep -q '^main.scm:1: warning: f takes 1 argument, here it gets 2$' || fail "no warning about the number of arguments: $how"
done
# ... and names, in modules too, once
echo '(export f)
(define (f x)
  (nosuch x))' >m.scm; echo '(use "m.scm") (define (g) (f 1))' >main.scm
"$tower" run main.scm 2>&1 | grep -q '^m.scm:3: warning: unbound variable: nosuch$' || fail "no warning about an unbound variable"

#@ long
# ---- A module has the source of its procedures once, not again for each call: C grows with the program

mkdir "$tmp/long" && cd "$tmp/long"
long() { echo "(export f) (define (f x)"; for i in $(seq "$1"); do echo "  (print x \"$i\" (list 'a 'b 'c x))"; done; echo "  x)"; }
echo '(use "m.scm") (f 1)' >main.scm
for n in 50 100; do long $n >m.scm; "$tower" run main.scm >/dev/null 2>"$tmp/out" || { fail "long"; cat "$tmp/out"; }; wc -c <$modules/m.c >$n; done
[ "$(cat 100)" -lt $((3 * $(cat 50))) ] || fail "the C code grows too much: $(cat 50) and $(cat 100) bytes"
echo "modules: size ok"

#@ exits
# ---- An exit (src/downward.scm) is given to a procedure of a module, which then changes and keeps it

mkdir "$tmp/exits" && cd "$tmp/exits"
echo '(use "m.scm") (define n 0) (define r (call/cc (lambda (k) (give k 1)))) (set! n (+ n 1)) (print (list r n)) (if (= n 1) (again 2))' >main.scm
echo '(export give again) (define (again x) #f) (define (give k x) (if (= x 0) 0 (k x)))' >m.scm
"$tower" run main.scm >"$tmp/out" 2>&1
echo '(export give again) (define kept #f) (define (again x) (kept x)) (define (give k x) (set! kept k) x)' >m.scm
"$tower" run main.scm >>"$tmp/out" 2>&1; "$tower" -s main.scm -o e >>"$tmp/out" 2>&1 && ./e >>"$tmp/out" 2>&1
printf '(1 1)\n(1 1)\n(2 2)\n(1 1)\n(2 2)\n' | cmp - "$tmp/out" && echo "modules: exits ok" || { fail "exits"; cat "$tmp/out"; }

#@ projects long
# ---- Random programs of several modules, changed step by step (see projects.py, which can do much more).
# With --without header,relative,two,interrupt, these two found the four bugs that ../compiler/fuzz/planted.py plants here.
"$here/projects.py" --tree "$root" --build "$tmp/projects" --quick --no-reduce --jobs 2 --only 0,10 || fail "random programs of several modules"

#@ names
# ---- Random programs in which names clash, in the three modes. The first is one where a definition follows the
# use of a module's macro that mentions the name.

"$here/names.py" --tree "$root" --build "$tmp/names.py" --no-reduce --jobs 2 --only 24,28,42 || fail "random programs in which names clash"

# ---- Compiled side by side; what tower run keeps
#@ ahead
"$here/ahead.sh" || fail "modules side by side"

#@ native long
"$here/native.sh" || fail "modules loaded into a running program"

#@ kept long
"$here/kept.sh" || fail "programs that are kept"

#@end
[ $failed = 0 ] && echo "modules: all tests passed"
exit $failed
