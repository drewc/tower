(declare (block) (standard-bindings) (extended-bindings))
(begin
  (let ((__tmp1646 (let () (declare (not safe)) (std/js#js-global '"window")))
        (__tmp1644
         (let ((__tmp1645
                (lambda (_%event1643%_)
                  (let ()
                    (declare (not safe))
                    (std/js#js-call _%event1643%_ 'preventDefault))
                  '42)))
           (declare (not safe))
           (std/js#js-sync __tmp1645))))
    (declare (not safe))
    (std/js#js-call __tmp1646 'addEventListener '"tower-save" __tmp1644))
  ((let ((__tmp1647
          (##inline-host-expression
           '"/*host-function*/@1@"
           '#&"((_1) => { globalThis.towerDouble = _1; })")))
     (declare (not safe))
     (std/js#js-function __tmp1647))
   (let ((__tmp1648 (lambda (_%x1640%_ . _%_1641%_) (* '2 _%x1640%_))))
     (declare (not safe))
     (std/js#js-sync __tmp1648)))
  '#!void)
