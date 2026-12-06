#!/bin/bash
# cipi sync export | import | list: the passphrase of the archive, with nobody
# to ask for it (a script, a cron, ssh without -t, < /dev/null).
#  The report (#605): `cipi sync export myapp --with-db < /dev/null` dumped the
#  databases, staged every .env, then stopped at the prompt:
#    [ERROR] Stopped unexpectedly at sync.sh:626 in _sync_export() (exit 1): read -rsp …
#  with no archive written and the staging directory left in /tmp.
#  The passphrase is now settled before anything is staged: --passphrase=…,
#  --passphrase-stdin (one line on standard input), or asked at a terminal;
#  without any of the three the command says so and ends. import and list had
#  the same prompt, and say the same.
# The export itself runs here for real (tar, openssl) on a made-up app; the
# prompt at a terminal is run too where script(1) is installed.
# Run from repo root: bash tests/verify-sync-passphrase-no-terminal.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== cipi sync: the passphrase without a terminal ==="
for c in jq openssl tar; do command -v "$c" >/dev/null 2>&1 || { echo "  (${c} not installed)"; exit 1; }; done
bash -n "${LIB}/sync.sh" && pass "sync.sh parses" || fail "sync.sh parse"
bash -n "${ROOT}/cipi" && pass "cipi parses" || fail "cipi parse"

# ── the sandbox ──────────────────────────────────────────────
# One app, "shop". /tmp/cipi-sync… (the staging directory, the default
# archive) becomes $SB/stage; mktemp -d without a path goes to $SB/mk.
export SB="${TMP}/sb"; mkdir -p "$SB/bin" "$SB/cfg" "$SB/log" "$SB/stage" "$SB/mk" "$SB/out"
printf '{"shop":{"domain":"shop.test","php":"8.4","custom":false}}\n' > "$SB/apps.json"
printf '#!/bin/bash\nexit 1\n' > "$SB/bin/crontab"; chmod +x "$SB/bin/crontab"
cat > "$SB/run.sh" <<'RUN'
# The shell `cipi` gives its commands: errexit, and the trap that reports a
# command nobody checked.
set -euo pipefail
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
source "$CIPI_LIB/common.sh"; source "$CIPI_LIB/sync.sh"
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
CIPI_VERSION="test"
_stop() { local rc=$?; (( BASH_SUBSHELL == 0 )) || return 0; [[ $- == *e* ]] || return 0
    echo "[ERROR] Stopped unexpectedly at ${BASH_SOURCE[1]##*/}:${BASH_LINENO[0]} (exit ${rc}): ${BASH_COMMAND}" >&2; }
set -E; trap _stop ERR
vault_read() { cat "$SB/apps.json"; }
app_exists() { jq -e --arg a "$1" 'has($a)' "$SB/apps.json" >/dev/null 2>&1; }
# What an export reads of the app: its .env, and a mark that it was read.
_sync_export_copy() { : > "$SB/staged"; [[ "$2" == */shared/.env ]] && printf 'APP_KEY=base64:not-for-anyone\n' > "$3"; return 0; }
server_ip() { echo 203.0.113.5; }
log_action() { :; }
cipi_notify() { :; }
eval "$(declare -f _sync_export | sed "s|/tmp/cipi-sync|${SB}/stage/cipi-sync|g")"
sync_command "$@"
RUN
X() {   # sync_command, as cipi runs it — stdin is the caller's
    rm -f "$SB/staged"
    PATH="$SB/bin:$PATH" TMPDIR="$SB/mk" CIPI_LIB="$LIB" CIPI_CONFIG="$SB/cfg" CIPI_LOG="$SB/log" bash "$SB/run.sh" "$@" 2>&1
    echo "rc=$?"
}
left() { find "$SB/stage" "$SB/mk" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l | tr -d ' '; }
opens() {   # <archive> <passphrase> — the names in it
    CIPI_SYNC_PASSPHRASE="$2" openssl enc -d -aes-256-cbc -pbkdf2 -pass env:CIPI_SYNC_PASSPHRASE -in "$1" 2>/dev/null | tar -tzf - 2>/dev/null
}
A="$SB/out/a.tar.gz"; AE="${A}.enc"

echo "--- export, nobody to ask"
out=$(X export shop --with-db --output="$A" < /dev/null)
grep -qx 'rc=1' <<< "$out" && grep -q 'No terminal to ask for the passphrase: --passphrase=… or --passphrase-stdin' <<< "$out" \
    && pass "no terminal and no passphrase: said, with what to pass" || fail "no terminal: ${out}"
