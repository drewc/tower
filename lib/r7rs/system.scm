;;; system.scm -- the process, its environment, and time.

;; The strings that Linux shows, each ended by a zero byte, in a file of /proc.
(define (%proc-strings path)
  (let ((l (string-split (read-file path) #\nul)))
    (list-head l (- (length l) 1))))

(define (r7:command-line) (map utf8->text (%proc-strings "/proc/self/cmdline")))

(define (r7:get-environment-variables)
  (append-map (lambda (s)
                (let ((i (string-index s #\=)))
                  (if i
                      (list (cons (utf8->text (substring s 0 i))
                                  (utf8->text (substring s (+ i 1) (string-length s)))))
                      '())))
              (%proc-strings "/proc/self/environ")))
(define (r7:get-environment-variable name)
  (let ((entry (r7:assoc (if (text? name) name (%wrong 'get-environment-variable "not a string" name)) (r7:get-environment-variables))))
    (if entry (cdr entry) #f)))

;; Linux keeps the last 8 bits. So that no other number looks like success, 256 becomes 1.
(define (%exit-status l)
  (cond ((or (null? l) (eq? (car l) #t) (eq? (car l) 0)) 0)
        ((and (fixnum? (car l)) (not (eq? (bitwise-and (car l) 255) 0))) (car l))
        (else 1)))
(define (r7:exit . status)
  (%rewind! (%winds) '())               ; run what dynamic-wind promised
  (exit (%exit-status status)))
(define (r7:emergency-exit . status) (%exit (%exit-status status)))

(define (r7:current-jiffy) (%clock))
(define (r7:jiffies-per-second) 1000000000)
(define (r7:current-second) (/ (fixnum->flonum (%wall-clock)) 1e6))

(define (r7:features) (map string->symbol %features))
(define %features
  '("r7rs" "exact-closed" "exact-complex" "ieee-float" "full-unicode" "ratios" "posix" "unix" "linux"
    "tower" "srfi-1" "srfi-2" "srfi-6" "srfi-8" "srfi-9" "srfi-11" "srfi-16" "srfi-18" "srfi-21" "srfi-23" "srfi-26" "srfi-28" "srfi-39"
    "srfi-69" "srfi-132" "srfi-133" "srfi-151" "srfi-152"))      ; lib/srfi/
