#!/bin/bash
# Cipi 6.0.0 — traffic per app (cipi traffic [<app>] [--range=], cipi traffic timing on|off) and cipi swap.
# Traffic is read from the access log nginx writes for each app, rotated
# copies included; `timing on` adds rt= and urt= at the end of every app's
# line. nginx, systemctl, free, swapon/swapoff/mkswap and sysctl are stubs;
# traffic.sh, cipi-traffic.py and common.sh are real, and every command runs
# under set -euo pipefail. With an nginx installed, the log format that
# `timing on` writes is given to the real nginx -t.
# Run from repo root: bash tests/verify-traffic.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== traffic per app, swap ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "  (python3 not installed)"; exit 1; }
REAL_NGINX=$(command -v nginx 2>/dev/null || true)
for f in traffic.sh common.sh app.sh completion.sh cipi-api-sudoers.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"
python3 -m py_compile "${LIB}/cipi-traffic.py" 2>/dev/null && pass "cipi-traffic.py compiles" || fail "cipi-traffic.py"
rm -rf "${LIB}/__pycache__/cipi-traffic"*.pyc 2>/dev/null

S="${TMP}/s"; mkdir -p "$S/bin" "$S/cfg" "$S/log" "$S/logs/shop" "$S/logs/blog" "$S/etc/conf.d" "$S/etc/sites" "$S/proc"
printf '%s\n' '#!/bin/bash' "echo \"systemctl \$*\" >> '$S/calls.log'" "[[ \"\$1 \$2\" == 'reload nginx' && -f '$S/reload-fails' ]] && exit 1" 'exit 0' > "$S/bin/systemctl"
if [[ -n "$REAL_NGINX" ]]; then
    printf '%s\n' '#!/bin/bash' "echo \"nginx \$*\" >> '$S/calls.log'" "[[ -f '$S/refuse' ]] && { echo 'nginx: [emerg] refused by the test' >&2; exit 1; }" "exec '$REAL_NGINX' -e '$S/log/error.log' -c '$S/etc/nginx.conf' \"\$@\"" > "$S/bin/nginx"
else
    printf '%s\n' '#!/bin/bash' "echo \"nginx \$*\" >> '$S/calls.log'" "[[ -f '$S/refuse' ]] && { echo 'nginx: [emerg] refused by the test' >&2; exit 1; }" 'exit 0' > "$S/bin/nginx"
    echo "  (no nginx installed: what timing writes is not given to nginx -t)"
fi
chmod +x "$S/bin/systemctl" "$S/bin/nginx"
printf '%s\n' "user $(id -un);" "pid $S/nginx.pid;" "error_log $S/log/error.log;" "events { worker_connections 64; }" "http {" "    client_body_temp_path $S/t1; proxy_temp_path $S/t2; fastcgi_temp_path $S/t3; uwsgi_temp_path $S/t4; scgi_temp_path $S/t5;" \
    "    include $S/etc/conf.d/*.conf;" "    include $S/etc/sites/*;" "}" > "$S/etc/nginx.conf"
for a in shop blog; do
    printf '%s\n' "server {" "    listen 127.0.0.1:18990;" "    server_name ${a}.test;" "    access_log $S/logs/${a}/nginx-access.log;" "    error_log $S/logs/${a}/nginx-error.log;" "    location / { return 204; }" "}" > "$S/etc/sites/${a}"
