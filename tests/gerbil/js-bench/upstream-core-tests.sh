#!/bin/sh
# upstream-core-tests.sh <gerbil-root> <output-dir>: upstream's smoke tests of the compiled core, as its README and build.sh give
# them: runtime, expander, compiler, each run with node. Writes <output-dir>/core.txt.
set -u
root=$(cd "$1" && pwd); out=$2; mkdir -p "$out"; cd "$root/build-js"
for step in "runtime.js" "expander.js" "compiler.js"; do
    start=$(date +%s)
    case $step in
        runtime.js) node runtime.js ;;
        expander.js) GERBIL_HOME="$PWD" node expander.js ;;
        compiler.js) GERBIL_HOME="$PWD" node --stack-size=3900 compiler.js ;;
    esac > "$out/core-$step.txt" 2>&1
    echo "$step: exit $? after $(( $(date +%s) - start )) s" >> "$out/core.txt"
done
