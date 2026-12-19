#!/bin/bash
# Cipi 6.0.0 — analytics: each app's visits over time (cipi analytics <app> on|off|show|set|purge, collect, geo).
# No request writes to a database: a collector reads what nginx logged since
# last time and adds it to counts in a SQLite file of the app's own — days
# (up to 24 months), hours, the top of each dimension, visitors as keyed
# hashes (all, new, returning) with a HyperLogLog a day for any period.
#
# The logs are written by the test, with lines dated where it needs them.
# analytics.sh, cipi-analytics.py and common.sh are real; python3 with its
# sqlite3 is real; every command runs under set -euo pipefail.
# Run from repo root: bash tests/verify-analytics.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== analytics: each app's visits over time ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
python3 -c 'import sqlite3' 2>/dev/null || { echo "  (python3 with sqlite3 not installed)"; exit 1; }
for f in analytics.sh app.sh completion.sh cipi-api-sudoers.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"
python3 -m py_compile "${LIB}/cipi-analytics.py" 2>/dev/null && pass "cipi-analytics.py compiles" || fail "cipi-analytics.py"
rm -rf "${LIB}/__pycache__/cipi-analytics"*.pyc 2>/dev/null

S="${TMP}/s"; mkdir -p "$S/bin" "$S/cfg" "$S/log" "$S/logs/shop" "$S/logs/blog" "$S/data" "$S/cron"
echo '{"shop":{"php":"8.5","domain":"shop.test"},"blog":{"php":"8.5","domain":"blog.test"}}' > "$S/cfg/apps.json"
printf '%s\n' '#!/bin/bash' "echo \"curl \$*\" >> '$S/calls.log'" 'out=""; while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && { out="$2"; shift; }; url="$1"; shift; done' \
    "[[ -f '$S/feed.csv.gz' && \"\$url\" == *dbip-country-lite-* ]] && { cp '$S/feed.csv.gz' \"\$out\"; exit 0; }" 'exit 22' > "$S/bin/curl"; chmod +x "$S/bin/curl"
printf '%s\n' \
    "export CIPI_LIB='${LIB}' CIPI_CONFIG='$S/cfg' CIPI_LOG='$S/log' PATH=\"$S/bin:\$PATH\"" \
    "export ANALYTICS_DIR='$S/data' ANALYTICS_LOG_ROOT='$S/logs' ANALYTICS_CRON='$S/cron/cipi-analytics' ANALYTICS_GEO='$S/data/geo.sqlite'" \
    'RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=' \
    "source '${LIB}/common.sh' 2>/dev/null" \
    "vault_read() { cat '$S/cfg/'\"\$1\" 2>/dev/null || echo '{}'; }" "vault_write() { cat > '$S/cfg/'\"\$1\".w && mv -f '$S/cfg/'\"\$1\".w '$S/cfg/'\"\$1\"; }" \
    "app_exists() { jq -e --arg a \"\$1\" 'has(\$a)' '$S/cfg/apps.json' >/dev/null 2>&1; }" \
    "app_get() { jq -r --arg a \"\$1\" --arg k \"\$2\" '.[\$a][\$k] // empty' '$S/cfg/apps.json'; }" \
    "log_action() { echo \"\$*\" >> '$S/actions.log'; }" \
    "source '${LIB}/analytics.sh'" \
    '# As the cipi binary runs every command.' 'set -euo pipefail' > "$S/h.sh"
H="source '$S/h.sh';"
an() { bash -c "$H analytics_command \"\$@\"" _ "$@" 2>&1 < /dev/null; }
anj() { bash -c "$H analytics_command \"\$@\"" _ "$@" 2>/dev/null < /dev/null; }
fn() { bash -c "$H \"\$@\"" _ "$@" 2>&1 < /dev/null; }
NOW=$(date -u +%s); TODAY=$(date -u +%F); YDAY=$(date -u -d "@$(( NOW - 86400 ))" +%F); D2=$(date -u -d "@$(( NOW - 2 * 86400 ))" +%F)
L="$S/logs/shop/nginx-access.log"
# A line nginx would write: <days ago> <ip> <method> <target> <status> <bytes> <referer> <agent> [tail] — at noon UTC of that day,
# and today at this moment (noon may still be ahead: a line from the future is in no hour of the timeline yet).
line() { local when='+%d/%b/%Y:12:%M:%S +0000'; [[ "$1" == 0 ]] && when='+%d/%b/%Y:%H:%M:%S +0000'
    printf '%s - - [%s] "%s %s HTTP/1.1" %s %s "%s" "%s"%s\n' "$2" "$(date -u -d "@$(( NOW - $1 * 86400 ))" "$when")" "$3" "$4" "$5" "$6" "$7" "$8" "${9:-}"; }
