#!/usr/bin/env python3
"""Cipi — balancer: check one entry of balancers.json, and write its nginx text.

    cipi-balancer.py validate <name>   entry JSON on stdin → the entry, checked and
                                       written one way, on stdout; the reason on
                                       stderr and status 1 when it is refused
    cipi-balancer.py render <name>     {"entry": …, "state": …, "logs": dir} on stdin
                                       → what nginx reads, on stdout

Only values that passed validate are ever written into nginx's text: names,
addresses, numbers and words from fixed lists. lib/balancer.sh is the one caller.
"""
import ipaddress
import json
import re
import sys

NAME = re.compile(r"^[a-z][a-z0-9]{2,31}$")
DOMAIN = re.compile(r"^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*\.[a-z]{2,}$")
HOSTNAME = re.compile(r"^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$")
LABEL = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,31}$")
PATH = re.compile(r"^/[A-Za-z0-9._~%/-]{0,199}\*?$")
HEALTH_PATH = re.compile(r"^/[A-Za-z0-9._~%/?&=-]{0,199}$")
EXPECT = re.compile(r"^[1-5][0-9]{2}(-[1-5][0-9]{2})?(,[1-5][0-9]{2}(-[1-5][0-9]{2})?){0,9}$")
COOKIE = re.compile(r"^[a-z][a-z0-9_]{1,31}$")
SIZE = re.compile(r"^[0-9]{1,5}[kmg]?$")

METHODS = {
    "http": ("round-robin", "least-conn", "ip-hash", "uri-hash", "random", "sticky"),
    "tcp": ("round-robin", "least-conn", "ip-hash", "random"),
}
NO_BACKUP = ("ip-hash", "uri-hash", "random")   # nginx refuses a backup server with these
# name: (default for http, default for tcp or None when http only, kind, low, high)
OPTIONS = {
    "timeout": (60, 600, "int", 1, 86400),
    "connect_timeout": (5, 5, "int", 1, 60),
    "max_fails": (3, 3, "int", 0, 100),
    "fail_timeout": (10, 10, "int", 1, 3600),
    "body": ("64m", None, "size", 0, 0),
    "buffering": ("on", None, "onoff", 0, 0),
    "websocket": ("on", None, "onoff", 0, 0),
    "retries": (3, None, "int", 0, 10),
    "keepalive": (32, None, "int", 0, 1024),
    "verify": ("off", None, "onoff", 0, 0),
    "expose": ("off", None, "onoff", 0, 0),
    "host": ("", None, "host", 0, 0),
    "sticky_cookie": ("cipi_lb", None, "cookie", 0, 0),
    "sticky_ttl": (86400, None, "int", 0, 31536000),
}
MAX_BACKENDS, MAX_ROUTES, MAX_ALIASES, MAX_ALLOW = 64, 20, 50, 100


class Refused(Exception):
    pass


def boolean(v, what):
    if isinstance(v, bool):
        return v
    if v in ("true", "on", "yes", "1", 1):
        return True
    if v in ("false", "off", "no", "0", 0, None, ""):
        return False
    raise Refused("%s is on or off" % what)


def integer(v, what, low, high):
    try:
        if isinstance(v, bool) or (isinstance(v, float) and v != int(v)):
            raise ValueError
        n = int(v)
    except (TypeError, ValueError):
        raise Refused("%s is a number, %d to %d" % (what, low, high))
    if n < low or n > high:
        raise Refused("%s is %d to %d" % (what, low, high))
    return n


def address(v):
    """An IPv4 or IPv6 address, or a host name — written one way."""
    v = str(v or "").strip().lower()
    if v.startswith("[") and v.endswith("]"):
        v = v[1:-1]
    try:
        return str(ipaddress.ip_address(v))
    except ValueError:
        pass
    if HOSTNAME.match(v) and len(v) <= 253 and not re.match(r"^[0-9.]+$", v):
        return v
    raise Refused("'%s' is not an address or a host name" % v)


