;;; gambit-start.scm -- part of gambit.sld, the last: what runs when the program starts. A call at load makes what it mentions not inlinable
;;; in all that is defined after it.
(join-group! |##primordial-thread|)
;; The top levels of a program with JavaScript are a thread from the start: else the event loop has no turn while they run
(cond-expand (,(compilation-target? js) (primordial!)) (else #f))
