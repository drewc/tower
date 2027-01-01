;;; modules-none.scm -- WebAssembly without modules: `load' of (gambit) mentions this.
(define (%load-native path) (error "a module cannot be loaded: it is a shared object, and this is WebAssembly"))
