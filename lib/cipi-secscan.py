#!/usr/bin/env python3
"""Cipi — Security Scanner (cipi secscan): what is wrong with an app, as an attacker and as its host would see it.

    cipi-secscan.py scan    <context.json>            run a scan, write its report, update the issues
    cipi-secscan.py issues  <dir> [<filter json>]     the register of issues
    cipi-secscan.py issue   <dir> <code> <ack|fixed|false_positive|reopen> [note] [who]
    cipi-secscan.py report  <dir> <id|latest> <json|text|md|html>
    cipi-secscan.py reports <dir>
    cipi-secscan.py status  <dir>
    cipi-secscan.py errors  <context.json>            the app's own errors: what its logs say since last time

A scan is three things, and every finding of the three lands in one register:
  * Cipi's own checks, over HTTP as a visitor would (TLS, headers, cookies,
    files that should not be served, debug surfaces, what the app echoes
    back) and from the inside as only the host can (the app's settings, its
    PHP, its dependencies, its files) — chosen by the type of the app;
  * the engines Cipi packages (`cipi package`: Trivy, Gitleaks, Nuclei,
    WPScan, Nikto, Semgrep, OWASP ZAP), when installed, by profile;
  * what Cipi knows of the app's protection (certificate, WAF, backups).

Where it connects: the address in the context, which must be a loopback
address, with the app's own domain as Host and SNI. There is no way to give
it another target. Its own requests are GET, HEAD, OPTIONS and TRACE.

Issues keep their state across scans: open, ack (known), fixed, false_positive.
One that is no longer found becomes fixed; one that was fixed and is found
again is open again.

The same register holds the app's own errors (category errors), read from its
logs: one issue per error, however many times it happens; new when first
seen, fixed after a week without it, open again if it comes back. They are
not part of the security grade.
"""
import hashlib
import html as htmllib
import http.client
import ipaddress
import json
import os
import random
import re
import signal
import socket
import ssl
import stat
import string
import subprocess
import sys
import time
from urllib.parse import parse_qsl, quote, urlencode, urlsplit

UA = "cipi-secscan/1 (+https://cipi.sh/docs/secscan)"
SEVS = ["critical", "high", "medium", "low"]
WEIGHT = {"critical": 50, "high": 25, "medium": 8, "low": 2}
STATUSES = ["open", "ack", "fixed", "false_positive"]
PROFILES = ["quick", "standard", "deep", "pentest"]
KIND_LABEL = {"laravel": "Laravel", "custom": "PHP", "wordpress": "WordPress", "symfony": "Symfony", "node": "Node.js",
              "laravel-rust": "Rust", "laravel-go": "Go"}
PHP_KINDS = ("laravel", "custom", "wordpress", "symfony")
# Until when each branch gets security fixes (php.net/supported-versions, laravel.com/docs/releases).
PHP_EOL = {"5.6": "2018-12-31", "7.0": "2019-01-10", "7.1": "2019-12-01", "7.2": "2020-11-30", "7.3": "2021-12-06", "7.4": "2022-11-28",
           "8.0": "2023-11-26", "8.1": "2025-12-31", "8.2": "2026-12-31", "8.3": "2027-12-31", "8.4": "2028-12-31", "8.5": "2029-12-31"}
LARAVEL_EOL = {6: "2022-09-06", 7: "2021-03-03", 8: "2023-01-24", 9: "2024-02-06", 10: "2025-02-04", 11: "2026-03-12", 12: "2027-02-24"}
DISCLAIMER = ("An automated scan of what can be tested without harming the app. It finds the common mistakes and the known "
              "vulnerabilities; it does not replace a review of the code or a penetration test by a person.")
MAX_FINDINGS_PER_ENGINE = 200


def now_iso(t=None):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t if t is not None else time.time()))


def clip(s, n=400):
    s = "" if s is None else str(s)
    s = re.sub(r"[\x00-\x08\x0b-\x1f\x7f]", " ", s)
    return s if len(s) <= n else s[:n - 1] + "…"


def sev_rank(s):
    return SEVS.index(s) if s in SEVS else len(SEVS)


class Out:
    def __init__(self):
        self.checks, self.notes = [], []

    def add(self, cid, category, status, title, severity="low", evidence="", remedy="", ref="", key=None, source="builtin"):
        self.checks.append({"id": cid, "key": key or cid, "category": category, "status": status, "severity": severity if status == "fail" else None,
                            "title": clip(title, 200), "evidence": clip(evidence), "remedy": clip(remedy, 500), "ref": ref, "source": source})

    def test(self, bad, cid, category, severity, bad_title, ok_title, evidence="", remedy="", ref=""):
        self.add(cid, category, "fail" if bad else "pass", bad_title if bad else ok_title, severity, evidence if bad else "", remedy if bad else "", ref)
        return bad

    def skip(self, cid, category, title, why):
        self.add(cid, category, "skip", title, evidence=why)

    def ran(self):
        return {c["id"] for c in self.checks if c["status"] != "skip"}


# ── HTTP, to this server only ────────────────────────────────────
class Resp:
    __slots__ = ("status", "headers", "body", "error", "path")

    def __init__(self, status=0, headers=None, body=b"", error="", path=""):
        self.status, self.headers, self.body, self.error, self.path = status, headers or [], body, error, path

    def header(self, name):
        name = name.lower()
        for k, v in self.headers:
            if k.lower() == name:
                return v
        return ""

    def all(self, name):
        name = name.lower()
        return [v for k, v in self.headers if k.lower() == name]

    def text(self):
        return self.body.decode("utf-8", "replace")

    def is_html(self):
        head = self.body[:300].lstrip().lower()
        return "text/html" in self.header("content-type").lower() or head.startswith(b"<!doctype") or head.startswith(b"<html")


class Probe:
    def __init__(self, ctx):
        self.ip = str(ctx.get("connect") or "127.0.0.1")
        if not ipaddress.ip_address(self.ip).is_loopback:
            raise SystemExit("the scanner connects to this server only (a loopback address), not to %s" % self.ip)
        self.host = ctx["domain"]
        self.ports = {"http": int(ctx.get("http_port") or 80), "https": int(ctx.get("https_port") or 443)}
        self.scheme = "https" if ctx.get("ssl") else "http"
        self.count = 0
        self.budget = int(ctx.get("max_requests") or 400)
        # TLS 1.2 at least on the probe's own connections (an old TLS is found by openssl, below).
        # Set on the context before it is kept, where a reader of the code sees it too.
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        tls.minimum_version = ssl.TLSVersion.TLSv1_2
        tls.check_hostname = False
        tls.verify_mode = ssl.CERT_NONE
        self.tls = tls
        self.base = {}

    def request(self, path, method="GET", headers=None, scheme=None, limit=300000, timeout=10):
        scheme = scheme or self.scheme
        if self.count >= self.budget:
            return Resp(error="request budget used up", path=path)
        self.count += 1
        sock = None
        try:
            sock = socket.create_connection((self.ip, self.ports[scheme]), timeout=timeout)
            if scheme == "https":
                sock = self.tls.wrap_socket(sock, server_hostname=self.host)
            conn = http.client.HTTPConnection(self.host, self.ports[scheme], timeout=timeout)
            conn.sock = sock
            conn.putrequest(method, path, skip_host=True, skip_accept_encoding=True)
            h = {"Host": self.host, "User-Agent": UA, "Accept": "*/*", "Connection": "close"}
            h.update(headers or {})
            for k, v in h.items():
                conn.putheader(k, v)
            conn.endheaders()
            r = conn.getresponse()
            body = b"" if method == "HEAD" else r.read(limit)
            return Resp(r.status, r.getheaders(), body, path=path)
        except Exception as e:  # a refused connection, a timeout, a reply that is not HTTP
            return Resp(error="%s: %s" % (type(e).__name__, e), path=path)
        finally:
            try:
                if sock is not None:
                    sock.close()
            except Exception:
                pass

    def follow(self, path, limit=4):
        """The page a visitor ends on: redirects are followed while they stay on the app."""
        scheme, chain = self.scheme, []
        for _ in range(limit + 1):
            r = self.request(path, scheme=scheme)
            chain.append(r)
            loc = r.header("location")
            if r.status not in (301, 302, 303, 307, 308) or not loc:
                break
            u = urlsplit(loc)
            if u.netloc and u.netloc.split(":")[0].lower() != self.host.lower():
                break
            if u.scheme in ("http", "https"):
                if u.scheme == "https" and "https" not in self.ports:
                    break
                scheme = u.scheme
            path = (u.path or "/") + ("?" + u.query if u.query else "")
            if not path.startswith("/"):
                break
        return chain[-1], chain

    def baseline(self):
        tag = "".join(random.choice(string.ascii_lowercase) for _ in range(12))
        for ext in ("txt", "php", "dir"):
            p = "/cipi-secscan-%s%s" % (tag, "/" if ext == "dir" else "." + ext)
            self.base[ext] = self.request(p)
        return tag

    def catches_all(self, ext="txt"):
        b = self.base.get(ext)
        return bool(b and b.status == 200)


def rand_token(n=10):
    return "".join(random.choice(string.ascii_lowercase + string.digits) for _ in range(n))


# ── What a visitor can see ───────────────────────────────────────
def chk_up(c, p, o):
    home, chain = p.follow("/")
    c["_home"], c["_chain"] = home, chain
    if home.error and not home.status:
        o.add("up.answers", "availability", "fail", "The app does not answer", "critical", home.error,
              "Is its service running? cipi app show %s, cipi app logs %s" % (c["app"], c["app"]))
        return False
    if home.status >= 500:
        o.add("up.answers", "availability", "fail", "The home page answers %d" % home.status, "high", "GET / → %d" % home.status,
              "The app fails on its own home page: cipi app logs %s" % c["app"])
    else:
        o.add("up.answers", "availability", "pass", "The app answers (%d on its home page)" % home.status)
    if home.status == 401 and "basic" in home.header("www-authenticate").lower():
        o.notes.append("The app is behind HTTP basic auth: the tests over HTTP saw what an outsider sees — the request for a password.")
    return True


def cert_days(path):
    """Days until a certificate file expires, or None when it cannot be read."""
    try:
        return int((ssl.cert_time_to_seconds(ssl._ssl._test_decode_cert(path)["notAfter"]) - time.time()) / 86400)
    except Exception:
        return None


def chk_tls(c, p, o):
    if not c.get("ssl"):
        o.skip("tls.certificate", "transport", "Certificate", "the app has no certificate")
        return
    host, port = p.host, p.ports["https"]
    # 1. The certificate, as a browser checks it.
    ctx = ssl.create_default_context(cafile=c.get("ca_file") or None)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    try:
        with socket.create_connection((p.ip, port), timeout=10) as s:
            with ctx.wrap_socket(s, server_hostname=host) as t:
                cert, version = t.getpeercert(), t.version()
        left = int((ssl.cert_time_to_seconds(cert["notAfter"]) - time.time()) / 86400)
        if left < 7:
            o.add("tls.certificate", "transport", "fail", "The certificate expires in %d day(s)" % left, "high", "notAfter %s" % cert["notAfter"],
                  "Renewal should have happened by now: cipi ssl install %s" % c["app"])
        elif left < 21:
            o.add("tls.certificate", "transport", "fail", "The certificate expires in %d days" % left, "medium", "notAfter %s" % cert["notAfter"],
                  "Certbot renews at 30 days: see why it did not — cipi ssl install %s" % c["app"])
        else:
            o.add("tls.certificate", "transport", "pass", "The certificate is valid for %s (%d days left, %s)" % (host, left, version))
    except ssl.SSLCertVerificationError as e:
        expired = "expired" in str(e).lower()
        left = cert_days(c.get("cert_file")) if c.get("origin_ca") else None
        if left is not None and not expired:
            # Cloudflare's Origin CA: browsers never see it, Cloudflare does — only its dates matter here.
            o.test(left < 21, "tls.certificate", "transport", "high" if left < 7 else "medium", "The Cloudflare Origin CA certificate expires in %d day(s)" % left,
                   "A Cloudflare Origin CA certificate (visitors see Cloudflare's own), %d days left" % left, "%s" % c.get("cert_file"), "cipi zt origin-cert %s" % c["app"])
            expired = None
        if expired is not None:
            o.add("tls.certificate", "transport", "fail", "The certificate has expired" if expired else "Browsers do not trust the certificate",
                  "critical" if expired else "high", getattr(e, "verify_message", "") or str(e), "cipi ssl install %s" % c["app"], "CWE-295")
    except Exception as e:
        o.add("tls.certificate", "transport", "fail", "No TLS handshake on port %d" % port, "high", "%s: %s" % (type(e).__name__, e), "cipi ssl install %s" % c["app"])
        return
    # 2. Protocols nobody should still accept. They are offered on purpose, one at a time, by openssl — a handshake
    # and nothing sent — so that no context of the scanner's own ever allows them.
    old = []
    addr = ("[%s]:%d" if ":" in p.ip else "%s:%d") % (p.ip, port)
    for name, flag in (("TLS 1.0", "-tls1"), ("TLS 1.1", "-tls1_1")):
        try:
            r = subprocess.run(["openssl", "s_client", "-connect", addr, "-servername", host, flag, "-cipher", "ALL:@SECLEVEL=0", "-brief"],
                               stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10)
            if r.returncode == 0:
                old.append(name)
        except (OSError, subprocess.SubprocessError):
            pass
    o.test(bool(old), "tls.protocols", "transport", "medium", "Old TLS versions are accepted (%s)" % ", ".join(old), "Only TLS 1.2 and later are accepted",
           ", ".join(old), "nginx's ssl_protocols should be TLSv1.2 TLSv1.3", "CWE-326")
    # 3. HTTP goes to HTTPS; browsers are told to stay there.
    r = p.request("/", scheme="http")
    loc = r.header("location")
    if r.error and not r.status:
        o.skip("tls.redirect", "transport", "HTTP to HTTPS", "port %d does not answer" % p.ports["http"])
    else:
        o.test(not (r.status in (301, 302, 307, 308) and loc.lower().startswith("https://")), "tls.redirect", "transport", "medium",
               "HTTP is not redirected to HTTPS", "HTTP is redirected to HTTPS", ("GET http://%s/ → %d %s" % (host, r.status, loc)).strip(),
               "With a certificate Cipi redirects HTTP to HTTPS unless told not to: cipi ssl install %s" % c["app"], "CWE-319")
    hsts = c["_home"].header("strict-transport-security")
    m = re.search(r"max-age=(\d+)", hsts)
    age = int(m.group(1)) if m else 0
    o.test(age < 15552000, "tls.hsts", "transport", "low", "No HSTS header" if not hsts else "HSTS lasts less than six months", "HSTS is on (%s)" % hsts,
           hsts or "no Strict-Transport-Security header", "add_header Strict-Transport-Security \"max-age=31536000; includeSubDomains\" — "
           "with the Optimizer: {\"headers\":{\"Strict-Transport-Security\":\"max-age=31536000\"}}", "CWE-319")


