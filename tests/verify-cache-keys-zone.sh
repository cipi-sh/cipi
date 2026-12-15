#!/bin/bash
# Cipi 5.33.0 — the keys zone of an app's page cache grows with its size.
#  keys_zone was 10m whatever max_size: about 80,000 pages. Now 1 MB for every
#  100 MB of cache, 10 MB at least (the same as before up to 1g), 1 GB at 100g.
#  - _cache_keys_zone_mb, for every size `cipi cache <app> size` accepts;
#  - migration 5.33.0 (its first part), run for real as self-update runs it: only the zones of
#    the apps it changes for are written; nginx -t before the reload, the
#    zones put back when it refuses; it never fails the update.
# nginx and systemctl are stubs; the vault (plain JSON), jq and cache.sh are real.
# Run from repo root: bash tests/verify-cache-keys-zone.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
M="${LIB}/migrations/5.33.0.sh"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== The keys zone of a page cache grows with its size ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
bash -n "${LIB}/cache.sh" && pass "cache.sh parses" || fail "cache.sh parse"
bash -n "$M" && pass "migration 5.33.0 parses" || fail "migration 5.33.0 parse"

echo "--- _cache_keys_zone_mb"
kz() { bash -c 'source "$1/cache.sh" 2>/dev/null; _cache_keys_zone_mb "$2"' _ "$LIB" "$1"; }
for c in 16m:10 256m:10 1000m:10 1g:10 1099m:10 1100m:11 2g:20 2048m:20 10g:102 64g:655 100g:1024 102400m:1024; do
    [[ "$(kz "${c%%:*}")" == "${c##*:}" ]] || fail "keys of ${c%%:*}: $(kz "${c%%:*}"), not ${c##*:}"
done
pass "16m to 1g: 10m, as before; 1100m: 11m; 2g: 20m; 100g: 1024m"
[[ "$(kz '')" == 10 && "$(kz bogus)" == 10 ]] && pass "an unreadable size: 10m" || fail "unreadable size: $(kz '') $(kz bogus)"

