;; Read, evaluate, print; and look around when something goes wrong.
;;
;; After an error we are still *inside* of the program: its stack is there, and
;; this loop runs on top of it. One can look at the frames, evaluate expressions
;; using the variables of a frame, and leave the level with ,q or, if the error
;; came from `error' or `raise', make that call return a value with ,return. An
;; interruption or a breakpoint (src/debugger.scm) leads to the same place.
;;
;; src/r7rs-repl.scm replaces what depends on the language: these, and `evaluate',
;; `read-with-lines', `show' and others.
(define (error-message c) (condition->string c))
(define (show-source x) (pretty-print x))
(define (returning c) #f)                ; the call that has raised c is about to return
(define (leaving leave) leave)           ; what to do to leave a level, given what the REPL does

(define repl-help "
  expression          evaluate it (at an error level, the variables of the
                      selected frame can be used)
  ,b                  backtrace
  ,f n                select frame n, show its variables
  ,d expression       describe the value: procedures, records, anything
  ,s name             source of a procedure
  ,apropos text       which names contain this text? Also in libraries not imported
  ,lib (srfi 1)       what is in a library, imported or not; ,lib alone: which are there?
  ,m expression       expand the macro call at its head, once
  ,expand expression  go on until there is none; in R7RS: also inside, and show where
                      each macro is defined
  ,time expression    how long does it take, and how much memory?
  ,bench expression   evaluate it many times, for about a second: how long does it take each time?
  ,in name            go on in another language, defined with define-language;
                      ,out ends that
  ,profile expression  where does it spend its time? (,compile first: then by line)
  ,trace name ...     show the calls of these procedures, and the results; without
                      a name: which ones are traced?
  ,untrace name ...   stop that; without a name: for all
  ,load \"file\"        evaluate a file
  (use \"file\")        load a module, or what has changed of the modules in use
  (exact-numbers)     from now on, integers of any size and ratios in what you type
  ,compile name ...   turn these procedures into machine code, with those compiled before that call
                      them; without a name: all defined so far
  ,ir name            what the compiler makes of a procedure, yours or of a library:
  ,c name             its intermediate representation, its C code,
  ,cpp name           the same with all macros of C expanded,
  ,asm name           and its machine code
  ,cfg name           its control-flow graph, in the browser; ,cfg name \"file\": as file.dot or
                      file.html; without a name: all, with the graph of calls
  ,explain name       what is left of a definition with (specialize ...)
  ,return expression  make the call to `error', or one at a breakpoint, return this value
  ,go                 after an interruption (control-C) or at a breakpoint: go on
  ,break place ...    stop when this procedure is called, or at a line: file.scm:12;
                      without a place: show the breakpoints
  ,unbreak place ...  remove them; without a place: all
  ,step               go on, and stop before the next expression, also in what is called
  ,step expression    evaluate it, and stop at the first call of a procedure of yours
  ,next               go on to the next line, not stopping in calls
  ,q                  leave this level (or end of file: control-D)
")

(define repl-input stdin)
(define (input-changed) (void))          ; after repl-input was replaced: for a reader that keeps its port
(define replay-command #f)               ; more commands, see replay.scm
(define repl-frames '())                 ; those that ,f selects from

;; The macros and the names of the library, and its low-level procedures (low.scm). This takes longer than all else before the first
;; prompt, so the REPL of R7RS does with less: it has macros of its own.
(define (know-library!) (expand-core-library))
(define (repl files)                     ; loads the files first
  (if (can-edit?) (take-window!))
  (set! source-file "typed")
  (know-library!)
  (remember-library-names!)
  (prepare-debugger!)
  (set! mark-line mark-call)             ; for ,profile
  (set! leaves? #f)
  (set! unit-of-file unit-from-interface)
  (for-each load-first files)
  (set! about (try (lambda () (string-trim (read-file (string-append library-directory "../build/about")))) (lambda (c) "")))
  (current-thread)                       ; from now on, control-C can interrupt our waiting for input
  (repl-level 0 '() #f #f #f)
  (newline))

;; An error in the file is treated as if it had been typed; then the next file follows.
(define (load-first path)
  (call/cc
   (lambda (leave)
     (set-here! (make-place 1 (leaving leave)))
     (with-handler error-level (lambda () (load-file path))))))

(define (help-of-language text) text)    ; for R7RS: src/r7rs-repl.scm

;; frames: of the program that was interrupted; resume: returns a value to it, or #f; go: lets
;; it go on, or #f
(define (repl-level level frames guest? resume go)
  (define selected #f)
  (define language #f)                   ; its name, after ,in name
  (define run #f)                        ; ... and a procedure from texts to values
  (define (select! n)
    (if (and (fixnum? n) (<= 0 n) (< n (length frames)))
        (begin (set! selected (list-ref frames n)) (%show-frame n selected stdout))
        (print "there are " (length frames) " frames")))
  (define (value x) (skip-end-of-line!) (evaluate x (if selected (frame-variables selected) '())))
  (define (measured x how)
    (set! run-with how)
    (let ((v (value (if (and (pair? x) (eq? (car x) 'begin)) (cons* 'let '() (cdr x)) x)))) (set! run-with #f) v))
  (define (argument) (read-with-lines repl-input))
  (define (apart ending show) (let ((name (argument))) (show-apart name ending (lambda () (show name)))))
  (define (code kind ending show)        ; of something defined here, or in the library
    (let* ((name (argument)) (label (library-label name value)))
      (show-apart name ending (lambda () (if label (show-library-code kind label) (show name))))))
  (define (arguments) (read-from-string (read-line repl-input)))    ; the rest of the line
  (define (go-on prepare) (skip-end-of-line!) (if go (begin (prepare) (go)) (print "nothing was interrupted")))
  (define (command name)
    (if (not (and replay-command (replay-command name selected argument value))) (usual-command name)))
  (define (usual-command name)
    (case name
      ((help h) (show-apart 'help "" (lambda () (write-string (help-of-language repl-help)))))
      ((b) (show-frames frames stdout))
      ((f) (select! (argument)))
      ((d) (describe (value (argument))))
      ((apropos) (let ((l (arguments))) (show-apart 'names "" (lambda () (show-apropos l)))))
      ((lib) (let ((l (arguments))) (show-apart 'library "" (lambda () (show-library l)))))
      ((s) (let ((x (argument))) (show-source-of x (value x))))
      ((m) (let ((x (argument))) (show-source (expanding (lambda () (expand-once x))))))
      ((expand) (let ((x (argument))) (show-apart 'expansion ".scm" (lambda () (show-steps x)))))
      ((time) (let ((x (argument))) (show (measured x (lambda (thunk) (%timed thunk (lambda () (write x stderr))))))))
      ((bench) (show (measured (argument) %bench)))
      ((profile) (let ((x (argument)))
                   (start-profile!)
                   (let ((v (value x)))
                     (stop-profile!)
                     (show v)
                     (show-profile stdout))))
      ((trace) (let ((names (map procedure-meant (arguments))))
                 (note-direct-calls names)
                 (for-each-possible trace names)
                 (print "traced: " (map %without-prefix (trace)))))
      ((untrace) (print "traced: " (map %without-prefix (apply untrace (map procedure-meant (arguments))))))
      ((load) (load-file (argument)))
      ((in) (let ((name (argument)))
              (read-line repl-input)
              (set! run (evaluate (list name) '()))
              (set! language name)))
      ((compile) (compile-definitions-here! (map procedure-meant (arguments))))
      ((cfg) (show-cfg value (arguments)))
      ((ir) (code 'ir ".scm" show-ir))
      ((c) (code 'c ".c" show-c))
      ((cpp) (code 'cpp ".c" show-expanded-c))
      ((asm) (code 'asm ".s" show-machine-code))
      ((explain) (apart ".scm" explain-definition))
      ((return) (let ((v (value (argument))))
                  (if resume (resume v) (print "there is nothing to return to"))))
      ((go) (go-on stop-stepping!))
      ((step) (if (more-on-line?) (let ((x (argument))) (step! #t) (show (value x)))
                  (go-on (lambda () (step! #t)))))
      ((next) (go-on (lambda () (step! #f))))
      ((break) (for-each-possible break-at! (arguments)) (show-breakpoints))
      ((unbreak) (let ((l (arguments))) (if (null? l) (remove-all-breakpoints!) (for-each remove-breakpoint! l))) (show-breakpoints))
      (else (print "unknown command, try ,help"))))
  (define (step x)
    (match x
      (('unquote name) (command name) #t)
      (_ (show (value x)) #t)))
  (set! repl-frames frames)
  (if (pair? frames) (set! selected (car frames)))
  (let loop ()
    (if (not guest?) (claim-terminal!))
    (if (or (stepping?) (= level 0)) (stop-stepping!))         ; the program has ended before
    (let ((go-on?
           (call/cc
            (lambda (leave)
              (set-here! (make-place (+ level 1) (leaving leave)))
              (with-handler error-level
                (lambda ()
                  (forget-line-if-interrupted! leave)      ; first, as control-C may come right after the prompt
                  (prompt! (string-append (if language (symbol->string language) "") (if (= level 0) "" (number->string level)) "> ") language)
                  (let ((x (next-form language)))
                    (if (not guest?) (release-terminal!))
                    (listen! (current-thread))
                    (cond ((eof-object? x) #f)
                          ((equal? x ',q) (skip-end-of-line!) #f)
                          ((and language (string=? x ",out")) (set! language #f) #t)
                          (language (run-text run x) #t)
                          (else (step x))))))))))
      (if go-on? (loop) #f))))

;; The last line of the terminal: who are we, where, and how is the system? The language has a colour of its own.
(define about "")                        ; version and commit, written by the build
(define (language-name) "core language") ; for R7RS: src/r7rs-repl.scm
(define (language-colour) "30;43")
(define (modeline width guest-language)
  (define level (- (place-level (here)) 1))
  (define collections (%gc-count))
  (define (size s) (fold-left (lambda (n c) (+ n (columns (char->integer c)))) 0 (string->list s)))
  (define tower (string-append " ♜ Tower " about " "))
  (define language (string-append " " (if guest-language (symbol->string guest-language) (language-name)) " "))
  (define tower? (< (+ (size tower) (size language)) width))          ; if there is little room, the language is what matters,
  (define parts                                                       ; then what comes first here
    (append (if (> level 0) (list (string-append " level " (number->string level) " (,q) ")) '())
            (list (string-append " heap " (number->string (quotient (%usage 7) 1000000)) " MB ")
                  (string-append " " (number->string collections) (if (= collections 1) " collection, " " collections, ") (%show-ns (%usage 4)) " "))))
  (let loop ((l parts) (used (+ (if tower? (size tower) 0) (size language))) (shown '()))
    (let ((w (if (pair? l) (+ 1 (size (car l))) 0)))
      (if (and (pair? l) (< (+ used w) width)) (loop (cdr l) (+ used w) (cons (car l) shown))
          (string-append (if tower? (string-append "\x1b;[7m" tower "\x1b;[0m") "") "\x1b;[" (language-colour) "m" language "\x1b;[0;7m"
                         (string-join (reverse shown) "|") (make-string (max 0 (- width used)) 32) "\x1b;[0m")))))

;; Long texts, as the C of a procedure, do not go where we work: at a terminal, `less' shows them, or what TOWER_PAGER says (it gets a file,
;; whose name says what is in it, for editors that know colours; `cat' if you want them here, after all).
(define (show-apart name ending thunk)
  (define (plain? b) (or (<= 48 b 57) (<= 65 b 90) (<= 97 b 122) (memv b '(33 37 42 43 45 61 63 95))))
  (define (file-name)
    (let ((s (if (symbol? name) (symbol->string name) "text")))
      (let loop ((i 0)) (cond ((= i (string-length s)) (string-append s ending)) ((plain? (byte-ref s i)) (loop (+ i 1))) (else (string-append "text" ending))))))
  (if (not (can-edit?)) (thunk)
      (let ((text (with-output-to-string thunk)) (pager (or (environment-variable "TOWER_PAGER") "LESS= less -RS")))
        (if (not (string=? text ""))
            (with-temporary-directory
              (lambda (directory)
                (let ((file (string-append directory (file-name))))
                  (write-file file text)
                  (free-row!)
                  (if (not (= 0 (%run-command (string-append pager " " (quoted file))))) (write-string text)))))))))

;; At a terminal, src/editor.scm reads all of the next expression first, and we append it to what repl-input has. If that still
;; has something from the line before, this comes first.
(define editing? #f)
(define (prompt! text whole-lines?)
  (define port repl-input)
  (define rest (substring (input-port-buffer port) (input-port-pos port) (input-port-end port)))
  (when (and (eq? port stdin) (< 0 (string-length rest)) (<= (string-length rest) typed-ahead))
    (give-keys! rest)
    (set! rest "")
    (set-input-port-pos! port (input-port-end port)))
  (cond
    ((not (and (eq? port stdin) (can-edit?))) (write-string text) (flush-output))
    ((structure-something? (structure-of rest)) (flush-output))
    (else
        (flush-output stdout)
        (set! editing? #t)
        (let ((typed (edit-expression text whole-lines? (lambda (width) (modeline width whole-lines?)))))
          (set! editing? #f)
          (if (not typed) (set! at-end? #t)
              (let ((ahead (take-keys!)))
                (set! typed-ahead (string-length ahead))
                (add-input! port rest (string-append typed "\n" ahead))))))))
(define at-end? #f)                      ; control-D
(define typed-ahead 0)                   ; so many bytes at the end of the input were typed after the expression
(define (add-input! port rest typed)
  (let ((new (string-append rest typed)))
    (set-input-port-line-start! port (- (input-port-line-start port) (input-port-pos port)))
    (set-input-port-buffer! port new) (set-input-port-pos! port 0) (set-input-port-end! port (string-length new))))
(define (next-form language)
  (cond (at-end? (set! at-end? #f) (eof-object))
        (language (read-line repl-input))
        (else (read-with-lines repl-input))))

;; After a mistake in what was typed: without the rest of it.
(define (forget-rest!)
  (if (can-edit?) (set-input-port-pos! repl-input (max (input-port-pos repl-input) (- (input-port-end repl-input) typed-ahead))) (read-line repl-input)))

;; Control-C while we read: a new prompt.
(define (forget-line-if-interrupted! leave)
  (let ((reader (current-thread)))
    (%on-signal 0 (lambda (n) (thread-interrupt! reader (lambda () (if editing? (begin (set! editing? #f) (forget-text!)) (newline stdout)) (leave #t)))))))

(define (more-on-line?)
  (let loop ((i (input-port-pos repl-input)))
    (and (< i (input-port-end repl-input))
         (case (byte-ref (input-port-buffer repl-input) i) ((32) (loop (+ i 1))) ((10) #f) (else #t)))))

;; What has been read ends here, unless there is more on the line: so (read-line) gets the next one.
(define (skip-end-of-line!)
  (let loop ((n 0))
    (let ((i (+ (input-port-pos repl-input) n)))
      (if (< i (input-port-end repl-input))   ; we do not wait for more
          (case (byte-ref (input-port-buffer repl-input) i)
            ((32) (loop (+ n 1)))
            ((10) (%advance! repl-input n) (%skip! repl-input)))))))

;; Where to go when something happens: the number that the next level will have, and a procedure
;; that goes back to the present one. The main thread has its own; of the others, only one at a
;; time can be at a level, that which has the terminal.
(define-record place level leave)
(define main-place (make-place 1 #f))
(define guest-place #f)
(define (guest?) (not (eq? (current-thread) %main-thread)))
(define (here) (or (and (guest?) guest-place) main-place))
(define (set-here! place) (if (guest?) (set! guest-place place) (set! main-place place)))

;; Called at the point of the error, by the handler: what we return is returned
;; by the call to `error'.
(define (error-level c)
  (define (kind? k) (and (condition? c) (eq? (condition-kind c) k)))
  (if (kind? 'read) (begin (only-message c) (forget-rest!) ((place-leave (here)) #t)))
  (error-level-with c (%whole-stack c (program-frames (call/cc error-frames) (if (kind? 'interrupt) 2 1)))))
(define (error-level-with c frames)
  (let ((value (enter-level (error-text c) frames frames (can-return? c) (can-return? c))))
    (returning c)
    (if value (car value) (void))))
(define (error-text c) (string-append "error: " (error-message c)))
(define (only-message c) (flush-output stdout) (print (error-text c)))

;; The expander works for us, not for the program: its frames would tell nothing. So for a mistake in what
;; was typed there is only a message; but if a macro of the user has failed, its frames matter.
(define (expanding thunk)
  (set! enclosing '())                   ; the last time it may have failed
  (set! current-line #f)
  (with-handler expansion-failed (lambda () (saying-where thunk))))
(define (expansion-failed c)
  (define (without l files) (filter (lambda (f) (not (%frame-from? f files))) l))
  (let* ((frames (without (program-frames (call/cc error-frames) 1) '("src/"))) (theirs (without frames '("lib/" "library/"))))
    (if (null? theirs)
        (begin
          (only-message c)
          ((place-leave (here)) #t))
        (error-level-with c (let up-to-theirs ((l frames)) (cons (car l) (if (eq? (car l) (last theirs)) '() (up-to-theirs (cdr l)))))))))

;; Is there something that waits for a value? Not in a primitive that has failed.
(define (can-return? c)
  (not (and (condition? c) (not (memq (condition-kind c) '(error interrupt deadlock))))))

;; Start a level on top of the computation. shown: the frames to show now. Returns a list of the
;; value given with ,return, or #f after ,go: if these are allowed.
(define (enter-level text frames shown return? go?)
  (let* ((guest? (guest?)) (first? (and guest? (not (eq? terminal-owner (current-thread))))))
    (stop-profile!)                      ; what the user does now does not belong to it
    (flush-output stdout)
    (write-string (string-append (if guest? (%thread-label (current-thread)) "") text "\n") stdout)
    (if first? (claim-terminal!))        ; keep it while we are at this level or one above
    (show-frames shown stdout)
    (let* ((before (here))
           (value (call/cc (lambda (return)
                    (%with-binding 'tracing #f          ; what is evaluated here is not part of the program
                      (lambda ()
                        (with-output-to stdout          ; nor of its output, if that goes to a string
                          (lambda ()
                            (repl-level (place-level before) frames guest?
                                        (and return? (lambda (v) (return (list v)))) (and go? (lambda () (return #f))))))))
                    (if first? (end-this-thread) ((place-leave before) #t))))))
      (set-here! (if first? #f before))
      (if first? (release-terminal!))
      (listen! (if first? %main-thread (current-thread)))
      value)))

;; Another thread than the main one can stop at a breakpoint. Then it has to wait until nobody
;; reads what the user types, and the main thread waits for it.
(define terminal (new-mutex))
(define terminal-owner #f)
(define (claim-terminal!)
  (if (not (eq? terminal-owner (current-thread)))    ; so it is after a syntax error
      (begin (mutex-lock! terminal) (set! terminal-owner (current-thread)))))
(define (release-terminal!)
  (set! terminal-owner #f)
  (mutex-unlock! terminal))
(define (end-this-thread)
  (set! guest-place #f)
  (release-terminal!)
  (listen! %main-thread)
  (%end-thread (current-thread) #f "ended by the user"))

;; From now on, control-C starts an error level on top of this thread, whichever
;; thread the system calls.
(define (listen! thread)
  (define (interrupted) (error-level (make-condition 'interrupt "interrupted; ,go to go on" '())) (void))
  (%on-signal 0 (lambda (n) (thread-interrupt! thread interrupted))))

;; Of all the frames, those of the program: without the first ones, `ours' at most, which are
;; of this file, and up to the next one of this file.
(define (program-frames l ours)
  (define (ours? f) (%frame-from? f '("src/repl.scm" "src/r7rs-repl.scm")))
  (define (theirs l)                     ; changes the list, which `filter' has made
    (if (or (null? l) (ours? (car l))) '()
        (let loop ((last l))
          (cond ((null? (cdr last)) l)
                ((ours? (cadr last)) (set-cdr! last '()) l)
                (else (loop (cdr last)))))))
  (define (skip l n) (if (and (> n 0) (pair? l) (ours? (car l))) (skip (cdr l) (- n 1)) l))
  (theirs (skip (filter (lambda (f) (not (%frame-from? f '("src/debugger.scm")))) l) ours)))

;; Like for-each, but an error only gives a message.
(define (for-each-possible f l)
  (for-each (lambda (x) (try (lambda () (f x)) (lambda (c) (print "error: " (condition->string c))))) l))

;; Run a program in another language, of which we have read the first line. If it ends too
;; early for its reader, the next line belongs to it.
(define (run-text run text)
  (define (too-early? c)
    (and (condition? c) (eq? (condition-kind c) 'read) (string-search (condition-message c) "end of file")))
  (let ((value (call/cc (lambda (more)
                          (with-handler (lambda (c) (if (too-early? c) (more run-text) (raise c)))
                            (lambda () (run text)))))))
    (if (not (eq? value run-text)) (show value)
        (begin
          (write-string "  ") (flush-output)
          (let ((line (read-line repl-input)))
            (if (string? line) (run-text run (string-append text "\n" line)) (run text)))))))

(define (show v) (if (not (void? v)) (begin (write-limited v stdout 20 200) (newline))))

;; f: the value of x
(define (show-source-of x f)
  (cond ((not (procedure? f)) (print (%brief x 60) " is not a procedure, but " (%brief f 60)))
        ((procedure-source f) => show-source)
        ((source-in-file f) => write-string)
        ((and (symbol? x) (primitive x) (not (table-ref user-globals x #f)))
         (print x " is a primitive, which the compiler knows" (in-c x)))
        (else (print "the source of " (%brief f 60) " has not been kept"))))

;; What the compiler writes for a call of a primitive, if this is simple.
(define (in-c name)
  (match (table-ref op-templates name #f)
    ((kind template) (let ((test (string-join (map (lambda (test) (for-operands (cadr (table-ref op-templates (car test) #f)) (cdr test)))
                                                   (remove (lambda (test) (eq? (car test) '%flonum-promised?)) (operation-check name)))
                                              " && ")))
                       (string-append ": in C, " template (if (string=? test "") "" (string-append ", after the test " test)) ", where $1 is the first argument")))
    (_ "")))

(define (for-operands template positions)     ; $1 becomes that of the first position
  (let loop ((l (string->list template)) (result '()))
    (cond ((null? l) (list->string (reverse result)))
          ((and (memv-char? (car l)) (pair? (cdr l)) (char-numeric? (cadr l)))
           (loop (cddr l) (cons (integer->char (+ 48 (list-ref positions (- (char->integer (cadr l)) 49)))) (cons (car l) result))))
          (else (loop (cdr l) (cons (car l) result))))))

;; Procedures of the library, and compiled ones, know their file and line: "lib/base.scm:126". The text there, with the comment before it; or #f.
(define (source-in-file f)
  (let* ((position (procedure-position f)) (parts (if position (string-split position #\:) '())))
    (and (pair? parts) (pair? (cdr parts)) (string->number (cadr parts))
         (let ((file (find file-exists? (list (string-append library-directory "../" (car parts)) (car parts)))))
           (and file (definition-at (string-split (read-file file) #\newline) (string->number (cadr parts))))))))
(define (definition-at lines n)          ; the datum that begins in line n; #f if none does
  (define (comment? line) (string-prefix? ";" line))
  (let loop ((l lines) (i 1) (before '()))
    (cond ((null? l) #f)
          ((< i n) (loop (cdr l) (+ i 1) (if (comment? (car l)) (cons (car l) before) '())))
          (else
           (let* ((text (string-join l "\n")) (port (open-input-string text)))
             (try (lambda ()
                    (and (pair? (read port))
                         (string-append (string-join (reverse (cons "" before)) "\n") (substring text 0 (input-port-pos port)) "\n")))
                  (lambda (c) #f)))))))

(define (expand-once x)
  (let ((macro (and (pair? x) (symbol? (car x)) (find-macro (car x)))))
    (if macro (expand-macro macro x) x)))

(define (show-steps x)
  (let ((new (expanding (lambda () (expand-once x))))) (when (not (eq? new x)) (show-source new) (show-steps new))))

;; Read, and remember where things are, for `procedure-position'.
(define (read-with-lines port)
  (set! source-lines '())
  (set! source-file "typed")             ; an error may have left another one
  (read-with-positions port (lambda (pair line) (set! source-lines (cons (cons pair line) source-lines)))))

;; The value of x, a definition or an expression that can use the variables given
;; as a list ((name . value) ...).
(define (evaluate x variables)
  (let ((x (if (null? variables) x (expanding (lambda () (expand-head x '()))))))
    (if (or (null? variables) (and (pair? x) (memq (car x) '(begin define define-macro define-wrapper include include-library use))))
        (evaluate-items (expanding (lambda () (expand-top x #f load-items))))
        (let* ((distinct (remove-shadowed variables)) (vars (map (lambda (v) (new-var (car v))) distinct))
               (body (expanding (lambda () (expand-ours x (map (lambda (v var) (cons (car v) var)) distinct vars))))))
          (load-host-code!)
          (run-core (exact-form-here (list 'let (map (lambda (var v) (list var (list 'quote (cdr v)))) vars distinct) (without-marks body)) #f))))))
(define (expand-ours x env) (car (resolve-names (list (expand x env)) source-file)))
(define (remove-shadowed l)
  (cond ((null? l) '()) (else (cons (car l) (remove-shadowed (filter (lambda (v) (not (eq? (car v) (caar l)))) (cdr l)))))))

(define (evaluate-items l)               ; the value of the last one
  (load-modules!)
  (load-host-code!)
  (let ((names (defined-names l)))
    (define-here! names)
    (fold-left (lambda (value item) (evaluate-item item)) (void)
               (expanding (lambda () (resolve-names l source-file))))))

(define run-with #f)                     ; for ,time and ,bench: they do not measure expansion
(define (run-core x)
  (let ((how run-with))
    (set! run-with #f)                   ; only once: what an error level then evaluates is not measured
    (if how (how (eval-core (list 'lambda 'measured '() #f x #f))) (eval-core x))))

;; Those that (use "file") has found since the last time.
(define (load-modules!)
  (set! known-units (make-table))        ; look at the files again next time
  (let ((new (units-to-load (used-units))))
    (when (pair? new)
      (load-native (compile-module '() '()) (used-units))
      (for-each forget-sources! new)
      (%renew-all-advice!))))
(define (module-of name)                 ; the unit in use whose variable this is, or #f
  (find (lambda (u) (string-prefix? (string-append (symbol-name (unit-name u)) "#") (symbol-name name))) (used-units)))

(define (evaluate-item item)
  (forget-assigned! item)
  (match item
    (('define name marked)
     (let* ((e (without-marks marked)) (x (if (specialize-form? e) (with-known-values e) marked)))
       (remember-definition! name (exact-form-here (copy-core x) #t))
       (forget-lines-of! name)
       (set-symbol-value! name (run-core (exact-form-here (without-marks x) #f))))
     (%renew-all-advice!)
     (void))
    (_ (run-core (exact-form-here (without-marks item) #f)))))

(define (load-file path)
  (evaluate-items (expanding (lambda () (expand-file path #f)))))
(define (load-items path library?)       ; called by the expander
  (with-handler error-level (lambda () (load-file path)))
  '())

;; ---- Native code -----------------------------------------------------------------------

;; Procedures defined here, latest first: (name core-form compiled?)
(define definitions '())
;; What some expression assigns is not among them: ,compile would give it the value of its definition again. And it is not
;; what others call directly: they look at the variable.
(define assigned '())
(define (forget-assigned! item)
  (for-each (lambda (name)
              (set! assigned (cons name assigned))
              (if (assq name definitions) (remember-definition! name #f)))
            (filter (lambda (name) (not (memq name assigned))) (assigned-names (list item)))))
(define (remember-definition! name e)
  (let ((old (assq name definitions)))
    (cond (open-calls? #f)
          ((module-of name)
           (print "note: procedures of modules may still use the old " (%without-prefix name) "; change the file and (use) it again to update them"))
          ((and old (caddr old))
           (print "note: other compiled procedures may still use the old " (%without-prefix name) "; ,compile again to update them")))
    (set! definitions (filter (lambda (d) (not (eq? (car d) name))) definitions))
    (if (and (or (lambda-form? e) (specialize-form? e)) (not (memq name assigned))) (set! definitions (cons (list name e #f) definitions)))))

;; (define p (specialize f a ...)): the definition is used twice, now and by ,compile. So we
;; evaluate f and the arguments here, once, and put their values in place of the expressions:
;; as constants, or if they cannot be written, in variables of their own. Names of procedures
;; and lambda expressions stay: they have no effect, and ,compile wants to look into them.
(define (specialize-form? e)
  (match e (('call ('global 'specialize) f . _) #t) (_ #f)))
;; Can x be static data? Not if it ends in itself, or is so large that we do not look at all of it.
(define (data? x)
  (define left 100000)
  (let data? ((x x))
    (set! left (- left 1))
    (cond ((<= left 0) #f)
          ((pair? x) (and (data? (car x)) (data? (cdr x)))) ((vector? x) (every data? (vector->list x)))
          (else (not (or (procedure? x) (record? x) (void? x) (eof-object? x)))))))
(define (with-known-values e)
  (define (known a)
    (if (lambda-form? a) a
        (let ((v (eval-core (exact-form-here a #f))))
          (cond ((data? v) (list 'quote v))
                ((and (procedure? v) (eq? (car a) 'global)) a)
                (else (set! value-count (+ value-count 1))
                      (let ((name (symbol-append 'value~ (string->symbol (number->string value-count)))))
                        (set-symbol-value! name v)
                        (list 'global name)))))))
  (match e (('call g . l) (cons 'call (cons g (map known l))))))
(define value-count 0)

;; Compile them all, or those with these names, as one unit: then they can call each other directly.
(define (compile-definitions-here! names)
  (define chosen (if (null? names) definitions (with-callers (filter known-here? names))))
  (define (known-here? name) (or (assq name definitions) (begin (print (%without-prefix name) " is not a procedure defined here") #f)))
  (if (null? chosen) (if (null? names) (print "there is nothing to compile"))
      (let ((l (reverse chosen)) (start (%clock)))
        (load-native (compile-definitions (definitions-to-compile chosen copy-core)) '())
        (%renew-all-advice!)
        (set! definitions (map (lambda (d) (if (memq d chosen) (list (car d) (cadr d) #t) d)) definitions))
        (print "compiled " (length l) (if (= (length l) 1) " procedure" " procedures")
               " in " (quotient (- (%clock) start) 1000000) " ms"))))

;; The definitions of these, and those compiled before that mention one of them, or one of those: they may contain its old code.
(define (with-callers names)
  (define (mentions? e names)
    (and (pair? e) (or (and (eq? (car e) 'global) (pair? (cdr e)) (memq (cadr e) names) #t)
                       (and (not (eq? (car e) 'quote)) (let loop ((e e)) (and (pair? e) (or (mentions? (car e) names) (loop (cdr e)))))))))
  (let ((more (filter (lambda (d) (and (caddr d) (not (memq (car d) names)) (mentions? (cadr d) names))) definitions)))
    (if (pair? more) (with-callers (append (map car more) names))
        (filter (lambda (d) (memq (car d) names)) definitions))))

;; Advice (lib/advice.scm) does not reach the calls that compiled procedures make to each other.
(define (note-direct-calls names)
  (for-each (lambda (name)
              (let ((d (assq name definitions)))
                (if (and (primitive name) (not (table-ref user-globals name #f)))
                    (print "note: " name " is a primitive; only its use as a value is seen, not (" name " ...)"))
                (if (and (not open-calls?) (or (and d (caddr d)) (module-of name)))
                    (print "note: " (%without-prefix name) " is compiled; calls from procedures compiled with it are not seen"))
                (if (and (pair? loaded-units) (not (or (primitive name) (table-ref user-globals name #f) (module-of name))))
                    (print "note: " name " is a procedure of the library; calls from modules are seen only by tower debug -t " name " FILE"))))
            names))

;; Host code (see host.scm) is always compiled. To the evaluator, a call of a host
;; function is an operation it does not know, %host:f, or a call of a procedure of
;; the runtime. For each new one we compile a procedure that does just that, and
;; make it known. All that was typed or loaded at once goes into one module. The same
;; for low-level procedures (low.scm), which are operations from the start.
(define loaded-host-code (all-host-code))
(define setters-loaded? #f)

(define (load-host-code!)
  (let* ((old (car loaded-host-code))
         (new (let loop ((l host-functions)) (if (eq? l old) '() (cons (car l) (loop (cdr l))))))
         (setters (if (or setters-loaded? (and (null? new) (null? host-exports))) '() '((%host-set-type . 2) (%host-set-export . 2))))
         (low (filter (lambda (name) (not (op-flag? name 'low))) new-low-procedures))
         (operations (append setters
                             (map (lambda (name) (cons name (primitive-args (primitive name)))) low)
                             (map (lambda (f) (cons (host-function-op f) (length (host-function-params f)))) new))))
    (define (native-name op) (symbol-append 'native op))
    (define (wrapper op)
      (let ((vars (map (lambda (i) (new-var 'x)) (iota (cdr op)))) (name (native-name (car op))))
        (list 'define name
              (list 'lambda name vars #f
                    (if (primitive (car op)) (append (list 'prim (car op)) vars) (append (list 'call (list 'global (car op))) vars))
                    (list #f 'lambda (map (lambda (v) 'x) vars) '...)))))
    (set! new-low-procedures '())
    (if (pair? operations)
        (begin
          (with-handler
           (lambda (c) (set-all-host-code! loaded-host-code) (raise c))
           (lambda () (load-native (compile-definitions (map wrapper operations)) '())))
          (for-each (lambda (op)
                      (let ((f (symbol-value (native-name (car op)))))
                        (if (primitive (car op)) (%add-primitive! (car op) f) (set-symbol-value! (car op) f))))
                    operations)
          (set! setters-loaded? #t)
          (set! loaded-host-code (all-host-code))))))

(define (compile-definitions program)
  (compile-module (append (expand-library (exact-program?)) (append-map (lambda (u) (map (copy-item copy-core) (unit-items u))) (used-units))) program))

;; copy: copy-core or more; the compiler changes its input.
(define (definitions-to-compile definitions copy)
  (split-clauses
   (map (lambda (d) ((copy-item (lambda (e) (with-live-constants (copy e)))) (list 'define (car d) (cadr d)))) (reverse definitions))))
;; Constants that cannot be static data are objects here already: the strings of R7RS, for example, or lists that
;; end in themselves. So the compiled procedure gets the same ones as the evaluated one, in global variables.
(define live-constants '())              ; ((object . name) ...)
(define (with-live-constants e)
  (if (and (constant? e) (not (data? (cadr e))))
      (list 'global
            (cdr (or (assq (cadr e) live-constants)
                     (let ((name (symbol-append 'constant~ (string->symbol (number->string (length live-constants))))))
                       (set-symbol-value! name (cadr e))
                       (set! live-constants (cons (cons (cadr e) name) live-constants))
                       (car live-constants)))))
      (map-core with-live-constants e)))
(define (copy-item copy) (lambda (i) (list (car i) (cadr i) (copy (caddr i)))))

;; ---- Looking at compiled code -------------------------------------------------------------

;; Procedures made from the one called name: itself, and name/inner ones.
(define (made-from? label name)
  (or (string=? label name) (string-prefix? (string-append name "/") label) (string-prefix? (string-append name ":clause") label)))

;; Compile what is defined here, and give the result to f; if name is part of that.
(define (with-compiled name f)
  (if (assq (meaning name) definitions)
      (f (compile-definitions (definitions-to-compile definitions (lambda (e) (copy-core (without-marks e)))))
         (symbol->string (meaning name)))
      (print name " is not a procedure defined here")))

(define (explain-definition name)
  (set! spec-explain? name)
  (with-compiled name (lambda (program name) #f))
  (set! spec-explain? #f))

(define (show-ir name)
  (define (style x)
    (case (car x)
      ((proc) '(4 . 2))
      ((let) '(2 . 0))                    ; what follows is below, not inside
      ((do) '(1 . 0))
      ((call) '(3 . 0))
      ((if) '(1 . 4))
      ((loop) '(3 . 2))
      ((join) '(2 . 2))
      (else #f)))
  (with-compiled name
    (lambda (program name)
      (for-each (lambda (proc)
                  (if (made-from? (symbol->string (cadr proc)) name)
                      (pretty-print (ir->datum (if (low? proc) proc (list-head proc 6))) (current-output) style)))   ; without the info
                (cddr program)))))

;; The library is part of this program, but its IR is not. So another process of this program, which compiles all of the library in less than a second,
;; shows the code of a procedure of it; with its options, `--library-code kind name', see library-viewer. That is the code that executables are linked with. The machine
;; code is what runs here.
(define (library-label name value)       ; #f if name is defined here, or is no name of a procedure
  (and (symbol? name) (not (assq (meaning name) definitions))
       (let ((f (try (lambda () (value name)) (lambda (c) #f)))) (and (procedure? f) (label-of f)))))
(define (label-of f)                     ; `procedure-name' in lib/debug.scm; ours in backend-c.scm is another one
  (let ((name (vector-ref (%closure-parts f) 0))) (if (symbol? name) name (%part f 0))))
(define this-program "\"${TOWER_SELF:-/proc/$PPID/exe}\"")   ; for the shell that we start
(define (code-in-library kind label)
  (with-temporary-directory
    (lambda (directory)
      (define file (string-append directory "code"))
      (if (not (= 0 (%run-command (string-append this-program " --library " (quoted library-directory) " --library-code " (symbol->string kind) " "
                                                 (quoted (symbol->string label)) " > " (quoted file)))))
          (error "cannot compile the library again"))
      (read-file file))))
(define (show-library-code kind label)
  (let ((text (if (eq? kind 'asm) (running-machine-code label) (code-in-library kind label))))
    (if (string=? text "") (print (%without-prefix label) " has no code of its own in the library") (write-string text))))
(define library-shown? #f)               ; is what we show the library's, in the other process?
(define (library-viewer compile-library) ; f: -> IR
  (lambda (kind rest)
    (set! library-shown? #t)
    (set! with-compiled (lambda (name f) (f (compile-library) name)))
    (case (string->symbol kind)
      ((ir) (show-ir (car rest)))
      ((c) (show-c (car rest)))
      ((cpp) (show-expanded-c (car rest)))
      ((cfg) (let ((label (string->symbol (car rest)))) (write-string (or (program->dot (compile-library) (lambda (l) (eq? l label)) "typed") "")))))
    (flush-output)))

;; In the C code, the segments of a procedure follow a comment: /* (name parameter ...) */. The names of those from a library contain more
;; parentheses and spaces: /* ((srfi 1)fold f acc l . more) */
(define (show-c name) (with-compiled name (lambda (program name) 
    (let ((port (open-output-string)))
      (if library-shown? (generate-c program port) (generate-c program port '()))
      (for-each-line-of-c (get-output-string port) name print)))))
(define (for-each-line-of-c text name f) (walk-c text name (lambda (line ours?) (if ours? (f line)))))
(define (walk-c text name f)             ; (f line ours?) for all lines
  (define (comment? line) (string-prefix? "/* (" line))
  (define (comment-name line)            ; what stands before a space or ) that is not in the parentheses at its start
    (let* ((from (if (string-prefix? "/* ((" line) (or (string-index line #\) 5) 4) 3)) (space (string-index line #\space (+ from 1))) (end (or (string-index line #\) (+ from 1)) 4)))
      (substring line 4 (if space (min space end) end))))
  (let loop ((lines (string-split text #\newline)) (ours? #f))
    (if (pair? lines)
        (let* ((made (and (comment? (car lines)) (comment-name (car lines))))
               (ours? (if made (made-from? made name) (and ours? (not (string-prefix? "#" (car lines))) (not (string-prefix? "KEEP(" (car lines)))))))      ; for the linker
          (f (car lines) ours?)
          (loop (cdr lines) ours?)))))

;; The same after the preprocessor of C: between these two comments, which it keeps, is what we want of its output.
(define (show-expanded-c name)
  (define start "/* >>> tower */") (define end "/* <<< tower */")
  (with-compiled name
    (lambda (program name)
      (let ((text (with-temporary-directory
                    (lambda (directory)
                      (define file (string-append directory "module"))
                      (define inside? #f)
                      (define marked '())
                      (define (add! line) (set! marked (cons "\n" (cons line marked))))
                      (write-c program (string-append file ".c") (if library-shown? #f (map unit-name (used-units))))
                      (walk-c (read-file (string-append file ".c")) name
                        (lambda (line ours?)
                          (if (not (eq? ours? inside?)) (add! (if ours? start end)))
                          (set! inside? ours?)
                          (add! line)))
                      (write-file (string-append file ".c") (string-append* (reverse marked)))
                      (if (not (= 0 (%run-command (string-append (compiler-command) (include-option) "-E -C -P " (quoted (string-append file ".c"))
                                                                 " > " (quoted (string-append file ".i"))))))
                          (error "cannot expand the C code: gcc failed"))
                      (read-file (string-append file ".i"))))))
        (let loop ((lines (string-split text #\newline)) (ours? #f))
          (if (pair? lines)
              (cond ((string=? (car lines) start) (loop (cdr lines) #t))
                    ((string=? (car lines) end) (loop (cdr lines) #f))
                    (else (if ours? (for-each print (lines-of-c (car lines)))) (loop (cdr lines) ours?)))))))))

;; A macro becomes one line. If that is long: a new one after each { and ; and before }, unless they stand in parentheses.
(define (lines-of-c line)
  (define n (string-length line))
  (define (spaces i) (if (and (< i n) (char=? (string-ref line i) #\space)) (spaces (+ i 1)) i))
  (define margin (let ((i (spaces 0))) (if (= i 1) 0 i)))
  (define (piece from to margin) (string-append (make-string margin 32) (substring line from to)))
  (if (<= n 110) (list (piece (spaces 0) n margin))
      (let loop ((i (spaces 0)) (from (spaces 0)) (depth 0) (margin margin) (result '()))
        (define (cut to margin result)
          (cond ((<= to from) result)
                ((char=? (string-ref line (- to 1)) #\space) (cut (- to 1) margin result))
                (else (cons (piece from to margin) result))))
        (if (>= i n) (reverse (cut n margin result))
            (case (string-ref line i)
              ((#\( #\[) (loop (+ i 1) from (+ depth 1) margin result))
              ((#\) #\]) (loop (+ i 1) from (- depth 1) margin result))
              ((#\" #\') (loop (after-quoted line i) from depth margin result))
              ((#\{) (if (> depth 0) (loop (+ i 1) from depth margin result)
                         (let ((next (spaces (+ i 1)))) (loop next next depth (+ margin 4) (cut (+ i 1) margin result)))))
              ((#\;) (if (> depth 0) (loop (+ i 1) from depth margin result)
                         (let ((next (spaces (+ i 1)))) (loop next next depth margin (cut (+ i 1) margin result)))))
              ((#\}) (if (> depth 0) (loop (+ i 1) from depth margin result)
                         (loop (+ i 1) i depth (max 0 (- margin 4)) (cut i margin result))))
              (else (loop (+ i 1) from depth margin result)))))))
(define (after-quoted line i)            ; "..." or '...' starts at i
  (let ((mark (string-ref line i)))
    (let loop ((i (+ i 1)))
      (cond ((>= i (string-length line)) i)
            ((char=? (string-ref line i) #\\) (loop (+ i 2)))
            ((char=? (string-ref line i) mark) (+ i 1))
            (else (loop (+ i 1)))))))

;; Its segments, with the names that they have in C, as objdump of the GNU binutils shows them.
(define (show-machine-code name)
  (define (shown-name line)              ; of "0000 <f_fib>:", or #f
    (let ((start (string-index line #\<)))
      (and start (string-suffix? ">:" line) (substring line (+ start 1) (- (string-length line) 2)))))
  (define (from-segment? shown c) (or (string=? shown c) (string-prefix? (string-append c ".") shown)))       ; .cold, .constprop ...
  (with-compiled name
    (lambda (program name)
      (let* ((names '())
             (text (with-temporary-directory
                     (lambda (directory)
                       (define file (string-append directory "module"))
                       (define (shell . l) (if (not (= 0 (%run-command (string-append* l)))) (error "cannot show machine code: gcc or objdump failed")))
                       (write-c program (string-append file ".c") (map unit-name (used-units)))
                       (set! names (segment-names (read-file (string-append file ".c")) name))
                       (compile-object directory "module" shell (shared-parts-directory))
                       (shell "objdump -dr --no-show-raw-insn " (quoted (string-append file ".o")) " > " (quoted (string-append file ".s")))
                       (read-file (string-append file ".s"))))))
        (let loop ((lines (string-split text #\newline)) (ours? #f))
          (if (pair? lines)
              (let* ((shown (shown-name (car lines)))
                     (ours? (if shown (any (lambda (c) (from-segment? shown c)) names) ours?)))
                (if ours? (print (car lines)))
                (loop (cdr lines) ours?))))))))
;; The same from the file of this program. Its segments are f_name, and what the compiler has made of it: f_name_r1, f_name__clause2, f_nameOVERloop...
(define (running-machine-code label)
  (define name (procedure-c-name label))
  (define (of-ours? shown)
    (any (lambda (kind)
           (let ((start (string-append kind name)))
             (and (string-prefix? start shown)
                  (let ((rest (substring shown (string-length start) (string-length shown))))
                    (or (string=? rest "")
                        (any (lambda (p) (and (string-prefix? p rest) (or (not (string=? p "_r")) (and (> (string-length rest) 2) (char-numeric? (string-ref rest 2))))))
                             '("." "_r" "_loop_" "__clause" "OVER")))))))
         '("f_" "d_" "l_")))
  (with-temporary-directory
    (lambda (directory)
      (define file (string-append directory "code.s"))
      (if (not (= 0 (%run-command (string-append "objdump -d --no-show-raw-insn " this-program " > " (quoted file))))) (error "cannot show machine code: objdump failed"))
      (let ((port (open-input-file file)))
        (let loop ((ours? #f) (result '()))
          (let ((line (read-line port)))
            (cond ((eof-object? line) (close-input-port port) (string-append* (reverse result)))
                  ((and (string-suffix? ">:" line) (string-index line #\<))
                   => (lambda (start) (let ((mine? (of-ours? (substring line (+ start 1) (- (string-length line) 2))))) (loop mine? (if mine? (cons* "\n" line result) result)))))
                  (else (loop ours? (if ours? (cons* "\n" line result) result))))))))))
(define (segment-names text name)     ; SEGMENT(f_fib) { ...
  (let ((names '()))
    (for-each-line-of-c text name
      (lambda (line)
        (if (string-prefix? "SEGMENT(" line)
            (let ((end (string-index line #\) 8))) (if end (set! names (cons (substring line 8 end) names)))))))
    names))
