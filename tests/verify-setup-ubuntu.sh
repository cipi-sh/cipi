#!/bin/bash
# setup.sh and the Ubuntu release it finds.
#  - 24.04 and 26.04 LTS: nothing to say.
#  - Any other release after 24.04 is let through, and the plan says that Cipi
#    is not tested on it: on the screen of "Proceed with the installation?",
#    because every step before it clears the screen.
#  - An older release is refused.
# check_requirements and confirm_plan run on a copy of setup.sh that reads a
# fake root under the temp dir: no root, nothing is installed or changed.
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
    echo 'RED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; BOLD=""; NC=""; PHP_DEFAULT=8.6; SSH_HARDENING=low; SSH_PUBKEYS=()'
    # The screen: only what comes after the last clear can be read.
    echo 'clear() { echo "@CLEAR@"; }; sleep() { :; }; id() { echo 0; }; hostname() { echo srv; }'
    echo 'detect_server_ip() { SERVER_IP=1.2.3.4; }; _server_ip_note() { :; }; _has_tty() { [[ -n "${ANSWER:-}" ]]; }'
    sed -n '/^step_msg()/,/^}/p; /^detect_container()/,/^}/p; /^_ubuntu_tested()/,/^}/p; /^check_requirements()/,/^}/p; /^confirm_plan()/,/^}/p' "${ROOT}/setup.sh" \
        | sed -e "s#/\\.dockerenv#${R}/root/.dockerenv#g" -e "s#/run/#${R}/root/run/#g" -e "s#/proc/#${R}/root/proc/#g" \
              -e "s#/etc/os-release#${R}/root/etc/os-release#g" -e "s#/dev/tty#${R}/tty#g"
} > "${R}/setup.sh"
for f in step_msg check_requirements confirm_plan; do
    grep -q "^${f}()" "${R}/setup.sh" || fail "${f} is not in setup.sh"
done

run() {   # <VERSION_ID> <PRETTY_NAME> → everything printed; ANSWER: what is typed at the question, empty for no terminal
    rm -rf "${R:?}/root"; mkdir -p "${R}/root/etc" "${R}/root/run" "${R}/root/proc/sys/kernel" "${R}/root/proc/1"
    printf 'ID=ubuntu\nVERSION_ID="%s"\nPRETTY_NAME="%s"\n' "$1" "$2" > "${R}/root/etc/os-release"
    echo "6.8.0-45-generic" > "${R}/root/proc/sys/kernel/osrelease"
    printf 'HOME=/\0TERM=linux\0' > "${R}/root/proc/1/environ"
    printf '%s\n' "${ANSWER:-}" > "${R}/tty"
    PATH="${R}/bin:${PATH}" ANSWER="${ANSWER:-}" bash -c 'set -e; set -o pipefail; source "$0"; check_requirements; confirm_plan; echo "@INSTALL@"' "${R}/setup.sh" 2>&1
}
screen() { awk '/@CLEAR@/ { s = ""; next } { s = s $0 "\n" } END { printf "%s", s }'; }   # what is left to read
NOTE='Cipi is built and tested on Ubuntu 24.04 LTS and 26.04 LTS.'

echo "--- the two releases Cipi is tested on"
for u in "24.04|Ubuntu 24.04.4 LTS" "26.04|Ubuntu 26.04.1 LTS"; do
    out=$(ANSWER=y run "${u%%|*}" "${u#*|}"); rc=$?
    [[ $rc -eq 0 && "$out" == *"@INSTALL@"* && "$(screen <<< "$out")" == *"OS:             ${u#*|}"* && "$out" != *"not tested"* && "$out" != *"$NOTE"* ]] \
        && pass "${u#*|}: installs, nothing to say" || fail "${u#*|} (rc=${rc}): ${out}"
done

echo "--- any other release after 24.04"
# 28.04 will be an LTS: the note does not say otherwise.
for u in "24.10|Ubuntu 24.10" "25.04|Ubuntu 25.04" "25.10|Ubuntu 25.10" "26.10|Ubuntu 26.10" "28.04|Ubuntu 28.04 LTS"; do
    out=$(ANSWER=y run "${u%%|*}" "${u#*|}"); rc=$?; s=$(screen <<< "$out")
    [[ $rc -eq 0 && "$out" == *"@INSTALL@"* && "$s" == *"OS:             ${u#*|} — not tested"*"$NOTE"*"likely to stop halfway"*"Proceed with the installation?"* ]] \
        && pass "${u#*|}: on the screen of the question, the plan says it is not tested" || fail "${u#*|} (rc=${rc}), on the last screen: ${s}"
    [[ "$out" != *"not an LTS"* && "$out" != *"It installs here"* ]] && pass "…and promises nothing nobody has tried" || fail "${u#*|} says too much: ${out}"
done
out=$(ANSWER=n run 26.10 "Ubuntu 26.10"); rc=$?
[[ $rc -eq 0 && "$out" == *"Installation cancelled. Nothing was changed."* && "$out" != *"@INSTALL@"* ]] && pass "…n at the question: nothing is installed" || fail "26.10, n (rc=${rc}): ${out}"
out=$(run 26.10 "Ubuntu 26.10"); rc=$?
[[ $rc -eq 0 && "$(screen <<< "$out")" == *"$NOTE"*"No terminal — proceeding."*"@INSTALL@"* ]] && pass "…no terminal: said in the output, and it goes on as before" || fail "26.10, no terminal (rc=${rc}): ${out}"

echo "--- an older release"
out=$(ANSWER=y run 22.04 "Ubuntu 22.04.5 LTS"); rc=$?
[[ $rc -eq 1 && "$out" == *"requires Ubuntu 24.04+ (found: 22.04)"* && "$out" != *"@INSTALL@"* && "$out" != *"$NOTE"* ]] && pass "Ubuntu 22.04: refused, as before" || fail "22.04 (rc=${rc}): ${out}"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
