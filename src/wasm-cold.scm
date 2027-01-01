;; The cold file of a program for WebAssembly (--cold, docs/SIDE-MODULES.md): the procedures that a profile did not see are in a second file,
;; which is loaded when the first of them is called. It is the same program: the second file imports the memory, the table, the globals and the
;; functions that it calls from the first, and fills its own slots of the table. In the first file a small function, a stub, takes the number and
;; the slot of each such procedure that is called from there: it loads the second file, or waits for it, and calls what is in the slot then.
;;
;; --cold-record makes a program that notes which procedures run (tower.js writes them to $TOWER_PROFILE); --cold NAMES splits by such a list.
;; A line -name of the list makes a procedure cold, though it ran.

(define (wasm-splitting?) (and wasm? (or wasm-cold-names wasm-cold-record? wasm-files-list)))
(define (wasm-moving?) (and wasm? (or wasm-cold-names wasm-files-list) (not wasm-cold-record?)))  ; does anything go into another file?

;; The files besides the first, from 1: their names, "cold" for the procedures that the profile did not see, those of --files, and NAME.cold for
;; those of a unit of NAME that it did not see. The globals that say that a file is there are wasm-there-N.
(define wasm-file-names '())
(define wasm-file-after (make-table))       ; name -> names to be loaded before it
(define wasm-unit-files (make-table))       ; unit -> name
(define (wasm-file-number! name)
  (let loop ((l wasm-file-names) (i 1))
    (cond ((null? l) (set! wasm-file-names (append wasm-file-names (list name))) i)
          ((string=? (car l) name) i)
          (else (loop (cdr l) (+ i 1))))))
(define (wasm-there-global n) (string->symbol (string-append "wasm-there-" (number->string n))))
(define (wasm-read-files)
  (define (wrong line)
    (write-string (string-append "error: " wasm-files-list ": not understood: " line "\n") stderr)
    (exit 65))
  (set! wasm-file-names '()) (set! wasm-file-after (make-table)) (set! wasm-unit-files (make-table))
  (for-each (lambda (line)
              (let ((words (remove (lambda (w) (string=? w "")) (string-split (string-trim line) #\space))))
                (cond ((null? words) #f)
                      ((and (string=? (car words) "file") (pair? (cdr words)))
                       (table-set! wasm-file-after (cadr words) (if (pair? (cddr words)) (cdr (cddr words)) '())))
                      ((and (string=? (car words) "unit") (= (length words) 3) (table-ref wasm-file-after (caddr words) #f))
                       (table-set! wasm-unit-files (cadr words) (caddr words)))
                      (else (wrong line)))))
            (if (string=? wasm-files-list "") '() (string-split (read-file wasm-files-list) #\newline))))

;; Procedures that are never cold. The wait for the file and everything that it refers to, in any way, but raising errors: it must not need
;; what it is waiting for. And raising errors, what the compiler itself calls, and what the runtime calls, with what these call directly.
(define wasm-raising '(%trap raise raise-continuable error))
(define wasm-never-cold '(%detached %joined %on-error))
;; These, and what only they lead to, may be cold though the rules above would keep them: the report of a deadlock shows every thread, with
;; all that writing takes, and runs when nothing does; the text of an error for JavaScript needs the printer, and %js-text of lib/js.scm makes
;; a short one while it is not there.
(define wasm-may-wait '("%report-deadlock" "%report-thread-error" "condition->string"))

;; A procedure that JavaScript calls during a call cannot wait. Where the file can be had at once it is loaded then; else there is an error,
;; which the call raises as any other. That is also so for a call of a sync function when the program is not in a call (src/host-js.scm).
;; What such a call goes through must be there: the glue of each define-host that calls back or gives out a sync function, and what takes
;; an error out of it (%js-back). What the procedures that JavaScript is given call, nobody knows: the profile has to see them. It notes which
;; run during such a call, as "!name", and those are never cold. And what raises and reports an error must be there as well, with all that it
;; refers to: an error in such a call goes to its caller.
(define (wasm-callback-procedures procs)
  (define (gives-sync? f) (any (lambda (p) (and (js-function-type? (cdr p)) (js-sync-type? (cdr p)))) (js-function-params f)))
  (define ops (map (lambda (f) (js-op (js-function-number f))) (filter (lambda (f) (or (js-function-calls-back f) (gives-sync? f))) js-functions)))
  (define (mentions? x)
    (cond ((symbol? x) (memq x ops))
          ((pair? x) (and (not (eq? (car x) 'quote)) (or (mentions? (car x)) (mentions? (cdr x)))))
          (else #f)))
  (if (null? ops) '()
      (cons "%js-back" (map (lambda (p) (symbol->string (cadr p))) (filter (lambda (p) (mentions? (list-ref p 5))) procs)))))

;; The procedures that what waits refers to. procs: of the program, as src/backend-wasm.scm gets them; candidates: their names.
(define (wasm-waiting-procedures candidates procs)
  (define bodies (make-table))
  (define seen (make-table))
  (define (refer! name)
    (if (and (table-ref candidates name #f) (not (table-ref seen name #f)) (not (member name wasm-may-wait)))
        (begin (table-set! seen name #t)
               (let walk ((x (list-ref (table-ref bodies name #f) 5)))
                 (cond ((symbol? x) (if (not (memq x wasm-raising)) (refer! (symbol->string x))))
                       ((and (pair? x) (not (eq? (car x) 'quote))) (walk (car x)) (walk (cdr x))))))))
  (define callbacks (wasm-callback-procedures procs))
  (for-each (lambda (p) (table-set! bodies (symbol->string (cadr p)) p)) procs)
  (for-each refer! (cons "%cold-wait" (if (null? callbacks) '() (append (map symbol->string (cons '%on-error wasm-raising)) callbacks))))
  (table-keys seen))

(define wasm-calls-of (make-table))       ; index of a function -> its calls, as wasm-late-calls
(define wasm-refs-of (make-table))        ; and what it may refer to, as wasm-asm-refs
(define wasm-rooted '())                  ; labels that trees of the runtime take the slot of
(define wasm-recorded '())                ; --cold-record: names of procedures, the last one first
(define wasm-recorded-number (make-table))
(define wasm-record-candidates (make-table))  ; all that could have been noted

;; The name of a function without what says which of the procedure's functions it is. A library's name may have a space, "(srfi 69)add!", also
;; within the name of a lambda, "f/(srfi 69)add!": what is in parentheses does not count.
(define (wasm-procedure-name-of function-name)
  (let loop ((i 0) (depth 0))
    (cond ((= i (string-length function-name)) function-name)
          ((char=? (string-ref function-name i) #\() (loop (+ i 1) (+ depth 1)))
          ((char=? (string-ref function-name i) #\)) (loop (+ i 1) (- depth 1)))
          ((and (char=? (string-ref function-name i) #\space) (<= depth 0)) (substring function-name 0 i))
          (else (loop (+ i 1) depth)))))

(define (wasm-cold-reset!)
  (if wasm-files-list (wasm-read-files) (begin (set! wasm-file-names '()) (set! wasm-unit-files (make-table)) (set! wasm-file-after (make-table))))
  (if wasm-lazy-unit                     ; %eval-unit: src/lazy-eval.scm
      (begin (table-set! wasm-file-after "eval" '()) (table-set! wasm-unit-files wasm-lazy-unit "eval")))
  (set! wasm-calls-of (make-table)) (set! wasm-refs-of (make-table)) (set! wasm-rooted '()) (set! wasm-recorded '()) (set! wasm-recorded-number (make-table)))

;; Called by wasm-define-function!: what was added to wasm-late-calls while f was assembled.
(define (wasm-note-calls! f before)
  (table-set! wasm-refs-of (wasm-function-index f) wasm-asm-refs)
  (table-set! wasm-calls-of (wasm-function-index f)
              (let loop ((l wasm-late-calls)) (if (eq? l before) '() (cons (car l) (loop (cdr l)))))))
(define (wasm-calls f) (table-ref wasm-calls-of (wasm-function-index f) '()))

;; --cold-record: the lines of the custom section "profile", which the loader writes to TOWER_PROFILE with what ran.
(define (wasm-recorded-lines)
  (let ((groups (wasm-name-groups wasm-record-candidates)))
    (string-append* (map (lambda (name) (string-append (wasm-list-name groups name) "\n")) (reverse wasm-recorded)))))

;; --cold-record: the statements that come first in a procedure's function, if it is one of the candidates.
(define (wasm-record-statements candidates name)
  (set! wasm-record-candidates candidates)
  (let ((procedure (wasm-procedure-name-of name)))
    (if (not (table-ref candidates procedure #f)) '()
        (let ((n (or (table-ref wasm-recorded-number procedure #f)
                     (let ((n (table-count wasm-recorded-number)))
                       (table-set! wasm-recorded-number procedure n)
                       (set! wasm-recorded (cons procedure wasm-recorded))
                       n))))
          ;; 1: it has run; 3: during a call from JavaScript, too
          `((i32.store8 ,n (global.get wasm-profile)
                        ,(if (not (js-bridged?)) '(i 1)
                             `(i32.or (i32.load8_u ,n (global.get wasm-profile))
                                      (i32.add (i 1) (i32.shl (i32.ne (global.get depth) (i 0)) (i 1)))))))))))

;; The names of a list are what the compiler makes, and some of that is numbers that another build of the same program does not have: gxc numbers
;; what it makes (_%err190550%_, __tmp226418), and the compiler the lambdas of a procedure (f/lambda-4). The key of a name is without them; its
;; numbers say in which order the procedures of one key are, the lambdas' first: (key number ...).
(define (wasm-name-key name)
  (let ((p (wasm-name-parts name)))
    (cons (car p) (append (cadr p) (caddr p)))))
;; (key lambdas others): the numbers of the lambdas, and those of gxc and of the compiler's other names
(define (wasm-name-parts name)
  (define end (string-length name))
  (define slash (let find ((i 0)) (if (or (= i end) (char=? (string-ref name i) #\/)) i (find (+ i 1)))))
  (define (is? i . chars) (and (< i end) (memv (string-ref name i) chars)))
  (let loop ((i 0) (from 0) (parts '()) (lambdas '()) (others '()))
    (cond ((= i end)
           (list (string-append* (reverse (cons (substring name from end) parts))) (reverse lambdas) (reverse others)))
          ((not (char-numeric? (string-ref name i))) (loop (+ i 1) from parts lambdas others))
          (else
           (let* ((j (let past ((j i)) (if (and (< j end) (char-numeric? (string-ref name j))) (past (+ j 1)) j)))
                  (number (string->number (substring name i j))))
             (cond ((and (> i slash) (char=? (string-ref name (- i 1)) #\-) (or (= j end) (is? j #\/ #\:)))
                    (loop j j (cons (substring name from (- i 1)) parts) (cons number lambdas) others))
                   ((or (and (is? j #\%) (is? (+ j 1) #\_)) (and (>= i 5) (string=? (substring name (- i 5) i) "__tmp")))
                    (loop j j (cons (substring name from i) parts) lambdas (cons number others)))
                   (else (loop j from parts lambdas others))))))))
(define (wasm-numbers<? a b)
  (cond ((null? b) #f)
        ((null? a) #t)
        (else (or (< (car a) (car b)) (and (= (car a) (car b)) (wasm-numbers<? (cdr a) (cdr b)))))))
;; key -> the names of the candidates that have it, in their order
(define (wasm-name-groups candidates)
  (define groups (make-table))
  (for-each (lambda (name)
              (let ((k (wasm-name-key name)))
                (table-set! groups (car k) (cons (cons (cdr k) name) (table-ref groups (car k) '())))))
            (sort (table-keys candidates) string<?))
  (for-each (lambda (key)
              (table-set! groups key (map cdr (sort (table-ref groups key '()) (lambda (a b) (wasm-numbers<? (car a) (car b)))))))
            (table-keys groups))
  groups)
;; Of a group, those of one file.
(define (wasm-of-file group file)
  (filter (lambda (name) (equal? (table-ref procedure-files name #f) file)) group))
;; What --cold-record writes for a procedure: its key; and if others have that key, " k/n file": it is the k-th of the n with that key that come
;; from that file (the last part of its path). So another file that gains a lambda of the same key, as all of the top level have, changes nothing.
(define (wasm-list-name groups name)
  (let* ((key (car (wasm-name-key name))) (group (table-ref groups key '())))
    (if (null? (cdr group)) key
        (let* ((file (table-ref procedure-files name #f))
               (group (if file (wasm-of-file group file) group))
               (k (+ 1 (- (length group) (length (member name group))))))
          (string-append key " " (number->string k) "/" (number->string (length group)) (if file (string-append " " file) ""))))))
;; "key k/n" or "key k/n file" -> (key k n file), file #f in the lists of before; else #f
(define (wasm-numbered-name name)
  (let ((space (string-index name #\space)))
    (and space
         (let* ((rest (substring name (+ space 1) (string-length name)))
                (end (string-index rest #\space))
                (file (and end (substring rest (+ end 1) (string-length rest))))
                (rest (if end (substring rest 0 end) rest))
                (slash (string-index rest #\/))
                (k (and slash (string->number (substring rest 0 slash))))
                (n (and slash (string->number (substring rest (+ slash 1) (string-length rest))))))
           (and k n (list (substring name 0 space) k n file))))))

;; up to five names, a line each, for a warning
(define (wasm-first-of l)
  (apply string-append (let first ((l l) (k 5)) (if (or (null? l) (= k 0)) '() (cons (string-append "  " (car l) "\n") (first (cdr l) (- k 1)))))))

;; --cold: two tables, of the hot and of those that are forced to be cold. "!name" ran during a call from JavaScript, which cannot wait: it is hot
;; whatever else the list says. A name of the list is the procedure of exactly that name; else the one of its key, and among several of one key the
;; one at its place in their order among those of its file. Where the list and the program do not have the same number of them, those that the
;; one of the list may be are taken as it says (below). What a list names that the program does not have goes into the second file unless something else keeps it: say how many of either,
;; loudly. None at all of them: it is the list of another program.
;; With --cold, a big constant vector of the top level that nothing assigns, say a table of unicode.scm, becomes a procedure that is not inlined,
;; and what reads it calls that: so the data go to the second file with it, also when the readers are in the first file and do not come to the
;; table at a start. A table that the list says is read at a start stays as it is: nothing is gained there, and a call costs. Without a split,
;; and in C, nothing changes.
(define wasm-table-length 48)           ; shorter ones are not worth a call
(define wasm-kept-tables '())           ; names of those left as they are, which a list of what ran may have
(define (wasm-table-item? i)
  (and (eq? (car i) 'define)
       (match (caddr i) (('quote v) (and (vector? v) (>= (vector-length v) wasm-table-length))) (_ #f))))
;; A line "-PREFIX/*" makes cold what of the names under PREFIX/ nothing else says: a list of "-name" lines alone, which has all
;; else hot, can so leave out a library of which a program calls little, as "-main:std/*" (a
;; module of a program is main:NAME). What the top level calls by name, and what
;; that calls, stays hot: a start would wait for it.
;; With the "/": "cons*" and "string-append*" are names of procedures.
(define (wasm-prefix-line? l)
  (and (> (string-length l) 3) (char=? (string-ref l 0) #\-) (string-suffix? "/*" l)))
(define (wasm-under-prefix? name prefix-lines)
  (any (lambda (l) (string-prefix? (substring l 1 (- (string-length l) 1)) name)) prefix-lines))
;; Is the procedure of this name hot by the list? As `wasm-read-profile' and `wasm-cold-procedures' take it.
(define (wasm-hot-by-list)
  (if wasm-cold-record?
      (lambda (name) #f)
      (let* ((lines (filter (lambda (l) (not (string=? l ""))) (map string-trim (string-split (read-file wasm-cold-names) #\newline))))
             (only-cold? (every (lambda (l) (char=? (string-ref l 0) #\-)) lines))
             (prefixes (filter wasm-prefix-line? lines))
             (said (make-table)))
        (for-each (lambda (l) (table-set! said l #t)) lines)
        (lambda (name)
          (if only-cold?
              (not (or (table-ref said (string-append "-" name) #f) (wasm-under-prefix? name prefixes)))
              (or (table-ref said name #f) (table-ref said (string-append "!" name) #f)))))))
;; A table is then fetched once where a way reads it more than once, not at each read: where every way through an expression reads it, and it is
;; read twice or more there, its value goes into a variable. Only there: a way that reads no table, say that of ASCII, waits for no file.
(define (wasm-table-read x)             ; the name of the table if x reads one (wasm-defer-tables), else #f
  (and (pair? x) (eq? (car x) 'call) (null? (cddr x)) (pair? (cadr x)) (memq (car (cadr x)) '(global %global)) (cadr (cadr x))))
(define (wasm-parts x)                  ; the expressions in x which are evaluated as part of it
  (case (car x)
    ((quote global %global lambda) '())
    ((let letrec) (append (map cadr (cadr x)) (list (caddr x))))
    ((set-local! set-global!) (list (caddr x)))
    ((prim hint) (cddr x))
    (else (cdr x))))
(define (wasm-always-reads? name x)
  (and (pair? x)
       (or (eq? (wasm-table-read x) name)
           (if (eq? (car x) 'if)
               (or (wasm-always-reads? name (cadr x))
                   (and (pair? (cdddr x)) (wasm-always-reads? name (caddr x)) (wasm-always-reads? name (cadddr x))))
               (any (lambda (p) (wasm-always-reads? name p)) (wasm-parts x))))))
(define (wasm-reads-of name x)
  (cond ((not (pair? x)) 0)
        ((eq? (wasm-table-read x) name) 1)
        (else (apply + (map (lambda (p) (wasm-reads-of name p)) (wasm-parts x))))))
(define (wasm-fetch-once names x)
  (cond ((or (not (pair? x)) (memq (car x) '(quote global %global))) x)
        ((and (not (eq? (car x) 'begin))        ; (a begin may hold what says how a procedure is compiled)
              (find (lambda (name) (and (wasm-always-reads? name x) (> (wasm-reads-of name x) 1))) names))
         => (lambda (name)
              (let ((v (new-var name)))
                (define (use y)
                  (cond ((eq? (wasm-table-read y) name) v)
                        ((or (not (pair? y)) (memq (car y) '(quote global %global lambda))) y)
                        (else (map-core use y))))
                (list 'let (list (list v (list 'call (list 'global name)))) (wasm-fetch-once names (use x))))))
        (else (map-core (lambda (y) (wasm-fetch-once names y)) x))))
;; kept: names that must stay variables. The value is (library . program).
(define (wasm-defer-tables library program kept)
  (define items (append library program))
  (define tables (make-table))          ; name -> #t
  (define (assignments! x)
    (when (pair? x)
      (if (eq? (car x) 'set-global!) (table-set! tables (cadr x) #f))
      (for-each-core assignments! x)))
  (define (reads x)
    (cond ((not (pair? x)) x)
          ((eq? (car x) 'quote) x)
          ((and (memq (car x) '(global %global)) (table-ref tables (cadr x) #f)) (list 'call x))
          ((and (eq? (car x) 'lambda) (= (length x) 6))         ; the last part is the source
           (list 'lambda (cadr x) (caddr x) (list-ref x 3) (reads (list-ref x 4)) (list-ref x 5)))
          (else (let loop ((l x)) (if (pair? l) (cons (reads (car l)) (loop (cdr l))) l)))))
  (set! wasm-kept-tables '())
  (let ((hot? (wasm-hot-by-list)) (defined (make-table)))
    (for-each (lambda (i) (if (eq? (car i) 'define) (table-set! defined (cadr i) (+ 1 (table-ref defined (cadr i) 0))))) items)
    (for-each (lambda (i)
                (if (and (wasm-table-item? i) (= (table-ref defined (cadr i) 0) 1) (not (memq (cadr i) kept)))
                    (if (hot? (symbol->string (cadr i)))
                        (set! wasm-kept-tables (cons (symbol->string (cadr i)) wasm-kept-tables))
                        (table-set! tables (cadr i) #t))))
              items)
    (for-each assignments! items))
  (let ()
    (define (item i)
      (if (and (eq? (car i) 'define) (table-ref tables (cadr i) #f))
          (list 'define (cadr i)
                (list 'lambda (cadr i) '() #f (list 'begin '(prim %inlining '0) (caddr i)) (cons #f #f)))
          (let ((r (reads i)))
            (if (equal? r i) i (wasm-fetch-once (table-keys tables) r)))))      ; only where there is a read to place
    (cons (map item library) (map item program))))

(define (wasm-read-profile candidates)
  (define hot (make-table))
  (define forced (make-table))
  (define during-calls '())
  (define names 0)
  (define lost '())                       ; the last one first
  (define unsure (make-table))            ; key -> #t
  (define doubtful (make-table))          ; key -> #t, of names with numbers that are not "k/n"
  (define numbers (make-table))           ; "key n file" -> (candidates . vector of the marks that the list has for each k)
  (define only-cold? #t)
  (define exact (make-table))
  (define loose (make-table))             ; key -> ((numbers mark . name) ...), of the names that no procedure has
  (define groups #f)
  (define (take! mark name)
    (if (eqv? mark #\!) (set! during-calls (cons name during-calls)))
    (table-set! (if (eqv? mark #\-) forced hot) name #t))
  (define (lost! name) (set! lost (cons name lost)))
  ;; A name that is lost may be a (case-lambda ...) now: its procedures are name:clause1 and so on.
  (define (clauses mark name)
    (if (not (eqv? mark #\-))
        (let ((prefix (string-append name ":clause")))
          (for-each (lambda (c) (if (string-prefix? prefix c) (take! mark c))) (table-keys candidates)))))
  (define (group key)
    (if (not groups) (set! groups (wasm-name-groups candidates)))
    (table-ref groups key '()))
  (define all-lines (if wasm-cold-names (map string-trim (string-split (read-file wasm-cold-names) #\newline)) '()))
  (define lines (remove wasm-prefix-line? all-lines))
  (define later
    (let read ((l lines) (later '()))
      (cond ((null? l) (reverse later))
            ((string=? (car l) "") (read (cdr l) later))
            ((member (let ((l (car l))) (if (memv (string-ref l 0) '(#\- #\!)) (substring l 1 (string-length l)) l)) wasm-kept-tables)
             (read (cdr l) later))
            (else
             (let* ((line (car l)) (first (string-ref line 0))
                    (mark (and (or (char=? first #\-) (char=? first #\!)) first))
                    (name (if mark (substring line 1 (string-length line)) line)))
               (set! names (+ names 1))
               (if (not (eqv? mark #\-)) (set! only-cold? #f))
               (cond ((table-ref candidates name #f) (table-set! exact name #t) (take! mark name) (read (cdr l) later))
                     (else (read (cdr l) (cons (cons mark name) later)))))))))
  (for-each (lambda (entry)
              (let* ((mark (car entry)) (name (cdr entry)) (numbered (wasm-numbered-name name)))
                (if numbered
                    (let* ((key (car numbered)) (k (cadr numbered)) (n (caddr numbered)) (file (car (cdddr numbered)))
                           (all (group key))
                           (own (if file (wasm-of-file all file) all))
                           (g (if (null? own) all own)))       ; the file has another name now
                      (if (or (null? g) (not (<= 1 k n)))
                          (lost! name)
                          (let* ((id (string-append key " " (number->string n) (if file (string-append " " file) "")))
                                 (of (or (table-ref numbers id #f)
                                         (let ((of (cons g (make-vector (+ n 1) '())))) (table-set! numbers id of) of))))
                            (if (not (= n (length g))) (table-set! unsure (if file (string-append key " (" file ")") key) #t))
                            (vector-set! (cdr of) k (cons mark (vector-ref (cdr of) k))))))
                    (let ((k (wasm-name-key name)))
                      (table-set! loose (car k) (cons (cons (cdr k) entry) (table-ref loose (car k) '())))))))
            later)
  ;; The k-th of n in the list is, where the program has m with that key in that file, the j-th for j-k between 0 and m-n: exactly it if m = n.
  ;; With lambdas added or taken away anywhere in the file, the one that was k-th is among these. So the j-th is hot if one of those it may
  ;; be is hot by the list, and cold by a "-" line only if all of them are.
  (for-each (lambda (id)
              (let* ((of (table-ref numbers id #f)) (g (car of)) (marks (cdr of)) (n (- (vector-length marks) 1))
                     (d (- (length g) n)))
                (for-each (lambda (name j)
                            (let* ((from (max 1 (- j (max 0 d)))) (to (min n (- j (min 0 d))))
                                   (may (let loop ((k to) (may '())) (if (< k from) may (loop (- k 1) (cons (vector-ref marks k) may)))))
                                   (all (apply append may)))
                              (if (memv #\! all) (take! #\! name))
                              (if (memv #f all) (take! #f name))
                              (if (and (pair? may) (every (lambda (m) (memv #\- m)) may)) (take! #\- name))))
                          g (map (lambda (j) (+ j 1)) (iota (length g))))))
            (table-keys numbers))
  (for-each (lambda (key)
              (let ((entries (sort (table-ref loose key '()) (lambda (a b) (wasm-numbers<? (car a) (car b)))))
                    (free (filter (lambda (name) (not (table-ref exact name #f))) (group key))))
                (cond ((null? (group key)) (for-each (lambda (e) (lost! (cddr e)) (clauses (cadr e) (cddr e))) entries))
                      ((= (length entries) (length free)) (for-each (lambda (e name) (take! (cadr e) name)) entries free))
                      (else (table-set! doubtful key #t)))))
            (sort (table-keys loose) string<?))
  ;; A list of what ran does not say what it could not know: a procedure of the library that came or was renamed after the recording, and that
  ;; runs at every start, would be in the second file, and each start would wait for it. So those that ran at the start of our own program
  ;; (lib/cold-starts.txt, written by tests/gerbil/cold-list.sh) are hot too, where the list names none of their key.
  (if (and wasm-cold-names (not only-cold?))
      (let ((starts (string-append library-directory "cold-starts.txt")) (named (make-table)))
        (define (key name) (let ((numbered (wasm-numbered-name name))) (if numbered (car numbered) (car (wasm-name-key name)))))
        (for-each (lambda (l)
                    (if (not (string=? l ""))
                        (table-set! named (key (if (memv (string-ref l 0) '(#\- #\!)) (substring l 1 (string-length l)) l)) #t)))
                  lines)
        (if (file-exists? starts)
            (for-each (lambda (k)
                        (if (not (or (string=? k "") (table-ref named k #f)))
                            (for-each (lambda (name) (table-set! hot name #t)) (group k))))
                      (map string-trim (string-split (read-file starts) #\newline))))))
  ;; A list of "-name" lines alone says what is cold, and all else is hot: for what a library knows of all programs.
  (if (and only-cold? (or (> names 0) (any wasm-prefix-line? all-lines)))
      (let ((prefixes (filter wasm-prefix-line? all-lines)))
        (for-each (lambda (l)
                    (if (not (any (lambda (name) (wasm-under-prefix? name (list l))) (table-keys candidates)))
                        (write-string (string-append "warning: " wasm-cold-names ": nothing is under " l "\n") stderr)))
                  prefixes)
        (for-each (lambda (name)
                    (if (not (or (table-ref forced name #f) (wasm-under-prefix? name prefixes) (wasm-of-unnamed-method? name)))
                        (table-set! hot name #t)))
                  (table-keys candidates))))
  (for-each (lambda (key)
              (for-each (lambda (name) (table-set! hot name #t) (table-delete! forced name)) (group key)))
            (table-keys doubtful))
  (if (pair? (table-keys doubtful))
      (write-string
       (string-append "warning: " wasm-cold-names ": " (number->string (length (table-keys doubtful)))
                      " names with numbers other than the program's are of another number of procedures than it has; all of them are in the first file: "
                      (apply string-append (map (lambda (k) (string-append k " ")) (sort (table-keys doubtful) string<?))) "\n")
       stderr))
  (if (pair? (table-keys unsure))
      (write-string
       (string-append "warning: " wasm-cold-names ": " (number->string (length (table-keys unsure)))
                      " names are of another number of procedures in the program than in the list; which are which is guessed by their order: "
                      (apply string-append (map (lambda (k) (string-append k " ")) (sort (table-keys unsure) string<?))) "\n")
       stderr))
  (if (pair? lost)
      (let* ((n (length lost)) (none? (= n names)))
        (write-string
         (string-append (if none? "error: " "warning: ") wasm-cold-names ": " (number->string n) " of " (number->string names)
                        " names not found in the program; the list is stale: record it again. The first of them:\n"
                        (wasm-first-of (reverse lost)))
         stderr)
        (if none? (exit 65))))
  (for-each (lambda (name) (table-set! hot name #t) (table-delete! forced name)) during-calls)
  ;; A handler runs only when something fails, so no recording sees it: with a "!" procedure, all the lambdas lexically in it stay, too.
  (for-each (lambda (name)
              (if (wasm-inside? name (lambda (p) (and (not (string=? p "%main")) (member p during-calls))))
                  (begin (table-set! hot name #t) (table-delete! forced name))))
            (table-keys candidates))
  (cons hot (cons forced (if only-cold? (filter wasm-prefix-line? all-lines) '()))))

;; Is it a procedure that only unnamed methods lead to, or one inside such a procedure? See note-unnamed-methods! in r7rs-compile.scm.
;; The table has all top-level procedures: a "/" may be part of a name, as in hash-table-ref/default, so the longest known one decides.
(define (wasm-of-unnamed-method? name)
  (let loop ((i (string-length name)))
    (and (> i 0)
         (let ((known (if (or (= i (string-length name)) (char=? (string-ref name i) #\/))
                          (table-ref wasm-method-colds (substring name 0 i) 'none)
                          'none)))
           (if (eq? known 'none) (loop (- i 1)) known)))))

;; Is the procedure of that name a lambda lexically inside one for which outer? is true? Their names are outer/inner.
(define (wasm-inside? name outer?)
  (let loop ((i (- (string-length name) 1)))
    (and (> i 0)
         (or (and (char=? (string-ref name i) #\/) (outer? (substring name 0 i))) (loop (- i 1))))))
;; The library's procedures through which errors go: they, what they call and the lambdas in all of these stay.
(define wasm-error-path '(%trap raise raise-continuable error %on-error with-exception-handler with-exception-catcher))
(define (wasm-error-path? name)         ; "with-exception-catcher", "(gambit)with-exception-catcher"
  (let* ((close (and (> (string-length name) 0) (char=? (string-ref name 0) #\() (string-index name #\))))
         (start (cond (close (+ close 1)) ((string-prefix? "r7:" name) 3) (else 0)))
         (short (substring name start (string-length name))))
    (any (lambda (s) (string=? short (symbol->string s))) wasm-error-path)))
;; The procedures that are not in the first file: a table, name -> number of the file. functions: all of them; runtime?: is f one of the runtime, or a general function?
(define (wasm-cold-procedures candidates procs functions not-a-procedure?)
  (define profile (wasm-read-profile candidates))
  (define hot (car profile))
  (define forced (cadr profile))
  (define prefixes (cddr profile))
  (define callees (make-table))           ; procedure -> names of the procedures that its functions call
  (define roots (map symbol->string (append wasm-raising wasm-never-cold wasm-rooted)))
  (for-each (lambda (f)
              (let ((from (if (not-a-procedure? f) #f (wasm-procedure-name-of (wasm-function-name f)))))
                (for-each (lambda (call)
                            (let ((to (wasm-procedure-name-of (wasm-function-name (cddr call)))))
                              (cond ((not (table-ref candidates to #f)) #f)
                                    (from (table-set! callees from (cons to (table-ref callees from '()))))
                                    ;; called by the runtime, not by a procedure of this program
                                    ((not (string-suffix? " (any arguments)" (wasm-function-name f))) (set! roots (cons to roots))))))
                          (wasm-calls f))))
            functions)
  (let ((never (make-table)))
    (for-each (lambda (name) (table-set! never name #t)) (wasm-waiting-procedures candidates procs))
    (let visit ((l roots))
      (for-each (lambda (name)
                  (if (not (or (table-ref never name #f) (member name wasm-may-wait)))
                      (begin (table-set! never name #t)
                             ;; The top level is no call that cannot wait: what it calls need not be there for that.
                             (if (not (string=? name "%main")) (visit (table-ref callees name '()))))))
                l))
    ;; the error path, with the lambdas in its procedures
    (let ((path (make-table)))
      (let visit ((l (filter wasm-error-path? (table-keys candidates))))
        (for-each (lambda (name)
                    (if (not (table-ref path name #f))
                        (begin (table-set! path name #t) (table-set! never name #t) (visit (table-ref callees name '())))))
                  l))
      (let again ()
        (let ((more (filter (lambda (name) (and (not (table-ref path name #f))
                                                (wasm-inside? name (lambda (p) (and (not (string=? p "%main")) (table-ref path p #f))))))
                            (table-keys candidates))))
          (when (pair? more)
            (for-each (lambda (name) (table-set! path name #t) (table-set! never name #t)) more)
            (for-each (lambda (name) (for-each (lambda (c) (table-set! never c #t)) (table-ref callees name '()))) more)
            (again)))))
    ;; under a "-PREFIX/*" line: what the top level calls by name, and what that calls, is hot
    (if (pair? prefixes)
        (let ((seen (make-table)))
          (let visit ((l (filter (lambda (name) (or (string=? name "%main") (string-prefix? "%main/" name))) (table-keys callees))))
            (for-each (lambda (name)
                        (if (not (table-ref seen name #f))
                            (begin (table-set! seen name #t)
                                   (if (wasm-under-prefix? name prefixes) (table-set! hot name #t))
                                   (visit (table-ref callees name '())))))
                      l))))
    (let ((where (make-table)))
      (for-each (lambda (name)
                  (if (not (table-ref never name #f))
                      (let* ((unit (table-ref procedure-units name #f))
                             (file (and unit (table-ref wasm-unit-files unit #f)))
                             (cold? (and wasm-cold-names (or (not (table-ref hot name #f)) (table-ref forced name #f)))))
                        (cond (cold? (table-set! where name (wasm-file-number! (if file (string-append file ".cold") "cold"))))
                              (file (table-set! where name (wasm-file-number! file)))))))
                (sort (table-keys candidates) string<?))          ; so that the numbers of the files are the same in every build
      where)))

;; 1 if file n is there, having loaded it if that could be done at once (tower.js: path_readlink with -4, n as the address of the path).
(define (wasm-cold-runtime)
  `(($wasm-cold-now ((n i)) "i" ()
      (drop (call path_readlink (i -4) n (i 0) (i 0) (i 0) (i 24)))
      (return (i32.load 0 (i 24))))
    ;; What the stub of a function does whose arguments are in `more': others use that place while the thread waits. As $retry-general; what: as in %wasm-cold-load.
    ($cold-general ((sp i) (hp i) (self L) (what L)) "" ((n i))
      (set n (i32.shl (global.get argc) (i 3)))
      (set sp (i32.sub sp n))
      (memory.copy sp (i ,wasm-more-base) n)
      ,(wasm-push-frame '$start-general '(i64.and what (l (fix 16777215))) 'self '(i64.extend_i32_u n))
      (return_call (procedure %cold-wait) sp hp (l 5) what))
;; (%wasm-cold-load what reporting), what: the file's number * 2^24 + slot,, for lib/cold.scm, when the stub of that slot could not load the file at once: 0, it is there; -1, it cannot
    ;; be had; -2, it is of another build; else the number of a promise for it (-5, which gets the slot too, to say what waits). reporting: 1 while the error that it could not be loaded is
    ;; reported; if the file cannot be had then, outside a call, the program ends. During a call from JavaScript, where nothing can wait: -2, or the name of the procedure (-6).
    (procedure (%wasm-cold-load what reporting) ((bytes i) (n i))
      ,@(if (not (js-bridged?)) '()
            `((if (global.get depth)
                  ((drop (call path_readlink (i -5) (i32.wrap_i64 ,(wasm-unfix 'reporting)) (i 1) (i32.wrap_i64 ,(wasm-unfix 'what)) (i 0) (i 24)))
                   (set n (i32.load 0 (i 24)))
                   (if (i32.or (i32.eqz n) (i32.eq n (i -2))) (,(wasm-return-word (wasm-fix '(i64.extend_i32_s n)))))
                   ,(wasm-space-for '(i 1040))
                   (drop (call path_readlink (i -6) (i32.wrap_i64 ,(wasm-unfix 'what)) (i 0) (i32.add hp (i 8)) (i 1023) (i 24)))
                   (set bytes (i32.load 0 (i 24)))
                   ,(wasm-return-word '(call $intern (i32.add hp (i 8)) bytes))))))
      (drop (call path_readlink (i -5) (i32.wrap_i64 ,(wasm-unfix 'reporting)) (i 0) (i32.wrap_i64 ,(wasm-unfix 'what)) (i 0) (i 24)))
      ,(wasm-return-word (wasm-fix '(i64.extend_i32_s (i32.load 0 (i 24))))))
;; (%wasm-load-file name), --files: asks for the file of that name, its bytes (-7). 0, it is there; else the number of a promise, or less than 0.
    ,@(if (not wasm-files-list) '()
          `((procedure (%wasm-load-file name) ()
              ,(wasm-unless-ok (wasm-kind? 'name 16) (wasm-trap '%wasm-load-file 'name '(l 5)))
              (drop (call path_readlink (i -7) ,(wasm-string-start 'name) ,(wasm-address (wasm-count-of 'name)) (i 0) (i 0) (i 24)))
              ,(wasm-return-word (wasm-fix '(i64.extend_i32_s (i32.load 0 (i 24))))))))))

;; The stub of f: the file is loaded now if it can be; else the arguments are saved as for a collection, and the thread waits (%cold-wait).
(define (wasm-cold-save-function signature)
  (or (table-ref wasm-cold-saves signature #f)
      (let* ((n (string-length signature)) (k (- n 3)) (size (* 8 (+ k 2)))
             (save (wasm-new-function (string-append "cold " signature) (string-append (substring signature 0 (- n 1)) "L>")))
             (wait (wasm-entry-function '%cold-wait)))
        (wasm-retry-function signature)         ; its other half takes the arguments out of the frame and calls
        (table-set! wasm-cold-saves signature save)
        (wasm-define-function! save '() '()
          `((set 0 (i32.sub (local.get 0) (i ,size)))
            (i64.store 0 (local.get 0) ,(wasm-frame-word (table-ref wasm-restarts signature #f)))
            (i64.store 8 (local.get 0) (i64.and (local.get ,(+ k 2)) (l (fix 16777215))))     ; the slot, without the file's number
            ,@(map (lambda (i) `(i64.store ,(* 8 (+ i 2)) (local.get 0) (local.get ,(+ i 2)))) (iota k))
            (return_call ,wait (local.get 0) (local.get 1) (l 5) (local.get ,(+ k 2)))))        ; which slot it is
        save)))
(define wasm-cold-saves (make-table))

;; Has f its arguments in `more'? A signature does not tell: that of a procedure without parameters is the same.
(define (wasm-general-function? f)
  (or (eq? f (table-ref wasm-named '$apply-many #f)) (string-suffix? " (any arguments)" (wasm-function-name f))))
(define wasm-stubbed '())                ; the functions that got a stub, for the .slots file
(define (wasm-make-stub! f file)
  (let* ((signature (wasm-function-signature f))
         (parameters (map (lambda (i) `(local.get ,i)) (iota (- (string-length signature) 1)))))
    (set! wasm-stubbed (cons f wasm-stubbed))
    (wasm-define-function! f '() '() `((return_call ,(wasm-cold-stub f signature file) ,@parameters (i ,(wasm-slot-of f)))))))

;; What the stubs of one signature and file share: they give it the arguments and their slot, so that a stub is a few bytes.
(define (wasm-cold-stub f signature file)
  (let* ((general? (wasm-general-function? f))
         (key (string-append signature " " (number->string file) (if general? " general" ""))))
    (or (table-ref wasm-cold-stubs key #f)
        (let* ((n (string-length signature))
               (parameters (map (lambda (i) `(local.get ,i)) (iota (- n 1))))
               (slot `(local.get ,(- n 1)))
               (there (wasm-there-global file))
               (stub (wasm-new-function (string-append "cold stub " key) (string-append (substring signature 0 (- n 1)) "i>"))))
          (table-set! wasm-cold-stubs key stub)
          (wasm-define-function! stub '() '()
            `((if (i32.eqz (global.get ,there))
                  ((if (i32.eqz (call $wasm-cold-now (i ,file)))
                       ((return_call ,(if general? (wasm-runtime-function '$cold-general) (wasm-cold-save-function signature))
                                     ,@parameters ,(wasm-fix `(i64.add (i64.extend_i32_u ,slot) (l ,(* file 16777216)))))))  ; past 2^31 from file 128
                   (global.set ,there (i 1))))
              (return_call_indirect ,signature ,@parameters ,slot)))
          stub))))
(define wasm-cold-stubs (make-table))

;; calls: those of one function, the last one first; numbers: whom each calls, in that order. Each call has a place of five bytes (see wasm.scm);
;; the number goes there as short as it can be and what follows moves up, so this is done once, when the whole function is assembled.
(define (wasm-patch-calls! calls numbers)
  (if (pair? calls)
      (let* ((bytes (car (car calls))) (string (wasm-bytes-string bytes)))
        (define (copy! from to w)              ; the bytes from `from' to `to' go to w
          (if (= from to) w
              (begin (byte-set! string w (byte-ref string from)) (copy! (+ from 1) to (+ w 1)))))
        (let loop ((calls (reverse calls)) (numbers (reverse numbers)) (from 0) (w 0))
          (if (null? calls)
              (set-wasm-bytes-fill! bytes (copy! from (wasm-bytes-fill bytes) w))
              (let ((position (cadr (car calls))))
                (let number! ((n (car numbers)) (w (copy! from position w)))
                  (if (< n 128)
                      (begin (byte-set! string w n) (loop (cdr calls) (cdr numbers) (+ position 5) (+ w 1)))
                      (begin (byte-set! string w (bitwise-or 128 (bitwise-and n 127)))
                             (number! (shift-right n 7) (+ w 1)))))))))))

;; The other files are beside the first: name.wasm, name.cold.wasm, name.NAME.wasm.
(define (wasm-cold-file-name output file digest)
  (let ((end (string-append "." file (if wasm-cold-digest-name? (string-append "." digest) ""))))
    (if (string-suffix? ".wasm" output) (string-append (substring output 0 (- (string-length output) 5)) end ".wasm") (string-append output end))))

(define (wasm-run-todo!)
  (let loop () (when (pair? wasm-todo) (let ((write! (car wasm-todo))) (set! wasm-todo (cdr wasm-todo)) (write!) (loop)))))

;; What of the other files the first one has to know: the functions that need a stub, and the static data that only one other file refers to,
;; which can then wait for it. The first file has: the functions that stay, the symbols, the descriptions, and what these lead to. A function that
;; moves needs a stub if something outside its file calls it or holds its slot; its file fills the slots of the others when it comes. file-of:
;; index of a function -> the number of its file, if not the first. forced: functions that need a stub in any case. Returns (needs-stub . owners),
;; owners: for each object of the data, the number of its file, 0 the first.
(define (wasm-cold-reach functions file-of forced)
  (define data (image-data c-image))
  (define size (array-size data))
  (define starts (list->vector (reverse image-starts)))        ; where the objects begin, ascending
  (define count (vector-length starts))
  (define owners (make-vector count #f))
  (define needs-stub (make-table))        ; index of a function -> #t
  (define by-slot (make-vector wasm-slot-count #f))
  (define todo '())                       ; objects whose words are to be looked at
  (define (of f) (table-ref file-of (wasm-function-index f) 0))
  (define (object-of i)                   ; the last one that begins at or before word i
    (let loop ((low 0) (high (- count 1)))
      (if (= low high) low
          (let ((middle (quotient (+ low high 1) 2)))
            (if (<= (vector-ref starts middle) i) (loop middle high) (loop low (- middle 1)))))))
  (define (word-of! i from)               ; what two files refer to is the first's
    (if (< i size)
        (let* ((k (object-of i)) (was (vector-ref owners k)) (now (if (or (not was) (eqv? was from)) from 0)))
          (if (not (eqv? was now)) (begin (vector-set! owners k now) (set! todo (cons k todo)))))))
  (define (function! f from) (if (not (or (= (of f) 0) (= (of f) from))) (table-set! needs-stub (wasm-function-index f) #t)))
  (define (slot! n from) (if (< n (vector-length by-slot)) (let ((f (vector-ref by-slot n))) (if f (function! f from)))))
  (define (look! w from)                  ; a word of the image
    (match w
      (('pointer index tag array) (if (eq? array data) (word-of! index from)))
      (('code label) (slot! (wasm-closure-code-slot label) from))
      (('other-code label) (slot! (wasm-slot-of (wasm-general-function label)) from))
      (_ #f)))
  (for-each (lambda (f) (if (wasm-function-slot f) (vector-set! by-slot (wasm-function-slot f) f))) functions)
  (for-each (lambda (f)
              (let ((from (of f)))
                (for-each (lambda (call) (function! (cddr call) from)) (wasm-calls f))
                (for-each (lambda (r)
                            (cond ((< r 0) (slot! (- -1 r) from))
                                  ((and (>= r wasm-base) (< r (+ wasm-base (* 8 size)))) (word-of! (quotient (- r wasm-base) 8) from))))
                          (table-ref wasm-refs-of (wasm-function-index f) '()))))
            functions)
  (for-each (lambda (f) (function! f 0)) forced)
  (for-each (lambda (e) (look! (cdr e) 0)) (table->list (image-symbols c-image)))   ; all of them: string->symbol has to find them
  (let loop ((i 0)) (when (< i (array-size wasm-info)) (look! (vector-ref (array-words wasm-info) i) 0) (loop (+ i 1))))
  (let visit ()
    (when (pair? todo)
      (let* ((k (car todo)) (end (if (< (+ k 1) count) (vector-ref starts (+ k 1)) size)))
        (set! todo (cdr todo))
        (let loop ((i (vector-ref starts k))) (when (< i end) (look! (vector-ref (array-words data) i) (vector-ref owners k)) (loop (+ i 1))))
        (visit))))
  (cons needs-stub
        (let loop ((k (- count 1)) (ranges '()))     ; ((first end . file) ...) of what is not the first's
          (if (< k 0) ranges
              (let ((start (vector-ref starts k)) (end (if (< (+ k 1) count) (vector-ref starts (+ k 1)) size))
                    (file (or (vector-ref owners k) 0)))
                (loop (- k 1) (cond ((= file 0) ranges)
                                    ((and (pair? ranges) (= (car (car ranges)) end) (= (cddr (car ranges)) file))
                                     (cons (cons start (cons (cadr (car ranges)) file)) (cdr ranges)))
                                    (else (cons (cons start (cons end file)) ranges)))))))))

;; The segments for the bytes of s from `from' to `to', which belong at wasm-base + that: without the longer runs of zeros, as memory starts so.
(define (wasm-data-segments s from to)
  (define (zero? i) (char=? (string-ref s i) #\nul))
  (let loop ((i from) (segments '()))
    (cond ((= i to) (reverse segments))
          ((zero? i) (loop (+ i 1) segments))
          (else (let run ((j (+ i 1)) (end (+ i 1)))           ; end: after the last byte that is not zero
                  (if (and (< j to) (< (- j end) 256))       ; a segment of its own costs more than shorter runs of zeros do after brotli
                      (run (+ j 1) (if (zero? j) end (+ j 1)))
                      (loop end (cons (cons (+ wasm-base i) (substring s i end)) segments))))))))

;; Which functions and data move, and the stubs for them. Before the data and the table of descriptions are made: a stub may take a slot.
;; Returns what wasm-write-split needs: the functions that move, with their code, calls and file, which of them have a stub, and the data that moves.
(define (wasm-make-stubs! where forced)
  (define along (make-table))            ; index -> file, of the functions that are no procedures and go with those that call them
  (define hot (make-table))              ; index of a function with a result -> #t, when it must stay in the first file
  ;; A function with a result (a direct function, or what one calls: its signature does not end in >) needs no stub: the cold stubs,
  ;; saves and restarts are for functions with none, as the signatures of segments are. One that would need a stub stays in the first file.
  (define (result? f) (let ((signature (wasm-function-signature f)))
                        (not (char=? (string-ref signature (- (string-length signature) 1)) #\>))))
  (define (file f) (if (and (result? f) (table-ref hot (wasm-function-index f) #f)) 0
                       (or (table-ref along (wasm-function-index f) #f) (table-ref where (wasm-procedure-name-of (wasm-function-name f)) 0))))
  (define all (reverse wasm-functions))
  (let loop ()
    (set! along (make-table))
    (wasm-take-along! all file along)
    (let* ((moved (filter (lambda (f) (> (file f) 0)) all))
           (file-of (make-table))        ; index of a function -> its file
           (_ (for-each (lambda (f) (table-set! file-of (wasm-function-index f) (file f))) moved))
           (reach (wasm-cold-reach all file-of forced))
           (needs-stub (car reach))
           (more (filter (lambda (f) (and (result? f) (table-ref needs-stub (wasm-function-index f) #f))) moved)))
      (if (pair? more)
          (begin (for-each (lambda (f) (table-set! hot (wasm-function-index f) #t)) more) (loop))
          (let ((bodies (map (lambda (f) (list f (wasm-function-code f) (wasm-calls f) (file f))) moved)))
            (set! wasm-globals (append wasm-globals (wasm-there-globals)))
            (for-each (lambda (f) (if (table-ref needs-stub (wasm-function-index f) #f) (wasm-make-stub! f (file f)))) moved)
            (wasm-run-todo!)
            (list bodies file-of needs-stub (cdr reach)))))))

;; Which file has what of the data is decided before the data are complete. What is made or given a value later must not point where it may not:
;; the first file's data and functions only into the first file's data, another file's only into those and into its own, which are there when it
;; is. Else something is read before it is there, or never. Stops the build. words: of the data; others: words of the first file that are not among
;; them; functions: all. split: of wasm-make-stubs!.
(define (wasm-check-pointers! split words size others functions)
  (define file-of (cadr split))
  (define needs-stub (caddr split))
  (define owner (make-vector size 0))
  (define (check! from to what)
    (if (and (< to size) (not (= (vector-ref owner to) 0)) (not (= (vector-ref owner to) from)))
        (error "--cold or --files: something of one file points into the data of another" what from (vector-ref owner to))))
  (define (word! w from)
    (match w
      (('pointer index tag array) (if (eq? array (image-data c-image)) (check! from index 'data)))
      (_ #f)))
  (for-each (lambda (r) (let loop ((i (car r))) (when (< i (cadr r)) (vector-set! owner i (cddr r)) (loop (+ i 1))))) (cadddr split))
  (let loop ((i 0)) (when (< i size) (word! (vector-ref words i) (vector-ref owner i)) (loop (+ i 1))))
  (for-each (lambda (w) (word! w 0)) others)
  (for-each (lambda (f)
              (let* ((i (wasm-function-index f)) (from (if (table-ref needs-stub i #f) 0 (table-ref file-of i 0))))    ; a stub is the first's
                (for-each (lambda (r) (if (and (>= r wasm-base) (< r (+ wasm-base (* 8 size)))) (check! from (quotient (- r wasm-base) 8) (wasm-function-name f))))
                          (table-ref wasm-refs-of i '()))))
            functions))
;; What is called only directly, without a slot, and only from one other file, goes into that file too: the procedures written in wasm that only
;; it needs, and what takes up after a collection in its procedures. `along' is filled. We take all that have callers, then drop those that
;; the first file or two files call, until nothing changes. Not for a program that loads modules: they ask the first file for functions by name.
(define (wasm-take-along! all file along)
  (define needed (map wasm-runtime-function '($wasm-cold-now $cold-general)))     ; the stubs, made later, call them
  (define callers (make-table))          ; index -> the functions that call it
  (for-each (lambda (f)
              (for-each (lambda (call)
                          (let ((i (wasm-function-index (cddr call))))
                            (table-set! callers i (cons f (table-ref callers i '())))))
                        (wasm-calls f)))
            all)
  (let* ((candidates (filter (lambda (f) (and (not wasm-with-modules?) (not (memq f needed)) (= (file f) 0) (not (wasm-function-slot f))
                                          (pair? (table-ref callers (wasm-function-index f) '()))))
                             all))
         (guess (make-table))            ; index -> a file, or 0
         (file-or-guess (lambda (f) (let ((g (table-ref guess (wasm-function-index f) #f))) (if g g (file f))))))
    (for-each (lambda (f) (table-set! guess (wasm-function-index f) #t)) candidates)
    (let again ()
      (let ((changed #f))
        (for-each (lambda (f)
                    (let* ((i (wasm-function-index f))
                           (files (delete-duplicates (remove (lambda (x) (eq? x #t)) (map file-or-guess (table-ref callers i '())))))
                           (now (cond ((null? files) #t) ((null? (cdr files)) (car files)) (else 0))))
                      (if (not (eqv? now (table-ref guess i #f))) (begin (table-set! guess i now) (set! changed #t)))))
                  candidates)
        (if changed (again))))
    (for-each (lambda (f) (let ((g (table-ref guess (wasm-function-index f) #f))) (if (and (number? g) (> g 0)) (table-set! along (wasm-function-index f) g))))
              candidates)))

;; (name kind index) ...: the first of each name.
(define (wasm-distinct-exports l)
  (define seen (make-table))
  (filter (lambda (e) (and (not (table-ref seen (car e) #f)) (begin (table-set! seen (car e) #t) #t))) l))

;; Writes the first file to port and the others beside it. exports: of the first, but functions, given when it is numbered.
(define (wasm-write-split split port data pages exports custom)
  (define bodies (car split))
  (define file-of (cadr split))
  (define needs-stub (caddr split))
  (define ranges (cadddr split))          ; words of the data: ((first end . file) ...)
  (define numbers (iota (length wasm-file-names) 1))
  (define all-data (substring (wasm-bytes-string data) 0 (wasm-bytes-fill data)))
  (define first-data                      ; all but those words
    (let loop ((from 0) (ranges ranges) (segments '()))
      (if (null? ranges)
          (apply append (reverse (cons (wasm-data-segments all-data from (string-length all-data)) segments)))
          (loop (* 8 (cadr (car ranges))) (cdr ranges) (cons (wasm-data-segments all-data from (* 8 (car (car ranges)))) segments)))))
  (define (data-of n)
    (apply append (map (lambda (r) (if (= (cddr r) n) (wasm-data-segments all-data (* 8 (car r)) (* 8 (cadr r))) '())) ranges)))
  (define wasi (map (lambda (e) (let ((place (or (wasm-import-place (car e)) (cons "wasi_snapshot_preview1" (symbol->string (car e))))))
                                  (list (car place) (cdr place) 0 (cdr e))))
                    wasm-imports))
  (define (moved? f) (> (table-ref file-of (wasm-function-index f) 0) 0))
  (define absent (wasm-new-function "not loaded" ">"))           ; in the slots that only the other files fill
  (define main (filter (lambda (f) (or (not (moved? f)) (table-ref needs-stub (wasm-function-index f) #f))) (reverse wasm-functions)))
  (define main-calls (map wasm-calls main))
  ;; For each file: its bodies, and what they call that is not among them, which the first file has. All by the old numbers, before any is new.
  (define files
    (map (lambda (n)
           (let ((mine (filter (lambda (body) (= (cadddr body) n)) bodies))
                 (ours (make-table)) (wanted? (make-table)) (wanted '()))
             (for-each (lambda (body) (table-set! ours (wasm-function-index (car body)) #t)) mine)
             (for-each (lambda (body)
                         (for-each (lambda (call)
                                     (let* ((to (cddr call)) (i (wasm-function-index to)))
                                       (if (not (or (table-ref ours i #f) (table-ref wanted? i #f)))
                                           (begin (table-set! wanted? i #t) (set! wanted (cons to wanted))))))
                                   (caddr body)))
                       mine)
             (if (wasm-packed-run n)     ; the file unpacks its static data when it is instantiated
                 (let* ((unpack (wasm-runtime-function '$unpack)) (i (wasm-function-index unpack)))
                   (if (not (table-ref wanted? i #f)) (begin (table-set! wanted? i #t) (set! wanted (cons unpack wanted))))))
             (let ((wanted (reverse wanted)))
               (vector mine wanted
                       (map (lambda (body) (map (lambda (call) (wasm-function-index (cddr call))) (caddr body))) mine)
                       (map wasm-function-index wanted)
                       (map (lambda (body) (wasm-function-index (car body))) mine)))))
         numbers))
  (define exported                        ; what the other files call of the first, each once
    (let ((seen (make-table)))
      (filter (lambda (f) (and (not (table-ref seen (wasm-function-index f) #f)) (begin (table-set! seen (wasm-function-index f) #t) #t)))
              (apply append (map (lambda (file) (vector-ref file 1)) files)))))
  ;; The names under which the first file exports them are numbers: nothing reads them but the other files, and a function has its name in the name section.
  (define export-names                    ; name of a function -> the number
    (let ((names (make-table)))
      (for-each (lambda (f i) (table-set! names (wasm-function-name f) (number->string i))) exported (iota (length exported)))
      names))
  (define (export-name f) (table-ref export-names (wasm-function-name f) #f))
  (wasm-define-function! absent '() '() '())
  (let ((number (make-table)) (first (length wasi)) (first-bytes #f))
    (for-each (lambda (f i) (table-set! number (wasm-function-index f) (+ first i))) main (iota (length main)))
    (for-each (lambda (calls) (wasm-patch-calls! calls (map (lambda (call) (table-ref number (wasm-function-index (cddr call)) #f)) calls)))
              main-calls)
    (for-each (lambda (f) (set-wasm-function-index! f (table-ref number (wasm-function-index f) #f))) main)
    (set-wasm-function-index! absent (+ first (length main)))
    (let ((slots (make-vector wasm-slot-count absent)))
      (for-each (lambda (f) (if (wasm-function-slot f) (vector-set! slots (wasm-function-slot f) f))) main)
      (set! first-bytes (wasm-written (lambda (port) (wasm-write-sections port wasi (append main (list absent)) wasm-slot-count pages
        (map (lambda (g) (list (car g) (cadr g) (caddr g) #t)) wasm-globals)
        (wasm-distinct-exports     ; what a program with modules exports names the globals and the table, too
         (append (exports)
                 (map (lambda (g i) (list (symbol->string (car g)) 3 i)) wasm-globals (iota (length wasm-globals)))
                 (list (list "funcref" 1 0))
                 (map (lambda (f) (list (export-name f) 0 (wasm-function-index f))) exported)))
        '(i 1) (cdr (vector->list slots)) 'segments first-data
        (if wasm-files-list (append custom (list (cons "files" (wasm-files-section)))) custom))))))
    (let* ((others
            (map (lambda (file n)
                   (let* ((mine (vector-ref file 0)) (wanted (vector-ref file 1))
                          (imports (append wasi
                                           (list (list "main" "memory" 2 #f) (list "main" "funcref" 1 #f))
                                           (map (lambda (g) (list "main" (symbol->string (car g)) 3 (list (cadr g) #t))) wasm-globals)
                                           (map (lambda (f) (list "main" (export-name f) 0 (wasm-function-signature f))) wanted)))
                          (defined (map (lambda (body) (make-wasm-function (wasm-function-name (car body)) (wasm-function-signature (car body)) #f
                                                                           (wasm-function-slot (car body)) (cadr body)))
                                        mine))
                          (new (make-table)))
                     (for-each (lambda (f old i) (table-set! new old (+ first i))) wanted (vector-ref file 3) (iota (length wanted)))
                     (for-each (lambda (f old i) (set-wasm-function-index! f (+ first (length wanted) i)) (table-set! new old (wasm-function-index f)))
                               defined (vector-ref file 4) (iota (length defined)))
                     (for-each (lambda (body olds) (wasm-patch-calls! (caddr body) (map (lambda (old) (table-ref new old #f)) olds)))
                               mine (vector-ref file 2))
                     (let* ((run (wasm-packed-run n))
                            (start (and run (wasm-unpack-function wanted first (+ first (length wanted) (length defined)))))
                            (data (if run (append (data-of n) (list (cons wasm-packed-address run))) (data-of n))))
                       (set! wasm-start-function (and start (wasm-function-index start)))
                       (wasm-written (lambda (port)
                                       (wasm-write-sections port imports (if start (append defined (list start)) defined) #f #f '() '() #f
                                                            (wasm-segments defined) 'segments data '()))))))
                 files numbers))
           (digest (wasm-cold-digest first-bytes (apply string-append others))))
      (write-string first-bytes port)
      (write-string (wasm-cold-section (if wasm-cold-digest-name? (string-append digest " name") digest)) port)
      (for-each (lambda (name bytes)
                  (let ((out (open-output-file (wasm-note-file! (wasm-cold-file-name wasm-output-name name digest)))))
                    (write-string bytes out)
                    (write-string (wasm-cold-section digest) out)
                    (close-output-port out)))
                wasm-file-names others)
      (if (not wasm-function-names?) (wasm-write-slots!)))))

;; Without the section "name" tower.js can only say the slot of a procedure that was needed where nothing can wait: name.slots, beside the
;; program and not for its users, says which procedure that is, a line "SLOT NAME" for each that has a stub.
(define (wasm-write-slots!)
  (define stem (if (string-suffix? ".wasm" wasm-output-name) (substring wasm-output-name 0 (- (string-length wasm-output-name) 5)) wasm-output-name))
  (let ((out (open-output-file (wasm-note-file! (string-append stem ".slots")))))
    (for-each (lambda (f) (write-string (string-append (number->string (wasm-slot-of f)) " " (wasm-function-name f) "\n") out))
              (reverse wasm-stubbed))
    (close-output-port out)))

(define (wasm-packed-run n) (and (< n (vector-length wasm-packed-runs)) (vector-ref wasm-packed-runs n)))
;; The start function of a file with a run: it calls $unpack, which is among wanted, the functions that the file imports from the first one.
(define (wasm-unpack-function wanted first number)
  (let* ((at (list-index (lambda (f) (eq? f (wasm-runtime-function '$unpack))) wanted))
         (start (make-wasm-function "unpack" ">" number #f #f))
         (code (wasm-new-bytes)))
    (wasm-put-unsigned! code 0)          ; no locals
    (wasm-put-byte! code 65) (wasm-put-signed! code wasm-packed-address)
    (wasm-put-byte! code 16) (wasm-put-unsigned! code (+ first at))
    (wasm-put-byte! code 11)
    (set-wasm-function-code! start code)
    start))

;; The section "files" of the first file: "NUMBER NAME [the files to load before it]".
(define (wasm-files-section)
  (string-append*
   (map (lambda (name n)
          (string-append (number->string n) " " name (string-append* (map (lambda (a) (string-append " " a)) (table-ref wasm-file-after name '()))) "\n"))
        wasm-file-names (iota (length wasm-file-names) 1))))

;; Both files carry the digest of what they are, in a custom section "cold": tower.js refuses a second file of another build, as imports by name
;; would link it, and its slots and data would be wrong. Of both, not only of the first: a change that leaves the first as it is gives a new name
;; with --cold-digest-name too, under which the second may be kept for ever. No time goes into it, so a build can be repeated.
(define (wasm-cold-digest first second)
  (number->string (bitwise-and (content-hash (string-append first second)) #xffffffffffff) 16))
(define (wasm-cold-section text) (wasm-custom-section "cold" text))
(define (wasm-custom-section name text)
  (let ((body (wasm-new-bytes)) (out (wasm-new-bytes)))
    (wasm-put-name! body name)
    (wasm-put-string! body text)
    (wasm-put-byte! out 0)
    (wasm-put-unsigned! out (wasm-bytes-fill body))
    (wasm-put-bytes! out body)
    (substring (wasm-bytes-string out) 0 (wasm-bytes-fill out))))
(define (wasm-written write!)
  (let ((port (open-output-string))) (write! port) (get-output-string port)))

;; The elements of a table that is not ours: a segment for each run of slots.
(define (wasm-segments functions)
  (define by-slot (sort (filter wasm-function-slot functions) (lambda (a b) (< (wasm-function-slot a) (wasm-function-slot b)))))
  (let loop ((l by-slot) (run '()) (segments '()))
    (define (finished) (if (null? run) segments (cons (cons (wasm-function-slot (car (reverse run))) (reverse run)) segments)))
    (cond ((null? l) (reverse (finished)))
          ((and (pair? run) (= (wasm-function-slot (car l)) (+ (wasm-function-slot (car run)) 1))) (loop (cdr l) (cons (car l) run) segments))
          (else (loop (cdr l) (list (car l)) (finished))))))

;; ---- What earlier builds of the same name left beside the first file ----------------------------------------------

;; A split program is many files. One that this build does not write again stays, and whoever copies or measures the folder takes it along.
;; Those that are surely ours go: the section "files" of the first file that was there before names them, and each carries that build's digest.
;; Others of our kind, of a build before that one, are named in a warning. Nothing else in the folder is touched. With names that a digest
;; makes (--hashed-names, --cold-digest-name) earlier builds are kept on purpose.
(define (wasm-find-bytes s wanted)       ; the last place of wanted in s, or #f
  (let ((n (string-length wanted)))
    (let loop ((i (- (string-length s) n)))
      (cond ((< i 0) #f)
            ((and (char=? (string-ref s i) (string-ref wanted 0)) (string=? (substring s i (+ i n)) wanted)) i)
            (else (loop (- i 1)))))))
;; What follows the name of a custom section, to the end of the file: #f if there is no such section. Ours hold their text as it is, without its
;; length, and "cold" is the last one.
(define (wasm-section-of bytes name)
  (let* ((mark (string-append (string (integer->char (string-length name))) name))
         (at (wasm-find-bytes bytes mark)))
    (and at (substring bytes (+ at (string-length mark)) (string-length bytes)))))
(define (wasm-digest-of bytes)           ; without the " name" of the first file of --cold-digest-name
  (let ((text (wasm-section-of bytes "cold")))
    (and text (car (string-split text #\space)))))
;; Tidying never fails a build: (f), or #f if a file does not let it.
(define (wasm-if-it-can f) (try f (lambda (c) #f)))
;; What the first file at `output' says of the files beside it: (digest name ...), or #f.
(define (wasm-old-build output)
  (and (string-suffix? ".wasm" output) (file-exists? output)
       (let* ((bytes (read-file output)) (digest (wasm-digest-of bytes)))
         (and digest
              (cons digest
                    (cons "cold"
                          ;; lines "NUMBER NAME ...", and then what follows the section
                          (let loop ((l (let ((files (wasm-section-of bytes "files"))) (if files (string-split files #\newline) '()))) (names '()))
                            (let ((words (if (pair? l) (string-split (car l) #\space) '())))
                              (if (and (pair? words) (pair? (cdr words)) (string->number (car words)))
                                  (loop (cdr l) (cons (cadr words) names))
                                  names)))))))))
;; Is it a file beside the first one? It takes the memory of the first, from "main", and says which build it is of.
(define (wasm-second-file? bytes) (and (wasm-find-bytes bytes (string-append (string (integer->char 4)) "main" (string (integer->char 6)) "memory")) #t))

(define (wasm-say-files what names)
  (if (pair? names) (write-string (string-append what (string-append* (map (lambda (n) (string-append " " n)) (reverse names))) "\n") stderr)))
;; A program "stem.other" beside us has files that begin as ours do: those of a first file that is there are its.
(define (wasm-anothers? start name)
  (let loop ((i 0))
    (and (< i (string-length name))
         (or (and (char=? (string-ref name i) #\.)
                  (let ((first (string-append start (substring name 0 i) ".wasm")))
                    (and (file-exists? first) (not (wasm-second-file? (read-file first))))))
             (loop (+ i 1))))))
(define (wasm-clear-leftovers! output old)
  (if (string-suffix? ".wasm" output)
      (let* ((stem (substring output 0 (- (string-length output) 5)))
             (directory (let loop ((i (- (string-length stem) 1)))
                          (cond ((< i 0) "") ((char=? (string-ref stem i) #\/) (substring stem 0 (+ i 1))) (else (loop (- i 1))))))
             (prefix (string-append (substring stem (string-length directory) (string-length stem)) "."))
             (now (let ((bytes (and (file-exists? output) (read-file output)))) (and bytes (wasm-digest-of bytes))))
             (gone '()) (stale '()))
        (define (look entry)
           (let ((path (string-append directory entry)))
             (if (and (string-prefix? prefix entry) (string-suffix? ".wasm" entry) (> (string-length entry) (+ (string-length prefix) 5))
                      (not (member path wasm-files-written))
                      (eq? (file-type path) 'file))
                 (let* ((bytes (read-file path)) (digest (and (wasm-second-file? bytes) (wasm-digest-of bytes)))
                        (name (substring entry (string-length prefix) (- (string-length entry) 5))))
                   (cond ((or (not digest) (equal? digest now) (wasm-anothers? (string-append directory prefix) name)) #f)
                         ((and old (equal? digest (car old)) (member name (cdr old)))
                          (delete-file path) (set! gone (cons entry gone)))
                         (else (set! stale (cons entry stale))))))))
        ;; Others build in the folder, too: a file that has gone since we saw it, or cannot be read or deleted, is passed over.
        (for-each (lambda (entry) (wasm-if-it-can (lambda () (look entry))))
                  (or (wasm-if-it-can (lambda () (list-directory (if (string=? directory "") "." directory)))) '()))
        (wasm-say-files "note: removed the files of the build before which this one does not have:" gone)
        (wasm-say-files (string-append "warning: " (if (string=? directory "") "." directory) " has files of other builds of this name, remove them:") stale))))
