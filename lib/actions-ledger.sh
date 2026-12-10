#!/bin/bash
#############################################
# Cipi — the ledger of what was changed through cipi (5.30.0)
#
# Every log_action — what Cipi has always written to /var/log/cipi/cipi.log
# when a command changes something — is also a record in
# /var/log/cipi/actions.jsonl (root-only), whoever ran the command and
# however: `sudo cipi …` in an SSH session, the panel and the API (www-data),
# cron and systemd timers, a console.
#
# What the record says about *who* is read by root from /proc, never taken
# from the caller: the audit login uid PAM set at login (the person behind
# sudo, even after `sudo -i`), SUDO_USER, the SSH client address of the
# session (SSH_CONNECTION in the environment of a process of the session) and
# the nearest recognizable process above us (sshd, cron, php-fpm…).
#
# What the command was is kept without its secrets: the command and its
# subcommand, the app, domains, addresses, numbers and short words; a value
# after = is shown only for flags that never carry a secret (--php=, --days=…);
# anything else — a token, a password, KEY=VALUE — is "…".
#
# Each line carries the SHA-256 of the line before it (`cipi audit verify`,
# `cipi compliance admin_audit`) and goes to syslog as cipi-cli (authpriv), so
# rsyslog copies it to /var/log/cipi/audit.log and log forwarding off the
# server. Writing a record never stops the command that writes it.
#############################################

_CIPI_AUDIT_ARGV=()
_CIPI_AUDIT_APP=""
_CIPI_AUDIT_CTX=""
_CIPI_AUDIT_CTX_PID=""

# Flags whose value is never a secret: shown as typed (when it looks like a value).
_CIPI_AUDIT_PLAIN_FLAGS=" app php domain alias branch env engine format days release mode port node framework docroot country backup-country nis2 organisation provider security admin http apps from to aware limit type switch octane worker scheduler shared-dirs buffer gb memory cpu disk keep level proto tls host name user abilities expires profile destination schedule retention version build start output health-path engine-version go-main public confirm routes timeout concurrency nat assets routes-vps origin since function "

# main() in cipi: what was typed (after `cipi use` filled in the app), and the app it names.
cipi_audit_argv() {
    _CIPI_AUDIT_ARGV=("$@")
    _CIPI_AUDIT_APP=""
    local t base="${CIPI_AUDIT_HOME_BASE:-/home}"
    for t in "${@:2}"; do
        case "$t" in
            --app=*) t="${t#--app=}" ;;
            -*) continue ;;
        esac
        # An app is a Linux user with its home in /home: looked for before the
        # command runs, so that `cipi app delete` still names its app.
        if [[ "$t" =~ ^[a-z][a-z0-9]{2,31}$ && "$t" != cipi && -d "${base}/${t}" ]]; then
            _CIPI_AUDIT_APP="$t"
            break
        fi
    done
    return 0
}

