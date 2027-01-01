(declare (block) (standard-bindings) (extended-bindings))
(begin
  (define gerbil-web/link#runtime-modules
    (map (lambda (_%$%g17801782%_)
           (string-append '"gerbil/runtime/" _%$%g17801782%_ '"~0"))
         '("gambit"
           "util"
           "table"
           "control"
           "system"
           "c3"
           "mop"
           "mop-system-classes"
           "error"
           "interface"
           "hash"
           "thread"
           "readtable"
           "repl"
           "loader"
           "init")))
  (define gerbil-web/link#string-find
    (lambda (_%s1769%_ _%pattern1770%_ _%from1771%_)
      (let ((_%n1773%_ (string-length _%s1769%_))
            (_%k1774%_ (string-length _%pattern1770%_))
            (_%first1775%_ (string-ref _%pattern1770%_ '0)))
        (let _%loop1777%_ ((_%i1779%_ _%from1771%_))
          (if (<= (+ _%i1779%_ _%k1774%_) _%n1773%_)
              (if (and (##char=?
                        (string-ref _%s1769%_ _%i1779%_)
                        _%first1775%_)
                       (gerbil-web/link#at?
                        _%s1769%_
                        _%i1779%_
                        _%pattern1770%_))
                  _%i1779%_
                  (let ((__tmp2298 (+ _%i1779%_ '1)))
                    (declare (not safe))
                    (_%loop1777%_ __tmp2298)))
              '#f)))))
  (define gerbil-web/link#at?
    (lambda (_%s1756%_ _%i1757%_ _%pattern1758%_)
      (let ((_%k1760%_ (string-length _%pattern1758%_)))
        (if (<= (+ _%i1757%_ _%k1760%_) (string-length _%s1756%_))
            (let _%loop1762%_ ((_%j1764%_ '0))
              (let ((_%$e1766%_ (= _%j1764%_ _%k1760%_)))
                (if _%$e1766%_
                    _%$e1766%_
                    (if (##char=?
                         (string-ref _%s1756%_ (+ _%i1757%_ _%j1764%_))
                         (string-ref _%pattern1758%_ _%j1764%_))
                        (let ((__tmp2299 (+ _%j1764%_ '1)))
                          (declare (not safe))
                          (_%loop1762%_ __tmp2299))
                        '#f))))
            '#f))))
  (define gerbil-web/link#begins?
    (lambda (_%s1753%_ _%prefix1754%_)
      (gerbil-web/link#at? _%s1753%_ '0 _%prefix1754%_)))
  (define gerbil-web/link#ends?
    (lambda (_%s1750%_ _%suffix1751%_)
      (if (##fx>= (string-length _%s1750%_) (string-length _%suffix1751%_))
          (gerbil-web/link#at?
           _%s1750%_
           (let ((_g2257_ (string-length _%s1750%_))
                 (_g2258_ (string-length _%suffix1751%_)))
             (let ((_g2259_ (##fx-? _g2257_ _g2258_)))
               (if _g2259_ _g2259_ (- _g2257_ _g2258_))))
           _%suffix1751%_)
          '#f)))
  (define gerbil-web/link#join
    (lambda (_%parts1743%_ _%between1744%_)
      (if (null? _%parts1743%_)
          '""
          (let ((_g2291_ string-append)
                (_g2292_ (car _%parts1743%_))
                (_g2293_ (map (lambda (_%$%g17451747%_)
                                (string-append
                                 _%between1744%_
                                 _%$%g17451747%_))
                              (cdr _%parts1743%_))))
            (if (list? _g2293_)
                (##apply _g2291_ _g2292_ _g2293_)
                (apply _g2291_ _g2292_ _g2293_))))))
  (define gerbil-web/link#split
    (lambda (_%s1731%_ _%c1732%_)
      (let _%loop1734%_ ((_%i1736%_
                          (let ((_g2261_ (string-length _%s1731%_))
                                (_g2262_ '1))
                            (let ((_g2263_ (##fx-? _g2261_ _g2262_)))
                              (if _g2263_ _g2263_ (- _g2261_ _g2262_)))))
                         (_%end1737%_ (string-length _%s1731%_))
                         (_%parts1738%_ '()))
        (if (< _%i1736%_ '0)
            (cons (substring _%s1731%_ '0 _%end1737%_) _%parts1738%_)
            (if (char=? (string-ref _%s1731%_ _%i1736%_) _%c1732%_)
                (let ((__tmp2301 (- _%i1736%_ '1))
                      (__tmp2300
                       (cons (substring _%s1731%_ (+ _%i1736%_ '1) _%end1737%_)
                             _%parts1738%_)))
                  (declare (not safe))
                  (_%loop1734%_ __tmp2301 _%i1736%_ __tmp2300))
                (let ((__tmp2302 (- _%i1736%_ '1)))
                  (declare (not safe))
                  (_%loop1734%_ __tmp2302 _%end1737%_ _%parts1738%_)))))))
  (define gerbil-web/link#sort
    (lambda (_%l1712%_ _%before?1713%_)
      (letrec ((_%merged1715%_
                (lambda (_%a1724%_ _%b1725%_)
                  (if (null? _%a1724%_)
                      _%b1725%_
                      (if (null? _%b1725%_)
                          _%a1724%_
                          (if (_%before?1713%_ (car _%b1725%_) (car _%a1724%_))
                              (cons (car _%b1725%_)
                                    (let ((__tmp2303 (cdr _%b1725%_)))
                                      (declare (not safe))
                                      (_%merged1715%_ _%a1724%_ __tmp2303)))
                              (cons (car _%a1724%_)
                                    (let ((__tmp2304 (cdr _%a1724%_)))
                                      (declare (not safe))
                                      (_%merged1715%_
                                       __tmp2304
                                       _%b1725%_)))))))))
        (let _%loop1717%_ ((_%l1719%_ _%l1712%_)
                           (_%n1720%_ (length _%l1712%_)))
          (if (< _%n1720%_ '2)
              (if (= _%n1720%_ '0) '() (cons (car _%l1719%_) '()))
              (let ((_%half1722%_ (quotient _%n1720%_ '2)))
                (let ((__tmp2308
                       (let ()
                         (declare (not safe))
                         (_%loop1717%_ _%l1719%_ _%half1722%_)))
                      (__tmp2305
                       (let ((__tmp2307 (list-tail _%l1719%_ _%half1722%_))
                             (__tmp2306 (- _%n1720%_ _%half1722%_)))
                         (declare (not safe))
                         (_%loop1717%_ __tmp2307 __tmp2306))))
                  (declare (not safe))
                  (_%merged1715%_ __tmp2308 __tmp2305))))))))
  (define gerbil-web/link#unique
    (lambda (_%l1706%_)
      (let ((_%seen1708%_
             (let ()
               (declare (not safe))
               (make-hash-table__%
                '#f
                absent-value
                absent-value
                absent-value
                absent-value
                absent-value
                absent-value
                absent-value))))
        (filter (lambda (_%x1710%_)
                  (if (let ()
                        (declare (not safe))
                        (hash-get _%seen1708%_ _%x1710%_))
                      '#f
                      (begin
                        (let ()
                          (declare (not safe))
                          (hash-put! _%seen1708%_ _%x1710%_ '#t))
                        '#t)))
                _%l1706%_))))
  (define gerbil-web/link#directory-of
    (lambda (_%id1704%_)
      (gerbil-web/link#join
       (reverse (cdr (reverse (gerbil-web/link#split _%id1704%_ '#\/))))
       '"/")))
  (define gerbil-web/link#name-of
    (lambda (_%id1702%_)
      (car (reverse (gerbil-web/link#split _%id1702%_ '#\/)))))
  (define gerbil-web/link#normal
    (lambda (_%path1691%_)
      (let _%loop1693%_ ((_%l1695%_ (gerbil-web/link#split _%path1691%_ '#\/))
                         (_%done1696%_ '()))
        (if (null? _%l1695%_)
            (if (null? _%done1696%_)
                '"."
                (gerbil-web/link#join (reverse _%done1696%_) '"/"))
            (if (member (car _%l1695%_) '("" "."))
                (let ((__tmp2309 (cdr _%l1695%_)))
                  (declare (not safe))
                  (_%loop1693%_ __tmp2309 _%done1696%_))
                (if (and (equal? (car _%l1695%_) '"..")
                         (pair? _%done1696%_)
                         (not (equal? (##car _%done1696%_) '"..")))
                    (let ((__tmp2311 (cdr _%l1695%_))
                          (__tmp2310 (##cdr _%done1696%_)))
                      (declare (not safe))
                      (_%loop1693%_ __tmp2311 __tmp2310))
                    (let ((__tmp2313 (cdr _%l1695%_))
                          (__tmp2312 (cons (car _%l1695%_) _%done1696%_)))
                      (declare (not safe))
                      (_%loop1693%_ __tmp2313 __tmp2312))))))))
  (define gerbil-web/link#loads
    (lambda (_%text1675%_)
      (let ((_%start1677%_
             (gerbil-web/link#string-find
              (if (##fx> (string-length _%text1675%_) '200)
                  (substring _%text1675%_ '0 '200)
                  _%text1675%_)
              '"(load-module "
              '0)))
        (if _%start1677%_
            (let _%loop1679%_ ((_%from1681%_ '0) (_%found1682%_ '()))
              (let ((_%i1684%_
                     (gerbil-web/link#string-find
                      _%text1675%_
                      '"(load-module \""
                      _%from1681%_)))
                (if _%i1684%_
                    (let* ((_%begin-at1686%_ (+ _%i1684%_ '14))
                           (_%end1688%_
                            (gerbil-web/link#string-find
                             _%text1675%_
                             '"\")"
                             _%begin-at1686%_))
                           (__tmp2314
                            (cons (substring
                                   _%text1675%_
                                   _%begin-at1686%_
                                   _%end1688%_)
                                  _%found1682%_)))
                      (declare (not safe))
                      (_%loop1679%_ _%end1688%_ __tmp2314))
                    (reverse _%found1682%_))))
            '()))))
  (define gerbil-web/link#js-imports
    (lambda (_%text1640%_)
      (letrec ((_%quote-at1642%_
                (lambda (_%i1670%_)
                  (if (gerbil-web/link#at? _%text1640%_ _%i1670%_ '"\\\"")
                      '2
                      (if (gerbil-web/link#at? _%text1640%_ _%i1670%_ '"'")
                          '1
                          '#f)))))
        (let _%loop1644%_ ((_%from1646%_ '0) (_%found1647%_ '()))
          (let ((_%i1649%_
                 (gerbil-web/link#string-find
                  _%text1640%_
                  '"import("
                  _%from1646%_)))
            (if _%i1649%_
                (let* ((_%q1651%_
                        (let ((__tmp2315 (+ _%i1649%_ '7)))
                          (declare (not safe))
                          (_%quote-at1642%_ __tmp2315)))
                       (_%start1653%_
                        (if _%q1651%_ (+ _%i1649%_ '7 _%q1651%_) '#f)))
                  (if (and _%start1653%_
                           (or (gerbil-web/link#at?
                                _%text1640%_
                                _%start1653%_
                                '"./")
                               (gerbil-web/link#at?
                                _%text1640%_
                                _%start1653%_
                                '"../")))
                      (let _%path1659%_ ((_%j1661%_ _%start1653%_))
                        (if (>= _%j1661%_ (string-length _%text1640%_))
                            (reverse _%found1647%_)
                            (if (memv (string-ref _%text1640%_ _%j1661%_)
                                      '(#\" #\' #\\))
                                (let ((_%c1665%_
                                       (let ()
                                         (declare (not safe))
                                         (_%quote-at1642%_ _%j1661%_))))
                                  (if (and _%c1665%_
                                           (gerbil-web/link#at?
                                            _%text1640%_
                                            (+ _%j1661%_ _%c1665%_)
                                            '")"))
                                      (let ((_%p1667%_
                                             (substring
                                              _%text1640%_
                                              _%start1653%_
                                              _%j1661%_)))
                                        (let ((__tmp2317
                                               (+ _%j1661%_ _%c1665%_ '1))
                                              (__tmp2316
                                               (cons _%p1667%_ _%found1647%_)))
                                          (declare (not safe))
                                          (_%loop1644%_ __tmp2317 __tmp2316)))
                                      (let ((__tmp2318 (+ _%i1649%_ '1)))
                                        (declare (not safe))
                                        (_%loop1644%_
                                         __tmp2318
                                         _%found1647%_))))
                                (let ((__tmp2319 (+ _%j1661%_ '1)))
                                  (declare (not safe))
                                  (_%path1659%_ __tmp2319)))))
                      (let ((__tmp2320 (+ _%i1649%_ '1)))
                        (declare (not safe))
                        (_%loop1644%_ __tmp2320 _%found1647%_))))
                (reverse _%found1647%_)))))))
  (define gerbil-web/link#descriptor-texts
    (lambda (_%text1623%_)
      (let _%loop1625%_ ((_%from1627%_ '0) (_%found1628%_ '()))
        (let ((_%i1630%_
               (gerbil-web/link#string-find
                _%text1623%_
                '"\"/*gerbil-import-js "
                _%from1627%_)))
          (if _%i1630%_
              (let _%scan1632%_ ((_%j1634%_ (+ _%i1630%_ '1)))
                (if (>= _%j1634%_ (string-length _%text1623%_))
                    (reverse _%found1628%_)
                    (if (##char=? (string-ref _%text1623%_ _%j1634%_) '#\\)
                        (let ((__tmp2321 (+ _%j1634%_ '2)))
                          (declare (not safe))
                          (_%scan1632%_ __tmp2321))
                        (if (##char=? (string-ref _%text1623%_ _%j1634%_) '#\")
                            (let ((__tmp2323 (+ _%j1634%_ '1))
                                  (__tmp2322
                                   (cons (substring
                                          _%text1623%_
                                          (+ _%i1630%_ '1)
                                          _%j1634%_)
                                         _%found1628%_)))
                              (declare (not safe))
                              (_%loop1625%_ __tmp2323 __tmp2322))
                            (let ((__tmp2324 (+ _%j1634%_ '1)))
                              (declare (not safe))
                              (_%scan1632%_ __tmp2324))))))
              (reverse _%found1628%_))))))
  (define gerbil-web/link#unescaped
    (lambda (_%s1614%_)
      (let ((_%out1616%_ (open-output-string))
            (_%n1617%_ (string-length _%s1614%_)))
        (let _%loop1619%_ ((_%i1621%_ '0))
          (if (< _%i1621%_ _%n1617%_)
              (if (and (##char=? (string-ref _%s1614%_ _%i1621%_) '#\\)
                       (< (+ _%i1621%_ '1) _%n1617%_)
                       (not (##char=?
                             (string-ref _%s1614%_ (+ _%i1621%_ '1))
                             '#\newline)))
                  (begin
                    (write-char
                     (string-ref _%s1614%_ (+ _%i1621%_ '1))
                     _%out1616%_)
                    (let ((__tmp2325 (+ _%i1621%_ '2)))
                      (declare (not safe))
                      (_%loop1619%_ __tmp2325)))
                  (begin
                    (write-char (string-ref _%s1614%_ _%i1621%_) _%out1616%_)
                    (let ((__tmp2326 (+ _%i1621%_ '1)))
                      (declare (not safe))
                      (_%loop1619%_ __tmp2326))))
              '#!void))
        (get-output-string _%out1616%_))))
  (define gerbil-web/link#json-read
    (lambda (_%s1540%_)
      (letrec* ((_%i1542%_ '0)
                (_%peek1543%_
                 (lambda ()
                   (let _%skip1611%_ ()
                     (if (memv (string-ref _%s1540%_ _%i1542%_)
                               '(#\space #\tab #\newline #\return #\, #\:))
                         (begin
                           (set! _%i1542%_ (+ _%i1542%_ '1))
                           (let () (declare (not safe)) (_%skip1611%_)))
                         (string-ref _%s1540%_ _%i1542%_)))))
                (_%next!1544%_
                 (lambda ()
                   (let ((_%c1608%_ (string-ref _%s1540%_ _%i1542%_)))
                     (set! _%i1542%_ (+ _%i1542%_ '1))
                     _%c1608%_)))
                (_%hex1545%_
                 (lambda ()
                   (let ((_%n1605%_
                          (##string->number
                           (substring _%s1540%_ _%i1542%_ (+ _%i1542%_ '4))
                           '16)))
                     (set! _%i1542%_ (+ _%i1542%_ '4))
                     _%n1605%_)))
                (_%str1546%_
                 (lambda ()
                   (let () (declare (not safe)) (_%next!1544%_))
                   (let ((_%out1573%_ (open-output-string)))
                     (let _%loop1575%_ ()
                       (let ((_%c1578%_
                              (let () (declare (not safe)) (_%next!1544%_))))
                         (if (##char=? _%c1578%_ '#\")
                             (get-output-string _%out1573%_)
                             (if (##char=? _%c1578%_ '#\\)
                                 (let ((_%e1582%_
                                        (let ()
                                          (declare (not safe))
                                          (_%next!1544%_))))
                                   (write-char
                                    (let ((_%$e1584%_ _%e1582%_))
                                      (let ((_%$%default15861590%_
                                             (lambda () _%e1582%_))
                                            (_%$%table15871592%_
                                             '#(#f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                3
                                                #f
                                                #f
                                                #f
                                                4
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                #f
                                                0
                                                #f
                                                #f
                                                #f
                                                2
                                                #f
                                                1
                                                5)))
                                        (let ((_%ix1595%_
                                               (##char->integer _%$e1584%_)))
                                          (if (##fx< _%ix1595%_ '118)
                                              (let ((_%x1598%_
                                                     (##vector-ref
                                                      _%$%table15871592%_
                                                      _%ix1595%_)))
                                                (if _%x1598%_
                                                    (if (##fx< _%x1598%_ '3)
                                                        (if (##fx= _%x1598%_
;;<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
                           '0)
                    '#\newline
                    (if (##fx= _%x1598%_ '1) '#\tab '#\return))
                (if (##fx= _%x1598%_ '3)
                    (integer->char '8)
                    (if (##fx= _%x1598%_ '4)
                        (integer->char '12)
                        (let ((_%n1601%_
                               (let () (declare (not safe)) (_%hex1545%_))))
                          (if (and (>= _%n1601%_ '55296)
                                   (< _%n1601%_ '56320)
                                   (gerbil-web/link#at?
                                    _%s1540%_
                                    _%i1542%_
                                    '"\\u"))
                              (begin
                                (set! _%i1542%_ (+ _%i1542%_ '2))
                                (integer->char
                                 (+ '65536
                                    (* '1024 (- _%n1601%_ '55296))
                                    (- (let ()
                                         (declare (not safe))
                                         (_%hex1545%_))
                                       '56320))))
                              (integer->char _%n1601%_))))))
;;>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
                                                    (let ()
                                                      (declare (not safe))
                                                      (_%$%default15861590%_))))
                                              (let ()
                                                (declare (not safe))
                                                (_%$%default15861590%_))))))
                                    _%out1573%_)
                                   (let ()
                                     (declare (not safe))
                                     (_%loop1575%_)))
                                 (let ()
                                   (write-char _%c1578%_ _%out1573%_)
                                   (let ()
                                     (declare (not safe))
                                     (_%loop1575%_))))))))))
                (_%value1547%_
                 (lambda ()
                   (let ((_%$e1550%_
                          (let () (declare (not safe)) (_%peek1543%_))))
                     (if (eq? '#\" _%$e1550%_)
                         (let () (declare (not safe)) (_%str1546%_))
                         (if (eq? '#\{ _%$e1550%_)
                             (begin
                               (let () (declare (not safe)) (_%next!1544%_))
                               (let _%loop1553%_ ((_%l1555%_ '()))
                                 (if (##char=?
                                      (let ()
                                        (declare (not safe))
                                        (_%peek1543%_))
                                      '#\})
                                     (begin
                                       (let ()
                                         (declare (not safe))
                                         (_%next!1544%_))
                                       (reverse _%l1555%_))
                                     (let* ((_%k1557%_
                                             (let ()
                                               (declare (not safe))
                                               (_%str1546%_)))
                                            (_%p1559%_
                                             (let ()
                                               (declare (not safe))
                                               (_%peek1543%_)))
                                            (_%v1561%_
                                             (let ()
                                               (declare (not safe))
                                               (_%value1547%_)))
                                            (__tmp2327
                                             (cons (cons _%k1557%_ _%v1561%_)
                                                   _%l1555%_)))
                                       (declare (not safe))
                                       (_%loop1553%_ __tmp2327)))))
                             (if (eq? '#\[ _%$e1550%_)
                                 (begin
                                   (let ()
                                     (declare (not safe))
                                     (_%next!1544%_))
                                   (let _%loop1564%_ ((_%l1566%_ '()))
                                     (if (##char=?
                                          (let ()
                                            (declare (not safe))
                                            (_%peek1543%_))
                                          '#\])
                                         (begin
                                           (let ()
                                             (declare (not safe))
                                             (_%next!1544%_))
                                           (reverse _%l1566%_))
                                         (let ((__tmp2328
                                                (cons (let ()
                                                        (declare (not safe))
                                                        (_%value1547%_))
                                                      _%l1566%_)))
                                           (declare (not safe))
                                           (_%loop1564%_ __tmp2328)))))
                                 (let _%loop1568%_ ((_%start1570%_ _%i1542%_))
                                   (if (and (< _%i1542%_
                                               (string-length _%s1540%_))
                                            (char-alphabetic?
                                             (string-ref _%s1540%_ _%i1542%_)))
                                       (begin
                                         (set! _%i1542%_ (+ _%i1542%_ '1))
                                         (let ()
                                           (declare (not safe))
                                           (_%loop1568%_ _%start1570%_)))
                                       (##string->symbol
                                        (substring
                                         _%s1540%_
                                         _%start1570%_
                                         _%i1542%_)))))))))))
        (let () (declare (not safe)) (_%value1547%_)))))
  (define gerbil-web/link#json-string
    (lambda (_%s1515%_)
      (let ((_%out1517%_ (open-output-string)))
        (letrec ((_%u1519%_
                  (lambda (_%n1536%_)
                    (write-string '"\\u" _%out1517%_)
                    (let ((_%h1538%_ (number->string _%n1536%_ '16)))
                      (write-string
                       (make-string
                        (let ((_g2272_ '4)
                              (_g2273_ (##string-length _%h1538%_)))
                          (let ((_g2274_ (##fx-? _g2272_ _g2273_)))
                            (if _g2274_ _g2274_ (- _g2272_ _g2273_))))
                        '#\0)
                       _%out1517%_)
                      (write-string _%h1538%_ _%out1517%_)))))
          (write-char '#\" _%out1517%_)
          (string-for-each
           (lambda (_%c1521%_)
             (let ((_%n1523%_ (char->integer _%c1521%_)))
               (if (memv _%c1521%_ '(#\" #\\))
                   (let ()
                     (write-char '#\\ _%out1517%_)
                     (write-char _%c1521%_ _%out1517%_))
                   (if (##fx= _%n1523%_ '10)
                       (write-string '"\\n" _%out1517%_)
                       (if (##fx= _%n1523%_ '13)
                           (write-string '"\\r" _%out1517%_)
                           (if (##fx= _%n1523%_ '9)
                               (write-string '"\\t" _%out1517%_)
                               (if (##fx= _%n1523%_ '8)
                                   (write-string '"\\b" _%out1517%_)
                                   (if (##fx= _%n1523%_ '12)
                                       (write-string '"\\f" _%out1517%_)
                                       (if (##fx< '31 _%n1523%_ '127)
                                           (write-char _%c1521%_ _%out1517%_)
                                           (if (##fx< _%n1523%_ '65536)
                                               (let ()
                                                 (declare (not safe))
                                                 (_%u1519%_ _%n1523%_))
                                               (let ((_%m1534%_
                                                      (let ((_g2275_ _%n1523%_)
                                                            (_g2276_ '65536))
                                                        (let ((_g2277_ (##fx-? _g2275_
;;<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
                                       _g2276_)))
                  (if _g2277_ _g2277_ (- _g2275_ _g2276_))))))
;;>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
                                                 (let ((__tmp2329
                                                        (+ '55296
                                                           (quotient
                                                            _%m1534%_
                                                            '1024))))
                                                   (declare (not safe))
                                                   (_%u1519%_ __tmp2329))
                                                 (let ((__tmp2330
                                                        (+ '56320
                                                           (remainder
                                                            _%m1534%_
                                                            '1024))))
                                                   (declare (not safe))
                                                   (_%u1519%_
                                                    __tmp2330)))))))))))))
           _%s1515%_)
          (write-char '#\" _%out1517%_)
          (get-output-string _%out1517%_)))))
  (define gerbil-web/link#manifest->json
    (lambda (_%manifest1500%_)
      (letrec ((_%block1502%_
                (lambda (_%open1506%_
                         _%close1507%_
                         _%items1508%_
                         _%depth1509%_)
                  (if (null? _%items1508%_)
                      (string-append _%open1506%_ _%close1507%_)
                      (string-append
                       _%open1506%_
                       '"\n"
                       (gerbil-web/link#join
                        (map (lambda (_%$%g15101512%_)
                               (string-append
                                (make-string (+ _%depth1509%_ '1) '#\space)
                                _%$%g15101512%_))
                             _%items1508%_)
                        '",\n")
                       '"\n"
                       (make-string _%depth1509%_ '#\space)
                       _%close1507%_)))))
        (let ((__tmp2331
               (cons (##string-append
                      '"\"modules\": "
                      (let ((__tmp2332
                             (map (lambda (_%e1504%_)
                                    (##string-append
                                     (gerbil-web/link#json-string
                                      (car _%e1504%_))
                                     '": "
                                     (let ((__tmp2333
                                            (map gerbil-web/link#json-string
                                                 (cdr _%e1504%_))))
                                       (declare (not safe))
                                       (_%block1502%_
                                        '"["
                                        '"]"
                                        __tmp2333
                                        '2))))
                                  _%manifest1500%_)))
                        (declare (not safe))
                        (_%block1502%_ '"{" '"}" __tmp2332 '1)))
                     '())))
          (declare (not safe))
          (_%block1502%_ '"{" '"}" __tmp2331 '0)))))
  (define gerbil-web/link#comment-safe
    (lambda (_%s1489%_)
      (let ((_%j1491%_ (gerbil-web/link#json-string _%s1489%_)))
        (let _%loop1493%_ ((_%i1495%_ '0) (_%out1496%_ '""))
          (let ((_%k1498%_
                 (gerbil-web/link#string-find _%j1491%_ '"*/" _%i1495%_)))
            (if _%k1498%_
                (let ((__tmp2335 (+ _%k1498%_ '2))
                      (__tmp2334
                       (string-append
                        _%out1496%_
                        (substring _%j1491%_ _%i1495%_ _%k1498%_)
                        '"*\\/")))
                  (declare (not safe))
                  (_%loop1493%_ __tmp2335 __tmp2334))
                (string-append
                 _%out1496%_
                 (substring
                  _%j1491%_
                  _%i1495%_
                  (##string-length _%j1491%_)))))))))
  (define gerbil-web/link#static-import
    (lambda (_%name1464%_ _%path1465%_ _%names1466%_)
      (let* ((_%all?1468%_ (equal? _%names1466%_ '"*"))
             (_%each1475%_
              (if _%all?1468%_
                  '()
                  (let _%loop1470%_ ((_%l1472%_ _%names1466%_) (_%i1473%_ '0))
                    (if (null? _%l1472%_)
                        '()
                        (cons (cons (gerbil-web/link#comment-safe
                                     (car _%l1472%_))
                                    (string-append
                                     _%name1464%_
                                     '"_"
                                     (number->string _%i1473%_)))
                              (let ((__tmp2337 (cdr _%l1472%_))
                                    (__tmp2336 (+ _%i1473%_ '1)))
                                (declare (not safe))
                                (_%loop1470%_ __tmp2337 __tmp2336)))))))
             (_%declaration1482%_
              (if _%all?1468%_
                  (string-append
                   '"import * as "
                   _%name1464%_
                   '"_ns from "
                   (gerbil-web/link#comment-safe _%path1465%_)
                   '";")
                  (if (pair? _%each1475%_)
                      (##string-append
                       '"import { "
                       (gerbil-web/link#join
                        (map (lambda (_%e1479%_)
                               (string-append
                                (car _%e1479%_)
                                '" as "
                                (cdr _%e1479%_)))
                             _%each1475%_)
                        '", ")
                       '" } from "
                       (gerbil-web/link#comment-safe _%path1465%_)
                       '";")
                      (##string-append
                       '"import "
                       (gerbil-web/link#comment-safe _%path1465%_)
                       '";"))))
             (_%bindings1486%_
              (if _%all?1468%_
                  (string-append '"\"*\": " _%name1464%_ '"_ns")
                  (gerbil-web/link#join
                   (map (lambda (_%e1484%_)
                          (string-append
                           '"["
                           (car _%e1484%_)
                           '"]: "
                           (cdr _%e1484%_)))
                        _%each1475%_)
                   '", "))))
        (string-append
         '"/*tower-import\n"
         _%declaration1482%_
         '"\nexport const "
         _%name1464%_
         '" = () => ({ "
         _%bindings1486%_
         '" });\n*/ tower$imported."
         _%name1464%_))))
  (define gerbil-web/link#no-at
    (lambda (_%s1462%_)
      (gerbil-web/link#join
       (gerbil-web/link#split _%s1462%_ '#\@)
       '"\\u0040")))
  (define gerbil-web/link#quoted
    (lambda (_%s1456%_)
      (let ((_%out1458%_ (open-output-string)))
        (write-char '#\" _%out1458%_)
        (string-for-each
         (lambda (_%c1460%_)
           (if (memv _%c1460%_ '(#\" #\\))
               (write-char '#\\ _%out1458%_)
               '#!void)
           (write-char _%c1460%_ _%out1458%_))
         _%s1456%_)
        (write-char '#\" _%out1458%_)
        (get-output-string _%out1458%_))))
  (define gerbil-web/link#set-of
    (lambda (_%l1454%_)
      (gerbil-web/link#sort (gerbil-web/link#unique _%l1454%_) string<?)))
  (define gerbil-web/link#set-union
    (lambda (_%a1451%_ _%b1452%_)
      (gerbil-web/link#set-of (append _%a1451%_ _%b1452%_))))
  (define gerbil-web/link#set-difference-size
    (lambda (_%a1444%_ _%b1445%_)
      (let ((_g2280_ (##length
                      (filter (lambda (_%x1447%_)
                                (not (member _%x1447%_ _%b1445%_)))
                              _%a1444%_)))
            (_g2281_ (##length
                      (filter (lambda (_%x1449%_)
                                (not (member _%x1449%_ _%a1444%_)))
                              _%b1445%_))))
        (let ((_g2282_ (##fx+? _g2280_ _g2281_)))
          (if _g2282_ _g2282_ (+ _g2280_ _g2281_))))))
  (define gerbil-web/link#list<?
    (lambda (_%a1436%_ _%b1437%_)
      (if (null? _%b1437%_)
          '#f
          (if (null? _%a1436%_)
              '#t
              (if (string<? (car _%a1436%_) (car _%b1437%_))
                  '#t
                  (if (string<? (car _%b1437%_) (car _%a1436%_))
                      '#f
                      (gerbil-web/link#list<?
                       (cdr _%a1436%_)
                       (cdr _%b1437%_))))))))
  (define gerbil-web/link#unit-text::t
    (let ((__tmp2339 (list)) (__tmp2338 (cons (cons 'struct: '#t) '())))
      (declare (not safe))
      (make-class-type
       'gerbil-web/link#unit-text::t
       'unit-text
       __tmp2339
       '(text file)
       __tmp2338
       '#f)))
  (define gerbil-web/link#unit-text?
    (let ()
      (declare (not safe))
      (__make-class-predicate gerbil-web/link#unit-text::t)))
  (define gerbil-web/link#make-unit-text
    (lambda _%$args1433%_
      (##apply make-instance gerbil-web/link#unit-text::t _%$args1433%_)))
  (define gerbil-web/link#unit-text-text
    (let ()
      (declare (not safe))
      (__make-class-slot-accessor gerbil-web/link#unit-text::t 'text)))
  (define gerbil-web/link#unit-text-file
    (let ()
      (declare (not safe))
      (__make-class-slot-accessor gerbil-web/link#unit-text::t 'file)))
  (define gerbil-web/link#unit-text-text-set!
    (let ()
      (declare (not safe))
      (__make-class-slot-mutator gerbil-web/link#unit-text::t 'text)))
  (define gerbil-web/link#unit-text-file-set!
    (let ()
      (declare (not safe))
      (__make-class-slot-mutator gerbil-web/link#unit-text::t 'file)))
  (define gerbil-web/link#&unit-text-text
    (let ()
      (declare (not safe))
      (__make-class-slot-unchecked-accessor
       gerbil-web/link#unit-text::t
       'text)))
  (define gerbil-web/link#&unit-text-file
    (let ()
      (declare (not safe))
      (__make-class-slot-unchecked-accessor
       gerbil-web/link#unit-text::t
       'file)))
  (define gerbil-web/link#&unit-text-text-set!
    (let ()
      (declare (not safe))
      (__make-class-slot-unchecked-mutator
       gerbil-web/link#unit-text::t
       'text)))
  (define gerbil-web/link#&unit-text-file-set!
    (let ()
      (declare (not safe))
      (__make-class-slot-unchecked-mutator
       gerbil-web/link#unit-text::t
       'file)))
  (define gerbil-web/link#link-program__%
    (lambda (_%@@keywords931%_
             _%$%modules922932%_
             _%$%roots923933%_
             _%$%std-roots924934%_
             _%$%runtime925935%_
             _%$%files?926936%_
             _%$%merge927937%_
             _%$%locate928938%_)
      (let* ((_%modules940%_
              (if (eq? _%$%modules922932%_ absent-value)
                  (let ()
                    (declare (not safe))
                    (error '"Missing required keyword argument" 'modules:))
                  _%$%modules922932%_))
             (_%roots942%_
              (if (eq? _%$%roots923933%_ absent-value)
                  (let ()
                    (declare (not safe))
                    (error '"Missing required keyword argument" 'roots:))
                  _%$%roots923933%_))
             (_%std-roots944%_
              (if (eq? _%$%std-roots924934%_ absent-value)
                  '("std/js")
                  _%$%std-roots924934%_))
             (_%runtime946%_
              (if (eq? _%$%runtime925935%_ absent-value)
                  gerbil-web/link#runtime-modules
                  _%$%runtime925935%_))
             (_%files?948%_
              (if (eq? _%$%files?926936%_ absent-value)
                  '#f
                  _%$%files?926936%_))
             (_%merge950%_
              (if (eq? _%$%merge927937%_ absent-value)
                  '30000
                  _%$%merge927937%_))
             (_%locate952%_
              (if (eq? _%$%locate928938%_ absent-value)
                  '#f
                  _%$%locate928938%_)))
        (letrec* ((_%known954%_
                   (let ()
                     (declare (not safe))
                     (make-hash-table__%
                      '#f
                      absent-value
                      absent-value
                      absent-value
                      absent-value
                      absent-value
                      absent-value
                      absent-value)))
                  (_%lookup964%_
                   (lambda (_%id1405%_)
                     (let ((_%found1407%_
                            (let ()
                              (declare (not safe))
                              (hash-get _%known954%_ _%id1405%_))))
                       (if _%found1407%_
                           (if (eq? _%found1407%_ 'none) '#f _%found1407%_)
                           (let* ((_%given1409%_
                                   (if (procedure? _%modules940%_)
                                       (let ()
                                         (declare (not safe))
                                         (_%modules940%_ _%id1405%_))
                                       (let ()
                                         (declare (not safe))
                                         (hash-get
                                          _%modules940%_
                                          _%id1405%_))))
                                  (_%u1414%_
                                   (if (string? _%given1409%_)
                                       (##structure
                                        gerbil-web/link#unit-text::t
                                        _%given1409%_
                                        '#f)
                                       (if (pair? _%given1409%_)
                                           (##structure
                                            gerbil-web/link#unit-text::t
                                            (##car _%given1409%_)
                                            (##cdr _%given1409%_))
                                           '#f))))
                             (let ((__tmp2340
                                    (let ((_%$e1417%_ _%u1414%_))
                                      (if _%$e1417%_ _%$e1417%_ 'none))))
                               (declare (not safe))
                               (hash-put! _%known954%_ _%id1405%_ __tmp2340))
                             _%u1414%_)))))
                  (_%has?965%_
                   (lambda (_%id1403%_)
                     (if (and (pair? _%std-roots944%_)
                              (gerbil-web/link#begins? _%id1403%_ '"gerbil/"))
                         '#f
                         (if (let ()
                               (declare (not safe))
                               (_%lookup964%_ _%id1403%_))
                             '#t
                             '#f))))
                  (_%warnings966%_ '())
                  (_%errors967%_ '())
                  (_%all-parts968%_
                   (let ()
                     (declare (not safe))
                     (make-hash-table__%
                      '#f
                      absent-value
                      absent-value
                      absent-value
                      absent-value
                      absent-value
                      absent-value
                      absent-value)))
                  (_%parts969%_
                   (lambda (_%module1379%_)
                     (let ((_%$e1381%_
                            (let ()
                              (declare (not safe))
                              (hash-get _%all-parts968%_ _%module1379%_))))
                       (if _%$e1381%_
                           _%$e1381%_
                           (let ((_%files1384%_ '())
                                 (_%needs1385%_ '())
                                 (_%seen1386%_
                                  (let ()
                                    (declare (not safe))
                                    (make-hash-table__%
                                     '#f
                                     absent-value
                                     absent-value
                                     absent-value
                                     absent-value
                                     absent-value
                                     absent-value
                                     absent-value))))
                             (let _%visit1388%_ ((_%name1390%_ _%module1379%_))
                               (if (if (let ()
                                         (declare (not safe))
                                         (hash-get _%seen1386%_ _%name1390%_))
                                       '#f
                                       (let ()
                                         (declare (not safe))
                                         (_%has?965%_ _%name1390%_)))
                                   (begin
                                     (let ()
                                       (declare (not safe))
                                       (hash-put!
                                        _%seen1386%_
                                        _%name1390%_
                                        '#t))
                                     (let* ((_%u1392%_
                                             (let ()
                                               (declare (not safe))
                                               (_%lookup964%_ _%name1390%_)))
                                            (_%l1394%_
                                             (gerbil-web/link#loads
                                              (##structure-ref
                                               _%u1392%_
                                               '1
                                               gerbil-web/link#unit-text::t
                                               '#f))))
                                       (if (null? _%l1394%_)
                                           (set! _%files1384%_
                                                 (cons _%name1390%_
                                                       _%files1384%_))
                                           '#!void)
                                       (for-each
                                        (lambda (_%other1397%_)
                                          (if (equal? (##car (gerbil-web/link#split
                                                              _%other1397%_
                                                              '#\~))
                                                      _%module1379%_)
                                              (let ()
                                                (declare (not safe))
                                                (_%visit1388%_ _%other1397%_))
                                              (if (and (let ()
                                                         (declare (not safe))
                                                         (_%has?965%_
                                                          _%other1397%_))
                                                       (not (member _%other1397%_
;;<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
                            _%needs1385%_)))
;;>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
                                                  (set! _%needs1385%_
                                                        (cons _%other1397%_
                                                              _%needs1385%_))
                                                  '#!void)))
                                        _%l1394%_)))
                                   '#!void))
                             (let ((_%result1401%_
                                    (cons (reverse _%files1384%_)
                                          (reverse _%needs1385%_))))
                               (let ()
                                 (declare (not safe))
                                 (hash-put!
                                  _%all-parts968%_
                                  _%module1379%_
                                  _%result1401%_))
                               _%result1401%_))))))
                  (_%texts970%_
                   (lambda (_%module1375%_)
                     (map (lambda (_%id1377%_)
                            (##structure-ref
                             (let ()
                               (declare (not safe))
                               (_%lookup964%_ _%id1377%_))
                             '1
                             gerbil-web/link#unit-text::t
                             '#f))
                          (car (let ()
                                 (declare (not safe))
                                 (_%parts969%_ _%module1375%_))))))
                  (_%imported971%_
                   (lambda (_%module1365%_ _%path1366%_)
                     (let* ((_%dir1368%_
                             (gerbil-web/link#directory-of _%module1365%_))
                            (_%rest1370%_
                             (substring
                              _%path1366%_
                              '0
                              (let ((_g2284_ (string-length _%path1366%_))
                                    (_g2285_ '3))
                                (let ((_g2286_ (##fx-? _g2284_ _g2285_)))
                                  (if _g2286_ _g2286_ (- _g2284_ _g2285_))))))
                            (_%name1372%_
                             (gerbil-web/link#normal
                              (if (equal? _%dir1368%_ '"")
                                  _%rest1370%_
                                  (##string-append
                                   _%dir1368%_
                                   '"/"
                                   _%rest1370%_)))))
                       (if (if (let ()
                                 (declare (not safe))
                                 (_%has?965%_ _%name1372%_))
                               '#f
                               (and (equal? _%dir1368%_ '"")
                                    (let ((__tmp2341
                                           (gerbil-web/link#name-of
                                            _%name1372%_)))
                                      (declare (not safe))
                                      (_%has?965%_ __tmp2341))))
                           (gerbil-web/link#name-of _%name1372%_)
                           _%name1372%_))))
                  (_%all-targets972%_
                   (let ()
                     (declare (not safe))
                     (make-hash-table__%
                      '#f
                      absent-value
                      absent-value
                      absent-value
                      absent-value
                      absent-value
                      absent-value
                      absent-value)))
                  (_%targets973%_
                   (lambda (_%module1352%_)
                     (let ((_%$e1354%_
                            (let ()
                              (declare (not safe))
                              (hash-get _%all-targets972%_ _%module1352%_))))
                       (if _%$e1354%_
                           _%$e1354%_
                           (let ((_%l1363%_
                                  (map (lambda (_%path1357%_)
                                         (cons _%path1357%_
                                               (let ()
                                                 (declare (not safe))
                                                 (_%imported971%_
                                                  _%module1352%_
                                                  _%path1357%_))))
                                       (filter (lambda (_%$%g13581360%_)
                                                 (gerbil-web/link#ends?
                                                  _%$%g13581360%_
                                                  '".ss"))
                                               (let ()
                                                 (declare (not safe))
                                                 (_%relative-imports974%_
                                                  _%module1352%_))))))
                             (let ()
                               (declare (not safe))
                               (hash-put!
                                _%all-targets972%_
                                _%module1352%_
                                _%l1363%_))
                             _%l1363%_)))))
                  (_%relative-imports974%_
                   (lambda (_%module1350%_)
                     (##apply append
                              (map gerbil-web/link#js-imports
                                   (let ()
                                     (declare (not safe))
                                     (_%texts970%_ _%module1350%_))))))
                  (_%file-imports975%_
                   (lambda (_%module1346%_)
                     (if _%locate952%_
                         '()
                         (gerbil-web/link#unique
                          (filter (lambda (_%path1348%_)
                                    (not (gerbil-web/link#ends?
                                          _%path1348%_
                                          '".ss")))
                                  (let ()
                                    (declare (not safe))
                                    (_%relative-imports974%_
                                     _%module1346%_)))))))
                  (_%done976%_
                   (let ()
                     (declare (not safe))
                     (make-hash-table__%
                      '#f
                      absent-value
                      absent-value
                      absent-value
                      absent-value
                      absent-value
                      absent-value
                      absent-value)))
                  (_%reach977%_
                   (lambda (_%from1334%_)
                     (let ((_%order1336%_ '()))
                       (letrec ((_%visit1338%_
                                 (lambda (_%module1344%_)
                                   (if (let ()
                                         (declare (not safe))
                                         (hash-get _%done976%_ _%module1344%_))
                                       '#!void
                                       (begin
                                         (let ()
                                           (declare (not safe))
                                           (hash-put!
                                            _%done976%_
                                            _%module1344%_
                                            '#t))
                                         (for-each
                                          _%visit1338%_
                                          (cdr (let ()
                                                 (declare (not safe))
                                                 (_%parts969%_
                                                  _%module1344%_))))
                                         (set! _%order1336%_
                                               (cons _%module1344%_
                                                     _%order1336%_)))))))
                         (for-each
                          (lambda (_%r1340%_)
                            (if (let ((__tmp2342 (car _%r1340%_)))
                                  (declare (not safe))
                                  (_%has?965%_ __tmp2342))
                                (let ((__tmp2343 (car _%r1340%_)))
                                  (declare (not safe))
                                  (_%visit1338%_ __tmp2343))
                                (set! _%errors967%_
                                      (cons (cons (car _%r1340%_)
                                                  (cons (cdr _%r1340%_)
                                                        (cons '"this module is not compiled"
                                                              '())))
                                            _%errors967%_))))
                          _%from1334%_)
                         (reverse _%order1336%_)))))
                  (_%runtime-units978%_
                   (filter identity
                           (map (lambda (_%id1329%_)
                                  (let ((_%$e1331%_
                                         (if (let ()
                                               (declare (not safe))
                                               (_%lookup964%_ _%id1329%_))
                                             _%id1329%_
                                             '#f)))
                                    (if _%$e1331%_
                                        _%$e1331%_
                                        (begin
                                          (set! _%errors967%_
                                                (cons (cons _%id1329%_
                                                            (cons '#f
;;<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
                          (cons '"Gerbil's runtime: this module is missing"
                                '())))
              _%errors967%_))
;;>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
                                          '#f))))
                                _%runtime946%_)))
                  (_%start979%_
                   (let ((__tmp2344
                          (map (lambda (_%$%g13241326%_)
                                 (cons _%$%g13241326%_ '#f))
                               (append _%std-roots944%_ _%roots942%_))))
                     (declare (not safe))
                     (_%reach977%_ __tmp2344)))
                  (_%deferred980%_
                   (let _%loop1307%_ ((_%look1309%_ _%start979%_)
                                      (_%deferred1310%_ '()))
                     (if (null? _%look1309%_)
                         _%deferred1310%_
                         (let ((_%module1312%_ (car _%look1309%_)))
                           (let _%each1314%_ ((_%l1316%_
                                               (let ()
                                                 (declare (not safe))
                                                 (_%targets973%_
                                                  _%module1312%_)))
                                              (_%look1317%_ (cdr _%look1309%_))
                                              (_%deferred1318%_
                                               _%deferred1310%_))
                             (if (null? _%l1316%_)
                                 (let ()
                                   (declare (not safe))
                                   (_%loop1307%_
                                    _%look1317%_
                                    _%deferred1318%_))
                                 (if (let ((__tmp2345 (cdar _%l1316%_)))
                                       (declare (not safe))
                                       (_%has?965%_ __tmp2345))
                                     (let ((_%more1323%_
                                            (let ((__tmp2346
                                                   (list (cons (cdar _%l1316%_)
                                                               _%module1312%_))))
                                              (declare (not safe))
                                              (_%reach977%_ __tmp2346))))
                                       (let ((__tmp2349 (cdr _%l1316%_))
                                             (__tmp2348
                                              (append _%look1317%_
                                                      _%more1323%_))
                                             (__tmp2347
                                              (append _%deferred1318%_
                                                      _%more1323%_)))
                                         (declare (not safe))
                                         (_%each1314%_
                                          __tmp2349
                                          __tmp2348
                                          __tmp2347)))
                                     (let ()
                                       (set! _%warnings966%_
                                             (cons (cons (cdar _%l1316%_)
                                                         (cons _%module1312%_
                                                               (cons '"imported, but not compiled: the import fails when it runs"
;;<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
                             '())))
;;>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
                                                   _%warnings966%_))
                                       (let ((__tmp2350 (cdr _%l1316%_)))
                                         (declare (not safe))
                                         (_%each1314%_
                                          __tmp2350
                                          _%look1317%_
                                          _%deferred1318%_))))))))))
                  (_%at-start981%_
                   (let ((_%t1301%_
                          (let ()
                            (declare (not safe))
                            (make-hash-table__%
                             '#f
                             absent-value
                             absent-value
                             absent-value
                             absent-value
                             absent-value
                             absent-value
                             absent-value))))
                     (for-each
                      (lambda (_%$%g13021304%_)
                        (let ()
                          (declare (not safe))
                          (hash-put! _%t1301%_ _%$%g13021304%_ '#t)))
                      _%start979%_)
                     _%t1301%_))
                  (_%late982%_
                   (let ((_%t1295%_
                          (let ()
                            (declare (not safe))
                            (make-hash-table__%
                             '#f
                             absent-value
                             absent-value
                             absent-value
                             absent-value
                             absent-value
                             absent-value
                             absent-value))))
                     (for-each
                      (lambda (_%$%g12961298%_)
                        (let ()
                          (declare (not safe))
                          (hash-put! _%t1295%_ _%$%g12961298%_ '#t)))
                      _%deferred980%_)
                     _%t1295%_))
                  (_%imports-something?983%_
                   (let ((__tmp2352
                          (lambda (_%m1293%_)
                            (pair? (let ()
                                     (declare (not safe))
                                     (_%targets973%_ _%m1293%_)))))
                         (__tmp2351 (append _%start979%_ _%deferred980%_)))
                     (declare (not safe))
                     (ormap__0 __tmp2352 __tmp2351)))
                  (_%unit984%_
                   (let ()
                     (declare (not safe))
                     (make-hash-table__%
                      '#f
                      absent-value
                      absent-value
                      absent-value
                      absent-value
                      absent-value
                      absent-value
                      absent-value)))
                  (_%root-files985%_ '())
                  (_%assign!986%_
                   (lambda ()
                     (letrec* ((_%import-roots1151%_
                                (gerbil-web/link#unique
                                 (let ((_g2296_ append)
                                       (_g2297_ (map (lambda (_%m1289%_)
                                                       (filter (lambda (_%o1291%_)
;;<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
                         (if (let ()
                               (declare (not safe))
                               (hash-get _%at-start981%_ _%o1291%_))
                             '#f
                             (let ()
                               (declare (not safe))
                               (_%has?965%_ _%o1291%_))))
                       (map cdr
                            (let ()
                              (declare (not safe))
                              (_%targets973%_ _%m1289%_)))))
;;>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
                                                     (append _%start979%_
                                                             _%deferred980%_))))
                                   (if (list? _g2297_)
                                       (##apply _g2296_ _g2297_)
                                       (apply _g2296_ _g2297_)))))
                               (_%closure1154%_
                                (lambda (_%root1280%_)
                                  (let ((_%seen1282%_
                                         (let ()
                                           (declare (not safe))
                                           (make-hash-table__%
                                            '#f
                                            absent-value
                                            absent-value
                                            absent-value
                                            absent-value
                                            absent-value
                                            absent-value
                                            absent-value)))
                                        (_%order1283%_ '()))
                                    (let _%visit1285%_ ((_%m1287%_
                                                         _%root1280%_))
                                      (if (if (let ()
                                                (declare (not safe))
                                                (hash-get
                                                 _%seen1282%_
                                                 _%m1287%_))
                                              '#f
                                              (if (let ()
                                                    (declare (not safe))
                                                    (hash-get
                                                     _%at-start981%_
                                                     _%m1287%_))
                                                  '#f
                                                  (let ()
                                                    (declare (not safe))
                                                    (_%has?965%_ _%m1287%_))))
                                          (begin
                                            (let ()
                                              (declare (not safe))
                                              (hash-put!
                                               _%seen1282%_
                                               _%m1287%_
                                               '#t))
                                            (set! _%order1283%_
                                                  (cons _%m1287%_
                                                        _%order1283%_))
                                            (for-each
                                             _%visit1285%_
                                             (cdr (let ()
                                                    (declare (not safe))
                                                    (_%parts969%_
                                                     _%m1287%_)))))
                                          '#!void))
                                    (reverse _%order1283%_))))
                               (_%needs1155%_
                                (map (lambda (_%r1278%_)
                                       (cons _%r1278%_
                                             (let ()
                                               (declare (not safe))
                                               (_%closure1154%_ _%r1278%_))))
                                     _%import-roots1151%_))
                               (_%users1156%_
                                (let ()
                                  (declare (not safe))
                                  (make-hash-table__%
                                   '#f
                                   absent-value
                                   absent-value
                                   absent-value
                                   absent-value
                                   absent-value
                                   absent-value
                                   absent-value)))
                               (_g2353_ (let ((_g2354_ (for-each
                                                        (lambda (_%e1158%_)
                                                          (for-each
                                                           (lambda (_%m1160%_)
                                                             (let ((__tmp2356
;;<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
                            (cons (car _%e1158%_)
                                  (let ()
                                    (declare (not safe))
                                    (hash-ref__1
                                     _%users1156%_
                                     _%m1160%_
                                     '())))))
                       (declare (not safe))
                       (hash-put! _%users1156%_ _%m1160%_ __tmp2356)))
                   (cdr _%e1158%_)))
                _%needs1155%_)))
;;>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
                                          #!void
                                          _g2354_))
                               (_%groups1161%_
                                (let _%loop1266%_ ((_%l1268%_ _%deferred980%_)
                                                   (_%groups1269%_ '()))
                                  (if (null? _%l1268%_)
                                      _%groups1269%_
                                      (let ((_%u1271%_
                                             (let ((__tmp2357 (car _%l1268%_)))
                                               (declare (not safe))
                                               (hash-get
                                                _%users1156%_
                                                __tmp2357))))
                                        (if _%u1271%_
                                            (let* ((_%key1273%_
                                                    (gerbil-web/link#set-of
                                                     _%u1271%_))
                                                   (_%g1275%_
                                                    (assoc _%key1273%_
                                                           _%groups1269%_)))
                                              (if _%g1275%_
                                                  (begin
                                                    (##set-cdr!
                                                     _%g1275%_
                                                     (append (##cdr _%g1275%_)
                                                             (list (car _%l1268%_))))
                                                    (let ((__tmp2358
                                                           (cdr _%l1268%_)))
                                                      (declare (not safe))
                                                      (_%loop1266%_
                                                       __tmp2358
                                                       _%groups1269%_)))
                                                  (let ((__tmp2360
                                                         (cdr _%l1268%_))
                                                        (__tmp2359
                                                         (append _%groups1269%_
;;<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
                         (list (list _%key1273%_ (car _%l1268%_))))))
;;>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
                                                    (declare (not safe))
                                                    (_%loop1266%_
                                                     __tmp2360
                                                     __tmp2359))))
                                            (let ((__tmp2361 (cdr _%l1268%_)))
                                              (declare (not safe))
                                              (_%loop1266%_
                                               __tmp2361
                                               _%groups1269%_)))))))
                               (_%size1162%_
                                (lambda (_%g1258%_)
                                  (let ((__tmp2363
                                         (lambda (_%m1260%_ _%n1261%_)
                                           (let ((__tmp2365
                                                  (lambda (_%t1263%_ _%n1264%_)
                                                    (+ _%n1264%_
                                                       (string-length
                                                        _%t1263%_))))
                                                 (__tmp2364
                                                  (let ()
                                                    (declare (not safe))
                                                    (_%texts970%_ _%m1260%_))))
                                             (declare (not safe))
                                             (foldl__0
                                              __tmp2365
                                              _%n1261%_
                                              __tmp2364))))
                                        (__tmp2362 (cdr _%g1258%_)))
                                    (declare (not safe))
                                    (foldl__0 __tmp2363 '0 __tmp2362))))
                               (_%least1163%_
                                (lambda (_%l1252%_ _%before?1253%_)
                                  (let ((__tmp2368
                                         (lambda (_%x1255%_ _%best1256%_)
                                           (if (_%before?1253%_
                                                _%x1255%_
                                                _%best1256%_)
                                               _%x1255%_
                                               _%best1256%_)))
                                        (__tmp2367 (car _%l1252%_))
                                        (__tmp2366 (cdr _%l1252%_)))
                                    (declare (not safe))
                                    (foldl__0 __tmp2368 __tmp2367 __tmp2366))))
                               (_g2369_ (let ((_g2370_ (let _%merge-loop1165%_ ()
                                                         (let* ((_%several1170%_
;;<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
                         (filter (lambda (_%g1168%_)
                                   (##fx> (length (car _%g1168%_)) '1))
                                 _%groups1161%_))
                        (_%small1174%_
                         (filter (lambda (_%g1172%_)
                                   (< (let ()
                                        (declare (not safe))
                                        (_%size1162%_ _%g1172%_))
                                      _%merge950%_))
                                 _%several1170%_)))
                   (if (and (pair? _%small1174%_)
                            (##fx>= (length _%several1170%_) '2))
                       (let* ((_%g1186%_
                               (let ((__tmp2372
                                      (lambda (_%a1177%_ _%b1178%_)
                                        (let ((_%x1180%_
                                               (let ()
                                                 (declare (not safe))
                                                 (_%size1162%_ _%a1177%_)))
                                              (_%y1181%_
                                               (let ()
                                                 (declare (not safe))
                                                 (_%size1162%_ _%b1178%_))))
                                          (let ((_%$e1183%_
                                                 (< _%x1180%_ _%y1181%_)))
                                            (if _%$e1183%_
                                                _%$e1183%_
                                                (if (= _%x1180%_ _%y1181%_)
                                                    (gerbil-web/link#list<?
                                                     (car _%a1177%_)
                                                     (car _%b1178%_))
                                                    '#f)))))))
                                 (declare (not safe))
                                 (_%least1163%_ _%small1174%_ __tmp2372)))
                              (_%o1204%_
                               (let ((__tmp2374
                                      (filter (lambda (_%o1188%_)
                                                (not (eq? _%o1188%_
                                                          _%g1186%_)))
                                              _%several1170%_))
                                     (__tmp2373
                                      (lambda (_%a1190%_ _%b1191%_)
                                        (let ((_%x1193%_
                                               (gerbil-web/link#set-difference-size
                                                (car _%a1190%_)
                                                (car _%g1186%_)))
                                              (_%y1194%_
                                               (gerbil-web/link#set-difference-size
                                                (car _%b1191%_)
                                                (car _%g1186%_)))
                                              (_%s1195%_
                                               (let ()
                                                 (declare (not safe))
                                                 (_%size1162%_ _%a1190%_)))
                                              (_%t1196%_
                                               (let ()
                                                 (declare (not safe))
                                                 (_%size1162%_ _%b1191%_))))
                                          (let ((_%$e1198%_
                                                 (< _%x1193%_ _%y1194%_)))
                                            (if _%$e1198%_
                                                _%$e1198%_
                                                (if (= _%x1193%_ _%y1194%_)
                                                    (let ((_%$e1201%_
                                                           (> _%s1195%_
                                                              _%t1196%_)))
                                                      (if _%$e1201%_
                                                          _%$e1201%_
                                                          (if (= _%s1195%_
;;<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
                         _%t1196%_)
                      (gerbil-web/link#list<? (car _%a1190%_) (car _%b1191%_))
                      '#f)))
;;>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
                                                    '#f)))))))
                                 (declare (not safe))
                                 (_%least1163%_ __tmp2374 __tmp2373)))
                              (_%both1206%_
                               (append (cdr _%g1186%_) (cdr _%o1204%_)))
                              (_%key1208%_
                               (gerbil-web/link#set-union
                                (car _%g1186%_)
                                (car _%o1204%_))))
                         (set! _%groups1161%_
                               (filter (lambda (_%x1211%_)
                                         (not (let ((_%$e1213%_
                                                     (eq? _%x1211%_
                                                          _%g1186%_)))
                                                (if _%$e1213%_
                                                    _%$e1213%_
                                                    (eq? _%x1211%_
                                                         _%o1204%_)))))
                                       _%groups1161%_))
                         (let ((_%there1216%_
                                (assoc _%key1208%_ _%groups1161%_)))
                           (set! _%groups1161%_
                                 (append (filter (lambda (_%x1218%_)
                                                   (not (eq? _%x1218%_
                                                             _%there1216%_)))
                                                 _%groups1161%_)
                                         (list (cons _%key1208%_
                                                     (append (if _%there1216%_
;;<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
                         (##cdr _%there1216%_)
                         '())
                     _%both1206%_))))))
;;>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
                         (let () (declare (not safe)) (_%merge-loop1165%_)))
                       '#!void)))))
;;>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
                                          #!void
                                          _g2370_))
                               (_%taken1219%_
                                (let ()
                                  (declare (not safe))
                                  (make-hash-table__%
                                   '#f
                                   absent-value
                                   absent-value
                                   absent-value
                                   absent-value
                                   absent-value
                                   absent-value
                                   absent-value))))
                       (begin
                         (for-each
                          (lambda (_%g1221%_)
                            (let* ((_%one?1223%_ (null? (cdar _%g1221%_)))
                                   (_%base1225%_
                                    (if _%one?1223%_
                                        (gerbil-web/link#file-base
                                         (caar _%g1221%_))
                                        '"shared")))
                              (let _%loop1228%_ ((_%name1230%_
                                                  (if _%one?1223%_
                                                      _%base1225%_
                                                      '"shared-1"))
                                                 (_%n1231%_ '1))
                                (if (let ()
                                      (declare (not safe))
                                      (hash-get _%taken1219%_ _%name1230%_))
                                    (let ((__tmp2376
                                           (##string-append
                                            _%base1225%_
                                            '"-"
                                            (##number->string
                                             (+ _%n1231%_ '1))))
                                          (__tmp2375 (+ _%n1231%_ '1)))
                                      (declare (not safe))
                                      (_%loop1228%_ __tmp2376 __tmp2375))
                                    (begin
                                      (let ()
                                        (declare (not safe))
                                        (hash-put!
                                         _%taken1219%_
                                         _%name1230%_
                                         '#t))
                                      (for-each
                                       (lambda (_%$%g12321234%_)
                                         (let ()
                                           (declare (not safe))
                                           (hash-put!
                                            _%unit984%_
                                            _%$%g12321234%_
                                            _%name1230%_)))
                                       (cdr _%g1221%_)))))))
                          (gerbil-web/link#sort
                           _%groups1161%_
                           (lambda (_%a1237%_ _%b1238%_)
                             (let ((_%x1240%_ (length (car _%a1237%_)))
                                   (_%y1241%_ (length (car _%b1238%_))))
                               (let ((_%$e1243%_ (##fx< _%x1240%_ _%y1241%_)))
                                 (if _%$e1243%_
                                     _%$e1243%_
                                     (if (##fx= _%x1240%_ _%y1241%_)
                                         (gerbil-web/link#list<?
                                          (car _%a1237%_)
                                          (car _%b1238%_))
                                         '#f)))))))
                         (set! _%root-files985%_
                               (map (lambda (_%e1246%_)
                                      (cons (car _%e1246%_)
                                            (gerbil-web/link#set-of
                                             (map (lambda (_%$%g12471249%_)
                                                    (let ()
                                                      (declare (not safe))
                                                      (hash-get
                                                       _%unit984%_
                                                       _%$%g12471249%_)))
                                                  (cdr _%e1246%_)))))
                                    _%needs1155%_))))))
                  (_g2377_ (let ((_g2378_ (if (and _%files?948%_
                                                   (null? _%errors967%_))
                                              (let ()
                                                (declare (not safe))
                                                (_%assign!986%_))
                                              '#!void)))
                             #!void
                             _g2378_))
                  (_%out987%_ (open-output-string))
                  (_%line988%_
                   (lambda _%l1144%_
                     (for-each
                      (lambda (_%$%g11451147%_)
                        (write-string _%$%g11451147%_ _%out987%_))
                      _%l1144%_)
                     (write-char '#\newline _%out987%_)))
                  (_%imports989%_ '())
                  (_%import-count990%_ '0)
                  (_%descriptors991%_
                   (lambda (_%module1137%_)
                     (map (lambda (_%code1139%_)
                            (let ((_%mark1141%_
                                   (gerbil-web/link#json-read
                                    (substring
                                     _%code1139%_
                                     '19
                                     (let ((_g2288_ (string-length
                                                     _%code1139%_))
                                           (_g2289_ '13))
                                       (let ((_g2290_ (##fx-? _g2288_
                                                              _g2289_)))
                                         (if _g2290_
                                             _g2290_
                                             (- _g2288_ _g2289_))))))))
                              (cons _%code1139%_
                                    (cons (cdr (assoc '"from" _%mark1141%_))
                                          (cons (cdr (assoc '"names"
                                                            _%mark1141%_))
                                                '())))))
                          (gerbil-web/link#unique
                           (map gerbil-web/link#unescaped
                                (##apply append
                                         (map gerbil-web/link#descriptor-texts
                                              (let ()
                                                (declare (not safe))
                                                (_%texts970%_
                                                 _%module1137%_)))))))))
                  (_%emit-module992%_
                   (lambda (_%module1048%_ _%late?1049%_)
                     (let* ((_%found1051%_
                             (let ()
                               (declare (not safe))
                               (_%parts969%_ _%module1048%_)))
                            (_%found-targets1053%_
                             (let ()
                               (declare (not safe))
                               (_%targets973%_ _%module1048%_)))
                            (_%replacements1121%_
                             (let ((_%t1055%_ '()))
                               (for-each
                                (lambda (_%e1057%_)
                                  (let ((_%path1059%_ (car _%e1057%_))
                                        (_%new1060%_
                                         (string-append
                                          '"\"gerbil:"
                                          (cdr _%e1057%_)
                                          '"\"")))
                                    (set! _%t1055%_
                                          (append _%t1055%_
                                                  (list (cons (string-append
                                                               '"import(\""
                                                               _%path1059%_
                                                               '"\")")
                                                              (##string-append
                                                               '"import("
                                                               _%new1060%_
                                                               '")"))
                                                        (cons (string-append
                                                               '"import('"
                                                               _%path1059%_
                                                               '"')")
                                                              (##string-append
                                                               '"import("
                                                               _%new1060%_
                                                               '")")))))))
                                _%found-targets1053%_)
                               (for-each
                                (lambda (_%d1062%_)
                                  (let* ((_%$%d10631074%_ _%d1062%_)
                                         (_%$%E10651077%_
                                          (lambda ()
                                            (let ()
                                              (declare (not safe))
                                              (error '"No clause matching"
                                                     _%$%d10631074%_
                                                     '([code from names])))
                                            '#!void))
                                         (_%$%K10661093%_
                                          (lambda (_%names1080%_
                                                   _%from1081%_
                                                   _%code1082%_)
                                            (set! _%imports989%_
                                                  (cons (vector _%module1048%_
                                                                _%from1081%_
                                                                _%names1080%_
                                                                (if _%late?1049%_
;;<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
                            (let ()
                              (declare (not safe))
                              (hash-get _%unit984%_ _%module1048%_))
                            '#f)
                        '#f)
                _%imports989%_))
;;>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
                                            (let ((_%new1091%_
                                                   (if _%locate952%_
                                                       (let ((_%name1084%_
                                                              (##string-append
                                                               '"i"
                                                               (##number->string
                                                                _%import-count990%_))))
                                                         (set! _%import-count990%_
                                                               (+ _%import-count990%_
;;<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
                          '1))
                 (gerbil-web/link#static-import
                  _%name1084%_
                  (if (or (gerbil-web/link#begins? _%from1081%_ '"./")
                          (gerbil-web/link#begins? _%from1081%_ '"../"))
                      (_%locate952%_ _%module1048%_ _%from1081%_)
                      _%from1081%_)
                  _%names1080%_))
               (let ((_%call1089%_
                      (##string-append
                       '"globalThis.tower$imports("
                       (gerbil-web/link#no-at
                        (gerbil-web/link#json-string _%module1048%_))
                       '", "
                       (gerbil-web/link#no-at
                        (gerbil-web/link#json-string _%from1081%_))
                       '")")))
                 (##string-append
                  '"() => "
                  (if (equal? _%names1080%_ '"*")
                      (##string-append '"({ \"*\": " _%call1089%_ '" })")
                      _%call1089%_))))))
;;>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
                                              (set! _%t1055%_
                                                    (append _%t1055%_
                                                            (list (cons _%code1082%_
;;<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
                                _%new1091%_))))))))
;;>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
                                    (if (pair? _%$%d10631074%_)
                                        (let ((_%$%hd10671096%_
                                               (##car _%$%d10631074%_))
                                              (_%$%tl10681098%_
                                               (##cdr _%$%d10631074%_)))
                                          (let ((_%code1101%_
                                                 _%$%hd10671096%_))
                                            (if (pair? _%$%tl10681098%_)
                                                (let ((_%$%hd10691103%_
                                                       (##car _%$%tl10681098%_))
                                                      (_%$%tl10701105%_
                                                       (##cdr _%$%tl10681098%_)))
                                                  (let ((_%from1108%_
                                                         _%$%hd10691103%_))
                                                    (if (pair? _%$%tl10701105%_)
                                                        (let ((_%$%hd10711110%_
                                                               (##car _%$%tl10701105%_))
                                                              (_%$%tl10721112%_
                                                               (##cdr _%$%tl10701105%_)))
                                                          (let ((_%names1115%_
;;<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
                         _%$%hd10711110%_))
                    (if (null? _%$%tl10721112%_)
                        (let ()
                          (declare (not safe))
                          (_%$%K10661093%_
                           _%names1115%_
                           _%from1108%_
                           _%code1101%_))
                        (let () (declare (not safe)) (_%$%E10651077%_)))))
                (let () (declare (not safe)) (_%$%E10651077%_)))))
;;>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
                                                (let ()
                                                  (declare (not safe))
                                                  (_%$%E10651077%_)))))
                                        (let ()
                                          (declare (not safe))
                                          (_%$%E10651077%_)))))
                                (let ()
                                  (declare (not safe))
                                  (_%descriptors991%_ _%module1048%_)))
                               (for-each
                                (lambda (_%path1117%_)
                                  (set! _%imports989%_
                                        (cons (vector _%module1048%_
                                                      _%path1117%_
                                                      '"*"
                                                      (if _%late?1049%_
                                                          (let ()
                                                            (declare
                                                              (not safe))
                                                            (hash-get
                                                             _%unit984%_
                                                             _%module1048%_))
                                                          '#f)
                                                      '#t)
                                              _%imports989%_))
                                  (let ((_%new1119%_
                                         (##string-append
                                          '"import(\"gerbil:file/"
                                          (gerbil-web/link#no-at
                                           _%module1048%_)
                                          '"|"
                                          (gerbil-web/link#no-at _%path1117%_)
                                          '"\")")))
                                    (set! _%t1055%_
                                          (append _%t1055%_
                                                  (list (cons (string-append
                                                               '"import(\""
                                                               _%path1117%_
                                                               '"\")")
                                                              _%new1119%_)
                                                        (cons (string-append
                                                               '"import('"
                                                               _%path1117%_
                                                               '"')")
                                                              _%new1119%_))))))
                                (let ()
                                  (declare (not safe))
                                  (_%file-imports975%_ _%module1048%_)))
                               (let ()
                                 (declare (not safe))
                                 (_%unique-keys993%_ _%t1055%_)))))
                       (if (if _%late?1049%_ '#f (null? _%replacements1121%_))
                           (for-each _%include-module995%_ (car _%found1051%_))
                           (let ()
                             (let ((__tmp2383
                                    (gerbil-web/link#quoted _%module1048%_))
                                   (__tmp2382
                                    (if (and _%late?1049%_
                                             (let ()
                                               (declare (not safe))
                                               (hash-get
                                                _%unit984%_
                                                _%module1048%_)))
                                        (gerbil-web/link#quoted _%module1048%_)
                                        (if _%late?1049%_ '"#t" '"#f")))
                                   (__tmp2381
                                    (gerbil-web/link#join
                                     (map gerbil-web/link#quoted
                                          (filter (lambda (_%$%g11281130%_)
                                                    (let ()
                                                      (declare (not safe))
                                                      (hash-get
                                                       _%late982%_
                                                       _%$%g11281130%_)))
                                                  (cdr _%found1051%_)))
                                     '" "))
                                   (__tmp2380
                                    (gerbil-web/link#join
                                     (map (lambda (_%r1133%_)
                                            (##string-append
                                             '"("
                                             (gerbil-web/link#quoted
                                              (car _%r1133%_))
                                             '" "
                                             (gerbil-web/link#quoted
                                              (cdr _%r1133%_))
                                             '")"))
                                          _%replacements1121%_)
                                     '" ")))
                               (declare (not safe))
                               (_%line988%_
                                '"(%gambit-module "
                                __tmp2383
                                '" "
                                __tmp2382
                                '" ("
                                __tmp2381
                                '")"
                                '" ("
                                __tmp2380
                                '")"))
                             (for-each
                              (lambda (_%id1135%_)
                                (let ((__tmp2384
                                       (##structure-ref
                                        (let ()
                                          (declare (not safe))
                                          (_%lookup964%_ _%id1135%_))
                                        '1
                                        gerbil-web/link#unit-text::t
                                        '#f)))
                                  (declare (not safe))
                                  (_%line988%_ __tmp2384)))
                              (car _%found1051%_))
                             (let ()
                               (declare (not safe))
                               (_%line988%_ '")")))))))
                  (_%unique-keys993%_
                   (lambda (_%l1037%_)
                     (let _%loop1039%_ ((_%l1041%_ _%l1037%_)
                                        (_%done1042%_ '()))
                       (if (null? _%l1041%_)
                           _%done1042%_
                           (let ((_%old1044%_
                                  (assoc (caar _%l1041%_) _%done1042%_)))
                             (let ((__tmp2386 (cdr _%l1041%_))
                                   (__tmp2385
                                    (if _%old1044%_
                                        (map (lambda (_%e1046%_)
                                               (if (eq? _%e1046%_ _%old1044%_)
                                                   (car _%l1041%_)
                                                   _%e1046%_))
                                             _%done1042%_)
                                        (append _%done1042%_
                                                (list (car _%l1041%_))))))
                               (declare (not safe))
                               (_%loop1039%_ __tmp2386 __tmp2385)))))))
                  (_%includes994%_ '())
                  (_%include-module995%_
                   (lambda (_%id1025%_)
                     (let* ((_%u1027%_
                             (let ()
                               (declare (not safe))
                               (_%lookup964%_ _%id1025%_)))
                            (_%file1034%_
                             (let ((_%$e1029%_
                                    (##structure-ref
                                     _%u1027%_
                                     '2
                                     gerbil-web/link#unit-text::t
                                     '#f)))
                               (if _%$e1029%_
                                   _%$e1029%_
                                   (let ((_%name1032%_
                                          (string-append
                                           '"modules/"
                                           _%id1025%_
                                           '".scm")))
                                     (set! _%includes994%_
                                           (cons (cons _%name1032%_ _%id1025%_)
                                                 _%includes994%_))
                                     _%name1032%_))))
                            (__tmp2387 (gerbil-web/link#quoted _%file1034%_)))
                       (declare (not safe))
                       (_%line988%_ '"(include " __tmp2387 '")")))))
          (begin
            (if (null? _%errors967%_)
                (begin
                  (for-each _%include-module995%_ _%runtime-units978%_)
                  (if (let ((__tmp2389
                             (lambda (_%m997%_)
                               (or (pair? (let ()
                                            (declare (not safe))
                                            (_%targets973%_ _%m997%_)))
                                   (pair? (let ()
                                            (declare (not safe))
                                            (_%descriptors991%_ _%m997%_)))
                                   (pair? (let ()
                                            (declare (not safe))
                                            (_%file-imports975%_ _%m997%_))))))
                            (__tmp2388 (append _%start979%_ _%deferred980%_)))
                        (declare (not safe))
                        (ormap__0 __tmp2389 __tmp2388))
                      (let ()
                        (declare (not safe))
                        (_%line988%_ '"(include \"gambit-modules.scm\")"))
                      '#!void)
                  (if _%imports-something?983%_
                      (begin
                        (let ()
                          (declare (not safe))
                          (_%line988%_
                           '"(##inline-host-statement \"globalThis.tower$text.modules = @scm2host@(@1@);\" %gambit-run-module!)"))
                        (let ((__tmp2390
                               (gerbil-web/link#join
                                (map gerbil-web/link#quoted _%start979%_)
                                '" ")))
                          (declare (not safe))
                          (_%line988%_
                           '"(%gambit-modules-run! '("
                           __tmp2390
                           '"))")))
                      '#!void)
                  (if (pair? _%std-roots944%_)
                      (begin
                        (let ((__tmp2391
                               (gerbil-web/link#join
                                (map gerbil-web/link#quoted
                                     (remove (lambda (_%$%g10041006%_)
                                               (gerbil-web/link#begins?
                                                _%$%g10041006%_
                                                '"gerbil/"))
                                             _%start979%_))
                                '" ")))
                          (declare (not safe))
                          (_%line988%_
                           '"(gerbil-runtime-init! '("
                           __tmp2391
                           '" \"gerbil/runtime\"))"))
                        (if (and _%files?948%_ _%imports-something?983%_)
                            '#!void
                            (let ()
                              (declare (not safe))
                              (_%line988%_
                               '"(set-fetch-library-module! (lambda (name expander?) (error \"module not found\" name)))"))))
                      '#!void)
                  (if (and _%files?948%_ _%imports-something?983%_)
                      (begin
                        (let ()
                          (declare (not safe))
                          (_%line988%_
                           '"(set! %gambit-load-file (lambda (name) (%gambit-wasm-load-file (string->utf8 name))))"))
                        (for-each
                         (lambda (_%e1009%_)
                           (let ((__tmp2393
                                  (gerbil-web/link#quoted (car _%e1009%_)))
                                 (__tmp2392
                                  (gerbil-web/link#join
                                   (map gerbil-web/link#quoted (cdr _%e1009%_))
                                   '" ")))
                             (declare (not safe))
                             (_%line988%_
                              '"(%gambit-files! "
                              __tmp2393
                              '" '("
                              __tmp2392
                              '"))")))
                         _%root-files985%_))
                      '#!void)
                  (for-each
                   (lambda (_%$%g10101012%_)
                     (let ()
                       (declare (not safe))
                       (_%emit-module992%_ _%$%g10101012%_ '#t)))
                   _%deferred980%_)
                  (for-each
                   (lambda (_%$%g10141016%_)
                     (let ()
                       (declare (not safe))
                       (_%emit-module992%_ _%$%g10141016%_ '#f)))
                   _%start979%_))
                '#!void)
            (cons (cons '"program"
                        (if (null? _%errors967%_)
                            (get-output-string _%out987%_)
                            '#f))
                  (cons (cons '"files"
                              (if _%files?948%_
                                  (if (null? _%errors967%_)
                                      (let ((_%names1019%_
                                             (gerbil-web/link#set-of
                                              (let ()
                                                (declare (not safe))
                                                (hash-values _%unit984%_)))))
                                        (##string-append
                                         (gerbil-web/link#join
                                          (map (lambda (_%n1021%_)
                                                 (string-append
                                                  '"file "
                                                  _%n1021%_
                                                  '"\n"))
                                               _%names1019%_)
                                          '"")
                                         (gerbil-web/link#join
                                          (map (lambda (_%m1023%_)
                                                 (string-append
                                                  '"unit "
                                                  _%m1023%_
                                                  '" "
                                                  (let ()
                                                    (declare (not safe))
                                                    (hash-get
                                                     _%unit984%_
                                                     _%m1023%_))
                                                  '"\n"))
                                               (gerbil-web/link#sort
                                                (let ()
                                                  (declare (not safe))
                                                  (hash-keys _%unit984%_))
                                                string<?))
                                          '"")))
                                      '#f)
                                  '#f))
                        (cons (cons '"manifest" _%root-files985%_)
                              (cons (cons '"imports" (reverse _%imports989%_))
                                    (cons (cons '"includes"
                                                (reverse _%includes994%_))
                                          (cons (cons '"warnings"
                                                      (reverse _%warnings966%_))
                                                (cons (cons '"errors"
                                                            (reverse _%errors967%_))
                                                      '()))))))))))))
  (define gerbil-web/link#link-program__@
    (lambda (_%@@keywords1423%_ . _%args1424%_)
      (##apply gerbil-web/link#link-program__%
               _%@@keywords1423%_
               (let ()
                 (declare (not safe))
                 (symbolic-table-ref
                  _%@@keywords1423%_
                  'modules:
                  absent-value))
               (let ()
                 (declare (not safe))
                 (symbolic-table-ref _%@@keywords1423%_ 'roots: absent-value))
               (let ()
                 (declare (not safe))
                 (symbolic-table-ref
                  _%@@keywords1423%_
                  'std-roots:
                  absent-value))
               (let ()
                 (declare (not safe))
                 (symbolic-table-ref
                  _%@@keywords1423%_
                  'runtime:
                  absent-value))
               (let ()
                 (declare (not safe))
                 (symbolic-table-ref _%@@keywords1423%_ 'files?: absent-value))
               (let ()
                 (declare (not safe))
                 (symbolic-table-ref _%@@keywords1423%_ 'merge: absent-value))
               (let ()
                 (declare (not safe))
                 (symbolic-table-ref _%@@keywords1423%_ 'locate: absent-value))
               _%args1424%_)))
  (define gerbil-web/link#link-program
    (lambda _%$%args9291430%_
      (##apply keyword-dispatch
               '#(roots:
                  #f
                  #f
                  #f
                  #f
                  locate:
                  modules:
                  files?:
                  std-roots:
                  #f
                  #f
                  #f
                  #f
                  #f
                  #f
                  runtime:
                  #f
                  merge:
                  #f
                  #f
                  #f
                  #f)
               gerbil-web/link#link-program__@
               _%$%args9291430%_)))
  (define gerbil-web/link#file-base
    (lambda (_%id906%_)
      (let ((_%out908%_ (open-output-string)))
        (let _%loop910%_ ((_%l912%_
                           (##string->list (string-downcase _%id906%_)))
                          (_%dash?913%_ '#f)
                          (_%any?914%_ '#f))
          (if (null? _%l912%_)
              (get-output-string _%out908%_)
              (let ((_%c916%_ (car _%l912%_)))
                (if (or (char<=? '#\a _%c916%_ '#\z)
                        (char<=? '#\0 _%c916%_ '#\9))
                    (begin
                      (if (and _%dash?913%_ _%any?914%_)
                          (write-char '#\- _%out908%_)
                          '#!void)
                      (write-char _%c916%_ _%out908%_)
                      (let ((__tmp2394 (cdr _%l912%_)))
                        (declare (not safe))
                        (_%loop910%_ __tmp2394 '#f '#t)))
                    (let ((__tmp2395 (cdr _%l912%_)))
                      (declare (not safe))
                      (_%loop910%_ __tmp2395 '#t _%any?914%_)))))))))
  (define gerbil-web/link#link->json
    (lambda (_%result841%_)
      (letrec ((_%get843%_
                (lambda (_%k904%_) (cdr (assoc _%k904%_ _%result841%_))))
               (_%str844%_
                (lambda (_%x902%_)
                  (if _%x902%_
                      (gerbil-web/link#json-string _%x902%_)
                      '"null")))
               (_%arr845%_
                (lambda (_%l900%_)
                  (##string-append
                   '"["
                   (gerbil-web/link#join _%l900%_ '",")
                   '"]")))
               (_%message846%_
                (lambda (_%m854%_)
                  (let* ((_%$%m855866%_ _%m854%_)
                         (_%$%E857869%_
                          (lambda ()
                            (let ()
                              (declare (not safe))
                              (error '"No clause matching"
                                     _%$%m855866%_
                                     '([module importer text])))
                            '#!void))
                         (_%$%K858876%_
                          (lambda (_%text872%_ _%importer873%_ _%module874%_)
                            (##string-append
                             '"{\"module\":"
                             (let ()
                               (declare (not safe))
                               (_%str844%_ _%module874%_))
                             '",\"importer\":"
                             (let ()
                               (declare (not safe))
                               (_%str844%_ _%importer873%_))
                             '",\"message\":"
                             (let ()
                               (declare (not safe))
                               (_%str844%_ _%text872%_))
                             '"}"))))
                    (if (pair? _%$%m855866%_)
                        (let ((_%$%hd859879%_ (##car _%$%m855866%_))
                              (_%$%tl860881%_ (##cdr _%$%m855866%_)))
                          (let ((_%module884%_ _%$%hd859879%_))
                            (if (pair? _%$%tl860881%_)
                                (let ((_%$%hd861886%_ (##car _%$%tl860881%_))
                                      (_%$%tl862888%_ (##cdr _%$%tl860881%_)))
                                  (let ((_%importer891%_ _%$%hd861886%_))
                                    (if (pair? _%$%tl862888%_)
                                        (let ((_%$%hd863893%_
                                               (##car _%$%tl862888%_))
                                              (_%$%tl864895%_
                                               (##cdr _%$%tl862888%_)))
                                          (let ((_%text898%_ _%$%hd863893%_))
                                            (if (null? _%$%tl864895%_)
                                                (let ()
                                                  (declare (not safe))
                                                  (_%$%K858876%_
                                                   _%text898%_
                                                   _%importer891%_
                                                   _%module884%_))
                                                (let ()
                                                  (declare (not safe))
                                                  (_%$%E857869%_)))))
                                        (let ()
                                          (declare (not safe))
                                          (_%$%E857869%_)))))
                                (let ()
                                  (declare (not safe))
                                  (_%$%E857869%_)))))
                        (let () (declare (not safe)) (_%$%E857869%_)))))))
        (##string-append
         '"{\"program\":"
         (let ((__tmp2396
                (let () (declare (not safe)) (_%get843%_ '"program"))))
           (declare (not safe))
           (_%str844%_ __tmp2396))
         '",\"files\":"
         (let ((__tmp2397 (let () (declare (not safe)) (_%get843%_ '"files"))))
           (declare (not safe))
           (_%str844%_ __tmp2397))
         '",\"manifest\":"
         (let ((__tmp2398
                (gerbil-web/link#manifest->json
                 (let () (declare (not safe)) (_%get843%_ '"manifest")))))
           (declare (not safe))
           (_%str844%_ __tmp2398))
         '",\"imports\":"
         (let ((__tmp2399
                (map (lambda (_%v848%_)
                       (##string-append
                        '"{\"module\":"
                        (let ((__tmp2400 (vector-ref _%v848%_ '0)))
                          (declare (not safe))
                          (_%str844%_ __tmp2400))
                        '",\"from\":"
                        (let ((__tmp2401 (vector-ref _%v848%_ '1)))
                          (declare (not safe))
                          (_%str844%_ __tmp2401))
                        '",\"names\":"
                        (let ((_%n850%_ (vector-ref _%v848%_ '2)))
                          (if (equal? _%n850%_ '"*")
                              '"\"*\""
                              (let ((__tmp2402 (map _%str844%_ _%n850%_)))
                                (declare (not safe))
                                (_%arr845%_ __tmp2402))))
                        '",\"file\":"
                        (let ((__tmp2403 (vector-ref _%v848%_ '3)))
                          (declare (not safe))
                          (_%str844%_ __tmp2403))
                        '",\"dynamic\":"
                        (if (vector-ref _%v848%_ '4) '"true" '"false")
                        '"}"))
                     (let () (declare (not safe)) (_%get843%_ '"imports")))))
           (declare (not safe))
           (_%arr845%_ __tmp2399))
         '",\"includes\":"
         (let ((__tmp2404
                (map (lambda (_%e852%_)
                       (##string-append
                        '"{\"name\":"
                        (let ((__tmp2405 (car _%e852%_)))
                          (declare (not safe))
                          (_%str844%_ __tmp2405))
                        '",\"module\":"
                        (let ((__tmp2406 (cdr _%e852%_)))
                          (declare (not safe))
                          (_%str844%_ __tmp2406))
                        '"}"))
                     (let () (declare (not safe)) (_%get843%_ '"includes")))))
           (declare (not safe))
           (_%arr845%_ __tmp2404))
         '",\"warnings\":"
         (let ((__tmp2407
                (map _%message846%_
                     (let () (declare (not safe)) (_%get843%_ '"warnings")))))
           (declare (not safe))
           (_%arr845%_ __tmp2407))
         '",\"errors\":"
         (let ((__tmp2408
                (map _%message846%_
                     (let () (declare (not safe)) (_%get843%_ '"errors")))))
           (declare (not safe))
           (_%arr845%_ __tmp2408))
         '"}")))))
