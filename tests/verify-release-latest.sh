#!/bin/bash
# latest follows a release by itself (.github/workflows/latest.yml,
# .github/scripts/move-latest.sh): to the tag's commit, once ci is green on it,
# never to a commit that is not a release, never backwards.
# The remote is a bare repository in a temp dir; gh is a stub that does there
# what GitHub's API does: moves a branch forward alone, or merges into it.
# Run from repo root: bash tests/verify-release-latest.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
S="${ROOT}/.github/scripts/move-latest.sh"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" && "$TMP" == /tmp/* ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== latest follows the releases ==="
bash -n "$S" && pass "move-latest.sh parses" || fail "parse"

export GIT_CONFIG_GLOBAL="$TMP/gitconfig" GIT_CONFIG_SYSTEM=/dev/null
git config --global user.name t; git config --global user.email t@example.com; git config --global init.defaultBranch master; git config --global advice.detachedHead false
mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'GH'
#!/bin/bash
# gh api, for the three calls the script makes, on the bare repository $BARE.
echo "$*" >> "$GHLOG"
arg() { local want="$1" a; shift; for a in "$@"; do [[ "$a" == "$want="* ]] && { echo "${a#*=}"; return; }; done; }
case "$*" in
    *check-runs*) cat "$CIRESULT" ;;
    *"PATCH repos/cipi-sh/cipi/git/refs/heads/latest"*)
        [[ -z "${REFUSE:-}" ]] || exit 1
        sha=$(arg sha "$@"); [[ "$(arg force "$@")" == false ]] || exit 1
        git -C "$BARE" merge-base --is-ancestor latest "$sha" || exit 1
        git -C "$BARE" update-ref refs/heads/latest "$sha" ;;
    *"POST repos/cipi-sh/cipi/merges"*)
        tree=$(git -C "$BARE" merge-tree --write-tree latest "$(arg head "$@")") || exit 1
        new=$(git -C "$BARE" commit-tree "$tree" -p latest -p "$(arg head "$@")" -m "$(arg commit_message "$@")")
        git -C "$BARE" update-ref refs/heads/latest "$new" ;;
    *) echo "gh stub: $*" >&2; exit 1 ;;
esac
GH
chmod +x "$TMP/bin/gh"
export PATH="$TMP/bin:$PATH" BARE="$TMP/bare.git" GHLOG="$TMP/gh.log" CIRESULT="$TMP/ci" GITHUB_REPOSITORY=cipi-sh/cipi
echo success > "$CIRESULT"; : > "$GHLOG"

git init -q "$TMP/w"; cd "$TMP/w" || exit 1
commit() { echo "$1" >> log; [[ -z "${2:-}" ]] || echo "$2" > version.md; git add -A; git commit -qm "$1"; }
commit "6.0.3" 6.0.3; git tag 6.0.3; git branch latest
commit "work"; WORK=$(git rev-parse HEAD)
commit "6.0.4: release" 6.0.4; REL=$(git rev-parse HEAD)
git clone -q --bare "$TMP/w" "$BARE"
git clone -q "$BARE" "$TMP/c"
at() { git -C "$BARE" rev-parse latest; }
# As the workflow: a fresh checkout with every branch and tag, then the script.
move() { ( cd "$TMP/c" && git fetch -q --prune --tags --force origin '+refs/heads/*:refs/remotes/origin/*' && bash "$S" "$@" ) 2>&1; }
OLD=$(at)

echo "--- after ci"
out=$(move "$REL"); rc=$?
[[ $rc -eq 0 && "$(at)" == "$OLD" && "$out" == *"6.0.4 has no tag yet"* ]] && pass "a version without its tag: latest stays" || fail "untagged rc=${rc}: ${out}"
git -C "$BARE" tag 6.0.4 "$REL"
out=$(move "$WORK"); rc=$?
[[ $rc -eq 0 && "$(at)" == "$OLD" && ( "$out" == *"not a release"* || "$out" == *"has 6.0.3 already"* ) ]] && pass "a commit that is not a release: latest stays" || fail "work rc=${rc}: ${out}"
out=$(move "$REL"); rc=$?
[[ $rc -eq 0 && "$(at)" == "$REL" && "$out" == *"latest is 6.0.4"* ]] && pass "the release's commit: latest is there, by a fast-forward" || fail "move rc=${rc}: ${out}"
! grep -q 'check-runs\|merges' "$GHLOG" && pass "… ci is not asked again, nothing is merged" || fail "calls: $(cat "$GHLOG")"
: > "$GHLOG"; out=$(move "$REL"); rc=$?
[[ $rc -eq 0 && ! -s "$GHLOG" && "$out" == *"has 6.0.4 already"* ]] && pass "again (ci run twice): nothing to do" || fail "twice rc=${rc}: ${out}"