done
cp "$S/etc/sites/shop" "$S/shop.before"
echo '{"shop":{"php":"8.5","domain":"shop.test"},"blog":{"php":"8.5","domain":"blog.test"},"idle":{"php":"8.5","domain":"idle.test"}}' > "$S/cfg/apps.json"
printf '%s\n' \
    "export CIPI_LIB='${LIB}' CIPI_CONFIG='$S/cfg' CIPI_LOG='$S/log' PATH=\"$S/bin:\$PATH\"" \
    "export TRAFFIC_CONF='$S/etc/conf.d/cipi-traffic.conf' TRAFFIC_LOG_ROOT='$S/logs' CIPI_NGINX_SITES='$S/etc/sites' SWAP_FILE='$S/swap.1' SWAP_FSTAB='$S/fstab' SWAP_SYSCTL='$S/sysctl.conf'" \
    'RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=' \
    "source '${LIB}/common.sh' 2>/dev/null" \
    "vault_read() { cat '$S/cfg/'\"\$1\" 2>/dev/null || echo '{}'; }" \
    "app_exists() { jq -e --arg a \"\$1\" 'has(\$a)' '$S/cfg/apps.json' >/dev/null 2>&1; }" \
    "log_action() { echo \"\$*\" >> '$S/actions.log'; }" \
    "source '${LIB}/nginx.sh'" "source '${LIB}/traffic.sh'" \
    '# As the cipi binary runs every command.' 'set -euo pipefail' > "$S/h.sh"
H="source '$S/h.sh';"
tr_() { bash -c "$H traffic_command \"\$@\"" _ "$@" 2>&1 < /dev/null; }
trj() { bash -c "$H traffic_command \"\$@\"" _ "$@" 2>/dev/null < /dev/null; }
sw() { bash -c "$H swap_command \"\$@\"" _ "$@" 2>&1 < /dev/null; }
swj() { bash -c "$H swap_command \"\$@\"" _ "$@" 2>/dev/null < /dev/null; }

# A log: lines at given ages, written the way nginx writes them (the server's own time zone).
line() {   # <seconds ago> <ip> <method> <target> <status> <bytes> <referer> <agent> [tail]
    printf '%s - - [%s] "%s %s HTTP/1.1" %s %s "%s" "%s"%s\n' "$2" "$(date -d "@$(( $(date +%s) - $1 ))" '+%d/%b/%Y:%H:%M:%S %z')" "$3" "$4" "$5" "$6" "$7" "$8" "${9:-}"
}
L="$S/logs/shop/nginx-access.log"
{
    for i in $(seq 40); do line $(( i * 30 )) 198.51.100.7 GET "/?utm_source=x&i=$i" 200 5000 "https://www.google.com/search?q=shop" "Mozilla/5.0 (X11; Linux x86_64) Firefox/140.0"; done
    for i in $(seq 25); do line $(( i * 600 )) 203.0.113.9 GET /products/chair 200 12000 "-" "Mozilla/5.0 (Macintosh) Safari/605.1.15"; done
    for i in $(seq 10); do line $(( i * 100 )) 192.0.2.50 GET /build/app.css 200 300000 "https://shop.test/" "Mozilla/5.0 (Macintosh) Safari/605.1.15"; done
    for i in $(seq 8); do line $(( i * 20 )) 192.0.2.77 GET /wp-login.php 404 150 "-" "Mozilla/5.0 zgrab/0.x"; done
    for i in $(seq 6); do line $(( i * 45 )) 192.0.2.88 GET /robots.txt 200 60 "-" "Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"; done
    for i in $(seq 5); do line $(( i * 200 )) 203.0.113.9 POST /checkout 500 900 "https://shop.test/cart" "Mozilla/5.0 (Macintosh) Safari/605.1.15"; done
    line 50 203.0.113.9 POST /checkout 302 0 "https://shop.test/cart" "Mozilla/5.0 (Macintosh) Safari/605.1.15"
    line 10 198.51.100.7 GET /a/very/long/$(printf 'x%.0s' {1..300}) 200 10 "-" "curl/8.5.0"
    echo 'this is not a log line'
    printf '%s - - [%s] "\\x16\\x03\\x01" 400 166 "-" "-"\n' 192.0.2.99 "$(date -d "@$(( $(date +%s) - 15 ))" '+%d/%b/%Y:%H:%M:%S %z')"
    # Older than a day, in the same file: out of --range=24h.
    for i in 1 2 3; do line $(( 90000 + i )) 198.51.100.200 GET /old 200 100 "-" "Mozilla/5.0"; done
} > "$L"
# A rotated copy, three days old, compressed.
{ for i in $(seq 7); do line $(( 259200 + i * 10 )) 198.51.100.201 GET /last-week 200 1000 "-" "Mozilla/5.0"; done; } | gzip > "$S/logs/shop/nginx-access.log.2.gz"

