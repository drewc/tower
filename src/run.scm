;; Native code: the commands of the C compiler, for `tower run', for ,compile in the
;; REPL, and for modules (docs/MODULES.md).
;;
;; This compiler contains the whole library, compiled. So to run a program we only
;; compile the program itself, and load it: that takes a fraction of a second, where
;; an executable takes several. Calls to library procedures that were not inlined go
;; through global variables; other than that, the code is the same.

;; ---- The C compiler ---------------------------------------------------------------------------

(define (setting name default)           ; from the environment; default: also if it is empty
  (let ((value (environment-variable name)))
    (if (or (not value) (string=? value "")) default value)))

;; The same object serves for shared objects and executables. What a module
;; defines is hidden from others, except for its description, `struct module'.
;; -O3 is for the program and its modules only. With a library compiled so, executables are a third larger instead of 4%, for little more
;; speed (docs/PERFORMANCE.md, "Other options for GCC"). -ftrack-macro-expansion=0: for the tables of a large program, 1.9 GB instead of 3.2.
;; -fseparate-named-sections (clang): a table of its own for each, so that the linker drops what is not used (vm.h, IN_TABLE).
(define (compiler-command) (command-with (setting "CC" "gcc") (setting "OPT" "-O3") (setting "CFLAGS" "")))
(define (command-with cc opt cflags)
  (string-append cc " " (c-standard cc) " " (trampoline cc) " " opt " " cflags (if (string-search cflags "-fsanitize") "" " -DFRAMES_FOR_GDB")
                 " -w" (known-option cc "-ftrack-macro-expansion=0") (known-option cc "-fseparate-named-sections") " -fno-math-errno -fPIC -fno-plt -fvisibility=hidden"
                 ;; not for a native module: only `vm' is initial-exec there (runtime/c/vm.h), the rest keeps the default model
                 (if native-module? "" " -ftls-model=initial-exec") " -DFOR_MODULE"))
;; An option of GCC that another compiler may not have: " option" if this one knows it, else "". Asked once for each.
(define known-options '())
;; C23, or its name before the compilers agreed on one (clang before 18, gcc before 14: -std=gnu2x)
(define (c-standard cc)
  (let ((s (known-option cc "-std=gnu23"))) (if (string=? s "") (known-option cc "-std=gnu2x") s)))
(define musttail-known '())
(define (musttail? cc)
  (let ((known (assoc cc musttail-known)))
    (if known (cdr known)
        (let ((answer (= 0 (%run-command (string-append "printf 'int g(int); int f(int x) { __attribute__((musttail)) return g(x); }' | " cc " " (c-standard cc) " -Werror -S -x c - -o /dev/null >/dev/null 2>&1")))))
          (set! musttail-known (cons (cons cc answer) musttail-known))
          answer))))
;; Segments jump to each other with musttail (GCC 15, clang 18). Without one (GCC 14 and older), they return to a loop instead: slower,
;; but it builds. TOWER_NO_MUSTTAIL=1 says so anywhere, to test it. See vm.h, TOWER_TRAMPOLINE.
(define (trampoline cc)
  (if (and (string=? (setting "TOWER_NO_MUSTTAIL" "") "") (musttail? cc))
      ""
      " -DTOWER_TRAMPOLINE"))
(define (known-option cc option)
  (let* ((name (string-append cc " -Werror " option))
         (known (assoc name known-options)))
    (if known (cdr known)
        (let ((answer (if (= 0 (%run-command (string-append name " -E -x c /dev/null >/dev/null 2>&1"))) (string-append " " option) "")))
          (set! known-options (cons (cons name answer) known-options))
          answer))))
(define (runtime-directory) (string-append library-directory "../runtime/c"))
(define (include-option) (string-append " -I " (quoted (runtime-directory)) " "))

;; Says which program it was: for replay.scm.
(define native-code-hash 0)

;; What fails without one may want to say so.
(define (need-c-compiler!)
  (if (not (= 0 (%run-command "set -- ${CC:-gcc}; command -v \"$1\" >/dev/null")))
      (error (string-append "there is no C compiler: " (setting "CC" "gcc") " cannot be found. CC=command names another one"))))

;; For the shell: in quotes, and quotes themselves as '\''
(define (quoted s)
  (string-append "'" (string-append* (map (lambda (c) (if (char=? c #\') "'\\''" (string c))) (string->list s))) "'"))

(define (write-c program path linkage)
  (let ((port (open-output-file path)))
    (write-c-to port program linkage)
    (close-output-port port)))
(define (write-c-to port program linkage)      ; linkage: see generate-c; #f: this is the library
  (set! include-source? #t)
  (set! count-tests? (%replay 0 #f #f))
  (if (not linkage) (generate-c program port)
      (let ((text (open-output-string)))
        (generate-c program text linkage)
        (write-with-static-functions (get-output-string text) port))))

;; The low-level procedures and direct functions of a program are `inline' and external: there is one copy for all of its parts, for the calls that gcc
;; does not put in line. If there is only one part, they are written as `static', and gcc need not make it. That saves a third of the time for a program
;; of one line, as gcc 16 takes 10 ms each time that it goes from a function with preserve_none to an ordinary one, or back: it sets up its registers anew.
;; Host code can have lines that look the same.
(define (write-with-static-functions text port)
  (let loop ((from 0))
    (let ((at (and (one-part?) (not (host-code-used?)) (string-search text "\ninline " from))))
      (cond (at (write-string (substring text from (+ at 1)) port) (write-string "static " port) (loop (+ at 1)))
            (else (write-string (substring text from (string-length text)) port))))))

(define (object-files paths) (string-append* (map (lambda (p) (string-append " " (quoted (our-copy (module-file p ".o"))))) paths)))
(define (link-options units)
  (string-append* (map (lambda (l) (string-append " " l)) (append (append-map unit-links units) (reverse host-links)))))

;; Call f with the name of a new directory, which begins with prefix; returns its value. The directory will be removed,
;; however f ends, even with the process: see module.c. (cannot error) if there can be none.
(define (with-directory prefix f cannot)
  (let ((directory (%temporary-directory prefix)))
    (define path (string-append (if (symbol? directory) (symbol->string directory) "") "/"))
    ;; Files we delete ourselves: a process for that takes 5 ms.
    (define (remove!)
      (try (lambda () (for-each (lambda (name) (delete-file (string-append path name))) (list-directory path))) (lambda (c) #f))
      (%remove-directory directory))
    (if (fixnum? directory) (cannot directory)
        (let ((value (with-handler (lambda (c) (remove!) (raise c)) (lambda () (f path)))))
          (remove!)
          value))))
(define (temporary-parent) (setting "TMPDIR" "/tmp"))
(define (no-temporary-directory error) (%file-error "cannot make a directory in" (string->symbol (temporary-parent)) error))
(define (with-temporary-directory f) (with-directory (string-append (temporary-parent) "/tower-") f no-temporary-directory))
(define (new-temporary-directory)        ; a symbol; it is there until %remove-directory, or the end of the process
  (let ((directory (%temporary-directory (string-append (temporary-parent) "/tower-"))))
    (if (fixnum? directory) (no-temporary-directory directory) directory)))

;; ---- Loading code into this process ---------------------------------------------------------------

;; Compile the IR to a shared object together with the modules it needs, load it, and
;; run its top-level expressions.
(define (load-native program units) (run-all (native-code program units)))
(define (run-all l) (when (pair? l) ((car l)) (run-all (cdr l))))

;; Modules are loaded only once, unless they have changed: ((path . hash of the interface file) ...)
(define loaded-units '())
(define (unit-version u) (cons (unit-path u) (table-ref interfaces-read (module-file (unit-path u) ".interface") #f)))
(define interfaces-read (make-table))    ; file -> hash of what it says, without the sources, as we have read it
(define program-units '())               ; names of those that are part of the program, for the debugger
(define (units-to-load units)
  (filter (lambda (u) (not (or (memq (unit-name u) program-units) (member (unit-version u) loaded-units)))) units))

;; The same, but return a list of procedures that run them.
(define (native-code program needed)
  (check-program program)
  (let* ((units (units-to-load needed))
         (result (with-temporary-directory
                  (lambda (directory)
                    (shared-object program units directory "module"
                      (lambda parts (when (not (= 0 (%run-command (string-append* parts)))) (need-c-compiler!) (error "cannot load native code: gcc failed"))) (shared-parts-directory))
                    (load-shared (string-append directory "module.so"))))))
    (set! loaded-units (append (map unit-version units) loaded-units))
    result))
(define (relative-relocations)             ; as bin/tower has it
  (if (file-exists? (string-append library-directory "../build/no-relr")) "" " -Wl,-z,pack-relative-relocs"))
(define (shared-object program units directory name shell kept)       ; name.c, name.o and name.so; for the rest see compile-object
  (define file (string-append directory name))
  (define (so-from source)
    (string-append (compiler-command) " -shared" (relative-relocations) " " (quoted (string-append file source)) (object-files (map unit-path units))
                   " -o " (quoted (string-append file ".so")) (link-options units) (if native-module? (string-append " " (setting "LDFLAGS" "") " -lm") "")))
  (write-c program (string-append file ".c") (map unit-name units))
  (if count-tests?
      (set! native-code-hash
        (string-hash (string-append* (map read-file (cons (string-append file ".c") (map (lambda (u) (module-file (unit-path u) ".c")) units)))))))
  ;; Most programs under development are small: one part. Then one command does it all, and nothing is kept, as the next edit changes this part. But
  ;; what others share is kept, and what a debugger, or the user's C, needs is done as always.
  (if (and (one-part?) (not (shared-parts-directory)) (plain-object?))
      (shell (so-from ".c") (include-option))
      (begin
        (compile-object directory name shell kept)
        (shell (so-from ".o") " && rm " (quoted (string-append file ".o"))))))
(define (one-part?) (and (pair? part-hashes) (null? (cdr part-hashes))))
(define (debug? command) (any (lambda (w) (string-prefix? "-g" w)) (string-split command #\space)))
(define (plain-object?) (not (or (debug? (compiler-command)) (host-code-used?))))     ; then it does not depend on the name of the file, nor on where a part is in it
(define (load-shared file)
  (let ((result (%load-module file)))
    (if (symbol? result) (error "cannot load native code:" result) result)))

;; The shared object of a module for a program built --with-modules (--loadable-module).
(define (write-loadable-module program output)
  (with-temporary-directory
   (lambda (directory)
     (define (shell . parts) (if (not (= 0 (%run-command (string-append* parts)))) (begin (need-c-compiler!) (error "cannot compile the module"))))
     (if native-object?
         (begin (write-c program (string-append directory "module.c") object-name)
                (compile-object directory "module" shell #f))
         (shared-object program '() directory "module" shell #f))
     ;; over an older file of this name only when whole, and as a new file: a process may have loaded that one
     (shell "cp " (quoted (string-append directory (if native-object? "module.o" "module.so"))) " " (quoted (string-append output ".new")) " && mv " (quoted (string-append output ".new")) " " (quoted output)))))

;; ---- Compiled modules ---------------------------------------------------------------------------------

;; What we make from dir/name.scm is dir/.tower/name.c, .o and .interface. If TOWER_CACHE
;; is a directory, they are all there, and their names contain a hash of the source.
(define (module-file path extension)
  (let ((cache (setting "TOWER_CACHE" #f)) (name (string-append (variant) (symbol->string (default-name path)))))
    (if cache
        (string-append cache "/" name "-" (hash-name (read-file path)) extension)
        (string-append (directory-of path) ".tower/" name extension))))
(define (hash-name text) (number->string (bitwise-and (content-hash text) #xFFFFFFFFFFFFFFF)))
;; What is made in another way has another name, except that it is of the same version of Tower and gcc: in directories for each
;; collector, language, with all tests or not, and options for gcc that are not the usual ones. So builds at the same time do not take
;; the files of each other, and going to and fro between two ways compiles nothing again.
(define (variant)
  (let ((command (compiler-command)))
    (string-append (if generational? "generational/" "")
                   (case compiler-language ((core) "core/") ((r7rs-strict) "strict/") (else ""))
                   (if always-safe? "safe/" "")
                   (if (string=? command (command-with "gcc" "-O3" "")) ""
                       (string-append "options-" (hash-name (string-append command (if (relative-options? command) (setting "PWD" "") ""))) "/")))))
(define (parts-directory path extension)  ; see compile-object
  (cond ((shared-parts-directory)) (else (module-file path (string-append extension ".parts/")))))
(define (shared-parts-directory)         ; for the parts of all programs, or #f
  (let ((store (setting "TOWER_STORE" #f)) (cache (setting "TOWER_CACHE" #f)))
    (cond (store (string-append store "/")) (cache (string-append cache "/parts/")) (else #f))))

;; The first datum of an interface says what the module was made from, and what the object is that goes
;; with it: files are replaced one at a time, perhaps by several compilers. sources: ((file hash data-hash) ...),
;; and (file absent #f) for a file that would have been read if it had been there.
;; Our version, the language (a file without imports can be compiled as either, and what it was made into has the same name), and
;; of the C compiler, which may be two words, when its programs were installed.
(define (compiler-version)
  (list (read-file (string-append library-directory "../build/version")) (if always-safe? (list compiler-language 'safe) compiler-language) (if generational? 'generational 'copying) (c-compiler-version)))
(define (c-compiler-version)
  (define (time-of file) (try (lambda () (file-time file)) (lambda (c) #f)))
  (define (installed word)
    (if (string-index word #\/) (time-of word)
        (any (lambda (directory) (time-of (string-append directory "/" word))) (string-split (setting "PATH" "") #\:))))
  (list (read-file (string-append library-directory "../build/version")) (cons compiler-language (append (if always-safe? (list (quote safe)) (list)) (if no-eval? (list (quote no-eval)) (list)) names-to-keep (if short-backtraces? (list (quote short-backtraces)) (list)) (if small-code? (list (quote small)) (list)))) (if generational? 'generational 'copying) (map installed (string-split (setting "CC" "gcc") #\space))))
(define (made-from sources object)
  (list 'made-from (compiler-version)
        (if (relative-options? (compiler-command)) (cons (compiler-command) (setting "PWD" "")) (compiler-command))
        sources object))
(define (relative-options? command)      ; -Idirectory, which means something else in another place
  (any (lambda (w) (and (string-prefix? "-I" w) (not (string-prefix? "-I/" w)))) (string-split command #\space)))
(define (hash-of file) (if (file-exists? file) (content-hash (read-file file)) #f))

;; Another compiler may put an object of its own in the place of the one that we have checked, or made, before we link it: the same source may
;; have been saved in between. So we link a copy of our own, of just the bytes whose hash we have taken. The directory
;; for them is removed when the program starts, or else with the process.
(define links? #t)                       ; a process that compiles one module needs no copies
(define object-copies (make-table))      ; file -> our copy of it
(define copies-directory #f)
(define copies-made 0)                   ; for their names: a file may be copied twice, and others may have the same name in another directory
(define (our-copy file) (table-ref object-copies file file))
(define (hash-and-copy! from file)       ; from: where it is now; file: its name later
  (and (file-exists? from)
       (let ((bytes (read-file from)))
         (when links?
           (if (not copies-directory) (set! copies-directory (new-temporary-directory)))
           (set! copies-made (+ copies-made 1))
           (let ((copy (string-append (symbol->string copies-directory) "/" (number->string copies-made) "-" (file-name-of file))))
             (write-file copy bytes)
             (table-set! object-copies file copy)))
         (content-hash bytes))))
(define (forget-copies!)
  (when copies-directory
    (%remove-directory copies-directory)
    (set! copies-directory #f)
    (table-clear! object-copies)))

;; The unit from the interface. If that does not exist or something has changed, have
;; the module compiled first.
(define (unit-from-interface path form)
  (or (current-unit path)
      (begin
        (if (not (compiled? path (cdr (units-in-progress)))) (syntax-error "cannot compile this module" form))
        (or (current-unit path) (error "changed while it was compiled:" path)))))
;; By a new process, as output must not depend on what this one has done. The parent of the shell is us.
;; waiting: the modules that wait for this one.
(define (compiled? path waiting . options)
  (let ((arguments (append options (if always-safe? '("--safe") '()) (list "--library" library-directory "--module" path) waiting)))
    (= 0 (%run-command (string-append* (cons "${TOWER_SELF:-/proc/$PPID/exe}" (map (lambda (a) (string-append " " (quoted a))) arguments)))))))

(define (current-unit path)              ; or #f
  (let* ((file (module-file path ".interface")) (text (unchanged-since path ".interface" ".o")))
    (define (place x) (path-from (directory-of path) (car x)))
    (define (unit-at x) (find-unit (place x) file))
    (and text
         ;; Only now, when we know that it still uses the same modules. If one of them is waiting for
         ;; this one, compile it: that tells where. The unit comes after those it uses, and only if it is current,
         ;; as it has variables: their numbers are in our C, which must not depend on what was compiled before.
         (let* ((data (read-exactly text)) (uses (cdr (assq 'uses data))))
           (and (every (lambda (u) (and (file-exists? (place u)) (not (member (place u) (units-in-progress))) (equal? (unit-hash (unit-at u)) (cdr u)))) uses)
                (interface->unit path (content-hash text) data (map unit-at uses)))))))

;; Compile the modules that this file uses, directly or not, before it is compiled itself: in levels, first those that use no
;; others, and those of one level side by side. We only look at the (use "file") at top level of what we can read. That is
;; enough, as `unit-from-interface' asks again for each module, in order, and compiles what is missing: also one that fails here, for
;; its message. Warnings come in that order, too; if a module has an error, before it also those of all that were compiled beside it, as
;; these are done and will not be compiled again. The levels after it are left alone: the message should not have to wait for them.
(define (compile-modules-ahead! path)
  (define levels (make-table))           ; path of a module -> 0 if it uses none, or one more than the highest of those that it uses
  (define needed (make-table))           ; -> does it have to be compiled, as far as one can say now?
  (define order '())                     ; the last one first
  (define (uses path)
    (try (lambda ()
           (delete-duplicates
            (append-map (lambda (x) (if (and (pair? x) (eq? (car x) 'use) (pair? (cdr x)) (string? (cadr x))) (list (path-from (directory-of path) (cadr x))) '()))
                        (read-from-string (read-file path)))))
         (lambda (c) '())))
  (define (visit! path waiting)          ; -> its level; those that use each other are none of our business
    (cond ((table-ref levels path #f))
          ((or (member path waiting) (not (file-exists? path))) 0)
          (else
           (let* ((used (uses path)) (below (map (lambda (u) (visit! u (cons path waiting))) used)) (level (fold-left max 0 (map (lambda (n) (+ n 1)) below))))
             (table-set! levels path level)
             (table-set! needed path (or (any (lambda (u) (table-ref needed u #f)) used) (not (unchanged-since path ".interface" ".o"))))
             (set! order (cons path order))
             level))))
  (define (current? path)                ; now that those below are compiled, is it still what it was made from?
    (let ((text (unchanged-since path ".interface" ".o")))
      (and text
           (every (lambda (u) (let ((t (unchanged-since (path-from (directory-of path) (car u)) ".interface" ".o"))) (and t (equal? (content-hash t) (cdr u)))))
                  (cdr (assq 'uses (read-exactly text)))))))
  (let* ((top (fold-left max 0 (map (lambda (u) (+ 1 (visit! u (list path)))) (uses path))))
         (all (reverse order)) (count (length (filter (lambda (p) (table-ref needed p #f)) all))))
    (define (log directory path) (string-append directory (number->string (- (length all) (length (member path all))))))
    (when (> count 1)
      (with-temporary-directory
       (lambda (directory)
         (let loop ((level 0))
           (when (< level top)
             (let ((now (filter (lambda (p) (and (= level (table-ref levels p #f)) (table-ref needed p #f) (not (current? p)))) all)))
               (if (or (null? now)
                       (= 0 (%run-command
                             (string-append
                              "exe=${TOWER_SELF:-/proc/$PPID/exe} all=${JOBS:-$(nproc)}; each=$((all / " (number->string (length now)) ")); [ $each -gt 0 ] || each=1; "
                              "printf '%s\\0' " (string-append* (map (lambda (p) (string-append (quoted p) " " (quoted (log directory p)) " ")) now))
                              "| JOBS=$each xargs -0 -P \"$all\" -n 2 sh -c '\"$0\" " (if always-safe? "--safe " "")
                              "--library \"$1\" --module \"$2\" >\"$3\" 2>&1 || { rm \"$3\"; exit 1; }' \"$exe\" " (quoted library-directory) " 2>/dev/null"))))
                   (loop (+ level 1))))))
         (for-each (lambda (p) (if (file-exists? (log directory p)) (write-string (read-file (log directory p)) stderr))) all))))))

;; What does the file with this extension, made when we compiled path, say after its first line? #f if anything
;; has changed since. object: the extension of what was made with it; #f if that is not needed.
(define (unchanged-since path extension object)
  (define (same? source)
    (let ((file (if (string-prefix? "/" (car source)) (car source) (path-from (directory-of path) (car source)))))
      (if (eq? (cadr source) 'absent) (not (file-exists? file))
          (let ((text (if (file-exists? file) (read-file file) "")))
            (or (equal? (content-hash text) (cadr source)) (and (caddr source) (equal? (data-hash text) (caddr source))))))))
  (let ((file (module-file path extension)))
    (and (file-exists? file)
         (let* ((text (read-file file)) (end (or (string-index text #\newline) 0)) (made (read-from-string (substring text 0 end))))
           (and (pair? made) (list? (car made)) (= (length (car made)) 5)      ; undamaged
                (equal? (car made) (made-from (list-ref (car made) 3) (if object (hash-and-copy! (module-file path object) (module-file path object)) (last (car made)))))
                (every same? (list-ref (car made) 3))
                (let ((rest (substring text (+ end 1) (string-length text))))
                  (table-set! interfaces-read file (content-hash (string-append (number->string (last (car made))) " " rest)))
                  rest))))))

;; tower-compiler --module path other ...: compile it; the others are the modules waiting
;; for this one.
(define (module-compiler report)
  (lambda (path waiting)
    (set! unit-of-file unit-from-interface)
    (set! links? #f)
    (or-exit report
      (lambda ()
        (let ((core (expand-core-library)))
          (set! mark-line mark-call)     ; for the profiler
          (set! library-names (cons macro-table user-globals))
          (start-unit! path)
          (let* ((unit (parameterize ((units-in-progress (cons path waiting))) (compile-unit path)))
                 (library (append (if (exact-program?) (add-exact-part core) core) (append-map unit-items (used-units))))
                 (items (optimize-module library (unit-items unit) (optional-in-unit unit)))
                 (program (lower-module library items)))
            (check-program program)
            (compile-module-files path (unit-name unit) program (interface-text unit))))))))

(define (compile-module-files path name program interface)
  (or (make-files path ".interface" ".o" interface
        (lambda (new base shell)
          (write-c program (string-append new base ".c") name)
          (compile-object new base shell (parts-directory path ""))))
      (error "cannot write the compiled module here; TOWER_CACHE=directory chooses another place:" (directory-of (module-file path "")))))

;; Make files next to those of path: (f directory base-name shell) writes them, and returns the names of the
;; headers used. Others may be reading the old ones or making the same: so f gets a directory of our own,
;; and then they are renamed. (Headers are recorded with their full names, however path was given.) Last comes the file that says what they were made from, then `text'. object:
;; the extension of what it goes with. A failure leaves the old files, which are out of date, as they
;; were. Returns #f if we cannot write there.
(define (make-files path last-extension object text f)
  (let ((base (file-name-of (module-file path ""))) (directory (directory-of (module-file path ""))))
    (define last (string-append base last-extension))
    (define (shell . parts) (if (not (= 0 (%run-command (string-append* parts)))) (begin (need-c-compiler!) (error (string-append "cannot compile " path)))))
    ;; When there are new options for gcc, those go with which nothing was made for a week: see `variant'.
    (if (and (string-search (variant) "options-") (not (file-exists? directory)))
        (%run-command (string-append "find \"$(dirname " (quoted directory) ")\" -maxdepth 1 -type d -name 'options-[0-9]*' -mtime +7 -exec rm -rf {} + 2>/dev/null")))
    (try (lambda () (make-directories (path-directory (string-append directory "x")))) (lambda (c) #f))
    (with-directory (string-append directory "new-")
      (lambda (new)
        (define (move! name) (rename-file (string-append new name) (string-append directory name)))
        (let* ((headers (f new base shell)) (object (hash-and-copy! (string-append new base object) (module-file path object)))
               (entries (map (lambda (h) (list (if (string-prefix? "/" (car h)) (car h) (string-append (setting "PWD" "") "/" (car h))) (cdr h) #f)) headers))
               (made (made-from (append entries sources) object)))
          (for-each move! (filter (lambda (name) (string-prefix? (string-append base ".") name)) (list-directory new)))
          (write-file (string-append new last) (string-append (with-output-to-string (lambda () (write made))) "\n" text))
          (move! last)
          #t))
      (lambda (error) #f))))

;; Compile file.c in this directory, whose name does not get into the object, to file.o: each part of it on its own, as
;; many at once as JOBS says. What is hidden becomes local, or else modules linked together could not define the
;; same C names. Returns ((header . hash) ...), without those of the system; #f for the hash if one may have changed
;; since gcc has read it.
;;
;; In the directory `kept', or #f, are the objects of the parts from last time. Their names are hashes of all
;; that gcc makes them from: its text, options, headers and gcc itself, but not our own version, as another compiler often writes the same C.
;; So those that are there need not be compiled, and only those of now are left, if the directory is not for all programs. But a part
;; that reads a header of the program, as host code may, is not kept. bin/tower does the same with whole programs: docs/COMPILE-TIME.md.
(define (compile-object directory file shell kept . for-executable)
  (define compiler                       ; the main program of an executable need not find its variables, and those of the runtime, through tables
    (if (null? for-executable) (compiler-command) (string-append (compiler-command) " -fPIE -DFOR_EXECUTABLE")))
  (define (name extension) (quoted (string-append directory file extension)))
  (define cut (string-append directory "parts/"))          ; there, parts.awk writes 0/file.c, 1/file.c ...
  (define options (string-append compiler (include-option) "-ffile-prefix-map=" (quoted cut) "$0/= -MMD -DPART=$0 -o " (quoted cut) "$1.o -MF " (quoted cut) "$1.d -c "))
  (define plain? (plain-object?))
  (define command                        ; if gcc fails, its message shall say the line
    (string-append (if plain? (string-append options "-x c " (quoted cut) "$0/text 2>/dev/null || ") "") options (quoted cut) "$0/" (quoted (string-append file ".c"))))
  (define all (cond ((debug? compiler) (hash-of (string-append directory file ".c"))) (plain? 0) (else file)))
  (define headers                        ; all of ours that the C we write can include. If it reads another one, see `ours', it is not kept
    (map (lambda (h) (string-append (runtime-directory) "/" h)) '("vm.h" "word.h" "hostcall.h" "host.h")))
  (define parts                          ; their names. With -g, lines of the whole file are in each object
    (map (lambda (hash) (hash-name (with-output-to-string (lambda () (write (list (map hash-of headers) (c-compiler-version) compiler hash all))))))
         (reverse part-hashes)))
  (shell "mkdir " (quoted cut) " && FILE=" (quoted (string-append file ".c")) " TO=" (quoted cut) " awk -f "
         (quoted (string-append (runtime-directory) "/parts.awk")) " < " (name ".c"))
  (shell "i=0; for p in " (string-join parts " ") "; do "
         (if kept (string-append "cp " (quoted kept) "$p.o " (quoted cut) " 2>/dev/null || ") "") "echo $i $p; i=$((i+1)); done | "
         "xargs -r -P \"${JOBS:-$(nproc)}\" -n 2 sh -c " (quoted command))
  ;; A command is one argument of sh, for which Linux allows 128 KB: so the names of directories are not repeated for each part.
  (shell "cd " (quoted cut) " && ld -r -o " (quoted (string-append "../" file ".o")) (string-append* (map (lambda (p) (string-append " " p ".o")) parts))
         " && objcopy --localize-hidden " (quoted (string-append "../" file ".o")))
  (let* ((new (filter (lambda (p) (file-exists? (string-append cut p ".d"))) parts))
         (ours (cons cut headers))
         (used-by (lambda (p) (filter (lambda (h) (not (any (lambda (o) (string-prefix? o h)) ours)))
                                      (dependencies (read-file (string-append cut p ".d"))))))
         (used (delete-duplicates (append-map used-by new)))
         (list-of-them (string-append* (map (lambda (h) (string-append " " (quoted h))) used)))
         (old? (or (null? used) (= 0 (%run-command (string-append "[ -z \"$(find" list-of-them " -newer " (name ".c") ")\" ]")))))
         (clean (filter (lambda (p) (null? (used-by p))) new)))
    (when kept                           ; first under another name, as others may be looking
      (shell "mkdir -p " (quoted kept)
             " && for p in " (string-join clean " ") "; do mv " (quoted cut) "$p.o " (quoted kept) "$p.o.$$ && mv " (quoted kept) "$p.o.$$ " (quoted kept) "$p.o || exit 1; done"
             (if (shared-parts-directory)          ; those used now are the last that tools/prune takes
                 (string-append " && cd " (quoted kept) " && touch -c" (string-append* (map (lambda (p) (string-append " " p ".o")) parts)))
                 (string-append " && cd " (quoted kept) " && for f in *.o; do case ' " (string-join parts " ") " ' in *\" ${f%.o} \"*) ;; *) rm -f \"$f\" ;; esac; done"))))
    (shell "rm -r " (quoted cut))
    (map (lambda (h) (cons h (and old? (hash-of h)))) used)))

;; The files in a rule for make written by gcc, without its target. A \ protects a space or ends a line; $ is $$.
(define (dependencies rule)
  (let loop ((l (string->list rule)) (word '()) (words '()))
    (define (words-now) (if (null? word) words (cons (list->string (reverse word)) words)))
    (cond ((null? l) (cdr (reverse (words-now))))
          ((memv (car l) '(#\space #\newline)) (loop (cdr l) '() (words-now)))
          ((and (memv (car l) '(#\\ #\$)) (pair? (cdr l)))
           (if (char=? (cadr l) #\newline) (loop (cdr l) word words) (loop (cddr l) (cons (cadr l) word) words)))
          (else (loop (cdr l) (cons (car l) word) words)))))

;; ---- The main program ------------------------------------------------------------------------------------

;; What we make of it is kept like a module: for `tower run' name.run.so, with its modules in it, and for
;; `tower -s' the object name.main.o. The file name.run, or name.main, says what it was made from, and then
;; (path exact? (module . hash of its interface file) ...); the path is that of the main file as it was given, since
;; backtraces show it. If nothing has changed we need not even expand the library.
;;
;; Not kept: a program that got warnings, as they should appear each time; one that uses host code, as we do not
;; know what files that depends on; one with macros that may read files or ask for the time when they are expanded; and if we cannot write there.
(define depends-on-more? #f)             ; than its sources
(define (before-run) (void))             ; the compiler has done its work, or was not needed: for R7RS, src/r7rs-compile.scm
(define (cached-program path extension object modules-object)      ; that list without the path, or #f
  (define (unchanged? module)
    (let ((unit (path-from (directory-of path) (car module))))
      (and (file-exists? unit) (unchanged-since unit ".interface" modules-object)
           (equal? (table-ref interfaces-read (module-file unit ".interface") #f) (cdr module)))))
  (let* ((text (unchanged-since path extension object)) (l (and text (car (read-from-string text)))))
    (and l (string=? (car l) path) (every unchanged? (cddr l)) (cdr l))))

(define (keep-program path extension object exact? units f)     ; f: see make-files. #f if it is not kept
  (define (entry u) (cons (relative-path (directory-of path) (unit-path u)) (cdr (unit-version u))))
  (and (pair? sources) (not warnings?) (not depends-on-more?) (not (host-code-used?)) (string=? (link-options units) "")
       (make-files path extension object (with-output-to-string (lambda () (write (cons path (cons exact? (map entry units)))))) f)))

;; ---- tower -s program.scm -o program ---------------------------------------------------------------------

;; An executable from separately compiled modules. In the environment, bin/tower gives us LINK,
;; options, and TOWER, itself: `tower --archive exact' or `plain' says where the library is, with exact
;; numbers or without, after compiling it if necessary. exact?: which one does the program need?
(define (program-linker compile-program exact? report)
  (lambda (path arguments)
    (define (shell . parts) (if (not (= 0 (%run-command (string-append* parts)))) (exit 65)))
    (define (link object exact? modules options) (link-executable shell object exact? modules options (car arguments)))
    ;; The same for a main program that is kept: nothing, if that is what is there already.
    (define (link-kept exact? modules)
      (let* ((objects (map our-copy (cons (module-file path ".main.o") (map (lambda (m) (module-file m ".o")) modules))))
             (output (path-from (string-append (setting "PWD" "") "/") (car arguments)))
             (key (list output exact? (map hash-of objects) (compiler-version) (compiler-command) (map (lambda (v) (setting v "")) '("LIBRARY_CFLAGS" "LINK"))))
             (record (module-file path ".main.linked")))
        (define (as-text) (with-output-to-string (lambda () (write (cons (try (lambda () (hash-of output)) (lambda (c) #f)) key)))))
        (when (not (and (file-exists? record) (equal? (read-file record) (as-text)) (= 0 (%run-command (string-append "[ -x " (quoted output) " ]")))))
          (link (car objects) exact? modules "")
          (if (every finds-no-file? (string-split (string-append (setting "OPT" "") " " (setting "CFLAGS" "") " " (setting "LINK" "")) #\space))
              (try (lambda () (write-file record (as-text))) (lambda (c) #f))    ; if we cannot, we link again next time
              (%run-command (string-append "rm -f " (quoted record)))))))
    ;; Is this option for the C compiler complete in itself? Others name libraries, which may have changed.
    (define (finds-no-file? w)
      (or (string=? w "") (string-prefix? "-Wl,-z," w)
          (and (> (string-length w) 1) (string-prefix? "-" w) (string-index "DOWIfgmrsw" (string-ref w 1)) (not (string-prefix? "-Wl," w)))))
    (define (link-cached l)
      (link-kept (car l) (map (lambda (m) (path-from (directory-of path) (car m))) (cdr l))))
    (set! main-directory (directory-of path))
    (set! for-executable? #t)
    (let ((l (and (not spec-explain?) (null? module-objects) (or-exit report (lambda () (cached-program path ".main" ".main.o" ".o"))))))
      (if l (link-cached l)
          (let ((program (begin (if (not spec-explain?) (compile-modules-ahead! path)) (compile path compile-program report))) (units (used-units)))
            (define (make directory file shell) (main-object shell program units (exact?) directory file (parts-directory path ".main")))
            (if spec-explain?            ; what is there says nothing about modules; the C compiler has nothing to do for this
                (for-each (lambda (u) (if (not (compiled? (unit-path u) '() "--explain")) (exit 65))) units))
            (if (and (null? module-objects) (or-exit report (lambda () (keep-program path ".main" ".main.o" (exact?) units (lambda (new base shell) (make new (string-append base ".main") shell))))))
                (link-kept (exact?) (map unit-path units))
                (or-exit report (lambda () (make-executable shell program units (exact?) (car arguments) (parts-directory path ".main"))))))))))

;; ---- tower --extension program.scm -o program.so -------------------------------------------------------

;; Code to be loaded by a program that runs already: docs/EXTENSIONS.md
(define (extension-maker compile-program report)
  (lambda (path arguments)
    (define (shell . parts) (if (not (= 0 (%run-command (string-append* parts)))) (exit 65)))
    (set! main-directory (directory-of path))
    (let ((program (compile path compile-program report)))
      (with-temporary-directory
       (lambda (directory)
         (or-exit report (lambda () (shared-object program (used-units) directory "extension" shell (shared-parts-directory))))
         (shell "cp " (quoted (string-append directory "extension.so")) " " (quoted (car arguments))))))))

;; The steps of that. shell: runs a command, and does not return if it fails.
(define (library-archive exact?)
  (string-append "library=$(CFLAGS=$LIBRARY_CFLAGS OPT=$LIBRARY_OPT \"$TOWER\" --archive " (if exact? "exact" "plain") ") && "))
(define (main-object shell program units exact? directory file kept)
  (define leaves (string-append directory file ".leaves"))
  (shell (library-archive exact?) "cp \"$library.leaves\" " (quoted leaves))
  (set! library-functions (car (read-from-string (read-file leaves))))
  (shell "rm " (quoted leaves))
  (write-c program (string-append directory file ".c") (append (map unit-name units) object-names))
  (compile-object directory file shell kept #t))
(define (link-executable shell object exact? modules options output)
  (shell (library-archive exact?) (compiler-command) " " (quoted object) (object-files modules)
         (string-append* (map (lambda (o) (string-append " " (quoted o))) module-objects))
         (if wasm-with-modules? " -Wl,--whole-archive \"$library\" -Wl,--no-whole-archive" " \"$library\"") " $LINK" options
         " -lpthread -lm -ldl -o " (quoted output) " && objcopy --wildcard -N 'k_*' -N 's_*' " (quoted output)))
(define (make-executable shell program units exact? output kept)
  (with-temporary-directory
    (lambda (directory)
      (main-object shell program units exact? directory "program" kept)
      (link-executable shell (string-append directory "program.o") exact? (map unit-path units) (link-options units) output))))
;; What bin/tower would have put into the environment of such commands
(define (as-bin-tower)
  (string-append "TOWER=" (quoted (string-append library-directory "../bin/tower")) " TOWER_COMPILER=" (quoted (string-append library-directory "../build/tower-r7rs"))
                 "; export TOWER TOWER_COMPILER; LINK=$(\"$TOWER\" --link-options) LIBRARY_CFLAGS=$CFLAGS LIBRARY_OPT=$OPT; "))

;; ---- tower run program.scm argument ... -----------------------------------------------------

;; What the program defines gets another name if the library has it too (see global-of in
;; modules.scm). Here we cannot do it the other way around, as `separate-names' does: the
;; library is already there.
;;
;; For the debugger, the modules are not compiled separately: all is one program from source, so
;; that its calls can be open (see open-calls?) and all sources are known.
(define from-source? #f)
(define for-executable? #f)
(define (compile-program path)
  (if (not from-source?) (set! unit-of-file unit-from-interface))
  (let ((core (expand-core-library)))
    (set! names-taken (append (defined-names core) (map car runtime-procedures)))
    (let* ((program (expand-main path)) (units (used-units)) (modules (append-map unit-items units))
           (library (if (exact-program?) (add-exact-part core) core)))
      (if for-executable? (note-library-symbols! library))
      (cond (from-source?
             (set! program-units (map unit-name units))
             (set! unit-of-file unit-from-interface)     ; for those that are used later
             (compile-module library (then-exit (append modules program))))
            (else (stage 'core program (lambda (program) (compile-module (append library modules) (then-exit program)))))))))

(define (on-start) #f)                  ; called when the program is compiled and loaded

;; A procedure to run the program in a file with some arguments. compile-program:
;; path -> IR. The value of the global variable `name', which programs call to get their
;; arguments, will be the procedure (command-line path arguments).
(define (program-runner compile-program report name command-line)
  (define (keep?) (not (or from-source? mark-line (%replay 0 #f #f))))   ; not for the debugger, the profiler and replay
  (define (parts path)
    (if (and (keep?) (cached-program path ".run" ".run.so" #f))
        (load-shared (our-copy (module-file path ".run.so")))
        (let ((program (begin (if (not from-source?) (compile-modules-ahead! path)) (compile path compile-program report))) (units (used-units)))
          (if (and (keep?)
                   (keep-program path ".run" ".run.so" #f units
                     (lambda (new base shell)
                       (shared-object program units new (string-append base ".run") shell (parts-directory path ".run"))
                       '())))
              (load-shared (our-copy (module-file path ".run.so")))
              (native-code program units)))))
  (lambda (path arguments)
    (set! main-directory (directory-of path))
    (let ((parts (or-exit report (lambda () (parts path)))))
      (forget-copies!)
      (before-run)
      (set-symbol-value! name (lambda () (command-line path arguments)))
      (set! %gensym-count 0)             ; as in an executable, whether we have compiled or not
      (%set-program! path)
      (on-start)
      (run-all parts))))                 ; error-frames knows that the program's stack starts here
