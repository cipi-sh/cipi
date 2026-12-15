#!/bin/bash
# Cipi 5.33.0 — a length of time as people read it: 45s, 9m 14s, 1h 5m.
#  The deploy notifications said "Duration: 554s" (the panel: 9m14s).
#  - fmt_duration (lib/common.sh), and the copy cipi-app-deploy carries (it
#    runs as the app user, without common.sh): the same for every value;
#  - the notifications, the CLI's message and cipi.log use it; the deploy
#    log's banner keeps its seconds (duration=554s): the panel and
#    `cipi deploy --status` read them back.
# Run from repo root: bash tests/verify-durations.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== Durations: 45s, 9m 14s, 1h 5m ==="
extract() { sed -n "/^${2}() {/,/^}/p" "${LIB}/${1}"; }
extract common.sh fmt_duration > "${TMP}/a.sh"
extract cipi-app-deploy.sh fmt_duration > "${TMP}/b.sh"
[[ -s "${TMP}/a.sh" && -s "${TMP}/b.sh" ]] && pass "fmt_duration in common.sh and in cipi-app-deploy.sh" || fail "fmt_duration not found"
f() { bash -c 'source "$1"; fmt_duration "$2"' _ "$1" "$2"; }

for c in 0:0s 1:1s 45:45s 59:59s 60:1m 61:"1m 1s" 74:"1m 14s" 554:"9m 14s" 600:10m 3599:"59m 59s" 3600:1h 3725:"1h 2m" 3780:"1h 3m" 7200:2h 90061:"25h 1m" 007:7s x:x; do
    in="${c%%:*}"; want="${c#*:}"
    got=$(f "${TMP}/a.sh" "$in")
    [[ "$got" == "$want" ]] || fail "fmt_duration ${in}: '${got}', not '${want}'"
done
[[ -z "$(f "${TMP}/a.sh" "")" ]] || fail "fmt_duration '': not empty"
pass "0s, 45s, 1m, 1m 14s, 9m 14s, 59m 59s, 1h, 1h 2m, 25h 1m; 007 is 7s; what is not a number, as it is"
same=true
for s in 0 1 9 59 60 61 119 554 3599 3600 3601 3725 86399 86400 360000 abc ""; do
    [[ "$(f "${TMP}/a.sh" "$s")" == "$(f "${TMP}/b.sh" "$s")" ]] || { same=false; fail "differ at '${s}': $(f "${TMP}/a.sh" "$s") / $(f "${TMP}/b.sh" "$s")"; }
done
[[ "$same" == true ]] && pass "cipi-app-deploy's copy gives the same, value for value" || true

echo "--- where it is used"
grep -q "printf 'Duration: %s\\\\n' \"\$(fmt_duration \"\$secs\")\"" "${LIB}/deploy.sh" && pass "notification of cipi deploy: Duration: \$(fmt_duration)" || fail "deploy.sh Duration"
grep -q 'Duration: $(fmt_duration "$SECS")' "${LIB}/cipi-app-deploy.sh" && pass "notification of a webhook deploy: the same" || fail "cipi-app-deploy Duration"
grep -q 'release ${rel_after}, $(fmt_duration "$secs")' "${LIB}/deploy.sh" && pass "\"Deploy completed (release N, 9m 14s)\"" || fail "success line"
grep -q 'DEPLOY OK: $app release=${rel_after:-?} in $(fmt_duration "$secs")' "${LIB}/deploy.sh" && pass "cipi.log: DEPLOY OK … in 9m 14s" || fail "log_action"
left=$(grep -nE 'Duration: (%s|\$\{?[A-Za-z_]+\}?)s' "${LIB}"/*.sh || true)
[[ -z "$left" ]] && pass "no \"Duration: <n>s\" left in lib/" || fail "still: ${left}"
grep -q "duration=%ss exit=%s" "${LIB}/deploy.sh" && grep -q "duration=%ss exit=%s" "${LIB}/cipi-app-deploy.sh" \
    && pass "the deploy log's banner keeps its seconds (duration=554s)" || fail "banner changed"

echo "--- the notification, for real"
{ echo 'hostname() { echo vmi1; }; notify_now() { echo "2026-12-15 10:00:00 CET"; }; deploy_log_file() { echo /var/log/cipi-apps/x/deploy.log; }; _deploy_commit_info() { echo "abc1234|Fix it|Ann|2026-12-15 09:00"; }'
  extract common.sh fmt_duration; extract deploy.sh _deploy_release_details; } > "${TMP}/d.sh"
out=$(bash -c 'source "$1"; _deploy_release_details shop 12 main 554' _ "${TMP}/d.sh")
grep -qx 'Duration: 9m 14s' <<< "$out" && pass "_deploy_release_details shop … 554 → Duration: 9m 14s" || fail "details: ${out}"

echo
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
