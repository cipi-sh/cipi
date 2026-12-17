#!/bin/bash
# Cipi 5.34.0 — Deployer's verbosity on `cipi deploy`: -v, -vv, -vvv,
# --verbose (= -v), --verbose=1|2|3. Until now an option with one dash was
# dropped without a word (parse_args reads --name alone), so a deploy asked
# to be verbose ran as quiet as ever.
#  - the option reaches `dep deploy` and `dep rollback`, after -f <file>
#    (the process pattern --status looks for still matches);
#  - any other option with one dash is refused before anything runs;
#  - `cipi deploy -vvv` with a default app (cipi use) gets the app filled in.
# Run from repo root: bash tests/verify-deploy-verbose.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== cipi deploy -v|-vv|-vvv ==="

for f in deploy.sh use.sh completion.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"
grep -q '"cipi deploy <app> -v|-vv|-vvv"' "${ROOT}/cipi" && pass "cipi help deploy" || fail "help"
grep -q 'else sub="-v -vv -vvv --verbose= --snapshot' "${LIB}/completion.sh" && pass "completion" || fail "completion"

cat > "${TMP}/h.sh" <<EOH
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
error() { echo "[ERROR] \$*" >&2; }; info() { echo "[INFO] \$*"; }; warn() { echo "[WARN] \$*"; }
parse_args() { for arg in "\$@"; do case "\$arg" in --*=*) k="\${arg%%=*}"; k="\${k#--}"; printf -v "ARG_\${k//-/_}" '%s' "\${arg#*=}" ;; --*) k="\${arg#--}"; printf -v "ARG_\${k//-/_}" '%s' true ;; esac; done; }
export CIPI_LIB="${LIB}"
source "${LIB}/deploy.sh"
EOH
opts() { bash -c "source '${TMP}/h.sh'; _deploy_dep_opts \"\$@\" && echo \"[\${DEPLOY_DEP_OPTS}]\"" _ "$@" 2>&1; }
[[ "$(opts)" == "[]" && "$(opts --snapshot --rollback-on-unhealthy)" == "[]" ]] && pass "none: none (Cipi's own options are not Deployer's)" || fail "none: $(opts)"
[[ "$(opts -v)" == "[-v]" && "$(opts -vv)" == "[-vv]" && "$(opts -vvv)" == "[-vvv]" ]] && pass "-v, -vv, -vvv" || fail "short: $(opts -v) $(opts -vv) $(opts -vvv)"
[[ "$(opts --verbose)" == "[-v]" && "$(opts --verbose=2)" == "[-vv]" && "$(opts --verbose=3)" == "[-vvv]" ]] && pass "--verbose, --verbose=2, --verbose=3" || fail "long: $(opts --verbose) $(opts --verbose=2)"
[[ "$(opts --snapshot -vvv --rollback)" == "[-vvv]" && "$(opts -v -vvv -vv)" == "[-vvv]" ]] && pass "among other options; the highest one asked wins" || fail "mixed: $(opts -v -vvv -vv)"
o=$(opts --verbose=9); r=$?
[[ $r -ne 0 ]] && grep -q -- '--verbose takes 1, 2 or 3' <<< "$o" && pass "--verbose=9: refused" || fail "verbose=9: ${o}"
for bad in -vvvv -q -f -o -x '-vvv;id' '-v v'; do
    o=$(opts "$bad"); r=$?
    [[ $r -ne 0 ]] && grep -q "Unknown option" <<< "$o" || { fail "'${bad}' not refused: ${o}"; bad=""; break; }
done
[[ -n "$bad" ]] && pass "any other option with one dash: refused, not ignored (-vvvv, -q, -f, -o, …)"

