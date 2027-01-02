#!/bin/sh
# Several builds of one program at the same time, with other options for the C compiler or after a change of the sources: what is linked must be
# what each has compiled or checked itself (`variant' and `hash-and-copy!' in src/run.scm). Once, a program got the objects of the other build.
#
# No luck is needed: a gcc of our own stops the first build where it links, until the second one is done. Which options an object was compiled
# with is seen in its symbols: they give another name to a procedure in the C.
#    variants.sh [root]                  of another copy of the system
root=$(cd "${1:-$(dirname "$0")/../..}" && pwd); tower=$root/bin/tower
export TOWER_LANGUAGE=core OPT=-O0; unset TOWER_CACHE CFLAGS
tmp=$(mktemp -d) || exit 1; trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM
cd "$tmp" || exit 1
failed=0; fail() { echo "variants.sh, $*: FAILED"; failed=1; }

mkdir bin; real=$(command -v "${CC:-gcc}")
cat >bin/gcc <<END2
#!/bin/sh
case " \$* " in *" -o \${STOP:-nothing} "*) : >"\$STOP.ready"; until [ -e "\$STOP.go" ]; do sleep 0.01; done ;; esac
PATH="$PATH" exec "$real" "\$@"       # its own PATH: ccache looks for gcc there, and must not find us
END2
chmod +x bin/gcc; export PATH="$tmp/bin:$PATH"; unset CC

sources() {                             # what they print
    echo "(export g) (define (g n) (if (= n 0) '($1) (cons n (g (- n 1)))))" >m.scm
    echo "(use \"m.scm\") (define (f n) (if (= n 0) '($1) (cons n (f (- n 1))))) (print (f 1) (g 1))" >main.scm
}
build() { "$tower" main.scm -o "$1" "-Df_f=main_with_$2" "-Df_mU23g=module_with_$2" >"$1.log" 2>&1 || { fail "does not build: $1"; cat "$1.log"; }; }
stopped() {                             # name options: starts a build, and returns when it is about to link
    (export STOP=$1; build "$1" "$2") & pid=$!        # exported by hand: not every sh does it before a function
    until [ -e "$1.ready" ]; do kill -0 $pid 2>/dev/null || { fail "$1 has not linked"; return; }; sleep 0.01; done
}
go() { : >"$1.go"; wait $pid; }
is() {                                  # name options output
    with=$(nm "$1" | grep -o '[a-z]*_with_[0-9]*$' | sort -u | tr '\n' ' ')
    [ "$with" = "main_with_$2 module_with_$2 " ] || fail "$1 is from objects $with"
    out=$("./$1"); [ "$out" = "(1 $3)(1 $3)" ] || fail "$1 prints $out, not $3"
}

sources one
stopped first 1; build second 2; go first
is first 1 one; is second 2 one
# To and fro, nothing is compiled again
objects() { find .tower -name '*.o' -exec ls -i {} + | sort; }
before=$(objects); build first 1; build second 2; build first 1
[ "$before" = "$(objects)" ] || fail "compiled again"
is first 1 one; is second 2 one

# The same options, but the sources have been saved before the first build links: first with objects that it has made, then with those that were there
sources two; stopped third 1; sources three; build fourth 1; go third
is third 1 two; is fourth 1 three
stopped fifth 1; sources four; build sixth 1; go fifth
is fifth 1 three; is sixth 1 four

# Modules in files of the same name, in several directories, all compiled again: the copies that are linked have names of their own
mkdir x y z; echo '(use "x/util.scm") (use "y/util.scm") (use "z/util.scm") (print (fx) (fy) (fz))' >names.scm
for what in old new; do out=nothing
    for d in x y z; do echo "(module-name util-$d) (export f$d) (define (f$d) '($what $d))" >$d/util.scm; done
    "$tower" names.scm -o names && out=$(./names) && [ "$out" = "($what x)($what y)($what z)" ] || fail "files of the same name: it prints $out"
done

# As they come
sources five
for i in 1 2; do rm -rf .tower; build a$i 1 & build b$i 2 & build c$i 1 & wait; is a$i 1 five; is b$i 2 five; is c$i 1 five; done
[ $failed = 0 ] && echo "modules: builds with other options at the same time ok"
exit $failed
