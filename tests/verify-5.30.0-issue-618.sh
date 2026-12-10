#!/bin/bash
#############################################
# Cipi 5.30.0 — issue #618: what a PHP vhost hands out
#
#  1. Files a web root must never serve — dumps, backups and editors' copies,
#     logs, ini/dist/lock files, Composer's manifest and credentials, PHP under
#     vendor/ and node_modules/ — answer 404 in the vhost of a custom app and
#     of a WordPress app (their web root is the project), before any location
#     that runs PHP. An installer (.sh) and everything else is served as before.
#  2. Vite's build of a Laravel app (public/build/assets) gets `expires max`
#     for names that carry a hash only — not app.js, not app-settings.js, not
#     PHP — behind the app's basic auth when it has one, the server's security
#     headers still on, a missing file going where it went; a ^~ prefix of the
#     app's own still wins. Directives of the app's own that name
#     /build/assets win. Nothing else gets a lifetime.
#  3. Custom with `cipi php entry`: a file the operator named runs, even under
#     vendor/; the rules come after it.
#  4. Laravel and Symfony vhosts are otherwise as they were.
#  5. Migration 5.30.0: every PHP app's vhost written again; put back when
#     nginx -t refuses them; left alone when nginx -t failed already.
#
# The vhosts are the real ones Cipi writes; when nginx is installed they are
# loaded in an nginx of their own on 127.0.0.1 and asked over HTTP.
# Nothing under /etc, /home or /var is touched. Run from repo root:
#   bash tests/verify-5.30.0-issue-618.sh
#############################################
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
echo "=== Cipi 5.30.0 regression checks: issue #618 ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
bash -n "${ROOT}/lib/app.sh" && pass "app.sh parses" || fail "app.sh parse"

TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
TMP="$(cd "$TMP" && pwd -P)"
NGX_PID=""
trap '[[ -n "$NGX_PID" ]] && kill "$NGX_PID" 2>/dev/null; [[ -n "${KEEP:-}" ]] || rm -rf "${TMP:?}"' EXIT
export T="$TMP"
LIB="${TMP}/lib"; cp -r "${ROOT}/lib" "$LIB"
SITES="${TMP}/sites"; mkdir -p "$SITES" "${TMP}/cfg" "${TMP}/log" "${TMP}/bin" "${TMP}/home"
sed -i "s#/etc/nginx/sites-available#${SITES}#g; s#/etc/nginx/sites-enabled#${TMP}/enabled#g; s#/etc/nginx/cipi-custom#${TMP}/custom#g" "$LIB/app.sh" "$LIB/php.sh" "$LIB/common.sh" "$LIB/ssl.sh"
export CIPI_LIB="$LIB" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log"
B="${TMP}/bin"
printf '#!/bin/bash\necho "nginx $*" >> "$T/calls"\nexit 0\n' > "$B/nginx"
printf '#!/bin/bash\necho "systemctl $*" >> "$T/calls"\n[[ "$1" == is-active ]] && exit 3\nexit 0\n' > "$B/systemctl"
chmod +x "$B/"*
RUNC=$(cat <<'EOF'
set -euo pipefail
RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
source "$CIPI_LIB/common.sh"
ensure_apps_json_api_access() { :; }
log_action() { :; }; log_event() { :; }; cipi_notify() { :; }
vault_read() { cat "$CIPI_CONFIG/$1" 2>/dev/null || echo "{}"; }
vault_write() { local t; t=$(mktemp "$CIPI_CONFIG/.w.XXXXXX"); cat > "$t" && mv -f "$t" "$CIPI_CONFIG/$1"; }
nginx_wildcard_guard_sync() { :; }
app_log_dir_ensure() { :; }
nginx_octane_upstream_write() { return 1; }
nginx_octane_upstream_remove() { :; }
_ensure_nginx_octane_map() { :; }
EOF
)
RUNA="${RUNC}"$'\nsource "$CIPI_LIB/app.sh"\nsource "$CIPI_LIB/php.sh"\n'
A() { PATH="${B}:${PATH}" bash -c "${RUNA}"$'\n'"$1" A "${@:2}" 2>&1; }
cat > "${TMP}/cfg/apps.json" <<'EOF'
{"shop":{"user":"shop","domain":"shop.example.com","aliases":[],"php":"8.4","php_entry":"index.php"},
 "old":{"user":"old","domain":"old.example.com","aliases":[],"php":"8.4"},
 "site":{"user":"site","domain":"site.example.com","php":"8.4","custom":true,"docroot":""},
 "blog":{"user":"blog","domain":"blog.example.com","php":"8.4","custom":true,"framework":"wordpress","docroot":""},
 "sym":{"user":"sym","domain":"sym.example.com","php":"8.4","custom":true,"framework":"symfony","docroot":"public"},
 "fast":{"user":"fast","domain":"fast.example.com","php":"8.4","octane":"frankenphp","octane_port":"8100"}}
