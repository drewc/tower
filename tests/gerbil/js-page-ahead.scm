;; an app in several files in a page (js-page-ahead.js): what a page asks for ahead, and when. Built with --cold from a recording of this run, so
;; that "one" and "shared" have a file and a cold one; "two" is never imported
(declare (extended-bindings))
(include "gambit-modules.scm")
(define kept '())                                    ; so that the unused ones are in the program, in the cold files
(define (line . l) (for-each display l) (newline))
(%gambit-module "shared" "shared" () () (define (twice x) (* 2 x)) (define (unused-shared x) (list x (twice x))) (set! kept (cons unused-shared kept)) (line "shared runs"))
(%gambit-module "one" "one" ("shared") () (define (f) (twice 21)) (define (unused-one x) (vector x (f))) (set! kept (cons unused-one kept)) (line "one runs: " (f)))
(%gambit-module "two" "two" ("shared") () (define (g) (twice 4)) (line "two runs: " (g)))
(set! %gambit-load-file (lambda (name) (%gambit-wasm-load-file (string->utf8 name))))
(%gambit-files! "one" '("one" "shared"))
(%gambit-files! "two" '("two" "shared"))
(%gambit-run-module! "one")
(##gc)
(line "done")
