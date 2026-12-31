#!/bin/bash
# Cipi — the page cache: a purge and the two ways to write an encoded address.
#  %d0 and %D0 are the same byte of an address, and nginx keeps the page under
#  the address as it was asked for: two copies. WordPress writes the links of a
#  title in Cyrillic, Greek or Arabic, or with an accent kept, in lower case;
#  a browser given the letters writes upper case. A purge found the copy
#  written as it was named, and the other one stayed until it expired.
# The cached files are written here as nginx writes them. With an nginx
# installed, they are its own: cache_render's block, a small upstream, a purge.
# cache.sh and cipi-cache-clear.sh are real.
# Run from repo root: bash tests/verify-cache-purge-encoded.sh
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
echo "=== The page cache: %d0 and %D0 are one address ==="
command -v perl >/dev/null 2>&1 || { echo "  (perl not installed)"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
bash -n "${LIB}/cache.sh" && pass "cache.sh parses" || fail "cache.sh parse"

S="${TMP}/s"; mkdir -p "$S/cfg" "$S/log" "$S/conf.d" "$S/cache" "$S/up"
echo '{"blog":{"domain":"blog.test","aliases":["www.blog.test"],"octane":"swoole","octane_port":8000,"page_cache":{"enabled":true}},
       "shop":{"domain":"shop.test","octane":"swoole","octane_port":8001,"page_cache":{"enabled":true}}}' > "$S/cfg/apps.json"
echo "user $(id -un);" > "$S/nginx-user.conf"   # the files are nginx's: here, the user running the test
printf '%s\n' \
    "export CIPI_LIB='${LIB}' CIPI_CONFIG='$S/cfg' CIPI_LOG='$S/log' CACHE_CONF_DIR='$S/conf.d' CACHE_ROOT='$S/cache' CACHE_NGINX_CONF='$S/nginx-user.conf'" \
    'RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=' \
    "source '${LIB}/common.sh' 2>/dev/null" \
    "vault_read() { cat '$S/cfg/'\"\$1\" 2>/dev/null || echo '{}'; }" \
    "app_exists() { jq -e --arg a \"\$1\" 'has(\$a)' '$S/cfg/apps.json' >/dev/null 2>&1; }" \
    "app_get() { jq -r --arg a \"\$1\" --arg k \"\$2\" '.[\$a][\$k] // empty' '$S/cfg/apps.json'; }" \
    "log_action() { :; }" "source '${LIB}/cache.sh'" 'set -euo pipefail' > "$S/h.sh"
fn() { bash -c "source '$S/h.sh'; \"\$@\"" _ "$@" 2>&1 < /dev/null; }
# cipi-cache-clear as sudo runs it, with this test's functions in place of the vault's.
sed -e 's#"$(id -u)" -ne 0#1 -ne 1#' -e "s#^source \"\${CIPI_LIB}/vault.sh\".*#source '$S/h.sh'; set +eu#" -e 's#^app_get() .*##' "${LIB}/cipi-cache-clear.sh" > "$S/clear.sh"
clear_() { env -u SUDO_USER CIPI_LIB="$LIB" CIPI_CONFIG="$S/cfg" CIPI_LOG="$S/log" bash "$S/clear.sh" "$@" 2>&1 < /dev/null; }

page() {   # <app> <key>… : files as nginx writes them — a binary header, the KEY line, the response
    local app="$1" k md5 d; shift
    for k in "$@"; do
        md5=$(printf '%s' "$k" | md5sum | awk '{ print $1 }'); d="$S/cache/${app}/${md5: -1}/${md5: -3:2}"; mkdir -p "$d"
        printf '\x05\x00\x00\x00\x9a\x02\x00\x00\nKEY: %s\nHTTP/1.1 200 OK\r\n\r\n<html>x</html>\n' "$k" > "$d/$md5"
    done
}
seed() { rm -rf "$S/cache/blog"; mkdir -p "$S/cache/blog"; page blog "$@"; }
left() { grep -rahE -m1 '^KEY: ' "$S/cache/${1:-blog}" | sed 's/^KEY: //' | LC_ALL=C sort | paste -sd' ' -; }
# <what it shows> <the pages purged> -- <the keys that stay>: from the keys of the last seed
is_left() { local what="$1" want; shift; want=$(printf '%s\n' "$@" | LC_ALL=C sort | paste -sd' ' -); [[ "$(left)" == "$want" ]] && pass "$what" || fail "${what}: $(left)"; }

