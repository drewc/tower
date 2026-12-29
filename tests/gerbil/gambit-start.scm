;;; gambit-start.scm -- part of gambit.sld, the last: what runs when the program starts. A call at load makes what it mentions not inlinable
;;; in all that is defined after it.
(set-thread-link! |##primordial-thread| (ring-add! (group-threads primordial-group) |##primordial-thread|))
