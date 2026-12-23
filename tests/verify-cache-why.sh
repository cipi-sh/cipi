#!/bin/bash
# The page cache says why a request skipped it (#647): X-Cache-Skip, next to
# X-Cache-Status: BYPASS.
#  A map of the app's own (cipi_cache_why_<app>, in its zone file) reads the
#  variables that already decide: auth, cookie, uri, exclude, args — the first
#  that applies. Nothing without a BYPASS: a hit, a miss, a static file.
#  Migration 6.0.5 gives it to the apps whose cache was on: the zone, and one
#  line of the vhost.
# perl stands in for PCRE. With an nginx installed, a real one answers in front
# of a small upstream and the headers are read with curl.
# cache.sh and common.sh are real; every command runs under set -euo pipefail.
# Run from repo root: bash tests/verify-cache-why.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
UP_PID=""; NGX_PID=""
cleanup() { [[ -n "$UP_PID" ]] && kill "$UP_PID" 2>/dev/null; [[ -n "$NGX_PID" ]] && kill "$NGX_PID" 2>/dev/null; sleep 0.2; rm -rf "${TMP:?}"; }
trap cleanup EXIT
echo "=== The page cache: why a request skipped it ==="
for c in jq perl python3 curl; do command -v "$c" >/dev/null 2>&1 || { echo "  (${c} not installed)"; exit 1; }; done
M="${LIB}/migrations/6.0.5.sh"
for f in "${LIB}/cache.sh" "$M"; do bash -n "$f" && pass "${f##*/} parses" || fail "${f##*/} parse"; done

S="${TMP}/s"; mkdir -p "$S/cfg" "$S/log" "$S/conf.d" "$S/cache" "$S/up" "$S/static"
# shop has rules of its own, all three kinds; blog has none. Octane: a proxy cache, which a real nginx can be given here.
cat > "$S/cfg/apps.json" <<'JSON'
{"shop":{"domain":"shop.test","octane":"swoole","octane_port":8000,"page_cache":{"enabled":true,"exclude":["/cart*"],"cookies":["wmc_current_currency"],"params":["aff_id"]}},
 "blog":{"domain":"blog.test","octane":"swoole","octane_port":8001,"page_cache":{"enabled":true}}}
JSON
printf 'user %s;\n' "$(id -un)" > "$S/nginx-user.conf"
read -r PN PU <<< "$(python3 -c 'import socket
s=[socket.socket() for _ in range(2)]
[x.bind(("127.0.0.1",0)) for x in s]
print(*[x.getsockname()[1] for x in s])')"
printf '%s\n' \
    "export CIPI_LIB='${LIB}' CIPI_CONFIG='$S/cfg' CIPI_LOG='$S/log'" \
    "export CACHE_CONF_DIR='$S/conf.d' CACHE_ROOT='$S/cache' CACHE_NGINX_CONF='$S/nginx-user.conf'" \
    'RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=' \
    "source '${LIB}/common.sh' 2>/dev/null" \
    "vault_read() { cat '$S/cfg/'\"\$1\" 2>/dev/null || echo '{}'; }" \
    "app_exists() { jq -e --arg a \"\$1\" 'has(\$a)' '$S/cfg/apps.json' >/dev/null 2>&1; }" \
    "app_get() { jq -r --arg a \"\$1\" --arg k \"\$2\" '.[\$a][\$k] // empty' '$S/cfg/apps.json'; }" \
    "source '${LIB}/cache.sh'" \
    '# As the cipi binary runs every command.' 'set -euo pipefail' > "$S/h.sh"
for a in shop blog; do
    bash -c "source '$S/h.sh'; cache_render $a; printf '%s' \"\$CACHE_PROXY_BLOCK\" > '$S/$a.block'; printf '%s' \"\$CACHE_HEADER_LINE\" > '$S/$a.header'" >/dev/null 2>&1 || fail "cache_render ${a}"
done
ZS="$S/conf.d/cipi-cache-shop.conf"; ZB="$S/conf.d/cipi-cache-blog.conf"

