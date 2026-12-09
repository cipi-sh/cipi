#!/bin/bash
#############################################
# Cipi — Log seal (root, daily: /etc/cron.d/cipi-log-seal)
#
# A rotated log is compressed once and never written again. Each one that is
# not sealed yet gets a record in /var/log/cipi/log-seal.jsonl — its SHA-256,
# its size, its modification time and the log it was rotated from — and each
# record carries the SHA-256 of the line before it, as the deploy ledger
# does: a record changed or taken out breaks the chain. The head of the
# chain goes to syslog (cipi-log-seal) at every run, so a copy forwarded off
# the server pins everything sealed until then.
#
# `cipi compliance seal verify` hashes the files again: a sealed file that
# changed, or went before its log's retention says it should, is reported.
#
# What is sealed — the logs that say who did what on this server:
#   /var/log/auth.log            SSH logins, sudo — the access log of the
#                                system administrators (Garante, 27/11/2008)
#   /var/log/cipi/*.log          Cipi's own record: its actions, events, the
#                                audit trail of the panel API and of deploys
#   /var/log/fail2ban.log, /var/log/ufw.log
#   /var/log/cipi-apps/*/deploy.log
# Files are matched by content, not by name: logrotate renames .2.gz to
# .3.gz every day.
#
# Usage: cipi-log-seal [--quiet]
#############################################
set -uo pipefail
umask 077
export LC_ALL=C

[[ "$(id -u)" -eq 0 ]] || { echo "cipi-log-seal: must run as root" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "cipi-log-seal: jq is required" >&2; exit 2; }
QUIET=false; [[ "${1:-}" == "--quiet" ]] && QUIET=true

VAR_LOG="${CIPI_VAR_LOG:-/var/log}"
LOG_DIR="${CIPI_LOG:-${VAR_LOG}/cipi}"
LEDGER="${CIPI_LOG_SEAL_LEDGER:-${LOG_DIR}/log-seal.jsonl}"
mkdir -p "$LOG_DIR" 2>/dev/null || true

# The rotated, compressed files of the logs above (numbered by logrotate, or
# dated with dateext).
seal_candidates() {
    local f
    shopt -s nullglob
    for f in "${VAR_LOG}"/auth.log[.-]*.gz "${LOG_DIR}"/*.log[.-]*.gz \
             "${VAR_LOG}"/fail2ban.log[.-]*.gz "${VAR_LOG}"/ufw.log[.-]*.gz \
             "${VAR_LOG}"/cipi-apps/*/deploy.log[.-]*.gz; do
        # A regular file, not a link to one somewhere else.
        [[ -f "$f" && ! -L "$f" ]] && printf '%s\n' "$f"
    done
    shopt -u nullglob
}

# /var/log/auth.log.3.gz → /var/log/auth.log; auth.log-20261209.gz → auth.log
seal_log_of() {
    local f="$1"
    f="${f%.gz}"
    if [[ "$f" =~ ^(.*\.log)\.[0-9]+$ ]]; then printf '%s' "${BASH_REMATCH[1]}"
    elif [[ "$f" =~ ^(.*\.log)-[0-9]{8,10}$ ]]; then printf '%s' "${BASH_REMATCH[1]}"
    else printf '%s' "$f"; fi
}

exec 9>>"$LEDGER" || { echo "cipi-log-seal: cannot open ${LEDGER}" >&2; exit 1; }
flock -w 30 9 || { echo "cipi-log-seal: ledger is locked" >&2; exit 1; }
chown root:root "$LEDGER" 2>/dev/null || true
chmod 600 "$LEDGER" 2>/dev/null || true

declare -A sealed=()
while IFS= read -r h; do
    [[ -n "$h" ]] && sealed["$h"]=1
done < <(jq -r '.sha256 // empty' "$LEDGER" 2>/dev/null)

last=$(tail -n 1 "$LEDGER" 2>/dev/null || true)
prev="" seq=0
if [[ -n "$last" ]]; then
    prev=$(printf '%s' "$last" | sha256sum | awk '{print $1}')
    seq=$(jq -r '.seq // 0' <<< "$last" 2>/dev/null || echo 0)
    [[ "$seq" =~ ^[0-9]+$ ]] || seq=0
fi
host=$(hostname 2>/dev/null || echo unknown)
n=0
while IFS= read -r f; do
    sum=$(sha256sum -- "$f" 2>/dev/null | awk '{print $1}') || continue
    [[ "$sum" =~ ^[0-9a-f]{64}$ ]] || continue
    [[ -n "${sealed[$sum]:-}" ]] && continue
    seq=$((seq + 1))
    line=$(jq -nc \
        --argjson seq "$seq" --arg ts "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" --arg host "$host" \
        --arg log "$(seal_log_of "$f")" --arg file "$f" --arg sha "$sum" \
        --argjson bytes "$(stat -c %s -- "$f" 2>/dev/null || echo 0)" \
        --argjson mtime "$(stat -c %Y -- "$f" 2>/dev/null || echo 0)" \
        --arg prev "$prev" \
        '{seq: $seq, ts: $ts, host: $host, log: $log, file: $file, sha256: $sha, bytes: $bytes, mtime: $mtime, prev: $prev}') || continue
    printf '%s\n' "$line" >&9
    prev=$(printf '%s' "$line" | sha256sum | awk '{print $1}')
    sealed["$sum"]=1
    n=$((n + 1))
done < <(seal_candidates)

# The head of the chain, off the server when syslog is forwarded.
head_line=$(jq -nc --arg host "$host" --argjson sealed "$n" --argjson seq "$seq" --arg head "$prev" \
    '{event: "seal", host: $host, sealed: $sealed, seq: $seq, head: $head}')
logger -t cipi-log-seal -p authpriv.info -- "$head_line" 2>/dev/null || true
[[ "$QUIET" == true ]] || echo "cipi-log-seal: ${n} file(s) sealed, ${seq} record(s), head ${prev:-none}"
exit 0