# The command, without what could be a secret.
_cipi_audit_command() {
    local out="cipi" t pos=0 hide_next=false name val
    for t in "${_CIPI_AUDIT_ARGV[@]}"; do
        if [[ "$t" == --*=* ]]; then
            name="${t%%=*}"; name="${name#--}"; val="${t#*=}"
            if [[ "$name" =~ ^[a-z][a-z0-9-]{0,30}$ ]]; then
                if [[ "$_CIPI_AUDIT_PLAIN_FLAGS" == *" ${name} "* && "$val" =~ ^[A-Za-z0-9._:/@,+-]{1,64}$ ]]; then
                    out+=" --${name}=${val}"
                else
                    out+=" --${name}=…"
                fi
            else
                out+=" …"
            fi
            continue
        fi
        if [[ "$t" == -* ]]; then
            [[ "$t" =~ ^-{1,2}[A-Za-z0-9][A-Za-z0-9-]{0,30}$ ]] && out+=" $t" || out+=" …"
            continue
        fi
        pos=$((pos + 1))
        if [[ "$hide_next" == true ]]; then
            out+=" …"
        elif (( pos <= 2 )) && [[ "$t" =~ ^[a-z][a-z0-9-]{0,31}$ ]]; then
            out+=" $t"                                            # command, subcommand
        elif [[ -n "$_CIPI_AUDIT_APP" && "$t" == "$_CIPI_AUDIT_APP" ]]; then
            out+=" $t"                                            # the app
        elif [[ "$t" =~ ^[a-z][a-z0-9-]{1,11}$ ]]; then
            out+=" $t"                                            # a word: enable, on, all…
        elif [[ "$t" =~ ^[0-9]{1,6}(\.[0-9]{1,3}){0,2}$ ]]; then
            out+=" $t"                                            # a number, a version
        elif [[ "$t" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}(/[0-9]{1,2})?$ || "$t" =~ ^[0-9a-fA-F:]{2,39}(/[0-9]{1,3})?$ && "$t" == *:* ]]; then
            out+=" $t"                                            # an address
        elif [[ "$t" =~ ^(\*\.)?[a-z0-9]([a-z0-9-]{0,62}\.)+[a-z]{2,24}$ ]]; then
            out+=" $t"                                            # a domain
        elif [[ "$t" =~ ^/[A-Za-z0-9._/*-]{0,120}$ ]]; then
            out+=" $t"                                            # a path
        else
            out+=" …"
        fi
        # What follows these is a secret: cipi git github-token <token>, … password <p>
        case "$t" in *token|*password|*secret|*passphrase) hide_next=true ;; esac
    done
    printf '%s' "${out:0:400}"
}

# Who and from where, once per process: origin \t operator \t ip \t key \t fingerprint
#   origin    ssh | api (the panel's API: the panel, cipi-cli, the SDK, MCP —
#             its own audit trail says which token) | cron | systemd |
#             console | local
#   operator  the user PAM logged in (audit login uid): who is behind sudo
#   ip        the SSH client of the session
#   key       which SSH key opened the session (ExposeAuthInfo, set by Cipi):
#             its comment in authorized_keys, or its fingerprint — several
#             people share the admin user, each with a key of their own
_cipi_audit_context() {
    _cipi_audit_context_load
    printf '%s' "$_CIPI_AUDIT_CTX"
}

# Sets _CIPI_AUDIT_CTX in this shell (not in a $(…)), so that it is worked out once.
_cipi_audit_context_load() {
    [[ -n "$_CIPI_AUDIT_CTX" && "$_CIPI_AUDIT_CTX_PID" == "$$" ]] && return 0
    local proc="${CIPI_AUDIT_PROC:-/proc}" pid="${CIPI_AUDIT_PID:-$$}" depth=0
    local origin="" operator="" ip="" auth="" api=false comm ruid ppid luid uname envs last_ppid=""
    while [[ "$pid" =~ ^[0-9]+$ && "$pid" -gt 1 && $depth -lt 40 ]]; do
        depth=$((depth + 1))
        [[ -r "${proc}/${pid}/status" ]] || break
        comm=$(cat "${proc}/${pid}/comm" 2>/dev/null || true)
        ruid=$(awk '/^Uid:/ { print $2; exit }' "${proc}/${pid}/status" 2>/dev/null || true)
        ppid=$(awk '/^PPid:/ { print $2; exit }' "${proc}/${pid}/status" 2>/dev/null || true)
        luid=$(cat "${proc}/${pid}/loginuid" 2>/dev/null || echo 4294967295)
        if [[ -z "$operator" && "$luid" =~ ^[0-9]+$ && "$luid" != 4294967295 ]]; then
            operator=$(getent passwd "$luid" 2>/dev/null | cut -d: -f1)
            operator="${operator:-uid:${luid}}"
        fi
        if [[ -z "$ip" || -z "$auth" ]]; then
            envs=$(tr '\0' '\n' < "${proc}/${pid}/environ" 2>/dev/null || true)
            [[ -n "$ip" ]] || ip=$(sed -n 's/^SSH_CONNECTION=\([^ ]*\) .*/\1/p' <<<"$envs" | head -n 1)
            [[ -n "$auth" ]] || auth=$(sed -n 's/^SSH_USER_AUTH=//p' <<<"$envs" | head -n 1)
        fi
        uname=$(getent passwd "$ruid" 2>/dev/null | cut -d: -f1)
        if [[ -z "$origin" ]]; then
            if [[ "$uname" == "www-data" ]]; then
                origin="api"; api=true
            else
                case "$comm" in
                    sshd|sshd-session|sshd-auth) origin="ssh" ;;
                    cron|CRON|crond)             origin="cron" ;;
                    login|agetty|getty)          origin="console" ;;
                    systemd)                     origin="systemd" ;;
                esac
            fi
        fi
        last_ppid="$ppid"
        [[ "$ppid" =~ ^[0-9]+$ ]] || break
        pid="$ppid"
    done
    if [[ -z "$origin" ]]; then
        # A unit of systemd (a timer) hangs straight off pid 1.
        if [[ "$last_ppid" == 1 && -z "$ip" ]]; then origin="systemd"; else origin="local"; fi
    fi
    # An SSH session above the panel's PHP is not the panel's caller.
    [[ "$api" == true ]] && { ip=""; auth=""; }

    local key="" fp="" kt kd home line lfp
    if [[ -n "$auth" && -r "$auth" && "$origin" == ssh ]]; then
        kt=$(awk '/^publickey / { print $2; exit }' "$auth" 2>/dev/null)
        kd=$(awk '/^publickey / { print $3; exit }' "$auth" 2>/dev/null)
        if [[ -n "$kt" && -n "$kd" ]]; then
            fp=$(printf '%s %s\n' "$kt" "$kd" | ssh-keygen -lf - 2>/dev/null | awk '{ print $2 }')
            home=$(getent passwd "${operator:-cipi}" 2>/dev/null | cut -d: -f6)
            local ak="${CIPI_AUDIT_AUTHORIZED_KEYS:-${home:-/nonexistent}/.ssh/authorized_keys}"
            if [[ -n "$fp" && -r "$ak" ]]; then
                while IFS= read -r line; do
                    [[ -z "$line" || "$line" == \#* ]] && continue
                    lfp=$(printf '%s\n' "$line" | ssh-keygen -lf - 2>/dev/null | awk '{ print $2 }')
                    if [[ "$lfp" == "$fp" ]]; then
                        key=$(printf '%s\n' "$line" | ssh-keygen -lf - 2>/dev/null | cut -d' ' -f3- | sed 's/ ([A-Z0-9-]*)$//')
                        [[ "$key" == "no comment" ]] && key=""
                        break
                    fi
                done < "$ak"
            fi
        fi
    fi
    ip=$(printf '%s' "$ip" | tr -cd '0-9a-fA-F.:' | cut -c1-45)
    operator=$(printf '%s' "$operator" | tr -cd 'A-Za-z0-9._:@-' | cut -c1-64)
    key=$(printf '%s' "$key" | tr -cd 'A-Za-z0-9._:@+=/ -' | cut -c1-64)
    fp=$(printf '%s' "$fp" | tr -cd 'A-Za-z0-9:+/=' | cut -c1-80)
    _CIPI_AUDIT_CTX="${origin}"$'\t'"${operator}"$'\t'"${ip}"$'\t'"${key}"$'\t'"${fp}"
    _CIPI_AUDIT_CTX_PID="$$"
    return 0
}

# One record. Called by log_action, inside `|| true`: nothing here stops a command.
_cipi_audit_record() {
    local action="$1" ledger="${CIPI_LOG}/actions.jsonl" ctx origin operator ip key fp sudo_user line
    command -v jq >/dev/null 2>&1 || return 0
    _cipi_audit_context_load
    ctx="$_CIPI_AUDIT_CTX"
    IFS=$'\t' read -r origin operator ip key fp <<<"$ctx"
    sudo_user=$(printf '%s' "${SUDO_USER:-}" | tr -cd 'A-Za-z0-9._-' | cut -c1-32)
    action=$(printf '%s' "$action" | tr -d '\000-\010\013-\037' | tr '\n\t' '  ' | cut -c1-500)
    local cmd; cmd=$(_cipi_audit_command)
    [[ ${#_CIPI_AUDIT_ARGV[@]} -gt 0 ]] || cmd="${CIPI_AUDIT_SCRIPT:-$(basename "${0:-cipi}")}"
    local app="$_CIPI_AUDIT_APP"
    (
        umask 077
        exec 9>>"$ledger" || exit 0
        flock -w 10 9 || exit 0
        chmod 600 "$ledger" 2>/dev/null || true
        local last prev="" seq=1
        last=$(tail -n 1 "$ledger" 2>/dev/null || true)
        if [[ -n "$last" ]]; then
            prev=$(printf '%s' "$last" | sha256sum | awk '{print $1}')
            seq="${last#\{\"seq\":}"; seq="${seq%%,*}"      # written first: no jq needed
            [[ "$seq" =~ ^[0-9]+$ ]] || seq=$(jq -r '.seq // 0' <<<"$last" 2>/dev/null || echo 0)
            [[ "$seq" =~ ^[0-9]+$ ]] || seq=0
            seq=$((seq + 1))
        fi
        line=$(jq -nc --argjson seq "$seq" --arg ts "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
            --arg host "$(hostname 2>/dev/null)" --arg action "$action" --arg command "$cmd" --arg app "$app" \
            --arg origin "$origin" --arg operator "$operator" --arg sudo_user "$sudo_user" --arg ip "$ip" \
            --arg key "$key" --arg fp "$fp" --argjson pid "$$" --arg prev "$prev" \
            '{seq: $seq, ts: $ts, host: $host, event: "cli.action", action: $action, command: $command,
              app: $app, origin: $origin, operator: $operator, sudo_user: $sudo_user, ip: $ip,
              key: $key, key_fp: $fp, pid: $pid, prev: $prev}') || exit 0
        [[ -n "$line" ]] || exit 0
        printf '%s\n' "$line" >&9
        "${CIPI_LOGGER:-logger}" -t cipi-cli -p authpriv.info -S 4096 -- "$line" 2>/dev/null || true
    ) 2>/dev/null
    return 0
}

# A chain of JSON lines, each with the SHA-256 of the line before it in .prev
# and .seq one more than its own: "ok <records> <first seq> <last seq>" or
# "broken <line> <reason>". python3 when there is one (a ledger of years in a
# second), else line by line.
cipi_ledger_verify() {
    local ledger="$1"
    [[ -f "$ledger" ]] || { echo "ok 0 0 0"; return 0; }
    if command -v python3 >/dev/null 2>&1; then
        python3 -I - "$ledger" <<'PY' 2>/dev/null && return 0
import hashlib, json, sys
n = 0; prev = ""; last = None; first = None
with open(sys.argv[1], "rb") as f:
    for raw in f:
        n += 1
        line = raw[:-1] if raw.endswith(b"\n") else raw
        try:
            rec = json.loads(line)
        except Exception:
            print(f"broken {n} not valid JSON"); sys.exit(0)
        if (rec.get("prev") or "") != prev:
            print(f"broken {n} previous-record hash mismatch (a record before it was changed or removed)"); sys.exit(0)
        seq = rec.get("seq")
        if not isinstance(seq, int) or (last is not None and seq != last + 1):
            print(f"broken {n} sequence jumps from {last} to {seq}"); sys.exit(0)
        if first is None: first = seq
        last = seq
        prev = hashlib.sha256(line).hexdigest()
print(f"ok {n} {first or 0} {last or 0}")
PY
    fi
    local line n=0 prev="" seq last="" first=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$((n + 1))
        jq -e . <<<"$line" >/dev/null 2>&1 || { echo "broken ${n} not valid JSON"; return 0; }
        [[ "$(jq -r '.prev // ""' <<<"$line")" == "$prev" ]] \
            || { echo "broken ${n} previous-record hash mismatch (a record before it was changed or removed)"; return 0; }
        seq=$(jq -r '.seq // ""' <<<"$line")
        if [[ ! "$seq" =~ ^[0-9]+$ ]] || [[ -n "$last" && "$seq" != "$((last + 1))" ]]; then
            echo "broken ${n} sequence jumps from ${last:-?} to ${seq}"; return 0
        fi
        [[ -n "$first" ]] || first="$seq"
        last="$seq"
        prev=$(printf '%s' "$line" | sha256sum | awk '{print $1}')
    done < "$ledger"
    echo "ok ${n} ${first:-0} ${last:-0}"
}
