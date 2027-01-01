;; A small server on Gerbil's own :std/net/http/server, to compare Gerbil on Tower with Gerbil on Gambit.
;;   server PORT LISTENERS      several listeners share the port (SO_REUSEPORT), in one process or in several
(import :std/net/http/server
        :std/io/socket/api
        :std/os/sockopt
        :std/encoding/json
        :std/log)
(export main)

(def text '(("Content-Type" . "text/plain")))
(def json '(("Content-Type" . "application/json")))
(def hello-body (string->utf8 "hello, world\n"))
(def by-key (JSONWriteOptions sort-keys: #t))          ; the same bytes for each request

(def (hello req (res : ResponseHandler)) (res.write! OK text hello-body))

;; A hundred records, made and written for each request.
(def (records req (res : ResponseHandler))
  (def (item i)
    (hash ("id" i) ("name" (string-append "item " (number->string i))) ("price" (* i 1.25)) ("tags" ["a" "b" (number->string (* i i))]) ("sold" (even? i))))
  (let loop ((i 99) (items []))
    (if (fx< i 0)
      (res.write! OK json (json->u8vector items by-key))
      (loop (fx- i 1) (cons (item i) items)))))

(def (main port (listeners "1"))
  (let* ((n (string->number listeners))
         (server
          (Server
           (new-http-server
            (ServerConfig log: (console-log-sink)
                          listen: (make-list n (string-append "inet4:127.0.0.1:" port))
                          sockopts: (cons [SOL_SOCKET.SO_REUSEPORT . 1] default-listen-sockopts)
                          backlog: 1024
                          mux: (new-static-mux path: "/hello" (new-closure-handler hello)
                                               path: "/json" (new-closure-handler records)
                                               file: "/file" "page.txt"))))))
    (server.start!)
    (thread-sleep! +inf.0)))
