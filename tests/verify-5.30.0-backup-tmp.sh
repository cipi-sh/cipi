#!/bin/bash
# Local regression checks for 5.30.0 — backups staged where only root can read
# them. `cipi backup run` staged every archive and dump in
# <tmpdir>/cipi-bk-<profile>-<time> (/var/tmp by default), made with mkdir -p
# under umask 022: 0755, files 0644, readable by any local user while the run
# lasted — and a folder an app user had made beforehand under that name was
# taken as it was. `cipi backup fetch` decrypted a run into
# <tmpdir>/cipi-restore-<profile>-<time>, 0755/0644, and left it there.
# What is checked here, with "nobody" in the part of the app user:
#   - the staging folder is 0700 and root's, its files 0600, its name has the
#     PID of the run and ten random characters;
#   - a folder made beforehand with the old name is not used, and stays empty;
#   - a temp folder that is not root's, or that others can write in without
#     the sticky bit, is refused (run and configure);
#   - what a dead run left is removed; a live run's, and a folder that is not
#     root's, are not;
#   - fetch: a private folder (0700) and files 0600, from the local copy and
#     from a bucket; a --dest that is not root's is refused; a timestamp that
#     is not one is refused;
#   - the local copy is root's alone;
#   - sync push sends only the archive its export wrote (no /tmp glob).
# Run from repo root, as root: bash tests/verify-5.30.0-backup-tmp.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0
FAIL=0

pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }

echo "=== Cipi 5.30.0 — backups staged where only root can read them ==="

TMP=$(mktemp -d) || { echo "mktemp failed" >&2; exit 1; }
[[ -n "$TMP" && -d "$TMP" && "$TMP" != "/" ]] || { echo "no temp directory" >&2; exit 1; }
trap 'rm -rf "${TMP:?}"' EXIT
chmod 755 "$TMP"
mkdir -p "${TMP}/bin" "${TMP}/cfg" "${TMP}/log" "${TMP}/local" "${TMP}/home/shop/shared"
# The temp folder as /var/tmp is: anybody writes in it, sticky.
mkdir -p "${TMP}/tmp" && chmod 1777 "${TMP}/tmp"

AS_ROOT=false; [[ "$(id -u)" == 0 ]] && AS_ROOT=true
OTHER=nobody; id "$OTHER" &>/dev/null || OTHER=""

# A fake aws: what `cp <staging>/ s3://…` sees of the staging folder while the
# run is going, and a download that writes files where it is told.
cat > "${TMP}/bin/aws" <<EOS
#!/bin/bash
echo "ARGS=\$*" >> "${TMP}/aws.log"
args=("\$@")
for ((i=0; i<\${#args[@]}; i++)); do
    [[ "\${args[\$i]}" == cp ]] || continue
    src="\${args[\$((i+1))]}"; dst="\${args[\$((i+2))]}"
    if [[ "\$src" != s3://* ]]; then
        stat -c 'DIR %a %u %n' "\${src%/}" >> "${TMP}/stage.log"
        find "\${src%/}" -type f -printf 'FILE %m %u %p\n' >> "${TMP}/stage.log"
    else
        mkdir -p "\${dst%/}/apps/shop" "\${dst%/}/databases/mariadb"
        echo dump | gzip > "\${dst%/}/databases/mariadb/shop.sql.gz"
        tar -czf "\${dst%/}/apps/shop/files.tar.gz" -C "${TMP}/home/shop" shared
        echo '{}' > "\${dst%/}/manifest.json"
    fi
done
case " \$* " in
    *" ls "*) [[ -f "${TMP}/aws.out" ]] && cat "${TMP}/aws.out" ;;
esac
exit 0
EOS
chmod +x "${TMP}/bin/aws"

echo 'APP_KEY=base64:secret' > "${TMP}/home/shop/shared/.env"
touch "${TMP}/cfg/backup.json"
write_cfg() {
    cat > "${TMP}/backup.json" <<EOF
{"aws_key":"AKIA","aws_secret":"s","bucket":"bucket","region":"eu-central-1","endpoint_url":"",
 "tmpdir":"${1:-${TMP}/tmp}","local_dir":"${TMP}/local",
 "s3_destinations":{},
 "profiles":{"nightly":{"scope":"files","apps":["*"],"databases":[],"exclude_databases":[],"exclude_tables":[],
   "cron":"0 2 * * *","interval_seconds":86400,"destinations":["local","s3"],
   "retention":{"keep":0,"days":14,"weeks":0},"encrypt":false,"enabled":true,"created_at":1}}}
EOF
}
write_cfg
echo '{"shop":{"domain":"shop.test","php":"8.4","custom":false}}' > "${TMP}/apps.json"
cat > "${TMP}/bk.sh" <<EOF
export CIPI_LIB="${LIB}" CIPI_CONFIG="${TMP}/cfg" CIPI_LOG="${TMP}/log"
export PATH="${TMP}/bin:\$PATH"
RED=; GREEN=; YELLOW=; CYAN=; DIM=; NC=; BOLD=
source "${LIB}/common.sh" 2>/dev/null
info(){ echo "INFO \$*"; }; warn(){ echo "WARN \$*"; }; success(){ echo "OK \$*"; }; step(){ echo "STEP \$*"; }
error(){ echo "ERR \$*" >&2; }
vault_read(){ case "\$1" in backup.json) cat "${TMP}/backup.json" ;; apps.json) cat "${TMP}/apps.json" ;; *) echo '{}' ;; esac; }
vault_write(){ case "\$1" in backup.json) cat > "${TMP}/backup.json.tmp" && mv "${TMP}/backup.json.tmp" "${TMP}/backup.json" ;; *) cat >/dev/null ;; esac; }
log_action(){ :; }; cipi_notify(){ echo "NOTIFY \$1"; }
app_get(){ jq -r --arg a "\$1" --arg k "\$2" '.[\$a][\$k] // empty' "${TMP}/apps.json"; }
db_dump_database_ex(){ return 1; }
source "${LIB}/backup.sh"
_bk_write_cron(){ :; }
_ensure_awscli(){ :; }
_bk_app_home(){ echo "${TMP}/home/\$1"; }
umask 022
"\$@"
EOF
bk() { bash "${TMP}/bk.sh" "$@" </dev/null 2>&1; }