def network(v):
    v = str(v or "").strip()
    try:
        if "/" in v:
            n = ipaddress.ip_network(v, strict=False)
            return str(n.network_address) if n.prefixlen == n.max_prefixlen else str(n)
        return str(ipaddress.ip_address(v))
    except ValueError:
        raise Refused("'%s' is not an address or a network" % v)


def path(v):
    v = str(v or "")
    if not PATH.match(v) or "//" in v or (v.endswith("*") and not v.endswith("/*")):
        raise Refused("'%s' is not a path: /admin, /wp-admin/* (letters, digits, . _ ~ %% - /, a * at its end)" % v)
    return v


def option(key, v, mode):
    if key not in OPTIONS:
        raise Refused("unknown option '%s' — %s" % (key, ", ".join(sorted(k for k in OPTIONS if mode == "http" or OPTIONS[k][1] is not None))))
    d_http, d_tcp, kind, low, high = OPTIONS[key]
    if mode == "tcp" and d_tcp is None:
        raise Refused("'%s' is for a balancer of HTTP: this one forwards TCP" % key)
    if kind == "int":
        return integer(v, key, low, high)
    if kind == "onoff":
        return "on" if boolean(v, key) else "off"
    v = str(v if v is not None else "").strip().lower()
    if kind == "size":
        if not SIZE.match(v):
            raise Refused("%s is a size: 64m, 512k, 1g" % key)
    elif kind == "host":
        if v and not DOMAIN.match(v):
            raise Refused("host is a domain (the Host header sent to the backends), or empty for the visitor's own")
    elif kind == "cookie":
        if not COOKIE.match(v):
            raise Refused("sticky_cookie is a cookie's name: lower-case letters, digits, _")
    return v


def defaults(mode):
    return {k: (d[0] if mode == "http" else d[1]) for k, d in OPTIONS.items() if mode == "http" or d[1] is not None}