FF="Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0"
SAF="Mozilla/5.0 (iPhone; CPU iPhone OS 19_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/19.0 Mobile/15E148 Safari/604.1"
CHR="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
GB="Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"

echo "--- off, on, the first run"
j=$(anj list --json); jq -e '.geo == false and (.apps | length) == 2 and (.apps | all(.enabled == false and .retention_months == 24 and .size_bytes == 0))' <<< "$j" >/dev/null && pass "list --json: every app, off" || fail "list: $j"
o=$(an shop); [[ "$o" == *"Analytics is off for 'shop': cipi analytics shop on"* ]] && pass "show while off, with nothing counted: says how to turn it on" || fail "show off: $o"
o=$(an nope); [[ "$o" == *"App 'nope' not found"* ]] && pass "an app that is not there: said" || fail "nope: $o"
for bad in "--retention=25" "--retention=0" "--ip-days=731" "--returning-days=0" "--retention=two"; do o=$(an shop on "$bad"); [[ "$o" == *" is "*" to "* ]] || fail "on ${bad} taken: $o"; done
pass "on with a retention over 24 months, or settings out of range: refused"
for i in 1 2 3; do line 0 198.51.100.200 GET /before 200 100 "-" "$FF"; done > "$L"
o=$(an shop on)
[[ "$o" == *"Analytics is on for 'shop': counted from now, kept 24 months"* && "$o" == *"cipi analytics geo update"* ]] && jq -e '.shop.analytics | .enabled and .retention_months == 24 and .ip_days == 30 and .returning_days == 90 and .anonymize == false and (.since | test("^20"))' "$S/cfg/apps.json" >/dev/null \
    && pass "on: counted from now, 24 months, addresses 30 days, returning within 90 — and countries need their list" || fail "on: $o"
grep -q '^\* \* \* \* \* root /usr/local/bin/cipi analytics collect' "$S/cron/cipi-analytics" && grep -q 'cipi analytics geo update' "$S/cron/cipi-analytics" && pass "a cron reads the logs every minute, and the countries' list once a month" || fail "cron"
[[ -f "$S/data/shop.sqlite" && "$(stat -c %a "$S/data/shop.sqlite")" == 600 && "$(stat -c %a "$S/data")" == 700 ]] && pass "a file of the app's own, readable by root alone" || fail "db file"
j=$(anj shop --range=today --json); jq -e '.enabled and .empty == false and .totals.requests == 0 and (.started_at | test("^20"))' <<< "$j" >/dev/null && pass "the lines that were in the log before it was turned on are not counted: history starts now" || fail "started: $(jq -c '.totals' <<< "$j")"

echo "--- collect, and what it counts"
{
    for i in $(seq 30); do line 0 198.51.100.7 GET "/?utm=$i" 200 5000 "https://www.google.com/search?q=x" "$FF"; done
    for i in $(seq 10); do line 0 203.0.113.9 GET /products/chair 200 12000 "https://shop.test/" "$SAF"; done
    for i in $(seq 5); do line 0 203.0.113.9 GET /build/app.css 200 30000 "https://shop.test/products/chair" "$SAF"; done
    for i in $(seq 4); do line 0 192.0.2.50 POST /checkout 500 900 "-" "$CHR"; done
    for i in $(seq 6); do line 0 192.0.2.77 GET /wp-login.php 404 150 "-" "curl/8.5.0"; done
    for i in $(seq 7); do line 0 66.249.66.1 GET /robots.txt 200 60 "-" "$GB"; done
    line 0 2001:db8::1 GET /ipv6 301 0 "-" "$CHR"
    echo 'not a log line'
} >> "$L"
o=$(an collect); [[ -z "$o" ]] && pass "collect: silent" || fail "collect: $o"
j=$(anj shop --range=today --json)
jq -e '.totals | .requests == 63 and .bytes == (30*5000 + 10*12000 + 5*30000 + 4*900 + 6*150 + 7*60) and .s2xx == 52 and .s3xx == 1 and .s4xx == 6 and .s5xx == 4 and .bots == 13 and .pages == 41' <<< "$j" >/dev/null \
    && pass "requests, bytes, answers by class, bots (Googlebot, curl) — and pages: what people saw, not files, errors or bots" || fail "totals: $(jq -c '.totals' <<< "$j")"
