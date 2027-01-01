;; The compiler for R7RS programs, a program of its own (see docs/R7RS.md):
;;
;;     tower-r7rs program.scm -o program.c [--library dir/] [--ir]
;;     tower-r7rs --run program.scm argument ...
;;     tower-r7rs --debug program.scm argument ...
;;     tower-r7rs --record log seed program.scm argument ...
;;     tower-r7rs --replay log
;;     tower-r7rs --debug-replay log
;;     tower-r7rs --repl [file ...]
;;     tower-r7rs --separate program.scm program
;;     tower-r7rs --extension program.scm program.so
;;     tower-r7rs --to stage program.scm [-o file]
;;     tower-r7rs --cfg program.scm [procedure] [-o file.dot|file.html] [--all]
;;     tower-r7rs --compile-library library.c

(include "../lib/all.scm")
(include "../lib/eval.scm")
(include "../lib/exact.scm")
(exact-library)
(include "../lib/r7rs/all.scm")
(hide-program)                          ; what follows; programs that we run use the above
(include "prims.scm")
(include "checks.scm")
(include "target.scm")
(include "declare.scm")
(include "expand.scm")
(include "arithmetic.scm")
(include "steps.scm")
(include "host.scm")
(include "host-js.scm")
(include "optimize.scm")
(include "downward.scm")
(include "forwards.scm")
(include "clauses.scm")
(include "lower.scm")
(include "facts.scm")
(include "thread.scm")
(include "improve.scm")
(include "inline.scm")
(include "kinds.scm")
(include "places.scm")
(include "complex.scm")
(include "low.scm")
(include "live.scm")
(include "blocks.scm")
(include "segments.scm")
(include "cut.scm")
(include "settle.scm")
(include "segment-data.scm")
(include "image.scm")
(include "backend-c.scm")
(include "direct.scm")
(include "direct-c.scm")
(include "counted.scm")
(include "leaves.scm")
(include "doubles.scm")
(include "host-c.scm")
(include "wasm.scm")
(include "wasm-runtime.scm")
(include "backend-wasm.scm")
(include "wasm-module.scm")
(include "wasm-cold.scm")
(include "wasm-pack.scm")
(include "direct-wasm.scm")
(include "ir-check.scm")
(include "ir-data.scm")
(include "nodes.scm")
(include "modules.scm")
(include "exact.scm")
(include "compile.scm")
(include "backend-js.scm")
(define compiler-language 'r7rs)         ; or r7rs-strict, r7rs-gambit, see src/r7rs-compile.scm; for run.scm
(include "run.scm")
(include "profile.scm")
(include "editor.scm")
(include "repl.scm")
(include "cfg.scm")
(include "apropos.scm")
(include "debugger.scm")
(include "replay.scm")
(include "r7rs-names.scm")
(include "r7rs-syntax.scm")
(include "scopes.scm")
(include "patterns.scm")
(include "r7rs.scm")
(include "phases.scm")
(include "r7rs-host.scm")
(include "../lib/r7rs/environments.scm")
(include "r7rs-project.scm")
(include "r7rs-compile.scm")
(include "lazy-eval.scm")
(include "r7rs-repl.scm")
(include "r7rs-apropos.scm")
(include "r7rs-specialize.scm")
(include "driver.scm")
(include "state.scm")
(include "compiler.scm")

(set! %uncaught r7:uncaught)
(define run
  (program-runner compile-r7rs-program r7:report 'r7:command-line
                  (lambda (path arguments) (map utf8->text (cons path arguments)))))

(main compile-r7rs-file r7:report
      r7rs-repl
      (list (cons "--run" run)
            (cons "--profile" (profiler run))
            (cons "--separate" (program-linker compile-r7rs-separate (lambda () #f) r7:report))
            (cons "--extension" (extension-maker compile-r7rs-extension r7:report))
            (cons "--to" (stage-writer compile-r7rs-separate r7:report))
            (cons "--cfg" (cfg-command (lambda (path) (set! mark-form mark-call-line) (compile-r7rs-separate path)) r7:report))
            (cons "--compile-library" (library-compiler compile-r7rs-library))
            (cons "--library-code" (library-viewer compile-r7rs-library))
            (cons "--project" report-project)
            (cons "--debug" (debug-r7rs run))
            (cons "--record" (recorder run)) (cons "--replay" (replayer run #f)) (cons "--debug-replay" (debug-recorded-r7rs run)))
      (command-line))