echo "--- what Cipi writes"
printf '    add_header X-Cache-Status $upstream_cache_status always;\n    add_header X-Cache-Skip $cipi_cache_why_shop always;\n' | cmp -s - "$S/shop.header" \
    && pass "two headers at server level: X-Cache-Status, and X-Cache-Skip from the app's own map" || fail "header: $(cat "$S/shop.header")"
src() { sed -n "s/^map \"\(.*\)\" \$cipi_cache_why_$1 {\$/\1/p" "$2"; }
[[ "$(src shop "$ZS")" == '${upstream_cache_status}:${cipi_cache_skip_auth}${cipi_cache_skip_cookie}${cipi_cache_own_cookie_shop}${cipi_cache_skip_uri}${cipi_cache_skip_shop}${cipi_cache_skip_args_shop}' ]] \
    && pass "an app with rules of its own: the map reads them with the server's" || fail "shop map: $(src shop "$ZS")"
[[ "$(src blog "$ZB")" == '${upstream_cache_status}:${cipi_cache_skip_auth}${cipi_cache_skip_cookie}0${cipi_cache_skip_uri}0${cipi_cache_skip_args}' ]] \
    && pass "an app without: the server's alone, a 0 where its own would be" || fail "blog map: $(src blog "$ZB")"
# Every variable that keeps a request out of the cache is one the map reads: a rule added to cache_render and not here would be a BYPASS with no reason.
for a in shop blog; do
    z="$S/conf.d/cipi-cache-$a.conf"
    for v in $(sed -n 's/^ *proxy_cache_bypass \(.*\);$/\1/p' "$S/$a.block" | tr ' ' '\n' | grep -v http_upgrade); do
        [[ "$(src "$a" "$z")" == *"\${${v#\$}}"* ]] || fail "${a}: ${v} skips the cache and has no word"
    done
done
pass "every variable of proxy_cache_bypass has its word (a WebSocket's upgrade apart)"