jq -e '.totals | .visitors == 4 and .new_visitors == 4 and .returning_visitors == 0' <<< "$j" >/dev/null && pass "visitors: four people (an address and its browser) — the bots are not people" || fail "visitors: $(jq -c '.totals' <<< "$j")"
jq -e '.paths[0] == {"key":"/","requests":30,"bytes":150000} and ([.paths[].key] | index("/products/chair") != null) and ([.paths[].key] | all(contains("?") | not))' <<< "$j" >/dev/null && pass "the most asked addresses, without their query strings" || fail "paths: $(jq -c '.paths[:3]' <<< "$j")"
jq -e '([.statuses[] | {(.key): .requests}] | add) == {"200":52,"301":1,"404":6,"500":4}' <<< "$j" >/dev/null && pass "every status code" || fail "statuses: $(jq -c '.statuses' <<< "$j")"
jq -e '.referrers == [{"key":"www.google.com","requests":30,"bytes":150000}]' <<< "$j" >/dev/null && pass "referrers: the host — the site's own pages are not a source" || fail "referrers: $(jq -c '.referrers' <<< "$j")"
jq -e '.ips[0].key == "198.51.100.7" and .ips[0].requests == 30 and ([.ips[].key] | index("2001:db8::1") != null) and ([.ips[].key] | index("66.249.66.1") != null)' <<< "$j" >/dev/null && pass "client addresses, with their requests — IPv6 too, bots too" || fail "ips: $(jq -c '.ips' <<< "$j")"
jq -e '([.browsers[] | {(.key): .requests}] | add) == {"Firefox":30,"Safari":15,"Chrome":5} and ([.systems[] | {(.key): .requests}] | add) == {"Linux":30,"iOS":15,"Windows":5} and ([.devices[] | {(.key): .requests}] | add) == {"desktop":35,"mobile":15,"bot":13}' <<< "$j" >/dev/null \
    && pass "browsers, systems, devices (people only; bots as a device of their own)" || fail "ua: $(jq -c '{b: .browsers, s: .systems, d: .devices}' <<< "$j")"
jq -e '.step == "hour" and ([.timeline[].requests] | add) == 63 and ([.timeline[].visitors] | add) == 4 and ([.timeline[].errors] | add) == 4 and (.timeline[0].t | test("T00:00:00Z$"))' <<< "$j" >/dev/null && pass "one day: a timeline by the hour — requests, visitors, errors add up" || fail "timeline: $(jq -c '{step, n: (.timeline | length)}' <<< "$j")"
jq -e '.countries == [] and .geo == false and .previous == null and .first_day == "'"$TODAY"'" and .size_bytes > 0 and .known_visitors == 4' <<< "$j" >/dev/null && pass "no countries without their list; nothing before to compare with; the visitors kept" || fail "extras: $(jq -c '{c: .countries, geo, previous, first_day, known_visitors}' <<< "$j")"
before=$(jq -c '.totals' <<< "$j"); an collect >/dev/null; [[ "$(anj shop --range=today --json | jq -c '.totals')" == "$before" ]] && pass "collect again with nothing new: nothing counted twice" || fail "double count"
! strings "$S/data/shop.sqlite" 2>/dev/null | grep -q 'Mozilla' && pass "no user agent is kept — a visitor is a hash" || fail "ua stored"
o=$(an shop --range=today); [[ "$o" == *"Analytics of shop"*"Requests"*"63"*"41 pages seen by people, 13 requests from bots"*"Visitors"*"4"*"4 new, 0 returning"*"Most asked"*"From"*"www.google.com"*"Client addresses"*"Browsers"*"Firefox"*"cipi analytics geo update"* ]] \
    && pass "the same in words" || fail "text: $o"

