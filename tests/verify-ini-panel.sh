#!/bin/bash
# Cipi 5.35.0 — the PHP settings, for the panel.
#  `cipi ini` could be read and written from the server's shell only: the
#  panel had the functions disabled for an app and nothing else, so an upload
#  limit meant a terminal. Now:
#  - `cipi ini list [--app=<app>] --json` and `cipi ini keys --json`: what the
#    panel shows — each setting with its value, where it comes from (app,
#    limit, server, cipi, default, unset), whether it is written at this scope
#    and, for an app, the server's value it would follow;
#  - `cipi ini set` takes several pairs and `cipi ini unset` several keys:
#    every one checked before any is written, one restart of PHP-FPM;
#  - the sudoers of the panel API: list, keys, set, unset — not reset, not
#    `ini disable remove`. What may be written is still the catalog.
# systemctl and php-fpm are stubs; ini.sh, app.sh and common.sh are real.
# Run from repo root: bash tests/verify-ini-panel.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== cipi ini for the panel: list --json, keys --json, several settings at once ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
command -v php >/dev/null 2>&1 || { echo "  (php not installed)"; exit 1; }
for f in ini.sh app.sh common.sh completion.sh cipi-api-sudoers.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"

# A server in a folder: PHP 8.4, FPM and CLI; apps.json in a file; systemctl
# and php-fpm8.4 that log; php8.4 the PHP of the sandbox.
mkdir -p "${TMP}/bin" "${TMP}/etc/php/8.4/fpm/pool.d" "${TMP}/etc/php/8.4/fpm/conf.d" "${TMP}/etc/php/8.4/cli/conf.d" "${TMP}/cfg" "${TMP}/log"
printf '%s\n' '#!/bin/bash' "echo \"\$*\" >> '${TMP}/systemctl.log'" 'exit 0' > "${TMP}/bin/systemctl"
printf '%s\n' '#!/bin/bash' 'exit 0' > "${TMP}/bin/php-fpm8.4"
printf '%s\n' '#!/bin/bash' 'exec php "$@"' > "${TMP}/bin/php8.4"
chmod +x "${TMP}/bin/"*
APPS='{"shop":{"php":"8.4","domain":"shop.test"},"octo":{"php":"8.4","octane":"frankenphp"},"nodey":{"runtime":"node","php":"8.4"}}'
printf '%s\n' "$APPS" > "${TMP}/apps.json"
cat > "${TMP}/h.sh" <<EOH
export PATH="${TMP}/bin:\$PATH" CIPI_LIB="${LIB}" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log"
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
source "${LIB}/common.sh" 2>/dev/null
source "${LIB}/app.sh" 2>/dev/null
source "${LIB}/ini.sh"
vault_read() { cat "${TMP}/apps.json"; }
vault_write() { local t; t=\$(cat); [[ -n "\$t" ]] && printf '%s\n' "\$t" > "${TMP}/apps.json"; }
log_action() { echo "\$*" >> "${TMP}/actions.log"; }
cipi_notify() { printf '%s | %b\n' "\$1" "\$2" >> "${TMP}/notify.log"; }
_app_limit() { [[ "\$2" == memory_limit ]] && echo "384M" || echo "\${3:-5}"; }
for fn in _create_fpm_pool _ini_reload _ini_installed_versions _ini_global_file _ini_apply _ini_reset; do
    eval "\$(declare -f \$fn | sed -e 's|/etc/php/|${TMP}/etc/php/|g')"
done
EOH
H() { bash -c "source '${TMP}/h.sh'; $1" 2>&1; }
J() { bash -c "source '${TMP}/h.sh'; $1" 2>/dev/null; }   # standard output alone: what a program reads
G="${TMP}/etc/php/8.4/fpm/conf.d/99-cipi.ini"
C="${TMP}/etc/php/8.4/cli/conf.d/99-cipi.ini"
P="${TMP}/etc/php/8.4/fpm/pool.d/shop.conf"
restarts() { grep -c '^restart php8.4-fpm$' "${TMP}/systemctl.log" 2>/dev/null || true; }
setting() { jq -c --arg k "$2" '.settings[] | select(.key == $k)' <<< "$1"; }
H '_create_fpm_pool shop 8.4' >/dev/null

echo "--- keys --json"
out=$(J '_ini_keys --json')
jq -e '(.settable | length) == 26 and (.settable | all(has("key") and has("type") and has("description")))
       and (.settable | map(.key) | index("upload_max_filesize") != null and index("memory_limit") != null and index("date.timezone") != null)
       and (.settable[] | select(.key == "upload_max_filesize") | .type == "size" and .description == "Largest accepted uploaded file")' <<< "$out" >/dev/null \
    && pass "keys --json: the 26 settings of the catalog, each with its type and what it is" || fail "keys: ${out:0:300}"
