;;; _gambit-syntax#.scm -- the part of _gambit#.scm (see there) that is syntax and not procedures. Part of gambit-syntax.sld.
;;;
;;; Ported from Gambit's lib/_gambit#.scm.
;;; Copyright (c) 1994-2025 by Marc Feeley, All Rights Reserved.
;;; Changed for Tower: syntax-case; no promise is forced by itself, and all vectors of numbers are there.
;;; SPDX-License-Identifier: Apache-2.0 OR LGPL-2.1-only

;; Structures and vectors: Tower's structures are laid out as Gambit's. The ## names are those of (gambit) where the form is used.
(define-syntax macro-vector-slot
  (r7:lambda (x)
    (syntax-case x ()
      ((k index struct) (with-syntax ((ref (datum->syntax #'k '|##vector-ref|))) #'(ref struct index)))
      ((k index struct val) (with-syntax ((set (datum->syntax #'k '|##vector-set!|))) #'(set struct index val))))))
(define-syntax macro-struct-slot
  (r7:lambda (x)
    (syntax-case x ()
      ((k index struct) (with-syntax ((ref (datum->syntax #'k '|##unchecked-structure-ref|))) #'(ref struct index #f #f)))
      ((k index struct val) (with-syntax ((set (datum->syntax #'k '|##unchecked-structure-set!|))) #'(set struct val index #f #f))))))

(define-syntax macro-force-vars (syntax-rules () ((_ vars expr) expr)))
(define-syntax macro-auto-force (syntax-rules () ((_ expr) expr)))
(define-syntax macro-no-force (syntax-rules () ((_ vars expr) expr)))
(define-syntax macro-no-check (syntax-rules () ((_ var arg-id form expr) expr)))
(define-syntax macro-if-auto-forcing (syntax-rules () ((_ forcing noforcing) noforcing)))
(define-syntax macro-if-s8vector (syntax-rules () ((_ yes . no) yes)))
(define-syntax macro-if-s16vector (syntax-rules () ((_ yes . no) yes)))
(define-syntax macro-if-u16vector (syntax-rules () ((_ yes . no) yes)))
(define-syntax macro-if-s32vector (syntax-rules () ((_ yes . no) yes)))
(define-syntax macro-if-u32vector (syntax-rules () ((_ yes . no) yes)))
(define-syntax macro-if-s64vector (syntax-rules () ((_ yes . no) yes)))
(define-syntax macro-if-u64vector (syntax-rules () ((_ yes . no) yes)))
(define-syntax macro-if-f32vector (syntax-rules () ((_ yes . no) yes)))