echo "--- more work on master after the tag"
git fetch -q "$BARE" 2>/dev/null; commit "6.0.5: release" 6.0.5; R5=$(git rev-parse HEAD); commit "after the release"; NEXT=$(git rev-parse HEAD)
git push -q "$BARE" master; git -C "$BARE" tag 6.0.5 "$R5"
out=$(move "$NEXT"); [[ "$(at)" == "$REL" && "$out" == *"not a release"* ]] && pass "ci green on a later commit, which has the same version.md: latest stays" || fail "later: ${out}"
out=$(move "$R5"); [[ "$(at)" == "$R5" ]] && pass "ci green on the release: latest is the tag's commit, not the tip of master" || fail "tag commit: ${out}"

echo "--- by hand (Run workflow)"
commit "6.0.6: release" 6.0.6; R6=$(git rev-parse HEAD); git push -q "$BARE" master; git -C "$BARE" tag 6.0.6 "$R6"
echo failure > "$CIRESULT"; out=$(move); rc=$?
[[ $rc -ne 0 && "$(at)" == "$R5" && "$out" == *"ci is not green on 6.0.6 (failure)"* ]] && pass "ci red on the release: refused, latest stays" || fail "red rc=${rc}: ${out}"
echo none > "$CIRESULT"; out=$(move); rc=$?; [[ $rc -ne 0 && "$(at)" == "$R5" ]] && pass "ci has not answered: refused" || fail "none rc=${rc}: ${out}"
echo success > "$CIRESULT"
out=$(REFUSE=1 move); rc=$?; [[ $rc -ne 0 && "$(at)" == "$R5" && "$out" == *"::error::GitHub did not move latest to 6.0.6"*"compare/latest...master"* ]] && pass "GitHub refuses: an error, with the way to do it by hand" || fail "refused rc=${rc}: ${out}"
out=$(move); rc=$?; [[ $rc -eq 0 && "$(at)" == "$R6" ]] && pass "ci green: moved" || fail "hand rc=${rc}: ${out}"

echo "--- latest with a commit of its own"
git fetch -q "$BARE" latest; git checkout -q FETCH_HEAD; echo x > only-latest; git add -A; git commit -qm "a merge made by hand"; git push -q "$BARE" HEAD:latest; git checkout -q master
commit "6.0.7: release" 6.0.7; R7=$(git rev-parse HEAD); git push -q "$BARE" master; git -C "$BARE" tag 6.0.7 "$R7"
out=$(move "$R7"); rc=$?
[[ $rc -eq 0 ]] && git -C "$BARE" merge-base --is-ancestor "$R7" latest && [[ "$(git -C "$BARE" show latest:version.md)" == 6.0.7 && "$(git -C "$BARE" log -1 --format=%s latest)" == "6.0.7: latest" ]] && pass "the tag is merged into it" || fail "merge rc=${rc}: ${out}"

echo "--- the workflows"
W="${ROOT}/.github/workflows"
grep -q 'workflows: \[ci\]' "$W/latest.yml" && grep -q "conclusion == 'success'" "$W/latest.yml" && grep -q "workflow_run.event == 'push'" "$W/latest.yml" && grep -q 'head_repository.full_name == github.repository' "$W/latest.yml" \
    && pass "latest.yml: after ci, green, on a push of this repository — not a pull request from a fork's master" || fail "latest.yml's conditions"
grep -qF 'group: ci-${{ github.event.pull_request.number || github.sha }}' "$W/ci.yml" && pass "ci.yml: a push to master never stops the run of the release before it" || fail "ci.yml's group"

echo
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