# ── run ──────────────────────────────────────────────────────
echo "-- backup run"
ts_now=$(date +%Y-%m-%d_%H%M%S)
# What an app user does beforehand (the report's "pre-creation"): the folder
# of the next run, with the old name, 0777 and theirs.
pre=""
if [[ "$AS_ROOT" == true && -n "$OTHER" ]]; then
    for s in 0 1 2 3; do
        t=$(date -d "+${s} seconds" +%Y-%m-%d_%H%M%S)
        mkdir -m 777 "${TMP}/tmp/cipi-bk-nightly-${t}" && chown "$OTHER" "${TMP}/tmp/cipi-bk-nightly-${t}"
        pre="${pre} ${TMP}/tmp/cipi-bk-nightly-${t}"
    done
fi
rm -f "${TMP}/stage.log" "${TMP}/aws.log"
out=$(bk _bk_run_profile nightly); rc=$?
[[ $rc -eq 0 ]] && grep -q "Backup 'nightly' complete" <<< "$out" && pass "a run completes" || fail "run: rc=${rc} ${out}"
dirline=$(grep '^DIR ' "${TMP}/stage.log" 2>/dev/null | head -1)
read -r _ dmode downer dpath <<< "$dirline"
[[ "$dmode" == 700 && "$downer" == "$(id -u)" ]] && pass "the staging folder is 0700 and root's while the run lasts" || fail "staging folder: ${dirline:-none}"
[[ "$(basename "${dpath:-x}")" =~ ^cipi-bk-nightly-[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}-[0-9]+-[A-Za-z0-9]{10}$ ]] \
    && pass "its name has the PID of the run and ten random characters" || fail "staging name: ${dpath:-none}"
files=$(grep '^FILE ' "${TMP}/stage.log" 2>/dev/null)
[[ -n "$files" ]] && ! awk '$2 != "600" {bad=1} END {exit !bad}' <<< "$files" \
    && pass "every archive and the manifest are 0600" || fail "file modes: ${files}"
grep -q 'files.tar.gz' <<< "$files" && pass "the files archive went through the staging folder" || fail "no archive staged: ${files}"
[[ ! -e "${dpath:-/nonexistent}" ]] && pass "the staging folder is gone after the run" || fail "staging left: ${dpath}"
if [[ -n "$pre" ]]; then
    used=false
    for d in $pre; do
        [[ -z "$(ls -A "$d" 2>/dev/null)" ]] || used=true
        [[ "${dpath%/}" == "$d" ]] && used=true
    done
    [[ "$used" == false ]] && pass "a folder made beforehand by another user under the old name is not written in" || fail "pre-created folder used: $(ls -la $pre 2>&1)"
    rm -rf $pre
