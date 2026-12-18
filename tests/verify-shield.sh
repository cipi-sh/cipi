#!/bin/bash
# Cipi 6.0.0 — Shield: what an app refuses before PHP runs.
#   cipi shield <app> rate|ip|block|bots|waf|harden|off, cipi waf …
# Rate limits, IP rules, blocked paths and refused user agents are nginx's
# own, from maps written for the app; the WAF is OWASP Coraza with the OWASP
# Core Rule Set in a daemon of Cipi's (lib/waf) that nginx asks for a
# verdict. Everything is kept in apps.json under "shield" and written into
# the app's vhost: the maps before its server block, the rules inside it.
#
# systemctl is a stub; shield.sh, app.sh, routes.sh and common.sh are real,
# and so is the vhost: app.sh's own writer, pointed at a folder. With an
# nginx installed, what is written is given to nginx -t. The WAF's daemon is
# a stub that checks the settings it is given — unless CIPI_WAF_TEST_BIN
# names a cipi-waf built from lib/waf: then, with nginx and php, requests are
# sent through a real nginx to the real engine.
# Run from repo root: bash tests/verify-shield.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
PIDS=()
cleanup() { local p; for p in "${PIDS[@]:-}"; do [[ -n "$p" ]] && kill "$p" 2>/dev/null; done; [[ -f "$TMP/nginx.pid" ]] && kill "$(cat "$TMP/nginx.pid")" 2>/dev/null; rm -rf "${TMP:?}"; }
trap cleanup EXIT
echo "=== Shield: rate limits, IP rules, blocked paths, bots, the WAF ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "  (python3 not installed)"; exit 1; }
REAL_NGINX=$(command -v nginx 2>/dev/null || true)
for f in shield.sh app.sh completion.sh cipi-api-sudoers.sh self-update.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"

echo "--- values"
fn() { bash -c 'RED=; GREEN=; YELLOW=; DIM=; NC=; BOLD=; error() { :; }; source "$1/shield.sh"; shift; "$@"' _ "$LIB" "$@"; }
for p in / /login /wp-login.php '/wp-admin/*' '/*' /a/b-c_d.e~f%20g "/$(printf 'x%.0s' {1..199})"; do [[ "$(fn shield_path_normalize "$p")" == "$p" ]] || fail "path not taken: ${p}"; done
pass "a path: letters, digits, . _ ~ % - /, a * at its end"
for p in '' login 'a/b' '/a b' '/a;b' '/a$' '/a|b' '/a(b)' '/a"b' "/a'b" '/a\b' '/a{b}' '/a*b' '/a**' '/a//b' '/café' "/$(printf 'x%.0s' {1..200})" $'/a\nb'; do
    fn shield_path_normalize "$p" >/dev/null 2>&1 && fail "path taken, should not be: ${p}"
done
pass "refused: no leading /, a space, ; \$ | ( ) quotes \\ { }, a * that is not last, //, an accent, 201 characters, two lines"
[[ "$(fn _shield_path_regex '/wp-login.php')" == '\/wp-login\.php$' && "$(fn _shield_path_regex '/wp-admin/*')" == '\/wp-admin\/' && "$(fn _shield_path_regex '/*')" == '\/' ]] \
    && pass "for nginx: the path itself, or with a * everything that starts so" || fail "path regex"
for r in 1r/s 10r/m 99999r/s; do fn shield_rate_valid "$r" || fail "rate not taken: $r"; done
for r in '' 0r/s 10 10r/h 10r/ms r/s '10 r/s' 100000r/s '10r/m;'; do fn shield_rate_valid "$r" && fail "rate taken: $r"; done
pass "a rate: 1 to 99999 requests per second or per minute"
[[ "$(fn shield_ip_normalize 203.0.113.7)" == 203.0.113.7 && "$(fn shield_ip_normalize 198.51.100.77/24)" == 198.51.100.0/24 && "$(fn shield_ip_normalize 2001:DB8::1)" == 2001:db8::1 \
   && "$(fn shield_ip_normalize 2001:db8::/32)" == 2001:db8::/32 && "$(fn shield_ip_normalize 203.0.113.7/32)" == 203.0.113.7 ]] \
    && pass "an address or a network, written one way: 198.51.100.77/24 is 198.51.100.0/24" || fail "ip normalize"
for v in '' 999.1.1.1 1.2.3 1.2.3.4/33 'a b' '1.2.3.4;' 'gggg::1' '$(id)' '1.2.3.4 5.6.7.8'; do fn shield_ip_normalize "$v" >/dev/null 2>&1 && fail "ip taken: $v"; done
pass "refused: what is not an address"
for b in BadBot 'BadBot/1.0' 'My Crawler' 'a.b_c:d+e-f'; do [[ "$(fn shield_bot_normalize "$b")" == "$b" ]] || fail "bot not taken: $b"; done
for b in '' a 'a;b' 'a|b' 'a(b' 'a"b' 'a$b' 'a{}' '*' "$(printf 'x%.0s' {1..65})"; do fn shield_bot_normalize "$b" >/dev/null 2>&1 && fail "bot taken: $b"; done
pass "a user agent of one's own: a word or a short name, nothing a regex reads"
[[ "$(fn _shield_bytes 128k)" == 131072 && "$(fn _shield_bytes 2M)" == 2097152 && "$(fn _shield_bytes 1g)" == 1073741824 && "$(fn _shield_bytes 4096)" == 4096 ]] && ! fn _shield_bytes 12x >/dev/null 2>&1 \
    && pass "sizes: 128k, 2m, 1g, bytes" || fail "bytes"
for l in ai seo scanners; do fn _shield_bots_alternation "$l" | grep -qE '^[A-Za-z0-9|_ .-]+$' || fail "list ${l} has a character a regex reads"; done
fn _shield_bots_alternation ai | grep -q 'GPTBot' && fn _shield_bots_alternation ai | grep -q 'ClaudeBot' && fn _shield_bots_alternation scanners | grep -q 'sqlmap' && fn _shield_bots_alternation seo | grep -q 'AhrefsBot' \
    && pass "the lists: ai, seo, scanners — names only" || fail "lists"

