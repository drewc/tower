;;; gambit-devices.scm -- what Gambit calls raw device ports: a file descriptor that a thread can wait for. Gerbil's sockets, pipes and signals are made of them
;;; (std/os/device.ss). Reading and writing is done by Gerbil's own C code; the waiting by Tower's scheduler.

(define-own-structure macro-type-raw-device-port (new-raw-device-port direction id name fd input output) macro-raw-device-port?
  (1 raw-device-direction set-raw-device-direction!) (2 macro-raw-device-port-id set-raw-device-id!) (3 macro-port-name set-raw-device-name!)
  (4 macro-raw-device-port-specific set-raw-device-fd!) (5 macro-raw-device-port-rdevice-condvar set-raw-device-input!) (6 macro-raw-device-port-wdevice-condvar set-raw-device-output!))
(define (macro-raw-device-port-type p) (macro-raw-device-port-id p))
(define macro-direction-in 1)
(define macro-direction-out 2)
(define macro-direction-inout 3)

;; One direction of it: who waits there now. Usually nobody or one thread, so there is no lock: closing wakes those that it sees.
(define-record-type io-condition (new-io-condition fd output? threads) io-condition? (fd io-fd set-io-fd!) (output? io-output?) (threads io-threads set-io-threads!))

(define (|##make-psettings| direction allowed defaults fail succeed) (succeed direction))
(define (|##psettings->device-flags| settings) settings)
(define (|##fail-check-settings| . l) (error "bad settings for a device:" (cdr l)))
(define (|##os-device-open-raw-from-fd| fd flags) (list fd))
(define (|##make-raw-device-port| direction device id name fd)
  (new-raw-device-port direction id name fd (new-io-condition fd #f '()) (new-io-condition fd #t '())))

;; limit: #t for none, or a number of seconds as (current-time) counts them. #f if the time was over. It may be #t in vain, as with Gambit.
(define (|##wait-for-io!| c limit)
  (let ((fd (io-fd c)))
    (cond ((not fd) #t)                  ; closed: what is tried next says so
          ((number? limit) (wait-for-device c fd (list (max 0 (- limit (seconds-ago))))))
          (else (wait-for-device c fd '())))))
;; What (current-time) was at the last tick of the system, some milliseconds ago at most: so we never stop waiting too early. To read the exact time
;; can take longer than all the rest of this.
(host-declare (c "#include <time.h>"))
(define-host (seconds-ago) double (c "struct timespec t; clock_gettime(CLOCK_REALTIME_COARSE, &t); return t.tv_sec + t.tv_nsec / 1e9;"))
(define (wait-for-device c fd limit)
  (let ((me (t:current-thread)))
    (set-io-threads! c (cons me (io-threads c)))
    (let ((ready? (apply (if (io-output? c) t:wait-for-output t:wait-for-input) fd limit)))
      (set-io-threads! c (if (and (pair? (io-threads c)) (eq? (car (io-threads c)) me)) (cdr (io-threads c)) (remove (lambda (t) (eq? t me)) (io-threads c))))
      ready?)))

(define-host (close-descriptor (fd int)) int (c "close(fd) == 0 ? 0 : errno"))
(define (close-raw-device! p)
  (let ((fd (macro-raw-device-port-specific p)))
    (when fd
      (set-raw-device-fd! p #f)
      (close-descriptor fd)
      (for-each (lambda (c)
                  (set-io-fd! c #f)
                  (for-each (lambda (t) (t:thread-interrupt! t (lambda () #f))) (io-threads c)))      ; it looks at the descriptor again, which is closed
                (list (macro-raw-device-port-rdevice-condvar p) (macro-raw-device-port-wdevice-condvar p))))))

;; ---- Pointers of C: values of (tower host). Their type is called "c-type N tag": convert.py.
(define-same (foreign? host-value?) (foreign-release! host-release!) (foreign-released? host-released?) (foreign-address host-address))
(define tags-of-types '())               ; ((type tag) ...)
(define (foreign-tags x)
  (let* ((type (|##vector-ref| x 0)) (known (assq type tags-of-types)))
    (if known (cdr known)
        (let* ((name (symbol->string (|##vector-ref| type 1))) (n (string-length name)) (at (let loop ((i (- n 1))) (if (char=? (string-ref name i) #\space) (+ i 1) (loop (- i 1)))))
               (tags (list (string->symbol (substring name at n)))))
          (set! tags-of-types (cons (cons type tags) tags-of-types))
          tags))))
(define-same (|##foreign-tags| foreign-tags))
(define (|##raise-os-exception| message code procedure . arguments) (raise (make-gambit-exception 'os-exception 'procedure procedure 'arguments arguments 'message message 'code code)))
(define (|##thread-abandoned-mutex-action!|) (raise (make-gambit-exception 'abandoned-mutex-exception)))

;; ---- Processes, as std/os/process.ss starts them: its C code calls ours with what the child shall do, and gives us back what that returns. If this is no error, a small
;; integer, `process-device' (convert.py puts it there) makes a value of C, as nothing can be allocated in C. Its address is the number of the process, with a
;; descriptor for it (pidfd_open) 32 bits higher. One can wait for that as for others: it is ready when the process has ended. After the address comes the status, or #f as
;; long as nobody has asked for it after the end: the system tells only once.
(host-declare (c "#include <errno.h>" "#include <signal.h>" "#include <unistd.h>" "#include <sys/syscall.h>" "#include <sys/wait.h>" "#include \"word.h\""
  "static word fork_device(void (*child)(void *), void *context) {"
  "    sigset_t all, before; sigfillset(&all); pthread_sigmask(SIG_SETMASK, &all, &before);     /* none of our handlers in the child */"
  "    pid_t id = fork(); if (id == 0) { child(context); _exit(127); }"
  "    int error = errno; pthread_sigmask(SIG_SETMASK, &before, NULL);"
  "    if (id < 0) return FIX(-error);"
  "    int fd = syscall(SYS_pidfd_open, id, 0);"
  "    if (fd < 0) { error = errno; kill(id, SIGKILL); waitpid(id, NULL, 0); return FIX(-error); }"
  "    return ((word)fd << 32 | id) << 8 | CHAR_BYTE;     /* looks like a character */"
  "}"))
(define-host (|##os-device-process-fork-function|) pointer (c "(void *)fork_device"))
(define-host (address-of-process (w any)) pointer (c "(void *)(uintptr_t)(w >> 8)"))
(define (process-device w) (if (char? w) (let ((p (address-of-process w))) (|##structure| (|##vector-ref| p 0) (|##vector-ref| p 1) #f)) w))
(define (|##os-device-process-pid| p) (modulo (foreign-address p) #x100000000))
(define (process-descriptor p) (quotient (foreign-address p) #x100000000))
(define-host (status-of (id int)) int (c "int s; pid_t p = waitpid(id, &s, WNOHANG); return p < 0 ? -errno : p ? s : -1000;"))
(define (|##os-device-process-status| p)
  (or (|##vector-ref| p 2)
      (let ((s (status-of (|##os-device-process-pid| p))))
        (cond ((= s -1000) #f)
              ((< s 0) (|##raise-os-exception| "waitpid" s |##os-device-process-status| p))
              (else (|##vector-set!| p 2 s) (close-descriptor (process-descriptor p)) s)))))
(define-host (send-signal (fd int) (signal int)) int (c "syscall(SYS_pidfd_send_signal, fd, signal, NULL, 0) == 0 ? 0 : -errno"))
(define (|##os-device-process-signal| p signal) (if (|##vector-ref| p 2) 0 (send-signal (process-descriptor p) signal)))
(define (|##make-io-condvar-for-event| p) (new-io-condition (process-descriptor p) #f '()))
;; A port on a descriptor that somebody else closes
(define (|##open-predefined| direction name fd)
  ((if (= direction macro-direction-in) r7:open-input-file r7:open-output-file) (string-append "/proc/self/fd/" (r7:number->string fd))))
