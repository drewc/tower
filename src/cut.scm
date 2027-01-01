;; The cut: IR -> segments, as data. It decides; a back end writes. See docs/LOWER-IR.md.
;;
;; The body of a segment is a tail expression as in the IR (docs/IR.md), but nothing in it is left to decide:
;;
;;   (call x F args SEGMENT frame . origin)     the call returns to that segment, which finds this frame
;;   (jump SEGMENT a ...)                       to a join or loop in another segment: its frame is pushed, the a are passed
;;   (goto label a ...)                         only to a join or loop in this segment: around this place, or among the copies
;;   (join j (p ...) after body)                `after' is what is done here: (jump ...) if another segment has it, (nowhere) if nothing here
;;                                              gets there, but only what comes behind a call
;;   (loop l (p ...) (a ...) body poll home)    poll: what each further turn starts with, (n . SEGMENT): is there space for n words, or for n = #f, has nobody
;;                                              interrupted? If not, on to the segment, which waits. #f if there is no further turn.
;;                                              home: the segment that comes back into this loop after that, or #f
;;   (do (%space n) T)                          the test of a procedure, where the way needs it
;;   (do (%self x) T)                           the closure of the next turn is x
;;
;; src/settle.scm works out what follows from that: what must be stored for a frame, tests of operations, who is to blame.
;; So all is known before a back end writes the first line. Segments are cut in the order in which they are first mentioned; what the
;; first one has used up, or has copied, counts for what comes later in the text, but never the other way around.

(define-record segment
  kind                                   ; entry, return, join, loop, or resumed: that only waits, and goes back to a loop
  label                                  ; of the join or loop, or #f
  number                                 ; of a return, in this procedure; of a resumed loop, in its home
  params                                 ; what is passed to it; of a return: the result, a variable or #f
  frame                                  ; what is on the stack: blocks.scm
  rare?                                  ; is it only for errors, slow arithmetic and the like?
  given                                  ; the credit with which it is entered; of an entry: must it test first?
  known                                  ; variables that hold procedures, as they have been called
  code                                   ; the IR, until it is cut; of `resumed', the home
  test                                   ; at its start: (space n); (credit n), no test, as so many words are covered; or #f
  interrupts?                            ; if it has no (space n): must it look for interrupts at its start, as a copy needs it?
  quiet                                  ; are its tests those of quiet code? See segments.scm
  kept                                   ; those of its frame that nothing in it changes, or #f if we do not know
  body
  copies                                 ; ((tail-copy ...) ...), reached by goto
  name)                                  ; for the back end

(define-record tail-copy                 ; of a loop, or of what follows a join, behind the segment's own code
  label
  params
  poll                                   ; as for a loop, but at each entrance; or #f
  rounds                                 ; how many copies of the body share a test: settle.scm
  entered                                ; loops that can be entered from here, by a goto from a loop around them
  known                                  ; procedures, as above
  body)

;; ---- What there is to cut ------------------------------------------------------------------------------

