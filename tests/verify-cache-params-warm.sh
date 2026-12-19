#!/bin/bash
# Cipi 6.0.0 — the page cache: an app's own tracking parameters (#647, the
# second half) and warming after the cache is emptied (cache-wp #26).
#  params. `cipi cache <app> params [add|remove|set <name>…]`: a parameter that
#   does not change the page (an affiliate id). A link made of tracking
#   parameters only — the server's and the app's — is cached as the page
#   without them. The server's maps are for every app, so an app that names
#   parameters gets three maps of its own (skip, tracking-only, key).
#  warm. `cipi cache <app> warm on [--max=30] | off | now`: after a deploy, a
#   clear or a purge, Cipi asks this server for the home page and the
#   sitemap's pages (or the exact pages purged), one at a time.
# With an nginx installed, the maps and the cache block Cipi writes are loaded
# by a real nginx in front of a small upstream that counts what reaches it.
# cache.sh and common.sh are real; every command runs under set -euo pipefail.
# Run from repo root: bash tests/verify-cache-params-warm.sh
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
echo "=== The page cache: an app's own tracking parameters, and warming ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
for f in cache.sh common.sh completion.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done

S="${TMP}/s"; mkdir -p "$S/cfg" "$S/log" "$S/conf.d" "$S/cache" "$S/up"
# Two Laravel apps on Octane: the page cache of such an app is a proxy cache, which a real nginx can be given here.
echo '{"shop":{"domain":"shop.test","octane":"swoole","octane_port":8000,"page_cache":{"enabled":false}},"blog":{"domain":"blog.test","octane":"swoole","octane_port":8001,"page_cache":{"enabled":true}}}' > "$S/cfg/apps.json"
printf 'user root;\n' > "$S/nginx-user.conf"
read -r PN PU <<< "$(python3 -c 'import socket
s=[socket.socket() for _ in range(2)]
[x.bind(("127.0.0.1",0)) for x in s]
print(*[x.getsockname()[1] for x in s])')"
printf '%s\n' \
    "export CIPI_LIB='${LIB}' CIPI_CONFIG='$S/cfg' CIPI_LOG='$S/log'" \
    "export CACHE_CONF_DIR='$S/conf.d' CACHE_ROOT='$S/cache' CACHE_NGINX_CONF='$S/nginx-user.conf' CACHE_WARM_HTTP_PORT='$PN' CACHE_WARM_PAUSE=0 CACHE_WARM_SYNC=1 CACHE_TRASH_SYNC=1" \
    'RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=' \
    "source '${LIB}/common.sh' 2>/dev/null" \
    "vault_read() { cat '$S/cfg/'\"\$1\" 2>/dev/null || echo '{}'; }" "vault_write() { cat > '$S/cfg/'\"\$1\".w && mv -f '$S/cfg/'\"\$1\".w '$S/cfg/'\"\$1\"; }" \
    "app_exists() { jq -e --arg a \"\$1\" 'has(\$a)' '$S/cfg/apps.json' >/dev/null 2>&1; }" \
    "app_get() { jq -r --arg a \"\$1\" --arg k \"\$2\" '.[\$a][\$k] // empty' '$S/cfg/apps.json'; }" \
    "app_tls_files() { return 1; }" "ensure_apps_json_api_access() { :; }" "log_action() { echo \"\$*\" >> '$S/actions.log'; }" \
    "source '${LIB}/cache.sh'" \
    "_cache_apply() { local a=\"\$1\" f=\"\$2\"; shift 2; echo \"apply \$a \$f\" >> '$S/apply.log'; vault_read apps.json | jq --arg a \"\$a\" \"\$@\" \".[\\\$a].page_cache = ((.[\\\$a].page_cache // {}) | \$f)\" | vault_write apps.json; }" \
    "_cache_need_supported() { :; }" \
    '# As the cipi binary runs every command.' 'set -euo pipefail' > "$S/h.sh"
