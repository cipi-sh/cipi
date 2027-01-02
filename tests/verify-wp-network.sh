#!/bin/bash
# A WordPress network whose sites are folders (#678): cipi wp <app> multisite.
#  - the vhost: WordPress' own files without the site's folder — at the root,
#    in /wp/ (Bedrock, Radicle), in a custom app; no rule where it is not on;
#  - the rule of cipi shield on /wp-admin/* and the refusal of a .php in the
#    uploads hold under a site's folder too;
#  - the page cache: /one/wp-json/ is never kept, on that app and no other;
#  - the command: on, off, twice, --json, and back when nginx refuses.
# With an nginx on the machine the vhosts are run for real, with a PHP-FPM that
# says what it was asked to run (tests/fixtures/fastcgi-echo.py).
# Run from repo root: bash tests/verify-wp-network.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
FPM=""; NGX=false
cleanup() {
    [[ "$NGX" == true ]] && nginx -p "$TMP/ngx" -c "$TMP/ngx/nginx.conf" -s quit 2>/dev/null
    [[ -n "$FPM" ]] && kill "$FPM" 2>/dev/null
    rm -rf "${TMP:?}"
}
trap cleanup EXIT
echo "=== WordPress networks in folders ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
for f in app.sh wp.sh cache.sh completion.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done

# ── a server in a folder ─────────────────────────────────────
S="$TMP/s"; mkdir -p "$S"/{cfg,log,sites,bin,home,confd,cache}
cat > "$S/cfg/apps.json" <<'JSON'
{"classic":{"domain":"classic.test","custom":true,"framework":"wordpress","docroot":"","php":"8.4","wp_multisite":"folders",
            "page_cache":{"enabled":true,"exclude":["/cart*"]},"shield":{"ip":[{"path":"/wp-admin/*","type":"deny","ips":["127.0.0.0/8"]}]}},
 "bedrock":{"domain":"bedrock.test","custom":true,"framework":"wordpress","docroot":"web","php":"8.4","wp_multisite":"folders-wp","page_cache":{"enabled":true}},
 "radicle":{"domain":"radicle.test","custom":true,"framework":"wordpress","docroot":"public","php":"8.4","wp_multisite":"folders-wp"},
 "files":{"domain":"files.test","custom":true,"docroot":"","php":"8.4","wp_multisite":"folders"},
 "filesw":{"domain":"filesw.test","custom":true,"docroot":"web","php":"8.4"},
 "plain":{"domain":"plain.test","custom":true,"framework":"wordpress","docroot":"","php":"8.4","page_cache":{"enabled":true}},
 "lara":{"domain":"lara.test","php":"8.4"}}
JSON
wpfiles() {   # <folder WordPress is in> <its content folder>
    mkdir -p "$1"/wp-admin/network "$1"/wp-includes/css "$2"/uploads "$2"/themes/x
    local f; for f in wp-login.php wp-load.php wp-cron.php wp-signup.php xmlrpc.php wp-admin/index.php wp-admin/admin-ajax.php wp-admin/network/index.php; do echo '<?php' > "$1/$f"; done
    echo 'css of includes' > "$1/wp-includes/css/a.css"; echo 'css of theme' > "$2/themes/x/b.css"; echo '<?php' > "$2/uploads/evil.php"; echo 'a photo' > "$2/uploads/p.jpg"
}
H="$S/home"
mkdir -p "$H"/{classic,plain}/current "$H"/bedrock/current/web "$H"/radicle/current/public "$H"/files/htdocs "$H"/filesw/htdocs/web "$H"/lara/current/public
for a in classic plain; do wpfiles "$H/$a/current" "$H/$a/current/wp-content"; echo '<?php' > "$H/$a/current/index.php"; done
wpfiles "$H/files/htdocs" "$H/files/htdocs/wp-content"; echo '<?php' > "$H/files/htdocs/index.php"
wpfiles "$H/bedrock/current/web/wp" "$H/bedrock/current/web/app"; echo '<?php' > "$H/bedrock/current/web/index.php"
wpfiles "$H/radicle/current/public/wp" "$H/radicle/current/public/content"; echo '<?php' > "$H/radicle/current/public/index.php"
wpfiles "$H/filesw/htdocs/web/wp" "$H/filesw/htdocs/web/app"; echo '<?php' > "$H/filesw/htdocs/web/index.php"

