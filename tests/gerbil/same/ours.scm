;; ours.scm -- what same.scm needs on our side: how it starts, and two procedures that Gerbil's runtime defines, which is not in this program.
(define start#main (lambda arguments (apply same#main arguments)))
