#!/bin/bash
# Cipi 5.28.1 — PHP functions disabled for one app (#617).
#  `cipi ini disable list|add|remove <function>[,…] --app=<app>`: the list is
#  in apps.json (.disable_functions — not .ini, which `cipi ini reset --app`
#  drops) and in the app's PHP-FPM pool, php_admin_value[disable_functions].
#  Nothing is disabled unless asked. The panel API may list and add (sudoers),
#  never remove: the command refuses www-data too. `cipi ini set
#  disable_functions=…` is still refused, with a reason that is true.
# Run from repo root: bash tests/verify-ini-disable.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== cipi ini disable: PHP functions disabled for one app ==="
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }
command -v php >/dev/null 2>&1 || { echo "  (php not installed)"; exit 1; }
for f in ini.sh app.sh common.sh completion.sh cipi-api-sudoers.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"

# A server in a folder: PHP 8.4's pools, apps.json in a file, systemctl and
# php-fpm8.4 that log, php8.4 the PHP of the sandbox.
mkdir -p "${TMP}/bin" "${TMP}/etc/php/8.4/fpm/pool.d" "${TMP}/cfg" "${TMP}/log"
printf '%s\n' '#!/bin/bash' "echo \"\$*\" >> '${TMP}/systemctl.log'" 'exit 0' > "${TMP}/bin/systemctl"
printf '%s\n' '#!/bin/bash' 'exit 0' > "${TMP}/bin/php-fpm8.4"
printf '%s\n' '#!/bin/bash' 'exec php "$@"' > "${TMP}/bin/php8.4"
chmod +x "${TMP}/bin/"*
printf '%s\n' '{"shop":{"php":"8.4","domain":"shop.test","ini":{"max_input_vars":"5000"}},"octo":{"php":"8.4","octane":"frankenphp"},"nodey":{"runtime":"node","php":"8.4"},"rusty":{"node_framework":"laravel-rust","php":"8.4"}}' > "${TMP}/apps.json"
cat > "${TMP}/h.sh" <<EOH
export PATH="${TMP}/bin:\$PATH" CIPI_LIB="${LIB}" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log"
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
source "${LIB}/common.sh" 2>/dev/null
source "${LIB}/app.sh" 2>/dev/null
source "${LIB}/ini.sh"
vault_read() { cat "${TMP}/apps.json"; }
vault_write() { local t; t=\$(cat); [[ -n "\$t" ]] && printf '%s\n' "\$t" > "${TMP}/apps.json"; }
log_action() { echo "\$*" >> "${TMP}/actions.log"; }
cipi_notify() { echo "\$1" >> "${TMP}/notify.log"; }
_app_limit() { echo "\${3:-5}"; }
for fn in _create_fpm_pool _ini_disable _ini_reload; do
    eval "\$(declare -f \$fn | sed -e 's|/etc/php/|${TMP}/etc/php/|g')"
done
EOH
H() { bash -c "source '${TMP}/h.sh'; $1" 2>&1; }
P="${TMP}/etc/php/8.4/fpm/pool.d/shop.conf"
line() { grep -x 'php_admin_value\[disable_functions\] = .*' "$P"; }
list() { jq -r '(.shop.disable_functions // []) | join(",")' "${TMP}/apps.json"; }
H '_create_fpm_pool shop 8.4' >/dev/null
# What a Node or an Octane app has under pool.d: the webhook receiver's pool.
for a in nodey octo; do printf '[%s]\n; Cipi — webhook receiver only (test). The site itself is not PHP.\nuser = %s\n' "$a" "$a" > "${TMP}/etc/php/8.4/fpm/pool.d/${a}.conf"; done
cp "${TMP}/etc/php/8.4/fpm/pool.d/nodey.conf" "${TMP}/nodey.before"; cp "${TMP}/etc/php/8.4/fpm/pool.d/octo.conf" "${TMP}/octo.before"
[[ -f "$P" ]] && ! grep -q disable_functions "$P" && pass "an app's pool: no disable_functions (nothing unless asked)" || fail "pool: $(grep disable "$P")"

echo "--- list"
out=$(H '_ini_disable list --app=shop')
grep -q '^  none$' <<< "$out" && grep -qF 'exec,passthru,shell_exec,system,proc_open,popen,pcntl_exec' <<< "$out" \
    && pass "list: none, and what Cipi's webhook pools disable" || fail "list: ${out}"