def validate(name, e):
    if not NAME.match(name or ""):
        raise Refused("a balancer's name is 3 to 32 lower-case letters and digits, a letter first")
    if not isinstance(e, dict):
        raise Refused("not an object")
    mode = e.get("mode", "http")
    if mode not in ("http", "tcp"):
        raise Refused("mode is http or tcp")
    out = {"mode": mode}

    if mode == "http":
        domain = str(e.get("domain") or "").strip().lower()
        if not DOMAIN.match(domain) or len(domain) > 253:
            raise Refused("a balancer answers a domain: --domain=shop.example.com")
        aliases = []
        for a in e.get("aliases") or []:
            a = str(a).strip().lower()
            if not DOMAIN.match(a) or len(a) > 253:
                raise Refused("'%s' is not a domain (a wildcard cannot be an alias of a balancer)" % a)
            if a != domain and a not in aliases:
                aliases.append(a)
        if len(aliases) > MAX_ALIASES:
            raise Refused("%d aliases at most" % MAX_ALIASES)
        scheme = e.get("scheme", "http")
        if scheme not in ("http", "https"):
            raise Refused("scheme is http or https: how the backends are spoken to")
        out.update(domain=domain, aliases=aliases, scheme=scheme, force_https=boolean(e.get("force_https", True), "force_https"))
        default_port = 443 if scheme == "https" else 80
    else:
        port = integer(e.get("port"), "port", 1024, 65535)
        allow = []
        for a in e.get("allow") or []:
            a = network(a)
            if a not in allow:
                allow.append(a)
        if len(allow) > MAX_ALLOW:
            raise Refused("%d addresses at most in allow" % MAX_ALLOW)
        out.update(port=port, proxy_protocol=boolean(e.get("proxy_protocol", False), "proxy_protocol"), allow=allow)
        default_port = None

    method = e.get("method", "round-robin")
    if method not in METHODS[mode]:
        raise Refused("method is one of: %s" % ", ".join(METHODS[mode]))
    out["method"] = method

    raw = e.get("backends") or []
    if not isinstance(raw, list) or not raw:
        raise Refused("a balancer needs a backend: --backends=10.0.0.11,10.0.0.12")
    if len(raw) > MAX_BACKENDS:
        raise Refused("%d backends at most" % MAX_BACKENDS)
    next_id = integer(e.get("next_id", 1), "next_id", 1, 10 ** 6)
    used = {b.get("id") for b in raw if isinstance(b, dict) and isinstance(b.get("id"), int) and not isinstance(b.get("id"), bool)}
    next_id = max([next_id] + [i + 1 for i in used])
    backends, seen, labels, ids = [], set(), set(), set()
    for b in raw:
        if not isinstance(b, dict):
            raise Refused("a backend is an object")
        addr = address(b.get("address"))
        if b.get("port") in (None, "", 0):
            if default_port is None:
                raise Refused("a backend of a TCP balancer names its port: %s:3306" % addr)
            port = default_port
        else:
            port = integer(b.get("port"), "a backend's port", 1, 65535)
        if (addr, port) in seen:
            raise Refused("%s:%d is there twice" % (addr, port))
        seen.add((addr, port))
        label = str(b.get("label") or "")
        if label:
            if not LABEL.match(label) or label.isdigit():
                raise Refused("'%s' is not a label: letters, digits, . _ - (32 at most, not a number alone)" % label)
            if label in labels:
                raise Refused("two backends are called '%s'" % label)
            labels.add(label)
        bid = b.get("id")
        if not isinstance(bid, int) or isinstance(bid, bool) or bid < 1 or bid in ids:
            bid = next_id
            next_id += 1
        ids.add(bid)
        backends.append({
            "id": bid, "address": addr, "port": port, "label": label,
            "weight": integer(b.get("weight", 1), "weight", 1, 100),
            "backup": boolean(b.get("backup", False), "backup"),
            "drain": boolean(b.get("drain", False), "drain"),
            "max_conns": integer(b.get("max_conns", 0), "max_conns", 0, 100000),
        })
    if all(b["backup"] for b in backends):
        raise Refused("every backend is a backup: one has to take the traffic")
    if method in NO_BACKUP and any(b["backup"] for b in backends):
        raise Refused("nginx has no backup server with '%s': take --backup off, or use round-robin, least-conn%s" % (method, " or sticky" if mode == "http" else ""))
    out.update(backends=backends, next_id=next_id)

    h = e.get("health")
    if h:
        if not isinstance(h, dict):
            raise Refused("health is an object, or null")
        hp = ""
        if mode == "http":
            hp = str(h.get("path") or "/")
            if not HEALTH_PATH.match(hp):
                raise Refused("the health check asks a path: /up, /health?full=1")
        expect = str(h.get("expect") or "200-399")
        if not EXPECT.match(expect):
            raise Refused("expect is a status, a range or a list of them: 200, 200-399, 200,204")
        out["health"] = {
            "path": hp, "expect": expect,
            "interval": integer(h.get("interval", 10), "interval", 5, 3600),
            "rise": integer(h.get("rise", 2), "rise", 1, 10),
            "fall": integer(h.get("fall", 3), "fall", 1, 10),
            "timeout": integer(h.get("timeout", 3), "timeout", 1, 30),
        }
    else:
        out["health"] = None

    c = e.get("canary")
    if c:
        if mode != "http":
            raise Refused("a canary is for a balancer of HTTP")
        if not isinstance(c, dict):
            raise Refused("canary is an object, or null")
        cid = c.get("backend")
        target = [b for b in backends if b["id"] == cid]
        if not target:
            raise Refused("the canary's backend is not one of this balancer's")
        if target[0]["backup"]:
            raise Refused("a backup backend cannot be the canary")
        if not [b for b in backends if b["id"] != cid and not b["backup"]]:
            raise Refused("a canary needs another backend for everyone else")
        out["canary"] = {"backend": cid, "percent": integer(c.get("percent", 10), "percent", 0, 100)}
    else:
        out["canary"] = None

    routes, paths = [], set()
    for r in e.get("routes") or []:
        if mode != "http":
            raise Refused("routes are for a balancer of HTTP")
        if not isinstance(r, dict):
            raise Refused("a route is an object")
        p = path(r.get("path"))
        if p in ("/", "/*"):
            raise Refused("a route is for a part of the site: / is what every backend already answers")
        if p in paths:
            raise Refused("%s is routed twice" % p)
        paths.add(p)
        rb = []
        for i in r.get("backends") or []:
            if i not in ids:
                raise Refused("the route %s names a backend that is not there" % p)
            if i not in rb:
                rb.append(i)
        if not rb:
            raise Refused("the route %s needs a backend" % p)
        routes.append({"path": p, "backends": rb})
    if len(routes) > MAX_ROUTES:
        raise Refused("%d routes at most" % MAX_ROUTES)
    out["routes"] = routes

    opts = defaults(mode)
    given = e.get("options") or {}
    if not isinstance(given, dict):
        raise Refused("options is an object")
    for k, v in given.items():
        opts[k] = option(k, v, mode)
    out["options"] = opts
    out["maintenance"] = boolean(e.get("maintenance", False), "maintenance")
    if mode == "tcp" and out["maintenance"]:
        raise Refused("maintenance is a page: a balancer of TCP has none")
    out["created_at"] = str(e.get("created_at") or "")[:40]
    return out