H="source '$S/h.sh';"
fn() { bash -c "$H \"\$@\"" _ "$@" 2>&1 < /dev/null; }
fnq() { bash -c "$H \"\$@\"" _ "$@" 2>/dev/null < /dev/null; }

echo "--- a parameter's name, and the command"
for n in aff_id ref partner-id _x A1b "$(printf 'x%.0s' {1..64})"; do [[ "$(fn cache_param_normalize "$n")" == "$n" ]] || fail "not taken: $n"; done
pass "taken: letters, digits, _ and -, 64 characters"
for n in '' 'a b' 'a=b' 'a|b' 'a)' 'a.*' '1abc' "$(printf 'x%.0s' {1..65})" 'a$' 'a;b' 'a"b' 'utm_[a-z]+'; do fn cache_param_normalize "$n" >/dev/null && fail "taken, should not be: '$n'"; done
pass "refused: a space, = | ) . * \$ ; \", a regular expression, a digit first, 65 characters"
o=$(fn _cache_params_cmd shop add aff_id,ref partner-id); [[ "$o" == *"aff_id ref partner-id"*"when the cache is turned on"* ]] && jq -e '.shop.page_cache.params == ["aff_id", "ref", "partner-id"]' "$S/cfg/apps.json" >/dev/null && pass "params add (the cache off: kept for when it is on)" || fail "add: $o"
o=$(fn _cache_params_cmd shop add 'a|b'); [[ "$o" == *"is not the name of a parameter"* ]] && jq -e '.shop.page_cache.params | length == 3' "$S/cfg/apps.json" >/dev/null && pass "a name that is not one: refused, nothing changes" || fail "bad add: $o"
o=$(fn _cache_params_cmd shop remove ref); jq -e '.shop.page_cache.params == ["aff_id", "partner-id"]' "$S/cfg/apps.json" >/dev/null && pass "params remove" || fail "remove: $o"
j=$(fnq _cache_params_cmd shop list --json); jq -e '.app == "shop" and .params == ["aff_id", "partner-id"] and .params_max == 20 and .enabled == false' <<< "$j" >/dev/null && [[ "$(fn _cache_params_cmd shop)" == *"Of its own:"*"aff_id partner-id"*"Never one the page reads"* ]] && pass "params --json, and in words — with the warning about parameters the page reads" || fail "list: $j"
o=$(fn _cache_params_cmd shop set "$(seq -s, -f 'p%g' 1 21)"); [[ "$o" == *"Too many parameters — 20 at most"* ]] && pass "more than 20: refused" || fail "max: $o"
o=$(fn _cache_params_cmd blog add aff_id); grep -q 'apply blog .params = \$pm' "$S/apply.log" && jq -e '.blog.page_cache.params == ["aff_id"]' "$S/cfg/apps.json" >/dev/null && pass "with the cache on: the vhost is written again through the same path as every other cache setting" || fail "apply: $o"
fn _cache_params_cmd blog remove --all >/dev/null; jq -e '.blog.page_cache.params == []' "$S/cfg/apps.json" >/dev/null && pass "remove --all" || fail "remove all"
fn _cache_params_cmd shop set aff_id >/dev/null

echo "--- what nginx reads"
jq '.shop.page_cache.enabled = true' "$S/cfg/apps.json" > "$S/cfg/a.n" && mv "$S/cfg/a.n" "$S/cfg/apps.json"
fn bash -c "$H cache_render shop; printf '%s' \"\$CACHE_PROXY_BLOCK\" > '$S/shop.block'; cache_render blog; printf '%s' \"\$CACHE_PROXY_BLOCK\" > '$S/blog.block'" >/dev/null
Z="$S/conf.d/cipi-cache-shop.conf"
grep -q 'map $args $cipi_cache_skip_args_shop {' "$Z" && grep -q 'map $args $cipi_cache_tracking_only_shop {' "$Z" && grep -q 'map $cipi_cache_tracking_only_shop $cipi_cache_key_uri_shop {' "$Z" && grep -q '|aff_id)=' "$Z" && grep -q 'utm_\[a-z0-9_\]+|' "$Z" \
    && pass "an app with parameters of its own gets three maps: the server's list with its own added" || fail "zone: $(cat "$Z")"
