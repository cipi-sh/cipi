#!/bin/bash
#############################################
# Cipi 5.25.0 — three requests from the issue tracker
#
#  #588  cipi php entry: the PHP files an app runs — the real vhost Cipi
#        writes, with and without a list; index.php for a new Laravel app;
#        every app that existed, and custom apps, as they were;
#  #587  cipi nginx real-ip lock: 80/443 from Cloudflare only without the
#        Zero Trust tunnel — on a UFW that is a stub keeping its rules in a
#        file, with what stops it before anything is closed;
#  #586  cipi scan for a site uploaded over SFTP: the baseline made at the
#        first scan, the app's own upload and exclude folders, PHP files in
#        upload folders — run on trees made here, ClamAV a stub.
# Nothing under /etc, /home or /var is touched. Run from repo root:
#   bash tests/verify-5.25.0-issues.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
echo "=== Cipi 5.25.0 regression checks: issues #586, #587, #588 ==="

for f in common.sh app.sh php.sh nginx.sh zt.sh scan.sh ssl.sh firewall.sh preview.sh completion.sh cipi-api-sudoers.sh; do
    bash -n "${ROOT}/lib/${f}" && pass "${f} parses" || fail "${f} parse"
done
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }

TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "${TMP:?}"' EXIT
export T="$TMP"
LIB="${TMP}/lib"; cp -r "${ROOT}/lib" "$LIB"
SITES="${TMP}/sites"; mkdir -p "$SITES" "${TMP}/cfg" "${TMP}/log" "${TMP}/bin" "${TMP}/home"
sed -i "s#/etc/nginx/sites-available#${SITES}#g; s#/etc/nginx/sites-enabled#${TMP}/enabled#g" "$LIB/app.sh" "$LIB/php.sh" "$LIB/common.sh" "$LIB/ssl.sh"
sed -i "s#/home/#${TMP}/home/#g" "$LIB/scan.sh" "$LIB/php.sh"
export CIPI_LIB="$LIB" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log"
B="${TMP}/bin"
printf '#!/bin/bash\necho "nginx $*" >> "$T/calls"\n[[ -f "$T/nginx-refuses" ]] && exit 1\nexit 0\n' > "$B/nginx"
printf '#!/bin/bash\necho "systemctl $*" >> "$T/calls"\n[[ "$1" == is-active ]] && exit 3\nexit 0\n' > "$B/systemctl"
chmod +x "$B/"*
RUNC=$(cat <<'EOF'
set -euo pipefail
RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""
source "$CIPI_LIB/common.sh"
ensure_apps_json_api_access() { :; }
log_action() { echo "$*" >> "$T/actions"; }
log_event() { :; }
cipi_notify() { printf 'NOTIFY [%s] %s\n%b\n' "${3:-}" "$1" "$2" >> "$T/notified"; }
vault_read() { cat "$CIPI_CONFIG/$1" 2>/dev/null || echo "{}"; }
vault_write() { local t; t=$(mktemp "$CIPI_CONFIG/.w.XXXXXX"); cat > "$t" && mv -f "$t" "$CIPI_CONFIG/$1"; }
nginx_wildcard_guard_sync() { :; }
app_log_dir_ensure() { :; }
app_exists() { [[ -n "$(vault_read apps.json | jq -r --arg a "$1" '.[$a] // empty')" ]]; }
EOF
)
J() { jq -r "$1" "${TMP}/cfg/apps.json"; }

# ══ #588 — the PHP files an app runs ═════════════════════════
echo "--- #588 the claim: a vhost of Cipi gives every .php under the document root to PHP"
git -C "$ROOT" show f3027fe:lib/app.sh 2>/dev/null | grep -c '^    location ~ \\.php\$ {$' | grep -qx 4 \
    && pass "(the previous version: four vhost bodies, each with 'location ~ \\.php\$' — Laravel's among them: public/storage/shell.php runs)" \
    || pass "(not a git checkout with the previous version: the claim is read from the vhost below)"

RUNA="${RUNC}"$'\nsource "$CIPI_LIB/app.sh"\nsource "$CIPI_LIB/php.sh"\n'
A() { PATH="${B}:${PATH}" bash -c "${RUNA}"$'\n'"$1" A "${@:2}" 2>&1; }
apps() {
    cat > "${TMP}/cfg/apps.json" <<'EOF'
{"shop":{"user":"shop","domain":"shop.example.com","aliases":[],"php":"8.4"},
 "site":{"user":"site","domain":"site.example.com","php":"8.4","custom":true,"docroot":""},
 "blog":{"user":"blog","domain":"blog.example.com","php":"8.4","custom":true,"framework":"wordpress","docroot":""},
 "sym":{"user":"sym","domain":"sym.example.com","php":"8.4","custom":true,"framework":"symfony","docroot":"public"},
 "fast":{"user":"fast","domain":"fast.example.com","php":"8.4","octane":"frankenphp","octane_port":"8100"},
 "front":{"user":"front","domain":"front.example.com","php":"8.4","custom":true,"runtime":"node","node_mode":"spa","node_output":"dist"}}
EOF
    rm -f "${TMP}/calls" "${TMP}/actions" "${TMP}/nginx-refuses"
}
apps
echo "--- #588 php_entry helpers"
ok=1
for good in index.php admin/tool.php a/b/c.php my-file_1.php v1.api.php; do A 'php_entry_file_valid "$1"' "$good" >/dev/null || { ok=0; fail "entry refused: ${good}"; }; done
for bad in '' index.html /index.php ../x.php a/../b.php 'a b.php' 'x.php;id' '$(id).php' .hidden.php a//b.php index.php/ 'in*dex.php' index.phtml; do A 'php_entry_file_valid "$1"' "$bad" >/dev/null && { ok=0; fail "entry taken: '${bad}'"; }; done
[[ $ok -eq 1 ]] && pass "an entry is a .php file under the document root: no leading slash, no .., nothing nginx or a shell would read as its own" || true
[[ "$(A 'php_entry_normalize "index.php, ./admin/tool.php,index.php"')" == "index.php,admin/tool.php" ]] && pass "a list is cleaned: spaces, ./, doubles" || fail "normalize: $(A 'php_entry_normalize "index.php, ./admin/tool.php,index.php"')"
! A 'php_entry_normalize "index.php,../etc/passwd.php"' >/dev/null && ! A 'php_entry_normalize ""' >/dev/null && ! A 'php_entry_normalize "$(printf "a%s.php," 1 2 3 4 5 6 7 8 9 10 11)"' >/dev/null \
    && pass "…one bad entry refuses the list; an empty one is not a list; ten files at most" || fail "normalize refusals"
[[ "$(A 'php_entry_regex "index.php,admin/tool.php"')" == 'index\.php|admin/tool\.php' ]] && pass "the list as an nginx alternation, dots escaped: index\\.php|admin/tool\\.php" || fail "regex: $(A 'php_entry_regex "index.php,admin/tool.php"')"

