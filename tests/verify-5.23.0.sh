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
#  - cipi package: wp-cli (a pinned phar, a wrapper that runs it on the PHP of
#    the app whose user calls it), openclaw (npm, pinned by version, in a
#    prefix of its own on Cipi's Node 24) and claude-code (Anthropic's apt
#    repository: the key checked against the pinned fingerprint before
#    anything is written, the repository's index alone read, undone when apt
#    refuses it, updated by installing again, removed whole) — over a mirror
#    for curl and stubs of gpg, apt-get, dpkg-query and npm; and Cipi's
#    wp-config.php evaluated the way WP-CLI does it.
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
for f in common.sh app.sh nginx.sh frameworks.sh deploy.sh backup.sh git.sh object-cache.sh scan.sh sync.sh completion.sh package.sh node.sh migrations/5.23.0.sh; do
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
    FWL 'fw_wordpress_config shop ""' | sed "s#/home/shop/#${W}/#g" > "$W/shared/wp-config.php"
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

# ══ cipi package: wp-cli, openclaw, claude-code ══════════════
# A world of its own: a mirror for curl, a gpg that prints what a key file
# says, an apt-get and a dpkg-query over one file, a Node whose npm "installs"
# a package as its command. Nothing of the server is touched.
echo "--- cipi package: the three developer tools"
K="${TMP}/pk"; mkdir -p "$K/bin" "$K/localbin" "$K/usrbin" "$K/mirror" "$K/opt" "$K/etc/keyrings" "$K/etc/lists" "$K/etc/conf" "$K/node/24/bin" "$K/log" "$K/cfg"
: > "$K/dpkg"; : > "$K/calls"; echo "2.1.300" > "$K/next-version"
cat > "$K/bin/curl" <<'STUB'
#!/bin/bash
out=""; url=""
while [[ $# -gt 0 ]]; do case "$1" in -o) out="$2"; shift 2 ;; -*) shift ;; *) url="$1"; shift ;; esac; done
echo "curl ${url}" >> "${PK}/calls"
[[ "$url" == https://* && -f "${PK}/mirror/${url##*/}" ]] || exit 22
cp "${PK}/mirror/${url##*/}" "$out"
STUB
# gpg --show-keys --with-colons FILE: the file is the answer.
printf '%s\n' '#!/bin/bash' 'echo "gpg $*" >> "${PK}/calls"' 'f="${*: -1}"; [[ -f "$f" ]] || exit 2' 'cat "$f"' > "$K/bin/gpg"
cat > "$K/bin/apt-get" <<'STUB'
#!/bin/bash
echo "apt-get $*" >> "${PK}/calls"
args=" $* "
case "$args" in
    *" update "*)  [[ -e "${PK}/apt-update-fails" ]] && { echo "E: The repository is not signed. NO_PUBKEY" >&2; exit 100; }; exit 0 ;;
    *" -s "*)      exit 0 ;;
    *" install "*) pkg="${*: -1}"; [[ -e "${PK}/apt-install-fails" ]] && exit 100
                   grep -v "^${pkg} " "${PK}/dpkg" > "${PK}/dpkg.n" || true; echo "${pkg} $(cat "${PK}/next-version")" >> "${PK}/dpkg.n"; mv "${PK}/dpkg.n" "${PK}/dpkg"
                   printf '#!/bin/sh\necho claude\n' > "${PK}/usrbin/claude"; chmod +x "${PK}/usrbin/claude"; exit 0 ;;
    *" purge "*)   pkg="${*: -1}"; grep -v "^${pkg} " "${PK}/dpkg" > "${PK}/dpkg.n" || true; mv "${PK}/dpkg.n" "${PK}/dpkg"; rm -f "${PK}/usrbin/claude"; exit 0 ;;
esac
exit 0
STUB
cat > "$K/bin/dpkg-query" <<'STUB'
#!/bin/bash
fmt=""; names=()
while [[ $# -gt 0 ]]; do case "$1" in -W) shift ;; -f=*) fmt="${1#-f=}"; shift ;; -f) fmt="$2"; shift 2 ;; *) names+=("$1"); shift ;; esac; done
rc=1
for n in "${names[@]}"; do
    v=$(awk -v n="$n" '$1 == n { print $2; exit }' "${PK}/dpkg")
    [[ -n "$v" ]] || continue
    rc=0
    case "$fmt" in
        *Version*)  printf '%s' "$v" ;;
        *Package*)  printf '%s installed\n' "$n" ;;
        *)          printf 'installed\n' ;;
    esac
