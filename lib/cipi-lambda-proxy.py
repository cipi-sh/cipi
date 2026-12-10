#!/usr/bin/env python3
"""Cipi — from nginx to the Lambda functions of the apps (cipi serverless).

nginx sends the requests of an app's Lambda routes here, over a Unix socket
that only root and www-data can open, with the app named in X-Cipi-Lambda.
Each request becomes the event API Gateway would have sent (payload 2.0),
the app's function is invoked through the Lambda API — signed with SigV4,
with the key of an IAM user that may only invoke cipi-* functions — and the
answer of Bref becomes the HTTP response.

The Lambda API and not a function URL: a function URL with IAM auth takes
the Authorization header for its signature, and the app's own bearer tokens
and basic auth would never reach it. Inside the event, every header arrives.

    serve [--socket PATH] --config FILE --credentials FILE
        Without --socket, the listening socket is the one systemd passes
        (cipi-lambda-proxy.socket, LISTEN_FDS).
    event --method GET --path /up --host example.com [--query q] [--header k:v]...
        The event of one request, on standard output (the deploy's health check).
    check FILE --expect 200|lt500
        Reads what `aws lambda invoke` wrote: the status, and 0 when it is the
        one expected.

Standard library only; run with python3 -I.
"""
import base64
import datetime
import hashlib
import hmac
import http.client
import http.server
import json
import os
import queue
import socket
import socketserver
import sys
import threading
import time
import urllib.parse
import uuid

MAX_BODY = 4_500_000          # base64 in a 6 MB invocation payload
HOP = {"connection", "keep-alive", "proxy-connection", "transfer-encoding", "te", "trailer",
       "upgrade", "proxy-authenticate", "proxy-authorization", "content-length"}


# ── The event (API Gateway HTTP API, payload format 2.0) ───────────────────

def build_event(method, target, headers, body, source_ip):
    """method, request target ("/a/b?x=1"), headers [(name, value)], body bytes."""
    path, _, query = target.partition("?")
    hdrs = {}
    cookies = []
    for name, value in headers:
        n = name.lower()
        if n.startswith("x-cipi-") or n in HOP:
            continue
        if n == "cookie":
            cookies.extend(c.strip() for c in value.split(";") if c.strip())
            continue
        hdrs[n] = (hdrs[n] + "," + value) if n in hdrs else value
    if body:
        hdrs["content-length"] = str(len(body))
    host = hdrs.get("host", "localhost")
    now = time.time()
    event = {
        "version": "2.0",
        "routeKey": "$default",
        "rawPath": path or "/",
        "rawQueryString": query,
        "headers": hdrs,
        "requestContext": {
            "accountId": "anonymous",
            "apiId": "cipi",
            "domainName": host,
            "domainPrefix": host.split(".")[0],
            "http": {
                "method": method.upper(),
                "path": path or "/",
                "protocol": "HTTP/1.1",
                "sourceIp": source_ip or "127.0.0.1",
                "userAgent": hdrs.get("user-agent", ""),
            },
            "requestId": str(uuid.uuid4()),
            "routeKey": "$default",
            "stage": "$default",
            "time": datetime.datetime.fromtimestamp(now, datetime.timezone.utc).strftime("%d/%b/%Y:%H:%M:%S +0000"),
            "timeEpoch": int(now * 1000),
        },
        "isBase64Encoded": False,
    }
    if cookies:
        event["cookies"] = cookies
    if body:
        event["body"] = base64.b64encode(body).decode("ascii")
        event["isBase64Encoded"] = True
    return event


def parse_result(payload):
    """What Bref returned → (status, [(name, value)], body bytes). ValueError when it is not an answer."""
    r = json.loads(payload)
    if not isinstance(r, dict) or "statusCode" not in r:
        raise ValueError("the function did not return an HTTP response")
    status = int(r["statusCode"])
    out = []
    for name, value in (r.get("headers") or {}).items():
        if name.lower() in HOP:
            continue
        out.append((name, str(value)))
    for name, values in (r.get("multiValueHeaders") or {}).items():
        if name.lower() in HOP:
            continue
        for v in values:
            out.append((name, str(v)))
    for c in r.get("cookies") or []:
        out.append(("Set-Cookie", str(c)))
    body = r.get("body") or ""
    if r.get("isBase64Encoded"):
        body = base64.b64decode(body)
    else:
        body = body.encode("utf-8")
    return status, out, body


