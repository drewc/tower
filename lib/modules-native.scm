;;; modules-native.scm -- shared objects loaded into a program built --with-modules (docs/MODULES.md)

(define (%import-modules paths) (for-each %import-module paths))
(define (%await-module path) #t)
;; Only one thread links at a time: module.c keeps lists. The mutex is one of our threads, not of the system, so that who waits for it does not hold up
;; a collection or --smp's stop of the world. It is not held while the module's top level runs, only while dlopen runs what the C of the module does at
;; load; that must not load a module.
(define %link-lock (new-mutex))
(define (%link-module path)
  (mutex-lock! %link-lock)
  (let ((found (%load-module path)))         ; it raises nothing: a symbol says what is wrong
    (mutex-unlock! %link-lock)
    found))
(define (%load-error found) found)
;; (load "file") of a program read with --gambit, when the file is a shared object: its top level runs again each time, as `load' does.
(define (%load-native path)
  (let ((found (%link-module path)))
    (if (symbol? found) (error "a module cannot be loaded:" (%load-error found)))
    (for-each (lambda (run) (run)) found)))