grep -q 'proxy_cache_key "$scheme$request_method$host$cipi_cache_key_uri_shop";' "$S/shop.block" && grep -q 'proxy_cache_bypass $cipi_cache_skip_cookie $cipi_cache_skip_uri $cipi_cache_skip_args_shop $cipi_cache_skip_auth' "$S/shop.block" \
    && pass "its vhost keys and skips by them" || fail "block: $(cat "$S/shop.block")"
grep -q 'proxy_cache_key "$scheme$request_method$host$cipi_cache_key_uri";' "$S/blog.block" && grep -q ' $cipi_cache_skip_args ' "$S/blog.block" && ! grep -q 'skip_args_blog' "$S/conf.d/cipi-cache-blog.conf" \
    && pass "an app without keeps the server's maps: nothing changes for it" || fail "blog block: $(cat "$S/blog.block")"

REAL_NGINX=$(command -v nginx 2>/dev/null || true)
if [[ -n "$REAL_NGINX" ]]; then
    echo "--- a real nginx in front of an upstream that counts"
    printf '%s\n' 'import sys, http.server' \
        'class H(http.server.BaseHTTPRequestHandler):' \
        '    n = 0' \
        '    def log_message(self, *a): pass' \
        '    def do_GET(self):' \
        '        H.n += 1' \
        '        host = self.headers.get("Host", "").split(":")[0]' \
        '        open(sys.argv[2] + "/hits.log", "a").write("%s %s %s\n" % (host, self.path, self.headers.get("User-Agent", "-")))' \
        '        if self.path == "/sitemap.xml" and host == "shop.test":' \
        '            body = "<?xml version=\"1.0\"?><urlset><url><loc>https://shop.test/a/</loc></url><url><loc>https://shop.test/b/</loc></url><url><loc>https://other.test/x/</loc></url><url><loc>https://shop.test/c/?page=2</loc></url><url><loc>https://shop.test/d/</loc></url></urlset>"' \
        '        elif self.path.startswith("/private"):' \
        '            self.send_response(200); self.send_header("Cache-Control", "no-store"); self.send_header("Content-Length", "1"); self.end_headers(); self.wfile.write(b"x"); return' \
        '        elif self.path.startswith("/sitemap") or self.path.startswith("/wp-sitemap"):' \
        '            self.send_response(404); self.send_header("Content-Length", "0"); self.end_headers(); return' \
        '        else:' \
        '            body = "page %s #%d" % (self.path, H.n)' \
        '        b = body.encode(); self.send_response(200); self.send_header("Content-Type", "text/html"); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)' \
        'http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()' > "$S/up/up.py"
    python3 "$S/up/up.py" "$PU" "$S/up" >/dev/null 2>&1 & UP_PID=$!
    {
        echo "user root; pid $S/nginx.pid; error_log $S/nginx-error.log; worker_processes 1; events { worker_connections 64; }"
        echo "http { access_log off; proxy_temp_path $S/ptmp; client_body_temp_path $S/btmp; fastcgi_temp_path $S/ftmp; uwsgi_temp_path $S/utmp; scgi_temp_path $S/stmp;"
        echo "  include $S/conf.d/*.conf;"
        for a in shop blog; do
            echo "  server { listen 127.0.0.1:${PN}; server_name ${a}.test;"
            echo '    add_header X-Cache-Status $upstream_cache_status always;'
            echo "    location / { proxy_set_header Host \$host; proxy_pass http://127.0.0.1:${PU};"
            cat "$S/${a}.block"
            echo "    } }"
        done
        echo "}"
    } > "$S/nginx.conf"
    if "$REAL_NGINX" -t -c "$S/nginx.conf" >"$S/nginx-t.log" 2>&1; then
        pass "nginx -t takes the maps and the cache block Cipi writes"
        "$REAL_NGINX" -c "$S/nginx.conf" >/dev/null 2>&1; sleep 0.4; NGX_PID=$(cat "$S/nginx.pid" 2>/dev/null || true)
        st() { curl -s --noproxy '*' -o "$S/body" -D - -H "Host: $1" "http://127.0.0.1:${PN}$2" | tr -d '\r' | awk 'tolower($1) == "x-cache-status:" { print $2 }'; }
        a=$(st shop.test /page); b=$(st shop.test /page); [[ "$a" == MISS && "$b" == HIT ]] && pass "a page: asked once of the app, then served from the cache" || fail "plain: $a $b"
        a=$(st shop.test '/page?aff_id=123'); body1=$(cat "$S/body"); b=$(st shop.test '/page?aff_id=999'); body2=$(cat "$S/body"); c=$(st shop.test '/page?utm_source=news&aff_id=7'); d=$(st shop.test '/page?fbclid=AbC')
        [[ "$a" == MISS && "$b" == HIT && "$c" == HIT && "$d" == HIT && "$body1" == "$body2" ]] && pass "a link with the app's own parameter: one copy for every value of it — with the server's parameters, or alone" || fail "params: $a $b $c $d"
        a=$(st shop.test '/page?aff_id=1&color=red'); b=$(st shop.test '/page?color=red'); [[ "$a" == BYPASS && "$b" == BYPASS ]] && pass "a parameter that is not a tracking one, with or without it: PHP answers, nothing is kept" || fail "other param: $a $b"
        a=$(st shop.test '/page?aff_id=<script>'); [[ "$a" == BYPASS ]] && pass "a value that is not what a tracking parameter carries: not cached" || fail "value: $a"
        a=$(st blog.test '/page?aff_id=1'); b=$(st blog.test '/page?utm_source=x'); st blog.test '/page?utm_source=y' >/dev/null; [[ "$a" == BYPASS && "$b" == MISS ]] && pass "another app, without that parameter: its links are query strings like any other" || fail "blog: $a $b"

        echo "--- warming"
        o=$(fn _cache_warm_cmd shop on --max=4); [[ "$o" == *"up to 4 pages"* ]] && jq -e '.shop.page_cache | .warm == true and .warm_max == 4' "$S/cfg/apps.json" >/dev/null && pass "warm on --max=4" || fail "warm on: $o"
        o=$(fn _cache_warm_cmd shop on --max=500); [[ "$o" == *"--max is 1 to 200"* ]] && pass "--max out of range: refused" || fail "warm max: $o"
        [[ "$(fn cache_warm_urls shop 10 | paste -sd' ')" == "/ /a/ /b/ /d/" ]] && pass "the pages to ask for: the home page and the sitemap's — not another site's, not one with a query string" || fail "urls: $(fn cache_warm_urls shop 10 | paste -sd' ')"
        : > "$S/up/hits.log"; n=$(fnq cache_clear shop); o=$(fnq cache_after_deploy shop)
        [[ "$o" == *"asked for again in the background"* ]] && pass "after a deploy: the cache is emptied, and said to be warming" || fail "after deploy: $o"
        grep -q '^shop.test / cipi-cache-warm$' "$S/up/hits.log" && grep -q '^shop.test /a/ cipi-cache-warm$' "$S/up/hits.log" && grep -q '^shop.test /b/ cipi-cache-warm$' "$S/up/hits.log" && grep -q '^shop.test /d/ cipi-cache-warm$' "$S/up/hits.log" \
            && pass "the app was asked for its home page and its sitemap's pages, by cipi-cache-warm, as its own domain" || fail "warm hits: $(cat "$S/up/hits.log")"
        a=$(st shop.test /); b=$(st shop.test /a/); c=$(st shop.test /d/); [[ "$a" == HIT && "$b" == HIT && "$c" == HIT ]] && pass "the first visitor after the deploy gets the cached page" || fail "warmed: $a $b $c"
        fnq cache_clear shop >/dev/null; r=$(fnq cache_warm shop); [[ "$r" == "4 4" ]] && pass "warm now: 4 asked, 4 cached — the limit is kept" || fail "warm count: $r"
        fnq cache_clear shop >/dev/null; r=$(fnq cache_warm shop /private /e/); [[ "$r" == "2 1" ]] && [[ "$(st shop.test /e/)" == HIT ]] && pass "given pages (a purge): those exact ones; a page that says no-store is asked for and not counted as cached" || fail "warm paths: $r"
        o=$(fn _cache_warm_cmd shop now); [[ "$o" == *"Asked for 4 page(s) of 'shop': 4 are in the cache now"* ]] && j=$(fnq _cache_warm_cmd shop now --json) && jq -e '.asked == 4 and .cached == 4' <<< "$j" >/dev/null && pass "cipi cache <app> warm now, in words and --json" || fail "warm now: $o"
        : > "$S/up/hits.log"; fn _cache_clear_cmd shop >/dev/null; grep -q 'cipi-cache-warm' "$S/up/hits.log" && pass "cipi cache <app> clear warms too" || fail "clear warm"
        : > "$S/up/hits.log"; st shop.test /blog/post/ >/dev/null; fn _cache_purge_cmd shop /blog/post/ '/news/*' >/dev/null
        [[ "$(grep -c 'cipi-cache-warm' "$S/up/hits.log")" == 1 ]] && grep -q '^shop.test /blog/post/ cipi-cache-warm' "$S/up/hits.log" && pass "a purge warms the exact pages purged — a /section/* cannot be asked for" || fail "purge warm: $(cat "$S/up/hits.log")"
        fn _cache_warm_cmd shop off >/dev/null; : > "$S/up/hits.log"; o=$(fnq cache_after_deploy shop); [[ "$o" == "Page cache: emptied ("*"page(s))" ]] && ! grep -q 'cipi-cache-warm' "$S/up/hits.log" && pass "warm off: emptied, and nobody asks" || fail "warm off: $o"
        j=$(fnq _cache_warm_cmd shop --json); jq -e '.warm == false and .warm_max == 4 and .warm_limit == 200' <<< "$j" >/dev/null && pass "warm --json" || fail "warm json: $j"
        jq '.shop.suspended = true' "$S/cfg/apps.json" > "$S/cfg/a.n" && mv "$S/cfg/a.n" "$S/cfg/apps.json"; [[ "$(fnq cache_warm shop)" == "0 0" ]] && pass "a suspended app is not warmed" || fail "suspended"
    else
        fail "nginx -t refuses what Cipi writes: $(cat "$S/nginx-t.log")"
    fi
else
    echo "  (nginx not installed: the maps are not loaded by a real one)"
fi

echo "--- the command, the status, the help"
grep -q 'params|param)         _cache_params_cmd' "${LIB}/cache.sh" && grep -q 'warm)                 _cache_warm_cmd' "${LIB}/cache.sh" && pass "cipi cache <app> params and warm are commands" || fail "dispatch"
grep -q 'params: \$params, params_max: \$pmmax, warm: \$warm, warm_max: \$warmmax' "${LIB}/cache.sh" && grep -q 'params: \$params, params_max: \$pmmax, warm: \$warm,$' "${LIB}/cache.sh" && pass "cipi cache <app> --json and what the app's own user reads carry params and warm" || fail "status json"
grep -q '_help_cmd "cipi cache <app> params"' "${ROOT}/cipi" && grep -q '_help_cmd "cipi cache <app> warm on"' "${ROOT}/cipi" && pass "help" || fail "help"
grep -q 'cache "\$app" warm now --quiet' "${LIB}/cache.sh" && pass "in the background the warming is a unit of its own: whoever emptied the cache does not wait" || fail "later"

echo ""
echo "Result: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]]