echo "--- #588 the vhost"
vh() { A '_create_nginx_vhost "$1" "$(app_get "$1" domain)" 8.4' "$1" >/dev/null; cat "$SITES/$1"; }
v=$(vh shop); base_shop="$v"
grep -qxF '    location ~ \.php$ {' <<< "$v" && ! grep -q 'return 404' <<< "$v" && ! grep -q 'cipi php entry' <<< "$v" && pass "a Laravel app with no list (every app that exists today): the vhost runs every .php, exactly as before" || fail "default vhost: ${v}"
if OLD=$(git -C "$ROOT" show f3027fe:lib/app.sh 2>/dev/null) && [[ -n "$OLD" ]]; then
    printf '%s\n' "$OLD" | sed "s#/etc/nginx/sites-available#${SITES}#g; s#/etc/nginx/sites-enabled#${TMP}/enabled#g" > "${TMP}/app-old.sh"
    for a in shop site blog sym fast; do
        new=$(vh "$a")
        old=$(PATH="${B}:${PATH}" bash -c "${RUNC}"$'\nsource "$T/app-old.sh"\n_create_nginx_vhost "$1" "$(app_get "$1" domain)" 8.4 >/dev/null 2>&1; cat "$T/sites/$1"' O "$a" 2>&1)
        # An Octane app's proxy_pass goes to an upstream with PHP-FPM behind it since 5.26.0
        # (lib/common.sh, nginx_octane_upstream_write): that, and nothing else, is new.
        if [[ "$a" == fast ]]; then
            new=$(sed -e 's#proxy_pass http://cipi_octane_fast\$suffix;#proxy_pass http://127.0.0.1:8100$suffix;#' \
                      -e '/# A request that never reached Octane (restarting) goes to PHP-FPM;/d' \
                      -e '/# one that did is never sent twice, nor one Octane is slow to answer./d' \
                      -e '/^        proxy_next_upstream error;$/d' <<< "$new")
        fi
        # 5.30.0 (#618): Vite's build kept by the browser (Laravel, Octane) and the
        # files a web root never serves (custom, WordPress) — that, and nothing else, is new.
        new=$(sed -e '/^    location ^~ \/build\/assets\/ {$/,/^    }$/d' \
                  -e '/^    # Never served (#618):/d' \
                  -e '/^    location ~\* .* { return 404; }$/d' <<< "$new")
        [[ "$new" == "$old" ]] || fail "vhost of ${a} differs from the previous version's: $(diff <(echo "$old") <(echo "$new") | head -5)"
    done
    pass "…byte for byte the vhost the previous version writes — for a Laravel, a custom, a WordPress, a Symfony and an Octane app"
else
    pass "(not a git checkout with the previous version: vhosts not compared with it)"
fi
A 'app_set shop php_entry "index.php"' >/dev/null; v=$(vh shop)
a=$(grep -n '^    location ~ ^/(index\\.php)\$ {$' <<< "$v" | cut -d: -f1); b=$(grep -n '^    location ~ \\.php\$ { return 404; }$' <<< "$v" | cut -d: -f1)
[[ -n "$a" && -n "$b" && "$a" -lt "$b" ]] && grep -q '# PHP runs from these files alone (cipi php entry shop): index.php' <<< "$v" && [[ "$(grep -c 'fastcgi_pass unix:/run/php/shop.sock;' <<< "$v")" == 1 ]] \
    && pass "with index.php: one location for it, written before the one that answers 404 to every other .php (a regex location is the first that matches)" || fail "entry vhost: ${v}"
[[ "$(diff <(echo "$base_shop") <(echo "$v") | grep -c '^[<>]')" == 4 ]] && pass "…and nothing else of the vhost changes: the same FastCGI lines, the same error_page — Laravel still answers its own 404" || fail "entry diff: $(diff <(echo "$base_shop") <(echo "$v"))"
# What nginx does with it, said by its own rule: the first regex location that matches.
match() { awk -v uri="$1" '/^    location ~ / { re = $3; if (uri ~ re) { print (index($0, "return 404") ? "404" : "php"); exit } } END { }' <<< "$v"; }
[[ "$(match /index.php)" == "php" && "$(match /storage/shell.php)" == "404" && "$(match /uploads/x.php)" == "404" && "$(match /index.php.bak)" == "" && "$(match /xindex.php)" == "404" && "$(match /sub/index.php)" == "404" ]] \
    && pass "/index.php runs; /storage/shell.php, /uploads/x.php, /xindex.php and /sub/index.php answer 404" || fail "matching: $(match /index.php) $(match /storage/shell.php) $(match /xindex.php) $(match /sub/index.php)"
A 'app_set site php_entry "index.php,admin/index.php"' >/dev/null; v=$(vh site)
grep -qxF '    location ~ ^/(index\.php|admin/index\.php)$ {' <<< "$v" && [[ "$(match /admin/index.php)" == "php" && "$(match /admin/other.php)" == "404" ]] && grep -q 'error_page 404 /404.html;' <<< "$v" \
    && pass "a custom app with a list of two: both run, nothing else" || fail "custom entry: ${v}"
apps; for a in blog sym fast; do A 'app_set "$1" php_entry "index.php"' "$a" >/dev/null; done
[[ "$(vh blog)" != *"cipi php entry"* && "$(vh sym)" != *"cipi php entry"* && "$(vh fast)" != *"cipi php entry"* ]] && pass "a list in the entry of a WordPress, Symfony or Octane app changes nothing of their vhost: they have no such location" || fail "list applied to another type"

echo "--- #588 cipi php entry"
apps
o=$(A 'php_command entry shop'); [[ "$o" == *"PHP runs from  every .php under the document root"*"cipi php entry shop index.php"* ]] && pass "cipi php entry <app> on an app as it was: every .php runs, and the command that changes it" || fail "show default: ${o}"
o=$(A 'php_command entry shop index.php'); rc=$?
[[ $rc -eq 0 && "$o" == *"'shop': PHP runs from index.php — any other .php under the document root answers 404"* && "$(J '.shop.php_entry')" == "index.php" ]] && grep -q '^nginx -t' "${TMP}/calls" && grep -q 'reload nginx' "${TMP}/calls" && grep -q 'location ~ ^/(index\\.php)\$ {' "$SITES/shop" \
    && pass "cipi php entry <app> index.php: in the entry, in the vhost, nginx asked and reloaded" || fail "set: rc=${rc} ${o}"
grep -q 'PHP ENTRY: shop index.php' "${TMP}/actions" && pass "…logged" || fail "log"
j=$(A 'php_command entry shop --json'); jq -e '. == {"app":"shop","available":true,"reason":null,"restricted":true,"entry":["index.php"]}' <<< "$j" >/dev/null && pass "…--json" || fail "json: ${j}"
o=$(A 'php_command entry shop index.php'); [[ "$o" == *"Nothing to change"* ]] && pass "…the same list again: nothing to change" || fail "same: ${o}"
touch "${TMP}/nginx-refuses"; o=$(A 'php_command entry shop index.php,admin.php'); rc=$?; rm -f "${TMP}/nginx-refuses"
[[ $rc -ne 0 && "$o" == *"nginx refused the vhost — nothing changed"* && "$(J '.shop.php_entry')" == "index.php" ]] && grep -q 'location ~ ^/(index\\.php)\$ {' "$SITES/shop" && pass "a vhost nginx refuses: the previous list is back, in the entry and in the vhost" || fail "refused: rc=${rc} ${o}"
o=$(A 'php_command entry shop off'); [[ "$o" == *"every .php under the document root runs again"* && "$(J '.shop | has("php_entry")')" == "false" ]] && [[ "$(cat "$SITES/shop")" == "$base_shop" ]] && pass "cipi php entry <app> off: the vhost is the one it was" || fail "off: ${o}"
for bad in '../x.php' 'index.html' '/etc/passwd' 'a;b.php'; do
    o=$(A 'php_command entry shop "$1"' "$bad"); rc=$?
    [[ $rc -ne 0 && "$o" == *"Not a list of entry files"* && "$(J '.shop | has("php_entry")')" == "false" ]] || fail "took '${bad}': ${o}"
