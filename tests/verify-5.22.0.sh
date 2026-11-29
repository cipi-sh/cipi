#!/bin/bash
# 5.22.0: HTTP/2 and HTTP/3, each one setting for the whole server, both off
# until turned on.
#  - the lines of a vhost (nginx_vhost_http3): "listen 443 quic;" next to
#    "listen 443 ssl;" and the Alt-Svc header, only in the server blocks Cipi
#    put on :443; on twice is on once, off gives back the file byte for byte;
#    a vhost written again with HTTP/3 on (nginx_vhost_apply_tls) has them;
#  - `cipi nginx http2 on|off|status`: one file in conf.d, tested, reloaded;
#  - `cipi nginx http3 on|off|status`: the socket's file, every app vhost with
#    a certificate, 443/udp in the firewall; refused by nginx, or 443/udp not
#    opened by it: every file back as it was;
#  - neither on an nginx that cannot do it, below its security floor or of
#    the Ubuntu archive — --force at the shell only, never from the panel;
#  - a Zero Trust lock (Cloudflare's, the mesh's) closes 443/udp with 80/443,
#    the unlock opens it again, and HTTP/3 turned on under a lock leaves it
#    closed;
#  - `protocols` in `cipi firewall status --json`, the rule owned by HTTP/3,
#    `cipi nginx security`, the catch-all's owner, the panel's sudoers, help.
# nginx, systemctl, ss and ufw are stubs: nginx -t refuses what nginx refuses
# about these files (http2 twice, the socket's options twice), -T prints the
# files of a fake /etc/nginx, and ufw keeps its rules as ufw 0.36 writes them.
# And the backups (#577), which from 5.19.1 to 5.21.0 did not run on a server
# that had a profile:
#  - `cipi backup run` in every form, `profile list`, `status` and the other
#    backup commands through the cipi binary — with its `set -e`, which is
#    what ended them — over a sandbox; the same run over the function as it
#    was, which stops as the issue reports;
#  - migration 5.22.0, as `cipi self-update` runs it: the profiles that are
#    behind are run, one after the other; nothing from another version, for a
#    profile that had its turn or is running; it never fails the update.
# Run from repo root: bash tests/verify-5.22.0.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="${ROOT}/lib"
PASS=0; FAIL=0
pass() { echo "  OK: $*"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
TMP=$(mktemp -d) && [[ -n "$TMP" && -d "$TMP" ]] || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
echo "=== Cipi 5.22.0 regression checks ==="

v=$(tr -d "[:space:]" < "${ROOT}/version.md"); [[ "$(printf "%s\n%s\n" 5.22.0 "$v" | sort -V | head -1)" == 5.22.0 ]] && pass "version.md >= 5.22.0" || fail "version.md"
grep -q '^## \[5.22.0\]' "${ROOT}/CHANGELOG.md" && pass "CHANGELOG 5.22.0" || fail "CHANGELOG"
for f in "${ROOT}/cipi" "${LIB}/common.sh" "${LIB}/nginx.sh" "${LIB}/firewall.sh" "${LIB}/zt.sh" "${LIB}/zt-mesh.sh" "${LIB}/cipi-api-sudoers.sh" "${LIB}/completion.sh" "${LIB}/backup.sh" "${LIB}/migrations/5.22.0.sh"; do
    bash -n "$f" && pass "$(basename "$f") parses" || fail "$(basename "$f") parse"
done
command -v jq >/dev/null 2>&1 || { echo "  (jq not installed)"; exit 1; }

# ── backups: a run on a server that has a profile (#577) ─────
# The cipi binary itself, with its `set -e` and its ERR trap. Sourced into a
# shell that has neither — as the backup checks of 5.19.0 did — the status
# that ended every run from 5.19.1 to 5.21.0 goes by unnoticed.
echo "--- cipi backup run with a profile already there"
BK="${TMP}/bk577"; mkdir -p "${BK}/cfg" "${BK}/log" "${BK}/bin" "${BK}/local" "${BK}/tmp" "${BK}/run"
cp -r "${LIB}" "${BK}/lib"; echo 5.22.0 > "${BK}/cfg/version"
bk_binary() {   # <lib dir> — the cipi binary over that lib, with this sandbox's /etc/cipi and log
    sed -e "s#/opt/cipi/lib#$1#; s#\"/etc/cipi\"#\"${BK}/cfg\"#; s#\"/var/log/cipi\"#\"${BK}/log\"#" \
        -e 's#^require_root() {#require_root() { return 0;#' "${ROOT}/cipi"
}
bk_binary "${BK}/lib" > "${BK}/cipi"
printf '#!/bin/bash\ncase "$1" in -l) cat "%s" 2>/dev/null ;; -) cat > "%s" ;; esac\nexit 0\n' "${BK}/crontab" "${BK}/crontab" > "${BK}/bin/crontab"
# What a detached run starts (CIPI_BIN): it says what it was asked.
printf '#!/bin/bash\necho "$*" >> "%s"\n' "${BK}/detached" > "${BK}/bin/cipi-run"
chmod +x "${BK}/bin/crontab" "${BK}/bin/cipi-run"
# An app with no home: its archive is skipped, the run is still a run.
echo '{"nohome577":{"domain":"nohome577.test"}}' > "${BK}/cfg/apps.json"
bk() { PATH="${BK}/bin:${PATH}" BACKUP_DEFAULT_LOCAL="${BK}/local" CIPI_BIN="${BK}/bin/cipi-run" bash "${1:-${BK}/cipi}" backup "${@:2}" 2>&1 < /dev/null | sed 's/\x1b\[[0-9;]*m//g'; return "${PIPESTATUS[0]}"; }
ran_through() { [[ "$1" -eq 0 && "$2" != *"unexpectedly"* ]]; }

o=$(bk "" configure --local-dir="${BK}/local" --tmpdir="${BK}/tmp" --json); r=$?
ran_through "$r" "$o" && [[ "$(sed -n '/^{/,$p' <<< "$o" | jq -c '[.configured, .profile_created]')" == '[true,true]' ]] \
    && pass "configure on a new server: the profile 'default' made, profile_created true" || fail "first configure (exit ${r}): ${o}"
o=$(bk "" configure --json); r=$?
ran_through "$r" "$o" && [[ "$(sed -n '/^{/,$p' <<< "$o" | jq -c '[.configured, .profile_created]')" == '[true,false]' ]] \
    && pass "configure again: nothing made, profile_created false" || fail "second configure (exit ${r}): ${o}"
o=$(bk "" profile add files-only --scope=files --apps=nohome577 --every=2h --keep=12 --dest=local); r=$?
ran_through "$r" "$o" && pass "a second profile next to it" || fail "profile add (exit ${r}): ${o}"

o=$(bk "" run --profile=default --dry-run); r=$?
ran_through "$r" "$o" && [[ "$o" == *"Backup profile 'default'"* && "$o" == *"Would archive files for 1 app(s)"* ]] \
    && pass "cipi backup run --profile=default --dry-run with the profile there: it runs (#577)" || fail "run --dry-run of a profile (exit ${r}): ${o}"
o=$(bk "" run --dry-run); r=$?
ran_through "$r" "$o" && [[ "$o" == *"Backup profile 'default'"* && "$o" == *"Backup profile 'files-only'"* ]] \
    && pass "cipi backup run --dry-run: every enabled profile" || fail "run --dry-run (exit ${r}): ${o}"
o=$(bk "" run --profile=files-only); r=$?
ran_through "$r" "$o" && [[ "$o" == *"Backup 'files-only' complete"* ]] && ls "${BK}/local/files-only"/*/manifest.json >/dev/null 2>&1 \
    && pass "cipi backup run --profile=<name>: the run is made and kept" || fail "run of a profile (exit ${r}): ${o}"
[[ "$(bk "" status --json | jq -r '.profiles[] | select(.name == "files-only") | [.last.status, .overdue] | @tsv')" == $'ok\tfalse' ]] \
    && pass "…and its state says so: ok, not overdue" || fail "state after the run: $(bk "" status --json | jq -c '.profiles[] | select(.name == "files-only") | .last')"
# The scheduled run is this line, as cron has it.
if [[ $EUID -eq 0 ]]; then
    line=$(grep -F 'backup run --profile=files-only' "${BK}/crontab" 2>/dev/null | head -1)
    [[ "$line" == '0 */2 * * * /usr/local/bin/cipi backup run --profile=files-only >> '* ]] && pass "the crontab's line for it is that command" || fail "crontab: $(cat "${BK}/crontab" 2>/dev/null)"
else
    pass "(not root: no crontab is written — not checked)"
fi
bk "" profile edit default --scope=files >/dev/null
o=$(bk "" run); r=$?
ran_through "$r" "$o" && [[ "$o" == *"Backup 'default' complete"* && "$o" == *"Backup 'files-only' complete"* ]] \
    && pass "cipi backup run: every enabled profile, one after the other" || fail "run of all (exit ${r}): ${o}"
o=$(bk "" run nohome577); r=$?
ran_through "$r" "$o" && [[ "$o" == *"Backup 'default' complete"* ]] && pass "cipi backup run <app>: narrowed to one app" || fail "run <app> (exit ${r}): ${o}"
o=$(bk "" run --profile=files-only --detach); r=$?
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do [[ -s "${BK}/detached" ]] && break; sleep 0.2; done
ran_through "$r" "$o" && [[ "$o" == *"Backup started in the background"* && "$(cat "${BK}/detached" 2>/dev/null)" == "backup run --profile=files-only" ]] \
    && pass "cipi backup run --detach (the panel's): started" || fail "run --detach (exit ${r}): ${o} / $(cat "${BK}/detached" 2>/dev/null)"
o=$(bk "" run --profile=nope); r=$?
[[ $r -eq 1 && "$o" == *"No such profile: nope"* && "$o" != *"unexpectedly"* ]] && pass "an unknown profile is still refused, with its reason" || fail "run --profile=nope (exit ${r}): ${o}"
o=$(bk "" profile list); r=$?
ran_through "$r" "$o" && [[ "$o" == *"PROFILE"*"default"*"files-only"* ]] && pass "cipi backup profile list: the table (it stopped the same way)" || fail "profile list (exit ${r}): ${o}"
o=$(bk "" status); r=$?
ran_through "$r" "$o" && [[ "$o" == *"Backup destinations"*"Backup profiles"*"default"* ]] && pass "cipi backup status: destinations and profiles, to its end" || fail "status (exit ${r}): ${o}"
for c in "status --json" "list" "list --json" "check" "prune --dry-run" "verify" "destination list" "profile show default" "profile disable files-only" "profile enable files-only"; do
    # shellcheck disable=SC2086
    o=$(bk "" $c); r=$?
    ran_through "$r" "$o" || fail "cipi backup ${c} (exit ${r}): ${o}"
done && pass "the other backup commands, each through the binary: none stops"
[[ "$(bk "" status --json | jq -c '[.profiles[].name]')" == '["default","files-only"]' ]] && pass "no profile made or lost along the way" || fail "profiles: $(bk "" status --json | jq -c '[.profiles[].name]')"

# The same commands over the function as it was from 5.19.1 to 5.21.0: this
# is what these checks have to see.
cp -r "${BK}/lib" "${BK}/lib-5.21"
sed -i '/^_bk_ensure_default_profile()/,/^}/ { s/_bk_configured || return 0/_bk_configured || return 1/; s/-gt 0 \]\] && return 0/-gt 0 ]] \&\& return 1/; }' "${BK}/lib-5.21/backup.sh"
bk_binary "${BK}/lib-5.21" > "${BK}/cipi-5.21"
[[ "$(sed -n '/^_bk_ensure_default_profile()/,/^}/p' "${BK}/lib-5.21/backup.sh" | grep -c 'return 1')" -eq 2 ]] || fail "the 5.21 function was not put back: nothing to compare with"
o=$(bk "${BK}/cipi-5.21" run --profile=default --dry-run); r=$?
[[ $r -ne 0 && "$o" == *"Stopped unexpectedly at backup.sh:"*"in _bk_run() (exit 1)"* && "$o" != *"Backup profile"* ]] \
    && pass "with the function of 5.19.1 – 5.21.0 the same run stops before it starts — what the issue reports" || fail "5.21 run did not stop (exit ${r}): ${o}"
o=$(bk "${BK}/cipi-5.21" profile list); r=$?
[[ $r -ne 0 && "$o" == *"Stopped unexpectedly at backup.sh:"*"in _bk_profile_list()"* ]] && pass "…and so did profile list, and status with it" || fail "5.21 profile list (exit ${r}): ${o}"
! sed -n '/^_bk_ensure_default_profile()/,/^}/p' "${LIB}/backup.sh" | grep -q 'return [1-9]' \
    && pass "_bk_ensure_default_profile answers 0 when there is nothing to make" || fail "_bk_ensure_default_profile returns a non-zero status"
grep -q '_bk_ensure_default_profile "\${added\[@\]}"$' "${LIB}/backup.sh" && grep -q 'local created="\$_BK_DEFAULT_CREATED"' "${LIB}/backup.sh" \
    && pass "configure reads whether the profile was made from _BK_DEFAULT_CREATED, not from the status" || fail "configure: created"

# ── migration 5.22.0: the profiles that are behind are run ───
echo "--- migration 5.22.0: the backups that did not run"
MG="${TMP}/mig577"; mkdir -p "${MG}/cfg" "${MG}/log" "${MG}/bin" "${MG}/going"
# cipi as the migration starts it: what it ran, and when it began and ended.
cat > "${MG}/bin/cipi" <<EOS
#!/bin/bash
echo "start \$*" >> '${MG}/ran'; sleep 0.3; echo "end \$*" >> '${MG}/ran'
EOS
chmod +x "${MG}/bin/cipi"
now=$(date +%s)
mg_profiles() {   # the profiles of a server, and their last runs
    jq -n --argjson n "$now" '
        def p($i; $c): {scope: "all", cron: "0 2 * * *", interval_seconds: $i, enabled: true, destinations: ["local"], created_at: $c};
        {local_dir: "/var/backups/cipi", profiles: {
            "default":   p(86400;  $n - 2592000),
            "hourly-db": (p(7200;  $n - 2592000) + {scope: "db", cron: "0 */2 * * *"}),
            "weekly":    (p(604800; $n - 5184000) + {cron: "0 3 * * 0"}),
            "off":       (p(86400;  $n - 2592000) + {enabled: false}),
            "fresh":     p(86400;  $n - 3600),
            "old-never": p(86400;  $n - 259200),
            "failed":    p(86400;  $n - 2592000),
            "by-hand":   (p(86400;  $n - 2592000) + {cron: ""})
        }}' > "${MG}/cfg/backup.json"
    jq -n --argjson n "$now" '{
        "default":   {status: "ok",    last_epoch: ($n - 108000), last_success_epoch: ($n - 108000)},
        "hourly-db": {status: "ok",    last_epoch: ($n - 10800),  last_success_epoch: ($n - 10800)},
        "weekly":    {status: "ok",    last_epoch: ($n - 172800), last_success_epoch: ($n - 172800)},
        "off":       {status: "ok",    last_epoch: ($n - 864000), last_success_epoch: ($n - 864000)},
        "failed":    {status: "error", last_epoch: ($n - 3600),   last_success_epoch: ($n - 864000)}
    }' > "${MG}/cfg/backup-state.json"
}
mig() {   # <version the server comes from> — as cipi self-update runs it
    if [[ -n "$1" ]]; then echo "$1" > "${MG}/cfg/version"; else rm -f "${MG}/cfg/version"; fi
    rm -f "${MG}/ran"
    ( set -euo pipefail; CIPI_LIB="$LIB" CIPI_CONFIG="${MG}/cfg" CIPI_LOG="${MG}/log" CIPI_BIN="${MIG_BIN:-${MG}/bin/cipi}" bash "${LIB}/migrations/5.22.0.sh" ) 2>&1
}
ran_wait() {   # <runs expected> — until that many have ended
    for _ in $(seq 1 60); do [[ "$(grep -c '^end ' "${MG}/ran" 2>/dev/null || true)" -ge "$1" ]] && return 0; sleep 0.2; done; return 1
}
started() { [[ -e "${MG}/ran" ]]; }