else
    echo "  SKIP: not root, or no user 'nobody' — pre-created folder not tried"
fi
run_ts=$(ls -1 "${TMP}/local/nightly" 2>/dev/null | head -1)
lc="${TMP}/local/nightly/${run_ts}"
[[ -f "${lc}/apps/shop/files.tar.gz" ]] && pass "the local copy is written" || fail "no local copy: $(ls -R "${TMP}/local")"
bad=$(find "${TMP}/local" -mindepth 1 \( -type f ! -perm 600 \) -o \( -type d ! -perm 700 \) 2>/dev/null)
[[ -z "$bad" ]] && pass "the local copy is root's alone (0700/0600)" || fail "local modes: ${bad}"

# ── the temp folder itself ───────────────────────────────────
echo "-- the temp folder"
mkdir -p "${TMP}/open" && chmod 777 "${TMP}/open"
write_cfg "${TMP}/open"
out=$(bk _bk_run_profile nightly); rc=$?
[[ $rc -ne 0 ]] && grep -q "others can write in it" <<< "$out" && [[ -z "$(ls -A "${TMP}/open")" ]] \
    && pass "a temp folder anybody writes in, not sticky, is refused — nothing staged" || fail "open tmpdir: rc=${rc} ${out}"
grep -q "NOTIFY Cipi backup failed" <<< "$out" && pass "and the failure is notified" || fail "no notification: ${out}"
[[ ! -e "/cipi-bk-nightly-${ts_now}" ]] && pass "nothing is made at / when the temp folder is refused" || fail "made at /"
if [[ "$AS_ROOT" == true && -n "$OTHER" ]]; then
    mkdir -p "${TMP}/theirs" && chown "$OTHER" "${TMP}/theirs" && chmod 755 "${TMP}/theirs"
    write_cfg "${TMP}/theirs"
    out=$(bk _bk_run_profile nightly); rc=$?
    [[ $rc -ne 0 ]] && grep -q "is not root's" <<< "$out" && pass "a temp folder of another user is refused" || fail "other's tmpdir: rc=${rc} ${out}"
    out=$(bk _bk_configure --tmpdir="${TMP}/theirs" --local-dir="${TMP}/local"); rc=$?
    [[ $rc -ne 0 ]] && grep -q "is not root's" <<< "$out" && pass "configure refuses it too" || fail "configure other's tmpdir: rc=${rc} ${out}"
fi
write_cfg
bk _bk_dir_root_safe "${TMP}/tmp" >/dev/null && pass "a sticky folder anybody writes in (/var/tmp) is accepted" || fail "sticky tmpdir refused"
if [[ "$AS_ROOT" == true ]]; then
    mkdir -p "${TMP}/grp-root" && chgrp 0 "${TMP}/grp-root" && chmod 775 "${TMP}/grp-root"
    bk _bk_dir_root_safe "${TMP}/grp-root" >/dev/null && pass "root's, writable by root's group (775 root:root): accepted" || fail "root:root 775 refused"
    if getent group nogroup >/dev/null; then
        mkdir -p "${TMP}/grp-other" && chgrp nogroup "${TMP}/grp-other" && chmod 775 "${TMP}/grp-other"
        bk _bk_dir_root_safe "${TMP}/grp-other" >/dev/null && fail "root:nogroup 775 accepted" || pass "writable by a group that is not root's, not sticky: refused"
    fi
fi

# Migration 5.30.0, section 4: said at the upgrade, not at the next night's run.
mig4() {   # <tmpdir>
    local w="${TMP}/m4"; rm -rf "$w"; mkdir -p "$w/cfg" "$w/log"; touch "$w/cfg/backup.json"
    {
        echo 'set -euo pipefail'
        echo "export CIPI_LIB='${LIB}' CIPI_CONFIG='${w}/cfg' CIPI_LOG='${w}/log'"
        echo 'source "${CIPI_LIB}/common.sh" 2>/dev/null'
        echo "vault_read(){ echo '{\"tmpdir\":\"$1\",\"local_dir\":\"${w}/local\"}'; }"
        # The machine's own /var/tmp is not looked at here.
        sed -n '/^# ── 4 ──/,/^# ── 5 ──/p' "${LIB}/migrations/5.30.0.sh" | sed "s#/var/tmp#${w}/vartmp#g"
    } > "$w/m.sh"
    bash "$w/m.sh" 2>&1
}
out=$(mig4 "${TMP}/open"); rc=$?
[[ $rc -eq 0 ]] && grep -q "WARNING: the backup temp folder ${TMP}/open is not root's, or others can write in it" <<< "$out" \
    && pass "migration: a temp folder backups will refuse is said at the upgrade" || fail "migration tmpdir warning: rc=${rc} ${out}"
