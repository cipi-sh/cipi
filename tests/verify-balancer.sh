#!/bin/bash
# Cipi 6.0.0 — Balancer: one name, several servers behind it.
#   cipi balancer create|show|backend|drain|method|health|canary|route|set|ssl|maintenance|stats|check|apply|delete
# A balancer is nginx in front of other servers: a vhost of its own (lb-<name>)
# for HTTP, a stream block for TCP, kept in balancers.json. The method, the
# weights, the backups and the retries are nginx's; the sticky cookie, the
# canary, the routes, the drain and the health checks are written by Cipi.
#
# systemctl, ufw, ss and certbot are stubs; balancer.sh, cipi-balancer.py and
# common.sh are real. With an nginx installed, it is a real one: four backends
# in the same nginx, and every request below goes through the balancer.
# Run from repo root: bash tests/verify-balancer.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
cleanup() { [[ -f "$TMP/s/nginx.pid" ]] && kill "$(cat "$TMP/s/nginx.pid")" 2>/dev/null; rm -rf "${TMP:?}"; }
trap cleanup EXIT
echo "=== Balancer: one name, several servers behind it ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "  (python3 not installed)"; exit 1; }
REAL_NGINX=$(command -v nginx 2>/dev/null || true)
REAL_CURL=$(command -v curl 2>/dev/null || true)
STREAM_SO=""
if [[ -n "$REAL_NGINX" ]]; then
    if "$REAL_NGINX" -V 2>&1 | grep -q -- '--with-stream=dynamic'; then
        for f in /usr/lib/nginx/modules/ngx_stream_module.so /usr/lib64/nginx/modules/ngx_stream_module.so; do [[ -f "$f" ]] && STREAM_SO="$f"; done
    fi
fi
for f in balancer.sh common.sh nginx.sh realip.sh completion.sh cipi-api-sudoers.sh self-update.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"
python3 -m py_compile "${LIB}/cipi-balancer.py" 2>/dev/null && pass "cipi-balancer.py compiles" || fail "cipi-balancer.py"
rm -rf "${LIB}/__pycache__/cipi-balancer"*.pyc 2>/dev/null

echo "--- an entry, checked"
PY="${LIB}/cipi-balancer.py"
val() { python3 -I "$PY" validate "$1" <<< "$2" 2>&1; }
ok() { python3 -I "$PY" validate "$1" <<< "$2" >/dev/null 2>&1; }
B='"backends":[{"address":"10.0.0.11"},{"address":"10.0.0.12"}]'
j=$(val shop "{\"domain\":\"Shop.Example.com\",\"aliases\":[\"www.shop.example.com\",\"shop.example.com\"],$B}")
jq -e '.mode == "http" and .domain == "shop.example.com" and .aliases == ["www.shop.example.com"] and .scheme == "http" and .method == "round-robin" and .force_https == true
       and ([.backends[] | [.id, .port, .weight, .backup, .drain]] == [[1,80,1,false,false],[2,80,1,false,false]]) and .next_id == 3 and .health == null and .canary == null and .routes == []
       and .options.timeout == 60 and .options.body == "64m" and .options.sticky_cookie == "cipi_lb" and .maintenance == false' <<< "$j" >/dev/null \
    && pass "an HTTP balancer: the domain in lower case, its own name out of the aliases, numbers for the backends, port 80, the defaults" || fail "validate http: $j"
jq -e '[.backends[].port] == [443,443]' <<< "$(val shop "{\"domain\":\"shop.example.com\",\"scheme\":\"https\",$B}")" >/dev/null && pass "scheme https: the backends' port is 443" || fail "https port"
j=$(val dbs '{"mode":"tcp","port":3307,"backends":[{"address":"10.0.0.21","port":3306},{"address":"2001:DB8::21","port":3306}],"allow":["10.0.0.7/24","10.0.0.9"]}')
jq -e '.mode == "tcp" and .port == 3307 and .allow == ["10.0.0.0/24","10.0.0.9"] and .backends[1].address == "2001:db8::21" and .options.timeout == 600 and (.options | has("body") | not) and .proxy_protocol == false' <<< "$j" >/dev/null \
    && pass "a TCP balancer: a port, backends with theirs, the addresses it is open to; its own options" || fail "validate tcp: $j"
for bad in \
    'Shop|{"domain":"a.example.com",'"$B"'}|name' \
    'ab|{"domain":"a.example.com",'"$B"'}|name' \
    'shop|{"domain":"not a domain",'"$B"'}|answers a domain' \
    'shop|{"domain":"a.example.com","aliases":["*.example.com"],'"$B"'}|wildcard' \
    'shop|{"domain":"a.example.com","scheme":"ftp",'"$B"'}|scheme' \
    'shop|{"domain":"a.example.com","method":"fastest",'"$B"'}|method is one of' \
    'shop|{"domain":"a.example.com","backends":[]}|needs a backend' \
    'shop|{"domain":"a.example.com","backends":[{"address":"10.0.0.11"},{"address":"10.0.0.11"}]}|twice' \
    'shop|{"domain":"a.example.com","backends":[{"address":"10.0.0.11; evil"}]}|not an address' \
    'shop|{"domain":"a.example.com","backends":[{"address":"10.0.0.11","port":70000}]}|port' \
    'shop|{"domain":"a.example.com","backends":[{"address":"10.0.0.11","weight":0}]}|weight' \
    'shop|{"domain":"a.example.com","backends":[{"address":"10.0.0.11","label":"a b"}]}|label' \
    'shop|{"domain":"a.example.com","backends":[{"address":"10.0.0.11","label":"x"},{"address":"10.0.0.12","label":"x"}]}|called' \
    'shop|{"domain":"a.example.com","backends":[{"address":"10.0.0.11","backup":true}]}|every backend is a backup' \
    'shop|{"domain":"a.example.com","method":"ip-hash","backends":[{"address":"10.0.0.11"},{"address":"10.0.0.12","backup":true}]}|no backup server' \
    'shop|{"domain":"a.example.com","health":{"path":"up"},'"$B"'}|asks a path' \
    'shop|{"domain":"a.example.com","health":{"path":"/up","interval":1},'"$B"'}|interval' \
    'shop|{"domain":"a.example.com","health":{"path":"/up","expect":"ok"},'"$B"'}|expect' \
    'shop|{"domain":"a.example.com","canary":{"backend":9,"percent":10},'"$B"'}|not one of' \
    'shop|{"domain":"a.example.com","canary":{"backend":1,"percent":101},"backends":[{"id":1,"address":"10.0.0.11"},{"id":2,"address":"10.0.0.12"}]}|percent' \
    'shop|{"domain":"a.example.com","canary":{"backend":1,"percent":10},"backends":[{"id":1,"address":"10.0.0.11"}]}|another backend' \
    'shop|{"domain":"a.example.com","routes":[{"path":"admin","backends":[1]}],"backends":[{"id":1,"address":"10.0.0.11"}]}|not a path' \
    'shop|{"domain":"a.example.com","routes":[{"path":"/a;b","backends":[1]}],"backends":[{"id":1,"address":"10.0.0.11"}]}|not a path' \
    'shop|{"domain":"a.example.com","routes":[{"path":"/","backends":[1]}],"backends":[{"id":1,"address":"10.0.0.11"}]}|part of the site' \
    'shop|{"domain":"a.example.com","routes":[{"path":"/admin","backends":[7]}],"backends":[{"id":1,"address":"10.0.0.11"}]}|not there' \
    'shop|{"domain":"a.example.com","options":{"timeout":0},'"$B"'}|timeout' \
    'shop|{"domain":"a.example.com","options":{"body":"lots"},'"$B"'}|size' \
    'shop|{"domain":"a.example.com","options":{"host":"a b"},'"$B"'}|host' \
    'shop|{"domain":"a.example.com","options":{"sticky_cookie":"a;b"},'"$B"'}|cookie' \
    'shop|{"domain":"a.example.com","options":{"nope":1},'"$B"'}|unknown option' \
    'dbs|{"mode":"tcp","port":80,"backends":[{"address":"10.0.0.21","port":3306}]}|port is 1024' \
    'dbs|{"mode":"tcp","port":3307,"backends":[{"address":"10.0.0.21"}]}|names its port' \
    'dbs|{"mode":"tcp","port":3307,"method":"sticky","backends":[{"address":"10.0.0.21","port":3306}]}|method is one of' \
    'dbs|{"mode":"tcp","port":3307,"allow":["everyone"],"backends":[{"address":"10.0.0.21","port":3306}]}|not an address or a network' \
    'dbs|{"mode":"tcp","port":3307,"options":{"body":"1m"},"backends":[{"address":"10.0.0.21","port":3306}]}|forwards TCP' \
    'dbs|{"mode":"tcp","port":3307,"canary":{"backend":1,"percent":5},"backends":[{"address":"10.0.0.21","port":3306},{"address":"10.0.0.22","port":3306}]}|canary is for'; do
    IFS='|' read -r n e want <<< "$bad"
    o=$(val "$n" "$e"); [[ "$o" == *"$want"* ]] || fail "should be refused (${want}): ${e} → ${o}"
    ok "$n" "$e" && fail "taken: ${e}"
