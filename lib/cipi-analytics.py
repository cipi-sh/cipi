#!/usr/bin/env python3
"""Cipi — analytics: an app's visits, kept as counts.

    cipi-analytics.py collect <db> <log dir> <settings json> [geo db]   read what nginx logged since last time
    cipi-analytics.py query   <db> <from YYYY-MM-DD> <to YYYY-MM-DD> <top n> <settings json> [geo db]
    cipi-analytics.py prune   <db> <settings json>                      apply the retention
    cipi-analytics.py purge   <db> [before YYYY-MM-DD]                  delete data
    cipi-analytics.py geo     <csv or csv.gz of "first,last,CC" rows> <geo db>   build the country lookup

No request writes to this database: nginx writes its access log as it always
did, and `collect` — one process, once a minute — reads the new lines and
adds them to counters in one transaction. What is kept:
  days     one row a day: requests, bytes, answers by class, bots, visitors
           (all, new, returning), and a HyperLogLog of that day's visitors,
           so that the visitors of any period can be counted;
  hours    the same counts by hour, for the last weeks;
  dim      per day: addresses, referrers, countries, client addresses,
           browsers, systems, devices, status codes — the top of each;
  visitors one row per visitor seen lately: a keyed hash of address and
           user agent (the key is this app's own, the address is not kept
           there), with the first and the last day it came.
Days are days of UTC.
"""
import gzip
import hashlib
import hmac
import ipaddress
import json
import os
import re
import sqlite3
import sys
import time
import zlib
from collections import defaultdict

LINE = re.compile(r'^(\S+) \S+ \S+ \[([^\]]+)\] "([A-Z]{3,10}) (\S+)[^"]*" (\d{3}) (\d+|-) "([^"]*)" "([^"]*)"(.*)$')
RT = re.compile(r' rt=([0-9.]+)')
MONTHS = {m: i + 1 for i, m in enumerate("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec".split())}
BOT = re.compile(r"bot|crawl|spider|slurp|fetch|scan|monitor|curl|wget|python-|go-http-client|headless|preview|feed|zgrab|nuclei|nikto|sqlmap|nmap|httpx|libwww|okhttp|axios|java/|uptime|pingdom|statuscake|cipi-", re.I)
ASSET = re.compile(r"\.(?:css|js|mjs|map|png|jpe?g|gif|webp|avif|svg|ico|woff2?|ttf|otf|eot|mp4|webm|mp3|pdf|zip|gz|txt|xml|json)$", re.I)
CAPS = {"path": 500, "ref": 200, "ip": 300, "cc": 300, "ua": 50, "os": 30, "dev": 10, "code": 80}
HOURS_KEPT_DAYS = 35
MAX_LINES = 600000
HLL_P = 12
HLL_M = 1 << HLL_P

SCHEMA = """
CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT);
CREATE TABLE IF NOT EXISTS days(d INTEGER PRIMARY KEY, req INTEGER NOT NULL DEFAULT 0, bytes INTEGER NOT NULL DEFAULT 0,
    s2 INTEGER NOT NULL DEFAULT 0, s3 INTEGER NOT NULL DEFAULT 0, s4 INTEGER NOT NULL DEFAULT 0, s5 INTEGER NOT NULL DEFAULT 0,
    bots INTEGER NOT NULL DEFAULT 0, pages INTEGER NOT NULL DEFAULT 0, visitors INTEGER NOT NULL DEFAULT 0, new_v INTEGER NOT NULL DEFAULT 0,
    ret_v INTEGER NOT NULL DEFAULT 0, rt_ms INTEGER NOT NULL DEFAULT 0, rt_n INTEGER NOT NULL DEFAULT 0, hll BLOB);
CREATE TABLE IF NOT EXISTS hours(h INTEGER PRIMARY KEY, req INTEGER NOT NULL DEFAULT 0, bytes INTEGER NOT NULL DEFAULT 0,
    s2 INTEGER NOT NULL DEFAULT 0, s3 INTEGER NOT NULL DEFAULT 0, s4 INTEGER NOT NULL DEFAULT 0, s5 INTEGER NOT NULL DEFAULT 0,
    bots INTEGER NOT NULL DEFAULT 0, visitors INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS dim(d INTEGER NOT NULL, kind TEXT NOT NULL, key TEXT NOT NULL, req INTEGER NOT NULL DEFAULT 0,
    bytes INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(d, kind, key)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS visitors(vid INTEGER PRIMARY KEY, first_d INTEGER NOT NULL, last_d INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS visitors_last ON visitors(last_d);
"""