def chk_headers(c, p, o):
    home = c["_home"]
    if not home.is_html():
        o.skip("headers.security", "headers", "Security headers", "the home page is not HTML (%s)" % (home.header("content-type") or "no type"))
    else:
        csp = home.header("content-security-policy")
        wanted = [("headers.nosniff", "low", "X-Content-Type-Options", home.header("x-content-type-options").lower() == "nosniff", "nosniff", "CWE-693"),
                  ("headers.frame", "medium", "X-Frame-Options", bool(home.header("x-frame-options")) or "frame-ancestors" in csp.lower(), "SAMEORIGIN (or frame-ancestors in the CSP)", "CWE-1021"),
                  ("headers.csp", "low", "Content-Security-Policy", bool(csp), "a policy of the app's own", "CWE-693"),
                  ("headers.referrer", "low", "Referrer-Policy", bool(home.header("referrer-policy")), "strict-origin-when-cross-origin", "CWE-200")]
        for cid, sev, name, ok, value, ref in wanted:
            o.test(not ok, cid, "headers", sev, "No %s header" % name, "%s is set" % name, "GET %s → no %s" % (home.path, name),
                   "Send %s: %s — from the app, or for every page with the Optimizer (cipi optimizer %s)" % (name, value, c["app"]), ref)
    leaks = []
    server, powered = home.header("server"), home.header("x-powered-by")
    if re.search(r"\d", server):
        leaks.append("Server: %s" % server)
    if powered:
        leaks.append("X-Powered-By: %s" % powered)
    o.test(bool(leaks), "headers.version", "headers", "low", "The server says what it runs, with versions", "No version in the response headers", "; ".join(leaks),
           "cipi ini set expose_php=Off --app=%s, and server_tokens off in nginx" % c["app"], "CWE-200")
    # Cookies of the pages a visitor crosses.
    weak = []
    for r in c["_chain"]:
        for line in r.all("set-cookie"):
            name = line.split("=", 1)[0].strip()
            attrs = [a.strip().lower() for a in line.split(";")[1:]]
            miss = []
            if c.get("ssl") and "secure" not in attrs:
                miss.append("Secure")
            if "httponly" not in attrs and name.upper() not in ("XSRF-TOKEN", "CSRFTOKEN", "CSRF-TOKEN"):
                miss.append("HttpOnly")
            if not any(a.startswith("samesite") for a in attrs):
                miss.append("SameSite")
            if miss and name not in [w[0] for w in weak]:
                weak.append((name, miss))
    o.test(bool(weak), "cookies.flags", "headers", "medium" if any("HttpOnly" in m or "Secure" in m for _, m in weak) else "low",
           "Cookies without %s" % ", ".join(sorted({x for _, m in weak for x in m})), "Cookies carry Secure, HttpOnly and SameSite",
           "; ".join("%s: no %s" % (n, "/".join(m)) for n, m in weak[:6]),
           "Laravel: SESSION_SECURE_COOKIE=true, SESSION_HTTP_ONLY=true, SESSION_SAME_SITE=lax — elsewhere, the framework's session settings", "CWE-614")
    if c.get("ssl") and home.is_html():
        mixed = re.findall(r"<(?:script|iframe|link)\b[^>]*?(?:src|href)=[\"'](http://[^\"']+)", home.text(), re.I)
        mixed = [m for m in mixed if "://www.w3.org/" not in m]
        o.test(bool(mixed), "headers.mixed", "headers", "low", "The HTTPS page loads scripts or styles over HTTP", "No script or style is loaded over HTTP",
               ", ".join(mixed[:4]), "Load them over https://", "CWE-319")


def chk_cors(c, p, o):
    probe = "https://cipi-secscan.invalid"
    r = p.request("/", headers={"Origin": probe})
    acao, acac = r.header("access-control-allow-origin"), r.header("access-control-allow-credentials").lower() == "true"
    if acao == probe and acac:
        o.add("cors.origin", "headers", "fail", "Any website may read this app as the visitor (CORS reflects the Origin, with credentials)", "high",
              "Origin: %s → Access-Control-Allow-Origin: %s, Access-Control-Allow-Credentials: true" % (probe, acao),
              "Answer Access-Control-Allow-Origin only to the origins you list (Laravel: config/cors.php allowed_origins)", "CWE-942")
    elif acao == "*" and acac:
        o.add("cors.origin", "headers", "fail", "CORS answers * together with credentials", "medium", "Access-Control-Allow-Origin: *, Access-Control-Allow-Credentials: true",
              "List the origins, or drop supports_credentials", "CWE-942")
    elif acao == probe:
        o.add("cors.origin", "headers", "fail", "CORS reflects any Origin", "low", "Origin: %s → Access-Control-Allow-Origin: %s" % (probe, acao),
              "List the origins that may call the app", "CWE-942")
    else:
        o.add("cors.origin", "headers", "pass", "CORS does not answer to an unknown origin")


def chk_host(c, p, o):
    fake = "cipi-secscan-%s.invalid" % rand_token(6)
    r = p.request("/", headers={"X-Forwarded-Host": fake, "X-Host": fake, "Forwarded": "host=%s" % fake})
    hit = fake in r.header("location") or fake.encode() in r.body
    o.test(hit, "host.forwarded", "injection", "medium", "The app builds its links from a header the visitor sends (X-Forwarded-Host)",
           "Links are not built from a forwarded host header", "X-Forwarded-Host: %s is found in %s" % (fake, "the Location header" if fake in r.header("location") else "the page"),
           "Trust forwarded headers from your proxies only (Laravel: TrustProxies with their addresses, not *) — it is how password-reset links get poisoned", "CWE-644")
    t = p.request("/", method="TRACE")
    o.test(t.status == 200 and b"TRACE" in t.body[:200], "http.trace", "headers", "low", "TRACE is answered", "TRACE is refused", "TRACE / → %d" % t.status,
           "Refuse it in nginx: if ($request_method = TRACE) { return 405; }", "CWE-16")


SQL_DUMP = rb"(?i)(-- (MySQL|MariaDB) dump|CREATE TABLE|INSERT INTO|PostgreSQL database dump)"
KEYFILE = rb"-----BEGIN [A-Z ]*PRIVATE KEY-----"
ENVFILE = rb"(?m)^[A-Z][A-Z0-9_]{2,}\s*=\s*\S"
# path, severity, what it means, signature of a real hit (None: a 200 where a made-up file is not), flags (h: an HTML page is the hit), kinds
EXPOSED = [
    ("/.env", "critical", "The environment file (.env) can be downloaded: its passwords and keys with it", ENVFILE, "", None),
    ("/.env.backup", "critical", "A copy of the .env can be downloaded", ENVFILE, "", None),
    ("/.env.bak", "critical", "A copy of the .env can be downloaded", ENVFILE, "", None),
    ("/.env.old", "critical", "A copy of the .env can be downloaded", ENVFILE, "", None),
    ("/.env.save", "critical", "A copy of the .env can be downloaded", ENVFILE, "", None),
    ("/.env.local", "critical", "A copy of the .env can be downloaded", ENVFILE, "", None),
    ("/.env.production", "critical", "A copy of the .env can be downloaded", ENVFILE, "", None),
    ("/.env.example", "low", ".env.example can be read (the names of the app's settings)", ENVFILE, "", None),
    ("/.git/HEAD", "high", "The Git repository can be read (.git): the source code with it", rb"^(ref: refs/|[0-9a-f]{40}\s)", "", None),
    ("/.git/config", "high", "The Git repository can be read (.git): the source code with it", rb"\[(core|remote)", "", None),
    ("/.svn/entries", "high", "A Subversion folder (.svn) can be read", rb"^(\d+\s*\n|<\?xml)", "", None),
    ("/.DS_Store", "low", "A .DS_Store can be read (the names of the files beside it)", rb"^\x00\x00\x00\x01Bud1", "", None),
    ("/auth.json", "critical", "Composer's auth.json can be downloaded: the credentials of private repositories", rb"\"(http-basic|github-oauth|gitlab-token|bearer)\"", "", PHP_KINDS),
    ("/composer.json", "low", "composer.json can be read (what the app is built with)", rb"\"require\"\s*:", "", PHP_KINDS),
    ("/composer.lock", "low", "composer.lock can be read (every package, with its version)", rb"\"packages\"\s*:", "", PHP_KINDS),
    ("/vendor/composer/installed.json", "medium", "The vendor folder is served", rb"\"(packages|name)\"\s*:", "", PHP_KINDS),
    ("/vendor/phpunit/phpunit/src/Util/PHP/eval-stdin.php", "critical", "PHPUnit's eval-stdin.php is reachable: it runs the code it is sent (CVE-2017-9841)", None, "", PHP_KINDS),
    ("/phpinfo.php", "high", "phpinfo() is public: paths, settings and environment of the server", rb"(phpinfo\(\)|<title>PHP \d|PHP Version)", "h", PHP_KINDS),
    ("/info.php", "high", "phpinfo() is public: paths, settings and environment of the server", rb"(phpinfo\(\)|<title>PHP \d|PHP Version)", "h", PHP_KINDS),
    ("/adminer.php", "medium", "Adminer (database administration) is public", rb"(?i)adminer", "h", PHP_KINDS),
    ("/phpmyadmin/", "medium", "phpMyAdmin is public", rb"(?i)phpmyadmin", "h", PHP_KINDS),
    ("/package.json", "low", "package.json can be read (what the app is built with)", rb"\"(dependencies|devDependencies|scripts)\"\s*:", "", None),
    ("/.npmrc", "high", "An .npmrc can be read: a registry token may be in it", rb"(_authToken|registry\s*=)", "", None),
    ("/backup.sql", "critical", "A database dump can be downloaded", SQL_DUMP, "", None),
    ("/dump.sql", "critical", "A database dump can be downloaded", SQL_DUMP, "", None),
    ("/database.sql", "critical", "A database dump can be downloaded", SQL_DUMP, "", None),
    ("/db.sql", "critical", "A database dump can be downloaded", SQL_DUMP, "", None),
    ("/{host}.sql", "critical", "A database dump can be downloaded", SQL_DUMP, "", None),
    ("/backup.zip", "critical", "A backup archive can be downloaded", rb"^PK\x03\x04", "", None),
    ("/www.zip", "critical", "A backup archive can be downloaded", rb"^PK\x03\x04", "", None),
    ("/{host}.zip", "critical", "A backup archive can be downloaded", rb"^PK\x03\x04", "", None),
    ("/backup.tar.gz", "critical", "A backup archive can be downloaded", rb"^\x1f\x8b", "", None),
    ("/{host}.tar.gz", "critical", "A backup archive can be downloaded", rb"^\x1f\x8b", "", None),
    ("/id_rsa", "critical", "A private key can be downloaded", KEYFILE, "", None),
    ("/.ssh/id_rsa", "critical", "A private key can be downloaded", KEYFILE, "", None),
    ("/.aws/credentials", "critical", "AWS credentials can be downloaded", rb"aws_(access_key_id|secret_access_key)", "", None),
    ("/.htpasswd", "high", "A password file (.htpasswd) can be read", rb"(?m)^[^:\s<]{1,64}:[$A-Za-z0-9./]{8,}", "", None),
    ("/sftp-config.json", "high", "An editor's SFTP settings can be read: a host and its password", rb"\"(password|host|remote_path)\"\s*:", "", None),
    ("/.vscode/sftp.json", "high", "An editor's SFTP settings can be read: a host and its password", rb"\"(password|host|remotePath)\"\s*:", "", None),
    ("/docker-compose.yml", "low", "docker-compose.yml can be read", rb"(?m)^(services|version)\s*:", "", None),
    ("/storage/logs/laravel.log", "high", "The application log can be read", rb"\[\d{4}-\d\d-\d\d[ T]\d\d:\d\d:\d\d[^\]]*\] \w+\.[A-Z]+:", "", ("laravel", "custom")),
    ("/var/log/prod.log", "high", "The application log can be read", rb"\[\d{4}-\d\d-\d\dT[^\]]+\] \w+\.[A-Z]+:", "", ("symfony",)),
    ("/wp-config.php.bak", "critical", "A copy of wp-config.php can be downloaded: the database password with it", rb"DB_PASSWORD", "", ("wordpress",)),
    ("/wp-config.php~", "critical", "A copy of wp-config.php can be downloaded: the database password with it", rb"DB_PASSWORD", "", ("wordpress",)),
    ("/wp-config.php.save", "critical", "A copy of wp-config.php can be downloaded: the database password with it", rb"DB_PASSWORD", "", ("wordpress",)),
    ("/wp-config.old", "critical", "A copy of wp-config.php can be downloaded: the database password with it", rb"DB_PASSWORD", "", ("wordpress",)),
    ("/wp-config.txt", "critical", "A copy of wp-config.php can be downloaded: the database password with it", rb"DB_PASSWORD", "", ("wordpress",)),
    ("/wp-content/debug.log", "high", "WordPress' debug log can be read", rb"PHP (Notice|Warning|Fatal error|Deprecated|Parse error)", "", ("wordpress",)),
    ("/server-status", "low", "A server status page is public", rb"(Apache Server Status|Active connections:)", "h", None),
    ("/metrics", "low", "Prometheus metrics are public", rb"(?m)^# (HELP|TYPE) \S+", "", None),
]
# What a framework's own tools leave reachable.
SURFACES = [
    ("/_ignition/health-check", "critical", "Ignition answers: the app runs with APP_DEBUG=true, and its error pages show code and settings", rb"can_execute_commands", "", ("laravel",)),
    ("/telescope", "high", "Laravel Telescope is public: requests, queries, jobs and mail of the app", rb"(?i)<title>[^<]*telescope", "h", ("laravel",)),
    ("/horizon", "high", "Laravel Horizon is public: the queues, their jobs and their payloads", rb"(?i)<title>[^<]*horizon", "h", ("laravel",)),
    ("/pulse", "medium", "Laravel Pulse is public", rb"(?i)<title>[^<]*pulse", "h", ("laravel",)),
    ("/log-viewer", "high", "A log viewer is public", rb"(?i)<title>[^<]*log.?viewer", "h", ("laravel",)),
    ("/_debugbar/open", "high", "Laravel Debugbar answers: stored requests can be read", rb"^\s*[\[{]", "", ("laravel",)),
    ("/_profiler", "high", "Symfony's profiler is public: requests, settings and routes of the app", rb"(?i)(symfony profiler|sf-toolbar|profiler/search)", "h", ("symfony",)),
    ("/_profiler/phpinfo", "high", "Symfony's profiler shows phpinfo()", rb"PHP Version", "h", ("symfony",)),
    ("/app_dev.php", "high", "The development front controller (app_dev.php) answers", rb"(?i)(sf-toolbar|symfony)", "h", ("symfony",)),
    ("/wp-admin/install.php", "critical", "WordPress is not installed yet: whoever opens this page first becomes its administrator", rb"(?i)(id=\"setup\"|language-chooser|wp-language)", "h", ("wordpress",)),
    ("/readme.html", "low", "WordPress' readme.html is served (it tells the version)", rb"(?i)wordpress", "h", ("wordpress",)),
    ("/@vite/client", "high", "A Vite development server answers in place of the built app", rb"(?i)(import\.meta\.hot|vite)", "", ("node", "laravel")),
    ("/_next/static/development/_buildManifest.js", "high", "Next.js runs in development mode", rb"__BUILD_MANIFEST", "", ("node",)),
    ("/debug/pprof/", "high", "Go's profiler (pprof) is public: memory and goroutines of the process", rb"(?i)(pprof|goroutine|heap)", "h", ("laravel-go",)),
    ("/debug/vars", "medium", "Go's expvar is public: command line and memory of the process", rb"\"(memstats|cmdline)\"", "", ("laravel-go",)),
]