EOF
vh() { A '_create_nginx_vhost "$1" "$(app_get "$1" domain)" 8.4' "$1" >/dev/null; cat "$SITES/$1"; }
for a in shop old site blog sym fast; do vh "$a" > "${TMP}/${a}.vhost"; done

# ── what is written ──────────────────────────────────────────
echo "--- the vhosts"
first_regex_after() {   # <vhost> <pattern of the PHP location> → the line numbers: sensitive, php
    local s p
    s=$(grep -n 'location ~\* (?:\\.(?:sql' "$1" | head -1 | cut -d: -f1)
    p=$(grep -n "$2" "$1" | head -1 | cut -d: -f1)
    echo "${s:-0} ${p:-0}"
}
read -r s p <<< "$(first_regex_after "${TMP}/site.vhost" '^    location ~ \\.php\$ {')"
[[ "$s" -gt 0 && "$p" -gt 0 && "$s" -lt "$p" ]] && pass "custom: the files never served come before the location that runs PHP" || fail "custom order: ${s} ${p} $(cat "${TMP}/site.vhost")"
read -r s p <<< "$(first_regex_after "${TMP}/blog.vhost" 'uploads/\.\*')"
read -r s2 p2 <<< "$(first_regex_after "${TMP}/blog.vhost" '^    location ~ \\.php\$ {')"
[[ "$s" -gt 0 && "$s" -lt "$p" && "$s" -lt "$p2" ]] && pass "WordPress: the same, before the uploads rule and PHP" || fail "wordpress order: $(cat "${TMP}/blog.vhost")"
for a in shop old sym fast; do
    grep -q 'location ~\* (?:\\.(?:sql' "${TMP}/${a}.vhost" && fail "${a}: the sensitive-files rules are in a vhost that serves public/"
done
pass "not in the Laravel, Octane and Symfony vhosts: they serve public/"
grep -q 'return 404; }' "${TMP}/site.vhost" && ! grep -q 'deny all; } *# 618' "${TMP}/site.vhost" && pass "404, not 403: nothing is said to exist" || fail "status"
grep -qE '\.sh\b|\|sh\|' <<< "$(grep 'location ~\* (?:\\.(?:sql' "${TMP}/site.vhost")" && fail "a .sh is refused: an installer for curl | bash is one" || pass "an installer (.sh) is still served"
for a in shop old fast; do
    grep -qF '    location ~ "^/build/assets/' "${TMP}/${a}.vhost" && grep -qF '        expires max;' "${TMP}/${a}.vhost" || fail "${a}: no /build/assets location"
done
pass "Laravel (PHP-FPM, with or without php entry) and Octane: hashed names under /build/assets/ kept by the browser (expires max)"
grep -A3 'location ~ "^/build/assets/' "${TMP}/shop.vhost" | grep -qF 'try_files $uri /index.php?$query_string;' \
    && grep -A3 'location ~ "^/build/assets/' "${TMP}/fast.vhost" | grep -qF 'try_files $uri @octane;' \
    && pass "a build file that is not there goes where it went: index.php, or Octane" || fail "fallback: $(grep -A3 'build/assets' "${TMP}/shop.vhost" "${TMP}/fast.vhost")"