printf '#!/bin/bash\ncase "$*" in *-t*) [ -e "%s/refuse" ] && { echo "nginx: [emerg] refused" >&2; exit 1; } ;; esac\nexit 0\n' "$S" > "$S/bin/nginx"
printf '#!/bin/bash\nexit 0\n' > "$S/bin/systemctl"; chmod +x "$S/bin/"*
printf '%s\n' \
    "export CIPI_LIB='${LIB}' CIPI_CONFIG='$S/cfg' CIPI_LOG='$S/log' PATH=\"$S/bin:\$PATH\" WP_HOME_ROOT='$H' WP_DIR='$S/data'" \
    "export SHIELD_SITES_DIR='$S/sites' CACHE_CONF_DIR='$S/confd' CACHE_ROOT='$S/cache' CACHE_SITES_DIR='$S/sites' CACHE_UNIT_DIR='$S/units'" \
    'RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=' \
    "source '${LIB}/common.sh' 2>/dev/null" "source '${LIB}/app.sh' 2>/dev/null" "source '${LIB}/shield.sh' 2>/dev/null" "source '${LIB}/wp.sh' 2>/dev/null" \
    "vault_read() { cat '$S/cfg/'\"\$1\"; }" "vault_write() { cat > '$S/cfg/new' && mv '$S/cfg/new' '$S/cfg/'\"\$1\"; }" \
    "app_exists() { jq -e --arg a \"\$1\" 'has(\$a)' '$S/cfg/apps.json' >/dev/null; }" \
    "app_get() { jq -r --arg a \"\$1\" --arg k \"\$2\" '.[\$a][\$k] // empty' '$S/cfg/apps.json'; }" \
    "app_as() { shift; ( cd / && \"\$@\" ); }" \
    'app_log_dir_ensure() { :; }; app_log_links_default() { :; }; nginx_custom_render() { :; }; waf_installed() { return 1; }; log_action() { echo "$*" >> "$CIPI_LOG/actions"; }; ensure_apps_json_api_access() { :; }' \
    "eval \"\$(declare -f _create_nginx_vhost_http | sed 's|/etc/nginx/sites-available/|$S/sites/|g')\"" \
    '_create_nginx_vhost() { _create_nginx_vhost_http "$1" "$2" "$3" && shield_vhost_finish "$1"; }' \
    'reload_nginx() { nginx -t; }' 'set -euo pipefail' > "$S/h.sh"
run() { bash -c "source '$S/h.sh'; $1" _ "${@:2}" 2>&1 < /dev/null; }
wpc() { run 'wp_command "$@"' "$@"; }
vhost() { local o; o=$(run '_create_nginx_vhost "$1" "$(app_get "$1" domain)" 8.4' "$1") || echo "vhost $1: $o" >&2; }
for a in classic bedrock radicle files filesw plain lara; do vhost "$a"; done

echo "--- the vhost"
n=0; for a in classic bedrock radicle files; do grep -q '^    # The sites of a WordPress network in folders' "$S/sites/$a" && n=$((n + 1)); done
[[ $n -eq 4 ]] && pass "the rules are in the vhost of a network in folders: WordPress, Bedrock, Radicle, a custom app" || fail "rules in ${n} of 4"
! grep -qs 'WordPress network\|request_filename' "$S/sites/plain" "$S/sites/filesw" "$S/sites/lara" && pass "no rule where it is not on" || fail "rules where they are not asked for"
# A rule with `last` would skip the shield's, which come after it.
! grep -E 'rewrite .* last;' "$S/sites/classic" | grep -qv cipi-waf && awk '/WordPress network in folders/ { w = NR } /# cipi-shield: classic$/ { s = NR } END { exit !(w && s && w < s) }' "$S/sites/classic" \
    && pass "before the rules of cipi shield, and none of them skipped" || fail "order: $(grep -n 'shield\|rewrite' "$S/sites/classic")"