def _hit(p, r, sig, flags):
    if r.status != 200:
        return False
    if sig is None:
        ext = "php" if r.path.endswith(".php") else "txt"
        return not p.catches_all(ext)
    if "h" not in flags and r.is_html():
        return False
    return re.search(sig, r.body[:65536]) is not None


def chk_exposed(c, p, o):
    kind, host, found, tried = c["kind"], p.host, 0, 0
    for cid, table, cat in (("exposure.files", EXPOSED, "exposure"), ("surface.debug", SURFACES, "exposure")):
        n = 0
        for path, sev, what, sig, flags, kinds in table:
            if kinds and kind not in kinds:
                continue
            path = path.replace("{host}", host)
            r = p.request(path, limit=70000)
            n += 1
            if _hit(p, r, sig, flags):
                found += 1
                fix = ("Take it out of the web root; until then refuse it: cipi shield %s block add %s" % (c["app"], path)) if cid == "exposure.files" else \
                    ("A tool for development or for you alone: turn it off in production, or put it behind its own login (Telescope, Horizon and Pulse have a gate for that). "
                     "Until then, only your address: cipi shield %s ip allow '%s*' <your address>" % (c["app"], path.rstrip("/")))
                o.add(cid, cat, "fail", what, sev, "GET %s → 200, %d bytes%s" % (path, len(r.body), " (%s)" % r.header("content-type") if r.header("content-type") else ""),
                      fix, "CWE-538" if cid == "exposure.files" else "CWE-489", key="%s:%s" % (cid.split(".")[0], path))
        tried += n
        if n and not any(x["id"] == cid and x["status"] == "fail" for x in o.checks):
            o.add(cid, cat, "pass", ("None of %d files that should never be served can be downloaded" if cid == "exposure.files"
                                     else "None of %d development and admin tools answers") % n)
        elif not n:
            o.skip(cid, cat, "Development tools", "none is known for this type of app")
    # Folders that list their files.
    dirs = {"laravel": ["/storage/", "/build/", "/vendor/"], "wordpress": ["/wp-content/uploads/", "/wp-includes/", "/wp-content/plugins/"],
            "symfony": ["/bundles/", "/build/", "/uploads/"]}.get(kind, []) + ["/uploads/", "/assets/", "/images/", "/files/", "/backup/", "/backups/"]
    listed = []
    for d in dict.fromkeys(dirs):
        r = p.request(d, limit=20000)
        if r.status == 200 and re.search(rb"(?i)<title>Index of /|<h1>Index of /|Directory listing for ", r.body):
            listed.append(d)
    o.test(bool(listed), "exposure.listing", "exposure", "medium", "Folders list their files to anyone", "No folder lists its files", ", ".join(listed),
           "autoindex off in nginx (Cipi's default): look for a location that turns it on", "CWE-548")


ERR_SIGNS = [rb"Whoops, looks like something went wrong", rb"Stack trace:", rb"<b>(Fatal error|Warning|Notice|Parse error)</b>:", rb"Illuminate\\\\?[A-Z]\w+\\\\", rb"Symfony\\\\Component\\\\",
             rb"#\d+ /[\w./-]+\.php\(\d+\)", rb" in /home/[\w./-]+\.php", rb"Traceback \(most recent call last\)", rb"goroutine \d+ \[", rb"thread '[^']+' panicked at",
             rb"at [\w$.]+ \(/[\w./-]+\.js:\d+:\d+\)", rb"ErrorException", rb"Call to undefined (function|method)"]
SQL_SIGNS = [rb"SQLSTATE\[", rb"You have an error in your SQL syntax", rb"mysqli?_(fetch|query|num_rows)", rb"Warning: (mysqli?|pg)_", rb"pg_query\(\)", rb"PG::SyntaxError",
             rb"unterminated quoted string", rb"SQLite3?::", rb"ORA-\d{5}", rb"Unclosed quotation mark", rb"quoted string not properly terminated", rb"near \"'\": syntax error"]


def _signs(body, signs):
    for s in signs:
        m = re.search(s, body)
        if m:
            return m.group(0).decode("utf-8", "replace")
    return ""


def chk_input(c, p, o):
    tag = c["_tag"]
    # Errors that tell too much.
    pages = [p.base.get("txt"), p.request("/?id[]=%27&page=-1&%00=1"), p.request("/index.php/%27%22cipi-secscan")]
    told = ""
    for r in pages:
        if r is not None and r.body:
            told = _signs(r.body, ERR_SIGNS)
            if told:
                told = "GET %s → %d: “%s”" % (r.path, r.status, told)
                break
    o.test(bool(told), "errors.disclosure", "injection", "high", "Error pages show the code's own messages: paths, classes, stack traces", "Errors do not show the code's own messages", told,
           "Turn debugging off (Laravel APP_DEBUG=false, Symfony APP_ENV=prod, WordPress WP_DEBUG_DISPLAY=false, PHP display_errors=Off)", "CWE-209")
    # What the app echoes back as it came.
    mark = "cs%s\"><x y=" % tag[:6]
    enc = quote(mark, safe="")
    hits = []
    for path, where in (("/?q=%s&s=%s&search=%s&query=%s&name=%s&lang=%s" % ((enc,) * 6), "a parameter of the home page (q, s, search, query, name, lang)"),
                        ("/cipi-secscan-%s" % enc, "the address itself, on the page for one that does not exist")):
        r = p.request(path)
        if r.is_html() and mark.encode() in r.body:
            hits.append(where)
    o.test(bool(hits), "input.reflected", "injection", "medium", "What a visitor sends is written back into the page as it came (the opening for cross-site scripting)",
           "Input is not written back into the page unescaped", "; ".join(hits) + " — a marker with quotes and angle brackets came back unescaped",
           "Escape output where it is printed ({{ }} in Blade and Twig, esc_html() in WordPress), and turn the WAF on: cipi shield %s waf block" % c["app"], "CWE-79")
    # A quote in a parameter that reaches the database.
    urls = ["/?id=1%27&page=1%27&cat=1%27&p=1%27&product=1%27"]
    if c["_home"].is_html():
        for href in re.findall(r"href=[\"']([^\"'#]+\?[^\"'#]+)", c["_home"].text())[:40]:
            u = urlsplit(htmllib.unescape(href))
            if u.netloc and u.netloc.split(":")[0].lower() != p.host.lower():
                continue
            qs = parse_qsl(u.query, keep_blank_values=True)[:6]
            if not qs or not (u.path or "/").startswith("/"):
                continue
            urls.append((u.path or "/") + "?" + urlencode([(k, "1'") for k, _ in qs]))
            if len(urls) >= 5:
                break
    told = ""
    for path in dict.fromkeys(urls):
        r = p.request(path)
        s = _signs(r.body, SQL_SIGNS)
        if s:
            told = "GET %s → %d: “%s”" % (path, r.status, s)
            break
    o.test(bool(told), "input.sql", "injection", "high", "A quote in a parameter breaks a database query (the sign of SQL injection)", "A quote in a parameter breaks no query", told,
           "Bind parameters, never build the query from the input; meanwhile the WAF: cipi shield %s waf block" % c["app"], "CWE-89")
    # Redirects to wherever the link says.
    target = "https://cipi-secscan.invalid/x"
    hit = ""
    for path in ("/?next=", "/?url=", "/?redirect=", "/?return=", "/?return_to=", "/login?next=", "/login?redirect=", "/redirect?url=", "/out?url="):
        r = p.request(path + quote(target, safe=""))
        if r.status in (301, 302, 303, 307, 308) and urlsplit(r.header("location")).netloc == "cipi-secscan.invalid":
            hit = "GET %s… → %d Location: %s" % (path, r.status, r.header("location"))
            break
    o.test(bool(hit), "input.redirect", "injection", "medium", "The app redirects to any address a link names (open redirect)", "No parameter redirects to another site", hit,
           "Redirect only to paths of the app, or to hosts you list", "CWE-601")
    # Source maps beside the scripts.
    maps = []
    if c["_home"].is_html():
        for src in re.findall(r"<script[^>]+src=[\"']([^\"']+\.js)(?:\?[^\"']*)?[\"']", c["_home"].text())[:12]:
            u = urlsplit(src)
            if u.netloc and u.netloc.split(":")[0].lower() != p.host.lower():
                continue
            if not u.path.startswith("/"):
                continue
            r = p.request(u.path + ".map", limit=4000)
            if r.status == 200 and re.search(rb"\"(sources|mappings)\"\s*:", r.body):
                maps.append(u.path + ".map")
            if len(maps) >= 2:
                break
        o.test(bool(maps), "exposure.sourcemaps", "exposure", "low", "Source maps are public: the scripts' original source", "No source map is served beside the scripts",
               ", ".join(maps), "Build without source maps, or do not deploy the .map files", "CWE-540")


def chk_wordpress_http(c, p, o):
    r = p.request("/xmlrpc.php")
    on = r.status == 405 or b"XML-RPC server accepts POST requests only" in r.body
    o.test(on, "wp.xmlrpc", "wordpress", "low", "XML-RPC is on: passwords can be guessed by the hundred in one request", "XML-RPC does not answer", "GET /xmlrpc.php → %d" % r.status,
           "Unless an app of yours uses it: cipi shield %s block add /xmlrpc.php" % c["app"], "CWE-307")
    users = []
    r = p.request("/wp-json/wp/v2/users")
    if r.status == 200:
        try:
            users = [u.get("slug") for u in json.loads(r.text()) if isinstance(u, dict) and u.get("slug")]
        except ValueError:
            users = []
    how = "GET /wp-json/wp/v2/users" if users else ""
    if not users:
        r = p.request("/?author=1")
        m = re.search(r"/author/([^/?#]+)", r.header("location"))
        if r.status in (301, 302) and m:
            users, how = [m.group(1)], "GET /?author=1"
    o.test(bool(users), "wp.users", "wordpress", "low", "The login names of the site's users can be listed", "User names cannot be listed",
           "%s → %d name(s)" % (how, len(users)), "cipi shield %s block add '/wp-json/wp/v2/users*' — and refuse ?author= in the theme or with a security plugin" % c["app"], "CWE-200")
    m = re.search(r"<meta name=[\"']generator[\"'] content=[\"']WordPress ([\d.]+)", c["_home"].text()) if c["_home"].is_html() else None
    o.test(bool(m), "wp.generator", "wordpress", "low", "The pages tell the WordPress version", "The pages do not tell the WordPress version",
           "generator: WordPress %s" % (m.group(1) if m else ""), "remove_action('wp_head', 'wp_generator');", "CWE-200")


# ── What only the host can see ───────────────────────────────────
def read_file(path, limit=2000000):
    """A regular file of bounded size, or None — never through a link."""
    try:
        st = os.lstat(path)
        if not stat.S_ISREG(st.st_mode) or st.st_size > limit:
            return None
        with open(path, "rb") as fh:
            return fh.read(limit)
    except OSError:
        return None


def read_env(path):
    raw, out = read_file(path, 1000000), {}
    if raw is None:
        return None
    for line in raw.decode("utf-8", "replace").splitlines():
        m = re.match(r"^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$", line)
        if m:
            v = m.group(2)
            if len(v) >= 2 and v[0] == v[-1] and v[0] in "\"'":
                v = v[1:-1]
            else:
                v = re.sub(r"\s+#.*$", "", v)
            out[m.group(1)] = v
    return out


def truthy(v):
    return str(v or "").strip().lower() in ("1", "true", "on", "yes")