# The command line Deployer is run with: a deploy, and a rollback.
mkdir -p "${TMP}/bin" "${TMP}/home/shop/.deployer" "${TMP}/home/shop/.dep" "${TMP}/log"
: > "${TMP}/home/shop/.deployer/deploy.php"
cat > "${TMP}/bin/sudo" <<STUB
#!/bin/bash
# sudo -u <app> bash -c "<command>": the command is what is recorded.
echo "\${@: -1}" >> "${TMP}/ran"
STUB
chmod +x "${TMP}/bin/sudo"
cat > "${TMP}/run.sh" <<EOH
source '${TMP}/h.sh'
export PATH="${TMP}/bin:\${PATH}"
success() { :; }; step() { :; }; log_action() { :; }; cipi_notify() { :; }
app_exists() { [[ "\$1" == shop ]]; }; app_get() { [[ "\$2" == php ]] && echo 8.5; return 0; }
_deploy_assert_php_compat() { :; }; ensure_app_logs_permissions() { :; }; _deploy_branch_resolve() { :; }
_deploy_predeploy_snapshot() { :; }; deploy_log_file() { echo "${TMP}/log/deploy.log"; }; deploy_current_release() { echo 7; }
deploy_log_open() { :; }; deploy_log_close() { :; }; deploy_log_tee() { cat >/dev/null; }
_deploy_cleanup_only() { return 1; }
# What follows the run of Deployer is not this test's: the command ends there.
_deploy_apply_yml() { exit 0; }; _deploy_timeout_note() { exit 0; }; fmt_duration() { echo 1s; }
deploy_command "\$@"
EOH
run() { : > "${TMP}/ran"; bash "${TMP}/run.sh" "$@" </dev/null >"${TMP}/out" 2>&1; }
if grep -q 'local home="/home/${app}"' "${LIB}/deploy.sh"; then
    # _deploy_run reads /home/<app>/.deployer/deploy.php: made for the run, as root, and removed.
    if [[ $EUID -eq 0 && ! -e /home/shop ]]; then
        mkdir -p /home/shop/.deployer /home/shop/.dep && : > /home/shop/.deployer/deploy.php
        trap 'rm -rf "${TMP:?}" /home/shop' EXIT
        run shop -vvv
        grep -q 'dep deploy -f /home/shop/.deployer/deploy.php -vvv 2>&1' "${TMP}/ran" && grep -q "Deploying 'shop'...  (Deployer -vvv)" "${TMP}/out" \
            && pass "cipi deploy shop -vvv: dep deploy -f … -vvv, and the first line says so" || fail "deploy -vvv: $(cat "${TMP}/ran") $(cat "${TMP}/out")"
        run shop
        grep -q 'dep deploy -f /home/shop/.deployer/deploy.php 2>&1' "${TMP}/ran" && ! grep -q 'Deployer -v' "${TMP}/out" \
            && pass "cipi deploy shop: as it always was" || fail "deploy plain: $(cat "${TMP}/ran")"
        run shop --snapshot --verbose=2
        grep -q 'deploy.php -vv 2>&1' "${TMP}/ran" && pass "--verbose=2 with another option of Cipi's" || fail "verbose=2: $(cat "${TMP}/ran")"
        run shop -x; r=$?
        [[ ! -s "${TMP}/ran" ]] && grep -q "Unknown option '-x'" "${TMP}/out" && pass "cipi deploy shop -x: refused, Deployer not run" || fail "unknown: $(cat "${TMP}/ran") $(cat "${TMP}/out")"
    else
        pass "(not root, or /home/shop exists: the run of Deployer is not checked)"
    fi
fi
grep -q 'dep rollback -f ${home}/.deployer/deploy.php${DEPLOY_DEP_OPTS:+ ${DEPLOY_DEP_OPTS}} 2>&1' "${LIB}/deploy.sh" && pass "a rollback takes it too" || fail "rollback"
grep -q '\*"dep deploy -f /home/${app}/.deployer/deploy.php"\*' "${LIB}/deploy.sh" && pass "--status still finds the process: the option comes after the file" || fail "live pids pattern"

# cipi deploy -vvv with a default app.
o=$(bash -c "RED=; YELLOW=; DIM=; NC=; source '${LIB}/use.sh'; use_default_app() { echo shop; }; app_exists() { return 0; }; EUID_=1; use_fill_args deploy -vvv 2>/dev/null; echo \"\${USE_ARGV[*]}\"" 2>/dev/null)
[[ "$o" == "shop -vvv" ]] && pass "cipi deploy -vvv with a default app (cipi use): the app is filled in" || fail "use: ${o}"
o=$(bash -c "RED=; YELLOW=; DIM=; NC=; source '${LIB}/use.sh'; use_default_app() { echo shop; }; app_exists() { return 0; }; use_fill_args deploy blog -vvv 2>/dev/null; echo \"\${USE_ARGV[*]}\"" 2>/dev/null)
[[ "$o" == "blog -vvv" ]] && pass "…and a name that is given stays the one meant" || fail "use named: ${o}"

echo ""; echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
