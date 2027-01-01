;; Control-flow graphs of compiled procedures: ,cfg in the REPL, and tower cfg file.scm. See docs/REPL.md.
;;
;; A block is code that runs from its first line to its last. In the IR (docs/IR.md) it ends where the text branches (`if'), jumps
;; (`goto', `loop'), returns, or calls. After a call it could go on in the same block, but not with us: the call pushes a frame, and what follows is
;; a segment of its own, the return point, which gets the result and finds the variables that it needs in the frame. So we show
;; both, and what is in the frame, as src/live.scm says it to the back end.
;;
;; The only output is a text in DOT, the language of Graphviz (Gansner, North and others, AT&T Bell Laboratories). The page (src/cfg.html) contains just
;; that, and a program that reads it, places the blocks and lets one explore them. So there is one description of a graph, whoever draws it.
;; Why does the page place them, and not we? It alone knows how wide a text is; it places a graph when somebody looks at it, one of hundreds;
;; and the compiler stays small. Graphviz is not needed.

(define-record graph
  label title
  position     ; "file:line" of the procedure, or #f
  captured     ; names of variables
  blocks       ; in the order of the text
  uses)        ; ((kind . name) ...): kind is call, tail, make: a closure, or unknown: the callee is known only when it runs
(define-record block
  n
  kind         ; entry branch loop join return trap
  lines        ; texts, the last one first
  edges)       ; ((kind text target) ...), the last one first; target: a block, or the label of a procedure

;; ---- From the IR to blocks -----------------------------------------------------------------------

(define (control-flow proc)
  (match proc
    (('low name params _ body) (control-flow-of name (map car params) (map (lambda (p) (var-name (car p))) params) body #f '()))
    ((_ label params _ _ body (_ source-params free source . _))
     (control-flow-of label params source-params (annotate-live body) (and (pair? source) (car source)) free))))