def walk(root, max_entries=20000, max_depth=6, skip=("vendor", "node_modules", ".git", "target")):
    n = 0
    root = root.rstrip("/")
    for base, dirs, files in os.walk(root, followlinks=False):
        depth = base[len(root):].count("/")
        dirs[:] = [] if depth >= max_depth else [d for d in dirs if d not in skip and not os.path.islink(os.path.join(base, d))]
        for name in dirs + files:
            n += 1
            if n > max_entries:
                return
            yield os.path.join(base, name)


def chk_php(c, o):
    v = str(c.get("php") or "")
    eol = PHP_EOL.get(v)
    today = time.strftime("%Y-%m-%d", time.gmtime())
    if not v:
        o.skip("php.version", "platform", "PHP version", "the app's PHP is not known")
    elif eol and eol < today:
        o.add("php.version", "platform", "fail", "PHP %s gets no security fixes any more (since %s)" % (v, eol), "high", "the app runs on PHP %s" % v,
              "cipi app edit %s --php=<a supported version> (cipi php list)" % c["app"], "CWE-1104")
    elif eol and (time.mktime(time.strptime(eol, "%Y-%m-%d")) - time.time()) < 90 * 86400:
        o.add("php.version", "platform", "fail", "PHP %s gets its last security fixes on %s" % (v, eol), "low", "the app runs on PHP %s" % v,
              "Plan the move: cipi app edit %s --php=<a later version>" % c["app"], "CWE-1104")
    else:
        o.add("php.version", "platform", "pass", "PHP %s is a supported version" % v)
    shown = ""
    for path in (c.get("php_fpm_pool") or "", os.path.join(c.get("webroot") or "/nonexistent", ".user.ini")):
        raw = read_file(path, 300000) if path else None
        if raw and re.search(rb"(?mi)^\s*(php_(admin_)?(flag|value)\[display_errors\]|display_errors)\s*=\s*(on|1|true|stdout)\b", raw):
            shown = path
    o.test(bool(shown), "php.display-errors", "platform", "medium", "PHP prints its errors into the pages (display_errors)", "PHP does not print its errors into the pages",
           "display_errors is on in %s" % shown, "cipi ini set display_errors=Off --app=%s" % c["app"], "CWE-209")


def chk_laravel(c, o):
    env = read_env(c.get("env_file") or "")
    if env is None:
        o.skip("laravel.env", "laravel", "The app's .env", "it could not be read (%s)" % (c.get("env_file") or "no path"))
    else:
        o.test(truthy(env.get("APP_DEBUG")), "laravel.debug", "laravel", "critical", "APP_DEBUG is on: an error page shows the code, the queries and the environment",
               "APP_DEBUG is off", "APP_DEBUG=%s in the .env" % env.get("APP_DEBUG", ""), "cipi app env %s --set=APP_DEBUG=false" % c["app"], "CWE-489")
        o.test(not (env.get("APP_KEY") or "").strip(), "laravel.key", "laravel", "critical", "APP_KEY is empty: sessions and encrypted data are not protected", "APP_KEY is set",
               "APP_KEY is empty in the .env", "cipi app artisan %s key:generate --force (it signs everyone out)" % c["app"], "CWE-321")
        e = (env.get("APP_ENV") or "production").lower()
        o.test(e in ("local", "dev", "development", "testing"), "laravel.environment", "laravel", "low", "APP_ENV is %s on a server" % e, "APP_ENV is %s" % e,
               "APP_ENV=%s" % e, "cipi app env %s --set=APP_ENV=production" % c["app"], "CWE-489")
        if c.get("ssl"):
            o.test(str(env.get("SESSION_SECURE_COOKIE", "")).lower() in ("false", "0"), "laravel.session-secure", "laravel", "medium",
                   "The session cookie is also sent over HTTP (SESSION_SECURE_COOKIE=false)", "The session cookie is not forced onto HTTP", "SESSION_SECURE_COOKIE=false",
                   "cipi app env %s --set=SESSION_SECURE_COOKIE=true" % c["app"], "CWE-614")
    lock = read_file(os.path.join(c.get("release") or "/nonexistent", "composer.lock"), 30000000)
    major, ver = None, ""
    if lock:
        try:
            for pkg in json.loads(lock.decode("utf-8", "replace")).get("packages", []):
                if pkg.get("name") == "laravel/framework":
                    ver = str(pkg.get("version", "")).lstrip("v")
                    major = int(ver.split(".")[0])
        except (ValueError, TypeError, AttributeError):
            major = None
    if major is None:
        o.skip("laravel.version", "laravel", "Laravel's version", "no laravel/framework in composer.lock")
    else:
        eol = LARAVEL_EOL.get(major)
        o.test(bool(eol) and eol < time.strftime("%Y-%m-%d", time.gmtime()), "laravel.version", "laravel", "medium",
               "Laravel %d gets no security fixes any more (since %s)" % (major, eol or ""), "Laravel %s still gets security fixes" % ver, "laravel/framework %s" % ver,
               "Upgrade to a supported major (laravel.com/docs/releases)", "CWE-1104")


def chk_symfony(c, o):
    env = read_env(c.get("env_file") or "")
    if env is None:
        o.skip("symfony.env", "symfony", "The app's .env", "it could not be read")
        return
    e = (env.get("APP_ENV") or "prod").lower()
    o.test(e in ("dev", "test") or truthy(env.get("APP_DEBUG")), "symfony.debug", "symfony", "critical", "The app runs in debug (APP_ENV=%s%s): the profiler and detailed errors are on"
           % (e, ", APP_DEBUG=1" if truthy(env.get("APP_DEBUG")) else ""), "APP_ENV is %s, without debug" % e, "APP_ENV=%s" % e,
           "cipi app env %s --set=APP_ENV=prod --unset=APP_DEBUG" % c["app"], "CWE-489")
    secret = (env.get("APP_SECRET") or "").strip()
    weak = (not secret) or secret.lower() in ("thistokenisnotsosecretchangeit", "changeme", "!changeme!", "secret") or len(secret) < 16
    o.test(weak, "symfony.secret", "symfony", "high", "APP_SECRET is empty, short or a default: signed URLs and remember-me cookies can be forged", "APP_SECRET is set",
           "APP_SECRET is %s" % ("empty" if not secret else "%d characters" % len(secret)), "cipi app env %s --set=APP_SECRET=$(openssl rand -hex 32)" % c["app"], "CWE-321")


def chk_wordpress(c, o, run):
    env = read_env(c.get("env_file") or "") or {}
    dbg = truthy(env.get("WP_DEBUG")) and str(env.get("WP_DEBUG_DISPLAY", "true")).lower() not in ("false", "0")
    o.test(dbg, "wp.debug", "wordpress", "medium", "WP_DEBUG prints errors into the pages", "WP_DEBUG does not print into the pages", "WP_DEBUG=true, WP_DEBUG_DISPLAY not false",
           "cipi app env %s --set=WP_DEBUG_DISPLAY=false (keep WP_DEBUG_LOG for the log)" % c["app"], "CWE-209")
    edit_off = truthy(env.get("DISALLOW_FILE_MODS")) or truthy(env.get("DISALLOW_FILE_EDIT"))
    o.test(not edit_off, "wp.file-edit", "wordpress", "low", "Plugins and themes can be edited from wp-admin: an administrator's password is enough to run code",
           "Files cannot be edited from wp-admin", "neither DISALLOW_FILE_MODS nor DISALLOW_FILE_EDIT is true", "cipi app env %s --set=DISALLOW_FILE_EDIT=true" % c["app"], "CWE-94")
    salts = ["AUTH_KEY", "SECURE_AUTH_KEY", "LOGGED_IN_KEY", "NONCE_KEY", "AUTH_SALT", "SECURE_AUTH_SALT", "LOGGED_IN_SALT", "NONCE_SALT"]
    if any(k in env for k in salts):
        bad = [k for k in salts if len(env.get(k, "")) < 32 or "put your unique phrase here" in env.get(k, "")]
        o.test(bool(bad), "wp.salts", "wordpress", "high", "Keys and salts are missing, short or the sample ones: login cookies can be forged", "Keys and salts are set",
               ", ".join(bad), "New ones: https://api.wordpress.org/secret-key/1.1/salt/ → cipi app env %s" % c["app"], "CWE-321")
    # Code where only uploads should be.
    up = os.path.join(c.get("wp_content") or "/nonexistent", "uploads")
    if os.path.isdir(up):
        php = [f for f in walk(up, 40000, 8, skip=()) if re.search(r"\.(php\d?|phtml|phar)$", f, re.I)][:8]
        o.test(bool(php), "wp.uploads-code", "wordpress", "high", "There are PHP files among the uploads: what a break-in leaves behind", "No PHP file among the uploads",
               ", ".join(os.path.relpath(f, up) for f in php), "Read them before deleting them (they tell how someone got in); then cipi scan %s, and cipi shield %s harden" % (c["app"], c["app"]), "CWE-434")
    else:
        o.skip("wp.uploads-code", "wordpress", "Code among the uploads", "no uploads folder at %s" % up)
    wp = (c.get("engines") or {}).get("wp")
    core = c.get("wp_core") or ""
    if not wp or not core:
        o.skip("wp.updates", "wordpress", "Updates of WordPress, plugins and themes", "WP-CLI is not installed (cipi package install wp-cli)")
        return
    base = [wp, "--path=" + core, "--skip-plugins", "--skip-themes", "--no-color"]
    rc, out, err, _, _ = run("app", base + ["core", "check-update", "--format=json"], 90)
    try:
        upd = json.loads(out) if out.strip() else []
    except ValueError:
        upd = None
    if upd is None or (rc != 0 and not out.strip()):
        o.skip("wp.updates", "wordpress", "Updates of WordPress, plugins and themes", "WP-CLI did not answer: %s" % clip(err or out, 160))
        return
    minor = [u for u in upd if u.get("update_type") == "minor"]
    o.test(bool(upd), "wp.updates", "wordpress", "high" if minor else "medium", "WordPress has an update waiting (%s)" % ", ".join(str(u.get("version")) for u in upd[:3]),
           "WordPress is up to date", "; ".join("%s (%s)" % (u.get("version"), u.get("update_type")) for u in upd[:3]),
           "A maintenance or security release should not wait: wp core update, as the app's user" if minor else "wp core update, after a backup", "CWE-1104")
    for what in ("plugin", "theme"):
        rc, out, err, _, _ = run("app", base + [what, "list", "--format=json", "--fields=name,status,update,version,update_version"], 90)
        try:
            rows = json.loads(out) if out.strip() else []
        except ValueError:
            rows = []
        stale = [r for r in rows if r.get("update") == "available"]
        for r in stale[:60]:
            o.add("wp.%s-updates" % what, "wordpress", "fail", "The %s “%s” has an update waiting (%s → %s)" % (what, r.get("name"), r.get("version"), r.get("update_version")),
                  "medium", "%s %s is %s" % (what, r.get("name"), r.get("status")), "wp %s update %s, as the app's user — updates of plugins are how most WordPress sites get fixed" % (what, r.get("name")),
                  "CWE-1104", key="wp:%s:%s" % (what, r.get("name")))
        if not stale:
            o.add("wp.%s-updates" % what, "wordpress", "pass", "Every %s is up to date (%d)" % (what, len(rows)))
        if what == "plugin":
            idle = [r.get("name") for r in rows if r.get("status") == "inactive"]
            o.test(bool(idle), "wp.inactive-plugins", "wordpress", "low", "Plugins that are installed and not active (%d): their code can still be reached" % len(idle),
                   "No inactive plugin is left installed", ", ".join(str(i) for i in idle[:10]), "wp plugin delete <name>", "CWE-1104")


def chk_node(c, o):
    env = read_env(c.get("env_file") or "")
    if env is not None and "NODE_ENV" in env:
        e = env.get("NODE_ENV", "").lower()
        o.test(e not in ("production", "prod"), "node.environment", "node", "low", "NODE_ENV is %s on a server" % (e or "empty"), "NODE_ENV is production", "NODE_ENV=%s" % e,
               "cipi app env %s --set=NODE_ENV=production" % c["app"], "CWE-489")


def chk_files(c, o):
    rel = c.get("release") or ""
    envf = c.get("env_file") or ""
    try:
        st = os.lstat(envf)
        o.test(bool(st.st_mode & 0o004), "files.env-mode", "files", "medium", "The .env can be read by every user of the server", "The .env is not readable by other users",
               "%s is mode %o" % (envf, stat.S_IMODE(st.st_mode)), "chmod 640 %s" % envf, "CWE-732")
    except OSError:
        o.skip("files.env-mode", "files", "The .env's permissions", "no .env at %s" % (envf or "(no path)"))
    if not rel or not os.path.isdir(rel):
        o.skip("files.writable", "files", "Files anyone can write", "no release at %s" % (rel or "(no path)"))
        return
    loose = []
    for f in walk(os.path.realpath(rel)):
        try:
            st = os.lstat(f)
        except OSError:
            continue
        if not stat.S_ISLNK(st.st_mode) and st.st_mode & 0o002 and not st.st_mode & stat.S_ISVTX:
            loose.append(os.path.relpath(f, os.path.realpath(rel)))
            if len(loose) >= 6:
                break
    o.test(bool(loose), "files.writable", "files", "medium", "Files or folders of the release can be written by every user of the server", "Nothing in the release is world-writable",
           ", ".join(loose), "chmod o-w on them — a 777 is never what an app needs here: its own user runs it", "CWE-732")
    web = c.get("webroot") or ""
    risky = []
    if web and os.path.isdir(web):
        for f in walk(os.path.realpath(web), 8000, 3):
            name = os.path.basename(f)
            if re.search(r"(?i)(\.sql(\.gz)?$|^adminer[\w.-]*\.php$|\.(php|inc|conf|config|ya?ml|json|env)\.(bak|old|orig|save|swp)$|\.(php|env)~$|^\.env\.[\w.-]+$)", name) and name != ".env.example":
                risky.append(os.path.relpath(f, os.path.realpath(web)))
            elif name in ("phpinfo.php", "info.php"):
                raw = read_file(f, 20000) or b""
                if b"phpinfo" in raw:
                    risky.append(os.path.relpath(f, os.path.realpath(web)))
            if len(risky) >= 8:
                break
        o.test(bool(risky), "files.webroot", "files", "medium", "Dumps, copies or admin tools sit in the web root", "No dump, copy of a config or admin tool sits in the web root",
               ", ".join(risky), "Delete them, or move them out of %s" % web, "CWE-538")