echo "--- one app"
j=$(trj shop --json)
jq -e '.app == "shop" and .range == "24h" and .requests == 97 and .visitors == 6 and .statuses == {"2xx":82,"3xx":1,"4xx":9,"5xx":5} and .codes["404"] == 8 and .codes["400"] == 1 and .unparsed == 1 and .truncated == false' <<< "$j" >/dev/null \
    && pass "--json: the requests of the last 24 hours, by status — a line that is no log line is counted apart, a broken request too" || fail "totals: $(jq -c '{requests, visitors, statuses, unparsed}' <<< "$j")"
jq -e '.bytes == (40*5000 + 25*12000 + 10*300000 + 8*150 + 6*60 + 5*900 + 0 + 10 + 166)' <<< "$j" >/dev/null && pass "bandwidth: the bytes of every answer, added" || fail "bytes: $(jq '.bytes' <<< "$j")"
jq -e '.top_paths[0] == {"path":"/","hits":40,"bytes":200000} and .top_paths[1].path == "/products/chair" and ([.top_paths[].path] | all(contains("?") | not))' <<< "$j" >/dev/null \
    && pass "the most asked addresses — counted without their query strings (40 different ?i= are one /)" || fail "top paths: $(jq -c '.top_paths[:3]' <<< "$j")"
jq -e '.top_bytes[0].path == "/build/app.css" and .top_bytes[0].bytes == 3000000' <<< "$j" >/dev/null && pass "the heaviest: by bytes, not by hits" || fail "top bytes"
jq -e '.top_404 == [{"path":"/wp-login.php","hits":8}] and .top_5xx == [{"path":"/checkout","hits":5}]' <<< "$j" >/dev/null && pass "what was not found, and what failed" || fail "404/5xx: $(jq -c '{top_404, top_5xx}' <<< "$j")"
jq -e '.top_ips[0].ip == "198.51.100.7" and .top_ips[0].hits == 41 and .top_ips[1] == {"ip":"203.0.113.9","hits":31,"bytes":304500}' <<< "$j" >/dev/null && pass "who: addresses with their requests and bytes" || fail "ips: $(jq -c '.top_ips[:2]' <<< "$j")"
jq -e '.bots.hits == 15 and .bots.share == 15.5' <<< "$j" >/dev/null && pass "bots and scripts: Googlebot, a scanner, curl — 15 of 97" || fail "bots: $(jq -c '.bots' <<< "$j")"
jq -e '.top_referrers[0] == {"host":"www.google.com","hits":40} and (.methods.GET == 90) and (.methods.POST == 6)' <<< "$j" >/dev/null && pass "where they came from (the host, not the whole address), and how they asked" || fail "referrers: $(jq -c '{top_referrers, methods}' <<< "$j")"
jq -e '([.top_paths[].path | length] | max) <= 200' <<< "$j" >/dev/null && pass "an address of 300 characters is cut at 200" || fail "long path"
jq -e '(.timeline | length) >= 24 and (.timeline | length) <= 26 and .bucket_seconds == 3600 and ([.timeline[].hits] | add) == 97 and ([.timeline[].errors] | add) == 5 and (.timeline[0].t | test("^20..-..-..T..:00:00Z$"))' <<< "$j" >/dev/null \
    && pass "a timeline: an hour each, the empty ones too — requests, bytes and errors add up" || fail "timeline: $(jq -c '{n: (.timeline | length), sum: ([.timeline[].hits] | add)}' <<< "$j")"
