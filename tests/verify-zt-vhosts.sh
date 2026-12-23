#!/bin/bash
# What nginx answers to the Cloudflare tunnel (cipi zt), from 6.1.0.
#  cloudflared asks http://127.0.0.1:80 for what a visitor asked Cloudflare
#  over HTTPS. The vhost of the panel and of the API, once they had a
#  certificate (certbot --redirect), and that of an app with one, answered
#  with a redirect to the same https:// address: a loop.
#   - hostname add writes the vhost again; hostname remove, disable and
#     replica leave put the redirect back, with the certificate it had;
#   - PHP is told the page came over HTTPS; who comes over http:// is still
#     sent to HTTPS;
#   - everything on the tunnel sees who the visitor is, not 127.0.0.1, and
#     what is not on it does not believe a process that claims an address;
#   - `cipi gui ssl`, `cipi api ssl` and a certificate of your own on a panel
#     that is on the tunnel; `cipi api move` and `remove` refuse, like the panel's;
#   - `lock http` looks at the API too before it closes 80/443 to everyone;
#   - warming asks an app on the tunnel where its visitors come in;
#   - migration 6.1.0.
# With an nginx installed, the vhosts are loaded by a real one, in front of a
# small FastCGI server that says what PHP is told. Every library is the real
# one, with /etc/nginx/ and /etc/letsencrypt/ moved under the temp directory;
# curl answers as the Cloudflare API does. No root, no network.
# Run from repo root: bash tests/verify-zt-vhosts.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
FCGI_PID=""
cleanup() {
    [[ -n "$FCGI_PID" ]] && kill "$FCGI_PID" 2>/dev/null
    [[ -s "$TMP/nginx.pid" ]] && kill "$(cat "$TMP/nginx.pid")" 2>/dev/null
    sleep 0.2; rm -rf "${TMP:?}"
}
trap cleanup EXIT
echo "=== What nginx answers to the Cloudflare tunnel ==="
for c in jq openssl python3; do command -v "$c" >/dev/null 2>&1 || { echo "  ($c not installed)"; exit 1; }; done
for f in zt common gui api custom-cert cache migrations/6.1.0; do bash -n "${ROOT}/lib/${f}.sh" && pass "${f}.sh parses" || fail "${f}.sh parse"; done

# ── the server ───────────────────────────────────────────────────
N="$TMP/nginx"; SITES="$N/sites-available"; CFG="$TMP/cfg"; L="$TMP/lib"; B="$TMP/bin"; LE="$TMP/letsencrypt"
mkdir -p "$SITES" "$N/sites-enabled" "$N/snippets" "$N/conf.d" "$N/live" "$CFG" "$TMP/log/shop" "$TMP/log/bare" "$B" "$TMP/cf" "$TMP/ips" "$TMP/www/public" "$LE/live"
cp -R "${ROOT}/lib" "$L"
# Also what `disable` and `leave` delete: this machine may have a cloudflared of its own.
grep -rlE '/etc/(nginx/|letsencrypt|systemd/|apt/)|/var/log/(nginx/|cipi-apps)' "$L" --include='*.sh' | while read -r f; do
    sed -i "s#/etc/nginx/#$N/#g; s#/etc/letsencrypt#$LE#g; s#/etc/systemd/#$TMP/systemd/#g; s#/etc/apt/#$TMP/apt/#g; s#/var/log/nginx/#$TMP/log/#g; s#/var/log/cipi-apps#$TMP/log#g" "$f"
done
openssl req -x509 -newkey rsa:2048 -nodes -days 90 -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -subj /CN=example.com \
    -addext 'subjectAltName=DNS:panel.example.com,DNS:api.example.com,DNS:shop.example.com' 2>/dev/null
for d in panel api shop; do mkdir -p "$LE/live/$d.example.com"; cp "$TMP/cert.pem" "$LE/live/$d.example.com/fullchain.pem"; cp "$TMP/key.pem" "$LE/live/$d.example.com/privkey.pem"; done
cat > "$B/curl" <<'E'
#!/bin/bash
m=GET; u=""; while [[ $# -gt 0 ]]; do case "$1" in -X) m="$2"; shift ;; http*) u="$1" ;; esac; shift; done
echo "$m ${u#*client/v4}" >> "$STATE/cf.log"
case "$m ${u#*client/v4}" in
    "GET /zones?name=example.com") echo '{"success":true,"result":[{"id":"z1"}]}' ;;
    "POST /zones/z1/dns_records")  echo '{"success":true,"result":{"id":"r1"}}' ;;
    GET*)                          echo '{"success":true,"result":[]}' ;;
    *)                             echo '{"success":true,"result":{"id":"x1"}}' ;;