def chk_posture(c, o):
    pos = c.get("posture") or {}
    o.test(not c.get("ssl"), "posture.https", "protection", "high", "The app has no certificate: it is served over HTTP", "The app is served over HTTPS", "no certificate installed",
           "cipi ssl install %s" % c["app"], "CWE-319")
    waf = pos.get("waf")
    if waf is None:
        o.skip("posture.waf", "protection", "Web application firewall", "its state is not known")
    elif waf == "block":
        o.add("posture.waf", "protection", "pass", "The WAF blocks what it reads as an attack")
    elif waf == "detect":
        o.add("posture.waf", "protection", "pass", "The WAF is detecting (it writes down what it would block, and blocks nothing yet)")
    else:
        o.add("posture.waf", "protection", "fail", "No WAF in front of the app", "low", "cipi shield %s waf is off" % c["app"],
              "A start that locks nobody out: cipi shield %s harden — then waf block once its findings are clean" % c["app"], "CWE-693")
    if pos.get("rate_limits") is not None:
        o.test(not pos.get("rate_limits"), "posture.rate-limit", "protection", "low", "No rate limit on any path: a login form can be tried without end",
               "Rate limits are set (%s)" % pos.get("rate_limits"), "cipi shield %s has no rate rule" % c["app"], "cipi shield %s harden (it limits the login forms)" % c["app"], "CWE-307")
    if pos.get("malware_scan") is not None:
        o.test(not pos.get("malware_scan"), "posture.malware-scan", "protection", "low", "The nightly malware and integrity scan is off", "The nightly malware and integrity scan is on",
               "cipi scan is not enabled", "cipi scan enable", "CWE-693")
    if pos.get("backups") is not None:
        o.test(not pos.get("backups"), "posture.backups", "protection", "medium", "No backup is configured: an incident here cannot be undone", "Backups are configured",
               "no backup destination", "cipi backup configure", "CWE-693")