(define to-cut '())                      ; segments, the last one first
(define return-points '())               ; ((call credit . segment) ...): identity of a call -> where it returns to
(define return-count 0)
(define label-segments '())              ; ((label credit . segment) ...)
(define resumed-segments '())            ; ((label . segment) ...)
(define (quiet-body? t) (and (not count-tests?) (marked-quiet? t)))
(define (joins-of-quiet-code body)
  (define joins '())
  (let walk ((t body) (quiet (quiet-body? body)))
    (case (car t)
      ((let) (walk (cadddr t) quiet))
      ((do) (walk (caddr t) quiet))
      ((if) (walk (caddr t) quiet) (walk (cadddr t) quiet))
      ((call) (walk (list-ref t 4) quiet))
      ((join)
       (if quiet (set! joins (cons (cadr t) joins)))
       (walk (cadddr t) quiet) (walk (list-ref t 4) quiet))
      ((loop) (walk (list-ref t 4) (quiet-body? (list-ref t 4))))
      (else #f)))
  joins)
(define (label-quiet? l)
  (let ((code (cdr (assq l label-code))))
    (if (car code) (quiet-body? (cddr code)) (and (memq l quiet-joins) #t))))
(define cutting-quietly? #f)             ; is what we are cutting quiet code?

(define (start-cut! freely)              ; for each procedure; freely: how many operations may be copied
  (set! to-cut '()) (set! return-points '()) (set! return-count 0) (set! label-segments '()) (set! resumed-segments '())
  (set! variants '()) (set! self-label #f) (set! self-variable #f) (set! self-segment #f)
  (set! left-to-copy freely))
(define (request-segment! kind label number params frame rare? given known code quiet)
  (let ((s (make-segment kind label number params frame rare? given known code #f #f quiet #f #f '() #f)))
    (set! to-cut (cons s to-cut))
    s))
(define (finished-segments label)        ; those of the procedure whose entry has been requested, for a back end to write
  (let ((segments (settle-segments! (cut-all!))))
    (check-segments label segments)
    (cut-done label segments)))
(define (request-entry! params body test-first?)
  (set! called-before '())
  (note-called! body '())
  (set! quiet-joins (joins-of-quiet-code body))
  (request-segment! 'entry #f #f params '() #f test-first? '() body (quiet-body? body)))
(define (cut-all!)                       ; -> all segments of the procedure, in order
  (let loop ((l '()) (done '()))
    (cond ((pair? l) (cut-segment! (car l)) (loop (cdr l) (cons (car l) done)))
          ((pair? to-cut) (let ((next (reverse to-cut))) (set! to-cut '()) (loop next done)))
          (else (share-variants (reverse done))))))

;; What we give to a segment that is returned to: its credit, see segments.scm. Slow arithmetic always tests.
(define (credit-behind t)                ; for the call t
  (let ((frame (+ 1 (length (list-ref t 5)))))
    (cond ((rarely-called? (caddr t)) frame)
          (count-tests? 0)               ; see `credit-at-label'
          ((not credit) frame)
          (compact? 0)
          (else (min frame credit)))))
;; For a jump to one in another segment. If all that differs is how much credit there is, --small has no second segment.
;; If the tests are counted, each call must return to a segment that tests, or each to one that does not, whichever segment the call is in: a run that
;; is observed leaves loops for their own segments more often, and must count the same (docs/REPLAY.md). So there credit does not depend on the way.
(define (credit-at-label) (if (or compact? count-tests?) 0 (or credit usual-frame)))

;; To record and replay runs, the tests that a program passes are counted: see REPLAY in
;; vm.h. Those of loops and joins are not, and need another name.
(define count-tests? #f)

;; Where the call t returns to. If t is in several segments, one that it returns to may have counted on more than this one has left.
(define (return-segment t)
  (define left (credit-behind t))
  (or (let find ((l return-points))
        (and (pair? l) (if (and (eq? (car (car l)) t) (<= (cadr (car l)) left)) (cddr (car l)) (find (cdr l)))))
      (let* ((rest (list-ref t 4)) (rare? (or (rarely-called? (caddr t)) (rare-fallback? (caddr t))))
             (code (and (eq? (car rest) 'goto) (memq (cadr rest) leaf-joins) (cdr (assq (cadr rest) label-code))))      ; then it has what follows the join itself
             (params (if code (if (pair? (cadr code)) (list-head (cadr code) 1) '(#f)) (list (cadr t)))))
        (if (and count-tests? (assq t return-points)) (error "compiler: the number of tests depends on the way to this call:" t))
        (set! return-count (+ return-count 1))
        (let ((s (request-segment! 'return #f return-count params (list-ref t 5) rare? left (known-after t) (if code (cddr code) rest) cutting-quietly?)))
          (note-variants! s t return-points)
          (set! return-points (cons (cons t (cons left s)) return-points))
          s))))
;; The segment for a join or loop, for jumps from other segments. Its parameters arrive in registers, the other variables that it needs on the
;; stack: in the places where they are in the frames of calls, but without an address to return to.
;; That of a loop always tests. For a join there can be several: one that is jumped to may have counted on more credit than this one has left.
(define (label-segment l)
  (define code (cdr (assq l label-code)))
  (define given (if (car code) 0 (credit-at-label)))
  (or (let find ((e label-segments))
        (and (pair? e) (if (and (eq? (car (car e)) l) (<= (cadr (car e)) given)) (cddr (car e)) (find (cdr e)))))
      (let ((s (request-segment! (if (car code) 'loop 'join) l #f (cadr code) (label-info l) (and rare? (not (car code))) given '() (cddr code) (label-quiet? l))))
        (note-variants! s l label-segments)
        (set! label-segments (cons (cons l (cons given s)) label-segments))
        s)))
(define (jump-to-label l args) (cons 'jump (cons (label-segment l) args)))

;; Segments for the same call or label that differ in their credit are often the same code nevertheless: 3 to 10% of the segments in bench/real, by size.
;; Then one is enough. As they come from one place in the source, nobody who looks at a frame sees a difference either.
(define variants '())                    ; ((segment . an earlier one) ...)
(define (note-variants! s key others)
  (for-each (lambda (e) (if (eq? (car e) key) (set! variants (cons (cons s (cddr e)) variants)))) others))
(define (share-variants segments)          ; the first one stays: a direct function may have written its name (direct.scm)
  (define gone '())                      ; ((segment . the same one, which stays) ...)
  (define (stays s) (let ((e (assq s gone))) (if e (stays (cdr e)) s)))
  ;; Are a and b the same? Where they refer to themselves, we may assume that they are: if there is no difference then, there is none.
  (define (same? a b)
    (define (all-same? . parts) (every (lambda (part) (code? (part a) (part b))) parts))
    (define (code? x y)
      (cond ((eq? x y) #t)
            ((segment? x) (and (segment? y) (or (eq? (stays x) (stays y)) (and (eq? (stays x) a) (eq? (stays y) b)))))
            ((tail-copy? x)
             (and (tail-copy? y) (every (lambda (part) (code? (part x) (part y))) (list tail-copy-label tail-copy-poll tail-copy-entered tail-copy-known tail-copy-body))))
            ((pair? x) (and (pair? y) (not (eq? (car x) 'quote)) (code? (car x) (car y)) (code? (cdr x) (cdr y))))
            (else (eqv? x y))))
    (all-same? segment-kind segment-params segment-frame segment-rare? segment-quiet segment-known segment-test segment-interrupts? segment-kept segment-body segment-copies))
  (define (compare!)                     ; if two are the same, those that go there may be, too
    (let ((before gone))
      (for-each (lambda (v) (let ((a (stays (car v))) (b (stays (cdr v)))) (if (and (not (eq? a b)) (same? a b)) (set! gone (cons (if (memq b (memq a segments)) (cons b a) (cons a b)) gone))))) variants)
      (if (not (eq? gone before)) (compare!))))
  (define (redirect! t)                  ; t is ours alone, but for its operations
    (define (poll! p) (if p (set-cdr! p (stays (cdr p)))))
    (case (car t)
      ((let) (redirect! (cadddr t)))
      ((do) (redirect! (caddr t)))
      ((if) (redirect! (caddr t)) (redirect! (cadddr t)))
      ((call) (set-car! (list-tail t 4) (stays (list-ref t 4))))
      ((jump) (set-car! (cdr t) (stays (cadr t))))
      ((join) (redirect! (cadddr t)) (redirect! (list-ref t 4)))
      ((loop) (redirect! (list-ref t 4)) (poll! (list-ref t 5)))))
  (if (pair? variants) (compare!))
  (if (null? gone) segments
      (let ((left (remove (lambda (s) (assq s gone)) segments)))
        (for-each (lambda (s)
                    (when (segment-body s)
                      (redirect! (segment-body s))
                      (for-each (lambda (c) (redirect! (tail-copy-body c)) (let ((p (tail-copy-poll c))) (if p (set-cdr! p (stays (cdr p)))))) (segment-copies s))))
                  left)
        left)))

;; Which variables hold procedures, as they have been called, after each call: ((call variable ...) ...)
(define called-before '())
(define (note-called! t known)
  (case (car t)
    ((let) (note-called! (cadddr t) known))
    ((do) (note-called! (caddr t) known))
    ((if) (note-called! (caddr t) known) (note-called! (cadddr t) known))
    ((join) (note-called! (cadddr t) known) (note-called! (list-ref t 4) known))
    ((loop) (note-called! (list-ref t 4) known))
    ((call) (let ((known (if (and (record? (caddr t)) (not (memq (caddr t) known))) (cons (caddr t) known) known)))
              (if (pair? known) (set! called-before (cons (cons t known) called-before)))
              (note-called! (list-ref t 4) known)))
    (else #f)))
(define (known-after t) (let ((e (assq t called-before))) (if e (cdr e) '())))

;; ---- A segment ----------------------------------------------------------------------------------------------

;; With --small, only what costs nothing: for programs, like this compiler, of which the time in gcc matters more than the last percents.
(define compact? #f)
(define (compact!)
  (set! compact? #t)
  (set! little 3) (set! little-loop 0) (set! freely-copied 0) (set! freely-copied-in-library 0)
  (set! leaf-repeated 10) (set! leaf-repeated-in-loops 18) (set! rounds-in-large #f))

;; Arithmetic on numbers of any size is, most of the time, on small ones, and done in line;
;; calls of these procedures are for the others. A segment is rare if it is only reached by
;; returning from one of them, or from a call that is made because a leaf has met such a case (`rare-fallback?').
(define this-segment #f)
(define rare? #f)                        ; is it rare?
(define in-entry? #f)                    ; is it the first one of a procedure?
(define in-loop? #f)                     ; are we in the body of a loop?
(define blaming? #f)                     ; has %blame! said, on the way here, who is to blame?
(define labels-around '())               ; ((label . reached?) ...): what a goto can reach
(define polled? #f)                      ; has the segment started with a test that looks for interrupts?
(define interrupts? #f)                  ; or must it, because of a copy?
(define tests-inside? #f)                ; only those of the first segment count: the others make theirs at the start
(define given-credit #f)                 ; that of the segment, before its own code
(define space-used 0)                    ; at most, on all ways that we have cut since the start of the segment, but for tests that ask for more

(define (cut-segment! s)
  (define code (segment-code s))
  (define params (segment-params s))
  (define frame (segment-frame s))
  (define (test! what n) (set-segment-test! s (list what n)))
  (define (test-for-space!) (set! polled? #t) (test! 'space extra-space))
  ;; The test of a segment that is entered with some credit and has popped so many words.
  (define (test-with-credit! popped)
    (let* ((given (segment-given s)) (cost (segment-cost code)) (left (- given (segment-heap code))))
      (set-extra-space! (+ cost popped))
      (set! credit (and (>= left 0) (or (<= cost usual-frame) (<= cost given)) left))
      (set! given-credit (and credit given))
      (cond ((= cost 0) #f)
            (credit (test! 'credit cost))
            (else (test-for-space!)))))
  (define (in-frame!)
    (set-segment-kept! s (unchanged-in code (remove hole? frame)))
    (set! space-used (+ (segment-cost code) (length frame))))
  (define (body! f) (set-segment-body! s (f)) (set-segment-copies! s (cut-copies s code)))
  (set! this-segment s) (set! cutting-quietly? (segment-quiet s)) (set! rare? (segment-rare? s)) (set! in-entry? (eq? (segment-kind s) 'entry)) (set! in-loop? #f) (set! blaming? #f)
  (set! copies? (and (target-is? 'labels 'anywhere) (not rare?) (not count-tests?))) (set! copies '()) (set! entered '())
  (set! labels-around '()) (set! polled? #f) (set! interrupts? #f) (set! tests-inside? in-entry?) (set! homes #f)
  (case (segment-kind s)
    ((entry)
     (let ((starts-with-test? (and (eq? (car code) 'do) (equal? (cadr code) '(%test)))))
       (set! polled? #t)                 ; only the first segment is a loop's: see `self-label'
       (set-extra-space! (segment-cost code)) (set! space-used (segment-cost code))
       (set! credit 0)                   ; until there is a test
       (when (or (segment-given s) starts-with-test?)
         (set! credit #f)
         (test-for-space!)
         (homes-possible! params))
       (body! (lambda () (cut (if (and starts-with-test? (not (segment-given s))) (caddr code) code))))))
    ((return)
     (homes-possible! params) (test-with-credit! (+ 1 (length frame))) (in-frame!) (body! (lambda () (cut code))))
    ((join)
     (homes-possible! params) (test-with-credit! (length frame)) (in-frame!) (body! (lambda () (cut code))))
    ((loop)
     (set! credit #f)
     (set-extra-space! (+ (segment-cost code) (length frame)))
     (test-for-space!) (homes-possible! params) (in-frame!)
     (body! (lambda () (cut-loop (segment-label s) params #f code)))))
  (set-segment-interrupts?! s interrupts?)
  (if (not (eq? (segment-kind s) 'resumed)) (set-segment-code! s #f)))

(define (cut t)
  (define (with-rest n rest) (append (list-head t n) (cons rest (list-tail t (+ n 1)))))
  (case (car t)
    ((let) (with-rest 3 (cut (cadddr t))))
    ((do)
     (case (car (cadr t))
       ((%blame!)                        ; until the end of the segment, or of this branch
        (let ((before blaming?))
          (set! blaming? #t)
          (let ((rest (cut (caddr t)))) (set! blaming? before) (with-rest 2 rest))))
       ((%test)
        (if (not tests-inside?) (cut (caddr t))
            (let ((before credit))
              (set! credit #f)
              (let ((rest (cut (caddr t)))) (set! credit before) (list 'do (list '%space extra-space) rest)))))
       (else (with-rest 2 (cut (caddr t))))))
    ((if) (let* ((yes (cut (caddr t))) (no (cut (cadddr t)))) (cons 'if (cons (cadr t) (cons yes (cons no (cddddr t)))))))
    ((tail)
     (if (and (calls-itself? (cadr t)) (not (eq? this-segment self-segment))
              (or (assq self-label labels-around)
                  (and (needs-no-space? (cddr (cdr (assq self-label label-code))) #t) (copy-label? self-label))))
         (let ((turn (cut-goto self-label (caddr t)))) (if self-variable (list 'do (list '%self self-variable) turn) turn))
         t))
    ((call) (with-rest 4 (return-segment t)))
    ((join)
     (match t
       ((_ j params after body)
        (know-label! j #f params after)
        (let* ((entry (cons j #f)) (new-body (begin (set! labels-around (cons entry labels-around)) (cut body))))
          (set! labels-around (delete-entry entry labels-around))
          (list 'join j params
                (cond ((not (cdr entry)) '(nowhere))
                      ((in-place-of-jump? j after body) (cut after))
                      (else (jump-to-label j params)))
                new-body)))))
    ((loop)
     (match t
       ((_ l params inits body)
        (know-label! l #t params body)
        ;; A loop that calls nothing is always here: to enter it by a jump costs 1 to 10% in programs with many short loops.
        (cond ((memq l entered) (cons 'goto (cons l inits)))
              ((or rare? (and (loops-after-call? l body) (not (and in-entry? (may-copy? body))))) (jump-to-label l inits))
              (else (cut-loop l params inits body))))))
    ((goto) (cut-goto (cadr t) (cddr t)))
    (else t)))

(define (cut-goto l args)
  (let ((entry (or (assq l labels-around) (and (copy-label? l) (assq l labels-around)))))
    (if entry (set-cdr! entry #t))
    (if entry (cons 'goto (cons l args)) (jump-to-label l args))))
(define (delete-entry entry l) (if (eq? (car l) entry) (cdr l) (cons (car l) (delete-entry entry (cdr l)))))

;; What follows a join point is written in its place where a procedure starts or in a loop: see `little' in segments.scm.
(define (in-place-of-jump? j after body)          ; for (join j params after body)
  (or in-entry? in-loop? (always-in-place? j after)        ; there is little of it, also of leaf-joins: see leaves.scm
      (not (or rare? (contains-call? body)))))

;; The first time around needs no test: the space it takes is part of segment-cost, for which the segment has
;; tested, or the loop around this one in this turn; and what comes before it is done only once. (When
;; the tests are counted, that would depend on whether we come from above or start again: see REPLAY in vm.h.)
(define (cut-loop l params inits body)
  (let ((entry (cons l #f)) (outer in-loop?) (outer-quiet cutting-quietly?))
    (set! in-loop? #t) (set! cutting-quietly? (label-quiet? l))
    (set! labels-around (cons entry labels-around))
    (let* ((new-body (cut body)) (again? (or (cdr entry) count-tests?))      ; else each turn goes on in another segment
           (home (and again? (home-of! l params)))
           (resumed (assq l resumed-segments))
           (poll (and again? (cons (and (iteration-allocates? body (list (cons l params))) extra-space)
                                   (if resumed (cdr resumed) (label-segment l))))))
      (set! in-loop? outer) (set! cutting-quietly? outer-quiet)
      (set! labels-around (delete-entry entry labels-around))
      (list 'loop l params inits new-body poll home))))

;; A loop that is interrupted goes on where it was: in the segment that it had to leave, its `home'. For this it has a segment of its own, but that only
;; asks for space as all do, and then goes back:
;;
;;     SEGMENT(f_loop_1) { POLL_POPPED(f_loop_1, ...); RESUME(f, 1); }
;;
;; RESUME enters f with registers that make its test fail, the one at the start, which is there for all calls; and only where a test fails, f
;; asks whether it is resumed. So this costs nothing, and the loop, with all that follows it, need not be there a second time. What comes before the test in f
;; must only be loads: RESUME sees to it that they find something, but there must be no double in a register. See vm.h.
(define homes #f)                        ; how many loops have this segment as their home; #f: it cannot be one
(define most-homes 7)
(define (homes-possible! vars)           ; those that arrive in registers
  (set! homes (and compact? (target-is? 'labels 'anywhere) (not count-tests?) (not (any (lambda (v) (and (var? v) (flonum-var? v))) vars)) 0)))
;; This segment is at the label of loop l, whose test may fail, or which another segment enters: is it to be the home?
(define (home-of! l params)
  (and homes (not blaming?) (< homes most-homes) (not (assq l label-segments)) (not (assq l resumed-segments))
       (< (length (segment-frame this-segment)) 1000) (same-places? (label-info l) (segment-frame this-segment))
       (let ((s (request-segment! 'resumed l (+ homes 1) params (label-info l) #t 0 '() this-segment (label-quiet? l))))
         (set! homes (+ homes 1))
         (set-segment-test! s (list 'space extra-space))
         (set! resumed-segments (cons (cons l s) resumed-segments))
         s)))
;; What this segment has found in its frame is not stored again (`in-place?'). After RESUME it is there if the label has it at the same place. (We know no program
;; that goes wrong without this test: what comes after the loop is laid out like the loop. But nothing else makes sure of it.)
(define (same-places? frame before)
  (define (place l) (length l))          ; from the bottom, of the first one in l
  (or (null? before)
      (let loop ((l frame)) (or (null? l) (and (let ((b (memq (car l) before))) (or (hole? (car l)) (not b) (= (place b) (place l)))) (loop (cdr l)))))))

;; ---- Copies ---------------------------------------------------------------------------------------------------

;; A turn of a loop that calls something would be two segments: the one that the call returns to would jump to that of the loop, with all
;; variables in registers and `vm.more', and this would push the same frame again. Instead, the segment has a copy of the body of the loop: behind its
;; own code, with a label, so that it is there once for all ways that lead to it; and the same for what follows a join, if there is little
;; of it (`worth-copying?'). The next call of the same procedure at the same place returns to this very segment: so a turn is one segment.
;; Its frame is where the last one was: gcc sees that a variable that has not changed is there already (which is why the test for interrupts
;; must not look like something that changes memory: vm.h).
;;
;; The test: a loop needs one in each turn. If a turn allocates nothing, and its frames have the usual size, it is enough to look
;; for interrupts, as the frames take turns at the same place (see `usual-frame'). Else it tests for space, and the credit starts afresh.
(define copies? #f)                      ; may this segment have any?
(define copies '())                      ; labels of those not yet cut, the last one first
(define freely-copied 1000)              ; operations, in a procedure
(define freely-copied-in-library 150)
(define little-loop 30)
(define left-to-copy 0)
(define (may-copy? code)                 ; if so, it counts
  (let ((left (size-left left-to-copy code)))
    (and copies? (>= left 0)
         (begin (set! left-to-copy left) #t))))
;; Can a copy of this body do without a test for space? Also if the test at the start allowed for it, and we get here only once after that.
(define (needs-no-space? body loop?)
  (let ((cost (segment-cost body)))
    (and (= (segment-heap body) 0) (<= cost usual-frame) (or (not credit) (and (<= cost credit) (or (not loop?) (= credit given-credit)))))))
;; Behind a call, nothing is known that would make a copy of what follows a join better than the one that all can jump to; but
;; a jump and the loads cost more than very little code.
(define (worth-copying? code) (short? (if (car code) little-loop little) (cddr code)))
;; If l can be copied into this segment, it will be: then a goto can reach it.
(define (copy-label? l)
  (let ((code (cdr (assq l label-code))))
    (and (worth-copying? code) (may-copy? (cddr code))
         (begin (set! copies (cons l copies))
                (set! labels-around (append labels-around (list (cons l #t))))
                #t))))

(define entered '())                     ; loops that a loop around them can enter by a goto
(define (cut-copies s code)              ; of segment s, whose own code is cut
  (define given credit)
  (define known (if (null? (segment-known s)) '() (let ((changed (changed-in code))) (remove (lambda (f) (memq f changed)) (segment-known s)))))
  (let loop ((done '()))
    (if (null? copies) (begin (set! entered '()) (reverse done))
        (let ((l (car copies)))
          (set! copies (cdr copies))
          (set! credit given)
          ;; A loop around one of the copies enters it by a goto (`cut'). What the inner one finds in the frame, the outer one then sets: so
          ;; that is no other variable of C.
          (set! entered (filter (lambda (l) (car (cdr (assq l label-code)))) (map car labels-around)))
          (loop (cons (cut-copy l (cdr (assq l label-code)) (filter (lambda (f) (memq f (label-info l))) known)) done))))))
(define (cut-copy l code known)          ; code: (loop? params . body)
  (define body (cddr code))
  (define loop? (car code))
  (define cost (segment-cost body))
  (define free?
    (or (needs-no-space? body loop?)
        (and (not credit) (<= (+ space-used cost usual-frame) free-space) (once-in-segment? l) (begin (set! space-used (+ space-used cost)) #t))))
  ;; The others that have no test may come after this one's. If it has only what needs no asking, what it takes counts for those after it, too.
  (set-extra-space! (if (or free? credit) cost (+ cost space-used)))
  (if (and (not free?) (not credit) (= extra-space 0)) (set! space-used (+ space-used cost)))
  (if (not free?) (set! credit #f))
  (if (and free? loop? (not polled?) (once-in-segment? l)) (set! interrupts? #t))
  (let ((poll (and (if free? (and loop? (not (once-in-segment? l))) (> cost 0))
                   (cons (and (not free?) extra-space) (label-segment l))))
        (around entered))
    (set! in-loop? loop?) (set! cutting-quietly? (label-quiet? l))
    (let ((new-body (cut body)))
      (set! in-loop? #f) (set! cutting-quietly? (segment-quiet this-segment))
      (make-tail-copy l (cadr code) poll 1 around known new-body))))
;; Can the copy of l be reached from itself without a call in between? If not, the test with which the segment has started is enough.
(define (once-in-segment? l)
  (let ((again? #f))
    (for-each-here (lambda (t) (if (and (eq? (car t) 'goto) (eq? (cadr t) l)) (set! again? #t))) (cddr (cdr (assq l label-code))))
    (not again?)))
;; f gets all parts of tail expression t, and of the code of all labels that it can go to, without what follows calls: so all that a
;; segment with t may have. What is not worth copying is in another one.
(define (for-each-here f t)
  (let ((seen '()))
    (define (look t)
      (case (car t)
        ((let) (f t) (look (cadddr t)))
        ((do) (f t) (look (caddr t)))
        ((if) (f t) (look (caddr t)) (look (cadddr t)))
        ((join) (f t) (look (cadddr t)) (look (list-ref t 4)))
        ((loop) (f t) (look (list-ref t 4)))
        ((goto)
         (f t)
         (let ((code (and (not (memq (cadr t) seen)) (assq (cadr t) label-code))))      ; the others are in t
           (when (and code (worth-copying? (cdr code))) (set! seen (cons (cadr t) seen)) (look (cddr (cdr code))))))
        ((tail) (if (calls-itself? (cadr t)) (look (cons 'goto (cons self-label (caddr t)))) (f t)))
        (else (f t))))
    (look t)))

;; A procedure that calls itself and then goes on by itself, as (begin (walk (car t)) (walk (cdr t))), is a loop for the segments behind
;; the first call: this label stands for all of the body. The loop's own segment is the first of the procedure, which is as before. If the body
;; takes space, that is better: it tests only on the ways that need it (`place-tests').
;;
;; With captured variables, it is one if the procedure calls itself with its own closure, the variable x of (let x (self) ...) at its start.
;; Then `self' is x again when the body begins, and the body fetches the variables from there.
(define self-label #f)
(define self-procedure #f)               ; its label
(define self-variable #f)                ; x, or #f if it has captured nothing
(define self-segment #f)
(define (calls-itself? f)                ; f: what is called
  (and self-label (pair? f) (eq? (car f) 'known) (equal? (cadr f) self-procedure)
       (if (pair? (cddr f)) (eq? (caddr f) self-variable) (not self-variable))))
(define (own-closure t)                  ; x, or #f
  (cond ((not (eq? (car t) 'let)) #f)
        ((equal? (caddr t) '(self)) (cadr t))
        (else (own-closure (cadddr t)))))
(define (know-self! label entry closure? body)     ; entry: the segment
  (set! self-label (new-label 'again #f))
  (set! self-procedure label)
  (set! self-variable (and closure? (own-closure body)))
  (set! self-segment entry)
  (set-label-info! self-label '())
  (set! label-segments (cons (cons self-label (cons 0 entry)) label-segments))
  (know-label! self-label #t (segment-params entry) body))

;; ---- What stays in its place --------------------------------------------------------------------------------------

;; Those of vars, which a segment with the code t has found in its frame, that nothing in it changes. If it pushes the same frame again, they are
;; there already, as nothing is written to where it was; except by a host function, which can call us back: then #f.
(define (unchanged-in t vars)
  (define changed (changed-in t))
  (and (not (memq 'host changed)) (filter (lambda (v) (not (memq v changed))) vars)))
(define (changed-in t)                   ; variables; and `host' if there is a host function
  (define changed '())
  (define (change! x) (set! changed (cons x changed)))
  (define (operation! s) (if (and (pair? s) (find-host-function (car s))) (change! 'host)))
  (for-each-here (lambda (t)
                   (case (car t)
                     ((let) (change! (cadr t)) (operation! (caddr t)))
                     ((do if) (operation! (cadr t)))
                     ((join loop) (for-each change! (caddr t)))
                     ((goto) (let ((code (assq (cadr t) label-code)))
                               (if code (for-each (lambda (p a) (if (not (eq? p a)) (change! p))) (cadr (cdr code)) (cddr t)))))))
                 t)
  changed)
;; Is x, the last but n in a frame that segment s pushes, already there?
(define (in-place? x n s)
  (let ((kept (segment-kept s)) (before (segment-frame s)))
    (and kept (< n (length before))
         (let ((y (list-ref before (- (length before) n 1))))
           (cond ((hole? x) (hole? y))
                 ((pack? x) (and (pack? y) (any pack? kept)))
                 (else (and (eq? x y) (memq x kept) #t)))))))
