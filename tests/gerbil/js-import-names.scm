;;; js-import-names.scm: import() of a literal name in a text. A bare name stays an import() in prog.js, which finds a package from there; a relative one is
;;; found from tower.js, as before. What it prints is in js-import-names.out. known-texts.sh runs it.
(declare (extended-bindings))
(define (show . l) (for-each (lambda (x) (write x) (display " ")) l) (newline))
(define bare (##host-function-memoized (##inline-host-expression "/*host-function*/@1@" '#&"(() => (import('tower-test-bare').then((m) => m.word)))")))
(define scoped (##host-function-memoized (##inline-host-expression "/*host-function*/@1@" '#&"(() => (import(\"@tower-test/scoped\").then((m) => m.word)))")))
(define builtin (##host-function-memoized (##inline-host-expression "/*host-function*/@1@" '#&"((_1) => (import('node:path').then((m) => m.basename(_1))))")))
(define near (##host-function-memoized (##inline-host-expression "/*host-function*/@1@" '#&"(() => (import('./tower.js').then(() => 'near')))")))
(define computed (##host-function-memoized (##inline-host-expression "/*host-function*/@1@" '#&"((_1) => (import(_1).then((m) => m.sep.length)))")))
(show (bare) (scoped))
(show (builtin "a/b") (near) (computed "node:path"))
