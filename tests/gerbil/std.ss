;; Gerbil's library, for bootstrap.sh: prints the modules that build-spec.ss names, or compiles those in MODULES, in this order.
;; TARGET=js: for Gerbil's compiler to JavaScript, from which our Gerbil in WebAssembly runs the library, too. `ffi' says that it is only for C; its macros,
;; compiled, are what other modules want.
;; Only Scheme is made: gsc is `true'. The options for gcc are of no use then, and we do not ask for them.
(import :gerbil/compiler :std/build-config)
(def (include-gambit-sharp) [])
(def (cppflags . _) "")
(def (ldflags . _) "")
(def (append-options . l) (apply string-append l))
(def (enable-shared?) #f)
(include "build-spec.ss")

(def (compile-one module)
  (compile-module (string-append module ".ss")
                  [output-dir: (path-expand "lib" (getenv "GERBIL_BUILD_PREFIX")) debug: #f optimize: #t gsc-options: []
                   (if (and js? (not (equal? module "ffi"))) [target: 'js keep-scm: #t generate-ssxi: #t invoke-gsc: #f] []) ...
                   ;; GERBIL_WASM: as gxc -gerbil-wasm, which gives cond-expand the features gerbil-wasm and gerbil-tower
                   (if (getenv "GERBIL_WASM" #f) [gerbil-wasm: #t] []) ...]))
(def js? (equal? (getenv "TARGET" "C") "js"))
(def modules (getenv "MODULES" #f))
(if modules
  (for-each (lambda (module) (displayln module) (force-output) (compile-one module)) (string-split modules #\space))
  (for-each (lambda (x)
              (cond ((string? x) (displayln "module " x))
                    ((memq (car x) '(gxc: ssi:)) (displayln "module " (cadr x)))))    ; the others are files to copy
            (build-spec)))
