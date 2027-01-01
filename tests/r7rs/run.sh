#!/bin/sh
# R7RS compliance tests, by section of the report:
#
#     tests/r7rs/run.sh [-v] [section...]          for example: run.sh 4.3 6.2
#     tests/r7rs/run.sh -x [section...]            compile them all to executables
#     tests/r7rs/run.sh --whole [section...]       each compiled with its library, as by tower --whole: src/kinds.scm works only there
#     tests/r7rs/run.sh -w "command" [section...]  run them with another Scheme
#
# -v shows the known deviations. JOBS programs run at a time (4).
#
# The sections run with `tower run', which has the library already: to compile it
# with each program would take ten times as long as all the rest. The code of the program
# is the same but for the calls of library procedures. Those called tower-..., about our
# own libraries, are executables: they contain threads, and the evaluator. So is `6.11-messages',
# as executables have tables of texts of their own. `endings' is about how
# programs end, `ways' runs the examples and rules with `load', in the REPL and with --r7rs, `reading' reads random texts, `writing' writes random data, `tail' loops through
# every tail position, with little memory.
#
# To check the tests themselves, run them with others. Not everything works there:
# some reject a whole program because of one form. docs/R7RS.md tells how they compare.
#
#     tests/r7rs/run.sh -w "guile --r7rs --no-auto-compile -x .sld -L tests/r7rs"
#     tests/r7rs/run.sh -w "gsi -:r7rs,search=tests/r7rs"

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
verbose= with= executables= whole= limit=180
while :; do
    case $1 in
        -v) verbose=1; shift ;;
        -w) with=$2; shift 2 ;;
        -x) executables=-x; shift ;;
        --whole) whole=1; shift ;;
        *)  break ;;
    esac
done
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM                  # with the line above: clean up then, too

if [ "$whole" ]; then                       # the command compiles a program, and runs it
    cat >"$tmp/whole-run" <<END
program=\$1; shift; out=\$(mktemp "$tmp/whole.XXXXXX")
OPT=\${OPT:--O0} "$root/bin/tower" --whole "\$program" -o "\$out" && timeout 180 "\$out" "\$@"
END
    with="sh $tmp/whole-run" limit=1200        # that is for gcc, too
fi

# Run one test program, leave its output in $tmp/section.out. The tests of
# files work in $tmp, given as argument.
cat >"$tmp/one" <<END
section=\$(basename "\$1" .scm); section=\${section%.sh} with="$with"
case $executables\$section in 6.11-messages) ;; [0-9]*|srfi-*) [ -n "\$with" ] || with="env OPT=\${OPT:--O0} $root/bin/tower run" ;; esac
exec >"$tmp/\$section.out" 2>&1
case \$section in endings|ways|reading|writing|steps|tail) sh "\$1" $executables || echo "status \$?"; exit ;; esac
if [ -n "\$with" ]; then
    cd "$here"; TOWER_TEST=yes timeout $limit \$with "\$1" "$tmp" </dev/null || echo "status \$?"
else
    OPT=\${OPT:--O1} timeout 1200 "$root/bin/tower" "\$1" -o "$tmp/\$section" &&
    cd "$here" &&                       # where eval finds libraries
    case \$section in tower-*)          # on several numbers of cores; show the first that fails, or the last
        for cores in 1 3; do
            TOWER_CORES=\$cores timeout 180 "$tmp/\$section" "$tmp" >"$tmp/cores" 2>&1 </dev/null ||
                { status=\$?; cat "$tmp/cores"; echo "status \$status, cores: \$cores"; exit; }
        done ;;
    esac &&
    case \$section in tower-eval)       # it contains the front end, in another way than one with a separate library
        OPT=-O0 "$root/bin/tower" --whole "\$1" -o "$tmp/whole" && timeout 180 "$tmp/whole" >"$tmp/whole.out" 2>&1 </dev/null ||
            { status=\$?; cat "$tmp/whole.out"; echo "status \$status, with --whole"; exit; } ;;
    esac &&
    TOWER_TEST=yes timeout 180 "$tmp/\$section" "$tmp" </dev/null || echo "status \$?"
fi
END

files=
for f in "$here"/[0-9]*.scm "$here"/srfi-*.scm "$here"/tower-*.scm "$here/endings.sh" "$here/ways.sh" "$here/reading/reading.sh" "$here/writing/writing.sh" "$here/steps/steps.sh" "$here/tail/tail.sh"; do
    [ $# = 0 ] && [ "$QUICK" ] && case $f in */6.11-messages.scm|*/6.1-random.scm|*/[0-9]*.scm|*/srfi-1.scm|*/srfi-69.scm) ;; *) continue ;; esac
    [ $# = 0 ] && [ -n "$with" ] && case $f in *.sh) continue ;; */tower-*) [ "$whole" ] || continue ;; esac
    [ $# = 0 ] && files="$files $f"
    for s in "$@"; do case $(basename "$f") in "$s"*) files="$files $f" ;; esac; done
done
jobs=${JOBS:-4}
printf "%s\n" $files | JOBS=1 xargs -P "$jobs" -I{} sh "$tmp/one" {}

passed=0 deviations=0 failed=0
printf '%-22s %7s %11s %7s\n' section passed deviations failed
for f in $files; do
    section=$(basename "$f" .scm); section=${section%.sh}
    out=$tmp/$section.out
    counts=$(sed -n 's/^\([0-9]*\) passed, \([0-9]*\) known deviations, \([0-9]*\) failed$/\1 \2 \3/p' "$out")
    if [ -n "$counts" ]; then
        set -- $counts
        printf '%-22s %7s %11s %7s\n' "$section" $1 $2 $3
        passed=$((passed + $1)) deviations=$((deviations + $2)) failed=$((failed + $3))
        grep -v ' passed, ' "$out" | if [ -n "$verbose" ]; then cat; else grep -v '^  known deviation\|^warning: '; fi
    else
        printf '%-22s did not finish\n' "$section"
        failed=$((failed + 1))
        tail -n 20 "$out" | sed 's/^/    /'
    fi
done
printf '%-22s %7s %11s %7s\n' total $passed $deviations $failed
[ $failed = 0 ]
