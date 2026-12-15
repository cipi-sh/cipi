#!/bin/bash
# Cipi 5.33.0 — which cookies are a session, for the page cache (#639).
#  Laravel's framework fallback names the session cookie <app>_session; the
#  Laravel skeleton since Laravel 11, and Acorn (Sage, Radicle), name it
#  <app>-session (laravel-session). A request with either is a session:
#  never served from the cache, never stored in it. sbjs_session is not:
#  WooCommerce's order attribution sets it in JavaScript for every visitor.
#  - the cookie map, read as nginx reads it (PCRE, case-insensitive: ~*),
#    on real Cookie headers;
#  - migration 5.33.0 (its second part), run for real as self-update runs it: the maps written
#    again only where they are and only when they differ; nginx -t before
#    anything is written and before the reload, the maps put back when it
#    refuses; it never fails the update.
# nginx and systemctl are stubs; cache.sh is real. perl stands in for PCRE.
# Run from repo root: bash tests/verify-cache-acorn-session.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
M="${LIB}/migrations/5.33.0.sh"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== The page cache: <app>-session is a session, sbjs_session is not ==="
command -v perl >/dev/null 2>&1 || { echo "  (perl not installed)"; exit 1; }
bash -n "${LIB}/cache.sh" && pass "cache.sh parses" || fail "cache.sh parse"
bash -n "$M" && pass "migration 5.33.0 parses" || fail "migration 5.33.0 parse"