echo "--- new and returning, across days and a rotation"
# Yesterday's visits arrive in a file that is then rotated; today's go on in the new one.
{
    for i in 1 2; do line 0 198.51.100.7 GET /again 200 100 "-" "$FF"; done          # seen today already: not counted again
    line 0 198.51.100.99 GET /new 200 100 "-" "$FF"                                 # a fifth person
    printf '%s' "$(line 0 198.51.100.98 GET /half 200 100 "-" "$FF")"                # a line nginx has not finished writing
} >> "$L"
an collect >/dev/null
jq -e '.totals.visitors == 5 and .totals.requests == 66' <<< "$(anj shop --range=today --json)" >/dev/null && pass "a line still being written is left for the next run; a visitor seen twice in a day is one" || fail "partial: $(anj shop --range=today --json | jq -c '.totals')"
echo "" >> "$L"; mv "$L" "$L.1"; { line 0 198.51.100.50 GET /after-rotation 200 100 "-" "$CHR"; } > "$L"
an collect >/dev/null
j=$(anj shop --range=today --json); jq -e '.totals.visitors == 7 and .totals.requests == 68 and ([.paths[].key] | index("/half") != null) and ([.paths[].key] | index("/after-rotation") != null)' <<< "$j" >/dev/null \
    && pass "the log is rotated: the end of the old file is read, then the new one from its start — nothing lost, nothing twice" || fail "rotation: $(jq -c '.totals' <<< "$j")"
# History for the tests that follow: written straight into the store, as a collector of those days would have.
python3 - "$S/data/shop.sqlite" "$LIB" <<'PY'
import importlib.util, sys, time, zlib, sqlite3, hmac, hashlib
spec = importlib.util.spec_from_file_location("a", sys.argv[2] + "/cipi-analytics.py"); a = importlib.util.module_from_spec(spec); spec.loader.exec_module(a)
db = a.connect(sys.argv[1]); salt = bytes.fromhex(a.meta(db, "salt")); today = a.day_of(time.time())
def vid(ip, ua): return int.from_bytes(hmac.new(salt, (ip + "\n" + ua).encode(), hashlib.sha256).digest()[:8], "big", signed=True)
FF = "Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0"
with db:
    for back in range(1, 400):
        d = a.shift_day(today, -back); reg = bytearray(a.HLL_M); people = [vid("10.1.%d.%d" % (back % 200, i), FF) for i in range(20)]
        if back == 1: people.append(vid("198.51.100.7", FF))          # the Firefox visitor of today was here yesterday too
        for v in people: a.hll_add(reg, v)
        db.execute("INSERT INTO days(d, req, bytes, s2, s5, pages, visitors, new_v, ret_v, hll) VALUES(?,?,?,?,?,?,?,?,?,?)", (d, 100, 100000, 95, 5, 80, len(people), len(people), 0, zlib.compress(bytes(reg))))
        db.execute("INSERT INTO dim VALUES(?, 'path', '/old', 100, 100000)", (d,))
        db.execute("INSERT INTO dim VALUES(?, 'ip', '10.9.9.9', 100, 100000)", (d,))
        for v in people: db.execute("INSERT OR IGNORE INTO visitors VALUES(?,?,?)", (v, d, d))
PY
j=$(anj shop --range=7d --json)
jq -e '.days == 7 and .step == "day" and (.timeline | length) == 7 and .totals.requests == (68 + 600) and (.previous | .requests == 700 and (.from | test("^20")))' <<< "$j" >/dev/null && pass "--range=7d: seven days, a point a day, and the seven days before to compare with" || fail "7d: $(jq -c '{days, step, t: .totals.requests, p: .previous}' <<< "$j")"
v=$(jq '.totals.visitors' <<< "$j"); n=$(jq '.totals.new_visitors' <<< "$j")
(( v >= 120 && v <= 134 )) && jq -e '.totals | .returning_visitors == (.visitors - .new_visitors) and .new_visitors <= .visitors' <<< "$j" >/dev/null && pass "visitors of a period: people are counted once across its days (${v} for 127: an estimate within a few percent)" || fail "period uniques: $v / new $n"
j=$(anj shop --from="$YDAY" --to="$YDAY" --json); jq -e '.days == 1 and .totals.visitors == 21 and .totals.requests == 100' <<< "$j" >/dev/null && pass "--from/--to on one day: its exact count" || fail "one day: $(jq -c '.totals' <<< "$j")"
j=$(anj shop --range=12m --json); jq -e '.days == 365 and (.timeline | length) == 365 and .totals.requests == (68 + 364 * 100) and ([.paths[] | select(.key == "/old")][0].requests == 36400)' <<< "$j" >/dev/null && pass "--range=12m: a year, summed" || fail "12m: $(jq -c '{days, r: .totals.requests}' <<< "$j")"
j=$(anj shop --range=24m --json); jq -e '.days == 730 and .totals.requests == (68 + 399 * 100)' <<< "$j" >/dev/null && pass "--range=24m: all there is" || fail "24m"
o=$(an shop --from=2020-01-01 --to=2026-12-31); [[ "$o" == *"two years at most"* ]] && pass "a period over two years: refused" || fail "long: $o"
o=$(an shop --range=5d); [[ "$o" == *"--range is one of"* ]] && pass "--range that is not one of them: refused" || fail "range: $o"
o=$(an shop --from=yesterday); [[ "$o" == *"--from and --to are days"* ]] && pass "--from that is not a day: refused" || fail "from: $o"
# Someone of yesterday comes back today; someone new comes too.
{ line 0 10.1.1.3 GET /back 200 100 "-" "$FF"; line 0 10.250.0.1 GET /first 200 100 "-" "$FF"; } >> "$L"
an collect >/dev/null; j=$(anj shop --range=today --json)
jq -e '.totals | .visitors == 9 and .new_visitors == 8 and .returning_visitors == 1' <<< "$j" >/dev/null && pass "returning: a visitor of yesterday who comes today is counted as back, a first-timer as new" || fail "returning: $(jq -c '.totals' <<< "$j")"

