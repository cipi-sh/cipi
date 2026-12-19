#!/bin/bash
# Cipi 6.0.0 — the visitor's address behind any proxy, CDN or tunnel.
#   cipi nginx real-ip sources|proxy|tunnel|fastly|bunny|cloudfront|url|proxy-protocol|status|refresh|off
# nginx is told who to believe and where the visitor's address is: a header
# for whatever speaks HTTP to it, the PROXY protocol — on a port of its own —
# for whatever forwards TCP. One source for the server; Cloudflare's stays
# what it was (lib/nginx.sh, lib/zt.sh).
#
# systemctl, ufw, ss, curl and fail2ban-client are stubs; realip.sh, nginx.sh,
# zt.sh and common.sh are real. With an nginx installed, `nginx -t` is the
# real one over a folder, and requests are sent to it: through a trusted and
# an untrusted address, and with the PROXY protocol over TLS.
# Run from repo root: bash tests/verify-realip.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
cleanup() { [[ -f "$TMP/s/nginx.pid" ]] && kill "$(cat "$TMP/s/nginx.pid")" 2>/dev/null; rm -rf "${TMP:?}"; }
trap cleanup EXIT
echo "=== real-ip: any proxy, CDN or tunnel ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "  (python3 not installed)"; exit 1; }
REAL_NGINX=$(command -v nginx 2>/dev/null || true)
for f in realip.sh nginx.sh zt.sh common.sh completion.sh cipi-api-sudoers.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"

S="${TMP}/s"
mkdir -p "$S/bin" "$S/cfg" "$S/log" "$S/etc/conf.d" "$S/etc/sites" "$S/f2b" "$S/cs" "$S/cron" "$S/www" "$S/feed"
cat > "$S/bin/systemctl" <<EOF
#!/bin/bash
echo "systemctl \$*" >> "$S/calls.log"
if [[ "\$1 \$2" == "reload nginx" ]]; then
    [[ -f "$S/reload-fails" ]] && exit 1
    [[ -f "$S/nginx.pid" ]] && { bash "$S/bin/shadow"; kill -HUP "\$(cat "$S/nginx.pid")" 2>/dev/null; sleep 0.5; }
    exit 0
fi
[[ "\$1 \$2" == "is-active --quiet" ]] && exit 0
exit 0
EOF
printf '%s\n' '#!/bin/bash' "echo \"ufw \$*\" >> '$S/calls.log'" 'exit 0' > "$S/bin/ufw"
printf '%s\n' '#!/bin/bash' "echo \"fail2ban-client \$*\" >> '$S/calls.log'" 'exit 0' > "$S/bin/fail2ban-client"
printf '%s\n' '#!/bin/bash' "cat '$S/ss.out' 2>/dev/null" 'exit 0' > "$S/bin/ss"
# curl: what a CDN publishes, from a folder of the test's.
cat > "$S/bin/curl" <<EOF
#!/bin/bash
url="\${@: -1}"
echo "curl \$url" >> "$S/calls.log"
case "\$url" in
    https://api.fastly.com/public-ip-list) f=fastly ;;
    https://bunnycdn.com/api/system/edgeserverlist) f=bunny4 ;;
    https://bunnycdn.com/api/system/edgeserverlist/IPv6) f=bunny6 ;;
    https://ip-ranges.amazonaws.com/ip-ranges.json) f=aws ;;
    https://lists.test/proxies.txt) f=own ;;
    https://www.cloudflare.com/ips-v4*) f=cf4 ;;
    https://www.cloudflare.com/ips-v6*) f=cf6 ;;
    *) exit 22 ;;
