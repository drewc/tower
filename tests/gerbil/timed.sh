# For bootstrap.sh and bootstrap-gambit.sh; $tmp is a directory
timed() {                               # name, command: and with TIMES=file a line for this file: name, seconds, seconds of all processors
    name=$1; shift; times > "$tmp/times0"; s0=$(date +%s.%N); "$@"; s1=$(date +%s.%N); times > "$tmp/times1"
    [ -z "$TIMES" ] || awk -v n="$name" -v w="$s0 $s1" 'function s(x, p) { split(x, p, "m"); return p[1] * 60 + p[2] }
        FNR == 2 { c[++k] = s($1) + s($2) } END { split(w, q, " "); printf "%s\t%.1f\t%.1f\n", n, q[2] - q[1], c[2] - c[1] }' "$tmp/times0" "$tmp/times1" >> "$TIMES"
}
