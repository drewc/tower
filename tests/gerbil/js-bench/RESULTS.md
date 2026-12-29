# Gerbil's JavaScript build and tests (upstream) against Tower's WebAssembly

Upstream: workflow gerbil-js, run 52448855959 (build) and run 52460676781 (tests, core, bench). Ours: run 52393378639 of drewc/tower (per-test artifacts tests-js-1..6, which are the same commit 8961fd2bf).

## Versions and commands

- Gerbil: git.cons.io/mighty-gerbils/gerbil.git at 8961fd2bf (a clone). Gambit: the submodule that configure fetches, at its pinned tag 05c60954211d6cde021e82f5341b6b05a967a8d6 (git.cons.io/mighty-gerbils/gambit.git).
- Changed in the runner's clone of upstream: configure's line `readonly gerbil_targets=""` is set to "js". Without it Gambit has no JavaScript runtime and the JS build fails at link (`missing or invalid linking information for module _gambit`). Also `--enable-march=x86-64-v2`, so the native build runs on any runner.
- Native: `./configure --enable-march=x86-64-v2`, then `GERBIL_BUILD_CORES=4 make`.
- JS: `GERBIL_BUILD_CORES=2 ./run.sh sh -x src/gerbil/js/build.sh $PWD/build-js`; then `npm install -g pnpm@12.4.1`, `pnpm install` and `BUILD_DIR=$PWD/build-js pnpm build` in src/gerbil/js. wget was added to the image for the REPL's codemirror download.
- Node: v26.15.1 (the bench job's node, archlinux latest in both jobs).
- Core tests (upstream): `node runtime.js`, `GERBIL_HOME=. node expander.js`, `GERBIL_HOME=. node --stack-size=3900 compiler.js` in build-js. All three exit 0 with FAILS 0.
- Std tests (upstream): `node test/std.mjs -j 2 -t 120 <files>` in src/gerbil/js, six shards from shard.py (upstream's default list and SKIP). Ours: std-test.py with ENGINE=node, `-j 4 -s i/6`, in run 52393378639.
- Bench: upstream `gsc -target js` of bench.scm and drv_g.scm, linked like build.sh's program_js and hide_names; ours: convert.py, then tower --wasm, run as `node runtime/wasm/tower.js program.wasm NAME N`. Per operation: (wall(2n) - wall(n)) / n, minimum of 5, with n multiplied by 4 until a run of n takes 0.2 s more than start-up (at most 1e9). Start-up: minimum of 5 runs with N=0.

## Tests

Upstream std: 228 files, 180 ok, 29 known failures (expected, upstream's KNOWN list), 19 FAIL. Ours: 228 files, 194 ok, 34 FAIL, 2750 cases. (The 205 quoted for ours does not match the artifacts of run 52393378639, which have 194 ok.)

| | files |
|---|---:|
| both pass | 178 |
| only upstream | 2 |
| only ours | 16 |
| neither | 32 |

- Only upstream: debug/threads-test six-test
- Only ours: encoding/zlib-test ensemble/network/connection-transport-test ensemble/network/connector-test ensemble/network/listener-test ensemble/server/config-test ensemble/svc/sys/logger-test net/http/server/mux/dynamic-test net/http/server/proxy-test net/http/server/relay-test net/http/server/server-test net/http/server/tls-test net/http/server/waf-test net/json-rpc-test net/s3/client-test net/websocket/websocket-test string/path-test
- Neither: NEITHER [upstream FAIL / ours FAIL] 7: crypto/cipher-test crypto/libcrypto-test net/http/http-test net/http/server/ban-test net/http/server/proxy-tls-test net/http/server/rate-limit-test net/websocket/socket-test NEITHER [upstream known / ours FAIL] 25: cli/getopt-test cli/multicall-test cli/print-exit-test debug/heap-test ensemble/agent-test ensemble/client-test ensemble/client/shell-test ensemble/host/addrbook/db-test ensemble/host/components-test ensemble/host/resolver/resolver-test ensemble/server/runner-test ensemble/server/server-test ensemble/server/util-test ensemble/svc/sys/cap-test ensemble/svc/sys/exec-test ensemble/svc/sys/fs-test ensemble/svc/sys/inspect-test ensemble/svc/sys/loader-test ensemble/svc/sys/logger/files-test ensemble/svc/sys/repl-test ensemble/svc/sys/resolver-test log/rotate-test misc/process-test number/prime-test sync/wg-test

Upstream's 19 FAIL: 15 with "Syntax Error: cannot find library module" (the module is not in the JS library, e.g. net/http/*, net/json-rpc, websocket, crypto/libcrypto), and 4 others (crypto/cipher-test, ensemble/network/connection-transport-test, connector-test "stopped after 120 s", svc/sys/logger-test).

Seconds, both pass: 4914 s total, ours 3493.8 s total (ratio ours/upstream 0.71). Median of per-file ratio ours/upstream: 0.65. The two sides ran at different parallelism (upstream 6 shards of -j 2, ours 6 shards of -j 4), so these seconds are not a clean speed comparison.

## Speed, ours/upstream

Median ratio over 48 benchmarks with times on both sides: 0.12. Ns per operation, sorted by ratio:

| benchmark | upstream ns | ours ns | ours/upstream |
|---|---:|---:|---:|
| table-ref-equal | 14308.3 | 30.5 | 0.00 |
| table-ref-string= | 6794.6 | 30.4 | 0.00 |
| number->string-bignum | 30043.5 | 823.4 | 0.03 |
| ##fx+ | 27.1 | 0.8 | 0.03 |
| table-iter-eq | 9154.8 | 300.2 | 0.03 |
| parameterize | 771.0 | 26.2 | 0.03 |
| bignum* | 1102.7 | 38.0 | 0.03 |
| ##unchecked-structure-ref | 28.7 | 1.0 | 0.03 |
| quotient | 9530.6 | 369.0 | 0.04 |
| closure-call | 19.5 | 1.0 | 0.05 |
| map | 464.4 | 33.8 | 0.07 |
| < | 14.7 | 1.1 | 0.08 |
| equal?-hash | 1666.0 | 127.3 | 0.08 |
| call/cc | 405.0 | 31.1 | 0.08 |
| eval | 15597.9 | 1206.3 | 0.08 |
| fxand | 12.3 | 1.0 | 0.08 |
| apply | 163.9 | 15.4 | 0.09 |
| fx+ | 11.8 | 1.2 | 0.10 |
| fx< | 11.0 | 1.1 | 0.10 |
| assq | 96.0 | 10.3 | 0.11 |
| string-append | 339.8 | 37.1 | 0.11 |
| vector-ref | 21.0 | 2.4 | 0.12 |
| read-char | 471.3 | 55.4 | 0.12 |
| cons+car+cdr | 26.8 | 3.2 | 0.12 |
| f64vector-ref | 26.1 | 3.2 | 0.12 |
| table-ref-eq | 133.8 | 17.1 | 0.13 |
| + | 15.4 | 2.0 | 0.13 |
| empty | 5.1 | 0.7 | 0.13 |
| ##structure-ref | 46.6 | 6.2 | 0.13 |
| u8vector-copy! | 147.5 | 20.5 | 0.14 |
| string-ref | 30.4 | 4.4 | 0.14 |
| write+read-datum | 58025.9 | 8541.5 | 0.15 |
| string->symbol | 159.4 | 24.2 | 0.15 |
| u8vector-ref | 15.6 | 2.7 | 0.17 |
| values | 139.8 | 27.2 | 0.19 |
| list-sort | 8803.3 | 1738.9 | 0.20 |
| write-char | 203.5 | 52.8 | 0.26 |
| assoc | 519.4 | 137.1 | 0.26 |
| thread-send-receive | 566.9 | 172.2 | 0.30 |
| read-line | 384.3 | 118.9 | 0.31 |
| mutex | 162.7 | 53.4 | 0.33 |
| fx* | 13.2 | 4.6 | 0.35 |
| * | 14.2 | 5.3 | 0.38 |
| table-grow-eq | 432.9 | 224.0 | 0.52 |
| fl+ | 31.2 | 18.1 | 0.58 |
| ##structure | 61.4 | 53.1 | 0.86 |
| ##structure-instance-of? | 20.4 | 29.4 | 1.44 |
| make-thread | 4066.4 | 338340.7 | 83.20 |

Not timed: with-exception-catcher and with-exception-catcher-raise. Ours: "Gambit's procedure is not there: with-exception-catcher"; the name has no definition in the tested snapshot d348f06 of tests/gerbil (it is defined in the current gambit-kernel.scm).

Results differ on 3 names: ##structure-instance-of? (upstream 1, ours 0; a Tower gap, or the hand-made struct type in drv_ours.scm), and the two with-exception-catcher ones. Their times are not comparable.

Start-up (node, the empty benchmark): upstream {'upstream': 0.5484177870000053, 'ours': 0.09861869100001286}.

## Sizes and build times

- Upstream native make: 1 h 43 min on the runner (02:35 to 04:18 UTC). The `upstream` artifact (native build, build-js, sources, no .git): 706 MB. The native artifact of the split job: 547 MB.
- Upstream JS build (build.sh, 2 cores): 52 min. pnpm install and build: about 1 min.
- Ours: tower make 4 min 36 s (bench job). Artifacts of run 52393378639: wasm 77 MB, std-wasm 115 MB (compressed).
- Sizes of build-js and of bench.js were not captured (the `ls` in the job printed nothing).

## Unfair to either side

- Benchmarks are whole node processes; the difference of two runs cancels start-up, but V8 (upstream) and the WebAssembly engine (ours) can hoist work out of tight loops, so the cheapest operations (1 to 2 ns) are near the noise.
- make-thread: ours 338 us against 4 us. Cause not measured. Code path: make-thread inserts into a group ring (with-groups), creates a host thread (s:make-thread), then thread-start! and thread-join!. Smallest program to test: loop N times `(thread-join! (let ((t (make-thread (lambda () i)))) (thread-start! t) t))` at N = 1e3, 1e4, 1e5, and see whether the time per thread grows.
- Upstream is a patched configure (gerbil_targets=js), not stock.
- Ours is the snapshot d348f06 (gerbil-ci) for the bench, and dde4d16 for the tests.
- Upstream runs its own SKIP list; ours runs the skip list of std-test.py.