mg_profiles
o=$(mig 5.21.0); r=$?
[[ $r -eq 0 && "$o" == *"3 profile(s) did not run while this server was on v5.21.0"*"default hourly-db old-never"* && "$o" == *"Migration 5.22.0 complete"* ]] \
    && pass "from 5.21.0: the three profiles that are behind are started, and the update goes on" || fail "migration from 5.21.0 (exit ${r}): ${o}"
ran_wait 3 || fail "the runs did not end: $(cat "${MG}/ran" 2>/dev/null)"
[[ "$(cat "${MG}/ran" 2>/dev/null)" == "start backup run --profile=default
end backup run --profile=default
start backup run --profile=hourly-db
end backup run --profile=hourly-db
start backup run --profile=old-never
end backup run --profile=old-never" ]] && pass "…each as cipi backup run --profile=<name>, one after the other, never two at once" || fail "the runs: $(cat "${MG}/ran" 2>/dev/null)"
grep -q 'MIGRATION 5.22.0: backups behind since v5.21.0, started in the background: default hourly-db old-never' "${MG}/log/cipi.log" 2>/dev/null \
    && pass "…and written in cipi.log" || fail "cipi.log: $(cat "${MG}/log/cipi.log" 2>/dev/null)"
[[ "$o" != *"weekly"* && "$o" != *" off"* && "$o" != *"fresh"* && "$o" != *"failed"* && "$o" != *"by-hand"* ]] \
    && pass "not run: a profile within its interval, a disabled one, one made an hour ago, one that ran and failed, one with no schedule" || fail "ran too much: ${o}"
for v in 5.19.1 5.19.2 5.20.0 5.20.1; do
    o=$(mig "$v"); r=$?; ran_wait 3
    [[ $r -eq 0 && "$o" == *"3 profile(s) did not run while this server was on v${v}"* ]] || fail "migration from ${v} (exit ${r}): ${o}"
done && pass "the same from 5.19.1, 5.19.2, 5.20.0 and 5.20.1"
for v in 5.18.0 5.19.0 5.9.1 5.22.0 6.0.0 "" unknown; do
    o=$(mig "$v"); r=$?; sleep 0.3
    [[ $r -eq 0 && "$(sed -n 2p <<< "$o")" == *"does not come from 5.19.1 – 5.21.0"* && "$(sed -n 3p <<< "$o")" == "Migration 5.22.0 complete" && "$(wc -l <<< "$o")" -eq 3 ]] && ! started || fail "migration from '${v}' (exit ${r}): ${o} / $(cat "${MG}/ran" 2>/dev/null)"
done && pass "a server from 5.19.0 or before, from 5.22.0 on, or of no known version: nothing is run — its backups ran"

# A run of one of them going: it has it.
printf '#!/bin/bash\nsleep 30\n' > "${MG}/going/cipi"; chmod +x "${MG}/going/cipi"
"${MG}/going/cipi" backup run --profile=default & going=$!
sleep 0.3
o=$(mig 5.21.0); r=$?; ran_wait 2
[[ $r -eq 0 && "$o" == *"2 profile(s) did not run"*": hourly-db old-never"* ]] && ! grep -q 'profile=default' "${MG}/ran" 2>/dev/null \
    && pass "a profile that is running now is left to that run" || fail "running profile (exit ${r}): ${o}"
kill "$going" 2>/dev/null; wait "$going" 2>/dev/null
"${MG}/going/cipi" backup run & going=$!
sleep 0.3
o=$(mig 5.21.0); r=$?; sleep 0.3
[[ $r -eq 0 && "$o" == *"no profile is behind"* ]] && ! started && pass "a run of every profile going: nothing is added to it" || fail "run of all going (exit ${r}): ${o}"
kill "$going" 2>/dev/null; wait "$going" 2>/dev/null

# Nothing behind, nothing to read, nothing to start with: the update goes on.
jq --argjson n "$now" 'with_entries(.value.last_epoch = ($n - 600))' "${MG}/cfg/backup-state.json" > "${MG}/cfg/s.tmp" && mv "${MG}/cfg/s.tmp" "${MG}/cfg/backup-state.json"
jq --argjson n "$now" '.profiles["old-never"].created_at = ($n - 600)' "${MG}/cfg/backup.json" > "${MG}/cfg/b.tmp" && mv "${MG}/cfg/b.tmp" "${MG}/cfg/backup.json"
o=$(mig 5.21.0); r=$?; sleep 0.3
[[ $r -eq 0 && "$o" == *"no profile is behind"* ]] && ! started && pass "every profile within its interval: nothing is run" || fail "nothing behind (exit ${r}): ${o}"
mg_profiles
o=$(MIG_BIN="${MG}/bin/nope" mig 5.21.0); r=$?
[[ $r -eq 0 && "$o" == *"WARNING: 3 profile(s) are behind and could not be started here: default hourly-db old-never"*"cipi backup run"* && "$o" == *"Migration 5.22.0 complete"* ]] \
    && pass "no cipi to start them with: said, with the command — and the update goes on" || fail "no binary (exit ${r}): ${o}"
echo 'not json, and not the vault either' > "${MG}/cfg/backup.json"
o=$(mig 5.21.0); r=$?; sleep 0.3
[[ $r -eq 0 && "$o" == *"Migration 5.22.0 complete"* ]] && ! started && pass "a backup.json that cannot be read: nothing started, the update goes on" || fail "unreadable (exit ${r}): ${o}"
echo '{"local_dir":"/var/backups/cipi"}' > "${MG}/cfg/backup.json"; echo '[1,2]' > "${MG}/cfg/backup-state.json"
o=$(mig 5.21.0); r=$?; sleep 0.3
[[ $r -eq 0 && "$o" == *"no profile is behind"* ]] && ! started && pass "no profile at all, a state that is not one: the same" || fail "no profiles (exit ${r}): ${o}"
rm -f "${MG}/cfg/backup.json" "${MG}/cfg/backup-state.json"
o=$(mig 5.21.0); r=$?; sleep 0.3
[[ $r -eq 0 && "$o" == *"backups: not set up on this server"* ]] && ! started && pass "backups not set up: nothing to do" || fail "not set up (exit ${r}): ${o}"
# shellcheck disable=SC2016
grep -qF 'for m in $(ls "${tmp}/lib/migrations/"*.sh 2>/dev/null|sort -V)' "${LIB}/self-update.sh" && [[ -f "${LIB}/migrations/5.22.0.sh" ]] \
    && pass "cipi self-update runs it for a server below 5.22.0" || fail "self-update does not pick the migration up"

command -v python3 >/dev/null 2>&1 || { echo "  (python3 not installed: the ufw stub cannot run)"; echo "=== ${PASS} passed, ${FAIL} failed ==="; [[ $FAIL -eq 0 ]]; exit; }

# ── stubs ────────────────────────────────────────────────────
B="${TMP}/bin"; U="${TMP}/ufw"; N="${TMP}/nginx"; CFG="${TMP}/cfg"
mkdir -p "$B" "$U" "${N}/conf.d" "${N}/sites-available" "${N}/snippets" "$CFG" "${TMP}/log"
cat > "${B}/nginx" <<'STUB'
#!/bin/bash
N="$FAKE_NGINX"
case "$1" in
    -v) echo "nginx version: nginx/$(cat "$N/version")" >&2 ;;
    -V) echo "nginx version: nginx/$(cat "$N/version")" >&2; echo "configure arguments: $(cat "$N/build")" >&2 ;;
    -t)
        echo "-t" >> "$N/calls.log"
        if [ -f "$N/refuse" ]; then
            echo "nginx: [emerg] $(cat "$N/refuse")" >&2
            echo "nginx: configuration file /etc/nginx/nginx.conf test failed" >&2; exit 1
        fi
        n=$(cat "$N"/conf.d/*.conf 2>/dev/null | grep -c '^http2 on;')
        if [ "$n" -gt 1 ]; then
            echo 'nginx: [emerg] "http2" directive is duplicate in /etc/nginx/conf.d/cipi-http2.conf:3' >&2
            echo "nginx: configuration file /etc/nginx/nginx.conf test failed" >&2; exit 1
        fi
        n=$(cat "$N"/conf.d/*.conf "$N"/sites-available/* 2>/dev/null | grep -cE '^[[:space:]]*listen 443 quic[^;]*reuseport')
        if [ "$n" -gt 1 ]; then
            echo 'nginx: [emerg] duplicate listen options for 0.0.0.0:443 in /etc/nginx/sites-enabled/own:2' >&2
            echo "nginx: configuration file /etc/nginx/nginx.conf test failed" >&2; exit 1
        fi
        echo "nginx: the configuration file /etc/nginx/nginx.conf syntax is ok" >&2
        echo "nginx: configuration file /etc/nginx/nginx.conf test is successful" >&2 ;;
    -T) for f in "$N"/conf.d/*.conf "$N"/sites-available/*; do
            [ -f "$f" ] || continue
            echo "# configuration file $f:"; cat "$f"
        done ;;
esac
exit 0
STUB
cat > "${B}/systemctl" <<'STUB'
#!/bin/bash
N="$FAKE_NGINX"; echo "$*" >> "$N/systemctl.log"
case "$*" in
    "reload nginx")
        [ -f "$N/reload-fails" ] && exit 1
        # What a reload does to 443/udp: nginx holds it while the socket's file is there.
        if [ -f "$N/conf.d/cipi-http3.conf" ] && [ ! -f "$N/port-taken" ]; then : > "$N/listening"; else rm -f "$N/listening"; fi
        exit 0 ;;
    *is-active*) exit 3 ;;
    *) exit 0 ;;
esac
STUB
cat > "${B}/ss" <<'STUB'
#!/bin/bash
N="$FAKE_NGINX"
if [ -f "$N/port-taken" ]; then echo 'UNCONN 0 0 0.0.0.0:443 0.0.0.0:* users:(("caddy",pid=77,fd=9))'
elif [ -f "$N/listening" ]; then echo 'UNCONN 0 0 0.0.0.0:443 0.0.0.0:* users:(("nginx",pid=10,fd=6),("nginx",pid=11,fd=6))'; fi
exit 0
STUB
cat > "${B}/ufw" <<'STUB'
#!/usr/bin/env python3
# ufw 0.36 as far as Cipi uses it: rules kept as "### tuple ###" lines.
import os, sys, binascii
d = os.environ["FIREWALL_UFW_DIR"]
with open(os.path.join(d, "calls.log"), "a") as fh:
    fh.write(" ".join(sys.argv[1:]) + "\n")
args = [a for a in sys.argv[1:] if a not in ("--force", "--dry-run")]
def load(fam):
    p = os.path.join(d, "user.rules" if fam == 4 else "user6.rules")
    return [l.rstrip("\n") for l in open(p)] if os.path.exists(p) else []
def save(fam, rules):
    p = os.path.join(d, "user.rules" if fam == 4 else "user6.rules")
    with open(p, "w") as fh:
        fh.write("*filter\n### RULES ###\n")
        for r in rules:
            fh.write(r + "\n-A ufw-user-input -j ACCEPT\n\n")
        fh.write("### END RULES ###\nCOMMIT\n")
def tuples(fam): return [l for l in load(fam) if l.startswith("### tuple ### ")]
def parse(action, spec):
    comment = ""
    if "comment" in spec:
        i = spec.index("comment"); comment = spec[i + 1]; spec = spec[:i]
    src, port, proto = "any", "any", "any"
    if spec and spec[0] == "from":
        src = spec[1]; rest = spec[2:]
        if rest[:2] == ["to", "any"]: rest = rest[2:]
        if rest[:1] == ["port"]: port = rest[1]; rest = rest[2:]
        if rest[:1] == ["proto"]: proto = rest[1]
    else:
        if "/" in spec[0]: port, proto = spec[0].split("/")
        else: port = spec[0]
    fams = [6] if ":" in src.split("/")[0] else ([4] if "." in src else [4, 6])
    out = {}
    for fam in fams:
        anyaddr = "0.0.0.0/0" if fam == 4 else "::/0"
        t = "### tuple ### %s %s %s %s any %s in" % (action, proto, port, anyaddr, src if src != "any" else anyaddr)
        if comment: t += " comment=" + binascii.hexlify(comment.encode()).decode()
        out[fam] = t
    return out
def strip_comment(t): return t.split(" comment=")[0]
cmd = args[0] if args else ""
if cmd == "status":
    print("Status: inactive" if os.environ.get("UFW_INACTIVE") else "Status: active")
    sys.exit(0)
if cmd in ("allow", "deny"):
    for fam, t in sorted(parse(cmd, args[1:]).items()):
        rs = tuples(fam); sfx = " (v6)" if fam == 6 else ""
        if any(strip_comment(r) == strip_comment(t) for r in rs): print("Skipping adding existing rule" + sfx); continue
        save(fam, rs + [t]); print("Rule added" + sfx)
    sys.exit(0)
if cmd == "delete":
    for fam, t in sorted(parse(args[1], args[2:]).items()):
        rs = tuples(fam); sfx = " (v6)" if fam == 6 else ""
        keep = [r for r in rs if strip_comment(r) != strip_comment(t)]
        if len(keep) == len(rs): print("Could not delete non-existent rule" + sfx); continue
        save(fam, keep); print("Rule deleted" + sfx)
    sys.exit(0)
print("ERROR: unknown " + cmd); sys.exit(1)
STUB
printf '#!/bin/bash\n[[ "$1" == -T ]] && printf "port 22\\n"\n' > "${B}/sshd"
printf '#!/bin/bash\nexit 0\n' > "${B}/fail2ban-client"
chmod +x "${B}/"*

SNIP="${N}/snippets/cipi-ssl.conf"
H2="${N}/conf.d/cipi-http2.conf"; H3="${N}/conf.d/cipi-http3.conf"; S="${N}/sites-available"
export FAKE_NGINX="$N" FIREWALL_UFW_DIR="$U" FIREWALL_F2B_ATTEMPTS="${TMP}/f2b/cipi-attempts.local"
export CIPI_LIB="$LIB" CIPI_CONFIG="$CFG" CIPI_LOG="${TMP}/log"
export CIPI_NGINX_SSL_SNIPPET="$SNIP" CIPI_NGINX_HTTP2_CONF="$H2" CIPI_NGINX_HTTP3_CONF="$H3" CIPI_NGINX_SITES="$S"
export _NGINX_QUIC_WAIT=1 _NGINX_PROC="${TMP}/proc"
export ZT_REALIP="${TMP}/realip.conf" ZT_IPS_DIR="${TMP}/ips" NGINX_REALIP_CRON="${TMP}/realip.cron" ZT_CRON="${TMP}/zt.cron"
mkdir -p "${TMP}/proc"
ALT="add_header Alt-Svc 'h3=\":443\"; ma=86400' always;"
RUNC=$(printf 'set -euo pipefail\nRED=""; GREEN=""; YELLOW=""; CYAN=""; DIM=""; NC=""; BOLD=""\nsource "$CIPI_LIB/common.sh"\nsource "$CIPI_LIB/nginx.sh"\nsource "$CIPI_LIB/firewall.sh"\n')
L()  { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\n'"$1" L "${@:2}" 2>&1; }
ng() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\nnginx_command "$@"' ng "$@" 2>&1; }
fw() { PATH="${B}:${PATH}" bash -c "${RUNC}"$'\nfirewall_command "$@"' fw "$@" 2>&1; }
uf() { PATH="${B}:${PATH}" ufw "$@" >/dev/null; }
udp_open() { grep -q '^### tuple ### allow udp 443 0.0.0.0/0 any 0.0.0.0/0 in' "${U}/user.rules" 2>/dev/null; }
reloads() { grep -c '^reload nginx$' "${N}/systemctl.log" 2>/dev/null || true; }
count() { grep -c -- "$2" "$1" || true; }

# A server as Cipi installs it: nginx.org mainline at the floor, 22/80/443 open.
floor=$(L 'nginx_security_floor')
echo "$floor" > "${N}/version"
echo "--with-http_ssl_module --with-http_v2_module --with-http_v3_module --with-http_realip_module" > "${N}/build"
uf allow 22/tcp; uf allow 80/tcp; uf allow 443/tcp
echo '{}' > "${CFG}/apps.json"

# ── the lines of a vhost ─────────────────────────────────────
# A static Node app as _node_nginx_vhost writes it (a www block, locations
# with headers of their own), and a Laravel app with the page cache header.
cat > "${TMP}/node.http" <<'EOF'
server {
    listen 80;
    listen [::]:80;
    server_name www.site.test;
    access_log /var/log/cipi-apps/site/nginx-access.log;
    location / {
        return 301 https://site.test$request_uri;
    }
}

server {
    listen 80;
    listen [::]:80;
    server_name site.test;
    root /home/site/current/dist;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
    client_max_body_size 16M;
    location / {
        try_files $uri $uri/ /index.html;
    }
    location ~* \.html$ {
        add_header X-Frame-Options "SAMEORIGIN" always;
        add_header X-Content-Type-Options "nosniff" always;
        add_header Referrer-Policy "strict-origin-when-cross-origin" always;
        add_header Cache-Control "no-cache" always;
        try_files $uri =404;
    }
    location ~* ^/(assets|_astro)/ {
        add_header X-Frame-Options "SAMEORIGIN" always;
        add_header X-Content-Type-Options "nosniff" always;
        add_header Referrer-Policy "strict-origin-when-cross-origin" always;
        add_header Cache-Control "public, max-age=31536000, immutable" always;
        access_log off;
    }
    location ~ /\.(?!well-known) { deny all; }
}
EOF
cat > "${TMP}/php.http" <<'EOF'
server {
    listen 80;
    listen [::]:80;
    server_name shop.test *.shop.test;
    root /home/shop/current/public;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
    add_header X-Cache-Status $upstream_cache_status always;
    location / {
        try_files $uri $uri/ /index.php?$query_string;
    }
    location ~ \.php$ {
        fastcgi_pass unix:/run/php/shop.sock;
    }
}
EOF
tls() { cp "$1" "$2"; L 'nginx_vhost_apply_tls "$@"' "$2" /c/fullchain.pem /c/privkey.pem "${3:-redirect}" >/dev/null; }

tls "${TMP}/node.http" "${TMP}/node"; cp "${TMP}/node" "${TMP}/node.tls"
! grep -q 'quic\|Alt-Svc' "${TMP}/node" && [[ "$(count "${TMP}/node" '^    listen 443 ssl;$')" == 2 ]] \
    && pass "HTTP/3 off: a vhost with a certificate is 'listen 443 ssl;' and nothing more" || fail "tls form: $(grep -n 'listen\|Alt' "${TMP}/node")"
L 'nginx_vhost_http3 "$1" on' "${TMP}/node"; rc=$?
[[ $rc -eq 0 && "$(count "${TMP}/node" '^    listen 443 quic;$')" == 2 && "$(count "${TMP}/node" '^    listen \[::\]:443 quic;$')" == 2 ]] \
    && pass "on: 'listen 443 quic;' and its IPv6 twin in every block Cipi put on :443" || fail "quic lines (rc ${rc}): $(grep -n 'listen' "${TMP}/node")"
[[ "$(grep -A2 '^    listen \[::\]:443 ssl;$' "${TMP}/node" | grep -c quic)" == 4 ]] && pass "…right after 'listen [::]:443 ssl;'" || fail "placement"
[[ "$(sed -n '/^# Written by Cipi/,$p' "${TMP}/node" | grep -c 'quic\|Alt-Svc')" == 0 ]] && pass "…the :80 block that redirects to HTTPS is left alone" || fail ":80 block touched"
[[ "$(grep -cxF "    ${ALT}" "${TMP}/node")" == 2 ]] && [[ "$(grep -A1 -F "include ${SNIP};" "${TMP}/node" | grep -c 'Alt-Svc')" == 2 ]] \
    && pass "…Alt-Svc at server level, after the include of the TLS settings (the www block too)" || fail "server-level Alt-Svc: $(grep -n 'Alt-Svc' "${TMP}/node")"
[[ "$(grep -cxF "        ${ALT}" "${TMP}/node")" == 2 ]] \
    && [[ "$(grep -A1 'add_header Cache-Control' "${TMP}/node" | grep -c 'Alt-Svc')" == 2 ]] \
    && pass "…and after the headers of each location that has its own (HTML, build assets)" || fail "location Alt-Svc: $(grep -n 'Alt-Svc' "${TMP}/node")"
cp "${TMP}/node" "${TMP}/node.on"
L 'nginx_vhost_http3 "$1" on' "${TMP}/node"; cmp -s "${TMP}/node" "${TMP}/node.on" && pass "on twice is on once" || fail "not idempotent"
L 'nginx_vhost_http3 "$1" off' "${TMP}/node"; cmp -s "${TMP}/node" "${TMP}/node.tls" && pass "off: the file as it was, byte for byte" || fail "off: $(diff "${TMP}/node" "${TMP}/node.tls" | head -5)"
L 'nginx_vhost_http3 "$1" off' "${TMP}/node"; cmp -s "${TMP}/node" "${TMP}/node.tls" && pass "off twice changes nothing" || fail "off twice"

tls "${TMP}/php.http" "${TMP}/php" plain; cp "${TMP}/php" "${TMP}/php.tls"
L 'nginx_vhost_http3 "$1" on' "${TMP}/php"
[[ "$(count "${TMP}/php" '^    listen 80;$')" == 1 && "$(count "${TMP}/php" '^    listen 443 quic;$')" == 1 && "$(grep -c 'Alt-Svc' "${TMP}/php")" == 1 ]] \
    && pass "a block on :80 and :443 (Cloudflare tunnel, force_https off): the lines once" || fail "plain: $(grep -n 'listen\|Alt' "${TMP}/php")"
grep -q '^    add_header X-Cache-Status \$upstream_cache_status always;$' "${TMP}/php" && pass "…the page cache's header is where it was" || fail "cache header"

cp "${TMP}/php.http" "${TMP}/nocert"; L 'nginx_vhost_http3 "$1" on' "${TMP}/nocert"; rc=$?
[[ $rc -eq 0 ]] && cmp -s "${TMP}/nocert" "${TMP}/php.http" && pass "an app without a certificate: nothing to add" || fail "http-only vhost changed"
printf 'server {\n    listen 443 ssl; # managed by Certbot\n    listen [::]:443 ssl; # managed by Certbot\n    server_name panel.test;\n    include /etc/letsencrypt/options-ssl-nginx.conf;\n    location / {\n        add_header X-A "b";\n    }\n}\n' > "${TMP}/certbot"
cp "${TMP}/certbot" "${TMP}/certbot.was"; L 'nginx_vhost_http3 "$1" on' "${TMP}/certbot"
cmp -s "${TMP}/certbot" "${TMP}/certbot.was" && pass "a vhost certbot wrote (the panel, its API) is left as it is" || fail "certbot vhost changed"
L 'nginx_vhost_http3 "$1" on' "${TMP}/missing" >/dev/null; [[ $? -ne 0 ]] && pass "a file that is not there: 1" || fail "missing file accepted"
L 'nginx_vhost_http3 "$1" maybe' "${TMP}/php" >/dev/null; [[ $? -ne 0 ]] && pass "neither on nor off: 1" || fail "bad mode accepted"

# Written again while HTTP/3 is on: the same lines, from the same function.
: > "$H3"
tls "${TMP}/node.http" "${TMP}/node2"
cmp -s "${TMP}/node2" "${TMP}/node.on" && pass "a vhost written again with HTTP/3 on has the lines (nginx_vhost_apply_tls)" || fail "apply_tls + http3: $(diff "${TMP}/node2" "${TMP}/node.on" | head -5)"
rm -f "$H3"
tls "${TMP}/node.http" "${TMP}/node3"
cmp -s "${TMP}/node3" "${TMP}/node.tls" && pass "…and with HTTP/3 off it does not" || fail "apply_tls without http3"

# ── the apps of this server ──────────────────────────────────
# shop and site have a certificate, blog has none, old is on HTTPS in a vhost
# Cipi did not write that way; the panel's vhosts are not apps.
echo '{"shop":{"domain":"shop.test"},"site":{"domain":"site.test"},"blog":{"domain":"blog.test"},"old":{"domain":"old.test"}}' > "${CFG}/apps.json"
cp "${TMP}/php.tls" "${S}/shop"; cp "${TMP}/node.tls" "${S}/site"; cp "${TMP}/php.http" "${S}/blog"
printf 'server {\n    listen 443 ssl http2;\n    server_name old.test;\n    ssl_certificate /c/old.pem;\n}\n' > "${S}/old"
cp "${TMP}/certbot" "${S}/cipi-gui"
sed -i 's/ http2;/;/' "${S}/old"
snapshot() { ( cd "$N" && find conf.d sites-available -type f | sort | xargs md5sum 2>/dev/null ); }
BEFORE=$(snapshot)

# ── http2 ────────────────────────────────────────────────────
o=$(ng http2 status); [[ $? -eq 0 && "$o" == *"off"* && "$o" == *"cipi nginx http2 on"* ]] && pass "http2 status: off, and how to turn it on" || fail "http2 status: ${o}"
j=$(ng http2 status --json)
[[ "$(jq -c '[.enabled, .available, .reason, .elsewhere, .nginx.security, .nginx.autoupdate]' <<< "$j" 2>/dev/null)" == '[false,true,null,[],"patched",true]' ]] && pass "http2 status --json: off, available, nginx patched and updated every night" || fail "http2 json: ${j}"
o=$(ng http2 on); rc=$?
[[ $rc -eq 0 && "$o" == *"HTTP/2 is on"* ]] && grep -qx 'http2 on;' "$H2" && [[ "$(reloads)" == 1 ]] && pass "http2 on: 'http2 on;' in conf.d, nginx reloaded" || fail "http2 on (rc ${rc}): ${o}"
[[ "$(md5sum < "${S}/shop")" == "$(md5sum < "${TMP}/php.tls")" ]] && pass "…and no vhost is touched" || fail "http2 touched a vhost"
grep -q 'NGINX HTTP/2: on' "${TMP}/log/cipi.log" 2>/dev/null && pass "…logged" || fail "log: $(cat "${TMP}/log/"* 2>/dev/null | tail -2)"
o=$(ng http2 on); [[ $? -eq 0 && "$o" == *"already on"* && "$(reloads)" == 1 ]] && pass "http2 on again: already on, no reload" || fail "http2 on twice: ${o}"
[[ "$(ng http2 status --json | jq -r '.enabled')" == true ]] && pass "http2 status --json: on" || fail "json after on"
o=$(ng http2 off); [[ $? -eq 0 && "$o" == *"HTTP/2 is off"* ]] && [[ ! -e "$H2" && "$(reloads)" == 2 ]] && pass "http2 off: the file is gone, nginx reloaded" || fail "http2 off: ${o}"
o=$(ng http2 off); [[ $? -eq 0 && "$o" == *"already off"* ]] && pass "http2 off again: already off" || fail "http2 off twice: ${o}"

# HTTP/2 already turned on by hand, the way an http-level file does it.
printf 'http2 on;\n' > "${N}/conf.d/http2.conf"
o=$(ng http2 on); rc=$?
[[ $rc -ne 0 && "$o" == *"nginx refused the configuration"* && "$o" == *"directive is duplicate"* && "$o" == *"${N}/conf.d/http2.conf"* ]] && [[ ! -e "$H2" ]] \
    && pass "http2 on over a file of your own that has it: refused with nginx's words, the file named, nothing left behind" || fail "duplicate http2 (rc ${rc}): ${o}"
[[ "$(ng http2 status --json | jq -c '.elsewhere')" == "[\"${N}/conf.d/http2.conf\"]" ]] && pass "…status --json names it under 'elsewhere'" || fail "elsewhere"
o=$(ng security); [[ "$o" == *"HTTP/2 is on in config Cipi did not write"* && "$o" == *"${N}/conf.d/http2.conf"* && "$o" != *"HTTP/2 is off"* ]] && pass "…and cipi nginx security says so" || fail "security foreign: ${o}"
rm -f "${N}/conf.d/http2.conf"

# What cannot do it, and what should not.
echo "1.24.0" > "${N}/version"
o=$(ng http2 on); [[ $? -ne 0 && "$o" == *"has no http2 directive"* && "$o" == *"cipi nginx upgrade"* ]] && [[ ! -e "$H2" ]] && pass "http2 on nginx 1.24: no http2 directive, upgrade named" || fail "old nginx: ${o}"
echo "$floor" > "${N}/version"; echo "--with-http_ssl_module --with-http_v2_module" > "${N}/build"
o=$(ng http3 on); [[ $? -ne 0 && "$o" == *"built without HTTP/3"* ]] && [[ ! -e "$H3" ]] && pass "http3 on an nginx built without it: refused" || fail "no v3 module: ${o}"
[[ "$(ng http3 status --json | jq -c '[.available, (.reason | test("built without HTTP/3"))]')" == '[false,true]' ]] && pass "…status --json: not available, and why" || fail "unavailable json"
echo "--with-http_ssl_module --with-http_v2_module --with-http_v3_module" > "${N}/build"
echo "1.31.8" > "${N}/version"
for p in http2 http3; do
    o=$(ng "$p" on); rc=$?
    [[ $rc -ne 0 && "$o" == *"is below ${floor}"* && "$o" == *"cipi nginx upgrade"* ]] && [[ ! -e "$H2" && ! -e "$H3" ]] || fail "${p} on a vulnerable nginx (rc ${rc}): ${o}"
done && pass "http2 / http3 on an nginx below its security floor: refused, upgrade first"
o=$(SUDO_USER=www-data ng http2 on --force); [[ $? -ne 0 ]] && [[ ! -e "$H2" ]] && pass "…--force from the panel (sudo as www-data) is ignored" || fail "panel force: ${o}"
o=$(ng http2 on --force); [[ $? -eq 0 && "$o" == *"--force noted"* ]] && [[ -e "$H2" ]] && pass "…--force at the shell turns it on, and says what it was told" || fail "shell force: ${o}"
o=$(ng security); [[ "$o" == *"VULNERABLE"* && "$o" == *"HTTP/2 on an nginx that is not at ${floor}"* ]] && pass "cipi nginx security: HTTP/2 on a vulnerable nginx is the red line" || fail "security exposed: ${o}"
ng http2 off >/dev/null
echo "$floor" > "${N}/version"
[[ "$(snapshot)" == "$BEFORE" ]] && pass "after all of the above: /etc/nginx as it started" || fail "leftovers: $(snapshot)"

# ── http3 on ─────────────────────────────────────────────────
r0=$(reloads)
o=$(ng http3 on); rc=$?
[[ $rc -eq 0 && "$o" == *"HTTP/3 is on — 2 app vhost(s)"* ]] && pass "http3 on: two apps with a certificate answer it" || fail "http3 on (rc ${rc}): ${o}"
[[ "$(count "$H3" 'listen 443 quic reuseport default_server;')" == 1 && "$(count "$H3" 'listen \[::\]:443 quic reuseport default_server;')" == 1 ]] && grep -q 'ssl_reject_handshake on;' "$H3" \
    && pass "…the socket's file: reuseport once per address, default server, a connection naming no app refused" || fail "conf: $(cat "$H3" 2>&1)"
cmp -s "${S}/site" "${TMP}/node.on" && [[ "$(count "${S}/shop" '^    listen 443 quic;$')" == 1 ]] && pass "…the lines in the vhost of shop and site" || fail "vhosts not written"
cmp -s "${S}/blog" "${TMP}/php.http" && pass "…blog, without a certificate, untouched" || fail "blog changed"
cmp -s "${S}/cipi-gui" "${TMP}/certbot" && pass "…the panel's vhost untouched (HTTP/3 is for the apps)" || fail "panel vhost changed"
! grep -q quic "${S}/old" && [[ "$o" == *"left without HTTP/3"*"old"* ]] && pass "…a vhost on HTTPS that is not as Cipi writes it: left, and named" || fail "old: ${o}"
udp_open && grep -q '^allow 443/udp comment cipi-http3$' "${U}/calls.log" && pass "…443/udp opened in the firewall, as HTTP/3's rule (cipi-http3)" || fail "ufw: $(cat "${U}/calls.log")"
[[ "$(reloads)" == $((r0 + 1)) ]] && pass "…one reload" || fail "reloads: $(reloads)"
[[ "$o" == *"HTTP/2 is off"*"cipi nginx http2 on"* ]] && pass "…and it says what a visitor without UDP gets while HTTP/2 is off" || fail "no http2 hint: ${o}"
j=$(ng http3 status --json)
[[ "$(jq -c '[.enabled, .available, .https_vhosts, .vhosts, .without, .udp, .held_by, .elsewhere]' <<< "$j" 2>/dev/null)" == '[true,true,3,2,["old"],"open",[],[]]' ]] \
    && pass "http3 status --json: on, 2 of 3 HTTPS vhosts, 443/udp open" || fail "http3 json: ${j}"
o=$(ng http3 status); [[ "$o" == *"on — 2 of 3 app vhost(s)"* && "$o" == *"open in the firewall"* && "$o" == *"old"* ]] && pass "http3 status (text)" || fail "http3 status: ${o}"
ON=$(snapshot)
o=$(ng http3 on); [[ $? -eq 0 && "$o" == *"already on"* ]] && [[ "$(snapshot)" == "$ON" ]] && pass "http3 on again: checked, the same files" || fail "http3 on twice: ${o}"

# A new certificate while it is on: the vhost Cipi writes has the lines.
tls "${TMP}/php.http" "${S}/blog"
[[ "$(count "${S}/blog" '^    listen 443 quic;$')" == 1 ]] && [[ "$(ng http3 status --json | jq -r '.vhosts')" == 3 ]] && pass "an app that gets its certificate later answers HTTP/3 from then on" || fail "blog after ssl"
cp "${TMP}/php.http" "${S}/blog"

# ── the firewall's view ──────────────────────────────────────
s=$(fw status --json)
[[ "$(jq -c '.protocols | [.http2.enabled, .http3.enabled, .http3.udp, .http3.vhosts, .nginx.security]' <<< "$s" 2>/dev/null)" == '[false,true,"open",2,"patched"]' ]] \
    && pass "cipi firewall status --json carries 'protocols'" || fail "protocols: $(jq -c .protocols <<< "$s" 2>&1 | head -c 300)"
r=$(jq -c '.ufw.rules[] | select(.port == "443" and .proto == "udp")' <<< "$s")
[[ "$(jq -r '[.family, .comment, .managed_by, .removable] | join(" ")' <<< "$r")" == "both cipi-http3 http3 false" ]] && pass "…443/udp is HTTP/3's rule: not removable from the panel" || fail "rule: ${r}"
o=$(fw status); [[ "$o" == *"HTTP/3              443/udp open"* ]] && pass "cipi firewall status (text) has the line" || fail "fw text: ${o}"
o=$(fw remove 443 --proto=udp); [[ $? -ne 0 && "$o" == *"HTTP/3's port"*"cipi nginx http3 off"* ]] && udp_open && pass "cipi firewall remove 443 --proto=udp: refused, and it names the command that closes it" || fail "remove 443/udp: ${o}"

# ── the catch-all for TCP is not QUIC's ──────────────────────
mkdir -p "${N}/sites-enabled"
OWNER='eval "$(declare -f nginx_default_server_owner | sed "s#/etc/nginx/#${FAKE_NGINX}/#g")"; nginx_default_server_owner 443 || echo nobody'
[[ "$(L "$OWNER")" == "nobody" ]] && pass "the QUIC default server does not claim :443 over TCP: cipi nginx default-server still writes its own" || fail "default owner: $(L "$OWNER")"
printf 'server {\n    listen 443 ssl default_server;\n    server_name _;\n}\n' > "${N}/sites-enabled/mine"
[[ "$(L "$OWNER")" == "mine" ]] && pass "…a default server over TCP is still found" || fail "tcp owner: $(L "$OWNER")"
rm -rf "${N}/sites-enabled"

# ── refused: everything back ─────────────────────────────────
ng http3 off >/dev/null; [[ "$(snapshot)" == "$BEFORE" ]] && ! udp_open && pass "http3 off: every file as it was before, 443/udp closed" || fail "off: $(diff <(snapshot) <(echo "$BEFORE"))"
o=$(ng http3 off); [[ $? -eq 0 && "$o" == *"already off"* ]] && pass "http3 off again: already off" || fail "off twice: ${o}"

printf 'server {\n    listen 443 quic reuseport;\n    server_name own.test;\n}\n' > "${S}/own"
BEFORE_OWN=$(snapshot)
o=$(ng http3 on); rc=$?
[[ $rc -ne 0 && "$o" == *"already listens for QUIC in configuration Cipi did not write"* && "$o" == *"${S}/own"* ]] && [[ "$(snapshot)" == "$BEFORE_OWN" ]] && ! udp_open \
    && pass "QUIC already configured by hand: refused before anything is written, the file named" || fail "foreign quic (rc ${rc}): ${o}"
[[ "$(ng http3 status --json | jq -c '.elsewhere')" == "[\"${S}/own\"]" ]] && pass "…status --json names it under 'elsewhere'" || fail "elsewhere h3"
rm -f "${S}/own"

echo 'unknown directive "quic_bpf" in /etc/nginx/nginx.conf:9' > "${N}/later"
# nginx accepts what is there now and refuses once the files are written.
cat > "${B}/nginx.real" < "${B}/nginx"
cat > "${B}/nginx" <<'STUB'
#!/bin/bash
if [ "$1" = -t ] && [ -f "$FAKE_NGINX/conf.d/cipi-http3.conf" ] && [ -f "$FAKE_NGINX/later" ]; then
    echo "nginx: [emerg] $(cat "$FAKE_NGINX/later")" >&2
    echo "nginx: configuration file /etc/nginx/nginx.conf test failed" >&2; exit 1
fi
exec "$(dirname "$0")/nginx.real" "$@"
STUB
chmod +x "${B}/nginx" "${B}/nginx.real"
r0=$(reloads)
o=$(ng http3 on); rc=$?
[[ $rc -ne 0 && "$o" == *"nginx refused the configuration — nothing changed"* && "$o" == *'unknown directive "quic_bpf"'* ]] && pass "nginx refuses the new configuration: its reason is shown" || fail "refused (rc ${rc}): ${o}"
[[ "$(snapshot)" == "$BEFORE" && "$(reloads)" == "$r0" ]] && ! udp_open && pass "…every vhost and conf.d as before, no reload, 443/udp not opened" || fail "refused left: $(diff <(snapshot) <(echo "$BEFORE"))"
rm -f "${N}/later"

: > "${N}/port-taken"
o=$(ng http3 on); rc=$?
[[ $rc -ne 0 && "$o" == *"nginx did not open 443/udp — nothing changed"* && "$o" == *"Another program may hold the port"* ]] && pass "another program on 443/udp (found by the reload, not by nginx -t): said so" || fail "port taken (rc ${rc}): ${o}"
[[ "$(snapshot)" == "$BEFORE" ]] && ! udp_open && pass "…and every file is back, 443/udp not opened" || fail "port taken left: $(snapshot)"
rm -f "${N}/port-taken"

: > "${N}/reload-fails"
o=$(ng http3 on); rc=$?
[[ $rc -ne 0 && "$o" == *"systemctl reload nginx failed"* ]] && [[ "$(snapshot)" == "$BEFORE" ]] && ! udp_open && pass "a reload that fails: the files are back" || fail "reload fails (rc ${rc}): ${o}"
rm -f "${N}/reload-fails"

# ── Zero Trust's locks ───────────────────────────────────────
ZRUN=$(printf '%s\nsource "$CIPI_LIB/zt.sh"\nsource "$CIPI_LIB/zt-mesh.sh"\n' "$RUNC")
Z() { PATH="${B}:${PATH}" bash -c "${ZRUN}"$'\n'"$1" Z "${@:2}" 2>&1; }
ng http3 on >/dev/null; udp_open || fail "http3 on before the locks"
Z '_zt_ufw_drop_world_http' >/dev/null
! udp_open && ! grep -q 'allow tcp 443 ' "${U}/user.rules" && pass "cipi zt lock http closes 443/udp with 80/443" || fail "cf lock: $(grep tuple "${U}/user.rules")"
echo '{"enabled":true,"lock_http":true,"lock_http_mode":"cf-ips"}' > "${CFG}/zt.json"
j=$(ng http3 status --json)
[[ "$(jq -c '[.enabled, .udp, .held_by]' <<< "$j")" == '[true,"closed",["cloudflare"]]' ]] && pass "…status --json: on, 443/udp closed, held by cloudflare" || fail "held json: ${j}"
o=$(ng http3 status); [[ "$o" == *"closed — Zero Trust keeps 80/443 (Cloudflare)"* ]] && pass "…status (text) says who keeps it closed" || fail "held text: ${o}"
o=$(ng http3 on); [[ $? -eq 0 && "$o" == *"443/udp stays closed to the world: Zero Trust keeps 80/443 (cloudflare)"* ]] && ! udp_open \
    && pass "http3 on under a lock: nginx is ready, 443/udp stays closed" || fail "on under lock: ${o}"
o=$(fw allow 443 --proto=udp); [[ $? -ne 0 && "$o" == *"Zero Trust keeps 80/443"* ]] && ! udp_open && pass "…and cipi firewall allow 443 --proto=udp does not reopen it" || fail "allow under lock: ${o}"
echo '{"enabled":true,"lock_http":false}' > "${CFG}/zt.json"
Z '_zt_unlock_http_apply' >/dev/null
udp_open && grep -q 'allow tcp 443 ' "${U}/user.rules" && pass "cipi zt unlock http opens 443/udp again with 80/443" || fail "cf unlock: $(grep tuple "${U}/user.rules")"

Z '_mesh_ufw_close_http' >/dev/null
! udp_open && pass "the mesh's lock (cipi zt tailscale|netbird lock http) closes it too" || fail "mesh lock"
echo '{"enabled":true,"provider":"tailscale","lock_http":true}' > "${CFG}/zt-mesh.json"
[[ "$(ng http3 status --json | jq -c '.held_by')" == '["tailscale"]' ]] && pass "…held by tailscale" || fail "mesh held"
echo '{"enabled":true,"provider":"tailscale","lock_http":false}' > "${CFG}/zt-mesh.json"
Z '_mesh_ufw_open_http' >/dev/null
udp_open && pass "…and its unlock opens it again" || fail "mesh unlock"

ng http3 off >/dev/null
Z '_zt_ufw_drop_world_http; _zt_unlock_http_apply' >/dev/null
! udp_open && grep -q 'allow tcp 443 ' "${U}/user.rules" && pass "HTTP/3 off: an unlock opens 80/443 and leaves 443/udp alone" || fail "unlock with http3 off"
Z '_mesh_ufw_close_http; _mesh_ufw_open_http' >/dev/null
! udp_open && pass "…the mesh's unlock too" || fail "mesh unlock with http3 off"
[[ "$(snapshot)" == "$BEFORE" ]] && pass "after the locks: /etc/nginx as it started" || fail "leftovers after locks"

# UFW not active: said, not hidden.
ng http3 on >/dev/null
[[ "$(UFW_INACTIVE=1 ng http3 status --json | jq -r '.udp')" == "no-firewall" ]] && pass "UFW not active: 443/udp is 'no-firewall' — nothing here filters it" || fail "no-firewall"

# ── cipi nginx security ──────────────────────────────────────
ng http2 on >/dev/null
o=$(ng security)
[[ "$o" == *"patched"* && "$o" == *"HTTP/2 is on (cipi nginx http2)"* && "$o" == *"HTTP/3 is on (cipi nginx http3)"* && "$o" != *"that is not at"* ]] \
    && pass "cipi nginx security: both on, a patched nginx — said, no red line" || fail "security on: ${o}"
o=$(ng http3 status); [[ "$o" == *"on — what a visitor without UDP gets"* ]] && pass "http3 status: with HTTP/2 on, what a visitor without UDP gets" || fail "h3 status with h2: ${o}"
o=$(ng http2 off); [[ "$o" == *"HTTP/3 stays on"* ]] && pass "http2 off while HTTP/3 is on: said" || fail "h2 off note: ${o}"
ng http3 off >/dev/null
o=$(ng security)
[[ "$o" == *"HTTP/2 is off"* && "$o" == *"HTTP/3 is off"* ]] && pass "cipi nginx security: both off, as Cipi installs it" || fail "security off: ${o}"
[[ "$(snapshot)" == "$BEFORE" ]] && pass "the end: /etc/nginx as it started" || fail "leftovers at the end"

# ── nginx nobody updates at night ────────────────────────────
echo '{"nginx":false}' > "${CFG}/autoupdate.json"
o=$(ng http2 on); [[ $? -eq 0 && "$o" == *"its nightly update is off: cipi autoupdate on nginx"* ]] && pass "http2 on with nginx's nightly update off: said, with the command that turns it on" || fail "nightly off: ${o}"
[[ "$(ng http2 status --json | jq -r '.nginx.autoupdate')" == false ]] && pass "…status --json: nginx.autoupdate false" || fail "autoupdate json"
o=$(ng security); [[ "$o" == *"HTTP/2 on, and nginx's nightly update is off"* ]] && pass "…and cipi nginx security has the line" || fail "security nightly: ${o}"
ng http2 off >/dev/null; rm -f "${CFG}/autoupdate.json"
o=$(ng security); [[ "$o" != *"nightly update is off"* ]] && pass "both off: the nightly update is nobody's worry here" || fail "security nightly off: ${o}"

# ── usage, sudoers, help, completion ─────────────────────────
o=$(ng http3 sideways); [[ $? -ne 0 && "$o" == *"cipi nginx http3 on|off|status"* ]] && pass "an unknown action: the usage" || fail "usage: ${o}"
o=$(ng nonsense); [[ $? -ne 0 && "$o" == *"http2 on|off|status"* && "$o" == *"http3 on|off|status"* ]] && pass "cipi nginx: the usage names both" || fail "nginx usage: ${o}"
SUD="${LIB}/cipi-api-sudoers.sh"
for c in 'nginx http2 status --json' 'nginx http2 on' 'nginx http2 off' 'nginx http3 status --json' 'nginx http3 on' 'nginx http3 off'; do
    grep -qF "/usr/local/bin/cipi ${c}, \\" "$SUD" || fail "sudoers: ${c}"
done && pass "the panel's sudoers: on, off and the state of each, spelled out"
! grep -E 'cipi nginx http[23] (on|off) ?\*|cipi nginx http[23] \*' "$SUD" >/dev/null && pass "…nothing after them (no --force from the panel)" || fail "sudoers wildcard"
grep -q '_help_cmd "cipi nginx http2 on"' "${ROOT}/cipi" && grep -q '_help_cmd "cipi nginx http3 on"' "${ROOT}/cipi" && grep -q '_help_cmd "cipi nginx http2|http3 status"' "${ROOT}/cipi" \
    && pass "cipi help nginx lists them" || fail "help"
grep -q 'sub="show edit set reset http2 http3 real-ip default-server upgrade security"' "${LIB}/completion.sh" && grep -q 'http2|http3)    sub="on off status"' "${LIB}/completion.sh" && pass "completion: http2, http3 and their actions" || fail "completion"

# ── setup.sh installs neither ────────────────────────────────
! grep -qE 'cipi-http[23]\.conf|listen[^;]*quic|^[[:space:]]*http2 on' "${ROOT}/setup.sh" && pass "setup.sh installs neither: a new server is HTTP/1.1 over TLS" || fail "setup.sh turns one on"

echo "=== ${PASS} passed, ${FAIL} failed ==="
[[ $FAIL -eq 0 ]]
