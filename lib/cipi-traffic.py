#!/usr/bin/env python3
"""Cipi — traffic: what an app's nginx access log says, as numbers.

    cipi-traffic.py <since epoch> <until epoch> <bucket seconds> <top n> <max lines> <log>…

The logs are nginx's "combined" lines (rotated copies too, .gz or not), with
or without the two fields `cipi traffic timing on` adds (rt= the time the
request took, urt= the time the app took). One JSON object on stdout.
Addresses, paths and user agents are data: they are counted, never run.
"""
import gzip
import json
import re
import sys
import time
from collections import Counter, defaultdict

LINE = re.compile(
    r'^(\S+) \S+ \S+ \[([^\]]+)\] "([A-Z]{3,10}) (\S+)[^"]*" (\d{3}) (\d+|-) "([^"]*)" "([^"]*)"(.*)$')
BAD = re.compile(r'^(\S+) \S+ \S+ \[([^\]]+)\] "[^"]*" (\d{3}) (\d+|-)')
RT = re.compile(r' rt=([0-9.]+)')
URT = re.compile(r' urt=([0-9.]+)')
MONTHS = {m: i + 1 for i, m in enumerate("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec".split())}
BOT = re.compile(r"bot|crawl|spider|slurp|fetch|scan|monitor|curl|wget|python-|go-http-client|headless|preview|feed|zgrab|nuclei|nikto|sqlmap|nmap|httpx|libwww|okhttp|axios|java/|uptime|pingdom|statuscake", re.I)
ASSET = re.compile(r"\.(?:css|js|mjs|map|png|jpe?g|gif|webp|avif|svg|ico|woff2?|ttf|otf|eot|mp4|webm|mp3|pdf|zip|gz|txt|xml|json)$", re.I)


def epoch(stamp):
    """18/Dec/2026:16:00:00 +0100 → seconds since 1970, without a locale."""
    try:
        d, mon, rest = stamp.split("/", 2)
        y, hh, mm, tail = rest.split(":", 3)
        ss, zone = tail.split(" ", 1)
        off = (int(zone[1:3]) * 3600 + int(zone[3:5]) * 60) * (-1 if zone[0] == "-" else 1)
        days = _days(int(y), MONTHS[mon], int(d))
        return days * 86400 + int(hh) * 3600 + int(mm) * 60 + int(ss) - off
    except (ValueError, KeyError, IndexError):
        return None


def _days(y, m, d):
    # Days from 1970-01-01 (civil calendar, no library call per line).
    y -= m <= 2
    era = (y if y >= 0 else y - 399) // 400
    yoe = y - era * 400
    doy = (153 * (m + (-3 if m > 2 else 9)) + 2) // 5 + d - 1
    doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
    return era * 146097 + doe - 719468


def clean_path(target):
    p = target.split("?", 1)[0].split("#", 1)[0]
    if p.startswith("http://") or p.startswith("https://"):
        p = "/" + p.split("/", 3)[3] if p.count("/") >= 3 else "/"
    return p[:200] if p else "/"


def percentile(sorted_values, q):
    if not sorted_values:
        return 0
    i = min(len(sorted_values) - 1, int(round(q * (len(sorted_values) - 1))))
    return sorted_values[i]


def top(counter, n, key="name", extra=None):
    out = []
    for name, hits in counter.most_common(n):
        row = {key: name, "hits": hits}
        if extra:
            for k, table in extra.items():
                row[k] = table.get(name, 0)
        out.append(row)
    return out