jq -e '.timing == null and .timing_enabled == false' <<< "$j" >/dev/null && pass "no times: the log does not have them (timing is off)" || fail "timing null"
j=$(trj shop --range=1h --json); jq -e '.requests < 97 and .requests > 30 and .bucket_seconds == 300 and (.timeline | length) <= 14' <<< "$j" >/dev/null && pass "--range=1h: only that hour, in 5-minute steps" || fail "1h: $(jq -c '{requests, n: (.timeline | length)}' <<< "$j")"
j=$(trj shop --range=7d --json); jq -e '.requests == 107 and ([.top_paths[].path] | index("/last-week") != null) and ([.top_paths[].path] | index("/old") != null)' <<< "$j" >/dev/null \
    && pass "--range=7d: the older lines of the log, and the rotated, compressed copy" || fail "7d: $(jq -c '{requests}' <<< "$j")"
j=$(trj shop --top=2 --json); jq -e '(.top_paths | length) == 2 and (.top_ips | length) == 2' <<< "$j" >/dev/null && pass "--top=2" || fail "top"
o=$(tr_ shop); [[ "$o" == *"Traffic of shop"*"Requests"*"97"*"Bandwidth"*"3.3 MB"*"2xx 82"*"5xx 5"*"cipi traffic timing on"*"Most asked"*"/products/chair"*"Errors (5xx)"*"/checkout"*"Not found (404)"*"Who"* ]] \
    && pass "the same in words: requests, bandwidth, answers, the most asked, errors, not found, who" || fail "text: $o"
o=$(tr_ shop --range=2h); [[ "$o" == *"--range is one of"* ]] && pass "--range that is not one of them: refused" || fail "range: $o"
o=$(tr_ shop --top=0); [[ "$o" == *"--top is 1 to 100"* ]] && pass "--top=0: refused" || fail "top0: $o"
o=$(tr_ nope); [[ "$o" == *"App 'nope' not found"* ]] && pass "an app that is not there: said" || fail "nope: $o"
j=$(trj idle --json); jq -e '.requests == 0 and .timeline == [] and .top_paths == []' <<< "$j" >/dev/null && [[ "$(tr_ idle)" == *"No request in the access log"* ]] && pass "an app with no log: zeros, and said" || fail "idle: $j"
# Addresses, paths and agents are counted, never run.
printf '%s\n' "$(line 5 '$(id)' GET '/;rm$IFS-rf' 200 1 '-' '`id`')" >> "$L"
j=$(trj shop --json); jq -e '.requests == 98' <<< "$j" >/dev/null && pass "a line with shell characters in it is one more line" || fail "hostile line"
sed -i '$d' "$L"

echo "--- every app"
line 30 198.51.100.7 GET / 200 2048 "-" "Mozilla/5.0" > "$S/logs/blog/nginx-access.log"
j=$(trj list --json); jq -e '.range == "24h" and ([.apps[].app] == ["shop","blog","idle"]) and .apps[0].requests == 97 and .apps[0].errors == 5 and .apps[0].not_found == 8 and .apps[1].bytes == 2048 and .apps[2].requests == 0 and .apps[0].p95_ms == null' <<< "$j" >/dev/null \
    && pass "list --json: every app, the busiest first — requests, bytes, addresses, 5xx, 404s, bots" || fail "list: $j"
o=$(tr_); [[ "$o" == *"APP"*"REQUESTS"*"shop"*"97"*"blog"*"idle"* ]] && pass "list: a table (cipi traffic alone)" || fail "list text: $o"
j=$(trj --json); jq -e '(.apps | length) == 3' <<< "$j" >/dev/null && pass "cipi traffic --json is the list" || fail "bare json"

