#!/usr/bin/env python3
"""A deliberately weak app, and its fixed self — what tests/verify-secscan.sh scans.

    secscan-app.py <dir> <http port> <https port> <old-tls https port>

<dir>/cert.pem and key.pem are the certificate; <dir>/mode holds "weak" or
"hard" and is read at every request; every request is written to
<dir>/requests.log as "METHOD HOST PATH | USER-AGENT". The app answers by
Host: shop.test (Laravel-like), blog.test (WordPress-like), api.test (a JSON
API), spa.test (one page for every address). It listens on 127.0.0.1 only.
"""
import html
import json
import os
import ssl
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

DIR = sys.argv[1]
LOCK = threading.Lock()
TRACE = """<h1>Whoops, looks like something went wrong.</h1><pre>ErrorException: Undefined variable $page
#0 /home/shop/current/app/Http/Kernel.php(123): Illuminate\\Foundation\\Http\\Kernel->handle()
#1 /home/shop/current/public/index.php(52)</pre>"""


def mode():
    try:
        with open(os.path.join(DIR, "mode")) as fh:
            return fh.read().strip() or "weak"
    except OSError:
        return "weak"


class App(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    tls = True

    def log_message(self, *a):
        pass

    def version_string(self):
        return "nginx" if mode() == "hard" else "nginx/1.24.0"

    def _log(self):
        with LOCK:
            with open(os.path.join(DIR, "requests.log"), "a") as fh:
                fh.write("%s %s %s | %s\n" % (self.command, self.headers.get("Host", "-"), self.path, self.headers.get("User-Agent", "-")))

    def send(self, status, body, ctype="text/html; charset=utf-8", headers=None):
        raw = body if isinstance(body, bytes) else body.encode()
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("Connection", "close")
        for k, v in headers or []:
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(raw)

    def do_TRACE(self):
        self._log()
        if mode() == "hard":
            return self.send(405, "no", "text/plain")
        self.send(200, "TRACE %s HTTP/1.1\r\nHost: %s\r\n" % (self.path, self.headers.get("Host")), "message/http")

    def do_POST(self):
        self._log()
        self.send(200, "posted", "text/plain")

    do_PUT = do_DELETE = do_POST

    def do_HEAD(self):
        self.do_GET()

    def do_OPTIONS(self):
        self._log()
        self.send(204, "", "text/plain", [("Allow", "GET, HEAD, OPTIONS")])

    def do_GET(self):
        self._log()
        host = (self.headers.get("Host") or "").split(":")[0]
        u = urlsplit(self.path)
        q = parse_qs(u.query, keep_blank_values=True)
        hard = mode() == "hard"
        if not self.tls and hard:
            return self.send(301, "", "text/plain", [("Location", "https://%s%s" % (host, self.path))])
        fn = {"shop.test": self.shop, "blog.test": self.blog, "api.test": self.api, "spa.test": self.spa}.get(host, self.spa)
        fn(u.path, q, hard)

    # ── a Laravel-like shop ─────────────────────────────────
    def shop(self, path, q, hard):
        if hard:
            sec = [("Strict-Transport-Security", "max-age=31536000; includeSubDomains"), ("X-Content-Type-Options", "nosniff"), ("X-Frame-Options", "SAMEORIGIN"),
                   ("Content-Security-Policy", "default-src 'self'"), ("Referrer-Policy", "strict-origin-when-cross-origin"),
                   ("Set-Cookie", "laravel_session=abc; Path=/; Secure; HttpOnly; SameSite=Lax"), ("Set-Cookie", "XSRF-TOKEN=x; Path=/; Secure; SameSite=Lax")]
            if path in ("/", "/products"):
                return self.send(200, "<!doctype html><html><head><title>Shop</title></head><body><h1>Shop</h1><p>You searched: %s</p>"
                                      "<a href=\"/products?id=7\">Chair</a><script src=\"/build/app.js\"></script></body></html>" % html.escape(q.get("q", [""])[0]), headers=sec)
            if path == "/build/app.js":
                return self.send(200, "console.log(1)", "application/javascript", sec)
            return self.send(404, "<!doctype html><html><body><h1>Not found</h1></body></html>", headers=sec)
        base = [("X-Powered-By", "PHP/8.1.2"), ("Set-Cookie", "laravel_session=abc; path=/"), ("Set-Cookie", "XSRF-TOKEN=x; path=/")]
        origin = self.headers.get("Origin")
        if origin:
            base += [("Access-Control-Allow-Origin", origin), ("Access-Control-Allow-Credentials", "true")]
        for name in ("next", "url", "redirect"):
            if name in q and path in ("/", "/login"):
                return self.send(302, "", "text/plain", base + [("Location", q[name][0])])
        if any("'" in v for vals in q.values() for v in vals):
            return self.send(500, "<html><body>SQLSTATE[42000]: Syntax error or access violation: 1064 You have an error in your SQL syntax near ''' at line 1</body></html>", headers=base)
        if path in ("/", "/products"):
            xfh = self.headers.get("X-Forwarded-Host") or "shop.test"
            return self.send(200, "<!doctype html><html><head><title>Shop</title><link rel=\"canonical\" href=\"https://%s/\"></head><body><h1>Shop</h1><p>You searched: %s</p>"
                                  "<a href=\"/products?id=7&amp;cat=2\">Chair</a><script src=\"/build/app.js\"></script><script src=\"http://cdn.example.test/x.js\"></script>"
                                  "</body></html>" % (xfh, q.get("q", [""])[0]), headers=base)
        static = {
            "/.env": ("APP_NAME=Shop\nAPP_KEY=base64:c2VjcmV0\nDB_PASSWORD=hunter2\n", "text/plain"),
            "/backup.sql": ("-- MySQL dump 10.13  Distrib 8.0\nCREATE TABLE users (id int);\n", "application/sql"),
            "/telescope": ("<!doctype html><html><head><title>Telescope - Shop</title></head><body></body></html>", "text/html"),
            "/_ignition/health-check": ("{\"can_execute_commands\":true}", "application/json"),
            "/storage/": ("<html><head><title>Index of /storage/</title></head><body><h1>Index of /storage/</h1><a href=\"logs/\">logs/</a></body></html>", "text/html"),
            "/build/app.js": ("console.log(1)\n//# sourceMappingURL=app.js.map", "application/javascript"),
            "/build/app.js.map": ("{\"version\":3,\"sources\":[\"resources/js/app.ts\"],\"mappings\":\"AAAA\"}", "application/json"),
            "/composer.json": ("{\"name\":\"acme/shop\",\"require\":{\"laravel/framework\":\"^10.0\"}}", "application/json"),
        }
        if path in static:
            return self.send(200, static[path][0], static[path][1], base)
        self.send(404, "<!doctype html><html><body>%s<p>No route for %s</p></body></html>" % (TRACE, self.path_unquoted()), headers=base)

    def path_unquoted(self):
        from urllib.parse import unquote
        return unquote(urlsplit(self.path).path)

    # ── a WordPress-like blog ───────────────────────────────
    def blog(self, path, q, hard):
        if hard:
            if path == "/":
                return self.send(200, "<!doctype html><html><head><title>Blog</title></head><body>Blog</body></html>", headers=[("X-Content-Type-Options", "nosniff")])
            return self.send(404, "<!doctype html><html><body>Not found</body></html>")
        if path == "/" and "author" in q:
            return self.send(301, "", "text/plain", [("Location", "https://blog.test/author/editor/")])
        if path == "/":
            return self.send(200, "<!doctype html><html><head><title>Blog</title><meta name=\"generator\" content=\"WordPress 6.4.2\"></head><body>Blog</body></html>")
        if path == "/xmlrpc.php":
            return self.send(405, "XML-RPC server accepts POST requests only.", "text/plain")
        static = {
            "/wp-json/wp/v2/users": (json.dumps([{"id": 1, "name": "Admin", "slug": "admin"}, {"id": 2, "name": "Ed", "slug": "editor"}]), "application/json"),
            "/readme.html": ("<!doctype html><html><body><h1>WordPress</h1><p>Semantic Personal Publishing Platform</p></body></html>", "text/html"),
            "/wp-content/debug.log": ("[18-Dec-2026 10:00:00 UTC] PHP Fatal error:  Uncaught Error: Call to undefined function foo() in /home/blog/current/wp-content/plugins/x.php:3\n", "text/plain"),
            "/wp-content/uploads/": ("<html><head><title>Index of /wp-content/uploads/</title></head><body></body></html>", "text/html"),
        }
        if path in static:
            return self.send(200, static[path][0], static[path][1])
        self.send(404, "<!doctype html><html><body>Not found</body></html>")

    # ── a JSON API ──────────────────────────────────────────
    def api(self, path, q, hard):
        if path == "/":
            return self.send(200, "{\"ok\":true}", "application/json")
        if not hard and path == "/@vite/client":
            return self.send(200, "import.meta.hot = createHotContext()", "application/javascript")
        if not hard and path == "/package.json":
            return self.send(200, "{\"name\":\"api\",\"dependencies\":{\"express\":\"4.18.0\"}}", "application/json")
        self.send(404, "{\"error\":\"not found\"}", "application/json")

    # ── one page for every address ──────────────────────────
    def spa(self, path, q, hard):
        self.send(200, "<!doctype html><html><head><title>App</title></head><body><div id=\"app\"></div></body></html>",
                  headers=[("X-Content-Type-Options", "nosniff"), ("X-Frame-Options", "DENY"), ("Content-Security-Policy", "default-src 'self'"), ("Referrer-Policy", "no-referrer")])


def serve(port, tls, old=False):
    handler = type("H", (App,), {"tls": bool(tls)})
    httpd = ThreadingHTTPServer(("127.0.0.1", port), handler)
    httpd.daemon_threads = True
    if tls:
        import warnings
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        if old:
            with warnings.catch_warnings():
                warnings.simplefilter("ignore")
                ctx.set_ciphers("ALL:@SECLEVEL=0")
                ctx.minimum_version = ssl.TLSVersion.TLSv1
        ctx.load_cert_chain(os.path.join(DIR, "cert.pem"), os.path.join(DIR, "key.pem"))
        httpd.socket = ctx.wrap_socket(httpd.socket, server_side=True)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()
    return httpd


if __name__ == "__main__":
    serve(int(sys.argv[2]), False)
    serve(int(sys.argv[3]), True)
    serve(int(sys.argv[4]), True, old=True)
    with open(os.path.join(DIR, "ready"), "w") as fh:
        fh.write(str(os.getpid()))
    threading.Event().wait()
