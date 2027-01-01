;; The runtime for WebAssembly: what runtime/c/ is for C, as trees for the assembler in wasm.scm. Only the functions that a
;; program needs become a part of it. The comments in runtime/c/control.c say how continuations and exits work.
;;
;; What is missing says so when it is called: `missing' in backend-wasm.scm.
;;
;; Memory:   0  scratch space for system calls; from `roots' on, for the collector
;;        4096  `more': arguments of calls that do not pass them as parameters
;;   wasm-base  static data
;;    data-end  spaces, and between them what never moves: symbols that the program has made, and their table
;;
;; A space holds heap and stack:   space | heap ->  hp      sp  <- stack | high ... held back | space + size
;; There are two of the same size, so whatever is in one has room in the other. If they are too small, they grow, to twice the size or more: usually
;; nothing is behind them, and the new upper space is behind the old ones. Else there will be two new ones, and the place of the old ones serves $place.
;;
;; Threads: one runs, and is interrupted only where a test for space fails. `limit' says when: usually when there is no more room than
;; the reserve; but if there are threads, after each quarter of a megabyte, as an alarm: $pause then looks at the clock, and whether somebody
;; wants this thread to do something else (`pending'). So a thread that computes for long, without allocating anything, keeps the others waiting.
;;
;; Tests for space (`test-space', and `wasm-emit-space-test' in backend-wasm.scm) come before anything has happened in a function. If one fails, the
;; arguments go into a frame that calls the function again, and $collect copies all that can be reached to another space. So the
;; collector finds every value on the stack or in the heap, and none in a variable of WebAssembly.

