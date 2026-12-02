#!/bin/bash
# 5.23.2: a release for the panel. Cipi itself does not change: cipi/gui 4.14.2
# fixes the Copy and MD buttons of a job's output, and `cipi self-update` is
# what brings a new cipi/gui to the server the panel is on.
#  - the version and the changelog;
#  - cipi self-update updates the panel's package when the panel is installed,
#    and goes on when that step fails;
#  - nothing else comes with the release: no migration of this version.
# Run from repo root: bash tests/verify-5.23.2.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
echo "=== Cipi 5.23.2 regression checks ==="

v=$(tr -d "[:space:]" < "${ROOT}/version.md"); [[ "$(printf "%s\n%s\n" 5.23.2 "$v" | sort -V | head -1)" == 5.23.2 ]] && pass "version.md >= 5.23.2" || fail "version.md"
grep -q '^## \[5.23.2\]' "${ROOT}/CHANGELOG.md" && pass "CHANGELOG 5.23.2" || fail "CHANGELOG"
entry=$(sed -n '/^## \[5.23.2\]/,/^## \[5.23.1\]/p' "${ROOT}/CHANGELOG.md")
grep -q 'cipi/gui 4.14.2' <<< "$entry" && grep -q 'cipi gui update' <<< "$entry" && pass "the entry names the panel's version, and the command that does not wait for the update" || fail "changelog entry"
for f in self-update.sh gui.sh; do bash -n "${LIB}/${f}" && pass "${f} parses" || fail "${f} parse"; done

su=$(cat "${LIB}/self-update.sh")
grep -q 'if \[\[ -f "${CIPI_GUI_ROOT:-/opt/cipi/gui}/artisan" \]\] && \[\[ -f /opt/cipi/lib/gui.sh \]\]; then' <<< "$su" && grep -q '        if ! _gui_update_package; then' <<< "$su" \
    && pass "cipi self-update updates the panel's package where the panel is installed" || fail "self-update does not update cipi/gui"
grep -q 'warn "cipi/gui package update failed — continuing (run: cipi gui update)"' <<< "$su" && pass "…and a failure there does not stop the update of Cipi" || fail "a failed panel update stops self-update"
grep -q '^_gui_update_package() {' "${LIB}/gui.sh" && grep -q '        update) gui_update ;;' "${LIB}/gui.sh" && pass "cipi gui update is the same step, by hand" || fail "cipi gui update"
[[ ! -e "${LIB}/migrations/5.23.2.sh" ]] && pass "no migration: nothing on the server changes but the panel's package" || fail "a migration 5.23.2 exists"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