for a in site blog sym; do grep -q 'build/assets' "${TMP}/${a}.vhost" && fail "${a}: /build/assets in a vhost that is not Laravel's"; done
pass "custom, WordPress, Symfony: no lifetime given to anything"
! grep -q 'add_header' <<< "$(sed -n '/location ~ "^\/build\/assets\//,/^    }/p' "${TMP}/shop.vhost")" && pass "expires, no add_header: the server's security headers still apply there" || fail "add_header in build location"
grep -q 'access_log off' <<< "$(sed -n '/location ~ "^\/build\/assets\//,/^    }/p' "${TMP}/shop.vhost")" && fail "access_log off: CrowdSec and metrics read that log" || pass "the access log keeps those requests"
# The regex, said by PCRE itself: which names get a lifetime.
re=$(grep -oE 'location ~ "[^"]+"' "${TMP}/shop.vhost" | grep build | sed -E 's/^location ~ "(.*)"$/\1/')
ok=1
for u in /build/assets/app-BqKz3Lx9.js /build/assets/app-4f2a91c3.css /build/assets/Inter-Bold-a1B2c3D4.woff2 /build/assets/logo-Ab_cdEfg.svg /build/assets/app-Bq-z3Lx9.js; do
    python3 -c 'import re,sys; sys.exit(0 if re.search(sys.argv[1], sys.argv[2]) else 1)' "$re" "$u" || { ok=0; fail "hashed name not matched: ${u}"; }
done
for u in /build/assets/app.js /build/assets/app-settings.js /build/assets/vendor-abcdefgh.js /build/assets/x-4f2a91c3.php /build/assets/.hidden-4f2a91c3.js /build/assets/sub/app-4f2a91c3.js /build/manifest.json /build/assets/app-4f2a91c3.js.php; do
    python3 -c 'import re,sys; sys.exit(0 if re.search(sys.argv[1], sys.argv[2]) else 1)' "$re" "$u" && { ok=0; fail "matched: ${u}"; }
done
[[ $ok -eq 1 ]] && pass "hashed names only: app-BqKz3Lx9.js, app-4f2a91c3.css, a font, a dash in the hash — not app.js, app-settings.js, PHP, dotfiles, subfolders, the manifest"

# Before this change: the vhosts are what they were, but for these lines.
# 3df2a2f: version-5.30.0 before #618.
if OLD=$(git -C "$ROOT" show 3df2a2f:lib/app.sh 2>/dev/null) && [[ -n "$OLD" ]]; then
    printf '%s\n' "$OLD" | sed "s#/etc/nginx/sites-available#${SITES}#g; s#/etc/nginx/sites-enabled#${TMP}/enabled#g; s#/etc/nginx/cipi-custom#${TMP}/custom#g" > "${TMP}/app-old.sh"
    ok=1
    for a in shop old site blog sym fast; do
        old=$(PATH="${B}:${PATH}" bash -c "${RUNC}"$'\nsource "$T/app-old.sh"\nsource "$CIPI_LIB/php.sh"\n_create_nginx_vhost "$1" "$(app_get "$1" domain)" 8.4 >/dev/null 2>&1; cat "$T/sites/$1"' O "$a" 2>&1)
        d=$(diff <(echo "$old") "${TMP}/${a}.vhost" | grep '^[<>]')
        case "$a" in
            sym) [[ -z "$d" ]] || { ok=0; fail "symfony changed: ${d}"; } ;;
            shop|old|fast) [[ -z "$(grep '^<' <<< "$d")" && "$(grep -c '^>' <<< "$d")" == 4 ]] || { ok=0; fail "${a}: more than the build location changed: ${d}"; } ;;
            site|blog) [[ -z "$(grep '^<' <<< "$d")" && "$(grep -c '^>' <<< "$d")" == 4 ]] || { ok=0; fail "${a}: more than the four lines changed: ${d}"; } ;;
        esac
    done
    [[ $ok -eq 1 ]] && pass "against the previous version: four lines added to custom, WordPress, Laravel and Octane, nothing removed; Symfony byte for byte"
else
    echo "  SKIP: the previous version is not in git here — vhosts not compared with it"
fi

# The app's own directives about /build/assets win: nginx would refuse a duplicate.
A 'app_set old nginx_custom "$(printf "location ^~ /build/assets/ { expires 1h; }" | base64 -w0)"' >/dev/null
v=$(vh old)
[[ "$(grep -c '/build/assets/' <<< "$v")" == 0 ]] && grep -q "include ${TMP}/custom/old.conf;" <<< "$v" && pass "an app whose own directives (cipi nginx edit) name /build/assets keeps them: no duplicate location" || fail "custom directives: ${v}"
A 'app_set old nginx_custom ""' >/dev/null; vh old > "${TMP}/old.vhost"

