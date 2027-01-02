#!/bin/bash
# setup.sh and the release of Ubuntu or Debian it finds.
#  - Ubuntu 24.04 LTS and 26.04 LTS, Debian 13 (#668): it goes on.
#  - Any other release, older or newer: it stops, before it has changed
#    anything, and the reason is still on the screen when it ends.
# check_requirements runs on a copy of setup.sh that reads a fake root under
# the temp dir: no root, nothing is installed or changed.
# Run from repo root: bash tests/verify-setup-ubuntu.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== setup.sh and the Ubuntu release ==="

bash -n "${ROOT}/setup.sh" && pass "setup.sh parses" || fail "setup.sh parse"

R="${TMP}/r"; mkdir -p "${R}/bin"
printf '#!/bin/bash\necho none; exit 1\n' > "${R}/bin/systemd-detect-virt"; chmod +x "${R}/bin/systemd-detect-virt"
{
    echo 'RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; BOLD=""; NC=""'
    # The screen: only what comes after the last clear can be read.
    echo 'clear() { echo "@CLEAR@"; }; sleep() { :; }; id() { echo 0; }'
    sed -n '/^step_msg()/,/^}/p; /^detect_container()/,/^}/p; /^CIPI_OS=/p; /^cipi_os_id()/p; /^cipi_os_name()/p; /^check_requirements()/,/^}/p' "${ROOT}/setup.sh" \
        | sed -e "s#/\\.dockerenv#${R}/root/.dockerenv#g" -e "s#/run/#${R}/root/run/#g" -e "s#/proc/#${R}/root/proc/#g" \
              -e "s#/etc/os-release#${R}/root/etc/os-release#g"
} > "${R}/setup.sh"

run() {   # <VERSION_ID line of os-release, or nothing> [ID] → everything printed
    rm -rf "${R:?}/root"; mkdir -p "${R}/root/etc" "${R}/root/run" "${R}/root/proc/sys/kernel" "${R}/root/proc/1"
    printf 'ID=%s\n%s\n' "${2:-ubuntu}" "$1" > "${R}/root/etc/os-release"
    echo "6.8.0-45-generic" > "${R}/root/proc/sys/kernel/osrelease"
    printf 'HOME=/\0TERM=linux\0' > "${R}/root/proc/1/environ"
    env -u VERSION_ID PATH="${R}/bin:${PATH}" bash -c 'set -e; set -o pipefail; source "$0"; check_requirements; echo "@GOES ON@"' "${R}/setup.sh" 2>&1
}
screen() { awk '/@CLEAR@/ { s = ""; next } { s = s $0 "\n" } END { printf "%s", s }'; }   # what is left to read

echo "--- the two releases Cipi is tested on"
for v in 24.04 26.04; do
    out=$(run "VERSION_ID=\"${v}\""); rc=$?
    [[ $rc -eq 0 && "$out" == *"Ubuntu ${v}"*"@GOES ON@"* && "$out" != *"Error"* ]] && pass "Ubuntu ${v}: goes on" || fail "Ubuntu ${v} (rc=${rc}): ${out}"
done

echo "--- any other release"
refused() {   # <VERSION_ID line> <version in the message> <what it is>
    local out rc s; out=$(run "$1"); rc=$?; s=$(screen <<< "$out")
    [[ $rc -eq 1 && "$out" != *"@GOES ON@"* && "$s" == *"Cipi requires Ubuntu 24.04 LTS or 26.04 LTS (found: $2)"*"Nothing was changed on this server."*"Ubuntu 26.04 LTS"* ]] \
        && pass "$3: refused, and the reason is on the screen" || fail "$3 (rc=${rc}), on the last screen: ${s}"
}
for v in 22.04 23.10 24.10 25.04 25.10 26.10 28.04; do refused "VERSION_ID=\"${v}\"" "$v" "Ubuntu ${v}"; done
refused 'VERSION_ID="24.04.1"' "24.04.1" "a version that only starts like 24.04"
refused '' "unknown" "no version in os-release"

echo "--- Debian (#668)"
out=$(run 'VERSION_ID="13"' debian); rc=$?
[[ $rc -eq 0 && "$out" == *"Debian 13"*"@GOES ON@"* && "$out" != *"Error"* && "$out" != *Ubuntu* ]] && pass "Debian 13: goes on, under its own name" || fail "Debian 13 (rc=${rc}): ${out}"
debian_refused() {   # <lines of os-release> <what the message names> <what it is>
    local out rc s; out=$(run "$1" debian); rc=$?; s=$(screen <<< "$out")
    [[ $rc -eq 1 && "$out" != *"@GOES ON@"* && "$s" == *"of Debian, Cipi requires 13 (found: $2)"*"Nothing was changed on this server."*"Debian 13"* ]] \
        && pass "$3: refused, and the reason is on the screen" || fail "$3 (rc=${rc}), on the last screen: ${s}"
}
for v in 11 12 14; do debian_refused "VERSION_ID=\"${v}\"" "$v" "Debian ${v}"; done
debian_refused 'VERSION_CODENAME=forky' forky "testing, which has no number"
out=$(run 'VERSION_ID="13"' raspbian); rc=$?
[[ $rc -eq 1 && "$(screen <<< "$out")" == *"Cipi requires Ubuntu or Debian (found: raspbian)"* ]] && pass "another distribution: refused" || fail "raspbian (rc=${rc}): ${out}"

echo "--- nothing was changed"
# What the message says holds only while the check is the first step after the logo.
steps=$(sed -n '/^main()/,/^}/p' "${ROOT}/setup.sh" | grep -oE '^    [a-z_]+' | tr -d ' ' | head -2 | tr '\n' ' ')
[[ "$steps" == "show_logo check_requirements " ]] && pass "the check runs before every step that changes the server" || fail "main starts with: ${steps}"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
