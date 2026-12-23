#!/bin/bash
#############################################
# The whole suite of tests/verify-*.sh, as CI runs it.
#
#   .github/scripts/run-tests.sh                   every test, one after the other
#   .github/scripts/run-tests.sh --shard 2/4       the 2nd quarter (CI runs four at once)
#   .github/scripts/run-tests.sh --write-known     rewrite tests/known-failures.txt from this run
#
# A test fails the run when it prints a FAIL line that tests/known-failures.txt
# does not list, or exits non-zero without one. A test with a new failure runs
# a second time before it counts: a few checks depend on timing, and a
# failure that does not come back is reported as a warning.
#
# The known failures are the checks that already failed on master in CI when
# it started, most of them old release tests that want version.md to be their
# own version. They were taken from CI's own runs: each part prints its
# failures in that form at the end, and a file with new failures prints the
# end of its output. A known failure that passes again is reported, so that its line
# can go. A new test, or a fix, never adds a line to that file: it makes its
# checks pass.
#
# Lines are compared after the parts that change from one machine or one run
# to the next are blanked: the checkout's path, temporary paths, versions and
# hexadecimal ids.
#############################################
set -uo pipefail

shard=1 shards=1 write_known=false
while [[ $# -gt 0 ]]; do
    case "$1" in
        --shard)
            [[ "${2:-}" =~ ^([0-9]+)/([0-9]+)$ ]] || { echo "--shard N/M" >&2; exit 2; }
            shard=${BASH_REMATCH[1]} shards=${BASH_REMATCH[2]}; shift 2 ;;
        --write-known) write_known=true; shift ;;
        *) echo "Usage: $0 [--shard N/M] [--write-known]" >&2; exit 2 ;;
    esac
done
if $write_known && (( shards > 1 )); then
    echo "--write-known needs the whole suite: no --shard" >&2
    exit 2
fi
cd "$(dirname "$0")/../.." || exit 2
root=$PWD
known="tests/known-failures.txt"
[[ -f "$known" ]] || known=/dev/null
gh_actions=${GITHUB_ACTIONS:-false}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

normalize() {
    sed -E -e "s#${root}#.#g" \
           -e "s#/tmp/[^ /:\"']+#/tmp/~#g" \
           -e 's/[0-9]+\.[0-9]+\.[0-9]+/X.Y.Z/g' \
           -e 's/\b[0-9a-f]{8,}\b/~/g'
}
fails_of() {   # the FAIL lines of a log, normalized
    sed -nE 's/^[[:space:]]*FAIL: (.*)$/\1/p' "$1" | normalize | sort -u
}
new_in() {     # $1 test name, $2 log: the FAIL lines the known list does not have
    local line
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        grep -Fxq -- "${1}: ${line}" "$known" || printf '%s\n' "$line"
    done < <(fails_of "$2")
}
say() {        # $1 error|warning|notice, $2 test, $3 message
    if [[ "$gh_actions" == "true" ]]; then echo "::${1} title=${2}::${3}"; else echo "  ${1^^} ${2}: ${3}"; fi
}

new=0 ran=0 flaky=0 i=0
: > "$out/known-now"
for t in tests/verify-*.sh; do
    i=$((i + 1))
    (( (i - 1) % shards == shard - 1 )) || continue
    name=$(basename "$t")
    started=$SECONDS
    timeout 600 bash "$t" >"$out/$name.log" 2>&1
    rc=$?
    ran=$((ran + 1))
    summary=$(grep -E '(passed|failed)' "$out/$name.log" | tail -1)
    echo "${name}: exit ${rc} in $((SECONDS - started)) s — ${summary:-no summary}"

    fresh=$(new_in "$name" "$out/$name.log")
    if [[ -n "$fresh" ]] && ! $write_known; then
        timeout 600 bash "$t" >"$out/$name.again.log" 2>&1
        rc=$?
        again=$(new_in "$name" "$out/$name.again.log")
        if [[ -z "$again" ]]; then
            while IFS= read -r line; do say warning "$name" "failed once, passed again: ${line}"; done <<< "$fresh"
            flaky=$((flaky + 1))
        fi
        fresh=$again
        cp "$out/$name.again.log" "$out/$name.log"
    fi
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        say error "$name" "$line"
        new=$((new + 1))
    done <<< "$fresh"
    if [[ -n "$fresh" && "$gh_actions" == "true" ]]; then
        echo "::group::${name}: the end of its output"
        tail -n 60 "$out/$name.log"
        echo "::endgroup::"
    fi
    fails_of "$out/$name.log" | sed "s/^/${name}: /" >> "$out/known-now"

    if (( rc != 0 )) && [[ -z "$(fails_of "$out/$name.log")" ]]; then
        echo "${name}: (exit ${rc})" >> "$out/known-now"
        if ! grep -Fxq -- "${name}: (exit ${rc})" "$known" && ! $write_known; then
            if (( rc == 124 )); then
                say error "$name" "exit 124 without a FAIL line: it ran for more than 600 s"
            else
                say error "$name" "exit ${rc} without a FAIL line: it stopped before its summary"
            fi
            tail -20 "$out/$name.log"
            new=$((new + 1))
        fi
    fi

    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        grep -Fxq -- "$line" "$out/known-now" || say notice "$name" "passes again: remove \"${line}\" from ${known}"
    done < <(grep -F -- "${name}: " "$known")
done

if $write_known; then
    {
        echo "# The checks of tests/verify-*.sh that fail on master in CI (.github/workflows/ci.yml: Ubuntu 24.04,"
        echo "# as root, with the tools it installs), as .github/scripts/run-tests.sh normalizes them. CI fails"
        echo "# on any other. Never add a line to hide a new failure: fix the test or the code. Remove a line"
        echo "# when its check passes again (CI says which)."
        sort -u "$out/known-now"
    } > tests/known-failures.txt
    echo "tests/known-failures.txt: $(grep -vc '^#' tests/known-failures.txt) line(s)"
fi

if [[ "$gh_actions" == "true" ]]; then
    # The list this run would write, for the files of this part: what to
    # compare with tests/known-failures.txt when the runner changes.
    echo "::group::The failures of this run, as tests/known-failures.txt lists them"
    sort -u "$out/known-now"
    echo "::endgroup::"
fi

echo
echo "=== ${ran} test files, ${new} new failure(s), ${flaky} passed on the second run ==="
(( new == 0 ))