(define (control-flow-of label params source-params body position captured)
  (define names (names-in params body))
  (define (name-of x) (table-ref names (if (var? x) (var-id x) (label-id x)) (if (var? x) (var-name x) (label-name x))))
  (define blocks '())
  (define uses '())
  (define targets (make-table))          ; label-id -> block
  (define globals (make-table))          ; var-id -> the global variable whose value it holds; of temporary variables, the text of what they hold
  (define (use! kind name) (if (not (member (cons kind name) uses)) (set! uses (cons (cons kind name) uses))))

  (define (datum x)                      ; as `ir->datum', with shorter names; only constants that would look like names keep their '
    (cond ((or (var? x) (label? x)) (name-of x))
          ((not (pair? x)) x)
          ((eq? (car x) 'quote) (if (or (symbol? (cadr x)) (pair? (cadr x)) (null? (cadr x))) x (cadr x)))
          ((spot? (car x)) '())
          (else (cons (datum (car x)) (datum (cdr x))))))
  (define (text x) (with-output-to-string (lambda () (write-limited (datum x) (current-output) 6 40))))
  (define (texts l) (string-join (map text l) " "))
  (define (in-parentheses l) (string-append "(" (texts l) ")"))

  (define (new-block kind) (make-block #f kind '() '()))
  (define (start! b . title)             ; blocks get their numbers in the order in which they are read
    (set-block-n! b (length blocks))
    (set! blocks (cons b blocks))
    (if (pair? title) (add! b (string-append* title)))
    b)
  (define (add! b line) (set-block-lines! b (cons line (block-lines b))))
  (define (edge! b kind text target) (set-block-edges! b (cons (list kind text target) (block-edges b))))

  ;; What is behind a semicolon: the line of a call, and the procedure of the program that was inlined here.
  (define line #f)                       ; from %line, for the call that follows
  (define inside '())                    ; said already in this block
  (define (with-comment code origin where)
    (let* ((from (if (and (pair? origin) (not (eq? origin inside))) (inlinee-name (spot-inlinee (car origin))) #f))
           (words (append (if where (list (place-from where position)) '()) (if from (list (string-append "from " (symbol->string from))) '()))))
      (set! inside origin)
      (if (null? words) code (string-append code "   ; " (string-join words ", ")))))

  (define (operation! b x s origin)
    (match s
      (('closure label . _) (made! b label))
      (((or 'global '%global) g) (if x (table-set! globals (var-id x) g)))
      (_ (if (and x (memq (var-name x) (list temporary-t temporary-v))) (table-set! globals (var-id x) (text s)))))
    (if (pair? s) (for-each (lambda (a) (match a (('proc label) (made! b label)) (_ #f))) (if (eq? (car s) 'quote) '() (cons s (cdr s)))))
    (add! b (with-comment (if x (string-append (text x) " = " (text s)) (text s)) origin #f)))
  (define (made! b label)
    (use! 'make label)
    (if (not (any (lambda (e) (and (eq? (car e) 'make) (eq? (caddr e) label))) (block-edges b))) (edge! b 'make "makes" label)))

  ;; A call, up to its arguments. kind: call or tail
  (define (call! b kind f args origin)
    (define (known label more) (use! kind label) (string-append (symbol->string label) " " (in-parentheses args) more))
    (for-each (lambda (a) (match a (('proc label) (made! b label)) (_ #f))) args)
    (let ((code (match f
                  (('known label) (known label ""))
                  (('known label closure) (known label (string-append ", closure " (text closure))))
                  (('proc label) (known label ""))
                  (_ (let* ((unchecked? (and (pair? f) (eq? (car f) 'unchecked))) (f (if unchecked? (cadr f) f)) (g (and (var? f) (table-ref globals (var-id f) #f))))
                       (use! 'unknown (or g (datum f)))
                       (string-append "unknown " (text f) " " (in-parentheses args) (if unchecked? ", not tested" "")))))))
      (add! b (with-comment (string-append (if (eq? kind 'tail) "tail call " "call ") code) origin line))
      (set! line #f)))

  (define (assign! b params args)
    (if (pair? params) (add! b (if (null? (cdr params)) (string-append (text (car params)) " := " (text (car args)))
                                   (string-append (in-parentheses params) " := " (in-parentheses args))))))
  (define (jump! b kind said t)          ; t: (goto l a ...). kind and said: what the branch is that consists of it, or #f
    (let* ((target (table-ref targets (label-id (cadr t)) #f)) (next? (eq? (block-kind (car target)) 'loop)) (what (if next? "next round" "goto")))
      (assign! b (cdr target) (cddr t))
      (edge! b (if next? 'next (or kind 'goto)) (if said (if next? (string-append said ": " what) said) what) (car target))))

  (define (branch! b kind said t)
    (if (and (eq? (car t) 'goto) (null? (cddr t))) (jump! b kind said t)
        (let ((new (new-block 'branch)))
          (edge! b kind said new)
          (set! inside '())
          (walk t (start! new)))))

  (define (walk t b)
    (match t
      (('let x s then . origin) (operation! b x s origin) (walk then b))
      (('do ('%line where) then . _) (set! line (and (constant? where) (cadr where))) (walk then b))
      (('do ('%blame! . _) then . _) (walk then b))          ; no code
      (('do s then . origin) (operation! b #f s origin) (walk then b))
      (('return a) (add! b (string-append "return " (text a))))
      (('goto . _) (jump! b #f #f t))
      (('tail ('known '%trap) args . origin)
       (add! b (with-comment (string-append "trap " (texts args)) origin line))
       (set! line #f)
       (if (eq? (block-kind b) 'branch) (set-block-kind! b 'trap)))
      (('tail f args . origin)
       (call! b 'tail f args origin)
       (match f
         (('known label . _) (edge! b 'tail "tail call" label))
         (('proc label) (edge! b 'tail "tail call" label))
         (_ (edge! b 'tail "tail call" #f))))
      (('if c then else* . origin)
       (add! b (with-comment (string-append "if " (text c)) origin #f))
       (branch! b 'true "true" then)
       (branch! b 'false "false" else*))
      (('call x f args then live . origin)
       (let ((back (new-block 'return)))
         (call! b 'call f args origin)
         (add! b (string-append "frame: return point" (string-append* (map in-frame live))))
         (edge! b 'return "returns" back)
         (set! inside '())
         (start! back "return point")
         (if (and x (eq? (var-name x) temporary-v)) (table-set! globals (var-id x) "what a call returned"))
         (if x (add! back (string-append (text x) " = value returned")))
         (walk then back)))
      (('join j params after body)
       (let ((b2 (new-block 'join)))
         (table-set! targets (label-id j) (cons b2 params))
         (walk body b)
         (set! inside '())
         (start! b2 "join: " (symbol->string (name-of j)) (if (null? params) "" (string-append " " (in-parentheses params))))
         (walk after b2)))
      (('loop l params inits body)
       (let ((b2 (new-block 'loop)))
         (table-set! targets (label-id l) (cons b2 params))
         (assign! b params inits)
         (edge! b 'goto "enter" b2)
         (set! inside '())
         (start! b2 (with-comment (string-append "loop header: " (symbol->string (name-of l)) " " (in-parentheses params)) '() (label-line l)))
         (walk body b2)))))
  (define (in-frame x)                   ; see `pack' in live.scm, `hole' in blocks.scm
    (cond ((hole? x) "")
          ((pack? x) (string-append ", the closure with " (string-join (map (lambda (e) (text (car e))) (pack-vars x)) ", ")))
          (else (string-append ", " (text x)))))

  (let ((title (with-output-to-string (lambda () (write-limited (cons label source-params) (current-output) 6 40)))))
    (walk body (start! (new-block 'entry) "entry " (in-parentheses params)))
    (make-graph label title position captured (reverse blocks) (reverse uses))))

(define (inlinee-name i) (let ((name (car (inlinee-description i)))) (and (symbol? name) name)))

;; "line 12" if it is in the same file as position.
(define (place-from where position)
  (define (split s) (let loop ((i (- (string-length s) 1))) (cond ((< i 0) #f) ((char=? (string-ref s i) #\:) i) (else (loop (- i 1))))))
  (let ((i (split where)) (j (and position (split position))))
    (if (and i j (string=? (substring where 0 i) (substring position 0 j))) (string-append "line " (substring where (+ i 1) (string-length where))) where)))

;; The IR numbers variables through the whole compiler, so the numbers say nothing, and change. Here a name stays as it is if a procedure has only
;; one variable, or label, of this name; else they are x.1, x.2 ... in the order of the text. Returns a table from ids to names.
(define (names-in params body)
  (define all '())                       ; (id . name), the last one first
  (define count (make-table))
  (define names (make-table))
  (define given (make-table))
  (define (note-as! id name) (set! all (cons (cons id name) all)) (table-set! count name (+ 1 (table-ref count name 0))))
  (define (note! x) (if x (note-as! (var-id x) (var-name x))))
  (define (note-label! l) (note-as! (label-id l) (label-name l)))
  (define (walk t)
    (case (car t)
      ((let) (note! (cadr t)) (walk (cadddr t)))
      ((do) (walk (caddr t)))
      ((call) (note! (cadr t)) (walk (list-ref t 4)))
      ((if) (walk (caddr t)) (walk (cadddr t)))
      ((join) (note-label! (cadr t)) (walk (list-ref t 4)) (for-each note! (caddr t)) (walk (cadddr t)))
      ((loop) (note-label! (cadr t)) (for-each note! (caddr t)) (walk (list-ref t 4)))))
  (define (numbered name)                ; the program may have an x.1 of its own
    (let* ((n (+ 1 (table-ref given name 0))) (new (string->symbol (string-append (symbol->string name) "." (number->string n)))))
      (table-set! given name n)
      (if (table-has? count new) (numbered name) new)))
  (for-each note! params)
  (walk body)
  (for-each (lambda (e) (table-set! names (car e) (if (= (table-ref count (cdr e) 0) 1) (string->symbol (symbol->string (cdr e))) (numbered (cdr e))))) (reverse all))
  names)

;; ---- Text in DOT -----------------------------------------------------------------------------------

;; Between double quotes, any text is a name or a label: names in Scheme have any characters. Graphviz replaces &amp; and the like in labels. Bytes that
;; are no text in UTF-8, and control characters, become \x..; as in strings of Scheme.
(define (dot-quoted s)
  (define n (string-length s))
  (define (size i)                       ; of the character there; 0: it is none
    (let* ((b (byte-ref s i)) (size (cond ((< b #x80) 1) ((< b #xC2) 0) ((< b #xE0) 2) ((< b #xF0) 3) ((< b #xF5) 4) (else 0))))
      (let loop ((k 1)) (cond ((>= k size) size) ((and (< (+ i k) n) (not (starts-character? s (+ i k)))) (loop (+ k 1))) (else 0)))))
  (let loop ((i 0) (from 0) (parts '("\"")))
    (define (done) (if (< from i) (cons (substring s from i) parts) parts))
    (if (= i n) (string-append* (reverse (cons "\"" (done))))
        (let ((b (byte-ref s i)) (size (size i)))
          (define (instead text) (loop (+ i 1) (+ i 1) (cons text (done))))
          (cond ((= b 34) (instead "\\\"")) ((= b 92) (instead "\\\\")) ((= b 38) (instead "&amp;"))
                ((or (= size 0) (< b 32) (= b 127)) (instead (string-append "\\\\x" (number->string b 16) ";")))
                (else (loop (+ i size) from parts)))))))

;; Long lines are broken at spaces, and end after some.
(define (broken-line s)
  (define width 64)
  (define (space-before i least) (cond ((<= i least) #f) ((= (byte-ref s i) 32) i) (else (space-before (- i 1) least))))
  (define (character-at i) (if (starts-character? s i) i (character-at (- i 1))))
  (let loop ((from 0) (margin "") (left 5) (result '()))
    (let ((rest (- (string-length s) from)))
      (cond ((<= rest width) (reverse (cons (string-append margin (substring s from (string-length s))) result)))
            ((= left 0) (reverse (cons (string-append margin "...") result)))
            (else
             (let* ((space (space-before (+ from width) (+ from 20))) (end (or space (character-at (+ from width)))))
               (loop (if space (+ end 1) end) "    " (- left 1) (cons (string-append margin (substring s from end)) result))))))))
(define (dot-label lines)                ; \l ends a line that starts at the left
  (string-append "\"" (string-append* (map (lambda (l) (let ((s (dot-quoted l))) (string-append (substring s 1 (- (string-length s) 1)) "\\l"))) (append-map broken-line lines))) "\""))

(define (block-name g b) (string-append (symbol->string (graph-label g)) " " (number->string (block-n b))))

;; For Graphviz the look, for our page the class.
(define (look-of-block kind)
  (case kind
    ((entry) "class=entry, penwidth=2") ((loop) "class=loop, peripheries=2") ((return) "class=return, style=rounded")
    ((trap) "class=trap, color=red") ((join) "class=join") (else "class=block")))
(define (look-of-edge kind)
  (case kind
    ((next) "class=next, style=bold") ((return) "class=return, style=dashed") ((trap) "class=trap, color=red") ((tail) "class=tail, arrowhead=empty")
    ((make) "class=make, style=dotted, constraint=false") (else (string-append "class=" (symbol->string kind)))))

(define (write-digraph name label f)
  (print "digraph " (dot-quoted name) " {")
  (print "  graph [label=" (dot-label (list label)) ", labelloc=t, labeljust=l, fontname=monospace, fontsize=11];")
  (print "  node [shape=box, fontname=monospace, fontsize=10];")
  (print "  edge [fontname=monospace, fontsize=9];")
  (f)
  (print "}"))

;; One procedure of the program, with those made inside of it: each is a cluster.
(define (write-control-flow graphs)
  (define (inside label) (find (lambda (g) (eq? (graph-label g) label)) graphs))
  (define (name-of-other g label) (string-append (symbol->string (graph-label g)) " -> " (if label (symbol->string label) "?")))
  (define (write-cluster g)
    (define others '())                  ; what it jumps to, elsewhere
    (print "  subgraph " (dot-quoted (string-append "cluster " (symbol->string (graph-label g)))) " {")
    (print "    label=" (dot-label (append (list (heading g)) (if (null? (graph-captured g)) '() (list (string-append "captured: " (string-join (map symbol->string (graph-captured g)) ", ")))))) ";")
    (for-each
      (lambda (b)
        (print "    " (dot-quoted (block-name g b)) " [" (look-of-block (block-kind b)) ", label=" (dot-label (numbered-lines b)) "];")
        (for-each (lambda (e)
                    (let ((label (caddr e)))
                      (when (and (eq? (car e) 'tail) (not (memq label others)) (not (and label (inside label))))
                        (set! others (cons label others))
                        (print "    " (dot-quoted (name-of-other g label)) " [class=other, shape=ellipse, label=" (dot-label (list (if label (symbol->string label) "unknown"))) "];"))))
                  (reverse (block-edges b))))
      (graph-blocks g))
    (print "  }"))
  (define (numbered-lines b) (let ((l (reverse (block-lines b)))) (if (eq? (block-kind b) 'branch) (cons (number->string (block-n b)) l)
                                                                      (if (eq? (block-kind b) 'trap) (cons (number->string (block-n b)) l)
                                                                          (cons (string-append (number->string (block-n b)) " " (car l)) (cdr l))))))
  (define (write-edge g b e)
    (let* ((kind (car e)) (target (caddr e)) (other (and (not (block? target)) target (inside target))) (trap? (and (block? target) (eq? (block-kind target) 'trap))))
      (if (or (not (eq? kind 'make)) other)
          (print "  " (dot-quoted (block-name g b)) " -> "
                 (dot-quoted (cond ((block? target) (block-name g target)) (other (block-name other (car (graph-blocks other)))) (else (name-of-other g target))))
                 " [" (look-of-edge (if trap? 'trap kind)) ", label=" (dot-quoted (if trap? (string-append (cadr e) ": trap") (cadr e))) "];"))))
  (write-digraph (symbol->string (graph-label (car graphs))) (heading (car graphs))
    (lambda ()
      (for-each write-cluster graphs)
      (for-each (lambda (g) (for-each (lambda (b) (for-each (lambda (e) (write-edge g b e)) (reverse (block-edges b)))) (graph-blocks g))) graphs))))
(define (heading g) (string-append (graph-title g) (if (graph-position g) (string-append "   " (graph-position g)) "")))

;; Who calls whom. What the program does not define, and calls whose procedure is not known here, are only named in the node: with lines to all
;; that use `append', nobody would see anything.
(define (write-call-graph graphs title)
  (define ours (make-table))
  (define (names g kinds) (delete-duplicates (map (lambda (u) (cdr u)) (filter (lambda (u) (and (memq (car u) kinds) (not (and (symbol? (cdr u)) (table-has? ours (cdr u)) (not (eq? (car u) 'unknown)))))) (graph-uses g)))))
  (define (line-of text names) (if (null? names) '() (list (string-append text (string-join (map (lambda (n) (with-output-to-string (lambda () (display n)))) names) ", ")))))
  (for-each (lambda (g) (table-set! ours (graph-label g) #t)) graphs)
  (write-digraph "calls" title
    (lambda ()
      (for-each (lambda (g)
                  (let ((unknown (names g '(unknown))))
                    (print "  " (dot-quoted (symbol->string (graph-label g))) " [" (if (null? unknown) "class=procedure" "class=unknown, style=dashed") ", label="
                           (dot-label (append (list (graph-title g)) (if (graph-position g) (list (graph-position g)) '()) (line-of "unknown: " unknown) (line-of "library: " (names g '(call tail make))))) "];")))
                graphs)
      (for-each (lambda (g)
                  (for-each (lambda (u)
                              (if (and (not (eq? (car u) 'unknown)) (table-has? ours (cdr u)))
                                  (print "  " (dot-quoted (symbol->string (graph-label g))) " -> " (dot-quoted (symbol->string (cdr u)))
                                         " [" (look-of-edge (car u)) ", label=" (dot-quoted (case (car u) ((call) "") ((tail) "tail") (else "makes"))) "];")))
                            (graph-uses g)))
                graphs))))

;; ---- Which procedures? ------------------------------------------------------------------------------

;; Those made from one that the program defines come together, that one first: lists of procedures. A local procedure of f is f/name-n, and what
;; a clause of its `case-lambda' has become is f:clause...
(define (together procs)
  (define groups (make-table))
  (define labels (make-table))
  (define (owner label)
    (define s (symbol->string label))
    (define (inner? rest)
      (or (string-prefix? ":clause" rest)
          (and (string-prefix? "/" rest) (let ((l (string-split rest #\-))) (and (pair? (cdr l)) (string->number (last l)) #t)))))
    (let loop ((i 1))
      (cond ((>= i (string-length s)) label)
            ((and (memv (string-ref s i) '(#\/ #\:)) (inner? (substring s i (string-length s))) (table-has? labels (string->symbol (substring s 0 i)))) (owner (string->symbol (substring s 0 i))))
            (else (loop (+ i 1))))))
  (for-each (lambda (p) (table-set! labels (cadr p) #t)) procs)
  (for-each (lambda (p) (let ((o (owner (cadr p)))) (table-set! groups o (cons p (table-ref groups o '()))))) procs)
  (map (lambda (o) (let ((l (reverse (table-ref groups o #f)))) (append (filter (lambda (p) (eq? (cadr p) o)) l) (filter (lambda (p) (not (eq? (cadr p) o))) l))))
       (table-keys groups)))

;; The DOT text for a program in IR: of the groups whose name `wanted?' accepts; or if it is #f, of all, after the graph of calls. #f if there are none.
(define (program->dot program wanted? title)
  (define (of-library? p) (and (low? p) (let ((l (find-low-procedure (cadr p)))) (and l (string-prefix? "lib/" (low-procedure-file l))))))
  (let* ((groups (together (remove of-library? (cddr program)))) (chosen (if wanted? (filter (lambda (l) (wanted? (cadr (car l)))) groups) groups)))
    (and (pair? chosen)
         (with-output-to-string
           (lambda ()
             (let ((graphs (map (lambda (l) (map control-flow l)) chosen)))
               (when (not wanted?) (write-call-graph (append-map (lambda (l) l) graphs) title))
               (for-each write-control-flow graphs)))))))

;; ---- Files, and the browser ---------------------------------------------------------------------------

(define (dot->page dot)
  (define mark "@DOT@")
  (define (escaped s)                    ; the text of an element
    (string-append* (append-map (lambda (part) (list "&amp;" (string-join (string-split part #\<) "&lt;"))) (string-split s #\&))))
  (let* ((page (read-file (string-append library-directory "../src/cfg.html"))) (i (string-search page mark)) (text (escaped dot)))
    (string-append (substring page 0 i) (substring text 5 (string-length text)) (substring page (+ i (string-length mark)) (string-length page)))))

(define (graph-file? file) (any (lambda (end) (string-suffix? end file)) '(".dot" ".gv" ".html")))
(define bad-graph-file "the name of the file must end in .dot, .gv or .html: ")
(define (write-graph dot file) (write-file file (if (string-suffix? ".html" file) (dot->page dot) dot)))

;; In a new directory, which stays: the browser reads it when it likes, and again if somebody reloads the page.
(define (show-in-browser dot name)
  (define (first-line file) (car (string-split (read-file file) #\newline)))
  (define (file-name s) (string-append* (map (lambda (c) (if (or (<= 97 (char->integer c) 122) (<= 65 (char->integer c) 90) (<= 48 (char->integer c) 57) (memv c '(#\- #\. #\_))) (string c) "_")) (string->list s))))
  (let* ((directory (with-temporary-directory
                      (lambda (d)
                        (if (not (= 0 (%run-command (string-append "mktemp -d \"${TMPDIR:-/tmp}/tower-cfg.XXXXXX\" > " (quoted (string-append d "name"))))))
                            (error "cannot make a directory for the page"))
                        (first-line (string-append d "name")))))
         (file (string-append directory "/graph-" (file-name name) ".html")) (browser (setting "BROWSER" #f)))
    (write-graph dot file)
    (print "wrote " file)
    (flush-output)
    (cond ((not (or browser (setting "DISPLAY" #f) (setting "WAYLAND_DISPLAY" #f))) (print "there is no display: open it in a browser"))
          ((not (= 0 (%run-command (string-append "command -v " (or browser "xdg-open") " >/dev/null 2>&1")))) (print "cannot find " (or browser "xdg-open") ": open it in a browser"))
          (else (%run-command (string-append (or browser "xdg-open") " " (quoted file) " >/dev/null 2>&1 &")) (void)))))

;; ,cfg name ["file"]
(define (show-cfg value arguments)       ; value: evaluates an expression
  (define name (and (pair? arguments) (symbol? (car arguments)) (car arguments)))
  (define file (find string? arguments))
  (define label (and name (library-label name value)))
  (define (show-dot dot)
    (cond (file (write-graph dot file) (print "wrote " file))
          (else (show-in-browser dot (if name (symbol->string name) "all")))))
  (cond ((and file (not (graph-file? file))) (print bad-graph-file file))
        (label (let ((dot (code-in-library 'cfg label))) (if (string=? dot "") (print name " has no code of its own in the library") (show-dot dot))))
        ((and name (not (assq (meaning name) definitions))) (print name " is not a procedure defined here"))
        ((null? definitions) (print "there is nothing to show"))
        (else
         (let ((dot (program->dot (compile-definitions (definitions-to-compile definitions copy-core)) (and name (lambda (label) (eq? label (meaning name)))) "typed")))
           (cond ((not dot) (print "nothing is left of " name))
                 (else (show-dot dot)))))))

;; tower cfg file.scm [procedure] [-o out.dot|out.html] [--all]. We show the program as its executable gets it. What has been inlined everywhere, or
;; is never called, is not there, unless --all keeps it, as if this file were a module that others use.
(define (cfg-command compile-program report)
  (define (fail . l) (write-string (string-append "tower: " (string-append* l) "\n") stderr) (exit 64))
  (lambda (path arguments)
    (define name #f)
    (define file #f)
    (let loop ((l arguments))
      (cond ((null? l) #f)
            ((string=? (car l) "--all") (set! keep-all? #t) (loop (cdr l)))
            ((and (string=? (car l) "-o") (pair? (cdr l))) (set! file (cadr l)) (loop (cddr l)))
            ((or name (and (string-prefix? "-" (car l)) (> (string-length (car l)) 1))) (fail "usage: tower cfg file.scm [procedure] [-o out.dot|out.html] [--all]"))
            (else (set! name (string->symbol (car l))) (loop (cdr l)))))
    (or-exit report
      (lambda ()
        (if (and file (not (graph-file? file))) (fail bad-graph-file file))
        (set! mark-line mark-call)
        (set! for-executable? #t)
        (let ((dot (program->dot (compile path compile-program report)
                                 (and name (lambda (label) (or (eq? label name) (eq? (%without-prefix label) name)))) (string-append "calls in " path))))
          (cond ((not dot) (fail "there is no procedure " (symbol->string name) " in the compiled program" (if keep-all? "" ": if the file has one, it was inlined or is never called; --all keeps it")))
                (file (write-graph dot file))
                (else (show-in-browser dot (if name (symbol->string name) (file-name-of path))))))))))
