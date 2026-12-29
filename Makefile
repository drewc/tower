# make            build the compiler, starting from nothing but a C compiler
# make quick      the same after an edit, but by the last compiler and not by the seed: some seconds
# make check      run all the tests
# make bench      measure against C, write bench/RESULTS.md
# make clean
#
# The bootstrap: our interpreter written in C (seed/) runs the compiler, from
# source, on itself. That gives stage1.c, and from it a native compiler. This
# one compiles the compiler again, giving stage2.c, which must be the same.

CC      = gcc
CFLAGS  = -std=gnu23 -O2 -ffp-contract=off -Wall -Wextra -Wno-unused-parameter -Wno-maybe-musttail-local-addr
unexport TOWER_GC                       # the compiler itself uses the copying collector, unless we say otherwise
# Tests and compilers write a lot, and /tmp is often memory.
export TMPDIR ?= $(CURDIR)/build/tmp
$(shell mkdir -p "$(TMPDIR)")
RUNTIME = heap control scheduler poll module system files inspect host r7rs replay

COMPILER = $(filter-out src/r7rs% src/scopes.scm src/patterns.scm src/phases.scm, $(wildcard src/*.scm)) $(wildcard lib/*.scm)
R7RS     = $(wildcard src/r7rs*.scm lib/r7rs/*.scm) src/scopes.scm src/patterns.scm src/phases.scm
HEADERS  = $(wildcard runtime/c/*.h)

default: all library
all: build/tower-compiler build/version build/tower-r7rs

# The libraries that executables are linked with, for the core language and for Scheme, so that the first of them does not have to
# wait. If their C is still the same, nothing is compiled.
library: export JOBS := $(or $(JOBS),$(shell nproc))
library: all
	bin/tower --archive plain
	TOWER_COMPILER=$(CURDIR)/build/tower-r7rs bin/tower --archive plain

.DELETE_ON_ERROR:

# -O1: with -O2, gcc needs 1.7 times as long for the compiler, and it is not any faster (docs/COMPILE-TIME.md).
STAGE1 = build/stage1.c
build/tower-compiler: $(STAGE1) build/runtime.a bin/tower
	TOWER_PARTS=build/compiler-parts OPT=-O1 LDFLAGS=-rdynamic bin/tower $(STAGE1) -o $@.new        # its symbols, for the code that the REPL loads
	./$@.new src/main.scm --library lib/ -o build/stage2.c
	cmp $(STAGE1) build/stage2.c
	rm -f build/version
	mv $@.new $@

build/stage1.c: build/seed $(COMPILER)
	build/seed src/main.scm src/main.scm --strict --library lib/ -o $@.new
	mv $@.new $@                    # if it is there, it is complete, even if a make was killed

# `make quick' has another stage 1, with the same text. The last good compiler makes a new one, and that writes it; so it does
# not matter if the last one generates other code. Parts that are the same as last time are not compiled again. The seed is
# not asked whether it agrees: `make' does that, as build/stage1.c is then still the old one.
quick:
	@$(MAKE) --no-print-directory STAGE1=build/quick/stage1.c || \
	    { echo "make quick: failed; build/tower-compiler is still one that works. If the sources are right, use make, which starts from the seed." >&2; exit 1; }
	@echo "make quick: done, but not from the seed; make does that"

build/quick/stage1.c: $(COMPILER) | build/runtime.a
	mkdir -p build/quick/by-last
	build/tower-compiler src/main.scm --library lib/ -o build/quick/by-last/stage1.c
	TOWER_PARTS=build/compiler-parts OPT=-O1 LDFLAGS=-rdynamic bin/tower build/quick/by-last/stage1.c -o build/quick/tower-compiler
	build/quick/tower-compiler src/main.scm --strict --library lib/ -o $@.new
	mv $@.new $@

# The compiler for R7RS programs: the same with another front end (docs/R7RS.md).
build/tower-r7rs: build/tower-compiler build/version $(R7RS)
	TOWER_PARTS=build/r7rs-parts OPT=-O1 LDFLAGS=-rdynamic bin/tower --core --strict src/r7rs-main.scm -o $@

# Compiled modules (docs/MODULES.md) are good for this compiler, library and runtime only. It never has
# the version of another: there is none while the compiler is being replaced, and the new one comes at once.
build/version: build/tower-compiler $(R7RS) lib/regexp.scm
	cat $(STAGE1) $(wildcard runtime/c/*) $(R7RS) lib/regexp.scm | sha256sum | cut -c 1-64 > $@
	@# for people: the version, and the commit, with + if there are changes that are not in it
	@{ cat VERSION; git rev-parse --short HEAD 2>/dev/null && { git diff-index --quiet HEAD -- || echo +; }; } | \
	    awk 'NR == 1 { s = $$0 } NR == 2 { s = s " " $$0 } NR == 3 { s = s $$0 } END { print s }' > build/about

# To record and replay runs of programs (docs/REPLAY.md). bin/tower makes it when it is needed.
# Two of them may do so at the same time: so each works on files of its own.
define make-replay
	new=$@.$$$$ && trap "rm -f $$new $$new.c" EXIT && \
	build/tower-compiler $(1) --library lib/ --replay-build -o $$new.c && \
	OPT=-O1 CFLAGS="$$CFLAGS -DREPLAY" LDFLAGS=-rdynamic bin/tower $$new.c -o $$new && mv $$new $@
endef
build/tower-replay: build/tower-compiler $(wildcard runtime/c/*.c) $(HEADERS)
	$(call make-replay,src/main.scm)
build/tower-r7rs-replay: build/tower-compiler $(wildcard runtime/c/*.c) $(HEADERS) build/tower-r7rs
	$(call make-replay,src/r7rs-main.scm)

build/seed: seed/seed.c | build
	$(CC) -std=gnu11 -O2 -Wall -Wextra $< -o $@ -lm

build/runtime.a: $(RUNTIME:%=build/%.o)
	rm -f $@
	ar rcs $@ $^

# The runtime for `tower explore`: docs/REPLAY.md.
build/explore.a: $(RUNTIME:%=build/%.explore.o) build/explore.explore.o
	rm -f $@
	ar rcs $@ $^

# The runtime with the generational collector, and compilers that run with it, for the programs that they load: docs/GENERATIONS.md.
# bin/tower makes them when they are needed.
build/runtime-generational.a: $(RUNTIME:%=build/%.generational.o)
	rm -f $@
	ar rcs $@ $^

build/%.generational.o: runtime/c/%.c $(HEADERS) | build
	$(CC) $(CFLAGS) -DGENERATIONAL=1 -c $< -o $@

generational: build/tower-compiler-generational build/tower-r7rs-generational
build/tower-compiler-generational: build/tower-compiler build/runtime-generational.a
	$(call make-generational,src/main.scm)
build/tower-r7rs-generational: build/tower-r7rs build/tower-compiler build/runtime-generational.a
	OPT=-O1; export OPT; $(call make-generational,src/r7rs-main.scm)
define make-generational
	new=$@.$$$$ && trap "rm -rf $$new" EXIT && mkdir $$new && TOWER_GC=generational && export TOWER_GC && \
	build/tower-compiler $(1) --library lib/ -o $$new/compiler.c && \
	TOWER_PARTS=$@-parts LDFLAGS=-rdynamic bin/tower $$new/compiler.c -o $$new/compiler && mv $$new/compiler $@
endef

build/%.explore.o: runtime/c/%.c $(HEADERS) | build
	$(CC) $(CFLAGS) -DEXPLORE -c $< -o $@

build/%.o: runtime/c/%.c $(HEADERS) | build
	$(CC) $(CFLAGS) -c $< -o $@

build:
	mkdir -p build

# ---- Tests. `make check` is for every day: about a minute. `make check-long` has all the rest: for each night, before benchmarks,
# and for really big changes; if it finds something, bisect. Each suite can also run alone.

CHECKS = check-library check-seed check-threads check-compiler check-r7rs check-host check-modules check-low check-numbers check-cli check-projects check-debug
MORE = check-programs check-tutorial check-examples check-specialize check-schedules check-regexp check-cfg check-http check-replay check-wasm

# A suite with parts (see tests/part) is as many targets, so that all of them share the processors.
WITH_PARTS = cli compiler modules numbers generational
parts = $(patsubst %,check-$(1).%,$(shell tests/part $(1)))
long-parts = $(patsubst %,check-$(1).%,$(shell tests/part $(1) --long))
define suite-with-parts
check-$(1): $(call parts,$(1))
$(call parts,$(1)) $(call long-parts,$(1)): check-$(1).%: all
	@tests/part $(1) $$*
endef
$(foreach s,$(WITH_PARTS),$(eval $(call suite-with-parts,$(s))))

# These have no parts, but know QUICK: `make check-host` is quick, `make check-host.all` is not.
WITH_QUICK = host lib low r7rs threads
check-library $(WITH_QUICK:%=check-%): export QUICK := yes
$(WITH_QUICK:%=check-%.all): check-%.all: all
	@tests/part $* all

LONG = $(foreach s,$(WITH_PARTS),$(call long-parts,$(s))) $(WITH_QUICK:%=check-%.all) $(MORE)

# These use tower record, replay and explore. If it was not made before, each would make it, while others do.
check-cli.arguments check-cli.languages check-schedules: build/tower-replay build/tower-r7rs-replay build/explore.a

# Together they keep the processors busy; each starts few processes at once itself.
check-r7rs check-r7rs.all: export JOBS := $(or $(JOBS),6)
check-%: export JOBS := $(or $(JOBS),2)
# Without -j, as many at once as there are processors; what each prints comes when it is done.
ifeq ($(filter -j% --jobserver%,$(MAKEFLAGS)),)
MAKEFLAGS += -j$(shell nproc)
endif
MAKEFLAGS += -Otarget --no-print-directory

# First the libraries, with all processors: else the first tests all wait for them.
$(CHECKS) $(LONG) $(foreach s,$(WITH_PARTS),$(call parts,$(s))): library

check: $(CHECKS)
	@echo "All tests passed. What took longest, in seconds:"; sort -rn build/times | head -n 12; rm -f build/times

check-long: $(LONG)
	@echo "All long tests passed. What took longest, in seconds:"; sort -rn build/times | head -n 12; rm -f build/times

check-library: all             # the library's own tests, compiled
	@tests/part lib all

check-programs: all            # the benchmark programs give the same results as in C
	bench/run.py --check --timeout 600 -i c-O2,tower-c
	bench/control/run.py --check
	bench/start/run.py --check

check-seed: build/seed
	@tests/part seed all

# check-compiler: old bugs; then random programs, compiled and run by the seed

check-debug: all                # backtraces, descriptions of values, the REPL
	@tests/part debug all

check-cfg: all                  # control-flow graphs, as DOT and as a page
	@tests/part cfg all

check-replay: all build/tower-replay build/tower-r7rs-replay               # record, replay, go back
	@tests/part replay all

check-specialize: all           # partial evaluation: residual programs, limits, messages
	@tests/part specialize all

check-regexp: all               # regular expressions, compared with Python's
	@tests/part regexp all

check-host: all                # calling C and being called by it
	@tests/part host all

check-wasm: all                # WebAssembly in node; tests/wasm/run.sh knows other engines, and browsers, too
	@if command -v node >/dev/null; then tests/part wasm all; else echo "WebAssembly: not tested, there is no node"; fi

check-http: all                # the web server of bench/http, with good and bad clients
	@tests/part http all

check-low: all                 # procedures on words and memory
	@tests/part low all

check-projects: all            # projects of others: versions, hashes, vendor
	@tests/part projects all
# check-cli: bin/tower: mistakes of all kinds must give helpful messages

check-examples: all            # the larger programs in examples/
	@tests/part examples all

check-tutorial: all            # the examples of docs/TUTORIAL.md, REPL.md and LANGUAGES.md
	tests/tutorial/run.py

check-threads: all
	@tests/part threads all

# check-generational: the other garbage collector: the other suites once more, most of them in `make check-long'
$(call parts,generational) $(call long-parts,generational): generational

check-schedules: all build/explore.a   # the operations on threads, in every order; see docs/REPLAY.md
	@tests/part schedules all

explore: all build/explore.a           # the same with many more schedules; takes long
	tests/schedules/run.sh -f

# check-modules: programs in several files, compiled at once and separately

# check-numbers: exact numbers of any size, compared with Python's

check-r7rs: all               # section by section of the report
	@tests/part r7rs all

# Chibi-Scheme's tests for R7RS, from its sources, which you must have: make check-chibi CHIBI=directory
check-chibi: all
	tests/chibi/run.sh "$(CHIBI)"

# The compiler run by Gambit, if you have it, must also give the same bytes.
check-gambit: all
	tests/gambit/run.scm src/main.scm src/main.scm --library lib/ -o build/stage1-gambit.c
	cmp build/stage1.c build/stage1-gambit.c

# The other way round: does Gambit's compiler, compiled by Tower, still write the same C? GAMBIT=directory of its sources;
# GSC=a gsc built from these sources, if they are not those that we have checksums of.
check-gsc: all
	tests/gambit-compiler/run.sh

# Programs in Gerbil, a language on top of Gambit, compiled by its own compiler and then by Tower instead of Gambit. GERBIL=directory of its
# sources, version 0.19, after its build.sh. With times: tests/gerbil/run.sh --times
check-gerbil: all
	@tests/part gerbil all

# Our stand-in for Gambit answers some 4400 questions as Gambit does, whose answers are kept, except for the differences in tests/gerbil/same/known.txt. Half a minute.
check-gambit-same: all
	tests/gerbil/same/same.py

# Tower's --gambit reads and treats special objects and lambda lists as Gambit does: tests/gambit-mode/run.py, the questions in its .scm files. Several seconds.
check-gambit-mode: all
	tests/gambit-mode/run.py
	@if command -v node >/dev/null; then tests/gambit-mode/run.py --wasm; else echo "Gambit mode in WebAssembly: not tested, there is no node"; fi

# No procedure of our stand-in for Gambit crashes or hangs with wrong arguments: a million calls, but for what tests/gerbil/wrong/wrong.py names. Some minutes.
check-gambit-wrong: all
	tests/gerbil/wrong/wrong.py

# Gerbil's compiler, compiled by Tower, compiles itself: docs/GERBIL.md. GERBIL=directory of a checkout of its version 0.19. Five minutes.
# STD=1: its library, too; TESTS=1: and the tests of the library; ENGINE=node: all this in WebAssembly as well. An hour then.
check-gerbil-bootstrap: all
	tests/gerbil/bootstrap.sh

# More random programs. The same numbers are always the same programs, so go on
# where the last run stopped: make fuzz FIRST=100000 COUNT=5000
FIRST = 10000
COUNT = 2000
fuzz: all
	tests/compiler/fuzz/run.sh $(FIRST) $(COUNT)

bench: all
	bench/run.py

# The same bytes from every C compiler, in every directory? Takes a while.
reproduce:
	tools/reproduce

clean:
	rm -rf build

.PHONY: all generational quick check check-long check-generational $(CHECKS) $(LONG) explore check-gambit check-gsc check-gerbil check-gambit-same check-gambit-mode check-gambit-wrong check-gerbil-bootstrap fuzz bench reproduce clean
