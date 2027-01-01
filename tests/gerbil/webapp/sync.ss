;; Not of the tutorial: functions of (js-sync ...) that the page calls while the app waits for events, for drive.js.
(import :std/js)
(export)
(js-call (js-global "window") 'addEventListener "tower-save" (js-sync (lambda (event) (js-call event 'preventDefault) 42)))
(js! "globalThis.towerDouble = @1@;" (js-sync (lambda (x . _) (* 2 x))))
