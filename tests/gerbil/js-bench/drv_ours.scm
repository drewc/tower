;;; drv_ours.scm -- for the stand-in only: it has no define-structure, so the type of a structure is made here
;;; (an id, a name, no flags, no super, the fields). The benchmark's main is called by convert.py (-main).
(set! g-struct-type (vector 'type 'pt "pt" 0 #f '#(x y)))
