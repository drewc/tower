;;; The link step of a Gerbil web app for Tower: from the modules that gxc made for the target js, the program's Scheme text, the list of its
;;; files for `tower --files' and the manifest. No folders are read and no programs run here: the caller gives and takes data. It does what
;;; ../modules.py does and writes the same bytes (test.sh). README.md says what goes in and out.
(export link-program link->json manifest->json runtime-modules)

;; Gerbil's runtime, in the order in which it must run
(def runtime-modules
  (map (cut string-append "gerbil/runtime/" <> "~0")
       '("gambit" "util" "table" "control" "system" "c3" "mop" "mop-system-classes" "error" "interface" "hash" "thread" "readtable" "repl" "loader" "init")))

;; ---- strings

(def (string-find s pattern from)        ; where pattern begins at or after from, or #f
  (let ((n (string-length s)) (k (string-length pattern)) (first (string-ref pattern 0)))
    (let loop ((i from))
      (and (<= (+ i k) n)
           (if (and (char=? (string-ref s i) first) (at? s i pattern)) i (loop (+ i 1)))))))
(def (at? s i pattern)
  (let ((k (string-length pattern)))
    (and (<= (+ i k) (string-length s))
         (let loop ((j 0)) (or (= j k) (and (char=? (string-ref s (+ i j)) (string-ref pattern j)) (loop (+ j 1))))))))
(def (begins? s prefix) (at? s 0 prefix))
(def (ends? s suffix) (and (>= (string-length s) (string-length suffix)) (at? s (- (string-length s) (string-length suffix)) suffix)))
(def (join parts between)
  (if (null? parts) "" (apply string-append (car parts) (map (cut string-append between <>) (cdr parts)))))
(def (split s c)
  (let loop ((i (- (string-length s) 1)) (end (string-length s)) (parts []))
    (cond ((< i 0) (cons (substring s 0 end) parts))
          ((char=? (string-ref s i) c) (loop (- i 1) i (cons (substring s (+ i 1) end) parts)))
          (else (loop (- i 1) end parts)))))
;; merge sort, stable (the std library's is not needed for this)
(def (sort l before?)
  (def (merged a b)
    (cond ((null? a) b) ((null? b) a)
          ((before? (car b) (car a)) (cons (car b) (merged a (cdr b))))
          (else (cons (car a) (merged (cdr a) b)))))
  (let loop ((l l) (n (length l)))
    (if (< n 2) (if (= n 0) [] [(car l)])
        (let (half (quotient n 2))
          (merged (loop l half) (loop (list-tail l half) (- n half)))))))
(def (unique l)                          ; without the later ones that are equal
  (let (seen (make-hash-table))
    (filter (lambda (x) (and (not (hash-get seen x)) (begin (hash-put! seen x #t) #t))) l)))

;; ---- module ids as paths

(def (directory-of id) (join (reverse (cdr (reverse (split id #\/)))) "/"))
(def (name-of id) (car (reverse (split id #\/))))
(def (normal path)                       ; as posixpath.normpath does, for relative ones
  (let loop ((l (split path #\/)) (done []))
    (cond ((null? l) (if (null? done) "." (join (reverse done) "/")))
          ((member (car l) '("" ".")) (loop (cdr l) done))
          ((and (equal? (car l) "..") (pair? done) (not (equal? (car done) ".."))) (loop (cdr l) (cdr done)))
          (else (loop (cdr l) (cons (car l) done))))))

;; ---- what the code of a module says

;; the modules of (load-module "x"), where the text begins with one
(def (loads text)
  (let (start (string-find (if (> (string-length text) 200) (substring text 0 200) text) "(load-module " 0))
    (if (not start) []
        (let loop ((from 0) (found []))
          (let (i (string-find text "(load-module \"" from))
            (if (not i) (reverse found)
                (let* ((begin-at (+ i 14)) (end (string-find text "\")" begin-at)))
                  (loop end (cons (substring text begin-at end) found)))))))))

;; the relative paths that import() in the module's JavaScript means: import(\"./x.ss\") as gxc writes it, or import('./x.ss'), of modules and of files
(def (js-imports text)
  (def (quote-at i) (cond ((at? text i "\\\"") 2) ((at? text i "'") 1) (else #f)))
  (let loop ((from 0) (found []))
    (let (i (string-find text "import(" from))
      (if (not i) (reverse found)
          (let* ((q (quote-at (+ i 7))) (start (and q (+ i 7 q))))
            (if (not (and start (or (at? text start "./") (at? text start "../"))))
              (loop (+ i 1) found)
              (let path ((j start))
                (cond ((>= j (string-length text)) (reverse found))
                      ((memv (string-ref text j) '(#\" #\' #\\))
                       (let (c (quote-at j))
                         (if (and c (at? text (+ j c) ")"))
                           (let (p (substring text start j))
                             (loop (+ j c 1) (cons p found)))
                           (loop (+ i 1) found))))
                      (else (path (+ j 1)))))))))))

;; the descriptors of import-js: the text of each function, as it is between the quotes of its Scheme string
(def (descriptor-texts text)
  (let loop ((from 0) (found []))
    (let (i (string-find text "\"/*gerbil-import-js " from))
      (if (not i) (reverse found)
          (let scan ((j (+ i 1)))
            (cond ((>= j (string-length text)) (reverse found))
                  ((char=? (string-ref text j) #\\) (scan (+ j 2)))
                  ((char=? (string-ref text j) #\") (loop (+ j 1) (cons (substring text (+ i 1) j) found)))
                  (else (scan (+ j 1)))))))))
(def (unescaped s)                       ; \x stands for x
  (let ((out (open-output-string)) (n (string-length s)))
    (let loop ((i 0))
      (when (< i n)
        (if (and (char=? (string-ref s i) #\\) (< (+ i 1) n) (not (char=? (string-ref s (+ i 1)) #\newline)))
          (begin (write-char (string-ref s (+ i 1)) out) (loop (+ i 2)))
          (begin (write-char (string-ref s i) out) (loop (+ i 1))))))
    (get-output-string out)))

;; ---- JSON: what a descriptor says, and what we write, byte for byte as Python's json does

(def (json-read s)                       ; objects as alists, arrays as lists, strings; true, false and null as symbols
  (def i 0)
  (def (peek) (let skip () (if (memv (string-ref s i) '(#\space #\tab #\newline #\return #\,  #\:)) (begin (set! i (+ i 1)) (skip)) (string-ref s i))))
  (def (next!) (let (c (string-ref s i)) (set! i (+ i 1)) c))
  (def (hex) (let (n (string->number (substring s i (+ i 4)) 16)) (set! i (+ i 4)) n))
  (def (str)
    (next!)
    (let (out (open-output-string))
      (let loop ()
        (let (c (next!))
          (cond ((char=? c #\") (get-output-string out))
                ((char=? c #\\)
                 (let (e (next!))
                   (write-char (case e
                                 ((#\n) #\newline) ((#\t) #\tab) ((#\r) #\return) ((#\b) (integer->char 8)) ((#\f) (integer->char 12))
                                 ((#\u) (let (n (hex))
                                          (if (and (>= n #xd800) (< n #xdc00) (at? s i "\\u"))
                                            (begin (set! i (+ i 2)) (integer->char (+ #x10000 (* 1024 (- n #xd800)) (- (hex) #xdc00))))
                                            (integer->char n))))
                                 (else e))
                               out)
                   (loop)))
                (else (write-char c out) (loop)))))))
  (def (value)
    (case (peek)
      ((#\") (str))
      ((#\{) (next!) (let loop ((l [])) (if (char=? (peek) #\}) (begin (next!) (reverse l))
                                             (let* ((k (str)) (p (peek)) (v (value))) (loop (cons (cons k v) l))))))
      ((#\[) (next!) (let loop ((l [])) (if (char=? (peek) #\]) (begin (next!) (reverse l)) (loop (cons (value) l)))))
      (else (let loop ((start i))
              (if (and (< i (string-length s)) (char-alphabetic? (string-ref s i))) (begin (set! i (+ i 1)) (loop start))
                  (string->symbol (substring s start i)))))))
  (value))

(def (json-string s)                     ; as json.dumps: ASCII only
  (let (out (open-output-string))
    (def (u n)
      (write-string "\\u" out)
      (let (h (number->string n 16))
        (write-string (make-string (- 4 (string-length h)) #\0) out)
        (write-string h out)))
    (write-char #\" out)
    (string-for-each
     (lambda (c)
       (let (n (char->integer c))
         (cond ((memv c '(#\" #\\)) (write-char #\\ out) (write-char c out))
               ((= n 10) (write-string "\\n" out))
               ((= n 13) (write-string "\\r" out))
               ((= n 9) (write-string "\\t" out))
               ((= n 8) (write-string "\\b" out))
               ((= n 12) (write-string "\\f" out))
               ((< 31 n 127) (write-char c out))
               ((< n #x10000) (u n))
               (else (let (m (- n #x10000)) (u (+ #xd800 (quotient m 1024))) (u (+ #xdc00 (remainder m 1024))))))))
     s)
    (write-char #\" out)
    (get-output-string out)))

;; {"modules": {id: [name ...]}} as json.dump with indent=1
(def (manifest->json manifest)
  (def (block open close items depth)
    (if (null? items) (string-append open close)
        (string-append open "\n" (join (map (cut string-append (make-string (+ depth 1) #\space) <>) items) ",\n")
                       "\n" (make-string depth #\space) close)))
  (block "{" "}"
         [(string-append "\"modules\": "
                         (block "{" "}" (map (lambda (e) (string-append (json-string (car e)) ": " (block "[" "]" (map json-string (cdr e)) 2))) manifest) 1))]
         0))

;; ---- the descriptors of import-js in the program

(def (comment-safe s) (let (j (json-string s)) (let loop ((i 0) (out ""))
                                                  (let (k (string-find j "*/" i))
                                                    (if k (loop (+ k 2) (string-append out (substring j i k) "*\\/"))
                                                        (string-append out (substring j i (string-length j))))))))

;; as modules.py writes it, for tower's own import-js: the declaration in a comment, and the function that returns the bindings
(def (static-import name path names)
  (let* ((all? (equal? names "*"))
         (each (if all? []
                   (let loop ((l names) (i 0))
                     (if (null? l) [] (cons (cons (comment-safe (car l)) (string-append name "_" (number->string i))) (loop (cdr l) (+ i 1)))))))
         (declaration (cond (all? (string-append "import * as " name "_ns from " (comment-safe path) ";"))
                            ((pair? each) (string-append "import { " (join (map (lambda (e) (string-append (car e) " as " (cdr e))) each) ", ")
                                                         " } from " (comment-safe path) ";"))
                            (else (string-append "import " (comment-safe path) ";"))))
         (bindings (if all? (string-append "\"*\": " name "_ns")
                       (join (map (lambda (e) (string-append "[" (car e) "]: " (cdr e))) each) ", "))))
    (string-append "/*tower-import\n" declaration "\nexport const " name " = () => ({ " bindings " });\n*/ tower$imported." name)))

;; a JSON string without `@', which a JavaScript text of gxc reads in pairs
(def (no-at s) (join (split s #\@) "\\u0040"))

(def (quoted s)                          ; a Scheme string
  (let (out (open-output-string))
    (write-char #\" out)
    (string-for-each (lambda (c) (when (memv c '(#\" #\\)) (write-char #\\ out)) (write-char c out)) s)
    (write-char #\" out)
    (get-output-string out)))

;; ---- sets of strings, as sorted lists

(def (set-of l) (sort (unique l) string<?))
(def (set-union a b) (set-of (append a b)))
(def (set-difference-size a b)           ; how many are in one of the two only
  (+ (length (filter (lambda (x) (not (member x b))) a)) (length (filter (lambda (x) (not (member x a))) b))))
(def (list<? a b)
  (cond ((null? b) #f)
        ((null? a) #t)
        ((string<? (car a) (car b)) #t)
        ((string<? (car b) (car a)) #f)
        (else (list<? (cdr a) (cdr b)))))

;; ---- linking

(defstruct unit-text (text file))        ; a module's Scheme, and its file's name or #f

;; modules: a table, or a procedure, from a module's path as gxc gives it ("app/main", "std/js~0") to its Scheme text, or (text . file), or #f.
;; roots: the modules that the app starts with. std-roots: of std, what starts too, ("std/js") when std is linked here. runtime: see above.
;; files?: put what only imports need into files of their own; merge: the smallest size of a file that several imports share.
;; locate: (module path) -> the path to write for an import-js, for tower's own import-js as modules.py does; #f: see `imports' of the result.
;; A module given as text alone is included too, under the name modules/id.scm, and ("includes" . ((name . id) ...)) says which: the caller gives
;; tower those files. Never is such a text put into the program as it is: what it declares would hold for all that follows.
;; The result is an alist: ("program" . text) ("files" . text or #f) ("manifest" . ((id file ...) ...)) ("imports" . (#(module from names file dynamic?) ...), file #f: the first one)
;; ("warnings" . ...) ("errors" . ...), a warning or error as (module importer message), importer #f for a root.
(def (link-program modules: modules roots: roots std-roots: (std-roots '("std/js")) runtime: (runtime runtime-modules)
                   files?: (files? #f) merge: (merge 30000) locate: (locate #f))
  (def known (make-hash-table))          ; id -> a unit-text, or 'none
  (def (lookup id)
    (let (found (hash-get known id))
      (if found (and (not (eq? found 'none)) found)
          (let* ((given (if (procedure? modules) (modules id) (hash-get modules id)))
                 (u (cond ((string? given) (make-unit-text given #f))
                          ((pair? given) (make-unit-text (car given) (cdr given)))
                          (else #f))))
            (hash-put! known id (or u 'none))
            u))))
  (def (has? id) (and (not (and (pair? std-roots) (begins? id "gerbil/"))) (lookup id) #t))
  (def warnings [])
  (def errors [])

  ;; the parts with the code of a module, and the modules that it needs
  (def all-parts (make-hash-table))
  (def (parts module)
    (or (hash-get all-parts module)
        (let ((files []) (needs []) (seen (make-hash-table)))
          (let visit ((name module))
            (when (and (not (hash-get seen name)) (has? name))
              (hash-put! seen name #t)
              (let* ((u (lookup name)) (l (loads (unit-text-text u))))
                (when (null? l) (set! files (cons name files)))
                (for-each (lambda (other)
                            (cond ((equal? (car (split other #\~)) module) (visit other))
                                  ((and (has? other) (not (member other needs))) (set! needs (cons other needs)))))
                          l))))
          (let (result (cons (reverse files) (reverse needs)))
            (hash-put! all-parts module result)
            result))))
  (def (texts module) (map (lambda (id) (unit-text-text (lookup id))) (car (parts module))))

  ;; the module that (js-import path) in this module means
  (def (imported module path)
    (let* ((dir (directory-of module))
           (rest (substring path 0 (- (string-length path) 3)))
           (name (normal (if (equal? dir "") rest (string-append dir "/" rest)))))
      (if (and (not (has? name)) (equal? dir "") (has? (name-of name))) (name-of name) name)))

  (def all-targets (make-hash-table))    ; module -> ((path . module) ...)
  (def (targets module)
    (or (hash-get all-targets module)
        (let (l (map (lambda (path) (cons path (imported module path))) (filter (cut ends? <> ".ss") (relative-imports module))))
          (hash-put! all-targets module l)
          l)))
  (def (relative-imports module) (apply append (map js-imports (texts module))))
  ;; (js-import "./x.js") of a file that is not a module: without `locate' the option `imports' gives it, as for an import-js
  (def (file-imports module)
    (if locate [] (unique (filter (lambda (path) (not (ends? path ".ss"))) (relative-imports module)))))

  (def done (make-hash-table))
  (def (reach from)                      ; the modules that these need and they, each after what it needs, without those done
    (let (order [])
      (def (visit module)
        (unless (hash-get done module)
          (hash-put! done module #t)
          (for-each visit (cdr (parts module)))
          (set! order (cons module order))))
      (for-each (lambda (r)
                  (cond ((has? (car r)) (visit (car r)))
                        (else (set! errors (cons [(car r) (cdr r) "this module is not compiled"] errors)))))
                from)
      (reverse order)))

  (def runtime-units
    (filter identity
            (map (lambda (id) (or (and (lookup id) id)
                                  (begin (set! errors (cons [id #f "Gerbil's runtime: this module is missing"] errors)) #f)))
                 runtime)))
  (def start (reach (map (cut cons <> #f) (append std-roots roots))))
  (def deferred
    (let loop ((look start) (deferred []))
      (if (null? look) deferred
          (let (module (car look))
            (let each ((l (targets module)) (look (cdr look)) (deferred deferred))
              (cond ((null? l) (loop look deferred))
                    ((not (has? (cdar l)))
                     (set! warnings (cons [(cdar l) module "imported, but not compiled: the import fails when it runs"] warnings))
                     (each (cdr l) look deferred))
                    (else (let (more (reach (list (cons (cdar l) module))))
                            (each (cdr l) (append look more) (append deferred more)))))))))) 
  (def at-start (let (t (make-hash-table)) (for-each (cut hash-put! t <> #t) start) t))
  (def late (let (t (make-hash-table)) (for-each (cut hash-put! t <> #t) deferred) t))
  (def imports-something? (ormap (lambda (m) (pair? (targets m))) (append start deferred)))

  ;; --files: which file a module that only imports need is in, and which files an import needs
  (def unit (make-hash-table))           ; module -> file
  (def root-files [])                    ; ((imported module . files) ...)
  (def (assign!)
    (def import-roots
      (unique (apply append (map (lambda (m) (filter (lambda (o) (and (not (hash-get at-start o)) (has? o))) (map cdr (targets m))))
                                 (append start deferred)))))
    (def (closure root)
      (let ((seen (make-hash-table)) (order []))
        (let visit ((m root))
          (when (and (not (hash-get seen m)) (not (hash-get at-start m)) (has? m))
            (hash-put! seen m #t)
            (set! order (cons m order))
            (for-each visit (cdr (parts m)))))
        (reverse order)))
    (def needs (map (lambda (r) (cons r (closure r))) import-roots))
    (def users (make-hash-table))
    (for-each (lambda (e) (for-each (lambda (m) (hash-put! users m (cons (car e) (hash-ref users m [])))) (cdr e))) needs)
    ;; groups: (the imports that need them . modules), in the order in which they came
    (def groups
      (let loop ((l deferred) (groups []))
        (if (null? l) groups
            (let (u (hash-get users (car l)))
              (if (not u) (loop (cdr l) groups)
                  (let* ((key (set-of u)) (g (assoc key groups)))
                    (if g (begin (set-cdr! g (append (cdr g) (list (car l)))) (loop (cdr l) groups))
                        (loop (cdr l) (append groups (list (list key (car l))))))))))))
    (def (size g) (foldl (lambda (m n) (foldl (lambda (t n) (+ n (string-length t))) n (texts m))) 0 (cdr g)))
    (def (least l before?) (foldl (lambda (x best) (if (before? x best) x best)) (car l) (cdr l)))
    (let merge-loop ()
      (let* ((several (filter (lambda (g) (> (length (car g)) 1)) groups))
             (small (filter (lambda (g) (< (size g) merge)) several)))
        (when (and (pair? small) (>= (length several) 2))
          (let* ((g (least small (lambda (a b) (let ((x (size a)) (y (size b))) (or (< x y) (and (= x y) (list<? (car a) (car b))))))))
                 (o (least (filter (lambda (o) (not (eq? o g))) several)
                           (lambda (a b)
                             (let ((x (set-difference-size (car a) (car g))) (y (set-difference-size (car b) (car g)))
                                   (s (size a)) (t (size b)))
                               (or (< x y) (and (= x y) (or (> s t) (and (= s t) (list<? (car a) (car b))))))))))
                 (both (append (cdr g) (cdr o)))
                 (key (set-union (car g) (car o))))
            (set! groups (filter (lambda (x) (not (or (eq? x g) (eq? x o)))) groups))
            (let (there (assoc key groups))
              (set! groups (append (filter (lambda (x) (not (eq? x there))) groups)
                                   (list (cons key (append (if there (cdr there) []) both))))))
            (merge-loop)))))
    (def taken (make-hash-table))
    (for-each
     (lambda (g)
       (let* ((one? (null? (cdar g)))
              (base (if one? (file-base (caar g)) "shared")))
         (let loop ((name (if one? base "shared-1")) (n 1))
           (if (hash-get taken name) (loop (string-append base "-" (number->string (+ n 1))) (+ n 1))
               (begin (hash-put! taken name #t)
                      (for-each (cut hash-put! unit <> name) (cdr g)))))))
     (sort groups (lambda (a b) (let ((x (length (car a))) (y (length (car b)))) (or (< x y) (and (= x y) (list<? (car a) (car b))))))))
    (set! root-files (map (lambda (e) (cons (car e) (set-of (map (cut hash-get unit <>) (cdr e))))) needs)))
  (when (and files? (null? errors)) (assign!))

  ;; ---- the program's text
  (def out (open-output-string))
  (def (line . l) (for-each (cut write-string <> out) l) (write-char #\newline out))
  (def imports [])                       ; (vector module from names file dynamic?), in source order
  (def import-count 0)

  (def (descriptors module)              ; ((text of the function, path, names) ...), each text once
    (map (lambda (code)
           (let* ((mark (json-read (substring code 19 (- (string-length code) 13)))))
             [code (cdr (assoc "from" mark)) (cdr (assoc "names" mark))]))
         (unique (map unescaped (apply append (map descriptor-texts (texts module)))))))

  (def (emit-module module late?)
    (let* ((found (parts module))
           (found-targets (targets module))
           (replacements
            (let (t [])
              (for-each (lambda (e)
                          (let ((path (car e)) (new (string-append "\"gerbil:" (cdr e) "\"")))
                            (set! t (append t (list (cons (string-append "import(\"" path "\")") (string-append "import(" new ")"))
                                                    (cons (string-append "import('" path "')") (string-append "import(" new ")")))))))
                        found-targets)
              (for-each (lambda (d)
                          (with ([code from names] d)
                            (set! imports (cons (vector module from names (and late? (hash-get unit module)) #f) imports))
                            (let (new (if locate
                                        (let (name (string-append "i" (number->string import-count)))
                                          (set! import-count (+ import-count 1))
                                          (static-import name (if (or (begins? from "./") (begins? from "../")) (locate module from) from) names))
                                        ;; the option `imports' gives what import(from) would: one module may ask for it more than once, in both forms
                                        (let (call (string-append "globalThis.tower$imports(" (no-at (json-string module)) ", " (no-at (json-string from)) ")"))
                                          (string-append "() => " (if (equal? names "*") (string-append "({ \"*\": " call " })") call)))))
                              (set! t (append t (list (cons code new)))))))
                        (descriptors module))
              (for-each (lambda (path)
                          (set! imports (cons (vector module path "*" (and late? (hash-get unit module)) #t) imports))
                          ;; "gerbil:", so that it does not become an import() in prog.js, which a bundler would take for a file
                          (let (new (string-append "import(\"gerbil:file/" (no-at module) "|" (no-at path) "\")"))
                            (set! t (append t (list (cons (string-append "import(\"" path "\")") new) (cons (string-append "import('" path "')") new))))))
                        (file-imports module))
              (unique-keys t))))
      (cond ((and (not late?) (null? replacements))
             (for-each include-module (car found)))
            (else
             (line "(%gambit-module " (quoted module) " "
                   (cond ((and late? (hash-get unit module)) (quoted module)) (late? "#t") (else "#f"))
                   " (" (join (map quoted (filter (cut hash-get late <>) (cdr found))) " ") ")"
                   " (" (join (map (lambda (r) (string-append "(" (quoted (car r)) " " (quoted (cdr r)) ")")) replacements) " ") ")")
             (for-each (lambda (id) (line (unit-text-text (lookup id)))) (car found))
             (line ")")))))
  (def (unique-keys l)                   ; as a dict: the first place of a key, the last value
    (let loop ((l l) (done []))
      (if (null? l) done
          (let (old (assoc (caar l) done))
            (loop (cdr l) (if old (map (lambda (e) (if (eq? e old) (car l) e)) done) (append done (list (car l)))))))))
  (def includes [])                      ; (name . id), of the modules given as text alone, latest first
  (def (include-module id)
    (let* ((u (lookup id))
           (file (or (unit-text-file u)
                     (let (name (string-append "modules/" id ".scm"))
                       (set! includes (cons (cons name id) includes))
                       name))))
      (line "(include " (quoted file) ")")))

  (when (null? errors)
    (for-each include-module runtime-units)
    (when (ormap (lambda (m) (or (pair? (targets m)) (pair? (descriptors m)) (pair? (file-imports m)))) (append start deferred))
      (line "(include \"gambit-modules.scm\")"))
    (when imports-something?
      (line "(##inline-host-statement \"globalThis.tower$text.modules = @scm2host@(@1@);\" %gambit-run-module!)")
      (line "(%gambit-modules-run! '(" (join (map quoted start) " ") "))"))
    (when (pair? std-roots)
      ;; what is linked, the app's modules too, is loaded: load-module of one, as std/serde does for a type by its name, returns at once
      (line "(gerbil-runtime-init! '(" (join (map quoted (remove (cut begins? <> "gerbil/") start)) " ") " \"gerbil/runtime\"))")
      (unless (and files? imports-something?)
        (line "(set-fetch-library-module! (lambda (name expander?) (error \"module not found\" name)))")))
    (when (and files? imports-something?)
      (line "(set! %gambit-load-file (lambda (name) (%gambit-wasm-load-file (string->utf8 name))))")
      (for-each (lambda (e) (line "(%gambit-files! " (quoted (car e)) " '(" (join (map quoted (cdr e)) " ") "))")) root-files))
    (for-each (cut emit-module <> #t) deferred)
    (for-each (cut emit-module <> #f) start))

  [(cons "program" (if (null? errors) (get-output-string out) #f))
   (cons "files"
         (and files? (null? errors)
              (let (names (set-of (hash-values unit)))
                (string-append
                 (join (map (lambda (n) (string-append "file " n "\n")) names) "")
                 (join (map (lambda (m) (string-append "unit " m " " (hash-get unit m) "\n")) (sort (hash-keys unit) string<?)) "")))))
   (cons "manifest" root-files)
   (cons "imports" (reverse imports))
   (cons "includes" (reverse includes))
   (cons "warnings" (reverse warnings))
   (cons "errors" (reverse errors))])

(def (file-base id)                      ; "app/page/view" -> "app-page-view"
  (let (out (open-output-string))
    (let loop ((l (string->list (string-downcase id))) (dash? #f) (any? #f))
      (if (null? l) (get-output-string out)
          (let (c (car l))
            (if (or (char<=? #\a c #\z) (char<=? #\0 c #\9))
              (begin (when (and dash? any?) (write-char #\- out)) (write-char c out) (loop (cdr l) #f #t))
              (loop (cdr l) #t any?)))))))

;; the result as JSON: what a caller in JavaScript parses
(def (link->json result)
  (def (get k) (cdr (assoc k result)))
  (def (str x) (if x (json-string x) "null"))
  (def (arr l) (string-append "[" (join l ",") "]"))
  (def (message m) (with ([module importer text] m)
                     (string-append "{\"module\":" (str module) ",\"importer\":" (str importer) ",\"message\":" (str text) "}")))
  (string-append
   "{\"program\":" (str (get "program"))
   ",\"files\":" (str (get "files"))
   ",\"manifest\":" (str (manifest->json (get "manifest")))
   ",\"imports\":" (arr (map (lambda (v)
                               (string-append "{\"module\":" (str (vector-ref v 0)) ",\"from\":" (str (vector-ref v 1)) ",\"names\":"
                                              (let (n (vector-ref v 2)) (if (equal? n "*") "\"*\"" (arr (map str n))))
                                              ",\"file\":" (str (vector-ref v 3)) ",\"dynamic\":" (if (vector-ref v 4) "true" "false") "}"))
                             (get "imports")))
   ",\"includes\":" (arr (map (lambda (e) (string-append "{\"name\":" (str (car e)) ",\"module\":" (str (cdr e)) "}")) (get "includes")))
   ",\"warnings\":" (arr (map message (get "warnings")))
   ",\"errors\":" (arr (map message (get "errors")))
   "}"))
