#!/usr/bin/env python3
"""Cipi — the slow query log, read: which queries, of which database, cost the time.

    cipi-slowlog.py digest <log file>[,<log file>…] <since epoch|0> <top n> <db→app json> [<only: db,db…>]

Reads MariaDB's and MySQL's slow query log (the two formats). Queries that
differ only by their values are one: numbers and strings become ?, lists
become (?+). What is printed is that shape, never a value — a slow log holds
whatever the application sent, customers' data included.
"""
import gzip
import json
import re
import sys
import time

TIME_MARIA = re.compile(r"^# Time: (\d{2})(\d{2})(\d{2})\s+(\d{1,2}):(\d{2}):(\d{2})")
TIME_MYSQL = re.compile(r"^# Time: (\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})")
USER = re.compile(r"^# User@Host: (\S+?)\[")
SCHEMA = re.compile(r"\bSchema: (\S*)")
QTIME = re.compile(r"^# Query_time: ([\d.]+)\s+Lock_time: ([\d.]+)\s+Rows_sent: (\d+)\s+Rows_examined: (\d+)")
SETTS = re.compile(r"^SET timestamp=(\d+)")
USE = re.compile(r"^use `?([A-Za-z0-9_$-]+)`?;", re.I)


def fingerprint(q):
    q = re.sub(r"/\*.*?\*/", " ", q, flags=re.S)
    q = re.sub(r"(?m)(--|#)[^\n]*$", " ", q)
    q = re.sub(r"'(?:[^'\\]|\\.|'')*'", "?", q, flags=re.S)
    q = re.sub(r'"(?:[^"\\]|\\.|"")*"', "?", q, flags=re.S)
    q = re.sub(r"\b0x[0-9a-fA-F]+\b", "?", q)
    q = re.sub(r"(?<![\w`.])-?\d+(?:\.\d+)?(?:e[+-]?\d+)?\b", "?", q, flags=re.I)
    q = re.sub(r"\s+", " ", q).strip().rstrip(";").strip()
    q = re.sub(r"\(\s*\?(?:\s*,\s*\?)+\s*\)", "(?+)", q)
    q = re.sub(r"(?i)\bvalues\s*\(\?\+\)(?:\s*,\s*\(\?\+\))+", "VALUES (?+), …", q)
    return q[:600]


def opener(path):
    return gzip.open(path, "rt", errors="replace") if path.endswith(".gz") else open(path, "r", errors="replace")


def entries(paths):
    """(epoch, user, schema, seconds, rows sent, rows examined, query text) of every entry."""
    for path in paths:
        try:
            fh = opener(path)
        except OSError:
            continue
        with fh:
            cur, schema, sticky = None, "", ""
            query = []

            def done():
                if cur is not None and cur.get("t") is not None and query:
                    text = "\n".join(query).strip()
                    if text and not re.match(r"(?i)^(set |use |#|/\*)", text):
                        return (cur.get("ts") or cur.get("time") or 0, cur.get("user", ""), cur.get("schema") or sticky, cur["t"], cur.get("sent", 0), cur.get("exam", 0), text)
                return None
            for line in fh:
                line = line.rstrip("\n")
                if line.startswith("# Time: "):
                    e = done()
                    if e:
                        yield e
                    cur, query = {}, []
                    m = TIME_MARIA.match(line)
                    if m:
                        y, mo, d, h, mi, s = (int(x) for x in m.groups())
                        cur["time"] = int(time.mktime((2000 + y, mo, d, h, mi, s, 0, 0, -1)))
                    else:
                        m = TIME_MYSQL.match(line)
                        if m:
                            import calendar
                            cur["time"] = calendar.timegm(tuple(int(x) for x in m.groups()) + (0, 0, 0))
                    continue
                if line.startswith("# User@Host: "):
                    # MariaDB writes "# Time:" only when the second changes: a new entry starts here too.
                    if cur is not None and cur.get("t") is not None:
                        e = done()
                        if e:
                            yield e
                        cur, query = {"time": cur.get("time")}, []
                    elif cur is None:
                        cur, query = {}, []
                    m = USER.match(line)
                    cur["user"] = m.group(1) if m else ""
                    continue
                if cur is None:
                    continue
                if line.startswith("#"):
                    m = SCHEMA.search(line)
                    if m and m.group(1):
                        cur["schema"] = m.group(1)
                    m = QTIME.match(line)
                    if m:
                        cur["t"], cur["sent"], cur["exam"] = float(m.group(1)), int(m.group(3)), int(m.group(4))
                    continue
                m = SETTS.match(line)
                if m:
                    cur["ts"] = int(m.group(1))
                    continue
                m = USE.match(line)
                if m:
                    sticky = m.group(1)
                    continue
                if cur.get("t") is not None:
                    query.append(line)
            e = done()
            if e:
                yield e


