#!/bin/bash
# cipi sync export --output: the name of the archive, and where it can go.
#  --output=/root/backups/x.tar.gz.enc wrote x.tar.gz.enc.tar.gz.enc: the export
#  added .tar.gz.enc to whatever it was given but a trailing .tar.gz. The name
#  may now end in .tar.gz.enc, .tar.gz or neither: the archive is
#  <name>.tar.gz.enc. A folder gets the archive under its usual name.
#  An --output in a folder that is not there failed at the very end, in
#  openssl, after the dumps: "Stopped unexpectedly", and the staging directory
#  (every .env, the dumps) left in /tmp. It is refused before anything is
#  asked for or staged.
# The export runs here for real (tar, openssl) on a made-up app.
# Run from repo root: bash tests/verify-sync-export-output.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(cd "$(mktemp -d)" && pwd -P) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== cipi sync export --output ==="
for c in jq openssl tar; do command -v "$c" >/dev/null 2>&1 || { echo "  (${c} not installed)"; exit 1; }; done
bash -n "${LIB}/sync.sh" && pass "sync.sh parses" || fail "sync.sh parse"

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
P='a-good-passphrase'
E() { printf '%s\n' "$P" | X export shop "$@" --passphrase-stdin; }   # an export, the passphrase piped in
O="$SB/out"

echo "--- the name"
out=$(E --output="$O/a.tar.gz.enc")
[[ -f "$O/a.tar.gz.enc" && ! -e "$O/a.tar.gz.enc.tar.gz.enc" ]] && grep -qx 'rc=0' <<< "$out" \
    && pass "--output=a.tar.gz.enc writes a.tar.gz.enc (it wrote a.tar.gz.enc.tar.gz.enc)" || fail "a.tar.gz.enc: $(ls "$O") ${out}"
opens "$O/a.tar.gz.enc" "$P" | grep -q 'manifest.json' && pass "…and it opens with the passphrase" || fail "a.tar.gz.enc does not open"
grep -q "File: *${O}/a.tar.gz.enc\$" <<< "$out" && pass "…and the summary names it" || fail "summary: ${out}"
out=$(E --output="$O/b.tar.gz")
[[ -f "$O/b.tar.gz.enc" && ! -e "$O/b.tar.gz" ]] && pass "--output=b.tar.gz writes b.tar.gz.enc, as before" || fail "b.tar.gz: $(ls "$O")"
out=$(E --output="$O/c")
[[ -f "$O/c.tar.gz.enc" ]] && pass "--output=c writes c.tar.gz.enc, as before" || fail "c: $(ls "$O")"
out=$(E --output="$O/d.enc")
[[ -f "$O/d.tar.gz.enc" && ! -e "$O/d.enc.tar.gz.enc" ]] && pass "--output=d.enc writes d.tar.gz.enc" || fail "d.enc: $(ls "$O")"

echo "--- a folder"
mkdir -p "$O/dir"
out=$(E --output="$O/dir/")
n=$(find "$O/dir" -maxdepth 1 -name 'cipi-sync-*.tar.gz.enc' | wc -l | tr -d ' ')
[[ "$n" == 1 && ! -e "$O/dir/.tar.gz.enc" ]] && grep -qx 'rc=0' <<< "$out" \
    && pass "--output=<folder>/ puts cipi-sync-<host>-<time>.tar.gz.enc in it (it wrote <folder>/.tar.gz.enc)" || fail "folder/: $(ls -a "$O/dir") ${out}"
rm -f "$O"/dir/*
out=$(E --output="$O/dir")
n=$(find "$O/dir" -maxdepth 1 -name 'cipi-sync-*.tar.gz.enc' | wc -l | tr -d ' ')
[[ "$n" == 1 && ! -e "$O/dir.tar.gz.enc" ]] && pass "--output=<folder>, without the slash, too" || fail "folder: $(ls "$O") ${out}"

echo "--- refused before anything is asked for or staged"
out=$(E --output="$SB/nowhere/x.tar.gz.enc")
grep -qx 'rc=1' <<< "$out" && grep -q -- "--output: there is no folder ${SB}/nowhere" <<< "$out" \
    && pass "a folder that is not there: said (it stopped in openssl, after the dumps)" || fail "missing folder: ${out}"
! grep -q 'Stopped unexpectedly' <<< "$out" && pass "…not as \"Stopped unexpectedly\"" || fail "unexpected stop: ${out}"
[[ ! -e "$SB/staged" && "$(left)" == 0 ]] && ! grep -q 'Exporting' <<< "$out" \
    && pass "…before anything is read or staged: nothing left in /tmp" || fail "work done first: staged=$([[ -e "$SB/staged" ]] && echo yes || echo no) left=$(left)"
out=$(X export shop --output="$SB/nowhere/x.tar.gz" < /dev/null)
grep -q -- '--output: there is no folder' <<< "$out" && ! grep -q 'passphrase' <<< "$out" \
    && pass "…before the passphrase is asked for" || fail "passphrase first: ${out}"
mkdir -p "$O/e.tar.gz.enc"
out=$(E --output="$O/e.tar.gz")
grep -qx 'rc=1' <<< "$out" && grep -q -- "--output: ${O}/e.tar.gz.enc is a folder" <<< "$out" && [[ "$(left)" == 0 ]] \
    && pass "an archive name that is a folder: said" || fail "name is a folder: ${out}"
out=$(cd "$SB" && printf '%s\n' "$P" | X export shop --output --passphrase-stdin)   # in the sandbox: it wrote there
grep -qx 'rc=1' <<< "$out" && grep -q -- '--output takes a path' <<< "$out" && [[ ! -e "$SB/staged" ]] \
    && pass "--output with no path: said (it wrote true.tar.gz.enc where cipi ran)" || fail "bare --output: ${out}"

echo "--- no --output"
rm -f "$SB"/stage/*
out=$(E)
n=$(find "$SB/stage" -maxdepth 1 -name 'cipi-sync-*.tar.gz.enc' | wc -l | tr -d ' ')
[[ "$n" == 1 && "$(find "$SB/stage" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" == 1 ]] && grep -qx 'rc=0' <<< "$out" \
    && pass "the archive in /tmp, as before, and nothing else left there" || fail "default: $(ls -a "$SB/stage") ${out}"

echo "--- push hands its export no --output"
grep -q 'export_flags+=("--output' "${LIB}/sync.sh" && fail "push passes --output" || pass "push leaves the name to the export, as before"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ "$FAIL" -eq 0 ]]
