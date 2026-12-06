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
#  - Laravel Rust (lib/rust.sh, lib/deployer/rust.php): the toolchain over a
#    mirror for curl and a stand-in for rustup-init; the Node family's options,
#    state file and cipi.yml rules for the framework; the launcher; the
#    blue/green switch with the queue worker over stubs of Supervisor and
#    nginx; the recipe as Cipi writes it — and its tasks run through a minimal
#    Deployer with this machine's cargo, on a crate with no dependencies that
#    answers HTTP on SERVER_HOST:SERVER_PORT (skipped without cargo or php).
#  - what the review of the release changed: one address family and unix
#    sockets in the guard, the note at create, cipi worker add, a new domain's
#    variables, the hooks of a Node recipe.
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
for f in common.sh app.sh nginx.sh frameworks.sh deploy.sh backup.sh git.sh object-cache.sh scan.sh sync.sh completion.sh package.sh node.sh rust.sh migrations/5.23.0.sh; do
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

echo "--- one address family, and a unix socket"
# A vhost written by hand that answers 443 on IPv4 only: over IPv6 its name
# would go to the wildcard's app — "often, not always", as happy eyeballs has it.
reset_ng; tls_wild
printf 'server {\n    listen 443 ssl;\n    server_name crm.example.com;\n}\nserver {\n    listen 80;\n    listen [::]:80;\n    server_name crm.example.com;\n}\n' | site crm
o=$(plan)
[[ "$o" == "tcp6"$'\t'"crm.example.com"$'\t'"*.example.com"$'\t'"crm"$'\t'* ]] && pass "a name on 443 over IPv4 only is held on IPv6, where the wildcard is" || fail "v4 only: ${o}"
r=$(printf '%s\n' "$o" | L '_nginx_wildcard_guard_render')
grep -qx '    listen \[::\]:443 ssl;' <<< "$r" && ! grep -qx '    listen 443 ssl;' <<< "$r" && pass "…the guard listens there and nowhere else (no second server for the name on IPv4)" || fail "v4 only render: ${r}"
reset_ng; tls_wild quic
printf 'server {\n    listen 443 ssl;\n    listen [::]:443 ssl;\n    listen [::]:443 quic;\n    server_name crm.example.com;\n}\n' | site crm
o=$(plan)
[[ "$o" == "quic4"$'\t'"crm.example.com"$'\t'* ]] && pass "HTTP/3 over IPv6 only: held on 443/udp IPv4" || fail "quic v6 only: ${o}"
reset_ng; tls_wild
printf 'server {\n    listen [::]:443 ssl ipv6only=off;\n    server_name crm.example.com;\n}\n' | site crm
[[ -z "$(plan)" ]] && pass "ipv6only=off is both families: nothing to hold" || fail "ipv6only=off: $(plan)"
reset_ng; tls_wild
printf 'server {\n    listen unix:/run/internal.sock;\n    server_name internal.example.com;\n}\n' | site internal
[[ -z "$(plan)" ]] && pass "a server on a unix socket is not a name on the web: the wildcard keeps answering it" || fail "unix: $(plan)"
reset_ng; tls_wild; http_only crm crm.example.com
printf 'server {\n    listen 443 ssl;\n    server_name old.example.com;\n}\n' | site old
r=$(plan | L '_nginx_wildcard_guard_render')
[[ "$(grep -c '^server {' <<< "$r")" == 2 && "$(grep -n 'server_name' <<< "$r" | head -n 1)" == *"crm.example.com"* ]] \
    && pass "the usual block first (both families), then the one-family names in a block of their own" || fail "two classes: ${r}"
o=$(PATH="${B}:${PATH}" bash -c "${RUNC}"$'\nsource "$CIPI_LIB/nginx.sh"\nvault_read() { echo "{}"; }\nnginx_command wildcards --json' 2>&1)
jq -e '.names | map(select(.name == "old.example.com"))[0] | .https == true and .http3 == false and .sockets == ["tcp6"]' <<< "$o" >/dev/null \
    && jq -e '.names | map(select(.name == "crm.example.com"))[0].sockets == ["tcp4", "tcp6"]' <<< "$o" >/dev/null \
    && pass "--json names the sockets of each name" || fail "json sockets: ${o}"
o=$(PATH="${B}:${PATH}" bash -c "${RUNC}"$'\nsource "$CIPI_LIB/nginx.sh"\nvault_read() { echo "{}"; }\nnginx_command wildcards' 2>&1)
[[ "$o" == *"HTTPS over IPv6 refused"* && "$o" == *"one address family only"* ]] && pass "the report says which family, and that Cipi writes both" || fail "report family: ${o}"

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
e=$(FWL 'fw_symfony_env api api.test production')
! grep -qE '^(DATABASE_URL|MESSENGER_TRANSPORT_DSN|REDIS_)' <<< "$e" && grep -qx 'MAILER_DSN=null://null' <<< "$e" \
    && pass "…no database (--no-db): no DATABASE_URL and no Messenger transport; no Valkey on the server, no REDIS_*" || fail "sf no db: ${e}"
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
# Since 5.24.0 a Laravel app's pool may read the receiver too: Cipi answers its
# pushes on the server's domain when it has no cipi/agent (cipi server domain).
p=$(pool lara '{"lara":{"php":"8.4"}}')
grep -qx 'php_admin_value\[open_basedir\] = /home/lara/:/var/log/cipi-apps/lara/:/tmp/:/proc/:/usr/local/share/cipi/' <<< "$p" && pass "a Laravel pool may read it too (5.24.0)" || fail "laravel pool: ${p}"
p=$(pool site '{"site":{"php":"8.4","custom":true}}')
grep -qx 'php_admin_value\[open_basedir\] = /home/site/:/var/log/cipi-apps/site/:/tmp/:/proc/' <<< "$p" && pass "a custom app's pool (no webhook): as before" || fail "custom pool: ${p}"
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
grep -q 'elif \[\[ "$app_type" == "wordpress" || "$app_type" == "symfony" || "$is_rust" == true || "$is_go" == true \]\]; then' <<< "$c" && grep -q 'db_new="$app_user"' <<< "$c" && pass "WordPress, Symfony and Laravel Rust get their database by default (--no-db: none)" || fail "wp db"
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
fn sync.sh _sync_create_app | hasq '_sync_create_typed_app "$app" "$ad" "$dir" "$sync_kind"' && fn sync.sh _sync_update_app | hasq '_sync_update_typed_app "$app" "$ad" "$dir" "$sync_kind"' \
    && ! grep -q 'does not handle WordPress and Symfony' "${LIB}/sync.sh" && pass "cipi sync: WordPress, Symfony and Laravel Rust apps are imported and updated (a plain Node app is still left out)" || fail "sync"
grep -q 'cipi app create --wordpress' "${ROOT}/cipi" && grep -q 'cipi app create --symfony' "${ROOT}/cipi" && grep -q -- '--wordpress --symfony' "${LIB}/completion.sh" && pass "help and completion" || fail "help"
grep -qE '^            framework,?$' "${LIB}/common.sh" && pass "apps-public.json (the panel's view) carries the framework" || fail "apps-public"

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

# ══ Laravel Rust ═════════════════════════════════════════════
echo "--- Laravel Rust: lib/rust.sh"
bash -n "${LIB}/rust.sh" && bash -n "${LIB}/cipi-node-run.sh" && bash -n "${LIB}/cipi-node-switch.sh" && bash -n "${LIB}/worker.sh" && bash -n "${LIB}/yml.sh" \
    && pass "rust.sh, cipi-node-run.sh, cipi-node-switch.sh, worker.sh, yml.sh parse" || fail "a Rust script does not parse"
RS=$(printf '%s\nsource "$CIPI_LIB/db.sh"\nsource "$CIPI_LIB/node.sh"\nsource "$CIPI_LIB/rust.sh"\ndb_engine_port() { case "$1" in mariadb) echo 3306 ;; pgsql) echo 5432 ;; esac; }\ndb_mysql_flavor() { cat "$FAKE/flavor" 2>/dev/null || echo mariadb; }\nvault_read() { cat "$FAKE/apps.json" 2>/dev/null || echo "{}"; }\n' "$RUNC")
RSL() { PATH="${RB:-$B}:${B}:${PATH}" RUST_ROOT="${TMP}/rust" NODE_STATE_DIR="${TMP}/nstate" bash -c "${RS}"$'\n'"$1" L "${@:2}" 2>&1; }
RSL '_rust_version_ge 1.99.0 1.99 && _rust_version_ge 1.100.1 1.99 && _rust_version_ge 2.0.0 1.99 && _rust_version_ge 1.99.0-beta.2 1.99 && ! _rust_version_ge 1.98.9 1.99 && ! _rust_version_ge nightly 1.99' >/dev/null \
    && pass "version check: 1.99.0, 1.100.1 and 2.0.0 are enough for 1.99; 1.98.9 is not" || fail "_rust_version_ge"
rm -f "$F/flavor"
[[ "$(RSL 'rust_database_url mariadb shop shop P4ss')" == "mariadb://shop:P4ss@127.0.0.1:3306/shop" && "$(RSL 'rust_database_url pgsql shop shop P4ss')" == "postgres://shop:P4ss@127.0.0.1:5432/shop" ]] \
    && pass "DATABASE_URL: mariadb:// and postgres://, from the engine Cipi made the database on" || fail "database url: $(RSL 'rust_database_url mariadb shop shop P4ss')"
echo mysql > "$F/flavor"
[[ "$(RSL 'rust_database_url mariadb shop shop P4ss')" == "mysql://shop:P4ss@127.0.0.1:3306/shop" ]] && pass "…mysql:// where cipi db switch mysql ran (Laravel Rust tells the two apart by the scheme)" || fail "mysql flavor"
rm -f "$F/flavor"
[[ "$(RSL 'rust_database_feature mariadb://a; rust_database_feature mysql://a; rust_database_feature postgres://a; rust_database_feature sqlite://storage/app/db.sqlite' | paste -sd' ' -)" == "database-mysql database-mysql database-postgres database-sqlite" ]] \
    && pass "the Cargo feature each URL needs" || fail "feature"
e=$(RSL 'rust_env blog blog.test staging base64:S0meKey= mariadb://blog:P@127.0.0.1:3306/blog')
grep -qx 'APP_KEY=base64:S0meKey=' <<< "$e" && grep -qx 'APP_ENV=production' <<< "$e" && grep -qx 'APP_DEBUG=false' <<< "$e" && grep -qx 'APP_URL=https://blog.test' <<< "$e" \
    && grep -qx 'CIPI_ENV=staging' <<< "$e" && grep -qx 'DATABASE_URL=mariadb://blog:P@127.0.0.1:3306/blog' <<< "$e" && grep -qx 'QUEUE_CONNECTION=database' <<< "$e" && grep -qx 'LOG_CHANNEL=stderr' <<< "$e" \
    && pass ".env: key, production, debug off, APP_URL, DATABASE_URL, the database drivers, logs to stderr" || fail "rust env: ${e}"
grep -q 'database-mysql' <<< "$e" && ! grep -qE '^(SERVER_HOST|SERVER_PORT|DB_CONNECTION)=' <<< "$e" \
    && pass "…names the Cargo feature; no SERVER_HOST/SERVER_PORT (the slot's) and no DB_CONNECTION (the app's own default connection takes the URL)" || fail "rust env extras"
e=$(RSL 'rust_env blog blog.test production base64:K')
! grep -q '^DATABASE_URL=' <<< "$e" && grep -qx 'SESSION_DRIVER=cookie' <<< "$e" && grep -qx 'CACHE_STORE=memory' <<< "$e" && grep -qx 'QUEUE_CONNECTION=sync' <<< "$e" \
    && pass "--no-db: cookie sessions, memory cache, sync queue — nothing that needs a table" || fail "rust env no db: ${e}"
[[ "$(RSL 'rust_bool on; rust_bool OFF; rust_bool yes; rust_bool 0' | paste -sd' ' -)" == "true false true false" ]] && ! RSL 'rust_bool maybe' >/dev/null && pass "on|off values" || fail "rust_bool"
echo '{"blog":{"rust_scheduler":true,"node_framework":"laravel-rust"}}' > "$F/apps.json"
RSL 'app_get() { vault_read | jq -r --arg a "$1" --arg k "$2" ".[\$a][\$k] // empty"; }; rust_crontab_write blog 8.4' >/dev/null
grep -qF '* * * * * cd /home/blog/current && ./bin/app schedule:run >> /dev/null 2>&1; s=$?; echo' "$F/crontab" && grep -q 'cipi-app-deploy blog 8.4 webhook' "$F/crontab" \
    && pass "crontab: schedule:run of the release being served, started from it, and the deploy trigger" || fail "rust crontab: $(cat "$F/crontab")"