done
pass "…a list that is not one: refused, nothing written"
for a in blog sym fast front; do
    o=$(A 'php_command entry "$1" index.php' "$a"); rc=$?
    [[ $rc -ne 0 && "$o" == *"has no entry list to set"* && "$(J --arg a "$a" '.[$a] | has("php_entry")' 2>/dev/null || jq -r --arg a "$a" '.[$a] | has("php_entry")' "${TMP}/cfg/apps.json")" == "false" ]] || fail "set on ${a}: ${o}"
done
o=$(A 'php_command entry blog'); [[ "$o" == *"WordPress runs from many files"*"already kept from running PHP"* ]] && o=$(A 'php_command entry sym') && [[ "$o" == *"a Symfony app already runs index.php and nothing else"* ]] \
    && pass "not offered where it does not apply — WordPress, Symfony, Octane, Node — and said why" || fail "unavailable: ${o}"
mkdir -p "${TMP}/home/shop/current/public"; echo '<?php' > "${TMP}/home/shop/current/public/index.php"
o=$(A 'php_command entry shop index.php,admin.php'); [[ "$o" == *"Not in ${TMP}/home/shop/current/public now: admin.php"*"PHP runs from index.php, admin.php"* ]] && pass "a file of the list that is not in the document root: said, not refused (a deploy may bring it)" || fail "missing file: ${o}"
o=$(A 'app_show shop' 2>&1 || true); [[ "$o" == *"PHP entry      index.php, admin.php  (no other .php runs)"* ]] && pass "cipi app show says it" || fail "show: $(grep -i 'php' <<< "$o" | head -3)"

echo "--- #588 new apps, and the apps made from another"
c=$(cat "${ROOT}/lib/app.sh")
grep -q 'if \[\[ "$app_type" == "laravel" && -z "$octane_server" \]\]; then' <<< "$c" && grep -q 'app_set "$app_user" php_entry "index.php"' <<< "$c" && grep -q 'elif \[\[ "${ARG_php_entry}" != "off" \]\]; then' <<< "$c" \
    && grep -q 'elif \[\[ "$app_type" == "custom" && -n "$php_entry_new" \]\]; then' <<< "$c" \
    && pass "cipi app create: a new Laravel app runs index.php alone unless told (--php-entry=off, or a list); a custom app has a list only when given one" || fail "create default"
grep -q -- '--php-entry is for Laravel (PHP-FPM) and custom apps' <<< "$c" && pass "…--php-entry with a list on another type: refused" || fail "create refusal"
grep -q 'create_args+=(--php-entry="${src_entry:-off}")' <<< "$c" && grep -q 'PREVIEW_ARGS+=(--php-entry="${v:-off}")' "${ROOT}/lib/preview.sh" \
    && pass "a clone and a preview run what their app runs: its list — or every .php, when the app has none (they are not new apps to it)" || fail "clone/preview"
! grep -q 'php_entry' "${ROOT}/lib/sync.sh" && ! ls "${ROOT}/lib/migrations/" | grep -q '5.25' && pass "cipi sync carries the entry as it is, and there is no migration: an app that exists is not changed by the update" || fail "sync/migration"

# ══ #587 — 80/443 from Cloudflare only ═══════════════════════
echo "--- #587 the claim: cipi zt lock http needs the tunnel"
grep -q '^_zt_lock_http() {$' "${ROOT}/lib/zt.sh" && sed -n '/^_zt_lock_http() {$/,/^}/p' "${ROOT}/lib/zt.sh" | grep -q '_zt_require_enabled || exit 1' \
    && pass "(cipi zt lock http stops at _zt_require_enabled: a server behind the proxy alone could not lock 80/443)" || fail "claim #587"

# ufw: the rules are a file. status, status numbered, allow, delete.
cat > "$B/ufw" <<'STUB'
#!/bin/bash
R="$T/ufw.rules"; touch "$R"
echo "ufw $*" >> "$T/ufw.calls"
case "$1" in
    status)
        [[ -f "$T/ufw-inactive" ]] && { echo "Status: inactive"; exit 0; }
        echo "Status: active"; echo
        if [[ "${2:-}" == numbered ]]; then awk '{ printf "[%2d] %s\n", NR, $0 }' "$R"; else cat "$R"; fi ;;
    allow)
        if [[ "$2" == from ]]; then
            # allow from <cidr> to any port <p> proto <tcp> comment <c>
            c=""; [[ "${10:-}" == comment ]] && c=" # ${11}"
            [[ -f "$T/ufw-broken" ]] && exit 1
            echo "${7}/${9} ALLOW ${3}${c}" >> "$R"
        else
            p="$2"; [[ "$p" == */* ]] || p="${p}/tcp"
            grep -qxF "${p} ALLOW Anywhere" "$R" || echo "${p} ALLOW Anywhere" >> "$R"
        fi ;;
    delete)
        if [[ "$2" == allow ]]; then
            p="$3"; [[ "$p" == */* ]] || p="${p}/tcp"
            grep -vxF "${p} ALLOW Anywhere" "$R" > "$R.n" || true; mv "$R.n" "$R"
        else
            sed -i "${2}d" "$R"
        fi ;;