echo "--- a page"
LOW='/%d0%bf%d1%80%d0%b8/' UP='/%D0%BF%D1%80%D0%B8/' MIX='/%d0%BF%D1%80%d0%b8/'
all=("httpsGETblog.test${LOW}" "httpsGETblog.test${UP}" "httpsGETblog.test${MIX}" "httpsHEADblog.test${UP}" "httpGETwww.blog.test${UP}" "httpsGETblog.test${UP}?cipi-tracking")
other='httpsGETblog.test/%D0%BF%D1%80%D0%B0/'   # one letter away
for t in "$LOW" "$UP" "$MIX"; do
    seed "${all[@]}" "$other"; n=$(fn cache_purge blog "$t")
    [[ "$n" == 6 ]] || fail "purge ${t}: ${n} file(s), 6 expected"
    is_left "purge ${t}: every way it was written, on each domain, with its ?utm copy — not another page" "$other"
done
seed "${all[@]}" "$other"; fn cache_purge blog "https://blog.test${LOW}" >/dev/null
is_left "a URL: every way it was written, on that host only" "httpGETwww.blog.test${UP}" "$other"
seed "httpsGETblog.test/tag${LOW}" "httpsGETblog.test/tag${UP}page/2/" "httpsGETblog.test/tag${UP}?cipi-tracking" "httpsGETblog.test/tag/x/"; fn cache_purge blog "/tag${LOW}*" >/dev/null
is_left "a prefix (/tag/…/*): the same" 'httpsGETblog.test/tag/x/'
for t in '/%D0%B*' '/%d0%b*'; do
    seed 'httpsGETblog.test/%D0%BF/' 'httpsGETblog.test/%d0%bf/' 'httpsGETblog.test/%D0%AF/'; fn cache_purge blog "$t" >/dev/null
    is_left "a prefix that stops inside a code (${t}): what starts so, in either case" 'httpsGETblog.test/%D0%AF/'
done
seed "${all[@]}" "$other"; o=$(clear_ blog "$LOW")
[[ "$o" == "Page cache of 'blog': 6 file(s) purged for 1 page(s)" ]] && is_left "cipi-cache-clear, as the WordPress plugin runs it: the same" "$other" || fail "cipi-cache-clear: ${o}"

echo "--- what is still another page"
seed 'httpsGETblog.test/Caff%C3%A8/' 'httpsGETblog.test/caff%C3%A8/'; fn cache_purge blog '/caff%c3%a8/' >/dev/null
is_left "letters that are letters: /Caff%C3%A8/ is not /caff%C3%A8/" 'httpsGETblog.test/Caff%C3%A8/'
seed 'httpsGETblog.test/a%2Fb/' 'httpsGETblog.test/a%2fb/' 'httpsGETblog.test/a/b/'; fn cache_purge blog '/a%2fb/' >/dev/null
is_left "nothing is decoded: %2F and %2f are one, / is another" 'httpsGETblog.test/a/b/'
seed 'httpsGETblog.test/%41b/' 'httpsGETblog.test/Ab/'; fn cache_purge blog '/Ab/' >/dev/null
is_left "…%41 is not A" 'httpsGETblog.test/%41b/'
seed 'httpsGETblog.test/100%25AB/' 'httpsGETblog.test/100%25ab/'; fn cache_purge blog '/100%25ab/' >/dev/null
is_left "…%25 is a percent sign: the two letters after it are letters" 'httpsGETblog.test/100%25AB/'
seed 'httpsGETblog.test/a.b+c%2C(d)/' 'httpsGETblog.test/aXb+c%2C(d)/' 'httpsGETblog.test/a.bbc%2C(d)/'; fn cache_purge blog '/a.b+c%2c*' >/dev/null
is_left "…a dot and a plus are themselves, next to a code too" 'httpsGETblog.test/aXb+c%2C(d)/' 'httpsGETblog.test/a.bbc%2C(d)/'