jq -e '(.denied | map(.key)) as $d | ($d | index("open_basedir") != null and index("disable_functions") != null and index("auto_prepend_file") != null and index("extension") != null)
       and (.denied | all(.reason | length > 10))' <<< "$out" >/dev/null \
    && pass "… and what cannot be set, each with why" || fail "denied: ${out:0:300}"
[[ "$(J '_ini_keys' | head -c 1)" != "{" ]] && grep -q 'Settable PHP settings' <<< "$(H '_ini_keys')" && pass "keys without --json: the table, as before" || fail "keys table"

echo "--- list --json, the server"
out=$(J '_ini_list --json')
[[ "${out:0:1}" == "{" ]] && jq -e . <<< "$out" >/dev/null 2>&1 && pass "list --json: one JSON object, nothing else on standard output" || fail "list: ${out:0:200}"
jq -e '.scope == "server" and .app == null and .php == "8.4" and .versions == ["8.4"] and .fpm == true and (.settings | length) == 26' <<< "$out" >/dev/null \
    && pass "scope server, PHP 8.4 of the versions installed, the 26 settings" || fail "head: $(jq -c 'del(.settings)' <<< "$out")"
jq -e '.settings[] | select(.key == "memory_limit") | .source == "default" and .set == false and (.value | type) == "string" and (has("server_value") | not)' <<< "$out" >/dev/null \
    && pass "a setting nobody set: PHP's own value, source default, not set — and no server_value on the server's list" || fail "memory_limit: $(setting "$out" memory_limit)"
grep -q 'SETTING' <<< "$(H '_ini_list')" && pass "list without --json: the table, as before" || fail "list table"

echo "--- set, one and several"
: > "${TMP}/systemctl.log"
rc=0; out=$(H '_ini_set memory_limit=512M') || rc=$?
[[ $rc -eq 0 ]] && grep -qx 'memory_limit = 512M' "$G" && grep -qx 'memory_limit = 512M' "$C" && [[ "$(restarts)" == 1 ]] \
    && pass "set one: written for FPM and for the CLI, one restart" || fail "set rc=${rc}: ${out}"
out=$(J '_ini_list --json')
jq -e '.settings[] | select(.key == "memory_limit") | .value == "512M" and .source == "server" and .set == true' <<< "$out" >/dev/null \
    && pass "… and the list says so: 512M, source server, set" || fail "after set: $(setting "$out" memory_limit)"

: > "${TMP}/systemctl.log"; : > "${TMP}/notify.log"; : > "${TMP}/actions.log"
rc=0; out=$(H '_ini_set upload_max_filesize=600M max_input_vars=5000 display_errors=on') || rc=$?
[[ $rc -eq 0 ]] && grep -qx 'upload_max_filesize = 600M' "$G" && grep -qx 'max_input_vars = 5000' "$G" && grep -qx 'display_errors = On' "$G" && grep -qx 'max_input_vars = 5000' "$C" \
    && pass "set three in one command: all written, a flag in PHP's spelling" || fail "set 3 rc=${rc}: ${out}"
[[ "$(restarts)" == 1 ]] && pass "… one restart of PHP-FPM for the three" || fail "restarts: $(restarts)"
grep -qx 'post_max_size = 600M' "$G" && grep -qx 'memory_limit = 600M' "$G" && grep -q 'post_max_size was' <<< "$out" \
    && pass "… and what would cap an upload is raised with it, and said (post_max_size, memory_limit)" || fail "cascade: ${out}"
[[ "$(grep -c '^INI SET: ' "${TMP}/actions.log")" == 3 ]] && [[ "$(wc -l < "${TMP}/notify.log")" -ge 1 ]] && grep -q '3 settings' "${TMP}/notify.log" && grep -q 'upload_max_filesize = 600M, max_input_vars = 5000, display_errors = On' "${TMP}/notify.log" \
    && pass "logged one by one, notified once with the three" || fail "log: $(cat "${TMP}/actions.log") / $(cat "${TMP}/notify.log")"

# A companion given below the value it must hold is raised too, whatever the order.
rc=0; out=$(H '_ini_set post_max_size=64M upload_max_filesize=700M') || rc=$?
[[ $rc -eq 0 ]] && grep -qx 'upload_max_filesize = 700M' "$G" && grep -qx 'post_max_size = 700M' "$G" \
    && pass "post_max_size given below the upload size in the same command: raised to it" || fail "order rc=${rc}: ${out} / $(cat "$G")"