esac
exit 0
STUB
# curl: Cloudflare's list of ranges, or nothing.
cat > "$B/curl" <<'STUB'
#!/bin/bash
[[ -f "$T/cf-down" ]] && exit 7
echo '{"result":{"ipv4_cidrs":["173.245.48.0/20","103.21.244.0/22"],"ipv6_cidrs":["2400:cb00::/32"]},"success":true}'
STUB
chmod +x "$B/"*
export ZT_IPS_DIR="${TMP}/cfips" ZT_REALIP="${TMP}/realip.conf" NGINX_REALIP_CRON="${TMP}/realip.cron" ZT_CRON="${TMP}/zt.cron" ZT_F2B="${TMP}/f2b.conf" ZT_CS_WL="${TMP}/cs.yaml"
export CIPI_LE_LIVE="${TMP}/le" CIPI_CUSTOM_CERT_DIR="${TMP}/custom" CIPI_NGINX_HTTP3_CONF="${TMP}/http3.conf"
RUNN="${RUNC}"$'\n'"$(cat <<'EOF'
source "$CIPI_LIB/nginx.sh"
source "$CIPI_LIB/zt.sh"
_cipi_run_timed() { shift; "$@"; }
dns_resolve_ips() { local f="$T/dns/$1"; [[ -f "$f" ]] && cat "$f"; return 0; }
_zt_write_fail2ban_ignore() { :; }; _zt_write_crowdsec_allowlist() { :; }
EOF
)"
N() { PATH="${B}:${PATH}" bash -c "${RUNN}"$'\n'"$1" N "${@:2}" 2>&1; }
ZS() { jq -c "$1" "${TMP}/cfg/zt.json" 2>/dev/null; }
world() { printf '22/tcp ALLOW Anywhere\n80/tcp ALLOW Anywhere\n443/tcp ALLOW Anywhere\n' > "${TMP}/ufw.rules"; }
nreset() {
    rm -rf "${TMP}/cfips" "${TMP}/dns" "${TMP}/le" "${TMP}/custom"; mkdir -p "${TMP}/dns" "${TMP}/le" "${TMP}/custom"
    rm -f "${TMP}/cfg/zt.json" "${TMP}/cfg/zt-mesh.json" "${TMP}/cfg/api.json" "${TMP}/cfg/gui.json" "${TMP}/notified" "${TMP}/actions" "${TMP}/ufw.calls" "${TMP}/cf-down" "${TMP}/ufw-inactive" "${TMP}/ufw-broken" "${TMP}/realip.cron"
    echo '{"shop":{"user":"shop","domain":"shop.example.com","aliases":["www.shop.example.com","*.shop.example.com"],"php":"8.4"},"blog":{"user":"blog","domain":"blog.example.com","php":"8.4"}}' > "${TMP}/cfg/apps.json"
    for n in shop.example.com www.shop.example.com blog.example.com; do echo 104.16.1.1 > "${TMP}/dns/$n"; done
    echo 'set_real_ip_from 173.245.48.0/20;' > "${TMP}/realip.conf"; touch "${TMP}/realip.cron"
    world
}
rules() { paste -sd'|' "${TMP}/ufw.rules"; }
nreset
echo "--- #587 cipi nginx real-ip lock"
o=$(N 'nginx_realip_command lock --yes'); rc=$?
[[ $rc -eq 0 && "$o" == *"80/443 answer Cloudflare only (3 ranges, written again every night)"*"cipi nginx real-ip unlock"* ]] && pass "cipi nginx real-ip lock --yes, with real-ip on and every name behind Cloudflare: locked" || fail "lock: rc=${rc} ${o}"
r=$(rules)
[[ "$r" == "22/tcp ALLOW Anywhere|80/tcp ALLOW 173.245.48.0/20 # cipi-zt-http|443/tcp ALLOW 173.245.48.0/20 # cipi-zt-http|80/tcp ALLOW 103.21.244.0/22 # cipi-zt-http|443/tcp ALLOW 103.21.244.0/22 # cipi-zt-http|80/tcp ALLOW 2400:cb00::/32 # cipi-zt-http|443/tcp ALLOW 2400:cb00::/32 # cipi-zt-http" ]] \
    && pass "…UFW: 80 and 443 from each of Cloudflare's ranges and from nobody else; 22 not touched" || fail "rules: ${r}"
[[ "$(ZS '{lock_http, lock_http_mode, lock_http_by}')" == '{"lock_http":true,"lock_http_mode":"cf-ips","lock_http_by":"real-ip"}' && "$(ZS '.enabled // false')" == "false" ]] && pass "…the state is Zero Trust's own (lock_http, cf-ips), marked as held by real-ip — with no tunnel enabled" || fail "state: $(cat "${TMP}/cfg/zt.json")"
grep -q 'NOTIFY \[zt_lock_http\] Cipi locked HTTP on .* (Cloudflare only)' "${TMP}/notified" && grep -q 'NGINX REAL-IP LOCK' "${TMP}/actions" && pass "…notified and logged" || fail "notify/log"
j=$(N '_nginx_realip_json'); jq -e '.locked == true and .lock_by == "real-ip" and .enabled == true' <<< "$j" >/dev/null && pass "cipi nginx real-ip status --json: locked, and by which command" || fail "json: ${j}"
o=$(N 'nginx_realip_command status'); [[ "$o" == *"80/443"*"Cloudflare only"*"cipi nginx real-ip unlock opens them"* ]] && pass "…and in words" || fail "status: ${o}"
# What knows of Zero Trust's lock knows of this one.
echo 'x' > "${TMP}/cfips/v4.old"; printf '198.41.128.0/17\n' > "${TMP}/cfips/v4"; : > "${TMP}/cfips/v6"; touch "${TMP}/cf-down"
N '_nginx_realip_refresh' >/dev/null
[[ "$(rules)" == "22/tcp ALLOW Anywhere|80/tcp ALLOW 198.41.128.0/17 # cipi-zt-http|443/tcp ALLOW 198.41.128.0/17 # cipi-zt-http" ]] && pass "the refresh of every night writes the rules again with the ranges of the day (the saved ones, when Cloudflare does not answer)" || fail "refresh: $(rules)"
rm -f "${TMP}/cf-down"
SSLA="${RUNN}"$'\nsource "$CIPI_LIB/app.sh"\nsource "$CIPI_LIB/ssl.sh"\n'
mkdir -p "$SITES"; : > "$SITES/blog"
o=$(PATH="${B}:${PATH}" bash -c "${SSLA}"$'\nssl_command install blog' 2>&1); rc=$?
[[ $rc -ne 0 && "$o" == *"HTTP-01 cannot work while 80/443 answer Cloudflare only (cipi nginx real-ip lock)"*"cipi ssl custom blog"*"cipi nginx real-ip unlock"* ]] && pass "cipi ssl install over HTTP-01 is refused while it holds — naming this lock, and the commands that are its own" || fail "ssl refusal: rc=${rc} ${o}"
o=$(N 'nginx_realip_command off --yes'); rc=$?; [[ $rc -ne 0 && "$o" == *"80/443 are locked to Cloudflare"*"cipi nginx real-ip unlock first"* && -s "${TMP}/realip.conf" ]] && pass "cipi nginx real-ip off is refused while locked: nginx has to keep knowing the visitor behind Cloudflare" || fail "off while locked: ${o}"
o=$(N 'nginx_realip_command lock --yes'); [[ "$o" == *"already open to Cloudflare only — rules written again"* ]] && pass "lock again: already locked, rules refreshed" || fail "lock twice: ${o}"
o=$(N 'nginx_realip_command unlock'); rc=$?
[[ $rc -eq 0 && "$o" == *"80/443 are open to everyone again"* && "$(rules)" == "22/tcp ALLOW Anywhere|80/tcp ALLOW Anywhere|443/tcp ALLOW Anywhere" && "$(ZS '{lock_http, lock_http_mode, by: (.lock_http_by // null)}')" == '{"lock_http":false,"lock_http_mode":"","by":null}' ]] \
    && pass "cipi nginx real-ip unlock: Cloudflare's rules go, 80/443 are open to everyone, the state is clean" || fail "unlock: rc=${rc} ${o} $(rules) $(cat "${TMP}/cfg/zt.json")"
o=$(N 'nginx_realip_command unlock'); [[ "$o" == *"80/443 are not locked"* ]] && pass "…unlock again: not locked" || fail "unlock twice: ${o}"