echo "--- timing: how long requests took"
j=$(trj timing --json); jq -e '.enabled == false and .vhosts == 0' <<< "$j" >/dev/null && pass "timing status --json: off" || fail "timing status: $j"
o=$(tr_ timing off); [[ "$o" == *"Already off"* ]] && pass "off when off: already" || fail "off off: $o"
: > "$S/calls.log"; o=$(tr_ timing on)
[[ "$o" == *"how long each request took"* ]] && grep -q "^log_format cipi_timed '\$remote_addr - \$remote_user \[\$time_local\] \"\$request\" \$status \$body_bytes_sent \"\$http_referer\" \"\$http_user_agent\" rt=\$request_time urt=\$upstream_response_time';$" "$S/etc/conf.d/cipi-traffic.conf" \
    && pass "timing on: a log format that is nginx's usual line with rt= and urt= at its end" || fail "timing on: $o / $(cat "$S/etc/conf.d/cipi-traffic.conf" 2>&1)"
grep -qx "    access_log $S/logs/shop/nginx-access.log cipi_timed;" "$S/etc/sites/shop" && grep -qx "    access_log $S/logs/blog/nginx-access.log cipi_timed;" "$S/etc/sites/blog" && grep -qx "    error_log $S/logs/shop/nginx-error.log;" "$S/etc/sites/shop" \
    && pass "every app's access_log line names it; nothing else in a vhost changes" || fail "vhost: $(cat "$S/etc/sites/shop")"
grep -q 'nginx -t' "$S/calls.log" && grep -q 'systemctl reload nginx' "$S/calls.log" && pass "tested by nginx, then reloaded" || fail "nginx -t/reload"
[[ -z "$REAL_NGINX" ]] || { "$S/bin/nginx" -t >/dev/null 2>&1 && pass "a real nginx takes the format and the vhosts" || fail "real nginx -t: $("$S/bin/nginx" -t 2>&1 | tail -2)"; }
jq -e '.enabled == true and .vhosts == 2' <<< "$(trj timing --json)" >/dev/null && [[ "$(tr_ timing on)" == *"Already on"* ]] && pass "status: on, 2 vhosts; on again: already" || fail "timing on status"
grep -q 'if declare -f nginx_timing_enabled >/dev/null 2>&1 && nginx_timing_enabled; then nginx_vhost_timing' "${LIB}/app.sh" && pass "a vhost written later (a new app, a domain, a certificate) logs them too" || fail "app.sh hook"
# Lines as nginx writes them with timing on.
{
    for i in $(seq 20); do line $(( i * 10 )) 198.51.100.7 GET /fast 200 100 "-" "Mozilla/5.0" " rt=0.020 urt=0.015"; done
    for i in $(seq 5); do line $(( i * 11 )) 198.51.100.7 GET "/reports/year?y=$i" 200 100 "-" "Mozilla/5.0" " rt=2.$(( i ))00 urt=2.000"; done
    line 7 198.51.100.7 POST /import 200 100 "-" "Mozilla/5.0" " rt=9.500 urt=9.400"
    line 6 198.51.100.7 GET /build/huge.js 200 9000000 "-" "Mozilla/5.0" " rt=30.000 urt=-"
} >> "$L"
j=$(trj shop --range=1h --json)
jq -e '.timing_enabled and .timing.timed == 27 and .timing.p50_ms == 20 and .timing.max_ms == 30000 and .timing.p95_ms >= 2400 and .timing.app_avg_ms > 0' <<< "$j" >/dev/null \
    && pass "with times in the log: half under, 95% under, the slowest — and the app's own share" || fail "timing: $(jq -c '.timing | del(.slow_paths, .slowest)' <<< "$j")"
jq -e '.timing.slow_paths[0].path == "/import" and .timing.slow_paths[0].avg_ms == 9500 and .timing.slow_paths[1] == {"path":"/reports/year","avg_ms":2300,"max_ms":2500,"hits":5} and ([.timing.slow_paths[].path] | index("/build/huge.js") == null)' <<< "$j" >/dev/null \
    && pass "the slowest pages on average — a big file that took long to download is not a slow page" || fail "slow paths: $(jq -c '.timing.slow_paths' <<< "$j")"