def connect(path):
    new = not os.path.exists(path)
    db = sqlite3.connect(path, timeout=30)
    db.execute("PRAGMA journal_mode=WAL")
    db.execute("PRAGMA synchronous=NORMAL")
    db.executescript(SCHEMA)
    if new:
        os.chmod(path, 0o600)
        db.execute("INSERT OR IGNORE INTO meta VALUES('salt', ?)", (os.urandom(32).hex(),))
        db.execute("INSERT OR IGNORE INTO meta VALUES('created', ?)", (time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),))
        db.commit()
    return db


def meta(db, k, default=None):
    row = db.execute("SELECT v FROM meta WHERE k = ?", (k,)).fetchone()
    return row[0] if row else default


def set_meta(db, k, v):
    db.execute("INSERT INTO meta VALUES(?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v", (k, str(v)))


def settings(raw):
    try:
        s = json.loads(raw) if raw else {}
    except ValueError:
        s = {}

    def num(k, d, lo, hi):
        try:
            return max(lo, min(hi, int(s.get(k, d))))
        except (TypeError, ValueError):
            return d
    return {"retention_months": num("retention_months", 24, 1, 24), "ip_days": num("ip_days", 30, 0, 730),
            "returning_days": num("returning_days", 90, 1, 730), "anonymize": bool(s.get("anonymize", False)),
            "domain": str(s.get("domain") or "").lower()}


# ── time ─────────────────────────────────────────────────────────
def _days(y, m, d):
    y -= m <= 2
    era = (y if y >= 0 else y - 399) // 400
    yoe = y - era * 400
    doy = (153 * (m + (-3 if m > 2 else 9)) + 2) // 5 + d - 1
    return era * 146097 + yoe * 365 + yoe // 4 - yoe // 100 + doy - 719468


def epoch(stamp):
    try:
        d, mon, rest = stamp.split("/", 2)
        y, hh, mm, tail = rest.split(":", 3)
        ss, zone = tail.split(" ", 1)
        off = (int(zone[1:3]) * 3600 + int(zone[3:5]) * 60) * (-1 if zone[0] == "-" else 1)
        return _days(int(y), MONTHS[mon], int(d)) * 86400 + int(hh) * 3600 + int(mm) * 60 + int(ss) - off
    except (ValueError, KeyError, IndexError):
        return None


def day_of(t):
    g = time.gmtime(t)
    return g.tm_year * 10000 + g.tm_mon * 100 + g.tm_mday