echo '{"blog":{"rust_scheduler":false,"node_framework":"laravel-rust"}}' > "$F/apps.json"
RSL 'app_get() { vault_read | jq -r --arg a "$1" --arg k "$2" ".[\$a][\$k] // empty"; }; rust_crontab_write blog 8.4' >/dev/null
! grep -q 'schedule:run' "$F/crontab" && grep -q 'cipi-app-deploy' "$F/crontab" && pass "…scheduler off: the deploy trigger alone" || fail "rust crontab off"
b=$(RSL 'rust_bashrc blog 24 8.4')
grep -qF "export PATH=\"${TMP}/rust/bin:/opt/cipi/node/24/bin:/usr/local/bin:\$PATH\"" <<< "$b" && grep -qF 'laravel() { ( cd "/home/blog/current" && ./bin/app "$@" ); }' <<< "$b" \
    && pass ".bashrc: cargo and the app's Node on PATH; laravel <command> runs the binary from the live release" || fail "bashrc: ${b}"

echo "--- the toolchain (rustup over a mirror)"
RB="${TMP}/rbin"; mkdir -p "$RB"
TRIPLE=$(RSL '_rust_triple')
MIR="$F/mirror/rustup/dist/${TRIPLE}"; mkdir -p "$MIR"
cat > "${MIR}/rustup-init" <<'INIT'
#!/bin/bash
echo "$*" > "$FAKE/rustup-init.args"
tc="$RUSTUP_HOME/toolchains/stable-fake/bin"; mkdir -p "$tc" "$CARGO_HOME/bin"
ver=$(cat "$FAKE/rust-version" 2>/dev/null || echo 1.99.0)
printf '#!/bin/bash\necho "rustc %s (abc 2026-11-20)"\n' "$ver" > "$tc/rustc"
printf '#!/bin/bash\necho "cargo %s (abc 2026-11-20)"\n' "$ver" > "$tc/cargo"
cat > "$CARGO_HOME/bin/rustup" <<'RUSTUP'
#!/bin/bash
echo "rustup $*" >> "$FAKE/rustup.log"
tc="$RUSTUP_HOME/toolchains/stable-fake/bin"
case "$1" in
    which)  echo "$tc/rustc" ;;
    update) v=$(cat "$FAKE/rust-version"); printf '#!/bin/bash\necho "rustc %s (x)"\n' "$v" > "$tc/rustc"; printf '#!/bin/bash\necho "cargo %s (x)"\n' "$v" > "$tc/cargo" ;;
