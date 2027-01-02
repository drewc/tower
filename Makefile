# make            build the compilers, and prove that they come from nothing but a C compiler
# make quick      the same after an edit, but the last good compiler compiles the sources, and nothing is proved: seconds
# make check      prove it, and run the tests for every day; make check-long: all others
# make bench      measure against C, write bench/RESULTS.md
# make fresh      forget the last good compiler: the seed makes the first one, which takes longer
# make install    copy the compiler into PREFIX (/usr/local): PREFIX/bin/tower, tower-r7rs, and PREFIX/lib/tower
# make clean
#
# The bootstrap: our interpreter written in C (seed/) runs the compiler, from source, on itself. That gives stage1.c. A native compiler, made from
# such C, compiles the compiler again, giving stage2.c, which must be the same. docs/COMPILE-TIME.md, "The development loop", has a picture.

CC      = gcc
# An option of GCC that another compiler may not have: only if this one knows it
known   = $(shell $(CC) -Werror $(1) -E -x c /dev/null >/dev/null 2>&1 && echo $(1))
# C23, or its name before the compilers agreed on one (clang before 18, gcc before 14: -std=gnu2x)
CSTD    = $(shell $(CC) -std=gnu23 -E -x c /dev/null >/dev/null 2>&1 && echo -std=gnu23 || { $(CC) -std=gnu2x -E -x c /dev/null >/dev/null 2>&1 && echo -std=gnu2x; })
CFLAGS  = $(CSTD) -O2 -Wall -Wextra -Wno-unused-parameter $(call known,-Wno-maybe-musttail-local-addr)
# Segments jump to each other with `musttail' (GCC 15), and direct functions to others with other parameters, which clang refuses: the probe
# asks for that. Without it (GCC 14 and older, clang), they
# return to a loop instead: slower, but it builds. TOWER_NO_MUSTTAIL=1 builds so anywhere, to test or to measure it.
MUSTTAIL = $(if $(TOWER_NO_MUSTTAIL),no,$(shell printf 'int g(int, int); int f(int x) { __attribute__((musttail)) return g(x, x); }' | $(CC) $(CSTD) -Werror -S -x c - -o /dev/null >/dev/null 2>&1 && echo yes))
ifneq ($(MUSTTAIL),yes)
CFLAGS += -DTOWER_TRAMPOLINE
ifneq ($(TOWER_QUIET),1)
$(warning $(CC) has no musttail between different signatures, which GCC 15 or later has: Tower builds with a trampoline, which is slower. Upgrading the compiler makes Tower faster.)
endif
endif
MODE    = $(if $(filter yes,$(MUSTTAIL)),musttail,trampoline)
# before clang 20, without these, executables are three times as large and calls slower
ifneq ($(findstring clang,$(shell $(CC) --version 2>/dev/null)),)
ifeq ($(call known,-fseparate-named-sections),)
$(warning $(CC) builds Tower, but clang 20 or later is recommended: older ones make executables three times as large)
endif
endif
unexport TOWER_GC                       # the compiler itself uses the copying collector, unless we say otherwise
# Tests and compilers write a lot, and /tmp is often memory.
export TMPDIR ?= $(CURDIR)/build/tmp
$(shell mkdir -p "$(TMPDIR)")
RUNTIME = heap control scheduler poll module system files inspect host r7rs replay