# A server in a folder.
S="${TMP}/s"
mkdir -p "$S/bin" "$S/cfg" "$S/log" "$S/sites" "$S/custom" "$S/waf" "$S/waflog" "$S/www"
cat > "$S/bin/systemctl" <<EOF
#!/bin/bash
echo "systemctl \$*" >> "$S/calls.log"
[[ "\$1 \$2" == "is-active --quiet" ]] && { [[ -f "$S/waf-running" ]] && exit 0 || exit 3; }
exit 0
EOF
# The daemon, as far as the commands need it: -version, and -check that reads the settings it is given.
cat > "$S/bin/cipi-waf" <<'EOF'
#!/bin/bash
[[ "${1:-}" == "-version" ]] && { echo "cipi-waf 1.0.0 (coraza 3.8.2, crs 4.25.0)"; exit 0; }
if [[ "${1:-}" == "-check" ]]; then
    for f in "$3"/apps/*.json; do
        jq -e '(.mode == "block" or .mode == "detect") and (.paranoia >= 1 and .paranoia <= 4) and (.app | test("^[a-z][a-z0-9]{2,31}$"))' "$f" >/dev/null || { echo "$(basename "$f" .json): refused" >&2; exit 1; }
    done
    echo "ok"; exit 0
fi
exit 0
EOF
printf '%s\n' '#!/bin/bash' 'echo box' > "$S/bin/hostname"
chmod +x "$S/bin/"*
printf '%s\n' '#!/bin/bash' "echo \"nginx \$*\" >> '$S/calls.log'" "[[ -f '$S/refuse' ]] && { echo 'nginx: [emerg] refused by the test' >&2; exit 1; }" 'exit 0' > "$S/bin/nginx"
# A real nginx is given the shield's own text — the maps, and the rules in a
# server block of the test's — not app.sh's whole vhost, which needs a server.
mkdir -p "$S/syn"
if [[ -n "$REAL_NGINX" ]]; then
    cat > "$S/nginx.conf" <<EOF
user $(id -un);
pid $S/nginx.pid;
error_log $S/log/error.log info;
events { worker_connections 128; }
http {
    access_log off;
    client_body_temp_path $S/t-body; proxy_temp_path $S/t-proxy; fastcgi_temp_path $S/t-f; uwsgi_temp_path $S/t-u; scgi_temp_path $S/t-s;
    include $S/cipi-waf.con[f];
    include $S/syn/*.vhost;
}
EOF
else
    echo "  (no nginx installed: what is written is not given to nginx -t)"
fi
chmod +x "$S/bin/nginx"
echo '{"shop":{"php":"8.5","domain":"shop.test","custom":"true","docroot":"public"},"blog":{"php":"8.5","domain":"blog.test","framework":"wordpress","docroot":""},"bed":{"php":"8.5","domain":"bed.test","framework":"wordpress","docroot":"web"},"idle":{"php":"8.5","domain":"idle.test","custom":"true","docroot":""}}' > "$S/apps.json"
cat > "$S/h.sh" <<HARNESS
export CIPI_LIB="${LIB}" CIPI_CONFIG="$S/cfg" CIPI_LOG="$S/log" PATH="$S/bin:\$PATH"
export SHIELD_SITES_DIR="$S/sites" SHIELD_NGINX_CONF="$S/nginx.conf" WAF_DIR="$S/waf" WAF_LOG_DIR="$S/waflog" WAF_BIN="$S/bin/cipi-waf" SUSPENDED_DIR="$S/www"
export WAF_NGINX_CONF="$S/cipi-waf.conf" WAF_SOCKET="$S/waf.sock" WAF_UNIT="$S/cipi-waf.service" WAF_LOGROTATE="$S/logrotate" WAF_SRC="${LIB}/waf"
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
source "${LIB}/common.sh" 2>/dev/null
vault_read() { cat "$S/apps.json"; }
vault_write() { local t; t=\$(cat); printf '%s\n' "\$t" > "$S/apps.json"; }
ensure_apps_json_api_access() { :; }; _ensure_nginx_octane_map() { :; }
app_log_dir_ensure() { :; }; app_log_links_default() { :; }
cipi_notify() { :; }; log_action() { echo "\$*" >> "$S/actions.log"; }
source "${LIB}/routes.sh"
source "${LIB}/app.sh"
source "${LIB}/shield.sh"
eval "\$(declare -f _create_nginx_vhost _create_nginx_vhost_http _nginx_vhost_tls | sed -e 's|/etc/nginx/sites-available/|$S/sites/|g' -e 's|/var/log/cipi-apps/|$S/log/|g')"
_nginx_custom_dir() { echo "$S/custom"; }
nginx_wildcard_guard_sync() { :; }; _ensure_suspended_page() { :; }
# As the cipi binary runs every command.
set -euo pipefail
HARNESS
H="source '$S/h.sh';"
sh() { bash -c "$H shield_command \"\$@\"" _ "$@" 2>&1; }
shj() { bash -c "$H shield_command \"\$@\"" _ "$@" 2>/dev/null; }
waf() { bash -c "$H waf_command \"\$@\"" _ "$@" 2>&1; }
saved() { jq -c --arg a "$1" '.[$a].shield // "none"' "$S/apps.json"; }
# The shield of every app, as nginx would have it, in a server block of the test's.
syn() {   # [port] [backend port]
    local a blocks port="${1:-8}" bport="${2:-}"
    rm -f "$S"/syn/* 2>/dev/null
    for a in $(jq -r 'keys[]' "$S/apps.json"); do
        blocks=$(bash -c "$H SHIELD_SITES_DIR='$S/syn'; shield_render $a")
        { echo "server {"; echo "    listen 127.0.0.1:${port};"; echo "    server_name ${a}.test;"; echo "    root $S/www;"; echo "    client_max_body_size 32m;"
          [[ -n "$blocks" ]] && echo "$blocks"
          echo "    location ^~ /.well-known/acme-challenge/ { default_type text/plain; return 200 \"acme\\n\"; }"
          if [[ -n "$bport" ]]; then echo "    location / { proxy_pass http://127.0.0.1:${bport}/echo.php\$is_args\$args; }"; else echo "    location / { return 200; }"; fi
          echo "}"; } > "$S/syn/${a}"
        bash -c "$H SHIELD_SITES_DIR='$S/syn'; shield_vhost_finish $a"
        mv "$S/syn/${a}" "$S/syn/${a}.vhost"
    done
}
ngt() { [[ -z "$REAL_NGINX" ]] && return 0; syn; "$REAL_NGINX" -t -c "$S/nginx.conf" >/dev/null 2>&1; }
ngt_why() { "$REAL_NGINX" -t -c "$S/nginx.conf" 2>&1 | tail -2; }
mkdir -p "$S/log/shop" "$S/log/blog" "$S/log/bed" "$S/log/idle"
for a in shop blog bed idle; do bash -c "$H _create_nginx_vhost $a $a.test 8.5" >/dev/null 2>&1; done
V="$S/sites/shop"
[[ -s "$V" ]] && head -1 "$V" | grep -q '^server {$' && ! grep -q 'cipi-shield' "$V" && pass "an app with no shield: its vhost is what it was, nothing before its server block" || fail "plain vhost: $(head -3 "$V" 2>&1)"

echo "--- nothing yet"
jq -e '.app == "shop" and .active == false and .rate == [] and .ip == [] and .block == [] and .bots == {lists: [], custom: []} and .waf.mode == "off" and .waf.installed == false
       and .limits.rate == 10 and (.bot_lists | index("ai")) != null and (.waf.always_skipped | index("/.well-known/acme-challenge/")) != null' <<< "$(shj shop --json)" >/dev/null \
    && pass "cipi shield <app> --json: every key, empty, the limits, the lists there are" || fail "status json: $(shj shop --json)"
grep -q 'harden' <<< "$(sh shop)" && pass "cipi shield <app>: nothing yet, and where to start" || fail "status empty"
jq -e '.waf.installed == false and (.apps | length) == 4 and (.apps[0] | has("app") and has("rate") and has("waf"))' <<< "$(shj --json)" >/dev/null && pass "cipi shield --json: the engine and every app" || fail "list json"

echo "--- rate limits"
: > "$S/calls.log"
out=$(sh shop rate add /login 10r/m --method=POST)
grep -q '10r/m from one address on /login (POST)' <<< "$out" && [[ "$(jq -c '.shop.shield.rate' "$S/apps.json")" == '[{"path":"/login","rate":"10r/m","method":"POST","burst":5}]' ]] && pass "rate add: saved with its method and a burst of 5" || fail "rate add: ${out} $(saved shop)"
grep -q 'nginx -t' "$S/calls.log" && grep -q 'systemctl reload nginx' "$S/calls.log" && pass "nginx -t, then reload" || fail "calls: $(cat "$S/calls.log")"
head -1 "$V" | grep -q '^# cipi-shield: shop' && grep -qF 'map "$request_method $uri" $cipi_sh_shop_r1 { default ""; "~*^POST \/login$" $binary_remote_addr; }' "$V" \
    && grep -qF 'limit_req_zone $cipi_sh_shop_r1 zone=cipi_sh_shop_r1:1m rate=10r/m;' "$V" && pass "the vhost starts with the map and the zone: the address only where method and path match" || fail "http text: $(head -4 "$V")"
grep -qF '    limit_req zone=cipi_sh_shop_r1 burst=5 nodelay;' "$V" && grep -qF '    limit_req_status 429;' "$V" && pass "in the server block: the limit, answered with 429" || fail "server text"
[[ "$(grep -c '^server {$' "$V")" -ge 1 && ! -e "$S/sites/shop.cipi-shield" ]] && pass "one file: nothing left next to the vhost" || fail "leftover"
ngt && pass "nginx -t takes it" || fail "nginx -t: $(ngt_why)"
sh shop rate add '/api/*' 5r/s --burst=20 >/dev/null
grep -qF '"~*^[A-Z]+ \/api\/" $binary_remote_addr;' "$V" && grep -qF 'limit_req zone=cipi_sh_shop_r2 burst=20 nodelay;' "$V" && pass "a second one, every method, everything under /api/" || fail "second rate"
sh shop rate add /login 20r/m >/dev/null
[[ "$(jq -c '[.shop.shield.rate[] | select(.path == "/login")]' "$S/apps.json")" == '[{"path":"/login","rate":"20r/m","method":"ANY","burst":5}]' ]] && pass "the same path again replaces its limit" || fail "replace: $(saved shop)"
sh shop rate add /zero 1r/s --burst=0 >/dev/null; grep -qF '    limit_req zone=cipi_sh_shop_r3;' "$V" && pass "--burst=0: no burst" || fail "burst 0"
for bad in "rate add /login 10x" "rate add login 10r/m" "rate add /login 10r/m --method=BREW" "rate add /login 10r/m --burst=x" "rate nope"; do
    rc=0; sh shop $bad >/dev/null || rc=$?; [[ $rc -ne 0 ]] || fail "accepted: ${bad}"
done
pass "refused: a rate that is not one, a path without /, a method, a burst, a subcommand"
before=$(saved shop); for i in 1 2 3 4 5 6 7; do sh shop rate add "/p${i}" 1r/s >/dev/null; done
rc=0; out=$(sh shop rate add /p8 1r/s) || rc=$?; [[ $rc -ne 0 ]] && grep -q '10 at most' <<< "$out" && pass "the eleventh is refused" || fail "max: rc=${rc} ${out}"
jq -e '.rate | length == 10' <<< "$(shj shop rate --json)" >/dev/null && pass "rate --json: {app, rate, max}" || fail "rate json"
sh shop rate remove --all >/dev/null; sh shop rate add /login 10r/m --method=POST >/dev/null
out=$(sh shop rate remove /nope); grep -q 'No such rate limit' <<< "$out" && pass "remove of what is not there: said, nothing touched" || fail "remove none: ${out}"

echo "--- IP rules"
out=$(sh shop ip allow '/admin/*' 203.0.113.7 2001:db8::/32 198.51.100.77/24 --except=/admin/ping)
grep -q 'answers only 203.0.113.7, 2001:db8::/32, 198.51.100.0/24' <<< "$out" && pass "ip allow: the addresses, written one way" || fail "allow: ${out}"
grep -qF 'geo $cipi_sh_shop_g1 {' "$V" && grep -qF '    198.51.100.0/24 1;' "$V" && grep -qF '"~^[01]:/\.well-known/acme-challenge/" 0;' "$V" \
    && grep -qF '"~*^[01]:\/admin\/ping$" 0;' "$V" && grep -qF '"~*^0:\/admin\/" 1;' "$V" && grep -qF '    if ($cipi_sh_shop_i1) { return 403; }' "$V" \
    && pass "a geo of the addresses and a map: ACME first, the exceptions, then who is not in the list" || fail "ip text: $(grep -n 'geo\|_i1' "$V")"
awk '/acme-challenge/ { a = NR } /admin\\\/ping/ { p = NR } /\^0:\\\/admin/ { d = NR } END { exit !(a < p && p < d) }' "$V" && pass "… in that order: the first that matches wins" || fail "order"
sh shop ip deny 192.0.2.50 192.0.2.128/25 >/dev/null; sh shop ip deny 192.0.2.99 >/dev/null
[[ "$(jq -c '[.shop.shield.ip[] | select(.type == "deny")]' "$S/apps.json")" == '[{"type":"deny","path":"/*","ips":["192.0.2.50","192.0.2.128/25","192.0.2.99"]}]' ]] && grep -qF '"~*^1:\/" 1;' "$V" \
    && pass "ip deny: the whole app by default; a second deny adds to the list" || fail "deny: $(saved shop)"
ngt && pass "nginx -t takes it" || fail "nginx -t ip: $(ngt_why)"
out=$(sh shop ip allow '/*' 203.0.113.7); grep -q 'whole app' <<< "$out" && grep -q 'webhook' <<< "$out" && pass "ip allow /*: taken, and warned about the Git webhook" || fail "allow all: ${out}"
sh shop ip remove '/*' >/dev/null
jq -e '.shop.shield.ip | length == 1 and .[0].path == "/admin/*"' "$S/apps.json" >/dev/null && pass "ip remove <path>: the rules of that path" || fail "remove path: $(saved shop)"
sh shop ip deny 192.0.2.50 192.0.2.99 >/dev/null; sh shop ip remove 192.0.2.50 >/dev/null
[[ "$(jq -c '[.shop.shield.ip[] | select(.type == "deny") | .ips]' "$S/apps.json")" == '[["192.0.2.99"]]' ]] && pass "ip remove <address>: out of every rule that has it" || fail "remove ip: $(saved shop)"
for bad in "ip allow /admin/* 999.1.1.1" "ip allow /admin/*" "ip allow nopath 1.1.1.1" "ip deny" "ip deny 1.1.1.1 --path=x" "ip allow /a 1.1.1.1 --except=x"; do
    rc=0; sh shop $bad >/dev/null || rc=$?; [[ $rc -ne 0 ]] || fail "accepted: ${bad}"
done
pass "refused: an address that is not one, no address, no path"

echo "--- blocked paths, bots"
sh shop block add /xmlrpc.php '/private/*' >/dev/null
grep -qF 'map $uri $cipi_sh_shop_blk {' "$V" && grep -qF '"~*^\/xmlrpc\.php$" 1;' "$V" && grep -qF '"~*^\/private\/" 1;' "$V" && grep -qF '    if ($cipi_sh_shop_blk) { return 403; }' "$V" && pass "block add: a map of the paths, 403" || fail "block"
rc=0; out=$(sh shop block add '/*') || rc=$?; [[ $rc -ne 0 ]] && grep -q 'suspend' <<< "$out" && pass "block /*: refused — that is cipi app suspend" || fail "block all"
sh shop bots block scanners,empty ai >/dev/null; sh shop bots add 'BadBot/1.0' >/dev/null
grep -qF 'map $http_user_agent $cipi_sh_shop_bot {' "$V" && grep -qF '    "" 1;' "$V" && grep -q 'GPTBot|.*sqlmap|.*BadBot\\/1\\.0)" 1;' "$V" && grep -qF '    if ($cipi_sh_shop_bot) { return 403; }' "$V" \
    && pass "bots: the lists, no User-Agent at all, and one of the app's own, escaped" || fail "bots: $(grep -n '_bot' "$V" | cut -c1-200)"
sh shop bots allow ai >/dev/null; ! grep -q 'GPTBot' "$V" && grep -q 'sqlmap' "$V" && pass "bots allow ai: the AI crawlers answer again, the scanners do not" || fail "bots allow"
rc=0; sh shop bots block nope >/dev/null || rc=$?; [[ $rc -ne 0 ]] && pass "a list that does not exist: refused" || fail "bots nope"
rc=0; sh shop bots add 'a|b' >/dev/null || rc=$?; [[ $rc -ne 0 ]] && pass "a user agent with a regex character: refused" || fail "bots regex"
ngt && pass "nginx -t takes everything together" || fail "nginx -t all: $(ngt_why)"
awk '/cipi_sh_shop_i1\)/ { i = NR } /cipi_sh_shop_blk\)/ { b = NR } /cipi_sh_shop_bot\)/ { u = NR } /limit_req zone/ && !l { l = NR } END { exit !(i < b && b < u && u < l) }' "$V" \
    && pass "the order in the server block: addresses, blocked paths, bots, then the limits" || fail "server order"

echo "--- nginx refuses: everything goes back"
before=$(jq -cS . "$S/apps.json"); cp "$V" "$S/vhost.before"; touch "$S/refuse"
rc=0; out=$(sh shop block add /other) || rc=$?
rm -f "$S/refuse"
[[ $rc -ne 0 ]] && grep -q 'already invalid\|refused' <<< "$out" && [[ "$(jq -cS . "$S/apps.json")" == "$before" ]] && cmp -s "$V" "$S/vhost.before" && pass "nothing saved, the vhost as it was" || fail "refuse: rc=${rc} ${out}"

echo "--- the WAF: no engine"
rc=0; out=$(sh shop waf detect) || rc=$?
[[ $rc -ne 0 ]] && grep -q 'cipi waf install' <<< "$out" && pass "waf detect without the engine: refused, and how to get it" || fail "no engine: ${out}"
grep -q 'Not installed' <<< "$(waf status)" && jq -e '.installed == false and .running == false and .failure == "open" and .apps_on == []' <<< "$(waf status --json)" >/dev/null && pass "cipi waf status: not installed" || fail "waf status"
grep -q 'RestrictAddressFamilies=AF_UNIX' <<< "$(bash -c "$H _waf_unit_text")" && grep -q 'NoNewPrivileges=yes' <<< "$(bash -c "$H _waf_unit_text")" && grep -q "ProtectSystem=strict" <<< "$(bash -c "$H _waf_unit_text")" \
    && grep -q "^User=cipi-waf" <<< "$(bash -c "$H _waf_unit_text")" && pass "the unit: its own user, no network, no privileges, the system read-only" || fail "unit"
grep -q "server unix:$S/waf.sock;" <<< "$(bash -c "$H _waf_nginx_text")" && pass "nginx's upstream: the daemon's socket" || fail "upstream"
[[ -f "${LIB}/waf/main.go" && -f "${LIB}/waf/go.mod" && -f "${LIB}/waf/go.sum" && -f "${LIB}/waf/plugins/wordpress-rule-exclusions-before.conf" && -f "${LIB}/waf/plugins/LICENSE.wordpress-rule-exclusions" ]] \
    && pass "lib/waf: the source, its modules by hash, the WordPress exclusions with their licence" || fail "lib/waf"
grep -q 'cp -r "${tmp}/lib/waf" /opt/cipi/lib/' "${LIB}/self-update.sh" && grep -q 'cp -r cipi-install/lib/waf /opt/cipi/lib/' "${ROOT}/setup.sh" && pass "install and self-update carry lib/waf" || fail "ship"
[[ -n "$(bash -c "$H _waf_source_id")" ]] && pass "the source has an id: what an upgrade compares" || fail "source id"

echo "--- the WAF: the engine there"
bash -c "$H _waf_nginx_text > \"\$WAF_NGINX_CONF\""; touch "$S/waf-running"
: > "$S/calls.log"
out=$(sh shop waf detect)
grep -q 'detects: nothing is blocked' <<< "$out" && [[ "$(jq -r '.shop.shield.waf.mode' "$S/apps.json")" == detect ]] && pass "waf detect: on, blocking nothing" || fail "detect: ${out}"
jq -e '.app == "shop" and .mode == "detect" and .paranoia == 1 and .threshold == 5 and .preset == "" and .body_limit == 131072 and .upload_limit == 33554432 and .oversize == "pass" and .exclusions == []' "$S/waf/apps/shop.json" >/dev/null \
    && pass "the daemon's settings for the app: data only" || fail "settings: $(cat "$S/waf/apps/shop.json" 2>&1)"
awk '/systemctl reload cipi-waf/ { w = NR } /systemctl reload nginx/ { n = NR } END { exit !(w && n && w < n) }' "$S/calls.log" && pass "the daemon learns the app before nginx starts asking" || fail "order on: $(cat "$S/calls.log")"
grep -qF 'map $cipi_waf_uri $cipi_sh_shop_uri { volatile; "" $uri; default $cipi_waf_uri; }' "$V" && grep -qF 'map "$cipi_waf_done:$uri" $cipi_sh_shop_waf {' "$V" \
    && [[ "$(awk '/\$cipi_sh_shop_waf \{/ { f = 1; next } f && /^}/ { exit } f' "$V" | tr -d ' \n')" == 'volatile;default1;"~^1:"0;"~^:/\.cipi-waf/"0;"~^:/\.well-known/acme-challenge/"0;' ]] \
    && pass "the gate: every request once, never ACME, never its own location" || fail "gate: $(awk '/\$cipi_sh_shop_waf \{/,/^}/' "$V")"
grep -qF 'map "$cipi_waf_done:$request_method $cipi_sh_shop_uri" $cipi_sh_shop_r1 { volatile; default ""; "~*^:POST \/login$" $binary_remote_addr; }' "$V" \
    && pass "with the WAF on a rate limit counts a request once, before the WAF is asked" || fail "rate with waf: $(grep -n '_r1 ' "$V")"
grep -qF '    if ($cipi_sh_shop_waf) { set $cipi_waf_uri $uri; rewrite ^ /.cipi-waf/in last; }' "$V" && grep -qF '        proxy_pass http://cipi_waf$request_uri;' "$V" && grep -qF '        internal;' "$V" \
    && grep -qF '        proxy_set_header X-Cipi-Waf-App shop;' "$V" && grep -qF '        proxy_set_header X-Cipi-Waf-Client $remote_addr;' "$V" && grep -qF '        proxy_set_header X-Cipi-Waf-Explain "";' "$V" \
    && pass "nginx asks: the request as the client sent it, the app and the address set by nginx, no explanation for a client" || fail "location in"
grep -qF '        error_page 502 503 504 = @cipi_waf_ok;' "$V" && pass "the daemon does not answer: nginx goes on (open)" || fail "fail open"
grep -qF '        set $cipi_waf_done 1;' "$V" && grep -qF '        if ($cipi_waf_uri ~ "\?") { return 400; }' "$V" && grep -qF '        try_files /.cipi-waf/none $cipi_waf_uri$is_args$args;' "$V" \
    && pass "go on: the request is served by nginx itself; a ? inside the path is refused, not turned into a query" || fail "location ok"
awk '/cipi_sh_shop_bot\)/ { u = NR } /limit_req_status/ { l = NR } /cipi_sh_shop_waf\)/ { w = NR } END { exit !(u < l && l < w) }' "$V" && pass "the WAF is asked last: what a cheaper rule refuses never reaches it" || fail "waf order"
ngt && pass "nginx -t takes it" || fail "nginx -t waf: $(ngt_why)"
sh shop waf skip add '/hooks/*' /ping >/dev/null
grep -qF '"~*^:\/hooks\/" 0;' "$V" && grep -qF '"~*^:\/ping$" 0;' "$V" && pass "waf skip: paths the WAF is not asked about" || fail "skip"
out=$(sh shop waf block --paranoia=2 --threshold=10 --body-limit=256k --oversize=block)
grep -q 'blocks' <<< "$out" && jq -e '.mode == "block" and .paranoia == 2 and .threshold == 10 and .body_limit == 262144 and .oversize == "block"' "$S/waf/apps/shop.json" >/dev/null && pass "waf block, with its settings" || fail "block: ${out} $(cat "$S/waf/apps/shop.json")"
for bad in "waf set --paranoia=5" "waf set --threshold=0" "waf set --preset=drupal" "waf set --body-limit=1" "waf set --oversize=maybe" "waf set --upload-limit=1k" "waf set --mode=on"; do
    rc=0; sh shop $bad >/dev/null || rc=$?; [[ $rc -ne 0 ]] || fail "accepted: ${bad}"
done
pass "refused: paranoia 5, threshold 0, a preset there is not, a limit too small, an upload limit below the body's"
sh shop waf exclude add 942100 --path='/admin/*' --param=content >/dev/null; sh shop waf exclude add 920350 >/dev/null; sh shop waf exclude add 942100 --path='/admin/*' --param=content >/dev/null
[[ "$(jq -c '.exclusions' "$S/waf/apps/shop.json")" == '[{"rule":920350},{"rule":942100,"path":"/admin/*","param":"content"}]' ]] && pass "waf exclude: a rule everywhere, or under a path for one parameter; twice is once" || fail "exclude: $(jq -c '.exclusions' "$S/waf/apps/shop.json")"
for bad in "waf exclude add abc" "waf exclude add 942100 --path=x" "waf exclude add 942100 --param=a;b" "waf exclude add 12"; do rc=0; sh shop $bad >/dev/null || rc=$?; [[ $rc -ne 0 ]] || fail "accepted: ${bad}"; done
pass "refused: a rule that is not a number, a path, a parameter's name"
sh shop waf exclude remove 920350 >/dev/null; [[ "$(jq -c '[.exclusions[].rule]' "$S/waf/apps/shop.json")" == '[942100]' ]] && pass "waf exclude remove" || fail "exclude remove"
# The daemon refuses the settings: nothing reaches nginx.
before=$(jq -cS . "$S/apps.json"); cp "$S/bin/cipi-waf" "$S/cipi-waf.keep"; printf '%s\n' '#!/bin/bash' '[[ "$1" == "-check" ]] && { echo "shop: refused by the test" >&2; exit 1; }; exit 0' > "$S/bin/cipi-waf"
rc=0; out=$(sh shop waf set --paranoia=3) || rc=$?
cp "$S/cipi-waf.keep" "$S/bin/cipi-waf"
[[ $rc -ne 0 ]] && grep -q 'refused these settings' <<< "$out" && [[ "$(jq -cS . "$S/apps.json")" == "$before" ]] && [[ "$(jq -r '.paranoia' "$S/waf/apps/shop.json")" == 2 ]] && pass "settings the engine refuses: nothing saved, its file untouched" || fail "engine refuses: rc=${rc} ${out}"

echo "--- WordPress, harden"
out=$(sh blog harden --dry-run); grep -q 'wp-login.php' <<< "$out" && [[ "$(saved blog)" == '"none"' ]] && pass "harden --dry-run: says, changes nothing" || fail "dry: ${out}"
out=$(sh blog harden)
jq -e '.blog.shield | ([.rate[].path] == ["/wp-login.php", "/xmlrpc.php", "/wp-comments-post.php"]) and .rate[0].method == "POST" and .bots.lists == ["scanners"] and .waf.mode == "detect" and .waf.preset == "wordpress" and (.ip // []) == [] and (.block // []) == []' "$S/apps.json" >/dev/null \
    && pass "harden on WordPress: limits on wp-login, xmlrpc and comments, scanners refused, the WAF detecting with the WordPress exclusions — no address locked out" || fail "harden wp: $(saved blog)"
jq -e '.preset == "wordpress" and .mode == "detect"' "$S/waf/apps/blog.json" >/dev/null && pass "… and the engine knows" || fail "blog settings"
sh bed harden >/dev/null; jq -e '[.bed.shield.rate[].path] | index("/wp/wp-login.php") != null' "$S/apps.json" >/dev/null && pass "harden on Bedrock: WordPress is in /wp/" || fail "harden bedrock: $(saved bed)"
grep -q 'already has this start' <<< "$(sh blog harden)" && pass "harden twice: nothing to add" || fail "harden twice"
sh idle harden >/dev/null; jq -e '[.idle.shield.rate[].path] == ["/login", "/register", "/forgot-password"]' "$S/apps.json" >/dev/null && pass "harden on another app: /login, /register, /forgot-password" || fail "harden idle: $(saved idle)"
sh idle waf off >/dev/null; sh idle waf detect >/dev/null; [[ "$(jq -r '.idle.shield.waf.preset' "$S/apps.json")" == "" ]] && pass "no WordPress exclusions for an app that is not WordPress" || fail "preset idle"
ngt && pass "nginx -t takes the four apps together" || fail "nginx -t four: $(ngt_why)"

echo "--- events, top"
NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ); OLD=$(date -u -d '3 days ago' +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)
{
  echo "{\"time\":\"${OLD}\",\"app\":\"shop\",\"id\":\"a0\",\"action\":\"blocked\",\"ip\":\"198.51.100.9\",\"method\":\"GET\",\"host\":\"shop.test\",\"uri\":\"/old\",\"score\":5,\"rules\":[{\"id\":930100,\"msg\":\"Path Traversal Attack\",\"severity\":\"critical\"}]}"
  echo "{\"time\":\"${NOW}\",\"app\":\"shop\",\"id\":\"a1\",\"action\":\"blocked\",\"ip\":\"198.51.100.7\",\"method\":\"GET\",\"host\":\"shop.test\",\"uri\":\"/?id=1\",\"score\":5,\"rules\":[{\"id\":942100,\"msg\":\"SQL Injection Attack Detected via libinjection\",\"severity\":\"critical\"}]}"
  echo "{\"time\":\"${NOW}\",\"app\":\"shop\",\"id\":\"a2\",\"action\":\"would-block\",\"ip\":\"198.51.100.7\",\"method\":\"POST\",\"host\":\"shop.test\",\"uri\":\"/search\",\"score\":20,\"rules\":[{\"id\":941100,\"msg\":\"XSS Attack Detected via libinjection\",\"severity\":\"critical\"},{\"id\":942100,\"msg\":\"SQL Injection Attack Detected via libinjection\",\"severity\":\"critical\"}]}"
  echo "{\"time\":\"${NOW}\",\"app\":\"shop\",\"id\":\"a3\",\"action\":\"flagged\",\"ip\":\"203.0.113.3\",\"method\":\"GET\",\"host\":\"shop.test\",\"uri\":\"/x?y=1\",\"score\":0,\"rules\":[{\"id\":920350,\"msg\":\"Host header is a numeric IP address\",\"severity\":\"warning\"}]}"
} > "$S/waflog/shop.jsonl"
j=$(shj shop waf events --json); jq -e '(.events | length) == 4 and .events[0].id == "a3" and .events[3].id == "a0"' <<< "$j" >/dev/null && pass "waf events --json: newest first" || fail "events: ${j}"
jq -e '(.events | length) == 2 and all(.events[]; .action == "blocked")' <<< "$(shj shop waf events --action=blocked --json)" >/dev/null && jq -e '(.events | length) == 1' <<< "$(shj shop waf events --limit=1 --json)" >/dev/null && pass "--action= and --limit=" || fail "events filters"
grep -q '942100 SQL Injection' <<< "$(sh shop waf events)" && pass "waf events: time, action, address, request, the rules" || fail "events text"
jq -e '[.events[].id] == ["a2"]' <<< "$(shj shop waf events --path='/search*' --json)" >/dev/null && jq -e '[.events[].id] == ["a3"]' <<< "$(shj shop waf events --path=/x --json)" >/dev/null && grep -q 'the start of an address' <<< "$(sh shop waf events --path='x y')" && pass "waf events --path: only the events of the addresses that start so" || fail "events --path"
j=$(shj shop waf top --json)
jq -e '.range == "24h" and .total == 3 and .blocked == 1 and .would_block == 1 and .flagged == 1 and .rules[0] == {id: 942100, msg: "SQL Injection Attack Detected via libinjection", count: 2}
       and .ips[0] == {ip: "198.51.100.7", count: 2} and ([.paths[].path] | index("/x")) != null and (.hours | length) >= 1' <<< "$j" >/dev/null && pass "waf top --json: counts, rules, addresses, paths without their query, hours — the last 24h only" || fail "top: ${j}"
jq -e '.total == 4' <<< "$(shj shop waf top --range=7d --json)" >/dev/null && pass "--range=7d" || fail "range"
jq -e '.waf.last_24h == {blocked: 1, would_block: 1, flagged: 1} and .waf.mode == "block" and .waf.installed == true and .waf.running == true and .active == true' <<< "$(shj shop --json)" >/dev/null && pass "the app's status counts the last 24h" || fail "status counts: $(shj shop --json | jq -c .waf)"
jq -e '.waf.installed == true and ([.apps[] | select(.waf != "off")] | length) == 4' <<< "$(shj --json)" >/dev/null && pass "the list: the WAF on for four apps" || fail "list on"

echo "--- failure closed, off, the engine gone"
out=$(waf failure closed); grep -q '502' <<< "$out" && [[ "$(cat "$S/waf/failure")" == closed ]] && ! grep -q 'error_page 502 503 504 = @cipi_waf_ok;' "$V" && grep -q 'proxy_pass http://cipi_waf' "$V" \
    && pass "cipi waf failure closed: the apps it protects answer 502 when it does not" || fail "closed: ${out}"
waf failure open >/dev/null; grep -q 'error_page 502 503 504 = @cipi_waf_ok;' "$V" && pass "… and open again" || fail "open"
rc=0; out=$(waf uninstall) || rc=$?; [[ $rc -ne 0 ]] && grep -q 'The WAF is on for:' <<< "$out" && pass "uninstall with apps on it: refused, and which" || fail "uninstall: ${out}"
: > "$S/calls.log"
out=$(sh shop waf off)
grep -q 'kept' <<< "$out" && [[ ! -e "$S/waf/apps/shop.json" ]] && ! grep -q 'cipi_waf' "$V" && grep -q 'cipi_sh_shop_r1' "$V" && [[ "$(jq -c '.shop.shield.waf.exclusions' "$S/apps.json")" == '[{"rule":942100,"path":"/admin/*","param":"content"}]' ]] \
    && pass "waf off: nginx asks no more, the other rules stay, the exclusions are kept" || fail "off: ${out}"
awk '/systemctl reload nginx/ { n = NR } /systemctl reload cipi-waf/ { w = NR } END { exit !(w && n && n < w) }' "$S/calls.log" && pass "nginx stops asking before the daemon forgets the app" || fail "order off: $(cat "$S/calls.log")"
grep -qF 'map "$request_method $uri" $cipi_sh_shop_r1 {' "$V" && pass "without the WAF the rate limit reads the request itself again" || fail "rate back"
# An app whose WAF is on in apps.json on a server without the engine: its vhost has no WAF, and nginx takes it.
sh shop waf detect >/dev/null; rm -f "$S/cipi-waf.conf"
bash -c "$H _create_nginx_vhost shop shop.test 8.5" >/dev/null 2>&1
! grep -q 'cipi_waf' "$V" && grep -q 'cipi_sh_shop_r1' "$V" && pass "the engine is gone, apps.json still says on: the vhost has the other rules and no WAF" || fail "no engine vhost"
grep -q 'engine is not installed' <<< "$(sh shop)" && pass "… and the status says so" || fail "status no engine"
ngt && pass "nginx -t takes it" || fail "nginx -t no engine"
bash -c "$H _waf_nginx_text > \"\$WAF_NGINX_CONF\""
out=$(sh shop off --yes); [[ "$(saved shop)" != '"none"' ]] && jq -e '.shop.shield | .rate == [] and .ip == [] and .block == [] and .waf.mode == "off" and (.waf.exclusions | length) == 1' "$S/apps.json" >/dev/null \
    && ! grep -q 'cipi-shield' "$V" && head -1 "$V" | grep -q '^server {$' && pass "shield off: the vhost is what it was before any of it; the WAF's exclusions wait" || fail "off all: ${out} $(saved shop)"
sh idle off --yes >/dev/null; [[ "$(saved idle)" == '"none"' ]] && pass "an app with nothing left has no shield key" || fail "idle key: $(saved idle)"

echo "--- apply: the whole of it at once"
: > "$S/calls.log"
J='{"rate":[{"path":"/login","rate":"10r/m","method":"post"},{"path":"/api/*","rate":"5r/s","burst":20}],"ip":[{"type":"allow","path":"/admin/*","ips":["203.0.113.7","198.51.100.77/24"],"except":["/admin/ping"]},{"type":"deny","ips":["192.0.2.50"]}],"block":["/xmlrpc.php","/xmlrpc.php"],"bots":{"lists":["scanners","ai"],"custom":["BadBot"]},"waf":{"mode":"detect","paranoia":2,"exclusions":[{"rule":942100,"path":"/admin/*","param":"content"},{"rule":920350}],"skip":["/hooks/*"]}}'
out=$(shj idle apply "$J" --json)
jq -e '.rate == [{path: "/login", rate: "10r/m", method: "POST", burst: 5}, {path: "/api/*", rate: "5r/s", method: "ANY", burst: 20}]
       and .ip == [{type: "allow", path: "/admin/*", ips: ["203.0.113.7", "198.51.100.0/24"], except: ["/admin/ping"]}, {type: "deny", path: "/*", ips: ["192.0.2.50"]}]
       and .block == ["/xmlrpc.php"] and .bots == {lists: ["scanners", "ai"], custom: ["BadBot"]}
       and .waf.mode == "detect" and .waf.paranoia == 2 and .waf.threshold == 5 and .waf.exclusions == [{rule: 942100, path: "/admin/*", param: "content"}, {rule: 920350}] and .waf.skip == ["/hooks/*"]' <<< "$out" >/dev/null \
    && pass "apply: every part, each value written the way its own command writes it, the status back" || fail "apply: ${out}"
[[ "$(grep -c 'systemctl reload nginx' "$S/calls.log")" == 1 ]] && pass "… with one reload of nginx" || fail "apply reloads: $(grep -c 'reload nginx' "$S/calls.log")"
shj idle apply '{"block":[]}' >/dev/null; jq -e '.idle.shield | .block == [] and (.rate | length) == 2 and .waf.mode == "detect"' "$S/apps.json" >/dev/null && pass "a part that is given replaces that part; the others stay" || fail "apply partial: $(saved idle)"
before=$(jq -cS . "$S/apps.json")
for bad in '[]' '{"nope":1}' '{"rate":[{"path":"login","rate":"10r/m"}]}' '{"rate":[{"path":"/a","rate":"fast"}]}' '{"rate":[{"path":"/a","rate":"1r/s","method":"BREW"}]}' '{"rate":[{"path":"/a","rate":"1r/s"},{"path":"/a","rate":"2r/s"}]}' \
           '{"ip":[{"type":"allow","path":"/a","ips":["999.1.1.1"]}]}' '{"ip":[{"type":"maybe","path":"/a","ips":["1.1.1.1"]}]}' '{"ip":[{"type":"allow","path":"/a","ips":[]}]}' '{"block":["/*"]}' '{"block":["x"]}' \
           '{"bots":{"lists":["nope"]}}' '{"bots":{"custom":["a|b"]}}' '{"waf":{"mode":"on"}}' '{"waf":{"paranoia":9}}' '{"waf":{"exclusions":[{"rule":"x"}]}}' '{"waf":{"exclusions":[{"rule":942100,"param":"a;b"}]}}' \
           '{"waf":{"skip":["/*"]}}' '{"waf":{"body_limit":1}}' '{"waf":{"directives":"SecRuleEngine Off"}}' '{"rate":[{"path":"/a\" 1; }","rate":"1r/s"}]}'; do
    rc=0; shj idle apply "$bad" >/dev/null || rc=$?; [[ $rc -ne 0 ]] || fail "apply accepted: ${bad}"
done
[[ "$(jq -cS . "$S/apps.json")" == "$before" ]] && pass "refused, and nothing saved: what is not an object, an unknown part or setting, a value its own command would refuse, a quote in a path" || fail "apply refusals changed something"
grep -q 'Nothing to change' <<< "$(sh idle apply '{"block":[]}')" && pass "apply of what is already there: nothing to change" || fail "apply same"

echo "--- suspended, removed"
sh shop rate add /login 10r/m >/dev/null; sh shop waf detect >/dev/null
jq '.shop.suspended = "true"' "$S/apps.json" > "$S/a.tmp" && mv "$S/a.tmp" "$S/apps.json"
bash -c "$H _create_nginx_vhost shop shop.test 8.5" >/dev/null 2>&1
! grep -q 'cipi_sh_shop\|cipi-shield' "$V" && [[ ! -e "$S/sites/shop.cipi-shield" ]] && ngt && pass "a suspended app: its page only — no rule without its map, nothing left behind" || fail "suspended: $(grep -c cipi_sh "$V")"
jq 'del(.shop.suspended)' "$S/apps.json" > "$S/a.tmp" && mv "$S/a.tmp" "$S/apps.json"
bash -c "$H _create_nginx_vhost shop shop.test 8.5" >/dev/null 2>&1; grep -q 'cipi_sh_shop_waf' "$V" && pass "… and back with the app" || fail "unsuspend"
echo x > "$S/waflog/shop.jsonl"
bash -c "$H shield_remove_app shop"; [[ ! -e "$S/waf/apps/shop.json" && ! -e "$S/waflog/shop.jsonl" ]] && pass "an app removed: its settings and its events go" || fail "remove app"
grep -q 'shield_remove_app "\$app"' "${LIB}/app.sh" && pass "cipi app delete calls it" || fail "delete hook"

echo "--- the command line"
grep -q 'shield)     _maybe_cmd_help shield' "${ROOT}/cipi" && grep -q 'waf)        _maybe_cmd_help shield' "${ROOT}/cipi" && pass "cipi shield, cipi waf" || fail "dispatch"
for c in 'cipi shield <app> harden' 'cipi shield <app> rate add' 'cipi shield <app> ip allow' 'cipi shield <app> block add' 'cipi shield <app> bots block' 'cipi shield <app> waf detect' 'cipi shield <app> waf test' 'cipi waf install' 'cipi waf failure'; do
    grep -qF "_help_cmd \"${c}" "${ROOT}/cipi" || fail "help: ${c}"
done
sed -n '/^_HELP_TOPICS=/,/)/p' "${ROOT}/cipi" | grep -qE '(^|[ (])shield([ )]|$)' || fail "help topic"
pass "cipi help shield names every command"
grep -qE ' shield waf ' "${LIB}/completion.sh" && grep -q 'bots)   sub="ai seo scanners empty"' "${LIB}/completion.sh" && pass "completion" || fail "completion"
SUD="${LIB}/cipi-api-sudoers.sh"
grep -qF '/usr/local/bin/cipi shield *, \' "$SUD" && grep -qF '/usr/local/bin/cipi waf install, \' "$SUD" && grep -qF '/usr/local/bin/cipi waf failure closed, \' "$SUD" && ! grep -q 'cipi waf uninstall\|cipi waf \*' "$SUD" \
    && pass "the panel may: shield, waf status/install/upgrade/restart/failure — not uninstall, and no option of its own to install" || fail "sudoers"

# With a cipi-waf built from lib/waf, an nginx and php: real requests.
if [[ -n "${CIPI_WAF_TEST_BIN:-}" && -x "${CIPI_WAF_TEST_BIN}" && -n "$REAL_NGINX" ]] && command -v php >/dev/null 2>&1 && command -v curl >/dev/null 2>&1; then
    echo "--- real requests: nginx, the engine, an app behind them"
    PORT=$(( 20000 + RANDOM % 20000 )); BPORT=$(( PORT + 1 ))
    printf '%s\n' '<?php $b = file_get_contents("php://input"); header("Content-Type: application/json");' 'echo json_encode(["m" => $_SERVER["REQUEST_METHOD"], "q" => $_SERVER["QUERY_STRING"] ?? "", "len" => strlen($b), "sha" => sha1($b)]);' > "$S/www/echo.php"
    php -S "127.0.0.1:${BPORT}" -t "$S/www" >/dev/null 2>&1 & PIDS+=($!)
    cp "$CIPI_WAF_TEST_BIN" "$S/bin/cipi-waf"
    "$S/bin/cipi-waf" -socket "$S/waf.sock" -config "$S/waf" -log "$S/waflog" >"$S/log/waf.log" 2>&1 & WPID=$!; PIDS+=($WPID)
    live_vhost() { syn "$PORT" "$BPORT"; }
    printf '%s\n' '#!/bin/bash' "echo \"systemctl \$*\" >> '$S/calls.log'" "[[ \"\$1 \$2\" == 'is-active --quiet' ]] && exit 0" "[[ \"\$1 \$2\" == 'reload cipi-waf' ]] && kill -HUP ${WPID}" 'exit 0' > "$S/bin/systemctl"
    echo '{"shop":{"php":"8.5","domain":"shop.test","custom":"true","docroot":"public"}}' > "$S/apps.json"
    cat >> "$S/h.sh" <<EOF
_create_nginx_vhost() { :; }
EOF
    go() { curl -s -o "$S/out" -w '%{http_code}' --max-time 20 -H 'Host: shop.test' "$@"; }
    U="http://127.0.0.1:${PORT}"
    sh shop rate add /login 6r/m --method=POST --burst=2 >/dev/null; sh shop block add /xmlrpc.php >/dev/null; sh shop bots block scanners >/dev/null
    sh shop ip allow '/admin/*' 203.0.113.7 --except=/admin/ping >/dev/null; sh shop waf detect >/dev/null; sh shop waf skip add '/hooks/*' >/dev/null
    sleep 1.5; live_vhost
    if "$REAL_NGINX" -t -c "$S/nginx.conf" >/dev/null 2>&1 && "$REAL_NGINX" -c "$S/nginx.conf"; then
        sleep 0.5
        ATTACK="id=1%27%20OR%20%271%27=%271"
        [[ "$(go "$U/?${ATTACK}")" == 200 ]] && grep -q '"action":"would-block"' "$S/waflog/shop.jsonl" && pass "detect: an injection passes, and is written down as what would be blocked" || fail "live detect"
        sh shop waf block >/dev/null; sleep 1.5; live_vhost; "$REAL_NGINX" -c "$S/nginx.conf" -s reload; sleep 0.5
        [[ "$(go "$U/?${ATTACK}")" == 403 ]] && grep -q 'Request blocked' "$S/out" && pass "block: an injection in the query is a 403" || fail "live sqli: $(cat "$S/out" | head -c 100)"
        [[ "$(go --data 'q=<script>alert(1)</script>' "$U/search")" == 403 ]] && pass "… and one in a form's body" || fail "live body"
        [[ "$(go -H 'Content-Type: application/json' --data '{"c":"<script>alert(1)</script>"}' "$U/api")" == 403 ]] && pass "… and one in JSON" || fail "live json"
        [[ "$(go -H 'X-Cipi-Waf-App: other' "$U/?${ATTACK}")" == 403 ]] && pass "a client cannot name another app to the engine" || fail "live spoof"
        head -c 400000 /dev/urandom > "$S/body.bin"; want=$(sha1sum < "$S/body.bin" | cut -d' ' -f1)
        [[ "$(go -X PUT -H 'Content-Type: application/octet-stream' --data-binary @"$S/body.bin" "$U/upload?a=1&b=2")" == 200 ]] && jq -e --arg s "$want" '.m == "PUT" and .sha == $s and .q == "a=1&b=2" and .len == 400000' "$S/out" >/dev/null \
            && pass "a file sent as it is passes — its bytes are not read as a form — and reaches the app whole: the method, the query, every byte" || fail "live body kept: $(head -c 200 "$S/out")"
        printf 'title=Hello&body=%s' "$(head -c 3000 /dev/urandom | base64 -w0 | tr '+/=' 'abc')" > "$S/form.txt"; want=$(sha1sum < "$S/form.txt" | cut -d' ' -f1)
        [[ "$(go --data-binary @"$S/form.txt" "$U/contact")" == 200 ]] && jq -e --arg s "$want" '.m == "POST" and .sha == $s' "$S/out" >/dev/null && pass "a form that passes is read by the WAF and then by the app, the same bytes" || fail "live form kept: $(head -c 200 "$S/out")"
        [[ "$(go -F 'title=Photo' -F "file=@$S/body.bin;type=image/jpeg" "$U/media")" == 200 ]] && pass "an upload with a binary file passes" || fail "live upload"
        [[ "$(go -F 'title=Photo' -F "file=@$S/form.txt;filename=shell.php;type=image/jpeg" "$U/media")" == 403 ]] && pass "an upload named .php does not" || fail "live upload php"
        [[ "$(go -X DELETE "$U/items/7")" == 200 ]] && jq -e '.m == "DELETE"' "$S/out" >/dev/null && pass "DELETE is DELETE" || fail "live delete"
        [[ "$(go "$U/a%3Fid=1")" == 400 ]] && pass "a ? inside the path: 400" || fail "live %3F"
        [[ "$(go "$U/.cipi-waf/in")" == 404 ]] && pass "the WAF's own location is not a page" || fail "live internal"
        [[ "$(go "$U/hooks/x?${ATTACK}")" == 200 ]] && pass "a skipped path is not asked about" || fail "live skip"
        [[ "$(go "$U/.well-known/acme-challenge/x?${ATTACK}")" == 200 ]] && grep -q acme "$S/out" && pass "ACME is never touched" || fail "live acme"
        [[ "$(go "$U/xmlrpc.php")" == 403 && "$(go -A 'sqlmap/1.7' "$U/")" == 403 && "$(go "$U/admin/users")" == 403 && "$(go "$U/admin/ping")" == 200 ]] && pass "a blocked path, a scanner, an admin area from the wrong address: 403; its exception: 200" || fail "live rules"
        codes=""; for i in 1 2 3 4 5; do codes+="$(go --data 'u=a' "$U/login") "; done
        [[ "$codes" == "200 200 200 429 429 " ]] && pass "6r/m with a burst of 2 on POST /login: three pass, then 429 — counted once, with the WAF on" || fail "live rate: ${codes}"
        [[ "$(go "$U/login")" == 200 ]] && pass "GET /login is not limited" || fail "live rate get"
        out=$(sh shop waf test "/?id=1' OR '1'='1"); grep -q 'Blocked' <<< "$out" && grep -q '942100' <<< "$out" && pass "waf test: the verdict and the rules, without sending the request to the app" || fail "live test: ${out}"
        grep -q 'Passes' <<< "$(sh shop waf test '/search?q=shoes')" && pass "waf test: a search passes" || fail "live test pass"
        sh shop waf exclude add 942100 --param=id >/dev/null; sleep 1.5
        [[ "$(go "$U/?${ATTACK}")" == 200 && "$(go "$U/?q=1%27%20OR%20%271%27=%271")" == 403 ]] && pass "an exclusion for one parameter: that one passes, the others do not" || fail "live exclusion"
        jq -e '.running == true and .coraza != null and .crs != null and .apps.shop.mode == "block" and .apps.shop.blocked >= 4' <<< "$(waf status --json)" >/dev/null && pass "cipi waf status: the versions and what each app's engine did" || fail "live status: $(waf status --json)"
        ! grep -q '\[emerg\]\|\[crit\]\|\[alert\]' "$S/log/error.log" && pass "nothing critical in nginx's log" || fail "nginx log: $(grep '\[emerg\]\|\[crit\]\|\[alert\]' "$S/log/error.log" | head -2)"
        kill "$WPID" 2>/dev/null; sleep 0.5
        [[ "$(go --data 'name=x' "$U/contact")" == 200 ]] && jq -e '.m == "POST" and .len == 6' "$S/out" >/dev/null && pass "the daemon stopped: nginx goes on, the request whole" || fail "live fail open: $(head -c 120 "$S/out")"
    else
        fail "the live nginx did not start: $(ngt_why)"
    fi
else
    echo "  (real requests skipped: build lib/waf and run with CIPI_WAF_TEST_BIN=/path/to/cipi-waf, nginx and php installed)"
fi

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