mapfile -t RULES < <(awk '/cipi_cache_why_shop/ { f = 1; next } f && /^}/ { exit } f && /~/ { sub(/^ *~/, ""); sub(/;$/, ""); print }' "$ZS")
(( ${#RULES[@]} == 5 )) || fail "rules: ${#RULES[@]}"
why() {   # what nginx answers: the first rule that matches
    local r
    for r in "${RULES[@]}"; do perl -e 'exit(($ARGV[1] =~ /$ARGV[0]/) ? 0 : 1)' "${r% *}" "$1" && { echo "${r##* }"; return; }; done
    echo "-"
}
bad=0
#        auth cookie own uri exclude args
while read -r value want; do [[ "$(why "$value")" == "$want" ]] || { bad=1; fail "${value}: $(why "$value"), not ${want}"; }; done <<'EOT'
BYPASS:100000 auth
BYPASS:010000 cookie
BYPASS:001000 cookie
BYPASS:000100 uri
BYPASS:000010 exclude
BYPASS:000001 args
BYPASS:111111 auth
BYPASS:011111 cookie
BYPASS:000111 uri
BYPASS:000011 exclude
BYPASS:000000 -
HIT:010000 -
MISS:000000 -
:010000 -
EOT
(( bad == 0 )) && pass "one word, the first that applies: auth, cookie (Cipi's or the app's), uri, exclude, args; none without a BYPASS"

REAL_NGINX=$(command -v nginx 2>/dev/null || true)
if [[ -n "$REAL_NGINX" ]]; then
    echo "--- a real nginx"
    printf '%s\n' 'import sys, http.server' \
        'class H(http.server.BaseHTTPRequestHandler):' \
        '    def log_message(self, *a): pass' \
        '    def do_GET(self):' \
        '        self.send_response(200); self.send_header("Content-Type", "text/html"); self.send_header("Content-Length", "2"); self.end_headers(); self.wfile.write(b"ok")' \
        '    do_POST = do_GET' \
        'http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()' > "$S/up/up.py"
    python3 "$S/up/up.py" "$PU" >/dev/null 2>&1 & UP_PID=$!
    echo 'body{}' > "$S/static/style.css"
    {
        [[ "$(id -u)" -eq 0 ]] && echo "user root;"
        echo "pid $S/nginx.pid; error_log $S/nginx-error.log; worker_processes 1; events { worker_connections 64; }"
        echo "http { access_log off; proxy_temp_path $S/ptmp; client_body_temp_path $S/btmp; fastcgi_temp_path $S/ftmp; uwsgi_temp_path $S/utmp; scgi_temp_path $S/stmp;"
        echo "  include $S/conf.d/*.conf;"
        for a in shop blog; do
            echo "  server { listen 127.0.0.1:${PN}; server_name ${a}.test; root $S/static;"
            cat "$S/${a}.header"
            echo '    location / { try_files $uri @octane; }'
            echo "    location @octane { proxy_set_header Host \$host; proxy_pass http://127.0.0.1:${PU};"
            cat "$S/${a}.block"
            echo "    } }"
        done
        echo "}"
    } > "$S/nginx.conf"
    if "$REAL_NGINX" -t -c "$S/nginx.conf" >"$S/nginx-t.log" 2>&1; then
        pass "nginx -t takes the maps and both headers"
        "$REAL_NGINX" -c "$S/nginx.conf" >/dev/null 2>&1; sleep 0.4; NGX_PID=$(cat "$S/nginx.pid" 2>/dev/null || true)
        # "<X-Cache-Status> <X-Cache-Skip>", a - for a header that is not there.
        h() { local host="$1" path="$2"; shift 2; curl -s --noproxy '*' -o /dev/null -D - -H "Host: ${host}" "$@" "http://127.0.0.1:${PN}${path}" | tr -d '\r' \
            | awk 'BEGIN { s = "-"; w = "-" } tolower($1) == "x-cache-status:" { s = $2 } tolower($1) == "x-cache-skip:" { w = $2 } END { print s, w }'; }
        is() { local want="$1" what="$2" got; shift 2; got=$(h "$@"); [[ "$got" == "$want" ]] && pass "$what" || fail "${what}: ${got}, not ${want}"; }
        is "MISS -" "a page asked for the first time: MISS, no reason" shop.test /page
        is "HIT -" "… and then: HIT, no reason" shop.test /page
        is "BYPASS cookie" "a signed-in visitor: cookie" shop.test /page -H 'Cookie: wordpress_logged_in_x=1'
        is "BYPASS cookie" "a cookie the app named: cookie" shop.test /page -H 'Cookie: wmc_current_currency=EUR'
        is "HIT -" "… which is no reason for an app that did not name it" shop.test /page -H 'Cookie: _ga=1'
        is "BYPASS uri" "the back office: uri" shop.test /wp-admin/post.php
        is "BYPASS uri" "… with a query string too" shop.test '/wp-admin/post.php?post=1'
        is "BYPASS exclude" "a path the app excluded: exclude" shop.test /cart/checkout
        is "BYPASS args" "a query string: args" shop.test '/page?color=red'
        is "MISS -" "the app's own tracking parameter: cached, no reason" shop.test '/page?aff_id=1'
        is "BYPASS auth" "an Authorization header: auth, before the rest" shop.test '/cart?x=1' -H 'Authorization: Bearer x' -H 'Cookie: PHPSESSID=1'
        is "- -" "a static file, whatever cookies come with it: neither header" shop.test /style.css -H 'Cookie: PHPSESSID=1'
        is "- -" "a POST: neither, nginx caches GET and HEAD alone" shop.test /page -X POST -d a=1
        is "BYPASS args" "an app with no rules of its own: args for the same link" blog.test '/page?aff_id=1'
        is "MISS -" "… and a page where the other app excludes one" blog.test /cart/checkout
        is "BYPASS cookie" "… its visitors' sessions: cookie" blog.test /page -H 'Cookie: laravel_session=1'
    else
        fail "nginx -t: $(cat "$S/nginx-t.log")"
    fi
else
    echo "  (nginx not installed: the headers are not read from a real one)"
fi

echo "--- migration 6.0.5: the apps whose cache was on"
MG="$TMP/mg"; mkdir -p "$MG/bin" "$MG/cfg" "$MG/log" "$MG/root" "$MG/new/sites" "$MG/new/confd" "$MG/old" "$MG/custom"
printf 'user %s;\n' "$(id -un)" > "$MG/nginx.conf"
# W is the folder of one run: its vhosts, its zones, what was called, what nginx refuses.
cat > "$MG/bin/nginx" <<'EOF'
#!/bin/bash
echo "nginx $*" >> "$W/calls.log"
[[ -f "$W/refuse" ]] && exit 1
# refuse-after: only what the migration has just written is refused.
[[ -f "$W/refuse-after" ]] && grep -rqs 'X-Cache-Skip' "$W/sites" && { echo 'nginx: [emerg] unknown variable' >&2; exit 1; }
exit 0
EOF
printf '%s\n' '#!/bin/bash' 'echo "systemctl $*" >> "$W/calls.log"' > "$MG/bin/systemctl"
printf '%s\n' '#!/bin/bash' 'echo box' > "$MG/bin/hostname"
chmod +x "$MG/bin/"*
# shop: PHP-FPM, rules of its own; fast: Octane; off: its cache off; spa: Node.
cat > "$MG/cfg/apps.json" <<'JSON'
{"shop":{"php":"8.5","domain":"shop.test","custom":"true","page_cache":{"enabled":true,"exclude":["/cart*"],"cookies":["wmc_current_currency"],"params":["aff_id"]}},
 "fast":{"php":"8.5","domain":"fast.test","octane":"frankenphp","octane_port":"8101","page_cache":{"enabled":true}},
 "off":{"php":"8.5","domain":"off.test","page_cache":{"enabled":false}},
 "spa":{"php":"8.5","domain":"spa.test","runtime":"node","page_cache":{"enabled":true}}}
JSON
cat > "$MG/h.sh" <<EOF
export CIPI_LIB="${LIB}" CIPI_CONFIG="$MG/cfg" CIPI_LOG="$MG/log" PATH="$MG/bin:\$PATH" W="$MG"
export CACHE_CONF_DIR="$MG/new/confd" CACHE_ROOT="$MG/root" CACHE_NGINX_CONF="$MG/nginx.conf" CACHE_SITES_DIR="$MG/new/sites"
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
source "${LIB}/common.sh" 2>/dev/null
vault_read() { cat "$MG/cfg/\$1"; }
ensure_apps_json_api_access() { :; }; _ensure_nginx_octane_map() { :; }; app_log_dir_ensure() { :; }; app_log_links_default() { :; }
source "${LIB}/routes.sh"; source "${LIB}/app.sh"; source "${LIB}/cache.sh"
eval "\$(declare -f _create_nginx_vhost _create_nginx_vhost_http _nginx_vhost_tls | sed 's|/etc/nginx/sites-available/|$MG/new/sites/|g')"
_nginx_custom_dir() { echo "$MG/custom"; }
EOF
for a in shop fast off; do bash -c "source '$MG/h.sh'; _create_nginx_vhost $a $a.test 8.5" >/dev/null 2>&1; done
printf 'server { server_name spa.test; }\n' > "$MG/new/sites/spa"
grep -q 'X-Cache-Skip \$cipi_cache_why_shop' "$MG/new/sites/shop" && grep -q 'X-Cache-Skip \$cipi_cache_why_fast' "$MG/new/sites/fast" && ! grep -q 'X-Cache' "$MG/new/sites/off" && pass "the vhosts as Cipi writes them now, made for the test" || fail "new vhosts: $(grep -rn 'X-Cache' "$MG/new/sites")"
# As 6.0.4 wrote them: no such line, no such map (nor the empty line before it).
cp -Rp "$MG/new/sites" "$MG/new/confd" "$MG/old/"
sed -i '/add_header X-Cache-Skip /d' "$MG/old/sites/"*
for a in shop fast; do
    awk '/^map .* \$cipi_cache_why_/ { exit } { if (NR > 1) print held; held = $0 } END { if (held != "") print held }' "$MG/new/confd/cipi-cache-$a.conf" > "$MG/old/confd/cipi-cache-$a.conf"
done
run=0
setup() { run=$((run + 1)); W="$MG/run${run}"; mkdir -p "$W/log"; cp -Rp "$MG/old/sites" "$MG/old/confd" "$W/"; : > "$W/calls.log"; }
migrate() {   # as self-update runs a migration: a child bash under set -euo pipefail
    env -i PATH="$MG/bin:$(dirname "$BASH"):/usr/local/bin:/usr/bin:/bin" HOME="$MG" W="$W" CIPI_LIB="$LIB" CIPI_CONFIG="${1:-$MG/cfg}" CIPI_LOG="$W/log" \
        CACHE_CONF_DIR="$W/confd" CACHE_ROOT="$MG/root" CACHE_NGINX_CONF="$MG/nginx.conf" CACHE_SITES_DIR="$W/sites" "$BASH" -c 'set -euo pipefail; "$0" "$1"' "$BASH" "$M" 2>&1
}
same() { diff -r "$MG/$1/sites" "$W/sites" >/dev/null && diff -r "$MG/$1/confd" "$W/confd" >/dev/null; }
calls() { grep -c "$1" "$W/calls.log" 2>/dev/null || true; }
setup; ! same new && same old && chmod 640 "$W/sites/shop"; out=$(migrate); rc=$?
[[ $rc -eq 0 && "$out" == *"Migration 6.0.5 complete" ]] && same new && pass "every file is what Cipi writes now, byte for byte: shop and fast have the header, off and spa are as they were" || fail "migrate rc=${rc}: ${out} $(diff -r "$MG/new/sites" "$W/sites"; diff -r "$MG/new/confd" "$W/confd")"
[[ "$(stat -c %a "$W/sites/shop")" == 640 ]] && pass "a vhost keeps its mode" || fail "mode: $(stat -c %a "$W/sites/shop")"
[[ "$(calls 'nginx -t')" == 2 && "$(calls 'systemctl reload nginx')" == 1 && "$(tail -n 1 "$W/calls.log")" == 'systemctl reload nginx' && "$out" == *"X-Cache-Skip says why a page is not cached — "* ]] && grep -q 'MIGRATION 6.0.5: X-Cache-Skip' "$W/log/cipi.log" \
    && pass "nginx -t before and after, one reload, said and logged" || fail "calls: $(cat "$W/calls.log")"
: > "$W/calls.log"; out=$(migrate); rc=$?
[[ $rc -eq 0 && ! -s "$W/calls.log" && "$out" == *"nothing to write"* ]] && same new && pass "run again: nothing written, nginx not asked" || fail "again rc=${rc}: ${out}"
setup; touch "$W/refuse"; out=$(migrate); rc=$?
[[ $rc -eq 0 && "$out" == *"nginx -t fails before anything is written"* && "$(calls 'systemctl')" == 0 ]] && same old && pass "nginx failing already: nothing written, the update goes on" || fail "refuse rc=${rc}: ${out}"
setup; touch "$W/refuse-after"; out=$(migrate); rc=$?
[[ $rc -eq 0 && "$out" == *"every file was put back as it was"* && "$(calls 'systemctl')" == 0 ]] && same old && pass "nginx refuses the header: every file back as it was, no reload, the update goes on" || fail "refuse-after rc=${rc}: ${out} $(diff -r "$MG/old/sites" "$W/sites"; diff -r "$MG/old/confd" "$W/confd")"
setup; mv "$W/sites/shop" "$W/elsewhere"; ln -s "$W/elsewhere" "$W/sites/shop"; out=$(migrate); rc=$?
[[ $rc -eq 0 && -L "$W/sites/shop" ]] && cmp -s "$W/elsewhere" "$MG/old/sites/shop" && cmp -s "$W/sites/fast" "$MG/new/sites/fast" && pass "a vhost that is a link: not followed; the other apps have theirs" || fail "link rc=${rc}: ${out}"
setup; mkdir -p "$MG/empty"; out=$(migrate "$MG/empty"); rc=$?
[[ $rc -eq 0 && "$out" == *"no apps"*"complete" ]] && same old && pass "a server with no apps: nothing to do" || fail "no apps rc=${rc}: ${out}"

echo "--- the rest"
grep -q 'X-Cache-Skip says which rule: auth, cookie, uri, exclude or args' "${ROOT}/cipi" && pass "cipi help cache says it" || fail "help"

echo
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