echo "--- retention, privacy"
o=$(an shop set retention=12 ip_days=7 returning_days=30 anonymize=on)
[[ "$o" == *"kept 12 months, client addresses 7 days (cut to their network), returning within 30 days"* ]] && jq -e '.shop.analytics | .retention_months == 12 and .ip_days == 7 and .returning_days == 30 and .anonymize == true and .enabled' "$S/cfg/apps.json" >/dev/null && pass "set retention=12 ip_days=7 returning_days=30 anonymize=on" || fail "set: $o"
j=$(anj shop --range=24m --json); fd=$(jq -r '.first_day' <<< "$j"); age=$(( (NOW - $(date -u -d "$fd" +%s)) / 86400 ))
(( age >= 364 && age <= 368 )) && pass "retention 12 months: the days older than that are gone at once" || fail "retention: first day $fd ($age days)"
jq -e '([.ips[] | select(.key == "10.9.9.9")][0].requests) <= 700' <<< "$j" >/dev/null && pass "ip_days=7: client addresses older than a week are gone — the other counts of those days stay" || fail "ip_days: $(jq -c '.ips[:3]' <<< "$j")"
(( $(jq '.known_visitors' <<< "$j") < 700 )) && pass "returning_days=30: a visitor not seen for a month is forgotten" || fail "visitors kept: $(jq '.known_visitors' <<< "$j")"
{ line 0 198.51.100.123 GET /anon 200 100 "-" "$CHR"; line 0 2001:db8:aa:bb::5 GET /anon6 200 100 "-" "$CHR"; } >> "$L"; an collect >/dev/null
j=$(anj shop --range=today --top=100 --json); jq -e '([.ips[].key] | index("198.51.100.0") != null) and ([.ips[].key] | index("2001:db8:aa::") != null) and ([.ips[].key] | index("198.51.100.123") == null)' <<< "$j" >/dev/null \
    && pass "anonymize: an address is kept as its network (/24, /48), from then on" || fail "anonymize: $(jq -c '[.ips[].key]' <<< "$j")"
o=$(an shop set anonymize=off ip_days=0); { line 0 198.51.100.222 GET /noip 200 100 "-" "$CHR"; } >> "$L"; an collect >/dev/null
jq -e '.ips == [] and .settings.ip_days == 0' <<< "$(anj shop --range=today --json)" >/dev/null && pass "ip_days=0: no client address is kept at all — and visitors are still counted" || fail "ip_days 0: $(anj shop --range=today --json | jq -c '.ips')"
o=$(an shop set nope=1); [[ "$o" == *"is not a setting"* ]] && pass "an unknown setting: refused" || fail "set nope: $o"
an shop set ip_days=30 >/dev/null