done
exit $rc
STUB
printf '#!/bin/bash\n[[ "$1" == --print-architecture ]] && echo amd64\nexit 0\n' > "$K/bin/dpkg"
printf '#!/bin/bash\nexit 0\n' > "$K/bin/apt-mark"
printf '#!/bin/bash\necho "Filesystem 1024-blocks Used Available Capacity Mounted on"\necho "/dev/x 99999999 1 ${STUB_FREE_KB:-90000000} 1%% /"\n' > "$K/bin/df"
printf '#!/bin/bash\necho "php-default $*"\n' > "$K/bin/php"
# Node 24 of "cipi node": npm install --global --prefix X name@v makes X/bin/name.
printf '#!/bin/bash\n[[ "$1" == --version ]] && { echo v24.22.1; exit 0; }\necho "node $*"\n' > "$K/node/24/bin/node"
cat > "$K/node/24/bin/npm" <<'STUB'
#!/bin/bash
[[ "$1" == --version ]] && { cat "${PK}/npm-version"; exit 0; }
echo "npm $* | cache=${npm_config_cache:-} node=$(command -v node)" >> "${PK}/calls"
[[ -e "${PK}/npm-fails" ]] && exit 1
prefix=""; spec="${*: -1}"
while [[ $# -gt 0 ]]; do case "$1" in --prefix) prefix="$2"; shift 2 ;; *) shift ;; esac; done
mkdir -p "${prefix}/bin" "${prefix}/lib/node_modules/${spec%%@*}"
printf '#!/bin/sh\necho "openclaw on $(command -v node) $*"\n' > "${prefix}/bin/${spec%%@*}"; chmod +x "${prefix}/bin/${spec%%@*}"
STUB
chmod +x "$K/bin/"* "$K/node/24/bin/"*
echo "11.16.2" > "$K/npm-version"

cat > "$K/run.sh" <<RUN
#!/bin/bash
set -euo pipefail
RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
export CIPI_LIB="${LIB}" CIPI_CONFIG="${K}/cfg" CIPI_LOG="${K}/log" PK="${K}"
# The system's own directories only: the machine that runs this may have a
# claude, a wp or an openclaw of its own somewhere on PATH.
export PATH="${K}/bin:${K}/localbin:${K}/usrbin:/usr/sbin:/usr/bin:/sbin:/bin"
source "${LIB}/common.sh"; source "${LIB}/package.sh"
_pkg_up_root()    { printf '%s' "${K}/opt"; }
_pkg_up_bindir()  { printf '%s' "${K}/localbin"; }
_pkg_lock_file()  { printf '%s' "${K}/lock"; }
_pkg_vn_keyring() { printf '%s/keyrings/%s.asc' "${K}/etc" "\$1"; }
_pkg_vn_list()    { printf '%s/lists/%s.list' "${K}/etc" "\$1"; }
_pkg_vn_uu()      { printf '%s/conf/52cipi-%s' "${K}/etc" "\$1"; }
_pkg_node_bin()   { printf '%s/node/%s/bin' "${K}" "\$1"; }
_pkg_node_ensure() { echo "node-ensure \$1" >> "${K}/calls"; [[ -x "\$(_pkg_node_bin "\$1")/npm" ]]; }
[[ -f "${K}/pins.sh" ]] && source "${K}/pins.sh"
cipi_notify() { echo "notify \$3" >> "${K}/calls"; }
show_help() { :; }
"\$@"
RUN
P()  { bash "$K/run.sh" "$@" </dev/null 2>&1; }
pk() { P package_command "$@"; }
pj() { pk list --json | jq -c --arg i "$1" '.packages[] | select(.id == $i)'; }
sha() { sha256sum "$1" | cut -c1-64; }

# ── the catalog ──────────────────────────────────────────────
[[ "$(P _pkg_up_field wp-cli 2)" == phar && "$(P _pkg_up_field openclaw 2)" == npm && "$(P _pkg_up_node openclaw)" == 24 ]] && P _pkg_is_vendor claude-code \
    && pass "wp-cli is a pinned phar, openclaw an npm package on Node 24, claude-code a vendor repository" || fail "catalog kinds"
[[ "$(P _pkg_resolve wp)" == wp-cli && "$(P _pkg_resolve claude)" == claude-code && "$(P _pkg_resolve openclaw)" == openclaw ]] \
    && pass "each is found by its command too: wp, claude, openclaw" || fail "resolve"
[[ "$(P _pkg_up_pin wp-cli amd64)" == "https://github.com/wp-cli/wp-cli/releases/download/v3.0.0/wp-cli-3.0.0.phar|c34f478b7094c3495aa52b03dc8a1957cd8edbfe22c619b45d0796a1f3d35f99" && "$(P _pkg_up_pin wp-cli arm64)" == "$(P _pkg_up_pin wp-cli amd64)" ]] \
    && pass "WP-CLI 3.0.0: the release's phar and its SHA-256, one for every architecture" || fail "wp-cli pin: $(P _pkg_up_pin wp-cli amd64)"
[[ "$(P _pkg_vn_field claude-code 5)" =~ ^[0-9A-F]{40}$ && "$(P _pkg_vn_field claude-code 5)" == 31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE && "$(P _pkg_vn_field claude-code 4)" == https://downloads.claude.ai/keys/claude-code.asc \
   && "$(P _pkg_vn_field claude-code 6)" == "https://downloads.claude.ai/claude-code/apt/stable stable main" && "$(P _pkg_vn_channel claude-code)" == stable && "$(P _pkg_vn_host claude-code)" == downloads.claude.ai ]] \
    && pass "Claude Code: Anthropic's key by its fingerprint, the stable channel of its apt repository (as its documentation gives them)" || fail "claude-code table"
j=$(pk list --json)
jq -e '[.packages[] | select(.source == "vendor")] | length == 1' <<< "$j" >/dev/null \
    && jq -e '.packages[] | select(.id == "claude-code") | .installed == false and .version == null and .installed_version == null and .channel == "stable" and .binaries == ["claude"] and .missing == ["claude"] and .kind == "tools"' <<< "$j" >/dev/null \
    && jq -e '.packages[] | select(.id == "wp-cli") | .source == "upstream" and .version == "3.0.0" and .binaries == ["wp"] and .channel == null' <<< "$j" >/dev/null \
    && pass "list --json: source vendor with its channel and no pinned version; the others as every upstream entry" || fail "list json: $(pj claude-code) $(pj wp-cli)"
o=$(pk list); [[ "$o" == *"downloads.claude.ai apt repository, stable channel"* && "$o" == *"upstream 2026.11.13"* ]] && pass "list: where each comes from" || fail "list: ${o}"

# ── wp-cli ───────────────────────────────────────────────────
echo "--- wp-cli"
printf '<?php echo "WP-CLI ", implode(" ", array_slice($argv, 1)), "\n";\n' > "$K/mirror/wp-cli-3.0.0.phar"
pins() { printf '_pkg_pins() {\n    cat <<'"'"'EOF'"'"'\nwp-cli|all|https://mirror.test/wp-cli-3.0.0.phar|%s\nEOF\n}\n' "$1" > "$K/pins.sh"; }
pins "0000000000000000000000000000000000000000000000000000000000000000"
o=$(pk install wp-cli --yes); rc=$?
[[ $rc -ne 0 && "$o" == *"Checksum mismatch"* && ! -e "$K/localbin/wp" && ! -e "$K/opt/wp-cli/current" ]] && pass "a phar that is not the pinned one: refused, nothing installed" || fail "wp-cli mismatch: rc=${rc} ${o}"
pins "$(sha "$K/mirror/wp-cli-3.0.0.phar")"
o=$(pk install wp-cli); rc=$?
[[ $rc -ne 0 && "$o" == *"never implicit"* ]] && pass "without --yes and no terminal: refused" || fail "wp-cli implicit: ${o}"
o=$(pk install wp --yes); rc=$?
[[ $rc -eq 0 && -L "$K/localbin/wp" && "$(readlink "$K/localbin/wp")" == "$K/opt/wp-cli/current/cipi-bin/wp" && -x "$K/opt/wp-cli/3.0.0/wp-cli.phar" && "$o" == *"SHA-256 matches the pin"* ]] \
    && pass "installed by its command's name: the phar in /opt/cipi/packages/wp-cli/3.0.0, wp linked to its wrapper" || fail "wp-cli install: rc=${rc} ${o}"
jq -e '.installed == true and .installed_version == "3.0.0" and .missing == []' <<< "$(pj wp-cli)" >/dev/null && pass "…list --json: installed, 3.0.0" || fail "wp-cli json: $(pj wp-cli)"
[[ "$o" == *"runs on that app's PHP"* ]] && pass "…and says how wp chooses its PHP" || fail "wp-cli notes"
W="$K/opt/wp-cli/3.0.0/cipi-bin/wp"
sh -n "$W" && grep -q "^exec \"\$php\" $K/opt/wp-cli/3.0.0/wp-cli.phar \"\$@\"\$" "$W" && grep -q '^WP_CLI_DISABLE_AUTO_CHECK_UPDATE=1; export WP_CLI_DISABLE_AUTO_CHECK_UPDATE$' "$W" \
    && pass "the wrapper: valid sh, runs the pinned phar, and stops WP-CLI asking to update a file its user cannot write" || fail "wrapper: $(cat "$W")"
wpr() { PATH="$K/bin:/usr/bin:/bin" "$@" 2>&1 | sed "s#$K##"; }   # php is the stub
[[ "$(wpr "$K/localbin/wp" plugin list)" == "php-default /opt/wp-cli/3.0.0/wp-cli.phar plugin list" ]] && pass "…a user without a PHP-FPM pool: the server's php, arguments passed on" || fail "wrapper default: $(wpr "$K/localbin/wp" plugin list)"
# The same wrapper over a fake /etc/php and /usr/bin: the pool of the user says which PHP.
me=$(id -un); mkdir -p "$K/etcphp/8.3/fpm/pool.d" "$K/etcphp/8.4/fpm/pool.d" "$K/phpbin"
for v in 8.3 8.4; do printf '#!/bin/sh\necho "php%s $*"\n' "$v" > "$K/phpbin/php$v"; chmod +x "$K/phpbin/php$v"; done
sed -e "s#/etc/php/#$K/etcphp/#g" -e "s#/usr/bin/php#$K/phpbin/php#g" "$W" > "$K/wp-sim"; chmod +x "$K/wp-sim"
: > "$K/etcphp/8.4/fpm/pool.d/${me}.conf"; : > "$K/etcphp/8.3/fpm/pool.d/someoneelse.conf"
[[ "$(wpr "$K/wp-sim" cache flush)" == "php8.4 /opt/wp-cli/3.0.0/wp-cli.phar cache flush" ]] && pass "…an app's user: the PHP of its own pool (8.4), not another app's (8.3) nor the server's" || fail "wrapper pool: $(wpr "$K/wp-sim" cache flush)"
rm -f "$K/etcphp/8.4/fpm/pool.d/${me}.conf"
[[ "$(wpr "$K/wp-sim" x)" == "php-default "* ]] && pass "…the pool gone: back to the server's php" || fail "wrapper no pool: $(wpr "$K/wp-sim" x)"
o=$(pk install wp-cli --yes); [[ $? -eq 0 && "$o" == *"already installed"* ]] && pass "installed again: nothing to do" || fail "wp-cli twice: ${o}"
o=$(pk remove wp-cli --yes); [[ $? -eq 0 && ! -e "$K/localbin/wp" && ! -L "$K/localbin/wp" && ! -d "$K/opt/wp-cli" ]] && pass "removed: the link and its directory" || fail "wp-cli remove: ${o}"
printf '#!/bin/sh\necho mine\n' > "$K/localbin/wp"; chmod +x "$K/localbin/wp"
o=$(pk install wp-cli --yes); rc=$?
[[ $rc -ne 0 && "$o" == *"not installed by Cipi"* && "$("$K/localbin/wp")" == mine ]] && pass "a wp already in /usr/local/bin that is not Cipi's: left alone, install refused" || fail "wp-cli foreign: rc=${rc} ${o}"
o=$(pk install wp-cli --yes --force); [[ $? -eq 0 && -L "$K/localbin/wp" ]] && pass "…replaced with --force at the server's shell" || fail "wp-cli force: ${o}"
o=$(SUDO_USER=www-data bash "$K/run.sh" package_command remove wp-cli --yes </dev/null 2>&1); [[ $? -eq 0 && ! -e "$K/localbin/wp" ]] && pass "the panel may install and remove it, as every entry" || fail "wp-cli panel remove: ${o}"
rm -f "$K/pins.sh"

# ── openclaw ─────────────────────────────────────────────────
echo "--- openclaw"
for t in "11.15.0 no" "11.16.0 yes" "11.20.3 yes" "12.0.1 yes" "10.9.2 no" "x no" " no"; do
    v="${t% *}"; want="${t##* }"; got=no; P _pkg_npm_wants_allow_scripts "$v" >/dev/null && got=yes
    [[ "$got" == "$want" ]] || fail "npm ${v}: --allow-scripts ${got}, expected ${want}"
done && pass "npm 11.16 and later (and 12) are given --allow-scripts, older ones are not: they do not know it"
: > "$K/calls"
o=$(pk install openclaw --yes); rc=$?
D="$K/opt/openclaw/2026.11.13"
[[ $rc -eq 0 && -x "$D/bin/openclaw" && -L "$K/localbin/openclaw" && "$(readlink "$K/localbin/openclaw")" == "$K/opt/openclaw/current/cipi-bin/openclaw" ]] \
    && pass "installed into its own prefix (/opt/cipi/packages/openclaw/<version>), linked through a wrapper" || fail "openclaw install: rc=${rc} ${o}"
c=$(grep '^npm ' "$K/calls")
[[ "$c" == "npm install --global --prefix ${D} --engine-strict --no-audit --no-fund --no-update-notifier --loglevel=error --allow-scripts=openclaw openclaw@2026.11.13 | cache=$K/opt/openclaw/.work-2026.11.13-"*"/npm-cache node=$K/node/24/bin/node" ]] \
    && pass "npm: the pinned version, a global-style prefix of its own, --engine-strict, its install scripts allowed by name, Cipi's Node first on PATH, a cache that goes with the work directory" || fail "npm call: ${c}"
grep -q '^node-ensure 24$' "$K/calls" && pass "Node 24 is asked of cipi node (installed when it is not there)" || fail "node ensure"
[[ -z "$(ls -A "$K/opt/openclaw" | grep '^\.work-' || true)" ]] && pass "no work directory left behind" || fail "work dir: $(ls -A "$K/opt/openclaw")"
printf '#!/bin/sh\necho other-node\n' > "$K/usrbin/node"; chmod +x "$K/usrbin/node"
[[ "$(PATH="$K/usrbin:/usr/bin:/bin" "$K/localbin/openclaw" gateway status)" == "openclaw on $K/node/24/bin/node gateway status" ]] && pass "the wrapper runs it on Cipi's Node 24, whatever node is first on the caller's PATH" || fail "openclaw wrapper: $("$K/localbin/openclaw" x 2>&1)"
rm -f "$K/usrbin/node"
[[ "$o" == *"started nothing"* && "$o" == *"openclaw onboard --install-daemon"* && "$o" == *"never root"* && "$o" == *"loopback"* ]] \
    && pass "the notes: Cipi starts nothing; the Gateway as a user of its own, on loopback" || fail "openclaw notes: ${o}"
jq -e '.installed == true and .version == "2026.11.13" and .installed_version == "2026.11.13" and .source == "upstream"' <<< "$(pj openclaw)" >/dev/null && pass "list --json: installed, the pinned version" || fail "openclaw json: $(pj openclaw)"
[[ "$(P _pkg_node_users 24)" == openclaw && -z "$(P _pkg_node_users 22)" ]] && pass "Node 24 has a package on it" || fail "node users: $(P _pkg_node_users 24)"
fn node.sh _node_remove_cmd | hasq '_pkg_node_users "$major"' && fn node.sh _node_remove_cmd | hasq 'cipi package remove' && pass "…so cipi node remove 24 is refused until the package is removed" || fail "node remove guard"
pk remove openclaw --yes >/dev/null; [[ ! -d "$K/opt/openclaw" && ! -L "$K/localbin/openclaw" && -z "$(P _pkg_node_users 24)" ]] && pass "removed" || fail "openclaw remove"
echo "11.15.0" > "$K/npm-version"; : > "$K/calls"; pk install openclaw --yes >/dev/null
grep '^npm ' "$K/calls" | grep -q -- '--allow-scripts' && fail "npm 11.15 was given --allow-scripts" || pass "npm 11.15: installed without --allow-scripts"
pk remove openclaw --yes >/dev/null; touch "$K/npm-fails"
o=$(pk install openclaw --yes); rc=$?
[[ $rc -ne 0 && "$o" == *"was not installed"* && ! -d "$D" && ! -L "$K/localbin/openclaw" ]] && pass "npm fails (a Node the package refuses, the registry): nothing is left of it" || fail "npm failure: rc=${rc} ${o}"
rm -f "$K/npm-fails"; echo "11.16.2" > "$K/npm-version"

# ── claude-code ──────────────────────────────────────────────
echo "--- claude-code"
FPR=31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE
key() { printf 'pub:-:4096:1:BAA929FF1A7ECACE:1700000000:::-:::scESC::::::23::0:\nfpr:::::::::%s:\nuid:-::::1700000000::X::Anthropic Claude Code Release Signing <security@anthropic.com>::::::::::0:\nsub:-:4096:1:1111111111111111:1700000000::::::e::::::23:\nfpr:::::::::AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA:\n' "$1"; }
key "$FPR" > "$K/k1"; { key "$FPR"; key 0000000000000000000000000000000000000000; } > "$K/k2"; : > "$K/k0"
[[ "$(P _pkg_key_fingerprint "$K/k1")" == "$FPR" ]] && pass "a key file's fingerprint: the primary key's, not a subkey's" || fail "fingerprint: $(P _pkg_key_fingerprint "$K/k1")"
P _pkg_key_fingerprint "$K/k2" >/dev/null && fail "two keys in the file passed" || pass "…two keys in one file: refused (the second would sign for the repository too)"
P _pkg_key_fingerprint "$K/k0" >/dev/null && fail "an empty key file passed" || pass "…no key: refused"
KR="$K/etc/keyrings/claude-code.asc"; LS="$K/etc/lists/claude-code.list"; UU="$K/etc/conf/52cipi-claude-code"
key 9999999999999999999999999999999999999999 > "$K/mirror/claude-code.asc"; : > "$K/calls"
o=$(pk install claude-code --yes); rc=$?
[[ $rc -ne 0 && "$o" == *"not the one pinned in Cipi"* && "$o" == *"received 9999999999999999999999999999999999999999"* && ! -e "$KR" && ! -e "$LS" && ! -e "$UU" ]] && ! grep -q '^apt-get .*install' "$K/calls" \
    && pass "a key that is not the pinned one: refused, with both fingerprints — no keyring, no repository, apt not called" || fail "wrong key: rc=${rc} ${o}"
key "$FPR" > "$K/mirror/claude-code.asc"
o=$(pk install claude-code); rc=$?
[[ $rc -ne 0 && "$o" == *"never implicit"* && ! -e "$KR" ]] && pass "without --yes and no terminal: refused" || fail "claude implicit: ${o}"
touch "$K/apt-update-fails"
o=$(pk install claude-code --yes); rc=$?
[[ $rc -ne 0 && "$o" == *"could not read the repository"* && ! -e "$KR" && ! -e "$LS" && ! -e "$UU" && -z "$(cat "$K/dpkg")" ]] \
    && pass "apt cannot read the repository (a signature that does not verify): the key, the list and the unattended-upgrades file are taken away again" || fail "update failure: rc=${rc} ${o} $(ls "$K/etc/"*)"
rm -f "$K/apt-update-fails"; : > "$K/calls"
o=$(pk install claude --yes); rc=$?
[[ $rc -eq 0 && "$o" == *"claude-code 2.1.300 installed"* && "$(cat "$K/dpkg")" == "claude-code 2.1.300" ]] && pass "installed, by its command's name" || fail "claude install: rc=${rc} ${o}"
[[ "$(stat -c %a "$KR")" == 644 ]] && cmp -s "$KR" "$K/mirror/claude-code.asc" && pass "…the key in /etc/apt/keyrings" || fail "keyring"
[[ "$(grep -v '^#' "$LS")" == "deb [signed-by=${KR}] https://downloads.claude.ai/claude-code/apt/stable stable main" ]] && pass "…the repository as Anthropic's documentation writes it, signed by that key" || fail "list: $(cat "$LS")"
grep -qx 'Unattended-Upgrade::Origins-Pattern {' "$UU" && grep -qx '    "site=downloads.claude.ai";' "$UU" && grep -qx '};' "$UU" \
    && pass "…unattended-upgrades told to take that repository's updates (a package from it does not update itself)" || fail "uu: $(cat "$UU")"
u=$(grep '^apt-get .* update ' "$K/calls")
[[ "$u" == *"Dir::Etc::sourcelist=${LS}"* && "$u" == *"Dir::Etc::sourceparts=-"* && "$u" == *"APT::Update::Error-Mode=any"* ]] && pass "…apt reads the index of that repository alone, and any failure of it is one" || fail "apt update call: ${u}"
[[ "$(grep -n '^apt-get .* update ' "$K/calls" | cut -d: -f1)" -lt "$(grep -n '^apt-get .*install -y -qq claude-code' "$K/calls" | cut -d: -f1)" ]] && grep -q '^gpg .*--show-keys' "$K/calls" \
    && pass "…the key is checked before anything is written, the index read before the install" || fail "order: $(cat "$K/calls")"
[[ "$o" == *"logs in on their own"* && "$o" == *"Do not run it as root"* && "$o" == *"unattended upgrades"* ]] && pass "the notes: every user's own login, never as root, how it is updated" || fail "claude notes: ${o}"
jq -e '.installed == true and .installed_version == "2.1.300" and .version == null and .channel == "stable" and .missing == [] and .outdated == false' <<< "$(pj claude-code)" >/dev/null \
    && pass "list --json: installed, the version apt has" || fail "claude json: $(pj claude-code)"
: > "$K/calls"; o=$(pk install claude-code --yes)
[[ $? -eq 0 && "$o" == *"is the newest of the stable channel"* ]] && grep -q '^apt-get .*install -y -qq claude-code' "$K/calls" && ! grep -q '^curl ' "$K/calls" && ! grep -q '^notify' "$K/calls" \
    && pass "installed again: the index is read again and apt asked — nothing newer; the key in place is not downloaded again" || fail "claude again: ${o}"
echo "2.1.312" > "$K/next-version"; o=$(pk install claude-code --yes)
[[ $? -eq 0 && "$o" == *"updated: 2.1.300 → 2.1.312"* ]] && pass "…and when the channel has a newer one: updated, and said" || fail "claude update: ${o}"
o=$(pk remove claude-code --yes); rc=$?
[[ $rc -eq 0 && -z "$(cat "$K/dpkg")" && ! -e "$KR" && ! -e "$LS" && ! -e "$UU" && "$o" == *"~/.claude"* ]] \
    && pass "removed: the package, the repository, the key, the unattended-upgrades file — each user's ~/.claude said to stay" || fail "claude remove: rc=${rc} ${o}"
o=$(pk remove claude-code --yes); [[ $? -eq 0 && "$o" == *"not installed"* ]] && pass "removed again: nothing to do" || fail "claude remove twice: ${o}"
# A repository set by hand, on another channel: kept.
printf 'deb [signed-by=/etc/apt/keyrings/claude-code.asc] https://downloads.claude.ai/claude-code/apt/latest latest main\n' > "$LS"; cp "$LS" "$K/list.byhand"
o=$(pk install claude-code --yes); rc=$?
[[ $rc -eq 0 && "$o" == *"there already, kept as it is"* ]] && cmp -s "$LS" "$K/list.byhand" && pass "a list already there for the same repository (the latest channel, set by hand): kept as it is" || fail "kept list: rc=${rc} ${o}"
pk remove claude-code --yes >/dev/null
printf '#!/bin/sh\necho npm-claude\n' > "$K/localbin/claude"; chmod +x "$K/localbin/claude"
o=$(pk install claude-code --yes); rc=$?
[[ $rc -ne 0 && "$o" == *"not installed by Cipi: $K/localbin/claude"* && ! -e "$KR" ]] && pass "another claude on PATH (npm -g, its own installer): refused, nothing written" || fail "claude foreign: rc=${rc} ${o}"
rm -f "$K/localbin/claude"
o=$(STUB_FREE_KB=1000 SUDO_USER=www-data bash "$K/run.sh" package_command install claude-code --yes --force </dev/null 2>&1); rc=$?
[[ $rc -ne 0 && ! -e "$KR" ]] && pass "from the panel --force does not get past the disk check" || fail "claude panel force: ${o}"
grep -q '^wp-cli|all|https://github.com/' "${LIB}/package.sh" && ! P _pkg_pins | cut -d'|' -f3 | grep -qv '^https://github\.com/' && pass "every pinned download is still a GitHub release asset or tag" || fail "pins outside github"
grep -q 'wp-cli)     echo "https://github.com/wp-cli/wp-cli/releases/download/v${v}/wp-cli-${v}.phar.sha256"' "${ROOT}/scripts/package-pins.sh" && pass "scripts/package-pins.sh checks WP-CLI's pin against the release's .sha256" || fail "package-pins.sh"
grep -q '_help_note "Developer tools: wp-cli' "${ROOT}/cipi" && grep -q 'sec-checkov wp-cli claude-code openclaw' "${LIB}/completion.sh" && pass "help and completion" || fail "package help"

# ── WordPress apps and wp ────────────────────────────────────
echo "--- WordPress apps and WP-CLI"
[[ "$(FWL 'fw_wp_cli_config shop ""' | grep -v '^#')" == "path: /home/shop/current" && "$(FWL 'fw_wp_cli_config shop web' | grep -v '^#')" == "path: /home/shop/current/web/wp" ]] \
    && pass "~/.wp-cli/config.yml: the live release (Bedrock: web/wp), so wp works from any folder" || fail "wp-cli config"
fn app.sh app_create | hasq -F 'fw_wp_cli_config "$app_user" "$docroot" | app_write "$app_user" "${home}/.wp-cli/config.yml"' && pass "…written at app create, as the app's user" || fail "app create wp-cli config"
if command -v php >/dev/null 2>&1; then
    # WP-CLI does not include wp-config.php: it reads its text, takes out the
    # line that loads wp-settings.php, puts a quoted path where __DIR__ is, and
    # evaluates the rest (Runner::get_wp_config_code, WP-CLI 3). The same here,
    # with the directory WP-CLI uses (the real one: shared/) and with the
    # release's, where there is no .env.
    cat > "${TMP}/wpcli-load.php" <<'PHPEOF'
<?php
[$_, $config, $dir] = $argv;
$code = file_get_contents($config);
$code = preg_replace('/\s*require(?:_once)?\s*.*wp-settings\.php.*\s*;/', '', $code, -1, $count);
if ($count === 0) { fwrite(STDERR, "wp-settings.php is not loaded directly\n"); exit(2); }
$code = str_replace('__DIR__', "'" . $dir . "'", $code);
define('ABSPATH', dirname($config, 2) . '/current/');
eval(preg_replace('|^\s*\<\?php\s*|', '', $code));
echo json_encode(['db' => DB_NAME, 'pw' => DB_PASSWORD, 'prefix' => $table_prefix, 'mods' => DISALLOW_FILE_MODS]);
PHPEOF
    WD="${TMP}/wp"
    for d in "$WD/shared" "$WD/releases/3"; do
        o=$(php -n "${TMP}/wpcli-load.php" "$WD/shared/wp-config.php" "$d" 2>&1)
        jq -e '.db == "shop" and .pw == "S3cret" and .prefix == "cipi_" and .mods == true' <<< "$o" >/dev/null || fail "loaded WP-CLI's way with __DIR__ = ${d#"$WD"/}: ${o}"
    done && pass "wp-config.php the way WP-CLI loads it (its text evaluated, a path in place of __DIR__): the .env is found from shared/ and, by its full path, from the release too"
fi

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
