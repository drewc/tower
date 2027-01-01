(import (scheme base) (scheme write) (only (tower core) %load-module))
(define found (%load-module (string->utf8 "./fits.good")))
(write (if (symbol? found) (symbol->string found) 'loaded))
(newline)
