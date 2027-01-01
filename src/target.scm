;; Targets, as data: what the passes that all targets share must know about the one that we compile for. See docs/UNIVERSAL-BACKEND.md.
;;
;; A shared pass asks a question; it never asks for the name. Whoever needs to know something new adds a question here, and all targets answer it.
;; What only concerns the text that is written is no question: that is what a back end is for.
(define target-questions
  '((title "in messages")
    (labels "anywhere: a goto reaches each label of its segment. structured: only those of joins and loops around it")
    (counted-loops "yes: rounds of a loop that pass all its tests for certain may come first, without them (counted.scm)")
    (rounds "how many copies of a tiny loop's body share one test for interrupts")
    (host-stack "how much of the host's stack direct functions (direct.scm) may use: so many bytes. runtime: the runtime finds out. none: there are none of these functions")
    (direct-recursion "which recursive procedures have direct functions, and with them those that they call. branching: if the recursion is a tree. any: all")
    (doubles-in-calls "yes: direct functions pass and return flonums as doubles (doubles.scm), and make words of those in a frame when they stop. no: they pass and save words")
    (host-bodies "text: of another language, as define-host has it. expression: of the core language")
    (collector "runtime: the target has one. library: it is lib/collector.scm")
    (runtime-calls "low-level procedures that the runtime calls")))

(define (new-target name . answers)
  (for-each (lambda (q) (if (not (assq (car q) answers)) (error "this target does not answer:" name (car q)))) target-questions)
  (for-each (lambda (a) (if (not (assq (car a) target-questions)) (error "nobody asks this target:" name (car a)))) answers)
  (cons name answers))

(define c-target
  (new-target 'c '(title "C") '(labels anywhere) '(counted-loops yes) '(rounds 4) '(host-stack runtime) '(direct-recursion branching) '(doubles-in-calls yes) '(host-bodies text) '(collector runtime) '(runtime-calls (%hash-bytes %find-symbol))))
(define wasm-target
  (new-target 'wasm '(title "WebAssembly") '(labels structured) '(counted-loops no) '(rounds 1) '(host-stack 262144) '(direct-recursion any) '(doubles-in-calls no) '(host-bodies expression) '(collector library)
              '(runtime-calls (%hash-bytes %find-symbol %copy-reachable! %copy-symbol-values!))))

(define target c-target)                 ; the one that we compile for
(define (target-name) (car target))      ; for the driver, and to find what a program says for this target
(define (target-answer question) (cadr (assq question (cdr target))))
(define (target-is? question answer) (eq? (target-answer question) answer))