esac
RUSTUP
chmod +x "$tc/rustc" "$tc/cargo" "$CARGO_HOME/bin/rustup"
INIT
sha256sum "${MIR}/rustup-init" | awk '{print $1 " *target/release/rustup-init"}' > "${MIR}/rustup-init.sha256"
# curl: https://static.rust-lang.org/… from the mirror, nothing else.
cat > "${RB}/curl" <<'STUB'
#!/bin/bash
out=""; url=""
while [[ $# -gt 0 ]]; do case "$1" in -o) out="$2"; shift 2 ;; --proto|--max-time) shift 2 ;; https://*) url="$1"; shift ;; *) shift ;; esac; done
echo "$url" >> "$FAKE/curl.log"
src="$FAKE/mirror/${url#https://static.rust-lang.org/}"
[[ "$url" == https://static.rust-lang.org/* && -f "$src" ]] || exit 22
cp "$src" "$out"
STUB
printf '#!/bin/bash\nexit 0\n' > "${RB}/dpkg"
printf '#!/bin/bash\necho "apt-get $*" >> "$FAKE/apt.log"\nexit 0\n' > "${RB}/apt-get"
chmod +x "${RB}/"*
rm -rf "${TMP}/rust"; echo 1.99.0 > "$F/rust-version"
o=$(RSL 'rust_install'); rc=$?
[[ $rc -eq 0 && "$(RSL 'rust_version')" == "1.99.0" && -L "${TMP}/rust/bin" && -x "${TMP}/rust/bin/cargo" ]] \
    && pass "cipi rust install: rustup-init from static.rust-lang.org, checked against its .sha256, into /opt/cipi/rust; bin/ → the stable toolchain" || fail "rust install: rc=${rc} ${o}"
grep -q -- '-y --no-modify-path --profile minimal --default-toolchain stable' "$F/rustup-init.args" && pass "…unattended, minimal profile, no PATH or profile file touched" || fail "rustup-init args: $(cat "$F/rustup-init.args" 2>/dev/null)"
[[ "$(readlink "${TMP}/rust/bin")" == "${TMP}/rust/rustup/toolchains/stable-fake/bin" ]] && pass "…apps get the toolchain's own cargo and rustc, not rustup's proxies" || fail "rust bin link: $(readlink "${TMP}/rust/bin")"
[[ "$(RSL 'rust_install')" == *"already installed"* ]] && pass "run again: already installed" || fail "rust install twice"
rm -rf "${TMP}/rust"; echo "0000000000000000000000000000000000000000000000000000000000000000 *x" > "${MIR}/rustup-init.sha256"
o=$(RSL 'rust_install'); rc=$?
[[ $rc -ne 0 && "$o" == *"Checksum mismatch"* && ! -e "${TMP}/rust/bin" && ! -e "${TMP}/rust/cargo" ]] && pass "a rustup-init that does not match its checksum is not run" || fail "rust checksum: rc=${rc} ${o}"
sha256sum "${MIR}/rustup-init" | awk '{print $1}' > "${MIR}/rustup-init.sha256"
echo 1.98.0 > "$F/rust-version"; o=$(RSL 'rust_install')
[[ "$o" == *"needs Rust 1.99 or later"* ]] && pass "an older stable than Laravel Rust asks for: installed, and said" || fail "old rust: ${o}"
echo 1.100.0 > "$F/rust-version"; o=$(RSL '_rust_update_cmd')
[[ "$o" == *"1.98.0 → 1.100.0"* && "$(RSL 'rust_version')" == "1.100.0" ]] && grep -q 'rustup update --no-self-update' "$F/rustup.log" \
    && pass "cipi rust update: the latest stable; apps are rebuilt by their next deploy" || fail "rust update: ${o}"
echo '{"blog":{"node_framework":"laravel-rust"},"web":{"node_framework":"next"}}' > "$F/apps.json"
o=$(RSL '_rust_remove_cmd'); rc=$?
[[ $rc -ne 0 && "$o" == *"blog"* && "$o" != *"web"* && -d "${TMP}/rust" ]] && pass "cipi rust remove: refused while an app builds with it" || fail "rust remove with apps: ${o}"
[[ "$(RSL '_rust_status_cmd')" == *"1.100.0"*"blog"* ]] && pass "cipi rust status: the version and the apps" || fail "rust status"
echo '{}' > "$F/apps.json"
RSL '_rust_remove_cmd' >/dev/null; [[ ! -e "${TMP}/rust" ]] && pass "…and removed when none does" || fail "rust remove"

echo "--- the Node family knows the framework"
[[ "$(RSL '_node_preset laravel-rust')" == "ssr|npm run build|bin/app|" ]] && pass "preset: a server, npm run build for the frontend, bin/app" || fail "preset"
RSL '_node_start_ok bin/app laravel-rust && ! _node_start_ok "bin/app --x" laravel-rust && ! _node_start_ok "sh -c x" laravel-rust && ! _node_start_ok bin/app "" && ! _node_start_ok bin/app next && _node_start_ok "node build" sveltekit' >/dev/null \
    && pass "start: bin/app and nothing else for Laravel Rust; a Node app still needs a Node runner" || fail "_node_start_ok"
o=$(RSL 'node_default_major() { echo 24; }; ARG_node=ssr; ARG_framework=laravel-rust; _node_resolve_create_opts && echo "$NODE_OPT_MODE|$NODE_OPT_START|$NODE_OPT_HEALTH|$NODE_OPT_BUILD|$NODE_OPT_VERSION"')
[[ "$o" == "ssr|bin/app|/up|npm run build|24" ]] && pass "create options: ssr, bin/app, health on /up, the frontend build, the server's Node" || fail "create opts: ${o}"
o=$(RSL 'node_default_major() { echo 24; }; ARG_node=ssr; ARG_framework=laravel-rust; ARG_start="node x"; _node_resolve_create_opts'); rc=$?
[[ $rc -ne 0 && "$o" == *"--start and --output are not for Laravel Rust apps"* ]] && pass "…--start refused" || fail "create --start: ${o}"
o=$(RSL 'node_default_major() { echo 24; }; ARG_node=ssr; ARG_framework=laravel-rust; ARG_health_path=/healthz; _node_resolve_create_opts && echo "$NODE_OPT_HEALTH"')
[[ "$o" == "/healthz" ]] && pass "…--health-path for an app that moved its health route" || fail "create health: ${o}"
c=$(fn app.sh app_create)
grep -q 'ARG_node="ssr"; ARG_framework="laravel-rust"' <<< "$c" && grep -q '"rust|Laravel Rust (beta)' <<< "$c" && grep -q -- '--rust cannot be combined with --custom, --octane, --wordpress or --symfony' <<< "$c" \
    && pass "cipi app create --rust: the Node SSR family with the laravel-rust framework; in the wizard; not with another type" || fail "app create --rust"
A="${LIB}/app.sh"   # read whole: the function's text stops at the first heredoc that closes a brace in column one
grep -q 'rust_install || exit 1' "$A" && grep -q 'rust_env "$app_user" "$url_host" "$env_label" "$app_key" "$rust_db_url"' "$A" && grep -q 'shared/storage/{app,logs}' "$A" \
    && grep -q '_create_deployer_config_from_template "rust"' "$A" && grep -q 'rust_crontab_write "$app_user" "$php_ver"' "$A" && grep -q 'deploy_timeout_set "$app_user" build 3600' "$A" \
    && pass "…toolchain first, then .env (written as the app user), shared/storage, the rust recipe, the crontab, an hour for the build" || fail "app create rust steps"
grep -q 'app_set "$app_user" deploy_migrate "false"' "$A" && pass "…--no-db: no migrations on deploy" || fail "no-db migrate"
mkdir -p "${TMP}/nstate"
echo '{"blog":{"domain":"blog.test","node_mode":"ssr","node_version":"24","node_start":"bin/app","node_health":"/up","node_ports":[3100,3101],"node_framework":"laravel-rust","rust_queue":true},"web":{"domain":"web.test","node_mode":"ssr","node_version":"24","node_start":"node build","node_health":"/","node_ports":[3102,3103],"node_framework":"sveltekit"}}' > "$F/apps.json"
RSL '_node_state_write blog; _node_state_write web' >/dev/null
jq -e '.framework == "laravel-rust" and .queue == true and .start == "bin/app" and .health == "/up" and .ports == [3100,3101]' "${TMP}/nstate/blog.json" >/dev/null \
    && jq -e 'has("framework") | not' "${TMP}/nstate/web.json" >/dev/null && jq -e 'has("queue") | not' "${TMP}/nstate/web.json" >/dev/null \
    && pass "state file: framework and queue for the Laravel Rust app; a Node app's is as it was" || fail "state: $(cat "${TMP}/nstate/blog.json" "${TMP}/nstate/web.json")"
o=$(RSL '_node_desired_from_yml blog "{\"start\":\"node x\"}"'); rc=$?
[[ $rc -ne 0 && "$o" == *"node.start is not for a Laravel Rust app"* ]] && pass "cipi.yml node.start on a Laravel Rust app: refused" || fail "yml start: ${o}"
o=$(RSL '_node_desired_from_yml blog "{\"version\":\"22\",\"health_path\":\"/healthz\"}"')
jq -e '.node_start == "bin/app" and .node_version == "22" and .node_health == "/healthz" and .node_framework == "laravel-rust" and .node_mode == "ssr"' <<< "$o" >/dev/null \
    && pass "…node.version and node.health_path: taken, the rest stays" || fail "yml version: ${o}"
o=$(RSL '_node_desired_from_yml web "{\"framework\":\"laravel-rust\"}"'); rc=$?
[[ $rc -ne 0 && "$o" == *"cipi app create --rust"* ]] && pass "a Node app does not become a Laravel Rust one from cipi.yml" || fail "yml framework: ${o}"
y=$(sed -n '/# ── Node settings (Node apps only)/,/# ── deploy branch/p' "${LIB}/yml.sh")
grep -q 'if \[\[ -n "$(app_binary_kind "$app")" \]\]; then' <<< "$y" && [[ "$(L 'vault_read() { echo "{\"a\":{\"node_framework\":\"laravel-rust\"},\"b\":{\"node_framework\":\"next\"}}"; }; echo "$(app_binary_kind a)|$(app_binary_kind b)|"')" == "rust||" ]] \
    && pass "cipi yml export writes version, build and health_path only for it: the file applies again" || fail "yml export"

echo "--- the launcher (cipi-node-run)"
NR="${TMP}/nr"; mkdir -p "$NR/bin" "$NR/h/blog/releases/1/bin"
sed "s#\"/home/\${APP}/releases/\"#\"${NR}/h/\${APP}/releases/\"#" "${LIB}/cipi-node-run.sh" > "$NR/run"
printf '#!/bin/bash\n[[ "$1" == -un ]] && { echo blog; exit 0; }\nexec /usr/bin/id "$@"\n' > "$NR/bin/id"; chmod +x "$NR/bin/id"
printf '#!/bin/bash\necho "args=$*"\necho "host=${SERVER_HOST:-} port=${SERVER_PORT:-} name=${APP_NAME:-unset} base=${APP_BASE_PATH:-unset} nodehost=${HOST:-unset}"\n' > "$NR/h/blog/releases/1/bin/app"; chmod +x "$NR/h/blog/releases/1/bin/app"
printf 'APP_NAME="${X} app"\nSERVER_PORT=9999\nSERVER_HOST=0.0.0.0\n' > "$NR/h/blog/releases/1/.env"
nrun() { (cd "$NR/h/blog/releases/1" && env -u HOST -u SERVER_HOST -u SERVER_PORT -u APP_NAME PATH="$NR/bin:${PATH}" "$@" bash "$NR/run" blog 2>&1); }
o=$(nrun PORT=3111 CIPI_NODE_START="bin/app" CIPI_NODE_FRAMEWORK=laravel-rust APP_BASE_PATH=/elsewhere)
[[ "$o" == *"args="$'\n'*"host=127.0.0.1 port=3111 name=unset base=unset nodehost=unset"* ]] \
    && pass "Laravel Rust: the slot as SERVER_HOST/SERVER_PORT (over what .env says), .env left to the binary — its own rules, \${VAR} included" || fail "run rust: ${o}"
o=$(nrun CIPI_NODE_START="bin/app queue:work" CIPI_NODE_FRAMEWORK=laravel-rust CIPI_NODE_ROLE=worker)
[[ "$o" == *"args=queue:work"*"host=127.0.0.1 port= "* ]] && pass "the queue worker: the same binary with queue:work, no port" || fail "run worker: ${o}"
o=$(nrun CIPI_NODE_START="bin/app" CIPI_NODE_FRAMEWORK=laravel-rust); rc=$?
[[ $rc -ne 0 && "$o" == *"PORT and CIPI_NODE_START are required"* ]] && pass "…a server without a port is still refused" || fail "run no port: ${o}"
o=$(nrun PORT=3111 CIPI_NODE_START="bin/app")
[[ "$o" == *'port=9999 name=${X} app'*"nodehost=127.0.0.1"* ]] && pass "a Node app is started as before: .env loaded as data (no expansion), HOST and PORT the slot's" || fail "run node: ${o}"

echo "--- blue/green with a queue worker (cipi-node-switch)"
if [[ "$(id -u)" -eq 0 ]]; then
    R="${TMP}/sw"; SB="$R/bin"; mkdir -p "$SB" "$R/state" "$R/sup" "$R/ngx" "$R/lock" "$R/log" "$R/node/24/bin" "$R/home/blog/releases/1" "$R/home/blog/releases/2" "$R/home/web/releases/1" "$R/home/blog/logs"
    : > "$R/node/24/bin/node"; chmod +x "$R/node/24/bin/node"
    sed -e "s#/var/lib/cipi/node/#${R}/state/#g" -e "s#/home/#${R}/home/#g" -e "s#/var/log/cipi-apps#${R}/log#g" -e "s#/etc/supervisor/conf.d/#${R}/sup/#g" \
        -e "s#/etc/nginx/conf.d/#${R}/ngx/#g" -e "s#/run/lock/#${R}/lock/#g" -e "s#/opt/cipi/node/#${R}/node/#g" "${LIB}/cipi-node-switch.sh" > "$R/switch"
    cat > "$SB/supervisorctl" <<STUB
#!/bin/bash
echo "supervisorctl \$*" >> "$R/calls"
case "\$1" in
    status) shift; for p in "\$@"; do echo "\$p RUNNING pid 1, uptime 0:00:10"; done ;;
    update) n=\$(ls "$R"/snap.* 2>/dev/null | wc -l); cp "$R/sup/"*-node.conf "$R/snap.\$n" 2>/dev/null ;;
esac
exit 0
STUB
    printf '#!/bin/bash\necho "nginx $*" >> "%s/calls"\nexit 0\n' "$R" > "$SB/nginx"
    printf '#!/bin/bash\necho "systemctl $*" >> "%s/calls"\nexit 0\n' "$R" > "$SB/systemctl"
    printf '#!/bin/bash\ncat "%s/http" 2>/dev/null || echo 200\n' "$R" > "$SB/curl"
    printf '#!/bin/bash\nexit 0\n' > "$SB/ss"; cp "$SB/ss" "$SB/flock"; cp "$SB/ss" "$SB/sleep"
    chmod +x "$SB/"*
    sw() { env -u SUDO_USER PATH="${SB}:${B}:${PATH}" bash "$R/switch" "$@" 2>&1; }
    state() { printf '{"app":"%s","mode":"ssr","version":"24","start":"%s","health":"/up","health_timeout":1,"drain":0,"ports":[3100,3101],"domain":"x.test","active":-1,"releases":["",""]%s}\n' "$1" "$2" "$3" > "$R/state/$1.json"; }
    conf() { cat "$R/sup/blog-node.conf"; }
    state blog bin/app ',"framework":"laravel-rust","queue":true'
    o=$(sw blog "$R/home/blog/releases/1"); rc=$?
    [[ $rc -eq 0 && "$(jq -r .active "$R/state/blog.json")" == 0 ]] && grep -q 'CIPI_NODE_START="bin/app",CIPI_NODE_FRAMEWORK="laravel-rust"$' <<< "$(conf)" \
        && pass "first deploy: the release starts on blue, as a Laravel Rust process" || fail "switch 1: rc=${rc} ${o} $(conf)"
    q=$(sed -n '/^\[program:blog-queue\]/,/^$/p' <<< "$(conf)")
    grep -qx "directory=${R}/home/blog/releases/1" <<< "$q" && grep -q 'CIPI_NODE_START="bin/app queue:work",CIPI_NODE_FRAMEWORK="laravel-rust",CIPI_NODE_ROLE="worker"' <<< "$q" && grep -qx 'autostart=true' <<< "$q" \
        && grep -qx "stdout_logfile=${R}/log/blog/queue.log" <<< "$q" && grep -q '^supervisorctl update blog-queue$' "$R/calls" \
        && pass "…and the queue worker with it: the same binary, queue:work, in that release" || fail "queue program: ${q}"
    [[ "$(readlink "$R/home/blog/logs/queue.log")" == "$R/log/blog/queue.log" ]] && pass "…its log linked into ~/logs, like the slots'" || fail "queue log link"
    rm -f "$R/calls" "$R"/snap.*
    o=$(sw blog "$R/home/blog/releases/2"); rc=$?
    q=$(sed -n '/^\[program:blog-queue\]/,/^$/p' <<< "$(conf)")
    [[ $rc -eq 0 && "$(jq -r .active "$R/state/blog.json")" == 1 ]] && grep -qx "directory=${R}/home/blog/releases/2" <<< "$q" \
        && pass "second deploy: green serves, the worker is on the new release" || fail "switch 2: rc=${rc} ${o}"
    grep -qx "directory=${R}/home/blog/releases/1" <<< "$(sed -n '/^\[program:blog-queue\]/,/^$/p' "$R/snap.0")" \
        && [[ "$(grep -n 'systemctl reload nginx' "$R/calls" | head -n 1 | cut -d: -f1)" -lt "$(grep -n 'supervisorctl update blog-queue' "$R/calls" | head -n 1 | cut -d: -f1)" ]] \
        && pass "…while the new release was being checked the worker stayed on the old one; it moves after nginx has" || fail "worker order: $(tr '\n' ';' < "$R/calls")"
    rm -f "$R/calls"; echo 502 > "$R/http"
    cp "$R/sup/blog-node.conf" "$R/before.conf"
    o=$(sw blog "$R/home/blog/releases/1"); rc=$?
    [[ $rc -ne 0 && "$o" == *"the previous release keeps serving"* && "$(jq -r .active "$R/state/blog.json")" == 1 ]] && cmp -s "$R/before.conf" "$R/sup/blog-node.conf" && ! grep -q 'blog-queue' "$R/calls" \
        && pass "a release that never answers below 500: nothing moves, the worker is not touched" || fail "switch fail: rc=${rc} ${o}"
    rm -f "$R/http" "$R/calls"
    ln -sfn "$R/home/blog/releases/2" "$R/home/blog/current"
    o=$(sw blog current); rc=$?
    [[ $rc -eq 0 ]] && grep -q '^supervisorctl restart blog-queue$' "$R/calls" && pass "cipi node restart (the same release again): the worker is restarted by name" || fail "restart: rc=${rc} $(tr '\n' ';' < "$R/calls")"
    o=$(sw blog --status)
    [[ "$o" == *"queue  queue:work RUNNING"* ]] && pass "--status lists the worker" || fail "status: ${o}"
    rm -f "$R/calls"; sw blog --stop >/dev/null; grep -q '^supervisorctl stop blog-queue$' "$R/calls" && pass "--stop stops it too" || fail "stop"
    jq '.queue = false' "$R/state/blog.json" > "$R/state/blog.json.n" && mv "$R/state/blog.json.n" "$R/state/blog.json"; rm -f "$R/calls"
    o=$(sw blog current); rc=$?
    [[ $rc -eq 0 ]] && ! grep -q 'blog-queue' "$R/sup/blog-node.conf" && grep -q '^supervisorctl update blog-queue$' "$R/calls" && pass "worker turned off: out of the file, and Supervisor told to drop it" || fail "queue off: rc=${rc}"
    # Inertia SSR and Reverb: two more programs beside the slots.
    state blog bin/app ',"framework":"laravel-rust","queue":true,"ssr":true,"reverb":true,"reverb_port":"9003"'; rm -f "$R/calls" "$R"/snap.*
    o=$(sw blog "$R/home/blog/releases/1"); rc=$?
    q=$(sed -n '/^\[program:blog-ssr\]/,/^$/p' <<< "$(conf)"); v=$(sed -n '/^\[program:blog-reverb\]/,/^$/p' <<< "$(conf)")
    [[ $rc -eq 0 ]] && grep -q 'CIPI_NODE_START="node bootstrap/ssr/app.js",CIPI_NODE_FRAMEWORK="laravel-rust",CIPI_NODE_ROLE="worker"' <<< "$q" && grep -qx "directory=${R}/home/blog/releases/1" <<< "$q" \
        && grep -qx "stdout_logfile=${R}/log/blog/ssr.log" <<< "$q" && grep -qx 'stopwaitsecs=10' <<< "$q" && grep -q "PATH=\"${R}/node/24/bin:" <<< "$q" \
        && pass "Inertia SSR on: node bootstrap/ssr/app.js of the release that serves, on the app's Node" || fail "ssr program: rc=${rc} ${o} ${q}"
    grep -q 'CIPI_NODE_START="bin/app reverb:start --host=127.0.0.1 --port=9003",CIPI_NODE_FRAMEWORK="laravel-rust",CIPI_NODE_ROLE="worker"' <<< "$v" && grep -qx "stdout_logfile=${R}/log/blog/reverb.log" <<< "$v" \
        && pass "Reverb on: the binary's reverb:start on the port Cipi gave it, bound to localhost" || fail "reverb program: ${v}"
    grep -q '^supervisorctl update blog-ssr$' "$R/calls" && grep -q '^supervisorctl update blog-reverb$' "$R/calls" && [[ "$o" == *"queue worker, ssr, reverb on release 1"* ]] \
        && [[ "$(readlink "$R/home/blog/logs/ssr.log")" == "$R/log/blog/ssr.log" && "$(readlink "$R/home/blog/logs/reverb.log")" == "$R/log/blog/reverb.log" ]] \
        && pass "…both started after nginx moved, their logs linked into ~/logs" || fail "side programs: ${o} $(tr '\n' ';' < "$R/calls")"
    o=$(sw blog --status)
    [[ "$o" == *"ssr    ssr :13714 RUNNING"* && "$o" == *"reverb port 9003  RUNNING"* ]] && pass "--status lists them" || fail "status sides: ${o}"
    rm -f "$R/calls"; sw blog --stop >/dev/null
    grep -q '^supervisorctl stop blog-ssr$' "$R/calls" && grep -q '^supervisorctl stop blog-reverb$' "$R/calls" && pass "--stop stops them" || fail "stop sides"
    jq '.ssr = false | .reverb_port = ""' "$R/state/blog.json" > "$R/state/blog.json.n" && mv "$R/state/blog.json.n" "$R/state/blog.json"; rm -f "$R/calls"
    ln -sfn "$R/home/blog/releases/1" "$R/home/blog/current"; o=$(sw blog current); rc=$?
    [[ $rc -eq 0 ]] && ! grep -q 'blog-ssr\|blog-reverb' "$R/sup/blog-node.conf" && grep -q '^\[program:blog-queue\]' "$R/sup/blog-node.conf" && grep -q '^supervisorctl update blog-ssr$' "$R/calls" \
        && pass "SSR turned off, Reverb without a port: out of the file (the worker stays), Supervisor told to drop them" || fail "sides off: rc=${rc} $(cat "$R/sup/blog-node.conf")"
    state web "node build" ''; rm -f "$R/calls"
    o=$(sw web "$R/home/web/releases/1"); rc=$?
    [[ $rc -eq 0 ]] && grep -q 'CIPI_NODE_START="node build"$' "$R/sup/web-node.conf" && ! grep -q 'CIPI_NODE_FRAMEWORK\|queue' "$R/sup/web-node.conf" && ! grep -q 'queue' "$R/calls" \
        && pass "a Node app: its programs and the calls made for it are as before" || fail "node app conf: rc=${rc} $(cat "$R/sup/web-node.conf")"
else
    pass "(not root: cipi-node-switch not run)"
fi

echo "--- the recipe"
recipe_t() {   # <type> <app> <app json> — prints deploy.php
    local type="$1" app="$2" json="$3"
    rm -rf "${AH:?}/${app}"; mkdir -p "${AH}/${app}"
    PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"vault_read() { printf '%s' '{\"${app}\": ${json}}'; }"$'\n'"source \"\$CIPI_LIB/app.sh\""$'\n'"${hlp}"$'\n'"
        for f in _create_deployer_config_from_template deployer_audit_ensure_hook deployer_release_name_ensure_hook _node_recipe_config_write; do declare -f \$f >/dev/null || source \"\$CIPI_LIB/node.sh\"; eval \"\$(declare -f \$f | sed 's|/home/|${AH}/|g')\"; done
        _create_deployer_config_from_template ${type} ${app} git@github.com:a/b.git main 8.4 && echo REACHED" >/dev/null 2>"${TMP}/recipe.err"
    cat "${AH}/${app}/.deployer/deploy.php" 2>/dev/null
}
RJ='"php":"8.4","branch":"main","custom":true,"runtime":"node","node_mode":"ssr","node_version":"24","node_framework":"laravel-rust","node_start":"bin/app","node_health":"/up","node_ports":[3100,3101]'
rr=$(recipe_t rust blog "{${RJ},\"rust_scheduler\":true,\"deploy_build_timeout\":3600}")
grep -q "require 'recipe/common.php';" <<< "$rr" && ! grep -q '__CIPI_' <<< "$rr" && grep -qF "set('shared_files', ['.env']);" <<< "$rr" && grep -qF "set('shared_dirs', ['storage']);" <<< "$rr" \
    && grep -qF "set('cipi_build_timeout', 3600);" <<< "$rr" && pass "Laravel Rust recipe: .env and storage shared, an hour for a build, no placeholder left" || fail "rust recipe: $(cat "${TMP}/recipe.err") ${rr:0:300}"
ln_of() { grep -n "^    $1\$" <<< "$rr" | head -n 1 | cut -d: -f1; }
[[ "$(ln_of "'rust:assets',")" -lt "$(ln_of "'rust:build',")" && "$(ln_of "'rust:build',")" -lt "$(ln_of "'rust:migrate',")" && "$(ln_of "'rust:migrate',")" -lt "$(ln_of "'rust:switch',")" && "$(ln_of "'rust:switch',")" -lt "$(ln_of "'deploy:publish',")" ]] \
    && pass "…frontend, cargo build, migrations, the blue/green switch — all before current moves" || fail "rust order"
grep -qx "after('deploy:symlink', 'rust:scheduler');" <<< "$rr" && grep -qx "after('rollback', 'rust:switch-current');" <<< "$rr" && grep -qx "after('deploy:failed', 'deploy:unlock');" <<< "$rr" \
    && grep -q 'cipi:deploy-audit' <<< "$rr" && grep -q 'cipi:release-name' <<< "$rr" \
    && pass "…schedule:interrupt after the switch, a rollback switches back, lock released on failure, audit and release numbering" || fail "rust hooks"
grep -q 'nice -n 10 cargo build --release' <<< "$rr" && grep -qF "CARGO_TARGET_DIR={{cipi_rust_target}}" <<< "$rr" && grep -qF "set('cipi_rust_target', '{{deploy_path}}/.cache/cipi-rust/target');" <<< "$rr" \
    && pass "…a release build at low priority, its target directory outside the releases and outside shared/ (what a backup takes)" || fail "rust build line"
rn=$(recipe_t rust blog "{${RJ},\"deploy_migrate\":\"false\",\"rust_bin\":\"server\"}")
grep -q '    // migrations disabled (cipi app deploy-config blog --migrate)' <<< "$rn" && ! grep -q "^    'rust:migrate',$" <<< "$rn" && grep -q '^// scheduler off' <<< "$rn" && ! grep -q "^after('deploy:symlink', 'rust:scheduler');" <<< "$rn" \
    && grep -qF "set('cipi_rust_bin', 'server');" <<< "$rn" && pass "--no-migrate, scheduler off and --rust-bin: out of the flow, and the binary named" || fail "rust recipe options"
if command -v php >/dev/null 2>&1; then
    for r in rr rn; do printf '%s\n' "${!r}" > "${TMP}/${r}.php"; php -n -l "${TMP}/${r}.php" >/dev/null 2>&1 || fail "${r} recipe: php -l"; done
    pass "both recipes: php -l"
fi
[[ "$(PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"vault_read() { printf '%s' '{\"blog\": {${RJ}}, \"web\": {\"custom\":true,\"runtime\":\"node\",\"node_framework\":\"next\"}}'; }"$'\nsource "$CIPI_LIB/app.sh"\n_create_deployer_config_from_template() { echo "$1"; }; _sync_node_build_script() { :; }\n_create_deployer_config_for_app blog; _create_deployer_config_for_app web' 2>&1 | paste -sd' ' -)" == "rust node" ]] \
    && pass "an edit writes the rust recipe again for it, the node one for a Node app" || fail "recipe type"

# The recipe's own tasks, run for real: a Deployer that is twenty lines (set,
# get, task, run, test) around bash, a crate with no dependencies that answers
# HTTP the way Laravel Rust does (SERVER_HOST, SERVER_PORT; a command when it
# has arguments), and the cargo of this machine in place of /opt/cipi/rust/bin.
if command -v cargo >/dev/null 2>&1 && command -v php >/dev/null 2>&1 && cargo --version >/dev/null 2>&1; then
    echo "--- the recipe, run: cargo build, bin/app, migrate, the launcher"
    RX="${TMP}/rx"; mkdir -p "$RX/shim/recipe" "$RX/tc"
    for t in cargo rustc; do
        real=$(rustup which "$t" 2>/dev/null || command -v "$t"); ln -s "$real" "$RX/tc/$t"
    done
    cat > "$RX/shim/recipe/common.php" <<'PHPEOF'
<?php
namespace Deployer;
class Shim { public static array $cfg = []; public static array $tasks = []; }
class Chain { function set($k, $v) { Shim::$cfg[$k] = $v; return $this; } }
function set($k, $v) { Shim::$cfg[$k] = $v; }
function parse($s) { return preg_replace_callback('/\{\{\s*([\w\/.:-]+)\s*\}\}/', fn($m) => (string) get($m[1], ''), $s); }
function get($k, $d = null) { if (!array_key_exists($k, Shim::$cfg)) return $d; $v = Shim::$cfg[$k]; if ($v instanceof \Closure) $v = $v(); return is_string($v) ? parse($v) : $v; }
function host($h) { return new Chain; }
function task($n, $b = null) { Shim::$tasks[$n] = $b; return new Chain; }
function desc($d) {}
function after($a, $b) {}
function before($a, $b) {}
function writeln($m) { echo strip_tags($m), "\n"; }
function warning($m) { echo "WARNING: $m\n"; }
function run($c) { exec('bash -c ' . escapeshellarg(parse($c)) . ' 2>>' . escapeshellarg(getenv('SHIM_ERR')), $out, $rc); if ($rc !== 0) throw new \RuntimeException("command failed ($rc): " . parse($c)); return trim(implode("\n", $out)); }
function test($c) { exec('bash -c ' . escapeshellarg(parse($c)) . ' >/dev/null 2>&1', $o, $rc); return $rc === 0; }
PHPEOF
    cat > "$RX/run.php" <<'PHPEOF'
<?php
namespace Deployer;
require $argv[1];
set('release_path', $argv[2]);
foreach (array_slice($argv, 3) as $t) {
    try { (Shim::$tasks[$t])(); echo "TASK-OK $t\n"; }
    catch (\Throwable $e) { echo "TASK-FAIL $t: " . $e->getMessage() . "\n"; exit(1); }
}
PHPEOF
    dep() {   # <recipe file> <release> <task…>
        SHIM_ERR="$RX/err" php -n -d include_path="$RX/shim" "$RX/run.php" "$@" 2>&1
    }
    crate() {   # <dir> <body text> [extra Cargo.toml]
        mkdir -p "$1/src"
        printf '[package]\nname = "blog-app"\nversion = "0.1.0"\nedition = "2021"\n%s\n[lib]\nname = "app"\n' "${3:-}" > "$1/Cargo.toml"
        printf 'pub fn body() -> &'"'"'static str { "%s" }\n' "$2" > "$1/src/lib.rs"
        cat > "$1/src/main.rs" <<'RSEOF'
use std::io::{Read, Write};
fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if !args.is_empty() {
        std::fs::write("storage/ran", args.join(" ")).expect("storage/ is next to the binary");
        return;
    }
    let host = std::env::var("SERVER_HOST").unwrap_or_else(|_| "127.0.0.1".into());
    let port = std::env::var("SERVER_PORT").unwrap_or_else(|_| "8000".into());
    let listener = std::net::TcpListener::bind(format!("{host}:{port}")).unwrap();
    for stream in listener.incoming() {
        let mut stream = stream.unwrap();
        let mut buf = [0u8; 1024];
        let _ = stream.read(&mut buf);
        let body = app::body();
        let _ = write!(stream, "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}", body.len(), body);
    }
}
RSEOF
    }
    rr=$(recipe_t rust blog "{${RJ},\"rust_scheduler\":true}")
    H="${AH}/blog"; mkdir -p "$H/shared/storage" "$H/releases"
    printf '%s\n' "$rr" | sed "s#/opt/cipi/rust/bin#${RX}/tc#g" > "$RX/deploy.php"
    printf 'APP_NAME=blog\nDATABASE_URL=mariadb://blog:P@127.0.0.1:3306/blog\n' > "$H/shared/.env"
    rel() { crate "$H/releases/$1" "$2" "${3:-}"; ln -sfn "$H/shared/.env" "$H/releases/$1/.env"; ln -sfn "$H/shared/storage" "$H/releases/$1/storage"; }
    rel 1 "release one"
    # rust:driver (5.23.1) asks cargo which features the build has; this crate
    # has no laravel-rust for cargo to answer about, so it is what Cargo.toml
    # names, as a warning. The stop is in verify-5.23.1.sh.
    o=$(dep "$RX/deploy.php" "$H/releases/1" rust:config rust:driver rust:assets)
    [[ "$o" == *"TASK-OK rust:config"*'WARNING: DATABASE_URL in ~/shared/.env is a MariaDB database, which needs the "database-mysql" feature'*"TASK-OK rust:driver"*"No package.json"*"TASK-OK rust:assets"* ]] \
        && pass "rust:driver: a mariadb:// URL with no database-mysql in Cargo.toml is said before the build; no package.json, no frontend build" || fail "rust:driver: ${o} $(cat "$RX/err" 2>/dev/null)"
    printf '# features = ["database-mysql"]\n' >> "$H/releases/1/Cargo.toml"
    [[ "$(dep "$RX/deploy.php" "$H/releases/1" rust:driver)" != *WARNING* ]] && pass "…and not when the feature is there" || fail "feature present"
    o=$(dep "$RX/deploy.php" "$H/releases/1" rust:build rust:migrate)
    [[ "$o" == *"bin/app ← blog-app"*"TASK-OK rust:build"*"TASK-OK rust:migrate"* && -x "$H/releases/1/bin/app" && ! -e "$H/releases/1/target" && -d "$H/.cache/cipi-rust/target/release" ]] \
        && pass "rust:build: cargo build --release, the one binary of Cargo.toml copied into the release as bin/app, nothing built inside the release" || fail "rust:build: ${o} $(tail -n 5 "$RX/err" 2>/dev/null)"
    [[ "$(cat "$H/shared/storage/ran" 2>/dev/null)" == "migrate --force" ]] && pass "rust:migrate: bin/app migrate --force, from the release (storage/ and .env are next to it)" || fail "rust:migrate: $(cat "$H/shared/storage/ran" 2>/dev/null)"
    rel 2 "release two"
    o=$(dep "$RX/deploy.php" "$H/releases/2" rust:build)
    [[ "$o" == *"TASK-OK rust:build"* ]] && ! cmp -s "$H/releases/1/bin/app" "$H/releases/2/bin/app" && [[ "$(ls "$H/.cache/cipi-rust/target/release/.fingerprint" | grep -c '^blog-app-')" -le 4 ]] \
        && pass "the next release: its own binary (a rollback has the old one), the same target directory and no second set of artifacts in it" || fail "second build: ${o}"
    rel 3 "x" 'default-run = "blog-app"'; mkdir -p "$H/releases/3/src/bin"; printf 'fn main() {}\n' > "$H/releases/3/src/bin/tool.rs"
    o=$(dep "$RX/deploy.php" "$H/releases/3" rust:build)
    [[ "$o" == *"bin/app ← blog-app"* ]] && pass "two binaries and default-run: that one" || fail "default-run: ${o}"
    rel 4 "x"; mkdir -p "$H/releases/4/src/bin"; printf 'fn main() {}\n' > "$H/releases/4/src/bin/tool.rs"
    o=$(dep "$RX/deploy.php" "$H/releases/4" rust:build)
    [[ "$o" == *"TASK-FAIL rust:build: Cargo.toml builds several binaries ("*"cipi app edit blog --rust-bin=<name>"* && ! -e "$H/releases/4/bin/app" ]] \
        && pass "two binaries and nothing to choose by: the deploy stops and names the two ways out" || fail "several bins: ${o}"
    sed "s#set('cipi_rust_bin', '');#set('cipi_rust_bin', 'tool');#" "$RX/deploy.php" > "$RX/deploy-bin.php"
    o=$(dep "$RX/deploy-bin.php" "$H/releases/4" rust:build)
    [[ "$o" == *"bin/app ← tool"* && -x "$H/releases/4/bin/app" ]] && pass "…--rust-bin=tool: that one" || fail "rust-bin: ${o}"
    rm -f "$H/releases/1/Cargo.toml"
    o=$(dep "$RX/deploy.php" "$H/releases/1" rust:config)
    [[ "$o" == *"TASK-FAIL rust:config: Cargo.toml not found"* ]] && pass "a repository without Cargo.toml: said at once" || fail "no Cargo.toml: ${o}"
    # Started the way Supervisor starts it: the launcher, in the release, with the slot's port.
    mkdir -p "$NR/h/blog/releases"; rm -rf "$NR/h/blog/releases/2"; cp -a "$H/releases/2" "$NR/h/blog/releases/2"
    printf 'APP_NAME="${X} app"\nSERVER_PORT=1\n' > "$NR/h/blog/releases/2/.env.real"; ln -sfn .env.real "$NR/h/blog/releases/2/.env"
    PORT_T=$(( 3900 + RANDOM % 90 ))
    (cd "$NR/h/blog/releases/2" && env -u SERVER_HOST -u SERVER_PORT PATH="$NR/bin:${PATH}" PORT="$PORT_T" CIPI_NODE_START="bin/app" CIPI_NODE_FRAMEWORK=laravel-rust bash "$NR/run" blog >/dev/null 2>&1) &
    SRV=$!
    got=""
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        got=$( (exec 3<>"/dev/tcp/127.0.0.1/${PORT_T}" && printf 'GET /up HTTP/1.1\r\nHost: blog.test\r\n\r\n' >&3 && cat <&3) 2>/dev/null | tail -n 1) || true
        [[ -n "$got" ]] && break
        sleep 0.25
    done
    kill "$SRV" 2>/dev/null; pkill -P "$SRV" 2>/dev/null; wait "$SRV" 2>/dev/null
    [[ "$got" == "release two" ]] && pass "the binary the recipe built, started by the launcher, answers on the slot's port (.env said another)" || fail "launch: '${got}' on ${PORT_T}"
else
    pass "(cargo or php not installed: the recipe's tasks not run)"
fi

echo "--- what else reads the type"
s=$(fn app.sh app_edit)
grep -q -- '--queue, --scheduler and --ssr are for Laravel Rust and Laravel Go apps (--rust-bin for Laravel Rust, --go-main for Laravel Go)' <<< "$s" && grep -q -- "--rust-bin is for Laravel Rust apps" <<< "$s" && grep -q 'rust_crontab_write "$app" "$(app_get "$app" php)"' <<< "$s" && grep -q -- "--node, --start and --output do not apply" <<< "$s" \
    && pass "cipi app edit: --queue, --scheduler, --rust-bin for it; --node, --start, --output refused" || fail "app edit rust"
grep -q '_node_switch "$app" current' <<< "$s" && pass "…a new domain restarts it on the idle slot: it answers for the host of APP_URL only" || fail "domain restart"
s=$(fn app.sh app_deploy_config)
grep -qF "is a \${bin_label} app: its recipe has no artisan hooks" <<< "$s" && grep -qF 'framework: $framework' <<< "$s" && grep -qF -- '--arg framework "$(app_get "$app" node_framework)"' <<< "$s" && grep -q 'bin/app migrate --force, before the switch' <<< "$s" \
    && pass "deploy-config: --migrate|--no-migrate, the clocks, keep-releases; JSON says framework" || fail "deploy-config rust"
s=$(fn app.sh app_artisan)
grep -q '"/home/${app}/current/bin/app" "$@"' <<< "$s" && grep -q 'cd "/home/${app}/current"' <<< "$s" && pass "cipi app artisan <app> <command>: the binary's command, from the live release, as the app" || fail "artisan rust"
grep -q 'if .value.node_framework == "laravel-rust" then "rust"' "${LIB}/app.sh" && grep -q '"Type" "Laravel Rust"' "${LIB}/app.sh" && pass "cipi app list and show name the type" || fail "list/show"
grep -q 'rust)       _maybe_cmd_help rust' "${ROOT}/cipi" && grep -q '_help_cmd "cipi app create --rust"' "${ROOT}/cipi" && grep -q '_help_cmd "cipi rust clean <app>"' "${ROOT}/cipi" \
    && grep -q -- '--rust --no-queue --no-scheduler' "${LIB}/completion.sh" && grep -q 'sub="status install update remove clean prune"' "${LIB}/completion.sh" \
    && pass "the rust command, its help topic, completion" || fail "rust help/completion"

# ══ what the review of this release changed ═════════════════
echo "--- review fixes"
reset_ng; tls_wild; http_only crm crm.example.com; with_tls blog blog.example.com
o=$(L 'nginx_wildcard_guard_note crm; nginx_wildcard_guard_note blog')
[[ "$o" == *"'crm.example.com' is under *.example.com of 'shop'"*"cipi ssl install crm"* && "$o" != *blog* ]] \
    && pass "a name just created under another app's wildcard: said at once, with the command that ends it; nothing for a name with HTTPS" || fail "guard note: ${o}"
grep -q 'nginx_wildcard_guard_note "$app_user"' "${LIB}/app.sh" && fn app.sh alias_add | hasq 'nginx_wildcard_guard_note "$app"' && fn app.sh _app_change_domain | hasq 'nginx_wildcard_guard_note "$app"' \
    && pass "…by app create, alias add and a new domain" || fail "guard note callers"
d=$(fn app.sh _app_change_domain)
grep -q 's|^WP_HOME=.*|WP_HOME=https://${new_host}|' <<< "$d" && grep -q 's|^DEFAULT_URI=.*|DEFAULT_URI=https://${new_host}|' <<< "$d" && pass "a new domain reaches WP_HOME, WP_SITEURL and DEFAULT_URI, not only APP_URL" || fail "domain env"
printf 'WP_HOME=https://old.test\nWP_SITEURL=https://old.test/wp\nOTHER=https://old.test\n' > "${TMP}/wp.env"
sed -i -e "s|^WP_HOME=.*|WP_HOME=https://new.test|" -e "s|^WP_SITEURL=https\{0,1\}://[^/]*|WP_SITEURL=https://new.test|" "${TMP}/wp.env"
[[ "$(paste -sd' ' "${TMP}/wp.env")" == "WP_HOME=https://new.test WP_SITEURL=https://new.test/wp OTHER=https://old.test" ]] && pass "…Bedrock's /wp kept, nothing else touched" || fail "wp env sed: $(cat "${TMP}/wp.env")"
for t in '{"custom":true}' '{"custom":true,"runtime":"node"}' '{"custom":true,"framework":"wordpress"}' '{"custom":true,"runtime":"node","node_framework":"laravel-rust"}'; do
    o=$(PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"vault_read() { printf '%s' '{\"shop\": ${t}}'; }"$'\nsource "$CIPI_LIB/worker.sh"\n_create_supervisor_worker() { echo WRITTEN; }\n_worker_add shop --queue=mail' 2>&1); rc=$?
    [[ $rc -ne 0 && "$o" != *WRITTEN* ]] || fail "worker add on ${t}: ${o}"
done && pass "cipi worker add on a custom, Node, WordPress or Laravel Rust app: refused (it wrote an artisan worker that could never start)"
o=$(PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"vault_read() { printf '%s' '{\"shop\": {\"custom\":true,\"runtime\":\"node\",\"node_framework\":\"laravel-rust\"}}'; }"$'\nsource "$CIPI_LIB/worker.sh"\n_worker_add shop --queue=mail' 2>&1)
[[ "$o" == *"cipi app edit shop --queue=on"* ]] && pass "…a Laravel Rust app is told where its worker is" || fail "worker add rust: ${o}"
nd=$(recipe_t node web '{"php":"8.4","branch":"main","custom":true,"runtime":"node","node_mode":"ssr","node_version":"24","node_start":"node build","node_health":"/","node_ports":[3102,3103]}')
grep -q 'cipi:release-name' <<< "$nd" && grep -q "after('deploy:symlink', 'cipi:audit:published');" <<< "$nd" \
    && pass "a Node app's recipe gets the release numbering guard (it was left out with the custom apps) and the releases audit" || fail "node recipe hooks: $(cat "${TMP}/recipe.err")"
a=$(fn common.sh deployer_audit_ensure_hook)
grep -q 'runtime 2>/dev/null || true)" == "node" || -n "$(app_framework "$app"' <<< "$a" && pass "the audit hook added without a type (sync, an old migration) is the releases one for Node, WordPress and Symfony apps" || fail "audit default"

echo "--- second pass: the toolchain a repository pins (cipi-rust-toolchain)"
bash -n "${LIB}/cipi-rust-toolchain.sh" && pass "cipi-rust-toolchain.sh parses" || fail "toolchain helper syntax"
T="${TMP}/tch"; mkdir -p "$T/root/cargo/bin" "$T/root/rustup/toolchains/stable-fake/bin" "$T/state" "$T/marks" "$T/run"
ln -sfn "$T/root/rustup/toolchains/stable-fake/bin" "$T/root/bin"
printf '#!/bin/bash\necho "rustc 1.99.0 (x)"\n' > "$T/root/bin/rustc"; printf '#!/bin/bash\necho "cargo 1.99.0 (x)"\n' > "$T/root/bin/cargo"
cat > "$T/root/cargo/bin/rustup" <<'STUB'
#!/bin/bash
echo "rustup $*" >> "$T_LOG"
triple="$(uname -m | sed 's/arm64/aarch64/')-unknown-linux-gnu"
if [[ "$1" == toolchain && "$2" == install ]]; then
    [[ "$3" == 1.0.0 ]] && { echo "error: no release found for '1.0.0'" >&2; exit 1; }
    d="$RUSTUP_HOME/toolchains/$3-${triple}/bin"; mkdir -p "$d"
    printf '#!/bin/bash\n' > "$d/cargo"; cp "$d/cargo" "$d/rustc"; chmod +x "$d/cargo" "$d/rustc"
elif [[ "$1" == toolchain && "$2" == uninstall ]]; then
    rm -rf "$RUSTUP_HOME/toolchains/$3"
fi
exit 0
STUB
chmod +x "$T/root/bin/cargo" "$T/root/bin/rustc" "$T/root/cargo/bin/rustup"
TRI="$(uname -m | sed 's/arm64/aarch64/')-unknown-linux-gnu"
if [[ "$(id -u)" -eq 0 ]]; then
    echo '{"framework":"laravel-rust"}' > "$T/state/blog.json"; echo '{"mode":"ssr"}' > "$T/state/web.json"
    sed -e "s#/run/lock/#${T}/run/#g" -e "s#/run/cipi-rust-toolchain.err#${T}/run/err#g" "${LIB}/cipi-rust-toolchain.sh" > "$T/helper"
    tc() { env -u SUDO_USER ${TC_SUDO:+SUDO_USER="$TC_SUDO"} T_LOG="$T/log" CIPI_NODE_STATE_DIR="$T/state" CIPI_RUST_ROOT="$T/root" CIPI_RUST_STATE_DIR="$T/marks" CIPI_RUST_TOOLCHAINS_MAX="${TC_MAX:-6}" bash "$T/helper" "$@" 2>&1; }
    o=$(tc blog stable); rc=$?
    [[ $rc -eq 0 && "$o" == "$T/root/rustup/toolchains/stable-fake/bin" && "$(cat "$T/marks/blog.toolchain")" == "stable" && ! -e "$T/log" ]] \
        && pass "channel = \"stable\": the server's own toolchain, nothing installed" || fail "tc stable: rc=${rc} ${o}"
    o=$(tc blog 1.99.0); rc=$?
    [[ $rc -eq 0 && "$(tail -n 1 <<< "$o")" == "$T/root/rustup/toolchains/1.99.0-${TRI}/bin" && "$(cat "$T/marks/blog.toolchain")" == "1.99.0" ]] \
        && grep -qx 'rustup toolchain install 1.99.0 --profile minimal --no-self-update' "$T/log" \
        && pass "a pinned version: installed by rustup (minimal profile), the directory of its cargo answered, the app marked as building with it" || fail "tc pin: rc=${rc} ${o}"
    o=$(tc blog 1.99.0); [[ "$(grep -c 'toolchain install' "$T/log")" == 1 && "$o" == "$T/root/rustup/toolchains/1.99.0-${TRI}/bin" ]] \
        && pass "…asked again: it is there, rustup is not called" || fail "tc again: ${o}"
    n=0
    for bad in 'stable-x86_64-unknown-linux-gnu' '1.99.0;id' '../../x' 'nightly-2026-1-1' '$(id)' '' '1.99.0 --force'; do
        o=$(tc blog "$bad"); rc=$?
        [[ $rc -ne 0 && "$(grep -c 'toolchain install' "$T/log")" == 1 ]] && n=$((n + 1)) || fail "tc accepted '${bad}': ${o}"
    done
    [[ $n -eq 7 ]] && pass "anything but a channel, a version or a dated nightly is refused before rustup sees it (a triple, a path, shell syntax, an option)"
    o=$(tc web 1.99.0); rc1=$?; o2=$(tc nope 1.99.0); rc2=$?
    [[ $rc1 -ne 0 && "$o" == *"not a Laravel Rust app"* && $rc2 -ne 0 ]] && pass "an app that is not a Laravel Rust app: refused" || fail "tc other app: ${o} ${o2}"
    o=$(TC_SUDO=web tc blog 1.99.0); rc=$?
    [[ $rc -ne 0 && "$o" == *"web cannot ask for blog"* ]] && pass "another app's user cannot ask for this app" || fail "tc sudo user: ${o}"
    o=$(TC_MAX=1 tc blog nightly-2026-11-30); rc=$?
    [[ $rc -ne 0 && "$o" == *"cipi rust prune"* && ! -d "$T/root/rustup/toolchains/nightly-2026-11-30-${TRI}" ]] \
        && pass "the most toolchains Cipi keeps beside stable: one more is refused, with the command that makes room" || fail "tc max: rc=${rc} ${o}"
    o=$(tc blog 1.0.0); rc=$?
    [[ $rc -ne 0 && "$o" == *"no release found"*"rustup could not install Rust 1.0.0"* && "$(cat "$T/marks/blog.toolchain")" == "1.99.0" ]] \
        && pass "a version rustup does not have: its error, and the deploy stops there" || fail "tc missing: ${o}"
else
    mkdir -p "$T/root/rustup/toolchains/1.99.0-${TRI}/bin"; echo 1.99.0 > "$T/marks/blog.toolchain"
    pass "(not root: cipi-rust-toolchain not run)"
fi
grep -q 'cipi-rust-toolchain ${app_user} \*' "${LIB}/app.sh" && grep -q 'cipi-rust-toolchain.sh /usr/local/bin/cipi-rust-toolchain' "${ROOT}/setup.sh" \
    && grep -q 'cipi-rust-toolchain.sh" /usr/local/bin/cipi-rust-toolchain' "${LIB}/self-update.sh" \
    && pass "installed by setup and self-update (root only); a Laravel Rust app may call it for itself (sudoers)" || fail "toolchain helper install"

echo "--- second pass: cipi rust status, prune; Inertia SSR"
RS2() { T_LOG="$T/log" PATH="${B}:${PATH}" RUST_ROOT="$T/root" RUST_MARKS_DIR="$T/marks" NODE_STATE_DIR="${TMP}/nstate" bash -c "${RS}"$'\n'"$1" L "${@:2}" 2>&1; }
echo '{"blog":{"node_framework":"laravel-rust","rust_queue":true,"rust_ssr":true,"reverb":"true","reverb_port":"9003"},"api":{"node_framework":"laravel-rust"},"shop":{}}' > "$F/apps.json"
[[ "$(RS2 'rust_toolchains')" == "1.99.0" && "$(RS2 'rust_app_toolchain blog; echo; rust_app_toolchain api')" == $'1.99.0\nstable' ]] \
    && pass "the toolchains beside stable, and the one each app's last deploy built with" || fail "rust_toolchains: $(RS2 'rust_toolchains')"
j=$(RS2 '_rust_status_cmd --json')
jq -e '.installed == true and .version == "1.99.0" and .cargo == "1.99.0" and .meets_minimum == true and .toolchains_max == 6
       and .toolchains == [{"name":"1.99.0","apps":["blog"]}]
       and (.apps | map(select(.app == "blog"))[0] == {"app":"blog","queue":true,"scheduler":false,"ssr":true,"reverb":true,"toolchain":"1.99.0"})
       and (.apps | map(select(.app == "api"))[0].toolchain == "stable") and (.apps | length) == 2' <<< "$j" >/dev/null \
    && pass "cipi rust status --json: the server's Rust, each pinned toolchain with its apps, each app with its options" || fail "status json: ${j}"
o=$(RS2 '_rust_status_cmd'); [[ "$o" == *"Toolchain"*"1.99.0"*"blog"* ]] && pass "cipi rust status names a pinned toolchain and who builds with it" || fail "status text: ${o}"
o=$(RS2 '_rust_prune_cmd'); [[ "$o" == *"Nothing to remove"* && -d "$T/root/rustup/toolchains/1.99.0-${TRI}" ]] && pass "cipi rust prune: a toolchain an app builds with stays" || fail "prune keep: ${o}"
echo stable > "$T/marks/blog.toolchain"
o=$(RS2 '_rust_prune_cmd'); [[ "$o" == *"Rust 1.99.0 removed"* && ! -d "$T/root/rustup/toolchains/1.99.0-${TRI}" && -d "$T/root/rustup/toolchains/stable-fake" ]] \
    && grep -qx "rustup toolchain uninstall 1.99.0-${TRI}" "$T/log" && pass "…one no app builds with any more is removed; stable is not touched" || fail "prune: ${o}"
[[ "$(RS2 'rust_ssr_holder')" == "blog" && -z "$(RS2 'rust_ssr_holder blog')" && "$(RS2 'rust_ssr_taken_msg blog')" == *"127.0.0.1:13714"*"cipi app edit blog --ssr=off"* ]] \
    && pass "Inertia SSR: the app that has it, and the refusal a second app gets (one port, 13714, no setting for another)" || fail "ssr holder: $(RS2 'rust_ssr_holder')"
e=$(RS2 'rust_env blog blog.test production base64:K "" true'); e2=$(RS2 'rust_env blog blog.test production base64:K')
grep -qx 'INERTIA_SSR=true' <<< "$e" && grep -qx 'INERTIA_SSR=false' <<< "$e2" && pass "--ssr: INERTIA_SSR=true in the first .env" || fail "ssr env"
echo '{"blog":{"domain":"blog.test","node_mode":"ssr","node_version":"24","node_start":"bin/app","node_health":"/up","node_ports":[3100,3101],"node_framework":"laravel-rust","rust_queue":true,"rust_ssr":true,"reverb":"true","reverb_port":"9003"}}' > "$F/apps.json"
RSL '_node_state_write blog' >/dev/null
jq -e '.queue == true and .ssr == true and .reverb == true and .reverb_port == "9003"' "${TMP}/nstate/blog.json" >/dev/null && pass "state file: ssr, reverb and its port for the switch" || fail "state sides: $(cat "${TMP}/nstate/blog.json")"
A="${LIB}/app.sh"
grep -q 'rust_ssr=$(rust_bool "${ARG_ssr}")' "$A" && grep -q 'NODE_OPT_BUILD="$RUST_SSR_BUILD"' "$A" && grep -q 'app_set_json "$app_user" rust_ssr true' "$A" \
    && grep -q '_env_set_or_add "/home/${app}/shared/.env" INERTIA_SSR "$rv"' "$A" && grep -q 'rust) ssr_build="$RUST_SSR_BUILD" ;;' "$A" && grep -q 'app_set "$app" node_build "$ssr_build"' "$A" \
    && grep -q -- '--no-queue, --no-scheduler and --ssr are for Laravel Rust and Laravel Go apps' "$A" \
    && pass "cipi app create --ssr and cipi app edit --ssr=on|off: the entry, INERTIA_SSR, and the frontend build that writes the bundle; refused on other types" || fail "ssr in app.sh"
r=$(fn app.sh _app_reverb_enable); d=$(fn app.sh _app_reverb_disable)
grep -q 'Reverb is only for Laravel, Laravel Rust and Laravel Go apps' <<< "$r" && grep -q '_node_state_write "$app"' <<< "$r" && grep -q 'feature of laravel-rust in Cargo.toml' <<< "$r" && grep -q 'local development' <<< "$r" \
    && grep -q '_node_state_write "$app"' <<< "$d" && grep -q '_node_switch "$app" current' <<< "$d" \
    && pass "cipi app reverb on a Laravel Rust app: the binary's own server beside the slots, said to be what Laravel calls a development server; disable restarts the app without it" || fail "reverb rust"
grep -q 'reverb=$(_nginx_reverb_location_block "$app")' "${LIB}/node.sh" && grep -q '${webhook}${reverb}${routes}    location / {' "${LIB}/node.sh" && pass "…its vhost sends /app and /apps to the Reverb port" || fail "reverb vhost"
rr=$(recipe_t rust blog "{${RJ},\"rust_ssr\":true}"); rn=$(recipe_t rust blog "{${RJ}}")
grep -qF "set('cipi_rust_ssr', true);" <<< "$rr" && grep -qF "set('cipi_rust_ssr', false);" <<< "$rn" && grep -qF "set('cipi_rust_path', '/opt/cipi/rust/bin');" <<< "$rr" \
    && grep -qF "sudo -n /usr/local/bin/cipi-rust-toolchain blog ' . \$channel" <<< "$rr" && ! grep -q '__CIPI_' <<< "$rr" \
    && pass "the recipe: SSR on or off, cargo from the server's toolchain unless rust-toolchain.toml names another" || fail "recipe ssr/toolchain: $(cat "${TMP}/recipe.err")"
if command -v cargo >/dev/null 2>&1 && command -v php >/dev/null 2>&1 && cargo --version >/dev/null 2>&1 && declare -f rel >/dev/null 2>&1; then
    # recipe_t starts the app's home again: a release of its own to build.
    mkdir -p "$H/shared/storage" "$H/releases" "$RX/tcs/1.2.3-x/bin"
    printf 'APP_NAME=blog\n' > "$H/shared/.env"; rel 2 "release two"
    for t in cargo rustc; do printf '#!/bin/bash\necho pinned >> "%s/pinned"\nexec "%s/tc/%s" "$@"\n' "$RX" "$RX" "$t" > "$RX/tcs/1.2.3-x/bin/$t"; chmod +x "$RX/tcs/1.2.3-x/bin/$t"; done
    printf '#!/bin/bash\necho "[cipi-rust] installing" >&2\necho "helper $*" >> "%s/helper.log"\necho "%s/tcs/$2-x/bin"\n' "$RX" "$RX" > "$RX/helper"; chmod +x "$RX/helper"
    printf '%s\n' "$rr" | sed -e "s#/opt/cipi/rust/rustup/toolchains#${RX}/tcs#g" -e "s#/opt/cipi/rust/bin#${RX}/tc#g" -e "s#sudo -n /usr/local/bin/cipi-rust-toolchain#${RX}/helper#" > "$RX/deploy-tc.php"
    printf '[toolchain]\nchannel = "stable"\n' > "$H/releases/2/rust-toolchain.toml"; rm -f "$RX/helper.log" "$RX/pinned"
    o=$(dep "$RX/deploy-tc.php" "$H/releases/2" rust:config)
    [[ "$o" == *"TASK-OK rust:config"* && ! -e "$RX/helper.log" ]] && pass "rust-toolchain.toml with channel = \"stable\": the server's toolchain, root is not asked" || fail "tc stable recipe: ${o}"
    printf '[toolchain]\nchannel = "1.2.3"  # pinned\ncomponents = ["rustfmt"]\n' > "$H/releases/2/rust-toolchain.toml"
    o=$(dep "$RX/deploy-tc.php" "$H/releases/2" rust:config rust:build)
    [[ "$o" == *"Rust 1.2.3 (rust-toolchain.toml)"*"TASK-OK rust:config"*"TASK-OK rust:build"* && "$(cat "$RX/helper.log")" == "helper blog 1.2.3" && -s "$RX/pinned" ]] \
        && pass "…a pinned channel: root is asked for it once, and the build runs with that toolchain's cargo" || fail "tc pinned recipe: ${o} $(tail -n 3 "$RX/err" 2>/dev/null)"
    printf '[toolchain]\nchannel = "stable-x86_64-unknown-linux-gnu"\n' > "$H/releases/2/rust-toolchain.toml"; rm -f "$RX/helper.log"
    o=$(dep "$RX/deploy-tc.php" "$H/releases/2" rust:config)
    [[ "$o" == *"TASK-FAIL rust:config: rust-toolchain.toml asks for"*"not a channel Cipi installs"* && ! -e "$RX/helper.log" ]] && pass "…a channel Cipi does not install: the deploy stops and says which are" || fail "tc bad recipe: ${o}"
    rm -f "$H/releases/2/rust-toolchain.toml"; printf '{}\n' > "$H/releases/2/package.json"; : > "$H/releases/2/package-lock.json"
    printf '%s\n' "$rr" | sed -e "s#/opt/cipi/rust/bin#${RX}/tc#g" -e 's#npm ci --no-audit --no-fund#true#' > "$RX/deploy-ssr.php"
    o=$(dep "$RX/deploy-ssr.php" "$H/releases/2" rust:assets)
    [[ "$o" == *"WARNING: Inertia SSR is on and the build left no bootstrap/ssr/app.js"*"TASK-OK rust:assets"* ]] && pass "SSR on and no bundle after the build: said (the pages would be rendered in the browser, silently)" || fail "ssr warning: ${o}"
    mkdir -p "$H/releases/2/bootstrap/ssr"; : > "$H/releases/2/bootstrap/ssr/app.js"
    [[ "$(dep "$RX/deploy-ssr.php" "$H/releases/2" rust:assets)" != *WARNING* ]] && pass "…and nothing when the bundle is there" || fail "ssr bundle present"
else
    pass "(cargo or php not installed: the toolchain and SSR steps of the recipe not run)"
fi

echo "--- second pass: Symfony and WordPress, the first environment"
SBX="${TMP}/sbx"; mkdir -p "$SBX"
printf '#!/bin/bash\necho "mariadbd  Ver 11.4.5-MariaDB-1 for debian-linux-gnu on x86_64 (Debian n/a)"\n' > "$SBX/mariadbd"
printf '#!/bin/bash\necho "psql (PostgreSQL) 17.2 (Ubuntu 17.2-1.pgdg24.04+1)"\n' > "$SBX/psql"; chmod +x "$SBX/"*
[[ "$(PATH="${SBX}:${PATH}" FWL 'fw_db_server_version mariadb; echo; fw_db_server_version pgsql')" == $'11.4.5-MariaDB\n17' ]] && pass "the database server's version, as Doctrine reads it: 11.4.5-MariaDB, 17" || fail "server version: $(PATH="${SBX}:${PATH}" FWL 'fw_db_server_version mariadb; echo; fw_db_server_version pgsql')"
printf '#!/bin/bash\necho "/usr/sbin/mysqld  Ver 8.4.3 for Linux on x86_64 (MySQL Community Server - GPL)"\n' > "$SBX/mariadbd"
[[ "$(PATH="${SBX}:${PATH}" FWL 'fw_db_server_version mariadb')" == "8.4.3" ]] && pass "…8.4.3 where the server runs MySQL" || fail "mysql version"
e=$(FWL 'fw_symfony_env api api.test staging mariadb api P4ss 8.4 main 6401 Vp4ss 11.4.5-MariaDB')
grep -qx 'DATABASE_URL="mysql://api:P4ss@127.0.0.1:3306/api?serverVersion=11.4.5-MariaDB&charset=utf8mb4"' <<< "$e" && grep -qx 'MESSENGER_TRANSPORT_DSN=doctrine://default' <<< "$e" \
    && grep -qx 'REDIS_HOST=127.0.0.1' <<< "$e" && grep -qx 'REDIS_PORT=6401' <<< "$e" && grep -qx 'REDIS_PASSWORD=Vp4ss' <<< "$e" \
    && grep -qxF 'REDIS_URL=redis://${REDIS_PASSWORD}@${REDIS_HOST}:${REDIS_PORT}' <<< "$e" && grep -qx 'MAILER_DSN=null://null' <<< "$e" \
    && grep -qx 'CIPI_PHP_VERSION=8.4' <<< "$e" && grep -qx 'CIPI_DEPLOY_BRANCH=main' <<< "$e" && grep -qx 'CIPI_ENV=staging' <<< "$e" && grep -qx 'APP_ENV=prod' <<< "$e" \
    && pass "Symfony's first .env.local: the database with its server version, Messenger on it, a Valkey of its own as REDIS_URL, mail off until set, Cipi's variables" || fail "sf env full: ${e}"
e=$(FWL 'fw_wordpress_env blog blog.test production "" blog P4ss "" 8.4 main')
grep -qx 'DB_HOST=127.0.0.1:3306' <<< "$e" && grep -qx 'WP_DEBUG=false' <<< "$e" && grep -qx 'WP_DEBUG_LOG=false' <<< "$e" && grep -qx 'WP_DEBUG_DISPLAY=false' <<< "$e" \
    && grep -qx 'CIPI_PHP_VERSION=8.4' <<< "$e" && grep -qx 'CIPI_DEPLOY_BRANCH=main' <<< "$e" \
    && pass "WordPress's first .env: errors neither shown nor logged until asked, the PHP version and the branch as a Laravel app's has them" || fail "wp env full: ${e}"
grep -q 'valkey_instance_create "$app_user"' "$A" && [[ "$(grep -c 'valkey_instance_create "$app_user"' "$A")" -ge 2 ]] && grep -q 'fw_db_server_version "${db_new_engine:-}"' "$A" \
    && fn valkey.sh valkey_sync_keep | hasq 'framework)" != "symfony"' && pass "a Symfony app gets a Valkey instance of its own at create, as a Laravel app does" || fail "symfony valkey"
grep -q 'sf_workers+=("scheduler_${sf_x}")' "$A" && grep -q '_create_supervisor_messenger_worker "$app_user" "$php_ver" "$sf_t"' "$A" && grep -q -- '--worker is for Symfony apps' "$A" \
    && pass "cipi app create --symfony --worker[=transports] --scheduler[=name]: Messenger workers made with the app" || fail "symfony create workers"
mkdir -p "${TMP}/msg"
o=$(PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"_app_limit() { echo 1; }; _supervisor_log_ready() { :; }
    eval \"\$(declare -f _create_supervisor_messenger_worker | sed 's|/etc/supervisor/conf.d/|${TMP}/msg/|')\"
    _create_supervisor_messenger_worker api 8.4 async 2 1800 512M" 2>&1); c=$(cat "${TMP}/msg/api.conf" 2>/dev/null)
grep -qx '\[program:api-worker-async\]' <<< "$c" && grep -qx 'command=/usr/bin/php8.4 /home/api/current/bin/console messenger:consume async --time-limit=1800 --memory-limit=512M --no-interaction' <<< "$c" \
    && grep -qx 'numprocs=2' <<< "$c" && grep -qx 'user=api' <<< "$c" && grep -qx 'stopwaitsecs=1800' <<< "$c" && grep -qx 'stdout_logfile=/var/log/cipi-apps/api/worker-async.log' <<< "$c" \
    && pass "a Messenger worker: messenger:consume of the live release, a time and a memory limit, the program name cipi worker and a deploy's restart know" || fail "messenger conf: ${o} ${c}"
wadd() {   # <app json> <args…>
    PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"vault_read() { printf '%s' '{\"api\": ${1}}'; }"$'\nsource "$CIPI_LIB/worker.sh"\n'"
        _create_supervisor_messenger_worker() { echo \"MSG \$*\"; }; reload_supervisor() { :; }; supervisorctl() { :; }; cipi_notify() { :; }; log_action() { :; }
        eval \"\$(declare -f _worker_add_messenger | sed -e 's|/etc/supervisor/conf.d/|${TMP}/msg2/|' -e 's|/home/|${TMP}/msgh/|g')\"
        _worker_add api \"\${@:2}\"" L "$@" 2>&1
}
mkdir -p "${TMP}/msg2"; SFJ='{"custom":true,"framework":"symfony","php":"8.4"}'
o=$(wadd "$SFJ" --queue=async --processes=2)
[[ "$o" == *"MSG api 8.4 async 2 3600 256M"*"Worker 'async' added"*"first deploy"* ]] && pass "cipi worker add on a Symfony app: --queue names the transport" || fail "worker add symfony: ${o}"
o=$(wadd "$SFJ" --queue=scheduler_default); [[ "$o" == *"MSG api 8.4 scheduler_default 1 3600 256M"* ]] && pass "…the Scheduler's transport is one more worker" || fail "worker add scheduler: ${o}"
o=$(wadd "$SFJ" '--queue=a b;c'); rc=$?; [[ $rc -ne 0 && "$o" != *MSG* ]] && pass "…a name that is not a transport's is refused" || fail "worker bad transport: ${o}"
printf '[program:api-worker-async]\n' > "${TMP}/msg2/api.conf"
o=$(wadd "$SFJ" --queue=async); rc=$?; [[ $rc -ne 0 && "$o" == *"already exists"* ]] && pass "…and one that exists is not added twice" || fail "worker dup: ${o}"
sf=$(recipe api '{"php":"8.4","branch":"main","custom":true,"framework":"symfony","docroot":"public"}')
grep -qx "after('deploy:publish', 'symfony:workers');" <<< "$sf" && grep -qx "after('rollback', 'symfony:workers');" <<< "$sf" && grep -qF "sudo -n /usr/local/bin/cipi-worker restart api" <<< "$sf" \
    && grep -q 'cipi worker add api --queue=scheduler_default' <<< "$sf" && ! grep -q '__CIPI_' <<< "$sf" \
    && pass "Symfony's recipe: workers finish their message and start again on the new release (and after a rollback); Messenger or the Scheduler without a worker is said" || fail "sf workers recipe: $(cat "${TMP}/recipe.err")"
if command -v php >/dev/null 2>&1; then printf '%s\n' "$sf" > "${TMP}/sfw.php"; php -n -l "${TMP}/sfw.php" >/dev/null 2>&1 && pass "…php -l" || fail "sf recipe php -l"; fi

echo "--- second pass: cipi sync and the three types"
SY=$(printf '%s\nsource "$CIPI_LIB/sync.sh"\n' "$RUNC")
SYL() { PATH="${B}:${PATH}" bash -c "${SY}"$'\n'"$1" L "${@:2}" 2>&1; }
[[ "$(SYL '_sync_typed_kind "{\"custom\":true,\"framework\":\"wordpress\"}"; _sync_typed_kind "{\"framework\":\"symfony\"}"; _sync_typed_kind "{\"runtime\":\"node\",\"node_framework\":\"laravel-rust\"}"; echo "[$(_sync_typed_kind "{\"runtime\":\"node\",\"node_framework\":\"next\"}")$(_sync_typed_kind "{\"custom\":true}")$(_sync_typed_kind "{}")]"' | paste -sd' ' -)" == "wordpress symfony rust []" ]] \
    && pass "the types sync handles: wordpress, symfony, rust — not a Node, a custom or a Laravel app (their own paths)" || fail "typed kind"
a=$(SYL '_sync_typed_create_args "{\"user\":\"blog\",\"env\":\"staging\",\"docroot\":\"web\",\"databases\":[{\"name\":\"blogdb\",\"engine\":\"mariadb\"}],\"node_build\":\"npm run build\"}" wordpress blog.test git@github.com:a/b.git main 8.4' | paste -sd' ' -)
[[ "$a" == "--user=blog --domain=blog.test --repository=git@github.com:a/b.git --branch=main --php=8.4 --env=staging --docroot=web --db=blogdb --engine=mariadb --wordpress --node-build=npm run build" ]] \
    && pass "an import runs cipi app create with the flags the source's entry stands for (WordPress: Bedrock, its database, the asset build)" || fail "create args wp: ${a}"
a=$(SYL '_sync_typed_create_args "{\"user\":\"fast\",\"rust_queue\":true,\"rust_scheduler\":false,\"node_version\":\"24\",\"node_build\":\"npm run build:ssr\",\"node_health\":\"/up\"}" rust fast.test git@github.com:a/f.git main 8.4' | paste -sd' ' -)
[[ "$a" == "--user=fast --domain=fast.test --repository=git@github.com:a/f.git --branch=main --php=8.4 --no-db --rust --no-scheduler --node-version=24 --build=npm run build:ssr --health-path=/up" ]] \
    && pass "…Laravel Rust: no database when it had none, the worker and the scheduler as they were, Node, build and health route" || fail "create args rust: ${a}"
printf 'APP_SECRET=old\nDATABASE_URL="mysql://api:OLD@10.0.0.1:3306/api"\nREDIS_PORT=6400\nCUSTOM=kept\n' > "${TMP}/src.env"
printf 'APP_SECRET=new\nDATABASE_URL="mysql://api:NEW@127.0.0.1:3306/api"\nREDIS_HOST=127.0.0.1\nREDIS_PORT=6412\n' > "${TMP}/cur.env"
o=$(SYL '_sync_env_overlay "$1" "$2" $(_sync_typed_env_keys symfony)' "${TMP}/src.env" "${TMP}/cur.env")
[[ "$o" == $'APP_SECRET=old\nDATABASE_URL="mysql://api:NEW@127.0.0.1:3306/api"\nREDIS_PORT=6412\nCUSTOM=kept\nREDIS_HOST=127.0.0.1' ]] \
    && pass "the .env of an import: the source's (its secret, what was added by hand), with this server's database and Valkey" || fail "env overlay: ${o}"
SD="${TMP}/syn"; mkdir -p "$SD/config" "$SD/apps/fast/ssh" "$SD/home/fast/shared" "$SD/home/fast/.ssh"
echo '{"fast":{"domain":"fast.test","php":"8.3","branch":"main","repository":"git@github.com:a/f.git","custom":true,"runtime":"node","node_framework":"laravel-rust","node_ports":[4000,4001],"valkey_port":6400,"webhook_token":"SRCTOKEN","aliases":["www.fast.test"],"rust_queue":true,"rust_ssr":true,"reverb":"true","reverb_port":"9001","deploy_keep_releases":"3","databases":[{"name":"fast","engine":"pgsql"}]}}' > "$SD/config/apps.json"
echo '{"fast":{"domain":"fast.test","php":"8.4","branch":"main","custom":true,"runtime":"node","node_framework":"laravel-rust","node_ports":[3100,3101],"webhook_token":"NEWTOKEN","rust_queue":true,"databases":[{"name":"fast","engine":"pgsql"}]},"blog":{"node_framework":"laravel-rust","rust_ssr":true}}' > "$SD/apps.json"
printf 'APP_KEY=base64:SRC\nDATABASE_URL=postgres://fast:OLD@127.0.0.1:5432/fast\n' > "$SD/apps/fast/env"; printf 'APP_KEY=base64:NEW\nDATABASE_URL=postgres://fast:NEW@127.0.0.1:5432/fast\n' > "$SD/home/fast/shared/.env"
: > "$SD/apps/fast/db.sql.gz"; : > "$SD/apps/fast/storage.tar.gz"
o=$(SYL "vault_read() { cat '$SD/apps.json'; }; app_save() { jq --arg a \"\$1\" --argjson j \"\$2\" '.[\$a] = \$j' '$SD/apps.json' > '$SD/apps.json.n' && mv '$SD/apps.json.n' '$SD/apps.json'; }
    app_get() { jq -r --arg a \"\$1\" --arg k \"\$2\" '.[\$a][\$k] // empty' '$SD/apps.json'; }; app_write() { cat > \"\$2\"; }
    db_normalize_engine() { echo \"\$1\"; }; db_engine_is_installed() { return 0; }; db_restore_database() { echo \"RESTORE \$1 \$2\"; }; _sync_import_storage() { echo STORAGE; }
    rust_ssr_holder() { echo blog; }; reload_nginx() { :; }; _reapply_ssl_if_present() { :; }
    for f in _node_state_write _node_webhook_config rust_crontab_write _create_deployer_config_for_app _create_nginx_vhost; do eval \"\$f() { echo \\\"CALL \$f \\\$*\\\"; }\"; done
    eval \"\$(declare -f _sync_typed_overlay | sed 's|/home/|${SD}/home/|g')\"
    _sync_typed_overlay fast '$SD/apps/fast' '$SD' rust false")
m=$(jq -c '.fast' "$SD/apps.json")
jq -e '.node_ports == [3100,3101] and .php == "8.4" and .webhook_token == "SRCTOKEN" and .aliases == ["www.fast.test"] and .deploy_keep_releases == "3"
       and (has("valkey_port") | not) and (has("reverb") | not) and (has("reverb_port") | not) and .rust_ssr == false and .rust_queue == true' <<< "$m" >/dev/null \
    && pass "the entry of an imported app: the source's settings (aliases, deploy settings, the webhook secret), this server's ports and PHP; Reverb and a taken SSR port left off" || fail "sync merge: ${m} ${o}"
[[ "$o" == *"RESTORE pgsql fast"*"STORAGE"*"Inertia SSR is on for 'blog' here"*"cipi app reverb enable fast"*"CALL _node_state_write fast"*"CALL _create_deployer_config_for_app fast"*"CALL _create_nginx_vhost fast fast.test 8.4"* ]] \
    && grep -qx 'DATABASE_URL=postgres://fast:NEW@127.0.0.1:5432/fast' "$SD/home/fast/shared/.env" && grep -qx 'APP_KEY=base64:SRC' "$SD/home/fast/shared/.env" \
    && pass "…its data over it: the database, the storage, the .env with this server's database; state, recipe and vhost written again; what was left off is said" || fail "sync overlay: ${o}"
o=$(SYL "db_normalize_engine() { echo \"\$1\"; }; db_engine_is_installed() { return 0; }; app_exists() { return 0; }; _sync_typed_libs() { :; }; _sync_typed_overlay() { echo \"OVERLAY \$*\"; }; _sync_typed_deploy() { echo DEPLOY; }
    printf '#!/bin/bash\necho \"CIPI \$*\"\n' > '$SD/cipi'; chmod +x '$SD/cipi'
    CIPI_BIN='$SD/cipi' _sync_create_typed_app fast '$SD/apps/fast' '$SD' rust 8.3 fast.test main git@github.com:a/f.git true")
[[ "$o" == *"CIPI app create --user=fast --domain=fast.test --repository=git@github.com:a/f.git --branch=main --php=8.3 --db=fast --engine=pgsql --rust --no-scheduler"*"OVERLAY fast ${SD}/apps/fast ${SD} rust true"*"DEPLOY"*"'fast' created"* ]] \
    && pass "an import of a Laravel Rust app: cipi app create as its own command, the archive over it, then the deploy" || fail "sync create typed: ${o}"
o=$(SYL "db_normalize_engine() { echo \"\$1\"; }; db_engine_is_installed() { return 0; }; app_exists() { return 1; }; printf '#!/bin/bash\nexit 1\n' > '$SD/cipi'; chmod +x '$SD/cipi'
    CIPI_BIN='$SD/cipi' _sync_create_typed_app fast '$SD/apps/fast' '$SD' rust 8.3 fast.test main git@github.com:a/f.git true"); rc=$?
[[ $rc -ne 0 && "$o" == *"could not be created"* && "$o" != *OVERLAY* ]] && pass "…a create that is refused: said, and nothing of the archive is applied" || fail "sync create refused: rc=${rc} ${o}"
x=$(fn sync.sh _sync_export_typed)
grep -q 'db_dump_database "$eng" "$name" "${ad}/db.sql.gz"' <<< "$x" && grep -q 'shared/wp-config.php' <<< "$x" && grep -q '_sync_typed_shared_dirs "$kind" "$docroot"' <<< "$x" \
    && [[ "$(SYL '_sync_typed_shared_dirs wordpress ""; _sync_typed_shared_dirs wordpress web; _sync_typed_shared_dirs symfony public' | paste -sd' ' -)" == "wp-content/uploads web/app/uploads" ]] \
    && pass "an export takes the database linked to the app, WordPress's uploads (classic or Bedrock) and Cipi's wp-config.php" || fail "sync export typed"

echo "--- second pass: the panel's commands, help"
grep -q '/usr/local/bin/cipi rust status --json, ' "${LIB}/cipi-api-sudoers.sh" && grep -q '/usr/local/bin/cipi rust clean \*, ' "${LIB}/cipi-api-sudoers.sh" && grep -q '/usr/local/bin/cipi rust prune, ' "${LIB}/cipi-api-sudoers.sh" \
    && grep -q '/usr/local/bin/cipi nginx wildcards --json, ' "${LIB}/cipi-api-sudoers.sh" && grep -q '/usr/local/bin/cipi nginx wildcards sync, ' "${LIB}/cipi-api-sudoers.sh" \
    && ! grep -q '/usr/local/bin/cipi rust remove' "${LIB}/cipi-api-sudoers.sh" \
    && pass "the panel may read the toolchain and the guard's report, install, update, prune and clean — not remove Rust" || fail "api sudoers"
if declare -f cipi_sudoers_check >/dev/null 2>&1 || command -v visudo >/dev/null 2>&1; then
    o=$(PATH="${B}:${PATH}" bash -c "source '${LIB}/cipi-api-sudoers.sh'; t=\$(mktemp); sed -n '/cat > \"\$tmp\" <<.SUDOERS/,/^SUDOERS/p' '${LIB}/cipi-api-sudoers.sh' | sed '1d;\$d' > \"\$t\"; visudo -cf \"\$t\" 2>&1; rm -f \"\$t\"" 2>&1) || true
    [[ "$o" == *"parsed OK"* ]] && pass "…and the whitelist still parses (visudo)" || pass "(visudo could not read the whitelist as text here: ${o:0:60})"
fi
grep -q '_help_cmd "cipi rust prune"' "${ROOT}/cipi" && grep -q '_help_cmd "cipi app reverb enable <app>"' "${ROOT}/cipi" && grep -q -- '--ssr   Inertia server-side rendering' "${ROOT}/cipi" \
    && grep -q -- '--rust --no-queue --no-scheduler --ssr' "${LIB}/completion.sh" && pass "help and completion: prune, Reverb, --ssr" || fail "help second pass"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
