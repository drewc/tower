(import (scheme base) (tower host))
(host-declare (c "static int helper_value = 2;" "static int helper(void) { return helper_value; }"))
(define-host (two) int (c "helper()"))
