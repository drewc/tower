#!/usr/bin/env python3
"""bodies-retry.py browser directory expected: a module's js bodies, a script file, in a page (tower.js asks for it again, with import()). directory: base.wasm,
js.wasm and js-error.wasm of modules-js.scm, built. The script of js.wasm: not to be had once, it comes then and the program prints `expected'; one that throws as it runs, or that
does not compile, is asked for once, and runs once at most."""
import http.server, os, subprocess, sys, threading

browser, work, expected = sys.argv[1:4]
here = os.path.dirname(os.path.abspath(__file__))
PAGE = b"""<!doctype html><meta charset="utf-8"><script src="/tower.js"></script><script type="module">
let last = Promise.resolve();
const say = (path, body) => { last = last.then(() => fetch(path, { method: "POST", body })); return last; };
try {
    const js = await import("/base.js");
    const done = await tower("/base.wasm", { js, args: ["."], write: (fd, bytes) => { say("/output", bytes); } });
    say("/done", done.status + " " + (globalThis.runs || 0));
} catch (e) { say("/done", "failed " + (globalThis.runs || 0) + " " + e); }
</script>"""


def run(case):
    asked, output, result, finished = [], [], [], threading.Event()

    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *l):
            pass

        def answer(self, code, kind, body=b""):
            self.send_response(code)
            self.send_header("Content-Type", kind)
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            path = self.path.split("?")[0]
            if path == "/":
                return self.answer(200, "text/html", PAGE)
            file = os.path.join(here, "..", "..", "runtime", "wasm", "tower.js") if path == "/tower.js" else os.path.join(work, path[1:])
            if not os.path.isfile(file):
                return self.answer(404, "text/plain")
            with open(file, "rb") as f:
                body = f.read()
            if path == "/js.js":
                asked.append(self.path)
                if case == "503" and len(asked) == 1:
                    return self.answer(503, "text/plain")
                if case == "throws":
                    body += b"\nglobalThis.runs = (globalThis.runs || 0) + 1; throw new TypeError('at the top');\n"
                if case == "syntax":
                    body += b"\n)\n"
            self.answer(200, "application/wasm" if path.endswith(".wasm") else "text/javascript", body)

        def do_POST(self):
            body = self.rfile.read(int(self.headers["Content-Length"] or 0))
            (result if self.path == "/done" else output).append(body)
            self.answer(200, "text/plain")
            # the program goes on waiting for events: it is done when it has said as much as it should
            if self.path == "/done" or case == "503" and len(b"".join(output)) >= os.path.getsize(expected):
                finished.set()

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    process = subprocess.Popen(["node", os.path.join(here, "..", "gerbil", "browser.js"), browser, "http://127.0.0.1:%d/" % server.server_port], stdin=subprocess.DEVNULL)
    finished.wait(60)
    process.terminate()
    process.wait(20)
    server.shutdown()
    said, result = b"".join(output).decode(), b"".join(result).decode()
    runs = (result.split() + ["", ""])[1]
    if case == "503":
        with open(expected) as f:
            ok = said == f.read() and len(asked) == 2 and asked[1].endswith("&retry=1")
    else:                           # asked for once; the one that throws ran, once
        ok = len(asked) == 1 and runs == ("1" if case == "throws" else "0")
    if not ok:
        print(case, asked, repr(result), said[-1500:])
    return ok


sys.exit(0 if all([run(c) for c in ("503", "throws", "syntax")]) else 1)
