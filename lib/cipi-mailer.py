#!/usr/bin/env python3
"""Cipi Mailer's helper: the daily limits Postfix asks about, and what its log says.

  cipi-mailer.py policy <limits.json> <counters.sqlite>
      A Postfix policy service (spawned by master, one request after another on
      standard input): for each recipient of an authenticated sender it answers
      DUNNO — go on — or DEFER when the user or its domain has had its day's
      messages. Nothing is refused when the limits cannot be read: a broken
      counter must not stop the mail.

  cipi-mailer.py usage <limits.json> <counters.sqlite>
      Today's counts, as JSON: {"day": …, "users": {…}, "domains": {…}}.

  cipi-mailer.py log <file> [<file>…] [--lines=N] [--domain=d] [--hours=H]
      The deliveries in Postfix's log, newest first, and their totals — who
      sent, to whom, how it ended. Never a subject, never a body: the log has
      neither.

Run with python3 -I. Standard library only.
"""
import json
import re
import sqlite3
import sys
import time


def load(path, default):
    try:
        with open(path, encoding="utf-8") as fh:
            v = json.load(fh)
        return v if isinstance(v, dict) else default
    except (OSError, ValueError):
        return default


def db(path):
    con = sqlite3.connect(path, timeout=10)
    con.execute("CREATE TABLE IF NOT EXISTS sent (day TEXT NOT NULL, kind TEXT NOT NULL, name TEXT NOT NULL, n INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (day, kind, name))")
    return con


def today():
    return time.strftime("%Y-%m-%d")


def count(con, kind, name):
    row = con.execute("SELECT n FROM sent WHERE day = ? AND kind = ? AND name = ?", (today(), kind, name)).fetchone()
    return row[0] if row else 0


def bump(con, kind, name):
    con.execute("INSERT INTO sent (day, kind, name, n) VALUES (?, ?, ?, 1) ON CONFLICT(day, kind, name) DO UPDATE SET n = n + 1", (today(), kind, name))


def decide(attrs, limits_path, db_path):
    """One request of Postfix's policy protocol → the action."""
    if attrs.get("request") != "smtpd_access_policy" or attrs.get("protocol_state") != "RCPT":
        return "DUNNO"
    user = (attrs.get("sasl_username") or "").lower()
    if "@" not in user:
        return "DUNNO"
    domain = user.rsplit("@", 1)[1]
    limits = load(limits_path, {})
    ulimit = int((limits.get("users") or {}).get(user) or 0)
    dlimit = int((limits.get("domains") or {}).get(domain) or 0)
    try:
        con = db(db_path)
        with con:
            if ulimit and count(con, "user", user) >= ulimit:
                return "DEFER 4.7.1 Daily limit of %d messages reached for %s: try again tomorrow" % (ulimit, user)
            if dlimit and count(con, "domain", domain) >= dlimit:
                return "DEFER 4.7.1 Daily limit of %d messages reached for %s: try again tomorrow" % (dlimit, domain)
            bump(con, "user", user)
            bump(con, "domain", domain)
            con.execute("DELETE FROM sent WHERE day < ?", (time.strftime("%Y-%m-%d", time.localtime(time.time() - 40 * 86400)),))
        con.close()
    except sqlite3.Error:
        return "DUNNO"
    return "DUNNO"


def cmd_policy(limits_path, db_path):
    attrs = {}
    for raw in sys.stdin:
        line = raw.rstrip("\n")
        if line == "":
            if attrs:
                sys.stdout.write("action=%s\n\n" % decide(attrs, limits_path, db_path))
                sys.stdout.flush()
            attrs = {}
            continue
        k, _, v = line.partition("=")
        attrs[k] = v
    return 0


def cmd_usage(limits_path, db_path):
    out = {"day": today(), "users": {}, "domains": {}}
    try:
        # Read, and nothing else: the file is the policy user's — root asking must not make it, nor a file beside it.
        con = sqlite3.connect("file:%s?mode=ro" % db_path, uri=True, timeout=5)
        for kind, name, n in con.execute("SELECT kind, name, n FROM sent WHERE day = ?", (today(),)):
            out["users" if kind == "user" else "domains"][name] = n
        con.close()
    except sqlite3.Error:
        pass
    print(json.dumps(out))
    return 0