echo "--- the cookie map"
MAPS=$(bash -c 'source "$1/cache.sh" 2>/dev/null; _cache_maps_text' _ "$LIB")
# Every pattern of map $http_cookie $cipi_cache_skip_cookie that answers 1.
mapfile -t RULES < <(awk '/^map \$http_cookie \$cipi_cache_skip_cookie/ { f = 1; next } f && /^}/ { exit } f && /"~\*/ { print }' <<< "$MAPS" | sed -E 's/^ *"~\*(.*)" 1;$/\1/')
(( ${#RULES[@]} == 2 )) && pass "two cookie rules" || fail "cookie rules: ${#RULES[@]}"
skipped() {   # <Cookie header> — 0 when a rule matches, as nginx's ~* does
    local r
    for r in "${RULES[@]}"; do
        perl -e 'my ($re, $s) = @ARGV; exit(($s =~ /$re/i) ? 0 : 1)' "$r" "$1" && return 0
    done
    return 1
}
for c in 'laravel-session=x' 'a=1; laravel-session=x' 'a=1;laravel-session=x' 'radicle-session=x' 'my-site-session=x' 'Laravel-Session=x' \
         'laravel_session=x' 'a=1; laravel_session=x' 'XSRF-TOKEN=t; laravel-session=x' 'wordpress_logged_in_abc=x' 'wp_woocommerce_session_abc=x' 'PHPSESSID=x' \
         'remember_web_59ba36addc2b2f9401580f014c7f58ea4e30989d=x' '_session=x' \
         'a=1; sbjs_session=x; laravel-session=y' 'sbjs_session=x; laravel_session=y' 'sbjs_session=x; wordpress_logged_in_1=y' 'sbjs_session=x;PHPSESSID=y'; do
    skipped "$c" || fail "not skipped: ${c}"
done
pass "skipped: laravel-session, radicle-session, <app>-session (any case, any place), what was before (laravel_session, wordpress_logged_in_, PHPSESSID…), and a session after sbjs_session"
for c in 'foo=laravel-session' 'foo=laravel-session=x' 'xlaravel-sessionx=1' 'laravel-sessions=1' 'session=x' 'laravel.session=x' 'a=1; session_id=x' \
         'XSRF-TOKEN=t' '_ga=GA1.1.1; _gid=GA1.1.2' 'wp-settings-1=x' 'cookie_notice_accepted=true' '' \
         'sbjs_session=pgs%3D1%7C%7C%7Ccpg%3Dhttps%3A%2F%2Fshop.test%2F' 'a=1; sbjs_session=x' 'a=1;sbjs_session=x' 'a=1;   sbjs_session=x' 'SBJS_SESSION=x' \
         'sbjs_migrations=1418474375998%3D1; sbjs_current_add=fd%3D2026-12-12; sbjs_first_add=fd%3D2026-12-12; sbjs_current=typ%3Dtypein; sbjs_first=typ%3Dtypein; sbjs_udata=vst%3D1; sbjs_session=pgs%3D1'; do
    skipped "$c" && fail "skipped, should not be: ${c}"
done
pass "not skipped: a value (foo=laravel-session), a longer name (xlaravel-sessionx, laravel-sessions), session alone, XSRF-TOKEN, analytics, wp-settings-, WooCommerce's sbjs_ cookies (sbjs_session anywhere, any case, any spaces)"
grep -qF '"~*(^|;\s*)(?!sbjs_session=)(PHPSESSID|remember_web_[a-z0-9]*|[a-z0-9_-]*[_-]session)=" 1;' <<< "$MAPS" && pass "the rule: [a-z0-9_-]*[_-]session=, not sbjs_session=" || fail "rule: ${RULES[*]}"

echo "--- migration 5.33.0: the maps"
MG="${TMP}/mig"
mkdir -p "$MG/bin" "$MG/cfg" "$MG/log" "$MG/confd" "$MG/root"
cat > "$MG/bin/nginx" <<EOF
#!/bin/bash
echo "nginx \$*" >> "$MG/calls.log"
[[ "\${1:-}" == "-t" && -f "$MG/refuse" ]] && { echo 'nginx: [emerg] unknown directive' >&2; exit 1; }
# refuse-after: only the new maps are refused (the migration's own).
[[ "\${1:-}" == "-t" && -f "$MG/refuse-after" ]] && grep -qsF '[_-]session)=' "$MG/confd/cipi-cache-maps.conf" && { echo 'nginx: [emerg] bad map' >&2; exit 1; }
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
# The maps as 5.32 wrote them: the same text, with the rule and its comment of then.
printf '%s\n' "$MAPS" | sed -e 's/\[a-z0-9_-\]\*\[_-\]session)=/[a-z0-9_-]*_session)=/' -e 's/(?!sbjs_session=)//' \
    -e "/^# A session or a login:/{N;N;s/.*/# A session or a login: WordPress, WooCommerce, PHP's own session, Laravel./;}" > "$MG/old"
grep -qF '|;\s*)(PHPSESSID|remember_web_[a-z0-9]*|[a-z0-9_-]*_session)=" 1;' "$MG/old" && ! grep -q '<app>-session\|sbjs' "$MG/old" && pass "the maps of 5.32 made for the test" || fail "old maps: $(grep -n session "$MG/old")"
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
        CACHE_CONF_DIR="$MG/confd" CACHE_ROOT="$MG/root" CIPI_LOGROTATE_D="$MG/logrotate.d" \
        "$BASH" -c 'set -euo pipefail; "$0" "$1"' "$BASH" "$M" 2>&1
}

rm -rf "${MG:?}/before"; setup
out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && grep -q 'Migration 5.33.0 complete' <<< "$out" && pass "runs to the end, exit 0" || fail "rc=${rc}: ${out}"
cmp -s "$MG/new" "$F" && pass "the maps written again: what cache.sh writes, byte for byte" || fail "maps: $(diff "$MG/new" "$F")"
cmp -s "$MG/before/cipi-cache-blog.conf" "$MG/confd/cipi-cache-blog.conf" && pass "an app's zone: not touched" || fail "zone changed"
[[ "$(grep -c 'nginx -t' "$MG/calls.log")" == 2 ]] && [[ "$(grep -c 'systemctl reload nginx' "$MG/calls.log")" == 1 ]] && [[ "$(tail -n 1 "$MG/calls.log")" == 'systemctl reload nginx' ]] \
    && pass "nginx -t before and after, then one reload" || fail "calls: $(cat "$MG/calls.log")"
grep -q '<app>-session' <<< "$out" && pass "says what changed" || fail "output: ${out}"
grep -q 'MIGRATION 5.33.0: page cache maps' "$MG/log/cipi.log" && pass "the log says it" || fail "log: $(cat "$MG/log/cipi.log" 2>/dev/null)"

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
