#!/bin/sh
# times.sh runtime std project gxc-project [n]: gerbil-scheme's compiler (in project) and gxc as WebAssembly (in gxc-project) one after the other, n times
# each on one machine: a cold build, a build with one file changed, and serve of test-serve.mjs (ready, the first save, later saves). JS: node or bun;
# BROWSER: the browser; GERBIL_WEB_GXC: gxc's image, for the second.
here=$(cd "$(dirname "$0")" && pwd); js=${JS:-node}; image=$GERBIL_WEB_GXC; runtime=$1; std=$2; old=$3; new=$4
for i in $(seq ${5:-5}); do
    for way in old gxc; do
        if [ $way = old ]; then project=$old; unset GERBIL_WEB_GXC; r=$runtime; s=$std
        else project=$new; export GERBIL_WEB_GXC="$image"; r=$image/runtime; s=$image/std; fi
        rm -rf "$project/node_modules/.cache" "$project/dist-times"; cp "$project/src/todo.ss" "$project/todo.keep"
        # the first build that fails ends the timing: the others would fail as it did, each after a wait
        said=$("$js" "$here/web.mjs" build "$project" -o dist-times --runtime "$r" --std "$s") || { mv "$project/todo.keep" "$project/src/todo.ss"; echo "TIME $js $way $i FAILED: the build"; exit 1; }
        echo "$said" | grep 'built in' | sed "s/.*built in/TIME $js $way $i cold/"
        echo ";; times $i" >> "$project/src/todo.ss"
        "$js" "$here/web.mjs" build "$project" -o dist-times --runtime "$r" --std "$s" | grep 'built in' | sed "s/.*built in/TIME $js $way $i changed/"
        mv "$project/todo.keep" "$project/src/todo.ss"
        "$js" "$here/web.mjs" build "$project" -o dist-times --runtime "$r" --std "$s" > /dev/null
        "$js" "$here/test-serve.mjs" "$project" "$r" "$s" "$BROWSER" | sed -n "s/^ready after/TIME $js $way $i ready/p; s/^save to page shown (\([0-9]\)):/TIME $js $way $i save\1/p; s/^FAILED/TIME $js $way $i FAILED/p"
    done
done