! grep -q 'Stopped unexpectedly' <<< "$out" && pass "…not as \"Stopped unexpectedly\"" || fail "still an unexpected stop: ${out}"
[[ ! -e "$SB/staged" && "$(left)" == 0 && ! -e "$AE" ]] && ! grep -q 'Exporting' <<< "$out" \
    && pass "…before anything is read, dumped or staged: nothing is left in /tmp" || fail "work was done first: staged=$([[ -e "$SB/staged" ]] && echo yes || echo no) left=$(left) ${out}"
out=$(X export shop --output="$A" < /dev/null 2>&1 | cat)
grep -q 'No terminal to ask' <<< "$out" && pass "the same through a pipe (stdout is not what is looked at)" || fail "piped stdout: ${out}"
out=$(X export nosuchapp --output="$A" < /dev/null)
grep -qx 'rc=1' <<< "$out" && grep -q "App 'nosuchapp' not found" <<< "$out" && ! grep -q 'passphrase' <<< "$out" \
    && pass "an app that is not there is said first" || fail "unknown app: ${out}"

echo "--- export, the passphrase given"
out=$(X export shop --output="$A" --passphrase=short < /dev/null)
grep -qx 'rc=1' <<< "$out" && grep -q 'Passphrase must be at least 8 characters' <<< "$out" && [[ ! -e "$SB/staged" && "$(left)" == 0 ]] \
    && pass "--passphrase= shorter than 8 characters: refused before the export, not after it" || fail "short: ${out}"
out=$(X export shop --output="$A" --passphrase=correct-horse < /dev/null)
names=$(opens "$AE" correct-horse)
grep -qx 'rc=0' <<< "$out" && grep -q 'EXPORT COMPLETE' <<< "$out" && grep -q '/manifest.json$' <<< "$names" && grep -q '/apps/shop/env$' <<< "$names" \
    && pass "--passphrase=…: the archive is written, and that passphrase opens it" || fail "given: ${out} / ${names}"
[[ "$(left)" == 0 ]] && pass "…the staging directory is gone" || fail "staging left: $(find "$SB/stage" -maxdepth 1)"
[[ -z "$(opens "$AE" another-passphrase)" ]] && pass "…and no other does" || fail "opened with a wrong passphrase"
rm -f "$AE"

echo "--- export --passphrase-stdin"
out=$(printf '%s\n' 'from-standard-input' | X export shop --output="$A" --passphrase-stdin)
grep -qx 'rc=0' <<< "$out" && grep -q '/apps/shop/env$' <<< "$(opens "$AE" from-standard-input)" \
    && pass "one line on standard input is the passphrase" || fail "stdin: ${out}"
! grep -q 'from-standard-input' <<< "$out" && pass "…it is in no output" || fail "the passphrase is in the output"
rm -f "$AE"
out=$(printf '%s' 'no-newline-at-the-end' | X export shop --output="$A" --passphrase-stdin)
grep -qx 'rc=0' <<< "$out" && [[ -n "$(opens "$AE" no-newline-at-the-end)" ]] && pass "…with or without a newline after it" || fail "stdin, no newline: ${out}"
rm -f "$AE"
out=$(X export shop --output="$A" --passphrase-stdin < /dev/null)
grep -qx 'rc=1' <<< "$out" && grep -q -- '--passphrase-stdin: no passphrase on standard input' <<< "$out" && ! grep -q 'Stopped unexpectedly' <<< "$out" && [[ ! -e "$SB/staged" ]] \
    && pass "nothing on standard input: an error, not a prompt" || fail "stdin empty: ${out}"
out=$(printf 'short\n' | X export shop --output="$A" --passphrase-stdin)
grep -qx 'rc=1' <<< "$out" && grep -q 'at least 8 characters' <<< "$out" && [[ ! -e "$SB/staged" ]] && pass "a short one is refused the same" || fail "stdin short: ${out}"
out=$(printf 'from-standard-input\n' | X export shop --output="$A" --passphrase-stdin --passphrase=correct-horse)
grep -qx 'rc=1' <<< "$out" && grep -q -- '--passphrase-stdin and --passphrase= are one or the other' <<< "$out" && pass "--passphrase-stdin with --passphrase=: one or the other" || fail "both: ${out}"

