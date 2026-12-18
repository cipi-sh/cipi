#!/bin/bash
# Cipi 5.34.1 — the paths that are never cached, with WordPress in /wp/ (#646).
#  Bedrock and Radicle keep WordPress in /wp/: /wp/wp-admin/, /wp/wp-login.php,
#  /wp/wp-cron.php, /wp/xmlrpc.php, /wp/wp-comments-post.php. The URI map
#  matched them at the root only; it matches them in /wp/ too, and nothing
#  it matched before is lost.
#  - the URI map, read as nginx reads it (PCRE, case-insensitive: ~*), on
#    real request URIs;
#  - `cipi cache <app> exclude` says it;
#  - migration 5.34.1, run for real as self-update runs it: the maps written
#    again only where they are and only when they differ; nginx -t before
#    anything is written and before the reload, the maps put back when it
#    refuses; it never fails the update.
# nginx and systemctl are stubs; cache.sh is real. perl stands in for PCRE.
# Run from repo root: bash tests/verify-cache-wp-subdir.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
M="${LIB}/migrations/5.34.1.sh"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== The page cache: WordPress's own paths in /wp/ are never cached ==="
command -v perl >/dev/null 2>&1 || { echo "  (perl not installed)"; exit 1; }
bash -n "${LIB}/cache.sh" && pass "cache.sh parses" || fail "cache.sh parse"
bash -n "$M" && pass "migration 5.34.1 parses" || fail "migration 5.34.1 parse"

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
grep -qF '/wp-comments-post.php  (and in /wp/: Bedrock, Radicle)  /wp-json  /cipi/' <<< "$out" && pass "the list says /wp/ (Bedrock, Radicle)" || fail "list: ${out}"

echo "--- migration 5.34.1: the maps"
MG="${TMP}/mig"
mkdir -p "$MG/bin" "$MG/cfg" "$MG/log" "$MG/confd" "$MG/root"
cat > "$MG/bin/nginx" <<EOF
#!/bin/bash
echo "nginx \$*" >> "$MG/calls.log"
[[ "\${1:-}" == "-t" && -f "$MG/refuse" ]] && { echo 'nginx: [emerg] unknown directive' >&2; exit 1; }
# refuse-after: only the new maps are refused (the migration's own).
[[ "\${1:-}" == "-t" && -f "$MG/refuse-after" ]] && grep -qsF '(wp/)?' "$MG/confd/cipi-cache-maps.conf" && { echo 'nginx: [emerg] bad map' >&2; exit 1; }
exit 0
EOF
cat > "$MG/bin/systemctl" <<EOF
#!/bin/bash
echo "systemctl \$*" >> "$MG/calls.log"
EOF
# install: the real one, unless no-write — then only folders (install -d).
REAL_INSTALL=$(command -v install)
cat > "$MG/bin/install" <<EOF
#!/bin/bash
if [[ -f "$MG/no-write" && " \$* " != *" -d "* ]]; then echo "install: cannot write" >> "$MG/calls.log"; exit 1; fi
exec "$REAL_INSTALL" "\$@"
EOF
chmod +x "$MG/bin/nginx" "$MG/bin/systemctl" "$MG/bin/install"
F="$MG/confd/cipi-cache-maps.conf"
# The maps as 5.34.0 wrote them: the same text, with the rule and its comment of then.
printf '%s\n' "$MAPS" | sed -e 's#\^/((wp/)?(wp-admin(/|\$)|wp-login\\.php|wp-cron\\.php|xmlrpc\\.php|wp-comments-post\\.php)|wp-json#^/(wp-admin(/|$)|wp-login\\.php|wp-cron\\.php|xmlrpc\\.php|wp-comments-post\\.php|wp-json#' \
    -e "/^# Back offices, and what must reach PHP every time/{N;N;s/.*/# Back offices, and what must reach PHP every time./;}" > "$MG/old"
grep -qF '"~*^/(wp-admin(/|$)|wp-login\.php|wp-cron\.php|xmlrpc\.php|wp-comments-post\.php|wp-json(/|$)|cipi/)" 1;' "$MG/old" && ! grep -q 'wp/)?\|Bedrock' "$MG/old" \
    && pass "the maps of 5.34.0 made for the test" || fail "old maps: $(grep -n -A3 'Back offices' "$MG/old")"
printf '%s\n' "$MAPS" > "$MG/new"
[[ "$(diff "$MG/old" "$MG/new" | grep -c '^[<>]')" == 6 ]] && pass "…they differ from the new ones by the rule and its comment only" || fail "diff: $(diff "$MG/old" "$MG/new")"
setup() {   # [old|none]
    rm -rf "$MG/confd" "$MG/calls.log" "$MG/refuse" "$MG/refuse-after" "$MG/log"; mkdir -p "$MG/confd" "$MG/log"
    [[ "${1:-old}" == old ]] && cp -p "$MG/old" "$F"
    printf 'fastcgi_cache_path /x levels=1:2 keys_zone=cipi_blog:10m max_size=256m inactive=3600s use_temp_path=off;\n' > "$MG/confd/cipi-cache-blog.conf"
    cp -Rp "$MG/confd" "$MG/before"
}
migrate() {   # as self-update runs a migration: a child bash under set -euo pipefail
    # The bash running this test (not the system's: bash 3.2 on macOS).
    env -i PATH="$MG/bin:$(dirname "$BASH"):/usr/local/bin:/usr/bin:/bin" HOME="$MG" \
        CIPI_LIB="${CIPI_LIB_T:-$LIB}" CIPI_CONFIG="$MG/cfg" CIPI_LOG="$MG/log" \
        CACHE_CONF_DIR="$MG/confd" CACHE_ROOT="$MG/root" \
        "$BASH" -c 'set -euo pipefail; "$0" "$1"' "$BASH" "$M" 2>&1
}

