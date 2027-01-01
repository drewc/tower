(declare (block) (standard-bindings) (extended-bindings))
(begin
  (define counter#render
    (lambda (_%self1485%_)
      (let* ((_%state1487%_
              (let ()
                (declare (not safe))
                (element#element-state _%self1485%_)))
             (_%count1489%_
              (let ()
                (declare (not safe))
                (hash-ref__1 _%state1487%_ 'count '0))))
        (cons 'button
              (cons 'on-click:
                    (cons (lambda (_%event1492%_)
                            (let ((__tmp1493 (+ _%count1489%_ '1)))
                              (declare (not safe))
                              (hash-put! _%state1487%_ 'count __tmp1493))
                            (let ()
                              (declare (not safe))
                              (element#element-update! _%self1485%_)))
                          (cons '"clicked "
                                (cons _%count1489%_ '(" times")))))))))
  (let ()
    (declare (not safe))
    (element#define-element__%
     '#f
     counter#render
     absent-value
     absent-value
     '"todo-counter")))
