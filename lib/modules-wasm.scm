;;; modules-wasm.scm -- side modules (docs/SIDE-MODULES.md): wait for their files while other threads run. Only programs for WebAssembly that are built for
;;; modules (--with-modules, --base) have it.

;; paths: of .wasm files, in the order in which they have to run. All are fetched at once. A thread that comes while another one runs a
;; module waits for it; one of the two modules that import each other finds the first one as far as it is.
(define (%import-modules paths)
  (for-each %fetch-module paths)
  (for-each %await-module paths)
  (for-each %import-module paths))

;; A list for a path: only fetched.
(define (%fetch-module path) (%load-module (list path)))

;; The loader starts to fetch it, unless it has: then the number of a promise, waited for as a file is (see lib/js.scm); 0 when it is there.
(define (%await-module path)
  (let ((n (%fetch-module path)))
    (if (> n 0) (begin (wait-for-input (+ #x1000000 n)) (%await-module path)))))

(define (%link-module path) (%load-module path))
(define (%load-error found) (symbol->string found))
(define (%load-native path) (error "a module cannot be loaded: it is a shared object, and this is WebAssembly"))
