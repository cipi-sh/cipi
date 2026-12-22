#!/bin/bash
#############################################
# latest, moved to a release once ci is green on it (.github/workflows/latest.yml).
#
#   .github/scripts/move-latest.sh <commit>   after ci passed on a commit of master
#   .github/scripts/move-latest.sh            the version of master now (Run workflow)
#
# Servers install latest every night, so it moves to a tagged release and to
# nothing else: a commit of master that is not the tag's leaves it where it is.
# It goes to the tag's commit, not to the tip of master, and never backwards.
# When latest has commits of its own (a merge made by hand) the tag is merged
# into it.
#
# Needs git with the whole history and the tags, gh, and GH_TOKEN and
# GITHUB_REPOSITORY in the environment. REMOTE is the remote's name (origin).
#############################################
set -euo pipefail

repo="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is not set}"
remote="${REMOTE:-origin}"
summary="${GITHUB_STEP_SUMMARY:-/dev/null}"
passed="${1:-}"

say() { echo "$*"; echo "$*" >> "$summary"; }
die() { echo "::error::$*"; echo "$*" >> "$summary"; exit 1; }

from="${passed:-refs/remotes/${remote}/master}"
version=$(git show "${from}:version.md" | tr -d '[:space:]')
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "version.md says '${version}', not X.Y.Z"

if ! release=$(git rev-parse -q --verify "refs/tags/${version}^{commit}"); then
    say "${version} has no tag yet: latest stays where it is. The release workflow makes the tag."
    exit 0
fi

if [[ -n "$passed" ]]; then
    if [[ "$(git rev-parse "${passed}^{commit}")" != "$release" ]]; then
        say "This commit of master is not a release (${version} is $(git rev-parse --short "$release")): latest stays where it is."
        exit 0
    fi
else
    # By hand: nobody said that ci passed, so ask.
    ci=$(gh api "repos/${repo}/commits/${release}/check-runs?check_name=ci" --jq '[.check_runs[] | select(.name == "ci")][0].conclusion // "none"')
    [[ "$ci" == "success" ]] || die "ci is not green on ${version} (${ci}): latest stays where it is. Run ci again on that commit first."
fi

if git merge-base --is-ancestor "$release" "refs/remotes/${remote}/latest"; then
    say "latest has ${version} already."
    exit 0
fi

if git merge-base --is-ancestor "refs/remotes/${remote}/latest" "$release"; then
    # force=false: refused if latest has moved since the checkout.
    gh api -X PATCH "repos/${repo}/git/refs/heads/latest" -f sha="$release" -F force=false >/dev/null \
        || die "GitHub did not move latest to ${version}. By hand: https://github.com/${repo}/compare/latest...master?expand=1"
else
    gh api -X POST "repos/${repo}/merges" -f base=latest -f head="$version" -f commit_message="${version}: latest" >/dev/null \
        || die "${version} does not merge into latest. By hand: https://github.com/${repo}/compare/latest...master?expand=1"
fi
say "latest is ${version}: servers install it tonight (03:50, each server's time), and new installs from now on."