esac
[[ -f "$S/feed/\$f" ]] || exit 22
cat "$S/feed/\$f"
EOF
# A real nginx reads a copy of the folder where 80, 443 and the PROXY
# protocol's port are ports of the test's on 127.0.0.1 (a sandbox may have no
# IPv6, and no right to 80): the text is Cipi's, line for line, but for that.
cat > "$S/bin/shadow" <<EOF
#!/bin/bash
rm -rf "$S/shadow"; cp -r "$S/etc" "$S/shadow"
sed -i "s#$S/etc/#$S/shadow/#g" "$S/shadow/nginx.conf"
for f in "$S"/shadow/sites/*; do
    [[ -f "\$f" ]] || continue
    sed -i -E -e '/^    listen \\[::\\]:/d' -e 's/^    listen 80;\$/    listen 127.0.0.1:18080;/' -e 's/^    listen 443 ssl;\$/    listen 127.0.0.1:18444 ssl;/' \\
        -e 's/^    listen ([0-9]+) ssl proxy_protocol;\$/    listen 127.0.0.1:\\1 ssl proxy_protocol;/' "\$f"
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
    echo "  (no nginx installed: what is written is not given to nginx -t)"
fi
chmod +x "$S/bin/"*
cat > "$S/etc/nginx.conf" <<EOF
user $(id -un);
pid $S/nginx.pid;
error_log $S/log/error.log info;
events { worker_connections 128; }
http {
    log_format seen '\$remote_addr|\$realip_remote_addr|\$server_port|\$proxy_protocol_addr';
    access_log $S/log/access.log seen;
    client_body_temp_path $S/t-body; proxy_temp_path $S/t-proxy; fastcgi_temp_path $S/t-f; uwsgi_temp_path $S/t-u; scgi_temp_path $S/t-s;
    include $S/etc/conf.d/*.conf;
    include $S/etc/sites/*;
}
EOF
echo '{"shop":{"php":"8.5","domain":"shop.test"},"blog":{"php":"8.5","domain":"blog.test"},"plain":{"php":"8.5","domain":"plain.test"}}' > "$S/apps.json"
cat > "$S/h.sh" <<HARNESS
export CIPI_LIB="${LIB}" CIPI_CONFIG="$S/cfg" CIPI_LOG="$S/log" PATH="$S/bin:\$PATH"
export REALIP_CONF="$S/etc/conf.d/cipi-realip.conf" REALIP_STATE="$S/cfg/realip.json" REALIP_F2B="$S/f2b/cipi-realip.conf" REALIP_CS_WL="$S/cs/cipi-realip-whitelists.yaml" REALIP_CRON="$S/cron/cipi-realip"
export ZT_REALIP="$S/etc/conf.d/cipi-cloudflare-realip.conf" ZT_F2B="$S/f2b/cipi-zt.conf" ZT_CS_WL="$S/cs/cipi-cloudflare-whitelists.yaml" NGINX_REALIP_CRON="$S/cron/cipi-nginx-realip"
export CIPI_NGINX_SITES="$S/etc/sites" CIPI_NGINX_PP_FILE="$S/etc/cipi-proxy-protocol.port" CIPI_NGINX_HTTP3_CONF="$S/etc/conf.d/cipi-http3.conf" CIPI_NGINX_HTTP2_CONF="$S/etc/conf.d/cipi-http2.conf"
export CIPI_NGINX_SSL_SNIPPET="$S/etc/cipi-ssl.conf"
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
source "${LIB}/common.sh" 2>/dev/null
vault_read() { [[ "\$1" == apps.json ]] && cat "$S/apps.json" || return 1; }
log_action() { echo "\$*" >> "$S/actions.log"; }
require_root() { :; }
source "${LIB}/zt.sh"
source "${LIB}/nginx.sh"
source "${LIB}/realip.sh"
# As the cipi binary runs every command.
set -euo pipefail
HARNESS
H="source '$S/h.sh';"
rip() { bash -c "$H nginx_realip_command \"\$@\"" _ "$@" 2>&1; }
ripj() { bash -c "$H nginx_realip_command \"\$@\"" _ "$@" 2>/dev/null; }
fn() { bash -c "$H \"\$@\"" _ "$@" 2>/dev/null; }
conf() { cat "$S/etc/conf.d/cipi-realip.conf" 2>/dev/null; }
ngt() { [[ -z "$REAL_NGINX" ]] || "$S/bin/nginx" -t >/dev/null 2>&1; }

echo "--- values"
[[ "$(printf '%s\n' 203.0.113.7 198.51.100.77/24 2001:DB8::1 2001:db8::/32 203.0.113.7/32 '' '# x' bogus 999.1.1.1 203.0.113.7 | fn _realip_normalize | paste -sd' ' -)" == "203.0.113.7 198.51.100.0/24 2001:db8::1 2001:db8::/32" ]] \
    && pass "addresses and networks, each written one way, once; what is not one is left out" || fail "normalize: $(printf '%s\n' 203.0.113.7 bogus | fn _realip_normalize)"
for h in X-Forwarded-For X-Real-IP True-Client-IP Fastly-Client-IP; do fn _realip_header_ok "$h" || fail "header not taken: $h"; done
for h in '' X 'X Forwarded' 'X-For;' '$http' 'X_Real' "$(printf 'x%.0s' {1..65})" '1-X'; do fn _realip_header_ok "$h" && fail "header taken: $h"; done
pass "a header's name: letters, digits, dashes"
for u in https://lists.test/proxies.txt https://a.b:8443/x/y.json?v=1; do fn _realip_url_ok "$u" || fail "url not taken: $u"; done
for u in '' http://lists.test/p.txt 'https://a b/c' 'https://a/$(id)' 'https://a/;x' ftp://a/b 'https://a/b c'; do fn _realip_url_ok "$u" && fail "url taken: $u"; done
pass "a list of one's own: https only, nothing a shell reads"

echo "--- sources"
j=$(ripj sources --json)
[[ "$(jq -r '[.sources[].id] | join(" ")' <<< "$j")" == "cloudflare proxy tunnel fastly bunny cloudfront url proxy-protocol" ]] && pass "sources --json: eight, by id" || fail "sources: $j"
jq -e '.sources | all(has("id") and has("kind") and has("header") and has("label")) and (map(select(.id == "bunny"))[0].header == "X-Real-IP") and (map(select(.id == "fastly"))[0].header == "Fastly-Client-IP")' <<< "$j" >/dev/null \
    && pass "each with its header: Fastly-Client-IP, X-Real-IP for bunny.net" || fail "sources fields"
o=$(rip sources); [[ "$o" == *"Tailscale and NetBird need none"* ]] && pass "sources says what a mesh needs: nothing" || fail "sources text"
jq -e '.enabled == false and (.sources | length) == 8' <<< "$(ripj status --json)" >/dev/null && pass "status --json when off: enabled false, the sources to choose from" || fail "status off: $(ripj status --json)"

echo "--- a proxy of one's own"
o=$(rip proxy); [[ "$o" == *"Which addresses"* ]] && pass "proxy with no address: asked which" || fail "proxy empty: $o"
o=$(rip proxy 203.0.113.10 nope); [[ "$o" == *"Not an address"* && ! -f "$S/etc/conf.d/cipi-realip.conf" ]] && pass "one that is not an address: nothing written" || fail "proxy bad: $o"
o=$(rip proxy 0.0.0.0/0); [[ "$o" == *"That is everyone"* && ! -f "$S/etc/conf.d/cipi-realip.conf" ]] && pass "0.0.0.0/0 refused: any visitor could say who they are" || fail "everyone: $o"
o=$(rip proxy ::/0); [[ "$o" == *"That is everyone"* ]] && pass "::/0 refused too" || fail "everyone v6: $o"
o=$(rip proxy 203.0.113.10 --header='X-For;'); [[ "$o" == *"--header is a header's name"* && ! -f "$S/etc/conf.d/cipi-realip.conf" ]] && pass "a header that is not a name: refused" || fail "bad header: $o"
o=$(rip proxy 203.0.113.10 10.0.0.7/24 2001:db8::1)
[[ "$o" == *"takes the visitor's address from X-Forwarded-For"* ]] && pass "proxy <addresses>: on" || fail "proxy: $o"
c=$(conf)
grep -qx 'real_ip_header X-Forwarded-For;' <<< "$c" && grep -qx 'real_ip_recursive on;' <<< "$c" && [[ "$(grep -c '^set_real_ip_from ' <<< "$c")" == 3 ]] \
    && grep -qx 'set_real_ip_from 10.0.0.0/24;' <<< "$c" && grep -qx 'set_real_ip_from 2001:db8::1;' <<< "$c" \
    && pass "the file: the header, recursive, one set_real_ip_from per address (10.0.0.7/24 is 10.0.0.0/24)" || fail "conf: $c"
ngt && pass "nginx -t takes it" || fail "nginx -t refuses the file"
jq -e '.source == "proxy" and .header == "X-Forwarded-For" and (.addresses | length) == 3 and (.refreshed_at | test("^20")) and (has("port") | not)' "$S/cfg/realip.json" >/dev/null && pass "kept in realip.json" || fail "state: $(cat "$S/cfg/realip.json")"
[[ "$(stat -c %a "$S/cfg/realip.json")" == 600 ]] && pass "realip.json is 600" || fail "state mode"
grep -qx 'ignoreip = 127.0.0.1/8 ::1 203.0.113.10 10.0.0.0/24 2001:db8::1' "$S/f2b/cipi-realip.conf" && grep -q '"10.0.0.0/24"' "$S/cs/cipi-realip-whitelists.yaml" \
    && pass "fail2ban and CrowdSec never ban the proxy" || fail "bans: $(cat "$S/f2b/cipi-realip.conf")"
[[ ! -f "$S/cron/cipi-realip" ]] && pass "given addresses: no nightly read" || fail "cron for a proxy"
grep -q 'NGINX REAL-IP: proxy' "$S/actions.log" && pass "logged" || fail "log"
j=$(ripj status --json)
jq -e '.enabled and .provider == "proxy" and .header == "X-Forwarded-For" and .ranges == 3 and .kept_by == "real-ip" and .can_disable and .nightly_refresh == false and (.addresses | length) == 3 and .port == null and (.sources | length) == 8 and .locked == false' <<< "$j" >/dev/null \
    && pass "status --json: the same fields as Cloudflare's, plus addresses, port, sources" || fail "status json: $j"
o=$(rip status); [[ "$o" == *"A proxy or load balancer of your own (X-Forwarded-For)"* && "$o" == *"203.0.113.10 10.0.0.0/24 2001:db8::1"* ]] && pass "status says who is believed" || fail "status: $o"
o=$(rip refresh); [[ "$o" == *"nothing to read again"* ]] && pass "refresh on given addresses: nothing to read" || fail "refresh proxy: $o"
o=$(rip proxy 198.51.100.4 --header=X-Real-IP); c=$(conf)
grep -qx 'real_ip_header X-Real-IP;' <<< "$c" && [[ "$(grep -c '^set_real_ip_from ' <<< "$c")" == 1 ]] && grep -qx 'ignoreip = 127.0.0.1/8 ::1 198.51.100.4' "$S/f2b/cipi-realip.conf" \
    && pass "given again with --header=X-Real-IP: replaced, the bans follow" || fail "replace: $o / $c"

echo "--- one source for the server"
o=$(rip cloudflare); [[ "$o" == *"from 'proxy' now"* && ! -f "$S/etc/conf.d/cipi-cloudflare-realip.conf" ]] && pass "cloudflare while another is on: refused" || fail "cf over proxy: $o"
o=$(rip lock); [[ "$o" == *"The lock is Cloudflare's"* ]] && pass "lock: Cloudflare's only, the firewall for a proxy of one's own" || fail "lock: $o"
o=$(fn _zt_apply_realip 2>&1; echo "rc=$?"); o=$(bash -c "$H _zt_apply_realip" 2>&1; echo "rc=$?")
[[ "$o" == *"another source"* && "$o" == *"rc=1"* ]] && pass "Zero Trust does not write over it either" || fail "zt over proxy: $o"
touch "$S/refuse"; before=$(conf)
o=$(rip tunnel); [[ "$o" == *"already invalid"* && "$(conf)" == "$before" ]] && pass "nginx already broken: nothing touched" || fail "broken: $o"
rm -f "$S/refuse"
o=$(rip off); [[ "$o" == *"real-ip is off"* && ! -f "$S/etc/conf.d/cipi-realip.conf" && ! -f "$S/cfg/realip.json" && ! -f "$S/f2b/cipi-realip.conf" && ! -f "$S/cs/cipi-realip-whitelists.yaml" ]] \
    && pass "off: the file, the state and the ban lists are gone" || fail "off: $o"
o=$(rip off); [[ "$o" == *"already off"* ]] && pass "off twice: already off" || fail "off twice: $o"
printf '%s\n' 'real_ip_header X-Forwarded-For;' 'set_real_ip_from 10.9.9.9;' > "$S/etc/conf.d/mine.conf"
o=$(rip tunnel); [[ "$o" == *"Cipi did not write"* && "$o" == *"mine.conf"* && ! -f "$S/etc/conf.d/cipi-realip.conf" ]] && pass "a real_ip configuration written by hand: refused, by its file" || fail "foreign: $o"
rm -f "$S/etc/conf.d/mine.conf"
printf '%s\n' 'real_ip_header CF-Connecting-IP;' 'set_real_ip_from 173.245.48.0/20;' > "$S/etc/conf.d/cipi-cloudflare-realip.conf"
o=$(rip proxy 203.0.113.10); [[ "$o" == *"from Cloudflare now"* && ! -f "$S/etc/conf.d/cipi-realip.conf" ]] && pass "another source while Cloudflare's is on: refused" || fail "proxy over cf: $o"
rm -f "$S/etc/conf.d/cipi-cloudflare-realip.conf"

echo "--- a tunnel's agent on this server"
o=$(rip tunnel); c=$(conf)
grep -qx 'set_real_ip_from 127.0.0.1;' <<< "$c" && grep -qx 'set_real_ip_from ::1;' <<< "$c" && grep -qx 'real_ip_header X-Forwarded-For;' <<< "$c" && [[ "$(grep -c '^set_real_ip_from ' <<< "$c")" == 2 ]] \
    && pass "tunnel: this server's own addresses, X-Forwarded-For" || fail "tunnel: $o / $c"
ngt && pass "nginx -t takes it" || fail "nginx -t tunnel"
o=$(rip fastly --header=X-Real-IP); [[ "$o" == *"--header is for proxy, tunnel and url"* ]] && pass "--header on a CDN: it has its own" || fail "header on cdn: $o"

echo "--- CDNs whose addresses are published"
echo '{"addresses":["23.235.32.0/20","43.249.72.0/22"],"ipv6_addresses":["2a04:4e40::/32"]}' > "$S/feed/fastly"
o=$(rip fastly); c=$(conf)
grep -qx 'real_ip_header Fastly-Client-IP;' <<< "$c" && [[ "$(grep -c '^set_real_ip_from ' <<< "$c")" == 3 ]] && grep -qx 'set_real_ip_from 2a04:4e40::/32;' <<< "$c" \
    && pass "fastly: its header, its addresses, v4 and v6" || fail "fastly: $o / $c"
grep -q 'cipi nginx real-ip refresh' "$S/cron/cipi-realip" && jq -e '.nightly_refresh and .provider == "fastly"' <<< "$(ripj status --json)" >/dev/null && pass "read again every night" || fail "cron fastly"
ngt && pass "nginx -t takes it" || fail "nginx -t fastly"
o=$(rip refresh); [[ "$o" == *"have not changed"* ]] && pass "refresh, same list: nothing written" || fail "refresh same: $o"
echo '{"addresses":["23.235.32.0/20","151.101.0.0/16"],"ipv6_addresses":["2a04:4e40::/32","2a04:4e42::/32"]}' > "$S/feed/fastly"
o=$(rip refresh); c=$(conf)
[[ "$o" == *"read again: 4"* ]] && grep -qx 'set_real_ip_from 151.101.0.0/16;' <<< "$c" && ! grep -q '43.249.72.0' <<< "$c" && grep -q '151.101.0.0/16' "$S/f2b/cipi-realip.conf" && grep -q 'cipi nginx real-ip refresh' "$S/cron/cipi-realip" \
    && pass "refresh, a new list: the file and the bans follow, the nightly read stays" || fail "refresh new: $o"
rm -f "$S/feed/fastly"; before=$(conf)
o=$(rip refresh); [[ "$o" == *"list of before is kept"* && "$(conf)" == "$before" ]] && pass "refresh that reads nothing: the list of before is kept" || fail "refresh fail: $o"
echo '{"addresses":["not-an-address"],"ipv6_addresses":[]}' > "$S/feed/fastly"
o=$(rip refresh); [[ "$(conf)" == "$before" ]] && pass "refresh that reads no valid address: kept too" || fail "refresh junk"
rip off >/dev/null; [[ ! -f "$S/cron/cipi-realip" ]] && pass "off: the nightly read is gone" || fail "cron after off"
o=$(rip fastly); [[ "$o" == *"Could not read the addresses"* && ! -f "$S/etc/conf.d/cipi-realip.conf" ]] && pass "a CDN whose list cannot be read: not turned on" || fail "fastly unreachable: $o"
echo '["89.187.188.227","139.180.134.196"]' > "$S/feed/bunny4"; echo '["2400:52e0:1e00::1080:1"]' > "$S/feed/bunny6"
o=$(rip bunny); c=$(conf)
grep -qx 'real_ip_header X-Real-IP;' <<< "$c" && [[ "$(grep -c '^set_real_ip_from ' <<< "$c")" == 3 ]] && grep -qx 'set_real_ip_from 2400:52e0:1e00::1080:1;' <<< "$c" && pass "bunny: X-Real-IP, the edge servers of both lists" || fail "bunny: $o / $c"
ngt && pass "nginx -t takes it" || fail "nginx -t bunny"
rip off >/dev/null
echo '{"prefixes":[{"ip_prefix":"13.32.0.0/15","service":"CLOUDFRONT"},{"ip_prefix":"3.5.0.0/16","service":"S3"},{"ip_prefix":"13.32.0.0/15","service":"AMAZON"},{"ip_prefix":"18.64.0.0/14","service":"CLOUDFRONT_ORIGIN_FACING"}],"ipv6_prefixes":[{"ipv6_prefix":"2600:9000::/28","service":"CLOUDFRONT"},{"ipv6_prefix":"2600:1f00::/24","service":"EC2"}]}' > "$S/feed/aws"
o=$(rip cloudfront); c=$(conf)
grep -qx 'real_ip_header X-Forwarded-For;' <<< "$c" && [[ "$(grep -c '^set_real_ip_from ' <<< "$c")" == 3 ]] && grep -qx 'set_real_ip_from 18.64.0.0/14;' <<< "$c" && ! grep -q '3.5.0.0' <<< "$c" && ! grep -q '2600:1f00' <<< "$c" \
    && pass "cloudfront: CloudFront's own networks out of Amazon's list, nothing of S3 or EC2" || fail "cloudfront: $o / $c"
ngt && pass "nginx -t takes it" || fail "nginx -t cloudfront"
rip off >/dev/null
printf '%s\n' '# my proxies' '203.0.113.0/28, 203.0.113.99' '' 'junk' '2001:db8:aa::/48' > "$S/feed/own"
o=$(rip url http://lists.test/proxies.txt); [[ "$o" == *"Which list"* ]] && pass "url over http: refused" || fail "url http: $o"
o=$(rip url https://lists.test/proxies.txt --header=True-Client-IP); c=$(conf)
grep -qx 'real_ip_header True-Client-IP;' <<< "$c" && [[ "$(grep -c '^set_real_ip_from ' <<< "$c")" == 3 ]] && jq -e '.url == "https://lists.test/proxies.txt" and .nightly_refresh' <<< "$(ripj status --json)" >/dev/null \
    && pass "url: a list of one's own, one per line or with commas, read again every night" || fail "url: $o / $c"
printf '%s\n' '203.0.113.0/28' > "$S/feed/own"
o=$(rip refresh); [[ "$o" == *"read again: 1"* ]] && grep -qx 'real_ip_header True-Client-IP;' <<< "$(conf)" && pass "refresh keeps the url and the header" || fail "url refresh: $o"
python3 - "$S/feed/own" <<'PY'
import sys
open(sys.argv[1], 'w').write("\n".join("10.%d.%d.0/24" % (i // 256, i % 256) for i in range(4001)) + "\n")
PY
before=$(conf); o=$(rip refresh); [[ "$o" == *"Too many addresses"* && "$(conf)" == "$before" ]] && pass "4001 addresses: refused, the list of before is kept" || fail "too many: $o"
rip off >/dev/null

echo "--- the PROXY protocol, on a port of its own"
vhost_tls() {   # <app>
    printf '%s\n' "server {" "    listen 80;" "    listen [::]:80;" "    server_name $1.test;" "    return 301 https://\$host\$request_uri;" "}" \
        "server {" "    listen 443 ssl;" "    listen [::]:443 ssl;" "    server_name $1.test;" "    ssl_certificate $S/cert.pem;" "    ssl_certificate_key $S/key.pem;" "    root $S/www;" \
        "    location / { default_type text/plain; return 200 \"\$remote_addr \$server_port $1\\n\"; }" "}" > "$S/etc/sites/$1"
}
vhost_plain() { printf '%s\n' "server {" "    listen 80;" "    listen [::]:80;" "    server_name $1.test;" "    root $S/www;" "    location / { default_type text/plain; return 200 \"\$remote_addr \$server_port $1\\n\"; }" "}" > "$S/etc/sites/$1"; }
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$S/key.pem" -out "$S/cert.pem" -days 2 -subj "/CN=shop.test" >/dev/null 2>&1
vhost_tls shop; vhost_tls blog; vhost_plain plain
# Ports of the test's, in place of 80 and 443, when they are sent requests.
cp "$S/etc/sites/shop" "$S/shop.before"; cp "$S/etc/sites/plain" "$S/plain.before"
o=$(rip proxy-protocol); [[ "$o" == *"Which addresses"* ]] && pass "proxy-protocol with no address: asked which" || fail "pp empty: $o"
o=$(rip proxy-protocol 10.0.0.5 --port=443); [[ "$o" == *"--port is 1024 to 65535"* ]] && pass "--port below 1024: refused (443 stays what it is)" || fail "pp port: $o"
o=$(rip proxy-protocol 10.0.0.5 --port=abc); [[ "$o" == *"--port is 1024 to 65535"* ]] && pass "--port that is not a number: refused" || fail "pp port abc: $o"
echo 'LISTEN 0 511 0.0.0.0:8443 0.0.0.0:*' > "$S/ss.out"
o=$(rip proxy-protocol 10.0.0.5); [[ "$o" == *"Port 8443 is taken"* && ! -f "$S/etc/cipi-proxy-protocol.port" ]] && pass "a port something else holds: refused" || fail "pp taken: $o"
: > "$S/ss.out"; : > "$S/calls.log"
o=$(rip proxy-protocol 10.0.0.5 127.0.0.1 --port=18443)
[[ "$o" == *"also answers on port 18443"* ]] && pass "proxy-protocol <addresses> --port=18443: on" || fail "pp on: $o"
c=$(conf); grep -qx 'real_ip_header proxy_protocol;' <<< "$c" && ! grep -q 'real_ip_recursive' <<< "$c" && grep -qx 'set_real_ip_from 10.0.0.5;' <<< "$c" && pass "the file: real_ip_header proxy_protocol, the tunnel's addresses" || fail "pp conf: $c"
[[ "$(cat "$S/etc/cipi-proxy-protocol.port")" == 18443 ]] && pass "the port is kept next to nginx's configuration" || fail "pp port file"
v=$(cat "$S/etc/sites/shop")
[[ "$(grep -c 'proxy_protocol;$' <<< "$v")" == 2 ]] && [[ "$(grep -n -A2 '^    listen \[::\]:443 ssl;$' <<< "$v" | sed -n '2,3p' | sed 's/^[0-9]*-//' | paste -sd'|' -)" == "    listen 18443 ssl proxy_protocol;|    listen [::]:18443 ssl proxy_protocol;" ]] \
    && pass "a vhost on HTTPS: two listen lines, right after 443's" || fail "pp vhost: $v"
[[ "$(sed -n '1,6p' "$S/etc/sites/shop")" == "$(sed -n '1,6p' "$S/shop.before")" ]] && pass "its block on :80 is as it was" || fail "pp :80 block"
cmp -s "$S/etc/sites/plain" "$S/plain.before" && pass "a vhost without HTTPS is not touched" || fail "pp plain vhost"
ngt && pass "nginx -t takes it" || fail "nginx -t proxy-protocol: $("$S/bin/nginx" -t 2>&1 | tail -2)"
grep -q 'ufw allow from 10.0.0.5 to any port 18443 proto tcp comment cipi-proxy-protocol' "$S/calls.log" && ! grep -q 'ufw allow from 127.0.0.1' "$S/calls.log" \
    && pass "the firewall opens the port to the tunnel's addresses only (nothing to open for this server's own)" || fail "pp ufw: $(grep ufw "$S/calls.log")"
jq -e '.port == 18443 and .provider == "proxy-protocol" and .header == "proxy_protocol"' <<< "$(ripj status --json)" >/dev/null && pass "status --json: the port" || fail "pp status"
fn nginx_vhost_pp "$S/etc/sites/shop" on; [[ "$(cat "$S/etc/sites/shop")" == "$v" ]] && pass "on twice is on once" || fail "pp idempotent"
# A vhost written again (a certificate renewed, a domain added) keeps the port.
vhost_tls blog; sed -i 's/^    listen 443 ssl;$/    listen 443 ssl;/' "$S/etc/sites/blog"
fn nginx_vhost_pp "$S/etc/sites/blog" on; [[ "$(grep -c 'listen 18443 ssl proxy_protocol;' "$S/etc/sites/blog")" == 1 ]] && pass "a vhost written again gets the lines" || fail "pp rewrite"
grep -q 'if nginx_pp_enabled; then nginx_vhost_pp "\$f" on' "${LIB}/common.sh" && pass "nginx_vhost_apply_tls adds them at every rewrite, as it does for HTTP/3" || fail "apply_tls hook"
# Refused by nginx: everything back.
: > "$S/calls.log"; cp "$S/etc/sites/shop" "$S/shop.on"; before=$(conf)
cat > "$S/bin/nginx.real" < "$S/bin/nginx"
cat > "$S/bin/nginx" <<EOF
#!/bin/bash
n=\$(cat "$S/ngx.count" 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n > "$S/ngx.count"
[[ "\$n" == 2 ]] && { echo 'nginx: [emerg] refused by the test' >&2; exit 1; }
exec bash "$S/bin/nginx.real" "\$@"
EOF
chmod +x "$S/bin/nginx"; rm -f "$S/ngx.count"
o=$(rip proxy-protocol 10.0.0.9 --port=19443)
[[ "$o" == *"nothing changed"* && "$(conf)" == "$before" && "$(cat "$S/etc/cipi-proxy-protocol.port")" == 18443 ]] && cmp -s "$S/etc/sites/shop" "$S/shop.on" && ! grep -q 'ufw' "$S/calls.log" \
    && jq -e '.port == 18443 and (.addresses | index("10.0.0.5") != null)' "$S/cfg/realip.json" >/dev/null \
    && pass "a change nginx refuses: the file, the port, the vhosts, the state and the firewall are as they were" || fail "pp rollback: $o"
cat "$S/bin/nginx.real" > "$S/bin/nginx"; rm -f "$S/bin/nginx.real" "$S/ngx.count"
: > "$S/calls.log"
o=$(rip proxy-protocol 10.0.0.9 --port=19443)
grep -q 'ufw delete allow from 10.0.0.5 to any port 18443 proto tcp' "$S/calls.log" && grep -q 'ufw allow from 10.0.0.9 to any port 19443 proto tcp' "$S/calls.log" \
    && [[ "$(grep -c 'proxy_protocol;$' "$S/etc/sites/shop")" == 2 ]] && grep -q 'listen 19443 ssl proxy_protocol;' "$S/etc/sites/shop" && ! grep -q 18443 "$S/etc/sites/shop" \
    && pass "another port, another address: the old port closed to the old address, the vhosts moved" || fail "pp move: $o / $(grep ufw "$S/calls.log")"
: > "$S/calls.log"
o=$(rip proxy 203.0.113.10)
[[ ! -f "$S/etc/cipi-proxy-protocol.port" ]] && ! grep -q proxy_protocol "$S/etc/sites/shop" && grep -q 'ufw delete allow from 10.0.0.9 to any port 19443' "$S/calls.log" && grep -qx 'real_ip_header X-Forwarded-For;' <<< "$(conf)" \
    && pass "from the PROXY protocol to a header: the port is closed and leaves the vhosts" || fail "pp to proxy: $o"
cmp -s "$S/etc/sites/shop" "$S/shop.before" && pass "the vhost is back byte for byte" || fail "pp vhost not restored"
rip proxy-protocol 10.0.0.5 --port=18443 >/dev/null; : > "$S/calls.log"
o=$(rip off)
[[ "$o" == *"real-ip is off"* && ! -f "$S/etc/cipi-proxy-protocol.port" && ! -f "$S/etc/conf.d/cipi-realip.conf" ]] && cmp -s "$S/etc/sites/shop" "$S/shop.before" && grep -q 'ufw delete allow from 10.0.0.5 to any port 18443' "$S/calls.log" \
    && pass "off: the port, the lines of every vhost and the firewall's rule are gone" || fail "pp off: $o"

if [[ -n "$REAL_NGINX" ]] && command -v curl >/dev/null 2>&1; then
    echo "--- requests through a real nginx"
    RC=$(PATH="${PATH#"$S/bin:"}" command -v curl)
    printf '%s\n' "server {" "    listen 80;" "    listen 127.0.0.2:18080;" "    server_name plain.test;" "    location / { default_type text/plain; return 200 \"\$remote_addr\\n\"; }" "}" > "$S/etc/sites/plain"
    "$S/bin/nginx" >/dev/null 2>&1; sleep 0.5
    if [[ -f "$S/nginx.pid" ]]; then
        get() { "$RC" -s --max-time 5 -H "Host: plain.test" "$@"; }
        [[ "$(get -H 'X-Forwarded-For: 198.51.100.9' http://127.0.0.1:18080/)" == 127.0.0.1 ]] && pass "real-ip off: a header says nothing" || fail "live off"
        rip proxy 127.0.0.1 >/dev/null
        [[ "$(get -H 'X-Forwarded-For: 198.51.100.9' http://127.0.0.1:18080/)" == 198.51.100.9 ]] && pass "from the proxy that is believed: the visitor's address" || fail "live trusted: $(get -H 'X-Forwarded-For: 198.51.100.9' http://127.0.0.1:18080/)"
        [[ "$(get -H 'X-Forwarded-For: 198.51.100.9, 127.0.0.1' http://127.0.0.1:18080/)" == 198.51.100.9 ]] && pass "a chain of proxies: the last address that is not a proxy's" || fail "live chain"
        [[ "$(get -H 'X-Forwarded-For: 6.6.6.6, 198.51.100.9' http://127.0.0.1:18080/)" == 198.51.100.9 ]] && pass "an address the visitor wrote in the header is not taken" || fail "live spoof"
        [[ "$(get --interface 127.0.0.2 -H 'X-Forwarded-For: 198.51.100.9' http://127.0.0.2:18080/)" == 127.0.0.2 ]] && pass "from anyone else: the address of the connection, the header is not read" || fail "live untrusted: $(get --interface 127.0.0.2 -H 'X-Forwarded-For: 198.51.100.9' http://127.0.0.2:18080/)"
        [[ "$(get http://127.0.0.1:18080/)" == 127.0.0.1 ]] && pass "no header: the address of the connection" || fail "live no header"
        rip proxy 127.0.0.1 --header=X-Real-IP >/dev/null
        [[ "$(get -H 'X-Real-IP: 203.0.113.77' -H 'X-Forwarded-For: 198.51.100.9' http://127.0.0.1:18080/)" == 203.0.113.77 ]] && pass "--header=X-Real-IP: that header, not the other" || fail "live x-real-ip"
        rip off >/dev/null
        # The PROXY protocol, in the vhosts as Cipi writes them.
        rip proxy-protocol 127.0.0.1 --port=18445 >/dev/null
        pp() {   # <port> <send the PROXY line: yes|no> <server name>
            python3 - "$1" "$2" "$3" <<'PY'
import socket, ssl, sys
port, send, name = int(sys.argv[1]), sys.argv[2] == "yes", sys.argv[3]
try:
    s = socket.create_connection(("127.0.0.1", port), timeout=5)
    if send:
        s.sendall(b"PROXY TCP4 198.51.100.9 203.0.113.1 51234 443\r\n")
    ctx = ssl.create_default_context(); ctx.check_hostname = False; ctx.verify_mode = ssl.CERT_NONE
    t = ctx.wrap_socket(s, server_hostname=name)
    t.sendall(("GET / HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n" % name).encode())
    data = b""
    while True:
        chunk = t.recv(4096)
        if not chunk: break
        data += chunk
    print(data.decode(errors="replace").split("\r\n\r\n", 1)[1].strip())
except Exception as e:
    print("refused: %s" % type(e).__name__)
PY
        }
        [[ "$(pp 18445 yes shop.test)" == "198.51.100.9 18445 shop" ]] && pass "the PROXY protocol's port, over TLS: the address the tunnel hands over" || fail "live pp: $(pp 18445 yes shop.test)"
        [[ "$(pp 18445 yes blog.test)" == "198.51.100.9 18445 blog" ]] && pass "every app on HTTPS answers there, by its name" || fail "live pp blog: $(pp 18445 yes blog.test)"
        [[ "$(pp 18445 no shop.test)" == refused:* ]] && pass "that port without the PROXY protocol: refused" || fail "live pp without: $(pp 18445 no shop.test)"
        [[ "$(pp 18444 no shop.test)" == "127.0.0.1 18444 shop" ]] && pass "443 is what it was: no PROXY protocol, the connection's address" || fail "live 443: $(pp 18444 no shop.test)"
        ! grep -qE '\[(emerg|alert|crit)\]' "$S/log/error.log" && pass "nothing critical in nginx's log" || fail "nginx log: $(grep -E '\[(emerg|alert|crit)\]' "$S/log/error.log" | head -2)"
        kill "$(cat "$S/nginx.pid")" 2>/dev/null; sleep 0.3
    else
        fail "nginx did not start: $(tail -3 "$S/log/error.log")"
    fi
else
    echo "  (no nginx or curl: no request is sent)"
fi

echo "--- the command, the panel, the help"
grep -q 'proxy|tunnel|fastly|bunny|cloudfront|url|proxy-protocol) realip_enable' "${LIB}/nginx.sh" && pass "cipi nginx real-ip sends the new sources to lib/realip.sh" || fail "dispatcher"
for c in 'real-ip sources --json' 'real-ip proxy \*' 'real-ip tunnel' 'real-ip fastly' 'real-ip bunny' 'real-ip cloudfront' 'real-ip url \*' 'real-ip proxy-protocol \*'; do
    grep -q "/usr/local/bin/cipi nginx ${c}" "${LIB}/cipi-api-sudoers.sh" || fail "panel may not run: nginx ${c}"
done
pass "the panel may run every source"
grep -q 'sub+=" sources proxy tunnel fastly bunny cloudfront url proxy-protocol --header= --port= --json"' "${LIB}/completion.sh" && pass "completion" || fail "completion"
for c in 'real-ip sources' 'real-ip proxy <ip>' 'real-ip tunnel' 'real-ip fastly' 'real-ip url' 'real-ip proxy-protocol'; do grep -q "_help_cmd \"cipi nginx ${c}" "${ROOT}/cipi" || fail "help: ${c}"; done
pass "cipi help nginx names every source"
grep -q 'lib/realip.sh\|realip.sh' "${LIB}/self-update.sh" "${ROOT}/setup.sh" 2>/dev/null || grep -q 'cp -r\|cp -a\|rsync' "${LIB}/self-update.sh" && pass "the file is installed with the others" || fail "realip.sh not installed"

echo ""
echo "Result: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