echo "--- migration 5.33.0"
MG="${TMP}/mig"
mkdir -p "$MG/bin" "$MG/cfg" "$MG/log" "$MG/confd" "$MG/root"
printf 'user %s;\n' "$(id -un)" > "$MG/nginx.conf"
cat > "$MG/bin/nginx" <<EOF
#!/bin/bash
echo "nginx \$*" >> "$MG/calls.log"
[[ "\${1:-}" == "-t" && -f "$MG/refuse" ]] && { echo 'nginx: [emerg] unknown directive' >&2; exit 1; }
# refuse-after: only a zone larger than 10m is refused (the migration's own).
[[ "\${1:-}" == "-t" && -f "$MG/refuse-after" ]] && grep -qsE 'keys_zone=cipi_[a-z0-9]+:(1[1-9]|[2-9][0-9]|[0-9]{3,})m' "$MG"/confd/*.conf && { echo 'nginx: [emerg] could not build keys zone' >&2; exit 1; }
exit 0
EOF
cat > "$MG/bin/systemctl" <<EOF
#!/bin/bash
echo "systemctl \$*" >> "$MG/calls.log"
EOF
chmod +x "$MG/bin/nginx" "$MG/bin/systemctl"
# big 2g, mid 1100m, octane 3g (proxy), small 1g, the default (no size),
# off 5g but off, node 4g (no page cache for Node), gone 2g with no zone file.
cat > "$MG/apps.json" <<'EOF'
{"big":{"php":"8.5","page_cache":{"enabled":true,"size":"2g","ttl":"10m"}},
 "mid":{"php":"8.5","page_cache":{"enabled":true,"size":"1100m"}},
 "fast":{"php":"8.5","octane":"frankenphp","octane_port":"8101","page_cache":{"enabled":true,"size":"3g"}},
 "small":{"php":"8.5","page_cache":{"enabled":true,"size":"1g"}},
 "plain":{"php":"8.5","page_cache":{"enabled":true}},
 "off":{"php":"8.5","page_cache":{"enabled":false,"size":"5g"}},
 "spa":{"php":"8.5","runtime":"node","page_cache":{"enabled":true,"size":"4g"}},
 "gone":{"php":"8.5","page_cache":{"enabled":true,"size":"2g"}}}
EOF
zone() {   # <app> <kind> <size> — the zone as 5.32 wrote it, with a map of excluded paths
    printf '# Managed by Cipi (cipi cache %s) — rewritten with the app'"'"'s vhost.\n%s_cache_path %s/root/%s levels=1:2 keys_zone=cipi_%s:10m max_size=%s inactive=3600s use_temp_path=off;\n' \
        "$1" "$2" "$MG" "$1" "$1" "$3"
}
setup() {
    rm -rf "$MG/confd" "$MG/root" "$MG/calls.log" "$MG/refuse" "$MG/refuse-after" "$MG/log"; mkdir -p "$MG/confd" "$MG/root" "$MG/log"
    cp "$MG/apps.json" "$MG/cfg/apps.json"
    zone big fastcgi 2g > "$MG/confd/cipi-cache-big.conf"
    { zone mid fastcgi 1100m; printf '\nmap $request_uri $cipi_cache_skip_mid {\n    default 0;\n    "~*^/cart(?:/|$)" 1;\n}\n'; } > "$MG/confd/cipi-cache-mid.conf"
    zone fast proxy 3g > "$MG/confd/cipi-cache-fast.conf"
    zone small fastcgi 1g > "$MG/confd/cipi-cache-small.conf"
    zone plain fastcgi 256m > "$MG/confd/cipi-cache-plain.conf"
    zone off fastcgi 5g > "$MG/confd/cipi-cache-off.conf"
    zone spa fastcgi 4g > "$MG/confd/cipi-cache-spa.conf"
    jq '.mid.page_cache.exclude = ["/cart"]' "$MG/cfg/apps.json" > "$MG/a" && mv "$MG/a" "$MG/cfg/apps.json"
    cp -Rp "$MG/confd" "$MG/before"
}
migrate() {   # as self-update runs a migration: a child bash under set -euo pipefail
    env -i PATH="$MG/bin:/usr/local/bin:/usr/bin:/bin" HOME="$MG" \
        CIPI_LIB="${CIPI_LIB_T:-$LIB}" CIPI_CONFIG="$MG/cfg" CIPI_LOG="$MG/log" \
        CACHE_CONF_DIR="$MG/confd" CACHE_ROOT="$MG/root" CACHE_NGINX_CONF="$MG/nginx.conf" CIPI_LOGROTATE_D="$MG/logrotate.d" \
        bash -c 'set -euo pipefail; bash "$1"' _ "$M" 2>&1
}
same() { cmp -s "$MG/before/cipi-cache-$1.conf" "$MG/confd/cipi-cache-$1.conf"; }

rm -rf "${MG:?}/before"; setup
out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && grep -q 'Migration 5.33.0 complete' <<< "$out" && pass "runs to the end, exit 0" || fail "rc=${rc}: ${out}"
grep -q "keys_zone=cipi_big:20m max_size=2g " "$MG/confd/cipi-cache-big.conf" && pass "2g: 20m of keys" || fail "big: $(cat "$MG/confd/cipi-cache-big.conf")"
grep -q "^proxy_cache_path .* keys_zone=cipi_fast:30m max_size=3g " "$MG/confd/cipi-cache-fast.conf" && pass "Octane, 3g: proxy_cache_path, 30m" || fail "fast: $(cat "$MG/confd/cipi-cache-fast.conf")"
grep -q "keys_zone=cipi_mid:11m max_size=1100m " "$MG/confd/cipi-cache-mid.conf" && grep -qF '"~*^/cart' "$MG/confd/cipi-cache-mid.conf" \
    && pass "1100m: 11m, and the map of its excluded paths stays" || fail "mid: $(cat "$MG/confd/cipi-cache-mid.conf")"
same small && same plain && pass "1g and the default size: their zones byte for byte as they were" || fail "small/plain changed"
same off && same spa && pass "a cache that is off, an app with no page cache (Node): not touched" || fail "off/spa changed"
[[ ! -e "$MG/confd/cipi-cache-gone.conf" ]] && pass "an app with no zone file: none written" || fail "gone: a zone was written"
grep -qx 'nginx -t' "$MG/calls.log" && grep -qx 'systemctl reload nginx' "$MG/calls.log" && [[ $(grep -c reload "$MG/calls.log") -eq 1 ]] \
    && pass "nginx -t, then one reload" || fail "calls: $(cat "$MG/calls.log")"
grep -q 'big' <<< "$out" && grep -q 'fast' <<< "$out" && grep -q 'mid' <<< "$out" && ! grep -q 'small' <<< "$out" \
    && pass "says which apps it wrote" || fail "output: ${out}"
grep -q 'MIGRATION 5.33.0: page cache keys zone by size' "$MG/log/cipi.log" && pass "the log says it" || fail "log: $(cat "$MG/log/cipi.log" 2>/dev/null)"

cp -Rp "$MG/confd" "$MG/after1"; : > "$MG/calls.log"
out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && diff -r "$MG/after1" "$MG/confd" >/dev/null && pass "run again: exit 0, the same files" || fail "second run: rc=${rc} $(diff -r "$MG/after1" "$MG/confd")"
! grep -q reload "$MG/calls.log" && grep -q 'already of its size' <<< "$out" && pass "…and no reload: nothing changed" || fail "second run reloaded: $(cat "$MG/calls.log") ${out}"
rm -rf "$MG/after1"

rm -rf "$MG/before"; setup; touch "$MG/refuse-after"
out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && diff -r "$MG/before" "$MG/confd" >/dev/null && grep -q 'nginx -t refused the new zones — they were put back' <<< "$out" \
    && pass "nginx -t refuses the new zones: every zone put back byte for byte, exit 0" || fail "refused: rc=${rc} ${out} $(diff -r "$MG/before" "$MG/confd")"
! grep -q reload "$MG/calls.log" && pass "…and nginx not reloaded" || fail "reloaded after a refusal"

rm -rf "$MG/before"; setup; touch "$MG/refuse"
out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && diff -r "$MG/before" "$MG/confd" >/dev/null && grep -q 'nginx -t fails before any zone is written' <<< "$out" && ! grep -q reload "$MG/calls.log" \
    && pass "nginx -t already failing: nothing written, no reload, exit 0" || fail "broken before: rc=${rc} ${out}"

rm -rf "$MG/before"; setup; jq '.big.page_cache.size = "1g" | .mid.page_cache.size = "1g" | .fast.page_cache.size = "512m"' "$MG/cfg/apps.json" > "$MG/a" && mv "$MG/a" "$MG/cfg/apps.json"
out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && grep -q 'no zone to change' <<< "$out" && diff -r "$MG/before" "$MG/confd" >/dev/null && ! grep -q reload "$MG/calls.log" && pass "no cache larger than 1g: nothing written, no reload" || fail "none: rc=${rc} ${out}"

rm -f "$MG/cfg/apps.json"; : > "$MG/calls.log"
out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && grep -q 'no apps' <<< "$out" && pass "no apps.json: exit 0" || fail "no apps: rc=${rc} ${out}"

rm -rf "$MG/before"; setup; printf 'Salted__garbage' > "$MG/cfg/apps.json"
out=$(migrate); rc=$?
[[ $rc -eq 0 ]] && diff -r "$MG/before" "$MG/confd" >/dev/null && pass "apps.json it cannot read: exit 0, nothing touched" || fail "unreadable: rc=${rc} ${out}"

rm -rf "$MG/before"; setup; rm -rf "$MG/lib"; cp -R "$LIB" "$MG/lib"; rm -f "$MG/lib/cache.sh"
out=$(CIPI_LIB_T="$MG/lib" migrate); rc=$?
[[ $rc -eq 0 ]] && diff -r "$MG/before" "$MG/confd" >/dev/null && grep -q 'cache.sh could not be read' <<< "$out" \
    && pass "no cache.sh to read: exit 0, nothing touched" || fail "no cache.sh: rc=${rc} ${out}"

echo
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