# ── SigV4 ──────────────────────────────────────────────────────────────────

def _hmac(key, msg):
    return hmac.new(key, msg.encode("utf-8"), hashlib.sha256).digest()


def sign(method, host, path, query, body, region, key_id, secret, token=None, service="lambda", now=None):
    """The headers that sign a request (Authorization, X-Amz-Date, X-Amz-Content-Sha256)."""
    now = now or datetime.datetime.now(datetime.timezone.utc)
    amz_date = now.strftime("%Y%m%dT%H%M%SZ")
    day = now.strftime("%Y%m%d")
    payload_hash = hashlib.sha256(body).hexdigest()
    headers = {"host": host, "x-amz-content-sha256": payload_hash, "x-amz-date": amz_date}
    if token:
        headers["x-amz-security-token"] = token
    names = sorted(headers)
    canonical_headers = "".join("%s:%s\n" % (n, headers[n].strip()) for n in names)
    signed = ";".join(names)
    # Every segment encoded twice (all services but S3): a no-op for the names Cipi uses.
    cpath = "/".join(urllib.parse.quote(urllib.parse.quote(s, safe="-_.~"), safe="-_.~%") for s in path.split("/"))
    pairs = sorted(urllib.parse.parse_qsl(query, keep_blank_values=True))
    cquery = "&".join("%s=%s" % (urllib.parse.quote(k, safe="-_.~"), urllib.parse.quote(v, safe="-_.~")) for k, v in pairs)
    creq = "\n".join([method, cpath, cquery, canonical_headers, signed, payload_hash])
    scope = "%s/%s/%s/aws4_request" % (day, region, service)
    sts = "\n".join(["AWS4-HMAC-SHA256", amz_date, scope, hashlib.sha256(creq.encode("utf-8")).hexdigest()])
    k = _hmac(("AWS4" + secret).encode("utf-8"), day)
    k = _hmac(k, region)
    k = _hmac(k, service)
    k = _hmac(k, "aws4_request")
    sig = hmac.new(k, sts.encode("utf-8"), hashlib.sha256).hexdigest()
    out = {
        "Authorization": "AWS4-HMAC-SHA256 Credential=%s/%s, SignedHeaders=%s, Signature=%s" % (key_id, scope, signed, sig),
        "X-Amz-Date": amz_date,
        "X-Amz-Content-Sha256": payload_hash,
    }
    if token:
        out["X-Amz-Security-Token"] = token
    return out


# ── The Lambda API ─────────────────────────────────────────────────────────

class Lambda:
    def __init__(self, cfg_path, cred_path):
        self.cfg_path = cfg_path
        self.cred_path = cred_path
        self._cfg = (0, {})
        self._cred = (0, {})
        self._lock = threading.Lock()
        self._pool = queue.LifoQueue(maxsize=32)

    def _load(self, path, cached):
        st = os.stat(path)
        if st.st_mtime_ns == cached[0]:
            return cached
        with open(path) as f:
            return (st.st_mtime_ns, json.load(f))

    def config(self):
        with self._lock:
            self._cfg = self._load(self.cfg_path, self._cfg)
            self._cred = self._load(self.cred_path, self._cred)
            return self._cfg[1], self._cred[1]

    def _endpoint(self, cfg):
        ep = cfg.get("endpoint") or "https://lambda.%s.amazonaws.com" % cfg["region"]
        u = urllib.parse.urlsplit(ep)
        return u.scheme, u.hostname, u.port

    def _conn(self, scheme, host, port, timeout):
        try:
            c = self._pool.get_nowait()
            if (c._cipi_key) == (scheme, host, port):
                c.timeout = timeout
                if c.sock is not None:
                    c.sock.settimeout(timeout)
                return c, True
            c.close()
        except queue.Empty:
            pass
        if scheme == "https":
            c = http.client.HTTPSConnection(host, port or 443, timeout=timeout)
        else:
            c = http.client.HTTPConnection(host, port or 80, timeout=timeout)
        c._cipi_key = (scheme, host, port)
        return c, False

    def _release(self, c):
        try:
            self._pool.put_nowait(c)
        except queue.Full:
            c.close()

    def invoke(self, app, payload):
        """→ (http status of the Lambda API, headers dict, body bytes, executed version)."""
        cfg, cred = self.config()
        fn = (cfg.get("apps") or {}).get(app)
        if not fn:
            return None
        scheme, host, port = self._endpoint(cfg)
        path = "/2015-03-31/functions/%s/invocations" % fn["function"]
        query = "Qualifier=" + urllib.parse.quote(fn.get("qualifier", "live"), safe="")
        hosthdr = host if port in (None, 80, 443) else "%s:%d" % (host, port)
        timeout = int(fn.get("timeout", 30)) + 10
        for attempt in (1, 2):
            sig = sign("POST", hosthdr, path, query, payload, cfg["region"],
                       cred["access_key_id"], cred["secret_access_key"], cred.get("session_token"))
            headers = dict(sig)
            headers["Content-Type"] = "application/json"
            headers["X-Amz-Invocation-Type"] = "RequestResponse"
            c, reused = self._conn(scheme, host, port, timeout)
            try:
                c.request("POST", path + "?" + query, body=payload, headers=headers)
                r = c.getresponse()
                data = r.read()
            except (http.client.RemoteDisconnected, BrokenPipeError, ConnectionResetError):
                c.close()
                # A connection kept open from an earlier request, closed by the
                # other end before it read this one: nothing ran, try once more.
                if reused and attempt == 1:
                    continue
                raise
            except Exception:
                c.close()
                raise
            hdrs = {k.lower(): v for k, v in r.getheaders()}
            if r.will_close:
                c.close()
            else:
                self._release(c)
            return r.status, hdrs, data, hdrs.get("x-amz-executed-version", "")
        return None