def main():
    if len(sys.argv) < 7:
        sys.stderr.write("usage: cipi-traffic.py <since> <until> <bucket> <top> <max lines> <log>…\n")
        return 2
    since, until, bucket, n, max_lines = (int(x) for x in sys.argv[1:6])
    files = sys.argv[6:]
    requests = total_bytes = bots = unparsed = read = 0
    statuses, classes, methods = Counter(), Counter(), Counter()
    paths, path_bytes, ips, ip_bytes = Counter(), Counter(), Counter(), Counter()
    agents, referrers, not_found, errors = Counter(), Counter(), Counter(), Counter()
    timeline = defaultdict(lambda: [0, 0, 0])
    times, path_time, path_max, path_timed = [], defaultdict(float), defaultdict(float), Counter()
    slowest, app_times = [], []
    truncated = False
    first = last = None
    for name in files:
        try:
            fh = gzip.open(name, "rt", errors="replace") if name.endswith(".gz") else open(name, "r", errors="replace")
        except OSError:
            continue
        with fh:
            for line in fh:
                read += 1
                if read > max_lines:
                    truncated = True
                    break
                m = LINE.match(line)
                if not m:
                    b = BAD.match(line)
                    if not b:
                        unparsed += 1
                        continue
                    ip, stamp, method, target, status, size, ref, ua, rest = b.group(1), b.group(2), "-", "-", b.group(3), b.group(4), "", "", ""
                else:
                    ip, stamp, method, target, status, size, ref, ua, rest = m.groups()
                t = epoch(stamp)
                if t is None or t < since or t > until:
                    continue
                first = t if first is None or t < first else first
                last = t if last is None or t > last else last
                size = 0 if size == "-" else int(size)
                path = clean_path(target)
                requests += 1
                total_bytes += size
                statuses[status] += 1
                cls = status[0] + "xx"
                classes[cls] += 1
                methods[method] += 1
                paths[path] += 1
                path_bytes[path] += size
                ips[ip] += 1
                ip_bytes[ip] += size
                if ua:
                    agents[ua[:160]] += 1
                    if BOT.search(ua):
                        bots += 1
                if ref and ref != "-":
                    host = ref.split("/")[2] if ref.count("/") >= 2 else ref
                    referrers[host[:120]] += 1
                if status == "404":
                    not_found[path] += 1
                elif cls == "5xx":
                    errors[path] += 1
                slot = timeline[t - t % bucket]
                slot[0] += 1
                slot[1] += size
                slot[2] += cls == "5xx"
                if rest:
                    r = RT.search(rest)
                    if r:
                        ms = float(r.group(1)) * 1000.0
                        times.append(ms)
                        if not ASSET.search(path):
                            path_time[path] += ms
                            path_timed[path] += 1
                            if ms > path_max[path]:
                                path_max[path] = ms
                            if len(slowest) < 2000 or ms > slowest[-1][0]:
                                slowest.append((ms, t, method, path, status))
                                if len(slowest) > 4000:
                                    slowest.sort(reverse=True)
                                    del slowest[2000:]
                        u = URT.search(rest)
                        if u:
                            app_times.append(float(u.group(1)) * 1000.0)
        if truncated:
            break

    timing = None
    if times:
        times.sort()
        app_times.sort()
        slow_paths = sorted(((path_time[p] / path_timed[p], p) for p in path_timed if path_timed[p] >= 3 or len(path_timed) < 20), reverse=True)[:n]
        slowest.sort(reverse=True)
        timing = {
            "timed": len(times),
            "avg_ms": int(sum(times) / len(times)), "p50_ms": int(percentile(times, 0.50)),
            "p95_ms": int(percentile(times, 0.95)), "p99_ms": int(percentile(times, 0.99)), "max_ms": int(times[-1]),
            "app_avg_ms": int(sum(app_times) / len(app_times)) if app_times else None,
            "app_p95_ms": int(percentile(app_times, 0.95)) if app_times else None,
            "slow_paths": [{"path": p, "avg_ms": int(avg), "max_ms": int(path_max[p]), "hits": path_timed[p]} for avg, p in slow_paths],
            "slowest": [{"at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t)), "method": me, "path": p, "status": st, "ms": int(ms)}
                        for ms, t, me, p, st in slowest[:n]],
        }
    points = []
    if requests:
        start = since - since % bucket
        if (until - start) // bucket > 2000:
            start = first - first % bucket
        t = start
        while t <= until:
            hits, size, bad = timeline.get(t, (0, 0, 0))
            points.append({"t": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t)), "hits": hits, "bytes": size, "errors": bad})
            t += bucket
    out = {
        "requests": requests, "bytes": total_bytes, "visitors": len(ips),
        "statuses": {k: classes.get(k, 0) for k in ("2xx", "3xx", "4xx", "5xx")},
        "codes": dict(sorted(statuses.items())), "methods": dict(methods.most_common(8)),
        "bots": {"hits": bots, "share": round(100.0 * bots / requests, 1) if requests else 0},
        "top_paths": top(paths, n, "path", {"bytes": path_bytes}),
        "top_bytes": [{"path": p, "bytes": b, "hits": paths[p]} for p, b in path_bytes.most_common(n)],
        "top_404": top(not_found, n, "path"), "top_5xx": top(errors, n, "path"),
        "top_ips": top(ips, n, "ip", {"bytes": ip_bytes}),
        "top_agents": top(agents, n, "agent"), "top_referrers": top(referrers, n, "host"),
        "timeline": points, "bucket_seconds": bucket, "timing": timing,
        "first_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(first)) if first else None,
        "last_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(last)) if last else None,
        "lines_read": min(read, max_lines), "unparsed": unparsed, "truncated": truncated,
    }
    json.dump(out, sys.stdout, separators=(",", ":"))
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
