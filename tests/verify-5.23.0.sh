#!/bin/bash
# 5.23.0: an exact name and another app's wildcard, and WordPress and Symfony
# apps deployed in releases.
#  - the wildcard guard (nginx_wildcard_guard_plan / _render / _sync): a name
#    under another app's "*.example.com" whose own vhost is not on 443 (no
#    certificate) or not on 443/udp (HTTP/3 on, a vhost that does not answer
#    QUIC — the panel's) is held there and refused; the apex, a name of the
#    wildcard's own file, a name on another port, a name with HTTPS of its
#    own are not; nginx's matching (any depth, nested wildcards, the longest
#    one named); quotes and braces in a vhost do not lose the parser; written
#    once, removed when there is nothing to hold, taken out again when nginx
#    would not load it, kept when nginx refuses something else; nothing below
#    nginx 1.19.4; before every reload, every vhost write, HTTP/3 on and off;
#    it sorts after every app; `cipi nginx wildcards --json`; migration 5.23.0;
#  - WordPress and Symfony (lib/frameworks.sh): the .env, Cipi's wp-config.php
#    (run by PHP over a release whose wp-config.php is a link to shared/), the
#    Deployer recipes as Cipi writes them (php -l, the shared paths, migrate on
#    and off), the vhosts, the pool's open_basedir, the crontab, the
#    database's engine, backups, the scan's upload folders, the object cache,
#    deploy-config, sync, help and completion.
# nginx, systemctl, sudo and crontab are stubs. Run from repo root: bash tests/verify-5.23.0.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== Cipi 5.23.0 regression checks ==="

v=$(tr -d "[:space:]" < "${ROOT}/version.md"); [[ "$(printf "%s\n%s\n" 5.23.0 "$v" | sort -V | head -1)" == 5.23.0 ]] && pass "version.md >= 5.23.0" || fail "version.md"
grep -q '^## \[5.23.0\]' "${ROOT}/CHANGELOG.md" && pass "CHANGELOG 5.23.0" || fail "CHANGELOG"
for f in common.sh app.sh nginx.sh frameworks.sh deploy.sh backup.sh git.sh object-cache.sh scan.sh sync.sh completion.sh migrations/5.23.0.sh; do
    bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"
done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
fn() { sed -n "/^$2() {/,/^}/p" "${LIB}/$1"; }
# Read whole, then looked at: grep -q stops at the first match, the writer is
# left with a closed pipe, and pipefail reports the match as a failure.
hasq() { local t; t=$(cat); grep -q "$@" <<< "$t"; }

