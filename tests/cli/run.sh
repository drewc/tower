#!/bin/sh
# The command bin/tower, as people use it: mistakes in its arguments, in programs
# and in what is around them must give a message that helps.
#
#     run.sh
export TOWER_LANGUAGE=core              # of files without imports
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
PATH=$root/bin:$PATH
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM                  # with the line above: clean up then, too
cd "$tmp" || exit 1
failed=0 number=0

# Run a command: does it end with this status, and is this in what it prints?
try() {                                 # status text command...
    status=$1 text=$2; shift 2; number=$((number + 1))
    timeout 600 "$@" >out 2>&1 </dev/null
    got=$?
    [ $got = "$status" ] && { [ -z "$text" ] || grep -qF -- "$text" out; } && return
    failed=$((failed + 1)); echo "FAILED: $*: status $got, expected $status and: $text"; head -20 out
}
program() { cat >"$1"; }

program one.scm <<'END'
(print "one")
END

smaller() { [ "$(wc -c <"$1")" -lt $(($(wc -c <all) / 2)) ] || { failed=$((failed + 1)); echo "FAILED: $1 has too much of the library"; }; }
finds() {                               # name expected program: compiled in both ways, and by \`tower run'
    echo "$3" >"$1.scm"
    for way in '' --whole; do try 0 '' tower $way "$1.scm" -o "$1"; try 0 "$2" "./$1"; done
    try 0 "$2" tower run "$1.scm"
}
wrong_number() {                        # program, warning, error
    echo "$1" >wrong.scm
    for how in "tower run wrong.scm" "tower wrong.scm -o wrong" "tower --whole wrong.scm -o wrong"; do
        rm -f wrong
        case $how in
            *run*) if [ "$3" ]; then try 70 "$3" $how; else try 0 fine $how; fi ;;
            *) try 0 "$2" $how; if [ "$3" ]; then try 70 "$3" ./wrong; else try 0 fine ./wrong; fi ;;
        esac
    done
    try "$([ "$3" ] && echo 70 || echo 0)" "$2" tower run wrong.scm
}
backtrace() {                           # program, then its frames, one for each argument
    program=$1; shift; printf '  %s\n' "$@" >expected
    for how in "tower run" "tower run" separate --whole; do    # run: compiled now, and before
        case $how in
            tower*) $how $program >out 2>&1 ;;
            *) tower ${how#separate} $program -o wrong >out 2>&1 && ./wrong >out 2>&1 ;;
        esac
        number=$((number + 1))
        grep '^  [0-9]' out | sed 's/\(inlined-part.scm\):[0-9]*/\1/' | cmp -s - expected || { failed=$((failed + 1)); echo "FAILED: frames of $program, $how:"; cat out; }
    done
}
#@ projects long
# ---- Projects
try 64 "there is no project.scm"      tower build
try 64 "there is no project.scm"      tower test
try 64 'has small letters'            tower new Bad
try 0  'a new project'                tower new colors
try 0  'a new project'                tower new hello
try 64 'hello exists already'         tower new hello
sed -i 's|(uses)|(uses (colors (path "../colors")))|' hello/project.scm
sed -i 's|(hello greeting)|(hello greeting) (prefix (colors greeting) c:)|; s|"world"|(c:greeting "world")|' hello/src/main.scm
cd hello/src/hello
try 0  'Hello, Hello, world!!'        tower run
try 0  '1 passed'                     tower test
cd ../..
try 0  ''                             tower build
try 0  'Hello, Hello, world!!'        build/hello
echo '(import (scheme base)) (error "wrong" 5)' >tests/bad.scm
try 1  'error: wrong 5'               tower test
try 1  '1 of 2 failed'                tower test
sed -i 's|(colors |(colours |' project.scm
try 65 'has another name than here, colors: colours' tower run
sed -i 's|(path .*|(path))))|' project.scm
try 65 'expected (name (path "directory")) or (name "repository" "version"): (colours (path))' tower run
echo '(display "no project")' >project.scm
try 64 'there is no project.scm'      tower build
cd ..

