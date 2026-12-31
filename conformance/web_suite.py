#!/usr/bin/env python3
"""Check a delivered web application against a reference build of it.

    web_suite.py BINARY [--ref REFERENCE] [--bench]

Starts BINARY on a free port, asks it for a handful of pages and compares
status and body with what REFERENCE answers, or with what is expected of
the application if there is no reference.
"""
import os, signal, socket, subprocess, sys, tempfile, time, urllib.request, urllib.error

PAGES = ["/", "/search?q=product", "/search?q=5", "/search?q=Product+1",
         "/search?q=nothing+like+this", "/search?q=", "/no-such-page"]

def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]

class Server:
    def __init__(self, binary):
        self.port = free_port()
        self.start = time.time()
        # The server logs every request.  Into a file, not a pipe that
        # nobody reads and that would stop the server once it was full.
        self.log = tempfile.TemporaryFile()
        self.process = subprocess.Popen([binary], env=dict(os.environ, PORT=str(self.port)),
                                        stdin=subprocess.DEVNULL, stdout=self.log,
                                        stderr=subprocess.STDOUT)
        deadline = time.time() + 30
        while time.time() < deadline:
            if self.process.poll() is not None:
                raise RuntimeError("%s exited: %s" % (binary, self.output()[-2000:]))
            try:
                socket.create_connection(("127.0.0.1", self.port), timeout=0.2).close()
                self.ready = time.time() - self.start
                return
            except OSError:
                time.sleep(0.005)
        self.stop()
        raise RuntimeError("%s did not start listening" % binary)

    def get(self, path):
        try:
            with urllib.request.urlopen("http://127.0.0.1:%d%s" % (self.port, path), timeout=20) as r:
                return r.status, r.read()
        except urllib.error.HTTPError as e:
            return e.code, e.read()

    def output(self):
        self.log.seek(0)
        return self.log.read().decode(errors="replace")

    def stop(self):
        self.process.send_signal(signal.SIGTERM)
        try:
            self.process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.process.kill()
        return self.output()

def main():
    binary = os.path.abspath(sys.argv[1])
    ref = os.path.abspath(sys.argv[sys.argv.index("--ref") + 1]) if "--ref" in sys.argv else None
    failed = 0
    total = 0
    expected = {}
    if ref:
        server = Server(ref)
        try:
            for page in PAGES:
                expected[page] = server.get(page)
        finally:
            server.stop()
    server = Server(binary)
    output = ""
    try:
        for page in PAGES:
            total += 1
            got = server.get(page)
            if ref:
                ok = got[0] == expected[page][0] and (got[1] == expected[page][1] or got[0] == 404)
            else:
                ok = (got[0] == 404) if page == "/no-such-page" else (got[0] == 200 and b"<html" in got[1].lower())
            if not ok:
                failed += 1
                print("FAIL %s: status %d, %d bytes%s" %
                      (page, got[0], len(got[1]),
                       "; reference %d, %d bytes" % (expected[page][0], len(expected[page][1])) if ref else ""))
        # What the pages are for.
        total += 1
        status, body = server.get("/search?q=product+7")
        if not (status == 200 and b"Product 7" in body and b"Product 3" not in body):
            failed += 1
            print("FAIL the search for product 7 does not find just that")
        if "--bench" in sys.argv:
            print("bench listening after        %.3fs" % server.ready)
            start = time.time()
            for _ in range(300):
                server.get("/search?q=product")
            print("bench 300 searches           %.3fs" % (time.time() - start))
            rss = subprocess.run(["ps", "-o", "rss=", "-p", str(server.process.pid)],
                                 capture_output=True, text=True).stdout.strip()
            print("bench resident memory        %.1f MB" % (int(rss) / 1024))
    finally:
        output = server.stop()
    if failed:
        print("--- server output ---")
        print(output[-3000:])
    print("%d cases, %d passed, %d failed" % (total, total - failed, failed))
    return 1 if failed else 0

if __name__ == "__main__":
    sys.exit(main())