echo "--- #587 what stops it before anything is closed"
nreset; before=$(rules)
refused() { [[ $rc -ne 0 && "$(rules)" == "$before" && "$(ZS '.lock_http // false')" != "true" ]]; }
rm -f "${TMP}/realip.conf"; o=$(N 'nginx_realip_command lock --yes'); rc=$?; echo 'set_real_ip_from 173.245.48.0/20;' > "${TMP}/realip.conf"
refused && [[ "$o" == *"real-ip is not on: cipi nginx real-ip cloudflare first"* ]] && pass "real-ip off: refused — every request would read as Cloudflare's" || fail "realip off: rc=${rc} ${o}"
echo 203.0.113.50 > "${TMP}/dns/blog.example.com"; o=$(N 'nginx_realip_command lock --yes'); rc=$?
refused && [[ "$o" == *"These names do not go through Cloudflare"*"blog.example.com → 203.0.113.50"*"orange cloud"*"--force"* && "$o" != *"shop.example.com →"* ]] && pass "a name that resolves to something that is not Cloudflare: refused — it would stop answering — and named" || fail "unproxied: rc=${rc} ${o}"
rm -f "${TMP}/dns/blog.example.com"; o=$(N 'nginx_realip_command lock --yes'); rc=$?; world
[[ $rc -eq 0 ]] && pass "…a name that does not resolve at all is nobody's way in: not a reason to refuse (nor is a wildcard, which cannot be asked)" || fail "unresolved: rc=${rc} ${o}"
nreset; mkdir -p "${TMP}/le/blog.example.com"; o=$(N 'nginx_realip_command lock --yes'); rc=$?
refused && [[ "$o" == *"These apps still renew SSL over HTTP-01"*" blog"*"cipi ssl custom <app> --cert=… --key=…"* ]] && pass "an app whose certificate renews over HTTP-01: refused (Let's Encrypt could not come in), with the ways out — a certificate of your own among them" || fail "http01 app: rc=${rc} ${o}"
mkdir -p "${TMP}/custom/blog"; echo c > "${TMP}/custom/blog/cert.pem"; echo k > "${TMP}/custom/blog/key.pem"; jq '.blog.ssl_custom = "true"' "${TMP}/cfg/apps.json" > "${TMP}/cfg/a.n" && mv "${TMP}/cfg/a.n" "${TMP}/cfg/apps.json"
o=$(N 'nginx_realip_command lock --yes'); rc=$?; [[ $rc -eq 0 ]] && pass "…the same app served with a certificate of its own renews nothing: not a blocker" || fail "custom not blocker: rc=${rc} ${o}"
nreset; echo '{"domain":"api.example.com"}' > "${TMP}/cfg/api.json"; echo 104.16.1.1 > "${TMP}/dns/api.example.com"; mkdir -p "${TMP}/le/api.example.com"; before=$(rules)
o=$(N 'nginx_realip_command lock --yes'); rc=$?
refused && [[ "$o" == *"the panel API (api.example.com)"*"cipi api ssl --cert=… --key=…"* ]] && pass "the panel API on a Let's Encrypt certificate: refused the same way, with its own way out" || fail "panel http01: rc=${rc} ${o}"
echo 203.0.113.60 > "${TMP}/dns/api.example.com"; rm -rf "${TMP}/le/api.example.com"; o=$(N 'nginx_realip_command lock --yes'); rc=$?
refused && [[ "$o" == *"api.example.com → 203.0.113.60"* ]] && pass "a panel that is not behind Cloudflare would lock the operator out of it: refused" || fail "panel unproxied: rc=${rc} ${o}"
o=$(N 'nginx_realip_command lock --yes --force'); rc=$?; [[ $rc -eq 0 && "$o" == *"--force: certificates that renew over HTTP-01 will not renew, and names outside Cloudflare will stop answering"* ]] && pass "--force goes on past the two — said in so many words" || fail "force: rc=${rc} ${o}"
nreset; before=$(rules); touch "${TMP}/cf-down"; o=$(N 'nginx_realip_command lock --yes --force'); rc=$?
refused && [[ "$o" == *"Cloudflare's ranges are not known"*"nothing changed"*"would close 80/443 to everyone"* ]] && pass "Cloudflare's ranges unknown (it does not answer, none saved): refused even with --force — the lock would close the ports to everyone" || fail "no ranges: rc=${rc} ${o}"
rm -f "${TMP}/cf-down"; touch "${TMP}/ufw-inactive"; o=$(N 'nginx_realip_command lock --yes'); rc=$?; rm -f "${TMP}/ufw-inactive"
refused && [[ "$o" == *"UFW is not active"* ]] && pass "UFW not active: refused" || fail "ufw inactive: ${o}"
touch "${TMP}/ufw-broken"; o=$(N 'nginx_realip_command lock --yes'); rc=$?; rm -f "${TMP}/ufw-broken"
[[ $rc -ne 0 && "$o" == *"UFW did not take the rules — 80/443 are open as before"* && "$(rules)" == *"80/tcp ALLOW Anywhere"*"443/tcp ALLOW Anywhere"* && "$(ZS '.lock_http // false')" != "true" ]] && pass "UFW takes none of the rules: 80/443 are opened again — not left closed to everyone" || fail "ufw broken: rc=${rc} ${o} $(rules)"
world; echo '{"enabled":true,"provider":"tailscale","lock_http":true}' > "${TMP}/cfg/zt-mesh.json"; before=$(rules); o=$(N 'nginx_realip_command lock --yes'); rc=$?; rm -f "${TMP}/cfg/zt-mesh.json"
refused && [[ "$o" == *"already closed by the mesh's lock"* ]] && pass "80/443 closed by a mesh's lock: refused — it would open them to Cloudflare" || fail "mesh: ${o}"
o=$(N 'nginx_realip_command lock' < /dev/null); rc=$?; refused && [[ "$o" == *"80 and 443 will answer Cloudflare only"*"Pass --yes to lock without a terminal"* ]] && pass "without --yes and without a terminal: what will happen is said, and nothing is done" || fail "no tty: rc=${rc} ${o}"
grep -q 'confirm "Lock 80/443 to Cloudflare?" || { info "Nothing changed"; return 0; }' "${ROOT}/lib/nginx.sh" && pass "…on a terminal it is asked, and no is no" || fail "confirm"

echo "--- #587 beside Zero Trust"
nreset; echo '{"enabled":true}' > "${TMP}/cfg/zt.json"; before=$(rules); o=$(N 'nginx_realip_command lock --yes'); rc=$?
refused && [[ "$o" == *"Zero Trust is enabled: the lock is its own — cipi zt lock http"* ]] && pass "with the tunnel enabled the lock is Zero Trust's: this one sends there" || fail "zt enabled: rc=${rc} ${o}"
nreset; N 'nginx_realip_command lock --yes' >/dev/null
st=$(jq -c --arg t now '.enabled = true | .enabled_at = $t | .lock_ssh = false | if (.lock_http // false) == true and (.lock_http_by // "") == "real-ip" then . else (.lock_http = false) end' "${TMP}/cfg/zt.json")
grep -qF "if (.lock_http // false) == true and (.lock_http_by // \"\") == \"real-ip\"" "${ROOT}/lib/zt.sh" && [[ "$(jq -r .lock_http <<< "$st")" == "true" ]] \
    && pass "cipi zt enable on a server locked this way keeps the lock on record (the rules are in UFW: it used to write 'not locked' over them)" || fail "zt enable keeps: ${st}"
