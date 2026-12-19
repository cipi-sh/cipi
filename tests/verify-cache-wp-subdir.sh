#!/bin/bash
# Cipi 6.0.0 — the paths that are never cached, with WordPress in /wp/ (#646).
#  By Davide Prevosto (cipi-sh/cipi#649); the migration that writes the maps again is 6.0.0's, tested in
#  verify-cache-cookies.sh.
#  Bedrock and Radicle keep WordPress in /wp/: /wp/wp-admin/, /wp/wp-login.php,
#  /wp/wp-cron.php, /wp/xmlrpc.php, /wp/wp-comments-post.php. The URI map
#  matched them at the root only; it matches them in /wp/ too, and nothing
#  it matched before is lost.
#  - the URI map, read as nginx reads it (PCRE, case-insensitive: ~*), on
#    real request URIs;
#  - `cipi cache <app> exclude` says it.
# cache.sh is real. perl stands in for PCRE.
# Run from repo root: bash tests/verify-cache-wp-subdir.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== The page cache: WordPress's own paths in /wp/ are never cached ==="
command -v perl >/dev/null 2>&1 || { echo "  (perl not installed)"; exit 1; }
bash -n "${LIB}/cache.sh" && pass "cache.sh parses" || fail "cache.sh parse"

echo "--- the URI map"
MAPS=$(bash -c 'source "$1/cache.sh" 2>/dev/null; _cache_maps_text' _ "$LIB")
# Every pattern of map $request_uri $cipi_cache_skip_uri that answers 1.
mapfile -t RULES < <(awk '/^map \$request_uri \$cipi_cache_skip_uri/ { f = 1; next } f && /^}/ { exit } f && /"~\*/ { print }' <<< "$MAPS" | sed -E 's/^ *"~\*(.*)" 1;$/\1/')
(( ${#RULES[@]} == 1 )) && pass "one URI rule" || fail "URI rules: ${#RULES[@]}"
skipped() {   # <request URI> — 0 when a rule matches, as nginx's ~* does
    local r
    for r in "${RULES[@]}"; do
        perl -e 'my ($re, $s) = @ARGV; exit(($s =~ /$re/i) ? 0 : 1)' "$r" "$1" && return 0
    done
    return 1
}
# At the root: every path the rule matched before, still matched.
for u in /wp-admin /wp-admin/ /wp-admin/edit.php '/wp-admin/admin-ajax.php?action=x' /wp-login.php '/wp-login.php?action=lostpassword' \
         /wp-cron.php '/wp-cron.php?doing_wp_cron=1' /xmlrpc.php /wp-comments-post.php /wp-json /wp-json/ /wp-json/wp/v2/posts \
         /cipi/ /cipi/health /WP-ADMIN/ /Wp-Login.php; do
    skipped "$u" || fail "not skipped: ${u}"
done
pass "at the root, as before: /wp-admin, wp-login.php, wp-cron.php, xmlrpc.php, wp-comments-post.php, /wp-json, /cipi/ (any case)"
# In /wp/: Bedrock, Radicle.
for u in /wp/wp-admin /wp/wp-admin/ /wp/wp-admin/edit.php '/wp/wp-admin/admin-ajax.php?action=x' /wp/wp-admin/install.php \
         /wp/wp-login.php '/wp/wp-login.php?redirect_to=x' /wp/wp-cron.php '/wp/wp-cron.php?doing_wp_cron=1' /wp/xmlrpc.php \
         /wp/wp-comments-post.php /WP/WP-ADMIN/ /Wp/wp-login.php; do
    skipped "$u" || fail "not skipped: ${u}"
done
pass "in /wp/ (Bedrock, Radicle): /wp/wp-admin, /wp/wp-login.php, /wp/wp-cron.php, /wp/xmlrpc.php, /wp/wp-comments-post.php (any case)"
# Pages: never matched, before or after.
for u in / /about/ /wp /wp/ /wp/index.php /wp-content/uploads/a.jpg /wp/wp-content/themes/x/style.css /wp/wp-includes/js/jquery.js \
         /wp-adminx /wp/wp-adminx /wp-admin.html /wp/wp-json /wp/wp-json/wp/v2/posts /blog/wp-admin/ /blog/wp/wp-login.php /wpx/wp-admin/ \
         /wp//wp-admin/ /cipi /cipix/ /wp/cipi/ /shop/wp-login.php /my-wp-login.php /news/wp-json; do
    skipped "$u" && fail "skipped, should not be: ${u}"
done
pass "not skipped: pages, /wp/ alone, assets in /wp/, a longer folder (/wp-adminx), /wp/wp-json (REST is at the root), another folder (/blog/wp-admin/)"
grep -qF '"~*^/((wp/)?(wp-admin(/|$)|wp-login\.php|wp-cron\.php|xmlrpc\.php|wp-comments-post\.php)|wp-json(/|$)|cipi/)" 1;' <<< "$MAPS" \
    && pass "the rule: an optional wp/ before WordPress's own files" || fail "rule: ${RULES[*]}"

echo "--- cipi cache <app> exclude"
out=$(bash -c 'source "$1/common.sh" 2>/dev/null; source "$1/cache.sh" 2>/dev/null; cache_excludes() { :; }; cache_enabled() { return 0; }; _cache_exclude_show blog' _ "$LIB" 2>&1 | sed 's/\x1b\[[0-9;]*m//g')
grep -qF '/wp-comments-post.php  (in /wp/ too: Bedrock, Radicle)  /wp-json  /cipi/' <<< "$out" && pass "the list says /wp/ (Bedrock, Radicle)" || fail "list: ${out}"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
(( FAIL == 0 ))