# ── nginx ────────────────────────────────────────────────────────
def host_port(b):
    a = b["address"]
    return "%s:%d" % ("[%s]" % a if ":" in a else a, b["port"])


def down_ids(e, state):
    """Backends nginx is told not to use: drained, or failing their health check.
    If the checks would take every one that carries traffic, none is taken: a
    check that is itself wrong must not empty the balancer."""
    drained = {b["id"] for b in e["backends"] if b["drain"]}
    if not e.get("health"):
        return drained, False
    failing = {b["id"] for b in e["backends"] if (state.get(str(b["id"])) or {}).get("status") == "down"}
    live = [b for b in e["backends"] if not b["backup"] and b["id"] not in drained]
    if live and all(b["id"] in failing for b in live):
        return drained, True
    return drained | failing, False


def server_line(b, o, down, backup=None):
    parts = ["server %s" % host_port(b)]
    if b["weight"] != 1:
        parts.append("weight=%d" % b["weight"])
    parts.append("max_fails=%d fail_timeout=%ds" % (o["max_fails"], o["fail_timeout"]))
    if b["max_conns"]:
        parts.append("max_conns=%d" % b["max_conns"])
    if b["backup"] if backup is None else backup:
        parts.append("backup")
    if b["id"] in down:
        parts.append("down")
    return "    " + " ".join(parts) + ";"


def upstream(name, servers, method_line="", zone=True, keepalive=0):
    out = ["upstream %s {" % name]
    if method_line:
        out.append("    %s" % method_line)
    if zone:
        out.append("    zone %s 128k;" % name)
    out += servers
    if keepalive:
        out.append("    keepalive %d;" % keepalive)
    out.append("}")
    return out


def location_re(p):
    return ("location ^~ %s {" % p[:-1]) if p.endswith("/*") else ("location = %s {" % p)


