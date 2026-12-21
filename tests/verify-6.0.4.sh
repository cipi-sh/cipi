#!/bin/bash
# Cipi 6.0.4 regression checks.
#  - setup.sh says so when the Ubuntu release is not 24.04 or 26.04 LTS, and
#    goes on: an interim release after 24.04 still installs, as since 5.5.0;
#    an older release is still refused.
# check_requirements runs on a copy of setup.sh that reads a fake root under
# the temp dir: no root, nothing outside the temp dir is read or changed.
# Run from repo root: bash tests/verify-6.0.4.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== Cipi 6.0.4 regression checks ==="

v=$(tr -d "[:space:]" < "${ROOT}/version.md"); [[ "$(printf "%s\n%s\n" 6.0.4 "$v" | sort -V | head -1)" == 6.0.4 ]] && pass "version.md >= 6.0.4" || fail "version.md: $v"
grep -q '^## \[6.0.4\]' "${ROOT}/CHANGELOG.md" && pass "CHANGELOG 6.0.4" || fail "CHANGELOG"
bash -n "${ROOT}/setup.sh" && pass "setup.sh parses" || fail "setup.sh parse"

echo "--- the Ubuntu release"
R="${TMP}/r"; mkdir -p "${R}/bin"
printf '#!/bin/bash\necho none; exit 1\n' > "${R}/bin/systemd-detect-virt"; chmod +x "${R}/bin/systemd-detect-virt"
{
    echo 'RED=""; GREEN=""; YELLOW=""; BOLD=""; NC=""'
    echo 'step_msg() { :; }; id() { echo 0; }'
    sed -n '/^detect_container()/,/^}/p; /^check_requirements()/,/^}/p' "${ROOT}/setup.sh" \
        | sed -e "s#/\\.dockerenv#${R}/root/.dockerenv#g" -e "s#/run/#${R}/root/run/#g" \
              -e "s#/proc/#${R}/root/proc/#g" -e "s#/etc/os-release#${R}/root/etc/os-release#g"
} > "${R}/req.sh"
grep -q '^check_requirements()' "${R}/req.sh" && pass "check_requirements is in setup.sh" || fail "check_requirements not found"
req() {   # <VERSION_ID> → the output; the exit status is check_requirements'
    rm -rf "${R:?}/root"; mkdir -p "${R}/root/etc" "${R}/root/run" "${R}/root/proc/sys/kernel" "${R}/root/proc/1"
    printf 'ID=ubuntu\nVERSION_ID="%s"\n' "$1" > "${R}/root/etc/os-release"
    echo "6.8.0-45-generic" > "${R}/root/proc/sys/kernel/osrelease"
    printf 'HOME=/\0TERM=linux\0' > "${R}/root/proc/1/environ"
    PATH="${R}/bin:${PATH}" bash -c 'set -e; set -o pipefail; source "$0"; check_requirements' "${R}/req.sh" 2>&1
}
for u in 24.04 26.04; do
    out=$(req "$u"); rc=$?
    [[ $rc -eq 0 ]] && grep -q "Ubuntu ${u} — root" <<< "$out" && ! grep -q 'not an LTS release' <<< "$out" \
        && pass "Ubuntu ${u}: installs, nothing to say" || fail "Ubuntu ${u} (rc=${rc}): ${out}"
done
for u in 24.10 25.04 25.10 26.10; do
    out=$(req "$u"); rc=$?
    [[ $rc -eq 0 ]] && grep -q "Ubuntu ${u} is not an LTS release: Cipi is built and tested on 24.04 LTS and 26.04 LTS" <<< "$out" \
        && grep -q "Ubuntu ${u} — root" <<< "$out" \
        && pass "Ubuntu ${u}: installs, and setup.sh says it is not tested there" || fail "Ubuntu ${u} (rc=${rc}): ${out}"
done
out=$(req 22.04); rc=$?
[[ $rc -eq 1 ]] && grep -q 'requires Ubuntu 24.04+ (found: 22.04)' <<< "$out" && ! grep -q 'not an LTS release' <<< "$out" \
    && pass "Ubuntu 22.04: refused, as before" || fail "22.04 (rc=${rc}): ${out}"
w=$(sed -n '/^check_requirements()/,/^}/p' "${ROOT}/setup.sh" | grep -c 'not an LTS release')
[[ "$w" -eq 1 ]] && pass "one warning, in check_requirements" || fail "warning lines: ${w}"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
