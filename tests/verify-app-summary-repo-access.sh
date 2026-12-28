#!/bin/bash
# The "Repository" line of the app create summary (_app_summary_repo_access,
# lib/app.sh) returns 0 in every case.
#  The report: cipi app create with a repository the deploy key could not read
#  yet (the key is made by create itself, so it cannot be on the host before)
#  and a --branch given ended with
#    [ERROR] Stopped unexpectedly at app.sh:… in _app_create() (exit 1)
#  after the app had been made: the summary's Next lines were never shown.
#  The function ended on `[[ … ]] && echo`, whose 1 became its status when the
#  test was false, and cipi runs under set -e. The same for nobranch with no
#  branches to show. Every app type prints this line.
# Run from repo root: bash tests/verify-app-summary-repo-access.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
echo "=== app create summary: repository access ==="

bash -n "${LIB}/app.sh" && pass "app.sh parses" || fail "app.sh parse"
fn=$(sed -n '/^_app_summary_repo_access() {/,/^}/p' "${LIB}/app.sh")
[[ -n "$fn" ]] && pass "_app_summary_repo_access is in app.sh" || { fail "_app_summary_repo_access not found"; exit 1; }

# The function as cipi runs it: set -e, and the line after it must run.
# app_get answers what apps.json would hold for branch_assumed.
run() {   # <GIT_REPO_ACCESS> <branch_assumed> <GIT_REMOTE_BRANCHES>
    bash -c 'set -euo pipefail
BOLD=""; NC=""; GREEN=""; YELLOW=""; RED=""; DIM=""; CYAN=""
app_get() { case "$2" in branch_assumed) echo "$ASSUMED" ;; repository) echo "$REPOSITORY" ;; *) return 1 ;; esac; }
_git_detect_provider() { case "$1" in *hub.example.com*) echo hub ;; *github.com*) echo github ;; esac; }
git_branches_shown() { echo "$GIT_REMOTE_BRANCHES"; }
eval "$KEY_WORD"
eval "$FN"
_app_summary_repo_access app main
echo "NEXT"' 2>&1 <<< "" \
        || true
}
export FN="$fn" REPOSITORY="git@github.com:acme/shop.git"
KEY_WORD=$(sed -n '/^_git_key_word() {/,/^}/p' "${LIB}/git.sh"); export KEY_WORD
[[ -n "$KEY_WORD" ]] && pass "_git_key_word is in git.sh" || fail "_git_key_word not found"
for c in "ok||" "nobranch||" "nobranch||dev main" "denied|false|" "denied|true|" "denied||" "||" "checked||"; do
    IFS='|' read -r acc assumed branches <<< "$c"
    out=$(GIT_REPO_ACCESS="$acc" ASSUMED="$assumed" GIT_REMOTE_BRANCHES="$branches" run)
    label="access=${acc:-none} branch_assumed=${assumed:-unset} branches=${branches:-none}"
    grep -q '^NEXT$' <<< "$out" && pass "${label}: the summary goes on" || fail "${label}: stopped — ${out//$'\n'/ | }"
done

# What it prints is unchanged.
out=$(GIT_REPO_ACCESS=denied ASSUMED=true GIT_REMOTE_BRANCHES="" run)
grep -q 'not readable with the deploy key' <<< "$out" && grep -q 'Branch: main for now' <<< "$out" \
    && pass "denied, branch assumed: both lines" || fail "denied, branch assumed: ${out}"
out=$(GIT_REPO_ACCESS=denied ASSUMED=false GIT_REMOTE_BRANCHES="" run)
grep -q 'not readable with the deploy key' <<< "$out" && ! grep -q 'Branch: main for now' <<< "$out" \
    && pass "denied, branch chosen: no branch line" || fail "denied, branch chosen: ${out}"
# Hub has no SSH: what cannot read the repository there is the app's token.
out=$(REPOSITORY=https://hub.example.com/git/acme/shop.git GIT_REPO_ACCESS=denied ASSUMED=false GIT_REMOTE_BRANCHES="" run)
grep -q 'not readable with the deploy token' <<< "$out" && grep -q '^NEXT$' <<< "$out" \
    && pass "denied, a repository on Hub: the deploy token, not the key" || fail "denied, on Hub: ${out}"

echo ""
echo "  ${PASS} OK, ${FAIL} FAIL"
[[ $FAIL -eq 0 ]]