echo "--- countries"
jq -e '.installed == false and .attribution == "IP Geolocation by DB-IP" and .licence == "CC BY 4.0"' <<< "$(anj geo --json)" >/dev/null && pass "geo status --json: not installed; whose list it is, and its licence" || fail "geo status: $(anj geo --json)"
o=$(an geo update); [[ "$o" == *"could not be downloaded"*"--file="* ]] && pass "geo update with no way out: says how to give it a copy" || fail "geo offline: $o"
printf '%s\n' '198.51.100.0,198.51.100.255,IT' '203.0.113.0,203.0.113.255,DE' '192.0.2.0,192.0.2.255,US' '2001:db8::,2001:db8:ffff:ffff:ffff:ffff:ffff:ffff,FR' 'junk line' '66.249.64.0,66.249.95.255,US' '10.0.0.0,10.255.255.255,ZZ' '1.1.1.0,1.1.1.255,AU' '8.8.8.0,8.8.8.255,US' '9.9.9.0,9.9.9.255,CH' '5.5.5.0,5.5.5.255,XX' > "$S/feed.csv"
gzip -k "$S/feed.csv"
o=$(an geo update); [[ "$o" == *"Countries: 10 address ranges — IP Geolocation by DB-IP (CC BY 4.0)"* ]] && grep -q 'dbip-country-lite-' "$S/calls.log" && jq -e '.installed and .ranges == 10 and (.built_at | test("^20"))' <<< "$(anj geo --json)" >/dev/null \
    && pass "geo update: DB-IP's list of the month, read into a lookup of its own" || fail "geo update: $o"
rm -f "$S/data/geo.sqlite"; o=$(an geo update --file="$S/feed.csv"); [[ "$o" == *"10 address ranges"* ]] && pass "geo update --file=: from a copy of the list" || fail "geo file: $o"
o=$(an geo update --file="$S/cfg/apps.json"); [[ "$o" == *"could not be read"* && -f "$S/data/geo.sqlite" ]] && pass "a file that is not the list: refused, the lookup of before is kept" || fail "geo junk: $o"
{ line 0 198.51.100.7 GET /it 200 100 "-" "$FF"; line 0 203.0.113.9 GET /de 200 200 "-" "$SAF"; line 0 2001:db8::9 GET /fr 200 300 "-" "$CHR"; line 0 172.20.0.1 GET /nowhere 200 1 "-" "$CHR"; line 0 198.51.100.8 GET /it2 200 100 "-" "$FF"; } >> "$L"
an collect >/dev/null; j=$(anj shop --range=today --json)
jq -e '.geo and ([.countries[] | {(.key): .requests}] | add) == {"IT":2,"DE":1,"FR":1}' <<< "$j" >/dev/null && pass "countries: by the address's range, IPv4 and IPv6 — an address in no range has none" || fail "countries: $(jq -c '.countries' <<< "$j")"
[[ "$(an shop --range=today)" == *"Countries"*"IT"* ]] && pass "and in words" || fail "countries text"

echo "--- off, purge, another app"
o=$(an shop off); [[ "$o" == *"nothing more is counted. What was counted stays"* ]] && jq -e '.shop.analytics.enabled == false' "$S/cfg/apps.json" >/dev/null && [[ ! -f "$S/cron/cipi-analytics" ]] && pass "off: nothing more is counted, the cron goes (no app has it on) — what was counted stays" || fail "off: $o"
{ line 0 198.51.100.7 GET /while-off 200 100 "-" "$FF"; } >> "$L"; an collect >/dev/null
j=$(anj shop --range=today --json); jq -e '.enabled == false and ([.paths[].key] | index("/while-off") == null) and .totals.requests > 60' <<< "$j" >/dev/null && [[ "$(an shop --range=today)" == *"Analytics is off: nothing is counted any more"* ]] && pass "while off the log is not read; the history can still be seen, and it says it is off" || fail "off read"
o=$(an collect shop); [[ "$o" == *"Analytics is off for 'shop'"* ]] && pass "collect of an app that has it off: said" || fail "collect off: $o"
an blog on --retention=6 --anonymize >/dev/null; { line 0 198.51.100.7 GET /blog-only 200 100 "-" "$FF"; } >> "$S/logs/blog/nginx-access.log"; an collect >/dev/null
jq -e '.totals.requests == 1 and .settings.retention_months == 6 and .settings.anonymize' <<< "$(anj blog --range=today --json)" >/dev/null && jq -e '([.paths[].key] | index("/blog-only") == null)' <<< "$(anj shop --range=today --json)" >/dev/null && [[ -f "$S/cron/cipi-analytics" ]] \
    && pass "each app on its own: its switch, its settings, its file — one app's visits are not in another's" || fail "per app"