out=$(H '_ini_disable list --app=shop --json')
jq -e '.app == "shop" and .php == "8.4" and .functions == [] and (.suggested | length) == 7' <<< "$out" >/dev/null \
    && pass "list --json: {app, php, functions: [], suggested}" || fail "json: ${out}"

echo "--- add"
: > "${TMP}/systemctl.log"
rc=0; out=$(H '_ini_disable add "exec,System shell_exec" --app=shop') || rc=$?
[[ $rc -eq 0 && "$(list)" == "exec,shell_exec,system" ]] && pass "add: commas and spaces, any case → exec,shell_exec,system" || fail "add rc=${rc}: ${out} [$(list)]"
[[ "$(line)" == 'php_admin_value[disable_functions] = exec,shell_exec,system' && "$(grep -c disable_functions "$P")" == 1 ]] \
    && pass "… in the pool, one line" || fail "pool line: $(line)"
grep -qxF 'php_admin_value[max_input_vars] = 5000' "$P" && pass "… the app's other settings as they were" || fail "ini override lost"
grep -q 'restart php8.4-fpm' "${TMP}/systemctl.log" && pass "… PHP-FPM 8.4 restarted" || fail "no restart: $(cat "${TMP}/systemctl.log")"
grep -q 'PHP functions disabled for shop' "${TMP}/notify.log" 2>/dev/null && grep -q 'INI DISABLE ADD: exec,system,shell_exec app=shop' "${TMP}/actions.log" \
    && pass "… notified and logged" || fail "notify/log: $(cat "${TMP}/notify.log" "${TMP}/actions.log" 2>/dev/null)"
out=$(H '_ini_disable list --app=shop --json')
jq -e '.functions == ["exec","shell_exec","system"]' <<< "$out" >/dev/null && pass "list --json: the three" || fail "json: ${out}"
: > "${TMP}/systemctl.log"
out=$(H '_ini_disable add exec --app=shop')
grep -q 'Nothing to change' <<< "$out" && [[ ! -s "${TMP}/systemctl.log" ]] && pass "add what is there: nothing to change, no restart" || fail "again: ${out}"
cp "${TMP}/apps.json" "${TMP}/before.json"
rc=0; out=$(H '_ini_disable add "exec;id" --app=shop') || rc=$?
[[ $rc -ne 0 ]] && grep -q "Not a PHP function name: 'exec;id'" <<< "$out" && cmp -s "${TMP}/apps.json" "${TMP}/before.json" \
    && pass "a name that is not a function name: refused, nothing written" || fail "bad name rc=${rc}: ${out}"
out=$(H '_ini_disable add nosuchfn_xyz --app=shop')
grep -q "does not know 'nosuchfn_xyz'" <<< "$out" && [[ "$(list)" == *nosuchfn_xyz* ]] && pass "a name PHP does not know: said, added" || fail "unknown: ${out}"
many=$(seq -f 'fn_%g' 1 101 | paste -sd, -)
rc=0; out=$(H "_ini_disable add ${many} --app=shop") || rc=$?
[[ $rc -ne 0 ]] && grep -q 'At most 100' <<< "$out" && pass "more than 100: refused" || fail "101: rc=${rc}"

echo "--- kept"
H '_create_fpm_pool shop 8.4' >/dev/null
[[ "$(line)" == 'php_admin_value[disable_functions] = exec,nosuchfn_xyz,shell_exec,system' ]] && pass "the pool written again (app edit, a PHP switch): the line is there" || fail "rewrite: $(line)"
H '_ini_reset --app=shop' >/dev/null
[[ "$(jq -c '.shop.ini' "${TMP}/apps.json")" == '{}' && -n "$(line)" ]] && pass "cipi ini reset --app: the overrides go, the disabled functions stay" || fail "reset: $(jq -c .shop "${TMP}/apps.json")"
rc=0; out=$(H '_ini_set disable_functions=exec --app=shop') || rc=$?
[[ $rc -ne 0 ]] && grep -q 'it is per app: cipi ini disable add' <<< "$out" && ! grep -q 'server-wide hardening' <<< "$out" \
    && pass "cipi ini set disable_functions=…: refused, pointing at cipi ini disable" || fail "ini set: ${out}"

echo "--- remove"
cp "${TMP}/apps.json" "${TMP}/before.json"; cp "$P" "${TMP}/before.conf"
rc=0; out=$(H 'SUDO_USER=www-data _ini_disable remove system --app=shop') || rc=$?
[[ $rc -ne 0 ]] && grep -q "at the server's shell only" <<< "$out" && cmp -s "${TMP}/apps.json" "${TMP}/before.json" && cmp -s "$P" "${TMP}/before.conf" \
    && pass "remove from the panel API (www-data): refused, nothing changed" || fail "www-data: rc=${rc} ${out}"