done
pass "refused, each with its reason: 34 entries — names, domains, schemes, methods, backends, health, canary, routes, options, TCP"

S="${TMP}/s"
mkdir -p "$S/bin" "$S/cfg" "$S/log" "$S/etc/conf.d" "$S/etc/sites" "$S/etc/enabled" "$S/state" "$S/units" "$S/logrotate" "$S/le" "$S/www" "$S/flags"
cat > "$S/bin/systemctl" <<EOF
#!/bin/bash
echo "systemctl \$*" >> "$S/calls.log"
if [[ "\$1 \$2" == "reload nginx" ]]; then
    [[ -f "$S/reload-fails" ]] && exit 1
    [[ -f "$S/nginx.pid" ]] && { bash "$S/bin/shadow"; kill -HUP "\$(cat "$S/nginx.pid")" 2>/dev/null; sleep 0.45; }
    exit 0
fi
exit 0
EOF
printf '%s\n' '#!/bin/bash' "echo \"ufw \$*\" >> '$S/calls.log'" 'exit 0' > "$S/bin/ufw"
printf '%s\n' '#!/bin/bash' "cat '$S/ss.out' 2>/dev/null" 'exit 0' > "$S/bin/ss"
printf '%s\n' '#!/bin/bash' "echo \"certbot \$*\" >> '$S/calls.log'" "[[ -f '$S/certbot-fails' ]] && exit 1" \
    "d=\$(sed -n 's/.*--cert-name \\([^ ]*\\).*/\\1/p' <<< \"\$*\"); mkdir -p '$S/le/'\"\$d\"; cp '$S/cert.pem' '$S/le/'\"\$d\"/fullchain.pem; cp '$S/key.pem' '$S/le/'\"\$d\"/privkey.pem" 'exit 0' > "$S/bin/certbot"