#@ libraries long
# What a library has but nobody uses stays out, and so does what only that needs: with `eval', this would have 3.6 MB.
mkdir geo; cat >geo/tools.sld <<'END'
(define-library (geo tools) (export small huge) (import (scheme base) (scheme eval))
  (begin (define (small x) (+ x 1)) (define (huge x) (eval x (environment '(scheme base))))))
END
echo '(import (scheme base) (scheme write) (geo tools)) (display (small 1))' >small.scm
echo '(import (scheme base) (scheme write) (geo tools)) (display (huge (list (quote +) 1 1)))' >huge.scm
try 0 ''  tower small.scm -o small
try 0 '2' ./small
try 0 '2' tower run huge.scm
try 0 ''  test "$(wc -c <small)" -lt 1500000

#@ arguments
# ---- Arguments
try 0  'tower run prog.scm arg'       tower --help
try 64 'cannot read nosuch.scm'       tower nosuch.scm -o x
try 64 'cannot read nosuch.scm'       tower run nosuch.scm
try 64 'is a directory'               tower run .
try 64 'usage: tower run'             tower run
try 64 'unknown option --nosuch'      tower --nosuch one.scm
try 64 'unknown option --nosuch'      tower run --nosuch
try 64 'usage: tower record'          tower record
try 64 'cannot read nosuch.scm'       tower record -s 1 nosuch.scm
try 64 'usage: tower replay'          tower replay
try 64 'cannot read nosuch.replay'    tower debug --replay nosuch.replay
try 64 'usage: tower explore'         tower explore
try 64 '-o needs'                     tower one.scm -o
try 64 'which program?'               tower -o x
try 64 'one program at a time'        tower one.scm two.scm
try 64 'cannot write in /nonexistent' tower one.scm -o /nonexistent/x
try 65 'cannot write file'            tower one.scm -c -o /nonexistent/x.c
try 65 'make a directory in /nonexistent' env TMPDIR=/nonexistent tower debug one.scm
try 0  'SEGMENT'                      tower one.scm -c

#@ languages long
# Which language? Scheme, unless something says that it is the core, where a string is bytes, and 1/2 is 0.5.
program which.scm <<'END'
(display (list (string-length "é") (/ 1 2)))
END
scheme='env -u TOWER_LANGUAGE tower'
try 0 '(1 1/2)'                       $scheme run which.scm
try 0 '(2 0.5)'                       $scheme run --core which.scm
echo '(import (scheme base) (scheme inexact) (scheme write)) (define (f x) (+ 1.0 (sqrt x))) (display (list (f 4) (f -4)))' >letter.scm
try 70 'use tower --r7rs'             tower run letter.scm
try 0 '(3.0 1.0+2i)'                tower run --r7rs letter.scm
try 70 'use tower --r7rs'             tower run letter.scm             # not what was made of it last
try 0 '' tower --r7rs letter.scm -o letter; try 0 '(3.0 1.0+2i)' ./letter
try 0 '(3.0 1.0+2i)'                tower record --r7rs -o letter.replay letter.scm
try 0 '(3.0 1.0+2i)'                tower replay letter.replay
try 0 '(2 0.5)'                       $scheme --core run which.scm
try 0 '(1 1/2)'                       tower run --r7rs which.scm
try 0 '(2 0.5)'                       tower run which.scm
try 0 '(1 1/2)'                       $scheme run which.scm         # not what was made of it last
try 0 '' $scheme which.scm -o which; try 0 '(1 1/2)' ./which
try 0 '' $scheme --core which.scm -o which; try 0 '(2 0.5)' ./which
try 0 'SEGMENT(f__main'               $scheme which.scm -c
try 0 '(1 1/2)'                       $scheme record -o scheme.replay which.scm
try 0 '(1 1/2)'                       tower replay scheme.replay
try 0 '(1 1/2)'                       $scheme explore which.scm
echo '(import (scheme base) (tower schedules)) (check-schedules (lambda () #f))' >schedules.scm
try 65 'only for programs that are run with'  tower run schedules.scm
try 0 '(2 0.5)'                       $scheme --core record -o which.replay which.scm
try 0 '(2 0.5)'                       tower replay which.replay
try 64 'not tower, r7rs or core'             env TOWER_LANGUAGE=C tower run which.scm
# Tower's own is R7RS with extensions, there without an import; --r7rs is pure R7RS, without them
echo '(display (touch (future 42)))' >extended.scm
try 0 '42'                            $scheme run extended.scm
try 70 'unbound variable: '           $scheme run --r7rs extended.scm
try 70 'unbound variable: '           env TOWER_LANGUAGE=r7rs tower run extended.scm
try 0 '42'                            env TOWER_LANGUAGE=r7rs tower run --tower extended.scm
echo '(import (scheme base) (tower threads))' >imports.scm
try 65 'pure R7RS (--r7rs) do not have: (tower threads)'  $scheme run --r7rs imports.scm
try 0 ''                              $scheme run imports.scm
echo '(import (scheme base) (scheme write) (srfi 1)) (cond-expand ((library (tower threads)) (display "ours")) (else (display (last (list 1 2)))))' >either.scm
try 0 'ours'                          $scheme run either.scm
try 0 '2'                             $scheme run --r7rs either.scm
# A program may use these names for its own, also before it defines them
echo '(define (f) (list (time 1) (select 2) (future 3) (parallel 4) (gensym 5))) (define (time x) x) (define (select x) x) (define (future x) x) (define (parallel x) x) (define (gensym x) x) (display (f))' >own.scm
try 0 '(1 2 3 4 5)'                   $scheme run own.scm
echo '(/ 1 2)' >which.in
try 0 '1/2'                           sh -c "$scheme <which.in"
try 0 '0.5'                           sh -c "$scheme --core <which.in"
echo '(touch (future 42))' >extended.in
try 0 '42'                            sh -c "$scheme <extended.in"
try 0 'unbound variable'              sh -c "$scheme --r7rs <extended.in 2>&1"

#@ files long
# A file next to the program that has the name of our C code is not ours.
echo 'precious' >one.c
try 0 '' tower one.scm -o one
try 0 one ./one
try 0 precious cat one.c

# Compiled separately, or as a whole if somebody asks for it; (hide-program) does.
try 0 '' tower --whole one.scm -o whole
mkdir two.tower; echo mine >two.tower/0                 # we write such a directory, but this one is not ours
try 0 '' tower --whole one.scm -o two; try 0 one ./two; try 0 mine cat two.tower/0
try 1 '' test -e whole.tower
try 0 one ./whole
[ $(($(wc -c <whole) * 10)) -lt $(($(wc -c <one) * 11)) ] || { failed=$((failed + 1)); echo "FAILED: --whole is larger"; }
try 0 '' tower -s one.scm -o separate                   # the default had to be asked for once
try 0 '' cmp one separate
program hides.scm <<'END'
(define shown 1)
(hide-program)
(define hidden 2)
(print (symbol-bound? 'shown) " " (symbol-bound? 'hidden) " " (+ shown hidden))
END
try 0 '' tower hides.scm -o hides
try 0 '#t #f 3' ./hides

#@ executables long
# Executables contain only what they need of the library: docs/RUNTIME.md. Variables found by name are needed.
program all.scm <<'END'
(export-library)
(print "all")
END
tower all.scm -o all
tower one.scm -o one
smaller one
finds local "one" '(define (f names info symbols data rows) (string-append names (car info) "e")) (print (f "o" (list "n") 1 2 3))'
finds quoted 'sort (1 2) #t #f' "(print 'sort \" \" ((symbol-value 'list-tail) '(0 1 2) 1) \" \" (symbol-bound? 'list-index) \" \" (symbol-bound? 'zork))"
smaller quoted
finds assigned '7 8' "(define x 1) (set! x 2) (set-symbol-value! 'x 7) (set-symbol-value! 'zork 8) (print x \" \" (symbol-value 'zork))"
smaller assigned
#@ names long
finds computed '(1 2) 5 #t #f (#t #t)' '(define mine 5) (define (s . l) (string->symbol (string-append* l)))
    (print ((symbol-value (s "list" "-tail")) (list 0 1 2) 1) " " (symbol-value (s "mi" "ne")) " " (symbol-bound? (s "list-" "index")) " " (symbol-bound? (s "zo" "rk")) " " (map procedure? (map symbol-value (list (s "app" "ly") (s "%start-" "program")))))'
finds value '(1 2)' "(print ((car (map symbol-value '(list-tail))) '(0 1 2) 1))"
finds evaluated '(2 3)' "(print (eval-core '(call (global list-tail) (quote (1 2 3)) (quote 1))))"
finds described 'procedure list-index (ok? l), from lib/' "(describe 'list-index)"
finds traced '(list-tail (0 1 2) 1)' "(trace 'list-tail) ((symbol-value 'list-tail) (list 0 1 2) 1)"
#@ constants long
# Constants are the same object wherever they are used, and may be changed: then they refer to the heap.
finds constant '#t ((new 1) 2 #((new 2) 0)) #t' '(define (l) (quote (1 2 #(0 0)))) (define (same) (l)) (define (vector-of l) (caddr l))
    (set-car! (l) (list (string->symbol "new") 1)) (vector-set! (vector-of (l)) 0 (list (string->symbol "new") 2))
    (define (churn n l) (if (> n 0) (churn (- n 1) (cons n (if (= 0 (remainder n 1000)) (list) l))))) (churn 3000000 (list))
    (print (eq? (l) (same)) " " (l) " " (> (%gc-count) 0))'
echo '(export find) (define (find s) (symbol-value (string->symbol s)))' >finder.scm
finds module '(1 2)' '(use "finder.scm") (print ((find "list-tail") (list 0 1 2) 1))'
#@ unicode long
program names7.scm <<'END'
(import (scheme base) (scheme write) (scheme eval))
(display ((eval 'list-tail (environment '(scheme base))) '(0 1 2) 1))
END
tower names7.scm -o names7; try 0 '(1 2)' ./names7
# The tables of Unicode are there only if something looks into them.
program hello7.scm <<'END'
(import (scheme base) (scheme write))
(display "hello")
END
program letters7.scm <<'END'
(import (scheme base) (scheme char) (scheme write))
(write (map char-alphabetic? (list #\x3bb #\x2200)))
END
tower hello7.scm -o hello7; try 0 hello ./hello7
tower letters7.scm -o letters7; try 0 '(#t #f)' ./letters7
[ $(($(wc -c <letters7) - $(wc -c <hello7))) -gt 20000 ] || { failed=$((failed + 1)); echo "FAILED: hello7 has the tables of Unicode"; }
#@ first-values long
# Variables of the library whose first value is a constant, in a library that has some more of them, compiled with -O0.
constants=$here/constants tree=$tmp/tree
mkdir -p "$tree/build"; cp -r "$root/bin" "$root/runtime" "$root/lib" "$tree"
for f in tower-compiler runtime.a version; do cp -p "$root/build/$f" "$tree/build"; done
[ "$TOWER_GC" != generational ] || cp -p "$root/build/runtime-generational.a" "$tree/build"
cp "$constants/library.scm" "$tree/lib/test-constants.scm"; echo '(include "test-constants.scm")' >>"$tree/lib/all.scm"
for program in main names module own assigns; do
    for way in '' --whole; do
        echo "$program $way"
        OPT=-O0 "$tree/bin/tower" $way "$constants/$program.scm" -o constants 2>/dev/null && ./constants 2>&1 | grep -v '^  '
    done
done >constants.out
cmp constants.out "$constants/expected" || { failed=$((failed + 1)); diff "$constants/expected" constants.out; }
number=$((number + 1))
#@ linkers long
# Another linker, or an older one, drops nothing; the rest is the same.
echo "(print 'sort \" \" ((symbol-value 'list-tail) '(0 1 2) 1) \" \" (symbol-bound? 'list-index) \" \" (symbol-bound? 'zork))" >quoted.scm
for flags in -Wl,-z,nostart-stop-gc -Wl,--no-gc-sections -fuse-ld=gold; do
    case $flags in -fuse*) command -v ld.gold >/dev/null || continue ;; esac
    LDFLAGS=$flags tower quoted.scm -o quoted; try 0 'sort (1 2) #t #f' ./quoted
done

#@ ends long
# Files that are open when the program ends, in whichever way, are complete.
program ends.scm <<'END'
(define how (string->symbol (car (command-line))))
(define ports (map open-output-file (list "end1" (if (eq? how 'full) "/dev/full" "end2") "end3" "end4")))
(for-each (lambda (p) (write-string "all of it" p)) ports)
(close-port (cadddr ports))
(case how
  ((normally full))
  ((exit) (exit 0))
  ((error) (error "it failed"))
  ((hook) (at-exit (lambda () (write-string "." (car ports)))))
  ((thread) (thread-join (spawn (lambda () (exit 0)))))
  ((stdout) (print "more")))
END
tower ends.scm -o ends || failed=$((failed + 1))
ends() {                                # status how text end1
    rm -f end[1-4]; try "$1" "$3" ./ends "$2"
    [ "$(cat end1),$(cat end3),$(cat end4)" = "$4,all of it,all of it" ] || { failed=$((failed + 1)); echo "FAILED: files at the end, $2"; }
}
ends 0 normally ''          'all of it'
ends 0 exit     ''          'all of it'
ends 0 hook     ''          'all of it.'
ends 0 thread   ''          'all of it'
ends 70 error   'it failed' 'all of it'
if [ -c /dev/full ]; then
    ends 70 full 'cannot write file: "/dev/full" (No space left on device)' 'all of it'
    rm -f end[1-4]; ./ends stdout >/dev/full 2>&1; [ "$(cat end1)" = 'all of it' ] || { failed=$((failed + 1)); echo "FAILED: files after an error of stdout"; }
fi
program ends7.scm <<'END'
(import (scheme base) (scheme file))
(write-string "all of it" (open-output-file "end1"))
(error "it failed")
END
try 70 'it failed' tower run ends7.scm
try 0 'all of it' cat end1
tower ends7.scm -o ends7; rm -f end1; ./ends7 2>/dev/null
try 0 'all of it' cat end1

# A structure of (gambit) that nobody handles is printed with the name of its type
program point.scm <<'PROGRAM'
(import (scheme base) (gambit))
(define point (##structure ##type-type 'point-1 'Point 8 #f '#(x 0 #f)))
(raise (##structure point 1))
PROGRAM
try 0 '' tower --gambit point.scm -o point
try 70 'uncaught exception: #<Point>' ./point

#@ lines
# `tower run' calls procedures of the library, which is in the compiler, by their names in C. %make-port and make-port
# had the same but for a number, and that was another one there: the fields of new ports were wrong.
program port8.scm <<'END'
(import (scheme base) (scheme write))
(define p (open-input-string "abc"))
(write (list (input-port-open? p) (read-char p) (begin (close-port p) (input-port-open? p))))
END
try 0 '(#t #\a #f)' tower run port8.scm

# A CR ends a line, and so does CR LF: who types a line must not have to type more before the program answers. Here the LF
# comes only after the answer.
program return.scm <<'END'
(import (scheme base) (scheme write))
(define (say . l) (write l) (newline) (flush-output-port))
(say (read-line))
(say (char-ready?))
(let* ((a (read-line)) (b (read-char))) (say a b))
(let* ((a (read-line)) (b (read-line)) (c (read-line))) (say a b c (eof-object? (read-line))))
END
cat >return.sh <<'END'
tower run return.scm <in >answers &
exec 3>in
exec 4<answers
printf 'one\r' >&3; read -r answer <&4; echo "$answer"
read -r answer <&4; echo "$answer"
printf '\ntwo\r\n(' >&3; read -r answer <&4; echo "$answer"
printf ')\r\rthree' >&3; exec 3>&-; read -r answer <&4; echo "$answer"
END
cat >expected <<'END'
("one")
(#f)
("two" #\()
(")" "" "three" #t)
END
mkfifo in answers
try 0 'as expected' sh -c 'timeout 60 sh return.sh >got 2>&1; diff got expected && echo as expected'

#@ texts
# The text of a file, when compiled
mkdir -p texts; printf 'a "b"\\\n\377' >texts/some.txt
echo '(define s (include-string "texts/some.txt")) (print (string-length s) (byte-ref s 7)) (write s)' >text.scm
try 0 '8255' tower run text.scm
try 0 '' tower text.scm -o text
rm texts/some.txt
try 0 '"a \"b\"\\\n\xff;"' ./text
try 65 'text.scm:1: cannot open file: "texts/some.txt" (No such file or directory)' tower text.scm -o text

# Where a program is, however it is started
mkdir -p there
echo '(print (program-directory))' >there/where.scm
try 0 "$(realpath there)" tower run there/where.scm
try 0 ""                    tower there/where.scm -o where
try 0 "$(realpath .)"     sh -c 'cd / && "$OLDPWD/where"'

# Names with blanks
mkdir 'a directory'
cp one.scm 'a directory/a program.scm'
try 0 one tower run 'a directory/a program.scm'
try 0 '' tower 'a directory/a program.scm' -o 'a directory/a program'
try 0 one './a directory/a program'

#@ warnings
# ---- Warnings and errors say where
program warnings.scm <<'END'
(define (f x) (+ x 1))
(define (g)
  (when #f
    (prnt "never")
    (f 1 2)
    (f
      nosuch))
  (print "fine"))
(g)
END
try 0 'warnings.scm:4: warning: unbound variable: prnt'                  tower run warnings.scm
try 0 'warnings.scm:5: warning: f takes 1 argument, here it gets 2'      tower run warnings.scm
try 0 'warnings.scm:6: warning: unbound variable: nosuch'                tower run warnings.scm
try 0 'warnings.scm:4: warning: unbound variable: prnt'                  tower warnings.scm -c -o warnings.c
echo '(define (f) 1)
(define (g) 2)
(define (f) 3)
(print (f))' >twice.scm
try 0 'twice.scm:3: warning: f is defined twice, before at twice.scm:1'  tower twice.scm -o twice
try 0 3                                                                 ./twice
try 65 'error: --strict: there are warnings'                            tower twice.scm --strict -o twice
try 65 'twice.scm:3: warning: f is defined twice, before at twice.scm:1' tower --whole --strict twice.scm -o twice
echo '(define-library (twice) (export f) (import (scheme base))
  (begin (define (f) 1)
         (define (f) 2)))' >twice.sld
printf '(import (scheme base) (scheme write) (twice))\n(display (f))' >uses-twice.scm
try 0 'twice.sld:3: warning: a second definition, in a library, of f'   tower uses-twice.scm -o uses-twice
try 0 2                                                                 ./uses-twice
# Our own library: what is no definition would be missing in all programs.
cp -r "$root/lib" lib-with-effect; echo '(set! %operand-rules 1)' >>lib-with-effect/errors.scm
echo 1 >nothing.scm
try 65 "lib/errors.scm:$(wc -l <lib-with-effect/errors.scm): only definitions can be in the library" "$root/build/tower-compiler" nothing.scm --library lib-with-effect/ -o nothing.c
#@ numbers-of-arguments long
# the library's procedures, which are not in the program: too few, too many, in a procedure not called
wrong_number '(define (f k) (table-ref (make-table) k)) (print "fine")' 'wrong.scm:1: warning: table-ref takes 3 arguments, here it gets 2' ''
wrong_number '(print "fine") (string-split "a b")' 'wrong.scm:1: warning: string-split takes 2 arguments, here it gets 1' 'takes 2 arguments (s separator), got 1'
wrong_number '(define (f . l) (string-upcase "a" l)) (print (f))' 'wrong.scm:1: warning: string-upcase takes 1 argument, here it gets 2' 'takes 1 argument (s), got 2'
wrong_number '(print (string-join))' 'wrong.scm:1: warning: string-join takes 2 arguments, here it gets 0' 'takes 2 arguments (strings separator), got 0'
#@ numbers-in-r7rs long
wrong_number '(import (scheme base) (scheme write)) (define (f k) (list-tail k)) (display "fine")' 'wrong number of arguments in call to list-tail' ''
wrong_number '(import (scheme base) (scheme write)) (display "fine") (list-tail (list 1))' 'wrong number of arguments in call to list-tail' 'takes 2 arguments (l k), got 1'
wrong_number "(print \"fine\") (define (g k) (if (= k 1) 'right (odd?))) (print (g 1))" 'wrong.scm:1: warning: odd? takes 1 argument, here it gets 0' ''
wrong_number '(print "fine") (let ((f parallel-map)) (f))' 'wrong number of arguments in call to parallel-map' 'takes 2 arguments (f l), got 0'
#@ inlined long
# A procedure that got inlined may also call what it was given in ways that are wrong, but not reached.
program fits.scm <<'END'
(define (both) (values 1 2))
(print (call-with-values both cons))
(define (use f x) (f x))
(print (try (lambda () (use cons (begin (print 'evaluated) 1))) condition->string))
END
for how in "tower run fits.scm" "tower fits.scm -o fits" "tower --whole fits.scm -o fits"; do
    rm -f fits
    try 0 '' $how
    if grep warning out; then failed=$((failed + 1)); echo "FAILED: no warning is right here: $how"; fi
    if [ -x fits ]; then try 0 '' ./fits; fi
    if [ "$(tr '\n' ' ' <out)" != '(1 . 2) evaluated wrong number of arguments: #<procedure cons> takes 2 arguments (a b), got 1 ' ]; then
        failed=$((failed + 1)); echo "FAILED: $how"; cat out
    fi
done
# This one was taken for small, and inlined into itself without end: the `else' that ends in an addition looked like
# the rare part of exact arithmetic, which does not count. See usual-part.
program recursive.scm <<'END'
(import (scheme base) (scheme write))
(define (q n b c)
  (if (not (< 0 n)) (+ b 1)
      (if (not (> c n)) (q (- n 1) (q (- n 1) (q (- n 1) (- b c) b) b) b) (+ b 1))))
(display (q 3 1 2))
END
try 0 '' env TOWER_MEMORY=500 tower recursive.scm -o recursive
try 0 '14' ./recursive

#@ collections
# A collection goes through all static data, so a program with much of it collects less often; one with little, as before: 15 times here.
program churn.scm <<'END'
(print (let loop ((i 0) (a '())) (if (< i 5000000) (loop (+ i 1) (cons i (if (= (remainder i 100) 0) '() a))) (length a))))
END
try 0 '' tower churn.scm -o churn
try 0 '100' ./churn
case $(TOWER_STATS=1 ./churn 2>&1 >/dev/null) in
    "collections: 1"[3-7],*) ;;
    *) TOWER_STATS=1 ./churn; echo "FAIL: a program with little static data does not collect as often as before"; failed=$((failed + 1)) ;;
esac
#@ changed-constants
# A collection looks only at the constants that have been changed. Here are some 100 pages of them. After the first collections only the ends of
# them are read, which share their pages with something else; after a change of one, that page, too.
{ echo "(define table '#("; i=0; while [ $i -lt 5000 ]; do echo "($i a (x . $i))"; i=$((i + 1)); done; echo "))"; cat <<'END'
(define (churn n) (let loop ((i 0) (a '())) (if (< i n) (loop (+ i 1) (cons i (if (= (remainder i 100) 0) '() a))) (length a))))
(churn 10000000)
(if (pair? (command-line)) (begin (set-car! (vector-ref table 2500) (list "kept")) (churn 10000000) (print (car (vector-ref table 2500)))))
END
} | program constants.scm
for gc in copying generational; do
    try 0 '' tower --gc=$gc constants.scm -o constants
    for changed in "" yes; do
        try 0 '' env TOWER_CORES=1 TOWER_STATS=1 ./constants $changed
        [ -z "$changed" ] || grep -q '^(kept)' out || { failed=$((failed + 1)); echo "FAILED: a constant that was changed, $gc"; }
        read=$(sed -n 's/^collections: \([0-9]*\),.*; \([0-9]*\) pages of constants read$/\1 \2/p' out)
        [ "${read% *}" -gt 10 ] && [ "${read#* }" -le $((150 + 10 * ${read% *})) ] || { failed=$((failed + 1)); echo "FAILED: constants are read again and again, $gc: $read"; }
    done
    try 0 '' tower --gc=$gc "$root/tests/threads/constants.scm" -o constants
    for cores in 1 3 ''; do try 0 'ok: constants that are changed' env TOWER_CORES=$cores ./constants; done
done
# Somebody else takes the signal: after the next collection we do without it.
program taken.scm <<'END'
(host-declare (c "#include <signal.h>"))
(define-host (take!) void (c "signal(SIGSEGV, SIG_DFL)"))
(define-macro (constant-vector n) `(quote ,(make-vector n 0)))
(define v (constant-vector 5000))
(define (churn n) (let loop ((i 0) (a '())) (if (< i n) (loop (+ i 1) (cons i (if (= (remainder i 100) 0) '() a))) (length a))))
(churn 2000000) (take!) (churn 2000000)
(vector-set! v 2500 (list 1 2)) (churn 2000000) (print (vector-ref v 2500))
END
try 0 '' tower taken.scm -o taken
try 0 '(1 2)' ./taken
# With a mistake in C we still end as others do, and what was written gets out.
program crash.scm <<'END'
(define-host (crash) void (c "*(volatile int *)16 = 1"))
(define (churn n) (let loop ((i 0) (a '())) (if (< i n) (loop (+ i 1) (cons i (if (= (remainder i 100) 0) '() a))) (length a))))
(churn 1000000)
(print "before")
(crash)
END
try 0 '' tower crash.scm -o crash
( ulimit -c 0; try 139 'segmentation fault' ./crash )

#@ names-in-c
# The names of procedures in C: never the same for two symbols, as others jump to them. See procedure-c-name.
program clashes.scm <<'END'
;; Names that differ only in characters that C does not have, or that look like what the compiler makes itself.
(define (f x) (list 'f x))
(define (f-checked x) (list 'f-checked x))
(define (g? x) (list 'g? x))
(define (gP x) (list 'gP x))
(define (h-r1 x) (list 'h-r1 x))
(define (h x) (cons (h-r1 x) (map h-r1 (list x))))
(define (list->vector-2 x) (list 'list->vector-2 x))
(define (%length x) (list 'my-%length x))
(print (map f '(1)) (map f-checked '(1)) (map g? '(1)) (map gP '(1)) (h 1) (list->vector-2 1) (%length 1) (length '(1 2)))
END
clashes="((f 1))((f-checked 1))((g? 1))((gP 1))((h-r1 1) (h-r1 1))(list->vector-2 1)(my-%length 1)2"
for how in "tower run clashes.scm" "tower clashes.scm -o clashes" "tower --whole clashes.scm -o clashes"; do
    rm -f clashes
    try 0 '' $how
    if [ -x clashes ]; then try 0 '' ./clashes; fi
    [ "$(cat out)" = "$clashes" ] || { failed=$((failed + 1)); echo "FAILED: $how"; cat out; }
done
#@ wrong-module
# in a module, and there from the REPL
program wrong-module.scm <<'END'
(export never not-taken through)
(define (never k) (table-has? k))
(define (not-taken k) (if (= k 1) 'right (odd?)))
(define (through) (let ((f parallel-map)) (f)))
END
wrong_number '(use "wrong-module.scm") (print "fine") (print (not-taken 1)) (through)' '' 'takes 2 arguments (f l), got 0'
echo '(use "wrong-module.scm") (print (not-taken 1)) (never 1)' >typed
try 0 'takes 2 arguments (t k), got 1' sh -c 'tower <typed 2>&1'
#@ backtraces long
# Backtraces show procedures that were inlined, in all modes, and from other modules
program inlined.scm <<'END'
(define (total l)
  (+ (car l)
     (cadr l)))
(define (show l) (print (total l)))
(show (list 1 2))
(show (list 1))
END
backtrace inlined.scm '0 in total (inlined.scm:2)' '1 in show (inlined.scm:4)' '2 in %main'
sed 's/print/display/; 1i (import (scheme base) (scheme write))' inlined.scm >inlined-r7.scm
backtrace inlined-r7.scm '0 in total (inlined-r7.scm:2)' '1 in show (inlined-r7.scm:5)' '2 in %main'
#@ backtraces-modules
echo '(export second) (define (second l) (car (cdr l)))' >inlined-part.scm
echo '(use "inlined-part.scm") (define (twice l) (+ 1 (second l))) (print (twice (list 1)))' >inlined-main.scm
backtrace inlined-main.scm '0 in second (inlined-part.scm)' '1 in twice (inlined-main.scm:1)' '2 in %main'
#@ backtraces-more long
# in a loop, at a call, and in a tail call
program inlined-loop.scm <<'END'
(define (item v i) (vector-ref v (+ i i)))
(define (last v) (let loop ((i 0) (m 0)) (if (= i (vector-length v)) m (loop (+ i 1) (item v i)))))
(print (last (vector 1 2 3)))
END
backtrace inlined-loop.scm '0 in item (inlined-loop.scm:1)' '1 in last (inlined-loop.scm:2)' '2 in %main'
echo '(define (use f) (+ 1 (f 1))) (define (try-it x) (list (use x))) (print (try-it 5))' >inlined-call.scm
backtrace inlined-call.scm '0 in use (inlined-call.scm:1)' '1 in try-it (inlined-call.scm:1)' '2 in %main'
echo '(define-record point x y) (define (norm p) (+ (point-x p) (point-y p))) (print (norm 5))' >inlined-record.scm
backtrace inlined-record.scm '0 in norm (inlined-record.scm:1)' '1 in %main'
#@ assigned
program assigns.scm <<'END'
(define (sort l) l)
(set! sort reverse)
(define (g) (set! string-append (lambda l "mine")))
(g)
(print (string-append "a" "b"))
END
try 0 'assigns.scm:3: warning: set! of string-append, a procedure of the library, which may go on calling its own' tower run assigns.scm
try 0 'mine'                                                           tower run assigns.scm
# a variable that is only assigned: probably another one was meant
# What the whole program shows to be a certain procedure is true, for an `if', too: here the handler that %guarded has captured.
program raises.scm <<'END'
(import (scheme base) (scheme write))
(define (check-raises f) (guard (e (#t (display "raised") (newline))) (f)))
(check-raises (lambda () (vector-ref (vector 1 2) 3)))
END
try 0 'raised' sh -c 'tower --whole raises.scm -o raises && ./raises'
program only-set.scm <<'END'
(define counter 0)
(define (next!)
  (set! conuter (+ counter 1))
  counter)
(print (next!) conuter)
END
for how in run "-o only-set" "--whole -o only-set"; do
    try 0 'only-set.scm:3: warning: unbound variable: conuter'          tower $how only-set.scm
    [ "$(grep -c warning out)" = 1 ] || { failed=$((failed + 1)); echo "FAILED: one warning is enough: $how"; cat out; }
done
try 0 '01' ./only-set
try 0 'warning: unbound variable: conuter' sh -c 'echo ",load \"only-set.scm\"" | tower'
program quiet.scm <<'END'
(define-macro (my-or a b) (let ((t (gensym))) `(let ((,t ,a)) (if ,t ,t ,b))))
(define (list . l) (cons 'mine l))
(define later #f)
(set! later (lambda (x y) (list x y)))
(print (my-or #f (later 1 2)) (command-line) (apply + '(1 2)) (vector-length (make-vector 3 0)))
END
tower run quiet.scm >out 2>&1; echo '(mine 1 2)()33' | cmp -s - out || { failed=$((failed + 1)); echo "FAILED: quiet.scm"; cat out; }
#@ syntax
program made.scm <<'END'
(print 1)
(print
  (cond (else)))
END
try 65 'made.scm:3: bad syntax (cond (else))' tower run made.scm
# The innermost form that the user wrote, and its line, also if it is the body of a procedure; and what an own macro made
program made.scm <<'END'
(define (f x)
  (cond ((= x 1) 1)
        (else)))
END
try 65 'made.scm:2: bad syntax (cond ((= x 1) 1) (else))' tower run made.scm
program made.scm <<'END'
(define-macro (my x) (list 'let (list (list x)) 1))
(define (f x)
  (+ 1
     (my y)))
END
try 65 'made.scm:4: bad syntax (let ((y)) 1) in (my y)' tower run made.scm
#@ syntax-of-macros
# what a macro of the library does not check fails inside of it
inside() {                              # form, message
    printf '(define g 1)\n(define (f x)\n  (print x)\n  %s)\n' "$1" >inside.scm
    try 65 "error: inside.scm:4: bad $2 in $1" tower run inside.scm; try 65 "error: inside.scm:4: bad $2 in $1" tower inside.scm -o inside
}
inside '(case 1 (1 3))'       'case: map: not a list: 1'
inside '(cond 5)'             'cond: car: not a pair: 5'
inside '(let* ((x 1) . 5) x)' 'let*: cdr: not a pair: 5'
echo '(begin 1 . 2)' >inside.scm
try 65 'error: inside.scm:1: bad begin: append-map: not a list: 2 in (begin 1 . 2)' tower run inside.scm
printf '(define-macro (second x)\n  (cadr x))\n(print\n  (second (1)))\n' >inside.scm
try 65 'error: inside.scm:4: bad second: car: not a pair: () in (second (1))' tower run inside.scm
try 65 '  0 in second (inside.scm:2): x = (1)' tower run inside.scm
printf '(define-macro (second x)\n  (error "usage: (second list), not" x))\n(print\n  (second 1))\n' >inside.scm
try 65 'error: inside.scm:4: usage: (second list), not 1 in (second 1)' tower run inside.scm
try 65 'error: inside.scm:4: usage: (second list), not 1 in (second 1)' tower inside.scm -o inside
printf '(print 1)\n(define (f c)\n  (select 5))\n' >inside.scm
try 65 'error: inside.scm:3: select: bad clause 5 in (select 5)' tower run inside.scm
printf '(print 1)\n(include "nosuch.scm")\n' >inside.scm
try 65 'error: inside.scm:2: cannot open file: "' tower run inside.scm
printf '(print 1)\n(include "inside.scm")\n' >outside.scm
try 65 'error: inside.scm:2: cannot open file: "' tower run outside.scm
#@ syntax-of-r7rs
printf '(import (scheme base)\n  (only (scheme write) wriet))\n' >inside.scm
try 65 'error: inside.scm:2: not exported by the library: wriet' tower run inside.scm
printf '(define-library (a)\n  (export f)\n  (import (scheme base)))\n(import (a))\n' >inside.scm
try 65 'error: inside.scm:2: exported but not defined: f' tower run inside.scm
printf '(import (scheme base))\n(define (f)\n  (include "nosuch.scm"))\n' >inside.scm
try 65 'error: inside.scm:3: there is no file nosuch.scm: (include "nosuch.scm")' tower run inside.scm
printf '(import\n  (scheme base))\n(import scheme write)\n' >inside.scm
try 65 'error: inside.scm:3: bad syntax: scheme' tower run inside.scm
printf '(import (scheme base))\n(define-library (a)\n  5)\n' >inside.scm
try 65 'error: inside.scm:2: bad syntax: 5' tower run inside.scm
# what cannot be read has nothing to do with the form before it
printf '(print 1)\n(print 2)\n(print "never ends)\n' >inside.scm
try 0 'error: inside.scm:3:8: end of file in the string that starts here' sh -c 'echo ",load \"inside.scm\"" | tower'
grep -q '(print 2)' out && { failed=$((failed + 1)); echo "FAILED: a mistake of the reader"; cat out; }
mistake() { echo "$1" >twice.scm; try 65 "twice.scm:1: two variables with the name \`x' in" tower run twice.scm; }
mistake '(print (let ((x 1) (y 2) (x 3)) x))'
mistake '(define (f x . x) x)'
mistake '(define (f) (define x 1) (define x 2) x)'
mistake '(print (let loop ((x 1) (x 2)) x))'
echo '(define-record-type point (make-point x) point? (x point-x))' >r7rs.scm
try 65 "r7rs.scm:1: \`define-record-type' is for R7RS programs" tower run r7rs.scm

#@ variables
# ---- Variables that are assigned and captured are shown with their values
program cells.scm <<'END'
(define (counter n) (lambda () (set! n (+ n 1)) n))
(define c (counter 5))
(c)
(describe c)
(define (f total l) (for-each (lambda (x) (set! total (+ total x))) l) (c 1) total)
(f 40 '(1 1))
END
try 70 ' n = 6'      tower run cells.scm
try 70 ' total = 42' tower run cells.scm
# The static data of a program for Gambit, which refers to other static data: written without casts (STATIC_CELLS in vm.h), in the program
# that is linked with the compiled library and in the whole one.
program data.scm <<'END'
(define l (list "a" (quote (b "c" . 1.5)) (vector 1 "d")))
(write l)
END
for way in '' --whole; do try 0 '' env TOWER_LANGUAGE= tower --gambit $way data.scm -o data; try 0 '("a" (b "c" . 1.5) #(1 "d"))' ./data; done

# ---- The macros of the library, also where the library is not read again
program macros.scm <<'END'
(define c (new-channel 1))
(define m (new-mutex))
(channel-send! c 1)
(print (parallel 1 2) (touch (future 3)) (with-mutex m 4) (select ((receive x c) x) (else 'none))
       (select ((timeout 0) 'late)))
END
try 0 '(1 2)341late' tower run macros.scm
try 0 '(1 2)341late' tower debug macros.scm

# ---- What is no port: the message says that, the backtrace what wanted one
program no-port.scm <<'END'
(define (f x) (display "a" x) 1)
(f 5)
END
try 70 'not an output port: 5'         tower run no-port.scm
try 70 ' in f (no-port.scm:1)'          tower run no-port.scm

#@ output
# ---- Output that fails
program much.scm <<'END'
(let loop ((i 0)) (print i) (loop (+ i 1)))
END
[ "$(timeout 60 tower run much.scm | head -n 1)" = 0 ] || { failed=$((failed + 1)); echo "FAILED: closed pipe"; }
if [ -c /dev/full ]; then
    try 70 'cannot write file: "stdout" (No space left on device)' sh -c 'tower run much.scm >/dev/full'
    try 70 'cannot write file: "stdout" (No space left on device)' sh -c 'tower run one.scm >/dev/full'
fi

if [ -c /dev/full ]; then
    # The last two lines: what the thread wrote cannot be flushed at the end.
    { tower run "$here/ports.scm"; echo "status $?"; } 2>&1 | sed -E 's/(lib\/[a-z]*\.scm):[0-9]+/\1:N/' >out
    diff - out <<'END' && number=$((number + 1)) || { failed=$((failed + 1)); echo "FAILED: ports.scm"; }
write-string: bad argument: 5
write-char: bad argument: "a"
write-byte: bad argument: #\a
in a handler: in an argument
x
it failed
and went on
cannot write file: "/dev/full" (No space left on device)
others can use it
error: cannot write file: "/dev/full" (No space left on device)
  0 in exit (lib/output.scm:N): code = 0, _ = #<output-port /dev/full>
status 70
END
fi

# On a terminal, one sees what a program prints when it prints it.
# This one ends only after that: when what it prints has been seen. (At the end, all is printed anyway.)
program slowly.scm <<'END'
(display "name? ")
(let loop () (if (not (file-exists? "seen")) (begin (sleep .05) (loop))))
END
if script -qec true /dev/null >/dev/null 2>&1; then
    rm -f seen; timeout 60 script -qec "tower run slowly.scm" /dev/null >slowly </dev/null & slow=$!
    while kill -0 $slow 2>/dev/null; do if grep -q '^name? ' slowly; then : >seen; fi; sleep 0.05; done
    wait $slow && number=$((number + 1)) || { failed=$((failed + 1)); echo "FAILED: a prompt is not seen"; }
fi

#@ mistakes
# Small programs with one mistake each, see there: what tower run and the REPL say.
if command -v python3 >/dev/null; then
    "$root/tests/compiler/fuzz/mistakes.py" --count 20 --modes run,repl --jobs 2 || failed=$((failed + 1))
fi

#@ kept long
"$here/parts.sh" || failed=$((failed + 1))

#@ leftovers long
# Builds that fail or are ended leave nothing behind.
if command -v python3 >/dev/null; then
    "$here/leftovers.py" || failed=$((failed + 1))
fi

#@end
[ $failed = 0 ] && echo "command line: $number tests passed"
exit $failed
