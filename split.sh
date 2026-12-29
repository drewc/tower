#!/bin/bash
# split.sh OUT N NAME=GERBIL-DIRECTORY ...: what a module of Gerbil costs in gsc -c, and in gcc on that C, for each Gambit; N samples, in turns
out=$1 n=$2; shift 2; mkdir -p "$out"; out=$(realpath "$out"); w=$(mktemp -d)
for g; do d=$(realpath "${g#*=}"); eval "$(echo "D_${g%%=*}")=\$d"; done
first=${1#*=}; first=$(realpath "$first")
for f in gerbil/compiler/optimize-call~0 gerbil/runtime/table~0; do s=$(find "$first/src" "$first/bootstrap" -path "*$f.scm" 2>/dev/null | head -1); [ -n "$s" ] || { echo "no $f"; exit 1; }; cp "$s" "$w"; done
for k in $(seq "$n"); do for g; do
    v=${g%%=*}; d=$(realpath "${g#*=}")/build; mkdir -p "$w/$v"
    for s in "$w"/*.scm; do b=$(basename "$s" .scm); cd "$w/$v"; cp "$s" .
        t() { /usr/bin/time -a -o "$out/raw" -f "$v $b $1 %U %e %M" "${@:2}" > "$w/log" 2>&1 || { cat "$w/log"; exit 1; }; }
        export CORCXXFLAGS_GAMBUILD="$("$d/bin/gambuild-C" CORCXXFLAGS_GAMBUILD) -mno-vzeroupper"
        t gsc "$d/bin/gsc" -:~~="$d" -c -e '(include "~~lib/_gambit#.scm")' "$b.scm"
        t gcc "$d/bin/gsc" -:~~="$d" -verbose -obj "$b.c"
        if [ "$k" = 1 ]; then
            c=$(grep '^gcc' "$w/log" | tail -1); [ -n "$c" ] || { cat "$w/log"; exit 1; }; echo "$v $b $c" >> "$out/commands"
            eval "${c/ -c -o \'$b.o\'/ -E -P -o \'$b.i\'}"; echo "$v $b $(stat -c %s "$b.c") $(stat -c %s "$b.i") $(size "$b.o" | tail -1 | cut -f1) $(sha256sum < "$b.c" | cut -c1-12)" >> "$out/sizes"
        fi
    done
done; done
python3 -I - "$out" <<'P'
import sys,collections,statistics as S
d=collections.defaultdict(list)
for l in open(sys.argv[1]+'/raw'):
    v,b,s,u,e,m=l.split(); d[b,s,v].append((float(u),float(e),int(m)))
for k in sorted(d): x=d[k]; print('%-18s %-4s %-6s user'%k,' '.join('%.2f'%i[0] for i in x),' median %.2f  %d MB'%(S.median(i[0] for i in x),max(i[2] for i in x)//1024))
print('sizes: build module .c preprocessed .text sha'); print(open(sys.argv[1]+'/sizes').read())
P