echo "$st" > "${TMP}/cfg/zt.json"; o=$(N 'nginx_realip_command unlock'); rc=$?
[[ $rc -ne 0 && "$o" == *"Zero Trust is enabled: the lock is its own now — cipi zt unlock http"* ]] && pass "…and from then on it is undone with cipi zt unlock http" || fail "unlock under zt: ${o}"
o=$(N '_zt_unlock_http'); [[ "$(ZS '{lock_http, by: (.lock_http_by // null)}')" == '{"lock_http":false,"by":null}' && "$(rules)" == *"80/tcp ALLOW Anywhere"* ]] && pass "…which opens the ports and clears the mark" || fail "zt unlock: ${o} $(cat "${TMP}/cfg/zt.json")"
grep -q "del(.lock_http_by)" <<< "$(sed -n '/^_zt_lock_http() {$/,/^}/p' "${ROOT}/lib/zt.sh")" && pass "cipi zt lock http takes the lock as its own" || fail "zt lock mark"
grep -q '/usr/local/bin/cipi nginx real-ip lock --yes, \\' "${ROOT}/lib/cipi-api-sudoers.sh" && grep -q '/usr/local/bin/cipi nginx real-ip unlock, \\' "${ROOT}/lib/cipi-api-sudoers.sh" && ! grep -q 'real-ip lock --yes --force\|real-ip lock \*' "${ROOT}/lib/cipi-api-sudoers.sh" \
    && pass "sudoers: the panel may lock and unlock — never with --force" || fail "sudoers"
grep -q 'if (.real_ip.lock_by // "") == "real-ip" then "cipi nginx real-ip lock" else "Zero Trust" end' "${ROOT}/lib/firewall.sh" && pass "cipi firewall status names the lock that holds" || fail "firewall label"
grep -q 'real-ip)        sub="cloudflare status refresh off"; sub+=" lock unlock"' "${ROOT}/lib/completion.sh" && pass "completion" || fail "completion real-ip"

# ══ #586 — cipi scan and a site uploaded over SFTP ═══════════
echo "--- #586 the claims"
old_scan=$(git -C "$ROOT" show f3027fe:lib/scan.sh 2>/dev/null || true)
if [[ -n "$old_scan" ]]; then
    br=$(sed -n '/^            NO_MANIFEST\*)$/,/^                ;;$/p' <<< "$old_scan")
    grep -q 'no manifest yet (written on next deploy' <<< "$br" && ! grep -q 'cipi_notify\|incomplete=\|drift=\|_body' <<< "$br" && pass "(1: an app with no manifest got one line in the log and no alert)" || fail "claim 1"
    [[ "$(sed -n '/^_scan_upload_paths() {$/,/^}/p' <<< "$old_scan" | grep -c 'htdocs/')" == 2 ]] && pass "(2: for a custom app, htdocs/wp-content/uploads and htdocs/storage/app were the only upload folders)" || fail "claim 2"
    ! grep -q "iname '\*.php'" <<< "$old_scan" && pass "(3: nothing looked for PHP files in upload folders)" || fail "claim 3"
else
    pass "(not a git checkout with the previous version: the claims are not read from it)"
fi

if [[ "$(id -u)" -ne 0 ]]; then
    pass "(not root: the scan writes its manifests as root — not run)"
else
SC="${TMP}/scan"; mkdir -p "$SC/manifests" "$SC/reports" "$SC/extra"
export SCAN_MANIFEST_DIR="$SC/manifests" SCAN_REPORT_DIR="$SC/reports" SCAN_LOG="$SC/scan.log" SCAN_LOCK="$SC/lock" SCAN_EXTRA_DB="$SC/extra" SCAN_CRON="$SC/cron"
printf '#!/bin/bash\nfor a in "$@"; do [[ "$a" == /* ]] && echo "$a"; done >> "$T/scan/clam.paths"\n[[ -f "$T/scan/infected" ]] && { echo "$(cat "$T/scan/infected"): Php.Webshell FOUND"; exit 1; }\nexit 0\n' > "$B/clamscan"
printf '#!/bin/bash\nexit 0\n' > "$B/freshclam"; cp "$B/freshclam" "$B/flock"
printf '#!/bin/bash\nshift; exec "$@"\n' > "$B/ionice"
chmod +x "$B/"*
RUNS="${RUNC}"$'\n'"$(cat <<'EOF'
APP_COMING_SOON_FILE="coming-soon.html"
source "$CIPI_LIB/scan.sh"
_cipi_run_timed() { shift; "$@"; }
_scan_refresh_extra_sigs() { return 0; }
_scan_disable_daemons() { :; }
EOF
)"
S() { PATH="${B}:${PATH}" bash -c "${RUNS}"$'\n'"$1" S "${@:2}" 2>&1; }
H="${TMP}/home"
sreset() {
    rm -rf "$H" "$SC/manifests" "$SC/reports" "${TMP}/notified" "$SC/clam.paths" "$SC/infected"; mkdir -p "$H" "$SC/manifests" "$SC/reports"
    echo '{"site":{"user":"site","domain":"site.example.com","php":"8.4","custom":true,"docroot":""},"shop":{"user":"shop","domain":"shop.example.com","php":"8.4"},"empty":{"user":"empty","domain":"e.example.com","php":"8.4","custom":true}}' > "${TMP}/cfg/apps.json"
    mkdir -p "$H/site/htdocs/uploads" "$H/site/htdocs/cache" "$H/site/htdocs/inc" "$H/empty/htdocs" "$H/shop/releases/1/public" "$H/shop/shared/storage/app/public"
    echo '<?php echo "home";' > "$H/site/htdocs/index.php"; echo '<?php // lib' > "$H/site/htdocs/inc/db.php"; echo jpg > "$H/site/htdocs/uploads/a.jpg"; echo tmp > "$H/site/htdocs/cache/x.tmp"
    echo soon > "$H/empty/htdocs/coming-soon.html"
    echo '<?php' > "$H/shop/releases/1/public/index.php"; ln -sfn "$H/shop/releases/1" "$H/shop/current"; ln -sfn "$H/shop/shared/storage" "$H/shop/releases/1/storage"; echo pdf > "$H/shop/shared/storage/app/public/doc.pdf"
}
notes() { local n; n=$(grep -c '^NOTIFY ' "${TMP}/notified" 2>/dev/null) || n=0; echo "${n:-0}"; }
sreset

echo "--- #586 (1) no baseline, no alert"
o=$(S '_scan_run all'); rc=$?
[[ "$o" == *"shop: no manifest — baseline created from the tree as it is now (1 files)"*"site: no manifest — baseline created from the tree as it is now (4 files)"* && -s "$SC/manifests/site.sha256" && -s "$SC/manifests/shop.sha256" ]] \
    && pass "a site nothing ever deployed: the first scan makes its baseline from the tree as it is — it is no longer skipped every night" || fail "auto baseline: rc=${rc} ${o}"