rm -rf "${MG:?}/before"; setup
out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && grep -q 'Migration 5.34.1 complete' <<< "$out" && pass "runs to the end, exit 0" || fail "rc=${rc}: ${out}"
cmp -s "$MG/new" "$F" && pass "the maps written again: what cache.sh writes, byte for byte" || fail "maps: $(diff "$MG/new" "$F")"
cmp -s "$MG/before/cipi-cache-blog.conf" "$MG/confd/cipi-cache-blog.conf" && pass "an app's zone: not touched" || fail "zone changed"
[[ "$(grep -c 'nginx -t' "$MG/calls.log")" == 2 ]] && [[ "$(grep -c 'systemctl reload nginx' "$MG/calls.log")" == 1 ]] && [[ "$(tail -n 1 "$MG/calls.log")" == 'systemctl reload nginx' ]] \
    && pass "nginx -t before and after, then one reload" || fail "calls: $(cat "$MG/calls.log")"
grep -q '/wp/wp-admin' <<< "$out" && pass "says what changed" || fail "output: ${out}"
grep -q 'MIGRATION 5.34.1: page cache maps (WordPress in /wp/)' "$MG/log/cipi.log" && pass "the log says it" || fail "log: $(cat "$MG/log/cipi.log" 2>/dev/null)"

cp -p "$F" "$MG/after1"; : > "$MG/calls.log"
out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && cmp -s "$MG/after1" "$F" && grep -q 'the maps are current' <<< "$out" && pass "run again: exit 0, the same file" || fail "second run: rc=${rc} ${out}"
[[ ! -s "$MG/calls.log" ]] && pass "…no nginx -t, no reload: nothing changed" || fail "second run called: $(cat "$MG/calls.log")"
rm -f "$MG/after1"

rm -rf "$MG/before"; setup none
out=$(migrate); rc=$?
[[ $rc -eq 0 && ! -e "$F" ]] && grep -q 'no maps on this server' <<< "$out" && [[ ! -s "$MG/calls.log" ]] \
    && pass "no maps (no app had its cache on): none written, nginx not touched, exit 0" || fail "no maps: rc=${rc} ${out}"

rm -rf "$MG/before"; setup; rm -f "$F"; ln -s "$MG/old" "$F"
out=$(migrate); rc=$?
[[ $rc -eq 0 && -L "$F" ]] && cmp -s "$MG/old" "$F" && [[ ! -s "$MG/calls.log" ]] && pass "maps that are a link: not followed, not touched, exit 0" || fail "link: rc=${rc} ${out}"

rm -rf "$MG/before"; setup; touch "$MG/refuse-after"
out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && diff -r "$MG/before" "$MG/confd" >/dev/null && grep -q 'nginx -t refused the new page cache maps — put back as they were' <<< "$out" \
    && pass "nginx -t refuses the new maps: put back byte for byte, exit 0" || fail "refused: rc=${rc} ${out} $(diff -r "$MG/before" "$MG/confd")"
! grep -q reload "$MG/calls.log" && pass "…and nginx not reloaded" || fail "reloaded after a refusal"

rm -rf "$MG/before"; setup; touch "$MG/refuse"
out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && diff -r "$MG/before" "$MG/confd" >/dev/null && grep -q 'nginx -t fails before the maps are written' <<< "$out" && ! grep -q reload "$MG/calls.log" \
    && pass "nginx -t already failing: nothing written, no reload, exit 0" || fail "broken before: rc=${rc} ${out}"

# The write itself fails (a full disk, a read-only /etc): install makes the
# folder, then cannot copy the file — as root too.
rm -rf "$MG/before"; setup; touch "$MG/no-write"
out=$(migrate); rc=$?; rm -f "$MG/no-write"
[[ $rc -eq 0 ]] && diff -r "$MG/before" "$MG/confd" >/dev/null && grep -q "WARNING: could not write ${F} — left as it was" <<< "$out" && ! grep -q reload "$MG/calls.log" \
    && grep -q 'install: cannot write' "$MG/calls.log" && pass "maps it cannot write: left as they were, no reload, exit 0" || fail "unwritable: rc=${rc} ${out} $(cat "$MG/calls.log" 2>/dev/null)"

rm -rf "$MG/before"; setup; rm -rf "$MG/lib"; cp -R "$LIB" "$MG/lib"; rm -f "$MG/lib/cache.sh"
out=$(CIPI_LIB_T="$MG/lib" migrate); rc=$?
[[ $rc -eq 0 ]] && diff -r "$MG/before" "$MG/confd" >/dev/null && grep -q 'cache.sh could not be read' <<< "$out" \
    && pass "no cache.sh to read: exit 0, nothing touched" || fail "no cache.sh: rc=${rc} ${out}"

echo
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
