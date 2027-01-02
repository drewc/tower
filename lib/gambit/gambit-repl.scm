;;; gambit-repl.scm -- part of gambit.sld: what Gambit's library has for programs that serve or are a REPL: TCP ports, string pipes, the REPL, its channels and commands.

;; ---- TCP ports are sources (gambit-read.scm) over a socket, as processes are over pipes. A server is one that `read' takes connections from (gambit-read.scm).
(host-declare (c "#include <arpa/inet.h>" "#include <fcntl.h>" "#include <netdb.h>" "#include <netinet/in.h>" "#include <sys/socket.h>" "#include <unistd.h>"
  "static int tcp_address(const char *host, int port, int passive, struct addrinfo **out) {"
  "    char service[16]; struct addrinfo ask = { .ai_socktype = SOCK_STREAM, .ai_family = AF_UNSPEC, .ai_flags = passive ? AI_PASSIVE : 0 };"
  "    snprintf(service, sizeof service, \"%d\", port);"
  "    return getaddrinfo(*host ? host : NULL, service, &ask, out) ? -EADDRNOTAVAIL : 0;"
  "}"
  "static int tcp_open(const char *host, int port, int server, int reuse) {"
  "    struct addrinfo *all; int e = tcp_address(host, port, server, &all), fd = -1, one = 1;"
  "    if (e) return e;"
  "    for (int v6 = 0; v6 < 2 && fd < 0; v6++) for (struct addrinfo *a = all; a; a = a->ai_next) {   /* IPv4 first, as Gambit does */"
  "        if ((a->ai_family != AF_INET) != v6) continue;"
  "        fd = socket(a->ai_family, a->ai_socktype | SOCK_CLOEXEC, a->ai_protocol);"
  "        if (fd < 0) { e = -errno; continue; }"
  "        if (reuse) setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);"
  "        if (server ? !bind(fd, a->ai_addr, a->ai_addrlen) && !listen(fd, 128) : !connect(fd, a->ai_addr, a->ai_addrlen)) break;"
  "        e = -errno; close(fd); fd = -1;"
  "    }"
  "    freeaddrinfo(all);"
  "    if (fd < 0) return e;"
  "    fcntl(fd, F_SETFL, O_NONBLOCK); return fd;"
  "}"
  "static int tcp_accept(int fd) { int r = accept4(fd, NULL, NULL, SOCK_CLOEXEC | SOCK_NONBLOCK); return r < 0 ? -errno : r; }"
  "static int tcp_port_of(int fd, int peer) {"
  "    struct sockaddr_storage a; socklen_t n = sizeof a;"
  "    if (peer ? getpeername(fd, (void *)&a, &n) : getsockname(fd, (void *)&a, &n)) return -errno;"
  "    return ntohs(a.ss_family == AF_INET6 ? ((struct sockaddr_in6 *)&a)->sin6_port : ((struct sockaddr_in *)&a)->sin_port);"
  "}"
  "static int tcp_byte_of(int fd, int peer, int i) {   /* i < 0: how many bytes the address has */"
  "    struct sockaddr_storage a; socklen_t n = sizeof a;"
  "    if (peer ? getpeername(fd, (void *)&a, &n) : getsockname(fd, (void *)&a, &n)) return -errno;"
  "    int v6 = a.ss_family == AF_INET6; if (i < 0) return v6 ? 16 : 4;"
  "    return (v6 ? ((struct sockaddr_in6 *)&a)->sin6_addr.s6_addr : (unsigned char *)&((struct sockaddr_in *)&a)->sin_addr)[i];"
  "}") (wasm ""))
(define-host (os:tcp-open (host string) (port int) (server int) (reuse int)) int (c "tcp_open(host, port, server, reuse)") (wasm "-1"))
(define-host (os:tcp-accept-descriptor (fd int)) int (c "tcp_accept(fd)") (wasm "-1"))
(define-host (os:tcp-port-of (fd int) (peer int)) int (c "tcp_port_of(fd, peer)") (wasm "-1"))
(define-host (os:tcp-byte-of (fd int) (peer int) (i int)) int (c "tcp_byte_of(fd, peer, i)") (wasm "-1"))
(define-own-structure macro-type-socket-info type:socket-info (new-socket-info family port address) socket-info? (1 socket-info-family set-socket-info-family!) (2 socket-info-port-number set-socket-info-port-number!) (3 socket-info-address set-socket-info-address!))
(define (tcp-fail code who arguments) (raise (make-gambit-exception 'os-exception 'procedure who 'arguments arguments 'message #f 'code code)))
(define (address-and-port text default)   ; "host:port", "[host]:port" or "*"
  (let ((i (last-index text (lambda (c) (char=? c #\:)))))
    (let* ((host (if i (substring text 0 i) text)) (host (cond ((equal? host "*") "") ((equal? host "") "127.0.0.1") (else host))) (n (string-length host)))
      (cons (if (and (> n 1) (char=? (string-ref host 0) #\[)) (substring host 1 (- n 1)) host)
            (if i (or (string->number (substring text (+ i 1) (string-length text))) default) default)))))
;; Without an address, a server is only for this machine, as in Gambit: only "*" lets others connect.
(define (tcp-settings x server?)          ; -> (host port eol reuse?)
  (let* ((l (cond ((number? x) (list (string->keyword "port-number") x)) ((string? x) (list (string->keyword (if server? "server-address" "address")) x)) (else x)))
         (given (setting "port-number" l))
         (text (or (and server? (setting "server-address" l)) (and (not server?) (or (setting "address" l) (setting "server-address" l))))))
    (let ((where (if (string? text) (address-and-port text given) (cons "127.0.0.1" given))))
      (list (car where) (or (cdr where) 0) (setting "eol-encoding" l) (option (string->keyword "reuse-address") l #t)))))
(define (tcp-port fd name)                ; a port for both directions
  (let ((p (bytes->source (bytevector) name)))
    (set-source-child! p (new-child 0 -1 0)) (set-source-from! p fd) (set-source-to! p (tcp-copy-descriptor fd)) (set-source-out! p (open-output-u8vector))
    (set-source-more! p (lambda () (more-of-process p)))
    p))
(define (open-tcp-client x)
  (let* ((s (tcp-settings x #f)) (fd (tcp-open (car s) (cadr s) 0 0)))
    (if (< fd 0) (tcp-fail fd open-tcp-client (list x)))
    (tcp-port fd (list 'tcp-client (caddr s)))))
(define (open-tcp-server x)
  (let* ((s (tcp-settings x #t)) (fd (tcp-open (car s) (cadr s) 1 (if (cadddr s) 1 0))))
    (if (< fd 0) (tcp-fail fd open-tcp-server (list x)))
    (let ((p (bytes->source (bytevector) (list 'tcp-server (caddr s)))))
      (set-source-child! p (new-child 0 -1 0)) (set-source-from! p fd) (set-source-to! p -1)
      p)))
(define (tcp-server-port? p) (and (source? p) (pair? (source-name p)) (eq? (car (source-name p)) 'tcp-server)))
(define (tcp-server-accept p)             ; the next connection, or the end once the server is closed
  (let loop ()
    (let ((fd (source-from p)))
      (if (< fd 0) (|##eof|)
          (begin (wait-for-input fd)
                 (if (not (= (source-from p) fd)) (|##eof|)
                     (let ((c (tcp-accept-descriptor fd)))
                       (cond ((not (= (source-from p) fd)) (if (>= c 0) (close-descriptor c)) (|##eof|))    ; closed meanwhile
                             ((>= c 0) (tcp-port c (list 'tcp-client (cadr (source-name p)))))
                             ((memv c '(-11 -4 -103)) (loop))         ; nobody there after all
                             (else (tcp-fail c 'read (list p)))))))))))
(define (socket-info-of p fd peer who)
  (let ((n (if (< fd 0) -9 (tcp-port-of fd peer))))
    (if (< n 0) (tcp-fail n who (list p))
        (let loop ((i (- (tcp-byte-of fd peer -1) 1)) (bytes '()))
          (if (< i 0)                     ; as Gambit: #f is the address that stands for any
              (new-socket-info (if (= (length bytes) 16) 'INET6 'INET) n (if (every (lambda (b) (= b 0)) bytes) #f (apply bytevector bytes)))
              (loop (- i 1) (cons (tcp-byte-of fd peer i) bytes)))))))
(define (tcp-server-socket-info p) (socket-info-of p (source-from p) 0 'tcp-server-socket-info))
(define (tcp-client-self-socket-info p) (socket-info-of p (source-from p) 0 'tcp-client-self-socket-info))
(define (tcp-client-peer-socket-info p) (socket-info-of p (source-from p) 1 'tcp-client-peer-socket-info))
(define (tcp-client-local-socket-info p) (tcp-client-self-socket-info p))

;; ---- A string pipe: what is written to one port is read from the other once it is forced out. Closing the writing one gives the reader an end of file;
;; unless (permanent-close: #f), it is the last one.
(define (open-string-pipe . settings)
  (let* ((l (if (pair? settings) (car settings) '()))
         (l (if (pair? l) l '()))
         (permanent (option (string->keyword "permanent-close") l #t))
         (queue '()) (closed #f) (m (s:make-mutex)) (c (s:make-condition-variable))
         (in (bytes->source (bytevector) '(string))) (out (bytes->source (bytevector) '(pipe))))
    (define (put x)                       ; bytes, or #f for an end of file
      (s:mutex-lock! m)
      (cond (closed #f) (x (set! queue (append queue (list x)))) (else (set! queue (append queue (list #f))) (if permanent (set! closed #t))))
      (s:mutex-unlock! m) (s:condition-variable-broadcast! c))
    (set-source-more! in
      (lambda ()
        (let loop ()
          (s:mutex-lock! m)
          (cond ((pair? queue)
                 (let ((x (car queue)))
                   (set! queue (cdr queue)) (s:mutex-unlock! m)
                   (if x (begin (set-source-bytes! in (bytevector-append (bytevector-copy (source-bytes in) 0 (source-end in)) x)) (set-source-end! in (bytevector-length (source-bytes in))) #t)
                       #f)))
                (closed (s:mutex-unlock! m) #f)
                (else (s:mutex-unlock! m c) (loop))))))
    (set-source-child! out (new-child 0 -1 0)) (set-source-from! out -1) (set-source-to! out put) (set-source-out! out (open-output-u8vector))
    (values in out)))

;; ---- REPL channels: where the REPL of a thread reads and writes. Threads share one unless the procedure that makes them says otherwise.
(define-record-type repl-channel (new-repl-channel mutex last-owner input output error) repl-channel?
  (mutex channel-mutex) (last-owner channel-last-owner set-channel-last-owner!) (input channel-input) (output channel-output) (error channel-error))
(define (|##make-repl-channel-ports| input output error-port) (new-repl-channel (s:make-mutex) (current-thread) input output error-port))
(define (macro-repl-channel-last-owner-set! channel thread) (set-channel-last-owner! channel thread))
(define (macro-repl-channel-input-port channel) (channel-input channel))
(define (macro-repl-channel-output-port channel) (channel-output channel))
(define (macro-repl-channel-error-port channel) (channel-error channel))
(define stdio-repl-channel #f)
(define (|##default-thread-make-repl-channel| thread)
  (if (not stdio-repl-channel) (set! stdio-repl-channel (|##make-repl-channel-ports| (|##stdin-port|) (|##stdout-port|) (|##stdout-port|))))
  stdio-repl-channel)
(define thread-make-repl-channel |##default-thread-make-repl-channel|)
(define (|##thread-make-repl-channel-set!| f) (set! thread-make-repl-channel f))
(define repl-channels #f)                   ; made at the first use
(define (|##thread-repl-channel-get!| thread)
  (if (not repl-channels) (set! repl-channels (make-hash-table eq?)))
  (or (hash-table-ref/default repl-channels thread #f)
      (let ((c (thread-make-repl-channel thread))) (hash-table-set! repl-channels thread c) c)))
(define (channel) (|##thread-repl-channel-get!| (current-thread)))
(define (|##repl-input-port|) (channel-input (channel)))
(define (|##repl-output-port|) (channel-output (channel)))
(define (|##repl-error-port|) (channel-error (channel)))
(define (|##repl-channel-acquire-ownership!|)
  (let ((c (channel)))
    (if (not (eq? (s:mutex-state (channel-mutex c)) (s:current-thread))) (s:mutex-lock! (channel-mutex c)))
    (if (not (eq? (channel-last-owner c) (current-thread)))
        (begin (set-channel-last-owner! c (current-thread))
               (let ((port (channel-output c))) (write-string "------------- REPL is now in " port) (write (current-thread) port) (write-string " -------------\n" port))))))
(define (|##repl-channel-release-ownership!|)
  (let ((m (channel-mutex (channel)))) (if (eq? (s:mutex-state m) (s:current-thread)) (s:mutex-unlock! m))))
(define (|##repl-channel-newline|) (newline (channel-output (channel))))
(define (|##repl-channel-really-exit?|)
  (let* ((c (channel)) (out (channel-output c)))
    (write-string "*** EOF again to exit\n" out) (force-output out)
    (not (char? (peek-char (channel-input c))))))
(define (|##repl-channel-display-monoline-message| writer . err?)
  (let ((port (if (and (pair? err?) (car err?)) (channel-error (channel)) (channel-output (channel))))) (writer port) (newline port) (force-output port)))
(define (|##repl-channel-display-multiline-message| writer . err?)
  (let ((port (if (and (pair? err?) (car err?)) (channel-error (channel)) (channel-output (channel))))) (writer port) (force-output port)))
(define (discard-line port)               ; what was typed after what has been read
  (let ((c (peek-char port)))
    (cond ((eqv? c #\newline) (read-char port))
          ((and (char? c) (char<=? c #\space)) (read-char port) (discard-line port)))))
(define (|##repl-channel-read-command| level depth)
  (let* ((c (channel)) (in (channel-input c)) (out (channel-output c)))
    (if (> depth 0) (begin (write-string "[" out) (write depth out) (write-string "]" out)))
    (if (> level 0) (write level out))
    (write-string "> " out) (force-output out)
    (let ((x (guard (e (#t (let flush () (let ((ch (read-char in))) (if (not (or (eof-object? ch) (eqv? ch #\newline))) (flush)))) (raise e))) (read in))))
      (if (not (eof-object? x)) (discard-line in))
      x)))
(define (|##repl-channel-write-results| results)
  (let ((port (channel-output (channel))))
    (for-each (lambda (x) (if (not (eq? x (|##void|))) (begin (write x port) (newline port)))) results)
    (force-output port)))

;; ---- The REPL. A context is one level of it: an error in one that is evaluated there starts the next one.
(define-record-type repl-context (new-repl-context level depth cont initial-cont reason prev-level prev-depth) repl-context?
  (level macro-repl-context-level) (depth macro-repl-context-depth) (cont macro-repl-context-cont) (initial-cont macro-repl-context-initial-cont)
  (reason macro-repl-context-reason) (prev-level macro-repl-context-prev-level) (prev-depth macro-repl-context-prev-depth))
(define current-repl-context (make-parameter #f))
(define (context-frames context) (continuation-frames (continuation-stack (macro-repl-context-cont context))))
(define (|##repl-debug| . l) (apply |##repl| l))
(define (|##repl| . l)                    ; [write-reason reason toplevel? err?]
  (|##continuation-capture|
    (lambda (cont) (|##repl-within| cont (if (pair? l) (car l) #f) (if (and (pair? l) (pair? (cdr l))) (cadr l) #f) #f))))
(define (|##repl-within| cont write-reason reason . err?)
  (let* ((prev (current-repl-context))
         (context (new-repl-context (if prev (+ (macro-repl-context-level prev) 1) 0) 0 cont cont reason prev #f)))
    (|##repl-channel-acquire-ownership!|)
    (if (and (procedure? write-reason)
             (begin (|##repl-channel-display-multiline-message| (lambda (port) (write-reason cont port)) (and (pair? err?) (car err?))) #f))
        (|##repl-channel-release-ownership!|))
    (context-restart context)))
(define (context-restart context . show)   ; in the continuation where the context began
  (|##continuation-graft| (macro-repl-context-cont context)
    (lambda ()
      (|##parameterize1| current-repl-context context
        (lambda ()
          (if (pair? show) ((car show)))
          (|##repl-context-prompt| context))))))
(define (|##default-repl-context-prompt| context)
  ((or context-command |##default-repl-context-command|) context (|##repl-channel-read-command| (macro-repl-context-level context) (macro-repl-context-depth context))))
;; #f until set: a value here would keep eval, and the compiler with it, in every program
(define repl-context-prompt #f)
(define (|##repl-context-prompt| context) ((or repl-context-prompt |##default-repl-context-prompt|) context))
(define (|##repl-context-prompt-set!| f) (set! repl-context-prompt f))
(define context-command #f)
(define (|##repl-context-command-set!| f) (set! context-command f))
(define (|##repl-context-return| context results)
  (|##repl-channel-release-ownership!|)
  (continuation-return (macro-repl-context-cont context) results))
(define (|##default-repl-context-command| context x)
  (cond ((eof-object? x)
         (|##repl-channel-newline|)
         (cond ((> (macro-repl-context-level context) 0) (|##repl-cmd-d| context))
               ((|##repl-channel-really-exit?|) (repl-quit context))
               (else (|##repl-context-prompt| context))))
        ((and (pair? x) (eq? (car x) 'unquote) (pair? (cdr x)) (null? (cddr x))) (repl-command-of context x (cadr x)))
        (else (repl-eval-print context x))))
(define (repl-eval-print context x)
  (|##repl-channel-release-ownership!|)
  (let ((results (call-with-values
                   (lambda () (with-exception-handler repl-error-handler (lambda () (|##eval| x))))
                   list)))
    (|##repl-channel-write-results| results)
    (|##repl-channel-acquire-ownership!|)
    (|##repl-context-prompt| context)))
;; In Gambit a handler is still there while it runs, so an error at one level of the REPL opens the next one.
(define (repl-error-handler x)
  (|##continuation-capture| (lambda (cont) (|##repl-within| cont (lambda (k port) (|##display-exception-in-context| x k port) #f) x #t))))
(define (repl-say context . l)
  (|##repl-channel-display-monoline-message| (lambda (port) (for-each (lambda (s) (write-string s port)) l)))
  (|##repl-context-prompt| context))
(define (repl-unknown context x)
  (|##repl-channel-display-monoline-message| (lambda (port) (write x port) (write-string " is an unknown command. Try ,help" port)))
  (|##repl-context-prompt| context))
(define (repl-quit context) (|##repl-channel-release-ownership!|) (|##continuation-graft| (macro-repl-context-cont context) (lambda () (exit))))
(define (|##repl-cmd-d| context)
  (if (> (macro-repl-context-level context) 0) (context-restart (macro-repl-context-prev-level context)) (|##repl-context-prompt| context)))
(define (goto-depth context n)
  (let* ((frames (context-frames context)) (n (max 0 (min n (- (length frames) 1))))
         (c (new-repl-context (macro-repl-context-level context) n (macro-repl-context-cont context) (macro-repl-context-initial-cont context)
                              (macro-repl-context-reason context) (macro-repl-context-prev-level context) context)))
    (context-restart c (lambda () (|##repl-channel-display-multiline-message| (lambda (port) (write-frame frames n port)))))))
(define (write-frame frames n port . number)
  (if (< n (length frames))
      (let* ((f (list-ref frames n)) (name (frame-name f)) (position (frame-position f)))
        (write (if (pair? number) (car number) n) port) (write-string "  " port) (write-string (symbol->string (or name 'lambda)) port)
        (if position (begin (write-string "  " port) (write-string (text position) port))) (newline port))))
(define (show-environment context)
  (|##repl-channel-display-multiline-message|
    (lambda (port)
      (let ((frames (context-frames context)) (n (macro-repl-context-depth context)))
        (if (< n (length frames))
            (for-each (lambda (v) (write (car v) port) (write-string " = " port) (write (cdr v) port) (newline port)) (frame-variables (list-ref frames n))))))))
(define repl-help
  ",? ,help       this help\n,(e X) ,e      the variables of the current frame\n,b             backtrace\n,y ,i          the current frame\n,N ,+ ,-       go to a frame\n,(c X) ,c      leave the REPL with this value\n,d ,t          leave this level, or all of them\n,q ,qt         end the program, or this thread\n,st            threads\n")
(define (repl-command-of context x command)
  (define (again writer) (|##repl-channel-display-multiline-message| writer) (|##repl-context-prompt| context))
  (define (backtrace) (again (lambda (port) (display-continuation-backtrace (macro-repl-context-cont context) port))))
  (define (leave) (repl-say context "Continuation expects a result -- use ,(c X) or ,(s X) or ,(l X)"))
  (cond ((and (integer? command) (exact? command) (>= command 0)) (goto-depth context command))
        ((symbol? command)
         (case command
           ((? help h) (again (lambda (port) (write-string repl-help port))))
           ((d) (|##repl-cmd-d| context))
           ((t) (let loop ((c context)) (if (> (macro-repl-context-level c) 0) (loop (macro-repl-context-prev-level c)) (context-restart c))))
           ((q) (repl-quit context))
           ((qt) (|##repl-channel-release-ownership!|) (|##continuation-graft| (macro-repl-context-cont context) (lambda () (thread-terminate! (current-thread)))))
           ((b be bed) (backtrace))
           ((y i) (again (lambda (port) (write-frame (context-frames context) (macro-repl-context-depth context) port))))
           ((e ed) (show-environment context) (|##repl-context-prompt| context))
           ((st) (again (lambda (port) (write (current-thread) port) (newline port))))
           ((c s l) (leave))
           ((+) (goto-depth context (+ (macro-repl-context-depth context) 1)))
           ((-) (goto-depth context (- (macro-repl-context-depth context) 1)))
           (else (repl-unknown context x))))
        ((and (pair? command) (pair? (cdr command)) (null? (cddr command)))
         (case (car command)
           ((c s l) (let ((results (call-with-values (lambda () (with-exception-handler repl-error-handler (lambda () (|##eval| (cadr command))))) values)))
                      (|##repl-context-return| context results)))
           ((h) (again (lambda (port) (write-string repl-help port))))
           ((e ed) (show-environment context) (|##repl-context-prompt| context))
           ((b be bed) (backtrace))
           (else (repl-unknown context x))))
        (else (repl-unknown context x))))
;; C-c: what `current-user-interrupt-handler' says, in the thread that gets it
(define (|##user-interrupt!|) ((current-user-interrupt-handler)))
(define (|##user-interrupt-current-thread!| . reason)
  (|##repl| (lambda (k port) (write-string "*** INTERRUPTED\n" port) #f)))

;; ---- What a debugger asks for. A frame is the list of the frames that Tower knows of from there on, so that the next one is its cdr.
(define (|##continuation-first-frame| k all?) (let ((l (continuation-frames (continuation-stack k)))) (and (pair? l) l)))
(define (|##continuation-next-frame| frame all?) (and (pair? (cdr frame)) (cdr frame)))
(define (|##continuation-creator| frame) (and (pair? frame) (frame-name (car frame))))
(define (|##thread-continuation-capture| t)
  (if (eq? t (current-thread)) (continuation-capture (lambda (k) k)) (thread-interrupt! t (lambda () (continuation-capture (lambda (k) k))))))
(define (frames-of x) (if (continuation? x) (or (|##continuation-first-frame| x #f) '()) (if x x '())))
(define (|##cmd-b| frame port depth . detail)
  (let loop ((l (frames-of frame)) (i depth))
    (if (pair? l) (begin (write-frame l 0 port i) (loop (cdr l) (+ i 1))))))
(define (|##cmd-y| frame port depth . l) (write-frame (frames-of frame) 0 port depth))
(define (|##cmd-i| frame port . l)
  (let ((f (frames-of frame))) (if (pair? f) (begin (write (or (frame-name (car f)) 'lambda) port) (write-string (if (frame-position (car f)) (string-append " at " (text (frame-position (car f)))) "") port) (newline port)))))
(define (|##cmd-e| frame port . detail)
  (let ((f (frames-of frame)))
    (if (pair? f) (for-each (lambda (v) (write (car v) port) (write-string " = " port) (write (cdr v) port) (newline port)) (frame-variables (car f))))))
(define (|##cmd-st| x port)               ; a thread, or a group and what is in it
  (define (one t) (write t port) (write-string " " port) (write (thread-state t) port) (newline port))
  (if (thread-group? x)
      (let loop ((g x)) (for-each one (thread-group->thread-list g)) (for-each loop (thread-group->thread-group-list g)))
      (one x)))
