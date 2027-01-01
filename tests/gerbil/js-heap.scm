;;; js-heap.scm: what a text sees of Scheme data that it takes without scm2host: pairs, strings, symbols and keywords as Gambit's machine for
;;; JavaScript has them, also in a function that another text made. The expected answers are those of Gambit's target js. known-texts.sh runs it.
(declare (extended-bindings))
(define describer
  (##inline-host-expression
   "(() => {
      const Pair = @Pair@, Str = @ScmString@, Sym = @ScmSymbol@, Kw = @ScmKeyword@, Foreign = @Foreign@;
      const show = (x, depth) => {
        if (depth > 6) return '...';
        if (x === null) return '()';
        if (x instanceof Pair) return '(' + show(x.a, depth + 1) + ' . ' + show(x.b, depth + 1) + ')';
        if (x instanceof Str) return 'string:' + x.toString();
        if (x instanceof Sym) return 'symbol:' + x.toString();
        if (x instanceof Kw) return 'keyword:' + x.toString();
        if (x instanceof Foreign) return 'foreign:' + typeof x.a;
        if (Array.isArray(x)) return '#(' + x.map((y) => show(y, depth + 1)).join(' ') + ')';
        if (typeof x === 'function') return 'procedure';
        if (typeof x === 'number' || typeof x === 'boolean') return String(x);
        return 'other';
      };
      return @host2foreign@({ a: (x) => show(x, 0) });
    })()"))
(define (describe x) (##inline-host-expression "@host2scm@(@1@.a.a(@2@))" describer x))
(define (check . values) (for-each (lambda (x) (display (describe x)) (newline)) values))
(define object (##inline-host-expression "@host2foreign@({ x: 1 })"))
(check '() '(1 2) (cons 1 2) '(1 (2 . 3) . 4) "a\x1F600;b" 'name name: (list #t #f -7) (vector "v" 's (vector)) object car (list object car))
;; A procedure that a text boxed is still boxed when it comes back to a text, and it is the same procedure
(define (guarded box . args) (apply (##inline-host-expression "@1@.a" box) args))
(define got '())
(define (click . args) (set! got (cons args got)))
(define wrapped
  (##inline-host-expression
   "((p, call) => { const box = @host2foreign@(p), apply = @scm2host@(call); return @host2foreign@((a, b) => apply(box, a, b)); })(@1@, @2@)"
   click guarded))
(##inline-host-statement "@1@.a(7, 'seven');" wrapped)
(thread-sleep! .05)
(write got) (newline)
