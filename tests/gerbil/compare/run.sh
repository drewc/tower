#!/bin/sh
# run.sh gerbil-js [work] [options of measure.mjs]: builds the table app in its forms and measures them. See build.sh and measure.mjs.
here=$(cd "$(dirname "$0")" && pwd); gerbil=${1:?usage: run.sh gerbil-js [work] [--rounds n] [--browser firefox]}; shift
case $1 in ''|--*) work=$(mktemp -d); trap 'rm -rf "$work"' EXIT ;; *) work=$1; shift ;; esac
sh "$here/build.sh" "$gerbil" "$work" && node "$here/measure.mjs" site "$work/site" "$@"
