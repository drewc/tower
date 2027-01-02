;;; _gambit#.scm -- Tower's port of Gambit's lib/_gambit#.scm and of what it includes: the part that (gambit) does not have in files of its own. Part of gambit.sld,
;;; so that a program, and what it evaluates, has these names (the syntax is in _gambit-syntax#.scm); (include "~~lib/_gambit#.scm"), also by the path that path-expand makes of it, adds nothing more.
;;;
;;; Ported from Gambit's lib/_kernel#.scm, _fifo#.scm, _num#.scm, _io#.scm, _system#.scm and _gambit#.scm.
;;; Copyright (c) 1994-2025 by Marc Feeley, All Rights Reserved.
;;; Changed for Tower: Gambit's macros that stand for values are procedures here, as the rest of (gambit).
;;; SPDX-License-Identifier: Apache-2.0 OR LGPL-2.1-only
;;;
;;; Not ported, because what they would say of Tower is not true, or nothing here asks for them: GC hash tables and continuations (other layouts), port settings,
;;; define-prim, define-procedure and the type checks, the types of libraries, and the macros that depend on the compiler's target and options.

;; Type tags, and the subtypes' kinds
(define (macro-type-mem1) 1)
(define (macro-type-special) 2)
(define (macro-type-mem2) 3)
(define (macro-type-subtyped) (macro-type-mem1))
(define (macro-subtype-ovector? x) (|##fx<| x 8))
(define (macro-subtype-bvector? x) (|##fx<| 16 x))

;; Special objects
(define (macro-unbound1-obj) |#!unbound|)
(define (macro-unbound2-obj) |#!unbound2|)
(define (macro-missing-argument-obj) missing-argument)

;; Fifos, as gambit-threads.scm has them: a pair of the last pair and the list
(define (macro-fifo-remove-all! fifo)
  (declare (not interrupts-enabled))
  (let ((head (macro-fifo-next fifo)))
    (macro-fifo-tail-set! fifo fifo)
    (macro-fifo-next-set! fifo '())
    head))
(define (macro-fifo-remove-head! fifo)
  (declare (not interrupts-enabled))
  (let ((head (macro-fifo-next fifo)))
    (if (|##pair?| head)
        (let ((next (macro-fifo-next head)))
          (if (|##null?| next) (macro-fifo-tail-set! fifo fifo))
          (macro-fifo-next-set! fifo next)
          (macro-fifo-next-set! head '())))
    head))
(define (macro-fifo-insert-at-head! fifo elem)
  (let ((x (|##cons| elem '())))
    (declare (not interrupts-enabled))
    (let ((head (macro-fifo-next fifo)))
      (if (|##null?| head) (macro-fifo-tail-set! fifo x))
      (macro-fifo-next-set! fifo x)
      (macro-fifo-next-set! x head)
      (|##void|))))
(define (macro-fifo-advance-to-tail! fifo)
  (let ((new-head (macro-fifo-tail fifo)))
    (macro-fifo-next-set! fifo new-head)
    (macro-fifo-elem new-head)))
(define (macro-fifo-advance! fifo)
  (let* ((head (macro-fifo-next fifo)) (new-head (macro-fifo-next head)))
    (macro-fifo-next-set! fifo new-head)
    (macro-fifo-elem new-head)))

;; Ports: the kinds of ports, and the directions
(define (macro-none-kind) 0)
(define (macro-waitable-kind) 1)
(define (macro-object-kind) 3)
(define (macro-character-kind) 7)
(define (macro-byte-kind) 15)
(define (macro-device-kind) 31)
(define (macro-direction-in) 1)
(define (macro-direction-out) 2)
(define (macro-direction-inout) 3)
(define (macro-raw-device-port? x) (raw-device-port? x))

;; Numbers
(define (macro-inexact-+0) 0.)
(define (macro-inexact--0) -0.)
(define (macro-inexact-+1) 1.)
(define (macro-inexact--1) -1.)
(define (macro-inexact-+2) 2.)
(define (macro-inexact--2) -2.)
(define (macro-inexact-+4) 4.)
(define (macro-inexact-+1/2) .5)
(define (macro-inexact--1/2) -.5)
(define (macro-inexact-+1/4) .25)
(define (macro-inexact-+pi) 3.141592653589793)
(define (macro-inexact--pi) -3.141592653589793)
(define (macro-inexact-+pi/2) 1.5707963267948966)
(define (macro-inexact--pi/2) -1.5707963267948966)
(define (macro-inexact-+3pi/4) 2.356194490192345)
(define (macro-fnv1a-prime-32bits) #x01000193)
(define (macro-fnv1a-offset-basis-32bits) #x811c9dc5)
(define (macro-fnv1a-prime-fixnum32) #x01000193)
(define (macro-fnv1a-offset-basis-fixnum32) #x011c9dc5)

;; The codes with which a program ends
(define (macro-EXIT-CODE-OK) 0)
(define (macro-EXIT-CODE-USAGE) 64)
(define (macro-EXIT-CODE-DATAERR) 65)
(define (macro-EXIT-CODE-NOINPUT) 66)
(define (macro-EXIT-CODE-NOUSER) 67)
(define (macro-EXIT-CODE-NOHOST) 68)
(define (macro-EXIT-CODE-UNAVAILABLE) 69)
(define (macro-EXIT-CODE-SOFTWARE) 70)
(define (macro-EXIT-CODE-OSERR) 71)
(define (macro-EXIT-CODE-OSFILE) 72)
(define (macro-EXIT-CODE-CANTCREAT) 73)
(define (macro-EXIT-CODE-IOERR) 74)
(define (macro-EXIT-CODE-TEMPFAIL) 75)
(define (macro-EXIT-CODE-PROTOCOL) 76)
(define (macro-EXIT-CODE-NOPERM) 77)
(define (macro-EXIT-CODE-CONFIG) 78)
