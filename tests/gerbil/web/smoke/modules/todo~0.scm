(declare (block) (standard-bindings) (extended-bindings))
(begin
  (define todo#load-items
    (lambda ()
      (let ((_%saved1534%_
             ((let ((__tmp1536
                     (##inline-host-expression
                      '"/*host-function*/@1@"
                      '#&"(async function () {\n return localStorage.getItem(\"todo-items\");\n})")))
                (declare (not safe))
                (std/js#js-function __tmp1536)))))
        (if (string? _%saved1534%_)
            (vector->list
             ((let ((__tmp1537
                     (##inline-host-expression
                      '"/*host-function*/@1@"
                      '#&"(async function (___1) {\n return JSON.parse(___1);\n})")))
                (declare (not safe))
                (std/js#js-function __tmp1537))
              _%saved1534%_))
            '()))))
  (define todo#save-items!
    (lambda (_%items1530%_)
      ((let ((__tmp1538
              (##inline-host-expression
               '"/*host-function*/@1@"
               '#&"(async function (___1) {\n return localStorage.setItem(\"todo-items\",JSON.stringify(___1));\n})")))
         (declare (not safe))
         (std/js#js-function __tmp1538))
       _%items1530%_)))
  (define todo#set-title!
    (lambda (_%count1527%_)
      ((let ((__tmp1539
              (##inline-host-expression
               '"/*host-function*/@1@"
               '#&"(async function (___1) {\n return document.title=`${___1} to do`;\n})")))
         (declare (not safe))
         (std/js#js-function __tmp1539))
       _%count1527%_)))
  (define todo#fetch-tips
    (lambda ()
      ((let ((__tmp1540
              (##inline-host-expression
               '"/*host-function*/@1@"
               '#&"(async function () {\n return fetch(\"tips.json\").then((r) => r.json());\n})")))
         (declare (not safe))
         (std/js#js-function __tmp1540)))))
  (define todo#items
    (lambda (_%self1524%_)
      (let ((__tmp1541
             (let ()
               (declare (not safe))
               (element#element-state _%self1524%_))))
        (declare (not safe))
        (hash-ref__1 __tmp1541 'items '()))))
  (define todo#items-set!
    (lambda (_%self1521%_ _%items1522%_)
      (let ((__tmp1542
             (let ()
               (declare (not safe))
               (element#element-state _%self1521%_))))
        (declare (not safe))
        (hash-put! __tmp1542 'items _%items1522%_))
      (todo#save-items! _%items1522%_)
      (todo#set-title! (length _%items1522%_))
      (let () (declare (not safe)) (element#element-update! _%self1521%_))))
  (define todo#submit-filter
    '"(event) => {\n     event.preventDefault();\n     const input = event.target.elements.text, text = input.value.trim();\n     input.value = '';\n     return text || undefined;\n   }")
  (define todo#tip
    (lambda (_%self1510%_)
      (let* ((_%state1512%_
              (let ()
                (declare (not safe))
                (element#element-state _%self1510%_)))
             (_%tips1514%_
              (let ()
                (declare (not safe))
                (hash-ref__1 _%state1512%_ 'tips '#f)))
             (_%index1516%_
              (let ()
                (declare (not safe))
                (hash-ref__1 _%state1512%_ 'tip '0))))
        (if _%tips1514%_
            (list 'p
                  'class:
                  '"tip"
                  (vector-ref
                   _%tips1514%_
                   (modulo _%index1516%_ (vector-length _%tips1514%_)))
                  '" "
                  (cons 'button
                        (cons 'on-click:
                              (cons (lambda (_%event1519%_)
                                      (let ((__tmp1543 (+ _%index1516%_ '1)))
                                        (declare (not safe))
                                        (hash-put!
                                         _%state1512%_
                                         'tip
                                         __tmp1543))
                                      (let ()
                                        (declare (not safe))
                                        (element#element-update!
                                         _%self1510%_)))
                                    '("another")))))
            '#f))))
  (define todo#render
    (lambda (_%self1500%_)
      (list 'section
            (cons 'form
                  (cons 'on-submit:
                        (cons (let ((__tmp1544
                                     (lambda (_%text1502%_)
                                       (todo#items-set!
                                        _%self1500%_
                                        (append (todo#items _%self1500%_)
                                                (cons _%text1502%_ '()))))))
                                (declare (not safe))
                                (element#on __tmp1544 todo#submit-filter))
                              '((input name:
                                       "text"
                                       placeholder:
                                       "Something to do"
                                       autocomplete:
                                       "off")
                                (button "Add")))))
            (list 'ul
                  (map (lambda (_%item1504%_)
                         (list 'li
                               _%item1504%_
                               '" "
                               (cons 'button
                                     (cons 'on-click:
                                           (cons (lambda (_%event1506%_)
                                                   (todo#items-set!
                                                    _%self1500%_
                                                    (filter (lambda (_%x1508%_)
                                                              (not (equal? _%x1508%_
;;<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
                                   _%item1504%_)))
                    (todo#items _%self1500%_))))
;;>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
                                                 '("done"))))))
                       (todo#items _%self1500%_)))
            (todo#tip _%self1500%_))))
  (define todo#connected
    (lambda (_%self1495%_)
      (let ((_%state1497%_
             (let ()
               (declare (not safe))
               (element#element-state _%self1495%_))))
        (let ((__tmp1545 (todo#load-items)))
          (declare (not safe))
          (hash-put! _%state1497%_ 'items __tmp1545))
        (todo#set-title!
         (length (let ()
                   (declare (not safe))
                   (hash-ref__0 _%state1497%_ 'items))))
        (let ((__tmp1546
               (lambda ()
                 (let ((__tmp1547 (todo#fetch-tips)))
                   (declare (not safe))
                   (hash-put! _%state1497%_ 'tips __tmp1547))
                 (let ()
                   (declare (not safe))
                   (element#element-update! _%self1495%_)))))
          (declare (not safe))
          (__spawn __tmp1546)))))
  (let ()
    (declare (not safe))
    (element#define-element__%
     '#f
     todo#render
     todo#connected
     absent-value
     '"todo-list")))
