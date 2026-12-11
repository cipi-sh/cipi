#!/bin/bash
# #634 — an app's PHP-FPM pool, nginx and the database sized to the server
# they are on, instead of the same numbers on a 2 GB VPS and on a dedicated
# server with 64:
#
#  1. pm.max_children could not go over 50 anywhere (`cipi app limits`,
#     cipi.yml, and again when the pool was written). The cap follows the
#     RAM (fpm_children_cap, lib/common.sh): 50 up to about 4 GB as before,
#     96 with 8, 192 with 16, 768 with 64; --force goes over it from the
#     server's shell, and the pools of a server adding up to more than its
#     RAM are said, not refused.
#  2. pm.max_spare_servers was 3 at most: a pool of 200 killed its idle
#     children down to 3 after every burst. From 32 children the spares
#     follow the pool (fpm_pool_spares); a pool of 31 or fewer is written as
#     it was.
#  3. request_terminate_timeout was 300 in every pool and fastcgi_read_timeout
#     300 in every vhost, inside the location where `cipi nginx edit` cannot
#     reach it: `cipi app limits <app> --request-timeout=<seconds>` (and
#     app.limits.request_timeout in cipi.yml) sets both.
#  4. max_connections was 100 and innodb_buffer_pool_size stopped at 4G on
#     every server: a new server's database follows its RAM (db_server_sizing,
#     the same table in setup.sh), from what a server sold with 8, 16, 32 or
#     64 GB reports to free — a little less than the round number. A server
#     that is installed keeps its file.
#  5. `client_max_body_size 512M;` — the line the template of `cipi nginx
#     edit` proposes — was refused: every vhost has the directive already, and
#     twice in a server block is "directive is duplicate". The vhost leaves
#     its own out when the app's directives set it.
#
# `cipi app limits` and `cipi nginx set` run here for real, on a copy of cipi
# and lib/ whose system paths are a folder: `free` says how much RAM the
# server has, nginx, systemctl and supervisorctl only write down what they
# were asked. No nginx and no PHP-FPM read the files that are written.
# Run from repo root: bash tests/verify-pool-sized-to-server.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'cd /; rm -rf "${TMP:?}"' EXIT
echo "=== a pool, a vhost and a database sized to the server (#634) ==="
for c in jq openssl python3; do command -v "$c" >/dev/null 2>&1 || { echo "  (${c} not installed)"; exit 1; }; done
for f in common.sh app.sh yml.sh ini.sh db.sh nginx.sh completion.sh; do
    bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"
done
bash -n "${ROOT}/cipi" && bash -n "${ROOT}/setup.sh" && pass "cipi and setup.sh parse" || fail "cipi / setup.sh parse"

# ── the sandbox ──────────────────────────────────────────────
SB="${TMP}/sb"
L="${SB}/opt/cipi/lib"; CFG="${SB}/etc/cipi"
POOL="${SB}/etc/php/8.4/fpm/pool.d/shop.conf"; VHOST="${SB}/etc/nginx/sites-available/shop"
mkdir -p "$L" "$CFG" "${SB}/var/log/cipi" "${SB}/var/log/cipi-apps/shop" "${SB}/var/lib/cipi" "${SB}/bin" "${SB}/run/php" \
    "${SB}/home/shop/current/public" "${SB}/home/shop/logs" "${SB}/etc/supervisor/conf.d" \
    "${SB}/etc/nginx/sites-available" "${SB}/etc/nginx/sites-enabled" "${SB}/etc/php/8.4/fpm/pool.d" "${SB}/etc/mysql"
# /home/ first: the other replacements write $SB, which may be under a /home/.
rewrite() {
    sed -e "s|/home/|${SB}/home/|g" -e "s|/opt/cipi/|${SB}/opt/cipi/|g" -e "s|/etc/cipi|${SB}/etc/cipi|g" \
        -e "s|/var/log/cipi|${SB}/var/log/cipi|g" -e "s|/var/lib/cipi|${SB}/var/lib/cipi|g" \
        -e "s|/usr/bin/php|${SB}/bin/php|g" -e "s|/usr/local/bin/|${SB}/bin/|g" -e "s|/etc/supervisor/|${SB}/etc/supervisor/|g" \
        -e "s|/etc/nginx/|${SB}/etc/nginx/|g" -e "s|/etc/php/|${SB}/etc/php/|g" "$1"
}
for f in "${LIB}"/*.sh; do rewrite "$f" > "${L}/${f##*/}"; done
rewrite "${ROOT}/cipi" | sed -e 's/^    if \[\[ \$EUID -ne 0 \]\]; then$/    if false; then/' > "${SB}/cipi"
cp "${ROOT}/version.md" "${CFG}/version"
grep -q "^readonly CIPI_LIB=\"${L}\"$" "${SB}/cipi" && ! grep -q '"/etc/cipi"' "${SB}/cipi" \
    && grep -q "cat > \"${SB}/etc/php/\${v}/fpm/pool.d/\${app}.conf\"" "${L}/app.sh" && grep -q "cat > \"${SB}/etc/nginx/sites-available/\${app}\"" "${L}/app.sh" \
    || { echo "  (the sandbox could not be made: cipi's paths are not the ones this test rewrites)"; exit 1; }
