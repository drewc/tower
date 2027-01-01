;;; -*- Gerbil -*-
;;; A table of rows in the manner of js-framework-benchmark, keyed: a row keeps its <tr> as long as it lives. The data and what is done with them are
;;; Gerbil; the DOM is touched by the smallest pieces of JavaScript that do it. table.js is the same by hand, and both make the same DOM.
(import :std/js)
(export)

(def adjectives (vector "pretty" "large" "big" "small" "tall" "short" "long" "handsome" "plain" "quaint" "clean" "elegant" "easy" "angry" "crazy"
                        "helpful" "mushy" "odd" "unsightly" "adorable" "important" "inexpensive" "cheap" "expensive" "fancy"))
(def colours (vector "red" "yellow" "blue" "green" "pink" "brown" "purple" "brown" "white" "black" "orange"))
(def nouns (vector "table" "chair" "house" "bbq" "desk" "car" "pony" "cookie" "sandwich" "burger" "pizza" "mouse" "keyboard"))

;; The same numbers in every form of the app
(def seed 1)
(def (pick v) (set! seed (modulo (+ (* seed 75) 74) 65537)) (vector-ref v (modulo seed (vector-length v))))

(defstruct row (id label node hidden))
(def rows (make-vector 16 #f))
(def size 0)
(def next-id 1)
(def selected #f)

(def (push! r)
  (when (= size (vector-length rows))
    (let (more (make-vector (* 2 size) #f))
      (subvector-move! rows 0 size more 0)
      (set! rows more)))
  (vector-set! rows size r)
  (set! size (+ size 1)))

(js! "document.getElementById('app').innerHTML = `<div class=\"jumbotron\"><h1>Table</h1><button id=\"run\">Create 1,000 rows</button><button id=\"runlots\">Create 10,000 rows</button><button id=\"add\">Append 1,000 rows</button><button id=\"update\">Update every 10th row</button><button id=\"clear\">Clear</button><button id=\"swaprows\">Swap Rows</button><input id=\"search\" placeholder=\"Search\" autocomplete=\"off\"></div><table class=\"table table-hover table-striped test-data\"><tbody id=\"tbody\"></tbody></table>`")
(def tbody (js "document.getElementById('tbody')"))
(def template
  (js "(() => { const t = document.createElement('tbody'); t.innerHTML = '<tr><td class=\"col-md-1\"></td><td class=\"col-md-4\"><a class=\"lbl\"></a></td><td class=\"col-md-1\"><a class=\"remove\"><span class=\"remove\" aria-hidden=\"true\">x</span></a></td><td class=\"col-md-6\"></td></tr>'; return t.firstChild; })()"))

(def (make-node id label)
  (js "((t, id, label, body) => { const tr = t.cloneNode(true), td = tr.firstChild; td.textContent = id; td.nextSibling.firstChild.textContent = label; body.appendChild(tr); return tr; })(@1@, @2@, @3@, @4@)"
      template id label tbody))

(def (add! n)
  (do ((i 0 (+ i 1))) ((= i n))
    (let* ((label (string-append (pick adjectives) " " (pick colours) " " (pick nouns)))
           (id next-id))
      (set! next-id (+ id 1))
      (push! (make-row id label (make-node id label) #f)))))

(def (clear!)
  (js! "@1@.textContent = ''" tbody)
  (vector-fill! rows #f)
  (set! size 0)
  (set! selected #f))

(def (create! n) (clear!) (add! n))

(def (update!)
  (do ((i 0 (+ i 10))) ((>= i size))
    (let (r (vector-ref rows i))
      (set! (row-label r) (string-append (row-label r) " !!!"))
      (js! "@1@.firstChild.nextSibling.firstChild.textContent = @2@" (row-node r) (row-label r)))))

(def (swap!)
  (when (> size 998)
    (let ((a (vector-ref rows 1)) (b (vector-ref rows 998)))
      (vector-set! rows 1 b)
      (vector-set! rows 998 a)
      (js! "const a = @1@, b = @2@, body = a.parentNode, after = b.nextSibling; body.insertBefore(b, a); body.insertBefore(a, after)" (row-node a) (row-node b)))))

(def (index-of id)
  (let loop ((i 0))
    (cond ((= i size) #f) ((= (row-id (vector-ref rows i)) id) i) (else (loop (+ i 1))))))

(def (remove! id)
  (let (i (index-of id))
    (when i
      (js! "@1@.remove()" (row-node (vector-ref rows i)))
      (subvector-move! rows (+ i 1) size rows i)
      (set! size (- size 1))
      (vector-set! rows size #f))))

(def (select! id)
  (let (i (index-of id))
    (when i
      (when selected (js! "@1@.className = ''" selected))
      (set! selected (row-node (vector-ref rows i)))
      (js! "@1@.className = 'danger'" selected))))

(def (contains? s part)
  (let ((n (string-length s)) (k (string-length part)))
    (let loop ((i 0))
      (and (<= (+ i k) n)
           (or (let same ((j 0)) (or (= j k) (and (char=? (string-ref s (+ i j)) (string-ref part j)) (same (+ j 1)))))
               (loop (+ i 1)))))))

;; Only the rows whose answer changes are touched
(def (filter! text)
  (do ((i 0 (+ i 1))) ((= i size))
    (let* ((r (vector-ref rows i))
           (hidden (not (contains? (row-label r) text))))
      (unless (eq? hidden (row-hidden r))
        (set! (row-hidden r) hidden)
        (js! "@1@.hidden = @2@" (row-node r) hidden)))))

(def (on-click name thunk)
  (js! "document.getElementById(@1@).addEventListener('click', () => @2@())" name thunk))

(on-click "run" (lambda () (create! 1000)))
(on-click "runlots" (lambda () (create! 10000)))
(on-click "add" (lambda () (add! 1000)))
(on-click "update" update!)
(on-click "clear" clear!)
(on-click "swaprows" swap!)
(js! "@1@.addEventListener('input', e => @2@(e.target.value))" (js "document.getElementById('search')") filter!)
(js! "@1@.addEventListener('click', e => { const tr = e.target.closest('tr'); if (tr) @2@(e.target.closest('a.remove') !== null, +tr.firstChild.textContent); })"
     tbody (lambda (removing id) (if removing (remove! id) (select! id))))
(js! "document.body.dataset.ready = '1'")