jq -e '.timing.slowest[0] | .path == "/import" and .ms == 9500 and .method == "POST" and .status == "200" and (.at | test("^20"))' <<< "$j" >/dev/null && pass "and the slowest single requests, with their time" || fail "slowest: $(jq -c '.timing.slowest[:2]' <<< "$j")"
o=$(tr_ shop --range=1h); [[ "$o" == *"half under 20 ms"*"Slowest on average"*"9500 ms"*"/import"* ]] && pass "in words too" || fail "timing text: $o"
jq -e '.apps[0].p95_ms != null' <<< "$(trj list --range=1h --json)" >/dev/null && pass "the list has each app's 95%" || fail "list p95"
# Refused by nginx: everything back.
before=$(cat "$S/etc/sites/shop"); cat "$S/bin/nginx" > "$S/bin/nginx.real"
printf '%s\n' '#!/bin/bash' "n=\$(cat '$S/n' 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n > '$S/n'" "[[ \"\$n\" == 2 ]] && { echo 'nginx: [emerg] refused by the test' >&2; exit 1; }" "exec bash '$S/bin/nginx.real' \"\$@\"" > "$S/bin/nginx"
rm -f "$S/n"; o=$(tr_ timing off)
[[ "$o" == *"nginx refused the configuration — nothing changed"* && "$(cat "$S/etc/sites/shop")" == "$before" && -f "$S/etc/conf.d/cipi-traffic.conf" ]] && pass "a change nginx refuses: the vhosts and the format are as they were" || fail "rollback: $o"
cat "$S/bin/nginx.real" > "$S/bin/nginx"; rm -f "$S/bin/nginx.real" "$S/n"
o=$(tr_ timing off); [[ "$o" == *"usual lines again"* && ! -f "$S/etc/conf.d/cipi-traffic.conf" ]] && cmp -s "$S/etc/sites/shop" "$S/shop.before" && pass "timing off: the vhosts are back byte for byte, the format is gone" || fail "timing off: $o"
[[ -z "$REAL_NGINX" ]] || { "$S/bin/nginx" -t >/dev/null 2>&1 && pass "and a real nginx takes that too" || fail "real nginx -t after off"; }
o=$(tr_ timing maybe); [[ "$o" == *"Use: cipi traffic timing"* ]] && pass "timing with another word: the list" || fail "timing maybe: $o"

echo "--- swap"
printf '%s\n' '#!/bin/bash' "if [[ \"\$1\" == -m ]]; then echo '               total        used        free      shared  buff/cache   available'; echo \"Mem:            3900        1200         300          20        2400        \$(cat '$S/avail' 2>/dev/null || echo 2500)\"; echo \"Swap:           \$(cat '$S/swap-total' 2>/dev/null || echo 0)         \$(cat '$S/swap-used' 2>/dev/null || echo 0)        0\"; fi" > "$S/bin/free"
printf '%s\n' '#!/bin/bash' "echo \"mkswap \$*\" >> '$S/calls.log'" 'exit 0' > "$S/bin/mkswap"
printf '%s\n' '#!/bin/bash' "echo \"swapon \$*\" >> '$S/calls.log'" "[[ -f '$S/swapon-fails' ]] && exit 1" 'exit 0' > "$S/bin/swapon"
printf '%s\n' '#!/bin/bash' "echo \"swapoff \$*\" >> '$S/calls.log'" 'exit 0' > "$S/bin/swapoff"
printf '%s\n' '#!/bin/bash' "echo \"sysctl \$*\" >> '$S/calls.log'" 'exit 0' > "$S/bin/sysctl"
chmod +x "$S/bin/free" "$S/bin/mkswap" "$S/bin/swapon" "$S/bin/swapoff" "$S/bin/sysctl"
printf '%s\n' "UUID=abc / ext4 defaults 0 1" > "$S/fstab"
j=$(swj --json); jq -e '.exists == false and .enabled == false and .size_mb == 0 and .ram_mb == 3900 and (.swappiness | type) == "number"' <<< "$j" >/dev/null && pass "swap status --json with no swap file" || fail "swap status: $j"
[[ "$(sw)" == *"none — cipi swap resize 2G makes it"* ]] && pass "status says how to make one" || fail "swap text: $(sw)"
for bad in "" 2 2X 100M 99999G; do o=$(sw resize "$bad"); [[ "$o" == *"cipi swap resize <size>"* || "$o" == *"256M to 64G"* ]] || fail "resize '${bad}' taken: $o"; done
pass "resize: a size with its unit, 256M to 64G"
: > "$S/calls.log"; o=$(sw resize 256M)
[[ "$o" == *"Swap is 256 MB"* && "$(stat -c %s "$S/swap.1")" == 268435456 && "$(stat -c %a "$S/swap.1")" == 600 ]] && grep -q "mkswap $S/swap.1" "$S/calls.log" && grep -q "swapon $S/swap.1" "$S/calls.log" && grep -qx "$S/swap.1 none swap sw 0 0" "$S/fstab" \
    && pass "resize 256M: a file readable by root alone, made swap, turned on, in fstab once" || fail "resize: $o"
