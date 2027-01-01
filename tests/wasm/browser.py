#!/usr/bin/env python3
"""browser.py [-w] [-f file]... [-o file=ours]... browser loader.js program.wasm argument...
browser.py -j [-w] [-f file]... [-o file=ours]... browser program.js argument...       a program of the JavaScript back end

Runs a program in a page of Chromium, Firefox, WebKit or Safari (../gerbil/browser.js) without a window, with -w in a worker, and prints and returns what it does: so for run.sh a browser is an engine
like the others. -f: the program finds this file, or those of this directory; -o: a file that it writes is copied to one of ours."""
import http.server
import json
import os
import signal
import subprocess
import sys
import tempfile
import threading
import time

args, worker, script, files, wanted = sys.argv[1:], False, False, {}, {}
while args[0].startswith("-"):
    option = args.pop(0)
    if option == "-w":
        worker = True
    elif option == "-j":
        script = True
    elif option == "-f":
        place = args.pop(0)
        if os.path.isfile(place):
            files["/" + os.path.normpath(place).lstrip("/")] = place
        for d, _, names in os.walk(place):
            for name in names:
                files["/" + os.path.normpath(os.path.join(d, name)).lstrip("/")] = os.path.join(d, name)
    else:
        name, _, ours = args.pop(0).partition("=")
        wanted[name] = ours
if script:                       # the program is its own loader
    browser, loader, program, rest = args[0], args[1], args[1], args[2:]
    call = "tower({"
else:
    browser, loader, program, rest = args[0], args[1], args[2], args[3:]
    call = 'tower("/program.wasm", {'
setup = json.dumps({"args": rest, "files": sorted(files), "wanted": list(wanted), "environment": {"PATH": os.environ["PATH"]}})

# Runs in the page or in the worker, which know the same functions. Each piece of output is a request, one after the other.
SCRIPT = """
(async () => {
    const setup = %s, files = {};
    let last = Promise.resolve();
    const send = (path, body) => { last = last.then(() => fetch(path, { method: "POST", body })); return last; };
    try {
        for (const path of setup.files) files[path] = await (await fetch("/file" + path)).arrayBuffer();
        const done = await %s args: setup.args, files, environment: setup.environment, write: (fd, bytes) => { send("/output/" + fd, bytes); } });
        for (const path of setup.wanted) if (done.files.has("/" + path)) send("/file/" + path, done.files.get("/" + path));
        send("/status", String(done.status));
    } catch (e) { send("/output/2", String(e && e.stack || e) + "\\n"); send("/status", "70"); }
})();
""" % (setup, call)
PAGE = "<!doctype html><title>Tower</title>" + ("<script>new Worker('/worker.js')</script>" if worker else "<script src='/tower.js'></script><script src='/script.js'></script>")
finished, status = threading.Event(), 70


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *l):
        pass

    def answer(self, body, kind="text/plain", code=200):
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = self.path
        made = {"/": (PAGE, "text/html"), "/script.js": (SCRIPT, "text/javascript"), "/worker.js": ("importScripts('/tower.js', '/script.js');", "text/javascript")}
        if path in made:
            return self.answer(made[path][0].encode(), made[path][1])
        debug = program[:-5] + ".debug"            # what --backtraces separate writes beside the program
        real = {"/tower.js": loader, "/program.wasm": program, "/program.debug": debug if os.path.isfile(debug) else None}.get(path) or files.get(path[5:] if path.startswith("/file/") else None)
        if not real:
            return self.answer(b"", code=404)
        with open(real, "rb") as f:
            self.answer(f.read(), "text/javascript" if path == "/tower.js" else "application/octet-stream")

    def do_POST(self):
        global status
        body = self.rfile.read(int(self.headers["Content-Length"] or 0))
        if self.path.startswith("/output/"):
            out = sys.stdout if self.path.endswith("1") else sys.stderr
            out.buffer.write(body)
            out.buffer.flush()
        elif self.path.startswith("/file/") and self.path[6:] in wanted:
            with open(wanted[self.path[6:]], "wb") as f:
                f.write(body)
        self.answer(b"")
        if self.path == "/status":
            status = int(body)
            finished.set()


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, address):
        if not isinstance(sys.exc_info()[1], ConnectionError):       # a browser that ends hangs up
            super().handle_error(request, address)


server = Server(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
address = "http://127.0.0.1:%d/" % server.server_port
with tempfile.TemporaryDirectory(prefix="browser.", ignore_cleanup_errors=True) as profile:
    if browser in ("webkit", "safari"):         # these need a driver
        here = os.path.dirname(os.path.abspath(__file__))
        command = ["node", os.path.join(here, "..", "gerbil", "browser.js"), browser, address]
    elif "firefox" in browser:
        command = [browser, "--headless", "--no-remote", "--profile", profile, address]
    else:
        command = [browser, "--headless=new", "--disable-gpu", "--no-first-run", "--password-store=basic", "--disable-background-networking", "--disable-dev-shm-usage", "--user-data-dir=" + profile, address]
    with open(profile + ".log", "wb") as log:
        process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)
    try:
        while not finished.wait(0.2):
            if process.poll() is not None:
                with open(profile + ".log", errors="replace") as log:
                    sys.stderr.write("%s ended, status %d\n%s" % (browser, process.returncode, log.read()[-2000:]))
                break
    finally:
        process.terminate()
        try:
            process.wait(10)
        except subprocess.TimeoutExpired:
            pass
        try:
            os.killpg(process.pid, signal.SIGKILL)                  # its children still write to the profile, which we delete
        except ProcessLookupError:
            pass
        process.wait()
        time.sleep(0.1)
        os.remove(profile + ".log")
sys.exit(status)
