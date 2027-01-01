(declare (block) (standard-bindings) (extended-bindings))
(begin
  (define element#states
    (let ()
      (declare (not safe))
      (make-hash-table__%
       '#f
       absent-value
       absent-value
       absent-value
       absent-value
       absent-value
       absent-value
       absent-value)))
  (define element#renders
    (let ()
      (declare (not safe))
      (make-hash-table__%
       '#f
       absent-value
       absent-value
       absent-value
       absent-value
       absent-value
       absent-value
       absent-value)))
  (define element#element-id
    (lambda (_%self997%_)
      (let () (declare (not safe)) (std/js#js-get _%self997%_ 'gid))))
  (define element#element-state
    (lambda (_%self988%_)
      (let* ((_%id990%_ (element#element-id _%self988%_))
             (_%$e992%_
              (let ()
                (declare (not safe))
                (hash-get element#states _%id990%_))))
        (if _%$e992%_
            _%$e992%_
            (let ((_%state995%_
                   (let ()
                     (declare (not safe))
                     (make-hash-table__%
                      '#f
                      absent-value
                      absent-value
                      absent-value
                      absent-value
                      absent-value
                      absent-value
                      absent-value))))
              (let ()
                (declare (not safe))
                (hash-put! element#states _%id990%_ _%state995%_))
              _%state995%_)))))
  (define element#guarded
    (lambda (_%procedure979%_)
      (lambda _%args981%_
        (let ((__tmp1470
               (lambda (_%e983%_)
                 ((let ((__tmp1471
                         (##inline-host-expression
                          '"/*host-function*/@1@"
                          '#&"((_1) => { console.error(_1); })")))
                    (declare (not safe))
                    (std/js#js-function __tmp1471))
                  (call-with-output-string
                   (lambda (_%port985%_)
                     (let ()
                       (declare (not safe))
                       (display-exception__% _%e983%_ _%port985%_)))))
                 '#!void))
              (__tmp1469 (lambda () (apply _%procedure979%_ _%args981%_))))
          (declare (not safe))
          (with-catch __tmp1470 __tmp1469)))))
  (define element#raw
    (lambda (_%html977%_) (cons 'raw (cons _%html977%_ '()))))
  (define element#on
    (lambda (_%procedure974%_ _%filter975%_)
      (cons 'on (cons _%procedure974%_ (cons _%filter975%_ '())))))
  (define element#tree->host
    (lambda (_%tree954%_)
      (if (or (not _%tree954%_) (eq? _%tree954%_ '#!void) (null? _%tree954%_))
          '()
          (if (string? _%tree954%_)
              (cons _%tree954%_ '())
              (if (number? _%tree954%_)
                  (cons (##number->string _%tree954%_) '())
                  (if (and (pair? _%tree954%_) (eq? (##car _%tree954%_) 'raw))
                      (cons (cons '"#raw" (cons (cadr _%tree954%_) '())) '())
                      (if (and (pair? _%tree954%_)
                               (symbol? (##car _%tree954%_)))
                          (let _%loop967%_ ((_%rest969%_ (##cdr _%tree954%_))
                                            (_%attributes970%_ '()))
                            (if (and (pair? _%rest969%_)
                                     (keyword? (##car _%rest969%_))
                                     (pair? (##cdr _%rest969%_)))
                                (let ((__tmp1473 (cddr _%rest969%_))
                                      (__tmp1472
                                       (element#attribute
                                        (##car _%rest969%_)
                                        (cadr _%rest969%_)
                                        _%attributes970%_)))
                                  (declare (not safe))
                                  (_%loop967%_ __tmp1473 __tmp1472))
                                (cons (cons (symbol->string
                                             (##car _%tree954%_))
                                            (cons (reverse _%attributes970%_)
                                                  (element#append-map
                                                   element#tree->host
                                                   _%rest969%_)))
                                      '())))
                          (if (pair? _%tree954%_)
                              (element#append-map
                               element#tree->host
                               _%tree954%_)
                              (let ()
                                (declare (not safe))
                                (error '"Bad tree" _%tree954%_))))))))))
  (define element#attribute
    (lambda (_%key937%_ _%value938%_ _%attributes939%_)
      (let ((_%name941%_ (keyword->string _%key937%_)))
        (if (or (not _%value938%_) (eq? _%value938%_ '#!void))
            _%attributes939%_
            (if (eq? _%value938%_ '#t)
                (cons (cons _%name941%_ (cons '"" '())) _%attributes939%_)
                (if (string? _%value938%_)
                    (cons (cons _%name941%_ (cons _%value938%_ '()))
                          _%attributes939%_)
                    (if (procedure? _%value938%_)
                        (cons (cons _%name941%_
                                    (cons (element#guarded _%value938%_) '()))
                              _%attributes939%_)
                        (if (number? _%value938%_)
                            (cons (cons _%name941%_
                                        (cons (##number->string _%value938%_)
                                              '()))
                                  _%attributes939%_)
                            (if (symbol? _%value938%_)
                                (cons (cons _%name941%_
                                            (cons (##symbol->string
                                                   _%value938%_)
                                                  '()))
                                      _%attributes939%_)
                                (if (and (pair? _%value938%_)
                                         (eq? (##car _%value938%_) 'on))
                                    (cons (cons _%name941%_
                                                (cons (element#listener
                                                       _%value938%_)
                                                      '()))
                                          _%attributes939%_)
                                    (let ()
                                      (declare (not safe))
                                      (error '"Bad attribute"
                                             _%key937%_
                                             _%value938%_))))))))))))
  (define element#listener
    (lambda (_%value935%_)
      (if (pair? _%value935%_)
          (cons '"#on"
                (cons (element#guarded (cadr _%value935%_))
                      (cons (caddr _%value935%_) '())))
          (element#guarded _%value935%_))))
  (define element#append-map
    (lambda (_%f927%_ _%list928%_)
      (let _%loop930%_ ((_%list932%_ _%list928%_) (_%out933%_ '()))
        (if (null? _%list932%_)
            (reverse _%out933%_)
            (let ((__tmp1476 (cdr _%list932%_))
                  (__tmp1474
                   (let ((__tmp1475 (_%f927%_ (car _%list932%_))))
                     (declare (not safe))
                     (foldl__0 cons _%out933%_ __tmp1475))))
              (declare (not safe))
              (_%loop930%_ __tmp1476 __tmp1474))))))
  (define element#render-into!
    (lambda (_%root924%_ _%tree925%_)
      ((let ((__tmp1477
              (##inline-host-expression
               '"/*host-function*/@1@"
               '#&"((_1, _2) => { const svg = 'http://www.w3.org/2000/svg';\n        const handler = (value) => {\n          if (!Array.isArray(value)) return value;\n          const [, procedure, filter] = value;\n          const filters = globalThis.gerbilFilters ??= new Map();\n          if (!filters.has(filter)) filters.set(filter, (0, eval)(filter));\n          const test = filters.get(filter);\n          return (event) => { const result = test(event); if (result !== undefined) procedure(result); };\n        };\n        const listen = (element, name, value) => {\n          element._on ??= {};\n          if (!(name in element._on))\n            element.addEventListener(name, (event) => element._on[name]?.(event));\n          element._on[name] = value && handler(value);\n        };\n        const build = (t, ns) => {\n          if (typeof t === 'string') return document.createTextNode(t);\n          const space = t[0] === 'svg' ? svg : ns;\n          const element = space ? document.createElementNS(space, t[0]) : document.createElement(t[0]);\n          patch(element, t, space);\n          return element;\n        };\n        const same = (node, t) =>\n          typeof t === 'string' ? node.nodeType === 3 : node.nodeType === 1 && node.localName === t[0];\n        const patch = (element, [tag, attributes, ...children], ns) => {\n          const old = element._a ?? {}, now = {};\n          for (const [name, value] of attributes) {\n            now[name] = value;\n            if (name.startsWith('on-')) listen(element, name.slice(3), value);\n            else if (old[name] === value) continue;\n            else if (name === 'value') element.value = value;\n            else element.setAttribute(name, value);\n          }\n          for (const name in old) {\n            if (name in now) continue;\n            if (name.startsWith('on-')) listen(element, name.slice(3), null);\n            else if (name !== 'value') element.removeAttribute(name);\n          }\n          element._a = now;\n          const [first] = children;\n          if (children.length === 1 && Array.isArray(first) && first[0] === '#raw') {\n            if (element._raw !== first[1]) { element.innerHTML = first[1]; element._raw = first[1]; }\n          } else {\n            element._raw = undefined;\n            patchChildren(element, children, ns);\n          }\n        };\n        const patchChildren = (parent, children, ns) => {\n          let i = 0;\n          for (const t of children) {\n            const node = parent.childNodes[i++];\n            if (!node) parent.append(build(t, ns));\n            else if (!same(node, t)) parent.replaceChild(build(t, ns), node);\n            else if (typeof t === 'string') { if (node.data !== t) node.data = t; }\n            else patch(node, t, t[0] === 'svg' ? svg : ns);\n          }\n          while (parent.childNodes.length > i) parent.lastChild.remove();\n        };\n        patchChildren(_1, _2, null); })")))
         (declare (not safe))
         (std/js#js-function __tmp1477))
       _%root924%_
       (element#tree->host _%tree925%_))
      '#!void))
  (define element#element-update!
    (lambda (_%self920%_)
      (let ((_%render922%_
             (let ((__tmp1478
                    (let ()
                      (declare (not safe))
                      (std/js#js-get _%self920%_ 'localName))))
               (declare (not safe))
               (hash-get element#renders __tmp1478))))
        (if _%render922%_
            (element#render-into!
             (let ()
               (declare (not safe))
               (std/js#js-get _%self920%_ 'shadowRoot))
             (_%render922%_ _%self920%_))
            '#!void))))
  (define element#element-emit__%
    (lambda (_%self904%_ _%name905%_ _%detail906%_)
      ((let ((__tmp1479
              (##inline-host-expression
               '"/*host-function*/@1@"
               '#&"((_1, _2, _3) => { _1.dispatchEvent(new CustomEvent(_2, { detail: _3, bubbles: true, composed: true })) })")))
         (declare (not safe))
         (std/js#js-function __tmp1479))
       _%self904%_
       _%name905%_
       _%detail906%_)
      '#!void))
  (define element#element-emit__0
    (lambda (_%self911%_ _%name912%_)
      (let ((_%detail914%_ '#f))
        (element#element-emit__% _%self911%_ _%name912%_ _%detail914%_))))
  (define element#element-emit
    (lambda _g1480_
      (let ((_g1481_ (##length _g1480_)))
        (cond ((##fx= _g1481_ 2) (apply element#element-emit__0 _g1480_))
              ((##fx= _g1481_ 3) (apply element#element-emit__% _g1480_))
              (else
               (##raise-wrong-number-of-arguments-exception
                element#element-emit
                _g1480_))))))
  (define element#element-listen!
    (lambda (_%self898%_ _%target899%_ _%name900%_ _%value901%_)
      ((let ((__tmp1482
              (##inline-host-expression
               '"/*host-function*/@1@"
               '#&"((_1, _2, _3, _4) => { const [self, target, name, value] = [_1, _2, _3, _4];\n        let f = value;\n        if (Array.isArray(value)) {\n          const [, procedure, filter] = value, test = (0, eval)(filter);\n          f = (event) => { const result = test(event); if (result !== undefined) procedure(result); };\n        }\n        target.addEventListener(name, f);\n        (self._off ??= []).push(() => target.removeEventListener(name, f)); })")))
         (declare (not safe))
         (std/js#js-function __tmp1482))
       _%self898%_
       _%target899%_
       _%name900%_
       (element#listener _%value901%_))
      '#!void))
  (define element#define-element__%
    (lambda (_%@@keywords871%_
             _%$%render866872%_
             _%$%connected867873%_
             _%$%disconnected868874%_
             _%name875%_)
      (let* ((_%render877%_
              (if (eq? _%$%render866872%_ absent-value)
                  '#f
                  _%$%render866872%_))
             (_%connected879%_
              (if (eq? _%$%connected867873%_ absent-value)
                  void
                  _%$%connected867873%_))
             (_%disconnected881%_
              (if (eq? _%$%disconnected868874%_ absent-value)
                  void
                  _%$%disconnected868874%_)))
        (if _%render877%_
            (let ()
              (declare (not safe))
              (hash-put! element#renders _%name875%_ _%render877%_))
            '#!void)
        ((let ((__tmp1483
                (##inline-host-expression
                 '"/*host-function*/@1@"
                 '#&"((_1, _2, _3) => { if (!customElements.get(_1)) {\n          customElements.define(_1, class extends HTMLElement {\n            constructor() {\n              super();\n              this.gid = globalThis.gerbilElementCount = (globalThis.gerbilElementCount ?? 0) + 1;\n              this.attachShadow({ mode: 'open' });\n              this.shadowRoot.adoptedStyleSheets = globalThis.gerbilDoc?.sheets ?? [];\n            }\n            connectedCallback() { _2(this); }\n            disconnectedCallback() { for (const off of this._off?.splice(0) ?? []) off(); _3(this); }\n          });\n        } })")))
           (declare (not safe))
           (std/js#js-function __tmp1483))
         _%name875%_
         (element#guarded
          (lambda (_%self883%_)
            (_%connected879%_ _%self883%_)
            (element#element-update! _%self883%_)))
         (element#guarded _%disconnected881%_))
        '#!void)))
  (define element#define-element__@
    (lambda (_%@@keywords888%_ . _%args889%_)
      (##apply element#define-element__%
               _%@@keywords888%_
               (let ()
                 (declare (not safe))
                 (symbolic-table-ref _%@@keywords888%_ 'render: absent-value))
               (let ()
                 (declare (not safe))
                 (symbolic-table-ref
                  _%@@keywords888%_
                  'connected:
                  absent-value))
               (let ()
                 (declare (not safe))
                 (symbolic-table-ref
                  _%@@keywords888%_
                  'disconnected:
                  absent-value))
               _%args889%_)))
  (define element#define-element
    (lambda _%$%args869895%_
      (##apply keyword-dispatch
               '#(connected: render: disconnected: #f)
               element#define-element__@
               _%$%args869895%_))))