def digest(paths, since, top, dbmap, only):
    groups, per_db = {}, {}
    n, total, first, last = 0, 0.0, None, None
    for ts, user, schema, secs, sent, exam, text in entries(paths):
        if since and ts and ts < since:
            continue
        if only and schema not in only:
            continue
        n += 1
        total += secs
        first = ts if first is None or (ts and ts < first) else first
        last = ts if last is None or ts > last else last
        d = per_db.setdefault(schema, [0, 0.0])
        d[0] += 1
        d[1] += secs
        g = groups.setdefault((schema, fingerprint(text)), {"count": 0, "total": 0.0, "max": 0.0, "exam": 0, "exam_max": 0, "sent": 0, "last": 0, "user": user})
        g["count"] += 1
        g["total"] += secs
        g["max"] = max(g["max"], secs)
        g["exam"] += exam
        g["exam_max"] = max(g["exam_max"], exam)
        g["sent"] += sent
        g["last"] = max(g["last"], ts or 0)

    def iso(t):
        return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t)) if t else None
    rows = sorted(groups.items(), key=lambda kv: -kv[1]["total"])[:top]
    return {"queries": n, "seconds": round(total, 3), "from": iso(first), "to": iso(last), "shapes": len(groups),
            "databases": [{"database": db or None, "app": dbmap.get(db), "queries": c, "seconds": round(s, 3)} for db, (c, s) in sorted(per_db.items(), key=lambda kv: -kv[1][1])],
            "top": [{"database": db or None, "app": dbmap.get(db), "query": fp, "count": g["count"], "seconds": round(g["total"], 3), "avg_seconds": round(g["total"] / g["count"], 3),
                     "max_seconds": round(g["max"], 3), "rows_examined_avg": int(g["exam"] / g["count"]), "rows_examined_max": g["exam_max"], "rows_sent_avg": int(g["sent"] / g["count"]),
                     "user": g["user"], "last_at": iso(g["last"]),
                     # Thousands of rows read for each row returned: the sign of a missing index.
                     "hint": ("reads %d rows for each one it returns: an index is probably missing" % (g["exam"] // max(1, g["sent"]))) if g["exam"] > 1000 * max(1, g["sent"]) and g["exam"] / g["count"] > 5000 else None}
                    for (db, fp), g in rows]}


def main():
    a = sys.argv[1:]
    if len(a) >= 5 and a[0] == "digest":
        try:
            dbmap = json.loads(a[4]) if a[4] else {}
        except ValueError:
            dbmap = {}
        only = set(x for x in (a[5].split(",") if len(a) > 5 and a[5] else []) if x)
        print(json.dumps(digest([p for p in a[1].split(",") if p], int(a[2] or 0), max(1, min(200, int(a[3] or 10))), dbmap, only)))
        return 0
    sys.stderr.write("usage: cipi-slowlog.py digest <files> <since> <top> <db map json> [dbs]\n")
    return 2


if __name__ == "__main__":
    sys.exit(main())
