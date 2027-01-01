#!/usr/bin/env python3
"""page.py tower.js work [browser [page]]: the web app that build.sh has made, in a page of a browser without a window (../browser.js), where drive.js uses
it as a user does. Prints what drive.js reports; status 0 if it says `done'. With the page `imports': the program of imports/, under a policy that forbids code made
from strings; status 0 once it has written its last line, `done'."""
import http.server, os, random, subprocess, sys, threading, time

loader, work = sys.argv[1], sys.argv[2]
browser = sys.argv[3] if len(sys.argv) > 3 else "chromium"
here = os.path.dirname(os.path.abspath(__file__))
FILES = {"/tower.js": (loader, "text/javascript"), "/drive.js": (here + "/drive.js", "text/javascript"), "/app.wasm": (work + "/app.wasm", "application/wasm"),
         "/app.cold.wasm": (work + "/app.cold.wasm", "application/wasm"),
         "/app.js": (work + "/app.js", "text/javascript"), "/tips.json": (work + "/tips.json", "application/json"), "/": (here + "/index.html", "text/html")}
finished, ok = threading.Event(), [False]
failed = []
last, policy = "done", None
if sys.argv[4:] == ["imports"]:
    last, policy = "done", "script-src 'self' 'wasm-unsafe-eval'"
    FILES = {"/tower.js": FILES["/tower.js"], "/": (here + "/imports.html", "text/html"), "/imports-page.js": (here + "/imports-page.js", "text/javascript"),
             "/imports.wasm": (work + "/imports.wasm", "application/wasm")}
    for folder, _, names in os.walk(work):             # the program, the JavaScript of the app, and what modules.py has written for it
        for name in names:
            place = os.path.relpath(os.path.join(folder, name), work).replace(os.sep, "/")
            if place.endswith((".js", ".mjs")) and place.startswith(("imports", "tower-js/")):
                FILES["/" + place] = (work + "/" + place, "text/javascript")
    for name in os.listdir(work):               # the page files of modules.py --files
        if name.startswith("imports.") and name.endswith(".wasm"):
            FILES["/" + name] = (work + "/" + name, "application/wasm")


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *l):
        pass

    def do_GET(self):
        if self.path == "/leave" and os.environ.get("HUNT_LEAVE"):     # drive.js: go away while a file is on its way, and come back
            self.send_response(200)
            self.end_headers()
            return
        if self.path not in FILES:
            self.send_response(404)
            self.end_headers()
            return
        path, kind = FILES[self.path]
        # for a hunt: the second file, and the page files of imports/, come late ($HUNT_DELAY ms) and the first $HUNT_FAIL requests of them fail
        if self.path.endswith(".wasm") and self.path not in ("/app.wasm", "/imports.wasm"):
            time.sleep(int(os.environ.get("HUNT_DELAY") or 0) / 1000 * random.random())
            print("asked for " + self.path, file=sys.stderr, flush=True)
            if len(failed) < int(os.environ.get("HUNT_FAIL") or 0):
                failed.append(self.path)
                self.send_response(503)
                self.end_headers()
                return
        self.send_response(200)
        self.send_header("Content-Type", kind)
        if policy:
            self.send_header("Content-Security-Policy", policy)
        self.end_headers()
        with open(path, "rb") as f:
            self.wfile.write(f.read())

    def do_POST(self):
        line = self.rfile.read(int(self.headers["Content-Length"] or 0)).decode()
        print(line, flush=True)
        self.send_response(200)
        self.end_headers()
        if line.rstrip() == last or line.startswith("FAILED"):
            ok[0] = line.rstrip() == last
            finished.set()


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
process = subprocess.Popen(["node", os.path.join(here, "..", "browser.js"), browser, "http://127.0.0.1:%d/" % server.server_port], stdin=subprocess.DEVNULL)
try:
    if not finished.wait(90):
        print("FAILED: the page said no more for 90 s")
finally:
    process.terminate()                         # browser.js ends the browser
    try:
        process.wait(15)
    except subprocess.TimeoutExpired:
        process.kill()
sys.exit(0 if ok[0] else 1)
