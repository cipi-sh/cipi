#!/bin/bash
# Cipi 6.0.2 regression checks.
#  - The scanner's engines are installed with the command's own yes: from the
#    panel (no terminal) 6.0.0 refused every one ("pass --yes").
#  - /etc/cipi/version is readable by the panel's API (#651): written 644 by
#    setup and self-update, made so by the migration, kept so by the API's
#    access sweep; the API may also ask `sudo cipi version`.
# Run from repo root: bash tests/verify-6.0.2.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== Cipi 6.0.2 regression checks ==="

v=$(tr -d "[:space:]" < "${ROOT}/version.md"); [[ "$(printf "%s\n%s\n" 6.0.2 "$v" | sort -V | head -1)" == 6.0.2 ]] && pass "version.md >= 6.0.2" || fail "version.md: $v"
grep -q '^## \[6.0.2\]' "${ROOT}/CHANGELOG.md" && pass "CHANGELOG 6.0.2" || fail "CHANGELOG"
bash -n "${LIB}/migrations/6.0.2.sh" && pass "migration parses" || fail "migration parse"

echo "--- the scanner's engines: the command's own yes"
mkdir -p "$TMP/lib"
# A cipi package that records what it is asked, and refuses as the real one does without --yes.
cat > "$TMP/lib/package.sh" <<EOF
package_command() {
    echo "\$*" >> '$TMP/package.log'
    case " \$* " in *" --yes "*) return 0 ;; *) echo "[ERROR] Installing packages is never implicit: pass --yes" >&2; return 1 ;; esac
}
EOF
H="export CIPI_LIB='${LIB}' CIPI_CONFIG='$TMP/cfg' CIPI_LOG='$TMP/log'; RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=;"
H+=" source '${LIB}/common.sh' 2>/dev/null; source '${LIB}/secscan.sh'; CIPI_LIB='$TMP/lib';"
H+=" _ss_tools_update() { :; }; set -euo pipefail;"
o=$(bash -c "$H _ss_tools_install all laravel" 2>&1 < /dev/null)
[[ "$(sort "$TMP/package.log" | paste -sd'|')" == "install sec-gitleaks --yes|install sec-nikto --yes|install sec-nuclei --yes|install sec-semgrep --yes|install sec-trivy --yes|install sec-zap --yes" ]] \
    && pass "every engine asked of cipi package with --yes, as the panel's job runs it (no terminal)" || fail "asked: $(paste -sd'|' "$TMP/package.log")"
[[ "$o" != *"Not installed"* && "$o" != *"pass --yes"* ]] && pass "none refused" || fail "output: $o"
: > "$TMP/package.log"
o=$(bash -c "$H _ss_tools_install standard wordpress" 2>&1 < /dev/null)
[[ "$(sort "$TMP/package.log" | paste -sd' ')" == "install sec-gitleaks --yes install sec-nuclei --yes install sec-trivy --yes install sec-wpscan --yes install wp-cli --yes" ]] \
    && pass "the standard engines of a WordPress app, the same" || fail "standard: $(paste -sd'|' "$TMP/package.log")"
# In a terminal without --yes: asked once, and a no installs nothing.
if command -v script >/dev/null 2>&1; then
    : > "$TMP/package.log"
    printf '%s\n' "$H _ss_tools_install all laravel" > "$TMP/tty.sh"
    o=$(printf 'n\n' | script -qec "bash '$TMP/tty.sh'" /dev/null 2>&1)
    [[ "$o" == *"Install the engines?"* && "$o" == *"The engines are not installed"* && ! -s "$TMP/package.log" ]] \
        && pass "in a terminal: asked once, for all of them — no installs nothing" || fail "tty: $(tr -d '\r' <<< "$o" | tail -3) / $(paste -sd'|' "$TMP/package.log")"
fi

echo "--- the version of Cipi, readable by the API (#651)"
grep -qE '^ {4}echo "\$BUILD" > /etc/cipi/version$' "${ROOT}/setup.sh" && grep -A1 'echo "$BUILD" > /etc/cipi/version' "${ROOT}/setup.sh" | grep -q 'chmod 644 /etc/cipi/version' \
    && pass "setup writes it 644" || fail "setup"
grep -A2 'echo "$nv" > "${CIPI_CONFIG}/version"' "${LIB}/self-update.sh" | grep -q 'chmod 644 "${CIPI_CONFIG}/version"' \
    && pass "self-update writes it 644" || fail "self-update"
grep -q '_cipi_safe_chmod 644 "${CIPI_CONFIG}/version"' "${LIB}/common.sh" && pass "the API's access sweep keeps it 644" || fail "ensure_apps_json_api_access"
grep -qE '^ +/usr/local/bin/cipi version, \\$' "${LIB}/cipi-api-sudoers.sh" && pass "the panel's sudoers: cipi version, for the API to ask" || fail "sudoers"

mig() { CIPI_CONFIG="$TMP/etc" bash "${LIB}/migrations/6.0.2.sh" 2>&1; }
mkdir -p "$TMP/etc"; echo 6.0.1 > "$TMP/etc/version"; chmod 600 "$TMP/etc/version"
o=$(mig); [[ "$(stat -c '%a' "$TMP/etc/version")" == 644 && "$o" == *"600 → 644"* ]] && pass "migration: root's alone (600) → 644, said" || fail "migration: $o"
o=$(mig); [[ "$o" == *"readable already"* ]] && pass "run again: nothing changed" || fail "again: $o"
rm -f "$TMP/etc/version"; echo x > "$TMP/target"; chmod 600 "$TMP/target"; ln -s "$TMP/target" "$TMP/etc/version"
o=$(mig); [[ "$(stat -c '%a' "$TMP/target")" == 600 && "$o" == *"is a link"* ]] && pass "a link: not followed, left as it is" || fail "link: $o"
rm -f "$TMP/etc/version"; o=$(mig); [[ $? -eq 0 && "$o" == *"complete"* ]] && pass "no version file: nothing to do, no error" || fail "absent: $o"

echo ""; echo "=== ${PASS} passed, ${FAIL} failed ==="; [[ "$FAIL" -eq 0 ]]
