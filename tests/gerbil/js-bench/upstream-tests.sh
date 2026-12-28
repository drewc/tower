#!/bin/sh
# upstream-tests.sh <gerbil-root> <shard> <shards> <output-dir>: upstream's JavaScript tests of the library, with its own
# test/std.mjs (node, -j 2), on shard <shard> of <shards> of the default list (shard.py). Writes <output-dir>/std-<shard>.txt
# with std.mjs's own lines, and the time of each shard. Needs the built library (build-js) and the packages (pnpm build).
set -u
root=$(cd "$1" && pwd); here=$(cd "$(dirname "$0")" && pwd); out=$4; mkdir -p "$out"
cd "$root/src/gerbil/js"
tests=$(python3 -I "$here/shard.py" "$2" "$3" "$root/src/std")
start=$(date +%s)
node test/std.mjs -j 2 -t 120 $tests > "$out/std-$2.txt" 2>&1
status=$?
echo "shard $2 of $3: exit $status, $(( $(date +%s) - start )) s, $(echo "$tests" | wc -l) files" >> "$out/std-$2.txt"
exit 0