# ── The engines Cipi packages ────────────────────────────────────
class Runner:
    def __init__(self, ctx):
        self.ctx = ctx

    def __call__(self, who, cmd, timeout, cwd=None, env=None):
        """who: app (the app's own user), scan (the scanner's user), net (the scanner's user, the app's domains pinned to this server)."""
        prefix = list(self.ctx.get("as_" + who) or [])
        e = {"PATH": "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin", "LANG": "C.UTF-8", "HOME": self.ctx.get("home_" + who) or "/nonexistent",
             "NO_COLOR": "1", "PDCP_DISABLE_UPDATE_CHECK": "true", "SEMGREP_SEND_METRICS": "off"}
        for k in ("HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "https_proxy", "http_proxy", "no_proxy", "SSL_CERT_FILE"):
            if os.environ.get(k):
                e[k] = os.environ[k]
        e.update(env or {})
        t0 = time.time()
        try:
            pr = subprocess.Popen(prefix + cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, stdin=subprocess.DEVNULL, cwd=cwd or "/", env=e, start_new_session=True)
        except OSError as ex:
            return 127, "", str(ex), 0.0, False
        try:
            out, err = pr.communicate(timeout=timeout)
            timed = False
        except subprocess.TimeoutExpired:
            try:
                os.killpg(pr.pid, signal.SIGKILL)
            except OSError:
                pass
            out, err = pr.communicate()
            timed = True
        return pr.returncode, out.decode("utf-8", "replace"), err.decode("utf-8", "replace"), round(time.time() - t0, 1), timed


def load_json(path, limit=80000000):
    raw = read_file(path, limit)
    if raw is None:
        return None
    try:
        return json.loads(raw.decode("utf-8", "replace"))
    except ValueError:
        return None


def norm_sev(s, default="medium"):
    s = str(s or "").strip().lower()
    return {"critical": "critical", "high": "high", "error": "high", "medium": "medium", "moderate": "medium", "warning": "medium", "low": "low", "info": "low",
            "informational": "low", "unknown": "low", "negligible": "low"}.get(s, default)


def ver_key(v):
    return tuple(int(x) for x in re.findall(r"\d+", str(v))[:4])


def dep_finding(find, source, pkg, target, vulns):
    """One issue for a package, whatever the number of its advisories: the fix is one update."""
    vulns = sorted(vulns, key=lambda v: sev_rank(v["severity"]))
    installed = vulns[0].get("installed", "")
    major = ver_key(installed)[:1]
    need, other = [], 0
    for v in vulns:
        fixes = [f.strip() for f in re.split(r"[,|]", v.get("fixed") or "") if f.strip()]
        same = sorted((f for f in fixes if major and ver_key(f)[:1] == major), key=ver_key)
        if same:
            need.append(same[0])
        elif fixes:
            other += 1
    if need:
        remedy = "Update %s to %s or later" % (pkg, max(need, key=ver_key))
        if other:
            remedy += " — %d of them are fixed only in a later major version" % other
    elif other:
        remedy = "Update %s: the fixes are in a later major version (%s)" % (pkg, vulns[0].get("fixed"))
    else:
        remedy = "No fixed version yet: see the advisories"
    ids = [v["id"] for v in vulns if v["id"]]
    cves = [i for i in ids if i.upper().startswith("CVE-")]
    n = len(vulns)
    find(source, "dependencies", vulns[0]["severity"], "%s %s: %d known vulnerabilit%s, the worst %s" % (pkg, installed.lstrip("v"), n, "y" if n == 1 else "ies", vulns[0]["severity"]),
         "%s%s%s" % (", ".join(ids[:6]), " and %d more" % (len(ids) - 6) if len(ids) > 6 else "", " — in %s" % target if target else ""), remedy, (cves or ids or [""])[0], "dep:%s" % pkg)


def eng_trivy(c, run, work, find):
    names = ["composer.json", "composer.lock", "package.json", "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "Cargo.toml", "Cargo.lock", "go.mod", "go.sum"]
    dest = os.path.join(work, "lock")
    copied = []
    for n in names:
        raw = read_file(os.path.join(c.get("release") or "/nonexistent", n), 40000000)
        if raw is not None:
            with open(os.path.join(dest, n), "wb") as fh:
                fh.write(raw)
            os.chmod(os.path.join(dest, n), 0o644)
            copied.append(n)
    if not any(n.endswith((".lock", "-lock.json", ".yaml", "go.mod")) for n in copied):
        return None, "the release has no lock file (composer.lock, package-lock.json, Cargo.lock, go.mod…)"
    out = os.path.join(work, "out", "trivy.json")
    rc, so, se, secs, timed = run("scan", [c["engines"]["trivy"], "fs", "--scanners", "vuln", "--format", "json", "--output", out, "--cache-dir",
                                           os.path.join(c.get("home_scan") or work, ".cache", "trivy"), "--quiet", "--skip-dirs", "node_modules", dest], c["_t"]["trivy"])
    data = load_json(out)
    if data is None:
        return None, "timed out" if timed else clip(se or so or "no report written", 200)
    pkgs = {}
    for res in data.get("Results") or []:
        target = os.path.basename(str(res.get("Target") or ""))
        for v in res.get("Vulnerabilities") or []:
            pkg = str(v.get("PkgName") or "")
            if pkg:
                pkgs.setdefault((pkg, target), []).append({"id": str(v.get("VulnerabilityID") or ""), "severity": norm_sev(v.get("Severity"), "low"),
                                                           "installed": str(v.get("InstalledVersion") or ""), "fixed": str(v.get("FixedVersion") or "")})
    for (pkg, target), vulns in pkgs.items():
        dep_finding(find, "trivy", pkg, target, vulns)
    return "%d lock file(s)" % len([n for n in copied if not n.endswith((".json", ".toml")) or n.endswith("-lock.json")]), ""


def eng_composer(c, run, work, find):
    rel = c.get("release") or ""
    if not os.path.isfile(os.path.join(rel, "composer.lock")):
        return None, "the release has no composer.lock"
    rc, so, se, secs, timed = run("app", [c["engines"]["composer"], "audit", "--locked", "--format=json", "--no-interaction", "--no-plugins"], c["_t"]["composer"], cwd=rel)
    try:
        data = json.loads(so[so.index("{"):]) if "{" in so else None
    except ValueError:
        data = None
    if data is None:
        return None, "timed out" if timed else clip(se or so or "no output", 200)
    adv = data.get("advisories") or {}
    installed = {}
    try:
        for pk in json.loads((read_file(os.path.join(rel, "composer.lock"), 30000000) or b"{}").decode("utf-8", "replace")).get("packages", []):
            installed[pk.get("name")] = str(pk.get("version") or "")
    except (ValueError, AttributeError):
        installed = {}
    for pkg, rows in (adv.items() if isinstance(adv, dict) else []):
        vulns = []
        for a in (rows.values() if isinstance(rows, dict) else rows or []):
            # ">=10.0,<10.48.23|>=11.0,<11.31" → the versions that end each affected range are the fixes
            fixed = ", ".join(re.findall(r"<\s*([0-9][\w.\-]*)", str(a.get("affectedVersions") or "")))
            vulns.append({"id": str(a.get("cve") or a.get("advisoryId") or ""), "severity": norm_sev(a.get("severity"), "high"), "installed": installed.get(pkg, ""), "fixed": fixed})
        if vulns:
            dep_finding(find, "composer", pkg, "composer.lock", vulns)
    return "composer audit", ""


GITLEAKS_CFG = """[extend]
useDefault = true
[allowlist]
description = "what holds secrets by design, and what is not the app's own code"
paths = ['''(^|/)\\.env(\\..*)?$''', '''(^|/)vendor/''', '''(^|/)node_modules/''', '''(^|/)storage/''', '''(^|/)var/(cache|log)/''', '''(^|/)\\.git/''',
         '''(^|/)target/''', '''(^|/)public/build/''', '''(^|/)wp-(admin|includes)/''', '''\\.(min\\.js|map|lock)$''', '''(^|/)package-lock\\.json$''']
"""


def eng_gitleaks(c, run, work, find):
    rel = os.path.realpath(c.get("release") or "/nonexistent")
    if not os.path.isdir(rel):
        return None, "no release"
    cfg, out = os.path.join(work, "src", "gitleaks.toml"), os.path.join(work, "src", "gitleaks.json")
    with open(cfg, "w") as fh:
        fh.write(GITLEAKS_CFG)
    os.chmod(cfg, 0o644)
    rc, so, se, secs, timed = run("app", [c["engines"]["gitleaks"], "detect", "--source", rel, "--no-git", "--redact", "--config", cfg, "--report-format", "json",
                                          "--report-path", out, "--exit-code", "0", "--no-banner"], c["_t"]["gitleaks"])
    data = load_json(out)
    if data is None:
        return None, "timed out" if timed else clip(se or so or "no report written", 200)
    for row in data if isinstance(data, list) else []:
        f = os.path.relpath(str(row.get("File") or ""), rel) if str(row.get("File") or "").startswith("/") else str(row.get("File") or "")
        rule = str(row.get("RuleID") or "secret")
        find("gitleaks", "secrets", "high", "A secret is written in the code: %s" % (row.get("Description") or rule), "%s, line %s (rule %s)" % (f, row.get("StartLine", "?"), rule),
             "Take it out of the code and into the .env (cipi app env %s) — and change it: it is in the repository's history" % c["app"], "CWE-798", "secret:%s:%s" % (rule, f))
    return "the release's source", ""


def eng_semgrep(c, run, work, find):
    rel = os.path.realpath(c.get("release") or "/nonexistent")
    if not os.path.isdir(rel):
        return None, "no release"
    cfg = {"laravel": "p/php", "custom": "p/php", "wordpress": "p/php", "symfony": "p/php", "node": "p/javascript", "laravel-rust": "p/rust", "laravel-go": "p/golang"}.get(c["kind"], "p/default")
    out = os.path.join(work, "src", "semgrep.json")
    cmd = [c["engines"]["semgrep"], "scan", "--config", cfg, "--json", "--quiet", "--metrics", "off", "--output", out]
    for x in ("vendor", "node_modules", "storage", "var", "target", "public/build", "wp-admin", "wp-includes", "*.min.js"):
        cmd += ["--exclude", x]
    rc, so, se, secs, timed = run("app", cmd + [rel], c["_t"]["semgrep"])
    data = load_json(out)
    if data is None:
        return None, "timed out" if timed else clip(se or so or "no report written", 200)
    for row in data.get("results") or []:
        extra = row.get("extra") or {}
        f = os.path.relpath(str(row.get("path") or ""), rel) if str(row.get("path") or "").startswith("/") else str(row.get("path") or "")
        cid = str(row.get("check_id") or "semgrep")
        line = (row.get("start") or {}).get("line", "?")
        cwe = (extra.get("metadata") or {}).get("cwe") or ""
        cwe = cwe[0] if isinstance(cwe, list) and cwe else cwe
        find("semgrep", "code", norm_sev(extra.get("severity"), "medium"), clip(extra.get("message") or cid, 180), "%s, line %s (rule %s)" % (f, line, cid.split(".")[-1]),
             "Read the lines the rule points at: a rule reads patterns, not intent", str(cwe).split(":")[0] if cwe else "", "code:%s:%s:%s" % (cid, f, line))
    return cfg, ""


def _url(c):
    return "%s://%s" % ("https" if c.get("ssl") else "http", c["domain"])


def eng_nuclei(c, run, work, find):
    tags = {"laravel": "laravel,php", "custom": "php", "wordpress": "wordpress,wp,php", "symfony": "symfony,php", "node": "nodejs,express,nextjs,js",
            "laravel-rust": "rust", "laravel-go": "golang,go"}.get(c["kind"], "")
    tags = "misconfig,exposure,takeover,%s" % tags if c["profile"] == "standard" else "misconfig,exposure,takeover,default-login,cve,vuln,owasp,xss,sqli,lfi,rce,ssrf,%s" % tags
    out = os.path.join(work, "out", "nuclei.jsonl")
    tpl = os.path.join(c.get("home_net") or work, "nuclei-templates")
    if not os.path.isdir(os.path.join(tpl, "http")):
        return None, "its templates are not there yet: cipi secscan tools update"
    # -ni: no out-of-band server of a third party is contacted; templates that break things, flood or guess passwords are left out.
    cmd = [c["engines"]["nuclei"], "-duc", "-nc", "-ni", "-ud", tpl, "-u", _url(c), "-tags", tags.strip(","), "-etags", "intrusive,dos,fuzz,bruteforce,brute-force",
           "-severity", "low,medium,high,critical", "-rate-limit", "30", "-c", "5", "-timeout", "8", "-retries", "0", "-silent", "-jsonl", "-o", out]
    rc, so, se, secs, timed = run("net", cmd, c["_t"]["nuclei"])
    raw = read_file(out, 80000000)
    if raw is None and rc != 0:
        return None, "timed out" if timed else clip(se or so or "no output", 200)
    for line in (raw or b"").decode("utf-8", "replace").splitlines():
        try:
            row = json.loads(line)
        except ValueError:
            continue
        info = row.get("info") or {}
        tid = str(row.get("template-id") or row.get("templateID") or "template")
        at = str(row.get("matched-at") or row.get("host") or "")
        where = urlsplit(at).path or "/"
        if where in (c.get("_found_paths") or ()):
            continue   # Cipi's own check found that address already: one issue, not two
        cves = ((info.get("classification") or {}).get("cve-id")) or []
        refs = [r for r in (info.get("reference") or []) if isinstance(r, str)][:2] if isinstance(info.get("reference"), list) else []
        find("nuclei", "templates", norm_sev(info.get("severity"), "low"), clip(info.get("name") or tid, 160), "%s (template %s)" % (re.sub(r"^https?://[^/]+", "", at) or "/", tid),
             clip(str(info.get("remediation") or "").strip() or ("See %s" % ", ".join(refs) if refs else ""), 300),
             str(cves[0]).upper() if cves else "", "nuclei:%s:%s" % (tid, hashlib.md5(urlsplit(at).path.encode()).hexdigest()[:8]))
    return ("%s%s" % (tags, ", stopped at its time limit" if timed else "")), ""


def eng_wpscan(c, run, work, find):
    out = os.path.join(work, "out", "wpscan.json")
    cmd = [c["engines"]["wpscan"], "--url", _url(c), "--format", "json", "--output", out, "--no-update", "--no-banner", "--throttle", "300", "--enumerate", "vp,vt,cb,dbe", "--force"]
    rc, so, se, secs, timed = run("net", cmd, c["_t"]["wpscan"])
    data = load_json(out)
    if not isinstance(data, dict):
        return None, "timed out" if timed else clip(se or so or "no report written", 200)

    def vulns(component, rows):
        for v in rows or []:
            cves = (v.get("references") or {}).get("cve") or []
            score = (v.get("cvss") or {}).get("score")
            try:
                sev = "critical" if float(score) >= 9 else "high" if float(score) >= 7 else "medium" if float(score) >= 4 else "low"
            except (TypeError, ValueError):
                sev = "high"
            title = "%s — %s" % (component, v.get("title") or "known vulnerability")
            find("wpscan", "wordpress", sev, clip(title, 180), "fixed in %s" % v.get("fixed_in") if v.get("fixed_in") else "no fixed version listed",
                 "Update %s%s" % (component, " to %s" % v.get("fixed_in") if v.get("fixed_in") else ""), "CVE-%s" % str(cves[0]).replace("CVE-", "") if cves else "",
                 "wpscan:vuln:%s" % hashlib.sha1(title.encode()).hexdigest()[:12])
    ver = data.get("version") or {}
    vulns("WordPress %s" % ver.get("number", ""), ver.get("vulnerabilities"))
    theme = data.get("main_theme") or {}
    vulns("theme %s" % theme.get("slug", ""), theme.get("vulnerabilities"))
    for section in ("plugins", "themes"):
        for slug, comp in (data.get(section) or {}).items():
            if isinstance(comp, dict):
                vulns("%s %s" % (section[:-1], slug), comp.get("vulnerabilities"))
    for i, f in enumerate(data.get("interesting_findings") or []):
        if isinstance(f, dict) and f.get("type") in ("config_backups", "db_exports", "debug_log", "backup_db", "upload_directory_listing", "full_path_disclosure", "duplicator_installer_log", "tmm_db_migrate"):
            find("wpscan", "wordpress", "high" if f.get("type") in ("config_backups", "db_exports", "backup_db") else "medium", clip(f.get("to_s") or f.get("type"), 180),
                 re.sub(r"^https?://[^/]+", "", str(f.get("url") or "")), "Remove it from the site", "", "wpscan:%s:%s" % (f.get("type"), hashlib.md5(str(f.get("url")).encode()).hexdigest()[:8]))
    note = "" if (data.get("vuln_api") or {}).get("plan") or ver.get("vulnerabilities") is not None and not (data.get("vuln_api") or {}).get("error") else \
        "without a WPScan API token it lists no vulnerabilities (cipi secscan wpscan-token)"
    if data.get("scan_aborted"):
        return None, clip(data.get("scan_aborted"), 200)
    return note or "plugins, themes, backups", ""


def eng_nikto(c, run, work, find):
    out = os.path.join(work, "out", "nikto.json")
    rc, so, se, secs, timed = run("net", [c["engines"]["nikto"], "-h", _url(c), "-Format", "json", "-output", out, "-nointeractive", "-maxtime", str(max(60, c["_t"]["nikto"] - 30))], c["_t"]["nikto"])
    data = load_json(out)
    if data is None:
        return None, "timed out" if timed else clip(se or so or "no report written", 200)
    if isinstance(data, list):
        rows = [v for host in data if isinstance(host, dict) for v in (host.get("vulnerabilities") or [])] or [r for r in data if isinstance(r, dict) and ("msg" in r or "message" in r)]
    else:
        rows = data.get("vulnerabilities") or []
    for row in rows[:120]:
        msg = str(row.get("msg") or row.get("message") or "").strip()
        if not msg:
            continue
        low = any(x in msg.lower() for x in ("server banner", "allowed http methods", "retrieved x-powered-by", "uncommon header", "no cgi directories", "header is not"))
        find("nikto", "server", "low" if low else "medium", clip(msg, 180), "%s %s" % (row.get("method") or "GET", row.get("url") or row.get("uri") or "/"),
             "Nikto reads signatures: confirm by hand before acting", "", "nikto:%s:%s" % (row.get("id") or "x", hashlib.sha1(msg.encode()).hexdigest()[:10]))
    return "signatures of the web server", ""


def eng_zap(c, run, work, find):
    out, home = os.path.join(work, "out", "zap.json"), os.path.join(work, "out", "zap-home")
    rc, so, se, secs, timed = run("net", [c["engines"]["zap"], "-dir", home, "-cmd", "-quickurl", _url(c), "-quickout", out, "-quickprogress", "-silent"], c["_t"]["zap"])
    data = load_json(out)
    if data is None:
        return None, "timed out" if timed else clip(se or so or "no report written", 200)
    sites = data.get("site") if isinstance(data, dict) else None
    sites = sites if isinstance(sites, list) else [sites or data]
    for site in sites:
        for a in (site or {}).get("alerts") or []:
            risk = str(a.get("riskcode") or "0")
            if risk == "0":
                continue
            inst = (a.get("instances") or [{}])[0]
            where = re.sub(r"^https?://[^/]+", "", str(inst.get("uri") or a.get("url") or "")) or "/"
            find("zap", "active-scan", {"3": "high", "2": "medium", "1": "low"}.get(risk, "low"), clip(a.get("name") or a.get("alert") or "ZAP alert", 160),
                 "%s %s%s — %d place(s)" % (inst.get("method") or "GET", where, " (%s)" % inst.get("param") if inst.get("param") else "", len(a.get("instances") or [])),
                 clip(re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", str(a.get("solution") or ""))).strip(), 400), "CWE-%s" % a.get("cweid") if str(a.get("cweid") or "-1") not in ("-1", "0", "") else "",
                 "zap:%s" % (a.get("pluginid") or hashlib.sha1(str(a.get("name")).encode()).hexdigest()[:8]))
    return "spider and active scan", ""


ENGINES = [
    # id, label, package, least profile, kinds, function
    ("trivy", "Trivy — known vulnerabilities in the dependencies", "sec-trivy", "standard", None, eng_trivy),
    ("composer", "composer audit — known vulnerabilities in the PHP packages", "", "standard", PHP_KINDS, eng_composer),
    ("gitleaks", "Gitleaks — secrets written in the code", "sec-gitleaks", "standard", None, eng_gitleaks),
    ("nuclei", "Nuclei — templates of misconfigurations and known flaws", "sec-nuclei", "standard", None, eng_nuclei),
    ("wpscan", "WPScan — WordPress, its plugins and themes", "sec-wpscan", "standard", ("wordpress",), eng_wpscan),
    ("nikto", "Nikto — the web server's known weaknesses", "sec-nikto", "deep", None, eng_nikto),
    ("semgrep", "Semgrep — the code, read for dangerous patterns", "sec-semgrep", "deep", None, eng_semgrep),
    ("zap", "OWASP ZAP — a spider and an active scan: it submits forms", "sec-zap", "pentest", None, eng_zap),
]


def run_engines(c, o, work):
    run, states = Runner(c), []
    level = PROFILES.index(c["profile"])
    defaults = {"trivy": 300, "composer": 120, "gitleaks": 300, "nuclei": 600 if c["profile"] == "standard" else 1500, "wpscan": 600, "nikto": 660, "semgrep": 900, "zap": 2400}
    c["_t"] = {k: int((c.get("timeouts") or {}).get(k) or v) for k, v in defaults.items()}
    have = c.get("engines") or {}
    c["_found_paths"] = {x["key"].split(":", 1)[1] for x in o.checks if x["status"] == "fail" and x["key"].startswith(("exposure:/", "surface:/"))}
    for eid, label, pkg, least, kinds, fn in ENGINES:
        st = {"id": eid, "label": label, "package": pkg or None, "ran": False, "findings": 0, "seconds": 0, "note": ""}
        if kinds and c["kind"] not in kinds:
            continue
        if level < PROFILES.index(least):
            st["note"] = "not part of the %s profile (from %s)" % (c["profile"], least)
        elif eid == "composer" and have.get("trivy"):
            continue  # Trivy reads the same composer.lock, and the others'
        elif not have.get(eid):
            st["note"] = "not installed%s" % (" — cipi package install %s" % pkg if pkg else "")
        else:
            n0, t0 = len(o.checks), time.time()

            def find(source, category, severity, title, evidence, remedy, ref, key, _n=[0]):
                _n[0] += 1
                if _n[0] <= MAX_FINDINGS_PER_ENGINE:
                    o.add("engine." + source, category, "fail", title, severity, evidence, remedy, ref, key=key, source=source)
            try:
                what, why = fn(c, run, work, find)
            except Exception as e:  # an engine that breaks is one engine less, not a scan less
                what, why = None, "%s: %s" % (type(e).__name__, e)
            st["seconds"] = round(time.time() - t0, 1)
            if what is None:
                st["note"] = clip(why, 240)
                del o.checks[n0:]
            else:
                st["ran"], st["note"] = True, what
                # One finding a key: a tool may say the same thing of several places.
                seen, kept = set(), []
                for ch in o.checks[n0:]:
                    if ch["key"] not in seen:
                        seen.add(ch["key"])
                        kept.append(ch)
                kept.sort(key=lambda x: sev_rank(x["severity"]))
                o.checks[n0:] = kept
                st["findings"] = len(kept)
        states.append(st)
    return states


# ── The register ─────────────────────────────────────────────────
def load_register(d, app):
    reg = load_json(os.path.join(d, "issues.json")) or {}
    reg.setdefault("prefix", re.sub(r"[^A-Z0-9]", "", app.upper())[:6] or "APP")
    reg.setdefault("next", 1)
    reg.setdefault("issues", {})
    return reg


def save_json(path, data):
    tmp = "%s.tmp.%d" % (path, os.getpid())
    with open(tmp, "w") as fh:
        json.dump(data, fh, separators=(",", ":"))
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)


def event(issue, what, note="", who=""):
    h = issue.setdefault("history", [])
    h.append({k: v for k, v in (("at", now_iso()), ("event", what), ("note", note), ("by", who)) if v})
    del h[:-30]


def update_register(reg, o, engines, report_id):
    issues, new, reopened, fixed = reg["issues"], [], [], []
    ran_checks = o.ran()
    ran_sources = {e["id"] for e in engines if e["ran"]} | {"builtin"}
    seen = set()
    for ch in o.checks:
        if ch["status"] != "fail":
            continue
        k = ch["key"]
        seen.add(k)
        it = issues.get(k)
        if it is None:
            it = issues[k] = {"code": "%s-%d" % (reg["prefix"], reg["next"]), "key": k, "status": "open", "first_seen": now_iso(), "seen": 0, "reopened": 0, "note": ""}
            reg["next"] += 1
            event(it, "found")
            new.append(it["code"])
        elif it["status"] == "fixed":
            it["status"] = "open"
            it["reopened"] = it.get("reopened", 0) + 1
            event(it, "reopened", "found again by a scan")
            reopened.append(it["code"])
        it.update({"check": ch["id"], "category": ch["category"], "title": ch["title"], "severity": ch["severity"], "evidence": ch["evidence"], "remedy": ch["remedy"],
                   "ref": ch["ref"], "source": ch["source"], "last_seen": now_iso(), "last_report": report_id, "seen": it.get("seen", 0) + 1})
        ch["issue"], ch["issue_status"], ch["new"] = it["code"], it["status"], it["code"] in new
    for k, it in issues.items():
        if k in seen or it["status"] not in ("open", "ack"):
            continue
        # Fixed only if what found it looked again and did not find it. Trivy reads the composer.lock
        # that composer audit reads, so it can speak for composer's findings — not the other way round.
        src = it.get("source")
        looked = it.get("check") in ran_checks if src == "builtin" else bool({"composer": {"composer", "trivy"}}.get(src, {src}) & ran_sources)
        if looked:
            it["status"] = "fixed"
            it["fixed_at"] = now_iso()
            event(it, "fixed", "no longer found by a scan")
            fixed.append(it["code"])
    return new, reopened, fixed


def grade(score):
    return "A" if score >= 90 else "B" if score >= 80 else "C" if score >= 65 else "D" if score >= 50 else "E" if score >= 30 else "F"


def counts(issues):
    """Open security issues by severity. The app's own errors (category errors) are counted apart."""
    out = {s: 0 for s in SEVS}
    for it in issues:
        if it.get("status") in ("open", "ack") and it.get("severity") in out and it.get("category") != "errors":
            out[it["severity"]] += 1
    return out


def errors_open(issues):
    return len([it for it in issues if it.get("category") == "errors" and it.get("status") in ("open", "ack")])


# ── The app's own errors, from its logs ──────────────────────────
LOG_FORMATS = {
    # [2026-12-18 10:00:00] production.ERROR: message {"exception":"[object] (App\\X(code: 0): message at /path/File.php:42)
    "laravel": re.compile(r"^\[(\d{4}-\d\d-\d\d[ T][\d:]{8})[^\]]*\] \w+\.(EMERGENCY|ALERT|CRITICAL|ERROR): (.*)$"),
    # [2026-12-18T10:00:00.123456+00:00] request.CRITICAL: Uncaught PHP Exception App\X: "msg" at File.php line 42 {…}
    "symfony": re.compile(r"^\[(\d{4}-\d\d-\d\dT[\d:]{8})[^\]]*\] \w+\.(EMERGENCY|ALERT|CRITICAL|ERROR): (.*)$"),
    # [18-Dec-2026 10:00:00 UTC] PHP Fatal error:  Uncaught Error: … in /path/file.php:3
    "php": re.compile(r"^\[(\d\d-\w{3}-\d{4} [\d:]{8})[^\]]*\] (PHP (?:Fatal error|Parse error|Recoverable fatal error)|WordPress database error)[: ]+(.*)$"),
    # 2026/12/18 10:00:00 [error] 123#123: *45 message, client: …
    "nginx": re.compile(r"^(\d{4}/\d\d/\d\d [\d:]{8}) \[(error|crit|alert|emerg)\] \d+#\d+: (?:\*\d+ )?(.*)$"),
}
GENERIC_ERR = re.compile(r"(?i)(\bpanic[:(]|\bfatal\b|\bunhandled\w*|\buncaught\b|\b\w*(?:Error|Exception)\b[:(]|\blevel=(?:error|fatal)\b|\"level\":\"(?:error|fatal)\"|\bERROR\b|thread '[^']+' panicked)")
NGINX_KEEP = re.compile(r"(FastCGI sent in stderr|PHP (Fatal|Parse) error|upstream timed out|connect\(\) (to \S+ )?failed|no live upstreams|upstream prematurely closed|worker_connections are not enough|Primary script unknown)")
MAX_LOG_BYTES = 20000000


def err_fingerprint(text):
    """What makes two log lines the same error: the message without what changes each time."""
    t = re.sub(r"\{\"(?:exception|userId|context)\".*$", "", text)
    t = re.sub(r"(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b", "<id>", t)
    t = re.sub(r"\b0x[0-9a-fA-F]+\b|\b[0-9a-f]{16,}\b", "<hex>", t)
    t = re.sub(r"/releases/\d+/", "/current/", t)
    t = re.sub(r"(?<![\w.])\d+(?:\.\d+)*(?![\w])", "N", t)
    t = re.sub(r"'[^']{0,200}'|\"[^\"]{0,200}\"", "'…'", t)
    return re.sub(r"\s+", " ", t).strip()[:220]


def err_parse(fmt, line):
    """(level, title, where) of a line that is an error, or None."""
    line = line.rstrip("\n")[:2000]
    if fmt == "generic":
        if not GENERIC_ERR.search(line) or re.search(r"(?i)\b(0 errors|no errors?|error_log|errors?=0)\b", line):
            return None
        msg = re.sub(r"^\S*\d{4}-\d\d-\d\d[T ][\d:.,]+\S*\s*", "", line)
        return ("high" if re.search(r"(?i)panic|fatal", msg) else "medium"), msg, ""
    m = LOG_FORMATS[fmt].match(line)
    if not m:
        return None
    level, msg = m.group(2), m.group(3)
    if fmt == "nginx":
        if not NGINX_KEEP.search(msg):
            return None
        php = re.search(r"PHP message: (PHP (?:Fatal|Parse) error[^\"]*)", msg)
        req = re.search(r"request: \"([A-Z]+ [^ \"]{1,120})", msg)
        if php:
            return "high", php.group(1), req.group(1) if req else ""
        short = re.split(r", client: | while ", msg)[0]
        return "high", "nginx: %s" % short, req.group(1) if req else ""
    where = ""
    w = re.search(r" (?:at|in) ((?:/[\w.@-]+)+\.\w+)(?::| line |\()(\d+)", msg)
    if w:
        where = "%s:%s" % (re.sub(r"^.*/(?:current|releases/\d+)/", "", w.group(1)), w.group(2))
    cls = re.search(r"\(([A-Za-z_\\][\w\\]*(?:Exception|Error)[\w\\]*)\(code: ", msg) or re.search(r"Uncaught (?:PHP Exception )?([A-Za-z_\\][\w\\]*)", msg)
    head = re.sub(r"\s*\{\"(?:exception|userId|context)\".*$", "", msg)
    name = cls.group(1).replace("\\\\", "\\") if cls else ""   # the class is JSON in the log: its backslashes are doubled
    title = ("%s: %s" % (name, head) if name and name not in head and cls.group(1) not in head else head)
    return ("high" if level in ("EMERGENCY", "ALERT", "CRITICAL") or "Fatal" in level or "Parse" in level else "medium"), title, where


def cmd_errors(ctx_path):
    c = load_json(ctx_path)
    if not isinstance(c, dict) or not c.get("app") or not c.get("dir"):
        sys.stderr.write("not an error collection's context\n")
        return 2
    d = c["dir"]
    os.makedirs(d, exist_ok=True)
    state = load_json(os.path.join(d, "errors-state.json")) or {}
    first = not state.get("_started")
    found = {}
    for src in c.get("logs") or []:
        path, fmt = src.get("path") or "", src.get("format") or "generic"
        try:
            st = os.lstat(path)
        except OSError:
            continue
        if not stat.S_ISREG(st.st_mode):
            continue
        prev = state.get(path) or {}
        # A file never read starts at its end: the history of a log is not today's news.
        offset = prev.get("offset", st.st_size) if prev.get("inode") == st.st_ino and prev.get("offset", 0) <= st.st_size else (st.st_size if first or not prev else 0)
        if "inode" not in prev and not first:
            offset = 0   # a log that appeared since last time (a new day's file) is read from its start
        try:
            with open(path, "rb") as fh:
                fh.seek(offset)
                data = fh.read(MAX_LOG_BYTES)
        except OSError:
            continue
        cut = data.rfind(b"\n") + 1
        for raw in data[:cut].decode("utf-8", "replace").splitlines():
            hit = err_parse(fmt, raw)
            if not hit:
                continue
            sev, title, where = hit
            fp = hashlib.sha1((err_fingerprint(title) + "|" + where.split(":")[0]).encode()).hexdigest()[:12]
            e = found.setdefault(fp, {"severity": sev, "title": clip(title, 200), "where": where, "log": os.path.basename(path), "n": 0})
            e["n"] += 1
        state[path] = {"inode": st.st_ino, "offset": offset + cut}
    state["_started"] = state.get("_started") or now_iso()
    reg = load_register(d, c["app"])
    issues, new, reopened = reg["issues"], [], []
    for fp, e in found.items():
        k = "error:" + fp
        it = issues.get(k)
        if it is None:
            it = issues[k] = {"code": "%s-%d" % (reg["prefix"], reg["next"]), "key": k, "status": "open", "first_seen": now_iso(), "seen": 0, "reopened": 0, "note": "", "count": 0}
            reg["next"] += 1
            event(it, "found")
            new.append(it["code"])
        elif it["status"] == "fixed":
            it["status"] = "open"
            it["reopened"] = it.get("reopened", 0) + 1
            event(it, "reopened", "it happened again")
            reopened.append(it["code"])
        it.update({"check": "errors.log", "category": "errors", "title": e["title"], "severity": e["severity"], "source": "logs", "ref": "",
                   "evidence": "%s%s — %d time(s) since the last look" % (e["log"], ", %s" % e["where"] if e["where"] else "", e["n"]),
                   "remedy": "cipi app logs %s" % c["app"], "last_seen": now_iso(), "seen": it.get("seen", 0) + 1, "count": it.get("count", 0) + e["n"]})
    # An error that has not happened for a while is no longer one.
    quiet, fixed = int(c.get("quiet_days") or 7) * 86400, []
    for k, it in issues.items():
        if it.get("category") == "errors" and it["status"] in ("open", "ack") and k[6:] not in found:
            try:
                last = time.mktime(time.strptime(it.get("last_seen", ""), "%Y-%m-%dT%H:%M:%SZ")) - time.timezone
            except ValueError:
                continue
            if time.time() - last > quiet:
                it["status"] = "fixed"
                it["fixed_at"] = now_iso()
                event(it, "fixed", "not seen for %d days" % (quiet // 86400))
                fixed.append(it["code"])
    if found or fixed:
        save_json(os.path.join(d, "issues.json"), reg)
    save_json(os.path.join(d, "errors-state.json"), state)
    fresh = sorted((issues["error:" + fp] for fp in found if issues["error:" + fp]["code"] in new + reopened), key=lambda it: (sev_rank(it["severity"]), -it.get("count", 0)))
    print(json.dumps({"app": c["app"], "lines": sum(e["n"] for e in found.values()), "errors": len(found), "new": new, "reopened": reopened, "fixed": fixed, "started": first,
                      "fresh": [{"code": it["code"], "severity": it["severity"], "title": it["title"], "count": it.get("count", 0), "where": it.get("evidence", "")} for it in fresh[:10]]}))
    return 0


def scan(ctx_path):
    c = load_json(ctx_path)
    if not isinstance(c, dict) or not c.get("app") or not c.get("domain") or not c.get("dir"):
        sys.stderr.write("not a scan's context\n")
        return 2
    c.setdefault("kind", "custom")
    c["profile"] = c.get("profile") if c.get("profile") in PROFILES else "standard"
    d, work = c["dir"], c.get("work") or os.path.join(c["dir"], "work")
    os.makedirs(os.path.join(d, "reports"), exist_ok=True)
    t0, o = time.time(), Out()
    p = Probe(c)

    def guarded(cid, cat, fn, *a):
        try:
            fn(*a)
        except Exception as e:  # one check that breaks is one check less
            o.skip(cid, cat, cid, "could not run: %s: %s" % (type(e).__name__, e))

    up = False
    try:
        up = chk_up(c, p, o)
    except Exception as e:
        o.add("up.answers", "availability", "fail", "The app does not answer", "critical", "%s: %s" % (type(e).__name__, e))
    if up:
        c["_tag"] = p.baseline()
        guarded("tls.certificate", "transport", chk_tls, c, p, o)
        guarded("headers.security", "headers", chk_headers, c, p, o)
        guarded("cors.origin", "headers", chk_cors, c, p, o)
        guarded("host.forwarded", "injection", chk_host, c, p, o)
        guarded("exposure.files", "exposure", chk_exposed, c, p, o)
        guarded("input.reflected", "injection", chk_input, c, p, o)
        if c["kind"] == "wordpress":
            guarded("wp.xmlrpc", "wordpress", chk_wordpress_http, c, p, o)
    else:
        o.notes.append("The app did not answer on %s:%d: nothing could be tested over HTTP." % (p.ip, p.ports[p.scheme]))
    run = Runner(c)
    if c["kind"] in PHP_KINDS:
        guarded("php.version", "platform", chk_php, c, o)
    if c["kind"] == "laravel":
        guarded("laravel.env", "laravel", chk_laravel, c, o)
    elif c["kind"] == "symfony":
        guarded("symfony.env", "symfony", chk_symfony, c, o)
    elif c["kind"] == "wordpress":
        guarded("wp.debug", "wordpress", chk_wordpress, c, o, run)
    elif c["kind"] == "node":
        guarded("node.environment", "node", chk_node, c, o)
    guarded("files.writable", "files", chk_files, c, o)
    guarded("posture.https", "protection", chk_posture, c, o)
    builtin = {"id": "builtin", "label": "Cipi's own checks — %s" % KIND_LABEL.get(c["kind"], c["kind"]), "package": None, "ran": True,
               "findings": len([x for x in o.checks if x["status"] == "fail"]), "seconds": round(time.time() - t0, 1), "note": "%d requests to %s" % (p.count, p.ip)}
    engines = [builtin] + run_engines(c, o, work)

    rid = time.strftime("%Y%m%d-%H%M%S", time.gmtime(t0))
    while os.path.exists(os.path.join(d, "reports", rid + ".json")):
        rid += "x"
    reg = load_register(d, c["app"])
    new, reopened, fixed = update_register(reg, o, engines, rid)
    live = [it for it in reg["issues"].values() if it["status"] in ("open", "ack") and it.get("category") != "errors"]
    cn = counts(live)
    score = max(0, 100 - sum(WEIGHT[s] * n for s, n in cn.items()))
    fails = [x for x in o.checks if x["status"] == "fail"]
    order = {"fail": 0, "skip": 2, "pass": 1}
    o.checks.sort(key=lambda x: (order.get(x["status"], 3), sev_rank(x["severity"]) if x["status"] == "fail" else 0))
    report = {"schema": 1, "id": rid, "app": c["app"], "kind": c["kind"], "kind_label": KIND_LABEL.get(c["kind"], c["kind"]), "domain": c["domain"], "profile": c["profile"],
              "trigger": c.get("trigger") or "manual", "started_at": now_iso(t0), "finished_at": now_iso(), "duration_s": round(time.time() - t0, 1), "score": score, "grade": grade(score),
              "summary": dict(cn, failed=len(fails), passed=len([x for x in o.checks if x["status"] == "pass"]), skipped=len([x for x in o.checks if x["status"] == "skip"]),
                              new=len(new), reopened=len(reopened), fixed=len(fixed), open=len(live), requests=p.count),
              "engines": engines, "checks": o.checks, "new": new, "reopened": reopened, "fixed": fixed, "notes": o.notes, "disclaimer": DISCLAIMER}
    save_json(os.path.join(d, "reports", rid + ".json"), report)
    reg["last"] = {"id": rid, "at": report["finished_at"], "score": score, "grade": report["grade"], "profile": c["profile"]}
    save_json(os.path.join(d, "issues.json"), reg)
    keep = int(c.get("keep_reports") or 60)
    old = sorted(f for f in os.listdir(os.path.join(d, "reports")) if f.endswith(".json"))[:-keep]
    for f in old:
        try:
            os.remove(os.path.join(d, "reports", f))
        except OSError:
            pass
    top = sorted((reg["issues"][x["key"]] for x in fails if reg["issues"][x["key"]]["code"] in new + reopened), key=lambda it: sev_rank(it["severity"]))
    print(json.dumps({"id": rid, "app": c["app"], "score": score, "grade": report["grade"], "summary": report["summary"], "duration_s": report["duration_s"],
                      "new": new, "reopened": reopened, "fixed": fixed,
                      "fresh": [{"code": it["code"], "severity": it["severity"], "title": it["title"]} for it in top[:15]],
                      "engines": [{"id": e["id"], "ran": e["ran"], "findings": e["findings"], "note": e["note"]} for e in engines]}))
    return 0


# ── Reading it back ──────────────────────────────────────────────
def cmd_issues(d, flt):
    reg = load_json(os.path.join(d, "issues.json")) or {"issues": {}}
    try:
        f = json.loads(flt) if flt else {}
    except ValueError:
        f = {}
    rows = list(reg.get("issues", {}).values())
    st = f.get("status") or "active"
    if st == "active":
        rows = [r for r in rows if r["status"] in ("open", "ack")]
    elif st != "all":
        rows = [r for r in rows if r["status"] == st]
    if f.get("severity"):
        rows = [r for r in rows if r.get("severity") == f["severity"]]
    if f.get("category"):
        rows = [r for r in rows if r.get("category") == f["category"]]
    rows.sort(key=lambda r: (STATUSES.index(r["status"]) if r["status"] in STATUSES else 9, sev_rank(r.get("severity")), r.get("first_seen", "")))
    allr = list(reg.get("issues", {}).values())
    print(json.dumps({"last": reg.get("last"), "counts": counts(allr), "errors_open": errors_open(allr), "by_status": {s: len([r for r in allr if r["status"] == s]) for s in STATUSES}, "issues": rows}))
    return 0


def cmd_issue(d, code, action, note="", who=""):
    reg = load_json(os.path.join(d, "issues.json"))
    if not reg:
        sys.stderr.write("no issue yet: run a scan first\n")
        return 1
    it = next((i for i in reg["issues"].values() if i["code"].lower() == code.lower()), None)
    if it is None:
        sys.stderr.write("no issue %s\n" % code)
        return 1
    if action == "show":
        print(json.dumps(it))
        return 0
    target = {"ack": "ack", "fixed": "fixed", "false_positive": "false_positive", "false-positive": "false_positive", "reopen": "open"}.get(action)
    if target is None:
        sys.stderr.write("an issue is: ack, fixed, false_positive, reopen\n")
        return 1
    if target == "false_positive" and not note.strip():
        sys.stderr.write("a false positive needs its reason: --note='…'\n")
        return 1
    it["status"] = target
    if note.strip():
        it["note"] = clip(note.strip(), 500)
    if target == "fixed":
        it["fixed_at"] = now_iso()
    event(it, {"open": "reopened", "ack": "acknowledged", "fixed": "marked fixed", "false_positive": "false positive"}[target], clip(note.strip(), 500), who)
    save_json(os.path.join(d, "issues.json"), reg)
    print(json.dumps(it))
    return 0


def _report(d, rid):
    rd = os.path.join(d, "reports")
    if rid in ("", "latest", "last"):
        names = sorted(f for f in (os.listdir(rd) if os.path.isdir(rd) else []) if f.endswith(".json"))
        if not names:
            return None
        rid = names[-1][:-5]
    if not re.match(r"^[0-9]{8}-[0-9]{6}x*$", rid):
        return None
    return load_json(os.path.join(rd, rid + ".json"))


def as_text(r):
    s = r["summary"]
    out = ["", "Security scan of %s (%s, %s) — %s" % (r["app"], r["kind_label"], r["domain"], r["finished_at"]),
           "  Grade %s (%d/100) · profile %s · %ss · report %s" % (r["grade"], r["score"], r["profile"], r["duration_s"], r["id"]),
           "  Open: %d critical, %d high, %d medium, %d low — this scan: %d new, %d reopened, %d fixed; %d checks passed" % (
               s["critical"], s["high"], s["medium"], s["low"], s["new"], s["reopened"], s["fixed"], s["passed"]), ""]
    fails = [c for c in r["checks"] if c["status"] == "fail"]
    for c in fails:
        tag = {"ack": " (known)", "false_positive": " (false positive)"}.get(c.get("issue_status"), " (new)" if c.get("new") else "")
        out.append("  %-8s %-9s %s%s" % (c["severity"].upper(), c.get("issue", ""), c["title"], tag))
        if c["evidence"]:
            out.append("           %s" % c["evidence"])
        if c["remedy"]:
            out.append("           → %s" % c["remedy"])
    if not fails:
        out.append("  Nothing found.")
    out.append("")
    out.append("  Engines")
    for e in r["engines"]:
        out.append("    %-9s %s" % (e["id"], ("%d finding(s), %ss — %s" % (e["findings"], e["seconds"], e["note"])) if e["ran"] else "did not run: %s" % e["note"]))
    for n in r.get("notes") or []:
        out.append("  Note: %s" % n)
    out += ["", "  %s" % r["disclaimer"], ""]
    return "\n".join(out)


def as_md(r):
    s = r["summary"]
    out = ["# Security scan — %s" % r["app"], "", "| | |", "|---|---|", "| App | %s (%s) |" % (r["app"], r["kind_label"]), "| Domain | %s |" % r["domain"],
           "| When | %s (%ss, profile %s) |" % (r["finished_at"], r["duration_s"], r["profile"]), "| Grade | **%s** (%d/100) |" % (r["grade"], r["score"]),
           "| Open issues | %d critical, %d high, %d medium, %d low |" % (s["critical"], s["high"], s["medium"], s["low"]),
           "| This scan | %d new, %d reopened, %d fixed, %d checks passed |" % (s["new"], s["reopened"], s["fixed"], s["passed"]), "", "## Findings", ""]
    fails = [c for c in r["checks"] if c["status"] == "fail"]
    for c in fails:
        out += ["### %s — %s `%s`" % (c["severity"].upper(), c["title"], c.get("issue", "")), ""]
        if c["evidence"]:
            out += ["- Evidence: %s" % c["evidence"]]
        if c["remedy"]:
            out += ["- Fix: %s" % c["remedy"]]
        out += ["- Source: %s%s" % (c["source"], ", %s" % c["ref"] if c["ref"] else ""), ""]
    if not fails:
        out += ["Nothing found.", ""]
    out += ["## Passed", ""] + ["- %s" % c["title"] for c in r["checks"] if c["status"] == "pass"] + ["", "## Not run", ""]
    out += ["- %s: %s" % (c["title"], c["evidence"]) for c in r["checks"] if c["status"] == "skip"]
    out += ["", "## Engines", ""] + ["- **%s** — %s" % (e["label"], ("%d finding(s) in %ss (%s)" % (e["findings"], e["seconds"], e["note"])) if e["ran"] else "did not run: %s" % e["note"]) for e in r["engines"]]
    out += [""] + ["> %s" % n for n in r.get("notes") or []] + ["", "_%s_" % r["disclaimer"], ""]
    return "\n".join(out)


def as_html(r):
    e, s = htmllib.escape, r["summary"]
    col = {"critical": "#b91c1c", "high": "#dc2626", "medium": "#d97706", "low": "#0284c7"}
    rows = []
    for c in [c for c in r["checks"] if c["status"] == "fail"]:
        rows.append("<section class=f><h3><span class=sev style='background:%s'>%s</span> %s <code>%s</code></h3>%s%s<p class=m>%s%s</p></section>" % (
            col.get(c["severity"], "#555"), e(c["severity"]), e(c["title"]), e(c.get("issue", "")),
            "<p><b>Evidence</b> %s</p>" % e(c["evidence"]) if c["evidence"] else "", "<p><b>Fix</b> %s</p>" % e(c["remedy"]) if c["remedy"] else "",
            e(c["source"]), " · %s" % e(c["ref"]) if c["ref"] else ""))
    passed = "".join("<li>%s</li>" % e(c["title"]) for c in r["checks"] if c["status"] == "pass")
    skipped = "".join("<li>%s — %s</li>" % (e(c["title"]), e(c["evidence"])) for c in r["checks"] if c["status"] == "skip")
    engines = "".join("<tr><td>%s</td><td>%s</td></tr>" % (e(x["label"]), e(("%d finding(s), %ss — %s" % (x["findings"], x["seconds"], x["note"])) if x["ran"] else "did not run: %s" % x["note"])) for x in r["engines"])
    notes = "".join("<p class=n>%s</p>" % e(n) for n in r.get("notes") or [])
    return """<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Security scan — %s — %s</title>
<style>body{font:15px/1.5 system-ui,-apple-system,Segoe UI,Roboto,sans-serif;color:#18181b;max-width:860px;margin:32px auto;padding:0 20px}h1{font-size:24px;margin:0 0 4px}h2{font-size:17px;margin:28px 0 8px;border-bottom:1px solid #e4e4e7;padding-bottom:4px}
h3{font-size:15px;margin:0 0 6px}.g{display:flex;gap:16px;align-items:center;margin:16px 0}.gr{font-size:44px;font-weight:700;width:76px;height:76px;border-radius:14px;background:#18181b;color:#fff;display:flex;align-items:center;justify-content:center}
.k{color:#52525b}.f{border:1px solid #e4e4e7;border-radius:10px;padding:12px 14px;margin:10px 0;break-inside:avoid}.f p{margin:4px 0}.sev{color:#fff;border-radius:5px;padding:1px 7px;font-size:12px;text-transform:uppercase}
code{background:#f4f4f5;border-radius:4px;padding:1px 5px;font-size:12px}.m{color:#71717a;font-size:12px}table{border-collapse:collapse;width:100%%}td{border-top:1px solid #e4e4e7;padding:6px 8px;vertical-align:top}
ul{margin:6px 0;padding-left:20px}.n{background:#fafafa;border-left:3px solid #a1a1aa;padding:6px 10px}.d{color:#71717a;font-size:12px;margin-top:28px}@media print{body{margin:0;max-width:none}}</style></head><body>
<h1>Security scan — %s</h1><div class=k>%s · %s · %s · profile %s · %ss · report %s</div>
<div class=g><div class=gr>%s</div><div><b>%d/100</b><br>Open: %d critical, %d high, %d medium, %d low<br><span class=k>This scan: %d new, %d reopened, %d fixed — %d checks passed</span></div></div>%s
<h2>Findings</h2>%s<h2>Passed</h2><ul>%s</ul><h2>Not run</h2><ul>%s</ul><h2>Engines</h2><table>%s</table><p class=d>%s<br>Cipi Security Scanner</p></body></html>
""" % (e(r["app"]), e(r["id"]), e(r["app"]), e(r["kind_label"]), e(r["domain"]), e(r["finished_at"]), e(r["profile"]), r["duration_s"], e(r["id"]), e(r["grade"]), r["score"],
       s["critical"], s["high"], s["medium"], s["low"], s["new"], s["reopened"], s["fixed"], s["passed"], notes, "".join(rows) or "<p>Nothing found.</p>", passed, skipped or "<li>—</li>", engines, e(r["disclaimer"]))


def cmd_report(d, rid, fmt):
    r = _report(d, rid)
    if r is None:
        sys.stderr.write("no such report\n")
        return 1
    sys.stdout.write({"json": lambda x: json.dumps(x, indent=1) + "\n", "text": as_text, "md": as_md, "html": as_html}.get(fmt, as_text)(r))
    return 0


def cmd_reports(d):
    rd, rows = os.path.join(d, "reports"), []
    for f in sorted((x for x in (os.listdir(rd) if os.path.isdir(rd) else []) if x.endswith(".json")), reverse=True):
        r = load_json(os.path.join(rd, f))
        if isinstance(r, dict):
            rows.append({k: r.get(k) for k in ("id", "started_at", "finished_at", "duration_s", "profile", "trigger", "score", "grade", "summary")})
    print(json.dumps(rows))
    return 0


def cmd_status(d):
    reg = load_json(os.path.join(d, "issues.json")) or {}
    allr = list(reg.get("issues", {}).values())
    print(json.dumps({"last": reg.get("last"), "counts": counts(allr), "open": sum(counts(allr).values()), "errors_open": errors_open(allr),
                      "by_status": {s: len([r for r in allr if r["status"] == s]) for s in STATUSES}}))
    return 0


def main():
    a = sys.argv[1:]
    if len(a) == 2 and a[0] == "scan":
        return scan(a[1])
    if len(a) in (2, 3) and a[0] == "issues":
        return cmd_issues(a[1], a[2] if len(a) == 3 else "")
    if len(a) >= 4 and a[0] == "issue":
        return cmd_issue(a[1], a[2], a[3], a[4] if len(a) > 4 else "", a[5] if len(a) > 5 else "")
    if len(a) == 4 and a[0] == "report":
        return cmd_report(a[1], a[2], a[3])
    if len(a) == 2 and a[0] == "reports":
        return cmd_reports(a[1])
    if len(a) == 2 and a[0] == "status":
        return cmd_status(a[1])
    if len(a) == 2 and a[0] == "errors":
        return cmd_errors(a[1])
    sys.stderr.write("usage: cipi-secscan.py scan|errors|issues|issue|report|reports|status …\n")
    return 2


if __name__ == "__main__":
    sys.exit(main())
