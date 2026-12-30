;;; gambit.sld -- what programs written for Gambit need and R7RS does not have. An R7RS library, for Tower.
;;;
;;; The interface is Gambit's (Marc Feeley and others; its manual, and lib/_kernel.scm, _nonstd.scm, _io.scm for the names with ##);
;;; the definitions are ours. What a program gets is what the runtime of Gerbil 0.19 asks for.
;;; Not there: machine code to be loaded, weak tables; gambit-missing.scm has procedures of the missing names that say so.
;;;
;;; **Structures** are records of Tower whose first word is not a descriptor of ours but Gambit's: another structure. The layout is that of
;;; vectors, so (##vector-ref s 0) is the type of s, as in Gambit. **Several values** are an object as well, of a kind of its own (8, that
;;; Tower does not use): a vector for which `vector?' is false.

(define-library (gambit)
  (export %gambit-unit %gambit-wasm-load-file %gambit-wait-file %gambit-checkpoint %gambit-restored! %gambit-gensym-count void define-values let-values let*-values (rename n:make-vector make-vector) (rename n:make-list make-list) (rename n:make-string make-string) |##string<?| iota last list-sort list-sort! cons* missing-argument macro-number-dispatch |#!unbound2| fixnum? macro-max-fixnum32 |##greatest-fixnum| path-normalize |##delete-file| |##rename-file|
    ;; what a program without Gerbil's runtime asks for
    with-exception-catcher display-exception expt error-exception? error-exception-message error-exception-parameters type-exception? expression-parsing-exception? expression-parsing-exception-kind expression-parsing-exception-parameters expression-parsing-exception-source type-exception-arg-id type-exception-arguments type-exception-procedure type-exception-type-id range-exception? range-exception-arg-id range-exception-arguments range-exception-procedure divide-by-zero-exception? divide-by-zero-exception-arguments divide-by-zero-exception-procedure fixnum-overflow-exception? fixnum-overflow-exception-arguments fixnum-overflow-exception-procedure datum-parsing-exception? datum-parsing-exception-kind datum-parsing-exception-parameters datum-parsing-exception-readenv unbound-global-exception? unbound-global-exception-variable wrong-number-of-arguments-exception? wrong-number-of-arguments-exception-arguments wrong-number-of-arguments-exception-procedure nonprocedure-operator-exception? nonprocedure-operator-exception-arguments nonprocedure-operator-exception-operator no-such-file-or-directory-exception? no-such-file-or-directory-exception-arguments no-such-file-or-directory-exception-procedure file-exists-exception? file-exists-exception-arguments file-exists-exception-procedure os-exception? os-exception-arguments os-exception-code os-exception-message os-exception-procedure uncaught-exception? uncaught-exception-arguments uncaught-exception-procedure uncaught-exception-reason unbound-os-environment-variable-exception? unbound-os-environment-variable-exception-arguments unbound-os-environment-variable-exception-procedure join-timeout-exception? join-timeout-exception-arguments join-timeout-exception-procedure terminated-thread-exception? terminated-thread-exception-arguments terminated-thread-exception-procedure heap-overflow-exception?
    |##car| |##cdr| |##set-car!| |##set-cdr!| |##cadr| |##eq?| |##pair?| |##null?| |##vector?| |##procedure?| |##memq| |##length| |##apply| |##list| |##cons| |##not|
    |##append| |##void| |##eof| |##vector-ref| |##vector-set!| |##vector-length| |##vector->list| |##make-vector| |##vector| |##list-tail| |##equal?| |##eqv?|
    |##number?| |##string?| |##symbol?| (rename |n:##fx+| |##fx+|) (rename |n:##fx-| |##fx-|) (rename |n:##fx*| |##fx*|) (rename |n:##fx=| |##fx=|) (rename |n:##fx<| |##fx<|) (rename |n:##fx>| |##fx>|) (rename |n:##fx<=| |##fx<=|) (rename |n:##fx>=| |##fx>=|) (rename |n:##fxand| |##fxand|) (rename |n:##fxior| |##fxior|) |##fxzero?| |##fxmodulo|
    |##fxarithmetic-shift| |##fxbit-set?| (rename |n:##fl>| |##fl>|) |##max-fixnum| |##min-fixnum| |##fixnum?| (rename n:fx+ fx+) (rename n:fx- fx-) (rename n:fx* fx*) (rename n:fx= fx=) (rename n:fx< fx<) (rename n:fx> fx>) (rename n:fx<= fx<=) (rename n:fx>= fx>=) fxzero? fxpositive? fxnegative?
    fxquotient fxmodulo fxremainder |##fxremainder| fxarithmetic-shift (rename n:fxand fxand) (rename n:fxior fxior) |#!key| |#!rest| |#!optional| |#!unbound| |##absent-object| |##type| box box? unbox set-box!
    keyword? string->keyword keyword->string keyword-hash string->uninterned-keyword uninterned-keyword? string->uninterned-symbol uninterned-symbol? gensym
    symbol-hash |##symbol-hash| eq?-hash equal?-hash |##structure| |##structure?| |##structure-type| |##structure-length| |##structure-copy| |##make-structure|
    |##type-type| |##type?| |##type-id| |##type-name| |##type-flags| |##type-super| |##type-fields| |##structure-instance-of?| |##structure-direct-instance-of?|
    |##structure-ref| |##structure-set!| |##direct-structure-ref| |##direct-structure-set!| |##unchecked-structure-ref| |##unchecked-structure-set!| values
    call-with-values |##values?| equal? force |##make-delay-promise| make-table table? table-ref table-set! table-length table-for-each table-search table-copy
    table-merge table-merge! table->list list->table make-parameter |##parameterize1| call/cc call-with-current-continuation |##continuation-capture|
    continuation-capture |##continuation-graft| |##continuation-next| |##continuation-last| display-continuation-backtrace |##raise| |##with-exception-handler| |##with-exception-catcher|
    current-exception-handler make-gambit-exception exception-kind? exception-field macro-exception? |##raise-wrong-number-of-arguments-exception|
    |##raise-expression-parsing-exception| |##default-display-exception| |##display-exception-in-context| |##display-exception-hook-set!|
    |##primordial-exception-handler-hook-set!| |##repl-exception-handler-hook| |##primordial-exception-handler| |##thread-end-with-uncaught-exception!| |##repl|
    |##repl-within| |##run-main| err-code->string current-thread |##primordial-thread| make-thread thread-start! thread-init! thread-join! make-thread-group
    thread-thread-group make-mutex mutex-lock! mutex-unlock! |##string-append| |##string-ref| |##string-length| |##substring| |##substring-move!| string-shrink!
    number->string u8vector? u8vector-length u8vector-ref u8vector make-u8vector u8vector-set! no-vector? open-process process-status path-expand path-volume path-strip-volume path-directory path-strip-directory
    path-strip-extension path-extension path-strip-trailing-directory-separator current-directory |##file-exists?| getenv current-time |##time->seconds| time->seconds
    system-type system-version-string configure-command-string with-output-to-file call-with-output-string call-with-input-string read-line |##read-line| write
    display pretty-print pp |##write-string| write-substring open-output-u8vector open-input-u8vector get-output-u8vector force-output output-port-column
    |##stdin-port| |##stdout-port| |##console-port| current-readtable input-port-readtable-set! output-port-readtable-set! output-port-readtable
    readtable-sharing-allowed?-set |##make-standard-readtable| |##main-readtable-set!| |##readtable-char-sharp-handler-set!| |##script-marker|
    macro-readtable-write-extended-read-macros?-set! macro-readtable-bracket-handler-set! macro-readtable-brace-handler-set! macro-character-port?
    macro-character-port-output-width macro-character-port-output-width-set! |##wr-set!| random-source-randomize! default-random-source actor-thread-locals
    actor-thread-locals-set! actor-thread? append-reverse binary-port? condition-variable-broadcast! construct-actor-thread current-user-interrupt-handler drop
    eqv?-hash filter flonum? fxarithmetic-shift-left fxmax fxmin fxnot (rename n:fxxor fxxor) identity integer-length macro-absent-obj macro-cpxnum-imag macro-cpxnum-real
    macro-current-thread macro-deleted-obj macro-gc-hash-table-count macro-gc-hash-table-flag-mem-alloc-keys macro-gc-hash-table-flag-need-rehash
    macro-gc-hash-table-flag-weak-keys macro-gc-hash-table-flag-weak-vals macro-gc-hash-table-flags macro-ratnum-denominator macro-ratnum-numerator
    macro-subtype-bignum macro-subtype-boxvalues macro-subtype-continuation macro-subtype-cpxnum macro-subtype-f32vector macro-subtype-f64vector macro-subtype-flonum
    macro-subtype-foreign macro-subtype-frame macro-subtype-keyword macro-subtype-pair macro-subtype-procedure macro-subtype-promise macro-subtype-ratnum
    macro-subtype-return macro-subtype-s16vector macro-subtype-s32vector macro-subtype-s64vector macro-subtype-s8vector macro-subtype-string macro-subtype-structure
    macro-subtype-symbol macro-subtype-u16vector macro-subtype-u32vector macro-subtype-u64vector macro-subtype-u8vector macro-subtype-vector macro-subtype-weak
    macro-table-flags macro-table-hash macro-table-init macro-table-loads macro-table-test macro-thread-end-condvar macro-type-address-info macro-type-byte-port
    macro-type-character-port macro-type-condvar macro-type-device-port macro-type-directory-port macro-type-event-queue-port macro-type-file-info macro-type-fixnum
    macro-type-mutex macro-type-object-port macro-type-port macro-type-processor macro-type-raw-device-port macro-type-readenv macro-type-readtable
    macro-type-socket-info macro-type-string-port macro-type-table macro-type-tcp-server-port macro-type-tgroup macro-type-thread macro-type-time
    macro-type-u8vector-port macro-type-udp-port macro-type-vector-port macro-type-vm macro-type-writeenv macro-unused-obj make-condition-variable mutex? port?
    random-integer reverse! subvector-move! thread-group? thread? |##c-code| |##call-with-current-continuation| |##char->integer| |##char<=?| |##char>=?| |##closure?|
    |##current-time-point| |##default-user-interrupt-handler| |##dynamic-wind| |##f64vector-ref| |##fleqv?-hash| |##force-out-of-line| |##fx*?| |##fx+?| |##fx-?|
    |##fxnot| |##fxpositive?| |##fxquotient| |##gc-hash-table-allocate| |##gc-hash-table-for-each| |##gc-hash-table-ref| |##gc-hash-table-rehash!|
    |##gc-hash-table-resize!| |##gc-hash-table-set!| |##getenv| |##iota| |##keyword->string| |##keyword-hash| |##keyword?| |##last-pair| |##make-string|
    |##mem-allocated?| |##none-marker| |##number->string| |##readtable-setup-for-language-set!| |##special?| |##string->keyword| |##string->symbol|
    |##string->uninterned-keyword| |##string->uninterned-symbol| |##string->utf8| |##string=?-hash| |##string=?| |##string| |##structure-type-set!| |##subtyped?|
    |##subtype| |##symbol->string| |##thread-deadlock-action!| |##thread-yield!| |##type-cast| |##u8vector-length| |##utf8->string| |##values->list| |##values-length|
    |##values-ref| |##vector-cas!| |##write-char| |##write|
    read-char peek-char open-input-string open-input-file call-with-input-file close-port close-input-port input-port? |##call-with-input-file| |##close-port| read read-all
    |##make-readenv| macro-readenv-port macro-readenv-readtable macro-readenv-wrap macro-readenv-filepos macro-readenv-filepos-set! macro-readenv-script-line-set!
    |##readenv-current-filepos| |##readenv->locat| |##locat?| |##locat-container| |##container->path| |##filepos-line| |##filepos-col| |##display-locat|
    |##raise-datum-parsing-exception| macro-readtable-escaped-char-table macro-readtable-r7rs-compatible-read? |##read-sharp-bang| |##read-datum-or-label|
    |##read-datum-or-label-or-none| |##read-datum-or-label-or-none-or-dot| |##read-datum-or-eof| |##read-all-as-a-begin-expr-from-path|
    |##sourcify| |##desourcify| |##source-strip| |##deconstruct-call| |##print-aux| |##expand-source-set!| |##macro-descr-set!| |##make-macro-descr| |##interaction-cte| |##shape| |##form-size| |##eval|
    |##eval-top| eval load |##load| file-info file-type file-size create-directory rename-file |##create-symbolic-link| delete-file delete-file-or-directory
    copy-file |##copy-file| open-output-file call-with-output-file |##call-with-output-file| |##shell-command| remq take drop-right |##last| |##list->values|
    string-prefix? string-suffix? |##string-prefix?| |##string-suffix?| |##string-contains| |##string-set!| |##char=?| |##gensym| |##fxmax| |##least-fixnum|
    |##cpxnum?| |##ratnum?| |##mutable?| inexact->exact bitwise-and bitwise-ior arithmetic-shift condition-variable-signal! |##make-source| |##source?|
    |##source-code| |##source-locat| file-info? file-info-type file-info-mode file-info-size file-info-last-modification-time |##file-info| |##file-info-type|
    |##file-info-mode| |##file-info-size| |##file-info-last-modification-time| |##os-getpid| create-temporary-directory file-last-modification-time tty? object->string make-list
    (rename |n:##fxxor| |##fxxor|) f64vector f64vector? f64vector-length
    any concatenate count every filter! first fold fold-right partition partition! remove remove! second
    vector-any vector-every vector-fold vector-fold-right promise?
    |##box?| |##unbox| |##bignum?| time? condition-variable? with-input-from-port with-output-to-port with-input-from-string with-input-from-file read-file-string read-file-string-list |##make-u8vector| macro-character-input-port? macro-character-port-rlines
    macro-character-port-rchars macro-character-port-rlo macro-character-port-rcurline
    s8vector? s8vector make-s8vector s8vector-length s8vector-ref s8vector-set! list->s8vector s8vector->list |##s8vector?| |##s8vector| |##make-s8vector|
    |##s8vector-length| |##s8vector-ref| |##s8vector-set!| |##list->s8vector| |##s8vector->list| s16vector? s16vector make-s16vector s16vector-length
    s16vector-ref s16vector-set! list->s16vector s16vector->list |##s16vector?| |##s16vector| |##make-s16vector| |##s16vector-length| |##s16vector-ref|
    |##s16vector-set!| |##list->s16vector| |##s16vector->list| u16vector? u16vector make-u16vector u16vector-length u16vector-ref u16vector-set!
    list->u16vector u16vector->list |##u16vector?| |##u16vector| |##make-u16vector| |##u16vector-length| |##u16vector-ref| |##u16vector-set!|
    |##list->u16vector| |##u16vector->list| s32vector? s32vector make-s32vector s32vector-length s32vector-ref s32vector-set! list->s32vector s32vector->list
    |##s32vector?| |##s32vector| |##make-s32vector| |##s32vector-length| |##s32vector-ref| |##s32vector-set!| |##list->s32vector| |##s32vector->list|
    u32vector? u32vector make-u32vector u32vector-length u32vector-ref u32vector-set! list->u32vector u32vector->list |##u32vector?| |##u32vector|
    |##make-u32vector| |##u32vector-length| |##u32vector-ref| |##u32vector-set!| |##list->u32vector| |##u32vector->list| f32vector? f32vector make-f32vector
    f32vector-length f32vector-ref f32vector-set! list->f32vector f32vector->list |##f32vector?| |##f32vector| |##make-f32vector| |##f32vector-length|
    |##f32vector-ref| |##f32vector-set!| |##list->f32vector| |##f32vector->list| s64vector? s64vector make-s64vector s64vector-length s64vector-ref
    s64vector-set! list->s64vector s64vector->list |##s64vector?| |##s64vector| |##make-s64vector| |##s64vector-length| |##s64vector-ref| |##s64vector-set!|
    |##list->s64vector| |##s64vector->list| u64vector? u64vector make-u64vector u64vector-length u64vector-ref u64vector-set! list->u64vector u64vector->list
    |##u64vector?| |##u64vector| |##make-u64vector| |##u64vector-length| |##u64vector-ref| |##u64vector-set!| |##list->u64vector| |##u64vector->list|
    fxarithmetic-shift-right |##fxarithmetic-shift-right| |##fxarithmetic-shift-left| |##fxeven?| |##fxodd?| subu8vector |##subu8vector| |##u8vector-copy|
    u8vector-append |##u8vector-append| list->u8vector u8vector->list subu8vector-move! |##subu8vector-move!| substring-move! subvector bit-set? |##port-name|
    |##port-name->container| |##make-filepos| |##position->filepos| |##make-locat| |##string-copy| |##string->number| |##string-downcase| |##string-upcase| |##string->list|
    |##string-ci=?| |##string>?| |##string<=?| |##string>=?| |##integer->char| |##char<?| |##char>?| |##char-ci=?| |##char-upcase| |##char-downcase|
    member assoc |##char-foldcase| |##assoc| |##assq| |##assv| |##member| |##memv| |##reverse| |##map| |##for-each| |##list->vector| |##vector-copy| |##set-box!|
    |##fxnegative?| |##fxmin| |##u8vector?| |##u8vector-ref| |##u8vector-set!| |##vector-index?| |##u8vector-index?| |##string-index?| |##subvector-move!| |##f64vector?| |##f64vector-length| |##call-with-values|
    foreign? foreign-address register-host-type! ffi-high ffi-low ffi-whole ffi-strings (rename js-inline-expression |##inline-host-expression|) (rename js-inline-statement |##inline-host-statement|) |##inline-host-declaration|
    js-inline-expression js-inline-statement js-run-text |%js:float-ref| |%js:float-set!| |%js:double-ref| |%js:double-set!| |%js:fnv| |%js:symbol| |%js:keyword| |%js:memcmp| |%js:of-object| |%js:int-ref| |%js:sync-bridge| |%js:apply-foreign| js-procedure scheme |##host-function-memoized| js-host-declare |##host-eval-dynamic| |##host-exec-dynamic| |##host-define-function-dynamic| |##host-define-procedure-dynamic| |##host-function-call| |##host-procedure-call|
    floor/ truncate/ exact-integer-sqrt |##string->utf8-length| |##stderr-port| |##cpu-count| |##get-heartbeat-interval!| |##set-heartbeat-interval!| |##os-err-code->string| |##port-name-set!| |##tty-mode-set!| |##global-var?| |##global-var-ref| |##make-global-var| |##global-var-set!| |##thread-heartbeat!| |##box|
    |##make-psettings| |##psettings->device-flags| |##os-device-open-raw-from-fd| |##make-raw-device-port| |##wait-for-io!| macro-raw-device-port-rdevice-condvar
    macro-raw-device-port-wdevice-condvar macro-raw-device-port-type macro-raw-device-port-id macro-raw-device-port-specific
    |##gc| host-info host-info? host-info-name host-info-aliases host-info-addresses |##load-module-or-file|
    file-exists? open-binary-input-file open-binary-output-file |##open-predefined| user-info user-info? user-info-name user-info-uid user-info-gid user-info-home user-info-shell
    open-input-process open-output-process call-with-input-process call-with-output-process process-pid get-environment-variables output-port? close-output-port |##close-input-port| |##close-output-port|
    process-device |##os-device-process-fork-function| |##os-device-process-pid| |##os-device-process-signal| |##os-device-process-status| |##make-io-condvar-for-event|
    foreign-released? foreign-release! foreign-tags |##foreign-release!| |##foreign-released?| |##foreign-tags| |##locat-end-position| |##path->container| input-port-characters-buffered continuation? get-output-string
    |##os-path-normalize-directory| actor-thread-state actor-thread-state-set! |##bitwise-not| |##bitwise-xor| |##caar| |##caddr| |##cdar| |##cdddr| |##cddr| |##char-ci<?| |##check-heap-limit| |##cpxnum-imag| |##cpxnum-real|
    |##current-exception-handler| |##current-thread| |##current-time| |##delete-file-or-directory| |##exact-int->string| |##f64vector|
    |##f64vector-set!| |##fifo->string| |##fifo->u8vector| |##file-info-creation-time| |##file-info-device| |##file-info-group| |##file-info-inode|
    |##file-info-last-change-time| |##file-info-number-of-links| |##file-info-owner| |##find-interned-keyword| |##find-interned-symbol|
    |##first-set-bit| |##fixnum->flonum| |##fl*| |##fl+| |##fl-| |##fl/| |##fl<| |##fl<=| |##fl=| |##fl>=| |##flabs| |##flceiling| |##flfinite?|
    |##flfloor| |##flinfinite?| |##flmax| |##flmin| |##flnan?| |##flnegative?| |##flonum->fixnum| |##flpositive?| |##flround| |##flsqrt|
    |##fltruncate| |##flzero?| |##fxwraparithmetic-shift-left| |##host-name| |##locat-start-position| |##make-f64vector| |##make-mutex|
    |##make-thread| |##make-values| |##make-will| |##mutex-state| |##object->serial-number| |##procedure-name| |##ratnum-denominator|
    |##ratnum-numerator| |##seconds->time| |##serial-number->object| |##setenv| |##string-shrink!| |##table-ref| |##table-set!|
    |##thread-abandoned-mutex-action!| |##thread-interrupt!| |##thread-join!| |##thread-mailbox-get!| |##thread-send| |##thread-sleep!|
    |##thread-start!| |##thread-state| |##thread-terminate!| |##time?| |##timeout->time| |##u8vector| |##u8vector->list| |##u8vector-copy!|
    |##u8vector-fill!| |##u8vector-shrink!| |##user-name| |##values-set!| |##vector-fill!| |##vector-shrink!| |##will-execute!| |##will-testator|
    |##will?| abort acos angle any-bit-set? append! append-reverse! asin atan bit-count bit-field bitwise-andc1 bitwise-andc2 bitwise-eqv bitwise-if
    bitwise-nand bitwise-nor bitwise-not bitwise-orc1 bitwise-orc2 bitwise-xor call-with-input-u8vector call-with-output-u8vector car+cdr
    ceiling-quotient ceiling-remainder char>? circular-list circular-list? clear-bit-field concatenate! condition-variable-name
    condition-variable-specific condition-variable-specific-set! console-port copy-bit cos create-symbolic-link current-jiffy current-second delete
    delete-directory directory-files dotted-list? drop-right! eighth every-bit-set? exact->inexact exact? exp extract-bit-field f64vector->list
    f64vector-ref f64vector-set! fifth file-info-attributes file-info-creation-time file-info-device file-info-group file-info-inode
    file-info-last-access-time file-info-last-change-time file-info-number-of-links file-info-owner finite? first-set-bit fixnum->flonum fl* fl+ fl-
    fl/ fl< fl<= fl= fl> fl>= flabs flceiling flexp flfinite? flfloor flinfinite? fllog flmax flmin flnan? flnegative? flpositive? flround flsqrt
    fltruncate flzero? fourth fxabs fxlength host-name imag-part inexact? infinite? input-port-char-position input-port-column input-port-line
    integer-sqrt jiffies-per-second last-pair length+ list->f64vector list-tabulate list= log macro-check-initialized-thread     macro-fifo->list macro-fifo-elem macro-fifo-elem-set! macro-fifo-insert-at-tail! macro-fifo-next macro-fifo-next-set! macro-fifo-tail
    macro-fifo-tail-set! macro-mailbox-condvar macro-mailbox-cursor macro-mailbox-cursor-set! macro-mailbox-fifo macro-mailbox-mutex macro-mutex-lock! macro-mutex-unlock! |##current-vm-processor-count| |##processor| |##thread-pin!| macro-mailbox?
    macro-make-fifo macro-thread-mailbox magnitude make-f64vector make-polar make-rectangular make-root-thread make-will mutex-name mutex-specific
    mutex-specific-set! mutex-state nan? negative? ninth not-pair? null-list? object->serial-number print println proper-list? random-real
    read-file-u8vector read-substring read-subu8vector real-part replace-bit-field round-quotient round/ seconds->time
    serial-number->object setenv seventh shell-command sin sixth split-at split-at! sqrt string-concatenate string-contains string-prefix-length
    string-prefix-length-ci string-suffix-length string-suffix-length-ci subu8vector-fill! system-type-string take! take-right tan tenth
    test-bit-field? third thread-group->thread-group-list thread-group->thread-group-vector thread-group->thread-list thread-group->thread-vector
    thread-group-name thread-group-parent thread-group-specific thread-group-specific-set! thread-interrupt! thread-mailbox-extract-and-rewind
    thread-mailbox-next thread-mailbox-rewind thread-name thread-receive thread-send thread-sleep! thread-specific thread-specific-set! thread-state
    thread-state-abnormally-terminated-reason thread-state-abnormally-terminated? thread-state-initialized? thread-state-normally-terminated-result
    thread-state-normally-terminated? thread-state-running? thread-state-uninitialized? thread-state-waiting-for thread-state-waiting-timeout
    thread-state-waiting? thread-terminate! thread-yield! timeout->time u8vector-concatenate u8vector-copy u8vector-copy! u8vector-fill!
    u8vector-shrink! u8vector-swap! user-name vector-concatenate vector-cumulate vector-shrink! vector-swap! vector-unfold vector-unfold-right
    will-execute! will-testator will? with-output-to-string write-file-string write-file-string-list write-file-u8vector write-subu8vector |##write-subu8vector| open-u8vector-pipe input-port-timeout-set! output-port-timeout-set! utf8->string open-directory char-set? char-set-contains? char-set:punctuation
    make-random-source random-source? random-source-state-ref random-source-state-set! random-source-pseudo-randomize! random-source-make-integers random-u8vector
    string-prefix-ci? string-suffix-ci? string=?-hash string-ci=?-hash substring-fill! subvector-fill! vector-cas! readtable? thread-base-priority |##unbound?| |##flonum?| continuation-graft continuation-return
    write-char write-string newline write-u8 write-bytevector char-ready? read-string peek-u8 read-u8 u8-ready? read-bytevector! read-bytevector xcons
    macro-abandoned-mutex-exception? macro-cfun-conversion-exception-arguments macro-cfun-conversion-exception-code macro-cfun-conversion-exception-message macro-cfun-conversion-exception-procedure
    macro-cfun-conversion-exception? macro-datum-parsing-exception-kind macro-datum-parsing-exception-parameters macro-datum-parsing-exception-readenv macro-datum-parsing-exception?
    macro-deadlock-exception? macro-divide-by-zero-exception-arguments macro-divide-by-zero-exception-procedure macro-divide-by-zero-exception? macro-error-exception-message
    macro-error-exception-parameters macro-error-exception? macro-expression-parsing-exception-kind macro-expression-parsing-exception-parameters macro-expression-parsing-exception-source
    macro-expression-parsing-exception? macro-file-exists-exception-arguments macro-file-exists-exception-procedure macro-file-exists-exception? macro-fixnum-overflow-exception-arguments
    macro-fixnum-overflow-exception-procedure macro-fixnum-overflow-exception? macro-heap-overflow-exception? macro-inactive-thread-exception-arguments macro-inactive-thread-exception-procedure
    macro-inactive-thread-exception? macro-initialized-thread-exception-arguments macro-initialized-thread-exception-procedure macro-initialized-thread-exception?
    macro-invalid-hash-number-exception-arguments macro-invalid-hash-number-exception-procedure macro-invalid-hash-number-exception? macro-invalid-utf8-encoding-exception-arguments
    macro-invalid-utf8-encoding-exception-procedure macro-invalid-utf8-encoding-exception? macro-join-timeout-exception-arguments macro-join-timeout-exception-procedure macro-join-timeout-exception?
    macro-keyword-expected-exception-arguments macro-keyword-expected-exception-procedure macro-keyword-expected-exception? macro-length-mismatch-exception-arg-id
    macro-length-mismatch-exception-arguments macro-length-mismatch-exception-procedure macro-length-mismatch-exception? macro-mailbox-receive-timeout-exception-arguments
    macro-mailbox-receive-timeout-exception-procedure macro-mailbox-receive-timeout-exception? macro-module-not-found-exception-arguments macro-module-not-found-exception-procedure
    macro-module-not-found-exception? macro-multiple-c-return-exception? macro-no-such-file-or-directory-exception-arguments macro-no-such-file-or-directory-exception-procedure
    macro-no-such-file-or-directory-exception? macro-noncontinuable-exception-reason macro-noncontinuable-exception? macro-nonempty-input-port-character-buffer-exception-arguments
    macro-nonempty-input-port-character-buffer-exception-procedure macro-nonempty-input-port-character-buffer-exception? macro-nonprocedure-operator-exception-arguments
    macro-nonprocedure-operator-exception-code macro-nonprocedure-operator-exception-operator macro-nonprocedure-operator-exception-rte macro-nonprocedure-operator-exception?
    macro-not-in-compilation-context-exception-arguments macro-not-in-compilation-context-exception-procedure macro-not-in-compilation-context-exception?
    macro-number-of-arguments-limit-exception-arguments macro-number-of-arguments-limit-exception-procedure macro-number-of-arguments-limit-exception? macro-os-exception-arguments
    macro-os-exception-code macro-os-exception-message macro-os-exception-procedure macro-os-exception? macro-permission-denied-exception-arguments macro-permission-denied-exception-procedure
    macro-permission-denied-exception? macro-range-exception-arg-id macro-range-exception-arguments macro-range-exception-procedure macro-range-exception? macro-rpc-remote-error-exception-arguments
    macro-rpc-remote-error-exception-message macro-rpc-remote-error-exception-procedure macro-rpc-remote-error-exception? macro-scheduler-exception-reason macro-scheduler-exception?
    macro-sfun-conversion-exception-arguments macro-sfun-conversion-exception-code macro-sfun-conversion-exception-message macro-sfun-conversion-exception-procedure macro-sfun-conversion-exception?
    macro-stack-overflow-exception? macro-started-thread-exception-arguments macro-started-thread-exception-procedure macro-started-thread-exception? macro-terminated-thread-exception-arguments
    macro-terminated-thread-exception-procedure macro-terminated-thread-exception? macro-type-exception-arg-id macro-type-exception-arguments macro-type-exception-procedure
    macro-type-exception-type-id macro-type-exception? macro-unbound-global-exception-code macro-unbound-global-exception-rte macro-unbound-global-exception-variable macro-unbound-global-exception?
    macro-unbound-key-exception-arguments macro-unbound-key-exception-procedure macro-unbound-key-exception? macro-unbound-os-environment-variable-exception-arguments
    macro-unbound-os-environment-variable-exception-procedure macro-unbound-os-environment-variable-exception? macro-unbound-serial-number-exception-arguments
    macro-unbound-serial-number-exception-procedure macro-unbound-serial-number-exception? macro-uncaught-exception-arguments macro-uncaught-exception-procedure macro-uncaught-exception-reason
    macro-uncaught-exception? macro-uninitialized-thread-exception-arguments macro-uninitialized-thread-exception-procedure macro-uninitialized-thread-exception?
    macro-unknown-keyword-argument-exception-arguments macro-unknown-keyword-argument-exception-procedure macro-unknown-keyword-argument-exception? macro-unterminated-process-exception-arguments
    macro-unterminated-process-exception-procedure macro-unterminated-process-exception? macro-wrong-number-of-arguments-exception-arguments macro-wrong-number-of-arguments-exception-procedure
    macro-wrong-number-of-arguments-exception? macro-wrong-number-of-values-exception-vals macro-wrong-number-of-values-exception? macro-wrong-processor-c-return-exception?
    acosh address-info-family address-info-protocol address-info-socket-info address-info-socket-type address-info? address-infos all-bits-set? any-bits-set? apropos asinh atanh balanced-quotient
    balanced-remainder balanced/ (rename missing:bit-field-any? bit-field-any?) (rename missing:bit-field-clear bit-field-clear) (rename missing:bit-field-every? bit-field-every?) (rename missing:bit-field-replace bit-field-replace) (rename missing:bit-field-replace-same bit-field-replace-same) (rename missing:bit-field-reverse bit-field-reverse) (rename missing:bit-field-rotate bit-field-rotate) (rename missing:bit-field-set bit-field-set) (rename missing:bit-swap bit-swap) (rename missing:bits bits) (rename missing:bits->list bits->list)
    (rename missing:bits->vector bits->vector) (rename missing:bitwise-fold bitwise-fold) (rename missing:bitwise-for-each bitwise-for-each) bitwise-merge (rename missing:bitwise-unfold bitwise-unfold) call-with-input-vector call-with-output-vector ceiling/ (rename missing:char-set char-set) char-set->list char-set->string char-set-adjoin
    char-set-adjoin! char-set-any char-set-complement char-set-complement! char-set-copy char-set-count char-set-cursor char-set-cursor-next char-set-delete char-set-delete! char-set-diff+intersection
    char-set-diff+intersection! char-set-difference char-set-difference! char-set-every char-set-filter char-set-filter! char-set-fold char-set-for-each char-set-hash char-set-intersection
    char-set-intersection! char-set-map char-set-ref char-set-size char-set-unfold char-set-unfold! char-set-union char-set-union! char-set-xor char-set-xor! char-set<= char-set= command-args
    command-name compilation-target conjugate copy-bit-field cosh cpu-time create-fifo create-link create-temporary-directory current-processor (rename missing:datum->syntax datum->syntax) (rename missing:delete! delete!) euclidean-quotient
    euclidean-remainder euclidean/ f32vector-append f32vector-concatenate f32vector-copy f32vector-copy! f32vector-fill! f32vector-set f32vector-shrink! f32vector-swap! f64vector-append
    f64vector-concatenate f64vector-copy f64vector-copy! f64vector-fill! f64vector-set f64vector-shrink! f64vector-swap! file-attributes file-creation-time file-device file-group file-inode
    file-last-access-and-modification-times-set! file-last-access-time file-last-change-time file-last-modification-time file-mode file-number-of-links file-owner flacos flacosh flasin flasinh flatan
    flatanh flcos flcosh fldenominator fleven? flexpm1 flexpt flhypot flilogb flinteger? fllog1p flnumerator flodd? flscalbn flsin flsinh flsquare fltan fltanh fxandc1 fxandc2 fxbit-count fxbit-set?
    fxeqv fxeven? fxfirst-set-bit fxif fxnand fxnor fxodd? fxorc1 fxorc2 fxsquare fxwrap* fxwrap+ fxwrap- fxwrapabs fxwraparithmetic-shift fxwraparithmetic-shift-left fxwraplogical-shift-right
    fxwrapquotient fxwrapsquare get-output-vector input-port-byte-position input-port-bytes-buffered input-port-readtable integer-nth-root (rename missing:list->bits list->bits) list-set object->u8vector open-dummy
    open-event-queue open-file open-input-vector open-output-vector open-string open-u8vector open-udp open-vector open-vector-pipe
    output-port-byte-position output-port-char-position output-port-line output-port-width process-times processor-id processor? random-f64vector readtable-case-conversion?
    readtable-case-conversion?-set readtable-comment-handler readtable-comment-handler-set readtable-eval-allowed? readtable-eval-allowed?-set readtable-keywords-allowed?
    readtable-keywords-allowed?-set readtable-max-unescaped-char readtable-max-unescaped-char-set readtable-max-write-length readtable-max-write-length-set readtable-max-write-level
    readtable-max-write-level-set readtable-sharing-allowed? readtable-start-syntax readtable-start-syntax-set readtable-write-cdr-read-macros? readtable-write-cdr-read-macros?-set
    readtable-write-extended-read-macros? readtable-write-extended-read-macros?-set real-time round-remainder s16vector-append s16vector-concatenate s16vector-copy s16vector-copy! s16vector-fill!
    s16vector-set s16vector-shrink! s16vector-swap! s32vector-append s32vector-concatenate s32vector-copy s32vector-copy! s32vector-fill! s32vector-set s32vector-shrink! s32vector-swap!
    s64vector-append s64vector-concatenate s64vector-copy s64vector-copy! s64vector-fill! s64vector-set s64vector-shrink! s64vector-swap! s8vector-append s8vector-concatenate s8vector-copy
    s8vector-copy! s8vector-fill! s8vector-set s8vector-shrink! s8vector-swap! script sinh step string-contains-ci string-set string-swap! subf32vector subf32vector-fill! subf32vector-move!
    subf64vector subf64vector-fill! subf64vector-move! subs16vector subs16vector-fill! subs16vector-move! subs32vector subs32vector-fill! subs32vector-move! subs64vector subs64vector-fill!
    subs64vector-move! subs8vector subs8vector-fill! subs8vector-move! subu16vector subu16vector-fill! subu16vector-move! subu32vector subu32vector-fill! subu32vector-move! subu64vector
    subu64vector-fill! subu64vector-move! (rename missing:syntax->datum syntax->datum) (rename missing:syntax->list syntax->list) syntax->vector system-stamp system-version tanh thread (rename missing:thread-base-priority-set! thread-base-priority-set!) thread-group-resume! thread-group-suspend!
    thread-group-terminate! (rename missing:thread-priority-boost thread-priority-boost) (rename missing:thread-priority-boost-set! thread-priority-boost-set!) (rename missing:thread-quantum thread-quantum) (rename missing:thread-quantum-set! thread-quantum-set!) thread-resume! thread-state-running-processor thread-suspend! tty-mode-set!
    tty-text-attributes-set! tty-type-set! tty? u16vector-append u16vector-concatenate u16vector-copy u16vector-copy! u16vector-fill! u16vector-set u16vector-shrink! u16vector-swap! u32vector-append
    u32vector-concatenate u32vector-copy u32vector-copy! u32vector-fill! u32vector-set u32vector-shrink! u32vector-swap! u64vector-append u64vector-concatenate u64vector-copy u64vector-copy!
    u64vector-fill! u64vector-set u64vector-shrink! u64vector-swap! u8vector-set udp-destination-set! udp-read-subu8vector udp-read-u8vector udp-write-subu8vector udp-write-u8vector (rename missing:vector->bits vector->bits)
    vector-inc! vector-set with-input-from-process with-input-from-u8vector with-input-from-vector with-output-to-process with-output-to-u8vector with-output-to-vector write-shared (rename missing:write-simple write-simple) |##*|
    |##+| |##-| |##/| |##<=| |##<| |##=| |##>=| |##>| |##abort| |##abs| |##acosh| |##acos| |##address-infos| |##all-bits-set?| |##angle| |##any-bit-set?| |##any-bits-set?| |##any| |##append!|
    |##append-reverse!| |##append-reverse| |##apropos| |##arithmetic-shift| |##asinh| |##asin| |##atanh| |##atan| |##balanced-quotient| |##balanced-remainder| |##balanced/| |##bit-count|
    |##bit-field-any?| |##bit-field-clear| |##bit-field-every?| |##bit-field-replace-same| |##bit-field-replace| |##bit-field-reverse| |##bit-field-rotate| |##bit-field-set| |##bit-field| |##bit-set?|
    |##bit-swap| |##bitwise-andc1| |##bitwise-andc2| |##bitwise-and| |##bitwise-eqv| |##bitwise-fold| |##bitwise-for-each| |##bitwise-if| |##bitwise-ior| |##bitwise-merge| |##bitwise-nand|
    |##bitwise-nor| |##bitwise-orc1| |##bitwise-orc2| |##bitwise-unfold| |##boolean=?| |##boolean?| |##box| |##bytevector-append| |##bytevector-copy!| |##bytevector-copy| |##bytevector-length|
    |##bytevector-u8-ref| |##bytevector-u8-set!| |##bytevector?| |##bytevector| |##caaaar| |##caaadr| |##caaar| |##caadar| |##caaddr| |##caadr| |##cadaar| |##cadadr| |##cadar| |##caddar| |##cadddr|
    |##call-with-input-process| |##call-with-input-string| |##call-with-input-u8vector| |##call-with-input-vector| |##call-with-output-process| |##call-with-output-string|
    |##call-with-output-u8vector| |##call-with-output-vector| |##call-with-port| |##car+cdr| |##cdaaar| |##cdaadr| |##cdaar| |##cdadar| |##cdaddr| |##cdadr| |##cddaar| |##cddadr| |##cddar| |##cdddar|
    |##cddddr| |##ceiling-quotient| |##ceiling-remainder| |##ceiling/| |##ceiling| |##char-alphabetic?| |##char-ci<=?| |##char-ci>=?| |##char-ci>?| |##char-lower-case?| |##char-numeric?|
    |##char-ready?| |##char-set->list| |##char-set->string| |##char-set-adjoin!| |##char-set-adjoin| |##char-set-any| |##char-set-complement!| |##char-set-complement| |##char-set-contains?|
    |##char-set-copy| |##char-set-count| |##char-set-cursor-next| |##char-set-cursor| |##char-set-delete!| |##char-set-delete| |##char-set-diff+intersection!| |##char-set-diff+intersection|
    |##char-set-difference!| |##char-set-difference| |##char-set-every| |##char-set-filter!| |##char-set-filter| |##char-set-fold| |##char-set-for-each| |##char-set-hash| |##char-set-intersection!|
    |##char-set-intersection| |##char-set-map| |##char-set-ref| |##char-set-size| |##char-set-unfold!| |##char-set-unfold| |##char-set-union!| |##char-set-union| |##char-set-xor!| |##char-set-xor|
    |##char-set<=| |##char-set=| |##char-set?| |##char-set| |##char-upper-case?| |##char-whitespace?| |##char?| |##circular-list?| |##circular-list| |##clear-bit-field| |##command-args|
    |##command-line| |##command-name| |##compilation-target| |##complex?| |##concatenate!| |##concatenate| |##configure-command-string| |##conjugate| |##cons*| |##continuation-return|
    |##continuation?| |##copy-bit-field| |##copy-bit| |##cosh| |##cos| |##create-directory| |##create-fifo| |##create-link| |##create-temporary-directory| |##current-directory| |##current-error-port|
    |##current-input-port| |##current-output-port| |##current-processor| |##current-readtable| |##current-user-interrupt-handler| |##delete-directory| |##delete| |##denominator| |##digit-value|
    |##directory-files| |##display-exception| |##display| |##division| |##dotted-list?| |##drop-right!| |##drop-right| |##drop| |##eighth| |##eof-object?| |##eof-object| |##raise-type-exception| |##raise-range-exception| |##eq?-hash| |##equal?-hash|
    |##eqv?-hash| |##euclidean-quotient| |##euclidean-remainder| |##euclidean/| |##even?| |##every-bit-set?| |##every| |##exact->inexact| |##exact-integer-sqrt| |##exact-integer?| |##exact?| |##exact|
    |##exit| |##expt| |##exp| |##extract-bit-field| |##f32vector-append| |##f32vector-concatenate| |##f32vector-copy!| |##f32vector-copy| |##f32vector-fill!| |##f32vector-set| |##f32vector-shrink!|
    |##f32vector-swap!| |##f64vector->list| |##f64vector-append| |##f64vector-concatenate| |##f64vector-copy!| |##f64vector-copy| |##f64vector-fill!| |##f64vector-set| |##f64vector-shrink!|
    |##f64vector-swap!| |##fifth| |##file-info-attributes| |##file-info-last-access-time| |##file-info?| |##file-last-access-and-modification-times-set!| |##filter| |##finite?| |##first| |##flacosh|
    |##flacos| |##flasinh| |##flasin| |##flatanh| |##flatan| |##flcosh| |##flcos| |##fldenominator| |##fleven?| |##flexpm1| |##flexpt| |##flexp| |##flhypot| |##flilogb| |##flinteger?| |##fllog1p|
    |##fllog| |##flnumerator| |##flodd?| |##floor-quotient| |##floor-remainder| |##floor/| |##floor| |##flscalbn| |##flsinh| |##flsin| |##flsquare| |##fltanh| |##fltan| |##fold-right| |##fold|
    |##force-output| |##force| |##foreign-address| |##foreign?| |##fourth| |##fxabs| |##fxandc1| |##fxandc2| |##fxbit-count| |##fxeqv| |##fxfirst-set-bit| |##fxif| |##fxlength| |##fxnand| |##fxnor|
    |##fxorc1| |##fxorc2| |##fxsquare| |##fxwrap*| |##fxwrap+| |##fxwrap-| |##fxwrapabs| |##fxwraparithmetic-shift| |##fxwraplogical-shift-right| |##fxwrapquotient| |##fxwrapsquare| |##gcd|
    |##get-environment-variables| |##get-environment-variable| |##get-output-string| |##get-output-u8vector| |##get-output-vector| |##identity| |##imag-part| |##inexact->exact| |##inexact?|
    |##inexact| |##infinite?| |##input-port-byte-position| |##input-port-bytes-buffered| |##input-port-char-position| |##input-port-characters-buffered| |##input-port-column| |##input-port-line|
    |##input-port-readtable-set!| |##input-port-readtable| |##input-port-timeout-set!| |##input-port?| |##integer-length| |##integer-nth-root| |##integer-sqrt| |##integer?| |##lcm| |##length+|
    |##list->f64vector| |##list->string| |##list->table| |##list->u8vector| |##list-copy| |##list-ref| |##list-set!| |##list-set| |##list-sort!| |##list-sort| |##list-tabulate| |##list?| |##log|
    |##magnitude| |##make-bytevector| |##make-list| |##make-parameter| |##make-polar| |##make-rectangular| |##make-root-thread| |##make-table| |##max| |##min| |##modulo| |##nan?| |##negative?|
    |##newline| |##ninth| |##not-pair?| |##null-list?| |##numerator| |##object->string| |##object->u8vector| |##odd?| |##open-directory| |##open-dummy| |##open-event-queue| |##open-file|
    |##open-input-file| |##open-input-process| |##open-input-string| |##open-input-u8vector| |##open-input-vector| |##open-output-file| |##open-output-process| |##open-output-string|
    |##open-output-u8vector| |##open-output-vector| |##open-process| |##open-string-pipe| |##open-string| |##open-tcp-client| |##open-tcp-server| |##open-u8vector-pipe| |##open-u8vector| |##open-udp|
    |##open-vector-pipe| |##open-vector| |##output-port-byte-position| |##output-port-char-position| |##output-port-column| |##output-port-line| |##output-port-readtable-set!|
    |##output-port-readtable| |##output-port-timeout-set!| |##output-port-width| |##output-port?| |##partition!| |##partition| |##path-directory| |##path-expand| |##path-extension| |##path-normalize|
    |##path-strip-directory| |##path-strip-extension| |##path-strip-trailing-directory-separator| |##path-strip-volume| |##path-volume| |##peek-char| |##peek-u8| |##port?| |##positive?|
    |##pretty-print| |##println| |##print| |##process-pid| |##process-statistics| |##process-status| |##process-times| |##promise?| |##proper-list?| |##quotient| |##rational?| |##rationalize| |##read-all|
    |##read-bytevector!| |##read-char| |##read-file-string-list| |##read-file-string| |##read-file-u8vector| |##read-substring| |##read-subu8vector| |##read-u8| |##readtable?| |##read| |##real-part|
    |##real?| |##remainder| |##remove| |##remq| |##replace-bit-field| |##reverse!| |##round-quotient| |##round-remainder| |##round/| |##round| |##s16vector-append| |##s16vector-concatenate|
    |##s16vector-copy!| |##s16vector-copy| |##s16vector-fill!| |##s16vector-set| |##s16vector-shrink!| |##s16vector-swap!| |##s32vector-append| |##s32vector-concatenate| |##s32vector-copy!|
    |##s32vector-copy| |##s32vector-fill!| |##s32vector-set| |##s32vector-shrink!| |##s32vector-swap!| |##s64vector-append| |##s64vector-concatenate| |##s64vector-copy!| |##s64vector-copy|
    |##s64vector-fill!| |##s64vector-set| |##s64vector-shrink!| |##s64vector-swap!| |##s8vector-append| |##s8vector-concatenate| |##s8vector-copy!| |##s8vector-copy| |##s8vector-fill!|
    |##s8vector-set| |##s8vector-shrink!| |##s8vector-swap!| |##second| |##seventh| |##sinh| |##sin| |##sixth| |##split-at!| |##split-at| |##sqrt| |##square| |##string-ci<=?| |##string-ci<?|
    |##string-ci=?-hash| |##string-ci>=?| |##string-ci>?| |##string-concatenate| |##string-contains-ci| |##string-copy!| |##string-fill!| |##string-foldcase| |##string-prefix-ci?|
    |##string-prefix-length-ci| |##string-prefix-length| |##string-set| |##string-suffix-ci?| |##string-suffix-length-ci| |##string-suffix-length| |##string-swap!| |##subf32vector-fill!|
    |##subf32vector-move!| |##subf32vector| |##subf64vector-fill!| |##subf64vector-move!| |##subf64vector| |##subs16vector-fill!| |##subs16vector-move!| |##subs16vector| |##subs32vector-fill!|
    |##subs32vector-move!| |##subs32vector| |##subs64vector-fill!| |##subs64vector-move!| |##subs64vector| |##subs8vector-fill!| |##subs8vector-move!| |##subs8vector| |##substring-fill!|
    |##subu16vector-fill!| |##subu16vector-move!| |##subu16vector| |##subu32vector-fill!| |##subu32vector-move!| |##subu32vector| |##subu64vector-fill!| |##subu64vector-move!| |##subu64vector|
    |##subu8vector-fill!| |##subvector-fill!| |##subvector| |##symbol=?| |##system-stamp| |##system-type-string| |##system-type| |##system-version-string| |##system-version| |##table->list|
    |##table-copy| |##table-for-each| |##table-length| |##table-merge!| |##table-merge| |##table-search| |##table?| |##take!| |##take-right| |##take| |##tanh| |##tan| |##tenth| |##test-bit-field?|
    |##third| |##thread-base-priority-set!| |##thread-mailbox-extract-and-rewind| |##thread-mailbox-rewind| |##thread-priority-boost-set!| |##thread-quantum-set!| |##thread-resume!|
    |##thread-suspend!| |##thread| |##truncate-quotient| |##truncate-remainder| |##truncate/| |##truncate| |##tty-text-attributes-set!| |##tty-type-set!| |##tty?| |##u16vector-append|
    |##u16vector-concatenate| |##u16vector-copy!| |##u16vector-copy| |##u16vector-fill!| |##u16vector-set| |##u16vector-shrink!| |##u16vector-swap!| |##u32vector-append| |##u32vector-concatenate|
    |##u32vector-copy!| |##u32vector-copy| |##u32vector-fill!| |##u32vector-set| |##u32vector-shrink!| |##u32vector-swap!| |##u64vector-append| |##u64vector-concatenate| |##u64vector-copy!|
    |##u64vector-copy| |##u64vector-fill!| |##u64vector-set| |##u64vector-shrink!| |##u64vector-swap!| |##u8-ready?| |##u8vector-concatenate| |##u8vector-set| |##u8vector-swap!|
    |##udp-read-subu8vector| |##udp-read-u8vector| |##udp-write-subu8vector| |##udp-write-u8vector| |##uninterned-symbol?| |##values| |##vector-append| |##vector-concatenate| |##vector-copy!|
    |##vector-inc!| |##vector-set| |##vector-swap!| |##with-input-from-file| |##with-input-from-port| |##with-input-from-process| |##with-input-from-string| |##with-input-from-u8vector|
    |##with-input-from-vector| |##with-output-to-file| |##with-output-to-port| |##with-output-to-process| |##with-output-to-string| |##with-output-to-u8vector| |##with-output-to-vector|
    |##write-bytevector| |##write-file-string-list| |##write-file-string| |##write-file-u8vector| |##write-shared| |##write-simple| |##write-substring| |##write-u8| |##xcons| |##zero?|
    open-tcp-client open-tcp-server tcp-server-socket-info tcp-client-self-socket-info tcp-client-peer-socket-info tcp-client-local-socket-info socket-info? socket-info-family socket-info-port-number socket-info-address open-string-pipe current-thread-group |##make-repl-channel-ports| macro-repl-channel-last-owner-set! macro-repl-channel-input-port macro-repl-channel-output-port macro-repl-channel-error-port |##default-thread-make-repl-channel| |##thread-make-repl-channel-set!| |##thread-repl-channel-get!| |##repl-input-port| |##repl-output-port| |##repl-error-port| |##repl-channel-acquire-ownership!| |##repl-channel-release-ownership!| |##repl-channel-newline| |##repl-channel-really-exit?| |##repl-channel-display-monoline-message| |##repl-channel-display-multiline-message| |##repl-channel-read-command| |##repl-channel-write-results| macro-repl-context-level macro-repl-context-depth macro-repl-context-cont macro-repl-context-initial-cont macro-repl-context-reason macro-repl-context-prev-level macro-repl-context-prev-depth |##repl-debug| |##default-repl-context-prompt| |##repl-context-prompt| |##repl-context-prompt-set!| |##repl-context-command-set!| |##repl-context-return| |##default-repl-context-command| |##repl-cmd-d| |##user-interrupt!| |##user-interrupt-current-thread!| |##read-six| |##cte-top-cte| |##macro-lookup| |##macro-expand| |##continuation-first-frame| |##continuation-next-frame| |##continuation-creator| |##thread-continuation-capture| |##cmd-b| |##cmd-y| |##cmd-i| |##cmd-e| |##cmd-st|

    cfun-conversion-exception-arguments cfun-conversion-exception-code cfun-conversion-exception-message cfun-conversion-exception-procedure cfun-conversion-exception? deadlock-exception?
    inactive-thread-exception-arguments inactive-thread-exception-procedure inactive-thread-exception? initialized-thread-exception-arguments initialized-thread-exception-procedure
    initialized-thread-exception? invalid-hash-number-exception-arguments invalid-hash-number-exception-procedure invalid-hash-number-exception? invalid-utf8-encoding-exception-arguments
    invalid-utf8-encoding-exception-procedure invalid-utf8-encoding-exception? keyword-expected-exception-arguments keyword-expected-exception-procedure keyword-expected-exception?
    length-mismatch-exception-arg-id length-mismatch-exception-arguments length-mismatch-exception-procedure length-mismatch-exception? mailbox-receive-timeout-exception-arguments
    mailbox-receive-timeout-exception-procedure mailbox-receive-timeout-exception? module-not-found-exception-arguments module-not-found-exception-procedure module-not-found-exception?
    multiple-c-return-exception? noncontinuable-exception-reason noncontinuable-exception? nonempty-input-port-character-buffer-exception-arguments
    nonempty-input-port-character-buffer-exception-procedure nonempty-input-port-character-buffer-exception? nonprocedure-operator-exception-code nonprocedure-operator-exception-rte
    not-in-compilation-context-exception-arguments not-in-compilation-context-exception-procedure not-in-compilation-context-exception? number-of-arguments-limit-exception-arguments
    number-of-arguments-limit-exception-procedure number-of-arguments-limit-exception? permission-denied-exception-arguments permission-denied-exception-procedure permission-denied-exception?
    rpc-remote-error-exception-arguments rpc-remote-error-exception-message rpc-remote-error-exception-procedure rpc-remote-error-exception? scheduler-exception-reason scheduler-exception?
    sfun-conversion-exception-arguments sfun-conversion-exception-code sfun-conversion-exception-message sfun-conversion-exception-procedure sfun-conversion-exception?
    stack-overflow-exception? started-thread-exception-arguments started-thread-exception-procedure started-thread-exception? unbound-global-exception-code unbound-global-exception-rte
    unbound-key-exception-arguments unbound-key-exception-procedure unbound-key-exception? unbound-serial-number-exception-arguments unbound-serial-number-exception-procedure
    unbound-serial-number-exception? uninitialized-thread-exception-arguments uninitialized-thread-exception-procedure uninitialized-thread-exception?
    unknown-keyword-argument-exception-arguments unknown-keyword-argument-exception-procedure unknown-keyword-argument-exception? unterminated-process-exception-arguments
    unterminated-process-exception-procedure unterminated-process-exception? wrong-number-of-values-exception-vals wrong-number-of-values-exception? wrong-processor-c-return-exception?)
  (import (prefix (only (scheme base) define-values let-values let*-values) r7:)
          (rename (except (scheme base) define-values let-values let*-values call/cc call-with-current-continuation make-parameter open-input-string)
                  (values r7:values) (expt r7:expt) (call-with-values r7:call-with-values) (equal? r7:equal?) (member r7:member) (utf8->string r7:utf8->string) (write-char r7:write-char) (write-string r7:write-string) (newline r7:newline) (write-u8 r7:write-u8) (write-bytevector r7:write-bytevector) (char-ready? r7:char-ready?) (read-string r7:read-string) (peek-u8 r7:peek-u8) (read-u8 r7:read-u8) (u8-ready? r7:u8-ready?) (read-bytevector! r7:read-bytevector!) (read-bytevector r7:read-bytevector) (assoc r7:assoc) (number->string r7:number->string) (get-output-string r7:get-output-string) (floor/ r7:floor/) (truncate/ r7:truncate/) (exact-integer-sqrt r7:exact-integer-sqrt) (get-output-bytevector r7:get-output-bytevector)
                  (read-line r7:read-line) (port? r7:port?) (read-char r7:read-char) (peek-char r7:peek-char) (close-port r7:close-port) (close-input-port r7:close-input-port) (close-output-port r7:close-output-port) (output-port? r7:output-port?) (input-port? r7:input-port?) (binary-port? r7:binary-port?))
          (prefix (only (scheme base) call/cc make-parameter) r7:)
          (prefix (only (scheme lazy) force make-promise) r7:) (only (scheme lazy) delay promise?) (scheme complex) (scheme char) (scheme cxr) (rename (except (scheme file) open-input-file call-with-input-file call-with-output-file delete-file) (open-output-file r7:open-output-file) (file-exists? r7:file-exists?) (open-binary-input-file r7:open-binary-input-file) (open-binary-output-file r7:open-binary-output-file)) (rename (scheme inexact) (log r7:log) (atan r7:atan)) (scheme time)
          (scheme case-lambda) (prefix (only (scheme write) write display) r7:) (rename (scheme process-context) (get-environment-variables r7:get-environment-variables))
          (rename (only (srfi 1) car+cdr partition partition! split-at split-at!) (car+cdr r1:car+cdr) (partition r1:partition) (partition! r1:partition!) (split-at r1:split-at) (split-at! r1:split-at!)) (only (srfi 1) last-pair take! take-right drop-right! third fourth fifth sixth seventh eighth ninth tenth append! append-reverse! length+ xcons not-pair? null-list? proper-list? dotted-list? circular-list? circular-list concatenate! list= any concatenate count delete! every filter! first fold fold-right remove remove! second) (only (srfi 133) vector-unfold vector-unfold-right vector-swap! vector-concatenate vector-cumulate vector-any vector-every vector-fold vector-fold-right)
          (srfi 69) (only (srfi 160 f64) f64vector f64vector? f64vector-length f64vector-ref f64vector-set! make-f64vector f64vector->list)
          (prefix (only (tower threads) thread-yield thread-interrupt! new-mutex mutex-lock! mutex-unlock!) t:)
          (prefix (only (tower core) %new-thread %begin-thread! %report-failure %rewind! %winds thread-result set-thread-result! set-thread-pending! thread-waiting thread-more
                        thread-slot set-thread-slot! %abandon! %abandon-all! %own! %end-thread %enter-mutex! %unlock! %wait-until %wait-for-end %late? %from-now %queue-add %no-queue %queue-empty?
                        %notify-one! %notify-all! %adopt!) t:) (prefix (srfi 18) s:)
          (only (tower declare) declare) (only (tower host) define-host host-declare host-value? host-address host-release! host-released?) (prefix (only (scheme eval) eval) r7:) (prefix (only (scheme load) load) r7:) (only (scheme repl) interaction-environment)
          (rename (only (srfi 151) bitwise-not bitwise-xor first-set-bit bit-count bitwise-nand bitwise-nor bitwise-andc1 bitwise-andc2 bitwise-orc1 bitwise-orc2 bitwise-eqv bitwise-if any-bit-set? every-bit-set? bit-field copy-bit bitwise-and bitwise-ior arithmetic-shift) (bitwise-and integer:and) (bitwise-ior integer:ior) (arithmetic-shift integer:shift))
          (only (tower core) %closure-parts %interned-symbol %bytes-address %bytes-double %set-bytes-double! %bytes-float %set-bytes-float!)
          (rename (only (tower core) %wasm-checkpoint %range-size %index? %set-byte! %byte %vector-index? %bytes-index? %find-cycles %find-labels identity-ref identity-set! eof-object? %vector-length string? bignum? char? %string-length %thread %gambit-heartbeat! %gambit-beat %set-dynamic! %record-word-cas! %hold! %let-go! make-%number-vector %number-vector? %number-vector-kind %number-vector-elements set-%number-vector-elements! %keyword? %string->keyword %keyword->string make-%keyword %keywords %find-keyword %gambit-unit %wasm-load-file wait-for-input table-ref %special %special? %named-special %car %cdr %set-car! %set-cdr! void eof-object %record-word %set-record-word! fixnum? flonum? record? %record %make-record %convert %dynamic %with-binding %handlers
                        %wrap+ %wrap- %wrap* %fx+ %fx- %fx* %fx= %fx< %fx> %fx<= %fx>= %fxand %fxor %fxxor %fxquotient %fxremainder shift-left shift-right symbol-hash make-symbol symbol-name
                        procedure-name condition? condition-kind condition-message condition-irritants
                        run-program list-directory wait-for-input wait-for-output %gc-count %usage call/cc continuation-frames frame-name frame-position frame-variables)
                  (call/cc core:call/cc)
                  (%car |##car|) (%cdr |##cdr|) (%set-car! |##set-car!|) (%set-cdr! |##set-cdr!|) (void |##void|) (eof-object |##eof|) (eof-object? |##eof-object?|)
                  (%vector-index? |##vector-index?|) (%bytes-index? |##u8vector-index?|) (%byte |##u8vector-ref|) (string? |##u8vector?|) (%string-length |##u8vector-length|) (bignum? |##bignum?|) (char? |##char?|)
                  (%record-word |##vector-ref|)
                  (%wrap+ |##fx+|) (%wrap- |##fx-|) (%wrap* |##fx*|) (%fx= |##fx=|) (%fx< |##fx<|) (%fx> |##fx>|) (%fx<= |##fx<=|) (%fx>= |##fx>=|) (%fxand |##fxand|) (%fxor |##fxior|) (%fxxor |##fxxor|)                   (%fx+ fx+) (%fx- fx-) (%fx* fx*) (record? tower:record?) (symbol-hash tower:symbol-hash) (%keyword? keyword?) (table-ref tower:table-ref) (make-symbol tower:make-symbol)
))
  (begin (define (void) (|##void|)))
  (begin                                 ; several values of Gambit are one object: these forms take them apart as R7RS's take apart several
    (define (several thunk) (let ((x (thunk))) (if (|##values?| x) (apply r7:values (|##vector->list| x)) x)))
    (define-syntax define-values (syntax-rules () ((_ formals e) (r7:define-values formals (several (lambda () e))))))
    (define-syntax let-values (syntax-rules () ((_ ((formals e) ...) body ...) (r7:let-values ((formals (several (lambda () e))) ...) body ...))))
    (define-syntax let*-values
      (syntax-rules () ((_ () body ...) (let () body ...)) ((_ (first more ...) body ...) (let-values (first) (let*-values (more ...) body ...))))))
  (begin (define (%gambit-wasm-load-file bytes) (%wasm-load-file bytes))          ; --files (modules.py): only programs that have them call these
         (define (%gambit-wait-file n) (wait-for-input (+ #x1000000 n)))
         (define (%gambit-checkpoint) (%wasm-checkpoint)))                        ; --snapshot: only programs built with it call this
  (include "gambit-data.scm")
  (include "gambit-kernel.scm")
  (include "gambit-control.scm")
  (include "gambit-exceptions.scm")
  (include "gambit-missing.scm")
  (include "gambit-threads.scm")
  (include "gambit-io.scm")
  (include "gambit-read.scm")
  (include "gambit-infix.scm")
  (include "gambit-eval.scm")
  (include "gambit-vectors.scm")
  (include "gambit-more.scm")
  (include "gambit-repl.scm")
  (include "gambit-js.scm")
  (include "gambit-inline.scm")
  (include "gambit-start.scm"))