def day_epoch(d):
    return _days(d // 10000, d // 100 % 100, d % 100) * 86400


def day_str(d):
    return "%04d-%02d-%02d" % (d // 10000, d // 100 % 100, d % 100)


def parse_day(s):
    m = re.match(r"^(\d{4})-(\d{2})-(\d{2})$", s or "")
    if not m:
        raise ValueError("a day is YYYY-MM-DD")
    y, mo, d = int(m.group(1)), int(m.group(2)), int(m.group(3))
    if not (1 <= mo <= 12 and 1 <= d <= 31 and 2000 <= y <= 2200):
        raise ValueError("a day is YYYY-MM-DD")
    return y * 10000 + mo * 100 + d


# ── HyperLogLog: how many different visitors, in 4 KB a day ──────
def hll_load(blob):
    if not blob:
        return bytearray(HLL_M)
    try:
        b = bytearray(zlib.decompress(blob))
        return b if len(b) == HLL_M else bytearray(HLL_M)
    except zlib.error:
        return bytearray(HLL_M)


def hll_add(reg, h):
    h &= (1 << 64) - 1
    i = h >> (64 - HLL_P)
    w = h & ((1 << (64 - HLL_P)) - 1)
    rank = (64 - HLL_P) - w.bit_length() + 1
    if rank > reg[i]:
        reg[i] = rank


def hll_merge(a, b):
    for i in range(HLL_M):
        if b[i] > a[i]:
            a[i] = b[i]


def hll_count(reg):
    s, zeros = 0.0, 0
    for r in reg:
        s += 2.0 ** -r
        zeros += r == 0
    e = 0.7213 / (1 + 1.079 / HLL_M) * HLL_M * HLL_M / s
    if e <= 2.5 * HLL_M and zeros:
        import math
        e = HLL_M * math.log(HLL_M / zeros)
    return int(round(e))


# ── who, from where, with what ───────────────────────────────────
def browser(ua):
    if "Edg/" in ua or "Edge/" in ua:
        return "Edge"
    if "OPR/" in ua or "Opera" in ua:
        return "Opera"
    if "SamsungBrowser" in ua:
        return "Samsung Internet"
    if "Firefox/" in ua or "FxiOS" in ua:
        return "Firefox"
    if "Chrome/" in ua or "CriOS" in ua:
        return "Chrome"
    if "Safari/" in ua and "Version/" in ua:
        return "Safari"
    if "MSIE" in ua or "Trident/" in ua:
        return "Internet Explorer"
    return "Other"


def system(ua):
    if "Android" in ua:
        return "Android"
    if "iPhone" in ua or "iPad" in ua or "iPod" in ua:
        return "iOS"
    if "Windows" in ua:
        return "Windows"
    if "Mac OS X" in ua or "Macintosh" in ua:
        return "macOS"
    if "CrOS" in ua:
        return "ChromeOS"
    if "Linux" in ua or "X11" in ua:
        return "Linux"
    return "Other"


def device(ua):
    if "iPad" in ua or "Tablet" in ua or ("Android" in ua and "Mobile" not in ua):
        return "tablet"
    if "Mobi" in ua or "iPhone" in ua or "Android" in ua:
        return "mobile"
    return "desktop"


def clean_path(target):
    p = target.split("?", 1)[0].split("#", 1)[0]
    if p.startswith("http://") or p.startswith("https://"):
        p = "/" + p.split("/", 3)[3] if p.count("/") >= 3 else "/"
    return p[:200] if p else "/"


def ip_key(ip):
    try:
        a = ipaddress.ip_address(ip)
    except ValueError:
        return None, None
    packed = a.packed if a.version == 6 else b"\x00" * 10 + b"\xff\xff" + a.packed
    return a, packed


def anonymized(a):
    if a.version == 4:
        return str(ipaddress.ip_network("%s/24" % a, strict=False).network_address)
    return str(ipaddress.ip_network("%s/48" % a, strict=False).network_address)


class Geo:
    def __init__(self, path):
        self.db = None
        self.cache = {}
        if path and os.path.exists(path):
            try:
                self.db = sqlite3.connect("file:%s?mode=ro" % path, uri=True)
            except sqlite3.Error:
                self.db = None

    def country(self, packed):
        if self.db is None or packed is None:
            return ""
        hit = self.cache.get(packed)
        if hit is not None:
            return hit
        try:
            row = self.db.execute("SELECT last, cc FROM r WHERE first <= ? ORDER BY first DESC LIMIT 1", (packed,)).fetchone()
        except sqlite3.Error:
            row = None
        cc = row[1] if row and bytes(row[0]) >= packed else ""
        if len(self.cache) < 200000:
            self.cache[packed] = cc
        return cc


# ── collect ──────────────────────────────────────────────────────
def new_lines(db, logdir):
    """The lines written since last time, across a rotation. Yields text lines; records where it stopped."""
    cur = os.path.join(logdir, "nginx-access.log")
    try:
        st = os.stat(cur)
    except OSError:
        return [], None
    inode, offset = int(meta(db, "log_inode", 0)), int(meta(db, "log_offset", 0))
    out, budget = [], MAX_LINES
    if inode and inode != st.st_ino:
        # Rotated: what was left unread is at the end of the file it became.
        old = cur + ".1"
        try:
            if os.stat(old).st_ino == inode:
                with open(old, "rb") as fh:
                    fh.seek(offset)
                    for raw in fh:
                        out.append(raw)
        except OSError:
            pass
        offset = 0
    elif not inode or st.st_size < offset:
        # Never read before, or cut short where it stands (copytruncate): from its start.
        offset = 0
    with open(cur, "rb") as fh:
        fh.seek(offset)
        pos = offset
        for raw in fh:
            if not raw.endswith(b"\n"):
                break
            out.append(raw)
            pos += len(raw)
            budget -= 1
            if budget <= 0:
                break
    return out, (st.st_ino, pos)


def collect(db_path, logdir, raw_settings, geo_path=None):
    cfg = settings(raw_settings)
    db = connect(db_path)
    salt = bytes.fromhex(meta(db, "salt"))
    if meta(db, "started") is None:
        # Turned on now: history starts now, not at the top of a log that is days long.
        try:
            st = os.stat(os.path.join(logdir, "nginx-access.log"))
            set_meta(db, "log_inode", st.st_ino)
            set_meta(db, "log_offset", st.st_size)
        except OSError:
            pass
        set_meta(db, "started", time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()))
        db.commit()
        print(json.dumps({"lines": 0, "started": True}))
        return 0
    lines, where = new_lines(db, logdir)
    if where is None:
        print(json.dumps({"lines": 0, "log": False}))
        return 0
    geo = Geo(geo_path)
    days = defaultdict(lambda: [0] * 9)      # req bytes s2 s3 s4 s5 bots pages rt_ms(+rt_n in [9]) …
    rtn = defaultdict(int)
    hours = defaultdict(lambda: [0] * 8)     # req bytes s2 s3 s4 s5 bots visitors
    dims = defaultdict(lambda: [0, 0])
    seen = []                                # (vid, day, hour) in order, people only
    parsed = 0
    for raw in lines:
        m = LINE.match(raw.decode("utf-8", "replace"))
        if not m:
            continue
        ip, stamp, method, target, status, size, ref, ua, rest = m.groups()
        t = epoch(stamp)
        if t is None:
            continue
        parsed += 1
        d, h = day_of(t), t // 3600
        size = 0 if size == "-" else int(size)
        cls = int(status[0])
        bot = (not ua) or ua == "-" or bool(BOT.search(ua))
        path = clean_path(target)
        a, packed = ip_key(ip)
        D, H = days[d], hours[h]
        D[0] += 1; D[1] += size; H[0] += 1; H[1] += size
        if 2 <= cls <= 5:
            D[cls] += 1; H[cls] += 1
        if bot:
            D[6] += 1; H[6] += 1
        page = not ASSET.search(path)
        if page and not bot and cls in (2, 3):
            D[7] += 1
        r = RT.search(rest) if rest else None
        if r and page:
            D[8] += int(float(r.group(1)) * 1000); rtn[d] += 1
        for kind, key in (("path", path), ("code", status)):
            e = dims[(d, kind, key)]; e[0] += 1; e[1] += size
        cc = geo.country(packed)
        if cc:
            e = dims[(d, "cc", cc)]; e[0] += 1; e[1] += size
        if a is not None and cfg["ip_days"] > 0:
            e = dims[(d, "ip", anonymized(a) if cfg["anonymize"] else str(a))]; e[0] += 1; e[1] += size
        if bot:
            e = dims[(d, "dev", "bot")]; e[0] += 1; e[1] += size
            continue
        if ref and ref != "-":
            host = (ref.split("/")[2] if ref.count("/") >= 2 else ref)[:120].lower()
            if host and host != cfg["domain"] and not host.endswith("." + cfg["domain"] if cfg["domain"] else "\0"):
                e = dims[(d, "ref", host)]; e[0] += 1; e[1] += size
        for kind, key in (("ua", browser(ua)), ("os", system(ua)), ("dev", device(ua))):
            e = dims[(d, kind, key)]; e[0] += 1; e[1] += size
        vid = int.from_bytes(hmac.new(salt, (ip + "\n" + ua).encode("utf-8", "replace"), hashlib.sha256).digest()[:8], "big", signed=True)
        seen.append((vid, d, h))

    # Who is new, who is back: against the visitors kept.
    known = {}
    ids = list({v for v, _, _ in seen})
    for i in range(0, len(ids), 800):
        chunk = ids[i:i + 800]
        for vid, first_d, last_d in db.execute("SELECT vid, first_d, last_d FROM visitors WHERE vid IN (%s)" % ",".join("?" * len(chunk)), chunk):
            known[vid] = [first_d, last_d, False]
    hlls, vis = {}, defaultdict(lambda: [0, 0, 0])   # day → visitors, new, returning
    for vid, d, h in seen:
        k = known.get(vid)
        if k is None:
            known[vid] = [d, d, True]
            vis[d][0] += 1; vis[d][1] += 1
        elif k[1] < d:
            k[1] = d; k[2] = True
            vis[d][0] += 1; vis[d][2] += 1
        else:
            continue
        hours[h][7] += 1
        if d not in hlls:
            row = db.execute("SELECT hll FROM days WHERE d = ?", (d,)).fetchone()
            hlls[d] = hll_load(row[0] if row else None)
        hll_add(hlls[d], vid)

    with db:
        for d, D in days.items():
            v = vis.get(d, (0, 0, 0))
            db.execute("""INSERT INTO days(d, req, bytes, s2, s3, s4, s5, bots, pages, visitors, new_v, ret_v, rt_ms, rt_n) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(d) DO UPDATE SET req = req + excluded.req, bytes = bytes + excluded.bytes, s2 = s2 + excluded.s2, s3 = s3 + excluded.s3,
                s4 = s4 + excluded.s4, s5 = s5 + excluded.s5, bots = bots + excluded.bots, pages = pages + excluded.pages, visitors = visitors + excluded.visitors,
                new_v = new_v + excluded.new_v, ret_v = ret_v + excluded.ret_v, rt_ms = rt_ms + excluded.rt_ms, rt_n = rt_n + excluded.rt_n""",
                       (d, D[0], D[1], D[2], D[3], D[4], D[5], D[6], D[7], v[0], v[1], v[2], D[8], rtn[d]))
        for d, reg in hlls.items():
            db.execute("UPDATE days SET hll = ? WHERE d = ?", (zlib.compress(bytes(reg), 6), d))
        for h, H in hours.items():
            db.execute("""INSERT INTO hours(h, req, bytes, s2, s3, s4, s5, bots, visitors) VALUES(?,?,?,?,?,?,?,?,?)
                ON CONFLICT(h) DO UPDATE SET req = req + excluded.req, bytes = bytes + excluded.bytes, s2 = s2 + excluded.s2, s3 = s3 + excluded.s3,
                s4 = s4 + excluded.s4, s5 = s5 + excluded.s5, bots = bots + excluded.bots, visitors = visitors + excluded.visitors""", (h, *H))
        db.executemany("""INSERT INTO dim(d, kind, key, req, bytes) VALUES(?,?,?,?,?)
            ON CONFLICT(d, kind, key) DO UPDATE SET req = req + excluded.req, bytes = bytes + excluded.bytes""",
                       [(d, kind, key, e[0], e[1]) for (d, kind, key), e in dims.items()])
        db.executemany("INSERT INTO visitors(vid, first_d, last_d) VALUES(?,?,?) ON CONFLICT(vid) DO UPDATE SET last_d = excluded.last_d",
                       [(vid, k[0], k[1]) for vid, k in known.items() if k[2]])
        set_meta(db, "log_inode", where[0])
        set_meta(db, "log_offset", where[1])
        set_meta(db, "collected", time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()))
    # Once a day: the long tail of each closed day is folded into "(other)", and the retention applied.
    today = day_of(time.time())
    if int(meta(db, "sealed", 0)) < today:
        seal(db, today)
        prune(db, cfg)
        with db:
            set_meta(db, "sealed", today)
    print(json.dumps({"lines": parsed, "more": len(lines) >= MAX_LINES}))
    return 0