# Basic auth: Vite's build stays behind it.
A 'app_set shop basic_auth true' >/dev/null
sed -i "s#/etc/nginx/cipi-basicauth#${TMP}/ba#g" "$LIB/app.sh"
mkdir -p "${TMP}/ba" && echo 'u:$apr1$x$y' > "${TMP}/ba/shop.htpasswd"
v=$(vh shop)
grep -A2 'location ~ "^/build/assets/' <<< "$v" | grep -q 'auth_basic "Restricted";' && pass "with basic auth on, /build/assets/ is behind it like every other location" || fail "basic auth: ${v}"
A 'app_set shop basic_auth false' >/dev/null; vh shop > "${TMP}/shop.vhost"

# Custom with a list (cipi php entry): what the operator named runs, even under vendor/.
A 'app_set site php_entry "index.php,vendor/tool/run.php"' >/dev/null
v=$(vh site)
e=$(grep -n '^    location ~ ^/(index\\.php|vendor/tool/run\\.php)\$ {$' <<< "$v" | cut -d: -f1)
r=$(grep -n 'location ~\* (?:\\.(?:sql' <<< "$v" | cut -d: -f1)
o=$(grep -n '^    location ~ \\.php\$ { return 404; }$' <<< "$v" | cut -d: -f1)
[[ -n "$e" && -n "$r" && -n "$o" && "$e" -lt "$r" && "$r" -lt "$o" ]] && pass "custom with php entry: the named files first, then the files never served, then 404 for every other .php" || fail "entry order: e=${e} r=${r} o=${o} ${v}"
cp "$SITES/site" "${TMP}/site-entry.vhost"
A 'app_set site php_entry ""' >/dev/null; vh site > "${TMP}/site.vhost"

# ── what nginx does with them ────────────────────────────────
echo "--- nginx"
if ! command -v nginx >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then
    echo "  SKIP: nginx or curl is not installed — the vhosts were not loaded"
else
    NG="${TMP}/ng"; mkdir -p "$NG/conf" "$NG/logs" "$NG/run" "$NG/tmp"
    cp /etc/nginx/fastcgi_params "$NG/conf/" 2>/dev/null || touch "$NG/conf/fastcgi_params"
    cp /etc/nginx/mime.types "$NG/conf/" 2>/dev/null || echo 'types { text/css css; application/javascript js; }' > "$NG/conf/mime.types"
    PORT=$(( 20000 + RANDOM % 20000 ))
    sed 's/server_name site.example.com;/server_name entry.example.com;/' "${TMP}/site-entry.vhost" > "${TMP}/entry.vhost"
    # A prefix of the app's own (as cipi proxy writes them) next to the build regex.
    sed -i 's#^    location / {$#    location ^~ /build/assets/legacy/ { return 418; }\n    location / {#' "${TMP}/shop.vhost"
    for a in shop site blog sym fast entry; do
        mkdir -p "${NG}/apps/${a}"
        sed -e "s#/var/log/cipi-apps/${a}/#${NG}/apps/${a}/#g" \
            -e "s#listen 80;#listen 127.0.0.1:${PORT};#" -e '/listen \[::\]:80;/d' \
            -e "s#/home/${a}/#${TMP}/www/${a}/#g" -e "s#/home/site/#${TMP}/www/site/#g" -e "s#unix:/run/php/${a}.sock#unix:${NG}/run/${a}.sock#g" -e "s#/var/log/cipi-apps/site/#${NG}/apps/${a}/#g" \
            "${TMP}/${a}.vhost" > "$NG/conf/${a}.conf"
    done
    cat > "$NG/conf/nginx.conf" <<EOF