# ── The server ─────────────────────────────────────────────────────────────

def log(msg):
    sys.stderr.write(msg + "\n")
    sys.stderr.flush()


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "cipi-lambda"
    sys_version = ""

    def address_string(self):
        return "nginx"

    def log_message(self, fmt, *args):
        pass

    def _send(self, status, headers, body):
        self.send_response(status)
        for k, v in headers:
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)
        self.close_connection = True

    def _error(self, status, text):
        self._send(status, [("Content-Type", "text/plain; charset=utf-8")], (text + "\n").encode("utf-8"))

    def _body(self):
        te = (self.headers.get("Transfer-Encoding") or "").lower()
        if "chunked" in te:
            chunks, total = [], 0
            while True:
                line = self.rfile.readline(65537)
                size = int(line.split(b";")[0].strip() or b"0", 16)
                if size == 0:
                    while self.rfile.readline(65537) not in (b"\r\n", b"\n", b""):
                        pass
                    break
                total += size
                if total > MAX_BODY:
                    return None
                chunks.append(self.rfile.read(size))
                self.rfile.readline(3)
            return b"".join(chunks)
        n = int(self.headers.get("Content-Length") or 0)
        if n > MAX_BODY:
            # Read and dropped, so that the client gets the 413 and not a reset.
            left = min(n, 64 * 1024 * 1024)
            while left > 0:
                b = self.rfile.read(min(left, 1 << 20))
                if not b:
                    break
                left -= len(b)
            return None
        return self.rfile.read(n) if n else b""

    def handle_expect_100(self):
        # Too large: the 413 instead of a 100 Continue.
        if int(self.headers.get("Content-Length") or 0) > MAX_BODY:
            self._error(413, "Request body too large for AWS Lambda (about 4 MB at most)")
            return False
        return super().handle_expect_100()

    def handle_one(self):
        t0 = time.monotonic()
        app = (self.headers.get("X-Cipi-Lambda") or "").strip()
        path_only = self.path.split("?", 1)[0]
        if not app:
            return self._error(502, "No app named for this Lambda route")
        body = self._body()
        if body is None:
            return self._error(413, "Request body too large for AWS Lambda (about 4 MB at most)")
        event = build_event(self.command, self.path, self.headers.items(), body,
                            self.headers.get("X-Real-IP") or "127.0.0.1")
        payload = json.dumps(event, separators=(",", ":")).encode("utf-8")
        try:
            res = self.server.lam.invoke(app, payload)
        except Exception as e:  # network, TLS, timeout
            log("%s %s %s 502 %dms invoke failed: %s" % (app, self.command, path_only, (time.monotonic() - t0) * 1000, e))
            return self._error(502, "AWS Lambda did not answer")
        if res is None:
            log("%s %s %s 502 no function configured" % (app, self.command, path_only))
            return self._error(502, "No Lambda function for this app")
        status, hdrs, data, version = res
        ms = (time.monotonic() - t0) * 1000
        if status == 429:
            log("%s %s %s 503 %dms throttled (reserved concurrency reached)" % (app, self.command, path_only, ms))
            return self._send(503, [("Retry-After", "1"), ("Content-Type", "text/plain; charset=utf-8")],
                              b"Too many requests at once for this route, try again\n")
        if status != 200:
            log("%s %s %s 502 %dms Lambda API %d: %s" % (app, self.command, path_only, ms, status, data[:300].decode("utf-8", "replace")))
            return self._error(502, "AWS Lambda refused the request")
        if hdrs.get("x-amz-function-error"):
            log("%s %s %s 502 %dms v%s function error: %s" % (app, self.command, path_only, ms, version, data[:500].decode("utf-8", "replace")))
            return self._error(502, "The Lambda function failed")
        try:
            st, out, rbody = parse_result(data)
        except Exception as e:
            log("%s %s %s 502 %dms v%s %s" % (app, self.command, path_only, ms, version, e))
            return self._error(502, "The Lambda function did not return an HTTP response")
        log("%s %s %s %d %dms v%s" % (app, self.command, path_only, st, ms, version))
        self._send(st, out, rbody)

    def do_GET(self):
        self.handle_one()

    do_POST = do_PUT = do_PATCH = do_DELETE = do_OPTIONS = do_HEAD = do_GET


