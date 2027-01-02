#!/bin/bash
#############################################
# Cipi — the port SSH answers on
#
#   cipi ssh port [--json]           the port, and a change that waits to be confirmed
#   cipi ssh port <n>                move SSH: it answers the old port and the new one
#                                    until the change is confirmed  [--minutes=10]
#   cipi ssh port confirm            from a session that came in through the new port:
#                                    the old one is closed            [--force]
#   cipi ssh port revert             give the change up: back to the port of before
#   cipi ssh port <n> --now          in one step, nobody to confirm (the installer, a
#                                    console): the old port is closed at once
#   cipi ssh port move <n>           the two-step move and nothing else: one port, no
#                                    --now, no --minutes. What the panel runs: its
#                                    sudoers line can end in a bare '*' (sudo-rs, the
#                                    sudo of Ubuntu 25.10+, allows no other wildcard)
#                                    and still never reach the one-step move
#
# 22 is the default and stays so until asked (SSH_PORT=<n> at install).
#
# Moving the port of the one door into a server is how people lock
# themselves out, so it is done in two steps. First sshd answers both ports
# and the firewall opens the new one; whoever asked signs in again through
# the new port and confirms. Only then the old one is closed — in sshd, in
# the firewall, in fail2ban, in the Cloudflare tunnel's SSH hostname. A
# change that nobody confirms goes back by itself after ten minutes.
#
# sshd adds up every Port line it reads: Cipi keeps the port in a file of its
# own (sshd_config.d/00-cipi-port.conf) and, at the confirmation, puts a
# comment mark on the Port lines other files have. On Ubuntu 24.04 and later
# the listening socket is systemd's (ssh.socket), made from sshd's
# configuration: it is made again and restarted — sessions stay.
#############################################

[[ -z "${SSHP_DROPIN:-}" ]] && readonly SSHP_DROPIN="/etc/ssh/sshd_config.d/00-cipi-port.conf"
[[ -z "${SSHP_MAIN:-}" ]]   && readonly SSHP_MAIN="/etc/ssh/sshd_config"
[[ -z "${SSHP_STATE:-}" ]]  && readonly SSHP_STATE="${CIPI_CONFIG:-/etc/cipi}/ssh-port.json"
[[ -z "${SSHP_F2B:-}" ]]    && readonly SSHP_F2B="/etc/fail2ban/jail.d/cipi-ssh-port.conf"
[[ -z "${SSHP_REVERT_UNIT:-}" ]] && readonly SSHP_REVERT_UNIT="cipi-ssh-port-revert"

_sshp_sshd() { if command -v sshd >/dev/null 2>&1; then sshd "$@"; else /usr/sbin/sshd "$@"; fi; }
# The ports sshd's configuration names, in order; 22 when it cannot be read.
ssh_ports() {
    local p
    p=$(_sshp_sshd -T 2>/dev/null | awk '$1 == "port" { print $2 }' | sort -un | paste -sd' ' - || true)
    echo "${p:-22}"
}
ssh_port_main() { local p; p=$(ssh_ports); echo "${p%% *}"; }
_sshp_state() { if [[ -s "$SSHP_STATE" ]]; then jq -c . "$SSHP_STATE" 2>/dev/null || echo '{}'; else echo '{}'; fi; }
_sshp_pending() { _sshp_state | jq -r '.pending.port // empty'; }

