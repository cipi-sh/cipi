#!/bin/bash
#############################################
# Cipi Migration 5.29.0
#
#  The audit trail, kept and sealed (cipi compliance — NIS2, GDPR, the
#  Garante's rules on system administrators):
#
#  1. /var/log/cipi — Cipi's actions, its events, the audit trail — gets a
#     logrotate rule of its own, cipi-admin-logs, kept like the security logs
#     (365 days, `cipi compliance retention set --admin=`). Its line leaves
#     cipi-app-logs, where it was kept with the workers' logs. A cipi-app-logs
#     whose line is not the one Cipi wrote is left alone, and said.
#  2. rsyslog copies the records of the panel API (cipi-api), of every deploy
#     (cipi-deploy) and of the seal (cipi-log-seal) into
#     /var/log/cipi/audit.log: root's, where the API's own user cannot write
#     (/etc/rsyslog.d/30-cipi-audit.conf). A rule rsyslog refuses is taken
#     out again; nothing else of rsyslog's is touched. rsyslog restarts.
#  3. /usr/local/bin/cipi-log-seal and /etc/cron.d/cipi-log-seal: every
#     night the rotated logs — auth.log, /var/log/cipi, fail2ban, ufw, each
#     app's deploy.log — are sealed in a hash chain (log-seal.jsonl). Run once
#     now, so what is on disk today is sealed.
#
# No app restarts, nothing is deployed; no log is deleted or shortened.
#############################################
set -euo pipefail

export CIPI_LIB="${CIPI_LIB:-/opt/cipi/lib}"
export CIPI_CONFIG="${CIPI_CONFIG:-/etc/cipi}"
export CIPI_LOG="${CIPI_LOG:-/var/log/cipi}"

echo "Migration 5.29.0 — the audit trail: /var/log/cipi kept like the security logs, a root copy of the panel's records, the rotated logs sealed..."

# shellcheck source=/dev/null
source "${CIPI_LIB}/common.sh"
# shellcheck source=/dev/null
source "${CIPI_LIB}/log-audit.sh"

# ── 3 (first: the seal is what the others are about) ─────────
if [[ -f "${CIPI_LIB}/cipi-log-seal.sh" ]]; then
    if cp "${CIPI_LIB}/cipi-log-seal.sh" /usr/local/bin/cipi-log-seal 2>/dev/null; then
        chown root:root /usr/local/bin/cipi-log-seal 2>/dev/null || true
        chmod 700 /usr/local/bin/cipi-log-seal 2>/dev/null || true
    else
        echo "  WARNING: could not write /usr/local/bin/cipi-log-seal"
    fi
fi
cipi_log_seal_cron_write && echo "  cron: the rotated logs sealed every night at 02:17 (/etc/cron.d/cipi-log-seal)" \
    || echo "  WARNING: /etc/cron.d/cipi-log-seal not written"

# ── 1 ────────────────────────────────────────────────────────
keep=$(log_retention_days admin 2>/dev/null || echo 365)
case "$(cipi_admin_logs_rule_write "$keep" 2>/dev/null || echo failed)" in
    written) echo "  logrotate: /var/log/cipi kept ${keep} days, on its own (cipi-admin-logs)" ;;
    kept)    ;;
    edited)  echo "  WARNING: /etc/logrotate.d/cipi-app-logs names /var/log/cipi in a way Cipi did not write — left as it is; /var/log/cipi follows it" ;;
    *)       echo "  WARNING: /etc/logrotate.d/cipi-admin-logs not written" ;;
esac
if declare -f logrotate_cipi_check >/dev/null 2>&1; then
    if ! lr_err=$(logrotate_cipi_check); then
        echo "  WARNING: logrotate does not accept a Cipi rule:"
        printf '    %s\n' "$lr_err"
    fi
fi

# ── 2 ────────────────────────────────────────────────────────
rc=0; out=$(cipi_audit_rsyslog_write 2>/dev/null) || rc=$?
case "$out" in
    changed)
        if systemctl restart rsyslog 2>/dev/null; then
            echo "  rsyslog: the panel's and the deploys' records also in ${CIPI_LOG}/audit.log"
        else
            echo "  WARNING: rsyslog did not restart — the copy starts at its next start"
        fi ;;
    rejected) echo "  WARNING: rsyslog refused the rule of the audit trail — not installed (rsyslogd -N1)" ;;
    *) (( rc == 1 )) && [[ ! -d /etc/rsyslog.d ]] && echo "  rsyslog is not installed: no root copy of the audit trail (the panel API keeps its own)" ;;
esac

# ── the first seal ───────────────────────────────────────────
if [[ -x /usr/local/bin/cipi-log-seal ]]; then
    seal_out=$(/usr/local/bin/cipi-log-seal 2>&1 || true)
    [[ -n "$seal_out" ]] && echo "  ${seal_out#cipi-log-seal: }"
fi

echo "Migration 5.29.0 complete"
