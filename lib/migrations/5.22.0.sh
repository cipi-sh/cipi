#!/bin/bash
#############################################
# Cipi Migration 5.22.0
#
#  The backups that did not run. From 5.19.1 to 5.21.0 `cipi backup run`
#  stopped at its first step on a server that had a backup profile: the
#  scheduled runs, and the ones started by hand or from the panel (#577).
#  lib/backup.sh is fixed by this release — but a server that comes from one
#  of those versions is behind with its backups, and the schedule alone would
#  take the next one at the profile's next slot: the following night for a
#  nightly profile, the following week for a weekly one.
#
#  So each profile that is behind is run now, in the background, one after
#  the other: the update does not wait for them. A profile is behind when it
#  is enabled and scheduled, and its last run — ended well or not — is older
#  than its own interval. Their output is in backup.log, like that of the
#  scheduled runs; `cipi backup status` says when they are done.
#
#  Nothing is run on a server that comes from another version (its backups
#  ran), where backups are not set up, for a profile that is disabled, that
#  is running, or whose turn has not come yet. And nothing here stops the
#  update: what cannot be read or started is said, and left to the schedule.
#############################################
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"
# The library's messages are colored by the cipi binary; here they are plain.
RED="${RED:-}"; GREEN="${GREEN:-}"; YELLOW="${YELLOW:-}"; CYAN="${CYAN:-}"; DIM="${DIM:-}"; NC="${NC:-}"; BOLD="${BOLD:-}"

echo "Migration 5.22.0 — the backups that did not run from 5.19.1 to 5.21.0..."

# <a> is <b> or later.
_m_ver_ge() { [[ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" == "$2" ]]; }

# The version this server comes from: /etc/cipi/version is written after the
# migrations.
from=""
if [[ -r "${CIPI_CONFIG}/version" ]]; then from=$(tr -d '[:space:]' < "${CIPI_CONFIG}/version" 2>/dev/null || true); fi
if ! [[ "$from" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || ! _m_ver_ge "$from" 5.19.1 || _m_ver_ge "$from" 5.22.0; then
    echo "  backups: this server does not come from 5.19.1 – 5.21.0 — none was missed"
    echo "Migration 5.22.0 complete"
    exit 0
fi
if [[ ! -f "${CIPI_CONFIG}/backup.json" ]]; then
    echo "  backups: not set up on this server"
    echo "Migration 5.22.0 complete"
    exit 0
fi
if [[ ! -f "${CIPI_LIB}/backup.sh" ]]; then
    echo "  WARNING: ${CIPI_LIB}/backup.sh is not there — nothing started (cipi backup status)"
    echo "Migration 5.22.0 complete"
    exit 0
fi

# shellcheck source=/dev/null
source "${CIPI_LIB}/common.sh"
# shellcheck source=/dev/null
source "${CIPI_LIB}/backup.sh"

# The profiles that are behind, one per line. Called where a failure is
# checked, so `set -e` is off inside: every value is checked before it is used.
_m_behind() {
    local now state running p interval last created ref
    now=$(date +%s)
    state=$(_bk_state 2>/dev/null) || state='{}'
    running=$(_bk_running 2>/dev/null) || running=""
    # A run of every profile is going: it takes them all.
    if grep -qxF '*' <<< "$running"; then return 0; fi
    while IFS= read -r p; do
        [[ -n "$p" ]] || continue
        _bk_valid_profile_name "$p" || continue
        [[ "$(_bk_profile_get "$p" enabled 2>/dev/null)" == "false" ]] && continue
        # Scheduled: the same test the crontab is written with.
        _bk_valid_cron "$(_bk_profile_get "$p" cron 2>/dev/null)" || continue
        if grep -qxF "$p" <<< "$running"; then continue; fi
        interval=$(_bk_profile_get "$p" interval_seconds 2>/dev/null)
        [[ "$interval" =~ ^[0-9]+$ && "$interval" -gt 0 ]] || interval=86400
        # The last run, however it ended: a profile that ran and failed for a
        # reason of its own (a bucket that refuses) had its turn.
        last=$(jq -r --arg p "$p" '.[$p] | (.last_epoch // .last_success_epoch // 0)' <<< "$state" 2>/dev/null)
        [[ "$last" =~ ^[0-9]+$ ]] || last=0
        # A profile made less than one interval ago has not had a turn yet.
        created=$(_bk_profile_get "$p" created_at 2>/dev/null)
        [[ "$created" =~ ^[0-9]+$ ]] || created=0
        ref="$last"
        if (( created > ref )); then ref="$created"; fi
        if (( now - ref > interval )); then echo "$p"; fi
    done < <(_bk_profile_names 2>/dev/null)
    return 0
}

# One process for all of them, so that two dumps do not load the server at
# the same time. A unit of its own under systemd — the update may have been
# started by the panel's queue worker, which takes its children with it — or a
# session of its own: what `cipi backup run --detach` does for one run.
_m_start() {   # <profile>...
    local log="${CIPI_LOG}/backup.log" bin="${CIPI_BIN:-/usr/local/bin/cipi}"
    # shellcheck disable=SC2016
    local runner='log="$1"; bin="$2"; shift 2; for p in "$@"; do "$bin" backup run --profile="$p" >> "$log" 2>&1 || true; done'
    [[ -x "$bin" ]] || return 1
    mkdir -p "${CIPI_LOG}" 2>/dev/null || true
    if [[ -d /run/systemd/system ]] && command -v systemd-run >/dev/null 2>&1; then
        if systemd-run --quiet --collect --no-block \
            --unit="cipi-backup-catchup-$(date +%s)-$$" \
            --description="Cipi backups that did not run from 5.19.1 to 5.21.0" \
            --setenv=HOME=/root \
            /bin/bash -c "$runner" cipi-backup-catchup "$log" "$bin" "$@" 2>/dev/null; then
            return 0
        fi
    fi
    command -v setsid >/dev/null 2>&1 || return 1
    setsid nohup /bin/bash -c "$runner" cipi-backup-catchup "$log" "$bin" "$@" > /dev/null 2>&1 < /dev/null &
    disown 2>/dev/null || true
    return 0
}

behind=()
if list=$(_m_behind); then
    while IFS= read -r p; do
        if [[ -n "$p" ]]; then behind+=("$p"); fi
    done <<< "$list"
else
    echo "  WARNING: the backup profiles could not be read — nothing started (cipi backup status)"
fi

if (( ${#behind[@]} == 0 )); then
    echo "  backups: no profile is behind — the schedule goes on as it is"
elif _m_start "${behind[@]}"; then
    echo "  backups: ${#behind[@]} profile(s) did not run while this server was on v${from} — running now, in the background: ${behind[*]}"
    echo "           follow them: tail -f ${CIPI_LOG}/backup.log  ·  when they are done: cipi backup status"
    log_action "MIGRATION 5.22.0: backups behind since v${from}, started in the background: ${behind[*]}" 2>/dev/null || true
else
    echo "  WARNING: ${#behind[@]} profile(s) are behind and could not be started here: ${behind[*]}"
    echo "           they run at their next scheduled time — or now: cipi backup run"
fi

echo "Migration 5.22.0 complete"
exit 0