LINE = re.compile(r"^(?P<ts>\S+\s+\d+\s+[\d:]+|\d{4}-\d\d-\d\dT[\d:.+-]+)\s+\S+\s+postfix(?:/[\w-]+)*/(?P<svc>\w+)\[\d+\]:\s+(?P<qid>[0-9A-F]{6,}|[0-9B-Zb-z]{10,}):\s+(?P<rest>.*)$")
STATUS = re.compile(r"to=<(?P<to>[^>]*)>.*?relay=(?P<relay>[^,]+),.*?dsn=(?P<dsn>[\d.]+), status=(?P<status>\w+)(?: \((?P<why>.*)\))?$")
MONTHS = {m: i + 1 for i, m in enumerate("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec".split())}


def when(ts):
    """A log line's time as seconds since the epoch (the year of a classic syslog stamp is this one, or the last)."""
    try:
        if ts[:4].isdigit():
            return time.mktime(time.strptime(ts[:19], "%Y-%m-%dT%H:%M:%S"))
        mon, day, hms = ts.split()
        now = time.localtime()
        t = time.mktime(time.strptime("%d %d %s %s" % (now.tm_year, MONTHS[mon], day, hms), "%Y %m %d %H:%M:%S"))
        return t if t <= time.time() + 86400 else time.mktime(time.strptime("%d %d %s %s" % (now.tm_year - 1, MONTHS[mon], day, hms), "%Y %m %d %H:%M:%S"))
    except (ValueError, KeyError):
        return 0.0


def cmd_log(args):
    files, lines, domain, hours = [], 100, "", 24
    for a in args:
        if a.startswith("--lines="):
            lines = max(1, min(2000, int(a[8:] or 100)))
        elif a.startswith("--domain="):
            domain = a[9:].lower()
        elif a.startswith("--hours="):
            hours = max(1, min(24 * 31, int(a[8:] or 24)))
        else:
            files.append(a)
    msgs, rows = {}, []
    for path in files:
        try:
            fh = open(path, encoding="utf-8", errors="replace")
        except OSError:
            continue
        with fh:
            for raw in fh:
                m = LINE.match(raw.rstrip("\n"))
                if not m:
                    continue
                qid, rest = m.group("qid"), m.group("rest")
                info = msgs.setdefault(qid, {"from": "", "user": ""})
                if rest.startswith("client="):
                    u = re.search(r"sasl_username=(\S+)", rest)
                    if u:
                        info["user"] = u.group(1).lower()
                elif rest.startswith("from=<"):
                    info["from"] = rest[6:rest.find(">")].lower()
                elif rest.startswith("to=<"):
                    s = STATUS.search(rest)
                    if not s:
                        continue
                    sender = info["from"]
                    dom = (info["user"] or sender).rsplit("@", 1)[-1] if "@" in (info["user"] or sender) else ""
                    rows.append({"at": int(when(m.group("ts"))), "id": qid, "from": sender, "user": info["user"] or None, "domain": dom or None, "to": s.group("to").lower(),
                                 "status": s.group("status"), "dsn": s.group("dsn"), "relay": s.group("relay"), "detail": (s.group("why") or "")[:200]})
    if domain:
        rows = [r for r in rows if r["domain"] == domain]
    since = time.time() - hours * 3600
    recent = [r for r in rows if r["at"] >= since]
    totals, by_domain = {"sent": 0, "deferred": 0, "bounced": 0, "other": 0}, {}
    for r in recent:
        k = r["status"] if r["status"] in ("sent", "deferred", "bounced") else "other"
        totals[k] += 1
        d = by_domain.setdefault(r["domain"] or "-", {"sent": 0, "deferred": 0, "bounced": 0, "other": 0})
        d[k] += 1
    rows.sort(key=lambda r: r["at"], reverse=True)
    print(json.dumps({"hours": hours, "totals": totals, "domains": by_domain, "deliveries": rows[:lines]}))
    return 0


def main(argv):
    if len(argv) >= 4 and argv[1] == "policy":
        return cmd_policy(argv[2], argv[3])
    if len(argv) >= 4 and argv[1] == "usage":
        return cmd_usage(argv[2], argv[3])
    if len(argv) >= 3 and argv[1] == "log":
        return cmd_log(argv[2:])
    sys.stderr.write(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
