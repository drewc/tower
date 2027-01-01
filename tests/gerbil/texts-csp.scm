;;; texts-csp.scm: a page may forbid making code from strings. Then texts of prog.js still run, also one of a file (include-js) with `await' and `import('.
;;; known-texts.sh runs it with node's --disallow-code-generation-from-strings.
(define lib (##inline-host-expression "@host2foreign@(\n{ base: async (x) => (await import('node:path')).basename(x),\n  near: async () => !!(await import('./tower.js')) }\n)"))
(define base (##inline-host-expression "@host2scm@((x) => @foreign2host@(@1@).base(x))" lib))
(define near (##inline-host-expression "@host2scm@(() => @foreign2host@(@1@).near())" lib))
(write (list (base "/a/b.txt") (near)))
(newline)