echo "--- only the app's own cache"
page shop "httpsGETblog.test${UP}" "httpsGETshop.test${UP}"; seed "httpsGETblog.test${UP}" "httpsGETshop.test${UP}"; fn cache_purge blog "$LOW" >/dev/null
is_left "a page kept for a host that is not the app's: not taken" "httpsGETshop.test${UP}"
[[ "$(left shop)" == "httpsGETblog.test${UP} httpsGETshop.test${UP}" ]] && pass "another app's folder: not read" || fail "another app: $(left shop)"

REAL_NGINX=$(command -v nginx 2>/dev/null || true)
if [[ -n "$REAL_NGINX" ]]; then
    echo "--- a real nginx, with the key and the maps Cipi writes"
    rm -rf "$S/cache/blog"
    read -r PN PU <<< "$(python3 -c 'import socket
s=[socket.socket() for _ in range(2)]
[x.bind(("127.0.0.1",0)) for x in s]
print(*[x.getsockname()[1] for x in s])')"
    printf '%s\n' 'import sys, http.server' 'class H(http.server.BaseHTTPRequestHandler):' '    def log_message(self, *a): pass' \
        '    def do_GET(self): self.send_response(200); self.send_header("Content-Length", "1"); self.end_headers(); self.wfile.write(b"x")' \
        'http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()' > "$S/up/up.py"
    python3 "$S/up/up.py" "$PU" >/dev/null 2>&1 & UP_PID=$!
    bash -c "source '$S/h.sh'; cache_render blog; printf '%s' \"\$CACHE_PROXY_BLOCK\" > '$S/blog.block'" >/dev/null 2>&1 < /dev/null
    printf '%s\n' "user $(id -un); pid $S/nginx.pid; error_log $S/nginx-error.log; worker_processes 1; events { worker_connections 64; }" \
        "http { access_log off; proxy_temp_path $S/ptmp; client_body_temp_path $S/btmp; fastcgi_temp_path $S/ftmp; uwsgi_temp_path $S/utmp; scgi_temp_path $S/stmp;" \
        "map \$http_upgrade \$connection_upgrade { default upgrade; '' close; }" "include $S/conf.d/*.conf;" \
        "server { listen 127.0.0.1:${PN}; server_name blog.test; add_header X-Cache-Status \$upstream_cache_status always;" \
        "location / { proxy_set_header Host \$host; proxy_pass http://127.0.0.1:${PU};" "$(cat "$S/blog.block")" '} } }' > "$S/nginx.conf"
    if "$REAL_NGINX" -t -c "$S/nginx.conf" > "$S/nginx-t.log" 2>&1; then
        "$REAL_NGINX" -c "$S/nginx.conf" >/dev/null 2>&1; sleep 0.4; NGX_PID=$(cat "$S/nginx.pid" 2>/dev/null || true)
        st() { curl -s --noproxy '*' -o /dev/null -D - -H "Host: blog.test" "http://127.0.0.1:${PN}$1" | tr -d '\r' | awk 'tolower($1) == "x-cache-status:" { print $2 }'; }
        a="$(st "$LOW") $(st "$UP") $(st /b/) $(st "$LOW") $(st "$UP") $(st /b/)"
        [[ "$a" == "MISS MISS MISS HIT HIT HIT" ]] && pass "nginx keeps the two as two pages" || fail "two copies: ${a}"
        n=$(fn cache_purge blog "$LOW"); a="$(st "$LOW") $(st "$UP") $(st /b/)"
        [[ "$n" == 2 && "$a" == "MISS MISS HIT" ]] && pass "one purge takes both, and leaves the rest" || fail "purge in nginx: ${n} file(s), ${a}"
    else
        fail "nginx -t refuses what Cipi writes: $(cat "$S/nginx-t.log")"
    fi
else
    echo "  (nginx not installed: no page kept by a real one)"
fi

echo; echo "=== ${PASS} passed, ${FAIL} failed ==="
(( FAIL == 0 ))