esac
E
printf '#!/bin/bash\necho "systemctl $*" >> "$STATE/systemctl.log"\nexit 0\n' > "$B/systemctl"
printf '#!/bin/bash\n[[ -f "$STATE/nginx-refuses" ]] && { echo "nginx: [emerg] refused" >&2; exit 1; }\nexit 0\n' > "$B/nginx"
printf '#!/bin/bash\n[[ "$1" == status ]] && exit 0\necho "ufw $*" >> "$STATE/ufw.log"\n' > "$B/ufw"
# certbot --nginx --redirect, as it leaves a vhost: its certificate in the
# server block, and a second block on :80 that sends everybody to HTTPS.
cat > "$B/certbot" <<'E'
#!/bin/bash
d=""; while [[ $# -gt 0 ]]; do [[ "$1" == -d ]] && d="$2"; shift; done
f=$(grep -l "server_name $d;" "$SITES"/*); live="$LE/live/$d"
grep -q 'managed by Certbot' "$f" && exit 0
python3 - "$f" "$d" "$live" <<'P'
import re, sys
f, d, live = sys.argv[1:]
s = re.sub(r'^    listen (\[::\]:)?80;\n', '', open(f).read(), flags=re.M)
if 'ssl_certificate ' in s:
    s = re.sub(r'ssl_certificate [^;]*;', 'ssl_certificate %s/fullchain.pem; # managed by Certbot' % live, s)
    s = re.sub(r'ssl_certificate_key [^;]*;', 'ssl_certificate_key %s/privkey.pem; # managed by Certbot' % live, s)
else:
    s = s.rstrip()[:-1] + ('\n    listen 443 ssl; # managed by Certbot\n    ssl_certificate %s/fullchain.pem; # managed by Certbot\n'
                           '    ssl_certificate_key %s/privkey.pem; # managed by Certbot\n}\n' % (live, live))
s += ('server {\n    if ($host = %s) {\n        return 301 https://$host$request_uri;\n    } # managed by Certbot\n\n'
      '    listen 80;\n    server_name %s;\n    return 404; # managed by Certbot\n}\n' % (d, d))
open(f, 'w').write(s)
P
E
chmod +x "$B"/*
cat > "$TMP/h.sh" <<E
export STATE='$TMP' SITES='$SITES' LE='$LE' PATH='$B':"\$PATH"
export CIPI_LIB='$L' CIPI_CONFIG='$CFG' CIPI_LOG='$TMP/log' CIPI_CUSTOM_CERT_DIR='$TMP/custom' CUSTOM_CERT_TMP='$TMP/run'
export ZT_TOKEN_FILE='$CFG/zt.token' ZT_CF_DIR='$TMP/cf' ZT_CF_CONF='$TMP/cf/config.yml' ZT_IPS_DIR='$TMP/ips' ZT_REALIP='$N/conf.d/realip.conf'
export ZT_F2B='$TMP/f2b' ZT_CRON='$TMP/zt.cron' ZT_CS_WL='$TMP/none/cs' NGINX_REALIP_CRON='$TMP/realip.cron'
export CIPI_GUI_ROOT='$TMP/www' CIPI_API_ROOT='$TMP/www' CIPI_BIN=/bin/true SUDO_USER=
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
source '$L/common.sh' 2>/dev/null
vault_read() { cat '$CFG/'"\$1" 2>/dev/null || echo '{}'; }
vault_write() { cat > '$CFG/'"\$1".w && mv -f '$CFG/'"\$1".w '$CFG/'"\$1"; }
app_exists() { vault_read apps.json | jq -e --arg a "\$1" 'has(\$a)' >/dev/null 2>&1; }
app_get() { vault_read apps.json | jq -r --arg a "\$1" --arg k "\$2" '.[\$a][\$k] // empty'; }
log_action() { :; }; log_event() { :; }; cipi_notify() { :; }; ensure_apps_json_api_access() { :; }
app_log_dir_ensure() { :; }; app_log_links_default() { :; }; nginx_wildcard_guard_sync() { :; }
dns_resolve_ips() { echo 203.0.113.9; }; server_public_ip() { echo 203.0.113.9; }; certbot_ca_args() { :; }; certbot_ca_label() { echo "Let's Encrypt"; }
apt-get() { :; }
E
Z() { bash -c "source '$TMP/h.sh'; source '$L/zt.sh'; set -euo pipefail; $1" Z "${@:2}" 2>&1 < /dev/null; }
P() { bash -c "source '$TMP/h.sh'; source '$L/custom-cert.sh'; source '$L/api.sh'; source '$L/gui.sh'; set -euo pipefail; $1" P "${@:2}" 2>&1 < /dev/null; }
plain() { sed 's/\x1b\[[0-9;]*m//g'; }
state() { jq "$1" "$CFG/zt.json" > "$CFG/zt.new" && mv -f "$CFG/zt.new" "$CFG/zt.json"; }
sums() { cat "$SITES"/* | sha256sum; }
fresh() {   # the server as 6.0.5 leaves it: a certificate each, nothing on the tunnel
    rm -rf "${TMP:?}/custom"
    rm -f "${TMP:?}/nginx-refuses" "${SITES:?}/cipi-gui" "${SITES:?}/cipi-api" "${SITES:?}/shop" "${SITES:?}/bare"
    echo tok > "$CFG/zt.token"
    echo '{"domain":"panel.example.com"}' > "$CFG/gui.json"; echo '{"domain":"api.example.com"}' > "$CFG/api.json"
    echo '{"shop":{"domain":"shop.example.com","php":"8.4","user":"shop"},"bare":{"domain":"bare.example.com","php":"8.4","user":"bare"}}' > "$CFG/apps.json"
    echo '{"enabled":true,"account_id":"acc1","tunnel_id":"11111111-2222-3333-4444-555555555555","tunnel_name":"t"}' > "$CFG/zt.json"
    mkdir -p "$TMP/cf"; echo '{"TunnelSecret":"x"}' > "$TMP/cf/11111111-2222-3333-4444-555555555555.json"; printf '173.245.48.0/20\n' > "$TMP/ips/v4"; : > "$TMP/ips/v6"
    P '_gui_create_nginx_vhost panel.example.com; _api_create_nginx_vhost api.example.com; _gui_ssl_issue panel.example.com; _api_ssl_issue api.example.com' > "$TMP/out" || fail "setup: $(cat "$TMP/out")"
    Z 'source "$CIPI_LIB/app.sh"; _create_nginx_vhost shop shop.example.com 8.4; _create_nginx_vhost bare bare.example.com 8.4' > "$TMP/out" || fail "setup apps: $(cat "$TMP/out")"
}
add() { Z 'for t in "$@"; do ( zt_command hostname add "$t" ) || exit 1; done' "$@"; }
# :80 answers the tunnel with a redirect to the address the visitor asked.
loops() { grep -qE '^[[:space:]]*return 301 https://\$host\$request_uri;' "$SITES/$1" && ! grep -qF '$cipi_https' "$SITES/$1"; }

echo "--- hostname add"
fresh
loops cipi-gui && loops cipi-api && loops shop && ! loops bare && pass "before: the panel, the API and an app with a certificate send :80 to HTTPS" || fail "before"
for t in gui api; do
    o=$(add "--$t"); rc=$?; V="$SITES/cipi-$t"; d=$([[ $t == gui ]] && echo panel || echo api)
    [[ $rc -eq 0 ]] && ! loops "cipi-$t" && grep -qx '    listen 80;' "$V" && grep -qx '    listen 443 ssl;' "$V" && [[ "$(grep -c '^server {' "$V")" == 1 ]] \
        && grep -qx "    ssl_certificate $LE/live/$d.example.com/fullchain.pem;" "$V" && grep -qx "    ssl_certificate_key $LE/live/$d.example.com/privkey.pem;" "$V" \
        && pass "--$t: one server block on :80 and :443, with the certificate it had" || fail "--$t: rc=$rc $o $(cat "$V")"
    grep -q "hostname: \"$d.example.com\"" "$TMP/cf/config.yml" && pass "…and the tunnel sends it here" || fail "--$t tunnel"
done
o=$(add shop); [[ $? -eq 0 ]] && ! loops shop && grep -qx '    listen 80;' "$SITES/shop" && grep -qx '    listen 443 ssl;' "$SITES/shop" && pass "an app with a certificate: :80 serves it at once, not at its next change" || fail "shop: $o"
cp "$SITES/bare" "$TMP/bare.before"; o=$(add bare)
[[ $? -eq 0 && "$(diff "$TMP/bare.before" "$SITES/bare" | grep '^[<>]')" == "$(printf '>     # On the Cloudflare tunnel (cipi zt hostname add): who the visitor is.\n>     include %s/cipi-tunnel-realip*.conf;' "$N")" ]] && pass "an app without one: the line that says who the visitor is, and nothing else" || fail "bare: $o $(diff "$TMP/bare.before" "$SITES/bare")"
R="$N/cipi-tunnel-realip.conf"
grep -qx 'set_real_ip_from 127.0.0.1;' "$R" && grep -qx 'set_real_ip_from 173.245.48.0/20;' "$R" && grep -qx 'real_ip_header CF-Connecting-IP;' "$R" && ! grep -rqs '127.0.0.1' "$N/conf.d" && pass "…read from a file of its own: 127.0.0.1 and Cloudflare's ranges, and not in conf.d, which every vhost reads" || fail "file: $(cat "$R")"
printf '198.51.100.0/24\n' > "$TMP/ips/v4"; Z '_zt_fetch_ips() { :; }; zt_command refresh' >/dev/null; grep -qx 'set_real_ip_from 198.51.100.0/24;' "$R" && grep -qx 'set_real_ip_from 127.0.0.1;' "$R" && pass "the nightly refresh writes the ranges there too" || fail "refresh: $(cat "$R")"
printf '173.245.48.0/20\n' > "$TMP/ips/v4"
o=$(Z 'source "$CIPI_LIB/app.sh"; nginx_custom_sets() { [[ "$1 $2" == "bare real_ip_header" ]]; }; _create_nginx_vhost bare bare.example.com 8.4'); cmp -s "$SITES/bare" "$TMP/bare.before" && pass "an app whose own directives say where the address is: they are the ones" || fail "custom: $o"

echo "--- a certificate installed while on the tunnel"
for t in gui api; do
    d=$([[ $t == gui ]] && echo panel || echo api).example.com; cp "$SITES/cipi-$t" "$TMP/$t.on"
    o=$(P "_${t}_ssl_issue $d"); [[ $? -eq 0 ]] && ! loops "cipi-$t" && cmp -s "$SITES/cipi-$t" "$TMP/$t.on" && pass "cipi $t ssl: certbot's redirect does not stay" || fail "$t ssl: $o $(diff "$SITES/cipi-$t" "$TMP/$t.on")"
    o=$(P "${t}_ssl --cert=\"\$1\" --key=\"\$2\"" "$TMP/cert.pem" "$TMP/key.pem"); [[ $? -eq 0 ]] && ! loops "cipi-$t" && grep -qx "    ssl_certificate $TMP/custom/cipi-$t/cert.pem;" "$SITES/cipi-$t" && grep -qx '    listen 80;' "$SITES/cipi-$t" \
        && pass "cipi $t ssl --cert= --key=: no redirect either" || fail "$t own cert: $o"
done

echo "--- off the tunnel again"
o=$(Z 'zt_command hostname remove --gui'); [[ $? -eq 0 ]] && loops cipi-gui && grep -qx "    ssl_certificate $TMP/custom/cipi-gui/cert.pem;" "$SITES/cipi-gui" && ! grep -q 'cipi-tunnel-realip' "$SITES/cipi-gui" && pass "hostname remove --gui: HTTP goes to HTTPS again, with the certificate it has now" || fail "remove gui: $o"
o=$(Z 'zt_command hostname remove shop'); [[ $? -eq 0 ]] && loops shop && pass "hostname remove <app>: the same" || fail "remove shop: $o"
add --gui shop >/dev/null; ! loops cipi-gui && ! loops shop || fail "added again"
o=$(Z '_zt_tunnel_remote() { return 1; }; zt_command disable --yes'); rc=$?
[[ $rc -eq 0 ]] && loops cipi-gui && loops cipi-api && loops shop && [[ "$(jq -r .enabled "$CFG/zt.json")" == false && ! -e "$R" ]] && ! grep -q 'cipi-tunnel-realip' "$SITES"/* && pass "cipi zt disable: all of them, and the file goes" || fail "disable: rc=$rc $o"
fresh; add --gui --api shop bare >/dev/null; state '.replica = true'
b=$(Z 'zt_command replica export --json' | jq -r .bundle 2>/dev/null)
o=$(Z 'zt_command replica leave --yes'); [[ $? -eq 0 ]] && loops cipi-gui && loops cipi-api && loops shop && pass "cipi zt replica leave: all of them" || fail "leave: $o"
o=$(Z '_zt_install_cloudflared() { :; }; _zt_apply_realip() { :; }; _zt_write_unit() { :; }; zt_command replica join "$1"' "$b"); rc=$?
[[ $rc -eq 0 && -n "$b" ]] && ! loops cipi-gui && ! loops cipi-api && ! loops shop && pass "cipi zt replica join: a server that takes the same tunnel answers it" || fail "join: rc=$rc $o"

echo "--- nginx refuses"
fresh; cp "$SITES/cipi-gui" "$TMP/gui.before"; cp "$SITES/shop" "$TMP/shop.before"; touch "$TMP/nginx-refuses"
o=$(add --gui | plain); [[ "$o" == *"nginx refused the vhost of the panel"*"then again: cipi zt hostname add --gui"* && "$o" != *"is on the tunnel"* ]] && cmp -s "$SITES/cipi-gui" "$TMP/gui.before" && pass "the panel's vhost is as it was, and the command says what to do" || fail "refused gui: $o"
o=$(add shop | plain); [[ "$o" == *"nginx refused the vhost of shop"* ]] && cmp -s "$SITES/shop" "$TMP/shop.before" && pass "…an app's too" || fail "refused shop: $o"
rm -f "${TMP:?}/nginx-refuses"; o=$(add --gui shop); [[ $? -eq 0 ]] && ! loops cipi-gui && ! loops shop && pass "…and run again, they work" || fail "again: $o"

fresh; o=$(ZT_TUNNEL_REALIP="$TMP/none/realip.conf" add shop | plain); [[ "$o" == *"what is on the tunnel sees 127.0.0.1 for every visitor"*"shop is public on the tunnel"* ]] && ! loops shop && pass "the file cannot be written: said, and the site is served" || fail "file: $o"

echo "--- the API, moved or removed while on the tunnel"
fresh; add --api >/dev/null; cp "$SITES/cipi-api" "$TMP/api.on"; touch "$TMP/www/artisan"
o=$(P 'api_move api2.example.com --no-ssl' | plain); [[ "$o" == *"The API (api.example.com) is routed through Cloudflare Zero Trust"*"cipi zt hostname remove --api"*"After the move: cipi zt hostname add --api"* ]] && cmp -s "$SITES/cipi-api" "$TMP/api.on" && pass "cipi api move: refused, as the panel's — the new name would be on no tunnel" || fail "move: $o"
o=$(P 'api_remove --force' | plain); [[ "$o" == *"is routed through Cloudflare Zero Trust"* && -f "$SITES/cipi-api" ]] && pass "cipi api remove: refused too" || fail "remove: $o"

echo "--- lock http"
fresh; add --gui shop bare >/dev/null; : > "$TMP/ufw.log"
o=$(Z 'zt_command lock http --yes --force' | plain); [[ "$o" == *"Not on the tunnel: the API — 80/443 only from Cloudflare IPs"*"cipi zt lockdown"* && "$(jq -r .lock_http_mode "$CFG/zt.json")" == cf-ips ]] && grep -q 'allow from 173.245.48.0/20 to any port 443' "$TMP/ufw.log" && pass "the API is not on the tunnel: 80/443 stay open to Cloudflare, and it is named" || fail "lock without api: $o"
Z 'zt_command hostname remove shop' >/dev/null; o=$(Z 'zt_command lock http --yes --force' | plain); [[ "$o" == *"Not on the tunnel: shop, the API — "* ]] && pass "…with the apps that are missing" || fail "lock names: $o"
add shop --api >/dev/null; : > "$TMP/ufw.log"
o=$(Z 'zt_command lock http --yes --force' | plain); [[ "$o" == *"closing 80/443 entirely"* && "$(jq -r .lock_http_mode "$CFG/zt.json")" == dark ]] && ! grep -q 'allow from' "$TMP/ufw.log" && pass "everything on the tunnel: closed to everyone" || fail "lock dark: $o"
Z 'zt_command hostname remove --api' >/dev/null; rm -f "${CFG:?}/api.json"; o=$(Z 'zt_command lock http --yes --force' | plain); [[ "$o" == *"closing 80/443 entirely"* ]] && pass "no API on this server: not waited for" || fail "lock no api: $o"

echo "--- warming the page cache"
W() { bash -c "source '$TMP/h.sh'; source '$L/cache.sh'; curl() { printf '%s ' \"\$@\"; }; set -euo pipefail; $1" W 2>&1 < /dev/null; }
fresh; o=$(W '_cache_warm_curl shop /a/'); [[ "$o" == *"--resolve shop.example.com:443:127.0.0.1 https://shop.example.com/a/"* && "$o" != *X-Forwarded-Proto* ]] && pass "an app with a certificate is asked over HTTPS" || fail "warm: $o"
add shop >/dev/null; o=$(W '_cache_warm_curl shop /a/'); [[ "$o" == *"X-Forwarded-Proto: https --resolve shop.example.com:80:127.0.0.1 http://shop.example.com/a/"* ]] && pass "…on the tunnel, on :80 like its visitors: the scheme is in the cache's key" || fail "warm tunnel: $o"

echo "--- migration 6.1.0"
# The libraries come with this test's vault, as in every other command here.
{ echo "source '$TMP/h.sh'"; sed -e 's#^source "${CIPI_LIB}/common.sh".*#:#' "$L/migrations/6.1.0.sh"; } > "$TMP/mig.sh"
mig() { bash "$TMP/mig.sh" 2>&1 < /dev/null | plain; }
old() { fresh; state '.hostnames = {"shop":{"domains":[{"name":"shop.example.com"}]},"bare":{"domains":[{"name":"bare.example.com"}]}} | .gui = {"domain":"panel.example.com"} | .api = {"domain":"api.example.com"}'; }
old; state 'del(.hostnames.bare)'; cp "$SITES/bare" "$TMP/bare.before"; o=$(mig)
[[ "$o" == *"shop: on the Cloudflare tunnel, no longer redirected to itself, and sees who its visitors are"*"The panel: on the Cloudflare tunnel"*"The API: on the Cloudflare tunnel"*"Migration 6.1.0 complete"* && "$o" != *"bare:"* ]] && ! loops cipi-gui && ! loops cipi-api && ! loops shop && [[ "$(grep -l 'cipi-tunnel-realip' "$SITES"/* | wc -l)" == 3 ]] && cmp -s "$SITES/bare" "$TMP/bare.before" && pass "what is on the tunnel is written again; the rest is not touched" || fail "migration: $o"
old; o=$(mig); [[ "$o" == *"bare: on the Cloudflare tunnel, sees who its visitors are"* ]] && pass "an app without a certificate did not loop, and saw 127.0.0.1: written again too" || fail "migration bare: $o"
s=$(sums); o=$(mig); [[ "$o" != *"Cloudflare tunnel"* && "$o" == *"complete"* && "$(sums)" == "$s" ]] && pass "twice: nothing to do" || fail "migration twice: $o"
old; touch "$TMP/nginx-refuses"; s=$(sums); o=$(mig); [[ "$o" == *"WARNING: shop: nginx refused the new vhost"*"WARNING: The panel: nginx refused"*"cipi zt hostname add --gui"*"Migration 6.1.0 complete"* && "$(sums)" == "$s" ]] && pass "nginx refuses: the vhosts are as they were, and the update goes on" || fail "migration refused: $o"
fresh; s=$(sums); mig >/dev/null; [[ "$(sums)" == "$s" ]] && pass "Zero Trust on, none of them on the tunnel: nothing" || fail "migration off tunnel"
old; state '.enabled = false'; s=$(sums); mig >/dev/null; [[ "$(sums)" == "$s" ]] && pass "Zero Trust off: nothing" || fail "migration zt off"
old; echo '{"domain":"api9.example.com"}' > "$CFG/api.json"; cp "$SITES/cipi-api" "$TMP/api.before"; mig >/dev/null; cmp -s "$SITES/cipi-api" "$TMP/api.before" && pass "an API moved since it was put on the tunnel: its vhost is not of that tunnel, and stays" || fail "migration moved api"

# ── a real nginx ─────────────────────────────────────────────────
NGX=$(command -v nginx 2>/dev/null || true)
if [[ -n "$NGX" ]]; then
    echo "--- a real nginx, asked as the tunnel asks"
    cat > "$TMP/fcgi.py" <<'E'
# What PHP is told: a FastCGI server of one answer, HTTPS|scheme|address|host.
import socket, struct, sys, threading
def rec(t, i, b): return struct.pack(">BBHHBB", 1, t, i, len(b), 0, 0) + b
def need(c, n):
    b = b""
    while len(b) < n:
        x = c.recv(n - len(b))
        if not x: raise EOFError
        b += x
    return b
def serve(c):
    try:
        p = b""
        while True:
            _, t, i, n, pad, _ = struct.unpack(">BBHHBB", need(c, 8)); b = need(c, n); need(c, pad)
            if t == 4: p += b
            if t == 5 and n == 0: break
        d, k = {}, 0
        while k < len(p):
            l = []
            for _ in range(2):
                if p[k] & 128: l.append(struct.unpack(">I", p[k:k+4])[0] & 0x7fffffff); k += 4
                else: l.append(p[k]); k += 1
            d[p[k:k+l[0]].decode()] = p[k+l[0]:k+l[0]+l[1]].decode(); k += sum(l)
        out = "|".join(d.get(x, "") for x in ("HTTPS", "HTTP_X_FORWARDED_PROTO", "REMOTE_ADDR", "HTTP_HOST"))
        c.sendall(rec(6, i, b"Content-Type: text/plain\r\n\r\n" + out.encode()) + rec(6, i, b"") + rec(3, i, b"\0" * 8))
    except EOFError: pass
    finally: c.close()
s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(16)
while True: threading.Thread(target=serve, args=(s.accept()[0],), daemon=True).start()
E
    python3 "$TMP/fcgi.py" "$TMP/php.sock" & FCGI_PID=$!
    read -r P1 P2 <<< "$(python3 -c 'import socket
s=[socket.socket() for _ in range(2)]
[x.bind(("127.0.0.1",0)) for x in s]
print(*[x.getsockname()[1] for x in s])')"
    if [[ -f /etc/nginx/fastcgi_params ]]; then cp /etc/nginx/fastcgi_params "$N/fastcgi_params"
    else printf '%s\n' 'fastcgi_param REMOTE_ADDR $remote_addr;' 'fastcgi_param HTTPS $https if_not_empty;' > "$N/fastcgi_params"; fi
    touch "$TMP/www/public/index.php"
    load() {   # the panel's and the API's vhosts as they are now, on ports anybody may open
        local v
        for v in cipi-gui cipi-api shop bare; do sed -e '/listen \[::\]/d' -e "s/listen 80;/listen 127.0.0.1:$P1;/; s/listen 443 ssl;/listen 127.0.0.1:$P2 ssl;/; s#unix:/run/php/[a-z.-]*.sock#unix:$TMP/php.sock#; s#root /home/.*;#root $TMP/www/public;#" "$SITES/$v" > "$N/live/$v"; done
        { [[ "$(id -u)" -eq 0 ]] && echo 'user root;'
          printf '%s\n' "pid $TMP/nginx.pid; error_log $TMP/ngx.err; events {}" "http { access_log off; client_body_temp_path $TMP/t1; proxy_temp_path $TMP/t2; fastcgi_temp_path $TMP/t3; uwsgi_temp_path $TMP/t4; scgi_temp_path $TMP/t5; include $N/live/*; }"; } > "$N/nginx.conf"
        if [[ -s "$TMP/nginx.pid" ]]; then "$NGX" -c "$N/nginx.conf" -s reload 2>>"$TMP/ngx.err"; else "$NGX" -c "$N/nginx.conf" 2>>"$TMP/ngx.err"; fi; sleep 0.6
    }
    # As cloudflared: plain HTTP to this server, with how the visitor asked and who that is.
    ask() { curl -sk --noproxy '*' -w ' %{http_code} %{redirect_url}' "$@"; }
    tun() { ask -H "Host: $1" -H 'CF-Ray: 8a1b2c3d4e5f-MXP' -H "CF-Visitor: {\"scheme\":\"$2\"}" -H "X-Forwarded-Proto: ${4:-$2}" -H 'CF-Connecting-IP: 198.51.100.7' "http://127.0.0.1:$P1${3:-/x}"; }
    fresh; load
    [[ "$(tun panel.example.com https)" == *" 301 https://panel.example.com/x" && "$(tun api.example.com https)" == *" 301 https://api.example.com/x" ]] && pass "the vhosts of 6.0.5: a visitor on https:// is sent to https://, for ever" || fail "the loop: $(tun panel.example.com https) $(cat "$TMP/ngx.err")"
    add --gui --api >/dev/null; load
    o=$(tun panel.example.com https); [[ "$o" == "on|https|198.51.100.7|panel.example.com 200 " ]] && pass "the panel: served, and PHP knows it is HTTPS and who the visitor is" || fail "panel: $o $(tail -3 "$TMP/ngx.err")"
    o=$(tun api.example.com https); [[ "$o" == "on|https|198.51.100.7|api.example.com 200 " ]] && pass "the API: the same — its IP whitelist sees the caller, not 127.0.0.1" || fail "api: $o"
    [[ "$(tun panel.example.com http)" == *" 301 https://panel.example.com/x" && "$(tun api.example.com http)" == *" 301 https://api.example.com/x" ]] && pass "who came over http:// is sent to HTTPS" || fail "http: $(tun panel.example.com http)"
    o=$(tun panel.example.com https /x http); [[ "$o" == "on|https|198.51.100.7|panel.example.com 200 " ]] && o=$(ask -H 'Host: panel.example.com' -H 'CF-Ray: 8a1b' "http://127.0.0.1:$P1/x") && [[ "$o" == *" 200 " ]] \
        && pass "X-Forwarded-Proto: http from Cloudflare (its own scheme towards the server), or no CF-Visitor: no loop" || fail "x-forwarded-proto http: $o"
    o=$(ask -H 'Host: panel.example.com' "http://127.0.0.1:$P1/x"); [[ "$o" == *" 301 https://panel.example.com/x" ]] && pass "…around the tunnel too, on :80" || fail "direct http: $o"
    o=$(ask --resolve "panel.example.com:$P2:127.0.0.1" "https://panel.example.com:$P2/x"); [[ "$o" == "on|https|127.0.0.1|panel.example.com:$P2 200 " ]] && pass ":443 answers as before" || fail "direct https: $o"
    o=$(tun api.example.com https /cipi-api-fpm-status); [[ "$o" == *" 403 " ]] && o=$(ask -H 'Host: api.example.com' -H 'CF-Ray: cipi' "http://127.0.0.1:$P1/cipi-api-fpm-status") && [[ "$o" == *" 200 " ]] && pass "PHP-FPM's status page is this server's to read, and not the tunnel's" || fail "fpm status: $o"
    # The apps: one on the tunnel, and what is not on it.
    [[ "$(tun shop.example.com https)" == *" 301 https://shop.example.com/x" ]] && add shop >/dev/null && load || fail "shop's loop: $(tun shop.example.com https)"
    o=$(tun shop.example.com https); [[ "$o" == *"|198.51.100.7|shop.example.com 200 " ]] && pass "an app: served, and it sees who the visitor is" || fail "shop: $o $(tail -3 "$TMP/ngx.err")"
    grep -q '^198\.51\.100\.7 ' "$TMP/log/shop/nginx-access.log" && pass "…and so does its access log" || fail "access log: $(tail -2 "$TMP/log/shop/nginx-access.log")"
    o=$(ask -H 'Host: shop.example.com' "http://127.0.0.1:$P1/x"); [[ "$o" == *"|127.0.0.1|shop.example.com 200 " ]] && pass "…a request of this server's own, which claims nothing: 127.0.0.1" || fail "local: $o"
    o=$(ask -H 'Host: bare.example.com' -H 'CF-Connecting-IP: 198.51.100.7' "http://127.0.0.1:$P1/x"); [[ "$o" == *"|127.0.0.1|bare.example.com 200 " ]] && pass "an app that is not on the tunnel: a process that claims an address is not believed" || fail "claim to an app: $o"
    Z 'zt_command hostname remove --api' >/dev/null; load
    o=$(ask -H 'CF-Connecting-IP: 198.51.100.7' --resolve "api.example.com:$P2:127.0.0.1" "https://api.example.com:$P2/x"); [[ "$o" == *"|127.0.0.1|"*" 200 " ]] && pass "…nor by the API, off the tunnel" || fail "claim to the API: $o"
    # Without a certificate: a server that never opened a port.
    Z 'zt_command hostname remove --gui' >/dev/null; P '_gui_create_nginx_vhost panel.example.com' >/dev/null; add --gui >/dev/null; load
    o=$(tun panel.example.com https); [[ "$o" == "on|https|198.51.100.7|panel.example.com 200 " ]] && ! grep -q 'listen 443' "$SITES/cipi-gui" && pass "installed with --no-ssl: HTTPS for PHP all the same" || fail "no-ssl: $o"
else
    echo "  (nginx not installed: the vhosts are not loaded)"
fi

echo ""; echo "=== $PASS passed, $FAIL failed ==="
[[ $FAIL -eq 0 ]]
