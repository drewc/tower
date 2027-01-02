# For agents that work on this fork

This is Gerbil's fork of [Tower](https://github.com/belmarca/tower). Read this first, then [README.md](README.md): the table of our changes and where each stands
upstream. For a back end read [runtime/wasm/AGENTS.md](../runtime/wasm/AGENTS.md) or [runtime/js/AGENTS.md](../runtime/js/AGENTS.md); for the compiler
`docs/OVERVIEW.md` and `docs/PIPELINE.md`; for Gerbil on Tower `docs/GERBIL.md`. What is said here is of 31 December 2026. If it and the repository disagree, believe
the repository, and correct this file.

## Direction

- **Gerbil v0.19.1**: Tower is the default bootstrap. Gernel, the shared Gerbil kernel, is the primary back end for the platforms it supports, and Tower is
  the back end for what Tower supports and Gernel does not. Gambit stays a choice beside them.
- **The gate for v0.19.1**: Gerbil's unit tests pass through Tower for WebAssembly and for JavaScript. The JavaScript is that of Tower's own back end (`--js`), never
  that of Gambit's. No release before that.
- **Tower is the minimal one**: the default bootstrap and the C back end, small. Gerbil is the maximal one. What only Gerbil needs belongs in Gerbil, or in
  `lib/gambit/`, not in Tower's core.

## Branches

| Branch | What it is |
|:--|:--|
| `gerbil-patches` | staging: upstream and all our changes, kept near what Tower will be if upstream takes all our pull requests. Gerbil pins a commit of it |
| `gerbil-app` | the release line for Gerbil web apps. It has WebAssembly work that staging has not |
| `gerbil-try-port` | where that work is being ported into staging; not published yet |
| `gerbil-try-NAME` | work in progress. A push to GitHub runs the checks, `.github/workflows/try.yml` |
| `gerbil-ci` | a push to GitHub runs Gerbil's bootstrap and the tests of its library, `.github/workflows/gerbil.yml` |
| `main` | a mirror of `main` of belmarca/tower. Nothing of ours goes there |

- The repository of record is [mighty-gerbils/tower on cons.io](https://git.cons.io/mighty-gerbils/tower). GitHub, drewc/tower, mirrors it, mainly for builds and runners.
- **Merge. Never rebase, never force a push**: Gerbil's history pins commits of these branches.
- Begin a change on a new `gerbil-try-` branch from `gerbil-patches`, in a git worktree of its own. Other agents work in other worktrees: leave theirs alone.
- Our pull requests upstream are #1, #5, #7 and #10 to #13 and #15, all open (#1, #7, #11, #12, #13 and #15 as drafts); #2, #3, #4, #6, #8 and #9 are merged. See how they are now: `gh pr list -R belmarca/tower --state all`.
- A pull request for upstream stands alone, with its tests, and has nothing that only Gerbil needs.

## Rules

- **Commits and pull requests**: no `Co-Authored-By` and no "Generated with" lines, whatever your tool wants to add.
- **Review before any push**: somebody other than the author, person or agent, reads the whole diff.
- **All of this is public.** No private details in files, commits or pull requests: no addresses, names of machines, keys, nor anything about programs that are not public.
- A change comes with a test that fails without it, and with a line in the table of [README.md](README.md).
- **`##` primitives are unchecked on purpose**, as in Gambit. Checks belong in the public procedures that call them.
- **Prefix new global names**: `wasm-` in the WebAssembly back end, `js-` in the JavaScript files, `%js-` and `%gambit-` in the libraries. The compiler's files share one
  space of names, and git does not notice when two branches define the same one.
- **Licenses**: Tower is `Apache-2.0 OR LGPL-2.1-or-later`. The JavaScript back end may port parts of Gambit's JavaScript runtime: keep their notices and mark
  them `Apache-2.0 OR LGPL-2.1-only`. In `lib/gambit/`, only `_gambit#.scm` and `_gambit-syntax#.scm` have code of Gambit's, with Marc Feeley's
  notice, under `Apache-2.0 OR LGPL-2.1-only`; code ported from Gambit goes in such a file, not into the other files.

## The machine

Local work shares one machine with 31 GB of memory with other agents.

- Scratch files go to `~/.cache/tower-scratch`, never to `/tmp`, which is memory. Set `TMPDIR` to a directory there. Remove what you made when you are done.
- Keep 30 GB of the disk free: look with `df -h ~` before a big job.
- Prefer GitHub's runners for long checks. Run a big local job through `heavy`, which waits for its turn and limits memory and time:

      ~/.cache/tower-scratch/bin/heavy make -j2
      HEAVY_LIGHT=1 ~/.cache/tower-scratch/bin/heavy make check-wasm      # small jobs: at most 3 GB
      HEAVY_LIMIT=7200 ~/.cache/tower-scratch/bin/heavy COMMAND           # more than 40 minutes

## Checks

From the root of a checkout, with GCC 11 or clang 13 or later (GCC 15 or clang 18 recommended: where the compiler has no `musttail`, programs that call often run slower); python3, and node for WebAssembly and JavaScript. Without `-j`, make uses all processors.

    make -j2                      # build, and prove that the compiler comes from nothing but a C compiler
    make quick                    # the same after an edit, in seconds; proves nothing
    make check                    # the tests for every day, check-wasm among them
    make check-long               # all others
    make check-compiler           # one suite alone; also check-library, check-r7rs, check-threads, check-modules, check-numbers ...
    make check-wasm               # WebAssembly, quick; check-wasm.all for all of it
    make check-gambit-same        # the answers of a real Gambit
    make check-gambit-mode        # Gambit mode, natively and in WebAssembly
    make check-gambit-wrong       # wrong arguments neither crash nor hang; some minutes
    make check-gambit-smp         # Gerbil's threads on several processors
    make check-install            # the installed compiler
    tests/lib/run.sh tools/compile-and-run-js                  # JavaScript: only test-files may fail
    GERBIL=../gerbil make check-gerbil-bootstrap               # Gerbil compiles itself; a checkout of its version 0.19

The last does nothing, and says so, without `GERBIL`. With `STD=1`, `TESTS=1` and `ENGINE=node` it also does the library, its tests, and all in
WebAssembly, for an hour: leave that to the runners. `check-gambit-same`, `-mode`, `-wrong`, `-smp` and the JavaScript tests are in neither `make check` nor
`make check-long`; `try.yml` runs them.
