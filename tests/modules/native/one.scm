(import (scheme base) (tower host))
(host-declare (c "static int helper_value = 1;" "static int helper(void) { return helper_value; }"))
(define-host (one) int (c "helper()"))
