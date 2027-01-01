;;; all.scm -- the run-time library of R7RS programs, in the core language.
;;;
;;; What R7RS shares with the core, such as car or for-each, is used as it is:
;;; src/r7rs-names.scm says which. See docs/R7RS.md.

(include "operands.scm")
(include "unicode.scm")
(include "numbers.scm")
(include "chars.scm")
(include "complex.scm")
(include "utf-8.scm")
(include "strings.scm")
(include "data.scm")
(include "control.scm")
(include "threads.scm")
(include "buffers.scm")
(include "ports.scm")
(include "write.scm")
(include "read.scm")
(include "system.scm")
