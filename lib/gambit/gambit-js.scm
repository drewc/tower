;;; gambit-js.scm -- part of gambit.sld: JavaScript in Gerbil programs, as Gambit's target js has it: (##inline-host-expression "code with @1@" argument).
;;; Only programs in WebAssembly can do this, by the operation %javascript. What the bytes mean is said in runtime/wasm/tower.js.

(define-host (javascript (request any) (buffers any)) int (c "(void)request, (void)buffers, -1") (wasm "(%javascript request buffers)"))

;; An object of JavaScript is a `js' value of (tower host): the same object is the same value, and the collector releases it.
;; A procedure that calls a function of JavaScript has it in a record that it captures: no table, so both go when the procedure does.
(define-record-type js-called (make-js-called function) js-called? (function js-called-function))
;; What JavaScript holds of ours, by a number: values that it only passes on, and procedures, which it has as functions. It says when it has dropped one.
(define held-numbers #f)                              ; made at the first use: a program that never gives anything to JavaScript has no tables
(define held-adapters #f)
(define held-values #f)
(define (held-tables!)
  (if (not held-numbers)
      (begin (set! held-numbers (make-hash-table eq?)) (set! held-values (make-hash-table eqv?))
             (set! held-adapters (make-hash-table eqv?)) (set! held-pinned (make-hash-table eqv?)))))
(define held-last 0)
;; A number is pinned while it is on its way to JavaScript: a report that JavaScript has dropped it may be from before. No other thread runs while
;; hold and unpin look and change (%hold!): not a mutex, as a call from JavaScript may want them, and then no thread can switch.
(define held-pinned #f)                            ; number -> how many times; made by held-tables!
(define js-sync-used #f)                             ; is there a function that may call us during a call?
(define-record-type scheme-box (scheme value) scheme-box? (value scheme-value))     ; (scheme x): x as it is, not converted

(define (hold x)                                     ; the number of x, pinned: (unpin n) when JavaScript has it
  (%hold!)
  (held-tables!)
  (let drop () (let ((n (js-dropped)))
                 (if (> n 0)
                     (begin (if (not (hash-table-ref/default held-pinned n #f))
                                (begin (hash-table-delete! held-numbers (hash-table-ref/default held-values n #f))
                                       (hash-table-delete! held-values n) (hash-table-delete! held-adapters n)))
                            (drop)))))
  (let ((n (or (hash-table-ref/default held-numbers x #f)
               (begin (set! held-last (+ held-last 1)) (hash-table-set! held-numbers x held-last) (hash-table-set! held-values held-last x) held-last))))
    (hash-table-set! held-pinned n (+ 1 (hash-table-ref/default held-pinned n 0)))
    (%let-go!)
    n))
(define (unpin n)
  (%hold!)
  (held-tables!)
  (let ((count (- (hash-table-ref/default held-pinned n 1) 1)))
    (if (= count 0) (hash-table-delete! held-pinned n) (hash-table-set! held-pinned n count)))
  (%let-go!))

(cond-expand
  (,(compilation-target? js)
   (define js-foreign? host-value?)
   ;; As with Gambit: of a name's addresses of both kinds, node gives IPv4 first (many programs listen there only, and who asks takes the first).
   ;; Only in a program for Gambit, and nothing in a browser.
   (define-host (js-ipv4-first) void (js "globalThis.process?.getBuiltinModule?.('node:dns')?.setDefaultResultOrder?.('ipv4first');"))
   (js-ipv4-first)
   (define-host (js-take (n int)) (maybe js) (js "return globalThis.tower$text.taken(n);"))
   (define-host (js-give (object js)) int (js "return globalThis.tower$text.give(object);"))
   (define-host (js-dropped) int (js "return globalThis.tower$text.dropped();"))
   ;; A procedure of ours as a function: it gets the arguments in a box, and leaves the result or the error there.
   (define-host (js-wrapper (f (function (js) bool)) (sync bool) (n int)) js (js "return globalThis.tower$text.wrap(f, sync, n);"))
   ;; (js-sync procedure): `sync', so that it answers at once also from an event, when the program is not in a call
   (define-host (js-wrapper-now (f (function (js) bool sync))) js (js "return globalThis.tower$text.wrap(f, true, 0);"))
   (define-host (js-box-arguments (box js)) int (js "const t = globalThis.tower$text; return t.keep(t.names.host2scm(box.args));"))
   (define-host (js-box-result (box js) (h int)) void (js "const t = globalThis.tower$text; box.result = t.names.scm2host(t.stored(h));"))
   (define-host (js-box-failed (box js) (h int)) void (js "const t = globalThis.tower$text; box.failed = true; box.error = t.names.scm2host(t.stored(h));"))
   (define-host (js-box-error (box js) (message string) (n int)) void
     (js "const t = globalThis.tower$text; box.failed = true; box.error = Object.defineProperty(new Error(message.trim()), 'scheme', { value: t.ref(n), writable: true, configurable: true });"))
   (define-host (js-apply-now (h int)) int calls-back (js "return globalThis.tower$text.apply(h);"))
   ;; bodies that the compiler writes out, so that a page needs no new Function; it has 1, with no parent
   (define-host (js-pid) int (js "return globalThis.process?.pid ?? 1;"))
   (define-host (js-ppid) int (js "return globalThis.process?.ppid ?? 0;"))
   ;; An exception of the procedure goes to JavaScript. guard, not with-exception-catcher: what leaves a dynamic-wind through that is a continuation,
   ;; which a call from JavaScript cannot call; a guard only exits.
   (define (js-adapter procedure)
     (lambda (box)
       (guard (e (#t (if (js-foreign? e)
                         (js-box-failed box (js-send (vector #t 0 e)))
                         (let ((n (hold e))) (js-box-error box (js-message e) n) (unpin n)))
                     #t))
         (let ((arguments (vector->list (js-send (vector #t 1 (js-box-arguments box))))))
           (js-box-result box (js-send (vector #t 0 (apply procedure arguments))))
           #t))))
   ;; A field of a structure by its name, or #f: so are message and irritants found in an error of Gerbil, which is an object of its class Error
   (define (js-field x name)
     (and (|##structure?| x)
          (let up ((type (|##structure-type| x)) (all '()))       ; all: the fields of each type, the super type's first
            (if type
                (up (|##type-super| type) (cons (|##type-fields| type) all))
                (let find ((all all) (before 1))
                  (and (pair? all)
                       (let ((fields (car all)))
                         (let loop ((i 0))
                           (cond ((= (* 3 i) (vector-length fields)) (find (cdr all) (+ before i)))
                                 ((eq? (vector-ref fields (* 3 i)) name) (list (|##vector-ref| x (+ before i))))
                                 (else (loop (+ i 1))))))))))))
   ;; As Gerbil's std/js says it on Gambit's JavaScript: the message and the irritants of an error
   (define (js-message e)
     (let ((port (open-output-string)))
       (define (error-text message irritants)
         (display message port) (for-each (lambda (x) (write-char #\space port) (write x port)) irritants))
       (let ((message (js-field e 'message)) (irritants (js-field e 'irritants)))
         (cond ((error-object? e) (error-text (error-object-message e) (error-object-irritants e)))
               ((and message irritants) (error-text (car message) (if (list? (car irritants)) (car irritants) '())))
               (else (display "raised: " port) (write e port))))
       (get-output-string port)))
   ;; The same procedure gives the same function, as long as JavaScript holds it
   (define (js-function-of procedure)
     (let* ((n (hold procedure))
            (adapter (or (hash-table-ref/default held-adapters n #f)
                         (let ((a (js-adapter procedure))) (hash-table-set! held-adapters n a) a)))
            (f (js-wrapper adapter #f n)))
       (unpin n)
       f))
   (define (js-make-sync procedure)
     (set! js-sync-used #t)
     (js-procedure (js-wrapper-now (js-adapter procedure)))))
  (else
   (define (js-foreign? x) #f)
   (define (js-take n) #f)
   (define (js-give x) 0)
   (define (js-dropped) 0)
   (define (js-function-of procedure) (error "there is no JavaScript here"))
   (define (js-make-sync procedure) procedure)
   (define (js-apply-now h) (error "there is no JavaScript here"))
   (define (js-pid) 1)
   (define (js-ppid) 0)))
(define js-codes #f)                                  ; code: its number; made by the first js-code, so that no program keeps equal? for it

;; The bytes of the request are written here, into one bytevector that grows: a call of a port for each byte costs far more.
(define (js-request values)                          ; the bytes, a vector of the bytevectors, which are not copied, what is held, and
  (let ((out (make-bytevector 128)) (at 0) (buffers '()) (count 0) (held '()) (vectors '()))  ; what JavaScript may write to, in order
    (define (room n)                                 ; the place of the next n bytes
      (let ((start at) (end (+ at n)))
        (if (> end (bytevector-length out))
            (let ((more (make-bytevector (max end (* 2 (bytevector-length out))))))
              (bytevector-copy! more 0 out 0 start)
              (set! out more)))
        (set! at end)
        start))
    (define (write-byte b) (let ((i (room 1))) (bytevector-u8-set! out i b)))
    (define (write-bytes b) (let ((i (room (bytevector-length b)))) (bytevector-copy! out i b)))
    (define (letter c) (write-byte (char->integer c)))
    (define (number n)
      (let ((i (room 4)))
        (if (<= 0 n 255)                             ; most are lengths
            (begin (bytevector-u8-set! out i n) (bytevector-u8-set! out (+ i 1) 0)
                   (bytevector-u8-set! out (+ i 2) 0) (bytevector-u8-set! out (+ i 3) 0))
            (let ((n (if (< n 0) (+ n 4294967296) n)))
              (bytevector-u8-set! out i (remainder n 256)) (bytevector-u8-set! out (+ i 1) (remainder (quotient n 256) 256))
              (bytevector-u8-set! out (+ i 2) (remainder (quotient n 65536) 256)) (bytevector-u8-set! out (+ i 3) (quotient n 16777216))))))
    (define (text kind s) (let ((b (string->utf8 s))) (letter kind) (number (bytevector-length b)) (write-bytes b)))
    (define (numbers x kind b) (set! vectors (cons x vectors)) (letter #\T) (number kind) (number (bytevector-length b)) (write-bytes b))
    (define (by-number kind x) (let ((n (hold x))) (set! held (cons n held)) (letter kind) (number n)))
    (define (put x)
      (cond ((fixnum? x) (if (<= -2147483648 x 2147483647) (begin (letter #\i) (number x)) (text #\n (number->string x))))
            ((string? x) (text #\s x))
            ((bytevector? x) (letter #\b) (number count) (set! buffers (cons x buffers)) (set! count (+ count 1)) (set! vectors (cons x vectors)))
            ((boolean? x) (letter (if x #\t #\f)))
            ((null? x) (letter #\0))
            ((js-foreign? x) (letter #\g) (number (js-give x)))
            ((number? x) (if (and (exact? x) (integer? x)) (text #\n (number->string x)) (text #\d (r7:number->string (inexact x)))))
            ((symbol? x) (text #\y (symbol->string x)))
            ((keyword? x) (text #\k (keyword->string x)))
            ((char? x) (letter #\h) (number (char->integer x)))       ; scm2host makes its code of it, as in Gambit
            ((f64vector? x) (numbers x 29 (f64-bytes x)))
            ((and (number-vector? x) (< (number-vector-kind x) 27)) (numbers x (number-vector-kind x) (number-vector-bytes x)))
            ((eq? x (|##void|)) (letter #\v))
            ((eq? x absent) (letter #\a))
            ((vector? x) (letter #\#) (number (vector-length x)) (vector-for-each put x))
            ;; one walk along the pairs; what ends them says which letter it was
            ((and (pair? x) (js-chain-length x))
             => (lambda (n)
                  (let ((mark (room 1)))
                    (number n)
                    (let loop ((l x))
                      (if (pair? l)
                          (begin (put (car l)) (loop (cdr l)))
                          (begin (if (not (null? l)) (put l))
                                 (bytevector-u8-set! out mark (char->integer (if (null? l) #\( #\.)))))))))
            ((procedure? x) (letter #\F) (number (js-give (or (js-function-under x) (js-function-of x)))))
            ((scheme-box? x) (by-number #\S (scheme-value x)))
            (else (by-number #\S x))))
    (put values)
    (vector (bytevector-copy out 0 at) (list->vector (reverse buffers)) held (reverse vectors))))

(define (js-chain-length x)                              ; the pairs of an improper list; #f if it goes round
  (let loop ((l x) (slow x) (n 0))
    (cond ((not (pair? l)) n)
          ((and (> n 0) (even? n) (eq? l (cdr slow))) #f)
          (else (loop (cdr l) (if (and (> n 0) (even? n)) (cdr slow) slow) (+ n 1))))))

(define (js-value b start vectors)                   ; what the bytes b say from start on; vectors: those of the call, for a promise
  (let ((at start))
    (define (byte) (let ((x (bytevector-u8-ref b at))) (set! at (+ at 1)) x))
    (define (number)
      (let* ((a (byte)) (b (byte)) (c (byte)) (d (byte)) (n (+ a (* 256 b) (* 65536 c) (* 16777216 d)))) (if (>= n 2147483648) (- n 4294967296) n)))
    (define (part) (let* ((n (number)) (start at)) (set! at (+ at n)) (bytevector-copy b start at)))
    (define (text) (utf8->string (part)))
    (define (many) (let loop ((n (number)) (l '())) (if (= n 0) (reverse l) (loop (- n 1) (cons (value) l)))))
    (define (value)
      (case (integer->char (byte))
        ((#\i) (number)) ((#\n) (string->number (text))) ((#\d) (inexact (string->number (text))))
        ((#\s) (text)) ((#\y) (string->symbol (text))) ((#\k) (string->keyword (text))) ((#\c) (string-ref (text) 0))
        ((#\b) (part)) ((#\t) #t) ((#\f) #f) ((#\v) (|##void|)) ((#\a) absent) ((#\0) '())
        ((#\() (many)) ((#\#) (list->vector (many)))
        ((#\.) (let* ((items (many)) (tail (value))) (append items tail)))
        ((#\T) (let ((kind (number))) (bytes->number-vector kind (part))))
        ((#\o) (js-take (number)))
        ((#\p) (js-procedure (js-take (number))))
        ((#\q) (held-tables!) (hash-table-ref/default held-values (number) #f))
        ((#\w) (js-wait (number) vectors))
        (else (error (text)))))      ; an error of JavaScript: its name and message, as in Gambit
    (value)))

;; What JavaScript has written to vectors of the call comes first in an answer: the letter u, the place of the vector among them, where, how many
;; bytes, and those. The result is where the rest begins.
(define (js-written answer vectors)
  (let loop ((at 0))
    (if (not (= (bytevector-u8-ref answer at) 117))
        at
        (let ((x (list-ref vectors (js-number answer (+ at 1)))) (start (js-number answer (+ at 5))) (n (js-number answer (+ at 9))) (from (+ at 13)))
          (cond ((bytevector? x) (bytevector-copy! x start answer from (+ from n)))
                ((f64vector? x)
                 (do ((i 0 (+ i 8))) ((= i n)) (f64vector-set! x (quotient (+ start i) 8) (%bytes-double answer (+ from i)))))
                (else
                 (let* ((kind (number-vector-kind x)) (w (number-width kind))
                        (new (number-vector-elements (bytes->number-vector kind (bytevector-copy answer from (+ from n))))))
                   (vector-copy! (number-vector-elements x) (quotient start w) new))))
          (loop (+ from n))))))
(define (js-send values . vectors)                   ; vectors: those of an earlier request, which the answer may write to
  (let ((request (js-request values)))
    (js-send-request request (if (null? vectors) (vector-ref request 3) (car vectors)))))
(define (js-send-request request vectors)
  (let ((n (javascript (vector-ref request 0) (vector-ref request 1))))
    (for-each unpin (vector-ref request 2))
    (define (byte k) (remainder (quotient n k) 256))
    (if (< n 0) (error "there is no JavaScript here"))
    (let ((answer (make-bytevector (max 4 (js-number (vector-ref request 0) 0)) 0)))      ; n is the number of the answer: other threads may ask, too
      (do ((i 0 (+ i 1)) (k 1 (* 256 k))) ((= i 4)) (bytevector-u8-set! answer i (byte k)))
      ;; Until the answer is read, JavaScript holds what it speaks of; then we must read it before another thread takes a report that
      ;; it has been dropped. A promise ('w') and an error ('!') have nothing of ours, and waiting needs other threads.
      (%hold!)
      (javascript answer #f)
      (let ((start (js-written answer vectors)))
        (if (memv (bytevector-u8-ref answer start) '(119 33))
            (begin (%let-go!) (js-value answer start vectors))
            (let ((value (with-exception-catcher (lambda (e) (%let-go!) (raise e))     ; an answer that means nothing
                                                 (lambda () (js-value answer start vectors)))))
              (%let-go!)
              value))))))
(define (js-store x)                                 ; x as an argument that is given later: (its number . its vectors)
  (let* ((request (js-request (vector #t 0 x))) (vectors (vector-ref request 3)))
    (cons (js-send-request request vectors) vectors)))
(define (js-number b at) (let loop ((i 3) (n 0)) (if (< i 0) n (loop (- i 1) (+ (* 256 n) (bytevector-u8-ref b (+ at i)))))))
(define (js-wait promise vectors)          ; for the loader, waiting for it is waiting for this input. Other threads run meanwhile
  (waiting promise #f (wait-for-input (+ 16777216 promise)))
  (js-send (vector #f promise) vectors))
(define (js-procedure f)                            ; a new one each time, as in Gambit
  (let ((called (make-js-called f)))
    (lambda arguments (js-call-function (js-called-function called) arguments))))
(define (js-function-under p)                       ; the function p calls, if it is such a procedure; else #f
  (let ((parts (%closure-parts p)))
    (let loop ((i (- (vector-length parts) 1)))
      (cond ((< i 1) #f)
            ((js-called? (vector-ref parts i)) (js-called-function (vector-ref parts i)))
            (else (loop (- i 1)))))))
;; While a function of (js-sync ...) exists, any call may come back to us during the call: then it is a body of define-host with calls-back.
(define (js-call-function f arguments)
  (if (and js-sync-used (not (memp-bytevector? arguments)))
      (let* ((stored (js-store (list->vector (cons f arguments)))) (n (js-apply-now (car stored))))
        (js-send (vector #t (if (< n 0) 2 1) (abs n)) (cdr stored)))
      (js-send (list->vector (cons f arguments)))))
(define (memp-bytevector? l) (and (pair? l) (or (bytevector? (car l)) (memp-bytevector? (cdr l)))))
(define (js-code code statement?)
  (or (hash-table-ref/default (or js-codes (begin (set! js-codes (make-hash-table equal?)) js-codes)) code #f)
      (let ((n (js-send (vector code statement?)))) (hash-table-set! js-codes code n) n)))

(define (js-inline-expression code . arguments) (js-send (list->vector (cons (js-code code #f) arguments))))
(define (js-inline-statement code . arguments) (js-send (list->vector (cons (js-code code #t) arguments))))
(define (|##inline-host-declaration| code) (js-send (vector (js-code code #t))))
(define (|##host-function-memoized| descriptor)      ; a box with the code of a function; then the procedure is in it
  (let ((code (unbox descriptor)))
    (if (not (or (string? code) (bytevector? code)))        ; what it was evaluated to, a procedure or not
        code
        (let ((procedure (js-inline-expression (string-append "@host2scm@(" (if (string? code) code (utf8->string code)) ")"))))
          (set-box! descriptor procedure)
          procedure))))
;; ---- Gambit's procedures for strings of JavaScript that a program has only when it runs. They are compiled then, which a page may forbid.
(define (js-host-declare text) (js-send (vector (js-code text 2))) (|##void|))         ; 2: among the globals
(define (|##host-eval-dynamic| expr) (js-inline-expression (string-append "@host2scm@(" expr "\n)")))
(define (|##host-exec-dynamic| stmts) (js-inline-statement stmts) (|##void|))
(define (js-parameters params)
  (if (null? params) "" (let loop ((l (cdr params)) (s (car params))) (if (null? l) s (loop (cdr l) (string-append s "," (car l)))))))
(define (|##host-define-function-dynamic| name params expr)
  (js-host-declare (string-append "globalThis." name " = (" (js-parameters params) ") => (" expr "\n);")))
(define (|##host-define-procedure-dynamic| name params stmts)
  (js-host-declare (string-append "globalThis." name " = (" (js-parameters params) ") => { " stmts "\n };")))
(define (|##host-function-call| name arguments)      ; the arguments are a vector
  (apply (js-inline-expression "@host2scm@(globalThis[@scm2host@(@1@)])" name) (vector->list arguments)))
(define (|##host-procedure-call| name arguments) (|##host-function-call| name arguments) (|##void|))
(define-host (in-javascript?) int (c "0") (wasm "1"))
(define (js-file-details path follow)     ; what WASI does not tell of a file: (permissions type device number links user group read changed), or #f
  (and (= (in-javascript?) 1)
       (guard (x (#t #f))
         (vector->list (js-inline-expression (string-append "@host2scm@(((path, follow) => { const s = (follow ? @os_fs@.statSync : @os_fs@.lstatSync)(path);"
             " return [s.mode & 0o7777, s.mode & 0o170000, s.dev, s.ino, s.nlink, s.uid, s.gid, s.atimeMs / 1000, s.ctimeMs / 1000].map(Math.floor).map(BigInt); })(@scm2host@(@1@), @scm2host@(@2@)))") path (= follow 1))))))

;; ---- Files and processes, where JavaScript can do more than WASI. gambit-more.scm and gambit-eval.scm call these.
;; What has os: in front is what the system does natively.
(define (js-make-directory path mode)     ; 0, or a negative number for the error. WASI has no permissions
  (js-inline-expression "((path, mode) => { try { @os_fs@.mkdirSync(path, mode); return 0; } catch (e) { return @os_encode_error@(e); } })(@scm2host@(@1@), @2@)" path mode))
(define (js-make-file path mode new)
  (js-inline-expression (string-append "((path, mode, excl) => { try { const c = @os_fs@.constants; @os_fs@.closeSync(@os_fs@.openSync(path, c.O_WRONLY | c.O_CREAT | (excl ? c.O_EXCL : 0), mode)); return 0; }"
                                             " catch (e) { return @os_encode_error@(e); } })(@scm2host@(@1@), @2@, @3@)") path mode (= new 1)))

;; Processes as Unix has them, with node's child_process, which is only loaded when the first one is wanted. They run while we do, and whoever reads waits as for any
;; promise. Their pipes have numbers from 4194304 on. #f where there is no child_process, as in a browser.
(define (js-process-functions) "
(() => {
  const cp = globalThis.process?.getBuiltinModule?.('node:child_process');
  if (!cp) return false;
  const pipes = new Map(), children = new Map(), signals = process.getBuiltinModule('node:os').constants.signals;
  let last = 1 << 22;
  const found = (path, vars, directory) => (path.includes('/') ? [''] : (vars.PATH || '/bin:/usr/bin').split(':')).some((d) => {
    try {
      const file = process.getBuiltinModule('node:path').resolve(directory || '.', d, path);
      process.getBuiltinModule('node:fs').accessSync(file, 1);
      return process.getBuiltinModule('node:fs').statSync(file).isFile();
    } catch { return false; }
  });
  const words = (bytes) => new TextDecoder().decode(bytes.slice()).split('\\0').slice(0, -1);
  const add = (pipe) => { pipes.set(++last, pipe); return last; };
  const take = (p, size) => {
    const c = p.chunks[0];
    if (!c) return new Uint8Array(0);
    if (c.length > size) p.chunks[0] = c.subarray(size); else p.chunks.shift();
    return new Uint8Array(c.subarray(0, size));
  };
  const wake = (p) => { while (p.waiters.length && (p.chunks.length || !p.open)) p.waiters.shift()(); };
  // A TCP connection has a number for reading and one for writing, and is closed when both are. Reading is paused while nobody takes what came
  const connection = (socket) => {
    const p = { socket, chunks: [], waiters: [], open: 1, sides: 1 };
    const over = () => { p.open = 0; wake(p); };
    socket.on('data', (d) => { p.chunks.push(d); socket.pause(); wake(p); });
    socket.on('error', () => { p.broken = true; over(); });
    socket.once('end', over);
    socket.once('close', over);
    return add(p);
  };
  const bytesOf = (host) => {
    if (!host.includes(':')) return host.split('.').map(Number);
    const groups = (text) => text.split(':').filter(Boolean).flatMap((g) => g.includes('.') ? g.split('.').map(Number) : [parseInt(g, 16) >> 8, parseInt(g, 16) & 255]);
    const [left, right] = host.split('%')[0].split('::').map(groups);
    return right ? [...left, ...Array(16 - left.length - right.length).fill(0), ...right] : left;
  };
  const code = (e) => e.errno < 0 ? e.errno : -(process.getBuiltinModule('node:os').constants.errno[e.code] ?? 5);
  return [
    (args, env, own, directory, redirect) => new Promise((resolve) => {
      const [path, ...rest] = words(args), failed = (e) => resolve([e.errno || -5, -1, -1]);
      const stdio = [1, 2, 4].map((bit) => redirect & bit ? 'pipe' : 'inherit');
      const vars = own ? Object.fromEntries(words(env).map((s) => [s.split('=', 1)[0], s.slice(s.indexOf('=') + 1)])) : process.env;
      let child, command = path, args_ = rest;
      // Errors and output in one pipe keep their order, and node cannot make that: the shell can. Only for a program that is there, so that a missing one still says so
      if ((redirect & 6) === 6 && found(path, vars, directory)) { command = '/bin/sh'; args_ = ['-c', 'exec \"$0\" \"$@\" 2>&1', path, ...rest]; stdio[2] = 'inherit'; }
      try {
        child = cp.spawn(command, args_, { stdio, cwd: directory || undefined,
          env: own ? vars : undefined });
      } catch (e) { return failed(e); }
      child.on('error', failed);
      child.once('spawn', () => {
        const record = { status: -1000000 };
        children.set(child.pid, record);
        child.on('exit', (code, signal) => { record.status = signal ? signals[signal] : code << 8; });
        let to = -1, from = -1;
        if (child.stdin) { const p = { stream: child.stdin, input: true }; p.stream.on('error', () => { p.broken = true; }); to = add(p); }
        const outputs = [child.stdout, child.stderr].filter(Boolean);
        if (outputs.length) {
          const p = { streams: outputs, chunks: [], waiters: [], open: outputs.length };
          for (const s of outputs) { s.on('data', (d) => { p.chunks.push(d); wake(p); }); s.on('error', () => {}); s.once('close', () => { p.open--; wake(p); }); }
          from = add(p);
        }
        resolve([child.pid, to, from]);
      });
    }),
    (fd, size) => {
      const p = pipes.get(fd);
      if (!p) return new Uint8Array(0);
      const got = () => { const bytes = take(p, size); if (p.socket && !p.chunks.length && p.open) p.socket.resume(); return bytes; };
      // nothing is taken here that has not come: a thread that ends while it waits must not get it
      return p.chunks.length || !p.open ? got() : false;
    },
    (fd, bytes, start, size) => {
      const p = pipes.get(fd);
      if (p?.of) {                                   // a connection: until the system has the bytes, so that the program does not end before
        if (p.of.broken) return -32;
        return new Promise((resolve) => p.of.socket.write(bytes.slice(start, start + size), (e) => resolve(e ? -32 : size)));
      }
      if (!p || p.broken) return -32;
      p.stream.write(bytes.slice(start, start + size));
      return size;
    },
    (fd) => {
      const p = pipes.get(fd);
      if (!p) return 0;
      pipes.delete(fd);
      if (p.server) { p.server.close(); p.accepted.forEach((s) => s.destroy()); p.waiters.splice(0).forEach((w) => w()); return 0; }
      if (p.of || p.socket) {
        const c = p.of || p, socket = c.socket;
        if (p.socket) { c.open = 0; c.chunks = []; wake(c); }
        else socket.end();                                   // the other end reads the end of what we wrote
        if (--c.sides <= 0) {
          if (!socket.writableEnded) socket.end();
          if (socket.writableFinished || socket.destroyed) socket.destroy(); else socket.once('finish', () => socket.destroy());
        }
        return 0;
      }
      if (p.input) p.stream.end(); else { p.streams.forEach((s) => s.destroy()); p.chunks = []; p.open = 0; wake(p); }
      return 0;
    },
    (pid) => children.get(pid)?.status ?? -1000000,
    (pid, signal) => { try { process.kill(pid, signal); return 0; } catch (e) { return e.code === 'ESRCH' ? 0 : e.errno || -1; } },
    (host, port) => new Promise((resolve) => {
      try {
        const socket = process.getBuiltinModule('node:net').connect({ host: host || '127.0.0.1', port, allowHalfOpen: true });
        const failed = (e) => resolve(code(e));
        socket.once('error', failed);
        socket.once('connect', () => { socket.off('error', failed); resolve(connection(socket)); });
      } catch (e) { resolve(code(e)); }
    }),
    (host, port) => new Promise((resolve) => {
      try {
        const p = { accepted: [], waiters: [] };
        p.server = process.getBuiltinModule('node:net').createServer({ allowHalfOpen: true, pauseOnConnect: true }, (socket) => {
          socket.on('error', () => {});
          p.accepted.push(socket);
          p.waiters.splice(0).forEach((w) => w());
        });
        p.server.once('error', (e) => resolve(code(e)));
        p.server.listen({ host: host || '0.0.0.0', port }, () => resolve(add(p)));
      } catch (e) { resolve(code(e)); }
    }),
    (fd) => {
      const p = pipes.get(fd);
      if (!p) return -9;
      const socket = p.accepted.shift();
      if (!socket) return false;
      const n = connection(socket);
      socket.resume();
      return n;
    },
    (fd) => { const p = pipes.get(fd); p.sides++; return add({ of: p }); },
    (fd, peer) => {                                  // its port and the bytes of its address, or nothing
      const p = pipes.get(fd), s = p?.socket, a = p?.server ? !peer && p.server.address() : s && (peer ? { address: s.remoteAddress, port: s.remotePort } : s.address());
      return a && a.address !== undefined ? [a.port, ...bytesOf(a.address)].map(BigInt) : [];
    },
    (fd) => {                                        // until there may be something to read or to accept
      const p = pipes.get(fd);
      return !p || (p.server ? p.accepted.length : p.chunks.length || !p.open) ? true : new Promise((resolve) => p.waiters.push(() => resolve(true)));
    },
  ];
})()")
(define js-process-table 'unknown)
(define (js-processes)
  (if (eq? js-process-table 'unknown) (set! js-process-table (js-inline-expression (string-append "@host2scm@(" (js-process-functions) ")"))))
  js-process-table)
(define (js-process k . arguments) (apply (vector-ref (js-processes) k) arguments))
;; TCP with node's net, for gambit-repl.scm. Browsers have no sockets of this kind.
(define (js-sockets k . arguments)
  (if (not (js-processes)) (error "TCP is not available: this JavaScript engine has no sockets"))
  (apply js-process k arguments))
(define (tcp-open host port server reuse)
  (if (= (in-javascript?) 1) (js-sockets (if (= server 1) 7 6) host port) (os:tcp-open host port server reuse)))
(define (tcp-accept-descriptor fd)
  (if (= (in-javascript?) 1)
      (let loop () (or (js-sockets 8 fd) (begin (js-sockets 11 fd) (loop))))
      (os:tcp-accept-descriptor fd)))
(define (tcp-copy-descriptor fd) (if (= (in-javascript?) 1) (js-sockets 9 fd) (copy-descriptor fd)))
(define (tcp-address fd peer) (vector->list (js-sockets 10 fd peer)))
(define (tcp-port-of fd peer)
  (if (= (in-javascript?) 1) (let ((a (tcp-address fd (= peer 1)))) (if (null? a) -107 (car a))) (os:tcp-port-of fd peer)))
(define (tcp-byte-of fd peer i)
  (if (= (in-javascript?) 1)
      (let ((a (tcp-address fd (= peer 1)))) (cond ((null? a) -107) ((< i 0) (length (cdr a))) (else (list-ref (cdr a) i))))
      (os:tcp-byte-of fd peer i)))
(define (launch-process arguments environment own directory redirect)
  (if (= (in-javascript?) 1) (vector->list (js-process 0 arguments environment (= own 1) directory redirect)) (os:launch-process arguments environment own directory redirect)))
(define (read-descriptor fd b size)
  (if (= (in-javascript?) 1)
      (let loop ()
        (let ((x (js-process 1 fd size)))
          (if x
              (begin (bytevector-copy! b 0 x) (bytevector-length x))
              (begin (js-process 11 fd) (loop)))))
      (os:read-descriptor fd b size)))
(define (write-descriptor fd b start size) (if (= (in-javascript?) 1) (js-process 2 fd b start size) (os:write-descriptor fd b start size)))
(define (close-descriptor fd) (if (and (= (in-javascript?) 1) (>= fd 4194304)) (js-process 3 fd) (os:close-descriptor fd)))
(define (child-ended pid) (if (and (= (in-javascript?) 1) (js-processes)) (js-process 4 pid) (os:child-ended pid)))
(define (signal-child pid signal) (if (and (= (in-javascript?) 1) (js-processes)) (js-process 5 pid signal) (os:signal-child pid signal)))

;; ---- Vectors of numbers are typed arrays in JavaScript, both ways, as in Gambit: their bytes go over, the lowest first. 29 is f64vector. Those of
;; 64 bits are not converted.
(define (number-width kind) (case kind ((20) 1) ((22 23) 2) ((24 25 26) 4) (else 8)))
(define (f64-bytes v)
  (let* ((n (f64vector-length v)) (b (make-bytevector (* 8 n) 0)))
    (do ((i 0 (+ i 1))) ((= i n) b) (%set-bytes-double! b (* 8 i) (f64vector-ref v i)))))
(define (number-vector-bytes x)
  (let* ((e (number-vector-elements x)) (kind (number-vector-kind x)) (n (vector-length e)) (w (number-width kind)) (b (make-bytevector (* w n) 0)))
    (do ((i 0 (+ i 1))) ((= i n) b)
      (if (= kind 26)
          (%set-bytes-float! b (* 4 i) (vector-ref e i))
          (do ((j 0 (+ j 1)) (x (vector-ref e i) (floor-quotient x 256))) ((= j w))
            (bytevector-u8-set! b (+ (* w i) j) (floor-remainder x 256)))))))
(define (bytes->number-vector kind b)
  (let* ((w (number-width kind)) (n (quotient (bytevector-length b) w)))
    (define (fill v set! ref) (do ((i 0 (+ i 1))) ((= i n) v) (set! v i (ref i))))
    (define (integer i)
      (let loop ((j (- w 1)) (x 0))
        (if (< j 0)
            (if (and (memv kind '(20 22 24)) (> (bytevector-u8-ref b (+ (* w i) w -1)) 127)) (- x (expt 256 w)) x)
            (loop (- j 1) (+ (* 256 x) (bytevector-u8-ref b (+ (* w i) j)))))))
    (if (= kind 29)
        (fill (make-f64vector n 0.) f64vector-set! (lambda (i) (%bytes-double b (* 8 i))))
        (new-number-vector kind (fill (make-vector n 0) vector-set! (if (= kind 26) (lambda (i) (%bytes-float b (* 4 i))) integer))))))