echo "--- the page cache"
rule() { cat "$S/confd/"*.conf | awk -v m="cipi_cache_skip_$1 {" '/^map .request_uri / && index($0, m) { f = 1; next } f && /^}/ { exit } f' | sed -n 's/^ *"~[*]\(.*\)" 1;$/\1/p'; }
skipped() { local r; while IFS= read -r r; do [[ -n "$r" ]] && perl -e 'exit(($ARGV[1] =~ /$ARGV[0]/i) ? 0 : 1)' "$r" "$2" && return 0; done < <(rule "$1"); return 1; }
ok=true
for u in /one/wp-json /one/wp-json/wp/v2/posts '/one/wp-json/?x=1' /one/wp-admin/ /one/wp-login.php /one/wp/wp-login.php /one/wp-cron.php /one/xmlrpc.php /cart/; do skipped classic "$u" || { ok=false; fail "kept: ${u}"; }; done
for u in /one/ /one/hello/ /one/wp-content/a.css /one/two/wp-json/ '/?p=/wp-json/' /one/wp-jsonp /one; do skipped classic "$u" && { ok=false; fail "not kept: ${u}"; }; done
[[ "$ok" == true ]] && pass "never kept: WordPress' own addresses under a site's folder, next to the app's own paths; the pages are" || true
grep -q 'fastcgi_no_cache .*\$cipi_cache_skip_bedrock;' "$S/sites/bedrock" && skipped bedrock /one/wp-json/ && pass "an app with no path of its own: the same" || fail "bedrock: $(grep no_cache "$S/sites/bedrock")"
! grep -q 'cipi_cache_skip_plain' "$S/sites/plain" && [[ -z "$(rule plain)" ]] && pass "another app: /one/wp-json/ is a page as before" || fail "plain has a map"

echo "--- nginx"
if command -v nginx >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1 && command -v curl >/dev/null 2>&1; then
    PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
    mkdir -p "$TMP/ngx/logs"; cp /etc/nginx/fastcgi_params "$TMP/ngx/" 2>/dev/null || cp "$(nginx -V 2>&1 | grep -o 'conf-path=[^ ]*' | cut -d= -f2 | xargs dirname)/fastcgi_params" "$TMP/ngx/"
    {
        [[ "$(id -u)" -eq 0 ]] && echo "user root;"
        echo "pid $TMP/ngx/pid; error_log $TMP/ngx/error.log; worker_processes 1; events {}"
        echo "http { access_log off; types { text/css css; image/jpeg jpg; }"
        for d in client_body fastcgi proxy uwsgi scgi; do echo "${d}_temp_path $TMP/ngx/t_$d;"; done
        cat "$S/confd/"*.conf
        cat "$S/sites/"{classic,bedrock,radicle,files,plain} | sed -e '/listen \[::\]:80;/d' -e "s|listen 80;|listen 127.0.0.1:${PORT};|" -e "s|/home/|${H}/|g" \
            -e "s|/var/log/cipi-apps/[a-z]*/|$TMP/ngx/logs/|" -e "s|unix:/run/php/[a-z]*.sock|unix:$TMP/fpm|"
        echo "}"
    } > "$TMP/ngx/nginx.conf"
    python3 "${ROOT}/tests/fixtures/fastcgi-echo.py" "$TMP/fpm" "$H" & FPM=$!
    for _ in $(seq 50); do [[ -S "$TMP/fpm" ]] && break; sleep 0.1; done
    if nginx -p "$TMP/ngx" -c "$TMP/ngx/nginx.conf" 2>"$TMP/ngx/start"; then NGX=true; else fail "nginx does not start: $(cat "$TMP/ngx/start")"; fi