def render_http(name, e, state, logs):
    o, v = e["options"], "cipi_lb_%s" % name
    down, _ = down_ids(e, state)
    canary = e["canary"]
    cid = canary["backend"] if canary else None
    main = [b for b in e["backends"] if b["id"] != cid]
    method = {"least-conn": "least_conn;", "ip-hash": "ip_hash;", "uri-hash": "hash $request_uri consistent;",
              "random": "random two least_conn;"}.get(e["method"], "")
    pickable = [b for b in main if not b["backup"] and b["id"] not in down]
    sticky = e["method"] == "sticky" and bool(pickable)
    L = ["# cipi-balancer: %s — written by Cipi (cipi balancer %s). What is changed here is lost at the next command." % (name, name)]
    if o["websocket"] == "on":
        L += ["map $http_upgrade $%s_conn {" % v, "    default upgrade;", "    ''      '';", "}"]
    L += upstream(v, [server_line(b, o, down) for b in main], method, True, o["keepalive"])

    target = v
    if sticky:
        # One group for each backend that takes traffic: itself, then the others
        # as its backups. A visitor without the cookie is given one by weight.
        total = sum(b["weight"] for b in pickable)
        L.append('split_clients "${remote_addr}${http_user_agent}${msec}${connection}" $%s_pick {' % v)
        for b in pickable[:-1]:
            L.append("    %.2f%% %d;" % (100.0 * b["weight"] / total, b["id"]))
        L += ["    * %d;" % pickable[-1]["id"], "}"]
        L += ["map $cookie_%s $%s_route {" % (o["sticky_cookie"], v), "    default $%s_pick;" % v]
        L += ['    "%d" %d;' % (b["id"], b["id"]) for b in pickable]
        L.append("}")
        age = "; Max-Age=%d" % o["sticky_ttl"] if o["sticky_ttl"] else ""
        L += ['map "$cookie_%s:$%s_route" $%s_setcookie {' % (o["sticky_cookie"], v, v),
              '    default "%s=$%s_route; Path=/%s; HttpOnly; SameSite=Lax";' % (o["sticky_cookie"], v, age),
              '    "~^([0-9]+):\\1$" "";', "}"]
        for b in pickable:
            servers = [server_line(b, o, down, False)] + [server_line(x, o, down, True) for x in main if x["id"] != b["id"]]
            L += upstream("%s_b%d" % (v, b["id"]), servers, "", False, o["keepalive"])
        target = "%s_b$%s_route" % (v, v)
    if canary:
        cb = [b for b in e["backends"] if b["id"] == cid][0]
        servers = [server_line(cb, o, down, False)] + [server_line(x, o, down, True) for x in main]
        L += upstream("%s_canary" % v, servers, "", False, o["keepalive"])
        pct = canary["percent"]
        if 0 < pct < 100:
            L += ['split_clients "${remote_addr}%s" $%s_cpick {' % (v, v), "    %d%% 1;" % pct, "    * 0;", "}"]
            pick = "$%s_cpick" % v
        else:
            pick = "1" if pct == 100 else "0"
        L += ["map $http_x_cipi_canary $%s_canary {" % v, "    default %s;" % pick, "    always 1;", "    never 0;", "}"]
        L += ["map $%s_canary $%s_up {" % (v, v), "    default %s;" % target, "    1 %s_canary;" % v, "}"]
        target = "$%s_up" % v
    for i, r in enumerate(e["routes"], 1):
        rb = [b for b in e["backends"] if b["id"] in r["backends"]]
        only_backup = all(b["backup"] for b in rb)
        L += upstream("%s_r%d" % (v, i), [server_line(b, o, down, False if only_backup else None) for b in rb], "", False, o["keepalive"])

    def proxy(to, indent="        ", cookie=False):
        P = ["proxy_pass %s://%s;" % (e["scheme"], to), "proxy_http_version 1.1;",
             "proxy_set_header Host %s;" % (o["host"] or "$host"),
             "proxy_set_header X-Real-IP $remote_addr;",
             "proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;",
             "proxy_set_header X-Forwarded-Proto $scheme;",
             "proxy_set_header X-Forwarded-Host $host;",
             "proxy_set_header X-Forwarded-Port $server_port;"]
        if o["websocket"] == "on":
            P += ["proxy_set_header Upgrade $http_upgrade;", "proxy_set_header Connection $%s_conn;" % v]
        else:
            P.append('proxy_set_header Connection "";')
        P += ["proxy_connect_timeout %ds;" % o["connect_timeout"], "proxy_read_timeout %ds;" % o["timeout"], "proxy_send_timeout %ds;" % o["timeout"]]
        if o["retries"]:
            P += ["proxy_next_upstream error timeout http_502 http_503 http_504;", "proxy_next_upstream_tries %d;" % (o["retries"] + 1)]
        else:
            P.append("proxy_next_upstream off;")
        if o["buffering"] == "off":
            P += ["proxy_buffering off;", "proxy_request_buffering off;"]
        if e["scheme"] == "https":
            P += ["proxy_ssl_server_name on;", "proxy_ssl_name %s;" % (o["host"] or "$host")]
            if o["verify"] == "on":
                P += ["proxy_ssl_verify on;", "proxy_ssl_verify_depth 3;", "proxy_ssl_trusted_certificate /etc/ssl/certs/ca-certificates.crt;"]
        if o["expose"] == "on":
            P.append("add_header X-Cipi-Upstream $upstream_addr always;")
        if cookie:
            P.append("add_header Set-Cookie $%s_setcookie;" % v)
        return [indent + p for p in P]

    L += ["server {", "    listen 80;", "    listen [::]:80;",
          "    server_name %s;" % " ".join([e["domain"]] + e["aliases"]),
          "    access_log %s/nginx-access.log cipi_balancer;" % logs, "    error_log %s/nginx-error.log;" % logs,
          "    client_max_body_size %s;" % o["body"],
          "    location ^~ /.well-known/acme-challenge/ {", '        default_type "text/plain";', "        root /var/www/html;", "        try_files $uri =404;", "    }"]
    if e["maintenance"]:
        L += ["    location / {", '        default_type "text/html";', "        add_header Retry-After 120 always;",
              "        return 503 '<!doctype html><meta charset=\"utf-8\"><title>Back soon</title><body style=\"font-family:system-ui;text-align:center;padding:15vh 1rem\"><h1>Back soon</h1><p>This site is being worked on. Please try again in a few minutes.</p>';",
              "    }"]
    else:
        for i, r in enumerate(e["routes"], 1):
            L += ["    " + location_re(r["path"])] + proxy("%s_r%d" % (v, i)) + ["    }"]
        L += ["    location / {"] + proxy(target, cookie=sticky) + ["    }"]
    L.append("}")
    return "\n".join(L) + "\n"


