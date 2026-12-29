;; The compiler as a program.
;;
;;     tower program.scm -o program.c [--library dir/] [--ir] [--source]
;;     tower --repl [file.scm]
;;     tower --run program.scm argument ...
;;     tower --debug program.scm argument ...
;;     tower --profile program.scm argument ...
;;     tower --separate program.scm program         an executable from modules, see run.scm
;;     tower --separate-ir program.scm              its IR, for people changing the compiler
;;     tower --cfg program.scm [procedure] [-o file.dot|file.html] [--all]     its control-flow graphs, see cfg.scm
;;     tower --module file.scm                      only compile this module
;;     tower --compile-library library.c
;;     tower --compile-exact-library library.c      with exact numbers of any size, docs/NUMBERS.md
;;     tower --record log seed program.scm argument ...
;;     tower --replay log
;;     tower --debug-replay log

(include "../lib/all.scm")
(include "../lib/eval.scm")
(include "../lib/exact.scm")
(exact-library)                         ; programs that we run may use exact numbers
(hide-program)                          ; what follows
(include "prims.scm")
(include "declare.scm")
(include "expand.scm")
(include "arithmetic.scm")
(include "steps.scm")
(include "host.scm")
(include "host-js.scm")
(include "optimize.scm")
(include "specialize.scm")
(include "downward.scm")
(include "forwards.scm")
(include "clauses.scm")
(include "lower.scm")
(include "facts.scm")
(include "improve.scm")
(include "places.scm")
(include "complex.scm")
(include "low.scm")
(include "ir-check.scm")
(include "ir-data.scm")
(include "live.scm")
(include "image.scm")
(include "backend-c.scm")
(include "direct.scm")
(include "counted.scm")
(include "leaves.scm")
(include "host-c.scm")
(include "wasm.scm")
(include "wasm-runtime.scm")
(include "backend-wasm.scm")
(include "modules.scm")
(include "exact.scm")
(include "compile.scm")
(define compiler-language 'core)         ; for run.scm
(include "run.scm")
(include "editor.scm")
(include "repl.scm")
(include "cfg.scm")
(include "apropos.scm")
(include "debugger.scm")
(include "profile.scm")
(include "replay.scm")
(include "driver.scm")

(define (report c) (write-string (string-append "error: " (condition->string c) "\n") stderr))

(define run (program-runner compile-program report 'command-line (lambda (path arguments) arguments)))

(main compile-file report repl
      (list (cons "--run" run) (cons "--debug" (debugger run)) (cons "--profile" (profiler run))
            (cons "--separate" (program-linker compile-program exact-program? report))
            (cons "--separate-ir" (separate-ir compile-program report))
            (cons "--cfg" (cfg-command compile-program report))
            (cons "--module" (module-compiler report))
            (cons "--compile-library" (library-compiler (lambda () (compile-library #f))))
            (cons "--library-code" (library-viewer (lambda () (compile-library #f))))
            (cons "--compile-exact-library" (library-compiler (lambda () (compile-library #t))))
            (cons "--record" (recorder run)) (cons "--replay" (replayer run #f)) (cons "--debug-replay" (replayer run #t)))
      (command-line))