fi
if [[ "$NGX" == true ]]; then
    for _ in $(seq 50); do curl -s -o /dev/null "http://127.0.0.1:${PORT}/" && break; sleep 0.1; done
    get() { curl -s -H "Host: $1.test" "http://127.0.0.1:${PORT}$2"; }
    st() { curl -s -o /dev/null -w '%{http_code}' -H "Host: $1.test" "http://127.0.0.1:${PORT}$2"; }
    runs() {   # <app> <address> <file>: PHP is asked for that file, and told the address of the visitor
        [[ "$(get "$1" "$2")" == "/$1/$3 $2" ]] || { ok=false; fail "$1 $2: $(get "$1" "$2" | head -c 200)"; }
    }
    ok=true
    for a in files; do
        runs $a /one/wp-login.php htdocs/wp-login.php; runs $a '/one/wp-login.php?redirect_to=/x/wp-admin/' htdocs/wp-login.php
        runs $a /one/wp-admin/ htdocs/wp-admin/index.php; runs $a /one/wp-admin/admin-ajax.php htdocs/wp-admin/admin-ajax.php
        runs $a /one/wp-admin/network/ htdocs/wp-admin/network/index.php
        runs $a /one/wp-cron.php htdocs/wp-cron.php; runs $a /one/xmlrpc.php htdocs/xmlrpc.php; runs $a /wp-login.php htdocs/wp-login.php
        runs $a /one/ htdocs/index.php; runs $a /one/hello/ htdocs/index.php; runs $a /one/wp-json/wp/v2/posts htdocs/index.php; runs $a / htdocs/index.php
    done
    [[ "$(get files /one/wp-includes/css/a.css)" == 'css of includes' && "$(get files /one/wp-content/themes/x/b.css)" == 'css of theme' && "$(get files /one/wp-content/uploads/p.jpg)" == 'a photo' ]] || { ok=false; fail "files of a site"; }
    [[ "$ok" == true ]] && pass "WordPress at the root: login, wp-admin, the network's, wp-cron, xmlrpc, the CSS and the uploads of /one/; its pages and its REST API as before"
    ok=true
    for a in bedrock:current/web:app radicle:current/public:content; do
        IFS=: read -r a d c <<< "$a"
        runs $a /one/wp-login.php $d/wp/wp-login.php; runs $a /one/wp/wp-login.php $d/wp/wp-login.php; runs $a /one/wp-admin/ $d/wp/wp-admin/index.php
        runs $a /one/wp/wp-admin/admin-ajax.php $d/wp/wp-admin/admin-ajax.php; runs $a /wp-admin/network/ $d/wp/wp-admin/network/index.php; runs $a /wp/wp-admin/ $d/wp/wp-admin/index.php
        runs $a /one/xmlrpc.php $d/wp/xmlrpc.php; runs $a /wp-signup.php $d/wp/wp-signup.php; runs $a /one/ $d/index.php; runs $a /one/wp-json/ $d/index.php
        [[ "$(get $a /one/wp/wp-includes/css/a.css)" == 'css of includes' && "$(get $a /one/$c/themes/x/b.css)" == 'css of theme' && "$(get $a /one/$c/uploads/p.jpg)" == 'a photo' ]] || { ok=false; fail "$a: files of a site"; }
    done
    [[ "$ok" == true ]] && pass "in /wp/, Bedrock and Radicle: with and without /wp/ in the address, /wp-admin/network/ of the main site, the files in /app/ and /content/"
    loc=$(curl -s -o /dev/null -w '%{redirect_url}' -H 'Host: files.test' "http://127.0.0.1:${PORT}/one/wp-admin?page=x"); loc2=$(curl -s -o /dev/null -w '%{redirect_url}' -H 'Host: bedrock.test' "http://127.0.0.1:${PORT}/one/wp/wp-admin")
    [[ "$loc" == *"files.test"*"/one/wp-admin/?page=x" && "$loc2" == */one/wp/wp-admin/ ]] && pass "/one/wp-admin goes to /one/wp-admin/, its query string with it" || fail "redirect: ${loc} ${loc2}"
    [[ "$(st bedrock /one/app/uploads/evil.php)$(st radicle /one/content/uploads/evil.php)" == 403403 ]] && pass "a .php in the uploads is refused under a site's folder too" || fail "uploads run"
    [[ "$(st classic /wp-admin/)$(st classic /one/wp-admin/)$(st classic /one/wp-admin/admin-ajax.php)$(st classic /one/wp-login.php)" == 403403403200 ]] \
        && pass "who cipi shield keeps out of /wp-admin/* is kept out of /one/wp-admin/ too" || fail "shield: $(st classic /wp-admin/) $(st classic /one/wp-admin/) $(st classic /one/wp-admin/admin-ajax.php) $(st classic /one/wp-login.php)"
    [[ "$(st plain /one/wp-login.php)" == 404 && "$(get plain /one/hello/)" == "/plain/current/index.php /one/hello/" ]] && pass "an app without the rules: as it was" || fail "plain: $(st plain /one/wp-login.php)"