# ── stubs ────────────────────────────────────────────────────
B="${TMP}/bin"; mkdir -p "$B"
# nginx: its version from a file; -t fails when a file says so (NGINX_REFUSE in
# it), or when the guard is loaded and NGINX_REFUSE_GUARD exists.
cat > "${B}/nginx" <<'STUB'
#!/bin/bash
case "$1" in
    -v) echo "nginx version: nginx/$(cat "$FAKE/version" 2>/dev/null || echo 1.29.3)" >&2 ;;
    -t)
        for f in "$FAKE"/en/* "$FAKE"/cd/*.conf; do
            [ -f "$f" ] || continue
            grep -q NGINX_REFUSE "$f" && { echo "nginx: [emerg] refused in $f" >&2; exit 1; }
            case "$f" in *cipi-wildcard-guard) [ -e "$FAKE/refuse-guard" ] && { echo "nginx: [emerg] guard" >&2; exit 1; } ;; esac
        done
        echo "nginx: configuration file /etc/nginx/nginx.conf test is successful" >&2 ;;
esac
exit 0
STUB
printf '#!/bin/bash\necho "$*" >> "$FAKE/systemctl.log"\nexit 0\n' > "${B}/systemctl"
# The app is a directory, not a user: sudo runs the command as whoever runs the test.
printf '%s\n' '#!/bin/bash' 'while [[ "${1:-}" == -* ]]; do case "$1" in -u) shift 2 ;; --) shift; break ;; *) shift ;; esac; done' 'exec "$@"' > "${B}/sudo"
printf '#!/bin/bash\n[[ "$1" == -u ]] && shift 2\n[[ "${1:-}" == - ]] && cat > "$FAKE/crontab.$$" && mv "$FAKE/crontab.$$" "$FAKE/crontab"\nexit 0\n' > "${B}/crontab"
chmod +x "${B}/"*

F="${TMP}/ng"; mkdir -p "$F/en" "$F/av" "$F/cd" "${TMP}/cfg" "${TMP}/log"
export FAKE="$F" CIPI_LIB="$LIB" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log"
export CIPI_NGINX_ENABLED="$F/en" CIPI_NGINX_AVAILABLE="$F/av" CIPI_NGINX_CONFD="$F/cd"
RUNC=$(printf 'set -euo pipefail\nRED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""\nsource "$CIPI_LIB/common.sh"\n')
L() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"$1" L "${@:2}" 2>&1; }
GUARD="$F/av/~cipi-wildcard-guard"; GLINK="$F/en/~cipi-wildcard-guard"

site() {   # <name> — the vhost from stdin, enabled
    cat > "$F/av/$1"; ln -sfn "$F/av/$1" "$F/en/$1"
}
tls_wild() {   # the wildcard app, on 443 (and QUIC with $1 = quic)
    {
        echo 'server {'
        echo '    listen 443 ssl;'
        echo '    listen [::]:443 ssl;'
        [[ "${1:-}" == quic ]] && printf '    listen 443 quic;\n    listen [::]:443 quic;\n'
        cat <<'EOF'
    ssl_certificate /etc/letsencrypt/live/example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/example.com/privkey.pem;
    server_name example.com *.example.com;
    add_header Alt-Svc 'h3=":443"; ma=86400' always;
    location = /json { return 200 "{\"a\": {\"b\": 1}}"; }   # braces in quotes
    location / { try_files $uri /index.php?$query_string; }
}

server {
    listen 443 ssl;
    listen [::]:443 ssl;
    server_name www.shop.example.com;
    return 301 https://example.com$request_uri;
}

# Written by Cipi with the certificate: HTTP → HTTPS for every name above.
server {
    listen 80;
    listen [::]:80;
    server_name example.com *.example.com www.shop.example.com;
    location / {
        return 301 https://$host$request_uri;
    }
}
EOF
    } | site shop
}
http_only() {   # <app> <names…>
    local a="$1"; shift
    printf 'server {\n    listen 80;\n    listen [::]:80;\n    server_name %s;\n    root /home/%s/current/public;\n}\n' "$*" "$a" | site "$a"
}
with_tls() {   # <app> <names…>
    local a="$1"; shift
    printf 'server {\n    listen 443 ssl;\n    listen [::]:443 ssl;\n    server_name %s;\n}\nserver {\n    listen 80;\n    listen [::]:80;\n    server_name %s;\n}\n' "$*" "$*" | site "$a"
}
reset_ng() { rm -rf "$F/en" "$F/av" "$F/cd"; mkdir -p "$F/en" "$F/av" "$F/cd"; rm -f "$F/refuse-guard" "$F/version" "$F/systemctl.log"; }
plan() { L 'nginx_wildcard_guard_plan'; }

echo "--- the guard's plan: what nginx would send to the wildcard's app"
reset_ng; tls_wild; http_only crm crm.example.com
o=$(plan)
[[ "$o" == $'tcp\tcrm.example.com\t*.example.com\tcrm\tshop' ]] && pass "crm.example.com without HTTPS, under *.example.com with it: held on 443" || fail "plan: ${o}"
with_tls crm crm.example.com
[[ -z "$(plan)" ]] && pass "…not once crm has HTTPS of its own" || fail "plan with TLS: $(plan)"
reset_ng; tls_wild; http_only apex example.org
[[ -z "$(plan)" ]] && pass "a name of another domain: nothing" || fail "other domain: $(plan)"
reset_ng; tls_wild
[[ -z "$(plan)" ]] && pass "the apex, and www.shop.example.com of the wildcard's own file: nothing (nginx does not match example.com with *.example.com)" || fail "own names: $(plan)"
reset_ng; tls_wild; http_only deep a.b.example.com
[[ "$(plan | cut -f2)" == "a.b.example.com" ]] && pass "a.b.example.com: *.example.com matches it at any depth in nginx, held" || fail "deep: $(plan)"
reset_ng; tls_wild; http_only tenant '*.crm.example.com' crm.example.com
[[ "$(plan | cut -f2 | paste -sd' ' -)" == '*.crm.example.com crm.example.com' ]] && pass "a nested wildcard without HTTPS and its apex: both held (nginx takes the longest wildcard)" || fail "nested: $(plan)"
reset_ng; tls_wild; with_tls tenant '*.crm.example.com'; http_only crmx x.crm.example.com
o=$(plan)
[[ "$(cut -f2,3 <<< "$o")" == $'x.crm.example.com\t*.crm.example.com' ]] && pass "…and the wildcard named is the one nginx would take: the longest" || fail "longest: ${o}"
reset_ng; tls_wild; printf 'server {\n    listen 9100;\n    server_name stats.example.com;\n}\n' | site metrics
[[ -z "$(plan)" ]] && pass "a name served on another port only (metrics): not a web vhost, left alone" || fail "other port: $(plan)"
reset_ng; tls_wild; printf 'server {\n    server_name nolisten.example.com;\n}\n' | site bare
[[ "$(plan | cut -f2)" == "nolisten.example.com" ]] && pass "a server block without listen is on :80 for nginx: held" || fail "no listen: $(plan)"
reset_ng; http_only shop2 '*.example.com'; http_only crm crm.example.com
[[ -z "$(plan)" ]] && pass "a wildcard without HTTPS: nothing to hold" || fail "wildcard on 80: $(plan)"

echo "--- HTTP/3: the QUIC socket"
reset_ng; tls_wild quic; with_tls crm crm.example.com
o=$(plan)
[[ "$o" == $'quic\tcrm.example.com\t*.example.com\tcrm\tshop' ]] && pass "crm on 443 over TCP, not over QUIC, under a wildcard that answers QUIC: held on 443/udp only" || fail "quic: ${o}"
printf 'server {\n    listen 443 ssl; # managed by Certbot\n    listen [::]:443 ssl ipv6only=on; # managed by Certbot\n    server_name panel.example.com;\n}\n' | site cipi-gui
[[ "$(plan | awk -F'\t' '$2 == "panel.example.com" { print $1 }')" == quic ]] && pass "the panel's vhost (certbot's, no QUIC): held on 443/udp" || fail "panel: $(plan)"
http_only blog blog.example.com
[[ "$(plan | awk -F'\t' '$2 == "blog.example.com" { print $1 }')" == both ]] && pass "a name with no HTTPS at all under a QUIC wildcard: both sockets" || fail "both: $(plan)"

echo "--- the file"
reset_ng; tls_wild quic; http_only blog blog.example.com; with_tls crm crm.example.com; http_only api api.example.com
r=$(L 'nginx_wildcard_guard_plan | _nginx_wildcard_guard_render')
grep -q '^# Managed by Cipi' <<< "$r" && grep -qF 'blog.example.com' <<< "$r" && pass "a header that says what it is and names every name" || fail "header: ${r}"
[[ "$(grep -c '^server {$' <<< "$r")" == 2 ]] && pass "one server block per set of sockets (both, quic)" || fail "blocks: $(grep -c '^server {$' <<< "$r")"
awk '/^server \{/{b=""} {b=b $0 "\n"} /^\}/{ if (b ~ /server_name api.example.com blog.example.com;/ && b ~ /listen 443 ssl;/ && b ~ /listen \[::\]:443 quic;/) ok=1 } END { exit !ok }' <<< "$r" \
    && pass "api and blog: 443 over TCP and QUIC, in one block" || fail "both block: ${r}"
awk '/^server \{/{b=""} {b=b $0 "\n"} /^\}/{ if (b ~ /server_name crm.example.com;/ && b !~ /listen 443 ssl;/ && b ~ /    listen 443 quic;/) ok=1 } END { exit !ok }' <<< "$r" \
    && pass "crm: QUIC only" || fail "quic block: ${r}"
[[ "$(grep -c 'ssl_reject_handshake on;' <<< "$r")" == 2 && "$(grep -c 'return 421;' <<< "$r")" == 2 ]] \
    && pass "each block refuses the handshake, and answers 421 to a connection opened for another name" || fail "reject/421"
grep -q 'default_server\|reuseport' <<< "$r" && fail "the guard claims a default or socket options" || pass "no default_server, no socket options: those stay where they are"
# nginx_http3_foreign (lib/nginx.sh) lets "    listen 443 quic;" through as Cipi's: the guard must use exactly that.
grep -E '^[[:space:]]*listen[^;]*quic' <<< "$r" | grep -vqE '^    listen (\[::\]:)?443 quic;$' && fail "QUIC lines the HTTP/3 check would take for someone else's" || pass "its QUIC lines are the two nginx_http3_foreign knows as Cipi's"
[[ "$(printf '%s\n' zzzzzzzz~ "~cipi-wildcard-guard" zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz 000-cipi-default cipi-gui | LC_ALL=C sort | tail -n 1)" == "~cipi-wildcard-guard" ]] \
    && pass "the file sorts after any app name (C order, as nginx's include): a vhost that takes the name wins over a guard not yet rewritten" || fail "sort order"

echo "--- sync"
reset_ng; tls_wild; http_only crm crm.example.com
o=$(L 'nginx_wildcard_guard_sync; echo rc=$?')
[[ "$o" == *rc=0* && -f "$GUARD" && -L "$GLINK" && "$(readlink "$GLINK")" == "$GUARD" ]] && grep -q 'server_name crm.example.com;' "$GUARD" \
    && pass "written in sites-available, enabled with a link" || fail "sync: ${o}"
m=$(stat -c %Y "$GUARD"); sleep 1; L 'nginx_wildcard_guard_sync' >/dev/null
[[ "$(stat -c %Y "$GUARD")" == "$m" ]] && pass "unchanged: not written again" || fail "rewritten for nothing"
with_tls crm crm.example.com; L 'nginx_wildcard_guard_sync' >/dev/null
[[ ! -e "$GUARD" && ! -e "$GLINK" ]] && pass "crm gets HTTPS: the guard goes" || fail "not removed"
http_only crm crm.example.com; touch "$F/refuse-guard"
o=$(L 'nginx_wildcard_guard_sync; echo rc=$?')
[[ "$o" == *rc=0* && ! -e "$GUARD" && ! -e "$GLINK" && "$o" == *"would not load"* ]] && pass "nginx would not load it: taken out again, with a warning, and the reload goes on" || fail "refused guard: ${o}"
rm -f "$F/refuse-guard"; echo '# NGINX_REFUSE' > "$F/cd/broken.conf"
o=$(L 'nginx_wildcard_guard_sync; echo rc=$?')
[[ "$o" == *rc=0* && -f "$GUARD" && -L "$GLINK" ]] && pass "nginx refuses something else: the guard stays (nginx -t says what)" || fail "other error: ${o}"
rm -f "$F/cd/broken.conf"
reset_ng; tls_wild; http_only crm crm.example.com; echo 1.18.0 > "$F/version"
L 'nginx_wildcard_guard_sync' >/dev/null; [[ ! -e "$GUARD" ]] && pass "nginx below 1.19.4 (no ssl_reject_handshake): no guard" || fail "old nginx"
rm -f "$F/version"
o=$(L 'reload_nginx; echo rc=$?')
[[ "$o" == *rc=0* && -L "$GLINK" ]] && grep -q 'reload nginx' "$F/systemctl.log" && pass "reload_nginx writes it before the test and the reload" || fail "reload_nginx: ${o}"
[[ "$(fn common.sh reload_nginx | grep -n 'nginx_wildcard_guard_sync' | head -n 1 | cut -d: -f1)" -lt "$(fn common.sh reload_nginx | grep -n 'if ! nginx -t' | head -n 1 | cut -d: -f1)" ]] \
    && pass "…before nginx -t" || fail "order in reload_nginx"
fn app.sh _create_nginx_vhost | hasq 'nginx_wildcard_guard_sync' && pass "every vhost Cipi writes (_create_nginx_vhost) syncs it" || fail "_create_nginx_vhost"
for f in _nginx_http3_on _nginx_http3_off; do
    [[ "$(fn nginx.sh "$f" | grep -c 'nginx_wildcard_guard_sync')" -ge 3 ]] || fail "${f}"
done && pass "HTTP/3 on and off: written with the vhosts' QUIC lines, and again after every way back" || true

echo "--- cipi nginx wildcards"
reset_ng; tls_wild; http_only crm crm.example.com; echo '{"crm":{"domain":"crm.example.com"},"shop":{"domain":"example.com"}}' > "${TMP}/cfg/apps.json"
o=$(PATH="${B}:${PATH}" bash -c "${RUNC}"$'\nsource "$CIPI_LIB/nginx.sh"\nvault_read() { cat "$CIPI_CONFIG/$1"; }\nnginx_command wildcards --json' 2>&1)
jq -e '.names | length == 1 and .[0].name == "crm.example.com" and .[0].wildcard == "*.example.com" and .[0].vhost == "crm" and .[0].wildcard_vhost == "shop" and .[0].https == true and .[0].http3 == false' <<< "$o" >/dev/null \
    && pass "--json: the name, the wildcard, both vhosts, which sockets" || fail "json: ${o}"
o=$(PATH="${B}:${PATH}" bash -c "${RUNC}"$'\nsource "$CIPI_LIB/nginx.sh"\nvault_read() { cat "$CIPI_CONFIG/$1"; }\nnginx_command wildcards' 2>&1)
[[ "$o" == *"crm.example.com"* && "$o" == *"cipi ssl install crm"* ]] && pass "the report names the fix: cipi ssl install crm" || fail "report: ${o}"
grep -q 'cipi nginx wildcards' "${ROOT}/cipi" && grep -q 'wildcards' "${LIB}/completion.sh" && pass "help and completion" || fail "help/completion"

echo "--- migration 5.23.0"
reset_ng; tls_wild; http_only crm crm.example.com
o=$(PATH="${B}:${PATH}" bash "${LIB}/migrations/5.23.0.sh" 2>&1); rc=$?
[[ $rc -eq 0 && -L "$GLINK" && "$o" == *"crm.example.com (under *.example.com)"* ]] && grep -q 'reload nginx' "$F/systemctl.log" \
    && pass "writes the guard, reloads nginx, names what it holds" || fail "migration: rc=${rc} ${o}"
rm -f "$F/systemctl.log"; o=$(PATH="${B}:${PATH}" bash "${LIB}/migrations/5.23.0.sh" 2>&1); rc=$?
[[ $rc -eq 0 && "$o" == *"already in place"* && ! -f "$F/systemctl.log" ]] && pass "run again: nothing to reload" || fail "migration twice: ${o}"
reset_ng; tls_wild
o=$(PATH="${B}:${PATH}" bash "${LIB}/migrations/5.23.0.sh" 2>&1); rc=$?
[[ $rc -eq 0 && ! -e "$GLINK" && "$o" == *"No name"* ]] && pass "a server with nothing to hold: nothing written" || fail "migration nothing: ${o}"

# ══ WordPress and Symfony ════════════════════════════════════
echo "--- lib/frameworks.sh"
FW=$(printf '%s\nsource "$CIPI_LIB/frameworks.sh"\n' "$RUNC")
FWL() { PATH="${B}:${PATH}" bash -c "${FW}"$'\n'"$1" L "${@:2}" 2>&1; }
e=$(FWL 'fw_wordpress_env shop www.example.com staging "" shop S3cret 3306')
grep -qx 'DB_NAME=shop' <<< "$e" && grep -qx 'DB_PASSWORD=S3cret' <<< "$e" && grep -qx 'DB_HOST=127.0.0.1:3306' <<< "$e" && grep -qx 'WP_HOME=https://www.example.com' <<< "$e" \
    && grep -qx 'WP_SITEURL=https://www.example.com' <<< "$e" && grep -qx 'WP_ENVIRONMENT_TYPE=staging' <<< "$e" && grep -qx 'DISABLE_WP_CRON=true' <<< "$e" && grep -qx 'DISALLOW_FILE_MODS=true' <<< "$e" \
    && pass "WordPress .env: database, URLs, environment, cron and file mods" || fail "wp env: ${e}"
[[ "$(grep -cE '^(AUTH|SECURE_AUTH|LOGGED_IN|NONCE)_(KEY|SALT)=[A-Za-z0-9]{64}$' <<< "$e")" == 8 ]] && pass "eight salts, 64 letters and digits each" || fail "salts"
[[ "$(FWL 'fw_wordpress_env s a.test qa web s p' | grep '^WP_SITEURL=')" == "WP_SITEURL=https://a.test/wp" && "$(FWL 'fw_wordpress_env s a.test qa web s p' | grep '^WP_ENV=')" == "WP_ENV=production" ]] \
    && pass "Bedrock: WordPress in /wp; an environment WordPress does not know is production to it" || fail "bedrock env"
e=$(FWL 'fw_symfony_env api api.test staging pgsql api P4ss')
grep -qx 'APP_ENV=prod' <<< "$e" && grep -qE '^APP_SECRET=[A-Za-z0-9]{64}$' <<< "$e" && grep -qx 'DATABASE_URL="postgresql://api:P4ss@127.0.0.1:5432/api?charset=utf8"' <<< "$e" && grep -qx 'CIPI_ENV=staging' <<< "$e" \
    && pass "Symfony .env (.env.local): prod, a secret, DATABASE_URL" || fail "sf env: ${e}"
[[ "$(FWL 'fw_symfony_env api api.test production' | grep -c DATABASE_URL)" == 0 ]] && pass "…no database: no DATABASE_URL" || fail "sf no db"
[[ "$(FWL 'fw_shared_dirs wordpress ""')" == "wp-content/uploads" && "$(FWL 'fw_shared_dirs wordpress web')" == "web/app/uploads" && "$(FWL 'fw_shared_dirs symfony public' | paste -sd' ' -)" == "var/log var/sessions" ]] \
    && pass "shared folders: the uploads (classic, Bedrock), var/log and var/sessions" || fail "shared dirs"

if command -v php >/dev/null 2>&1; then
    W="${TMP}/wp"; mkdir -p "$W/shared" "$W/releases/3"
    FWL 'fw_wordpress_env shop www.example.com production "" shop "S3cret" 3306' > "$W/shared/.env"
    echo 'DB_PREFIX="cipi_" # a comment' >> "$W/shared/.env"
    FWL 'fw_wordpress_config shop ""' | sed "s#/home/shop/current/#${W}/current/#" > "$W/shared/wp-config.php"
    php -n -l "$W/shared/wp-config.php" >/dev/null 2>&1 && pass "wp-config.php: php -l" || fail "wp-config.php syntax"
    ln -sfn "$W/releases/3" "$W/current"; ln -sfn "../../shared/wp-config.php" "$W/releases/3/wp-config.php"
    printf '%s\n' '<?php define("ABSPATH", __DIR__ . "/"); require ABSPATH . "wp-config.php";' > "$W/releases/3/wp-load.php"
    printf '%s\n' '<?php echo json_encode(["db" => DB_NAME, "pw" => DB_PASSWORD, "home" => WP_HOME, "mods" => DISALLOW_FILE_MODS, "cron" => DISABLE_WP_CRON, "debug" => WP_DEBUG, "prefix" => $table_prefix, "abs" => ABSPATH, "charset" => DB_CHARSET]);' > "$W/releases/3/wp-settings.php"
    o=$(php -n "$W/current/wp-load.php" 2>&1)
    jq -e --arg abs "$W/releases/3/" '.db == "shop" and .pw == "S3cret" and .home == "https://www.example.com" and .mods == true and .cron == true and .debug == false and .prefix == "cipi_" and .abs == $abs and .charset == "utf8mb4"' <<< "$o" >/dev/null \
        && pass "loaded through a release's link to shared/: reads shared/.env (quotes, comments), booleans, the prefix; ABSPATH is the release" || fail "wp-config run: ${o}"
    grep -q "That's all, stop editing" "$W/shared/wp-config.php" && grep -q "require_once ABSPATH . 'wp-settings.php';" "$W/shared/wp-config.php" \
        && pass "…with the two lines the object cache inserts its block above" || fail "ocache anchors"
else
    pass "(php not installed: wp-config.php not run)"
fi

echo "--- the Deployer recipes, as Cipi writes them"
AH="${TMP}/ah"; mkdir -p "$AH"
hlp=$(for f in app_as app_sh app_call app_of_path _app_reown _app_dir_do _app_own_check _app_file_op app_read app_write app_append app_sed app_rm app_mkdir; do fn common.sh "$f"; done | sed "s#/home/#${AH}/#g")
recipe() {   # <type> <app json> — prints deploy.php
    local app="$1" json="$2"
    rm -rf "${AH:?}/${app}"; mkdir -p "${AH}/${app}"
    PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"vault_read() { printf '%s' '{\"${app}\": ${json}}'; }"$'\n'"source \"\$CIPI_LIB/app.sh\""$'\n'"${hlp}"$'\n'"
        for f in _create_deployer_config_from_template deployer_audit_ensure_hook deployer_release_name_ensure_hook; do eval \"\$(declare -f \$f | sed 's|/home/|${AH}/|g')\"; done
        _create_deployer_config_from_template \"\$(app_framework ${app})\" ${app} git@github.com:a/b.git main 8.4 && echo REACHED" >/dev/null 2>"${TMP}/recipe.err"
    cat "${AH}/${app}/.deployer/deploy.php" 2>/dev/null
}
wp=$(recipe shop '{"php":"8.4","branch":"main","custom":true,"framework":"wordpress","docroot":""}')
grep -q "require 'recipe/common.php';" <<< "$wp" && ! grep -q '__CIPI_' <<< "$wp" && grep -qF "set('shared_files', ['wp-config.php']);" <<< "$wp" && grep -qF "set('shared_dirs', ['wp-content/uploads']);" <<< "$wp" \
    && pass "WordPress: shared wp-config.php and uploads, no placeholder left" || fail "wp recipe: $(cat "${TMP}/recipe.err") ${wp:0:300}"
grep -q 'cipi:deploy-audit' <<< "$wp" && grep -q "after('deploy:symlink', 'cipi:audit:published');" <<< "$wp" && grep -q 'cipi:release-name' <<< "$wp" \
    && pass "…with the deploy audit of a release recipe (not a custom app's) and the release numbering guard" || fail "wp hooks"
grep -q "'wordpress:verify'," <<< "$wp" && grep -q "'deploy:publish'," <<< "$wp" && grep -q "after('deploy:failed', 'deploy:unlock');" <<< "$wp" \
    && pass "…checked before it is published, lock released on failure" || fail "wp flow"
bed=$(recipe shop '{"php":"8.4","branch":"main","custom":true,"framework":"wordpress","docroot":"web"}')
grep -qF "set('shared_files', ['.env']);" <<< "$bed" && grep -qF "set('shared_dirs', ['web/app/uploads']);" <<< "$bed" && grep -qF "set('cipi_docroot', 'web');" <<< "$bed" \
    && pass "Bedrock: .env and web/app/uploads shared" || fail "bedrock recipe"
sf=$(recipe api '{"php":"8.4","branch":"main","custom":true,"framework":"symfony","docroot":"public"}')
grep -qF "set('shared_dirs', ['var/log','var/sessions']);" <<< "$sf" && grep -q "ln -nfs {{deploy_path}}/shared/.env {{release_path}}/.env.local" <<< "$sf" && grep -q "    'symfony:migrate'," <<< "$sf" \
    && ! grep -q '__CIPI_' <<< "$sf" && pass "Symfony: var/log, var/sessions, .env as .env.local, migrations in the flow" || fail "sf recipe: $(cat "${TMP}/recipe.err") ${sf:0:300}"
ln_of() { grep -n "^    $1\$" <<< "$sf" | head -n 1 | cut -d: -f1; }
[[ "$(ln_of "'symfony:cache',")" -lt "$(ln_of "'symfony:migrate',")" && "$(ln_of "'symfony:migrate',")" -lt "$(ln_of "'deploy:publish',")" ]] \
    && pass "…the cache warmed and the migrations run before current moves" || fail "sf order"
sfn=$(recipe api '{"php":"8.4","branch":"main","custom":true,"framework":"symfony","docroot":"public","deploy_migrate":"false"}')
grep -q "    // doctrine migrations disabled (deploy-config)" <<< "$sfn" && ! grep -q "    'symfony:migrate'," <<< "$sfn" && pass "deploy-config --no-migrate: out of the flow" || fail "sf no migrate"
if command -v php >/dev/null 2>&1; then
    for r in wp bed sf sfn; do printf '%s\n' "${!r}" > "${TMP}/${r}.php"; php -n -l "${TMP}/${r}.php" >/dev/null 2>&1 || fail "${r} recipe: php -l"; done
    pass "the four recipes: php -l"
fi

echo "--- vhosts"
vhost() {   # <app> <apps.json> — prints the vhost
    rm -rf "${TMP}/sites"; mkdir -p "${TMP}/sites"
    PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"vault_read() { printf '%s' '$2'; }"$'\n'"source \"\$CIPI_LIB/app.sh\"
        app_log_dir_ensure() { :; }; app_log_links_default() { :; }
        cache_render() { CACHE_HEADER_LINE=''; CACHE_FPM_BLOCK=''; CACHE_PROXY_BLOCK=''; return 0; }
        nginx_custom_render() { :; }
        eval \"\$(declare -f _create_nginx_vhost_http | sed 's|/etc/nginx/sites-available/|${TMP}/sites/|g')\"
        _create_nginx_vhost_http $1 \"\$(app_get $1 domain)\" 8.4" >/dev/null 2>"${TMP}/vhost.err"
    cat "${TMP}/sites/$1" 2>/dev/null
}
w=$(vhost shop '{"shop":{"domain":"shop.test","aliases":[],"custom":true,"framework":"wordpress","docroot":"","php":"8.4"}}')
grep -q '^    root /home/shop/current;$' <<< "$w" && grep -q 'try_files \$uri \$uri/ /index.php?\$args;' <<< "$w" && grep -q 'SCRIPT_FILENAME \$realpath_root\$fastcgi_script_name;' <<< "$w" \
    && pass "WordPress vhost: the live release, WordPress's permalinks, the real path of the release" || fail "wp vhost: $(cat "${TMP}/vhost.err") ${w}"
grep -q 'location = /cipi/webhook {' <<< "$w" && grep -q 'fastcgi_param SCRIPT_FILENAME /usr/local/share/cipi/webhook.php;' <<< "$w" && grep -q 'fastcgi_param CIPI_APP shop;' <<< "$w" \
    && pass "…the Git webhook, through the app's own pool" || fail "wp webhook"
[[ "$(grep -n 'uploads/' <<< "$w" | head -1 | cut -d: -f1)" -lt "$(grep -n 'location ~ \\.php\$' <<< "$w" | cut -d: -f1)" ]] && pass "…no PHP runs from the uploads (a regex location before the PHP one)" || fail "uploads deny order"
grep -q 'location = /robots.txt .*try_files \$uri /index.php?\$args;' <<< "$w" && pass "…robots.txt from WordPress when there is no file" || fail "robots"
b=$(vhost shop '{"shop":{"domain":"shop.test","aliases":[],"custom":true,"framework":"wordpress","docroot":"web","php":"8.4"}}')
grep -q '^    root /home/shop/current/web;$' <<< "$b" && pass "Bedrock: served from web/" || fail "bedrock vhost"
s=$(vhost api '{"api":{"domain":"api.test","aliases":["*.api.test"],"custom":true,"framework":"symfony","docroot":"public","php":"8.4"}}')
grep -q '^    root /home/api/current/public;$' <<< "$s" && grep -q 'try_files \$uri /index.php\$is_args\$args;' <<< "$s" && grep -q 'location ~ ^/index\\.php(/|\$) {' <<< "$s" \
    && grep -q '^        internal;$' <<< "$s" && grep -q 'location ~ \\.php\$ { return 404; }' <<< "$s" && grep -q 'fastcgi_param DOCUMENT_ROOT \$realpath_root;' <<< "$s" \
    && pass "Symfony vhost: the front controller as Symfony's documentation writes it, no other PHP" || fail "sf vhost: $(cat "${TMP}/vhost.err") ${s}"
grep -q 'server_name api.test \*.api.test;' <<< "$s" && grep -q 'location = /cipi/webhook {' <<< "$s" && pass "…its aliases, its webhook" || fail "sf names"
[[ "$(grep -c '^server {$' <<< "$s")" == 1 && "$(grep -c '^    listen 80;$' <<< "$s")" == 1 ]] && pass "…a vhost nginx_vhost_apply_tls can turn into HTTPS (one listen 80 per block)" || fail "tls-ready"

echo "--- PHP-FPM pool, crontab"
pool() {   # <app> <apps.json> [framework] — prints the pool
    rm -rf "${TMP}/php"; mkdir -p "${TMP}/php/8.4/fpm/pool.d"
    PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"vault_read() { printf '%s' '$2'; }"$'\n'"source \"\$CIPI_LIB/app.sh\"
        fpm_pool_hardening() { :; }; fpm_pool_jit_line() { :; }; jit_fpm_global_sync() { :; }; app_php_error_log() { :; }
        eval \"\$(declare -f _create_fpm_pool | sed 's|/etc/php/|${TMP}/php/|g')\"
        _create_fpm_pool $1 8.4 ${3:-}" >/dev/null 2>&1
    cat "${TMP}/php/8.4/fpm/pool.d/$1.conf" 2>/dev/null
}
p=$(pool shop '{"shop":{"custom":true,"framework":"wordpress"}}')
grep -qx 'php_admin_value\[open_basedir\] = /home/shop/:/var/log/cipi-apps/shop/:/tmp/:/proc/:/usr/local/share/cipi/' <<< "$p" \
    && pass "a WordPress pool may read the webhook receiver" || fail "wp pool: ${p}"
p=$(pool shop '{}' symfony)
grep -q ':/usr/local/share/cipi/$' <<< "$(grep open_basedir <<< "$p")" && pass "…a Symfony one too, told by cipi app create before apps.json has it" || fail "sf pool arg"
p=$(pool lara '{"lara":{"php":"8.4"}}')
grep -qx 'php_admin_value\[open_basedir\] = /home/lara/:/var/log/cipi-apps/lara/:/tmp/:/proc/' <<< "$p" && pass "a Laravel pool: as before" || fail "laravel pool: ${p}"
FWL 'fw_crontab_write shop wordpress 8.4 ""' >/dev/null
grep -q 'cipi-app-deploy shop 8.4 webhook' "$F/crontab" && grep -qF 'test -f /home/shop/current/wp-cron.php && cd /home/shop/current && /usr/bin/php8.4 /home/shop/current/wp-cron.php' "$F/crontab" \
    && pass "WordPress crontab: the deploy trigger and wp-cron every minute" || fail "wp cron: $(cat "$F/crontab")"
FWL 'fw_crontab_write shop wordpress 8.4 web' >/dev/null; grep -qF '/home/shop/current/web/wp/wp-cron.php' "$F/crontab" && pass "…Bedrock's wp-cron in web/wp" || fail "bedrock cron"
FWL 'fw_crontab_write api symfony 8.4 public' >/dev/null; [[ "$(grep -vc '^#' "$F/crontab")" == 1 ]] && pass "Symfony crontab: the deploy trigger only" || fail "sf cron"

echo "--- app create, and what reads the type"
c=$(fn app.sh app_create)
grep -q '"wordpress|WordPress' <<< "$c" && grep -q '"symfony|Symfony' <<< "$c" && pass "the wizard offers WordPress and Symfony" || fail "wizard"
grep -q 'wordpress|symfony) php_fw="$ARG_framework"; unset ARG_framework' <<< "$c" && pass "--framework=wordpress|symfony is ours, the Node frameworks stay Node's" || fail "--framework"
grep -q 'Git repository is required for $(fw_label "$php_fw") apps' <<< "$c" && pass "a repository is required" || fail "repo required"
grep -q 'elif \[\[ "$app_type" == "wordpress" \]\]; then' <<< "$c" && grep -q 'db_new="$app_user"' <<< "$c" && pass "WordPress gets its database by default (--no-db: none)" || fail "wp db"
grep -q 'custom: true, framework: $fw, docroot: $docroot, webhook_token: $wt' <<< "$c" && pass "saved as a custom app with its framework, docroot and webhook secret" || fail "app_save"
o=$(PATH="${B}:${PATH}" bash -c "${RUNC}"$'\nsource "$CIPI_LIB/db.sh"\nsource "$CIPI_LIB/app.sh"\ndb_ensure_engine_state() { :; }; db_require_engine() { :; }; db_database_exists() { return 1; }; vault_read() { echo "{}"; }\nARG_engine=pgsql _app_create_db_check wordpress shop shop && echo rc=0 || echo rc=$?' 2>&1)
[[ "$o" == *"WordPress runs on"* && "$o" == *rc=1* ]] && pass "WordPress on PostgreSQL: refused" || fail "wp pgsql: ${o}"
o=$(PATH="${B}:${PATH}" bash -c "${RUNC}"$'\nsource "$CIPI_LIB/db.sh"\nsource "$CIPI_LIB/app.sh"\ndb_ensure_engine_state() { :; }; db_require_engine() { :; }; db_database_exists() { return 1; }; vault_read() { echo "{}"; }; db_get_default_engine() { echo pgsql; }\n_app_create_db_check wordpress shop shop; echo "rc=$? eng=$APP_CREATE_DB_ENGINE"' 2>&1)
[[ "$o" == *"rc=0 eng=mariadb"* ]] && pass "…and on a server whose default is PostgreSQL, WordPress's is MySQL/MariaDB" || fail "wp default engine: ${o}"
o=$(PATH="${B}:${PATH}" bash -c "${RUNC}"$'\nsource "$CIPI_LIB/db.sh"\nsource "$CIPI_LIB/app.sh"\ndb_ensure_engine_state() { :; }; db_require_engine() { :; }; db_database_exists() { return 1; }; vault_read() { echo "{}"; }; db_get_default_engine() { echo mariadb; }\nARG_engine=pgsql _app_create_db_check symfony api api; echo "rc=$? eng=$APP_CREATE_DB_ENGINE"' 2>&1)
[[ "$o" == *"rc=0 eng=pgsql"* ]] && pass "Symfony takes either engine" || fail "sf engine: ${o}"
APPJ='{"shop":{"custom":true,"framework":"wordpress","docroot":""},"bed":{"custom":true,"framework":"wordpress","docroot":"web"},"api":{"custom":true,"framework":"symfony","docroot":"public"},"site":{"custom":true,"docroot":""},"lara":{"php":"8.4"},"spa":{"custom":true,"runtime":"node"}}'
T() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"vault_read() { printf '%s' '${APPJ}'; }"$'\n'"$1" 2>&1; }
[[ "$(T 'for a in shop api site lara spa; do printf "%s=%s " $a "$(app_framework $a)"; done')" == "shop=wordpress api=symfony site= lara= spa= " ]] && pass "app_framework: wordpress, symfony, nothing for the others" || fail "app_framework"
[[ "$(T 'source "$CIPI_LIB/backup.sh" 2>/dev/null; _bk_app_home() { echo "$CIPI_LOG/h/$1"; }; mkdir -p "$CIPI_LOG/h/shop/shared" "$CIPI_LOG/h/site/htdocs"; _bk_app_paths shop; _bk_app_paths site' | paste -sd' ' -)" == "shared htdocs" ]] \
    && pass "backups: shared/ of a WordPress app (uploads, .env), htdocs of a custom one" || fail "backup paths"
o=$(T 'source "$CIPI_LIB/object-cache.sh"; for a in shop bed api site spa; do ocache_supported $a && printf "%s " $a; done; echo; ocache_wp_config() { :; }; _ocache_root shop; _ocache_root site')
[[ "$o" == $'shop site \n/home/shop/current\n/home/site/htdocs' ]] && pass "object cache: classic WordPress in releases and custom apps; not Bedrock, Symfony or Node; the root is the live release" || fail "ocache: ${o}"
fn object-cache.sh ocache_wp_config | hasq -F 'cands=("$(_ocache_home "$app")/shared/wp-config.php")' && pass "…the wp-config.php it edits is shared/'s, a plain file (the release has a link)" || fail "ocache config path"
o=$(T 'source "$CIPI_LIB/scan.sh" 2>/dev/null; mkdir -p /tmp/x 2>/dev/null; true')
fn scan.sh _scan_upload_paths | hasq 'shared/wp-content/uploads' && fn scan.sh _scan_upload_paths | hasq 'shared/web/app/uploads' && pass "the nightly scan looks in shared/'s uploads" || fail "scan"
fn app.sh app_env | hasq -F '&& -z "$(app_framework "$app")" ]] && { error "Custom apps have no .env"' && pass "cipi app env: a WordPress or Symfony app has a .env" || fail "app env"
fn app.sh app_deploy_config | hasq -F '"$is_custom" == "true" && "$is_node" != true && -z "$fw"' && fn app.sh app_deploy_config | hasq -F 'framework: $fw' && pass "deploy-config: allowed, with its own JSON" || fail "deploy-config"
fn deploy.sh _deploy_predeploy_snapshot | hasq -F '"node" || -n "$(app_framework "$app")"' && pass "pre-deploy snapshot: the linked database" || fail "snapshot"
fn git.sh git_recreate_webhook | hasq 'fw_webhook_config "$app"' && fn git.sh git_recreate_webhook | hasq '_node_webhook_config "$app"' && pass "a rotated webhook secret reaches the receiver's webhook.json (Node apps too)" || fail "rotate"
fn app.sh app_branch_set | hasq 'fw_webhook_config "$app"' && pass "a new branch reaches it too" || fail "branch"
fn sync.sh _sync_create_app | hasq 'sync does not recreate those yet' && grep -q 'sync does not handle WordPress and Symfony apps yet' "${LIB}/sync.sh" && pass "cipi sync: left out with a message, like Node apps" || fail "sync"
grep -q 'cipi app create --wordpress' "${ROOT}/cipi" && grep -q 'cipi app create --symfony' "${ROOT}/cipi" && grep -q -- '--wordpress --symfony' "${LIB}/completion.sh" && pass "help and completion" || fail "help"
grep -q '^            framework$' "${LIB}/common.sh" && pass "apps-public.json (the panel's view) carries the framework" || fail "apps-public"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