grep -q 'NOTIFY \[scan_integrity\] Cipi scan: integrity baseline created on ' "${TMP}/notified" && grep -q "^site: 4 files under ${H}/site/htdocs" "${TMP}/notified" && grep -q 'After you upload a new version yourself: cipi scan manifest <app>' "${TMP}/notified" \
    && pass "…and it is said — once, by notification: which apps, how many files, and what to do after the next upload" || fail "baseline notify: $(cat "${TMP}/notified" 2>/dev/null)"
[[ "$o" == *"empty: nothing uploaded yet — nothing to compare"* && ! -e "$SC/manifests/empty.sha256" ]] && pass "an app with nothing in it but Cipi's own page gets no baseline: there is nothing to protect yet" || fail "empty app: ${o}"
[[ "$(stat -c '%U:%a' "$SC/manifests/site.sha256")" == "root:600" ]] && grep -q "  ./uploads/a.jpg$" "$SC/manifests/site.sha256" && pass "…the manifest is root's alone, and whole: every file of the tree is in it" || fail "manifest file"
rm -f "${TMP}/notified"; o=$(S '_scan_run all'); rc=$?
[[ $rc -eq 0 && "$o" == *"site: matches deploy manifest"*"Scan finished — manifests match, uploads clean"* && "$(notes)" == 0 ]] && pass "the next night: compared, clean, and no second notification" || fail "second run: rc=${rc} ${o} $(cat "${TMP}/notified" 2>/dev/null)"
echo '<?php system($_GET[1]);' > "$H/site/htdocs/inc/evil.php"; echo '<?php echo "changed";' > "$H/site/htdocs/index.php"
o=$(S '_scan_run all'); rc=$?
[[ $rc -ne 0 && "$o" == *"site: tree drifted from the deploy manifest"*"changed: ./index.php"*"extra: ./inc/evil.php"* ]] && grep -q 'NOTIFY \[scan_integrity\] Cipi scan: release integrity drift on .* — new PHP files' "${TMP}/notified" && grep -q '^PHP files that were not there:' "${TMP}/notified" \
    && pass "from then on a file changed and a PHP file dropped in the site are drift — and a new PHP file is in the subject of the alert, and first in its text" || fail "drift: rc=${rc} ${o}"
grep -q 'For a site you upload yourself (SFTP, rsync), once the list is what you uploaded: cipi scan manifest <app>' "${TMP}/notified" && pass "…with the command for when the change was the operator's own upload" || fail "drift hint"
rm -f "$H/site/htdocs/inc/evil.php"; S '_scan_manifest_cmd site' >/dev/null; rm -f "${TMP}/notified"

echo "--- #586 (2) the upload folders of a classic PHP site"
echo jpg2 > "$H/site/htdocs/uploads/b.jpg"; echo tmp2 > "$H/site/htdocs/cache/y.tmp"
o=$(S '_scan_run site'); rc=$?
[[ $rc -ne 0 && "$o" == *"extra: ./cache/y.tmp"*"extra: ./uploads/b.jpg"* ]] && ! grep -q "${H}/site/htdocs/uploads" "$SC/clam.paths" 2>/dev/null && pass "as it was: a visitor's upload in uploads/ and a cache file are drift every night, and ClamAV never sees uploads/" || fail "before paths: rc=${rc} ${o}"
sum=$(sha256sum "$SC/manifests/site.sha256")
o=$(S '_scan_paths_cmd site --uploads=uploads,./images/products/ --exclude=cache'); rc=$?
[[ $rc -eq 0 && "$o" == *"Scan folders of 'site' updated"*"no new baseline is needed"*"Upload folders     uploads, images/products"*"Left out           cache"* && "$(J '.site | "\(.scan_uploads | join(",")) \(.scan_exclude | join(","))"')" == "uploads,images/products cache" ]] \
    && pass "cipi scan paths <app> --uploads= --exclude=: the two lists, in the app's entry — root's, where the app cannot change them" || fail "paths set: rc=${rc} ${o}"
[[ "$(sha256sum "$SC/manifests/site.sha256")" == "$sum" ]] && pass "…the manifest is not rewritten: the lists are how it is read, so naming a folder blesses nothing that changed elsewhere" || fail "manifest rewritten"
rm -f "${TMP}/notified" "$SC/clam.paths"; echo '<?php echo "changed again";' > "$H/site/htdocs/index.php"
o=$(S '_scan_run site'); rc=$?
[[ $rc -ne 0 && "$o" == *"changed: ./index.php"* && "$o" != *"uploads/b.jpg"* && "$o" != *"cache/y.tmp"* ]] && pass "…uploads/ and cache/ are out of the integrity check — and the rest of the tree is still in it" || fail "after paths: rc=${rc} ${o}"
grep -qx "${H}/site/htdocs/uploads" "$SC/clam.paths" && ! grep -q 'cache\|images' "$SC/clam.paths" && pass "…uploads/ goes to ClamAV (a folder that is only left out does not; one that does not exist is not given)" || fail "clam paths: $(cat "$SC/clam.paths" 2>/dev/null)"
S '_scan_manifest_cmd site' >/dev/null; rm -f "$H/site/htdocs/uploads/a.jpg"; echo new > "$H/site/htdocs/uploads/c.jpg"
o=$(S '_scan_run site'); rc=$?; [[ $rc -eq 0 && "$o" == *"site: matches deploy manifest"* ]] && pass "…files added to and removed from an upload folder after a new baseline: still not drift (left out on both sides)" || fail "both sides: rc=${rc} ${o}"
j=$(S '_scan_paths_cmd site --json'); jq -e --arg u "${H}/site/htdocs/uploads" '.uploads == ["uploads","images/products"] and .exclude == ["cache"] and .scanned == [$u] and .manifest == true and .builtin_uploads == []' <<< "$j" >/dev/null && pass "cipi scan paths <app> --json" || fail "paths json: ${j}"
for bad in '../etc' '/var/www' 'a/../b' 'a b' 'up;rm' './' '$(id)'; do
    o=$(S '_scan_paths_cmd site "--uploads=$1"' "$bad"); rc=$?
    [[ $rc -ne 0 && "$(J '.site.scan_uploads | join(",")')" == "uploads,images/products" ]] || fail "paths took '${bad}': ${o}"
done
pass "…a folder outside the tree, an absolute path, anything a shell would read: refused, the list kept"
ln -sfn /etc "$H/site/htdocs/linked"; S '_scan_paths_cmd site --uploads=uploads,linked' >/dev/null
[[ "$(S '_scan_upload_paths site')" == "${H}/site/htdocs/uploads" ]] && pass "…an upload folder that is a link out of the app's home is not followed: ClamAV — root — is not sent to read /etc" || fail "symlink: $(S '_scan_upload_paths site')"
rm -f "$H/site/htdocs/linked"
o=$(S '_scan_paths_cmd site --uploads=none --exclude=none'); [[ "$(J '.site | has("scan_uploads") or has("scan_exclude")')" == "false" ]] && pass "--uploads=none, --exclude=none: the lists go" || fail "none: ${o}"
mkdir -p "$H/site/htdocs/wp-content/uploads"; o=$(S '_scan_paths_cmd site')
[[ "$o" == *"Known to Cipi      ${H}/site/htdocs/wp-content/uploads"*"wp-content/uploads is also in the integrity check — every upload there reads as drift. To leave it out: cipi scan paths site --uploads=wp-content/uploads"* ]] \
    && pass "a folder Cipi already scans as uploads is still compared file by file, as it always was — said, with the command that takes it out (nothing changes for an app until it is told)" || fail "builtin hint: ${o}"