COMPILER = $(filter-out src/r7rs% src/scopes.scm src/patterns.scm src/phases.scm, $(wildcard src/*.scm)) $(wildcard lib/*.scm)
R7RS     = $(wildcard src/r7rs*.scm lib/r7rs/*.scm) src/scopes.scm src/patterns.scm src/phases.scm
HEADERS  = $(wildcard runtime/c/*.h)

GOOD = build/good/tower-compiler
# All objects by content, for the compilers, the libraries and the tests: see bin/tower. TOWER_STORE= for none; or one directory for several trees.
export TOWER_STORE ?= $(CURDIR)/build/store
STORE_MB ?= 1500
# As many C compilers at once as there are processors; tests start fewer, see below.
build/tower-compiler build/tower-r7rs build/twice library-core library-r7rs $(GOOD): export JOBS := $(or $(JOBS),$(shell nproc))

default: prove
	@$(prune)
prune = [ -z "$$TOWER_STORE" ] || tools/prune "$$TOWER_STORE" $(STORE_MB)
.DELETE_ON_ERROR:

# ---- One generation: the last good compiler, build/good/tower-compiler, compiles the sources. What it makes does all that the sources say, though its
# own code is as the last one generates it. So a change of the code generator does not compile the compilers again, only what differs in them.
# From nothing, the seed makes that good compiler.
quick: all library
	@$(prune)
	@cmp -s $$(bin/tower --archive plain).hash build/good/library.hash || echo "The C of the library has changed. If the code generator now calls procedures \
	in another way, or if frames are different: say make twice before tower run and the REPL, as the compiler itself is still made by the last good one."
	@echo "make quick: done, and nothing is proved; make does that"

all: build/tower-compiler build/tower-r7rs build/version

failed = { echo "The last good compiler, $(GOOD), cannot compile this. If the sources are right, use something that it does not know yet: make fresh." >&2; exit 1; }
$(GOOD): $(if $(wildcard $(GOOD)),,build/stage1.c build/runtime.a)
	@mkdir -p build/good
	$(link-compiler) build/stage1.c -o $@

# -O1: with -O2, gcc needs 1.7 times as long for the compilers, and they are not any faster (docs/COMPILE-TIME.md).
# -rdynamic: its symbols, for the code that the REPL loads
link-compiler = OPT=-O1 LDFLAGS=-rdynamic bin/tower
build/stage2.c: $(COMPILER) | $(GOOD)
	$(GOOD) --small src/main.scm --strict --library lib/ -o $@.new || $(failed)
	mv $@.new $@                    # if it is there, it is complete, even if a make was killed
# The compiler for R7RS programs: the same with another front end (docs/R7RS.md).
build/r7rs.c: $(COMPILER) $(R7RS) | $(GOOD)
	$(GOOD) --small src/r7rs-main.scm --strict --library lib/ -o $@.new || $(failed)
	mv $@.new $@
build/tower-compiler: build/stage2.c build/runtime.a bin/tower
	$(link-compiler) build/stage2.c -o $@.new
	mv $@.new $@
build/tower-r7rs: build/r7rs.c build/runtime.a bin/tower
	$(link-compiler) build/r7rs.c -o $@.new
	mv $@.new $@

# Compiled modules (docs/MODULES.md) are good for this compiler, library and runtime only.
build/version: build/stage2.c $(R7RS) lib/regexp.scm $(wildcard runtime/c/*)
	cat build/stage2.c $(wildcard runtime/c/*) $(R7RS) lib/regexp.scm | sha256sum | cut -c 1-64 > $@
	@# for people: the version, and the commit, with + if there are changes that are not in it
	@{ cat VERSION; [ -e .git ] && git rev-parse --short HEAD 2>/dev/null && { git diff-index --quiet HEAD -- || echo +; }; } | \
	    awk 'NR == 1 { s = $$0 } NR == 2 { s = s " " $$0 } NR == 3 { s = s $$0 } END { print s }' > build/about

# The libraries that executables are linked with, for the core language and for Scheme, so that the first of them does not have to
# wait. If their C is still the same, nothing is compiled.
# After build/twice, which may replace the compilers; only `make quick' does without it.
library: library-core library-r7rs
library-core library-r7rs: $(if $(filter quick,$(MAKECMDGOALS)),,build/twice)
library-core: all
	@bin/tower --archive plain
library-r7rs: all
	@TOWER_COMPILER=$(CURDIR)/build/tower-r7rs bin/tower --archive plain

# ---- Two generations: the compiler compiles itself. If that gives the C that it was made from, it is as if it had always been there, and it is
# the good one from now on. If not, as the code generator has changed, what it makes is a compiler for which this holds.
twice: build/twice
make = $(MAKE)                          # `make -n' would execute a whole line that says $(MAKE)
build/twice: build/tower-compiler build/tower-r7rs build/version
	build/tower-compiler --small src/main.scm --library lib/ -o $@.c
	cmp -s $@.c build/stage2.c || { \
	    $(link-compiler) $@.c -o $@.compiler && ./$@.compiler --small src/main.scm --library lib/ -o $@.again.c && cmp $@.c $@.again.c && \
	    ./$@.compiler --small src/r7rs-main.scm --library lib/ -o $@.r7rs.c && $(link-compiler) $@.r7rs.c -o $@.r7rs && \
	    mv $@.c build/stage2.c && mv $@.r7rs.c build/r7rs.c && mv $@.compiler build/tower-compiler && mv $@.r7rs build/tower-r7rs && $(make) build/version; }
	rm -f $@.*
	mkdir -p build/good
	cp build/tower-compiler $(GOOD).new && mv $(GOOD).new $(GOOD)
	cp $$(bin/tower --archive plain).hash build/good/library.hash
	touch $@

# ---- The proof: the seed writes the same C. It takes half a minute on one processor, while the others do all the rest.
prove: build/proved library
build/proved: build/stage1.c build/twice
	cmp build/stage1.c build/stage2.c
	touch $@
build/stage1.c: build/seed $(COMPILER)
	build/seed src/main.scm --small src/main.scm --strict --library lib/ -o $@.new
	mv $@.new $@
fresh:
	rm -rf build/good build/stage2.c build/r7rs.c
	$(MAKE) prove

# The installed copy is laid out as the source tree is, so that bin/tower and the compiler find their parts from where they are: the
# whole prefix can be moved. PREFIX/bin has two small scripts for that. Installing over an older copy replaces its files. What needs
# this Makefile is not installed: recording and replaying, and the compilers for the generational collector.
PREFIX ?= /usr/local
TOWERDIR ?= $(PREFIX)/lib/tower
install: all
	mkdir -p "$(DESTDIR)$(PREFIX)/bin" $(patsubst %,"$(DESTDIR)$(TOWERDIR)/%",bin build lib runtime src)
	cp -p bin/tower "$(DESTDIR)$(TOWERDIR)/bin"
	cp -p build/tower-compiler build/tower-r7rs build/version build/about build/runtime.a $(wildcard build/no-relr build/no-unique build/no-start-stop-gc build/need-ucontext) "$(DESTDIR)$(TOWERDIR)/build"
	cp -R lib/. "$(DESTDIR)$(TOWERDIR)/lib"
	cp -R runtime/c runtime/wasm runtime/js "$(DESTDIR)$(TOWERDIR)/runtime"
	# lib/ includes some of the compiler's files: eval and the front end
	cp src/*.scm src/cfg.html "$(DESTDIR)$(TOWERDIR)/src"
	cp COPYRIGHT LICENSE-* VERSION "$(DESTDIR)$(TOWERDIR)"
	tools/install-commands "$(DESTDIR)$(PREFIX)/bin" "$$(realpath -m --relative-to="$(PREFIX)/bin" "$(TOWERDIR)")"

# To record and replay runs of programs (docs/REPLAY.md). bin/tower makes it when it is needed.
# Two of them may do so at the same time: so each works on files of its own.
define make-replay
	new=$@.$$$$ && trap "rm -f $$new $$new.c" EXIT && \
	build/tower-compiler $(1) --library lib/ --replay-build -o $$new.c && \
	OPT=-O1 CFLAGS="$$CFLAGS -DREPLAY" LDFLAGS=-rdynamic bin/tower $$new.c -o $$new && mv $$new $@
endef
build/tower-replay: build/tower-compiler $(wildcard runtime/c/*.c) $(HEADERS)
	$(call make-replay,--small src/main.scm)
build/tower-r7rs-replay: build/tower-compiler $(wildcard runtime/c/*.c) $(HEADERS) build/tower-r7rs
	$(call make-replay,--small src/r7rs-main.scm)

build/seed: seed/seed.c | build
	$(CC) -std=gnu11 -O2 -Wall -Wextra $< -o $@ -lm

# Several bin/tower at once may each make these, while others link with them. So an archive or object file has its name only when it is complete.
define make-archive
	new=$@.$$$$ && trap "rm -f $$new" EXIT && ar rcs $$new $^ && mv $$new $@
endef
build/runtime.a: $(RUNTIME:%=build/%.o)
	$(make-archive)
	@# Packed relative relocations where the linker makes them and the C library's loader can run them: the GNU ld of some systems, as
	@# binutils 2.42 on ARM64, only warns that it ignores the option, and a C library before 2.36 (Ubuntu 22.04) cannot load a program that has them.
	@if printf 'int main(void){return 0;}' | LC_ALL=C $(CC) -Wl,-z,pack-relative-relocs -x c - -o build/relr >build/relr.log 2>&1 \
	    && ! grep -q 'pack-relative-relocs ignored' build/relr.log && ./build/relr 2>/dev/null; \
	    then rm -f build/no-relr; else : >build/no-relr; fi; rm -f build/relr build/relr.log
	@# binutils before 2.35 does not know `unique' sections: then a C file's tables are kept or dropped as one (IN_TABLE in vm.h)
	@if printf '.section x,"a",%%progbits,unique,1\n' | $(CC) -c -x assembler - -o build/unique.o 2>/dev/null; then rm -f build/no-unique; else : >build/no-unique; fi; rm -f build/unique.o
	@# GNU ld before 2.37 does not know start-stop-gc: it warns, each time, and keeps all tables
	@if printf 'int main(void){return 0;}' | LC_ALL=C $(CC) -Wl,-z,start-stop-gc -x c - -o build/ssgc >build/ssgc.log 2>&1 && ! grep -q 'start-stop-gc ignored' build/ssgc.log; then rm -f build/no-start-stop-gc; else : >build/no-start-stop-gc; fi; rm -f build/ssgc build/ssgc.log
	@# musl has no getcontext and the others: libucontext has them (Alpine: apk add libucontext-dev)
	@if printf '#include <ucontext.h>\nint main(void){ucontext_t c; return getcontext(&c);}\n' | $(CC) -x c - -o build/uc >/dev/null 2>&1; then rm -f build/need-ucontext; else : >build/need-ucontext; fi; rm -f build/uc

# The runtime for `tower explore`: docs/REPLAY.md.
build/explore.a: $(RUNTIME:%=build/%.explore.o) build/explore.explore.o
	$(make-archive)

# The runtime with the generational collector, and compilers that run with it, for the programs that they load: docs/GENERATIONS.md.
# bin/tower makes them when they are needed.
build/runtime-generational.a: $(RUNTIME:%=build/%.generational.o)
	$(make-archive)

build/%.generational.o: runtime/c/%.c $(HEADERS) | build mode-check
	$(CC) $(CFLAGS) -DGENERATIONAL=1 -c $< -o $@.$$$$ && mv $@.$$$$ $@

generational: build/tower-compiler-generational build/tower-r7rs-generational
build/tower-compiler-generational: build/tower-compiler build/runtime-generational.a
	$(call make-generational,--small src/main.scm)
build/tower-r7rs-generational: build/tower-r7rs build/tower-compiler build/runtime-generational.a
	OPT=-O1; export OPT; $(call make-generational,--small src/r7rs-main.scm)
define make-generational
	new=$@.$$$$ && trap "rm -rf $$new" EXIT && mkdir $$new && TOWER_GC=generational && export TOWER_GC && \
	build/tower-compiler $(1) --library lib/ -o $$new/compiler.c && \
	TOWER_PARTS=$@-parts LDFLAGS=-rdynamic bin/tower $$new/compiler.c -o $$new/compiler && mv $$new/compiler $@
endef

build/%.explore.o: runtime/c/%.c $(HEADERS) | build mode-check
	$(CC) $(CFLAGS) -DEXPLORE -c $< -o $@.$$$$ && mv $@.$$$$ $@

# Objects made for musttail and for the trampoline cannot be linked together: changing TOWER_NO_MUSTTAIL or the compiler needs a clean.
mode-check:
	@want="$(MODE)"; got=$$(cat build/mode 2>/dev/null) || got=; \
	if [ -n "$$got" ] && [ "$$got" != "$$want" ]; then echo "build/ was made for $$got, not $$want: run make clean first" >&2; exit 1; fi; \
	if [ "$$got" != "$$want" ]; then mkdir -p build; printf '%s\n' "$$want" > build/mode; fi

build/%.o: runtime/c/%.c $(HEADERS) | build mode-check
	$(CC) $(CFLAGS) -c $< -o $@.$$$$ && mv $@.$$$$ $@

build:
	mkdir -p build

# ---- Tests. `make check` is for every day: about a minute. `make check-long` has all the rest: for each night, before benchmarks,
# and for really big changes; if it finds something, bisect. Each suite can also run alone.

CHECKS = check-library check-seed check-threads check-smp check-compiler check-r7rs check-host check-modules check-low check-numbers check-cli check-projects check-debug check-wasm check-extensions check-targets
MORE = check-install check-r7rs-whole check-programs check-tutorial check-examples check-specialize check-schedules check-regexp check-cfg check-http check-replay check-stand-in

# A suite with parts (see tests/part) is as many targets, so that all of them share the processors.
WITH_PARTS = cli compiler debug modules numbers generational smp targets
parts = $(patsubst %,check-$(1).%,$(shell tests/part $(1)))
long-parts = $(patsubst %,check-$(1).%,$(shell tests/part $(1) --long))
unexport parts long-parts                # bin/tower has a variable `parts' in its environment when it calls us: make would run these for its value
define suite-with-parts
check-$(1): $(call parts,$(1))
$(call parts,$(1)) $(call long-parts,$(1)): check-$(1).%: all
	@tests/part $(1) $$*
endef
$(foreach s,$(WITH_PARTS),$(eval $(call suite-with-parts,$(s))))

# These have no parts, but know QUICK: `make check-host` is quick, `make check-host.all` is not.
WITH_QUICK = host lib low r7rs threads wasm
check-library $(WITH_QUICK:%=check-%): export QUICK := yes
$(WITH_QUICK:%=check-%.all): check-%.all: all
	@tests/part $* all

LONG = $(foreach s,$(WITH_PARTS),$(call long-parts,$(s))) $(WITH_QUICK:%=check-%.all) $(MORE)

# These use tower record, replay and explore. If it was not made before, each would make it, while others do.
check-cli.arguments check-cli.languages check-schedules: build/tower-replay build/tower-r7rs-replay build/explore.a

# Together they keep the processors busy; each starts few processes at once itself.
check-r7rs check-r7rs.all check-r7rs-whole: export JOBS := $(or $(JOBS),6)
check-%: export JOBS := $(or $(JOBS),2)
# Without -j, as many at once as there are processors; what each prints comes when it is done.
ifeq ($(filter -j% --jobserver%,$(MAKEFLAGS)),)
MAKEFLAGS += -j$(shell nproc)
endif
# make 3.81, as on macOS, reads -Otarget as options, among them -t: nothing would be built
ifneq ($(filter output-sync,$(.FEATURES)),)
MAKEFLAGS += -Otarget
endif
MAKEFLAGS += --no-print-directory

# First the libraries, with all processors: else the first tests all wait for them.
$(CHECKS) $(LONG) $(foreach s,$(WITH_PARTS),$(call parts,$(s))): library

longest = tac build/times | awk '!seen[$$3 $$4]++' | sort -rn | head -n 12        # of each part the last run
check: $(CHECKS) build/proved           # the seed works while the tests run
	@echo "All tests passed. What took longest, in seconds:"; $(longest); rm -f build/times

check-long: $(LONG) build/proved
	@echo "All long tests passed. What took longest, in seconds:"; $(longest); rm -f build/times

check-library: all             # the library's own tests, compiled
	@tests/part lib all

check-install: all             # make install from a copy of the sources; the installed compiler after its prefix has been moved
	@tests/part install all

check-programs: all            # the benchmark programs give the same results as in C
	bench/run.py --check --timeout 600 -i c-O2,tower-c
	bench/control/run.py --check
	bench/start/run.py --check

check-seed: build/seed
	@tests/part seed all

# check-compiler: old bugs; then random programs, compiled and run by the seed

# check-debug: backtraces, descriptions of values, the REPL

check-stand-in: all             # what takes the place of Gambit for Gerbil, by itself: no Gerbil is needed
	tests/gerbil/same/same.py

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
	@tests/part wasm all

check-http: all                # the web server of bench/http, with good and bad clients
	@tests/part http all

check-low: all                 # procedures on words and memory
	@tests/part low all

check-extensions: all          # programs that load others in machine code
	@tests/part extensions all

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
# All its parts are long ones, and they are what this name means: without this line it did nothing, and said that this was right.
check-generational: $(call long-parts,generational)

check-schedules: all build/explore.a   # the operations on threads, in every order; see docs/REPLAY.md
	@tests/part schedules all

explore: all build/explore.a           # the same with many more schedules; takes long
	tests/schedules/run.sh -f

# check-modules: programs in several files, compiled at once and separately

# check-numbers: exact numbers of any size, compared with Python's

# check-targets: each primitive on each target, compared with a table: tests/targets/README.md

check-r7rs-whole: all         # each program compiled with its library
	@tests/r7rs/run.sh --whole
check-r7rs: all               # section by section of the report
	@tests/part r7rs all

# Chibi-Scheme's tests for R7RS, from its sources, which you must have: make check-chibi CHIBI=directory
check-chibi: all
	tests/chibi/run.sh "$(CHIBI)"

# The compiler run by Gambit, if you have it, must also give the same bytes.
check-gambit: prove
	tests/gambit/run.scm src/main.scm --small src/main.scm --library lib/ -o build/stage1-gambit.c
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

# The compiler as WebAssembly, many programs in one process (runtime/wasm/compiler.mjs): the same files as from the native one. Minutes, 3 GB.
check-compiler-wasm: all
	@if command -v node >/dev/null; then bin/tower --wasm --core --strict src/r7rs-main.scm -o build/compiler.wasm && node tests/wasm/compiler.mjs build/compiler.wasm; \
	else echo "The compiler in WebAssembly: not tested, there is no node"; fi

# No procedure of our stand-in for Gambit crashes or hangs with wrong arguments: a million calls, but for what tests/gerbil/wrong/wrong.py names. Some minutes.
check-gambit-wrong: all
	tests/gerbil/wrong/wrong.py

# What Gerbil counts on when TOWER_CORES lets its threads run on several processors: tests/gerbil/smp/smp.py. Under a minute.
check-gambit-smp: all
	tests/gerbil/smp/smp.py

# The list of what is cold in a Gerbil program for WebAssembly (tests/gerbil/cold-runtime.txt), anew. GERBIL=directory of its sources.
gerbil-cold-list: all
	tests/gerbil/cold-list.sh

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

.PHONY: all install install generational quick check check-long check-generational $(CHECKS) $(LONG) explore check-gambit check-gsc check-gerbil check-gambit-same check-gambit-mode check-gambit-wrong check-gambit-smp check-gerbil-bootstrap fuzz bench reproduce clean mode-check