_sshp_valid() {   # <port>
    [[ "${1:-}" =~ ^[0-9]{2,5}$ ]] || return 1
    [[ "$1" == 22 ]] && return 0
    (( 10#$1 >= 1024 && 10#$1 <= 65535 ))
}

# Who holds a port, when it is not sshd: empty when it is free (or sshd's).
_sshp_taken_by() {   # <port>
    local p="$1" o
    case "$p" in 80|443) echo "the web server"; return 0 ;; esac
    [[ "$(nginx_pp_port 2>/dev/null || true)" == "$p" ]] && { echo "the PROXY protocol (cipi nginx real-ip status)"; return 0; }
    o=$(vault_read balancers.json 2>/dev/null | jq -r --arg p "$p" 'to_entries[]? | select(.value.mode == "tcp" and (.value.port | tostring) == $p) | .key' 2>/dev/null | head -n 1 || true)
    [[ -n "$o" ]] && { echo "the balancer '${o}'"; return 0; }
    if command -v ss >/dev/null 2>&1; then
        o=$(ss -ltnpH 2>/dev/null | awk -v p="$p" '{ n = split($4, a, ":"); if (a[n] == p) print $0 }' | grep -v 'sshd\|systemd' | head -n 1 || true)
        [[ -n "$o" ]] && { echo "another program (ss -ltnp)"; return 0; }
    fi
    return 0
}

# Cipi's own Port lines. Others' are left as they are here (see _sshp_neutralize).
_sshp_write() {   # <port>…
    local p
    mkdir -p "$(dirname "$SSHP_DROPIN")"
    { echo "# Written by Cipi (cipi ssh port). sshd answers every Port line it reads."; for p in "$@"; do echo "Port ${p}"; done; } > "${SSHP_DROPIN}.tmp" \
        && chmod 644 "${SSHP_DROPIN}.tmp" && mv -f "${SSHP_DROPIN}.tmp" "$SSHP_DROPIN"
}

# The Port lines of every other file get a comment mark (and can be given
# back): with them, sshd would keep answering the port that is being left.
_sshp_neutralize() {
    local f
    for f in "$SSHP_MAIN" "$(dirname "$SSHP_DROPIN")"/*.conf; do
        [[ -f "$f" && "$f" != "$SSHP_DROPIN" ]] || continue
        grep -qiE '^[[:space:]]*Port[[:space:]]+[0-9]+' "$f" 2>/dev/null || continue
        sed -i -E 's/^([[:space:]]*[Pp][Oo][Rr][Tt][[:space:]]+[0-9]+.*)$/#cipi-ssh-port# \1/' "$f"
    done
    return 0
}
_sshp_restore_others() {
    local f
    for f in "$SSHP_MAIN" "$(dirname "$SSHP_DROPIN")"/*.conf; do
        [[ -f "$f" && "$f" != "$SSHP_DROPIN" ]] || continue
        grep -q '^#cipi-ssh-port# ' "$f" 2>/dev/null || continue
        sed -i -E 's/^#cipi-ssh-port# //' "$f"
    done
    return 0
}

# sshd reads its configuration again. With systemd's socket (Ubuntu 24.04+)
# the socket is made again from it and restarted; sessions are not touched.
_sshp_reload() {
    systemctl daemon-reload >/dev/null 2>&1 || true
    if systemctl is-active --quiet ssh.socket 2>/dev/null; then
        systemctl restart ssh.socket >/dev/null 2>&1 || return 1
        systemctl try-restart ssh.service >/dev/null 2>&1 || true
    else
        systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || systemctl restart ssh 2>/dev/null || systemctl restart sshd 2>/dev/null || return 1
    fi
    return 0
}

# Does SSH answer there? Its greeting starts with "SSH-".
_sshp_answers() {   # <port>
    local i
    for i in 1 2 3 4 5 6; do
        [[ "$(timeout 3 bash -c 'exec 3<>"/dev/tcp/127.0.0.1/$0" && head -c 4 <&3' "$1" 2>/dev/null || true)" == "SSH-" ]] && return 0
        sleep 0.5
    done
    return 1
}

# Is the port open to everyone in the firewall? (a Zero Trust lock closes it)
_sshp_ufw_open() {   # <port>
    command -v ufw >/dev/null 2>&1 || return 1
    [[ "$(ufw status 2>/dev/null | awk -v p="$1" '($1 == p "/tcp" || $1 == p) && $2 == "ALLOW" && $3 == "Anywhere" { f = 1 } END { print f + 0 }')" == 1 ]]
}
# Not `ufw status | grep -q`: grep leaves at the first line, and under pipefail a
# ufw still writing its rules made an active firewall look off.
_sshp_ufw_active() { command -v ufw >/dev/null 2>&1 && grep -q '^Status: active' < <(ufw status 2>/dev/null); }

_sshp_fail2ban() {   # <port>… | (nothing: Cipi's file goes)
    [[ -d "$(dirname "$SSHP_F2B")" ]] || return 0
    if (( $# == 0 )) || [[ "$*" == 22 ]]; then rm -f "$SSHP_F2B"
    else printf '%s\n' "# Written by Cipi (cipi ssh port): the jail watches the port SSH answers." "[sshd]" "port = $(IFS=,; echo "$*")" > "$SSHP_F2B"; chmod 644 "$SSHP_F2B"; fi
    systemctl is-active --quiet fail2ban 2>/dev/null && { fail2ban-client reload >/dev/null 2>&1 || true; }
    return 0
}

# The Cloudflare tunnel's SSH hostname points at sshd's port (lib/zt.sh).
_sshp_tunnel() {
    [[ -f "${ZT_CF_CONF:-/etc/cloudflared/config.yml}" ]] || return 0
    grep -q 'service: ssh://127.0.0.1:' "${ZT_CF_CONF:-/etc/cloudflared/config.yml}" 2>/dev/null || return 0
    sed -i -E "s#(service: ssh://127\.0\.0\.1:)[0-9]+#\1$1#" "${ZT_CF_CONF:-/etc/cloudflared/config.yml}" || return 0
    systemctl is-active --quiet "${ZT_UNIT:-cloudflared}" 2>/dev/null && { systemctl restart "${ZT_UNIT:-cloudflared}" >/dev/null 2>&1 || true; }
    return 0
}

_sshp_save() {   # <jq filter> [args]
    local f="$1"; shift
    mkdir -p "$(dirname "$SSHP_STATE")"
    _sshp_state | jq -c "$@" "$f" > "${SSHP_STATE}.tmp" && chmod 600 "${SSHP_STATE}.tmp" && mv -f "${SSHP_STATE}.tmp" "$SSHP_STATE"
}

sshp_status_json() {
    local st ports main sock=false ufw=null
    st=$(_sshp_state); ports=$(ssh_ports); main=$(jq -r '.pending.previous // empty' <<< "$st"); [[ -n "$main" ]] || main="${ports%% *}"
    systemctl is-active --quiet ssh.socket 2>/dev/null && sock=true
    if _sshp_ufw_active; then if _sshp_ufw_open "$main"; then ufw=true; else ufw=false; fi; fi
    jq -n -c --argjson st "$st" --arg ports "$ports" --argjson main "$main" --argjson sock "$sock" --argjson ufw "$ufw" '
        {port: $main, ports: ($ports | split(" ") | map(tonumber)), default: ($main == 22),
         pending: (if $st.pending then {port: $st.pending.port, previous: $st.pending.previous, until: $st.pending.until} else null end),
         socket_activated: $sock, firewall_open: $ufw, changed_at: ($st.changed_at // null)}'
}

_sshp_status() {
    local j; j=$(sshp_status_json)
    if [[ " $* " == *" --json "* ]]; then jq . <<< "$j"; return 0; fi
    echo -e "\n${BOLD}SSH port${NC}"
    printf "  %-12s %s\n" "Port" "$(jq -r '.port' <<< "$j")$(jq -r 'if .default then " (the default)" else "" end' <<< "$j")"
    if jq -e '.pending' <<< "$j" >/dev/null; then
        printf "  %-12s %b\n" "Change" "${YELLOW}to $(jq -r '.pending.port' <<< "$j"), not confirmed yet${NC} — SSH answers both until $(jq -r '.pending.until' <<< "$j")"
        echo -e "  ${DIM}Sign in again through the new port, then:${NC} ${CYAN}cipi ssh port confirm${NC}   ${DIM}(to give it up: cipi ssh port revert)${NC}"
    fi
    jq -e '.firewall_open == false' <<< "$j" >/dev/null && printf "  %-12s %s\n" "Firewall" "closed to the world (a Zero Trust lock, or rules of your own)"
    echo ""
}

_sshp_change() {   # <port> [--now] [--minutes=N] [--yes]
    local new="$1"; shift
    unset ARG_now ARG_minutes ARG_yes 2>/dev/null || true; parse_args "$@"
    local old held minutes="${ARG_minutes:-10}" pend
    _sshp_valid "$new" || { error "A port for SSH is 22, or 1024 to 65535"; exit 1; }
    [[ "$minutes" =~ ^[0-9]{1,3}$ ]] && (( minutes >= 2 && minutes <= 120 )) || { error "--minutes is 2 to 120"; exit 1; }
    pend=$(_sshp_pending)
    [[ -z "$pend" ]] || { error "A change to port ${pend} is waiting: cipi ssh port confirm, or cipi ssh port revert"; exit 1; }
    old=$(ssh_port_main)
    if [[ "$new" == "$old" && "$(ssh_ports)" == "$old" ]]; then info "SSH already answers port ${new}"; return 0; fi
    held=$(_sshp_taken_by "$new"); [[ -z "$held" ]] || { error "Port ${new} is ${held}'s"; exit 1; }
    _sshp_sshd -t >/dev/null 2>&1 || { error "sshd's configuration is already invalid — fix it first (sshd -t)"; exit 1; }

    local had=""; [[ -f "$SSHP_DROPIN" ]] && had=$(cat "$SSHP_DROPIN")
    local open=true; _sshp_ufw_active && ! _sshp_ufw_open "$old" && open=false
    _sshp_back() { if [[ -n "$had" ]]; then printf '%s\n' "$had" > "$SSHP_DROPIN"; else rm -f "$SSHP_DROPIN"; fi; _sshp_reload || true; }

    if [[ "${ARG_now:-}" == true ]]; then
        if [[ "${ARG_yes:-}" != true && -t 0 ]]; then
            warn "In one step: port ${old} is closed at once. A session open now stays, a new one has to use ${new}."
            confirm "Move SSH to port ${new} now?" || { info "Left as it is"; return 0; }
        fi
        step "sshd on port ${new}..."
        [[ "$open" == true ]] && _sshp_ufw_active && { ufw allow "${new}/tcp" comment 'cipi-ssh' >/dev/null 2>&1 || true; }
        _sshp_write "$new" || { error "Could not write ${SSHP_DROPIN}"; exit 1; }
        _sshp_neutralize
        if ! _sshp_sshd -t >/dev/null 2>&1 || ! _sshp_reload || ! _sshp_answers "$new"; then
            _sshp_restore_others; _sshp_back
            [[ "$open" == true && "$new" != "$old" ]] && _sshp_ufw_active && { yes | ufw delete allow "${new}/tcp" >/dev/null 2>&1 || true; }
            error "SSH did not answer on port ${new} — it is back on ${old}"; exit 1
        fi
        _sshp_finish "$new" "$old" "$open"
        return 0
    fi

    step "sshd on ports ${old} and ${new}..."
    [[ "$open" == true ]] && _sshp_ufw_active && { ufw allow "${new}/tcp" comment 'cipi-ssh' >/dev/null 2>&1 || true; }
    _sshp_write "$old" "$new" || { error "Could not write ${SSHP_DROPIN}"; exit 1; }
    if ! _sshp_sshd -t >/dev/null 2>&1 || ! _sshp_reload || ! _sshp_answers "$new"; then
        _sshp_back
        [[ "$open" == true ]] && _sshp_ufw_active && { yes | ufw delete allow "${new}/tcp" >/dev/null 2>&1 || true; }
        error "SSH did not answer on port ${new} — nothing changed"; exit 1
    fi
    _sshp_fail2ban "$old" "$new"
    local until; until=$(date -u -d "+${minutes} minutes" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)
    _sshp_save '.pending = {port: $n, previous: $o, until: $u, firewall: $f}' --argjson n "$new" --argjson o "$old" --arg u "$until" --argjson f "$open"
    systemctl stop "${SSHP_REVERT_UNIT}.timer" >/dev/null 2>&1 || true
    systemd-run --quiet --unit="$SSHP_REVERT_UNIT" --on-active="${minutes}m" /usr/local/bin/cipi ssh port revert --auto >/dev/null 2>&1 \
        || warn "Could not set the timer that gives the change up by itself — confirm or revert by hand"
    log_action "SSH PORT: ${old} → ${new}, waiting to be confirmed"
    success "SSH answers port ${new} too — port ${old} still works"
    echo -e "  ${BOLD}1.${NC} Keep this session. In another terminal:  ${CYAN}ssh -p ${new} cipi@<this server>${NC}"
    echo -e "  ${BOLD}2.${NC} From that session:  ${CYAN}cipi ssh port confirm${NC}   ${DIM}— port ${old} is closed then${NC}"
    echo -e "  ${DIM}Not confirmed within ${minutes} minutes, it goes back to ${old} alone by itself. To give it up now: cipi ssh port revert${NC}"
    [[ "$open" == true ]] || echo -e "  ${DIM}The firewall keeps SSH closed to the world (a lock, or rules of your own): port ${new} was not opened in it.${NC}"
    return 0
}

# The new port alone: sshd, firewall, fail2ban, the tunnel, the record.
_sshp_finish() {   # <new> <old> <firewall was open: true|false>
    local new="$1" old="$2" open="$3"
    if [[ "$new" != "$old" && "$open" == true ]] && _sshp_ufw_active; then
        yes | ufw delete allow "${old}/tcp" >/dev/null 2>&1 || true
        yes | ufw delete allow "$old" >/dev/null 2>&1 || true
    fi
    _sshp_fail2ban "$new"
    _sshp_tunnel "$new"
    systemctl stop "${SSHP_REVERT_UNIT}.timer" >/dev/null 2>&1 || true
    _sshp_save 'del(.pending) | .port = $n | .changed_at = $t' --argjson n "$new" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    log_action "SSH PORT: now ${new} (was ${old})"
    declare -f cipi_notify >/dev/null 2>&1 && { cipi_notify "SSH port changed on $(hostname 2>/dev/null || echo this server)" "SSH now answers port ${new} (it was ${old}).\n\nConnect with: ssh -p ${new} cipi@<this server>" "ssh" >/dev/null 2>&1 || true; }
    success "SSH answers port ${new} — port ${old} is closed"
    echo -e "  ${DIM}ssh -p ${new} cipi@<this server>   ·   in ~/.ssh/config:  Port ${new}${NC}"
    [[ "$new" == 22 ]] || echo -e "  ${DIM}Another Cipi server that pushes here: cipi sync push … --port=${new}${NC}"
}

_sshp_confirm() {
    unset ARG_force 2>/dev/null || true; parse_args "$@"
    local st new old open came
    st=$(_sshp_state); new=$(jq -r '.pending.port // empty' <<< "$st"); old=$(jq -r '.pending.previous // empty' <<< "$st"); open=$(jq -r '.pending.firewall // true' <<< "$st")
    [[ -n "$new" ]] || { error "No change of the SSH port is waiting — cipi ssh port <n> starts one"; exit 1; }
    # "client-ip client-port server-ip server-port": the port this session came in through.
    came="${SSH_CONNECTION:-}"; came="${came##* }"
    [[ -n "$came" ]] || { came="${SSH_CLIENT:-}"; came="${came##* }"; }
    if [[ "${ARG_force:-}" != true && "$came" != "$new" ]]; then
        error "This session did not come in through port ${new}$([[ -n "$came" ]] && echo " (it came through ${came})" || true)"
        echo "  Sign in with:  ssh -p ${new} cipi@<this server>  — and confirm from there: that is the proof the new port works." >&2
        echo "  Sure without it (a console, the panel)? cipi ssh port confirm --force" >&2
        exit 1
    fi
    _sshp_answers "$new" || { error "SSH does not answer on port ${new}: not closing ${old} — cipi ssh port revert"; exit 1; }
    local had; had=$(cat "$SSHP_DROPIN" 2>/dev/null || true)
    _sshp_write "$new"; _sshp_neutralize
    if ! _sshp_sshd -t >/dev/null 2>&1 || ! _sshp_reload || ! _sshp_answers "$new"; then
        _sshp_restore_others; printf '%s\n' "$had" > "$SSHP_DROPIN"; _sshp_reload || true
        error "sshd did not take the new port alone — it still answers both. Nothing was closed."; exit 1
    fi
    _sshp_finish "$new" "$old" "$open"
}

_sshp_revert() {
    local auto=false; [[ " $* " == *" --auto "* ]] && auto=true
    local st new old open
    st=$(_sshp_state); new=$(jq -r '.pending.port // empty' <<< "$st"); old=$(jq -r '.pending.previous // empty' <<< "$st"); open=$(jq -r '.pending.firewall // true' <<< "$st")
    if [[ -z "$new" ]]; then [[ "$auto" == true ]] || info "No change of the SSH port is waiting"; return 0; fi
    if [[ "$old" == 22 ]] && ! grep -qs '^#cipi-ssh-port# ' "$SSHP_MAIN"; then rm -f "$SSHP_DROPIN"; else _sshp_write "$old"; fi
    _sshp_reload || warn "Could not reload sshd — run: systemctl restart ssh"
    [[ "$open" == true ]] && _sshp_ufw_active && { yes | ufw delete allow "${new}/tcp" >/dev/null 2>&1 || true; }
    _sshp_fail2ban "$old"
    [[ "$auto" == true ]] || systemctl stop "${SSHP_REVERT_UNIT}.timer" >/dev/null 2>&1 || true
    _sshp_save 'del(.pending)'
    log_action "SSH PORT: change to ${new} given up$([[ "$auto" == true ]] && echo " (not confirmed in time)" || true) — still ${old}"
    if [[ "$auto" == true ]]; then
        declare -f cipi_notify >/dev/null 2>&1 && { cipi_notify "SSH port change not confirmed on $(hostname 2>/dev/null || echo this server)" "The change of the SSH port to ${new} was not confirmed in time: SSH answers port ${old} alone again." "ssh" >/dev/null 2>&1 || true; }
    else
        success "SSH answers port ${old} alone again"
    fi
    return 0
}

ssh_port_command() {
    local sub="${1:-status}"
    case "$sub" in
        status|--json|"") [[ "$sub" == status ]] && shift || true; _sshp_status "$@" ;;
        confirm) shift; _sshp_confirm "$@" ;;
        revert|cancel) shift; _sshp_revert "$@" ;;
        move)
            shift
            [[ $# -eq 1 && "$1" =~ ^[0-9]{2,5}$ ]] || { error "Use: cipi ssh port move <port> — the port alone (22, or 1024 to 65535); a change in one step is cipi ssh port <port> --now"; exit 1; }
            _sshp_change "$1" ;;
        [0-9]*) shift; _sshp_change "$sub" "$@" ;;
        *) error "Use: cipi ssh port [--json] | <port> [--now] [--minutes=10] | move <port> | confirm [--force] | revert"; exit 1 ;;
    esac
}