out=$(H '_ini_disable remove system,nosuchfn_xyz --app=shop')
[[ "$(list)" == "exec,shell_exec" && "$(line)" == 'php_admin_value[disable_functions] = exec,shell_exec' ]] && pass "remove: two gone, from apps.json and the pool" || fail "remove: ${out} [$(list)] $(line)"
H '_ini_disable remove exec,shell_exec --app=shop' >/dev/null
[[ "$(jq -r '.shop | has("disable_functions")' "${TMP}/apps.json")" == false && -z "$(line)" ]] && pass "the last one gone: no key, no line" || fail "empty: $(jq -c .shop "${TMP}/apps.json")"

echo "--- apps"
rc=0; out=$(H '_ini_disable add exec') || rc=$?
[[ $rc -ne 0 ]] && grep -q 'the list is per app' <<< "$out" && pass "no --app: refused (no server-wide list)" || fail "no app: ${out}"
rc=0; out=$(H '_ini_disable add exec --app=nodey') || rc=$?
[[ $rc -ne 0 ]] && grep -q 'not served by PHP-FPM' <<< "$out" && cmp -s "${TMP}/etc/php/8.4/fpm/pool.d/nodey.conf" "${TMP}/nodey.before" \
    && pass "a Node app: refused, its webhook receiver's pool not touched" || fail "node: ${out}"
rc=0; out=$(H '_ini_disable list --app=rusty') || rc=$?
[[ $rc -ne 0 ]] && grep -q 'not served by PHP-FPM' <<< "$out" && pass "a Laravel Rust app: refused" || fail "rust: ${out}"
rc=0; out=$(H '_ini_disable add exec --app=ghost') || rc=$?
[[ $rc -ne 0 ]] && grep -q "App 'ghost' not found" <<< "$out" && pass "an app that is not there: refused" || fail "ghost: ${out}"
rc=0; out=$(H '_ini_disable add exec --app=octo') || rc=$?
[[ $rc -ne 0 ]] && grep -q 'not served by PHP-FPM' <<< "$out" && cmp -s "${TMP}/etc/php/8.4/fpm/pool.d/octo.conf" "${TMP}/octo.before" \
    && pass "an Octane app: refused, the webhook receiver's pool on the server's domain not touched" || fail "octo: ${out}"
# A pool that is the receiver's alone, for an app that does not say so.
printf '[%s]\n; Cipi — webhook receiver only (test).\n' shop > "${TMP}/recv.conf"; cp "$P" "${TMP}/shop.keep"; cp "${TMP}/recv.conf" "$P"
rc=0; out=$(H '_ini_disable add exec --app=shop') || rc=$?
[[ $rc -ne 0 ]] && grep -q 'no PHP-FPM pool of its own' <<< "$out" && cmp -s "$P" "${TMP}/recv.conf" && pass "a pool that is the webhook receiver's alone: refused, not overwritten" || fail "recv: ${out}"
cp "${TMP}/shop.keep" "$P"

echo "--- the panel API, help, completion"
S=$(sed -n "/<<'SUDOEOF'/,/^SUDOEOF/p" "${LIB}/cipi-api-sudoers.sh")
grep -qF '/usr/local/bin/cipi ini disable list *' <<< "$S" && grep -qF '/usr/local/bin/cipi ini disable add *' <<< "$S" \
    && pass "sudoers: www-data may list and add" || fail "sudoers: no ini disable list/add"
! grep -qE 'cipi ini disable remove|cipi ini \*|cipi ini reset' <<< "$S" && pass "sudoers: not remove, nor reset, nor every cipi ini (list, keys, set and unset are the panel's since 5.35.0)" || fail "sudoers: too much"
if command -v visudo >/dev/null 2>&1; then
    sed '1d;$d' <<< "$S" > "${TMP}/sudoers" && visudo -cqf "${TMP}/sudoers" >/dev/null 2>&1 && pass "sudoers: visudo accepts it" || fail "visudo: $(visudo -cf "${TMP}/sudoers" 2>&1 | head -2)"
fi
grep -qF 'cipi ini disable add <fn>[,<fn>…] --app=<app>' "${ROOT}/cipi" && pass "cipi help ini: the three commands" || fail "help"
grep -q 'sub="list add remove"' "${LIB}/completion.sh" && pass "completion: cipi ini disable list|add|remove" || fail "completion"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
