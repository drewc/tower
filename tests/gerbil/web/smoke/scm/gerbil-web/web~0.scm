(declare (block) (standard-bindings) (extended-bindings))
(begin
  (define gerbil-web/web#read-file-string
    (lambda (_%path2814%_)
      (##call-with-input-file
       _%path2814%_
       (lambda (_%port2816%_)
         (let ((_%text2822%_ (read-line _%port2816%_ '#f)))
           (if (eof-object? _%text2822%_) '"" _%text2822%_))))))
  (define gerbil-web/web#write-file-string
    (lambda (_%path2807%_ _%text2808%_)
      (##call-with-output-file
       _%path2807%_
       (lambda (_%$%g28092811%_)
         (write-string _%text2808%_ _%$%g28092811%_)))))
  (define gerbil-web/web#starts?
    (lambda (_%prefix2802%_ _%s2803%_)
      (let ((_%n2805%_ (string-length _%prefix2802%_)))
        (if (##fx<= _%n2805%_ (string-length _%s2803%_))
            (string=? _%prefix2802%_ (substring _%s2803%_ '0 _%n2805%_))
            '#f))))
  (define gerbil-web/web#slashed
    (lambda (_%l2800%_)
      (if (null? (cdr _%l2800%_))
          (car _%l2800%_)
          (string-append
           (car _%l2800%_)
           '"/"
           (gerbil-web/web#slashed (cdr _%l2800%_))))))
  (define gerbil-web/web#normal-parts
    (lambda (_%l2789%_)
      (let _%loop2791%_ ((_%l2793%_ _%l2789%_) (_%done2794%_ '()))
        (if (null? _%l2793%_)
            (reverse _%done2794%_)
            (if (member (car _%l2793%_) '("" "."))
                (let ((__tmp2889 (cdr _%l2793%_)))
                  (declare (not safe))
                  (_%loop2791%_ __tmp2889 _%done2794%_))
                (if (equal? (car _%l2793%_) '"..")
                    (let ((__tmp2891 (cdr _%l2793%_))
                          (__tmp2890
                           (if (pair? _%done2794%_)
                               (##cdr _%done2794%_)
                               _%done2794%_)))
                      (declare (not safe))
                      (_%loop2791%_ __tmp2891 __tmp2890))
                    (let ((__tmp2893 (cdr _%l2793%_))
                          (__tmp2892 (cons (car _%l2793%_) _%done2794%_)))
                      (declare (not safe))
                      (_%loop2791%_ __tmp2893 __tmp2892))))))))
  (define gerbil-web/web#relative
    (lambda (_%target2777%_ _%from2778%_)
      (let _%loop2780%_ ((_%t2782%_ _%target2777%_) (_%f2783%_ _%from2778%_))
        (if (and (pair? _%t2782%_)
                 (pair? _%f2783%_)
                 (equal? (##car _%t2782%_) (##car _%f2783%_)))
            (let ((__tmp2895 (##cdr _%t2782%_)) (__tmp2894 (##cdr _%f2783%_)))
              (declare (not safe))
              (_%loop2780%_ __tmp2895 __tmp2894))
            (let ((_%l2787%_
                   (##append
                    (map (lambda (_%_2785%_) '"..") _%f2783%_)
                    _%t2782%_)))
              (if (null? _%l2787%_)
                  '"."
                  (gerbil-web/web#slashed _%l2787%_)))))))
  (define gerbil-web/web#main
    (lambda _%args2610%_
      (letrec* ((_%files2612%_ '#f) (_%merge2613%_ '30000))
        (let _%options2615%_ ((_%args2617%_ _%args2610%_))
          (let* ((_%$%args26182651%_ _%args2617%_)
                 (_%$%E26232655%_
                  (lambda ()
                    (let ()
                      (declare (not safe))
                      (error '"No clause matching"
                             _%$%args26182651%_
                             '(["--json" directory . roots])
                             '(["--files" name . rest])
                             '(["--merge" n . rest])
                             '([out std source directory runtime . roots])))
                    '#!void)))
            (let ((_%$%K26452760%_
                   (lambda (_%roots2757%_ _%directory2758%_)
                     (gerbil-web/web#run-json
                      _%directory2758%_
                      _%roots2757%_)))
                  (_%$%K26402737%_
                   (lambda (_%rest2734%_ _%name2735%_)
                     (set! _%files2612%_ _%name2735%_)
                     (let ()
                       (declare (not safe))
                       (_%options2615%_ _%rest2734%_))))
                  (_%$%K26352713%_
                   (lambda (_%rest2710%_ _%n2711%_)
                     (set! _%merge2613%_ (string->number _%n2711%_))
                     (let ()
                       (declare (not safe))
                       (_%options2615%_ _%rest2710%_))))
                  (_%$%K26242666%_
                   (lambda (_%roots2659%_
                            _%runtime2660%_
                            _%directory2661%_
                            _%source2662%_
                            _%std2663%_
                            _%out2664%_)
                     (gerbil-web/web#run
                      _%out2664%_
                      _%std2663%_
                      _%source2662%_
                      _%directory2661%_
                      _%runtime2660%_
                      _%roots2659%_
                      _%files2612%_
                      _%merge2613%_))))
              (let* ((_%__match28852886%_
                      (lambda (_%$%hd26252669%_
                               _%$%tl26262671%_
                               _%$%hd26272676%_
                               _%$%tl26282678%_
                               _%$%hd26292683%_
                               _%$%tl26302685%_
                               _%$%hd26312690%_
                               _%$%tl26322692%_)
                        (let ((_%out2674%_ _%$%hd26252669%_)
                              (_%std2681%_ _%$%hd26272676%_)
                              (_%source2688%_ _%$%hd26292683%_)
                              (_%directory2695%_ _%$%hd26312690%_))
                          (let () (declare (not safe)) (_%$%E26232655%_)))))
                     (_%__match28792880%_
                      (lambda (_%$%hd26252669%_
                               _%$%tl26262671%_
                               _%$%hd26272676%_
                               _%$%tl26282678%_
                               _%$%hd26292683%_
                               _%$%tl26302685%_)
                        (let ((_%out2674%_ _%$%hd26252669%_)
                              (_%std2681%_ _%$%hd26272676%_)
                              (_%source2688%_ _%$%hd26292683%_))
                          (let () (declare (not safe)) (_%$%E26232655%_)))))
                     (_%__match28732874%_
                      (lambda (_%$%hd26252669%_
                               _%$%tl26262671%_
                               _%$%hd26272676%_
                               _%$%tl26282678%_)
                        (let ((_%out2674%_ _%$%hd26252669%_)
                              (_%std2681%_ _%$%hd26272676%_))
                          (let () (declare (not safe)) (_%$%E26232655%_)))))
                     (_%__match28672868%_
                      (lambda (_%$%hd26252669%_ _%$%tl26262671%_)
                        (let ((_%out2674%_ _%$%hd26252669%_))
                          (declare (not safe))
                          (_%$%E26232655%_)))))
                (if (pair? _%$%args26182651%_)
                    (let ((_%$%tl26472765%_ (##cdr _%$%args26182651%_))
                          (_%$%hd26462763%_ (##car _%$%args26182651%_)))
                      (if (equal? _%$%hd26462763%_ '"--json")
                          (if (pair? _%$%tl26472765%_)
                              (let ((_%$%tl26492770%_ (##cdr _%$%tl26472765%_))
                                    (_%$%hd26482768%_
                                     (##car _%$%tl26472765%_)))
                                (let ((_%directory2773%_ _%$%hd26482768%_)
                                      (_%roots2775%_ _%$%tl26492770%_))
                                  (let ()
                                    (declare (not safe))
                                    (_%$%K26452760%_
                                     _%roots2775%_
                                     _%directory2773%_))))
                              (_%__match28672868%_
                               _%$%hd26462763%_
                               _%$%tl26472765%_))
                          (if (equal? _%$%hd26462763%_ '"--files")
                              (if (pair? _%$%tl26472765%_)
                                  (let ((_%$%tl26442747%_
                                         (##cdr _%$%tl26472765%_))
                                        (_%$%hd26432745%_
                                         (##car _%$%tl26472765%_)))
                                    (let ((_%name2750%_ _%$%hd26432745%_)
                                          (_%rest2752%_ _%$%tl26442747%_))
                                      (let ()
                                        (declare (not safe))
                                        (_%$%K26402737%_
                                         _%rest2752%_
                                         _%name2750%_))))
                                  (_%__match28672868%_
                                   _%$%hd26462763%_
                                   _%$%tl26472765%_))
                              (if (equal? _%$%hd26462763%_ '"--merge")
                                  (if (pair? _%$%tl26472765%_)
                                      (let ((_%$%tl26392723%_
                                             (##cdr _%$%tl26472765%_))
                                            (_%$%hd26382721%_
                                             (##car _%$%tl26472765%_)))
                                        (let ((_%n2726%_ _%$%hd26382721%_)
                                              (_%rest2728%_ _%$%tl26392723%_))
                                          (let ()
                                            (declare (not safe))
                                            (_%$%K26352713%_
                                             _%rest2728%_
                                             _%n2726%_))))
                                      (_%__match28672868%_
                                       _%$%hd26462763%_
                                       _%$%tl26472765%_))
                                  (if (pair? _%$%tl26472765%_)
                                      (let ((_%$%tl26282678%_
                                             (##cdr _%$%tl26472765%_))
                                            (_%$%hd26272676%_
                                             (##car _%$%tl26472765%_)))
                                        (if (pair? _%$%tl26282678%_)
                                            (let ((_%$%tl26302685%_
                                                   (##cdr _%$%tl26282678%_))
                                                  (_%$%hd26292683%_
                                                   (##car _%$%tl26282678%_)))
                                              (if (pair? _%$%tl26302685%_)
                                                  (let ((_%$%tl26322692%_
                                                         (##cdr _%$%tl26302685%_))
                                                        (_%$%hd26312690%_
                                                         (##car _%$%tl26302685%_)))
                                                    (if (pair? _%$%tl26322692%_)
                                                        (let ((_%$%tl26342699%_
                                                               (##cdr _%$%tl26322692%_))
                                                              (_%$%hd26332697%_
                                                               (##car _%$%tl26322692%_)))
                                                          (let ((_%out2674%_
;;<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
                         _%$%hd26462763%_)
                        (_%std2681%_ _%$%hd26272676%_)
                        (_%source2688%_ _%$%hd26292683%_)
                        (_%directory2695%_ _%$%hd26312690%_)
                        (_%runtime2702%_ _%$%hd26332697%_)
                        (_%roots2704%_ _%$%tl26342699%_))
                    (let ()
                      (declare (not safe))
                      (_%$%K26242666%_
                       _%roots2704%_
                       _%runtime2702%_
                       _%directory2695%_
                       _%source2688%_
                       _%std2681%_
                       _%out2674%_))))
                (_%__match28852886%_
                 _%$%hd26462763%_
                 _%$%tl26472765%_
                 _%$%hd26272676%_
                 _%$%tl26282678%_
                 _%$%hd26292683%_
                 _%$%tl26302685%_
                 _%$%hd26312690%_
                 _%$%tl26322692%_)))
;;>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
                                                  (_%__match28792880%_
                                                   _%$%hd26462763%_
                                                   _%$%tl26472765%_
                                                   _%$%hd26272676%_
                                                   _%$%tl26282678%_
                                                   _%$%hd26292683%_
                                                   _%$%tl26302685%_)))
                                            (_%__match28732874%_
                                             _%$%hd26462763%_
                                             _%$%tl26472765%_
                                             _%$%hd26272676%_
                                             _%$%tl26282678%_)))
                                      (_%__match28672868%_
                                       _%$%hd26462763%_
                                       _%$%tl26472765%_))))))
                    (let () (declare (not safe)) (_%$%E26232655%_))))))))))
  (define gerbil-web/web#run-json
    (lambda (_%directory2601%_ _%roots2602%_)
      (letrec ((_%lookup2604%_
                (lambda (_%id2606%_)
                  (let ((_%path2608%_
                         (string-append
                          _%directory2601%_
                          '"/"
                          _%id2606%_
                          '".scm")))
                    (if (##file-exists? _%path2608%_)
                        (gerbil-web/web#read-file-string _%path2608%_)
                        '#f)))))
        (write-string
         (let ((__tmp2896
                (let ((__tmp2897
                       (if (let ()
                             (declare (not safe))
                             (_%lookup2604%_ '"std/js"))
                           '("std/js")
                           '())))
                  (declare (not safe))
                  (gerbil-web/link#link-program__%
                   '#f
                   _%lookup2604%_
                   _%roots2602%_
                   __tmp2897
                   absent-value
                   '#t
                   absent-value
                   absent-value))))
           (declare (not safe))
           (gerbil-web/link#link->json __tmp2896))))))
  (define gerbil-web/web#run
    (lambda (_%out2425%_
             _%std2426%_
             _%source2427%_
             _%directory2428%_
             _%runtime2429%_
             _%roots2430%_
             _%files2431%_
             _%merge2432%_)
      (letrec* ((_%package2434%_
                 (let ((_%pkg2591%_
                        (path-expand '"gerbil.pkg" _%source2427%_)))
                   (if (##file-exists? _%pkg2591%_)
                       (let* ((_%plist2593%_
                               (##call-with-input-file _%pkg2591%_ read))
                              (_%$e2595%_
                               (if (pair? _%plist2593%_)
                                   (memq 'package: _%plist2593%_)
                                   '#f)))
                         (if _%$e2595%_
                             (let ((_%l2598%_ _%$e2595%_))
                               (##string-append
                                (symbol->string (cadr _%l2598%_))
                                '"/"))
                             '""))
                       '"")))
                (_%file-of2437%_
                 (lambda (_%id2575%_)
                   (let ((_%in2581%_
                          (lambda (_%dir2577%_)
                            (let ((_%p2579%_
                                   (string-append
                                    _%dir2577%_
                                    '"/"
                                    _%id2575%_
                                    '".scm")))
                              (if (##file-exists? _%p2579%_) _%p2579%_ '#f)))))
                     (if (gerbil-web/web#starts? '"gerbil/runtime/" _%id2575%_)
                         (let ((_%p2584%_
                                (string-append
                                 _%runtime2429%_
                                 '"/"
                                 (path-strip-directory _%id2575%_)
                                 '".scm")))
                           (if (##file-exists? _%p2584%_) _%p2584%_ '#f))
                         (let ((_%$e2586%_
                                (let ()
                                  (declare (not safe))
                                  (_%in2581%_ _%out2425%_))))
                           (if _%$e2586%_
                               _%$e2586%_
                               (if (gerbil-web/web#starts?
                                    '"gerbil/"
                                    _%id2575%_)
                                   '#f
                                   (let ()
                                     (declare (not safe))
                                     (_%in2581%_ _%std2426%_)))))))))
                (_%lookup2438%_
                 (lambda (_%id2571%_)
                   (let ((_%file2573%_
                          (let ()
                            (declare (not safe))
                            (_%file-of2437%_ _%id2571%_))))
                     (if _%file2573%_
                         (cons (gerbil-web/web#read-file-string _%file2573%_)
                               _%file2573%_)
                         '#f))))
                (_%parts2439%_
                 (lambda (_%path2567%_)
                   (filter (lambda (_%x2569%_)
                             (not (member _%x2569%_ '("" "."))))
                           (let ()
                             (declare (not safe))
                             (string-split _%path2567%_ '#\/)))))
                (_%absolute2440%_
                 (lambda (_%path2565%_)
                   (path-normalize (path-expand _%path2565%_))))
                (_%locate2441%_
                 (lambda (_%module2542%_ _%from2543%_)
                   (let* ((_%inside2545%_
                           (if (gerbil-web/web#starts?
                                _%package2434%_
                                _%module2542%_)
                               (substring
                                _%module2542%_
                                (##string-length _%package2434%_)
                                (string-length _%module2542%_))
                               _%module2542%_))
                          (_%q2554%_
                           (let _%loop2547%_ ((_%i2549%_ '0))
                             (if (= _%i2549%_ (string-length _%from2543%_))
                                 '#f
                                 (if (##char=?
                                      (string-ref _%from2543%_ _%i2549%_)
                                      '#\?)
                                     _%i2549%_
                                     (let ((__tmp2898 (+ _%i2549%_ '1)))
                                       (declare (not safe))
                                       (_%loop2547%_ __tmp2898))))))
                          (_%path2556%_
                           (if _%q2554%_
                               (substring _%from2543%_ '0 _%q2554%_)
                               _%from2543%_))
                          (_%query2558%_
                           (if _%q2554%_
                               (substring
                                _%from2543%_
                                _%q2554%_
                                (string-length _%from2543%_))
                               '""))
                          (_%target2562%_
                           (gerbil-web/web#relative
                            (gerbil-web/web#normal-parts
                             (append (let ((__tmp2899
                                            (let ()
                                              (declare (not safe))
                                              (_%absolute2440%_
                                               _%source2427%_))))
                                       (declare (not safe))
                                       (_%parts2439%_ __tmp2899))
                                     (let ((_%l2560%_
                                            (reverse (let ()
                                                       (declare (not safe))
                                                       (_%parts2439%_
                                                        _%inside2545%_)))))
                                       (if (null? _%l2560%_)
                                           '()
                                           (reverse (cdr _%l2560%_))))
                                     (let ()
                                       (declare (not safe))
                                       (_%parts2439%_ _%path2556%_))))
                            (let ((__tmp2900
                                   (let ()
                                     (declare (not safe))
                                     (_%absolute2440%_ _%directory2428%_))))
                              (declare (not safe))
                              (_%parts2439%_ __tmp2900)))))
                     (string-append
                      (if (gerbil-web/web#starts? '"../" _%target2562%_)
                          _%target2562%_
                          (string-append '"./" _%target2562%_))
                      _%query2558%_))))
                (_%result2442%_
                 (let ((__tmp2901 (if _%files2431%_ '#t '#f)))
                   (declare (not safe))
                   (gerbil-web/link#link-program__%
                    '#f
                    _%lookup2438%_
                    _%roots2430%_
                    absent-value
                    absent-value
                    __tmp2901
                    _%merge2432%_
                    _%locate2441%_)))
                (_%get2443%_
                 (lambda (_%k2540%_) (cdr (assoc _%k2540%_ _%result2442%_)))))
        (for-each
         (lambda (_%w2445%_)
           (let* ((_%$%w24462457%_ _%w2445%_)
                  (_%$%E24482460%_
                   (lambda ()
                     (let ()
                       (declare (not safe))
                       (error '"No clause matching"
                              _%$%w24462457%_
                              '([module importer message])))
                     '#!void))
                  (_%$%K24492470%_
                   (lambda (_%message2463%_ _%importer2464%_ _%module2465%_)
                     (display (string-append
                               '"gerbil web: "
                               (let ((_%$e2467%_ _%importer2464%_))
                                 (if _%$e2467%_ _%$e2467%_ '""))
                               '": "
                               _%module2465%_
                               '": "
                               _%message2463%_
                               '"\n")
                              (current-error-port)))))
             (if (pair? _%$%w24462457%_)
                 (let ((_%$%hd24502473%_ (##car _%$%w24462457%_))
                       (_%$%tl24512475%_ (##cdr _%$%w24462457%_)))
                   (let ((_%module2478%_ _%$%hd24502473%_))
                     (if (pair? _%$%tl24512475%_)
                         (let ((_%$%hd24522480%_ (##car _%$%tl24512475%_))
                               (_%$%tl24532482%_ (##cdr _%$%tl24512475%_)))
                           (let ((_%importer2485%_ _%$%hd24522480%_))
                             (if (pair? _%$%tl24532482%_)
                                 (let ((_%$%hd24542487%_
                                        (##car _%$%tl24532482%_))
                                       (_%$%tl24552489%_
                                        (##cdr _%$%tl24532482%_)))
                                   (let ((_%message2492%_ _%$%hd24542487%_))
                                     (if (null? _%$%tl24552489%_)
                                         (let ()
                                           (declare (not safe))
                                           (_%$%K24492470%_
                                            _%message2492%_
                                            _%importer2485%_
                                            _%module2478%_))
                                         (let ()
                                           (declare (not safe))
                                           (_%$%E24482460%_)))))
                                 (let ()
                                   (declare (not safe))
                                   (_%$%E24482460%_)))))
                         (let () (declare (not safe)) (_%$%E24482460%_)))))
                 (let () (declare (not safe)) (_%$%E24482460%_)))))
         (let () (declare (not safe)) (_%get2443%_ '"warnings")))
        (if (pair? (let () (declare (not safe)) (_%get2443%_ '"errors")))
            (begin
              (for-each
               (lambda (_%w2494%_)
                 (let* ((_%$%w24952506%_ _%w2494%_)
                        (_%$%E24972509%_
                         (lambda ()
                           (let ()
                             (declare (not safe))
                             (error '"No clause matching"
                                    _%$%w24952506%_
                                    '([module importer message])))
                           '#!void))
                        (_%$%K24982516%_
                         (lambda (_%message2512%_
                                  _%importer2513%_
                                  _%module2514%_)
                           (display (string-append
                                     '"gerbil web: "
                                     _%module2514%_
                                     '": "
                                     _%message2512%_
                                     '"\n")
                                    (current-error-port)))))
                   (if (pair? _%$%w24952506%_)
                       (let ((_%$%hd24992519%_ (##car _%$%w24952506%_))
                             (_%$%tl25002521%_ (##cdr _%$%w24952506%_)))
                         (let ((_%module2524%_ _%$%hd24992519%_))
                           (if (pair? _%$%tl25002521%_)
                               (let ((_%$%hd25012526%_
                                      (##car _%$%tl25002521%_))
                                     (_%$%tl25022528%_
                                      (##cdr _%$%tl25002521%_)))
                                 (let ((_%importer2531%_ _%$%hd25012526%_))
                                   (if (pair? _%$%tl25022528%_)
                                       (let ((_%$%hd25032533%_
                                              (##car _%$%tl25022528%_))
                                             (_%$%tl25042535%_
                                              (##cdr _%$%tl25022528%_)))
                                         (let ((_%message2538%_
                                                _%$%hd25032533%_))
                                           (if (null? _%$%tl25042535%_)
                                               (let ()
                                                 (declare (not safe))
                                                 (_%$%K24982516%_
                                                  _%message2538%_
                                                  _%importer2531%_
                                                  _%module2524%_))
                                               (let ()
                                                 (declare (not safe))
                                                 (_%$%E24972509%_)))))
                                       (let ()
                                         (declare (not safe))
                                         (_%$%E24972509%_)))))
                               (let ()
                                 (declare (not safe))
                                 (_%$%E24972509%_)))))
                       (let () (declare (not safe)) (_%$%E24972509%_)))))
               (let () (declare (not safe)) (_%get2443%_ '"errors")))
              (exit '1))
            '#!void)
        (write-string (let () (declare (not safe)) (_%get2443%_ '"program")))
        (if _%files2431%_
            (begin
              (gerbil-web/web#write-file-string
               (string-append _%files2431%_ '".files")
               (let () (declare (not safe)) (_%get2443%_ '"files")))
              (gerbil-web/web#write-file-string
               (string-append _%files2431%_ '".files.json")
               (let ((__tmp2902
                      (let () (declare (not safe)) (_%get2443%_ '"manifest"))))
                 (declare (not safe))
                 (gerbil-web/link#manifest->json __tmp2902))))
            '#!void)))))