o=$(an shop on); { line 0 198.51.100.7 GET /back-on 200 100 "-" "$FF"; } >> "$L"; an collect >/dev/null
jq -e '([.paths[].key] | index("/back-on") != null) and ([.paths[].key] | index("/while-off") != null)' <<< "$(anj shop --range=today --top=200 --json)" >/dev/null && pass "on again: counting goes on from where the log was left" || fail "on again"
o=$(an shop purge); [[ "$o" == *"--yes to go ahead"* ]] && pass "purge with nobody to ask: --yes" || fail "purge no yes: $o"
o=$(an shop purge --before="$TODAY" --yes); j=$(anj shop --range=24m --json); jq -e '.first_day == "'"$TODAY"'" and .totals.requests > 60' <<< "$j" >/dev/null && pass "purge --before=<day>: what is older is deleted, the rest stays" || fail "purge before: $(jq -c '{first_day}' <<< "$j")"
o=$(an shop purge --yes); jq -e '.totals.requests == 0' <<< "$(anj shop --range=24m --json)" >/dev/null && pass "purge --yes: everything counted is deleted" || fail "purge: $o"
o=$(an shop off --purge); [[ "$o" == *"is deleted"* && ! -f "$S/data/shop.sqlite" ]] && pass "off --purge: off, and its file is gone" || fail "off purge: $o"
fn analytics_remove_app blog >/dev/null; [[ ! -f "$S/data/blog.sqlite" ]] && grep -q 'analytics_remove_app "\$app"' "${LIB}/app.sh" && pass "an app that is deleted takes its counts with it (lib/app.sh)" || fail "remove app"

echo "--- at high traffic"
jq '.shop.analytics = {"enabled": true}' "$S/cfg/apps.json" > "$S/cfg/apps.json.n" && mv "$S/cfg/apps.json.n" "$S/cfg/apps.json"; : > "$L"; an collect >/dev/null
python3 - "$L" "$NOW" <<'PY'
import sys, time, random
random.seed(7); now = int(sys.argv[2]); stamp = time.strftime("%d/%b/%Y:%H:%M:%S +0000", time.gmtime(now - 30))
uas = ["Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"]
with open(sys.argv[1], "a") as f:
    for i in range(120000):
        f.write('%d.%d.%d.%d - - [%s] "GET /p/%d?x=%d HTTP/1.1" 200 %d "-" "%s"\n' % (11 + i % 200, i % 250, (i // 7) % 250, i % 97, stamp, i % 3000, i, 1000 + i % 500, uas[i % 2]))
PY
t0=$(date +%s.%N); an collect shop >/dev/null; t1=$(date +%s.%N); el=$(awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.1f", b - a }')
j=$(anj shop --range=today --json); r=$(jq '.totals.requests' <<< "$j"); v=$(jq '.totals.visitors' <<< "$j")
[[ "$r" == 120000 ]] && awk -v e="$el" 'BEGIN { exit !(e < 60) }' && pass "a minute of 2,000 requests a second (120,000 lines): read and counted in ${el}s, in one transaction" || fail "bulk: $r requests in ${el}s"
(( v > 20000 )) && [[ "$(jq '.paths | length' <<< "$j")" -le 10 ]] && (( $(stat -c %s "$S/data/shop.sqlite") < 30000000 )) && pass "${v} visitors that minute; the store is $(( $(stat -c %s "$S/data/shop.sqlite") / 1024 )) KB" || fail "bulk store: v=$v size=$(stat -c %s "$S/data/shop.sqlite")"

echo "--- the command, the panel, the help"
grep -q 'analytics|stats) _maybe_cmd_help analytics' "${ROOT}/cipi" && pass "cipi analytics is a command (stats too)" || fail "dispatcher"
grep -q '/usr/local/bin/cipi analytics \*, ' "${LIB}/cipi-api-sudoers.sh" && pass "the panel may run it" || fail "sudoers"
grep -q '_help_cmd "cipi analytics <app> on"' "${ROOT}/cipi" && grep -q 'analytics)' "${LIB}/completion.sh" && pass "help and completion" || fail "help"
grep -q 'cipi-analytics.py' "${LIB}/self-update.sh" && grep -q 'cipi-analytics.py' "${ROOT}/setup.sh" && pass "cipi-analytics.py is installed with the other helpers" || fail "helper"

echo "--- the panel"
o=$(SUDO_USER=www-data bash -c "$H analytics_command geo update --file=/etc/hostname" 2>&1 < /dev/null) || true
[[ "$o" == *"--file reads a file of this server"* ]] && pass "geo update --file= from the panel: refused — a file of the server is read at the shell" || fail "panel --file: $o"

echo ""
echo "Result: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