pid ${NG}/run/nginx.pid;
error_log ${NG}/logs/error.log;
events { worker_connections 64; }
http {
    include mime.types;
    access_log off;
    client_body_temp_path ${NG}/tmp; proxy_temp_path ${NG}/tmp; fastcgi_temp_path ${NG}/tmp; uwsgi_temp_path ${NG}/tmp; scgi_temp_path ${NG}/tmp;
    map \$http_upgrade \$connection_upgrade { default upgrade; '' close; }
    include ${NG}/conf/shop.conf;
    include ${NG}/conf/site.conf;
    include ${NG}/conf/blog.conf;
    include ${NG}/conf/sym.conf;
    include ${NG}/conf/fast.conf;
    include ${NG}/conf/entry.conf;
}
EOF
    if out=$(/usr/sbin/nginx -t -p "$NG" -c "$NG/conf/nginx.conf" 2>&1 || nginx -t -p "$NG" -c "$NG/conf/nginx.conf" 2>&1); then
        pass "nginx -t takes the six vhosts (a ^~ prefix next to the build regex included)"
    else
        fail "nginx -t: ${out}"
    fi
    # The trees the vhosts serve.
    W="${TMP}/www"
    mkdir -p "$W/site/htdocs/vendor/phpunit/phpunit/src/Util/PHP" "$W/site/htdocs/vendor/composer" "$W/site/htdocs/vendor/bootstrap/css" \
             "$W/site/htdocs/node_modules/jquery/dist" "$W/site/htdocs/css" \
             "$W/blog/current/wp-content/uploads" "$W/blog/current/wp-content/plugins/foo/vendor/phpunit/phpunit" \
             "$W/shop/current/public/build/assets" "$W/shop/current/public/css" "$W/fast/current/public/build/assets"
    for f in backup.sql dump.sql.gz config.php.bak config.php~ index.php.swp php.ini error_log app.log composer.json composer.lock auth.json config.php.dist \
             vendor/phpunit/phpunit/src/Util/PHP/eval-stdin.php vendor/composer/installed.json vendor/autoload.php node_modules/x.php \
             vendor/bootstrap/css/bootstrap.min.css node_modules/jquery/dist/jquery.min.js css/site.css setup.sh index.html; do
        echo "secret-or-asset $f" > "$W/site/htdocs/$f"
    done
    for f in wp-config.php.bak wp-content/debug.log backup.sql.zip wp-content/plugins/foo/vendor/phpunit/phpunit/x.txt wp-content/uploads/photo.jpg style.css; do
        echo "x $f" > "$W/blog/current/$f"
    done
    echo 'console.log(1)' > "$W/shop/current/public/build/assets/app-4f2a91c3.js"
    echo 'console.log(2)' > "$W/shop/current/public/build/assets/app.js"
    echo 'console.log(3)' > "$W/shop/current/public/build/assets/app-settings.js"
    echo '<?php echo 1;' > "$W/shop/current/public/build/assets/x-4f2a91c3.php"
    mkdir -p "$W/site/htdocs/vendor/tool"; echo '<?php' > "$W/site/htdocs/vendor/tool/run.php"
    echo 'body{}' > "$W/shop/current/public/css/app.css"
    # The custom vhost's error_page 404 /404.html: a site's own page (without
    # one the 404 goes on to index.php, the app's — never to the file asked).
    echo 'not found' > "$W/site/htdocs/404.html"
    echo 'console.log(1)' > "$W/fast/current/public/build/assets/app-4f2a91c3.js"
    # nginx's workers are not root: they read the trees as anybody does.
    chmod 755 "$TMP"; chmod -R a+rX "$W"
    /usr/sbin/nginx -p "$NG" -c "$NG/conf/nginx.conf" -g 'daemon off;' 2>"$NG/logs/stderr" &
    NGX_PID=$!
    for _ in $(seq 1 50); do curl -s -o /dev/null "http://127.0.0.1:${PORT}/" && break; sleep 0.1; done
    code() { curl -s -o /dev/null -w '%{http_code}' -H "Host: $1" "http://127.0.0.1:${PORT}$2"; }
    hdr()  { curl -s -D - -o /dev/null -H "Host: $1" "http://127.0.0.1:${PORT}$2"; }
    bad=""
    for u in /backup.sql /dump.sql.gz /config.php.bak /config.php~ /index.php.swp /php.ini /error_log /app.log /composer.json /composer.lock /auth.json /config.php.dist \
             /vendor/phpunit/phpunit/src/Util/PHP/eval-stdin.php /vendor/composer/installed.json /vendor/autoload.php /node_modules/x.php; do
        c=$(code site.example.com "$u"); [[ "$c" == 404 ]] || bad="${bad} ${u}=${c}"
        curl -s -H "Host: site.example.com" "http://127.0.0.1:${PORT}${u}" | grep -q 'secret-or-asset' && bad="${bad} ${u}:content"
    done
    [[ -z "$bad" ]] && pass "custom app: dumps, backups, editors' copies, logs, ini, Composer's files and PHP under vendor/ answer 404" || fail "custom served:${bad}"
    bad=""
    for u in /vendor/bootstrap/css/bootstrap.min.css /node_modules/jquery/dist/jquery.min.js /css/site.css /setup.sh /index.html; do
        c=$(code site.example.com "$u"); [[ "$c" == 200 ]] || bad="${bad} ${u}=${c}"
    done
    [[ -z "$bad" ]] && pass "…and a site's own assets under vendor/ and node_modules/, its CSS, an installer (.sh), its pages are served as before" || fail "custom refused:${bad}"
    c=$(code site.example.com /index.php); [[ "$c" == 502 ]] && pass "custom: /index.php still goes to PHP-FPM (502: no pool in this test)" || fail "custom index.php: ${c}"
    bad=""
    for u in /wp-config.php.bak /wp-content/debug.log /backup.sql.zip /wp-content/plugins/foo/vendor/phpunit/phpunit/x.txt; do
        c=$(code blog.example.com "$u"); [[ "$c" == 404 ]] || bad="${bad} ${u}=${c}"
    done
    [[ -z "$bad" ]] && pass "WordPress: wp-config.php.bak, debug.log, a zipped dump, a plugin's PHPUnit answer 404" || fail "wordpress served:${bad}"
    [[ "$(code blog.example.com /wp-content/uploads/photo.jpg)" == 200 && "$(code blog.example.com /style.css)" == 200 ]] && pass "…uploads and the theme's files are served" || fail "wordpress assets"
    h=$(hdr shop.example.com /build/assets/app-4f2a91c3.js)
    grep -q '^HTTP/1.1 200' <<< "$h" && grep -qi '^Cache-Control: max-age=315360000' <<< "$h" && grep -qi '^Expires: ' <<< "$h" \
        && grep -qi '^X-Content-Type-Options: nosniff' <<< "$h" && grep -qi '^X-Frame-Options: SAMEORIGIN' <<< "$h" \
        && pass "Laravel: a Vite asset is kept by the browser (Cache-Control max-age, Expires), security headers still sent" || fail "build asset headers: ${h}"
    h=$(hdr shop.example.com /css/app.css)
    grep -q '^HTTP/1.1 200' <<< "$h" && ! grep -qi '^Cache-Control' <<< "$h" && ! grep -qi '^Expires' <<< "$h" \
        && pass "…a stylesheet outside the build gets no lifetime: after a deploy the browser asks again" || fail "plain css headers: ${h}"
    c=$(code shop.example.com /build/assets/gone-0000.js); [[ "$c" == 502 || "$c" == 404 ]] && pass "a build asset that is gone is not served from somewhere else (${c}: Laravel's 404 page through index.php)" || fail "missing asset: ${c}"
    bad=""
    for u in /build/assets/app.js /build/assets/app-settings.js; do
        h=$(hdr shop.example.com "$u")
        grep -q '^HTTP/1.1 200' <<< "$h" && ! grep -qi '^Cache-Control' <<< "$h" && ! grep -qi '^Expires' <<< "$h" || bad="${bad} ${u}"
    done
    [[ -z "$bad" ]] && pass "…a build that keeps its names (app.js, app-settings.js) gets no lifetime" || fail "unhashed build names cached:${bad}"
    c=$(code shop.example.com /build/assets/x-4f2a91c3.php); [[ "$c" == 502 ]] && pass "…and PHP under build/assets goes to PHP-FPM as before, never served as text" || fail "php in build: ${c}"
    [[ "$(code shop.example.com /build/assets/legacy/x-4f2a91c3.js)" == 418 ]] && pass "…a ^~ prefix of the app's own (cipi proxy, cipi redirect) still wins" || fail "prefix lost"
    c=$(code entry.example.com /vendor/tool/run.php); c2=$(code entry.example.com /vendor/phpunit/phpunit/src/Util/PHP/eval-stdin.php); c3=$(code entry.example.com /backup.sql)
    [[ "$c" == 502 && "$c2" == 404 && "$c3" == 404 ]] && pass "custom with php entry: vendor/tool/run.php, named, runs; PHPUnit and backup.sql answer 404" || fail "entry site: ${c} ${c2} ${c3}"
    h=$(hdr fast.example.com /build/assets/app-4f2a91c3.js)
    grep -q '^HTTP/1.1 200' <<< "$h" && grep -qi '^Cache-Control: max-age=315360000' <<< "$h" && pass "Octane: the same, served by nginx" || fail "octane build: ${h}"
    kill "$NGX_PID" 2>/dev/null; wait "$NGX_PID" 2>/dev/null; NGX_PID=""