out=$(mig4 "${TMP}/tmp"); rc=$?
[[ $rc -eq 0 ]] && ! grep -q "WARNING: the backup temp folder" <<< "$out" && pass "…and nothing is said of one like /var/tmp" || fail "migration warned for a sticky tmpdir: ${out}"

# ── what a dead run left ─────────────────────────────────────
echo "-- what a run that stopped left behind"
sleep 300 & live=$!
dead=999999; while kill -0 "$dead" 2>/dev/null; do dead=$((dead - 1)); done
mkdir -m 700 "${TMP}/tmp/cipi-bk-nightly-2026-01-01_000000-${dead}-AbCdEfGhIj"
echo secret > "${TMP}/tmp/cipi-bk-nightly-2026-01-01_000000-${dead}-AbCdEfGhIj/x"
mkdir -m 700 "${TMP}/tmp/cipi-bk-nightly-2026-01-01_000000-${live}-KlMnOpQrSt"
mkdir -m 700 "${TMP}/tmp/cipi-verify-nightly-2026-01-01_000000-${dead}-UvWxYz0123"
mkdir -m 700 "${TMP}/tmp/cipi-bk-nightly-2026-01-01_000000"
mkdir -m 700 "${TMP}/tmp/cipi-restore-nightly-2026-01-01_000000-AbCdEfGhIj"
if [[ "$AS_ROOT" == true && -n "$OTHER" ]]; then
    mkdir -m 777 "${TMP}/tmp/cipi-bk-nightly-2026-01-01_000000-${dead}-ThEiRs0000"; chown "$OTHER" "${TMP}/tmp/cipi-bk-nightly-2026-01-01_000000-${dead}-ThEiRs0000"
fi
bk _bk_clean_stale bk >/dev/null
[[ ! -e "${TMP}/tmp/cipi-bk-nightly-2026-01-01_000000-${dead}-AbCdEfGhIj" ]] && pass "a dead run's staging folder is removed" || fail "dead run's folder kept"
[[ -d "${TMP}/tmp/cipi-bk-nightly-2026-01-01_000000-${live}-KlMnOpQrSt" ]] && pass "a live run's is kept" || fail "live run's folder removed"
[[ -d "${TMP}/tmp/cipi-verify-nightly-2026-01-01_000000-${dead}-UvWxYz0123" ]] && pass "bk does not touch verify's" || fail "verify folder removed by bk"
[[ -d "${TMP}/tmp/cipi-bk-nightly-2026-01-01_000000" && -d "${TMP}/tmp/cipi-restore-nightly-2026-01-01_000000-AbCdEfGhIj" ]] \
    && pass "an old-style folder and a fetched run are left to the migration and to the admin" || fail "other folders removed"
if [[ "$AS_ROOT" == true && -n "$OTHER" ]]; then
    [[ -d "${TMP}/tmp/cipi-bk-nightly-2026-01-01_000000-${dead}-ThEiRs0000" ]] && pass "a folder that is not root's is never removed" || fail "other user's folder removed"
fi
bk _bk_clean_stale verify >/dev/null
[[ ! -e "${TMP}/tmp/cipi-verify-nightly-2026-01-01_000000-${dead}-UvWxYz0123" ]] && pass "a dead verify's folder is removed" || fail "dead verify kept"
kill "$live" 2>/dev/null; wait "$live" 2>/dev/null
rm -rf "${TMP:?}/tmp/"cipi-*
out=$(bk _bk_stage_dir verify nightly "$run_ts")
[[ -d "$out" && "$(stat -c %a "$out")" == 700 ]] && pass "verify --deep downloads into a private folder" || fail "verify folder: ${out}"
rm -rf "$out"

