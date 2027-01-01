;;; app.ss: change this file while `npm run dev' runs, and the page follows.
(import :std/js)
(export)

(def count 0)

;; JavaScript in infix syntax: \x in it is x of Gerbil.
(def (show)
  \(document.getElementById("said").textContent = `Clicked ${\count} times.`))

;; A procedure of Gerbil is a function to JavaScript.
(js! "document.getElementById('button').addEventListener('click', @1@)"
     (lambda (event)
       (set! count (+ count 1))
       (show)))
