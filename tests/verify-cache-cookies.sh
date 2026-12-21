#!/bin/bash
# Cipi 6.0.0 — the page cache: WordPress in /wp/ (#646), and an app's own
# cookies (#647).
#  #646. The map of the paths never cached named WordPress's back office at
#   the root only. Bedrock and Radicle keep WordPress in /wp/: /wp/wp-admin/,
#   /wp/wp-login.php, /wp/wp-cron.php, /wp/xmlrpc.php and
#   /wp/wp-comments-post.php matched nothing. They do now; /wp/<a page> is a
#   page like any other. Migration 6.0.0 writes the maps again.
#  #647. A cookie that changes the page — a currency or a language chosen
#   through one — could not be told to the cache: the page made for one
#   visitor's currency was kept and given to the others. `cipi cache <app>
#   cookies [add|remove|set <name>…]` names them: a map of the app's own, next
#   to the one of its paths, that only adds reasons to skip. A name is
#   letters, digits, _ and -, with a * at its end for a family; 20 at most.
#   In `cipi cache <app> --json` and in what the app's own user reads
#   (cipi-cache-clear <app> --status): cookies, cookies_max.
# nginx and systemctl are stubs; cache.sh, app.sh and common.sh are real. perl
# stands in for PCRE. With an nginx installed, what is written is given to
# nginx -t as well.
# Run from repo root: bash tests/verify-cache-cookies.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
M="${LIB}/migrations/6.0.0.sh"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== The page cache: WordPress in /wp/, and an app's own cookies ==="
command -v perl >/dev/null 2>&1 || { echo "  (perl not installed)"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
REAL_NGINX=$(command -v nginx 2>/dev/null || true)
for f in cache.sh app.sh common.sh completion.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done
bash -n "$M" && pass "migration 6.0.0 parses" || fail "migration 6.0.0 parse"

echo "--- #646: the paths never cached"
MAPS=$(bash -c 'source "$1/cache.sh" 2>/dev/null; _cache_maps_text' _ "$LIB")
mapfile -t URI < <(awk '/^map \$request_uri \$cipi_cache_skip_uri/ { f = 1; next } f && /^}/ { exit } f && /"~\*/ { print }' <<< "$MAPS" | sed -E 's/^ *"~\*(.*)" 1;$/\1/')
(( ${#URI[@]} == 1 )) && pass "one rule for the paths" || fail "uri rules: ${#URI[@]}"
uri_skipped() { perl -e 'my ($re, $s) = @ARGV; exit(($s =~ /$re/i) ? 0 : 1)' "${URI[0]}" "$1"; }
for u in /wp-admin /wp-admin/ /wp-admin/post.php?post=1 /wp-login.php /wp-login.php?action=logout /wp-cron.php /wp-cron.php?doing_wp_cron=1 /xmlrpc.php /wp-comments-post.php \
         /wp-json /wp-json/ /wp-json/wp/v2/posts /cipi/ /cipi/health /WP-ADMIN/ \
         /wp/wp-admin /wp/wp-admin/ /wp/wp-admin/admin-ajax.php /wp/wp-login.php /wp/wp-login.php?redirect_to=x /wp/wp-cron.php /wp/xmlrpc.php /wp/wp-comments-post.php /WP/wp-admin/; do
    uri_skipped "$u" || fail "not skipped: ${u}"
done
pass "skipped: wp-admin, wp-login.php, wp-cron.php, xmlrpc.php, wp-comments-post.php at the root and in /wp/, /wp-json, /cipi/"
for u in / /hello-world/ /wp/ /wp /wp/hello-world/ /wp/wp-content/uploads/a.jpg /wp/wp-includes/css/x.css /wp-content/themes/x/style.css /wp-administrator/ /wp/wp-administrator \
         /blog/wp-admin/ /wp/wp/wp-admin/ /x/wp-login.php /wp-jsonp /wp/wp-json/ /wpx/wp-admin/ /cipix /shop/cipi/; do
    uri_skipped "$u" && fail "skipped, should not be: ${u}"
done
pass "not skipped: a page in /wp/, WordPress's static files there, a folder that is not /wp/, a longer name"
grep -qF '"~*^/((wp/)?(wp-admin(/|$)|wp-login\.php|wp-cron\.php|xmlrpc\.php|wp-comments-post\.php)|wp-json(/|$)|cipi/)" 1;' <<< "$MAPS" && pass "the rule: an optional wp/ before WordPress's own files" || fail "rule: ${URI[*]}"

echo "--- #647: a cookie's name"
norm() { bash -c 'source "$1/cache.sh" 2>/dev/null; cache_cookie_normalize "$2"' _ "$LIB" "$1"; }
for c in wmc_current_currency 'pll_*' pll_language wp-wpml_current_language A1 a-b_c "$(printf 'x%.0s' {1..64})" "$(printf 'x%.0s' {1..63})*"; do
    [[ "$(norm "$c")" == "$c" ]] || fail "not taken: ${c}"
done
pass "taken: letters, digits, _ and -, a * at the end, 64 characters"
for c in '' '*' 'a b' 'a;b' 'a=b' 'a.b' 'a|b' 'a(b' 'a)' 'a\b' 'a"b' "a'b" 'a$b' 'a{b' '*a' 'a*b' 'a**' 'café' "$(printf 'x%.0s' {1..65})" $'a\nb'; do
    norm "$c" >/dev/null && fail "taken, should not be: ${c}"
done
pass "refused: nothing, * alone, a space, ; = . | ( ) \\ quotes \$ {, a * that is not last, an accent, 65 characters, two lines"
[[ "$(bash -c 'source "$1/cache.sh" 2>/dev/null; _cache_cookie_regex "pll_*"; _cache_cookie_regex wmc_current_currency' _ "$LIB" | paste -sd' ' -)" == 'pll_[^=;]* wmc_current_currency' ]] \
    && pass "for nginx: the name, or with a * every name that starts so" || fail "regex"

# The commands: a server in a folder, as verify-5.17.0.sh makes it.
CG="${TMP}/cg"
mkdir -p "$CG/bin" "$CG/cfg" "$CG/log" "$CG/confd" "$CG/root" "$CG/sites" "$CG/custom" "$CG/sudoers" "$CG/units"
printf 'user %s;\n' "$(id -un)" > "$CG/nginx.conf"
cat > "$CG/bin/nginx" <<EOF
#!/bin/bash
echo "nginx \$*" >> "$CG/calls.log"
# refuse-after: only what the command has just written is refused (a zone that names other_one).
[[ "\${1:-}" == "-t" && -f "$CG/refuse-after" ]] && grep -qsF 'other_one' "$CG/confd/cipi-cache-shop.conf" && { echo 'nginx: [emerg] invalid number of the map parameters' >&2; exit 1; }
exit 0
EOF
printf '%s\n' '#!/bin/bash' "echo \"systemctl \$*\" >> '$CG/calls.log'" > "$CG/bin/systemctl"
printf '%s\n' '#!/bin/bash' 'echo box' > "$CG/bin/hostname"
chmod +x "$CG/bin/"*
echo '{"shop":{"php":"8.5","domain":"shop.test","custom":"true"},"fast":{"php":"8.5","domain":"fast.test","octane":"frankenphp","octane_port":"8101"},"spa":{"php":"8.5","domain":"spa.test","runtime":"node"}}' > "$CG/apps.json"
cat > "$CG/h.sh" <<CACHEHARNESS
export CIPI_LIB="${LIB}" CIPI_CONFIG="$CG/cfg" CIPI_LOG="$CG/log" PATH="$CG/bin:\$PATH"
export CACHE_CONF_DIR="$CG/confd" CACHE_ROOT="$CG/root" CACHE_NGINX_CONF="$CG/nginx.conf" CACHE_SITES_DIR="$CG/sites" CACHE_SUDOERS_DIR="$CG/sudoers"
export CACHE_TRASH_SYNC=1 CACHE_UNIT_DIR="$CG/units"
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
source "${LIB}/common.sh" 2>/dev/null
vault_read() { cat "$CG/apps.json"; }
vault_write() { local t; t=\$(cat); printf '%s\n' "\$t" > "$CG/apps.json"; }
ensure_apps_json_api_access() { :; }; _ensure_nginx_octane_map() { :; }
app_log_dir_ensure() { :; }; app_log_links_default() { :; }
cipi_notify() { echo "NOTIFY [\$3] \$1" >> "$CG/notify.log"; }; log_action() { echo "\$*" >> "$CG/actions.log"; }; curl() { return 0; }
visudo() { return 0; }
source "${LIB}/routes.sh"
source "${LIB}/app.sh"
source "${LIB}/cache.sh"
eval "\$(declare -f _create_nginx_vhost _create_nginx_vhost_http _nginx_vhost_tls | sed 's|/etc/nginx/sites-available/|$CG/sites/|g')"
_nginx_custom_dir() { echo "$CG/custom"; }
CACHEHARNESS
CH="source '$CG/h.sh';"
cache() { bash -c "$CH cache_command \"\$@\"" _ "$@" 2>&1; }
cachej() { bash -c "$CH cache_command \"\$@\"" _ "$@" 2>/dev/null; }
for a in shop fast; do bash -c "$CH _create_nginx_vhost $a $a.test 8.5" >/dev/null 2>&1; done
saved() { jq -c --arg a "$1" '.[$a].page_cache.cookies // "none"' "$CG/apps.json"; }
Z="$CG/confd/cipi-cache-shop.conf"; V="$CG/sites/shop"

echo "--- cookies, with the cache off"
out=$(cache shop cookies)
grep -q 'Of its own:.*none' <<< "$out" && grep -q 'wordpress_logged_in_' <<< "$out" && pass "cookies: none of its own, and Cipi's own rules named" || fail "show: ${out}"
jq -e '.app == "shop" and .enabled == false and .cookies == [] and .cookies_max == 20' <<< "$(cachej shop cookies --json)" >/dev/null && pass "cookies --json: {app, enabled, cookies: [], cookies_max: 20}" || fail "json: $(cachej shop cookies --json)"
rc=0; out=$(cache shop cookies add wmc_current_currency) || rc=$?
[[ $rc -eq 0 && "$(saved shop)" == '["wmc_current_currency"]' ]] && grep -q 'when the cache is turned on' <<< "$out" && [[ ! -e "$Z" ]] && ! grep -qs 'nginx -t' "$CG/calls.log" \
    && pass "add with the cache off: kept for when it is on, nginx not touched" || fail "add off rc=${rc}: ${out} $(saved shop)"

echo "--- the cache on: the app's map"
: > "$CG/calls.log"
cache shop on >/dev/null
grep -qF 'map $http_cookie $cipi_cache_own_cookie_shop {' "$Z" && grep -qF '"~*(^|;\s*)(wmc_current_currency)=" 1;' "$Z" && pass "the zone of the app has the map of its cookies" || fail "zone: $(cat "$Z" 2>&1)"
grep -q 'fastcgi_cache_bypass .*\$cipi_cache_skip_auth \$cipi_cache_own_cookie_shop;' "$V" && grep -q 'fastcgi_no_cache .*\$cipi_cache_skip_auth \$cipi_cache_own_cookie_shop;' "$V" \
    && pass "the vhost skips on it, after Cipi's own four: neither served from the cache nor kept in it" || fail "vhost: $(grep -n 'cache_bypass\|no_cache' "$V")"
for own in '$cipi_cache_skip_cookie ' '$cipi_cache_skip_uri ' '$cipi_cache_skip_args ' '$cipi_cache_skip_auth '; do grep -qF "fastcgi_cache_bypass \$cipi_cache_skip_cookie \$cipi_cache_skip_uri \$cipi_cache_skip_args \$cipi_cache_skip_auth" "$V" || fail "Cipi's own rule gone: ${own}"; done
pass "… Cipi's own rules all stay"

rc=0; out=$(cache shop cookies add 'pll_*,WooCommerce_recently_viewed' wmc_current_currency) || rc=$?
[[ $rc -eq 0 && "$(saved shop)" == '["wmc_current_currency","pll_*","WooCommerce_recently_viewed"]' ]] && pass "add more: commas or arguments, one already there kept once" || fail "add rc=${rc}: ${out} $(saved shop)"
grep -qF '"~*(^|;\s*)(wmc_current_currency|pll_[^=;]*|WooCommerce_recently_viewed)=" 1;' "$Z" && pass "… one rule for the three, the * as every name that starts so" || fail "zone: $(grep cookie -A3 "$Z")"
RULE=$(sed -n 's/^ *"~\*\(.*\)" 1;$/\1/p' <<< "$(awk '/own_cookie_shop/ { f = 1; next } f && /^}/ { exit } f' "$Z")")
ck_skipped() { perl -e 'my ($re, $s) = @ARGV; exit(($s =~ /$re/i) ? 0 : 1)' "$RULE" "$1"; }
for c in 'wmc_current_currency=EUR' 'a=1; wmc_current_currency=EUR' 'a=1;wmc_current_currency=EUR' 'WMC_CURRENT_CURRENCY=EUR' 'pll_language=it' 'pll_=x' 'x=1; pll_anything-else=1' 'woocommerce_recently_viewed=12|13'; do
    ck_skipped "$c" || fail "not skipped: ${c}"
done
pass "skipped: the cookie alone, after another, any case; any name that starts with pll_"
for c in '' 'a=1' 'xwmc_current_currency=EUR' 'wmc_current_currency_old=EUR' 'a=wmc_current_currency' 'a=wmc_current_currency=1' 'pl_language=it' 'apll_language=it' 'a=pll_x=1' '_ga=GA1.1; cookie_notice=1'; do
    ck_skipped "$c" && fail "skipped, should not be: ${c}"
done
pass "not skipped: no cookie, another one, a longer name, the name as a value"
jq -e '.cookies == ["wmc_current_currency","pll_*","WooCommerce_recently_viewed"] and .cookies_max == 20 and .exclude == []' <<< "$(cachej shop --json)" >/dev/null \
    && pass "cipi cache <app> --json: cookies, cookies_max" || fail "status json: $(cachej shop --json | jq -c '{cookies, cookies_max}')"
jq -e '.cookies == ["wmc_current_currency","pll_*","WooCommerce_recently_viewed"] and .cookies_max == 20' <<< "$(bash -c "$CH cache_status_own_json shop" 2>/dev/null)" >/dev/null \
    && pass "… and in what the app's own user reads (cipi-cache-clear <app> --status)" || fail "own json"
grep -q 'Never cached with one of its cookies: wmc_current_currency pll_\* WooCommerce_recently_viewed' <<< "$(cache shop)" && pass "cipi cache <app>: says them" || fail "status: $(cache shop)"
if [[ -n "$REAL_NGINX" ]]; then
    printf 'pid %s/n.pid; error_log %s/n.err; events {} http { access_log off; include %s/confd/*.conf; }\n' "$CG" "$CG" "$CG" > "$CG/real.conf"
    "$REAL_NGINX" -t -c "$CG/real.conf" >/dev/null 2>&1 && pass "a real nginx takes the maps and the zone (nginx -t)" || fail "real nginx: $("$REAL_NGINX" -t -c "$CG/real.conf" 2>&1 | head -3)"
fi

echo "--- remove, set, and what is refused"
rc=0; out=$(cache shop cookies remove 'pll_*') || rc=$?
[[ $rc -eq 0 && "$(saved shop)" == '["wmc_current_currency","WooCommerce_recently_viewed"]' ]] && ! grep -q 'pll_' "$Z" && pass "remove one: gone from the settings and from the map" || fail "remove rc=${rc}: ${out}"
out=$(cache shop cookies remove nothere)
grep -q 'Not in the list' <<< "$out" && pass "remove one that is not there: says so" || fail "remove nothere: ${out}"
rc=0; out=$(cache shop cookies set currency lang) || rc=$?
[[ $rc -eq 0 && "$(saved shop)" == '["currency","lang"]' ]] && grep -qF '(currency|lang)=' "$Z" && pass "set: the whole list" || fail "set rc=${rc}: ${out}"
cp "$CG/apps.json" "$CG/apps.before"; cp "$Z" "$CG/zone.before"
for bad in '*' 'a b' 'a;b' 'na.me' 'x=1' '$(id)' 'a|b'; do
    rc=0; out=$(cache shop cookies add "$bad") || rc=$?
    [[ $rc -ne 0 ]] && cmp -s "$CG/apps.json" "$CG/apps.before" && cmp -s "$Z" "$CG/zone.before" || fail "not refused: ${bad} (rc=${rc}) ${out}"
done
pass "refused, nothing written: * alone, a space, ; . = \$( |"
grep -q "every cookie" <<< "$(cache shop cookies add '*')" && pass "* alone: says it would be every cookie" || fail "star"
many=$(printf 'c%s,' {1..21})
rc=0; out=$(cache shop cookies set "$many") || rc=$?
[[ $rc -ne 0 ]] && grep -q '20 at most' <<< "$out" && cmp -s "$CG/apps.json" "$CG/apps.before" && pass "21 cookies: refused, 20 at most" || fail "max rc=${rc}: ${out}"
touch "$CG/refuse-after"
rc=0; out=$(cache shop cookies add other_one) || rc=$?
rm -f "$CG/refuse-after"
[[ $rc -ne 0 ]] && grep -q 'nginx refused the configuration' <<< "$out" && [[ "$(saved shop)" == '["currency","lang"]' ]] && cmp -s "$Z" "$CG/zone.before" \
    && pass "nginx refuses: the settings, the zone and the vhost go back as they were" || fail "refused rc=${rc}: ${out} $(saved shop)"
rc=0; out=$(cache shop cookies remove --all) || rc=$?
[[ $rc -eq 0 && "$(saved shop)" == '[]' ]] && ! grep -q 'own_cookie' "$Z" "$V" && grep -q "Cipi's own rules stay" <<< "$out" && pass "remove --all: no map, no variable in the vhost, and Cipi's own rules stay" || fail "remove all rc=${rc}: ${out}"
out=$(cache spa cookies add x 2>&1) && fail "a Node app took a cookie" || pass "a Node app: refused (no page cache for it)"
rc=0; cache fast on >/dev/null; out=$(cache fast cookies add currency) || rc=$?
[[ $rc -eq 0 ]] && grep -q 'proxy_cache_bypass .*\$cipi_cache_own_cookie_fast \$http_upgrade;' "$CG/sites/fast" && pass "an Octane app: the same, in its proxy cache" || fail "octane rc=${rc}: $(grep -n proxy_cache_bypass "$CG/sites/fast")"
grep -q 'cookies \[add|remove|set <name>…\]' "${LIB}/cache.sh" && pass "the usage of cipi cache names cookies" || fail "usage"

echo "--- migration 6.0.0: the maps"
MG="${TMP}/mig"
mkdir -p "$MG/bin" "$MG/cfg" "$MG/log" "$MG/confd" "$MG/root"
cat > "$MG/bin/nginx" <<EOF
#!/bin/bash
echo "nginx \$*" >> "$MG/calls.log"
[[ "\${1:-}" == "-t" && -f "$MG/refuse" ]] && { echo 'nginx: [emerg] unknown directive' >&2; exit 1; }
# refuse-after: only the new maps are refused (the migration's own).
[[ "\${1:-}" == "-t" && -f "$MG/refuse-after" ]] && grep -qsF '((wp/)?(wp-admin' "$MG/confd/cipi-cache-maps.conf" && { echo 'nginx: [emerg] bad map' >&2; exit 1; }
exit 0
EOF
printf '%s\n' '#!/bin/bash' "echo \"systemctl \$*\" >> '$MG/calls.log'" > "$MG/bin/systemctl"
# install: the real one, unless no-write — then only folders (install -d). From #649 (Davide Prevosto).
REAL_INSTALL=$(command -v install)
cat > "$MG/bin/install" <<EOF
#!/bin/bash
if [[ -f "$MG/no-write" && " \$* " != *" -d "* ]]; then echo "install: cannot write" >> "$MG/calls.log"; exit 1; fi
exec "$REAL_INSTALL" "\$@"
EOF
chmod +x "$MG/bin/nginx" "$MG/bin/systemctl" "$MG/bin/install"
F="$MG/confd/cipi-cache-maps.conf"
# The maps as 5.34 wrote them: the same text, with the rule and its comment of then.
printf '%s\n' "$MAPS" | sed -e 's#"~\*^/((wp/)?(wp-admin(/|\$)|wp-login\\.php|wp-cron\\.php|xmlrpc\\.php|wp-comments-post\\.php)|wp-json(/|\$)|cipi/)" 1;#"~*^/(wp-admin(/|$)|wp-login\\.php|wp-cron\\.php|xmlrpc\\.php|wp-comments-post\\.php|wp-json(/|$)|cipi/)" 1;#' \
    -e '/^# Back offices, and what must reach PHP every time\./{N;N;s/.*/# Back offices, and what must reach PHP every time./;}' > "$MG/old"
grep -qF '"~*^/(wp-admin(/|$)|wp-login\.php|wp-cron\.php|xmlrpc\.php|wp-comments-post\.php|wp-json(/|$)|cipi/)" 1;' "$MG/old" && ! grep -q 'Bedrock' "$MG/old" && pass "the maps of 5.34 made for the test" || fail "old maps: $(grep -n 'wp-admin' "$MG/old")"
printf '%s\n' "$MAPS" > "$MG/new"
[[ "$(diff "$MG/old" "$MG/new" | grep -c '^[<>]')" == 6 ]] && pass "… they differ from the new ones by the rule and its comment only" || fail "diff: $(diff "$MG/old" "$MG/new")"
setup() {   # [old|none|new]
    rm -rf "$MG/confd" "$MG/calls.log" "$MG/refuse" "$MG/refuse-after" "$MG/no-write" "$MG/log" "$MG/before"; mkdir -p "$MG/confd" "$MG/log"
    case "${1:-old}" in old) cp -p "$MG/old" "$F" ;; new) cp -p "$MG/new" "$F" ;; esac
    printf 'fastcgi_cache_path /x levels=1:2 keys_zone=cipi_blog:10m max_size=256m inactive=3600s use_temp_path=off;\n' > "$MG/confd/cipi-cache-blog.conf"
    cp -Rp "$MG/confd" "$MG/before"
}
migrate() {   # as self-update runs a migration: a child bash under set -euo pipefail
    env -i PATH="$MG/bin:$(dirname "$BASH"):/usr/local/bin:/usr/bin:/bin" HOME="$MG" \
        CIPI_LIB="${CIPI_LIB_T:-$LIB}" CIPI_CONFIG="$MG/cfg" CIPI_LOG="$MG/log" \
        CACHE_CONF_DIR="$MG/confd" CACHE_ROOT="$MG/root" CIPI_LOGROTATE_D="$MG/logrotate.d" \
        "$BASH" -c 'set -euo pipefail; "$0" "$1"' "$BASH" "$M" 2>&1
}
calls() { grep -c "$1" "$MG/calls.log" 2>/dev/null || true; }

setup
out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && grep -q 'Migration 6.0.0 complete' <<< "$out" && pass "runs to the end, exit 0" || fail "rc=${rc}: ${out}"
cmp -s "$MG/new" "$F" && pass "the maps written again: what cache.sh writes, byte for byte" || fail "maps: $(diff "$MG/new" "$F")"
cmp -s "$MG/before/cipi-cache-blog.conf" "$MG/confd/cipi-cache-blog.conf" && pass "an app's zone: not touched" || fail "zone changed"
[[ "$(calls 'nginx -t')" == 2 && "$(calls 'systemctl reload nginx')" == 1 && "$(tail -n 1 "$MG/calls.log")" == 'systemctl reload nginx' ]] \
    && pass "nginx -t before and after, then one reload" || fail "calls: $(cat "$MG/calls.log")"
grep -q '/wp/wp-admin/' <<< "$out" && pass "says what changed" || fail "output: ${out}"
grep -q 'MIGRATION 6.0.0: page cache maps' "$MG/log/cipi.log" 2>/dev/null && pass "the log says it" || fail "log: $(cat "$MG/log/cipi.log" 2>/dev/null)"
: > "$MG/calls.log"
out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && grep -q 'the maps are current' <<< "$out" && [[ ! -s "$MG/calls.log" ]] && pass "run again: the maps are current, nginx not asked, no reload" || fail "again rc=${rc}: ${out} / $(cat "$MG/calls.log")"
setup none
out=$(migrate); rc=$?
[[ $rc -eq 0 && ! -e "$F" ]] && grep -q 'no maps on this server' <<< "$out" && [[ ! -s "$MG/calls.log" ]] && pass "a server where no app had its cache on: no maps written, nothing reloaded" || fail "none rc=${rc}: ${out}"
setup; touch "$MG/refuse"
out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && cmp -s "$MG/old" "$F" && [[ "$(calls 'systemctl reload')" == 0 ]] && grep -q 'nginx -t fails before' <<< "$out" && pass "nginx failing already: nothing written, no reload, the update goes on" || fail "refuse rc=${rc}: ${out}"
setup; touch "$MG/refuse-after"
out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && cmp -s "$MG/old" "$F" && [[ "$(calls 'systemctl reload')" == 0 ]] && grep -q 'put back as they were' <<< "$out" && pass "nginx refuses the new maps: put back as they were, no reload, the update goes on" || fail "refuse-after rc=${rc}: ${out}"
# Three more from #649 (Davide Prevosto): a link, a write that fails, no cache.sh.
setup; rm -f "$F"; ln -s "$MG/old" "$F"
out=$(migrate); rc=$?
[[ $rc -eq 0 && -L "$F" ]] && cmp -s "$MG/old" "$F" && [[ ! -s "$MG/calls.log" ]] && grep -q 'is a link — not followed' <<< "$out" \
    && pass "maps that are a link: not followed, not touched, said so, the update goes on" || fail "link rc=${rc}: ${out}"
# The write itself fails (a full disk, a read-only /etc): install makes the folder, then cannot copy the file.
setup; touch "$MG/no-write"
out=$(migrate); rc=$?; rm -f "$MG/no-write"
[[ $rc -eq 0 ]] && diff -r "$MG/before" "$MG/confd" >/dev/null && grep -q "could not write ${F} — left as it was" <<< "$out" && [[ "$(calls 'systemctl reload')" == 0 ]] \
    && grep -q 'install: cannot write' "$MG/calls.log" && pass "maps it cannot write: left as they were, no reload, the update goes on" || fail "unwritable rc=${rc}: ${out} $(cat "$MG/calls.log" 2>/dev/null)"
setup; rm -rf "$MG/lib"; cp -R "$LIB" "$MG/lib"; rm -f "$MG/lib/cache.sh"
out=$(CIPI_LIB_T="$MG/lib" migrate); rc=$?
[[ $rc -eq 0 ]] && diff -r "$MG/before" "$MG/confd" >/dev/null && grep -q 'cache.sh could not be read' <<< "$out" && [[ ! -s "$MG/calls.log" ]] \
    && pass "no cache.sh to read: nothing touched, the update goes on" || fail "no cache.sh rc=${rc}: ${out}"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