# A real nginx reads a copy of the folder where 80, 443 and a TCP balancer's
# port are on 127.0.0.1 (a sandbox may have no IPv6, and no right to 80).
cat > "$S/bin/shadow" <<EOF
#!/bin/bash
rm -rf "$S/shadow"; cp -r "$S/etc" "$S/shadow"
sed -i "s#$S/etc/#$S/shadow/#g" "$S/shadow/nginx.conf"
for f in "$S"/shadow/sites/lb-* "$S"/shadow/cipi-stream.d/*.conf; do
    [[ -f "\$f" ]] || continue
    sed -i -E -e '/^    listen \\[::\\]:/d' -e 's/^    listen 80;\$/    listen 127.0.0.1:18080;/' -e 's/^    listen 443 ssl;\$/    listen 127.0.0.1:18444 ssl;/' \\
        -e 's/^    listen ([0-9]+);\$/    listen 127.0.0.1:\\1;/' "\$f"
done
EOF
if [[ -n "$REAL_NGINX" ]]; then
    cat > "$S/bin/nginx" <<EOF
#!/bin/bash
echo "nginx \$*" >> "$S/calls.log"
[[ -f "$S/refuse" ]] && { echo 'nginx: [emerg] refused by the test' >&2; exit 1; }
bash "$S/bin/shadow"
exec "$REAL_NGINX" -e "$S/log/error.log" -c "$S/shadow/nginx.conf" "\$@"
EOF
else
    printf '%s\n' '#!/bin/bash' "echo \"nginx \$*\" >> '$S/calls.log'" "[[ -f '$S/refuse' ]] && { echo 'nginx: [emerg] refused by the test' >&2; exit 1; }" 'exit 0' > "$S/bin/nginx"
    echo "  (no nginx installed: what is written is not given to nginx -t, and no request is sent)"
fi
chmod +x "$S/bin/"*
{
    [[ -n "$STREAM_SO" ]] && echo "load_module ${STREAM_SO};"
    cat <<EOF
user $(id -un);
worker_processes 1;
pid $S/nginx.pid;
error_log $S/log/error.log info;
events { worker_connections 256; }
http {
    access_log off;
    client_body_temp_path $S/t-body; proxy_temp_path $S/t-proxy; fastcgi_temp_path $S/t-f; uwsgi_temp_path $S/t-u; scgi_temp_path $S/t-s;
    include $S/etc/conf.d/*.conf;
    include $S/etc/sites/*;
}
EOF
} > "$S/etc/nginx.conf"
cp "$S/etc/nginx.conf" "$S/nginx.conf.before"
# Four backends: each says its name and what the balancer told it. A file in
# flags/ makes one sick (/up fails) or broken (every request fails).
{
    for i in 1 2 3 4; do
        cat <<EOF
server {
    listen 127.0.0.1:1810${i};
    server_name _;
    default_type text/plain;
    if (-f $S/flags/broken-${i}) { return 503; }
    location = /up { if (-f $S/flags/sick-${i}) { return 500; } return 200 "ok\n"; }
    location / { return 200 "b${i} xff=\$http_x_forwarded_for host=\$host proto=\$http_x_forwarded_proto real=\$http_x_real_ip uri=\$request_uri\n"; }
}
EOF
    done
    printf '%s\n' "server {" "    listen 127.0.0.1:18111 proxy_protocol;" "    server_name _;" "    default_type text/plain;" "    location / { return 200 \"pp=\$proxy_protocol_addr\\n\"; }" "}"
} > "$S/etc/sites/backends"
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$S/key.pem" -out "$S/cert.pem" -days 2 -subj "/CN=shop.test" >/dev/null 2>&1
echo '{"blog":{"php":"8.5","domain":"blog.test","aliases":["www.blog.test"]}}' > "$S/cfg/apps.json"
cat > "$S/h.sh" <<HARNESS
export CIPI_LIB="${LIB}" CIPI_CONFIG="$S/cfg" CIPI_LOG="$S/log" PATH="$S/bin:\$PATH"
export BAL_SITES="$S/etc/sites" BAL_ENABLED="$S/etc/enabled" BAL_STREAM_DIR="$S/etc/cipi-stream.d" BAL_NGINX_MAIN="$S/etc/nginx.conf" BAL_HTTP_CONF="$S/etc/conf.d/cipi-balancer.conf"
export BAL_STATE_DIR="$S/state" BAL_LOG_DIR="$S/lblog" BAL_TIMER="$S/units/cipi-balancer-check.timer" BAL_SERVICE="$S/units/cipi-balancer-check.service" BAL_LOGROTATE="$S/logrotate/cipi-balancers" BAL_LE_LIVE="$S/le"
export CIPI_NGINX_SITES="$S/etc/sites" CIPI_NGINX_SSL_SNIPPET="$S/etc/cipi-ssl.conf" CIPI_NGINX_PP_FILE="$S/etc/cipi-proxy-protocol.port" CIPI_NGINX_HTTP3_CONF="$S/etc/conf.d/cipi-http3.conf" CIPI_NGINX_HTTP2_CONF="$S/etc/conf.d/cipi-http2.conf"
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
source "${LIB}/common.sh" 2>/dev/null
vault_read() { cat "$S/cfg/\$1" 2>/dev/null || echo '{}'; }
vault_write() { cat > "$S/cfg/\$1"; }
log_action() { echo "\$*" >> "$S/actions.log"; }
cipi_notify() { echo "\$1" >> "$S/notified"; }
server_public_ip() { echo 203.0.113.50; }
nginx_wildcard_guard_sync() { :; }
certbot_ensure_reload_hook() { :; }
source "${LIB}/balancer.sh"
# As the cipi binary runs every command.
set -euo pipefail
HARNESS
H="source '$S/h.sh';"
lb() { bash -c "$H balancer_command \"\$@\"" _ "$@" 2>&1 < /dev/null; }
lbj() { bash -c "$H balancer_command \"\$@\"" _ "$@" 2>/dev/null < /dev/null; }
fn() { bash -c "$H \"\$@\"" _ "$@" 2>/dev/null; }
entry() { jq -c --arg n "$1" '.[$n]' "$S/cfg/balancers.json"; }
vh() { cat "$S/etc/sites/lb-$1" 2>/dev/null; }
ngt() { [[ -z "$REAL_NGINX" ]] || "$S/bin/nginx" -t >/dev/null 2>&1; }
LIVE=false
if [[ -n "$REAL_NGINX" && -n "$REAL_CURL" ]]; then
    "$S/bin/nginx" >/dev/null 2>&1; sleep 0.5
    [[ -f "$S/nginx.pid" ]] && LIVE=true || fail "nginx did not start: $(tail -3 "$S/log/error.log")"
fi
# Straight to the test's nginx, whatever proxy the environment has.
RC=("$REAL_CURL" --noproxy '*')
req() { "${RC[@]}" -s --max-time 5 -H "Host: shop.test" "$@"; }
# <n> [curl args…] → "b1=10 b2=10 b3=10": who answered n requests
hits() { local n="$1" i; shift; for ((i = 0; i < n; i++)); do req "$@" "http://127.0.0.1:18080/p${i}" | cut -d' ' -f1; done | sort | uniq -c | awk '{ printf "%s%s=%s", (NR > 1 ? " " : ""), $2, $1 }'; }
live() { [[ "$LIVE" == true ]]; }

echo "--- create"
o=$(lb create); [[ "$o" == *"A balancer's name"* ]] && pass "create with no name: asked" || fail "create empty: $o"
o=$(lb create shop --domain=shop.test); [[ "$o" == *"Which servers are behind it"* ]] && pass "no --backends: asked" || fail "no backends: $o"
o=$(lb create shop --backends=127.0.0.1:18101); [[ "$o" == *"Which domain does it answer"* ]] && pass "no --domain: asked (or --tcp)" || fail "no domain: $o"
o=$(lb create shop --domain=blog.test --backends=127.0.0.1:18101); [[ "$o" == *"already used by app 'blog'"* ]] && pass "an app's domain: refused" || fail "app domain: $o"
o=$(lb create shop --domain=shop.test --aliases=www.blog.test --backends=127.0.0.1:18101); [[ "$o" == *"already used by app 'blog'"* ]] && pass "an app's alias as an alias: refused" || fail "app alias: $o"
o=$(lb create shop --domain=shop.test --backends=127.0.0.1:18101:9); [[ "$o" == *"not an address"* || "$o" == *"host or host:port"* ]] && pass "a backend that is not host:port: refused" || fail "bad backend: $o"
[[ ! -f "$S/cfg/balancers.json" && ! -f "$S/etc/sites/lb-shop" ]] && pass "nothing written by a refused create" || fail "leftover after refused create: $(ls "$S/cfg" "$S/etc/sites" | tr "\n" " ")"
o=$(lb create shop --domain=Shop.test --aliases=www.shop.test --backends=127.0.0.1:18101,127.0.0.1:18102,127.0.0.1:18103)
[[ "$o" == *"Balancer 'shop' is up: http://shop.test → 127.0.0.1:18101, 127.0.0.1:18102, 127.0.0.1:18103"* ]] && pass "create: up, and where it sends" || fail "create: $o"
[[ "$o" == *"cipi balancer ssl shop"* && "$o" == *"cipi nginx real-ip proxy "* && "$o" == *"cipi balancer health shop /up"* ]] && pass "it says what comes next: the certificate, real-ip on the backends, the health checks" || fail "create hints: $o"
v=$(vh shop)
grep -q '^upstream cipi_lb_shop {$' <<< "$v" && [[ "$(grep -c '^    server 127.0.0.1:1810[123] max_fails=3 fail_timeout=10s;$' <<< "$v")" == 3 ]] && grep -q '^    zone cipi_lb_shop 128k;$' <<< "$v" && grep -q '^    keepalive 32;$' <<< "$v" \
    && grep -q '^    server_name shop.test www.shop.test;$' <<< "$v" && grep -q 'proxy_pass http://cipi_lb_shop;' <<< "$v" && grep -q 'location \^~ /.well-known/acme-challenge/' <<< "$v" \
    && pass "its vhost: an upstream with the three, the names, the ACME path, the proxy" || fail "vhost: $v"
[[ -L "$S/etc/enabled/lb-shop" ]] && grep -q 'log_format cipi_balancer' "$S/etc/conf.d/cipi-balancer.conf" && [[ -d "$S/lblog/shop" ]] && pass "enabled, its log's format and its log folder are there" || fail "enabled/log format"
ngt && pass "nginx -t takes it" || fail "nginx -t: $("$S/bin/nginx" -t 2>&1 | tail -2)"
jq -e '.shop.created_at | test("^20")' "$S/cfg/balancers.json" >/dev/null && grep -q 'BALANCER shop: created' "$S/actions.log" && pass "kept in balancers.json, logged" || fail "store"
o=$(lb create shop --domain=other.test --backends=127.0.0.1:18101); [[ "$o" == *"already a balancer 'shop'"* ]] && pass "the same name twice: refused" || fail "dup name: $o"
o=$(lb create two --domain=www.shop.test --backends=127.0.0.1:18101); [[ "$o" == *"already the balancer 'shop'"* ]] && pass "another balancer's name: refused" || fail "dup domain: $o"
o=$(fn bash -c 'domain_is_used_by_other_app shop.test && echo "used by ${DOMAIN_USED_BY_APP}"'); o=$(bash -c "$H domain_is_used_by_other_app shop.test && echo \"used by \${DOMAIN_USED_BY_APP}\"")
[[ "$o" == "used by shop (a balancer)" ]] && pass "an app cannot take a balancer's domain (domain_is_used_by_other_app)" || fail "app side: $o"
if live; then
    [[ "$(hits 30)" == "b1=10 b2=10 b3=10" ]] && pass "30 requests: 10 to each backend" || fail "round robin: $(hits 30)"
    o=$(req -H 'X-Forwarded-For: 198.51.100.9' http://127.0.0.1:18080/x?y=1)
    [[ "$o" == *"xff=198.51.100.9, 127.0.0.1 host=shop.test proto=http real=127.0.0.1 uri=/x?y=1"* ]] && pass "a backend is told the visitor (X-Forwarded-For, X-Real-IP), the name asked, the scheme; the URI is as sent" || fail "headers: $o"
    [[ "$("${RC[@]}" -s -o /dev/null -w '%{http_code}' -H 'Host: other.test' http://127.0.0.1:18080/)" != 000 ]] && pass "nginx answers" || fail "nginx down"
fi

echo "--- backends: weight, backup, drain, remove"
o=$(lb backend shop set 127.0.0.1:18101 --weight=3 --label=web1); [[ "$o" == *"changed"* ]] && jq -e '.backends[0] | .weight == 3 and .label == "web1"' <<< "$(entry shop)" >/dev/null && pass "backend set --weight=3 --label=web1" || fail "set: $o"
o=$(lb backend shop set web1 --weight=3); [[ "$o" == *"Already so"* ]] && pass "the same again: nothing changed" || fail "idempotent: $o"
live && { [[ "$(hits 50)" == "b1=30 b2=10 b3=10" ]] && pass "weight 3: 30 of 50, 10 and 10 to the others" || fail "weight: $(hits 50)"; }
o=$(lb backend shop add 127.0.0.1:18104 --backup --label=spare); [[ "$o" == *"takes traffic"* ]] && grep -q 'server 127.0.0.1:18104 max_fails=3 fail_timeout=10s backup;' <<< "$(vh shop)" && pass "backend add --backup" || fail "add backup: $o"
live && { [[ "$(hits 20)" != *b4* ]] && pass "a backup gets nothing while the others answer" || fail "backup got traffic: $(hits 20)"; }
o=$(lb backend shop add 127.0.0.1:18104); [[ "$o" == *"there twice"* ]] && pass "the same backend twice: refused" || fail "dup backend: $o"
o=$(lb backend shop set nope --weight=2); [[ "$o" == *"No backend 'nope'"* && "$o" == *"#1 web1 127.0.0.1:18101"* ]] && pass "a backend that is not there: the ones that are, listed" || fail "bad ref: $o"
o=$(lb backend shop set 127.0.0.1 --weight=2); [[ "$o" == *"more than one backend"* ]] && pass "an address four backends share: asked for the port" || fail "ambiguous: $o"
lb backend shop set 2 --label=web2 >/dev/null; lb backend shop set '#3' --label=web3 >/dev/null
jq -e '[.backends[].label] == ["web1","web2","web3","spare"]' <<< "$(entry shop)" >/dev/null && pass "a backend by its number (2, #3), its label or its address" || fail "refs: $(entry shop)"
o=$(lb drain shop web2); [[ "$o" == *"no new request"* ]] && grep -q 'server 127.0.0.1:18102 max_fails=3 fail_timeout=10s down;' <<< "$(vh shop)" && pass "drain: written 'down' in nginx" || fail "drain: $o"
live && { h=$(hits 40); [[ "$h" == "b1=30 b3=10" ]] && pass "drained: none of 40 requests reach it" || fail "drain live: $h"; }
jq -e '[.backends[] | select(.label == "web2")][0] | .state == "drained" and .serving == false' <<< "$(lbj show shop --json)" >/dev/null && pass "show --json: state drained, serving false" || fail "drain json"
o=$(lb undrain shop web2); [[ "$o" == *"takes traffic again"* ]] && ! grep -q ' down;' <<< "$(vh shop)" && pass "undrain: back" || fail "undrain: $o"
if live; then
    touch "$S/flags/broken-1" "$S/flags/broken-2" "$S/flags/broken-3"
    [[ "$(hits 6)" == "b4=6" ]] && pass "every backend broken: the backup answers, the visitor sees no error" || fail "backup takeover: $(hits 6)"
    rm -f "$S/flags/"*; sleep 0.2; lb backend shop set web1 --weight=1 >/dev/null
    touch "$S/flags/broken-3"
    c=$(for i in $(seq 12); do req -o /dev/null -w '%{http_code}\n' "http://127.0.0.1:18080/r$i"; done | sort | uniq -c | awk '{ printf "%s=%s ", $2, $1 }')
    [[ "$c" == "200=12 " ]] && pass "one backend answering 503, no health check: its requests are tried on the next one (12 of 12 are 200)" || fail "retry: $c"
    rm -f "$S/flags/"*
else
    lb backend shop set web1 --weight=1 >/dev/null
fi
o=$(lb backend shop remove spare); [[ "$o" == *"is out of 'shop'"* ]] && ! grep -q 18104 <<< "$(vh shop)" && pass "backend remove" || fail "remove: $o"
o=$(lb backend shop add 127.0.0.1:18104 --label=web4); jq -e '.backends[3].id == 5 and .next_id == 6' <<< "$(entry shop)" >/dev/null && pass "a number is never given twice (the removed 4 is not the new one's)" || fail "ids: $(entry shop | jq -c '[.backends[].id]')"
lb backend shop remove web4 >/dev/null

echo "--- methods"
o=$(lb method shop fastest); [[ "$o" == *"method is one of"* ]] && pass "an unknown method: refused" || fail "bad method: $o"
o=$(lb method shop least-conn); grep -q '^    least_conn;$' <<< "$(vh shop)" && ngt && pass "least-conn" || fail "least-conn: $o"
o=$(lb method shop random); grep -q '^    random two least_conn;$' <<< "$(vh shop)" && ngt && pass "random (two, the less busy)" || fail "random: $o"
o=$(lb method shop ip-hash); grep -q '^    ip_hash;$' <<< "$(vh shop)" && ngt && pass "ip-hash" || fail "ip-hash: $o"
live && { h=$(hits 12); [[ "$h" =~ ^b[123]=12$ ]] && pass "ip-hash: one visitor, one backend, 12 of 12" || fail "ip-hash live: $h"; }
o=$(lb backend shop add 127.0.0.1:18104 --backup); [[ "$o" == *"no backup server with 'ip-hash'"* ]] && pass "a backup with ip-hash: refused, as nginx would" || fail "backup+iphash: $o"
o=$(lb method shop uri-hash); grep -q '^    hash \$request_uri consistent;$' <<< "$(vh shop)" && ngt && pass "uri-hash" || fail "uri-hash: $o"
if live; then
    a=$(for i in 1 2 3 4; do req http://127.0.0.1:18080/same | cut -d' ' -f1; done | sort -u | wc -l)
    b=$(for i in $(seq 40); do req "http://127.0.0.1:18080/page-$i" | cut -d' ' -f1; done | sort -u | wc -l)
    [[ "$a" == 1 && "$b" == 3 ]] && pass "uri-hash: one address always on one backend, 40 addresses over the three" || fail "uri-hash live: same=$a spread=$b"
fi
o=$(lb method shop sticky); v=$(vh shop)
grep -q '^split_clients .* \$cipi_lb_shop_pick {$' <<< "$v" && grep -q '^map \$cookie_cipi_lb \$cipi_lb_shop_route {$' <<< "$v" && [[ "$(grep -c '^upstream cipi_lb_shop_b[123] {$' <<< "$v")" == 3 ]] \
    && grep -q 'proxy_pass http://cipi_lb_shop_b\$cipi_lb_shop_route;' <<< "$v" && grep -q 'add_header Set-Cookie \$cipi_lb_shop_setcookie;' <<< "$v" && ngt \
    && pass "sticky: a group for each backend with the others as its backups, a cookie that chooses" || fail "sticky: $o"
if live; then
    hd=$(req -D - -o /dev/null http://127.0.0.1:18080/); ck=$(grep -i '^set-cookie: cipi_lb=' <<< "$hd" | sed 's/^[^=]*=\([0-9]*\).*/\1/' | tr -d '\r')
    [[ "$ck" =~ ^[123]$ ]] && grep -qi 'Max-Age=86400; HttpOnly; SameSite=Lax' <<< "$hd" && pass "a first visit is given the cookie: the backend's number, a day, HttpOnly" || fail "sticky cookie: $hd"
    h=$(hits 15 -H "Cookie: cipi_lb=2"); [[ "$h" == "b2=15" ]] && pass "with the cookie: 15 of 15 on that backend" || fail "sticky live: $h"
    hd=$(req -D - -o /dev/null -H "Cookie: cipi_lb=2" http://127.0.0.1:18080/); ! grep -qi '^set-cookie' <<< "$hd" && pass "and the cookie is not sent again" || fail "cookie resent: $hd"
    n=$(for i in $(seq 60); do req -D - -o /dev/null "http://127.0.0.1:18080/n$i" | grep -i '^set-cookie' | sed 's/^[^=]*=\([0-9]*\).*/\1/'; done | sort -u | wc -l)
    [[ "$n" == 3 ]] && pass "new visitors are spread over the three" || fail "sticky spread: $n"
    touch "$S/flags/broken-2"; h=$(hits 6 -H "Cookie: cipi_lb=2"); rm -f "$S/flags/broken-2"
    [[ "$h" != *b2* && -n "$h" ]] && pass "the visitor's backend breaks: another one answers" || fail "sticky failover: $h"
    lb drain shop web2 >/dev/null
    hd=$(req -D - -H "Cookie: cipi_lb=2" http://127.0.0.1:18080/); nk=$(grep -i '^set-cookie: cipi_lb=' <<< "$hd" | sed 's/^[^=]*=\([0-9]*\).*/\1/' | tr -d '\r')
    [[ "$nk" =~ ^[13]$ ]] && ! grep -q '^b2 ' <<< "$hd" && pass "a drained backend: its visitors are given another one, and its cookie" || fail "sticky drain: $hd"
    lb undrain shop web2 >/dev/null
    h=$(hits 5 -H "Cookie: cipi_lb=99; evil"); [[ -n "$h" && "$h" != *"=0"* ]] && pass "a cookie that names no backend: treated as a first visit" || fail "bad cookie: $h"
fi
o=$(lb set shop sticky_cookie=srv sticky_ttl=0); v=$(vh shop); grep -q '^map \$cookie_srv ' <<< "$v" && grep -q 'default "srv=\$cipi_lb_shop_route; Path=/; HttpOnly; SameSite=Lax";' <<< "$v" && ngt && pass "set sticky_cookie=srv sticky_ttl=0: its name, for the browser's session" || fail "sticky opts: $o"
lb method shop round-robin >/dev/null; lb set shop sticky_cookie=cipi_lb sticky_ttl=86400 >/dev/null

echo "--- canary, routes"
o=$(lb canary shop web3 10); v=$(vh shop)
[[ "$o" == *"10% of the visitors"* ]] && grep -q '^upstream cipi_lb_shop_canary {$' <<< "$v" && grep -q '^    10% 1;$' <<< "$v" && ! sed -n '/^upstream cipi_lb_shop {$/,/^}$/p' <<< "$v" | grep -q 18103 && ngt \
    && pass "canary web3 10: a group of its own, out of the others' group" || fail "canary: $o"
if live; then
    [[ "$(hits 8 -H 'X-Cipi-Canary: always')" == "b3=8" ]] && pass "X-Cipi-Canary: always → the canary, 8 of 8" || fail "canary always: $(hits 8 -H 'X-Cipi-Canary: always')"
    h=$(hits 8 -H 'X-Cipi-Canary: never'); [[ "$h" == "b1=4 b2=4" ]] && pass "X-Cipi-Canary: never → the others" || fail "canary never: $h"
    h1=$(hits 6); h2=$(hits 6); [[ "$h1" == "b3=6" && "$h2" == "b3=6" ]] || [[ "$h1" != *b3* && "$h2" != *b3* ]] && pass "one visitor is always on the same side" || fail "canary stable: $h1 / $h2"
    lb canary shop web3 100 >/dev/null; [[ "$(hits 6)" == "b3=6" ]] && pass "100%: everyone on the canary" || fail "canary 100: $(hits 6)"
    lb canary shop web3 0 >/dev/null; h=$(hits 6); [[ "$h" != *b3* ]] && pass "0%: nobody, unless asked for by the header" || fail "canary 0: $h"
    touch "$S/flags/broken-3"; h=$(hits 4 -H 'X-Cipi-Canary: always'); rm -f "$S/flags/broken-3"; [[ "$h" != *b3* && -n "$h" ]] && pass "the canary breaks: the others answer in its place" || fail "canary failover: $h"
fi
o=$(lb backend shop remove web3); jq -e '.canary == null and (.backends | length) == 2' <<< "$(entry shop)" >/dev/null && pass "the canary's backend removed: the canary ends with it" || fail "canary removed: $o"
lb backend shop add 127.0.0.1:18103 --label=web3 >/dev/null
o=$(lb canary shop off); [[ "$o" == *"Already so"* || "$o" == *"No canary"* ]] && pass "canary off" || fail "canary off: $o"
o=$(lb route shop add '/admin/*' web1); v=$(vh shop)
[[ "$o" == *"/admin/* of 'shop' goes to web1"* ]] && grep -q '^upstream cipi_lb_shop_r1 {$' <<< "$v" && grep -q '^    location \^~ /admin/ {$' <<< "$v" && ngt && pass "route add /admin/* web1" || fail "route: $o"
o=$(lb route shop add /login web2,web3); grep -q '^    location = /login {$' <<< "$(vh shop)" && ngt && pass "route add /login web2,web3: that address alone" || fail "route exact: $o"
if live; then
    h=$(for i in $(seq 9); do req "http://127.0.0.1:18080/admin/p$i" | cut -d' ' -f1; done | sort | uniq -c | awk '{ printf "%s=%s ", $2, $1 }'); [[ "$h" == "b1=9 " ]] && pass "/admin/…: 9 of 9 on web1" || fail "route live: $h"
    h=$(for i in $(seq 8); do req "http://127.0.0.1:18080/login" | cut -d' ' -f1; done | sort | uniq -c | awk '{ printf "%s=%s ", $2, $1 }'); [[ "$h" == "b2=4 b3=4 " ]] && pass "/login: web2 and web3, never web1" || fail "route exact live: $h"
    [[ "$(hits 9)" == "b1=3 b2=3 b3=3" ]] && pass "everything else: all three" || fail "route rest: $(hits 9)"
fi
o=$(lb route shop add '/a;b' web1); [[ "$o" == *"not a path"* ]] && pass "a route that is not a path: refused" || fail "bad route: $o"
o=$(lb route shop remove /nope); [[ "$o" == *"No route /nope"* ]] && pass "remove a route that is not there: said" || fail "route rm missing: $o"
lb route shop remove '/admin/*' >/dev/null; o=$(lb route shop remove /login); [[ "$(jq -c '.routes' <<< "$(entry shop)")" == "[]" ]] && ! grep -q 'cipi_lb_shop_r' <<< "$(vh shop)" && pass "route remove" || fail "route remove: $o"

echo "--- health checks"
o=$(lb health shop); [[ "$o" == *"Which path answers"* ]] && pass "health with no path: asked" || fail "health empty: $o"
o=$(lb health shop /up --interval=5 --fall=2 --rise=2)
[[ "$o" == *"asked /up every 5s: out after 2 failures, back after 2 good answers"* ]] && jq -e '.health == {"path":"/up","expect":"200-399","interval":5,"rise":2,"fall":2,"timeout":3}' <<< "$(entry shop)" >/dev/null && pass "health /up --interval=5 --fall=2 --rise=2" || fail "health: $o"
[[ -f "$S/units/cipi-balancer-check.timer" ]] && grep -q 'ExecStart=/usr/local/bin/cipi balancer check' "$S/units/cipi-balancer-check.service" && grep -q 'systemctl enable --now cipi-balancer-check.timer' "$S/calls.log" && pass "a timer runs the checks" || fail "timer"
if live; then
    jq -e '[.backends[] | .state] == ["up","up","up"] and ([.backends[] | .code] == ["200","200","200"]) and .failsafe == false' <<< "$(lbj show shop --json)" >/dev/null && pass "checked at once: three up, each answered 200" || fail "first check: $(lbj show shop --json | jq -c '[.backends[] | [.state, .code]]')"
    touch "$S/flags/sick-2"
    lb check shop --force >/dev/null; jq -e '.backends[1].state == "up"' <<< "$(lbj show shop --json)" >/dev/null && ! grep -q ' down;' <<< "$(vh shop)" && pass "one failed check of two: still in" || fail "fall 1"
    o=$(lb check shop --force); [[ "$o" == *"shop: DOWN 127.0.0.1:18102 (answered 500)"* ]] && grep -q 'server 127.0.0.1:18102 max_fails=3 fail_timeout=10s down;' <<< "$(vh shop)" && pass "the second: out, written into nginx, said" || fail "fall 2: $o"
    grep -q 'Balancer shop: DOWN 127.0.0.1:18102' "$S/notified" && pass "a notification is sent" || fail "notify down"
    h=$(hits 20); [[ "$h" == "b1=10 b3=10" ]] && pass "no request reaches the one that is out" || fail "down live: $h"
    jq -e '.backends[1] | .state == "down" and .serving == false and .code == "500"' <<< "$(lbj show shop --json)" >/dev/null && jq -e '.balancers[0] | .serving == 2 and .down == 1 and .backends == 3' <<< "$(lbj list --json)" >/dev/null && pass "show and list --json: down, 2 of 3 serving" || fail "down json"
    : > "$S/calls.log"; lb check shop --force >/dev/null; ! grep -q 'reload nginx' "$S/calls.log" && pass "a check that changes nothing does not reload nginx" || fail "reload without change"
    rm -f "$S/flags/sick-2"
    lb check shop --force >/dev/null; grep -q ' down;' <<< "$(vh shop)" && pass "one good answer of two: still out" || fail "rise 1"
    o=$(lb check shop --force); [[ "$o" == *"shop: UP 127.0.0.1:18102"* ]] && ! grep -q ' down;' <<< "$(vh shop)" && grep -q 'Balancer shop: UP' "$S/notified" && pass "the second: back, said, notified" || fail "rise 2: $o"
    [[ "$(hits 9)" == "b1=3 b2=3 b3=3" ]] && pass "and it takes its share again" || fail "up live: $(hits 9)"
    o=$(lb check shop); [[ -z "$o" ]] && pass "a run before the interval is over asks nobody" || fail "interval: $o"
    touch "$S/flags/sick-1" "$S/flags/sick-2" "$S/flags/sick-3"; lb check shop --force >/dev/null; lb check shop --force >/dev/null
    jq -e '.failsafe == true and ([.backends[].state] == ["down","down","down"]) and ([.backends[].serving] == [true,true,true])' <<< "$(lbj show shop --json)" >/dev/null && ! grep -q ' down;' <<< "$(vh shop)" \
        && pass "every backend fails the check: none is taken out (failsafe), and show says so" || fail "failsafe: $(lbj show shop --json | jq -c '{failsafe, b: [.backends[] | [.state, .serving]]}')"
    [[ "$(lb show shop)" == *"every backend fails its check: none is taken out"* ]] && pass "show warns that the check itself may be wrong" || fail "failsafe text"
    [[ "$(hits 6)" == "b1=2 b2=2 b3=2" ]] && pass "and the site is still served" || fail "failsafe live: $(hits 6)"
    rm -f "$S/flags/"*; lb check shop --force >/dev/null; lb check shop --force >/dev/null
    o=$(lb health shop /up --expect=204); lb check shop --force >/dev/null; lb check shop --force >/dev/null
    jq -e '.failsafe == true' <<< "$(lbj show shop --json)" >/dev/null && pass "--expect=204 where the backends answer 200: every check fails (and failsafe holds)" || fail "expect"
fi
o=$(lb health shop off); [[ "$o" == *"are off"* ]] && [[ ! -f "$S/units/cipi-balancer-check.timer" && ! -f "$S/state/shop.json" ]] && ! grep -q ' down;' <<< "$(vh shop)" && pass "health off: the timer and the state are gone" || fail "health off: $o"

echo "--- options, maintenance, the certificate, stats"
o=$(lb set shop); [[ "$o" == *"key=value"* ]] && pass "set with nothing: the options, listed" || fail "set empty: $o"
o=$(lb set shop nope=1); [[ "$o" == *"unknown option 'nope'"* ]] && pass "an unknown option: refused" || fail "set unknown: $o"
o=$(lb set shop timeout=120 body=1m buffering=off expose=on retries=0 websocket=off); v=$(vh shop)
grep -q 'proxy_read_timeout 120s;' <<< "$v" && grep -q 'client_max_body_size 1m;' <<< "$v" && grep -q 'proxy_buffering off;' <<< "$v" && grep -q 'add_header X-Cipi-Upstream \$upstream_addr always;' <<< "$v" \
    && grep -q 'proxy_next_upstream off;' <<< "$v" && grep -q 'proxy_set_header Connection "";' <<< "$v" && ! grep -q 'cipi_lb_shop_conn' <<< "$v" && ngt && pass "set timeout body buffering expose retries websocket: all in the vhost" || fail "set: $o"
live && { hd=$(req -D - -o /dev/null http://127.0.0.1:18080/); grep -qi '^x-cipi-upstream: 127.0.0.1:1810[123]' <<< "$hd" && pass "expose=on: the answer says which backend gave it" || fail "expose: $hd"; }
lb set shop timeout=60 body=64m buffering=on expose=off retries=3 websocket=on >/dev/null
o=$(lb set shop host=origin.shop.test); grep -q 'proxy_set_header Host origin.shop.test;' <<< "$(vh shop)" && pass "set host=…: the backends are asked by that name" || fail "host: $o"
live && { [[ "$(req http://127.0.0.1:18080/)" == *"host=origin.shop.test"* ]] && pass "and that is what they see" || fail "host live"; }
lb set shop host= >/dev/null; grep -q 'proxy_set_header Host \$host;' <<< "$(vh shop)" && pass "set host= (empty): the visitor's own again" || fail "host empty"
o=$(lb maintenance shop on); [[ "$o" == *"answers 503"* ]] && ngt && pass "maintenance on" || fail "maint: $o"
if live; then
    hd=$(req -D - http://127.0.0.1:18080/any); grep -q '^HTTP/1.1 503' <<< "$hd" && grep -qi '^retry-after: 120' <<< "$hd" && grep -q 'Back soon' <<< "$hd" && pass "everyone gets a 503 page with Retry-After; no backend is asked" || fail "maint live: $hd"
    [[ "$(req -o /dev/null -w '%{http_code}' http://127.0.0.1:18080/.well-known/acme-challenge/x)" == 404 ]] && pass "the ACME path is still the server's own" || fail "acme in maintenance"
fi
lb maintenance shop off >/dev/null; live && { [[ "$(hits 3)" == b* ]] && pass "maintenance off: the backends again" || fail "maint off"; }
o=$(lb ssl shop); v=$(vh shop)
[[ "$o" == *"https://shop.test is served by the balancer"* ]] && grep -q 'certbot certonly --nginx -d shop.test -d www.shop.test' "$S/calls.log" && grep -q '^    listen 443 ssl;$' <<< "$v" && grep -q "ssl_certificate $S/le/shop.test/fullchain.pem;" <<< "$v" \
    && grep -q 'return 301 https://\$host\$request_uri;' <<< "$v" && ngt && pass "ssl: a certificate for its names, the vhost on 443, HTTP redirected" || fail "ssl: $o"
if live; then
    [[ "$(req -o /dev/null -w '%{http_code}' http://127.0.0.1:18080/x)" == 301 ]] && pass "http → 301" || fail "redirect live"
    o=$("${RC[@]}" -sk --max-time 5 --resolve shop.test:18444:127.0.0.1 https://shop.test:18444/secure); [[ "$o" == b*"proto=https"* ]] && pass "https: a backend answers, and is told the visitor came over https" || fail "https live: $o"
fi
jq -e '.tls == true and .url == "https://shop.test"' <<< "$(lbj show shop --json)" >/dev/null && pass "show --json: tls, the https url" || fail "tls json"
o=$(lb drain shop web3); grep -q '^    listen 443 ssl;$' <<< "$(vh shop)" && grep -q ' down;' <<< "$(vh shop)" && pass "a change after the certificate keeps HTTPS" || fail "tls kept: $o"
lb undrain shop web3 >/dev/null
o=$(lb ssl shop --force-https=off); v=$(vh shop); grep -q '^    listen 80;$' <<< "$v" && grep -q '^    listen 443 ssl;$' <<< "$v" && ! grep -q 'return 301' <<< "$v" && ngt && pass "ssl --force-https=off: HTTP answered next to HTTPS" || fail "force off: $o"
if live; then
    for i in $(seq 12); do req -o /dev/null "http://127.0.0.1:18080/s$i"; done
    j=$(lbj stats shop --json)
    jq -e '.requests >= 12 and (.backends | length) >= 3 and ([.backends[] | select(.address | test("^127.0.0.1:1810[1-4]$"))] | length >= 3 and all(.requests >= 1 and .s2xx >= 1)) and ((.backends | map(.share) | add) > 99)' <<< "$j" >/dev/null \
        && pass "stats --json: from its own log — requests, share, statuses and time for each backend" || fail "stats: $j"
    [[ "$(lb stats shop)" == *"BACKEND"*"127.0.0.1:1810"* ]] && pass "stats: a table" || fail "stats text"
fi
touch "$S/certbot-fails"; lb domain shop store.test >/dev/null; o=$(lb ssl shop); rm -f "$S/certbot-fails"
[[ "$o" == *"No certificate"* ]] && ! grep -q '443' <<< "$(vh shop)" && pass "certbot fails on a new domain: said, and the balancer answers over HTTP" || fail "certbot fail: $o"
o=$(lb domain shop blog.test); [[ "$o" == *"already used by app 'blog'"* ]] && pass "domain: an app's is refused" || fail "domain app: $o"
o=$(lb domain shop shop.test --aliases=www.shop.test); [[ "$(entry shop | jq -r '.domain')" == shop.test ]] && grep -q '^    listen 443 ssl;$' <<< "$(vh shop)" && pass "domain back: its certificate is found again" || fail "domain back: $o"

echo "--- the panel: apply"
o=$(lb apply shop 'nope'); [[ "$o" == *"an object"* ]] && pass "apply with no JSON: refused" || fail "apply junk: $o"
o=$(lb apply shop '{"domain":"x.test"}'); [[ "$o" == *"Not a part of a balancer: domain"* ]] && pass "apply with a part it does not take: named" || fail "apply part: $o"
j=$(lbj apply shop '{"method":"least-conn","backends":[{"address":"127.0.0.1","port":18101,"label":"web1","weight":2},{"address":"127.0.0.1","port":18102,"label":"web2"},{"address":"127.0.0.1","port":18104,"label":"new"}],"canary":{"backend":"new","percent":20},"routes":[{"path":"/api/*","backends":["web1",2]}],"options":{"timeout":90},"health":{"path":"/up"}}' --json)
jq -e '.changed == true and .method == "least-conn" and ([.backends[] | [.id, .label, .weight]] == [[1,"web1",2],[2,"web2",1],[7,"new",1]]) and .canary == {"backend":7,"percent":20} and .routes == [{"path":"/api/*","backends":[1,2]}] and .options.timeout == 90 and .health.path == "/up" and .options.body == "64m"' <<< "$j" >/dev/null \
    && pass "apply --json: the backends of before keep their numbers, a new one gets the next; canary and routes by label or number; the rest untouched" || fail "apply: $(jq -c '{changed, method, b: [.backends[] | [.id, .label, .weight]], canary, routes}' <<< "$j")"
ngt && pass "nginx -t takes it" || fail "nginx -t after apply"
j=$(lbj apply shop '{"method":"least-conn"}' --json); jq -e '.changed == false' <<< "$j" >/dev/null && pass "apply of what is already so: changed false" || fail "apply same"
before=$(vh shop); eb=$(entry shop)
o=$(lb apply shop '{"canary":{"backend":"ghost","percent":5}}'); [[ "$o" == *"No backend 'ghost'"* && "$(vh shop)" == "$before" && "$(entry shop)" == "$eb" ]] && pass "apply naming a backend that is not there: nothing changed" || fail "apply ghost: $o"
o=$(lb apply shop '{"health":null,"canary":null,"routes":[],"method":"round-robin","backends":[{"address":"127.0.0.1","port":18101,"label":"web1"},{"address":"127.0.0.1","port":18102,"label":"web2"},{"address":"127.0.0.1","port":18103,"label":"web3"}]}')
jq -e '.health == null and .canary == null and (.backends | length) == 3' <<< "$(entry shop)" >/dev/null && pass "apply with null: health and canary off" || fail "apply null: $o"

echo "--- refused by nginx: everything as it was"
before=$(vh shop); eb=$(entry shop); : > "$S/calls.log"
cat "$S/bin/nginx" > "$S/bin/nginx.real"
printf '%s\n' '#!/bin/bash' "n=\$(cat '$S/ngx.count' 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n > '$S/ngx.count'" "[[ \"\$n\" == 2 ]] && { echo 'nginx: [emerg] refused by the test' >&2; exit 1; }" "exec bash '$S/bin/nginx.real' \"\$@\"" > "$S/bin/nginx"
rm -f "$S/ngx.count"; o=$(lb method shop least-conn)
[[ "$o" == *"nginx refused the configuration — nothing changed"* && "$(vh shop)" == "$before" && "$(entry shop)" == "$eb" ]] && ! grep -q 'reload nginx' "$S/calls.log" && pass "a change nginx refuses: the vhost and balancers.json are as they were, no reload" || fail "rollback: $o"
rm -f "$S/ngx.count"; o=$(lb create two --domain=two.test --backends=127.0.0.1:18101)
[[ "$o" == *"nothing changed"* && ! -f "$S/etc/sites/lb-two" && ! -L "$S/etc/enabled/lb-two" ]] && jq -e 'has("two") | not' "$S/cfg/balancers.json" >/dev/null && pass "a create nginx refuses leaves nothing" || fail "create rollback: $o"
cat "$S/bin/nginx.real" > "$S/bin/nginx"; rm -f "$S/bin/nginx.real" "$S/ngx.count"
touch "$S/refuse"; o=$(lb method shop least-conn); rm -f "$S/refuse"; [[ "$o" == *"already invalid"* && "$(vh shop)" == "$before" ]] && pass "nginx already broken: nothing touched" || fail "broken: $o"
touch "$S/reload-fails"; o=$(lb method shop least-conn); rm -f "$S/reload-fails"
[[ "$o" == *"reload nginx failed"* && "$(vh shop)" == "$before" && "$(entry shop)" == "$eb" ]] && pass "a reload that fails: back as it was, the store too" || fail "reload fail: $o"

echo "--- a balancer of TCP"
o=$(lb create dbs --tcp --backends=127.0.0.1:18101); [[ "$o" == *"Which port does it listen on"* ]] && pass "--tcp with no --port: asked" || fail "tcp no port: $o"
o=$(lb create dbs --tcp --port=18306 --domain=db.test --backends=127.0.0.1:18101); [[ "$o" == *"forwards a port, not a domain"* ]] && pass "--tcp with --domain: one or the other" || fail "tcp domain: $o"
echo 'LISTEN 0 511 0.0.0.0:18306 0.0.0.0:*' > "$S/ss.out"
o=$(lb create dbs --tcp --port=18306 --backends=127.0.0.1:18101); [[ "$o" == *"Port 18306 is taken"* ]] && pass "a port something holds: refused" || fail "tcp taken: $o"
: > "$S/ss.out"; : > "$S/calls.log"
if [[ -z "$REAL_NGINX" || -n "$STREAM_SO" ]] || "$REAL_NGINX" -V 2>&1 | grep -q -- '--with-stream '; then
    o=$(lb create dbs --tcp --port=18306 --backends=127.0.0.1:18101,127.0.0.1:18102 --method=least-conn)
    f="$S/etc/cipi-stream.d/lb-dbs.conf"
    [[ "$o" == *"Balancer 'dbs' is up: port 18306"* && -f "$f" ]] && grep -q '^upstream cipi_lbs_dbs {$' "$f" && grep -q '^    least_conn;$' "$f" && grep -q '^    listen 18306;$' "$f" && grep -q '^    proxy_pass cipi_lbs_dbs;$' "$f" && grep -q '^    proxy_timeout 600s;$' "$f" \
        && pass "create --tcp --port: a stream block of its own" || fail "tcp create: $o"
    grep -q '^# cipi-balancer-stream$' "$S/etc/nginx.conf" && grep -q "include $S/etc/cipi-stream.d/\*.conf;" "$S/etc/nginx.conf" && pass "nginx.conf gets a stream block, once, marked as Cipi's" || fail "stream block"
    grep -q 'ufw allow 18306/tcp comment cipi-balancer' "$S/calls.log" && pass "the firewall opens the port" || fail "tcp ufw: $(grep ufw "$S/calls.log")"
    ngt && pass "nginx -t takes it" || fail "nginx -t tcp: $("$S/bin/nginx" -t 2>&1 | tail -2)"
    if live; then
        h=$(for i in $(seq 8); do "${RC[@]}" -s --max-time 5 http://127.0.0.1:18306/ | cut -d' ' -f1; done | sort | uniq -c | awk '{ printf "%s=%s ", $2, $1 }')
        [[ "$h" == "b1=4 b2=4 " ]] && pass "8 connections to the port: 4 to each backend" || fail "tcp live: $h"
    fi
    o=$(lb create dbt --tcp --port=18306 --backends=127.0.0.1:18101); [[ "$o" == *"Port 18306 is the balancer 'dbs''s"* ]] && pass "another balancer's port: refused" || fail "tcp dup port: $o"
    o=$(lb canary dbs 1 10); [[ "$o" == *"canary is for a balancer of HTTP"* ]] && pass "a canary on TCP: refused" || fail "tcp canary: $o"
    o=$(lb ssl dbs); [[ "$o" == *"forwards TCP as it is"* ]] && pass "ssl on TCP: the backends hold whatever TLS there is" || fail "tcp ssl: $o"
    o=$(lb stats dbs); [[ "$o" == *"no request log"* ]] && pass "stats on TCP: there is no request log" || fail "tcp stats: $o"
    o=$(lb drain dbs 127.0.0.1:18102); grep -q 'server 127.0.0.1:18102 max_fails=3 fail_timeout=10s down;' "$f" && pass "drain works the same" || fail "tcp drain: $o"
    live && { h=$(for i in 1 2 3 4; do "${RC[@]}" -s --max-time 5 http://127.0.0.1:18306/ | cut -d' ' -f1; done | sort -u | tr '\n' ' '); [[ "$h" == "b1 " ]] && pass "and its connections go to the other" || fail "tcp drain live: $h"; }
    lb undrain dbs 127.0.0.1:18102 >/dev/null
    o=$(lb health dbs on --interval=5 --fall=1); jq -e '.health.path == "" and .health.fall == 1' <<< "$(entry dbs)" >/dev/null && pass "health on: a connection, not a path" || fail "tcp health: $o"
    if live; then
        jq -e '[.backends[].state] == ["up","up"] and .backends[0].code == "open"' <<< "$(lbj show dbs --json)" >/dev/null && pass "both ports open: up" || fail "tcp check: $(lbj show dbs --json | jq -c '[.backends[] | [.state, .code]]')"
        lb backend dbs add 127.0.0.1:18199 >/dev/null; o=$(lb check dbs --force)
        [[ "$o" == *"dbs: DOWN 127.0.0.1:18199 (answered closed)"* ]] && grep -q 'server 127.0.0.1:18199 max_fails=3 fail_timeout=10s down;' "$f" && pass "a port nobody listens on: out at the first check (--fall=1)" || fail "tcp down: $o"
        lb backend dbs remove 127.0.0.1:18199 >/dev/null
    fi
    lb health dbs off >/dev/null
    # The PROXY protocol towards the backends, and who may connect.
    o=$(lb apply dbs '{"proxy_protocol":true,"backends":[{"address":"127.0.0.1","port":18111}]}'); grep -q '^    proxy_protocol on;$' "$f" && ngt && pass "apply proxy_protocol: on" || fail "tcp pp: $o"
    [[ "$(lb show dbs)" == *"hands the visitor over with the PROXY protocol"* ]] && jq -e '.trust_command | test("^cipi nginx real-ip proxy-protocol ")' <<< "$(lbj show dbs --json)" >/dev/null && pass "show says what to run on the backends: cipi nginx real-ip proxy-protocol …" || fail "tcp pp hint"
    live && { o=$("${RC[@]}" -s --max-time 5 http://127.0.0.1:18306/); [[ "$o" == "pp=127.0.0.1" ]] && pass "a backend that expects the PROXY protocol is handed the visitor's address" || fail "tcp pp live: $o"; }
    o=$(lb apply dbs '{"allow":["10.9.9.9"]}'); grep -q '^    allow 10.9.9.9;$' "$f" && grep -q '^    deny all;$' "$f" && ngt && pass "apply allow: those addresses, and nobody else" || fail "tcp allow: $o"
    live && { o=$("${RC[@]}" -s --max-time 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:18306/ || true); [[ "$o" == 000* ]] && pass "from an address that is not allowed: the connection is closed" || fail "tcp allow live: $o"; }
    : > "$S/calls.log"
    o=$(lb delete dbs); [[ "$o" == *"--yes to confirm"* && -f "$f" ]] && pass "delete with nobody to ask: --yes" || fail "delete no yes: $o"
    o=$(lb delete dbs --yes)
    [[ "$o" == *"Balancer 'dbs' deleted"* && ! -f "$f" ]] && ! grep -q 'cipi-balancer-stream' "$S/etc/nginx.conf" && grep -q 'ufw delete allow 18306/tcp' "$S/calls.log" && ngt \
        && pass "delete: its file, the stream block of nginx.conf (it was the last) and the firewall's rule are gone" || fail "tcp delete: $o"
    cmp -s "$S/etc/nginx.conf" "$S/nginx.conf.before" && pass "nginx.conf is back byte for byte" || fail "nginx.conf differs: $(diff "$S/etc/nginx.conf" "$S/nginx.conf.before" | head -5)"
    printf '%s\n' 'stream {' '}' >> "$S/etc/nginx.conf"
    o=$(lb create dbs --tcp --port=18306 --backends=127.0.0.1:18101); [[ "$o" == *"already has a stream block that Cipi did not write"* && ! -f "$f" ]] && pass "a stream block written by hand: said what to add, nothing changed" || fail "foreign stream: $o"
    cp "$S/nginx.conf.before" "$S/etc/nginx.conf"
else
    echo "  (this nginx has no stream module: TCP balancers are not written here)"
fi

echo "--- list, show, delete"
j=$(lbj list --json); jq -e '(.balancers | length) == 1 and (.balancers[0] | .name == "shop" and .mode == "http" and .url == "https://shop.test" and .backends == 3 and .serving == 3 and .health == false and .tls == true)' <<< "$j" >/dev/null && pass "list --json" || fail "list: $j"
o=$(lb list); [[ "$o" == *"NAME"*"shop"*"https://shop.test"*"round-robin"*"3/3"* ]] && pass "list: a table" || fail "list text: $o"
o=$(lb show shop); [[ "$o" == *"Balancer shop"*"https://shop.test"*"web1"*"127.0.0.1:18101"*"cipi nginx real-ip proxy "* ]] && pass "show: what it answers, its backends, what to run on them" || fail "show: $o"
jq -e '.name == "shop" and (.trust_command | test("^cipi nginx real-ip proxy ")) and (.backends | all(has("state") and has("serving") and has("id")))' <<< "$(lbj show shop --json)" >/dev/null && pass "show --json: the entry, each backend's state, the command for the backends" || fail "show json"
o=$(lb show nope); [[ "$o" == *"There is no balancer 'nope'"* ]] && pass "a balancer that is not there: said" || fail "show missing: $o"
echo 1 > "$S/etc/cipi-proxy-protocol.port"; echo 18447 > "$S/etc/cipi-proxy-protocol.port"
lb drain shop web3 >/dev/null; grep -q '^    listen 18447 ssl proxy_protocol;$' <<< "$(vh shop)" && pass "with the PROXY protocol's port on (cipi nginx real-ip proxy-protocol), a balancer's vhost answers there too" || fail "pp on balancer"
rm -f "$S/etc/cipi-proxy-protocol.port"; lb undrain shop web3 >/dev/null
[[ "$(bash -c "$H source '${LIB}/nginx.sh'; _nginx_app_vhosts")" == *"$S/etc/sites/lb-shop"* ]] && pass "HTTP/3 and the PROXY protocol's port count a balancer's vhost among Cipi's" || fail "_nginx_app_vhosts"
o=$(lb delete shop --yes)
[[ "$o" == *"deleted"* && ! -f "$S/etc/sites/lb-shop" && ! -L "$S/etc/enabled/lb-shop" && ! -f "$S/etc/conf.d/cipi-balancer.conf" ]] && [[ "$(cat "$S/cfg/balancers.json")" == "{}" ]] && ngt && pass "delete: vhost, link, the log's format (it was the last one) — gone; nginx is well" || fail "delete: $o"
o=$(lb list); [[ "$o" == *"No balancer on this server"* ]] && pass "list with none: says how to make one" || fail "list empty: $o"
if live; then
    ! grep -qE '\[(emerg|alert|crit)\]' "$S/log/error.log" && pass "nothing critical in nginx's log" || fail "nginx log: $(grep -E '\[(emerg|alert|crit)\]' "$S/log/error.log" | head -2)"
fi

echo "--- the command, the panel, the help"
grep -q 'balancer|balancers|lb) _maybe_cmd_help balancer' "${ROOT}/cipi" && pass "cipi balancer is a command (balancers, lb)" || fail "dispatcher"
grep -q '/usr/local/bin/cipi balancer, ' "${LIB}/cipi-api-sudoers.sh" && grep -q '/usr/local/bin/cipi balancer \*, ' "${LIB}/cipi-api-sudoers.sh" && pass "the panel may run it" || fail "sudoers"
grep -q 'shield balancer encryption scan' "${ROOT}/cipi" && grep -q '_help_cmd "cipi balancer create <name> --tcp' "${ROOT}/cipi" && grep -q '_help_cmd "cipi balancer canary' "${ROOT}/cipi" && pass "cipi help balancer" || fail "help"
grep -q 'balancer)' "${LIB}/completion.sh" && grep -q 'sub="round-robin least-conn ip-hash uri-hash random sticky"' "${LIB}/completion.sh" && pass "completion" || fail "completion"
grep -q 'cipi-serverless.py cipi-lambda-proxy.py cipi-balancer.py' "${LIB}/self-update.sh" && grep -q 'cipi-serverless.py cipi-lambda-proxy.py cipi-balancer.py' "${ROOT}/setup.sh" && pass "cipi-balancer.py is installed with the other helpers" || fail "helper not installed"

echo ""
echo "Result: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
