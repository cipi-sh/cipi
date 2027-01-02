#!/bin/bash
# Cipi 5.34.0 — the PHP security release of 2026-12-17: 8.2.37, 8.3.38,
# 8.4.29, 8.5.14 and 8.6.1.
#  - php_security_floor is raised to them; the releases that were the floor
#    until today (8.2.36, 8.3.37, 8.4.28, 8.5.13, 8.6.0) are reported
#    vulnerable (distro for an Ubuntu archive build, which backports).
#  - migration 5.34.0 runs `cipi php upgrade`, and a failure of it does not
#    fail the migration (self-update would refuse the whole release).
# Run from repo root: bash tests/verify-php-security-2026-12-17.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== PHP security release of 2026-12-17 ==="

bash -n "${LIB}/common.sh" && bash -n "${LIB}/migrations/5.34.0.sh" && pass "common.sh and migration 5.34.0 parse" || fail "parse"
v=$(tr -d '[:space:]' < "${ROOT}/version.md"); [[ "$(printf '%s\n%s\n' 5.34.0 "$v" | sort -V | head -1)" == 5.34.0 ]] && pass "version.md is ${v} (>= 5.34.0)" || fail "version.md: ${v}"

mkdir -p "${TMP}/bin"
setphp() {   # <branch> <full> [extra] [package version]
    cat > "${TMP}/bin/php$1" <<STUB
#!/bin/bash
case "\$2" in *PHP_EXTRA_VERSION*) printf '%s' "${3:-}" ;; *) printf '%s' "$2" ;; esac
STUB
    chmod +x "${TMP}/bin/php$1"; echo "${4:-$2-1+ubuntu24.04.1+deb.sury.org+1}" > "${TMP}/pkg$1"
}
cat > "${TMP}/bin/dpkg-query" <<STUB
#!/bin/bash
for a in "\$@"; do [[ "\$a" == php*-fpm ]] && { v="\${a#php}"; cat "${TMP}/pkg\${v%-fpm}" 2>/dev/null; }; done
STUB
chmod +x "${TMP}/bin/dpkg-query"
printf 'ID=ubuntu\n' > "${TMP}/os-release"   # the same answers on a Debian machine
L() { bash -c "export PATH='${TMP}/bin':\$PATH CIPI_OS_RELEASE='${TMP}/os-release'; source '${LIB}/distro.sh'; $(sed -n '/^version_at_least() {/,/^}/p;/^php_security_floor() {/,/^}/p;/^php_security_state() {/,/^}/p' "${LIB}/common.sh"); $1" 2>&1; }

[[ "$(L 'for v in 8.2 8.3 8.4 8.5 8.6; do printf "%s " "$(php_security_floor $v)"; done')" == "8.2.37 8.3.38 8.4.29 8.5.14 8.6.1 " ]] \
    && pass "the floors: 8.2.37, 8.3.38, 8.4.29, 8.5.14, 8.6.1" || fail "floors: $(L 'for v in 8.2 8.3 8.4 8.5 8.6; do printf "%s " "$(php_security_floor $v)"; done')"
[[ -z "$(L 'php_security_floor 8.1')$(L 'php_security_floor 7.4')" ]] && pass "8.1 and older: still none (end of life)" || fail "eol floor"
ok=true
for pair in "8.2 8.2.36" "8.3 8.3.37" "8.4 8.4.28" "8.5 8.5.13" "8.6 8.6.0"; do
    set -- $pair; setphp "$1" "$2"
    [[ "$(L "php_security_state $1")" == "vulnerable $2" ]] || { ok=false; fail "$2: $(L "php_security_state $1")"; }
done
[[ "$ok" == true ]] && pass "what was the floor until today (8.2.36, 8.3.37, 8.4.28, 8.5.13, 8.6.0) is vulnerable now"
ok=true
for pair in "8.2 8.2.37" "8.3 8.3.38" "8.4 8.4.29" "8.5 8.5.14" "8.6 8.6.1" "8.6 8.6.2" "8.5 8.5.20"; do
    set -- $pair; setphp "$1" "$2"
    [[ "$(L "php_security_state $1")" == "patched $2" ]] || { ok=false; fail "$2: $(L "php_security_state $1")"; }
done
[[ "$ok" == true ]] && pass "the releases of 2026-12-17, and anything newer, are patched"
setphp 8.3 8.3.6 "" "8.3.6-0ubuntu0.24.04.9"
[[ "$(L 'php_security_state 8.3')" == "distro 8.3.6" ]] && pass "an Ubuntu archive build below the floor: distro (Ubuntu backports), not vulnerable" || fail "distro: $(L 'php_security_state 8.3')"
setphp 8.6 8.6.1 RC1
[[ "$(L 'php_security_state 8.6')" == "prerelease 8.6.1RC1" ]] && pass "a release candidate is still a pre-release, whatever its number" || fail "rc: $(L 'php_security_state 8.6')"
setphp 8.1 8.1.34
[[ "$(L 'php_security_state 8.1')" == "eol 8.1.34" ]] && pass "8.1: end of life, none of these fixes" || fail "eol: $(L 'php_security_state 8.1')"
grep -q '2026-12-17: 8.2.37, 8.3.38, 8.4.29, 8.5.14 and 8.6.1' "${LIB}/common.sh" && grep -q 'CVE-2026-128988' "${LIB}/common.sh" && grep -q 'CVE-2026-151070' "${LIB}/common.sh" \
    && pass "the comment above the floor names the release and what it fixes" || fail "floor comment"

# The migration: cipi php upgrade, now; a failure is a warning.
M="${TMP}/m"; mkdir -p "${M}/lib"
cp "${LIB}/common.sh" "${M}/lib/common.sh"
printf '_php_upgrade() { echo "php upgrade ran"; return ${STUB_RC:-0}; }\n' > "${M}/lib/php.sh"
o=$(CIPI_LIB="${M}/lib" CIPI_CONFIG="${M}/cfg" CIPI_LOG="${M}/log" bash "${LIB}/migrations/5.34.0.sh" 2>&1); r=$?
[[ $r -eq 0 ]] && grep -q 'php upgrade ran' <<< "$o" && grep -q 'Migration 5.34.0 complete' <<< "$o" && ! grep -q WARNING <<< "$o" \
    && pass "migration 5.34.0 runs cipi php upgrade" || fail "migration: rc=${r} ${o}"
o=$(STUB_RC=1 CIPI_LIB="${M}/lib" CIPI_CONFIG="${M}/cfg" CIPI_LOG="${M}/log" bash "${LIB}/migrations/5.34.0.sh" 2>&1); r=$?
[[ $r -eq 0 ]] && grep -q 'WARNING: a PHP version is below the patched release, or the upgrade failed — run: cipi php upgrade' <<< "$o" && grep -q 'Migration 5.34.0 complete' <<< "$o" \
    && pass "…an upgrade that fails is a warning, and the migration completes (the release is not refused)" || fail "migration fail: rc=${r} ${o}"
rm -f "${M}/lib/php.sh"
o=$(CIPI_LIB="${M}/lib" CIPI_CONFIG="${M}/cfg" CIPI_LOG="${M}/log" bash "${LIB}/migrations/5.34.0.sh" 2>&1); r=$?
[[ $r -eq 0 ]] && grep -q 'php.sh is missing — run: cipi php upgrade' <<< "$o" && pass "…and so is a missing php.sh" || fail "migration no php.sh: rc=${r} ${o}"

echo ""; echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