echo "--- export, at a terminal"
if command -v script >/dev/null 2>&1 && command -v timeout >/dev/null 2>&1; then
    T() {   # <what is typed> <sync args…> — the command on a terminal of its own
        local typed="$1" cmd; shift
        rm -f "$SB/staged"
        cmd=$(printf '%q ' env PATH="$SB/bin:$PATH" TMPDIR="$SB/mk" CIPI_LIB="$LIB" CIPI_CONFIG="$SB/cfg" CIPI_LOG="$SB/log" bash "$SB/run.sh" "$@")
        { sleep 1; printf '%b' "$typed"; sleep 2; } | timeout 60 script -qec "${cmd}; echo rc=\$?" /dev/null 2>&1 | tr -d '\r'
    }
    out=$(T 'typed-at-the-prompt\ntyped-at-the-prompt\n' export shop --output="$A")
    grep -q 'rc=0' <<< "$out" && grep -q 'Enter passphrase to encrypt the archive' <<< "$out" && grep -q 'Confirm passphrase' <<< "$out" && [[ -n "$(opens "$AE" typed-at-the-prompt)" ]] \
        && pass "asked twice, and the archive is encrypted with what was typed" || fail "terminal: ${out}"
    [[ "$(grep -n 'Confirm passphrase' <<< "$out" | head -1 | cut -d: -f1)" -lt "$(grep -n 'Exporting 1 app' <<< "$out" | head -1 | cut -d: -f1)" ]] 2>/dev/null \
        && pass "…asked before the export starts" || fail "asked after the export: ${out}"
    ! grep -q 'typed-at-the-prompt' <<< "$out" && pass "…and not echoed" || fail "the passphrase was echoed"
    rm -f "$AE"
    out=$(T 'typed-at-the-prompt\nsomething-else-here\n' export shop --output="$A")
    grep -q 'rc=1' <<< "$out" && grep -q 'Passphrases do not match' <<< "$out" && [[ ! -e "$SB/staged" && ! -e "$AE" && "$(left)" == 0 ]] \
        && pass "two that differ: refused before anything is dumped" || fail "mismatch: ${out}"
    out=$(T 'short\ntyped-at-the-prompt\ntyped-at-the-prompt\n' export shop --output="$A")
    grep -q 'rc=0' <<< "$out" && grep -q 'Passphrase must be at least 8 characters' <<< "$out" && [[ -n "$(opens "$AE" typed-at-the-prompt)" ]] \
        && pass "a short one is asked again" || fail "short at the prompt: ${out}"
else
    echo "  (no script(1) or timeout: the prompt at a terminal is not run)"
fi
[[ -f "$AE" ]] || X export shop --output="$A" --passphrase=typed-at-the-prompt < /dev/null >/dev/null

echo "--- list and import of an encrypted archive"
for sub in list import; do
    out=$(X "$sub" "$AE" < /dev/null)
    grep -qx 'rc=1' <<< "$out" && grep -q 'no terminal to ask for its passphrase: --passphrase=… or --passphrase-stdin' <<< "$out" && ! grep -q 'Stopped unexpectedly' <<< "$out" \
        && pass "${sub}, nobody to ask: said, not \"Stopped unexpectedly\"" || fail "${sub}: ${out}"
    [[ "$(left)" == 0 ]] && pass "…and its temporary directory is gone" || fail "${sub}: left $(find "$SB/mk" -maxdepth 1)"
done
out=$(X list "$AE" --passphrase=typed-at-the-prompt < /dev/null)
grep -qx 'rc=0' <<< "$out" && grep -q 'shop.test' <<< "$out" && pass "list --passphrase=…: the archive is read" || fail "list given: ${out}"
out=$(printf 'typed-at-the-prompt\n' | X list "$AE" --passphrase-stdin)
grep -qx 'rc=0' <<< "$out" && grep -q 'shop.test' <<< "$out" && pass "list --passphrase-stdin: one line on standard input" || fail "list stdin: ${out}"
out=$(X list "$AE" --passphrase-stdin < /dev/null)
grep -qx 'rc=1' <<< "$out" && grep -q -- '--passphrase-stdin: no passphrase on standard input' <<< "$out" && pass "…none: an error, not a prompt" || fail "list stdin empty: ${out}"
out=$(X list "$AE" --passphrase=not-the-passphrase < /dev/null)
grep -qx 'rc=1' <<< "$out" && grep -q 'Decryption failed or invalid archive' <<< "$out" && pass "a wrong passphrase is still a failed decryption" || fail "list wrong: ${out}"
out=$(printf 'not-the-passphrase\n' | X import "$AE" --yes --passphrase-stdin)
grep -qx 'rc=1' <<< "$out" && grep -q 'Decryption failed or invalid archive' <<< "$out" && pass "import --passphrase-stdin as before" || fail "import stdin: ${out}"

echo "--- push, and the help"
grep -q 'export_flags+=("--passphrase=${passphrase}")' "${LIB}/sync.sh" && grep -q 'A passphrase is needed to encrypt the archive: --auto-passphrase' "${LIB}/sync.sh" \
    && pass "push without a terminal still stops before the export, and hands it the passphrase it has" || fail "push"
h=$(sed -n '/^        sync)$/,/^            ;;$/p' "${ROOT}/cipi")
grep -q -- 'export: .*--passphrase-stdin' <<< "$h" && grep -q 'import: .*--passphrase-stdin' <<< "$h" && pass "cipi help sync says --passphrase-stdin for the export too" || fail "help"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