rc=0; out=$(H '_ini_set memory_limit 768M') || rc=$?
[[ $rc -eq 0 ]] && grep -qx 'memory_limit = 768M' "$G" && pass "set <key> <value>, in two words: still taken" || fail "two words rc=${rc}: ${out}"
rc=0; out=$(H "_ini_set \"'max_input_time=120'\"") || rc=$?
[[ $rc -eq 0 ]] && grep -qx 'max_input_time = 120' "$G" && pass "a pair that arrives with its quotes around it: taken without them" || fail "quoted rc=${rc}: ${out}"

echo "--- set: one refused, nothing written"
cp "$G" "${TMP}/g.before"; : > "${TMP}/systemctl.log"
for bad in 'memory_limit=1G open_basedir=/' 'memory_limit=1G auto_prepend_file=/tmp/x.php' 'memory_limit=1G disable_functions=' 'memory_limit=1G bogus_key=1' \
           'memory_limit=1G max_input_vars=many' 'memory_limit=1G memory_limit=2G' 'memory_limit=' 'memory_limit=1G upload_max_filesize' 'date.timezone=Mars/Olympus'; do
    rc=0; out=$(H "_ini_set ${bad}") || rc=$?
    [[ $rc -ne 0 ]] && cmp -s "$G" "${TMP}/g.before" || fail "not refused whole: ${bad} (rc=${rc}) ${out}"
done
[[ "$(restarts)" == 0 ]] && pass "a denied key, an unknown one, a bad value, a key twice, no value, a word that is not a pair, a timezone that is not one: refused, nothing written, no restart" || fail "restarted: $(cat "${TMP}/systemctl.log")"
out=$(H '_ini_set memory_limit=1G open_basedir=/')
grep -q "'open_basedir' cannot be set" <<< "$out" && pass "… and it says which one, and why" || fail "why: ${out}"
out=$(H '_ini_set memory_limit=')
grep -q 'cipi ini unset memory_limit' <<< "$out" && pass "no value: names cipi ini unset" || fail "no value: ${out}"

echo "--- an app"
: > "${TMP}/systemctl.log"
rc=0; out=$(H '_ini_set max_input_vars=9000 display_errors=off --app=shop') || rc=$?
[[ $rc -eq 0 && "$(jq -c '.shop.ini' "${TMP}/apps.json")" == '{"max_input_vars":"9000","display_errors":"Off"}' ]] \
    && pass "set two for an app: in apps.json" || fail "app set rc=${rc}: ${out} / $(jq -c .shop "${TMP}/apps.json")"
grep -q 'max_input_vars\] = 9000' "$P" && grep -q 'display_errors\] = Off' "$P" && [[ "$(restarts)" == 1 ]] \
    && pass "… in its PHP-FPM pool, one restart" || fail "pool: $(grep -n 'max_input_vars\|display_errors' "$P") restarts=$(restarts)"
grep -qx 'max_input_vars = 5000' "$G" && pass "… and the server's value is left as it was" || fail "server changed: $(grep max_input_vars "$G")"
out=$(J '_ini_list --app=shop --json')
jq -e '.scope == "app" and .app == "shop" and .php == "8.4" and .fpm == true' <<< "$out" >/dev/null && pass "list --app --json: scope app" || fail "app head: $(jq -c 'del(.settings)' <<< "$out")"
jq -e '.settings[] | select(.key == "max_input_vars") | .value == "9000" and .source == "app" and .set == true and .server_value == "5000"' <<< "$out" >/dev/null \
    && pass "a value of its own: source app, set, with the server's value it would follow" || fail "max_input_vars: $(setting "$out" max_input_vars)"
jq -e '.settings[] | select(.key == "upload_max_filesize") | .value == "700M" and .source == "server" and .set == false and .server_value == "700M"' <<< "$out" >/dev/null \
    && pass "a value it follows: the server's, not set here" || fail "upload: $(setting "$out" upload_max_filesize)"
jq -e '.settings[] | select(.key == "memory_limit") | .value == "384M" and .source == "limit" and .set == false' <<< "$out" >/dev/null \
    && pass "memory_limit: what cipi app limits gives the app, source limit" || fail "memory: $(setting "$out" memory_limit)"
