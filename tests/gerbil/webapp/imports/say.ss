(export say)
(extern namespace: #f scheme)
(def (say . l) (for-each (lambda (x) (display x) (display " ")) l) (newline))
(say "say runs")
