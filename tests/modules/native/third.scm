(import (scheme base) (tower host))
(host-declare (c "int third_number(void); int extra_number(void);"))
(define-host (third) int (c "third_number() + 10 * extra_number()"))