def seal(db, today):
    with db:
        for d, kind, n in db.execute("SELECT d, kind, COUNT(*) FROM dim WHERE d < ? GROUP BY d, kind", (today,)).fetchall():
            cap = CAPS.get(kind, 200)
            if n <= cap + 1:
                continue
            rows = db.execute("SELECT key, req, bytes FROM dim WHERE d = ? AND kind = ? AND key != '(other)' ORDER BY req DESC, key", (d, kind)).fetchall()
            tail = rows[cap:]
            if not tail:
                continue
            db.executemany("DELETE FROM dim WHERE d = ? AND kind = ? AND key = ?", [(d, kind, k) for k, _, _ in tail])
            db.execute("""INSERT INTO dim(d, kind, key, req, bytes) VALUES(?,?,'(other)',?,?)
                ON CONFLICT(d, kind, key) DO UPDATE SET req = req + excluded.req, bytes = bytes + excluded.bytes""",
                       (d, kind, sum(r for _, r, _ in tail), sum(b for _, _, b in tail)))


def shift_day(d, days):
    return day_of(day_epoch(d) + days * 86400)


def prune(db, cfg):
    today = day_of(time.time())
    keep_from = shift_day(today, -int(cfg["retention_months"] * 30.44) - 1)
    with db:
        db.execute("DELETE FROM days WHERE d < ?", (keep_from,))
        db.execute("DELETE FROM dim WHERE d < ?", (keep_from,))
        db.execute("DELETE FROM hours WHERE h < ?", (int(time.time()) // 3600 - HOURS_KEPT_DAYS * 24,))
        if cfg["ip_days"] == 0:
            db.execute("DELETE FROM dim WHERE kind = 'ip'")
        else:
            db.execute("DELETE FROM dim WHERE kind = 'ip' AND d < ?", (shift_day(today, -cfg["ip_days"]),))
        db.execute("DELETE FROM visitors WHERE last_d < ?", (shift_day(today, -cfg["returning_days"]),))


# ── query ────────────────────────────────────────────────────────
def totals(db, a, b):
    row = db.execute("""SELECT COALESCE(SUM(req),0), COALESCE(SUM(bytes),0), COALESCE(SUM(s2),0), COALESCE(SUM(s3),0), COALESCE(SUM(s4),0), COALESCE(SUM(s5),0),
        COALESCE(SUM(bots),0), COALESCE(SUM(pages),0), COALESCE(SUM(new_v),0), COALESCE(SUM(rt_ms),0), COALESCE(SUM(rt_n),0), COUNT(*), COALESCE(SUM(visitors),0)
        FROM days WHERE d BETWEEN ? AND ?""", (a, b)).fetchone()
    reg, single = bytearray(HLL_M), None
    rows = db.execute("SELECT visitors, hll FROM days WHERE d BETWEEN ? AND ? AND hll IS NOT NULL", (a, b)).fetchall()
    for v, blob in rows:
        hll_merge(reg, hll_load(blob))
    # One day: the exact count. More: the estimate, never above the sum of the days nor below the busiest day.
    if len(rows) == 1:
        uniq = rows[0][0]
    elif rows:
        uniq = max(max(v for v, _ in rows), min(hll_count(reg), row[12]))
    else:
        uniq = 0
    new = min(row[8], uniq)
    return {"requests": row[0], "bytes": row[1], "s2xx": row[2], "s3xx": row[3], "s4xx": row[4], "s5xx": row[5], "bots": row[6], "pages": row[7],
            "visitors": uniq, "new_visitors": new, "returning_visitors": max(0, uniq - new),
            "avg_ms": int(row[9] / row[10]) if row[10] else None, "days_with_data": row[11]}


def top(db, a, b, kind, n):
    return [{"key": k, "requests": r, "bytes": by} for k, r, by in db.execute(
        "SELECT key, SUM(req) AS r, SUM(bytes) FROM dim WHERE d BETWEEN ? AND ? AND kind = ? GROUP BY key ORDER BY r DESC, key LIMIT ?", (a, b, kind, n))]


def query(db_path, frm, to, n, raw_settings, geo_path=None):
    cfg = settings(raw_settings)
    a, b = parse_day(frm), parse_day(to)
    if a > b:
        a, b = b, a
    span = (day_epoch(b) - day_epoch(a)) // 86400 + 1
    if span > 760:
        raise ValueError("a period is two years at most")
    if not os.path.exists(db_path):
        print(json.dumps({"from": day_str(a), "to": day_str(b), "days": span, "collected_at": None, "totals": None, "empty": True}))
        return 0
    db = connect(db_path)
    out = {"from": day_str(a), "to": day_str(b), "days": span, "empty": False, "collected_at": meta(db, "collected"), "started_at": meta(db, "started"),
           "geo": bool(geo_path and os.path.exists(geo_path)), "settings": {k: cfg[k] for k in ("retention_months", "ip_days", "returning_days", "anonymize")}}
    out["totals"] = totals(db, a, b)
    pa, pb = shift_day(a, -span), shift_day(a, -1)
    prev = totals(db, pa, pb)
    out["previous"] = {"from": day_str(pa), "to": day_str(pb), "requests": prev["requests"], "bytes": prev["bytes"], "visitors": prev["visitors"],
                       "pages": prev["pages"], "s5xx": prev["s5xx"]} if prev["days_with_data"] else None
    first = db.execute("SELECT MIN(d), MAX(d) FROM days").fetchone()
    out["first_day"] = day_str(first[0]) if first and first[0] else None
    out["last_day"] = day_str(first[1]) if first and first[1] else None
    tl = []
    h0, h1 = day_epoch(a) // 3600, day_epoch(b) // 3600 + 23
    have_hours = span <= 3 and db.execute("SELECT 1 FROM hours WHERE h BETWEEN ? AND ? LIMIT 1", (h0, h1)).fetchone()
    if have_hours:
        rows = {r[0]: r for r in db.execute("SELECT h, req, bytes, s4, s5, bots, visitors FROM hours WHERE h BETWEEN ? AND ?", (h0, h1))}
        now_h = int(time.time()) // 3600
        for h in range(h0, min(h1, now_h) + 1):
            r = rows.get(h, (h, 0, 0, 0, 0, 0, 0))
            tl.append({"t": time.strftime("%Y-%m-%dT%H:00:00Z", time.gmtime(h * 3600)), "requests": r[1], "bytes": r[2], "errors": r[4], "not_found_or_refused": r[3], "bots": r[5], "visitors": r[6]})
        out["step"] = "hour"
    else:
        rows = {r[0]: r for r in db.execute("SELECT d, req, bytes, s4, s5, bots, visitors, new_v, ret_v FROM days WHERE d BETWEEN ? AND ?", (a, b))}
        d, today = a, day_of(time.time())
        while d <= b and d <= today:
            r = rows.get(d, (d, 0, 0, 0, 0, 0, 0, 0, 0))
            tl.append({"t": day_str(d), "requests": r[1], "bytes": r[2], "errors": r[4], "not_found_or_refused": r[3], "bots": r[5], "visitors": r[6], "new_visitors": r[7], "returning_visitors": r[8]})
            d = shift_day(d, 1)
        out["step"] = "day"
    out["timeline"] = tl
    out["statuses"] = top(db, a, b, "code", 60)
    out["countries"] = top(db, a, b, "cc", max(n, 250))
    for name, kind in (("paths", "path"), ("referrers", "ref"), ("ips", "ip"), ("browsers", "ua"), ("systems", "os"), ("devices", "dev")):
        out[name] = top(db, a, b, kind, n)
    out["size_bytes"] = os.path.getsize(db_path)
    out["known_visitors"] = db.execute("SELECT COUNT(*) FROM visitors").fetchone()[0]
    print(json.dumps(out, separators=(",", ":")))
    return 0


def purge(db_path, before=None):
    if not os.path.exists(db_path):
        return 0
    db = connect(db_path)
    with db:
        if before:
            d = parse_day(before)
            db.execute("DELETE FROM days WHERE d < ?", (d,))
            db.execute("DELETE FROM dim WHERE d < ?", (d,))
            db.execute("DELETE FROM hours WHERE h < ?", (day_epoch(d) // 3600,))
            db.execute("DELETE FROM visitors WHERE last_d < ?", (d,))
        else:
            for t in ("days", "dim", "hours", "visitors"):
                db.execute("DELETE FROM %s" % t)
    db.execute("VACUUM")
    return 0


def geo_build(src, dest):
    opener = gzip.open if src.endswith(".gz") else open
    tmp = dest + ".tmp"
    if os.path.exists(tmp):
        os.remove(tmp)
    db = sqlite3.connect(tmp)
    db.execute("CREATE TABLE r(first BLOB PRIMARY KEY, last BLOB NOT NULL, cc TEXT NOT NULL) WITHOUT ROWID")
    n, batch = 0, []
    with opener(src, "rt", errors="replace") as fh:
        for line in fh:
            parts = line.strip().split(",")
            if len(parts) < 3 or not re.match(r"^[A-Z]{2}$", parts[2].strip('"')):
                continue
            a, pa = ip_key(parts[0].strip('"'))
            b, pb = ip_key(parts[1].strip('"'))
            if pa is None or pb is None:
                continue
            batch.append((pa, pb, parts[2].strip('"')))
            n += 1
            if len(batch) >= 20000:
                db.executemany("INSERT OR REPLACE INTO r VALUES(?,?,?)", batch)
                batch = []
    if batch:
        db.executemany("INSERT OR REPLACE INTO r VALUES(?,?,?)", batch)
    db.execute("CREATE TABLE info(k TEXT PRIMARY KEY, v TEXT)")
    db.execute("INSERT INTO info VALUES('ranges', ?), ('built', ?)", (str(n), time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())))
    db.commit()
    db.close()
    if n < 10:
        os.remove(tmp)
        sys.stderr.write("no address range could be read from %s\n" % src)
        return 1
    os.replace(tmp, dest)
    os.chmod(dest, 0o644)
    print(json.dumps({"ranges": n}))
    return 0


def main():
    a = sys.argv[1:]
    try:
        if len(a) >= 4 and a[0] == "collect":
            return collect(a[1], a[2], a[3], a[4] if len(a) > 4 else None)
        if len(a) >= 6 and a[0] == "query":
            return query(a[1], a[2], a[3], max(1, min(500, int(a[4]))), a[5], a[6] if len(a) > 6 else None)
        if len(a) == 3 and a[0] == "prune":
            db = connect(a[1]); seal(db, day_of(time.time())); prune(db, settings(a[2])); return 0
        if len(a) in (2, 3) and a[0] == "purge":
            return purge(a[1], a[2] if len(a) == 3 else None)
        if len(a) == 3 and a[0] == "geo":
            return geo_build(a[1], a[2])
    except ValueError as e:
        sys.stderr.write("%s\n" % e)
        return 1
    except sqlite3.Error as e:
        sys.stderr.write("the analytics database could not be used: %s\n" % e)
        return 1
    sys.stderr.write("usage: cipi-analytics.py collect|query|prune|purge|geo …\n")
    return 2


if __name__ == "__main__":
    sys.exit(main())