(define wasm-more-base 4096)
(define wasm-max-more 1048576)                ; arguments. Memory that nobody touches costs nothing
(define wasm-base (+ wasm-more-base (* 8 wasm-max-more)))
(define wasm-first-space #x200000)            ; bytes; spaces grow with what is alive. A page has two, and most keep little
(define wasm-large-space #x10000000)         ; a space from this size on grows with care: there is no room for waste below 4 GB
(define wasm-place-reserve #x40000)          ; bytes, before a page's spaces, for what it places while it runs: see _start
(define wasm-held-back (quotient wasm-first-space 32))       ; of a space: for the handler of the error that memory is full
(define wasm-roots 1024)                      ; where $collect puts the values of globals

;; Side modules (wasm-module.scm, docs/SIDE-MODULES.md). Both #f: the program is one file.
(define wasm-with-modules? #f)                ; --with-modules: modules can be loaded into the program
(define wasm-side-module #f)                  ; --base file: this is a module for that program
;; The same for C (docs/MODULES.md, "Modules loaded into a program"): --loadable-module file.scm -o file.so; the program is one built --with-modules.
(define native-module? #f)
(define native-abi #f)                        ; --native-abi: what a module and its program must agree on (bin/tower)
(define native-object? #f)                    ; a module to be linked into an executable: an object, not a shared object
(define object-part #f)                       ; gambit or eval: the module is that part of a --gambit program
(define module-objects '())                   ; the objects to link with this program, in the order their top levels run
(define object-name #f)                        ; of the table of the object that is made, different for each: the program's refers to it
(define object-names '())                     ; and the names of their tables
(define native-note #f)                       ; what the C says for the loader (runtime/c/module.c): lines, the first "tower-abi:..."
(define (loadable-module?) (or native-module? (and wasm-side-module #t)))
(define wasm-lazy-eval? #f)                  ; --lazy-eval: the evaluator is in a file of the split, loaded when it is first used
(define wasm-lazy-unit #f)                   ; then the unit that goes into the file "eval"
;; The cold file (wasm-cold.scm). Both #f: all is in one.
(define wasm-files-list #f)              ; --files: the file that says which units go into which files; "": none, an empty list
(define wasm-cold-names #f)              ; --cold file: the names of the procedures that are not cold
(define wasm-cold-record? #f)            ; --cold-record: the program notes which run
(define wasm-output-name #f)             ; of the program: the cold file is beside it
(define wasm-hashed-names? #f)           ; --hashed-names (src/driver.scm)
(define wasm-files-written '())          ; beside the first file
(define (wasm-note-file! path) (set! wasm-files-written (cons path wasm-files-written)) path)
;; --backtraces: where what only backtraces and the names of procedures need is, that is, descriptions, the code table and their names. #f or
;; `inline' (full): in the program; `file' (separate): in a file of its own beside it, fetched when it is first needed; `none': nowhere.
;; See `For debuggers' in backend-wasm.scm.
(define wasm-debug #f)
(define (wasm-debug-apart?) (and (memq wasm-debug '(file none)) #t))
(define (wasm-debug-globals) '((wasm-debug-there i 0 #t)))
;; --snapshot: a program can be saved when it says so, and another process goes on from there (runtime/wasm/snapshot.mjs). What is saved is the
;; memory and these globals; those of `reset' begin anew, as they hold times or a wish of the loader. Every global that can be set is in one of the
;; two lists: whoever adds one has to say, or the build stops.
(define wasm-snapshot? #f)
(define wasm-snapshot-saved
  '(argc who high dynamic thread gambit-beat open-end chosen limit quiet alarms leaving turns polls ranked here root kept checkpoint-sp
    space spare size wanted collections live table slots known-symbols free-place free-place-end data-end symbols symbol-count
    crowded back-sp back-hp inside depth wasm-callback wasm-callbacks base idle aside held lingers descriptions code-table code-count names-from names-to wasm-debug-there wasm-packed-at wasm-profile))
(define wasm-snapshot-reset '(wish since gambit-beat-at breathed long-breath floor heap-end ceiling lacks stopped-sp stops))
(define (wasm-packed-globals at) `((wasm-packed-at i ,at #f)))     ; the run of the static data that is not unpacked yet: see wasm-pack.scm
(define wasm-cold-digest-name? #f)       ; --cold-digest-name: the digest of the two files is in the name of the second
(define (wasm-cold-globals record) `((wasm-profile i ,record #f)))
(define (wasm-there-globals) (map (lambda (n) `(,(wasm-there-global n) i 0 #t)) (iota (length wasm-file-names) 1)))
(define wasm-library-entries '())             ; a program for modules: names of the library that it never assigns, so that modules can call them directly
(define wasm-module-needs '())                ; a module: the names of the library that its code mentions, for --keep of its program
(define wasm-module-kept #f)                 ; a module for a program made with --keep: the names of that list, a table
(define wasm-base-entries (make-table))       ; a module: those of its program that have code there, name -> number of parameters

(define wasm-system-calls
  '((fd_write . "iiii>i") (fd_read . "iiii>i") (proc_exit . "i>") (args_sizes_get . "ii>i") (args_get . "ii>i") (clock_time_get . "iLi>i") (poll_oneoff . "iiii>i")
    (path_open . "iiiiiLLii>i") (fd_close . "i>i") (fd_fdstat_get . "ii>i") (fd_prestat_get . "ii>i") (fd_prestat_dir_name . "iii>i")
    (path_unlink_file . "iii>i") (path_remove_directory . "iii>i") (path_create_directory . "iii>i") (path_symlink . "iiiii>i") (path_rename . "iiiiii>i")
    (path_filestat_get . "iiiii>i") (path_filestat_set_times . "iiiiLLi>i") (path_readlink . "iiiiii>i") (fd_readdir . "iiiLi>i")))

;; The last three get their values when all else is known.
(define wasm-root-globals '(dynamic thread gambit-beat))
(define (wasm-roots-held) (if (not (js-bridged?)) wasm-root-globals (append wasm-root-globals '(aside held))))     ; aside: see $go-on; held: see $breath-due
;; The current thread waits or ends: if it is the one whose turns are held back, they are no more. See $breath-due.
(define (wasm-lets-go)
  '((if (i64.eq (global.get held) (global.get thread)) ((global.set held (l 5))))))
;; Tables of the scheduler, which grow: [address][bytes][number of the first entry][how many]. The threads in the first two are ready.
(define wasm-woken 2048)                      ; a ring of threads: something they waited for has happened
(define wasm-others 2064)                     ; a ring of threads: new ones, and those that others have interrupted
(define wasm-sleepers 2080)                   ; when (a fixnum), thread; the first to wake is the last one
(define wasm-waiters 2096)                    ; file descriptor * 2 + (1 if for output), a fixnum; thread
(define wasm-subscriptions 2112)              ; for poll_oneoff
(define wasm-raised 2132)                     ; 1 if the js body just called has thrown: src/host-js.scm
(define wasm-handles 2144)                    ; objects of JavaScript: see `js-runtime-functions' there
(define wasm-procedures 2160)                 ; those of ours that JavaScript holds: a table like those of the scheduler
(define wasm-left 2128)                       ; 1 if the program has only returned to let JavaScript go on: see $schedule
;; The modules that have been loaded, a table like those of the scheduler, with 32 bytes for each: [start][end of its roots]
;; [its first slot][how many][its code table]
(define wasm-modules-table 2176)          ; 2132 to 2175 are the JavaScript bridge's
(define wasm-tables-with-values (list wasm-woken wasm-others wasm-sleepers wasm-waiters))
(define (wasm-table-place t) `(i32.load 0 (i ,t))) (define (wasm-table-bytes t) `(i32.load 4 (i ,t))) (define (wasm-table-first t) `(i32.load 8 (i ,t))) (define (wasm-table-count-of t) `(i32.load 12 (i ,t)))
(define wasm-alarm-after 262144)              ; bytes: how much a thread allocates before we look at the clock
(define wasm-slice 10000000)                  ; nanoseconds: the turn of a thread, if others are ready
(define wasm-breath 8000000)                  ; nanoseconds: what a program with JavaScript runs before the event loop has a turn
(define wasm-short-slice 1000000)             ; if others are woken
;; Fields of a thread, lib/threads.scm; and of `self' and mutexes
(define wasm-thread-resume-field 2) (define wasm-thread-pending-field 8) (define wasm-thread-waits-field 9) (define wasm-thread-more-field 10)
(define wasm-self-base-field 5) (define wasm-self-rank-field 6) (define wasm-self-lent-field 9) (define wasm-mutex-state-field 2)
(define (wasm-runtime-globals data-end symbols symbol-count descriptions code-table code-count names-from names-to)
  `((argc i 0) (who L 5) (high i 0) (dynamic L #x25) (thread L 5) (gambit-beat L 5) (gambit-beat-at L 0) (open-end L #x95) (chosen L 88172645463325252)
    (limit i ,wasm-reserve) (quiet i 0) (alarms i 0) (leaving i 0) (since L 0) (turns i 0) (polls i 0) (ranked i 0) (here i 0) (root i 0) (wish i 0) (kept i 0) (checkpoint-sp i 0)            ; threads
    (space i 0) (spare i 0) (size i ,wasm-first-space) (wanted i 0) (collections i 0) (live i 0)
    (table i 0) (slots i 0) (known-symbols i 0) (free-place i 0) (free-place-end i 0)      ; symbols
    (floor i 0) (heap-end i 0) (ceiling i 0) (lacks i 0) (stopped-sp i 0) (stops i 0)         ; direct functions: src/direct-wasm.scm
    (data-end i ,data-end) (symbols i ,symbols) (symbol-count i ,symbol-count)
    ,@(if (not (js-bridged?)) '()
          '((crowded i 0) (back-sp i 0) (back-hp i 0) (inside i 0) (depth i 0) (wasm-callback i 0) (wasm-callbacks i 0) (base i 0) (idle i 0) (breathed L 0) (aside L 5) (held L 5) (long-breath L 0) (lingers i 0)))
    (descriptions i ,descriptions) (code-table i ,code-table) (code-count i ,code-count)
    (names-from i ,names-from) (names-to i ,names-to)))      ; `For debuggers' in backend-wasm.scm

;; Pieces of trees. w: a tree for a word, without effects, as it may be there several times.
(define (wasm-address w) `(i32.wrap_i64 ,w))
(define (wasm-field-of w i)                      ; of an object; the header is 0
  (if (= i 0) `(i64.load 0 (i32.sub ,(wasm-address w) (i 2))) `(i64.load ,(- (* 8 i) 2) ,(wasm-address w))))
(define (wasm-set-field w i v) `(i64.store ,(- (* 8 i) 2) ,(wasm-address w) ,v))       ; not for the header
(define (wasm-count-of w) `(i64.shr_u ,(wasm-field-of w 0) (l 16)))
(define (wasm-tag? w tag) (if (= tag 0) `(i32.eqz (i32.and ,(wasm-address w) (i 7))) `(i32.eq (i32.and ,(wasm-address w) (i 7)) (i ,tag))))
(define (wasm-kind-byte w) `(i32.load8_u 0 (i32.sub ,(wasm-address w) (i 1))))
(define (wasm-kind? w kind) `(choose i ,(wasm-tag? w 2) (i32.eq ,(wasm-kind-byte w) (i ,kind)) (i 0)))
(define (wasm-closure-word? w) `(choose i ,(wasm-tag? w 2) (i32.eq (i32.and ,(wasm-kind-byte w) (i 31)) (i 1)) (i 0)))
(define (wasm-takes-exactly? w n) (wasm-kind? w (closure-kind n)))
(define (wasm-unfix w) `(i64.shr_s ,w (l 3)))
(define (wasm-fix w) `(i64.shl ,w (l 3)))
(define (wasm-header kind count) `(i64.or (i64.shl ,count (l 16)) (l ,(+ (* 256 kind) 13))))
(define (wasm-object-at p) `(i64.extend_i32_u (i32.or ,p (i 2))))
(define (wasm-slot-in w) `(i32.shr_u ,(wasm-address w) (i 3)))         ; of code, as closures and frames have it
(define (wasm-return-word w) `(return_call_indirect "iiL>" sp hp ,w ,(wasm-slot-in '(i64.load 0 sp))))
;; Those of the runtime itself do not say where. For compiled code see $trap.
(define (wasm-trap op a b) `(return_call (procedure %trap) sp hp (l 5) (constant ,op) ,a ,b))
(define (wasm-unless-ok c . l) `(if (i32.eqz ,c) ,l))
(define (wasm-both . l) (if (null? (cdr l)) (car l) `(choose i ,(car l) ,(apply wasm-both (cdr l)) (i 0))))
(define (wasm-count-ok? w) (wasm-both (wasm-tag? w 0) `(i64.lt_u ,w (l ,(* 8 #x100000000)))))     ; below 2^32, as COUNT_OK in runtime/c/system.c
;; No object of more bytes than this fits into a space, and sizes near 2^31 would be negative as an i32: $pause would take one for a file to wait for. So
;; whoever makes an object of a size that the program chooses asks first. bytes: an i64 without the header. The error is that of C, which says the MB.
(define wasm-largest #x7F000000)
(define (wasm-check-fits bytes)
  `(if (i64.gt_u ,bytes (l ,wasm-largest)) (,(wasm-trap 'memory (wasm-fix `(i64.shr_u (i64.add ,bytes (l 7)) (l 20))) '(l 5)))))
;; WASI has error numbers of its own. Programs know those of Linux, and these are what the operations return, negative.
(define wasm-linux-errors                     ; of 0, 1 ...
  (list->string (map integer->char '(1
    7 13 98 99 97 11 114 9 74 16 125 10 103 111 104 35 89 33 122 17 14 27 113 43 84 115 4 22 5 106 21 40 24 31 90 72 36 100 102 101 23 105 19 2 8 37 67 12
    42 92 28 38 107 20 39 22 88 95 25 6 75 22 1 32 71 93 91 34 30 29 3 116 110 26 18 13))))
(define wasm-error-texts
  '((1 "Operation not permitted") (2 "No such file or directory") (5 "Input/output error") (6 "No such device or address") (7 "Argument list too long")
    (9 "Bad file descriptor") (11 "Resource temporarily unavailable") (12 "Cannot allocate memory") (13 "Permission denied") (16 "Device or resource busy")
    (17 "File exists") (18 "Invalid cross-device link") (19 "No such device") (20 "Not a directory") (21 "Is a directory") (22 "Invalid argument")
    (23 "Too many open files in system") (24 "Too many open files") (25 "Inappropriate ioctl for device") (26 "Text file busy") (27 "File too large")
    (28 "No space left on device") (29 "Illegal seek") (30 "Read-only file system") (31 "Too many links") (32 "Broken pipe") (36 "File name too long")
    (38 "Function not implemented") (39 "Directory not empty") (40 "Too many levels of symbolic links")))
(define wasm-reserve (* 8 1056))         ; bytes: RESERVE in runtime/c/vm.h
(define (wasm-space-for bytes) `(test-space ,bytes))              ; i32; sp, hp and the parameters must be what they were
(define (wasm-quiet-space-for bytes) `(test-space-quiet ,bytes))  ; for primitives: no other thread gets in here
(define (wasm-test-fails? bytes) `(i32.lt_s (i32.sub (i32.sub sp hp) ,bytes) (global.get limit)))
(define wasm-alarm '(global.set limit (i #x7FF00000)))          ; the next test fails: no space is that large, and a few more bytes do not overflow
(define (wasm-no-room? bytes) `(i32.lt_s (i32.sub (i32.sub sp hp) ,bytes) (i ,wasm-reserve)))
;; Each test in a program with threads takes 16 bytes from the room (`wasm-emit-tick!'). $pause must leave room for these, too: else the function that it returns to
;; fails again at its next test, and the program goes round for ever. Not more than wasm-reserve, as that is what $collect leaves at least.
(define wasm-ticks 4096)
(define (wasm-push-frame name . words)        ; name: of a function that is returned to
  `(seq (set sp (i32.sub sp (i ,(* 8 (+ 1 (length words))))))
        (i64.store 0 sp (code ,name))
        ,@(map (lambda (w k) `(i64.store ,(* 8 (+ k 1)) sp ,w)) words (iota (length words)))))
(define (wasm-pop-frame n) `(set sp (i32.add sp (i ,(* 8 (+ n 1))))))
(define (wasm-saved n) `(i64.load ,(* 8 n) sp))
(define (wasm-range-ok? s start end)          ; fixnums, 0 <= start <= end <= length
  (wasm-both (wasm-kind? s 16) (wasm-tag? start 0) (wasm-tag? end 0) `(i64.le_u ,start ,end) `(i64.le_u ,end ,(wasm-fix (wasm-count-of s)))))
(define (wasm-string-start w) `(i32.add ,(wasm-address w) (i 6)))
;; Make an object: x is its word, n is a tree for the bytes behind the header, i32, a multiple of 8.
(define (wasm-allocate-object x n header)
  `(seq ,(wasm-quiet-space-for `(i32.add ,n (i 8)))
        (i64.store 0 hp ,header)
        (set ,x ,(wasm-object-at 'hp))
        (set hp (i32.add (i32.add hp (i 8)) ,n))))
(define (wasm-fill-words from to w)           ; both variables; from moves
  (let ((done (list 'done)) (again (list 'again)))
    `(block ,done (loop ,again
       (if (i32.ge_u ,from ,to) ((br ,done)))
       (i64.store 0 ,from ,w) (set ,from (i32.add ,from (i 8))) (br ,again)))))
(define (wasm-padded n) `(i32.and (i32.add ,n (i 7)) (i -8)))
(define (wasm-allocate-string x bytes) `(seq ,(wasm-quiet-space-for `(i32.add ,(wasm-padded bytes) (i 8))) ,(wasm-put-string-object x bytes)))
(define (wasm-put-string-object x bytes)      ; the padding is zero
  `(seq (i64.store 0 (i32.add hp ,(wasm-padded bytes)) (l 0))
        (i64.store 0 hp ,(wasm-header 16 `(i64.extend_i32_u ,bytes)))
        (set ,x ,(wasm-object-at 'hp))
        (set hp (i32.add (i32.add hp (i 8)) ,(wasm-padded bytes)))))

;; (name ((parameter type) ...) result ((variable type) ...) statement ...). `(procedure (name parameter ...) variables statement ...)' is what
;; programs can call: its parameters are words, after sp, hp and self. `(segment ...)' is returned to, with the word x.
;; Both give what is no result if an operand is no number, and the caller traps: 0, which is no flonum, or 2, which is no truth value.
;; A sum that needs a box is put at hp, and then it is the object there: the caller moves hp. It has asked for the space.
(define (wasm-slow-arithmetic name op)
  `(,name ((hp i) (a L) (b L)) "L" ((x D) (y D) (w L))
     (if (i32.eqz ,(wasm-number-word? 'a)) ((return (l 0))))
     (if (i32.eqz ,(wasm-number-word? 'b)) ((return (l 0))))
     (set x ,(wasm-number-value 'a))
     (set y ,(wasm-number-value 'b))
     (set x (,op x y))
     (set w (i64.add (i64.rotl (i64.reinterpret_f64 x) (l 4)) (l 3)))
     (if (i32.eqz ,(wasm-flonum-word? 'w))
         ((i64.store 0 hp (l ,(+ 65536 (* 256 17) 13)))
          (f64.store 8 hp x)
          (return ,(wasm-object-at 'hp))))
     (return w)))
(define (wasm-slow-comparison name op)
  `(,name ((a L) (b L)) "i" ((x D))
     (if (i32.eqz ,(wasm-number-word? 'a)) ((return (i 2))))
     (if (i32.eqz ,(wasm-number-word? 'b)) ((return (i 2))))
     (set x ,(wasm-number-value 'a))
     (return (,op x ,(wasm-number-value 'b)))))

(define (wasm-make-runtime)
  (define (hand-written f)
    (case (car f)
      ((procedure)
       (cons (symbol-append '$ (car (cadr f)))
             (cons (append '((sp i) (hp i) (self L)) (map (lambda (p) (list p 'L)) (cdr (cadr f)))) (cons "" (cddr f)))))
      ((segment) (cons (cadr f) (cons '((sp i) (hp i) (x L)) (cons "" (cddr f)))))
      (else f)))
  (map hand-written
   (append (if (or wasm-with-modules? wasm-side-module) (wasm-module-runtime) '())
           (if (or wasm-cold-names wasm-files-list) (wasm-cold-runtime) '())
   `(;; ---- Start and end
     (_start () "" ((sp i) (hp i) (k i) (end i) (w L))
       ,@(if (not (wasm-pack?)) '()      ; before anything looks at the data
             '((if (global.get wasm-packed-at) ((call $unpack (global.get wasm-packed-at))))))
       (global.set free-place (global.get data-end)) (global.set free-place-end (i32.shl (memory.size) (i 16)))
       (global.set slots (i 1024))
       (block done (loop again
         (if (i32.ge_u (global.get slots) (i32.mul (global.get symbol-count) (i 3))) ((br done)))
         (global.set slots (i32.shl (global.get slots) (i 1)))
         (br again)))
       (global.set table (call $place (i32.shl (global.get slots) (i 3))))
       ;; Spaces that are last in memory grow where they are. A page places a few small things while it runs: with room for them before its
       ;; spaces, they do not come to lie behind these. When that room is full, they do, and the spaces then move.
       ,@(if (not (js-bridged?)) '()
             `((if (call $more-memory (i ,wasm-place-reserve))
                   ((global.set free-place-end (i32.add (global.get free-place-end) (i ,wasm-place-reserve)))))))
       (set hp (call $more-memory (i ,(* 2 wasm-first-space))))
       (if (i32.eqz hp) ((call $no-memory)))
       (set sp (i32.add hp (i ,(- wasm-first-space wasm-held-back))))
       (global.set space hp) (global.set spare (i32.add hp (i ,wasm-first-space))) (global.set high sp)
       (set k (global.get symbols))
       (set end (i32.add k (i32.shl (global.get symbol-count) (i 3))))
       (block done (loop again
         (if (i32.ge_u k end) ((br done)))
         (call $adopt-symbol (i64.load 0 k))
         (set k (i32.add k (i 8)))
         (br again)))
       ,@(if (wasm-debug-apart?) '() '((call $adopt-described)))      ; else when the descriptions come
       ,(wasm-push-frame '$end)
       (call (procedure %main) sp hp (l 5))
       (return))
     ;; The static strings and symbols of a file, from the run at `at' (src/wasm-pack.scm). Nothing may run between the file's data and this.
     ($unpack-number ((cell i)) "i" ((p i) (b i) (n i) (shift i))       ; LEB128, from where cell says
       (set p (i32.load 0 cell))
       (loop again
         (set b (i32.load8_u 0 p))
         (set p (i32.add p (i 1)))
         (set n (i32.or n (i32.shl (i32.and b (i 127)) shift)))
         (set shift (i32.add shift (i 7)))
         (if (i32.ge_u b (i 128)) ((br again))))
       (i32.store 0 cell p)
       (return n))
     ($unpack ((at i)) "" ((left i) (kind i) (gap i) (bytes i) (length i) (end i) (record i) (cursor i) (symbol i) (chars i))
       (set left (i32.load 0 at))
       (set chars (i32.load 24 at))
       (set cursor (i ,wasm-base)) (set symbol (i ,wasm-base))       ; the gaps start at the data
       (block done (loop again
         (if (i32.eqz left) ((br done)))
         (set left (i32.sub left (i 1)))
         (set kind (call $unpack-number (i32.add at (i 8))))
         (set gap (call $unpack-number (i32.add at (i 12))))
         (set bytes (i32.add cursor (i32.shl (i32.xor (i32.shr_u gap (i 1)) (i32.sub (i 0) (i32.and gap (i 1)))) (i 3))))
         (set gap (call $unpack-number (i32.add at (i 16))))
         (set gap (i32.shl (i32.xor (i32.shr_u gap (i 1)) (i32.sub (i 0) (i32.and gap (i 1)))) (i 3)))
         (set length (call $unpack-number (i32.add at (i 20))))
         (i64.store 0 bytes (i64.or (l #x100D) (i64.shl (i64.extend_i32_u length) (l 16))))
         (memory.copy (i32.add bytes (i 8)) chars length)
         (set chars (i32.add chars length))
         (set end (i32.add (i32.add bytes (i 8)) (i32.and (i32.add length (i 7)) (i -8))))
         (set cursor end)
         (if (i32.eq kind (i 2))
             ((set record (i32.add symbol gap))
              (i64.store 0 record (l #x3040D))
              (i64.store 8 record (l #x55))
              (i64.store 16 record (i64.extend_i32_u (i32.add bytes (i 2))))
              (set symbol (i32.add record (i 32))))
             ((set record (i32.add end gap))
              (i64.store 0 record (select (l #x3030D) (l #x2030D) kind))
              (i64.store 8 record (i64.load32_u 4 at))
              (i64.store 16 record (i64.extend_i32_u (i32.add bytes (i 2))))
              (if kind ((i64.store 24 record (l #x15))))))
         (br again)))
       (return))
     ;; In descriptions, strings that stand for symbols: see image-described-word! in image.scm. No other word there is a pointer into them.
     ($adopt-described () "" ((k i) (end i) (w L))
       (if (i32.lt_u (global.get names-from) (global.get names-to))
           ((set k (global.get descriptions)) (set end (global.get code-table))
            (block done (loop again
              (if (i32.ge_u k end) ((br done)))
              (set w (i64.load 0 k))
              (if (i32.and (i64.lt_u (i64.sub w (i64.extend_i32_u (global.get names-from)))
                                     (i64.extend_i32_u (i32.sub (global.get names-to) (global.get names-from))))
                           ,(wasm-tag? 'w 2))
                  ((i64.store 0 k (call $intern ,(wasm-string-start 'w) ,(wasm-address (wasm-count-of 'w))))))
              (set k (i32.add k (i 8)))
              (br again)))))
       (return))
     ;; (%wasm-debug-load), for lib/debugfile.scm: 0, the descriptions are there; -1, they cannot be had; else the number of a promise for them.
     ;; tower.js (path_readlink with -8) puts them where they belong; during a call from JavaScript it cannot wait for them.
     ,@(if (not (wasm-debug-apart?)) '()
           `((procedure (%wasm-debug-load) ((n i))
               (if (global.get wasm-debug-there) (,(wasm-return-word '(l 0))))
               (drop (call path_readlink (i -8) ,(if (not (js-bridged?)) '(i 1) '(i32.eqz (global.get depth))) (i 0) (i 0) (i 0) (i 24)))
               (set n (i32.load 0 (i 24)))
               (if (i32.eqz n) ((global.set wasm-debug-there (i 1)) (call $adopt-described)))
               ,(wasm-return-word (wasm-fix '(i64.extend_i32_s n))))))
     ;; (%wasm-checkpoint), --snapshot: 0 if nobody saves; -1 while another thread is ready or waits. Else the program returns to its loader, with the
     ;; whole of its stack in memory, is saved, and goes on here by _resume, or in another process that was given what was saved; there the result is 1.
     ,@(if (not wasm-snapshot?) '()
           `((procedure (%wasm-checkpoint) ()
               (if (i32.or (i32.or ,(wasm-table-count-of wasm-woken) ,(wasm-table-count-of wasm-others))
                           (i32.or ,(wasm-table-count-of wasm-sleepers) ,(wasm-table-count-of wasm-waiters)))
                   (,(wasm-return-word (wasm-fix '(l -1)))))
               (drop (call path_readlink (i -9) (i 0) (i 0) (i 0) (i 0) (i 24)))
               (if (i32.eqz (i32.load 0 (i 24))) (,(wasm-return-word '(l 0))))
               ;; What is free is left out of what is saved, as zeros are: the other space, and between the heap and the stack
               (memory.fill (global.get spare) (i 0) (global.get size))
               (memory.fill hp (i 0) (i32.sub sp hp))
               (global.set checkpoint-sp sp) (global.set kept hp) (i32.store 0 (i ,wasm-left) (i 1))
               (return))))
     (_resume () "" ,(if wasm-snapshot? '((sp i) (hp i)) '()) (i32.store 0 (i ,wasm-left) (i 0))
       ;; `wish': a poll has asked that we leave for JavaScript (see $schedule), and we have left: by there, by a breath, to be saved. Kept, the
       ;; next $schedule would leave again without a look at who waits for what, and nobody might ever wake us. So it ends here, where every turn
       ;; begins; a poll after this asks anew.
       (global.set wish (i 0))
       ,@(if (not wasm-snapshot?) '()
             `((if (global.get checkpoint-sp)
                   ((set sp (global.get checkpoint-sp)) (set hp (global.get kept)) (global.set checkpoint-sp (i 0))
                    ,(wasm-return-word (wasm-fix '(l 1)))))))
       ,@(if (not (js-bridged?)) '()
             '((global.set breathed (l 0))
               (if (i64.ne (global.get aside) (l 5)) ((return_call $go-on (global.get kept))))))
       (return_call $schedule (global.get kept)))
     (segment $end () (return))
     ,@(if (not (js-bridged?)) '() (js-entry-functions))
     ($fatal ((from i) (bytes i)) "" ()
       (i32.store 0 (i 16) from) (i32.store 0 (i 20) bytes)
       (drop (call fd_write (i 2) (i 16) (i 1) (i 24)))
       (call proc_exit (i 70)))
     ($no-memory () "" () (return_call $fatal-string (constant "fatal: out of memory\n")))

     ;; ---- Memory
     ($more-memory ((bytes i)) "i" ((pages i))             ; its address, or 0. All zero
       (set pages (memory.grow (i32.shr_u (i32.add bytes (i 65535)) (i 16))))
       (if (i32.eq pages (i -1)) ((return (i 0))))
       (return (i32.shl pages (i 16))))
     ($place ((bytes i)) "i" ((p i))                       ; for something that never moves and is never freed. All zero
       (if (i32.gt_u bytes (i32.sub (global.get free-place-end) (global.get free-place)))
           ((set p (call $more-memory (i32.add bytes (i 65536))))
            (if (i32.eqz p) ((call $no-memory)))
            (global.set free-place p)
            (global.set free-place-end (i32.add p (i32.and (i32.add bytes (i 131071)) (i -65536))))))
       (set p (global.get free-place))
       (global.set free-place (i32.add p bytes))
       (return p))
     ;; For `start-over' in %read and %write, which passes -1 - this number: file descriptor * 2 + (1 if for output).
     ($wait-for-file ((sp i) (hp i) (file i)) "" ()
       ;; Output in a procedure that JavaScript calls waits for the system, as without threads: an error would leave the port claimed
       (if ,(if (not (js-bridged?)) '(i32.or (i64.eq (global.get thread) (l 5)) (global.get leaving))
                '(i32.or (i32.or (i64.eq (global.get thread) (l 5)) (global.get leaving)) (i32.and (i32.ne (global.get depth) (i 0)) (i32.and file (i 1)))))
           ((call $poll (l 2000000)) ,(wasm-return-word '(l #x35))))
       ,@(if (not (js-bridged?)) '() (append (js-no-waiting '(l 5)) (wasm-lets-go)))
       (call $save-thread sp)
       ,(wasm-set-field '(global.get thread) wasm-thread-waits-field (wasm-fix '(i64.extend_i32_u (i32.shr_u file (i 1)))))
       (call $put (i ,wasm-waiters) ,(wasm-table-count-of wasm-waiters) ,(wasm-fix '(i64.extend_i32_u file)) (global.get thread))
       (return_call $schedule hp))
     ;; A test has failed. On top of the stack is a frame that starts again what needs so many bytes. Returns into it, with that much space.
     ($pause ((sp i) (hp i) (bytes i)) "" ((f L) (now L))
       (if (i32.lt_s bytes (i 0)) ((return_call $wait-for-file sp hp (i32.sub (i -1) bytes))))
       (if ,(if (not (js-bridged?))
                (wasm-no-room? `(i32.add bytes (i ,wasm-ticks)))
                `(i32.or ,(wasm-no-room? `(i32.add bytes (i ,wasm-ticks))) (global.get crowded)))
           ((return_call $collect sp hp bytes)))
       ;; The test was one of quiet code, so it was room that was lacking. What else waits goes on waiting, for a test of other code.
       (if (global.get quiet) ((global.set quiet (i 0)) ,wasm-alarm ,(wasm-return-word '(l #x35))))
       (global.set limit (i ,wasm-reserve)) (global.set alarms (i 0))
       ;; While a procedure of ours runs for JavaScript, no thread switches
       ,@(if (not (js-bridged?)) '() `((if (i32.or (global.get depth) (global.get inside)) (,(wasm-return-word '(l #x35))))))
       (if (global.get leaving) ((global.set leaving (i32.or (global.get leaving) (i 1))) ,(wasm-return-word '(l #x35))))
       (if (i64.eq (global.get thread) (l 5)) (,(wasm-return-word '(l #x35))))
       (global.set alarms (i 1))
       (set f (i64.extend_i32_s (i32.sub (i32.sub (i32.sub sp hp) bytes) (i ,wasm-alarm-after))))
       (if (i32.gt_s (i32.wrap_i64 f) (i ,wasm-reserve)) ((global.set limit (i32.wrap_i64 f))))
       (set f ,(wasm-field-of '(global.get thread) wasm-thread-pending-field))
       (if ,(wasm-closure-word? 'f)
           (,(wasm-set-field '(global.get thread) wasm-thread-pending-field '(l 5))
            (global.set argc (i 0))
            (return_call $enter sp hp f)))
       ;; A breath: we leave for one turn of the event loop, and then the same thread goes on (see $go-on). The scheduler is not asked, and
       ;; none of what it decides by changes: rings, sleepers, the slice, the beat.
       ,@(if (not (js-bridged?)) '()
             `((if (call $breath-due)
                   ((call $save-thread sp)
                    (global.set aside (global.get thread))
                    (global.set thread (l 5)) (global.set dynamic (l #x25))
                    (global.set kept hp) (i32.store 0 (i ,wasm-left) (i 2))         ; 2: after one turn
                    (return)))))
       (set now (call $now))
       (if (i64.eqz (global.get since)) ((global.set since now)))
       (set now (i64.sub now (global.get since)))
       ;; A program may have a heartbeat of its own (%gambit-heartbeat!): then that is called once in a slice, and nobody is woken or switched.
       (if (i64.ne (global.get gambit-beat) (l 5))
           ((if (i64.ge_s (i64.sub (call $now) (global.get gambit-beat-at)) (l ,wasm-slice))       ; since the last beat, not in this turn
                ((global.set gambit-beat-at (call $now))
                 (set f (global.get gambit-beat))
                 (global.set argc (i 0))
                 (return_call $enter sp hp f)))
            ,(wasm-return-word '(l #x35))))
       (if (i64.ge_s now (l ,wasm-short-slice))
           ((call $look-around)
            ;; A thread that is alone in being ready, too: only $schedule lets JavaScript have its turn
            (if (i32.or (global.get wish) (call $gives-way? now))
                ((call $save-thread sp)
                 (call $add (i ,wasm-others) (global.get thread))
                 (return_call $schedule hp)))))
       ,(wasm-return-word '(l #x35)))
     ($collect ((sp i) (hp i) (bytes i)) "" ((n i) (alive i) (new i) (old i) (old-size i) (failed i) (end i) (last i) (free L) (from L) (from-end L))
       ,@(if (not (js-bridged?)) '() '((global.set crowded (i 0))))
       (set n (i32.sub (global.get high) sp))
       (set old-size (global.get size))
       (set old (select (global.get space) (global.get spare) (i32.lt_u (global.get space) (global.get spare))))      ; the lower one
       ;; A large pair of spaces, last in memory, grows where it is, and by no more than is wanted: beside it there would be room for no other. That
       ;; works if what is alive is in the lower one; if not, this collection brings it there, and the next one grows.
       (if (i32.and (i32.ge_u old-size (i ,wasm-large-space)) (i32.eq (i32.add old (i32.shl old-size (i 1))) (i32.shl (memory.size) (i 16))))
           ((set last (i 1))))
       (if (i32.and (i32.gt_u (global.get wanted) old-size) (i32.eqz (i32.and last (i32.ne (global.get space) old))))
           ((if (i32.or last (choose i (i32.lt_u old-size (i #x3FF00000)) (i32.eq (i32.add old (i32.shl old-size (i 1))) (i32.shl (memory.size) (i 16))) (i 0)))
                ((set end (i32.shl old-size (i 1)))
                 (if (i32.lt_u end (global.get wanted)) ((set end (global.get wanted))))
                 (if last
                     ((set end (global.get wanted))              ; and no further than memory goes
                      (if (i32.gt_u end (i32.shr_u (i32.sub (i -65536) old) (i 1)))
                          ((set end (i32.and (i32.shr_u (i32.sub (i -65536) old) (i 1)) (i -65536)))))))
                 (if (i32.gt_u end old-size)
                     ((if (call $more-memory (i32.shl (i32.sub end old-size) (i 1)))
                          ((set new old) (global.set wanted end)))))))
            (if (i32.eqz new) ((set new (call $more-memory (i32.shl (global.get wanted) (i 1))))))
            (if (i32.eqz new)            ; then all that is left, if that is worth it
                ((set failed (i 1))
                 (global.set wanted (i32.shl (i32.shr_u (i32.sub (i 65535) (memory.size)) (i 1)) (i 16)))
                 (if (i32.gt_u (global.get wanted) (i32.add old-size (i32.shr_u old-size (i 3))))
                     ((set new (call $more-memory (i32.shl (global.get wanted) (i 1))))))))
            (if new ((global.set spare (choose i (i32.eq new old) (i32.add new (global.get wanted)) new)) (global.set size (global.get wanted))))))
       (set end (i32.add (global.get spare) (global.get size)))
       (memory.copy (i32.sub end n) sp n)
       (set sp (i32.sub end n))
       (set from (i64.extend_i32_u (global.get space))) (set from-end (i64.extend_i32_u (i32.add (global.get space) old-size)))
       (set free (i64.extend_i32_u (global.get spare)))
       ,@(map (lambda (g i) `(i64.store ,(+ wasm-roots (* 8 i)) (i 0) (global.get ,g))) (wasm-roots-held) (iota (length (wasm-roots-held))))
       ,@(map (lambda (at end) `(set free (call %copy-reachable! ,at ,end free from from-end)))
              `((l ,wasm-roots) (i64.extend_i32_u sp) (l ,wasm-base))
              `((l ,(+ wasm-roots (* 8 (length (wasm-roots-held))))) (i64.extend_i32_u end) (i64.extend_i32_u (global.get symbols))))
       ,@(map (lambda (t) `(if ,(wasm-table-bytes t)            ; an end of 0 has a meaning of its own
                               ((set free (call %copy-reachable! (i64.extend_i32_u ,(wasm-table-place t)) (i64.extend_i32_u (i32.add ,(wasm-table-place t) ,(wasm-table-bytes t))) free from from-end)))))
              (if (not (js-bridged?)) wasm-tables-with-values (cons wasm-procedures wasm-tables-with-values)))
       (set free (call %copy-symbol-values! (i64.extend_i32_u (global.get table)) (i64.extend_i32_u (global.get slots)) free from from-end))
       ,@(if wasm-with-modules? '((set free (call $copy-module-data free from from-end))) '())
       (set free (call %copy-reachable! (i64.extend_i32_u (global.get spare)) (l 0) free from from-end))      ; and what these point to
       ,@(map (lambda (g i) `(global.set ,g (i64.load ,(+ wasm-roots (* 8 i)) (i 0)))) (wasm-roots-held) (iota (length (wasm-roots-held))))
       ,@(if (not (js-bridged?)) '() `((call $js-sweep from from-end)
                                        (if ,(wasm-table-bytes wasm-procedures) ((call ,(js-op "moved") ,(wasm-table-place wasm-procedures) ,(wasm-table-bytes wasm-procedures))))))
       (set hp (i32.wrap_i64 free))
       (set alive (i32.add n (i32.sub hp (global.get spare))))
       (global.set live alive)                                       ; for who measures: exported as wasm-live
       (set from (i64.extend_i32_u (choose i new (choose i (i32.eq new old) old (i32.add new (global.get size))) (global.get space))))
       (global.set space (global.get spare)) (global.set spare (i32.wrap_i64 from)) (global.set high end)
       (if (choose i new (choose i (i32.ne new old) (i32.gt_u (i32.shl old-size (i 1)) (i32.sub (global.get free-place-end) (global.get free-place))) (i 0)) (i 0))
           ((global.set free-place old) (global.set free-place-end (i32.add old (i32.shl old-size (i 1))))
            (memory.fill old (i 0) (i32.shl old-size (i 1)))))
       ,@(if (not wasm-snapshot?) '()       ; spaces that have been given up are zeros, too
             '((if (choose i new (i32.ne new old) (i 0)) ((memory.fill old (i 0) (i32.shl old-size (i 1)))))))
       (global.set collections (i32.add (global.get collections) (i 1)))
       ;; If more than 3/8 of a space is alive, it should be three times as large as that: a collection then takes about as long as filling the rest.
       (set new (global.get size))
       (global.set wanted new)
       ;; A large one, if half of it is alive: twice that, or half as large again, whichever is more.
       (if (i32.ge_u new (i ,wasm-large-space))
           ((if (i32.gt_u alive (i32.shr_u new (i 1)))
                ((global.set wanted (choose i (i32.gt_u alive (i #x3FF00000)) (i #x7FE00000) (i32.and (i32.add (i32.shl alive (i 1)) (i 65535)) (i -65536))))
                 (set new (i32.add new (i32.shr_u new (i 1))))
                 (if (i32.lt_u (global.get wanted) new) ((global.set wanted (choose i (i32.gt_u new (i #x7FE00000)) (i #x7FE00000) new))))))))
       (if (i32.and (i32.lt_u new (i ,wasm-large-space)) (i32.gt_u alive (i32.mul (i32.shr_u new (i 3)) (i 3))))
           ((global.set wanted (choose i (i32.or (i32.gt_u alive (i #x2A000000)) (i32.gt_u new (i #x3FF00000))) (i #x7FE00000)
                                       (i32.and (i32.add (i32.mul alive (i 3)) (i 65535)) (i -65536))))
            (if (choose i (i32.le_u new (i #x3FF00000)) (i32.lt_u (global.get wanted) (i32.shl new (i 1))) (i 0)) ((global.set wanted (i32.shl new (i 1)))))))
       (if (i32.eqz ,(wasm-no-room? `(i32.add bytes (i ,(+ wasm-held-back wasm-reserve)))))
           ((global.set high (i32.sub end (i ,wasm-held-back)))
            (memory.copy (i32.sub sp (i ,wasm-held-back)) sp n)
            (set sp (i32.sub sp (i ,wasm-held-back)))
            (return_call $pause sp hp bytes)))
       (if (i32.eqz failed)
           ((set n (i32.and (i32.add (i32.add alive bytes) (i ,(+ (* 2 wasm-held-back) (* 4 wasm-reserve) 65535))) (i -65536)))
            (if (i32.lt_u (global.get wanted) n) ((global.set wanted n)))
            (if (i32.gt_u (global.get wanted) (i #x7FE00000)) ((global.set wanted (i #x7FE00000))))
            (if (i32.gt_u (global.get wanted) (global.get size)) ((return_call $collect sp hp (i32.add bytes (i ,wasm-held-back)))))))
       ;; There is no more memory. An error, if there is something left for its handler.
       (global.set quiet (i 0))
       (if (i32.eqz ,(wasm-no-room? `(i ,wasm-reserve)))
           ((if (i32.ge_u bytes (i 1048576)) (,(wasm-trap 'memory (wasm-fix '(i64.extend_i32_u (i32.shr_u bytes (i 20)))) '(l 5))))
            ,(wasm-trap 'memory '(l 5) '(l 5))))
       (return_call $no-memory))
     ;; What a function that is returned to does if its test fails.
     ($retry-return ((sp i) (hp i) (x L) (bytes i)) "" () ,(wasm-push-frame '$return-again 'x) (return_call $pause sp hp bytes))
     (segment $return-again () (set x ,(wasm-saved 1)) ,(wasm-pop-frame 1) ,(wasm-return-word 'x))
     ;; A direct function stops behind a call that has returned x. The frame for that is at sp; this one, on top of it, returns x again.
     ($stop-returning ((sp i) (x L)) "L" () ,(wasm-push-frame '$return-again 'x) (global.set stopped-sp sp) (return (l 4)))
     ;; For tests: is this one of those tests that fail for no reason?
     ($stop-now () "i" () (global.set stops (i32.add (global.get stops) (i 1))) (return (i32.eqz (i32.rem_u (global.get stops) (i ,(or stop-often? 1))))))
     ;; The same for a function whose arguments are in `more'; slot: its number, as a fixnum. For others see `wasm-retry-function' in backend-wasm.scm.
     ($retry-general ((sp i) (hp i) (self L) (slot L) (bytes i)) "" ((n i))
       (set n (i32.shl (global.get argc) (i 3)))
       (set sp (i32.sub sp n))
       (memory.copy sp (i ,wasm-more-base) n)
       ,(wasm-push-frame '$start-general 'slot 'self '(i64.extend_i32_u n))
       (return_call $pause sp hp bytes))
     (segment $start-general ((self L) (n i) (f i))
       (set f ,(wasm-slot-in (wasm-saved 1))) (set self ,(wasm-saved 2)) (set n ,(wasm-address (wasm-saved 3)))
       ,(wasm-pop-frame 3)
       (memory.copy (i ,wasm-more-base) sp n)
       (set sp (i32.add sp n))
       (global.set argc (i32.shr_u n (i 3)))
       (return_call_indirect "iiL>" sp hp self f))
     ($fatal-string ((s L)) "" () (return_call $fatal ,(wasm-string-start 's) ,(wasm-address (wasm-count-of 's))))
     (procedure (%exit status) ()
       (call proc_exit (choose i ,(wasm-tag? 'status 0) ,(wasm-address (wasm-unfix 'status)) (i 70))))

     ;; ---- Calls of procedures that are not known. The arguments are in `more', their number is argc.
     ($call-other ((sp i) (hp i) (self L)) "" ()
       ,(wasm-unless-ok (wasm-closure-word? 'self) `(return_call $trap sp hp (global.get who) (constant call) self ,(wasm-fix '(i64.extend_i32_u (global.get argc)))))
       (return_call $enter sp hp self))
     ;; What a trap in compiled code jumps to. who: is to blame. The library's %trap does not return: this frame is there for backtraces.
     ($trap ((sp i) (hp i) (who L) (op L) (a L) (b L)) "" ()
       ,(wasm-push-frame '$after-trap 'who)
       (return_call (procedure %trap) sp hp (l 5) op a b))
     (segment $after-trap () (return_call $fatal-string (constant "fatal: returned from %trap\n")))
     ;; A tail call leaves no trace of the procedure that made it; the evaluator leaves a note, as NOTE_CALLER in runtime/c/vm.h does, in place
     ;; of the one that is there: so any number of tail calls in a row take the space of one. Returns the new sp.
     ($note-caller ((sp i) (who L)) "i" ((there i))
       (if (i64.eq (i64.load 0 sp) (code $underflow))      ; if it leads to a note, skip that; or to another such frame, take its place
           ((block done (loop again
              (set there (i32.add (i32.add ,(wasm-address '(i64.load 8 sp)) (i 14)) ,(wasm-address '(i64.load 16 sp))))
              (if (i64.eq (i64.load 0 there) (code $note)) ((i64.store 16 sp (i64.add (i64.load 16 sp) (l 16))) (br again)))
              (if (i64.eq (i64.load 0 there) (code $underflow))
                  ((i64.store 8 sp (i64.load 8 there)) (i64.store 16 sp (i64.load 16 there)) (br again)))
              (br done)))))
       (if (i64.ne (i64.load 0 sp) (code $note)) ((set sp (i32.sub sp (i 16))) (i64.store 0 sp (code $note))))
       (i64.store 8 sp who)
       (return sp))
     (segment $note () ,(wasm-pop-frame 1) ,(wasm-return-word 'x))
     ($enter ((sp i) (hp i) (self L)) "" ()
       (if (i32.eq ,(wasm-kind-byte 'self) (i32.or (i32.shl (i32.add (global.get argc) (i 1)) (i 5)) (i 1)))
           ((return_call $enter-typed sp hp self)))
       (if (i32.eq ,(wasm-kind-byte 'self) (i 1)) ((return_call_indirect "iiL>" sp hp self ,(wasm-slot-in (wasm-field-of 'self 1)))))
       (if (choose i (i64.ge_u ,(wasm-count-of 'self) (l 3)) (i64.eq ,(wasm-field-of 'self 2) (l #x75)) (i 0))
           ((return_call_indirect "iiL>" sp hp self ,(wasm-slot-in (wasm-field-of 'self 3)))))
       (return_call $wrong-arguments sp hp self))
     ;; (otherwise k values state)
     ($otherwise ((sp i) (hp i) (self L) (values L)) "" ()
       (set hp (i32.add hp (i32.shl (global.get argc) (i 4))))
       (i64.store ,wasm-more-base (i 0) self) (i64.store ,(+ wasm-more-base 8) (i 0) values)
       (i64.store ,(+ wasm-more-base 16) (i 0)
                  (choose L (i64.eq ,(wasm-field-of 'self 1) (entry $continue)) ,(wasm-field-of (wasm-field-of 'self 2) 1) ,(wasm-field-of 'self 2)))
       (global.set argc (i 3))
       (return_call $call-other sp hp ,(wasm-field-of 'self 4)))
     ;; The innermost pair with this key in the dynamic state, or #f. C has a table in front of this: DYNAMIC_BINDING in vm.h.
     ($dynamic-binding ((key L)) "L" ((l L) (b L))
       (set l (global.get dynamic))
       (loop next
         (if (i64.ne (i64.and l (l 7)) (l 1)) ((return (l 5))))
         (set b (i64.load 0 (i32.sub (i32.wrap_i64 l) (i 1))))
         (if (i64.eq (i64.load 0 (i32.sub (i32.wrap_i64 b) (i 1))) key) ((return b)))
         (set l (i64.load 7 (i32.wrap_i64 l)))
         (br next))
       (l 5))
     ;; Is there no dynamic-wind between these dynamic states? It has the key #t. This only looks at the usual case, a few bindings; the library finds out.
     ($only-bindings ((from L) (to L)) "i" ((n i) (binding L))
       (block done (loop again
         (if (i32.or (i32.eq n (i 16)) (i32.ne (i32.and (i32.wrap_i64 from) (i 7)) (i 1))) ((br done)))
         (set binding (i64.load 0 (i32.sub (i32.wrap_i64 from) (i 1))))
         (if ,(wasm-both (wasm-tag? 'binding 1) '(i64.eq (i64.load 0 (i32.sub (i32.wrap_i64 binding) (i 1))) (l #x15))) ((br done)))
         (set from (i64.load 7 (i32.wrap_i64 from)))
         (if (i64.eq from to) ((return (i 1))))
         (set n (i32.add n (i 1)))
         (br again)))
       (return (i 0)))
     ($enter-typed ((sp i) (hp i) (self L)) "" ()
       ,@(map (lambda (n)
                `(if (i32.eq (global.get argc) (i ,n))
                     ((return_call_indirect ,(wasm-procedure-signature n) sp hp self ,@(map wasm-more-argument (iota n)) ,(wasm-slot-in (wasm-field-of 'self 1))))))
              (iota (+ max-taken 1))))
     ;; A continuation may take no value or several, if it was made with `otherwise': see %call/cc-or.
     ($wrong-arguments ((sp i) (hp i) (self L)) "" ()
       (if ,(wasm-both '(i32.or (i64.eq (i64.load 6 (i32.wrap_i64 self)) (entry $continue)) (i64.eq (i64.load 6 (i32.wrap_i64 self)) (entry $leave)))
                  `(i64.ne ,(wasm-field-of 'self 4) (l 5)))
           ((return_call $otherwise sp hp self (call $rest-list sp hp (i 0)))))
       (return_call $trap sp hp self (constant arity) self ,(wasm-fix '(i64.extend_i32_u (global.get argc)))))
     ;; The list of the arguments from number n on. Its pairs start at hp; whoever calls this moves hp. There is no test: the reserve
     ;; has room for the 255 arguments that a call can have in a program, and `apply' has made room for more.
     ($rest-list ((sp i) (hp i) (n i)) "L" ((l L) (k i))
       (set l (l #x25))
       (set k (global.get argc))
       (block done (loop again
         (if (i32.le_u k n) ((br done)))
         (set k (i32.sub k (i 1)))
         (i64.store 0 hp (i64.load ,wasm-more-base (i32.shl k (i 3))))
         (i64.store 8 hp l)
         (set l (i64.extend_i32_u (i32.or hp (i 1))))
         (set hp (i32.add hp (i 16)))
         (br again)))
       (return l))
     ($length-to-pass ((l L)) "i" ((n i))                  ; of a list of arguments, or -1: too many, or no list
       (block done (loop again
         ,(wasm-unless-ok (wasm-tag? 'l 1) '(br done))
         (set l (i64.load 7 ,(wasm-address 'l)))
         (set n (i32.add n (i 1)))
         (if (i32.ge_u n (i ,(- wasm-max-more wasm-spill-slots))) ((return (i -1))))
         (br again)))
       (return (choose i (i64.eq l (l #x25)) n (i -1))))
     (procedure (apply f list) ((n i))
       ,(wasm-unless-ok (wasm-closure-word? 'f) (wasm-trap 'call 'f '(l 5)))
       (set n (call $length-to-pass list))
       (if (i32.lt_s n (i 0)) (,(wasm-trap 'apply 'f 'list)))
       ,(wasm-space-for '(i32.mul n (i 24)))
       (global.set argc (i 0))
       (return_call $apply-to-list sp hp f list))
     ($apply-many ((sp i) (hp i) (self L)) "" ((f L) (l L) (n i) (m i))        ; the arguments of apply itself are in `more'
       (if (i32.lt_u (global.get argc) (i 2)) ((return_call $wrong-arguments sp hp self)))
       (set f ,(wasm-more-argument 0))
       (set n (i32.sub (global.get argc) (i 2)))
       (set l (i64.load ,(+ wasm-more-base 8) (i32.shl n (i 3))))
       ,(wasm-unless-ok (wasm-closure-word? 'f) (wasm-trap 'call 'f '(l 5)))
       (set m (call $length-to-pass l))
       (if (i32.lt_s m (i 0)) (,(wasm-trap 'apply 'f 'l)))
       ,(wasm-space-for '(i32.mul (i32.add n m) (i 24)))
       (memory.copy (i ,wasm-more-base) (i ,(+ wasm-more-base 8)) (i32.shl n (i 3)))
       (global.set argc n)
       (return_call $apply-to-list sp hp f l))
     ($apply-to-list ((sp i) (hp i) (f L) (l L)) "" ((n i))                   ; argc arguments are in `more', those in l come after them
       (set n (global.get argc))
       (block done (loop again
         ,(wasm-unless-ok (wasm-tag? 'l 1) '(br done))
         (i64.store ,wasm-more-base (i32.shl n (i 3)) (i64.load 0 (i32.sub ,(wasm-address 'l) (i 1))))
         (set l (i64.load 7 ,(wasm-address 'l)))
         (set n (i32.add n (i 1)))
         (br again)))
       (global.set argc n)
       (return_call $enter sp hp f))

     ;; ---- Numbers
     ($product-overflows ((a L) (b L)) "i" ()           ; of 64 bits
       (if (i64.eqz a) ((return (i 0))))
       (if (i64.eq a (l -1)) ((return (i64.eq b (l (raw #x80000000 0))))))
       (return (i64.ne (i64.div_s (i64.mul a b) a) b)))
     ;; --level small: the arm of + - * / and of = < > <= >= for operands that are no two fixnums, once instead of at every use.
     ,@(map (lambda (name op) (wasm-slow-arithmetic name op))
            '($slow-add $slow-subtract $slow-multiply $slow-divide) '(f64.add f64.sub f64.mul f64.div))
     ,@(map (lambda (name op) (wasm-slow-comparison name op))
            '($slow-equal $slow-less $slow-greater $slow-not-greater $slow-not-less) '(f64.eq f64.lt f64.gt f64.le f64.ge))

     ;; ---- Objects
     (procedure (make-vector n fill) ((v L) (from i))
       ,(wasm-unless-ok (wasm-count-ok? 'n) (wasm-trap 'make-vector 'n 'fill))
       ,(wasm-check-fits 'n)
       ,(wasm-allocate-object 'v (wasm-address 'n) (wasm-header 2 (wasm-unfix 'n)))
       (set from (i32.add ,(wasm-address 'v) (i 6)))
       ,(wasm-fill-words 'from 'hp 'fill)
       ,(wasm-return-word 'v))
     (procedure (%make-record type n) ((r L) (from i))
       ,(wasm-unless-ok (wasm-count-ok? 'n) (wasm-trap '%make-record 'type 'n))
       ,(wasm-check-fits '(i64.add n (l 8)))
       ,(wasm-allocate-object 'r `(i32.add ,(wasm-address 'n) (i 8)) (wasm-header 3 `(i64.add ,(wasm-unfix 'n) (l 1))))
       ,(wasm-set-field 'r 1 'type)
       (set from (i32.add ,(wasm-address 'r) (i 14)))
       ,(wasm-fill-words 'from 'hp '(l 5))
       ,(wasm-return-word 'r))
     (procedure (make-f64vector n x) ((v L) (from i))
       ,(wasm-unless-ok (wasm-both (wasm-count-ok? 'n) (wasm-flonum-tree? 'x)) (wasm-trap 'make-f64vector 'n 'x))
       ,(wasm-check-fits 'n)
       ,(wasm-allocate-object 'v (wasm-address 'n) (wasm-header 20 (wasm-unfix 'n)))
       (set from (i32.add ,(wasm-address 'v) (i 6)))
       ,(wasm-fill-words 'from 'hp `(i64.reinterpret_f64 ,(wasm-flonum-value 'x)))
       ,(wasm-return-word 'v))
     ,@(map (lambda (name)                                 ; a large integer: digits of 60 bits, all 0
              `(procedure (,name n) ((x L) (from i))
                 ,(wasm-unless-ok (wasm-count-ok? 'n) (wasm-trap name 'n '(l 5)))
                 ,(wasm-check-fits 'n)
                 ,(wasm-allocate-object 'x (wasm-address 'n) (wasm-header 18 (wasm-unfix 'n)))
                 (memory.fill (i32.add ,(wasm-address 'x) (i 6)) (i 0) ,(wasm-address 'n))
                 ,(wasm-return-word 'x)))
            '(%make-digits %new-digits))
     ;; Texts of R7RS, records with a string, of no more than 1024 bytes: see runtime/c/system.c
     (procedure (%short-subtext s range type) ((bytes i) (new L) (from i))
       ,(wasm-space-for '(i 1064))
       (set bytes (i32.and ,(wasm-address (wasm-unfix 'range)) (i 2047)))
       (set from (i32.add ,(wasm-string-start 's) (i32.wrap_i64 (i64.shr_u range (l 14)))))
       ,(wasm-put-string-object 'new 'bytes)
       (memory.copy ,(wasm-string-start 'new) from bytes)
       (return_call $text sp hp type new))
     (procedure (%short-append s t type) ((first i) (second i) (new L))
       ,(wasm-space-for '(i 1064))
       (set first ,(wasm-address (wasm-count-of 's))) (set second ,(wasm-address (wasm-count-of 't)))
       ,(wasm-put-string-object 'new '(i32.add first second))
       (memory.copy ,(wasm-string-start 'new) ,(wasm-string-start 's) first)
       (memory.copy (i32.add ,(wasm-string-start 'new) first) ,(wasm-string-start 't) second)
       (return_call $text sp hp type new))
     ($text ((sp i) (hp i) (type L) (string L)) "" ((x L))
       (i64.store 0 hp ,(wasm-header 3 '(l 2))) (i64.store 8 hp type) (i64.store 16 hp string)
       (set x ,(wasm-object-at 'hp)) (set hp (i32.add hp (i 24)))
       ,(wasm-return-word 'x))
     ;; The high word of a product, and a quotient of two words by one that fits in a word; without signs. Few programs need many of the latter.
     ($wide-quotient ((low L) (high L) (d L)) "L" ((n i) (carry L))
       (loop again
         (set carry (i64.shr_u high (l 63)))
         (set high (i64.or (i64.shl high (l 1)) (i64.shr_u low (l 63))))
         (set low (i64.shl low (l 1)))
         (if (i32.or (i32.wrap_i64 carry) (i64.ge_u high d)) ((set high (i64.sub high d)) (set low (i64.or low (l 1)))))
         (set n (i32.add n (i 1)))
         (if (i32.lt_u n (i 64)) ((br again))))
       (return low))
     (procedure (make-string n byte) ((s L) (bytes i))
       ,(wasm-unless-ok (wasm-both (wasm-count-ok? 'n) (wasm-tag? 'byte 0) `(i64.le_u byte (l ,(* 8 255)))) (wasm-trap 'make-string 'n 'byte))
       ,(wasm-check-fits (wasm-unfix 'n))
       (set bytes ,(wasm-address (wasm-unfix 'n)))
       ,(wasm-allocate-string 's 'bytes)
       (memory.fill ,(wasm-string-start 's) ,(wasm-address (wasm-unfix 'byte)) bytes)
       ,(wasm-return-word 's))
     (procedure (substring s start end) ((new L) (bytes i))
       ,(wasm-unless-ok (wasm-kind? 's 16) (wasm-trap 'substring 's '(l 5)))
       ,(wasm-unless-ok (wasm-range-ok? 's 'start 'end)
          '(i64.store 0 hp end) '(i64.store 8 hp (l #x25))
          '(i64.store 16 hp start) '(i64.store 24 hp (i64.extend_i32_u (i32.or hp (i 1))))
          '(set hp (i32.add hp (i 32)))
          (wasm-trap 'substring 's '(i64.extend_i32_u (i32.sub hp (i 15)))))
       (set bytes ,(wasm-address (wasm-unfix '(i64.sub end start))))
       ,(wasm-allocate-string 'new 'bytes)
       (memory.copy ,(wasm-string-start 'new) (i32.add ,(wasm-string-start 's) ,(wasm-address (wasm-unfix 'start))) bytes)
       ,(wasm-return-word 'new))
     (procedure (%string-append s t) ((new L) (first i) (bytes i))
       ,(wasm-unless-ok (wasm-kind? 's 16) (wasm-trap 'string-append 's '(l 5)))
       ,(wasm-unless-ok (wasm-kind? 't 16) (wasm-trap 'string-append 't '(l 5)))
       (set first ,(wasm-address (wasm-count-of 's)))
       ,(wasm-check-fits `(i64.add ,(wasm-count-of 's) ,(wasm-count-of 't)))
       (set bytes (i32.add first ,(wasm-address (wasm-count-of 't))))
       ,(wasm-allocate-string 'new 'bytes)
       (memory.copy ,(wasm-string-start 'new) ,(wasm-string-start 's) first)
       (memory.copy (i32.add ,(wasm-string-start 'new) first) ,(wasm-string-start 't) (i32.sub bytes first))
       ,(wasm-return-word 'new))

     ;; ---- Symbols. The table has open addressing; %find-symbol is in lib/low.scm.
     ($symbol-place ((name i) (bytes i) (hash L)) "i" ()
       (return (i32.wrap_i64 (call %find-symbol (i64.extend_i32_u (global.get table)) (i64.extend_i32_u (i32.sub (global.get slots) (i 1)))
                                   (i64.extend_i32_u name) (i64.extend_i32_u bytes) hash))))
     ($insert-symbol ((s L)) "" ((old i) (end i) (x L))
       (if (i32.gt_u (i32.shl (global.get known-symbols) (i 1)) (global.get slots))
           ((set old (global.get table))
            (set end (i32.add old (i32.shl (global.get slots) (i 3))))
            (global.set slots (i32.shl (global.get slots) (i 1)))
            (global.set known-symbols (i 0))
            (global.set table (call $place (i32.shl (global.get slots) (i 3))))
            (block done (loop again
              (if (i32.ge_u old end) ((br done)))
              (set x (i64.load 0 old))
              (if (i64.ne x (l 0)) ((call $insert-symbol x)))
              (set old (i32.add old (i 8)))
              (br again)))))
       (global.set known-symbols (i32.add (global.get known-symbols) (i 1)))
       (i64.store 0 (call $symbol-place ,(wasm-string-start (wasm-field-of 's 2)) ,(wasm-address (wasm-count-of (wasm-field-of 's 2))) ,(wasm-unfix (wasm-field-of 's 3))) s)
       (return))
;; The hashes of the symbols in the module are 0: they do not compress, and computing them takes no time to speak of.
     ($adopt-symbol ((s L)) "" ()
       ,(wasm-set-field 's 3 (wasm-fix `(call %hash-bytes (i64.extend_i32_u ,(wasm-string-start (wasm-field-of 's 2))) ,(wasm-count-of (wasm-field-of 's 2)))))
       (call $insert-symbol s)
       (return))
     ($new-symbol ((p i) (name L) (hash L)) "L" ()
       (i64.store 0 p (l ,(+ (* 65536 3) (* 256 4) 13)))
       (i64.store 8 p (l #x55)) (i64.store 16 p name) (i64.store 24 p hash)
       (return ,(wasm-object-at 'p)))
     ;; The symbol whose name is these bytes. A new one never moves, so that nothing but its value matters to the collector.
     ($intern ((from i) (bytes i)) "L" ((hash L) (s L) (p i))
       (set hash (call %hash-bytes (i64.extend_i32_u from) (i64.extend_i32_u bytes)))
       (set s (i64.load 0 (call $symbol-place from bytes hash)))
       (if (i64.eqz s)
           ((set p (call $place (i32.add ,(wasm-padded 'bytes) (i 40))))
            (i64.store 32 p ,(wasm-header 16 '(i64.extend_i32_u bytes)))
            (memory.copy (i32.add p (i 40)) from bytes)
            (set s (call $new-symbol p ,(wasm-object-at '(i32.add p (i 32))) ,(wasm-fix 'hash)))
            (call $insert-symbol s)))
       (return s))
     (procedure (string->symbol s) ()
       ,(wasm-unless-ok (wasm-kind? 's 16) (wasm-trap 'string->symbol 's '(l 5)))
       ,(wasm-return-word `(call $intern ,(wasm-string-start 's) ,(wasm-address (wasm-count-of 's)))))
     (procedure (%interned-symbol s) ((hash L) (found L))
       ,(wasm-unless-ok (wasm-kind? 's 16) (wasm-trap '%interned-symbol 's '(l 5)))
       (set hash (call %hash-bytes (i64.extend_i32_u ,(wasm-string-start 's)) ,(wasm-count-of 's)))
       (set found (i64.load 0 (call $symbol-place ,(wasm-string-start 's) ,(wasm-address (wasm-count-of 's)) hash)))
       (if (i64.eqz found) (,(wasm-return-word '(l #x05))))
       ,(wasm-return-word 'found))
     (procedure (%substring->symbol s start end) ()
       ,(wasm-unless-ok (wasm-range-ok? 's 'start 'end) (wasm-trap '%substring->symbol 's 'start))
       ,(wasm-return-word `(call $intern (i32.add ,(wasm-string-start 's) ,(wasm-address (wasm-unfix 'start))) ,(wasm-address (wasm-unfix '(i64.sub end start))))))
     (procedure (make-symbol s) ((new L))
       ,(wasm-unless-ok (wasm-kind? 's 16) (wasm-trap 'make-symbol 's '(l 5)))
       ,(wasm-space-for '(i 32))
       (set new (call $new-symbol hp s ,(wasm-fix `(call %hash-bytes (i64.extend_i32_u ,(wasm-string-start 's)) ,(wasm-count-of 's)))))
       (set hp (i32.add hp (i 32)))
       ,(wasm-return-word 'new))

     ;; ---- Continuations
     ($capture ((sp i)) "L" ((k L))                        ; its word. The stack is then at `high' - 24
       (set k (i64.extend_i32_u (i32.sub sp (i 14))))
       (i64.store 0 (i32.sub sp (i 16)) ,(wasm-header 5 '(i64.extend_i32_u (i32.add (i32.shr_u (i32.sub (global.get high) sp) (i 3)) (i 1)))))
       (i64.store 0 (i32.sub sp (i 8)) (global.get dynamic))
       (global.set high (i32.sub sp (i 16)))
       (set sp (global.get high))
       ,(wasm-push-frame '$underflow 'k '(l 0))
       (return k))
     (segment $underflow ((image i) (end i) (from i) (to i) (bytes i))
       (set image (i32.add ,(wasm-address (wasm-saved 1)) (i 14)))
       (set end (i32.add image (i32.shl (i32.sub ,(wasm-address (wasm-count-of (wasm-saved 1))) (i 1)) (i 3))))
       (set from (i32.add image ,(wasm-address (wasm-saved 2))))
       (set to (i32.add from (i 8)))
       (if (i32.ne from image)
           ((set to (i32.add from (select (i32.sub from image) (i 256) (i32.lt_u (i32.sub from image) (i 256)))))
            (if (i32.gt_u to end) ((set to end)))))
       (block done (loop again                              ; whole frames
         (if (i32.ge_u to end) ((br done)))
         (if ,(wasm-tag? '(i64.load 0 to) 4) ((br done)))
         (set to (i32.add to (i 8)))
         (br again)))
       (if (i32.lt_u to end) ((if (i64.eq (i64.load 0 to) (code $underflow)) ((set to end)))))
       (set bytes (i32.sub to from))
       ,(wasm-space-for 'bytes)
       (if (i32.lt_u to end) ((i64.store 16 sp (i64.extend_i32_u (i32.sub to image)))) (,(wasm-pop-frame 2)))
       (set sp (i32.sub sp bytes))
       (memory.copy sp from bytes)
       ,(wasm-return-word 'x))
     (procedure (call/cc f) () (return_call (procedure %call/cc-or) sp hp self f (l 5)))
     (procedure (%call/cc-or f otherwise) ((k L) (procedure L))
       ,(wasm-space-for '(i 0))
       (set k (call $capture sp))
       (set sp (i32.sub (global.get high) (i 24)))
       (global.set open-end (i64.add (global.get open-end) (l 65536)))
       (i64.store 0 hp ,(wasm-header (closure-kind 1) '(l 4)))
       (set procedure ,(wasm-object-at 'hp))
       (i64.store 8 hp (entry $continue)) (i64.store 16 hp k) (i64.store 24 hp ,(if (js-bridged?) (js-this-callback) '(l 0))) (i64.store 32 hp otherwise)
       (set hp (i32.add hp (i 40)))
       (return_call $call-1 sp hp f procedure))
     ($call-1 ((sp i) (hp i) (f L) (x L)) "" ()
       (i64.store ,wasm-more-base (i 0) x) (global.set argc (i 1))
       (return_call $call-other sp hp f))
     ($install ((k L)) "i" ((sp i))                        ; the stack from which one returns into k
       (set sp (global.get high))
       ,(wasm-push-frame '$underflow 'k '(l 0))
       (global.set dynamic ,(wasm-field-of 'k 1))
       (return sp))
     (procedure (continue x) ()
       ,@(if (not (js-bridged?)) '() (js-no-continuing 'self))  ; one made outside this callback: its stack would replace ours
       (if ,(wasm-both `(i64.ne ,(wasm-field-of 'self 4) (l 5)) `(i64.ne (global.get dynamic) ,(wasm-field-of (wasm-field-of 'self 2) 1)) `(i32.eqz (call $only-bindings (global.get dynamic) ,(wasm-field-of (wasm-field-of 'self 2) 1))))
           ((i64.store ,wasm-more-base (i 0) x) (global.set argc (i 1))
            (return_call $otherwise sp hp self (call $rest-list sp hp (i 0)))))
       (set sp (call $install ,(wasm-field-of 'self 2))) ,(wasm-return-word 'x))

     ;; ---- Threads, as in runtime/c/scheduler.c, but there is only one processor, and nobody else to wait for
     ($quotient-real ((x D) (y D) (u D) (v D)) "D" ((r D))  ; of (x + yi) / (u + vi)
       (if (f64.ge (f64.abs u) (f64.abs v))
           ((set r (f64.div v u)) (return (f64.div (f64.add x (f64.mul y r)) (f64.add u (f64.mul v r))))))
       (set r (f64.div u v))
       (return (f64.div (f64.add (f64.mul x r) y) (f64.add v (f64.mul u r)))))
     ($magnitude ((x D) (y D)) "D" ((q D))
       (set x (f64.abs x)) (set y (f64.abs y))
       (if (f64.lt x y) ((set q x) (set x y) (set y q)))   ; x is the larger one
       (set q (f64.div (d 1.) (d 0.)))
       (if (i32.or (f64.eq x q) (f64.eq y q)) ((return q)))
       (if (f64.eq x (d 0.)) ((return y)))                 ; 0, or a nan
       (set q (f64.div y x))
       (return (f64.mul x (f64.sqrt (f64.add (d 1.) (f64.mul q q))))))
     ($now () "L" () (drop (call clock_time_get (i 1) (l 1) (i 24))) (return (i64.load 0 (i 24))))
     ($let-go ((n i)) "" ()                                ; a test may have failed in vain meanwhile
       (global.set leaving (i32.sub (global.get leaving) n))
       (if (i32.eq (global.get leaving) (i 1)) ((global.set leaving (i 0)) ,wasm-alarm))
       (return))
     ;; Tables. First: at least so many bytes more, all zero, and the entries in order from 0 on.
     ,@(js-runtime-functions)
     ($enlarge ((t i) (more i)) "" ((old i) (bytes i) (new i) (first i))
       (set old (i32.load 0 t)) (set bytes (i32.load 4 t)) (set first (i32.shl (i32.load 8 t) (i 3)))
       (set new (call $place (i32.add (i32.shl bytes (i 1)) more)))
       (memory.copy new (i32.add old first) (i32.sub bytes first))
       (memory.copy (i32.add new (i32.sub bytes first)) old first)
       (i32.store 0 t new) (i32.store 4 t (i32.add (i32.shl bytes (i 1)) more)) (i32.store 8 t (i 0))
       (return))
     ($add ((t i) (x L)) "" ((bytes i) (n i))               ; to a ring
       (set n (i32.load 12 t))
       (if (i32.eq (i32.shl n (i 3)) (i32.load 4 t)) ((call $enlarge t (i 0))))
       (set bytes (i32.load 4 t))
       (if (i32.eqz bytes) ((call $enlarge t (i 512)) (set bytes (i 512))))
       (i64.store 0 (i32.add (i32.load 0 t) (i32.and (i32.shl (i32.add (i32.load 8 t) n) (i 3)) (i32.sub bytes (i 1)))) x)
       (i32.store 12 t (i32.add n (i 1)))
       (return))
     ($take ((t i)) "L" ((p i) (x L))                       ; from a ring that is not empty
       (set p (i32.add (i32.load 0 t) (i32.shl (i32.load 8 t) (i 3))))
       (set x (i64.load 0 p))
       (i64.store 0 p (l 0))
       (i32.store 8 t (i32.and (i32.add (i32.load 8 t) (i 1)) (i32.sub (i32.shr_u (i32.load 4 t) (i 3)) (i 1))))
       (i32.store 12 t (i32.sub (i32.load 12 t) (i 1)))
       (return x))
     ($put ((t i) (i i) (key L) (thread L)) "" ((n i) (p i)) ; in a table of pairs, as entry i
       (set n (i32.load 12 t))
       (if (i32.eq (i32.shl n (i 4)) (i32.load 4 t)) ((call $enlarge t (i 512))))
       (set p (i32.add (i32.load 0 t) (i32.shl i (i 4))))
       (memory.copy (i32.add p (i 16)) p (i32.shl (i32.sub n i) (i 4)))
       (i64.store 0 p key) (i64.store 8 p thread)
       (i32.store 12 t (i32.add n (i 1)))
       (return))
     ($remove ((t i) (i i)) "" ((n i) (p i))
       (set n (i32.sub (i32.load 12 t) (i 1)))
       (set p (i32.add (i32.load 0 t) (i32.shl i (i 4))))
       (memory.copy p (i32.add p (i 16)) (i32.shl (i32.sub n i) (i 4)))
       (memory.fill (i32.add (i32.load 0 t) (i32.shl n (i 4))) (i 0) (i 16))
       (i32.store 12 t n)
       (return))
     ($find ((t i) (thread L)) "i" ((i i))                 ; the number of its entry, or -1
       (set i (i32.load 12 t))
       (block done (loop again
         (set i (i32.sub i (i 1)))
         (if (i32.lt_s i (i 0)) ((br done)))
         (if (i64.eq (i64.load 8 (i32.add (i32.load 0 t) (i32.shl i (i 4)))) thread) ((br done)))
         (br again)))
       (return i))
     ($forget ((t i) (thread L)) "i" ((i i))               ; was it there?
       (set i (call $find t thread))
       (if (i32.lt_s i (i 0)) ((return (i 0))))
       (call $remove t i)
       (return (i 1)))

     ($ready ((t L)) "" ()
       (call $add (choose i ,(wasm-closure-word? (wasm-field-of 't wasm-thread-resume-field)) (i ,wasm-others) (i ,wasm-woken)) t)
       (if (choose i (global.get alarms) (global.get ranked) (i 1)) (,wasm-alarm))
       (return))
     (procedure (%ready! t) () (call $ready t) ,(wasm-return-word '(l #x35)))
     ($sleep ((t L) (until L)) "" ((low i) (high i) (middle i))        ; who comes first of several that wake at the same time, wakes first
       (set high ,(wasm-table-count-of wasm-sleepers))
       (block done (loop again
         (if (i32.ge_u low high) ((br done)))
         (set middle (i32.shr_u (i32.add low high) (i 1)))
         (if (i64.le_s (i64.load 0 (i32.add ,(wasm-table-place wasm-sleepers) (i32.shl middle (i 4)))) until) ((set high middle)) ((set low (i32.add middle (i 1)))))
         (br again)))
       (call $put (i ,wasm-sleepers) low until t)
       (if (i32.eqz (global.get alarms)) (,wasm-alarm))
       (return))
     (procedure (%sleep-until t until) () (call $sleep t until) ,(wasm-return-word '(l #x35)))
     (procedure (%cancel-sleep t) () ,(wasm-return-word `(select (l #x15) (l #x05) (call $forget (i ,wasm-sleepers) t))))
     (procedure (%wait-for-fd fd write? t until) ()
       ,(wasm-unless-ok (wasm-tag? 'fd 0) (wasm-trap '%wait-for-fd 'fd 'write?))
       (if (i64.lt_s fd (l 0)) (,(wasm-return-word '(l 5))))
       (call $put (i ,wasm-waiters) ,(wasm-table-count-of wasm-waiters) (i64.add (i64.shl fd (l 1)) (select (l 0) (l 8) (i32.or (i64.eq write? (l 5)) (i64.eqz write?)))) t)
       (if (i64.ne until (l 5)) ((call $sleep t until)))
       ,(wasm-return-word '(l #x15)))
     (procedure (%cancel-wait-for-fd fd t) ()
       (if (i32.eqz (call $forget (i ,wasm-waiters) t)) (,(wasm-return-word '(l 5))))
       (drop (call $forget (i ,wasm-sleepers) t))
       ,(wasm-return-word '(l #x15)))
     ($wake-file ((key L)) "" ((i i) (p i) (t L))          ; all who wait for this
       (block done (loop again
         (if (i32.ge_u i ,(wasm-table-count-of wasm-waiters)) ((br done)))
         (set p (i32.add ,(wasm-table-place wasm-waiters) (i32.shl i (i 4))))
         (if (i64.eq (i64.load 0 p) key)
             ((set t (i64.load 8 p))
              (call $remove (i ,wasm-waiters) i)
              (drop (call $forget (i ,wasm-sleepers) t))
              (call $ready t))
             ((set i (i32.add i (i 1)))))
         (br again)))
       (return))
     ($wake-sleepers () "" ((now L) (n i) (p i) (t L))
       (if (i32.eqz ,(wasm-table-count-of wasm-sleepers)) ((return)))
       (set now ,(wasm-fix '(call $now)))
       (block done (loop again
         (set n ,(wasm-table-count-of wasm-sleepers))
         (if (i32.eqz n) ((br done)))
         (set p (i32.add ,(wasm-table-place wasm-sleepers) (i32.shl (i32.sub n (i 1)) (i 4))))
         (if (i64.gt_s (i64.load 0 p) now) ((br done)))
         (set t (i64.load 8 p))
         (call $remove (i ,wasm-sleepers) (i32.sub n (i 1)))
         (if (call $forget (i ,wasm-waiters) t) (,(wasm-set-field 't wasm-thread-waits-field '(l 5))))       ; its time is over
         (call $ready t)
         (br again)))
       (return))
     ;; Wait until a file is ready, for so many nanoseconds at most; -1: no limit
     ($poll ((time L)) "" ((n i) (i i) (p i) (events i) (key L))
       (set n ,(wasm-table-count-of wasm-waiters))
       (if (i32.lt_u ,(wasm-table-bytes wasm-subscriptions) (i32.mul (i32.add n (i 1)) (i 80))) ((call $enlarge (i ,wasm-subscriptions) (i32.mul (i32.add n (i 16)) (i 80)))))
       (set p ,(wasm-table-place wasm-subscriptions))
       (memory.fill p (i 0) (i32.mul (i32.add n (i 1)) (i 48)))
       (block done (loop again
         (if (i32.ge_u i n) ((br done)))
         (set key (i64.load 0 (i32.add ,(wasm-table-place wasm-waiters) (i32.shl i (i 4)))))
         (i64.store 0 p key)
         (i32.store8 8 p (i32.add (i 1) (i32.and (i32.shr_u (i32.wrap_i64 key) (i 3)) (i 1))))
         (i32.store 16 p (i32.wrap_i64 (i64.shr_u key (l 4))))
         (set p (i32.add p (i 48))) (set i (i32.add i (i 1)))
         (br again)))
       (if (i64.ge_s time (l 0))
           ((i32.store 16 p (i 1)) (i64.store 24 p time) (i64.store 32 p (l 1000))        ; tag 0: the clock; 1: the one that $now asks
            (set p (i32.add p (i 48))) (set n (i32.add n (i 1)))))
       (set events p)
       (i32.store 0 (i 32) (i 0))
       (set i (call poll_oneoff ,(wasm-table-place wasm-subscriptions) events n (i 32)))
       (if i ((global.set wish (i32.eq i (i 6))) (return)))              ; EAGAIN: from our own loader
       (set n (i32.load 0 (i 32))) (set i (i 0))
       (block done (loop again
         (if (i32.ge_u i n) ((br done)))
         (set p (i32.add events (i32.shl i (i 5))))
         (if (i32.load8_u 10 p) ((call $wake-file (i64.load 0 p))))
         (set i (i32.add i (i 1)))
         (br again)))
       (return))
     ($look-around () "" ()
       (call $wake-sleepers)
       (if ,(wasm-table-count-of wasm-waiters) ((call $poll (l 0))))
       (return))

     ;; Those that have been woken go first, but not always, if others are ready.
     ($pick () "L" ()                                      ; the next thread, or 0
       (if (global.get ranked) ((return (call $pick-ranked))))
       (if ,(wasm-table-count-of wasm-woken)
           ((if (i32.eqz ,(wasm-table-count-of wasm-others)) ((return (call $take (i ,wasm-woken)))))
            (global.set turns (i32.add (global.get turns) (i 1)))
            (if (i32.and (global.get turns) (i 63)) ((return (call $take (i ,wasm-woken))))))
           ((if (i32.eqz ,(wasm-table-count-of wasm-others)) ((return (l 0))))))
       (return (call $take (i ,wasm-others))))
     ($gives-way? ((time L)) "i" ((t L))                   ; shall the current thread, after so long a turn, let another one run?
       (if (global.get ranked)
           ((set t (call $highest))
            (if (i64.eqz t) ((return (i 0))))
            (if (f64.gt (call $rank t) (call $rank (global.get thread))) ((return (i 1))))
            (return (i32.and (f64.eq (call $rank t) (call $rank (global.get thread))) (i64.ge_s time (l ,wasm-slice))))))
       (if ,(wasm-table-count-of wasm-woken) ((return (i 1))))
       (return (i32.and (i32.ne ,(wasm-table-count-of wasm-others) (i 0)) (i64.ge_s time (l ,wasm-slice)))))

     ;; Priorities: see lib/priorities.scm. Few programs have them, so we look through the queues.
     ($number ((x L)) "D" () (if (i64.eq x (l 5)) ((return (d 0.)))) (return ,(wasm-number-value 'x)))
     ($rank ((t L)) "D" ((self L))
       (set self ,(wasm-field-of 't wasm-thread-more-field))
       (if (i64.eq self (l 5)) ((return (d 0.))))
       (return (call $number ,(wasm-field-of 'self wasm-self-rank-field))))
     ($best-in ((t i)) "i" ((p i) (best i) (i i) (rank D) (highest D))        ; the place of the first one with the highest rank in a ring, or 0
       (block done (loop again
         (if (i32.ge_u i (i32.load 12 t)) ((br done)))
         (set p (i32.add (i32.load 0 t) (i32.and (i32.shl (i32.add (i32.load 8 t) i) (i 3)) (i32.sub (i32.load 4 t) (i 1)))))
         (set rank (call $rank (i64.load 0 p)))
         (if (choose i best (f64.gt rank highest) (i 1)) ((set best p) (set highest rank)))
         (set i (i32.add i (i 1)))
         (br again)))
       (return best))
     ($best-ring () "i" ((a i) (b i))                      ; the ring with the best one, or 0
       (set a (call $best-in (i ,wasm-woken))) (set b (call $best-in (i ,wasm-others)))
       (if (i32.eqz a) ((return (choose i b (i ,wasm-others) (i 0)))))
       (if (i32.eqz b) ((return (i ,wasm-woken))))
       ;; Among equals those that were woken go first, but not always, as in $pick: else two that wake each other all the time keep all others waiting.
       (if (f64.eq (call $rank (i64.load 0 b)) (call $rank (i64.load 0 a)))
           ((return (choose i (i32.and (global.get turns) (i 63)) (i ,wasm-woken) (i ,wasm-others)))))
       (return (choose i (f64.gt (call $rank (i64.load 0 b)) (call $rank (i64.load 0 a))) (i ,wasm-others) (i ,wasm-woken))))
     ($highest () "L" ((ring i))
       (set ring (call $best-ring))
       (if (i32.eqz ring) ((return (l 0))))
       (return (i64.load 0 (call $best-in ring))))
     ($pick-ranked () "L" ((ring i) (t L) (x L) (turns-left i))           ; the ring turns once, without it
       (global.set turns (i32.add (global.get turns) (i 1)))
       (set ring (call $best-ring))
       (if (i32.eqz ring) ((return (l 0))))
       (set t (i64.load 0 (call $best-in ring)))
       (set turns-left (i32.load 12 ring))
       (block done (loop again
         (if (i32.eqz turns-left) ((br done)))
         (set turns-left (i32.sub turns-left (i 1)))
         (set x (call $take ring))
         (if (i64.ne x t) ((call $add ring x)))
         (br again)))
       (return t))
     (procedure (%rank! t) ((self L) (l L) (state L) (w L) (back i) (rank L))
       (global.set ranked (i 1))
       (set self ,(wasm-field-of 't wasm-thread-more-field))
       (set rank ,(wasm-field-of 'self wasm-self-base-field))
       (set l ,(wasm-field-of 'self wasm-self-lent-field))
       (block done (loop again
         ,(wasm-unless-ok (wasm-tag? 'l 1) '(br done))
         (set state ,(wasm-field-of '(i64.add (i64.load 0 (i32.sub (i32.wrap_i64 l) (i 1))) (l 0)) wasm-mutex-state-field))
         (if ,(wasm-both (wasm-tag? 'state 1) '(i64.eq (i64.load 0 (i32.sub (i32.wrap_i64 state) (i 1))) t))
             ((set state (i64.load 7 (i32.wrap_i64 state)))       ; the queue: (front . back)
              (set back (i 0))
              (loop both
                (set w (choose L back (i64.load 7 (i32.wrap_i64 state)) (i64.load 0 (i32.sub (i32.wrap_i64 state) (i 1)))))
                (block end (loop next
                  ,(wasm-unless-ok (wasm-tag? 'w 1) '(br end))
                  (set self (i64.load 0 (i32.sub (i32.wrap_i64 w) (i 1))))
                  (if (f64.gt (call $rank self) (call $number rank)) ((set rank ,(wasm-field-of (wasm-field-of 'self wasm-thread-more-field) wasm-self-rank-field))))
                  (set w (i64.load 7 (i32.wrap_i64 w)))
                  (br next)))
                (set back (i32.add back (i 1)))
                (if (i32.eq back (i 1)) ((br both))))))
         (set l (i64.load 7 (i32.wrap_i64 l)))
         (br again)))
       (set self ,(wasm-field-of 't wasm-thread-more-field))
       (if (f64.eq (call $number rank) (call $number ,(wasm-field-of 'self wasm-self-rank-field))) (,(wasm-return-word '(l 5))))
       ,(wasm-set-field 'self wasm-self-rank-field 'rank)
       ,wasm-alarm
       ,(wasm-return-word '(l #x15)))

     ($save-thread ((sp i)) "" ((k L))                     ; its stack is `high' - 24 then
       (set k (call $capture sp))
       (global.set open-end (i64.add (global.get open-end) (l 65536)))
       ,(wasm-set-field '(global.get thread) wasm-thread-resume-field 'k)
       (return))
     (procedure (%suspend f) ()                            ; f must not be interrupted before it has shown the thread to others
       ,(wasm-space-for '(i 0))
       ,(wasm-unless-ok (wasm-closure-word? 'f) (wasm-trap 'call 'f '(l 5)))
       ,@(if (not (js-bridged?)) '() (append (js-no-waiting) (wasm-lets-go)))
       (call $save-thread sp)
       (set sp (i32.sub (global.get high) (i 24)))
       (global.set leaving (i 256))
       ,(wasm-push-frame '$stay)
       (return_call $call-1 sp hp f (global.get thread)))
     (segment $stay ()                                     ; f has returned, so we go on
       ,(wasm-pop-frame 0)
       ,(wasm-set-field '(global.get thread) wasm-thread-resume-field '(l 5))
       (call $let-go (i 256))
       ,(wasm-return-word 'x))
     (procedure (%yield) ()
       ,(wasm-space-for '(i 0))
       (if (i64.eq (global.get thread) (l 5)) (,(wasm-return-word '(l #x35))))
       ,@(if (not (js-bridged?)) '() `((if (i32.or (global.get depth) (global.get inside)) (,(wasm-return-word '(l #x35))))))
       (if (i64.eq (global.get gambit-beat) (l 5)) ((call $look-around)))
       (if (i32.eqz (i32.or ,(wasm-table-count-of wasm-woken) ,(wasm-table-count-of wasm-others))) (,(wasm-return-word '(l #x35))))
       (call $save-thread sp)
       (call $add (i ,wasm-others) (global.get thread))
       (return_call $schedule hp))
     (procedure (%gambit-heartbeat! f) () (global.set gambit-beat f) ,(wasm-return-word '(l #x35)))
     (procedure (%gambit-beat) ()                          ; what the usual heartbeat does, for a program that calls it from its own
       ,(wasm-space-for '(i 0))
       (if (i64.eq (global.get thread) (l 5)) (,(wasm-return-word '(l #x35))))
       ,@(if (not (js-bridged?)) '() `((if (i32.or (global.get depth) (global.get inside)) (,(wasm-return-word '(l #x35))))))
       (call $look-around)
       (if (i32.eqz (i32.or ,(wasm-table-count-of wasm-woken) ,(wasm-table-count-of wasm-others))) (,(wasm-return-word '(l #x35))))
       (call $save-thread sp)
       (call $add (i ,wasm-others) (global.get thread))
       (return_call $schedule hp))
     (procedure (%poke t) () (if (i64.eq t (global.get thread)) (,wasm-alarm)) ,(wasm-return-word '(l #x35)))
     (procedure (%schedule) () ,@(if (not (js-bridged?)) '() (append (js-no-waiting) (wasm-lets-go))) (return_call $schedule hp))
     (segment $schedule-again () (return_call $schedule hp))          ; what a new thread returns to
     ,@(if (not (js-bridged?)) '()
           `(;; Has the program with JavaScript run so long that the event loop needs a turn, for a page to be painted, for input and timers?
             ;; $pause asks, which every thread reaches by what it allocates and by its loops.
             ;;
             ;; A turn lets a page draw, also a page that is half made. So what an event of the page starts runs as it would in JavaScript,
             ;; without a turn until it waits or ends: `held' is the thread that does so (5: none). The program's start does not: what it
             ;; asks for would not be answered before it is done. The turns that stay, and why:
             ;;  - a program that runs no event's handler, after wasm-breath: nothing is being made that somebody waits to see whole;
             ;;  - one that does, after `long-breath' (the loader says in a page how long; 0, as in node: none of this): else a long handler
             ;;    would leave a click unanswered and the page not drawn for as long as it takes;
             ;;  - when all threads wait, the program leaves anyway (see $schedule): then nobody holds anything.
             ;; Threads take their turns among themselves as before, and none of them lets the event loop have one while somebody holds.
             ($breath-due () "i" ((now L) (limit L))
               (set now (call $now))
               (if (i64.eqz (global.get breathed)) ((global.set breathed now)))
               (set limit (l ,wasm-breath))
               (if (i64.ne (global.get long-breath) (l 0))
                   ((if (i64.ne (global.get held) (l 5)) ((set limit (global.get long-breath))))))
               (return (i64.ge_s (i64.sub now (global.get breathed)) limit)))
             ;; After the turn. What thread-terminate! or thread-interrupt! asked of it meanwhile is done by $pause, which the return runs again.
             ($go-on ((hp i)) "" ((sp i) (t L) (resume L))
               (set t (global.get aside)) (global.set aside (l 5))
               (set resume ,(wasm-field-of 't wasm-thread-resume-field)) ,(wasm-set-field 't wasm-thread-resume-field '(l 5))
               (global.set thread t)
               (set sp (call $install resume))
               ,wasm-alarm
               ,(wasm-return-word '(l #x35)))))
     ($schedule ((hp i)) "" ((sp i) (t L) (resume L) (what L))         ; forget the stack, run another thread
       (set sp (global.get high))
       (if (i32.and (global.get leaving) (i 1)) (,wasm-alarm))
       (global.set leaving (i 0)) (global.set thread (l 5)) (global.set dynamic (l #x25)) (global.set since (l 0))
       ;; While we run, nothing else can happen in JavaScript: no promise is settled. So its loader can ask us to leave. Now is the time for it: nothing
       ;; is on the stack of the engine but _start, and all that we shall need is in globals. Then it calls _resume.
       (block found (loop again
         (if (global.get wish) ((global.set wish (i 0)) (global.set kept hp) (i32.store 0 (i ,wasm-left) (i 1)) (return)))
         ;; With a heartbeat of the program's own, sleepers and files are looked at only when no thread is ready, as in Gambit
         (if (i32.or (i64.eq (global.get gambit-beat) (l 5)) (i32.eqz (i32.or ,(wasm-table-count-of wasm-woken) ,(wasm-table-count-of wasm-others))))
             ((call $wake-sleepers)
              (global.set polls (i32.add (global.get polls) (i 1)))
              (if (i32.eqz (i32.and (global.get polls) (i 63))) ((if ,(wasm-table-count-of wasm-waiters) ((call $poll (l 0))))))))
         (set t (call $pick))
         (if (i64.ne t (l 0)) ((br found)))
         ,@(if (not (js-bridged?)) '() '((global.set held (l 5))))       ; all wait: see $breath-due
         (if (i32.eqz (i32.or ,(wasm-table-count-of wasm-sleepers) ,(wasm-table-count-of wasm-waiters)))
             (,(wasm-push-frame '$schedule-again)
              ,(wasm-trap 'deadlock '(l 5) '(l 5))))
         (set what (l -1))
         (if ,(wasm-table-count-of wasm-sleepers)
             ((set what (i64.sub ,(wasm-unfix `(i64.load 0 (i32.add ,(wasm-table-place wasm-sleepers) (i32.shl (i32.sub ,(wasm-table-count-of wasm-sleepers) (i 1)) (i 4))))) (call $now)))
              (if (i64.lt_s what (l 0)) ((set what (l 0))))))
         (call $poll what)
         (br again)))
       (set resume ,(wasm-field-of 't wasm-thread-resume-field)) ,(wasm-set-field 't wasm-thread-resume-field '(l 5))
       (set what ,(wasm-field-of 't wasm-thread-waits-field)) ,(wasm-set-field 't wasm-thread-waits-field '(l 5))
       (global.set thread t)
       (if ,(wasm-closure-word? (wasm-field-of 't wasm-thread-pending-field)) (,wasm-alarm))
       (if ,(wasm-closure-word? 'resume)
           (,(wasm-push-frame '$schedule-again)
            (global.set argc (i 0))
            (return_call $enter sp hp resume)))
       (set sp (call $install resume))
       ,(wasm-return-word '(select (l #x35) what (i64.eq what (l 5)))))

     ;; An exit: [code][dynamic state][level][otherwise][distance of the mark from the top of the stack][who made it]
     (segment $mark () ,(wasm-pop-frame 1) ,(wasm-return-word 'x))
     (procedure (%exit-to f otherwise) ((k L) (below i))
       ,(wasm-space-for '(i 80))
       ,(wasm-unless-ok (wasm-closure-word? 'f) (wasm-trap 'call 'f '(l 8)))
       (set below sp)
       (block done (loop again                              ; would another mark mean the same? Then a loop needs only one
         (if (i64.ne (i64.load 0 below) (code $underflow)) ((br done)))
         (set below (i32.add (i32.add ,(wasm-address '(i64.load 8 below)) (i 14)) ,(wasm-address '(i64.load 16 below))))
         (br again)))
       (if (i64.eq (i64.load 0 below) (code $mark))
           ((set k (i64.load 8 below))
            (if ,(wasm-both `(i64.eq ,(wasm-field-of 'k 2) (global.get dynamic)) `(i64.eq ,(wasm-field-of 'k 4) otherwise))
                ((return_call $call-1 sp hp f k)))))
       (i64.store 0 hp ,(wasm-header (closure-kind 1) '(l 6)))
       (set k ,(wasm-object-at 'hp))
       ,(wasm-push-frame '$mark 'k)
       (i64.store 8 hp (entry $leave)) (i64.store 16 hp (global.get dynamic)) (i64.store 24 hp (l 0)) (i64.store 32 hp otherwise)
       (i64.store 40 hp (i64.extend_i32_u (i32.sub (global.get high) sp)))
       (i64.store 48 hp (choose L ,(wasm-closure-word? 'self) (l 5) self))      ; self: who makes it, if that is known
       (set hp (i32.add hp (i 56)))
       (return_call $call-1 sp hp f k))
     ;; Where the stack is after cutting it above the mark of k, or 0 if there is none.
     ($cut ((sp i) (k L)) "i" ((p i) (end i) (object L) (image i))
       (set p (i32.sub (global.get high) ,(wasm-address (wasm-field-of 'k 5))))
       (if ,(wasm-both (if (js-bridged?) '(i32.eqz (global.get depth)) '(i 1)) '(i32.ge_u p sp) '(i64.eq (i64.load 0 p) (code $mark)) '(i64.eq (i64.load 8 p) k))
           ((return p)))        ; inside a callback we look at every frame, for where it began
       (set p sp) (set end (global.get high))
       (loop search
         (block done (loop again
           (if (i32.ge_u (i32.add p (i 8)) end) ((br done)))
           ,@(if (not (js-bridged?)) '() (js-staying))
           (if ,(wasm-both '(i64.eq (i64.load 0 p) (code $mark)) '(i64.eq (i64.load 8 p) k))
               ((if (i64.eqz object) ((return p)))
                (set sp (global.get high))
                ,(wasm-push-frame '$underflow 'object '(i64.extend_i32_u (i32.sub p image)))
                (return sp)))
           (set p (i32.add p (i 8)))
           (br again)))
         (set p (i32.sub end (i 24)))
         (if (i64.ne (i64.load 0 p) (code $underflow)) ((return (i 0))))
         (set object (i64.load 8 p))
         (set image (i32.add ,(wasm-address 'object) (i 14)))
         (set end (i32.add image (i32.shl (i32.sub ,(wasm-address (wasm-count-of 'object)) (i 1)) (i 3))))
         (set p (i32.add image ,(wasm-address '(i64.load 16 p))))
         (br search)))
     (procedure (leave x) ((to i))
       (if ,(wasm-both `(i64.ne ,(wasm-field-of 'self 4) (l 5)) `(i64.ne (global.get dynamic) ,(wasm-field-of 'self 2)) `(i32.eqz (call $only-bindings (global.get dynamic) ,(wasm-field-of 'self 2))))
           ((i64.store ,wasm-more-base (i 0) x) (global.set argc (i 1))
            (return_call $otherwise sp hp self (call $rest-list sp hp (i 0)))))
       (set to (call $cut sp self))
       (if (i32.eqz to) (,(wasm-trap 'exit-over 'self '(l 5))))
       ,@(if (not (js-bridged?)) '() (js-left 'to))
       (set sp to)
       (global.set dynamic ,(wasm-field-of 'self 2))
       ,(wasm-return-word 'x))
     (procedure (%call-at k f) ((to i))
       (if (i64.eq ,(wasm-field-of 'k 1) (entry $continue)) (,@(if (not (js-bridged?)) '() (js-no-continuing 'k)) (set to (call $install ,(wasm-field-of 'k 2))))
           ((set to (call $cut sp k))
            (if (i32.eqz to) (,(wasm-trap 'exit-over 'k '(l 5))))
            ,@(if (not (js-bridged?)) '() (js-left 'to))
            (global.set dynamic ,(wasm-field-of 'k 2))))
       (global.set argc (i 0))
       (return_call $call-other to hp f))

     ;; ---- The system
     ($error ((e i)) "L" ()                                ; 0, or a negative fixnum
       (if (i32.eqz e) ((return (l 0))))
       (return ,(wasm-fix `(i64.sub (l 0) (choose L (i32.gt_u e (i 76)) (l 22) (i64.load8_u 0 (i32.add ,(wasm-string-start `(constant ,wasm-linux-errors)) e)))))))
     ;; %read and %write. If the file is not ready, wait and start over: see $pause.
     ,@(map (lambda (name call output?)
              `(procedure (,name fd s start count) ((error i))
                 ,(wasm-unless-ok (wasm-both (wasm-tag? 'fd 0) (wasm-range-ok? 's 'start '(i64.add start count)) (wasm-tag? 'count 0)) (wasm-trap name 'fd 's))
                 (i32.store 0 (i 16) (i32.add ,(wasm-string-start 's) ,(wasm-address (wasm-unfix 'start))))
                 (i32.store 0 (i 20) ,(wasm-address (wasm-unfix 'count)))
                 (set error (call ,call ,(wasm-address (wasm-unfix 'fd)) (i 16) (i 1) (i 24)))
                 (if (i32.eq error (i 6)) ((start-over (i32.sub (i ,(- output? 1)) (i32.wrap_i64 (i64.shr_u fd (l 2)))))))
                 (if error (,(wasm-return-word '(call $error error))))
                 ,(wasm-return-word (wasm-fix `(i64.extend_i32_u (i32.load 0 (i 24)))))))
            '(%read %write) '(fd_read fd_write) '(0 -1))

     ;; A path for the system: returns the directory it is relative to, or a negative error number; where it is, and its length, at 40 and 44.
     ;; The host tells us the directories we may use: we know those that it calls "/" and ".".
     ($path ((s L)) "i" ((p i) (n i) (i i) (directory i))
       ,(wasm-unless-ok (wasm-kind? 's 16) '(return (i -22)))
       (set p ,(wasm-string-start 's)) (set n ,(wasm-address (wasm-count-of 's)))
       (if (i32.eqz n) ((return (i -2))))
       (block done (loop again
         (if (i32.ge_u i n) ((br done)))
         (if (i32.eqz (i32.load8_u 0 (i32.add p i))) ((return (i -22))))
         (set i (i32.add i (i 1)))
         (br again)))
       (if (i32.eqz (global.get here)) ((call $find-directories)))
       (set directory (global.get here))
       (block done (loop again
         (if (i32.ne (i32.load8_u 0 p) (i 47)) ((br done)))
         (set directory (global.get root))
         (if (i32.eq n (i 1)) ((i32.store8 0 (i 48) (i 46)) (set p (i 48)) (br done)))        ; "/" is "." there
         (set p (i32.add p (i 1))) (set n (i32.sub n (i 1)))
         (br again)))
       (i32.store 0 (i 40) p) (i32.store 0 (i 44) n)
       (return directory))
     ($find-directories () "" ((fd i) (n i) (first i))
       (global.set here (i 3)) (global.set root (i 1073741824))         ; there is no such file: an error
       (set fd (i 3))
       (block done (loop again
         (if (call fd_prestat_get fd (i 48)) ((br done)))
         (set n (i32.load 0 (i 52)))
         (if (i32.eq n (i 1))
             ((drop (call fd_prestat_dir_name fd (i 48) (i 1)))
              (set first (i32.load8_u 0 (i 48)))
              (if (i32.eq first (i 47)) ((global.set root fd)))
              (if (i32.eq first (i 46)) ((global.set here fd)))))
         (set fd (i32.add fd (i 1)))
         (br again)))
       (return))
     (procedure (%open path mode) ((directory i) (error i) (write? i))        ; mode: see runtime/c/system.c; WASI cannot make a file executable
       ,(wasm-unless-ok (wasm-both (wasm-kind? 'path 16) (wasm-tag? 'mode 0) '(i64.le_u mode (l 24))) (wasm-trap '%open 'path 'mode))
       (set directory (call $path path))
       (if (i32.lt_s directory (i 0)) (,(wasm-return-word (wasm-fix '(i64.extend_i32_s directory)))))
       (set write? (i64.ne mode (l 0)))
       (set error (call path_open directory (i 1) (i32.load 0 (i 40)) (i32.load 0 (i 44))
                        (choose i (i64.eq mode (l 24)) (i 1) (select (i 9) (i 0) write?))             ; create, truncate
                        (choose L write? (l #x8200060) (l #x8204022)) (l 0)           ; rights: write; or read, also a directory
                        (i64.eq mode (l 24)) (i 24)))
       (if error (,(wasm-return-word '(call $error error))))
       ,(wasm-return-word (wasm-fix '(i64.extend_i32_u (i32.load 0 (i 24))))))
     (procedure (%close fd) ((error i))                    ; whoever waits for it finds out when trying
       ,(wasm-unless-ok (wasm-tag? 'fd 0) (wasm-trap '%close 'fd '(l 5)))
       (set error (call fd_close ,(wasm-address (wasm-unfix 'fd))))
       (call $wake-file (i64.shl fd (l 1)))
       (call $wake-file (i64.add (i64.shl fd (l 1)) (l 8)))
       ,(wasm-return-word '(call $error error)))
     (procedure (%change-files what path to) ((directory i) (p i) (n i) (other i) (error i))
       (set directory (call $path path))
       (if (i32.lt_s directory (i 0)) (,(wasm-return-word (wasm-fix '(i64.extend_i32_s directory)))))
       (set p (i32.load 0 (i 40))) (set n (i32.load 0 (i 44)))
       (block done
         (if (i64.eq what (l 0)) ((set error (call path_unlink_file directory p n)) (br done)))
         (if (i64.eq what (l 8)) ((set error (call path_remove_directory directory p n)) (br done)))
         (if (i64.eq what (l 16)) ((set error (call path_create_directory directory p n)) (br done)))
         (if (i64.eq what (l 32))                           ; a symbolic link: `path' is its text, `to' where it is
             ((set other (call $path to))
              (if (i32.lt_s other (i 0)) (,(wasm-return-word (wasm-fix '(i64.extend_i32_s other)))))
              (set error (call path_symlink ,(wasm-string-start 'path) (i32.wrap_i64 ,(wasm-count-of 'path)) other (i32.load 0 (i 40)) (i32.load 0 (i 44))))
              (br done)))
         (set other (call $path to))
         (if (i32.lt_s other (i 0)) (,(wasm-return-word (wasm-fix '(i64.extend_i32_s other)))))
         (set error (call path_rename directory p n other (i32.load 0 (i 40)) (i32.load 0 (i 44)))))
       ,(wasm-return-word '(call $error error)))
     ;; what: 0 type (as S_IFMT), 1 mode, 2 size, 3 mtime seconds, 4 mtime nanoseconds, 5 device, 6 inode, 7 links,
     ;; 8 owner, 9 group, 10 atime seconds, 11 ctime seconds; follow: 1 to follow a symbolic link.
     (procedure (%file-status path what follow) ((directory i) (error i) (type i) (value L))
       (set directory (call $path path))
       (if (i32.lt_s directory (i 0)) (,(wasm-return-word (wasm-fix '(i64.extend_i32_s directory)))))
       (set value ,(wasm-unfix 'what))
       (set error (call path_filestat_get directory (i32.wrap_i64 ,(wasm-unfix 'follow)) (i32.load 0 (i 40)) (i32.load 0 (i 44)) (i 64)))
       (if error (,(wasm-return-word '(call $error error))))
       (set type (i32.load8_u 0 (i 80)))
       (if (i64.eq value (l 0))
           ((if (i32.eq type (i 4)) (,(wasm-return-word (wasm-fix '(l #x8000)))))
            (if (i32.eq type (i 3)) (,(wasm-return-word (wasm-fix '(l #x4000)))))
            (if (i32.eq type (i 7)) (,(wasm-return-word (wasm-fix '(l #xa000)))))
            (if (i32.eq type (i 2)) (,(wasm-return-word (wasm-fix '(l #x2000)))))
            (if (i32.eq type (i 1)) (,(wasm-return-word (wasm-fix '(l #x6000)))))
            ,(wasm-return-word (wasm-fix '(l 0)))))
       (if (i64.eq value (l 1)) (,(wasm-return-word (wasm-fix '(l 420)))))
       (if (i64.eq value (l 2)) (,(wasm-return-word (wasm-fix '(i64.load 0 (i 96))))))
       (if (i64.eq value (l 3)) (,(wasm-return-word (wasm-fix '(i64.div_u (i64.load 0 (i 112)) (l 1000000000))))))
       (if (i64.eq value (l 4)) (,(wasm-return-word (wasm-fix '(i64.rem_u (i64.load 0 (i 112)) (l 1000000000))))))
       (if (i64.eq value (l 5)) (,(wasm-return-word (wasm-fix '(i64.load 0 (i 64))))))
       (if (i64.eq value (l 6)) (,(wasm-return-word (wasm-fix '(i64.load 0 (i 72))))))
       (if (i64.eq value (l 7)) (,(wasm-return-word (wasm-fix '(i64.load 0 (i 88))))))
       (if (i64.eq value (l 10)) (,(wasm-return-word (wasm-fix '(i64.div_u (i64.load 0 (i 104)) (l 1000000000))))))
       (if (i64.eq value (l 11)) (,(wasm-return-word (wasm-fix '(i64.div_u (i64.load 0 (i 120)) (l 1000000000))))))
       ,(wasm-return-word (wasm-fix '(l 0))))
     (procedure (%set-file-times path atime mtime) ((directory i) (error i))        ; microseconds since 1970
       (set directory (call $path path))
       (if (i32.lt_s directory (i 0)) (,(wasm-return-word (wasm-fix '(i64.extend_i32_s directory)))))
       (set error (call path_filestat_set_times directory (i 1) (i32.load 0 (i 40)) (i32.load 0 (i 44))
                       (i64.mul ,(wasm-unfix 'atime) (l 1000)) (i64.mul ,(wasm-unfix 'mtime) (l 1000)) (i 5)))
       ,(wasm-return-word '(call $error error)))
     (procedure (%open-directory path) ((directory i) (error i) (v L))        ; #(file-descriptor cookie)
       ,(wasm-space-for '(i 32))
       (set directory (call $path path))
       (if (i32.lt_s directory (i 0)) (,(wasm-return-word (wasm-fix '(i64.extend_i32_s directory)))))
       (set error (call path_open directory (i 1) (i32.load 0 (i 40)) (i32.load 0 (i 44)) (i 2) (l #x4000) (l 0) (i 0) (i 24)))
       (if error (,(wasm-return-word '(call $error error))))
       (i64.store 0 hp ,(wasm-header 2 '(l 2)))
       (i64.store 8 hp ,(wasm-fix '(i64.extend_i32_u (i32.load 0 (i 24))))) (i64.store 16 hp (l 0))
       (set v ,(wasm-object-at 'hp)) (set hp (i32.add hp (i 24)))
       ,(wasm-return-word 'v))
     (procedure (%next-entry d) ((fd i) (error i) (bytes i) (s L))
       ,(wasm-space-for '(i 512))
       (set fd ,(wasm-address (wasm-unfix (wasm-field-of 'd 1))))
       (set error (call fd_readdir fd (i 3072) (i 280) ,(wasm-unfix (wasm-field-of 'd 2)) (i 24)))
       (if (i32.or error (i32.lt_u (i32.load 0 (i 24)) (i 24)))
           ((drop (call fd_close fd)) ,(wasm-return-word '(call $error error))))
       ,(wasm-set-field 'd 2 (wasm-fix '(i64.load 0 (i 3072))))
       (set bytes (i32.load 0 (i 3088)))
       (if (i32.gt_u bytes (i 255)) ((set bytes (i 255))))
       ,(wasm-put-string-object 's 'bytes)
       (memory.copy ,(wasm-string-start 's) (i 3096) bytes)
       ,(wasm-return-word 's))
     ;; WASI only says where a link leads; tower.js tells the whole truth. If there is no answer, the path is as good as we know.
     (procedure (%real-path path) ((directory i) (error i) (bytes i) (s L))
       ,(wasm-space-for '(i 4128))
       (set directory (call $path path))
       (if (i32.lt_s directory (i 0)) (,(wasm-return-word (wasm-fix '(i64.extend_i32_s directory)))))
       (set error (call path_readlink directory (i32.load 0 (i 40)) (i32.load 0 (i 44)) (i32.add hp (i 8)) (i 4095) (i 24)))
       (if (i32.eq error (i 28))
           ((set error (call path_filestat_get directory (i 1) (i32.load 0 (i 40)) (i32.load 0 (i 44)) (i 64)))
            (if (i32.eqz error) (,(wasm-return-word 'path)))))
       (if error (,(wasm-return-word '(call $error error))))
       (set bytes (i32.load 0 (i 24)))
       (i64.store 0 (i32.add (i32.add hp (i 8)) bytes) (l 0))
       (i64.store 0 hp ,(wasm-header 16 '(i64.extend_i32_u bytes)))
       (set s ,(wasm-object-at 'hp))
       (set hp (i32.add (i32.add hp (i 8)) ,(wasm-padded 'bytes)))
       ,(wasm-return-word 's))
     ;; JavaScript for programs that want it, by a system call that WASI has for something else: no directory has the number -1, so another host says
     ;; that this is an error, and no module needs an import that only we have. With buffers, a vector of strings, `bytes' is a request, and the
     ;; result is the length of the answer; with #f the answer goes to `bytes'. tower.js knows what they mean, and where the bytes of a string are.
     (procedure (%javascript bytes buffers) ((error i))
       ,(wasm-unless-ok (wasm-kind? 'bytes 16) (wasm-trap '%javascript 'bytes 'buffers))
       (set error (call path_readlink (i -1) ,(wasm-string-start 'bytes) ,(wasm-address (wasm-count-of 'bytes)) ,(wasm-address 'buffers) ,(wasm-kind? 'buffers 2) (i 24)))
       (if error (,(wasm-return-word '(call $error error))))
       ,(wasm-return-word (wasm-fix '(i64.extend_i32_u (i32.load 0 (i 24))))))
     (procedure (%start-program words output?) () ,(wasm-return-word (wasm-fix '(l -38))))        ; WASI has none
     (procedure (%terminal? fd) ()                         ; a character device
       (if (call fd_fdstat_get ,(wasm-address (wasm-unfix 'fd)) (i 64)) (,(wasm-return-word '(l 5))))
       ,(wasm-return-word '(select (l #x15) (l #x05) (i32.eq (i32.load8_u 0 (i 64)) (i 2)))))
     (procedure (%error-text n) ()
       (if (i64.lt_s n (l 0)) ((set n (i64.sub (l 0) n))))
       ,@(map (lambda (e) `(if (i64.eq n (l ,(* 8 (car e)))) (,(wasm-return-word `(constant ,(string->symbol (cadr e))))))) wasm-error-texts)
       ,(wasm-return-word `(constant ,(string->symbol "Unknown error"))))
     (procedure (%clock) () ,(wasm-return-word (wasm-fix '(call $now))))
     (procedure (%deadline n) () ,(wasm-return-word `(i64.add ,(wasm-fix '(call $now)) n)))
     (procedure (%passed? time) () ,(wasm-return-word `(select (l #x15) (l #x05) (i64.ge_s ,(wasm-fix '(call $now)) time))))
     (procedure (%any-of n) ()                             ; 0 ... n - 1, for `select'. (Marsaglia, Xorshift RNGs, 2003.)
       (global.set chosen (i64.xor (global.get chosen) (i64.shl (global.get chosen) (l 13))))
       (global.set chosen (i64.xor (global.get chosen) (i64.shr_u (global.get chosen) (l 7))))
       (global.set chosen (i64.xor (global.get chosen) (i64.shl (global.get chosen) (l 17))))
       ,(wasm-return-word (wasm-fix `(i64.rem_u (i64.shr_u (global.get chosen) (l 32)) ,(wasm-unfix 'n)))))
     (procedure (%wall-clock) ()                           ; microseconds since 1970
       (drop (call clock_time_get (i 0) (l 1) (i 24)))
       ,(wasm-return-word (wasm-fix '(i64.div_u (i64.load 0 (i 24)) (l 1000)))))
     (procedure (%ready? fd) () ,(wasm-return-word '(l #x15)))  ; WASI cannot tell
     (procedure (%usage n) ()                              ; 1, 2: time; 7, and 0, the bytes we know of: see runtime/c/r7rs.c
       (if (i32.or (i64.eq n (l 8)) (i64.eq n (l 16))) (,(wasm-return-word (wasm-fix '(call $now)))))
       (if (i32.or (i64.eq n (l 0)) (i64.eq n (l 56))) (,(wasm-return-word (wasm-fix '(i64.extend_i32_u (i32.sub hp (global.get space)))))))
       ,(wasm-return-word '(l 0)))
     (procedure (%edit-terminal fd on?) () ,(wasm-return-word '(l 5)))
     (procedure (%on-signal n f) () ,(wasm-return-word '(l #x35)))          ; none come
     (procedure (%replay a b c) () ,(wasm-return-word '(l 5)))
     (procedure (%core-count) () ,(wasm-return-word '(l 8)))
     (procedure (%gc-count) () ,(wasm-return-word (wasm-fix '(i64.extend_i32_u (global.get collections)))))
     (procedure (command-line) ((n i) (pointers i) (s L) (list L) (from i) (bytes i))
       (drop (call args_sizes_get (i 16) (i 20)))
       (set n (i32.load 0 (i 16)))
       (set pointers hp)
       ,(wasm-space-for '(i32.add (i32.mul n (i 48)) (i32.shl (i32.load 0 (i 20)) (i 1))))
       (drop (call args_get hp (i32.add hp (i32.shl n (i 2)))))
       (set hp ,(wasm-padded '(i32.add (i32.add hp (i32.shl n (i 2))) (i32.load 0 (i 20)))))
       (set list (l #x25))
       (block done (loop again
         (if (i32.le_u n (i 1)) ((br done)))
         (set n (i32.sub n (i 1)))
         (set from (i32.load 0 (i32.add pointers (i32.shl n (i 2)))))
         (set bytes (i 0))
         (block end (loop next (if (i32.eqz (i32.load8_u 0 (i32.add from bytes))) ((br end))) (set bytes (i32.add bytes (i 1))) (br next)))
         ,(wasm-put-string-object 's 'bytes)
         (memory.copy ,(wasm-string-start 's) from bytes)
         (i64.store 0 hp s) (i64.store 8 hp list)
         (set list (i64.extend_i32_u (i32.or hp (i 1))))
         (set hp (i32.add hp (i 16)))
         (br again)))
       ,(wasm-return-word 'list))

     ;; ---- For debuggers: what runtime/c/inspect.c says. The code table is made in backend-wasm.scm.
     ($code-entry ((code L)) "i" ((slot i))                 ; of a function, given as a closure or a frame has it; or 0
       (set slot ,(wasm-slot-in 'code))
       (if (i32.ge_u slot (global.get code-count)) ((return ,(if wasm-with-modules? '(call $module-code-entry slot) '(i 0)))))
       (set slot (i32.add (global.get code-table) (i32.shl slot (i 3))))
       (return (select slot (i 0) (i32.load 0 slot))))
     ($described ((w L)) "L" ()                             ; who is to blame: a description, if it is the index of one
       (if (i64.ne (i64.and w (l 255)) (l #xB5)) ((return w)))
       (return (i64.extend_i32_u (i32.add (i32.add (global.get descriptions) (i 2)) (i32.wrap_i64 (i64.shl (i64.shr_u w (l 8)) (l 3)))))))
     ($without-cell ((w L)) "L" () (if ,(wasm-kind? 'w 6) ((return ,(wasm-field-of 'w 1)))) (return w))
     (procedure (%closure-parts f) ((v L) (n i) (skipped i) (code L) (entry i) (k i))
       ,(wasm-unless-ok (wasm-closure-word? 'f) (wasm-trap '%closure-parts 'f '(l 5)))
       (set n ,(wasm-address (wasm-count-of 'f))) (set code ,(wasm-field-of 'f 1))
       (if ,(wasm-both '(i32.ge_u n (i 3)) `(i64.eq ,(wasm-field-of 'f 2) (l #x75))) ((set code ,(wasm-field-of 'f 3)) (set skipped (i 2)) (set n (i32.sub n (i 2)))))
       (set entry (call $code-entry code))
       ,(wasm-allocate-object 'v '(i32.shl n (i 3)) (wasm-header 2 '(i64.extend_i32_u n)))
       ,(wasm-set-field 'v 1 '(choose L entry (i64.load32_u 0 entry) (choose L (i64.eq code (entry $continue)) (constant continuation) (l 5))))
       (set k (i 1))
       (block done (loop again
         (if (i32.ge_u k n) ((br done)))
         (i64.store 6 (i32.add ,(wasm-address 'v) (i32.shl k (i 3)))
                    (call $without-cell (i64.load 6 (i32.add ,(wasm-address 'f) (i32.shl (i32.add k skipped) (i 3))))))
         (set k (i32.add k (i 1)))
         (br again)))
       ,(wasm-return-word 'v))
     ;; #(info names next k cuts self value ...), or #f at the end. i counts words, and is a fixnum: so it counts bytes, as offsets here do.
     (procedure (%stack-frame k i) ((object L) (code L) (at i) (end i) (cuts L) (next i) (values i) (entry i) (info L) (names L) (function L) (v L) (n i))
       (set object k) (set at ,(wasm-address 'i))
       (block done (loop again
         (set next (i32.add ,(wasm-address 'object) (i 14)))
         (set end (i32.add next (i32.shl (i32.sub ,(wasm-address (wasm-count-of 'object)) (i 1)) (i 3))))
         (set at (i32.add next at))
         (if (i32.ge_u at end) (,(wasm-return-word '(l 5))))
         (if (i64.ne (i64.load 0 at) (code $underflow)) ((br done)))
         (set object (i64.load 8 at)) (set at ,(wasm-address '(i64.load 16 at)))
         (set cuts (i64.add cuts (l 8)))
         (br again)))
       (set code (i64.load 0 at)) (set values (i32.add at (i 8))) (set function (l 5)) (set names (l #x25)) (set info (l 5))
       (set next values)
       (block done (loop again                              ; the frame ends where the next return address is
         (if (i32.ge_u next end) ((br done)))
         (if ,(wasm-tag? '(i64.load 0 next) 4) ((br done)))
         (set next (i32.add next (i 8)))
         (br again)))
       (set entry (call $code-entry code))
       (if (choose i entry (i32.eq (i32.load 0 entry) (i 1)) (i 0))        ; a function that starts again: the slot, self, arguments
           ((set entry (call $code-entry (i64.load 8 at)))
            (set function (i64.load 16 at)) (set values (i32.add at (i 24)))
            (if (i32.eqz ,(wasm-closure-word? 'function)) ((set function (l 5))))
            (if entry
                ((set names (i64.load32_u 4 entry))
                 (if (choose i ,(wasm-tag? 'names 1) (i32.eqz ,(wasm-kind? '(i64.load 0 (i32.sub (i32.wrap_i64 names) (i 1))) 4)) (i 0))
                     ((set values (i32.sub values (i 8)))))))))        ; the first is in the closure: see live.scm
       (if entry ((set info (i64.load32_u 0 entry)) (set names (i64.load32_u 4 entry)))
           ((if (i32.or (i64.eq code (code $after-trap)) (i64.eq code (code $note))) ((set info (call $described (i64.load 8 at)))))
            (if (i64.eq code (code $note)) ((set names (l 5))))
            (if (i64.eq code (code $mark)) ((set info (i64.load 8 at)) (set info (call $described ,(wasm-field-of 'info 6)))))))
       (if (i32.lt_u next values) ((set values next)))
       ;; Without the descriptions a frame says where it is by a number: the slot of its return point, or, after a failed operation or a
       ;; note, minus the index of the description of the place. They name nothing by themselves.
       ,@(if (not (wasm-debug-apart?)) '()
             `((if (i32.eqz (global.get wasm-debug-there))
                   ((set names (l #x25))
                    (set info ,(wasm-fix `(i64.extend_i32_u ,(wasm-slot-in 'code))))
                    (if (i32.or (i64.eq code (code $after-trap)) (i64.eq code (code $note)))
                        ((set info ,(wasm-fix '(i64.sub (l 0) (i64.shr_u (i64.load 8 at) (l 8)))))))
                    (if (i64.eq code (code $mark)) ((set info (l 5))))))))
       (set n (i32.sub next values))
       ,(wasm-space-for '(i32.add n (i 56)))
       (i64.store 0 hp ,(wasm-header 2 '(i64.extend_i32_u (i32.add (i32.shr_u n (i 3)) (i 6)))))
       (i64.store 8 hp info) (i64.store 16 hp names) (i64.store 32 hp object) (i64.store 40 hp cuts) (i64.store 48 hp function)
       (i64.store 24 hp (i64.extend_i32_u (i32.sub next (i32.add ,(wasm-address 'object) (i 14)))))
       (set v ,(wasm-object-at 'hp)) (set hp (i32.add hp (i 56)))
       (block done (loop again
         (if (i32.ge_u values next) ((br done)))
         (i64.store 0 hp (call $without-cell (i64.load 0 values)))
         (set hp (i32.add hp (i 8))) (set values (i32.add values (i 8)))
         (br again)))
       ,(wasm-return-word 'v))))))

;; What the runtime does for side modules. A module calls `$link-symbol' and `$register-module' while it is loaded.
(define (wasm-module-runtime)
  `(;; The symbol of a module's static data at `own': the program's symbol of this name takes its place, and its value, if there
    ;; is one; else it becomes the symbol of this name for all. Returns its address.
    ($link-symbol ((own i)) "i" ((name L) (s L) (value L))
      (set name (i64.load 16 own))
      (set s (i64.load 0 (call $symbol-place ,(wasm-string-start 'name) ,(wasm-address (wasm-count-of 'name)) ,(wasm-unfix '(i64.load 24 own)))))
      (if (i64.eqz s)
          ((call $insert-symbol ,(wasm-object-at 'own))
           (return own)))
      (set value (i64.load 8 own))
      (if (i64.ne value (l #x55)) (,(wasm-set-field 's 1 'value)))
      (return (i32.sub ,(wasm-address 's) (i 2))))
    ($register-module ((start i) (end i) (slot i) (count i) (codes i)) "" ((n i) (p i))
      (set n (i32.load 12 (i ,wasm-modules-table)))
      (if (i32.eq (i32.shl n (i 5)) (i32.load 4 (i ,wasm-modules-table))) ((call $enlarge (i ,wasm-modules-table) (i 512))))
      (set p (i32.add (i32.load 0 (i ,wasm-modules-table)) (i32.shl n (i 5))))
      (i32.store 0 p start) (i32.store 4 p end) (i32.store 8 p slot) (i32.store 12 p count) (i32.store 16 p codes)
      (i32.store 12 (i ,wasm-modules-table) (i32.add n (i 1)))
      (return))
    ;; For $collect: the static data of the modules are roots, as those of the program.
    ($copy-module-data ((free L) (from L) (from-end L)) "L" ((p i) (end i))
      (set p (i32.load 0 (i ,wasm-modules-table)))
      (set end (i32.add p (i32.shl (i32.load 12 (i ,wasm-modules-table)) (i 5))))
      (block done (loop again
        (if (i32.ge_u p end) ((br done)))
        (set free (call %copy-reachable! (i64.extend_i32_u (i32.load 0 p)) (i64.extend_i32_u (i32.load 4 p)) free from from-end))
        (set p (i32.add p (i 32)))
        (br again)))
      (return free))
    ;; $code-entry for a slot of a module
    ($module-code-entry ((slot i)) "i" ((p i) (end i) (n i))
      (set p (i32.load 0 (i ,wasm-modules-table)))
      (set end (i32.add p (i32.shl (i32.load 12 (i ,wasm-modules-table)) (i 5))))
      (block done (loop again
        (if (i32.ge_u p end) ((br done)))
        (set n (i32.sub slot (i32.load 8 p)))
        (if (i32.lt_u n (i32.load 12 p))
            ((set n (i32.add (i32.load 16 p) (i32.shl n (i 3))))
             (return (select n (i 0) (i32.load 0 n)))))
        (set p (i32.add p (i 32)))
        (br again)))
      (return (i 0)))
    ;; (%load-module path): the loader (tower.js) reads the file, instantiates it and lets it link itself. A list of the procedure
    ;; that runs it, as in runtime/c/module.c, or a symbol that says what went wrong; () if it has been loaded before. It asks by
    ;; the same system call as %javascript, with the number -2.
    ;; In a program for modules, with the path in a list, it only starts to fetch the file: the number of a promise to wait for, or 0 if it is
    ;; there (lib/modules.scm). The same system call, with the number -3.
    (procedure (%load-module path) ((error i) (bytes i) (x L))
      ,@(if wasm-with-modules?
            `((if ,(wasm-tag? 'path 1)
                  ((set x (i64.load 0 (i32.sub ,(wasm-address 'path) (i 1))))    ; its car
                   ,(wasm-unless-ok (wasm-kind? 'x 16) (wasm-trap '%load-module 'x '(l 5)))
                   (set error (call path_readlink (i -3) ,(wasm-string-start 'x) ,(wasm-address (wasm-count-of 'x)) (i32.add hp (i 8)) (i 0) (i 24)))
                   (if error (,(wasm-return-word '(call $error error))))
                   ,(wasm-return-word (wasm-fix '(i64.extend_i32_u (i32.load 0 (i 24))))))))
            '())
      ,(wasm-unless-ok (wasm-kind? 'path 16) (wasm-trap '%load-module 'path '(l 5)))
      ,(wasm-space-for '(i 1040))
      (set error (call path_readlink (i -2) ,(wasm-string-start 'path) ,(wasm-address (wasm-count-of 'path)) (i32.add hp (i 8)) (i 1023) (i 24)))
      (if error (,(wasm-return-word '(call $error error))))
      (set bytes (i32.load 0 (i 24)))
      (if bytes (,(wasm-return-word '(call $intern (i32.add hp (i 8)) bytes))))
      (set x (i64.load 8 hp))
      (if (i64.eqz x) (,(wasm-return-word '(l #x25))))             ; it was loaded before
      (i64.store 0 hp x) (i64.store 8 hp (l #x25))
      (set x (i64.extend_i32_u (i32.or hp (i 1))))
      (set hp (i32.add hp (i 16)))
      ,(wasm-return-word 'x))))
(define (wasm-more-argument i) `(i64.load ,(+ wasm-more-base (* 8 i)) (i 0)))
