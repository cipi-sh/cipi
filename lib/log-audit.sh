#!/bin/bash
#############################################
# Cipi — Where the audit trail is kept (setup.sh, migration 5.29.0)
#
# Self-contained: setup.sh and the migration source it before common.sh is
# there to lean on.
#
#   cipi_audit_rsyslog_write   /etc/rsyslog.d/30-cipi-audit.conf: a copy of
#                              the panel API's records (cipi-api), of every
#                              deploy (cipi-deploy), of every change made
#                              through cipi (cipi-cli, 5.30.0) and of the seal
#                              (cipi-log-seal) in /var/log/cipi/audit.log —
#                              root's, where the API's user cannot write
#   cipi_admin_logs_rule_write /etc/logrotate.d/cipi-admin-logs: /var/log/cipi
#                              rotated on its own, kept like the security logs
#                              (it was in cipi-app-logs, with the workers')
#   cipi_log_seal_cron_write   /etc/cron.d/cipi-log-seal: the rotated logs
#                              sealed every night, after logrotate
#############################################

# Prints "changed" when it wrote the rule (rsyslog has to be restarted),
# nothing when it was there already. rc 1: no rsyslog on this server.
cipi_audit_rsyslog_write() {
    local d="${CIPI_RSYSLOG_D:-/etc/rsyslog.d}" log_dir="${CIPI_LOG:-/var/log/cipi}" f tmp owner=root grp=root
    [[ -d "$d" ]] || return 1
    f="${d}/30-cipi-audit.conf"
    # Ubuntu's rsyslog writes as syslog:adm (it drops root after it starts):
    # the file is there before it, as auth.log is.
    id syslog &>/dev/null && owner=syslog
    getent group adm >/dev/null 2>&1 && grp=adm
    install -d -m 755 "$log_dir" 2>/dev/null || true
    if [[ ! -e "${log_dir}/audit.log" ]]; then
        install -m 640 -o "$owner" -g "$grp" /dev/null "${log_dir}/audit.log" 2>/dev/null \
            || { : > "${log_dir}/audit.log"; chmod 640 "${log_dir}/audit.log"; }
    fi
    tmp=$(mktemp) || return 1
    cat > "$tmp" <<EOF
# Cipi — the audit trail (cipi compliance). A copy, root's, of what the panel
# API recorded (cipi-api), of every deploy (cipi-deploy), of every change made
# through cipi — over SSH, by the panel, by cron (cipi-cli, \`cipi audit\`) —
# and of the log seal (cipi-log-seal). They still go where they always went
# (auth.log, syslog); this one is in ${log_dir}/audit.log, which the API's
# user cannot write — kept by \`cipi compliance retention\` (admin), sealed
# every night.
if (\$programname == "cipi-api" or \$programname == "cipi-deploy" or \$programname == "cipi-cli" or \$programname == "cipi-log-seal") then {
    action(type="omfile" file="${log_dir}/audit.log")
}
EOF
    if [[ -f "$f" ]] && cmp -s "$tmp" "$f"; then
        rm -f "$tmp"; return 0
    fi
    install -m 644 -o root -g root "$tmp" "$f" 2>/dev/null || { cp "$tmp" "$f" && chmod 644 "$f"; }
    rm -f "$tmp"
    # A rule rsyslog does not accept is taken out again: a broken rsyslog
    # loses auth.log too.
    if command -v rsyslogd >/dev/null 2>&1 && ! rsyslogd -N1 >/dev/null 2>&1; then
        rm -f "$f"
        echo "rejected"
        return 1
    fi
    echo "changed"
}

# /var/log/cipi/*.log out of cipi-app-logs, into a rule of its own. Prints
# what it did: "written", "kept" (as it was), "edited" (cipi-app-logs has
# the line in a shape Cipi did not write: nothing changed, said).
cipi_admin_logs_rule_write() {
    local days="${1:-365}" d="${CIPI_LOGROTATE_D:-/etc/logrotate.d}" log_dir="${CIPI_LOG:-/var/log/cipi}"
    local apps_rule="${d}/cipi-app-logs" f="${d}/cipi-admin-logs" tmp
    [[ -d "$d" ]] || return 1
    if [[ -f "$apps_rule" ]] && grep -qE "^[[:space:]]*${log_dir//\//\\/}/\*\.log([[:space:]]|\{|$)" "$apps_rule"; then
        # Cipi's line is a line of its own; anything else is someone's edit.
        if grep -qxE "[[:space:]]*${log_dir//\//\\/}/\*\.log[[:space:]]*" "$apps_rule"; then
            sed -i -E "\#^[[:space:]]*${log_dir}/\*\.log[[:space:]]*\$#d" "$apps_rule"
        else
            echo "edited"
            return 0
        fi
    fi
    tmp=$(mktemp) || return 1
    cat > "$tmp" <<EOF
# cipi-admin-logs — managed by Cipi. Its own record, kept like the security
# logs: what it did (cipi.log), its events, the audit trail of the panel and
# of the deploys (audit.log). cipi compliance retention set --admin=<days>
${log_dir}/*.log {
    su root adm
    daily
    missingok
    rotate ${days}
    compress
    delaycompress
    notifempty
    copytruncate
}
EOF
    if [[ -f "$f" ]] && cmp -s "$tmp" "$f"; then
        rm -f "$tmp"; echo "kept"; return 0
    fi
    install -m 644 -o root -g root "$tmp" "$f" 2>/dev/null || { cp "$tmp" "$f" && chmod 644 "$f"; }
    rm -f "$tmp"
    echo "written"
}

cipi_log_seal_cron_write() {
    local f="${CIPI_CRON_D:-/etc/cron.d}/cipi-log-seal" tmp
    tmp=$(mktemp) || return 1
    cat > "$tmp" <<'EOF'
# Cipi — the rotated logs sealed in a hash chain (cipi compliance seal), every
# night after logrotate: /var/log/cipi/log-seal.jsonl
17 2 * * * root /usr/local/bin/cipi-log-seal --quiet >/dev/null 2>&1
EOF
    if [[ -f "$f" ]] && cmp -s "$tmp" "$f"; then rm -f "$tmp"; return 0; fi
    install -m 644 -o root -g root "$tmp" "$f" 2>/dev/null || { cp "$tmp" "$f" && chmod 644 "$f"; }
    rm -f "$tmp"
}