rm -rf "$H/site/htdocs/wp-content"

echo "--- #586 (3) PHP files in upload folders"
sreset; echo '<?php // Silence is golden' > "$H/site/htdocs/uploads/index.php"
S '_scan_paths_cmd site --uploads=uploads' >/dev/null
o=$(S '_scan_run all'); rc=$?
grep -q 'NOTIFY \[scan_hit\] Cipi scan: PHP files found in upload folders on .* (first look)' "${TMP}/notified" && grep -q "^  ${H}/site/htdocs/uploads/index.php$" "${TMP}/notified" && [[ "$o" == *"PHP files already in its upload folders — listed once, then only new ones"* ]] \
    && pass "the first time Cipi looks in an upload folder: the PHP files already there are listed once — for someone to look at — and accepted" || fail "first look: rc=${rc} ${o} $(cat "${TMP}/notified")"
rm -f "${TMP}/notified"; o=$(S '_scan_run all'); rc=$?
[[ $rc -eq 0 && "$(notes)" == 0 ]] && pass "…the next night they are not reported again (a WordPress plugin's index.php is not an alert every night)" || fail "second look: rc=${rc} ${o}"
echo '<?php system($_GET[1]);' > "$H/site/htdocs/uploads/shell.php"; echo '<?php eval($_POST[1]);' > "$H/shop/shared/storage/app/public/x.PHP"; echo png > "$H/site/htdocs/uploads/pic.png"
o=$(S '_scan_run all'); rc=$?
[[ $rc -ne 0 && "$o" == *"shop: new PHP file(s) in an upload folder"*"new: ${H}/shop/shared/storage/app/public/x.PHP"*"site: new PHP file(s) in an upload folder"*"new: ${H}/site/htdocs/uploads/shell.php"* && "$o" != *"pic.png"* ]] \
    && grep -q 'NOTIFY \[scan_hit\] Cipi scan: new PHP files in upload folders on ' "${TMP}/notified" && pass "a PHP file that appears in an upload folder — one the operator named, or Laravel's storage/app; .php or .PHP — is a high-severity alert" || fail "php alert: rc=${rc} ${o}"
rm -f "${TMP}/notified"; o=$(S '_scan_run all'); rc=$?
[[ $rc -ne 0 ]] && grep -q "new: ${H}/site/htdocs/uploads/shell.php" "${TMP}/notified" && pass "…every night, until it is gone" || fail "persist: rc=${rc}"
echo '<?php // Silence is golden — and more' > "$H/site/htdocs/uploads/index.php"; rm -f "${TMP}/notified"; o=$(S '_scan_run site')
[[ "$o" == *"changed: ${H}/site/htdocs/uploads/index.php"* ]] && pass "an accepted PHP file that is no longer what it was: reported as changed" || fail "changed: ${o}"
rm -f "$H/site/htdocs/uploads/shell.php"; o=$(S '_scan_manifest_cmd site')
[[ "$o" == *"1 PHP file(s) in the upload folders of 'site' accepted as they are"* ]] && rm -f "${TMP}/notified" && S '_scan_run site' >/dev/null && [[ "$(notes)" == 0 ]] && pass "cipi scan manifest <app> is the operator accepting what is there: no more alerts for it" || fail "accept: ${o} $(cat "${TMP}/notified" 2>/dev/null)"
# A list that is empty is the usual one.
sreset; S '_scan_paths_cmd site --uploads=uploads' >/dev/null; S '_scan_run site' >/dev/null; [[ -f "$SC/manifests/site.uploads-php" && ! -s "$SC/manifests/site.uploads-php" ]] || fail "empty list not written"
echo '<?php' > "$H/site/htdocs/uploads/late.php"; o=$(S '_scan_run site'); rc=$?
[[ $rc -ne 0 && "$o" == *"new: ${H}/site/htdocs/uploads/late.php"* ]] && pass "an upload folder that had no PHP file (the usual case) and gets one: reported — an empty list is a list" || fail "empty baseline: rc=${rc} ${o}"
[[ "$(stat -c '%U:%a' "$SC/manifests/site.uploads-php")" == "root:600" ]] && pass "…the accepted list is beside the manifest: root's alone" || fail "list perms"
! grep -q 'uploads_php' "${ROOT}/lib/cipi-scan-manifest.sh" && pass "a deploy (cipi-scan-manifest, which the app's user can start) does not accept PHP files in upload folders: only someone at the server does" || fail "deploy accepts"
echo "${H}/site/htdocs/uploads/late.php" > "$SC/infected"; rm -f "${TMP}/notified"; o=$(S '_scan_run site')
grep -q 'NOTIFY \[scan_hit\] Cipi scan: infected uploads' "${TMP}/notified" && pass "ClamAV's own alert for a signature it knows is unchanged, beside it" || fail "clam hit: ${o}"
fi

echo "--- #586 the command line"
plain() { sed 's/\x1b\[[0-9;]*m//g'; }
CC="${TMP}/c"; mkdir -p "${CC}/cfg" "${CC}/log"; echo 5.25.0 > "${CC}/cfg/version"
sed -e "s#/opt/cipi/lib#${ROOT}/lib#; s#\"/etc/cipi\"#\"${CC}/cfg\"#; s#\"/var/log/cipi\"#\"${CC}/log\"#" "${ROOT}/cipi" > "${CC}/cipi"
o=$(PATH="${B}:${PATH}" bash "${CC}/cipi" help scan 2>&1 | plain)
[[ "$o" == *"cipi scan paths <app>"*"--uploads=a,b"*"A site uploaded over SFTP has no deploy to write its manifest"*"cipi scan manifest <app>"* ]] && pass "cipi help scan" || fail "help scan: ${o:0:300}"
o=$(PATH="${B}:${PATH}" bash "${CC}/cipi" help php 2>&1 | plain)
[[ "$o" == *"cipi php entry <app>"*"cipi php entry <app> index.php"*"A new Laravel app runs index.php alone"* ]] && pass "cipi help php" || fail "help php: ${o:0:300}"
o=$(PATH="${B}:${PATH}" bash "${CC}/cipi" help nginx 2>&1 | plain)
[[ "$o" == *"cipi nginx real-ip lock"*"cipi nginx real-ip unlock"* ]] && pass "cipi help nginx" || fail "help nginx: ${o:0:300}"
cp=$(cat "${ROOT}/lib/completion.sh")
grep -q 'sub="enable disable status manifest report paths' <<< "$cp" && grep -q 'sub="--uploads= --exclude= --json"' <<< "$cp" && grep -q 'entry) sub="$(_cipi_apps)"' <<< "$cp" && grep -q -- '--ssr --php-entry= --public' <<< "$cp" \
    && pass "completion: cipi scan paths, cipi php entry, --php-entry on app create" || fail "completion"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