# ── fetch ────────────────────────────────────────────────────
echo "-- backup fetch"
out=$(bk _bk_fetch nightly "$run_ts"); rc=$?
dest=$(sed -n 's/^OK Backup available at: //p' <<< "$out")
[[ $rc -eq 0 && -d "$dest" ]] && pass "fetch of the local copy" || fail "fetch: rc=${rc} ${out}"
[[ "$(basename "$dest")" =~ ^cipi-restore-nightly-${run_ts}-[A-Za-z0-9]{10}$ && "$(stat -c %a "$dest")" == 700 ]] \
    && pass "into a folder 0700 with a name nobody can guess" || fail "fetch folder: ${dest} $(stat -c %a "$dest" 2>&1)"
bad=$(find "$dest" -type f ! -perm 600)
[[ -z "$bad" && -n "$(find "$dest" -type f)" ]] && pass "its files are 0600" || fail "fetch file modes: ${bad}"
rm -rf "$dest"
mv "${TMP}/local/nightly" "${TMP}/local-nightly.away"
echo "                           PRE ${run_ts}/" > "${TMP}/aws.out"
out=$(bk _bk_fetch nightly "$run_ts"); rc=$?
dest=$(sed -n 's/^OK Backup available at: //p' <<< "$out")
[[ $rc -eq 0 && -d "$dest" && "$(stat -c %a "$dest")" == 700 ]] && pass "fetch from a bucket: a private folder" || fail "fetch s3: rc=${rc} ${out}"
bad=$(find "$dest" \( -type f ! -perm 600 \) -o \( -type d ! -perm 700 \))
[[ -z "$bad" && -n "$(find "$dest" -type f)" ]] && pass "and what is downloaded is 0600 (dirs 0700)" || fail "s3 fetch modes: ${bad}"
rm -rf "$dest" "${TMP}/aws.out"
mv "${TMP}/local-nightly.away" "${TMP}/local/nightly"
out=$(bk _bk_fetch nightly "$run_ts" --dest="${TMP}/restore/here"); rc=$?
[[ $rc -eq 0 && "$(stat -c %a "${TMP}/restore/here")" == 700 ]] && pass "--dest that does not exist is made 0700" || fail "--dest new: rc=${rc} ${out}"
out=$(bk _bk_fetch nightly "../../../etc"); rc=$?
[[ $rc -ne 0 ]] && grep -q "Not the time of a run" <<< "$out" && pass "a timestamp that is not one is refused" || fail "ts check: rc=${rc} ${out}"
mkdir -p "${TMP}/shared-dir" && chmod 1777 "${TMP}/shared-dir"
out=$(bk _bk_fetch nightly "$run_ts" --dest="${TMP}/shared-dir"); rc=$?
[[ $rc -ne 0 ]] && grep -q -- "--dest: .*others can write in it" <<< "$out" && [[ -z "$(ls -A "${TMP}/shared-dir")" ]] \
    && pass "--dest that others can write in is refused" || fail "--dest shared: rc=${rc} ${out}"
if [[ "$AS_ROOT" == true && -n "$OTHER" ]]; then
    mkdir -p "${TMP}/theirs-dest" && chown "$OTHER" "${TMP}/theirs-dest" && chmod 700 "${TMP}/theirs-dest"
    out=$(bk _bk_fetch nightly "$run_ts" --dest="${TMP}/theirs-dest"); rc=$?
    [[ $rc -ne 0 ]] && grep -q -- "is not root's" <<< "$out" && pass "--dest of another user is refused" || fail "--dest other's: rc=${rc} ${out}"
fi

# ── sync push ────────────────────────────────────────────────
echo "-- sync push"
! grep -q 'ls -t /tmp/cipi-sync-' "${LIB}/sync.sh" && grep -q 'local archive="${_SYNC_LAST_ARCHIVE:-}"' "${LIB}/sync.sh" \
    && pass "sync push sends the archive its export wrote, never the newest in /tmp" || fail "sync push still globs /tmp"

# ── source ───────────────────────────────────────────────────
echo "-- source"
! grep -nE 'cipi-(bk|verify|restore)-\$\{p\}-\$\{ts\}"?$|mkdir -p "\$dest"' "${LIB}/backup.sh" \
    && pass "no staging folder is made with mkdir -p on a predictable name" || fail "predictable mkdir left: $(grep -nE 'cipi-(bk|verify|restore)-' "${LIB}/backup.sh")"
bash -n "${LIB}/backup.sh" && bash -n "${LIB}/sync.sh" && bash -n "${LIB}/migrations/5.30.0.sh" \
    && pass "backup.sh, sync.sh and migration 5.30.0 parse" || fail "syntax"

echo ""
echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