else
    echo "  (nginx, python3 or curl not installed: the vhosts were read, not run)"
fi

echo "--- the command"
val() { jq -r --arg a "$1" '.[$a].wp_multisite // "-"' "$S/cfg/apps.json"; }
o=$(wpc plain multisite); [[ "$o" == *"no rules for a network in folders"*"cipi wp plain multisite folders"* ]] && pass "without a word: how it is" || fail "show: $o"
o=$(wpc plain multisite folders); [[ "$o" == *"/<site>/wp-admin/"* && "$(val plain)" == folders ]] && grep -q 'WordPress network in folders' "$S/sites/plain" && pass "folders: kept in apps.json, the vhost has the rules" || fail "on: $o $(val plain)"
grep -q 'cipi_cache_skip_plain' "$S/sites/plain" && skipped plain /one/wp-json/ && pass "… and the page cache its paths" || fail "cache not written"
o=$(wpc plain multisite folders --json); jq -e '. == {app: "plain", multisite: "folders", changed: false}' <<< "$o" >/dev/null && pass "twice: nothing changes, --json says so" || fail "twice: $o"
o=$(wpc filesw multisite folders --json); jq -e '.multisite == "folders" and .changed' <<< "$o" >/dev/null && [[ "$(val filesw)" == folders-wp ]] && grep -q 'rewrite .* /wp\$1;' "$S/sites/filesw" && pass "a custom app with WordPress in /wp/: told by its files" || fail "filesw: $o $(val filesw)"
o=$(wpc plain multisite off); [[ "$(val plain)" == - ]] && ! grep -q 'WordPress network' "$S/sites/plain" && pass "off: gone" || fail "off: $o"
touch "$S/refuse"; cp "$S/sites/plain" "$S/before"; o=$(wpc plain multisite folders); rc=$?; rm -f "$S/refuse"
[[ $rc -ne 0 && "$o" == *"nothing changed"* && "$(val plain)" == - ]] && cmp -s "$S/before" "$S/sites/plain" && pass "nginx refuses: back as it was" || fail "refused rc=$rc: $o"
o=$(wpc lara multisite folders); [[ "$o" == *"does not run WordPress"* && "$(val lara)" == - ]] && pass "an app that is not WordPress: refused" || fail "lara: $o"
o=$(wpc plain multisite both); [[ "$o" == *"multisite [folders|off]"* ]] && pass "another word: the two there are" || fail "word: $o"
grep -q ' wp_multisite, marketplace,' "${LIB}/common.sh" && pass "the panel can read it (apps-public.json)" || fail "apps-public"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
