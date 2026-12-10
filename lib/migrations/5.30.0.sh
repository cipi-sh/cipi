#!/bin/bash
#############################################
# Cipi Migration 5.30.0
#
#  Who changed what, whatever the channel (cipi audit):
#
#  1. From now on every change made through cipi — `sudo cipi …` in an SSH
#     session, the panel and the API, cron, systemd timers — is a record of
#     /var/log/cipi/actions.jsonl (root, 600, hash-chained): the user PAM
#     logged in, the SSH key and address of the session, the origin, the
#     command without its secrets, the app. Nothing to install: lib/ is new.
#     This migration writes its first record.
#  2. rsyslog copies those records (cipi-cli) into /var/log/cipi/audit.log
#     too, next to the panel's and the deploys': the rule
#     /etc/rsyslog.d/30-cipi-audit.conf is rewritten and rsyslog restarted —
#     only if it changed. A rule rsyslog refuses is taken out again.
#  3. The panel API may read the ledger (sudoers: `cipi audit`, read-only):
#     rewritten by self-update as every release does.
#
# No app restarts, nothing is deployed; no log is deleted or shortened.
#############################################
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"

echo "Migration 5.30.0 — every change made through cipi, from SSH, the panel or cron, in one ledger..."

# shellcheck source=/dev/null
source "${CIPI_LIB}/common.sh"
# shellcheck source=/dev/null
source "${CIPI_LIB}/log-audit.sh"

# ── 2 ────────────────────────────────────────────────────────
rs=$(cipi_audit_rsyslog_write 2>/dev/null) || rs="${rs:-failed}"
case "$rs" in
    changed)
        if systemctl restart rsyslog 2>/dev/null; then
            echo "  rsyslog: changes made through cipi copied to ${CIPI_LOG}/audit.log too (cipi-cli)"
        else
            echo "  WARNING: rsyslog did not restart: systemctl status rsyslog"
        fi ;;
    "")       ;;
    rejected) echo "  WARNING: rsyslog refused /etc/rsyslog.d/30-cipi-audit.conf — taken out again; the ledger and syslog still have every record" ;;
    *)        echo "  rsyslog: not installed here — the ledger and syslog still have every record" ;;
esac

# ── 1 ────────────────────────────────────────────────────────
touch "${CIPI_LOG}/actions.jsonl" 2>/dev/null || true
chown root:root "${CIPI_LOG}/actions.jsonl" 2>/dev/null || true
chmod 600 "${CIPI_LOG}/actions.jsonl" 2>/dev/null || true
CIPI_AUDIT_SCRIPT="cipi self-update (migration 5.30.0)" log_action "AUDIT LEDGER STARTED: every change made through cipi is recorded here"
echo "  ledger: ${CIPI_LOG}/actions.jsonl — read it with: cipi audit"

echo "Migration 5.30.0 complete"