fi

# ── migration 5.30.0, section 5: every PHP app's vhost written again ──
echo "--- migration 5.30.0: the vhosts written again"
MIG="${TMP}/mig5.sh"
{
    printf '%s\n' "$RUNC"
    sed -n '/^# ── 5 ──/,/^echo "Migration 5.30.0 complete"/p' "${ROOT}/lib/migrations/5.30.0.sh" \
        | sed "s#/etc/nginx/sites-available#${SITES}#g"
} > "$MIG"
cat > "$B/nginx" <<'NGX'
#!/bin/bash
echo "nginx $*" >> "$T/calls"
[[ -f "$T/nginx-broken" ]] && exit 1
if [[ -f "$T/nginx-refuses-new" ]] && grep -qs 'Never served (#618)' "$T"/sites/*; then exit 1; fi
exit 0
NGX
printf '#!/bin/bash\nexit 0\n' > "$B/id"; chmod +x "$B/nginx" "$B/id"
jq '. + {"front":{"user":"front","domain":"front.example.com","php":"8.4","custom":true,"runtime":"node","node_mode":"spa","node_output":"dist"}}' "${TMP}/cfg/apps.json" > "${TMP}/cfg/a.json" && mv "${TMP}/cfg/a.json" "${TMP}/cfg/apps.json"
old_vhosts() { for a in shop old site blog sym fast front; do echo "OLD ${a}" > "${SITES}/${a}"; done; rm -f "$T/calls"; }
mig() { PATH="${B}:${PATH}" bash "$MIG" 2>&1; }
old_vhosts
out=$(mig); rc=$?
ok=1
for a in site blog; do grep -q 'Never served (#618)' "${SITES}/${a}" || { ok=0; fail "${a}: not written again"; }; done
for a in shop old fast; do grep -q 'build/assets' "${SITES}/${a}" || { ok=0; fail "${a}: not written again"; }; done
grep -qF 'location ~ ^/index\.php(/|$) {' "${SITES}/sym" || { ok=0; fail "sym not written again"; }
[[ "$(cat "${SITES}/front")" == "OLD front" ]] || { ok=0; fail "a Node app's vhost was touched"; }
grep -q '# PHP runs from these files alone (cipi php entry shop): index.php' "${SITES}/shop" || { ok=0; fail "shop lost its php entry"; }
[[ $rc -eq 0 && $ok -eq 1 ]] && grep -q 'vhosts: 6 PHP app(s) written again' <<< "$out" && grep -q 'systemctl reload nginx' "$T/calls" 2>/dev/null \
    && pass "every PHP app's vhost is written again — php entry kept — a Node app's is not, nginx reloaded" || fail "migration rewrite: rc=${rc} ${out}"
old_vhosts; touch "$T/nginx-refuses-new"
out=$(mig); rc=$?
ok=1; for a in shop old site blog sym fast front; do [[ "$(cat "${SITES}/${a}")" == "OLD ${a}" ]] || ok=0; done
[[ $rc -eq 0 && $ok -eq 1 ]] && grep -q 'nginx -t refused the new vhosts — every one was put back' <<< "$out" \
    && pass "nginx -t refuses them: every vhost is put back as it was, the migration goes on" || fail "rollback: rc=${rc} ${out} $(head -2 "${SITES}/site")"
rm -f "$T/nginx-refuses-new"; old_vhosts; touch "$T/nginx-broken"
out=$(mig); rc=$?
ok=1; for a in shop old site blog sym fast front; do [[ "$(cat "${SITES}/${a}")" == "OLD ${a}" ]] || ok=0; done
[[ $rc -eq 0 && $ok -eq 1 ]] && grep -q 'nginx -t fails before any vhost is written' <<< "$out" && ! grep -q 'reload' "$T/calls" \
    && pass "nginx -t failing already: nothing is written, nothing reloaded, and it is said" || fail "broken before: rc=${rc} ${out}"
rm -f "$T/nginx-broken"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
