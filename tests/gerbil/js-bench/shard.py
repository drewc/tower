#!/usr/bin/env python3
# shard.py <i> <n>: the tests of upstream's std that std.mjs runs by default, shard i of n (1-based), one per line.
# It mirrors the default selection of src/gerbil/js/test/std.mjs (SKIP and the *-test.ss files), so the shards add up to it.
import os, re, sys
i, n = int(sys.argv[1]), int(sys.argv[2])
src = sys.argv[3] if len(sys.argv) > 3 else "src/std"
SKIP = re.compile(r'^(ffi|interactive-test|make|shell|os/(?!socket|sockaddr)|db/postgresql|net/(ssl|smtp|repl)|'
                  r'ensemble/(network/tls|keystore/persistent)|text/markup/djot-test)\b')
tests = []
for root, _, files in os.walk(src):
    for f in files:
        if f.endswith("-test.ss"):
            rel = os.path.relpath(os.path.join(root, f), src)[:-3]
            tests.append(rel)
tests = sorted(t for t in tests if not SKIP.search(t))
for k, t in enumerate(tests):
    if k % n == i - 1:
        print(t)
