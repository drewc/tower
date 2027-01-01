;; As small.scm, but it is the C that is made with --small (tests/wasm/run.sh).
(import (scheme base) (scheme write) (scheme inexact) (scheme case-lambda))
(include "small-body.scm")
