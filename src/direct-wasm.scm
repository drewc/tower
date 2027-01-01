;; Direct functions in WebAssembly: the printer for what src/direct.scm has decided (docs/DIRECT.md), and what the runtime needs for it. See
;; "Direct functions" in docs/WASM.md. What it does in C, src/direct-c.scm and runtime/c/vm.h do.
;;
;; A direct function gets, as i32, how many bytes are left for frames, `room', and the end of the heap if it may allocate; then its closure, if it has one,
;; and the arguments. It returns a value, or the word 4 if it has stopped, which is no value; and before it the end of the heap, if it may allocate.
;; A frame that would be on our stack is at `floor' + room, so when the function stops everybody knows where to write.
;;
;; The engine's stack is small, and who overflows it is dead. So the room is divided: `wasm-direct-bytes'.

(define wasm-stopped '(l 4))             ; a return address with no function
(define wasm-directs '())                ; a `wasm-direct' for each procedure that has a direct function, the last one first
(define wasm-directs-by-label (make-table))
(define wasm-direct-functions (make-table))   ; label -> function
(define-record wasm-direct
  label parameters
  closure?                               ; does it get its closure?
  clause?                                ; see segments.scm
  body                                   ; as segments have it, for `quick-ways'
  slow                                   ; the function of its first segment
  form                                   ; from `direct-form'
  split                                  ; from `split-direct', or #f
  rest                                   ; the function for the rest, if it is split
  calls                                  ; labels of the direct functions that it calls, when it has been written
  host)                                  ; at most how many bytes of the engine's stack for each byte of ours: `wasm-note-stack!'

(define (wasm-direct-signature label words) (wasm-signature-for label (make-string words 76)))        ; words: how many of them are passed
(define (wasm-signature-for label types)
  (string-append (if (allocating? label) "ii" "i") types (if (allocating? label) ">iL" ">L")))
(define (wasm-direct-function label)
  (or (table-ref wasm-direct-functions label #f)
      (let ((f (wasm-new-function (string-append (symbol->string label) " direct") (wasm-direct-signature label (- (direct-args-of label) (if (allocating? label) 1 0))))))
        (table-set! wasm-direct-functions label f)
        f)))

;; While its procedure is being cut: decide, and name the segments that it may go on in. The code is written when all are known, as it has parts of others.
(define (wasm-prepare-direct! label parameters closure? segment body plain)
  (define form (direct-form label parameters closure? segment (annotate-live (with-resumptions label plain))))
  (define split (split-direct form))
  (define (rest-function) (wasm-new-function (string-append (symbol->string label) " direct rest") (wasm-signature-for label (string-append (if closure? "L" "") (string-append* (map (lambda (v) (symbol->string (wasm-tree-type v))) (cadr split)))))))      ; a double stays one
  (define (go-on! how) (if (eq? (car how) 'at) (wasm-segment-function (cadr how)) (wasm-return-function (caddr how) #f '())))
  (define (name-segments! t)
    (case (car t)
      ((call) (wasm-return-function (list-ref t 4) #f (list-tail t 7)))
      ((stopping) (go-on! (cadr t)))
      ((do) (if (eq? (car (cadr t)) '%no-interrupt) (go-on! (cadr (cadr t))))))
    #f)
  (check-direct form)
  (decided-part? name-segments! form)
  (let ((d (make-wasm-direct label parameters closure? clause? body (segment-name segment) form split (and split (rest-function)) '() 0)))
    (set! wasm-directs (cons d wasm-directs))
    (table-set! wasm-directs-by-label label d)))
(define (wasm-direct-of label) (or (table-ref wasm-directs-by-label label #f) (error "compiler: a direct function that nobody has written:" label)))

;; ---- The function that is being written --------------------------------------------------------------

;; An operation that fails goes to `wasm-stop' in a direct function: (block label . used?). Elsewhere this is #f, and it raises an error: `wasm-emit-trap'.
(define wasm-stop #f)
(define wasm-ways-out 0)                 ; how many have been written
(define (wasm-stop-tree) (set! wasm-ways-out (+ wasm-ways-out 1)) (set-cdr! wasm-stop #t) `(br ,(car wasm-stop)))
(define wasm-room-used 0)                ; bytes of frames between the room that the function got and that of what we write
(define wasm-inside #f)                  ; are we in a head that takes the place of a call? Then (variable for the result, block to leave with it, block to leave with `stopped')
(define wasm-rest-to #f)                 ; are we in one that takes the place of a jump to ourselves? Then the variables of the rest
(define wasm-returned #f)                ; what the last call has returned
(define wasm-reached '())                ; labels of joins to which there is a jump. What only comes after a stop may call what is not direct
(define wasm-start #f)                   ; (loop label . used?), if the function calls itself last
(define wasm-writing #f)                 ; the wasm-direct

(define (wasm-direct-result! word)       ; the function returns this
  (wasm-out! (if (allocating? direct-label) `(return ,wasm-hp ,word) `(return ,word))))
(define (wasm-stopped! word)             ; and with this, `wasm-stopped', it stops
  (if wasm-inside (begin (wasm-set-local! (car wasm-inside) word) (wasm-out! `(br ,(caddr wasm-inside)))) (wasm-direct-result! word)))
(define (wasm-frame-end words)           ; the address where a frame of so many words begins, i32
  (wasm-in-local 'i `(i32.sub (i32.add (global.get floor) (local.get 0)) (i ,(+ wasm-room-used (* 8 words))))))
(define (wasm-emit-frame! sp back words) ; back: the segment that is returned to, or #f
  (if back (wasm-out! `(i64.store 0 ,sp (l ,(+ 4 (* 8 (wasm-slot-of (segment-name back))))))))
  (for-each (lambda (w i) (wasm-out! `(i64.store ,(* 8 (if back (+ i 1) i)) ,sp ,w))) words (iota (length words))))
(define (wasm-lacks! test)               ; stop if this is so: there is no space, or it is time for others
  (wasm-out! `(if ,test ((global.set lacks (i 1)) ,(wasm-stop-tree)))))

;; Stop, and go on as `how' says. Flonums get boxes now, if they need them.
(define (wasm-emit-stopping! how returned words)
  (define outer wasm-stop)
  (set! wasm-stop #f)
  (match how
    (('at to frame self . args)
     (let* ((f (segment-name to)) (saved (map wasm-word-of frame)) (values (map wasm-word-of args)) (values (if (eq? (segment-kind to) 'entry) (cons (if self wasm-self-tree '(l 5)) values) values))
            (sp (wasm-frame-end (length frame))))
       (wasm-emit-frame! sp #f saved)
       (wasm-stopped! `(call ,(wasm-stop-function (wasm-function-signature f)) ,sp ,@values (l (fix ,(wasm-slot-of f)))))))
    (('behind x to frame)
     (let ((sp (wasm-frame-end (+ 1 (length frame)))))
       (wasm-emit-frame! sp to (map (lambda (v) (wasm-saved-word v words)) frame))
       (wasm-stopped! `(call $stop-returning ,sp ,returned)))))
  (set! wasm-stop outer))
(define wasm-frame-words '())            ; ((variable . tree) ...): the words of flonums that are doubles here, for frames
(define (wasm-saved-word v words) (let ((e (assq v words))) (if e (cdr e) (wasm-word-of v))))

;; What f writes is operation s. If it can stop, src/direct.scm must have known that.
(define (wasm-emit-that x s f)
  (if (and stop-often? (can-fail? x s)) (wasm-out! `(if (call $stop-now) (,(wasm-stop-tree)))))
  (let ((before wasm-ways-out))
    (match (check-of s) ((_ tests blame a b) (wasm-emit-check! tests blame a b)) (_ #f))
    (let ((result (f (without-tests s))))
      (if (not (or (= before wasm-ways-out) (can-fail? x s))) (error "compiler: this operation can stop a direct function:" s))
      result)))

(define (wasm-emit-direct t)
  (case (car t)
    ((stopping)
     (let* ((outer wasm-stop) (stop (cons (list 'stop) #f)) (returned wasm-returned) (words wasm-frame-words))
       (set! wasm-stop stop)
       (let ((code (wasm-collected (lambda () (wasm-emit-direct (caddr t))))))
         (wasm-out! (if (cdr stop) `(block ,(car stop) ,@code) (cons 'seq code)))
         (if (cdr stop) (wasm-emit-stopping! (cadr t) returned words)))
       (set! wasm-stop outer)))
    ((stop) (wasm-out! (wasm-stop-tree)))
    ((let) (wasm-emit-that (cadr t) (caddr t) (lambda (s) (wasm-emit-operation (cadr t) s))) (wasm-emit-direct (cadddr t)))
    ((do)
     (let ((s (cadr t)))
       (define (stop-now!) (if stop-often? (wasm-lacks! '(call $stop-now))))
       (case (car s)
         ((%stack-left)
          (stop-now!)
          (if wasm-threaded? (wasm-emit-tick!))
          (wasm-lacks! (let ((none? `(i32.lt_s (local.get 0) (i ,wasm-room-used)))) (if wasm-threaded? `(i32.or ,none? ,wasm-interrupted?) none?))))
         ((%heap-left) (stop-now!) (wasm-lacks! `(i32.gt_u (i32.add ,wasm-hp (i ,(* 8 (cadr s)))) (global.get heap-end))))
         ((%no-interrupt)                ; without threads nobody interrupts
          (when wasm-threaded?
            (wasm-emit-tick!)
            (wasm-out! `(if ,wasm-interrupted? ((global.set lacks (i 1)) ,@(wasm-collected (lambda () (wasm-emit-stopping! (cadr s) #f '()))))))))
         (else (wasm-emit-that #f s (lambda (s) (wasm-emit-operation #f s)))))
       (wasm-emit-direct (caddr t))))
    ((return)
     (let ((word (wasm-word-of (cadr t))))
       (if wasm-inside (begin (wasm-set-local! (car wasm-inside) word) (wasm-out! `(br ,(cadr wasm-inside)))) (wasm-direct-result! word))))
    ((if)
     (let ((c (wasm-emit-that #f (cadr t) wasm-emit-condition)))
       (wasm-out! `(if ,c ,(wasm-collected (lambda () (wasm-emit-direct (caddr t)))) ,(wasm-collected (lambda () (wasm-emit-direct (cadddr t))))))))
    ((rest)
     (let ((words (append (if direct-self (list wasm-self-tree) '()) (map (lambda (v) (if (flonum-var? v) (wasm-local-of v) (wasm-word-of v))) (cdr t)))))
       (cond (wasm-inside
              (wasm-out! (wasm-set-result (car wasm-inside) direct-label
                                          `(call ,(wasm-direct-rest wasm-writing) (i32.sub ,wasm-room (i ,wasm-room-used)) ,@(if (allocating? direct-label) (list wasm-hp) '()) ,@words)))
              (wasm-out! `(if (i64.eq ,(car wasm-inside) ,wasm-stopped) ((br ,(caddr wasm-inside)))))
              (wasm-out! `(br ,(cadr wasm-inside))))
             (wasm-rest-to
              (for-each wasm-set-local! wasm-rest-to (map (lambda (w type) (wasm-in-local type w)) words (append (if direct-self '(L) '()) (map wasm-tree-type (cdr t)))))
              (set-cdr! wasm-start #t)
              (wasm-out! `(br ,(car wasm-start))))
             (else (wasm-direct-jump! (wasm-direct-rest wasm-writing) words)))))
    ((again)
     (if (wasm-direct-split wasm-writing)
         (let ((variables (map wasm-local-of (cadr (wasm-direct-split wasm-writing)))))
           (wasm-in-head wasm-writing #f (map wasm-word-of (cdr t)) (lambda () (set! wasm-rest-to variables))))
         (begin (wasm-assign-all! (wasm-direct-parameters wasm-writing) (cdr t)) (set-cdr! wasm-start #t) (wasm-out! `(br ,(car wasm-start))))))
    ((tail)                              ; what does not allocate never comes back to what does: so if this is no jump, it does no harm
     (wasm-note-direct-call! (cadr (cadr t)))
     (let* ((f (cadr t)) (words (append (if (pair? (cddr f)) (list (wasm-word-of (caddr f))) '()) (map wasm-word-of (caddr t)))))
       (if (eq? (allocating? direct-label) (allocating? (cadr f))) (wasm-direct-jump! (wasm-direct-function (cadr f)) words)
           (wasm-direct-result! `(call ,(wasm-direct-function (cadr f)) ,wasm-room ,@words)))))
    ((call) (wasm-emit-direct-call t))
    ((join)
     (match t
       ((_ j params after body)
        (know-label! j #f params after)
        (let ((code (wasm-collected (lambda () (wasm-emit-direct body)))))
          (cond ((memq j wasm-reached) (wasm-out! `(block ,j ,@code)) (wasm-emit-direct after))
                (else (wasm-out! (cons 'seq code))))))))
    ((loop)
     (match t
       ((_ l params inits body _)
        (know-label! l #t params body)
        (wasm-assign-all! params inits)
        (wasm-out! `(loop ,l ,@(wasm-collected (lambda () (wasm-emit-direct body))))))))
    ((goto) (set! wasm-reached (cons (cadr t) wasm-reached)) (wasm-assign-all! (cadr (cdr (assq (cadr t) label-code))) (cddr t)) (wasm-out! `(br ,(cadr t))))
    (else (error "WebAssembly back end: this is no part of a direct function:" (car t)))))
(define (wasm-note-direct-call! label)
  (if (not (memq label (wasm-direct-calls wasm-writing))) (set-wasm-direct-calls! wasm-writing (cons label (wasm-direct-calls wasm-writing)))))
(define wasm-interrupted? '(i32.gt_s (global.get limit) (global.get ceiling)))
(define wasm-room '(local.get 0))        ; for a call that takes our place
(define (wasm-direct-jump! f words) (wasm-out! `(return_call ,f ,wasm-room ,@(if (allocating? direct-label) (list wasm-hp) '()) ,@words)))

(define (wasm-emit-direct-call t)
  (match t
    ((_ x f args to frame rest . origin)
     (wasm-note-direct-call! (cadr f))
     (for-each (lambda (v) (if (and (var? v) (flonum-var? v)) (set! wasm-frame-words (cons (cons v (wasm-word-of v)) wasm-frame-words)))) frame)
     (let* ((r (if x (wasm-local-of x) (wasm-new-local 'L))) (size (* 8 (+ 1 (length frame)))) (words wasm-frame-words) (callee (wasm-direct-of (cadr f)))
            (self (and (pair? (cddr f)) (wasm-word-of (caddr f)))) (values (map wasm-word-of args)))
       (define (stopped)
         (wasm-emit-frame! (wasm-frame-end (+ 1 (length frame))) to (map (lambda (v) (wasm-saved-word v words)) frame))
         (wasm-direct-result! wasm-stopped))
       (if (wasm-direct-split callee)
           (let ((done (list 'done)) (late (list 'late)))
             (define head (wasm-collected (lambda () (wasm-in-head callee self values (lambda () (set! wasm-inside (list r done late)) (set! wasm-room-used size))))))
             (wasm-out! `(block ,done (block ,late ,@head) ,@(wasm-collected stopped))))
           (begin
             (wasm-out! (wasm-set-result r (cadr f) `(call ,(wasm-direct-function (cadr f)) (i32.sub ,wasm-room (i ,size)) ,@(if (allocating? (cadr f)) (list wasm-hp) '())
                                                           ,@(if self (list self) '()) ,@values)))
             (wasm-out! `(if (i64.eq ,r ,wasm-stopped) ,(wasm-collected stopped)))))
       (set! wasm-returned r)
       (wasm-emit-direct rest)))))

;; The head of d in the place of a call, as gcc does it: most calls end there. how: says where it goes from there, by setting the variables above.
(define wasm-head-places '())            ; ((wasm-direct . places of its variables) ...): for this function; those who have been there leave their variables to the next
(define (wasm-in-head d self values how)
  (define before (list wasm-local-places wasm-self-tree wasm-stop wasm-inside wasm-rest-to wasm-room-used wasm-writing direct-label direct-self clause? with-clauses wasm-frame-words))
  (if (not (assq d wasm-head-places)) (set! wasm-head-places (cons (cons d (make-table)) wasm-head-places)))
  (set! wasm-local-places (cdr (assq d wasm-head-places)))
  (for-each (lambda (p w) (table-set! wasm-local-places (var-id p) w)) (wasm-direct-parameters d) values)
  (set! wasm-self-tree self) (set! wasm-stop #f) (set! wasm-inside #f) (set! wasm-rest-to #f) (set! with-clauses '()) (set! wasm-frame-words '())
  (wasm-inside-of! d)
  (how)
  (wasm-emit-direct (car (wasm-direct-split d)))
  (apply (lambda (places self stop inside rest-to used writing label self? of-clause? clauses words)
           (set! wasm-local-places places) (set! wasm-self-tree self) (set! wasm-stop stop) (set! wasm-inside inside) (set! wasm-rest-to rest-to) (set! wasm-room-used used)
           (set! wasm-writing writing) (set! direct-label label) (set! direct-self self?) (set! clause? of-clause?) (set! with-clauses clauses) (set! wasm-frame-words words))
         before))
(define (wasm-inside-of! d)
  (set! direct-label (wasm-direct-label d)) (set! direct-self (wasm-direct-closure? d)) (set! clause? (wasm-direct-clause? d)) (set! wasm-writing d))
(define (wasm-set-result r label call) (if (allocating? label) `(set-both ,(cadr wasm-hp) ,(cadr r) ,call) `(set ,(cadr r) ,call)))

;; ---- Their functions -----------------------------------------------------------------------------------

(define (wasm-write-direct! d)
  (define label (wasm-direct-label d))
  (define split (wasm-direct-split d))
  (define (write! f parameters form)
    (define hp? (allocating? label))
    (define before (list wasm-hp wasm-sp))
    (set! wasm-hp (if hp? '(local.get 1) '(no-heap-here))) (set! wasm-sp '(no-stack-here))
    (set! wasm-stop #f) (set! wasm-inside #f) (set! wasm-rest-to #f) (set! wasm-head-places '()) (set! wasm-reached '()) (set! wasm-room-used 0) (set! wasm-start (cons (list 'start) #f)) (set! wasm-frame-words '())
    (set! label-code '()) (set! with-clauses '())
    (wasm-write-function! f (append (if hp? '(#f #f) '(#f)) (if (wasm-direct-closure? d) '(#f) '()) parameters)
      (lambda ()
        (wasm-bind-self! (and (wasm-direct-closure? d) `(local.get ,(if hp? 2 1))))
        (let ((code (wasm-collected (lambda () (wasm-emit-direct form)))))
          (wasm-out! (if (cdr wasm-start) `(loop ,(car wasm-start) ,@code) (cons 'seq code))))))
    (set! wasm-hp (car before)) (set! wasm-sp (cadr before))
    (wasm-note-stack! d form))
  (wasm-inside-of! d)
  (write! (wasm-direct-function label) (wasm-direct-parameters d) (if split (car split) (wasm-direct-form d)))
  (if split (write! (wasm-direct-rest d) (cadr split) (cddr split))))

;; The engine's stack. A compiler that does not optimize gives each variable 8 bytes, and more to what is not in registers for a moment. So a frame there
;; has no more than this; the smallest one of ours that goes with it is that of the function's smallest call.
(define (wasm-note-stack! d form)
  (define bytes (+ 192 (* 8 wasm-local-count)))
  (decided-part? (lambda (t)
                   (if (eq? (car t) 'call)
                       (let ((n (quotient (+ bytes (* 8 (length (list-ref t 5))) 7) (* 8 (+ 1 (length (list-ref t 5)))))))
                         (if (> n (wasm-direct-host d)) (set-wasm-direct-host! d n))))
                   #f)
                 form))
;; So many bytes of our stack the direct functions that can be reached from here may use, for all of them to fit on the engine's.
(define (wasm-direct-bytes d)
  (define seen '())
  (define worst 1)
  (let visit ((l (wasm-direct-label d)))
    (when (not (memq l seen))
      (set! seen (cons l seen))
      (let ((d (wasm-direct-of l)))
        (if (> (wasm-direct-host d) worst) (set! worst (wasm-direct-host d)))
        (for-each visit (wasm-direct-calls d)))))
  (bitwise-and (quotient (target-answer 'host-stack) worst) -8))

;; The function that everybody calls, if there is a point in trying the direct one: it first follows the ways without a call. If there is not enough space, or an
;; alarm goes off soon, the segments do it. So they do for some time if the direct function has met something else than fixnums: to stop each time would be slow.
(define wasm-pauses '())                 ; globals: so many calls without it
(define wasm-direct-minimum 8192)        ; bytes that must be there besides those for frames
(define (wasm-write-direct-entry! d)
  (define label (wasm-direct-label d))
  (define parameters (wasm-direct-parameters d))
  (define bytes (wasm-direct-bytes d))
  (define pause (string->symbol (string-append "pause " (symbol->string label))))
  (define recursive (cons (list 'recursive) #f))
  (define slow (list 'slow))
  (define hp? (allocating? label))
  (define (none? n) `(if ,n ((br ,slow))))
  (set! wasm-pauses (cons (list pause 'i 0) wasm-pauses))
  (set! wasm-globals (append wasm-globals (list (car wasm-pauses))))
  (wasm-inside-of! d)
  (set! with-clauses '())
  (wasm-write-function! (wasm-entry-function label) (append '(#f #f #f) parameters)
    (lambda ()
      (define r (wasm-new-local 'L))
      (define words (append (if (wasm-direct-closure? d) '((local.get 2)) '()) (map wasm-word-of parameters)))
      (wasm-bind-self! '(local.get 2))
      (set! wasm-stop recursive)
      (let ((code (wasm-collected (lambda () (wasm-emit-quick (quick-ways (wasm-direct-body d)))))))
        (if (not (eq? (car (quick-ways (wasm-direct-body d))) 'stop)) (wasm-out! `(block ,(car recursive) ,@code))))
      (set! wasm-stop #f)
      (wasm-out! `(block ,slow
        ,(none? `(i32.lt_s (i32.sub (i32.sub ,wasm-sp ,wasm-hp) (global.get limit)) (i ,(+ bytes wasm-direct-minimum))))
        (if (global.get ,pause) ((global.set ,pause (i32.sub (global.get ,pause) (i 1))) (br ,slow)))
        (global.set floor (i32.sub ,wasm-sp (i ,bytes)))
        ,@(if hp? '((global.set heap-end (i32.sub (global.get floor) (global.get limit)))) '())
        ,@(if wasm-threaded? `((global.set ceiling (i32.sub ,wasm-sp ,wasm-hp))) '())
        ,(wasm-set-result r label `(call ,(wasm-direct-function label) (i ,bytes) ,@(if hp? (list wasm-hp) '()) ,@words))
        (if (i64.ne ,r ,wasm-stopped) ((return_call_indirect "iiL>" ,wasm-sp ,wasm-hp ,r (i32.shr_u (i32.load 0 ,wasm-sp) (i 3)))))
        (if (global.get lacks) ((global.set lacks (i 0))) ((global.set ,pause (i ,(if stop-often? 2 1000)))))
        ,(list 'set (cadr wasm-sp) '(global.get stopped-sp))
        (return_call_indirect "iiL>" ,wasm-sp ,wasm-hp (l #x35) (i32.shr_u (i32.load 0 ,wasm-sp) (i 3)))))
      (wasm-out! `(return_call ,(wasm-direct-slow d) ,wasm-sp ,wasm-hp (local.get 2) ,@(map wasm-word-of parameters))))))
(define (wasm-emit-quick t)
  (case (car t)
    ((stop) (wasm-out! (wasm-stop-tree)))
    ((let) (match (check-of (caddr t)) ((_ tests blame a b) (wasm-emit-check! tests blame a b)) (_ #f))
           (wasm-emit-operation (cadr t) (without-tests (caddr t))) (wasm-emit-quick (cadddr t)))
    ((do) (wasm-emit-quick (caddr t)))     ; a mark: %uninterrupted or %inlining
    ((if) (match (check-of (cadr t)) ((_ tests blame a b) (wasm-emit-check! tests blame a b)) (_ #f))
          (let ((c (wasm-emit-condition (without-tests (cadr t)))))
            (wasm-out! `(if ,c ,(wasm-collected (lambda () (wasm-emit-quick (caddr t)))) ,(wasm-collected (lambda () (wasm-emit-quick (cadddr t))))))))
    (else (let ((word (wasm-word-of (cadr t)))) (wasm-out! `(return_call_indirect "iiL>" ,wasm-sp ,wasm-hp ,word (i32.shr_u (i32.load 0 ,wasm-sp) (i 3))))))))

;; For each signature of segments, a function that leaves a frame like that of `wasm-retry-function', to start such a segment again.
(define wasm-stops (make-table))         ; signature -> function
(define (wasm-stop-function signature)
  (or (table-ref wasm-stops signature #f)
      (let* ((k (- (string-length signature) 3)) (f (wasm-new-function (string-append "stop " signature) (string-append "i" (make-string (+ k 1) 76) ">L"))) (restart (wasm-restart-function signature)))
        (table-set! wasm-stops signature f)
        (wasm-later! (lambda ()
          (wasm-write-function! f (cons #f (map (lambda (i) #f) (iota (+ k 1))))
            (lambda ()
              (define sp (wasm-in-local 'i `(i32.sub (local.get 0) (i ,(* 8 (+ k 2))))))
              (wasm-out! `(i64.store 0 ,sp (l ,(+ 4 (* 8 (wasm-slot-of restart))))))
              (wasm-out! `(i64.store 8 ,sp (local.get ,(+ k 1))))
              (for-each (lambda (i) (wasm-out! `(i64.store ,(* 8 (+ i 2)) ,sp (local.get ,(+ i 1))))) (iota k))
              (wasm-out! `(global.set stopped-sp ,sp))
              (wasm-out! `(return ,wasm-stopped))))))
        f)))
