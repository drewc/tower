#!/usr/bin/env python3
"""cold-page.py browser directory expected [case]: cold-page.scm in a page. directory: split.wasm, split.cold.wasm, split.x.wasm and
split.js, built. The page has a Content-Security-Policy. The first request for the second file is answered only when the program says /release,
after it has had the file another way and changed its data, or after 60 s: the late arrival changes nothing, and nothing waits for it. Cases:
held (that alone), busy (the six connections to the server are taken when the call comes, for 5 s), 404 (the second request for the second
file fails), cache (the page file is in the browser's cache). Says how long each call from JavaScript took; none may wait for the request that
is held back (Chromium would make a second request for the same address wait 20 s for it)."""
import http.server, os, subprocess, sys, threading, time

browser, work, expected = sys.argv[1:4]
case = sys.argv[4] if len(sys.argv) > 4 else "held"
here = os.path.dirname(os.path.abspath(__file__))
PAGE = b"""<!doctype html><meta charset="utf-8"><title>Tower</title><script src="/tower.js"></script><script src="/page.js"></script>"""
SCRIPT = """let last = Promise.resolve();
const say = (path, body) => { last = last.then(() => fetch(path, { method: "POST", body })); return last; };
const testCase = "CASE";
console.warn = text => say("/warn", text);
// sent at once: the queue of say would wait behind the connections that are taken
globalThis.timed = ms => say("/time", ms.toFixed(1));
let busy = false;
if (testCase === "busy") globalThis.busy = () => { if (!busy) for (let i = 0; i < 6; i++) fetch("/busy?" + i); busy = true; };
(testCase === "cache" ? fetch("/split.x.wasm").then(a => a.arrayBuffer()) : Promise.resolve())
    .then(() => import("/split.js"))
    .then(js => tower("/split.wasm", { js, args: ["go"], write: (fd, bytes) => { say("/output", bytes); } }))
    .then(done => say("/done", String(done.status)), e => say("/done", "failed " + e));
""".replace("CASE", case).encode()
CSP = "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; connect-src 'self'"
asked, output, warned, result, times = [], [], [], [], []
released, finished = threading.Event(), threading.Event()


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *l):
        pass

    def answer(self, code, kind, body=b""):
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Content-Security-Policy", CSP)
        if case == "cache" and self.path.startswith("/split.x.wasm"):
            self.send_header("Cache-Control", "max-age=600")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = self.path.split("?")[0]
        if path == "/":
            return self.answer(200, "text/html", PAGE)
        if path == "/page.js":
            return self.answer(200, "text/javascript", SCRIPT)
        if path == "/busy":
            time.sleep(5)
            return self.answer(200, "text/plain")
        name = os.path.join(here, "..", "..", "runtime", "wasm", "tower.js") if path == "/tower.js" else os.path.join(work, path[1:])
        if not os.path.isfile(name):
            return self.answer(404, "text/plain")
        asked.append(self.path)
        cold = [p for p in asked if p.split("?")[0] == "/split.cold.wasm"]
        if path == "/split.cold.wasm" and len(cold) == 1:
            released.wait(5 if case == "404" else 60)
        elif path == "/split.cold.wasm" and case == "404":
            return self.answer(404, "text/plain")
        with open(name, "rb") as f:
            body = f.read()
        self.answer(200, "application/wasm" if path.endswith(".wasm") else "text/javascript", body)

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"] or 0))
        {"/done": result, "/output": output, "/warn": warned, "/time": times}.get(self.path, []).append(body)
        if self.path == "/release":
            released.set()
        self.answer(200, "text/plain")
        if self.path == "/done":
            finished.set()


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, address):
        if not isinstance(sys.exc_info()[1], ConnectionError):       # a browser that ends hangs up
            super().handle_error(request, address)


server = Server(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
started = time.time()
process = subprocess.Popen(["node", os.path.join(here, "..", "gerbil", "browser.js"), browser, "http://127.0.0.1:%d/" % server.server_port], stdin=subprocess.DEVNULL)
finished.wait(90)
took = time.time() - started
process.terminate()
process.wait(20)
released.set()
server.shutdown()
said, warning = b"".join(output).decode(), b"".join(warned).decode()
count = lambda name: len([p for p in asked if p.split("?")[0] == name])
ok = result == [b"0"] and count("/split.cold.wasm") == (3 if case == "404" else 2) and count("/split.x.wasm") == 1 and took < 45 and max(map(float, times), default=1e9) < 10000
if case == "404":           # the call gets the error, which names the procedure; the file that comes later serves the next one
    ok = ok and "cannot wait" in said and "bump" in said and "404" in said and '"(108 (in-a-page-file 8))"' in said
else:
    with open(expected) as f:
        ok = ok and said == f.read() and len(warned) == 2 and "bump" in warning and "paged" in warning and "the cold part of the program" in warning and "the file x" in warning
print(browser, case, "ok" if ok else "FAILED", "calls ms:", b" ".join(times).decode(), "page s: %.1f" % took)
if not ok:
    print(asked, result, warned, said[-1500:])
sys.exit(0 if ok else 1)