jq -e '.fpm == false' <<< "$(J '_ini_list --app=octo --json')" >/dev/null && jq -e '.fpm == false' <<< "$(J '_ini_list --app=nodey --json')" >/dev/null \
    && pass "an Octane app, a Node app: fpm false — a pool value would not reach them" || fail "fpm: $(J '_ini_list --app=octo --json' | jq -c 'del(.settings)')"
rc=0; out=$(H '_ini_list --app=nobody --json') || rc=$?
[[ $rc -ne 0 ]] && grep -q "App 'nobody' not found" <<< "$out" && pass "an app that is not one: refused" || fail "nobody rc=${rc}: ${out}"

echo "--- unset, one and several"
: > "${TMP}/systemctl.log"; : > "${TMP}/actions.log"
rc=0; out=$(H '_ini_unset max_input_vars display_errors --app=shop') || rc=$?
[[ $rc -eq 0 && "$(jq -c '.shop.ini' "${TMP}/apps.json")" == '{}' ]] && ! grep -q 'max_input_vars\] = 9000' "$P" && [[ "$(restarts)" == 1 ]] \
    && pass "unset two for an app: gone from apps.json and from its pool, one restart" || fail "app unset rc=${rc}: ${out} / $(jq -c .shop.ini "${TMP}/apps.json")"
jq -e '.settings[] | select(.key == "max_input_vars") | .value == "5000" and .source == "server" and .set == false' <<< "$(J '_ini_list --app=shop --json')" >/dev/null \
    && pass "… it follows the server again" || fail "after unset"
: > "${TMP}/systemctl.log"
rc=0; out=$(H '_ini_unset max_input_vars display_errors max_input_time') || rc=$?
[[ $rc -eq 0 ]] && ! grep -q '^max_input_vars\|^display_errors\|^max_input_time' "$G" "$C" && grep -qx 'upload_max_filesize = 700M' "$G" && [[ "$(restarts)" == 1 ]] \
    && pass "unset three for the server: gone for FPM and the CLI, the others kept, one restart" || fail "unset rc=${rc}: ${out} / $(cat "$G")"
[[ "$(grep -c '^INI UNSET: ' "${TMP}/actions.log")" == 5 ]] && pass "each one logged" || fail "log: $(cat "${TMP}/actions.log")"
cp "$G" "${TMP}/g.before"
rc=0; out=$(H '_ini_unset memory_limit open_basedir') || rc=$?
[[ $rc -ne 0 ]] && cmp -s "$G" "${TMP}/g.before" && pass "unset with a key that is not one: refused, nothing taken back" || fail "unset bad rc=${rc}: ${out}"
rc=0; out=$(H '_ini_unset') || rc=$?
[[ $rc -ne 0 ]] && grep -q 'Usage: cipi ini unset' <<< "$out" && pass "unset with no key: its usage" || fail "unset usage: ${out}"

echo "--- the panel API, help, completion"
S=$(sed -n "/<<'SUDOEOF'/,/^SUDOEOF/p" "${LIB}/cipi-api-sudoers.sh")
ok=1
for line in '/usr/local/bin/cipi ini list, \' '/usr/local/bin/cipi ini list *, \' '/usr/local/bin/cipi ini keys --json, \' '/usr/local/bin/cipi ini set *, \' '/usr/local/bin/cipi ini unset *, \'; do
    grep -qF "$line" <<< "$S" || { ok=0; fail "sudoers: no ${line}"; }
done
(( ok == 1 )) && pass "sudoers: www-data may list, read the keys, set and unset"
! grep -qE 'cipi ini reset|cipi ini \*,|cipi ini disable remove|cipi ini get' <<< "$S" && pass "sudoers: not reset, not every cipi ini, not disable remove" || fail "sudoers: too much"
if command -v visudo >/dev/null 2>&1; then
    sed '1d;$d' <<< "$S" > "${TMP}/sudoers" && visudo -cqf "${TMP}/sudoers" >/dev/null 2>&1 && pass "sudoers: visudo accepts it" || fail "visudo: $(visudo -cf "${TMP}/sudoers" 2>&1 | head -2)"
fi
grep -qF 'cipi ini list [--app=<app>] [--json]' "${ROOT}/cipi" && grep -qF 'cipi ini set <key>=<value> [<key>=<value>…]' "${ROOT}/cipi" && grep -qF 'cipi ini unset <key> [<key>…] [--app=<app>]' "${ROOT}/cipi" \
    && pass "cipi help ini: --json, several pairs, several keys" || fail "help"
grep -qF '"$w1" == "list" || "$w1" == "keys"' "${LIB}/completion.sh" && pass "completion: --json for list and keys" || fail "completion"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