class UnixServer(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    daemon_threads = True
    allow_reuse_address = True


def serve(argv):
    opts = {"--socket": None, "--config": "/etc/cipi-lambda/functions.json",
            "--credentials": "/etc/cipi-lambda/credentials"}
    i = 0
    while i < len(argv):
        if argv[i] in opts and i + 1 < len(argv):
            opts[argv[i]] = argv[i + 1]
            i += 2
        else:
            sys.exit("unknown argument: " + argv[i])
    if opts["--socket"]:
        try:
            os.unlink(opts["--socket"])
        except FileNotFoundError:
            pass
        srv = UnixServer(opts["--socket"], Handler)
    else:
        if os.environ.get("LISTEN_PID") != str(os.getpid()) or int(os.environ.get("LISTEN_FDS", "0")) < 1:
            sys.exit("no socket: pass --socket, or start it from cipi-lambda-proxy.socket")
        srv = UnixServer(None, Handler, bind_and_activate=False)
        srv.socket = socket.socket(fileno=3)
    srv.lam = Lambda(opts["--config"], opts["--credentials"])
    log("cipi-lambda-proxy ready")
    srv.serve_forever()


# ── For the deploy: one event, one answer ──────────────────────────────────

def cmd_event(argv):
    method, path, host, query, headers = "GET", "/", "localhost", "", []
    i = 0
    while i < len(argv):
        a, v = argv[i], (argv[i + 1] if i + 1 < len(argv) else "")
        if a == "--method":
            method = v
        elif a == "--path":
            path = v
        elif a == "--host":
            host = v
        elif a == "--query":
            query = v
        elif a == "--header":
            n, _, val = v.partition(":")
            headers.append((n.strip(), val.strip()))
        else:
            sys.exit("unknown argument: " + a)
        i += 2
    hdrs = [("Host", host), ("X-Forwarded-Proto", "https"), ("X-Forwarded-Port", "443"),
            ("User-Agent", "Cipi-Healthcheck")] + headers
    target = path + ("?" + query if query else "")
    print(json.dumps(build_event(method, target, hdrs, b"", "127.0.0.1")))


def cmd_check(argv):
    if len(argv) < 3 or argv[1] != "--expect":
        sys.exit("usage: check FILE --expect 200|lt500")
    try:
        with open(argv[0], "rb") as f:
            st, _, body = parse_result(f.read())
    except Exception as e:
        print("no HTTP response (%s)" % e)
        return 1
    print(st)
    exp = argv[2]
    ok = st < 500 if exp == "lt500" else str(st) == exp
    return 0 if ok else 1


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    cmd, rest = sys.argv[1], sys.argv[2:]
    if cmd == "serve":
        serve(rest)
    elif cmd == "event":
        cmd_event(rest)
    elif cmd == "check":
        sys.exit(cmd_check(rest))
    else:
        sys.exit("unknown command: " + cmd)


if __name__ == "__main__":
    main()