def render_tcp(name, e, state):
    o, v = e["options"], "cipi_lbs_%s" % name
    down, _ = down_ids(e, state)
    method = {"least-conn": "least_conn;", "ip-hash": "hash $remote_addr consistent;", "random": "random two least_conn;"}.get(e["method"], "")
    L = ["# cipi-balancer (tcp): %s — written by Cipi (cipi balancer %s). What is changed here is lost at the next command." % (name, name)]
    L += upstream(v, [server_line(b, o, down) for b in e["backends"]], method, True, 0)
    L += ["server {", "    listen %d;" % e["port"], "    listen [::]:%d;" % e["port"], "    proxy_pass %s;" % v,
          "    proxy_connect_timeout %ds;" % o["connect_timeout"], "    proxy_timeout %ds;" % o["timeout"]]
    if e["proxy_protocol"]:
        L.append("    proxy_protocol on;")
    if e["allow"]:
        L += ["    allow %s;" % a for a in e["allow"]] + ["    deny all;"]
    L.append("}")
    return "\n".join(L) + "\n"


def main():
    if len(sys.argv) < 3 or sys.argv[1] not in ("validate", "render"):
        sys.stderr.write("usage: cipi-balancer.py validate|render <name>\n")
        return 2
    name = sys.argv[2]
    try:
        data = json.load(sys.stdin)
    except ValueError:
        sys.stderr.write("not JSON\n")
        return 1
    try:
        if sys.argv[1] == "validate":
            json.dump(validate(name, data), sys.stdout, separators=(",", ":"))
            sys.stdout.write("\n")
            return 0
        e = validate(name, data.get("entry"))
        state = data.get("state") or {}
        if e["mode"] == "tcp":
            sys.stdout.write(render_tcp(name, e, state))
        else:
            sys.stdout.write(render_http(name, e, state, str(data.get("logs") or "/var/log/cipi-balancers/%s" % name)))
        return 0
    except Refused as r:
        sys.stderr.write("%s\n" % r)
        return 1


if __name__ == "__main__":
    sys.exit(main())