# How much RAM the server has is what `free` says: the megabytes in $SB/ram.
cat > "${SB}/bin/free" <<STUB
#!/bin/bash
echo "               total        used        free      shared  buff/cache   available"
echo "Mem:           \$(cat "${SB}/ram")        1000        1000           1        1000        1000"
STUB
for c in systemctl nginx supervisorctl; do printf '#!/bin/bash\necho "%s $*" >> "%s/calls"\nexit 0\n' "$c" "$SB" > "${SB}/bin/${c}"; done
printf '#!/bin/bash\nwhile [[ $# -gt 0 ]]; do case "$1" in -u|-g) shift 2 ;; --) shift; break ;; -*) shift ;; *) break ;; esac; done\n[[ $# -gt 0 ]] || exit 0\nexec "$@"\n' > "${SB}/bin/sudo"
chmod +x "${SB}/bin/"*
ram() { echo "$1" > "${SB}/ram"; }
apps() { printf '%s\n' "$1" > "${CFG}/apps.json"; }
strip() { sed 's/\x1b\[[0-9;]*m//g'; }
# The real command. Its output and status in OUT and RC. $AS: who sudo says ran it.
cipi() {
    RC=0; : > "${SB}/calls"
    OUT=$(cd / && env -i PATH="${SB}/bin:/usr/local/bin:/usr/bin:/bin" HOME="${SB}/home" TERM=dumb ${AS:+SUDO_USER="$AS"} bash "${SB}/cipi" "$@" 2>&1 </dev/null | strip) || RC=$?
}
# A function of lib/, under cipi's `set -euo pipefail`.
call() {
    RC=0
    OUT=$(cd / && env -i PATH="${SB}/bin:/usr/local/bin:/usr/bin:/bin" HOME="${SB}/home" TERM=dumb bash -c '
        set -euo pipefail
        RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
        readonly CIPI_LIB="$1" CIPI_CONFIG="$2" CIPI_LOG="$3"
        source "${CIPI_LIB}/common.sh"
        eval "$4"' _ "$L" "$CFG" "${SB}/var/log/cipi" "$1" 2>&1 </dev/null | strip) || RC=$?
}
get() { call "vault_read apps.json | jq -c '.shop$1'"; printf '%s' "$OUT"; }   # in a \$(…): OUT and RC stay the caller's
pool() { sed -n "s/^$1 = //p" "$POOL"; }
SHOP='{"shop":{"php":"8.4","domain":"shop.test","branch":"main","repository":"git@github.com:acme/shop.git"}}'
AS=""

# ── 1. what a pool may have ──────────────────────────────────
echo "--- fpm_children_cap: the RAM a server has, at 64 MB a child"
call 'for r in 512 1024 2048 4096 4400 8192 16384 32768 65536 131072; do printf "%s=%s " "$r" "$(fpm_children_cap "$r")"; done'
[[ "$OUT" == "512=50 1024=50 2048=50 4096=50 4400=51 8192=96 16384=192 32768=384 65536=768 131072=1536 " ]] \
    && pass "50 up to about 4 GB, as it was everywhere; 96 with 8 GB, 192 with 16, 384 with 32, 768 with 64" || fail "caps: ${OUT}"
ram 65536; call 'fpm_children_cap; server_ram_mb'
[[ "$OUT" == "768"$'\n'"65536" ]] && pass "…read from free on the server (65536 MB: 768)" || fail "from free: ${OUT}"
ram 0; call 'fpm_children_cap'
[[ "$OUT" == "50" ]] && pass "…and 50 where free says nothing of use" || fail "no free: ${OUT}"

echo "--- fpm_pool_spares: start, min spare, max spare"
call 'for m in 1 2 3 5 9 10 20 31; do printf "%s=%s; " "$m" "$(fpm_pool_spares "$m")"; done'
[[ "$OUT" == "1=1 1 1; 2=1 1 1; 3=2 1 2; 5=2 1 2; 9=2 1 2; 10=3 1 3; 20=3 1 3; 31=3 1 3; " ]] \
    && pass "a pool of 31 children or fewer: what it has always had (1 1 1 · 2 1 2 · 3 1 3)" || fail "small pools: ${OUT}"
call 'for m in 32 50 100 200 400 768; do printf "%s=%s; " "$m" "$(fpm_pool_spares "$m")"; done'
[[ "$OUT" == "32=3 1 4; 50=4 2 6; 100=8 4 12; 200=16 8 25; 400=33 16 50; 768=64 32 96; " ]] \
    && pass "from 32: an eighth of the pool may stay idle (50 → 4 2 6, 200 → 16 8 25, 768 → 64 32 96)" || fail "large pools: ${OUT}"
call 'bad=0; for m in $(seq 1 2000); do read -r s lo hi <<< "$(fpm_pool_spares "$m")"; (( lo >= 1 && lo <= s && s <= hi && hi <= m )) || { bad=$m; break; }; done; echo "bad=$bad"'
[[ "$OUT" == "bad=0" ]] && pass "for every pool of 1 to 2000: 1 ≤ min spare ≤ start ≤ max spare ≤ max_children, which PHP-FPM asks for" || fail "an invalid set: ${OUT}"

echo "--- the pool, as it is written"
ram 4096; apps "$SHOP"
call 'source "${CIPI_LIB}/app.sh"; _create_fpm_pool shop 8.4'
[[ "$(pool pm.max_children) $(pool pm.start_servers) $(pool pm.min_spare_servers) $(pool pm.max_spare_servers) $(pool request_terminate_timeout)" == "5 2 1 2 300" ]] \
    && pass "an app with no limits: max_children 5, start 2, spares 1 and 2, request_terminate_timeout 300 — as before" || fail "default pool: $(grep -E '^(pm|request)' "$POOL" | tr '\n' ' ')"
apps '{"shop":{"php":"8.4","domain":"shop.test","limits":{"fpm_max_children":50}}}'
call 'source "${CIPI_LIB}/app.sh"; _create_fpm_pool shop 8.4'
[[ "$(pool pm.max_children) $(pool pm.start_servers) $(pool pm.min_spare_servers) $(pool pm.max_spare_servers)" == "50 4 2 6" ]] \
    && pass "50 children: 6 may stay idle, 2 are kept ready (it was 3 and 1)" || fail "pool of 50: $(grep -E '^pm' "$POOL" | tr '\n' ' ')"
apps '{"shop":{"php":"8.4","domain":"shop.test","limits":{"fpm_max_children":400,"request_timeout":1800}}}'
call 'source "${CIPI_LIB}/app.sh"; _create_fpm_pool shop 8.4'
[[ "$(pool pm.max_children) $(pool request_terminate_timeout)" == "50 1800" ]] \
    && pass "400 asked of a 4 GB server (apps.json of a larger one): written within its cap, 50 — and its request_terminate_timeout, 1800" || fail "400 on 4 GB: $(grep -E '^(pm.max|request)' "$POOL" | tr '\n' ' ')"
ram 65536; call 'source "${CIPI_LIB}/app.sh"; _create_fpm_pool shop 8.4'
[[ "$(pool pm.max_children) $(pool pm.start_servers) $(pool pm.min_spare_servers) $(pool pm.max_spare_servers)" == "400 33 16 50" ]] \
    && pass "the same app on 64 GB: 400, start 33, spares 16 and 50" || fail "400 on 64 GB: $(grep -E '^pm' "$POOL" | tr '\n' ' ')"
ram 4096; apps '{"shop":{"php":"8.4","domain":"shop.test","fpm_children_forced":"true","limits":{"fpm_max_children":120}}}'
call 'source "${CIPI_LIB}/app.sh"; _create_fpm_pool shop 8.4'
[[ "$(pool pm.max_children)" == "120" ]] && pass "given with --force: kept over the cap every time the pool is written" || fail "forced: $(pool pm.max_children)"
apps '{"shop":{"php":"8.4","domain":"shop.test","limits":{"fpm_max_children":"lots","request_timeout":5}}}'
call 'source "${CIPI_LIB}/app.sh"; _create_fpm_pool shop 8.4'
[[ "$(pool pm.max_children) $(pool request_terminate_timeout)" == "5 300" ]] && pass "values that are not ones (\"lots\", 5 seconds): the defaults" || fail "bad values: $(grep -E '^(pm.max|request)' "$POOL" | tr '\n' ' ')"

# ── cipi app limits ──────────────────────────────────────────
echo "--- cipi app limits shop, on a server with 16 GB"
ram 16384; apps "$SHOP"
cipi app limits shop
[[ $RC -eq 0 ]] && grep -q 'fpm_max_children default 5 (max 192 on this server: 16 GB of RAM at 64 MB a child — more with --force)' <<< "$OUT" \
    && grep -q 'request_timeout default 300 seconds' <<< "$OUT" && pass "shown: the cap of this server (192, 16 GB) and the request timeout (300)" || fail "show: ${OUT}"
cipi app limits shop --fpm-max-children=100
[[ $RC -eq 0 ]] && ! grep -q 'WARN' <<< "$OUT" && [[ "$(get .limits.fpm_max_children)" == "100" && "$(pool pm.max_children) $(pool pm.max_spare_servers)" == "100 12" ]] \
    && pass "--fpm-max-children=100: set, no warning (it stopped at 50), the pool written with it" || fail "100: rc=${RC} ${OUT} / $(pool pm.max_children)"
grep -q 'systemctl restart php8.4-fpm' "${SB}/calls" && ! grep -q 'nginx' "${SB}/calls" && pass "PHP-FPM restarted; nginx left alone (the vhost has not changed)" || fail "calls: $(tr '\n' ';' < "${SB}/calls")"
cipi app limits shop --fpm-max-children=300
[[ $RC -eq 0 ]] && grep -q 'WARN.*--fpm-max-children=300 is over what a pool may have on this server: 192 is set (16 GB of RAM, 64 MB a child; more with --force)' <<< "$OUT" \
    && [[ "$(get .limits.fpm_max_children)" == "192" && "$(pool pm.max_children)" == "192" ]] && pass "300: the cap is set, and said" || fail "300: rc=${RC} ${OUT}"
cipi app limits shop --fpm-max-children=300 --force
[[ $RC -eq 0 ]] && grep -q 'WARN.*is over what this server.s RAM gives a pool (192): set, with --force' <<< "$OUT" \
    && [[ "$(get .limits.fpm_max_children)" == "300" && "$(get .fpm_children_forced)" == '"true"' && "$(pool pm.max_children)" == "300" ]] \
    && pass "300 --force: 300, said, and remembered with the app" || fail "300 --force: rc=${RC} ${OUT} / $(get .fpm_children_forced)"
grep -q 'WARN.*The PHP-FPM pools of this server may now have 300 children in all: about 19 GB at 64 MB a child, and it has 16 GB of RAM. Nothing is blocked' <<< "$OUT" \
    && pass "the pools of the server adding up to more than its RAM: said, nothing refused" || fail "total: ${OUT}"
AS="www-data"; cipi app limits shop --fpm-max-children=500 --force; AS=""
[[ $RC -eq 0 ]] && grep -q "WARN.*--force is for the server.s shell: the panel stays within the cap" <<< "$OUT" && [[ "$(get .limits.fpm_max_children)" == "192" && "$(get .fpm_children_forced)" == "null" ]] \
    && pass "--force from the panel (sudo as www-data): not taken — the cap, and the app no longer marked" || fail "panel --force: rc=${RC} ${OUT} / $(get .limits)"
cipi app limits shop --fpm-max-children=0
[[ $RC -eq 0 ]] && [[ "$(get .limits.fpm_max_children)" == "1" ]] && pass "0: one process at least, as before" || fail "0: ${OUT}"
cipi app limits shop --fpm-max-children=ten
[[ $RC -eq 1 ]] && grep -q 'must be a number' <<< "$OUT" && pass "not a number: refused, as before" || fail "ten: rc=${RC} ${OUT}"
ram 2048; apps "$SHOP"
cipi app limits shop --fpm-max-children=80
[[ $RC -eq 0 ]] && grep -q '50 is set (2 GB of RAM' <<< "$OUT" && [[ "$(get .limits.fpm_max_children)" == "50" ]] && pass "on a 2 GB server: 50, where it was — and now it says why" || fail "2 GB: ${OUT}"

echo "--- cipi app limits shop --request-timeout"
ram 16384; apps "$SHOP"
call 'source "${CIPI_LIB}/app.sh"; _create_nginx_vhost shop shop.test 8.4 >/dev/null 2>&1; cat "'"$VHOST"'"'
vhost_before="$OUT"
grep -q '^    client_max_body_size 256M;$' <<< "$vhost_before" && [[ "$(grep -c 'fastcgi_read_timeout 300;' <<< "$vhost_before")" -ge 1 ]] \
    && pass "the vhost of an app with nothing of its own: client_max_body_size 256M, fastcgi_read_timeout 300 — as before" || fail "default vhost: $(grep -E 'client_max|read_timeout' <<< "$vhost_before")"
cipi app limits shop --request-timeout=1800
[[ $RC -eq 0 ]] && [[ "$(get .limits.request_timeout)" == "1800" && "$(pool request_terminate_timeout)" == "1800" ]] && pass "1800: saved, and request_terminate_timeout = 1800 in the pool" || fail "1800: rc=${RC} ${OUT}"
grep -q '^        fastcgi_read_timeout 1800;$' "$VHOST" && ! grep -q 'fastcgi_read_timeout 300;' "$VHOST" && pass "fastcgi_read_timeout 1800 in the vhost, inside the PHP location" || fail "vhost: $(grep read_timeout "$VHOST")"
[[ "$(diff <(echo "$vhost_before") "$VHOST" | grep -c '^[<>]')" -eq 2 ]] && pass "…and nothing else in the vhost changed" || fail "vhost diff: $(diff <(echo "$vhost_before") "$VHOST" | tr '\n' ' ')"
grep -q 'nginx -t' "${SB}/calls" && grep -q 'systemctl reload nginx' "${SB}/calls" && grep -q 'systemctl restart php8.4-fpm' "${SB}/calls" \
    && pass "nginx tested and reloaded, PHP-FPM restarted" || fail "calls: $(tr '\n' ';' < "${SB}/calls")"
grep -q "A request of 'shop' may take 1800s" <<< "$OUT" && grep -q "PHP's own max_execution_time is 300s" <<< "$OUT" && grep -qF 'cipi ini set max_execution_time=1800 --app=shop' <<< "$OUT" \
    && pass "said, with PHP's own clock (max_execution_time 300) and the command that moves it" || fail "note: ${OUT}"
cipi app limits shop --fpm-timeout=600
[[ $RC -eq 0 ]] && [[ "$(get .limits.request_timeout)" == "600" ]] && pass "--fpm-timeout, the name the request used: the same option" || fail "--fpm-timeout: ${OUT}"
cipi app limits shop --request-timeout=default
[[ $RC -eq 0 ]] && [[ "$(get .limits.request_timeout)" == "null" && "$(pool request_terminate_timeout)" == "300" ]] && grep -q 'fastcgi_read_timeout 300;' "$VHOST" \
    && pass "default: 300 again, in the pool and in the vhost" || fail "default: rc=${RC} $(get .limits) $(pool request_terminate_timeout)"
for bad in 5 0 90000 abc 12.5; do
    cipi app limits shop "--request-timeout=${bad}"
    [[ $RC -eq 1 ]] && grep -q 'number of seconds, 10 to 86400' <<< "$OUT" || { fail "--request-timeout=${bad}: rc=${RC} ${OUT}"; bad=""; break; }
done
[[ -n "$bad" ]] && [[ "$(get .limits.request_timeout)" == "null" ]] && pass "5, 0, 90000, abc, 12.5: refused (10 to 86400 seconds), nothing saved" || true
apps '{"shop":{"php":"8.4","domain":"shop.test","runtime":"node"}}'
cipi app limits shop --request-timeout=900
[[ $RC -eq 1 ]] && grep -q "is a Node app" <<< "$OUT" && pass "a Node app: refused, with the reason" || fail "node: rc=${RC} ${OUT}"
# nginx that refuses the vhost: everything back as it was.
apps "$SHOP"; printf '#!/bin/bash\n[[ "$1" == "-t" ]] && { echo "nginx: [emerg] no" >&2; exit 1; }\nexit 0\n' > "${SB}/bin/nginx"
cipi app limits shop --request-timeout=900
[[ $RC -eq 1 ]] && grep -q 'nginx refused the vhost — the limits are as they were' <<< "$OUT" && [[ "$(get .limits)" == "null" || "$(get .limits)" == "{}" ]] && grep -q 'fastcgi_read_timeout 300;' "$VHOST" \
    && pass "nginx refuses the vhost: the limits and the vhost are as they were, exit 1" || fail "refused: rc=${RC} ${OUT} / $(get .limits)"
apps '{"shop":{"php":"8.4","domain":"shop.test","fpm_children_forced":"true","limits":{"fpm_max_children":300}}}'
cipi app limits shop --fpm-max-children=10 --request-timeout=900
[[ $RC -eq 1 ]] && [[ "$(get .limits)" == '{"fpm_max_children":300}' && "$(get .fpm_children_forced)" == '"true"' ]] \
    && pass "…and so is a pool that was over the cap with --force: its 300, still marked" || fail "refused, forced: rc=${RC} $(get .limits) $(get .fpm_children_forced)"
printf '#!/bin/bash\necho "nginx $*" >> "%s/calls"\nexit 0\n' "$SB" > "${SB}/bin/nginx"

echo "--- an Octane app"
OCT="${SB}/etc/nginx/conf.d/cipi-octane-app-shop.conf"
apps '{"shop":{"php":"8.4","domain":"shop.test","octane":"frankenphp","octane_port":"8001"}}'
cipi app limits shop --request-timeout=900
[[ $RC -eq 0 ]] && grep -q '^        proxy_read_timeout 900;$' "$VHOST" && pass "--request-timeout=900: proxy_read_timeout 900 in its vhost" || fail "octane vhost: rc=${RC} ${OUT} / $(grep read_timeout "$VHOST" 2>/dev/null | tr '\n' ' ')"
grep -q '^        fastcgi_read_timeout 900;$' "$OCT" && grep -q '^    client_max_body_size 256M;$' "$OCT" && [[ "$(pool request_terminate_timeout)" == "900" ]] \
    && pass "…and where PHP-FPM answers while Octane restarts: fastcgi_read_timeout 900 in the fallback server, request_terminate_timeout 900 in the pool" || fail "octane fallback: $(grep -E 'read_timeout|client_max' "$OCT" 2>/dev/null | tr '\n' ' ') / $(pool request_terminate_timeout)"
grep -q "nginx waits 900s for 'shop'. Octane has its own limit for a request" <<< "$OUT" && pass "said, with Octane's own limit (config/octane.php)" || fail "octane note: ${OUT}"
printf 'client_max_body_size 1G;\n' > "${TMP}/own.conf"
cipi nginx set shop --file="${TMP}/own.conf"
[[ $RC -eq 0 ]] && ! grep -q '^    client_max_body_size' "$VHOST" && grep -q '^    client_max_body_size 1G;$' "$OCT" \
    && pass "client_max_body_size 1G of its own: the fallback server takes as much as the vhost does" || fail "octane body: rc=${RC} ${OUT} / $(grep -n client_max "$VHOST" "$OCT" | tr '\n' ' ')"

# ── 5. client_max_body_size of the app's own ─────────────────
echo "--- cipi nginx set shop: client_max_body_size 512M, the line of the template"
apps "$SHOP"
server_level() { awk '/^server \{/ { d = 1; next } d == 1 && /^    client_max_body_size / { n++ } END { print n + 0 }' "$VHOST"; }
printf 'client_max_body_size 512M;\n' > "${TMP}/own.conf"
cipi nginx set shop --file="${TMP}/own.conf"
[[ $RC -eq 0 ]] && grep -q "saved and live" <<< "$OUT" && pass "accepted" || fail "nginx set: rc=${RC} ${OUT}"
[[ "$(server_level)" == "0" ]] && grep -q "^    include ${SB}/etc/nginx/cipi-custom/shop.conf;$" "$VHOST" && [[ "$(cat "${SB}/etc/nginx/cipi-custom/shop.conf")" == "client_max_body_size 512M;" ]] \
    && pass "the vhost leaves its own 256M out and includes the app's file: the directive is in the server block once" || fail "vhost: $(grep -n 'client_max\|include' "$VHOST" | tr '\n' ' ')"
printf 'location ^~ /upload/ {\n    client_max_body_size 2G;\n}\n# client_max_body_size 512M;\n' > "${TMP}/own.conf"
cipi nginx set shop --file="${TMP}/own.conf"
[[ $RC -eq 0 ]] && [[ "$(server_level)" == "1" ]] && pass "set inside a location of the app's own (and in a comment): the vhost keeps its 256M for the rest of the site" || fail "location: rc=${RC} $(server_level)"
cipi nginx reset shop
[[ $RC -eq 0 ]] && [[ "$(server_level)" == "1" ]] && ! grep -q 'cipi-custom' "$VHOST" && pass "reset: 256M again, no include" || fail "reset: rc=${RC} $(grep -n 'client_max\|include' "$VHOST")"
AS="www-data"; cipi nginx set shop --content-b64="$(printf 'client_max_body_size 1G;\n' | base64 -w0)"; AS=""
[[ $RC -eq 0 ]] && [[ "$(server_level)" == "0" ]] && pass "from the panel too (the API's subset has the directive)" || fail "panel: rc=${RC} ${OUT}"
printf '%s\n' 'client_max_body_size 1G;' > "${TMP}/d1"                                   # the server block's own
printf '%s\n' '  client_max_body_size   512M ;' > "${TMP}/d2"                             # indented, spaced
printf '%s\n' '# client_max_body_size 1G;' > "${TMP}/d3"                                  # a comment
printf '%s\n' 'location /a { client_max_body_size 1G; }' > "${TMP}/d4"                    # inside a block
printf '%s\n' 'location /a {' '}' 'client_max_body_size 2G;' > "${TMP}/d5"                # after a block that closed
printf '%s\n' 'gzip on; client_max_body_size 3G;' > "${TMP}/d6"                           # second on its line
printf '%s\n' 'client_max_body_sizes 1;' > "${TMP}/d7"                                    # another name
printf '%s\n' 'location /a { set $x "}"; client_max_body_size 1G; }' > "${TMP}/d8"        # a } in quotes does not close the block
printf '%s\n' 'add_header X-A "a;b # c";' 'client_max_body_size 4G; # uploads' > "${TMP}/d9"   # ; and # in quotes
printf '%s\n' 'client_max_body_size' '    5G;' > "${TMP}/d10"                             # on two lines
call 'source "${CIPI_LIB}/app.sh"
      for i in 1 2 3 4 5 6 7 8 9 10; do
          nginx_custom_get() { cat "'"${TMP}"'/d${i}"; }
          v=$(nginx_custom_value shop client_max_body_size) && printf "%s " "$v" || printf -- "- "
      done'
[[ "$OUT" == "1G 512M - - 2G 3G - - 4G 5G " ]] \
    && pass "nginx_custom_value reads them as nginx does: the server block's own directive (indented, second on a line, on two lines, after a block that closed) — not a comment, not inside a block, not another name, and ; } # in quotes are text" \
    || fail "nginx_custom_value: ${OUT}"

# ── cipi.yml ─────────────────────────────────────────────────
echo "--- cipi.yml: app.limits"
yml() {   # <limits lines> → the validator's JSON
    printf 'version: 1\napp:\n  limits:\n%s\n' "$1" > "${TMP}/cipi.yml"
    call 'source "${CIPI_LIB}/yml.sh"; _yml_parse "'"${TMP}/cipi.yml"'" shop || true'
}
ram 16384
yml '    fpm_max_children: 150'
jq -e '.ok == true and .data.app.limits.fpm_max_children == 150' <<< "$OUT" >/dev/null 2>&1 && pass "fpm_max_children: 150 on a 16 GB server: valid (the bound was 50 everywhere)" || fail "150 on 16 GB: $(head -c 300 <<< "$OUT")"
yml '    fpm_max_children: 300'
jq -e '.ok == false and (.errors | tostring | test("fpm_max_children.*192"))' <<< "$OUT" >/dev/null 2>&1 && pass "300 there: refused, with the server's bound (192)" || fail "300 on 16 GB: $(head -c 300 <<< "$OUT")"
ram 4096
yml '    fpm_max_children: 150'
jq -e '.ok == false and (.errors | tostring | test("fpm_max_children.*50"))' <<< "$OUT" >/dev/null 2>&1 && pass "150 on a 4 GB server: refused (50), as before" || fail "150 on 4 GB: $(head -c 300 <<< "$OUT")"
yml '    request_timeout: 900'
jq -e '.ok == true and .data.app.limits.request_timeout == 900' <<< "$OUT" >/dev/null 2>&1 && pass "request_timeout: 900: valid" || fail "request_timeout 900: $(head -c 300 <<< "$OUT")"
yml '    request_timeout: 5'
jq -e '.ok == false and (.errors | tostring | test("request_timeout"))' <<< "$OUT" >/dev/null 2>&1 && pass "request_timeout: 5: refused (10 to 86400)" || fail "request_timeout 5: $(head -c 300 <<< "$OUT")"
grep -q 'request_timeout)  ldef="${APP_REQUEST_TIMEOUT:-300}" ;;' "${LIB}/yml.sh" && grep -q 'unset ARG_fpm_max_children ARG_memory_limit ARG_octane_workers ARG_worker_procs ARG_request_timeout ARG_fpm_timeout ARG_force' "${LIB}/yml.sh" \
    && pass "the plan knows its default (300); the apply passes it to cipi app limits, and never a --force" || fail "yml.sh: plan default / apply"

# ── 4. the database ──────────────────────────────────────────
echo "--- the database of a new server"
SIZES="1024 2048 3900 4096 7950 8192 15900 16384 24000 32100 48000 64300 128700"
call 'source "${CIPI_LIB}/db.sh" 2>/dev/null; for r in '"$SIZES"'; do printf "%s=%s; " "$r" "$(db_server_sizing "$r")"; done'
[[ "$OUT" == "1024=256M 100; 2048=512M 100; 3900=512M 100; 4096=1G 100; 7950=1G 200; 8192=2G 200; 15900=2G 300; 16384=4G 300; 24000=4G 300; 32100=8G 500; 48000=8G 500; 64300=16G 1000; 128700=32G 1000; " ]] \
    && pass "the buffer pool it had up to 4G, and on: 8G for a server sold with 32 GB (32100 MB to free), 16G with 64, 32G with 128; max_connections 200 with 8 GB, 300 with 16, 500 with 32, 1000 with 64" || fail "sizing: ${OUT}"
# setup.sh runs before lib/ is there: its own copy of the table, every 256 MB up to 140 GB.
table=$(sed -n '/local BUFFER_POOL="256M" MAX_CONNECTIONS=100/,/MAX_CONNECTIONS=1000$/p' "${ROOT}/setup.sh" | sed 's/^ *local //')
of_setup=$(bash -c 'for (( r = 512; r <= 140000; r += 256 )); do RAM_MB=$r; '"$table"'; echo "$r $BUFFER_POOL $MAX_CONNECTIONS"; done' 2>&1 | md5sum)
call 'source "${CIPI_LIB}/db.sh" 2>/dev/null; for (( r = 512; r <= 140000; r += 256 )); do echo "$r $(db_server_sizing "$r")"; done'
[[ -n "$table" && "$of_setup" == "$(md5sum <<< "$OUT")" && "$(wc -l <<< "$OUT")" -eq 545 ]] && pass "setup.sh has the same table: the same answer for every 256 MB from 512 MB to 140 GB" || fail "setup.sh and db_server_sizing differ"
grep -q '^max_connections = ${MAX_CONNECTIONS}$' "${ROOT}/setup.sh" && ! grep -q '^max_connections = 100$' "${ROOT}/setup.sh" "${LIB}/db.sh" && pass "…and writes it, as lib/db.sh does: no 'max_connections = 100' left" || fail "max_connections = 100 still written"
ram 64300
for flavor in mariadb mysql; do
    call 'export DB_MYSQL_ETC="'"${SB}/etc/mysql"'"; source "${CIPI_LIB}/db.sh" 2>/dev/null; _db_server_write_cnf '"$flavor"'; cat "$(_db_server_cnf '"$flavor"')"'
    grep -qx 'innodb_buffer_pool_size = 16G' <<< "$OUT" && grep -qx 'max_connections = 1000' <<< "$OUT" && grep -qx 'bind-address = 127.0.0.1' <<< "$OUT" \
        && pass "99-cipi.cnf of ${flavor} on a server sold with 64 GB: innodb_buffer_pool_size 16G, max_connections 1000" || fail "${flavor} cnf: $(tr '\n' ';' <<< "$OUT")"
done
ram 3900
call 'export DB_MYSQL_ETC="'"${SB}/etc/mysql"'"; source "${CIPI_LIB}/db.sh" 2>/dev/null; _db_server_write_cnf mariadb; cat "$(_db_server_cnf mariadb)"'
grep -qx 'innodb_buffer_pool_size = 512M' <<< "$OUT" && grep -qx 'max_connections = 100' <<< "$OUT" && pass "with 4 GB (3900 MB to free): 512M and 100, as before" || fail "4 GB cnf: $(tr '\n' ';' <<< "$OUT")"

# ── what cipi ini says ───────────────────────────────────────
echo "--- cipi ini: what caps a value, and how to raise it"
apps "$SHOP"; printf 'http {\n    client_max_body_size 256M;\n}\n' > "${SB}/etc/nginx/nginx.conf"
INI='source "${CIPI_LIB}/app.sh"; source "${CIPI_LIB}/ini.sh"'
call "${INI}; _ini_related_warnings max_execution_time 900 shop 8.4"
grep -q 'A request is stopped after 300s whatever PHP allows' <<< "$OUT" && grep -qF 'cipi app limits shop --request-timeout=900' <<< "$OUT" \
    && pass "max_execution_time=900 for an app whose requests stop at 300: said, with the command" || fail "met 900: ${OUT}"
call "${INI}; _ini_related_warnings max_execution_time 120 shop 8.4"
[[ -z "$OUT" ]] && pass "…nothing for 120" || fail "met 120: ${OUT}"
apps '{"shop":{"php":"8.4","domain":"shop.test","limits":{"request_timeout":900}}}'
call "${INI}; _ini_related_warnings max_execution_time 900 shop 8.4"
[[ -z "$OUT" ]] && pass "…nor for 900 once the app has --request-timeout=900" || fail "met 900 with 900: ${OUT}"
apps "$SHOP"
call "${INI}; _ini_related_warnings upload_max_filesize 1G shop 8.4"
grep -q 'nginx caps request bodies at 256M' <<< "$OUT" && grep -qF "cipi nginx edit shop — a line such as: client_max_body_size 1G;" <<< "$OUT" \
    && pass "upload_max_filesize=1G for an app: nginx's 256M, and how to raise it for that app" || fail "upload 1G: ${OUT}"
apps '{"shop":{"php":"8.4","domain":"shop.test","nginx_custom":"'"$(printf 'client_max_body_size 2G;\n' | base64 -w0)"'"}}'
call "${INI}; _ini_related_warnings upload_max_filesize 1G shop 8.4"
[[ -z "$OUT" ]] && pass "…nothing once the app's own directives take 2G" || fail "upload 1G with 2G: ${OUT}"
apps '{"shop":{"php":"8.4","domain":"shop.test","nginx_custom":"'"$(printf 'client_max_body_size 512M;\n' | base64 -w0)"'"}}'
call "${INI}; _ini_related_warnings upload_max_filesize 1G shop 8.4"
grep -q "nginx caps request bodies at 512M (client_max_body_size in the app's nginx directives)" <<< "$OUT" && pass "…and the app's own 512M when that is what caps it" || fail "upload 1G with 512M: ${OUT}"

# ── help, completion ─────────────────────────────────────────
grep -q -- '--fpm-max-children= --force --request-timeout= --memory-limit=' "${LIB}/completion.sh" && grep -q -- '\[--fpm-max-children= \[--force\]\] \[--request-timeout=\]' "${ROOT}/cipi" \
    && pass "cipi help app and the completion have --force and --request-timeout" || fail "help / completion"

echo
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