[[ "$(grep -c 'swap' "$S/fstab")" == 1 && "$(head -1 "$S/fstab")" == "UUID=abc / ext4 defaults 0 1" ]] && pass "the rest of fstab is untouched" || fail "fstab: $(cat "$S/fstab")"
o=$(sw off); [[ "$o" == *"already off"* ]] && ! grep -q swap "$S/fstab" && pass "off when the kernel has no such swap: fstab is cleaned" || fail "swap off: $o"
o=$(sw on); [[ "$o" == *"Swap is on"* ]] && grep -qx "$S/swap.1 none swap sw 0 0" "$S/fstab" && pass "on: turned on, back in fstab" || fail "swap on: $o"
o=$(sw swappiness 200); [[ "$o" == *"<0-100>"* ]] && pass "swappiness 200: refused" || fail "swappiness bad: $o"
o=$(sw swappiness 10); [[ "$o" == *"Swappiness is 10, now and after a reboot"* ]] && grep -qx 'vm.swappiness=10' "$S/sysctl.conf" && grep -q 'sysctl -q vm.swappiness=10' "$S/calls.log" && pass "swappiness 10: now (sysctl) and after a reboot (a file of Cipi's)" || fail "swappiness: $o"
rm -f "$S/swap.1"; o=$(sw on); [[ "$o" == *"There is no swap file"* ]] && pass "on with no file: said" || fail "on no file: $o"
o=$(sw nope); [[ "$o" == *"Use: cipi swap"* ]] && pass "an unknown word: the list" || fail "swap nope: $o"

echo "--- the command, the panel, the help"
grep -q 'traffic)    _maybe_cmd_help traffic' "${ROOT}/cipi" && grep -q 'swap)       _maybe_cmd_help swap' "${ROOT}/cipi" && pass "cipi traffic and cipi swap are commands" || fail "dispatcher"
grep -q '/usr/local/bin/cipi traffic \*, ' "${LIB}/cipi-api-sudoers.sh" && grep -q '/usr/local/bin/cipi swap resize \*, ' "${LIB}/cipi-api-sudoers.sh" && ! grep -q 'cipi swap \*' "${LIB}/cipi-api-sudoers.sh" && pass "the panel may read traffic and manage swap, form by form" || fail "sudoers"
grep -q '_help_cmd "cipi traffic <app>"' "${ROOT}/cipi" && grep -q '_help_cmd "cipi swap resize <size>"' "${ROOT}/cipi" && grep -q 'traffic)' "${LIB}/completion.sh" && pass "help and completion" || fail "help"
grep -q 'cipi-traffic.py' "${LIB}/self-update.sh" && grep -q 'cipi-traffic.py' "${ROOT}/setup.sh" && pass "cipi-traffic.py is installed with the other helpers" || fail "helper"

echo ""
echo "Result: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
