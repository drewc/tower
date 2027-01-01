;; --small (docs/BACKENDS.md) makes fewer copies of code; what a program prints stays. These are the places where it makes none.
(import (scheme base) (scheme write) (scheme inexact) (scheme case-lambda))
(include "small-body.scm")
