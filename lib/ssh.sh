#!/bin/bash
#############################################
# Cipi — SSH Key Management, and remote SSH access of app users
#############################################

# The time of a notification is common.sh's (and follows `cipi notification
# timezone`); loaded on its own, this file still has a clock.
declare -f notify_now >/dev/null 2>&1 || notify_now() { date "$@" '+%Y-%m-%d %H:%M:%S %Z'; }

AUTHORIZED_KEYS="/home/cipi/.ssh/authorized_keys"

ssh_command() {
    local sub="${1:-}"; shift||true
    case "$sub" in
        list)   _ssh_list "$@" ;;
        add)    _ssh_add "$@" ;;
        remove) _ssh_remove "$@" ;;
        rename) _ssh_rename "$@" ;;
        apps)   _ssh_apps "$@" ;;
        hardening) _ssh_hardening "$@" ;;
        port)   source "${CIPI_LIB}/sshport.sh"; ssh_port_command "$@" ;;
        *)      error "Use: list add remove rename apps hardening port"; exit 1 ;;
    esac
}

# ── HELPERS ──────────────────────────────────────────────────

# Get the fingerprint of the SSH key used for the current session.
# Requires ExposeAuthInfo=yes in sshd_config and SSH_USER_AUTH env preserved via sudoers.
# SSH_USER_AUTH format: publickey <key_type> <raw_key_data> — field 3 is raw key, not fingerprint
_get_session_fingerprint() {
    local auth_file="${SSH_USER_AUTH:-}"
    [[ -z "$auth_file" || ! -f "$auth_file" ]] && return

    local key_type key_data fp
    key_type=$(awk '/^publickey / {print $2; exit}' "$auth_file" 2>/dev/null)
    key_data=$(awk '/^publickey / {print $3; exit}' "$auth_file" 2>/dev/null)
    if [[ -n "$key_type" && -n "$key_data" ]]; then
        fp=$(echo "$key_type $key_data" | ssh-keygen -lf - 2>/dev/null | awk '{print $2}')
        [[ -z "$fp" ]] || echo "$fp"
    fi
}

# ── LIST ─────────────────────────────────────────────────────

_ssh_list() {
    parse_args "$@"
    local session_fp
    session_fp=$(_get_session_fingerprint)

    if [[ "${ARG_json:-}" == "true" ]]; then
        local items="[]"
        local i=0
        if [[ -f "$AUTHORIZED_KEYS" ]] && [[ -s "$AUTHORIZED_KEYS" ]]; then
            while IFS= read -r line; do
                [[ -z "$line" || "$line" == \#* ]] && continue
                (( i++ )) || true
                local key_type comment fingerprint current=false
                key_type=$(echo "$line" | awk '{print $1}')
                comment=$(echo "$line" | awk '{$1=$2=""; print}' | xargs)
                [[ -z "$comment" ]] && comment="(no comment)"
                fingerprint=$(echo "$line" | ssh-keygen -lf - 2>/dev/null | awk '{print $2}') || fingerprint="?"
                [[ -n "$session_fp" && "$fingerprint" == "$session_fp" ]] && current=true
                items=$(echo "$items" | jq -c --argjson id "$i" --arg t "$key_type" --arg c "$comment" --arg f "$fingerprint" --argjson cur "$current" \
                    '. + [{id:$id, type:$t, comment:$c, fingerprint:$f, current_session:$cur}]')
            done < "$AUTHORIZED_KEYS"
        fi
        jq -n --argjson keys "$items" '{keys: $keys}'
        return 0
    fi

    if [[ ! -f "$AUTHORIZED_KEYS" ]] || [[ ! -s "$AUTHORIZED_KEYS" ]]; then
        warn "No SSH keys configured for cipi user"
        exit 0
    fi

    echo ""
    echo -e "  ${BOLD}SSH Keys (cipi user)${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""

    local i=0
    while IFS= read -r line; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        (( i++ )) || true

        # Extract key type, fingerprint and comment
        local key_type comment fingerprint
        key_type=$(echo "$line" | awk '{print $1}')
        comment=$(echo "$line" | awk '{$1=$2=""; print}' | xargs)
        [[ -z "$comment" ]] && comment="(no comment)"

        fingerprint=$(echo "$line" | ssh-keygen -lf - 2>/dev/null | awk '{print $2}') || fingerprint="?"

        local active_marker=""
        if [[ -n "$session_fp" && "$fingerprint" == "$session_fp" ]]; then
            active_marker=" ${GREEN}<< current session${NC}"
        fi

        echo -e "  ${CYAN}${i}${NC}  ${BOLD}${comment}${NC}${active_marker}"
        echo -e "     ${DIM}${key_type} · ${fingerprint}${NC}"
        echo ""
    done < "$AUTHORIZED_KEYS"

    if [[ $i -eq 0 ]]; then
        warn "No SSH keys configured for cipi user"
    else
        echo -e "  ${DIM}Total: ${i} key(s)${NC}"
    fi
    echo ""
}

# ── ADD ──────────────────────────────────────────────────────

_ssh_add() {
    panel_access_guard "ssh add '<public key>'"
    local key="${*}"

    if [[ -z "$key" ]]; then
        echo ""
        echo -e "  ${BOLD}Add SSH Key${NC}"
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        echo ""
        echo -e "  ${DIM}Generate a key on your machine:${NC}"
        echo -e "  ${CYAN}ssh-keygen -t ed25519 -C \"your@email.com\"${NC}"
        echo -e "  ${CYAN}cat ~/.ssh/id_ed25519.pub${NC}"
        echo ""
        echo -en "  ${BOLD}Paste the public key:${NC} "
        read -r key
    fi

    if [[ -z "$key" ]]; then
        error "No key provided"
        exit 1
    fi

    # Validate format
    if ! echo "$key" | grep -qE '^(ssh-(rsa|ed25519)|ecdsa-sha2-\S+) '; then
        error "Invalid key format. Must start with ssh-rsa, ssh-ed25519, or ecdsa-sha2-*"
        exit 1
    fi

    # Check for duplicates
    if grep -qF "$key" "$AUTHORIZED_KEYS" 2>/dev/null; then
        warn "Key already exists"
        exit 0
    fi

    # Append
    echo "$key" >> "$AUTHORIZED_KEYS"
    chown cipi:cipi "$AUTHORIZED_KEYS"
    chmod 600 "$AUTHORIZED_KEYS"

    local comment
    comment=$(echo "$key" | awk '{$1=$2=""; print}' | xargs)
    [[ -z "$comment" ]] && comment="(no comment)"

    local fingerprint
    fingerprint=$(echo "$key" | ssh-keygen -lf - 2>/dev/null | awk '{print $2}') || fingerprint="?"

    success "Key added: ${comment}"
    log_action "SSH KEY ADD: ${comment}"

    # Email notification
    local server_ip; server_ip=$(server_ip); [[ -n "$server_ip" ]] || server_ip=$(hostname)
    cipi_notify \
        "Cipi SSH key added on $(hostname)" \
        "An SSH key was added to the cipi user.\n\nServer: $(hostname) (${server_ip})\nComment: ${comment}\nFingerprint: ${fingerprint}\nTime: $(notify_now)" \
        ssh_key_add
}

# ── RENAME ──────────────────────────────────────────────────

_ssh_rename() {
    local target="${1:-}"
    local new_name="${2:-}"

    if [[ ! -f "$AUTHORIZED_KEYS" ]] || [[ ! -s "$AUTHORIZED_KEYS" ]]; then
        warn "No SSH keys to rename"
        exit 0
    fi

    local -a keys=()
    while IFS= read -r line; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        keys+=("$line")
    done < "$AUTHORIZED_KEYS"

    if [[ ${#keys[@]} -eq 0 ]]; then
        warn "No SSH keys to rename"
        exit 0
    fi

    if [[ -z "$target" ]]; then
        echo ""
        echo -e "  ${BOLD}Rename SSH Key${NC}"
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        echo ""

        local i=0
        for k in "${keys[@]}"; do
            (( i++ )) || true
            local comment
            comment=$(echo "$k" | awk '{$1=$2=""; print}' | xargs)
            [[ -z "$comment" ]] && comment="(no comment)"
            local fingerprint
            fingerprint=$(echo "$k" | ssh-keygen -lf - 2>/dev/null | awk '{print $2}') || fingerprint="?"
            echo -e "  ${CYAN}${i}${NC}  ${BOLD}${comment}${NC}"
            echo -e "     ${DIM}${fingerprint}${NC}"
            echo ""
        done

        echo -en "  ${BOLD}Key number to rename (or 'q' to cancel):${NC} "
        read -r target
    fi

    [[ "$target" == "q" || -z "$target" ]] && { echo "  Cancelled"; exit 0; }

    if ! [[ "$target" =~ ^[0-9]+$ ]] || [[ "$target" -lt 1 ]] || [[ "$target" -gt ${#keys[@]} ]]; then
        error "Invalid selection: ${target} (must be 1-${#keys[@]})"
        exit 1
    fi

    if [[ -z "$new_name" ]]; then
        echo -en "  ${BOLD}New name:${NC} "
        read -r new_name
    fi

    if [[ -z "$new_name" ]]; then
        error "Name cannot be empty"
        exit 1
    fi

    local selected_key="${keys[$((target-1))]}"
    local key_type key_data
    key_type=$(echo "$selected_key" | awk '{print $1}')
    key_data=$(echo "$selected_key" | awk '{print $2}')
    local updated_key="${key_type} ${key_data} ${new_name}"

    local tmp
    tmp=$(mktemp)
    local idx=0
    while IFS= read -r line; do
        if [[ -z "$line" || "$line" == \#* ]]; then
            echo "$line" >> "$tmp"
            continue
        fi
        (( idx++ )) || true
        if [[ $idx -eq $target ]]; then
            echo "$updated_key" >> "$tmp"
        else
            echo "$line" >> "$tmp"
        fi
    done < "$AUTHORIZED_KEYS"

    mv "$tmp" "$AUTHORIZED_KEYS"
    chown cipi:cipi "$AUTHORIZED_KEYS"
    chmod 600 "$AUTHORIZED_KEYS"

    local old_comment
    old_comment=$(echo "$selected_key" | awk '{$1=$2=""; print}' | xargs)
    [[ -z "$old_comment" ]] && old_comment="(no comment)"

    local fingerprint
    fingerprint=$(echo "$selected_key" | ssh-keygen -lf - 2>/dev/null | awk '{print $2}') || fingerprint="?"

    success "Key ${target} renamed to: ${new_name}"
    log_action "SSH KEY RENAME: ${old_comment} -> ${new_name}"

    # Email notification
    local server_ip; server_ip=$(server_ip); [[ -n "$server_ip" ]] || server_ip=$(hostname)
    cipi_notify \
        "Cipi SSH key renamed on $(hostname)" \
        "An SSH key was renamed on the cipi user.\n\nServer: $(hostname) (${server_ip})\nOld name: ${old_comment}\nNew name: ${new_name}\nFingerprint: ${fingerprint}\nTime: $(notify_now)" \
        ssh_key_rename
}

# ── REMOVE ───────────────────────────────────────────────────

_ssh_remove() {
    local target="${1:-}"

    if [[ ! -f "$AUTHORIZED_KEYS" ]] || [[ ! -s "$AUTHORIZED_KEYS" ]]; then
        warn "No SSH keys to remove"
        exit 0
    fi

    # Detect current session key fingerprint
    local session_fp
    session_fp=$(_get_session_fingerprint)

    # Build indexed list of keys (skip empty lines and comments)
    local -a keys=()
    while IFS= read -r line; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        keys+=("$line")
    done < "$AUTHORIZED_KEYS"

    if [[ ${#keys[@]} -eq 0 ]]; then
        warn "No SSH keys to remove"
        exit 0
    fi

    # If no argument, show list and ask
    if [[ -z "$target" ]]; then
        echo ""
        echo -e "  ${BOLD}Remove SSH Key${NC}"
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        echo ""

        local i=0
        for k in "${keys[@]}"; do
            (( i++ )) || true
            local comment
            comment=$(echo "$k" | awk '{$1=$2=""; print}' | xargs)
            [[ -z "$comment" ]] && comment="(no comment)"
            local fingerprint
            fingerprint=$(echo "$k" | ssh-keygen -lf - 2>/dev/null | awk '{print $2}') || fingerprint="?"

            local active_marker=""
            if [[ -n "$session_fp" && "$fingerprint" == "$session_fp" ]]; then
                active_marker="  ${GREEN}<< current session${NC}"
            fi

            echo -e "  ${CYAN}${i}${NC}  ${comment}  ${DIM}${fingerprint}${NC}${active_marker}"
        done

        echo ""
        echo -en "  ${BOLD}Key number to remove (or 'q' to cancel):${NC} "
        read -r target
    fi

    [[ "$target" == "q" || -z "$target" ]] && { echo "  Cancelled"; exit 0; }

    # Validate number
    if ! [[ "$target" =~ ^[0-9]+$ ]] || [[ "$target" -lt 1 ]] || [[ "$target" -gt ${#keys[@]} ]]; then
        error "Invalid selection: ${target} (must be 1-${#keys[@]})"
        exit 1
    fi

    # Safety: prevent removing the last key
    if [[ ${#keys[@]} -eq 1 ]]; then
        error "Cannot remove the last SSH key — you would be locked out"
        echo -e "  ${DIM}Add another key first: cipi ssh add${NC}"
        exit 1
    fi

    local removed_key="${keys[$((target-1))]}"

    # Safety: prevent removing the key used for the current SSH session
    if [[ -n "$session_fp" ]]; then
        local removed_fp
        removed_fp=$(echo "$removed_key" | ssh-keygen -lf - 2>/dev/null | awk '{print $2}') || removed_fp=""
        if [[ -n "$removed_fp" && "$removed_fp" == "$session_fp" ]]; then
            error "Cannot remove the key you are currently logged in with"
            echo -e "  ${DIM}Log in with a different key first, then remove this one${NC}"
            exit 1
        fi
    fi

    local removed_comment
    removed_comment=$(echo "$removed_key" | awk '{$1=$2=""; print}' | xargs)
    [[ -z "$removed_comment" ]] && removed_comment="(no comment)"

    # Remove the key
    local tmp
    tmp=$(mktemp)
    local idx=0
    while IFS= read -r line; do
        if [[ -z "$line" || "$line" == \#* ]]; then
            echo "$line" >> "$tmp"
            continue
        fi
        (( idx++ )) || true
        [[ $idx -ne $target ]] && echo "$line" >> "$tmp"
    done < "$AUTHORIZED_KEYS"

    mv "$tmp" "$AUTHORIZED_KEYS"
    chown cipi:cipi "$AUTHORIZED_KEYS"
    chmod 600 "$AUTHORIZED_KEYS"

    local removed_fp
    removed_fp=$(echo "$removed_key" | ssh-keygen -lf - 2>/dev/null | awk '{print $2}') || removed_fp="?"

    success "Key removed: ${removed_comment}"
    log_action "SSH KEY REMOVE: ${removed_comment}"

    # Email notification
    local server_ip; server_ip=$(server_ip); [[ -n "$server_ip" ]] || server_ip=$(hostname)
    cipi_notify \
        "Cipi SSH key removed on $(hostname)" \
        "An SSH key was removed from the cipi user.\n\nServer: $(hostname) (${server_ip})\nComment: ${removed_comment}\nFingerprint: ${removed_fp}\nTime: $(notify_now)\nRemaining keys: $((${#keys[@]} - 1))" \
        ssh_key_remove
}

# ── APP USERS: SSH / SFTP ACCESS FROM OUTSIDE ────────────────
#
#   cipi ssh apps [--json]               app users and their access
#   cipi ssh apps enable|disable <app>   one app user
#   cipi ssh apps enable|disable --all   every app user, and apps created later
#
# "Disabled" means the app's own credentials — its password, its own keys —
# open nothing from another machine. Logins from the server itself stay
# allowed, because Deployer reaches the app user over `ssh localhost`: deploys
# keep working. The cipi user is never touched.
#
# Since 5.9.0 the server's SSH keys (the cipi user's: cipi ssh list) open a
# shell as any app user, enabled or disabled: whoever administers the server
# does not need each app's password. An enabled app takes its password and
# its own keys next to them.
#
# The state is membership of the group cipi-nossh. One static section at the
# end of sshd_config covers every case; toggling a user is a group change,
# which sshd reads at login, so nothing is rewritten or reloaded per user.

[[ -z "${SSH_APPS_SSHD_CONFIG:-}" ]] && readonly SSH_APPS_SSHD_CONFIG="/etc/ssh/sshd_config"
[[ -z "${SSH_APPS_GROUP:-}" ]]       && readonly SSH_APPS_GROUP="cipi-nossh"

_ssh_apps_sshd() {
    if command -v sshd >/dev/null 2>&1; then sshd "$@"; else /usr/sbin/sshd "$@"; fi
}

# The section Cipi manages at the end of sshd_config (5.9.0), and the single
# block it wrote before that.
_ssh_apps_section_present() {
    grep -q '^# >>> cipi ssh apps' "$SSH_APPS_SSHD_CONFIG" 2>/dev/null
}
_ssh_apps_block_present() {
    _ssh_apps_section_present || grep -q "^Match Group ${SSH_APPS_GROUP} " "$SSH_APPS_SSHD_CONFIG" 2>/dev/null
}

# App users: the apps Cipi knows that exist as system users.
_ssh_apps_users() {
    local a
    while IFS= read -r a; do
        [[ -n "$a" && "$a" != "cipi" && "$a" != "root" ]] || continue
        id "$a" &>/dev/null && echo "$a"
    done <<< "$(vault_read apps.json 2>/dev/null | jq -r 'keys[]' 2>/dev/null || true)"
    return 0
}

_ssh_apps_in_group() {
    id -nG "$1" 2>/dev/null | tr ' ' '\n' | grep -qx "$SSH_APPS_GROUP"
}

# What new apps get: follows the last enable|disable --all.
_ssh_apps_default() {
    local d
    d=$(vault_read server.json 2>/dev/null | jq -r '.app_ssh_default // "enabled"' 2>/dev/null || true)
    [[ "$d" == "disabled" ]] && echo "disabled" || echo "enabled"
}

# server.json holds the server's passwords: it is read whole, checked, and only
# then written back — never piped straight from a read that may have failed.
_ssh_apps_set_default() {
    local sj
    sj=$(vault_read server.json 2>/dev/null) || { warn "Could not read server.json — new apps keep the previous default"; return 0; }
    sj=$(jq --arg v "$1" '.app_ssh_default = $v' <<< "$sj" 2>/dev/null) || sj=""
    if [[ -z "$sj" ]] || ! jq -e 'type == "object" and length > 1' <<< "$sj" >/dev/null 2>&1; then
        warn "Could not update server.json — new apps keep the previous default"
        return 0
    fi
    printf '%s\n' "$sj" | vault_write server.json
}

# What sshd is told about app users. First match wins for each keyword, so
# the order of the three blocks is part of the rule:
#   access disabled, from outside   the server's SSH keys and nothing else —
#                                   no password, not the app's own keys
#   access disabled, from the server itself   as it always was (deploys run
#                                   over ssh localhost with the app's own key)
#   every app user                  password, its own keys, and the server's
# The server's keys are the cipi user's (cipi ssh list|add|remove), printed
# at each login by /usr/local/bin/cipi-ssh-keys.
_ssh_apps_section() {
    cat <<EOF
# >>> cipi ssh apps — managed by Cipi, rewritten on update: put your own rules above
# The server's SSH keys (cipi ssh list) open a shell as any app user. An app
# with SSH access disabled (group ${SSH_APPS_GROUP}) accepts nothing else from
# outside; one with access enabled also takes its password and its own keys.
Match Group ${SSH_APPS_GROUP} Address *,!127.0.0.1,!::1
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    AuthenticationMethods publickey
    AuthorizedKeysFile none
    AuthorizedKeysCommand /usr/local/bin/cipi-ssh-keys %u
    AuthorizedKeysCommandUser cipi
Match Group ${SSH_APPS_GROUP} Address 127.0.0.1,::1
    PasswordAuthentication yes
Match Group cipi-apps
    PasswordAuthentication yes
    AuthorizedKeysCommand /usr/local/bin/cipi-ssh-keys %u
    AuthorizedKeysCommandUser cipi
# <<< cipi ssh apps
EOF
}

# sshd_config without what Cipi wrote for app users before: a previous copy
# of the section, the "Match Group cipi-apps / PasswordAuthentication yes"
# block of setup.sh and the "DenyUsers *" block of cipi ssh apps. A block is
# removed only when it holds exactly the line Cipi put there; one somebody
# added to keeps its header and their lines — of the cipi-nossh one only the
# DenyUsers line goes, since it would keep the server's keys out too.
_ssh_apps_strip() {   # <sshd_config>
    awk -v G="$SSH_APPS_GROUP" '
        { L[NR] = $0 }
        END {
            n = NR
            for (i = 1; i <= n; i++) {
                if (L[i] ~ /^# >>> cipi ssh apps/) insec = 1
                if (insec) { del[i] = 1; if (L[i] ~ /^# <<< cipi ssh apps/) insec = 0 }
            }
            for (i = 1; i <= n; i++) {
                if (del[i]) continue
                h = L[i]; gsub(/^[ \t]+|[ \t]+$/, "", h)
                apps = (h == "Match Group cipi-apps")
                nossh = (h == "Match Group " G " Address *,!127.0.0.1,!::1")
                if (!apps && !nossh) continue
                want = apps ? "PasswordAuthentication yes" : "DenyUsers *"
                exact = 1; cnt = 0
                for (j = i + 1; j <= n; j++) {
                    if (del[j]) break
                    b = L[j]; gsub(/^[ \t]+|[ \t]+$/, "", b)
                    if (b ~ /^Match[ \t]/) break
                    if (b == "" || b ~ /^#/) continue
                    body[++cnt] = j
                    if (b != want) exact = 0
                }
                if (exact && cnt == 1) { del[i] = 1; del[body[1]] = 1 }
                else if (nossh) {
                    for (k = 1; k <= cnt; k++) {
                        b = L[body[k]]; gsub(/^[ \t]+|[ \t]+$/, "", b)
                        if (b == "DenyUsers *") del[body[k]] = 1
                    }
                }
            }
            for (i = 1; i <= n; i++)
                if (L[i] ~ /^# cipi ssh apps — no SSH\/SFTP from outside/ \
                    || L[i] == "# Logins from the server itself stay allowed: deploys run over ssh localhost.") del[i] = 1
            last = 0
            for (i = 1; i <= n; i++) if (!del[i] && L[i] !~ /^[ \t]*$/) last = i
            for (i = 1; i <= last; i++) if (!del[i]) print L[i]
        }' "$1"
}

# The helper sshd calls for the server's keys. sshd refuses one that is not
# root's or that others can write.
_ssh_apps_keys_helper() {
    local dst=/usr/local/bin/cipi-ssh-keys src="${CIPI_LIB:-/opt/cipi/lib}/cipi-ssh-keys.sh"
    if [[ -f "$src" ]] && ! cmp -s "$src" "$dst" 2>/dev/null; then
        install -m 755 -o root -g root "$src" "$dst" 2>/dev/null || return 1
    fi
    [[ -x "$dst" ]]
}

# The group, the helper and the section, once: a second call that finds them
# in place changes nothing. The new sshd_config is a copy that sshd validates
# before it replaces the live one; a rejected copy changes nothing.
_ssh_apps_ensure_block() {
    if ! getent group "$SSH_APPS_GROUP" >/dev/null 2>&1; then
        groupadd "$SSH_APPS_GROUP" 2>/dev/null || { error "Could not create the group ${SSH_APPS_GROUP}"; return 1; }
    fi
    [[ -f "$SSH_APPS_SSHD_CONFIG" ]] || { error "${SSH_APPS_SSHD_CONFIG} not found"; return 1; }
    _ssh_apps_keys_helper || warn "Could not install /usr/local/bin/cipi-ssh-keys — the server's SSH keys will not open app users until it is there"

    local new
    new=$(mktemp "${SSH_APPS_SSHD_CONFIG}.XXXXXX" 2>/dev/null) || new=""
    [[ -n "$new" ]] || { error "Could not create a working copy of ${SSH_APPS_SSHD_CONFIG}"; return 1; }
    if ! cp -p "$SSH_APPS_SSHD_CONFIG" "$new" 2>/dev/null; then
        rm -f "$new"
        error "Could not copy ${SSH_APPS_SSHD_CONFIG}"
        return 1
    fi
    if ! { _ssh_apps_strip "$SSH_APPS_SSHD_CONFIG"; echo ""; _ssh_apps_section; } > "$new" 2>/dev/null || [[ ! -s "$new" ]]; then
        rm -f "$new"
        error "Could not prepare the new ${SSH_APPS_SSHD_CONFIG} — nothing changed"
        return 1
    fi
    if cmp -s "$new" "$SSH_APPS_SSHD_CONFIG"; then
        rm -f "$new"
        return 0
    fi
    if ! _ssh_apps_sshd -t -f "$new" >/dev/null 2>&1; then
        rm -f "$new"
        error "sshd rejected the new configuration — nothing changed (check: sshd -t)"
        return 1
    fi
    if ! mv -f "$new" "$SSH_APPS_SSHD_CONFIG" 2>/dev/null; then
        rm -f "$new"
        error "Could not replace ${SSH_APPS_SSHD_CONFIG} — nothing changed"
        return 1
    fi
    # reload, not restart: sessions that are open stay open
    systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null \
        || warn "Could not reload sshd — run: systemctl reload ssh"
    return 0
}

# Does sshd apply the rule to this user? Asked of sshd itself.
#   disabled  from outside: public key only, and only the server's keys;
#             from the server itself: as any other login
#   enabled   the server's keys are accepted next to the app's own
_ssh_apps_enforced() {
    local user="$1" out
    out=$(_ssh_apps_sshd -T -C "user=${user},host=cipi-check,addr=203.0.113.1" 2>/dev/null) || return 1
    grep -qi '^authenticationmethods publickey$' <<< "$out" || return 1
    grep -qi '^authorizedkeysfile none$' <<< "$out" || return 1
    out=$(_ssh_apps_sshd -T -C "user=${user},host=localhost,addr=127.0.0.1" 2>/dev/null) || return 1
    ! grep -qi '^authenticationmethods publickey$' <<< "$out"
}
_ssh_apps_keys_accepted() {
    _ssh_apps_sshd -T -C "user=${1},host=cipi-check,addr=203.0.113.1" 2>/dev/null \
        | grep -qi '^authorizedkeyscommand /usr/local/bin/cipi-ssh-keys'
}

# _ssh_apps_set <user> enabled|disabled
# 0: the state changed · 1: it was already there · 2: the group could not be changed
_ssh_apps_set() {
    local user="$1" want="$2"
    if [[ "$want" == "disabled" ]]; then
        _ssh_apps_in_group "$user" && return 1
        gpasswd -a "$user" "$SSH_APPS_GROUP" >/dev/null 2>&1 \
            || usermod -aG "$SSH_APPS_GROUP" "$user" >/dev/null 2>&1 || true
        _ssh_apps_in_group "$user" || return 2
    else
        _ssh_apps_in_group "$user" || return 1
        gpasswd -d "$user" "$SSH_APPS_GROUP" >/dev/null 2>&1 || true
        _ssh_apps_in_group "$user" && return 2
    fi
    return 0
}

_ssh_apps_list() {
    local json="$1" users u st block=true stale=""
    users=$(_ssh_apps_users)
    _ssh_apps_block_present || block=false

    if [[ "$json" == true ]]; then
        local items="[]"
        while IFS= read -r u; do
            [[ -n "$u" ]] || continue
            st="enabled"
            [[ "$block" == true ]] && _ssh_apps_in_group "$u" && st="disabled"
            items=$(jq -c --arg a "$u" --arg s "$st" '. + [{app: $a, ssh_access: $s}]' <<< "$items")
        done <<< "$users"
        jq -n --arg d "$(_ssh_apps_default)" --argjson apps "$items" '{new_apps: $d, apps: $apps}'
        return 0
    fi

    echo ""
    echo -e "  ${BOLD}App users — SSH / SFTP access from outside${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    if [[ -z "$users" ]]; then
        echo -e "  ${DIM}No apps yet${NC}"
    else
        tbl_start
        tbl_head "APP" "ACCESS"
        while IFS= read -r u; do
            [[ -n "$u" ]] || continue
            if _ssh_apps_in_group "$u"; then
                if [[ "$block" == true ]]; then
                    tbl_row "$u" "${RED}○ disabled${NC}"
                else
                    tbl_row "$u" "${GREEN}● enabled${NC}"
                    stale="${stale} ${u}"
                fi
            else
                tbl_row "$u" "${GREEN}● enabled${NC}"
            fi
        done <<< "$users"
        tbl_print
    fi
    echo ""
    echo -e "  New apps: ${CYAN}$(_ssh_apps_default)${NC}"
    if [[ -n "$stale" ]]; then
        echo -e "  ${YELLOW}Marked as disabled but the sshd rule is missing:${stale} — run: cipi ssh apps disable <app>${NC}"
    fi
    echo -e "  ${DIM}Disabled: the app's password and its own keys open nothing from another machine.${NC}"
    echo -e "  ${DIM}Deploys are not affected (they run over ssh localhost).${NC}"
    if _ssh_apps_section_present; then
        echo -e "  ${DIM}The server's SSH keys (cipi ssh list) log in as any app user, enabled or disabled:${NC}"
        echo -e "  ${DIM}  ssh <app>@<server>${NC}"
    else
        echo -e "  ${YELLOW}The server's SSH keys do not open app users yet — run: cipi ssh apps sync${NC}"
    fi
    echo -e "  ${DIM}Change: cipi ssh apps enable|disable <app> | --all${NC}"
    echo ""
}

_ssh_apps() {
    local action="" target="" all=false json=false a
    for a in "$@"; do
        case "$a" in
            --all)  all=true ;;
            --json) json=true ;;
            -*)     error "Usage: cipi ssh apps [--json] | cipi ssh apps enable|disable <app>|--all | cipi ssh apps sync"; exit 1 ;;
            *)      if [[ -z "$action" ]]; then action="$a"; else target="$a"; fi ;;
        esac
    done
    case "${action:-list}" in
        list)            _ssh_apps_list "$json" ;;
        enable|disable)  _ssh_apps_change "$action" "$target" "$all" ;;
        sync)            _ssh_apps_sync ;;
        *)               error "Usage: cipi ssh apps [--json] | cipi ssh apps enable|disable <app>|--all | cipi ssh apps sync"; exit 1 ;;
    esac
}

# cipi ssh apps sync — write (or rewrite) the section in sshd_config and say
# what sshd now does. The migration to 5.9.0 runs it once on every server.
_ssh_apps_sync() {
    _ssh_apps_ensure_block || exit 1
    local u probe_off="" probe_on=""
    while IFS= read -r u; do
        [[ -n "$u" ]] || continue
        if _ssh_apps_in_group "$u"; then [[ -n "$probe_off" ]] || probe_off="$u"
        else [[ -n "$probe_on" ]] || probe_on="$u"; fi
    done <<< "$(_ssh_apps_users)"
    if [[ -n "$probe_off" ]] && ! _ssh_apps_enforced "$probe_off"; then
        warn "sshd does not apply the rule to '${probe_off}' (access disabled) — check: sshd -T -C user=${probe_off},addr=203.0.113.1"
    fi
    if [[ -n "$probe_on" ]] && ! _ssh_apps_keys_accepted "$probe_on"; then
        warn "sshd does not offer the server's keys to '${probe_on}' — check: sshd -T -C user=${probe_on},addr=203.0.113.1"
    fi
    success "sshd: the server's SSH keys log in as any app user; an app's password and own keys only where its access is enabled"
}

_ssh_apps_change() {
    local action="$1" target="$2" all="$3"
    local want="enabled"; [[ "$action" == "disable" ]] && want="disabled"

    if [[ "$all" == true && -n "$target" ]] || [[ "$all" == false && -z "$target" ]]; then
        error "Usage: cipi ssh apps ${action} <app>   or   cipi ssh apps ${action} --all"
        exit 1
    fi

    local users
    if [[ "$all" == true ]]; then
        users=$(_ssh_apps_users)
    else
        [[ "$target" == "cipi" || "$target" == "root" ]] && { error "'${target}' is not an app user — its keys are managed with: cipi ssh list"; exit 1; }
        app_exists "$target" || { error "App '${target}' not found"; exit 1; }
        id "$target" &>/dev/null || { error "App '${target}' has no system user"; exit 1; }
        users="$target"
    fi

    # Disabling needs the section; enabling only gains from it (the server's keys).
    if [[ "$want" == "disabled" ]]; then
        _ssh_apps_ensure_block || exit 1
    else
        _ssh_apps_ensure_block || true
    fi

    local u changed="" failed="" n=0 rc
    while IFS= read -r u; do
        [[ -n "$u" ]] || continue
        rc=0
        _ssh_apps_set "$u" "$want" || rc=$?
        case "$rc" in
            0) changed="${changed} ${u}"; n=$((n + 1)) ;;
            2) failed="${failed} ${u}" ;;
        esac
    done <<< "$users"
    if [[ -n "$failed" ]]; then
        error "Could not change the group ${SSH_APPS_GROUP} for:${failed} — their access is unchanged"
        [[ "$all" == true ]] || exit 1
    fi

    if [[ "$all" == true ]]; then
        _ssh_apps_set_default "$want"
        success "SSH/SFTP access from outside ${want} for every app user (${n} changed); new apps: ${want}"
    elif [[ "$n" -eq 0 ]]; then
        info "SSH/SFTP access of '${target}' is already ${want}"
    else
        success "SSH/SFTP access from outside ${want} for '${target}'"
    fi

    if [[ "$want" == "disabled" ]]; then
        # Ask sshd itself, for one of the users, whether the rule bites.
        local probe="${users%%$'\n'*}"
        if [[ -n "$probe" ]] && ! _ssh_apps_enforced "$probe"; then
            warn "sshd does not apply the rule to '${probe}' — check the Match block at the end of ${SSH_APPS_SSHD_CONFIG} (sshd -T -C user=${probe},addr=203.0.113.1)"
        fi
        echo -e "  ${DIM}Deploys keep working (ssh localhost). Sessions already open stay open until they close.${NC}"
        echo -e "  ${DIM}The server's SSH keys (cipi ssh list) still log in as the app user.${NC}"
    fi

    if [[ "$n" -gt 0 || "$all" == true ]]; then
        local who="${changed# }"
        [[ "$all" == true ]] && who="all app users (${n} changed)"
        log_action "SSH APPS ${action}: ${who}"
        cipi_notify \
            "Cipi app SSH access ${want}: ${who} on $(hostname)" \
            "SSH/SFTP access from outside was ${want}.\n\nServer: $(hostname)\nApp users: ${who}\nNew apps: $(_ssh_apps_default)\nTime: $(notify_now)" \
            app_ssh_access
    fi
}

# ── cipi ssh hardening ───────────────────────────────────────
#
# How far SSH is locked down. The installer asks (setup.sh):
#   high  root cannot log in over SSH, passwords are off, the cipi user with a
#         key is the only way in. The default, and what every server
#         installed before the question got.
#   low   SSH was left as the server had it: Cipi added the cipi user and the
#         rules for app users, and took no login away.
# The level goes one way. `cipi ssh hardening high` raises a low server to
# what the installer does for high; nothing here lowers one — a server is
# made less strict by whoever edits its sshd_config, not by a command of
# Cipi's that could be run by mistake, or by someone who got as far as sudo.

[[ -z "${SSH_HARDENING_CONFIG:-}" ]] && readonly SSH_HARDENING_CONFIG="/etc/ssh/sshd_config"

# The level on record: low only where the installer wrote it.
_ssh_hardening_level() {
    local l
    l=$(vault_read server.json 2>/dev/null | jq -r '.ssh_hardening // "high"' 2>/dev/null || true)
    [[ "$l" == "low" ]] && echo low || echo high
}

# What sshd applies ([-f <file>] sshd -T), whatever the record says.
_ssh_hardening_effective() {   # <keyword, lowercase> [config file]
    local out
    if [[ -n "${2:-}" ]]; then out=$(_ssh_apps_sshd -T -f "$2" 2>/dev/null) || out=""
    else out=$(_ssh_apps_sshd -T 2>/dev/null) || out=""; fi
    awk -v k="$1" '$1 == k { $1 = ""; sub(/^ /, ""); print; exit }' <<< "$out"
}

_ssh_hardening_keys() {   # how many keys open the cipi user
    [[ -s "$AUTHORIZED_KEYS" ]] || { echo 0; return 0; }
    grep -cE '^(ssh-(rsa|ed25519)|ecdsa-sha2-[^ ]+|sk-[^ ]+) ' "$AUTHORIZED_KEYS" 2>/dev/null || true
}

# Is sshd as strict as high asks? Read from what it applies.
_ssh_hardening_is_high() {   # [config file]
    [[ "$(_ssh_hardening_effective permitrootlogin "${1:-}")" == "no" ]] || return 1
    [[ "$(_ssh_hardening_effective passwordauthentication "${1:-}")" == "no" ]] || return 1
    local g; g=" $(_ssh_hardening_effective allowgroups "${1:-}") "
    [[ "$g" == *" cipi-ssh "* && "$g" == *" cipi-apps "* ]] || return 1
    return 0
}

_ssh_hardening() {
    local sub="${1:-status}"
    case "$sub" in
        status|show|--json) _ssh_hardening_status "$@" ;;
        high)   shift || true; _ssh_hardening_raise "$@" ;;
        low)
            error "The hardening of a server is raised, not lowered"
            echo -e "  ${DIM}Low is a choice of the installer (SSH_HARDENING=low), for a server whose SSH is not Cipi's to decide.${NC}"
            echo -e "  ${DIM}To open SSH up on this one, edit ${SSH_HARDENING_CONFIG} yourself: it is your server.${NC}"
            exit 1 ;;
        *) error "Use: cipi ssh hardening [status [--json]] | high [--yes]"; exit 1 ;;
    esac
}

_ssh_hardening_status() {
    parse_args "$@"
    local level root pass groups keys strict=false
    level=$(_ssh_hardening_level)
    root=$(_ssh_hardening_effective permitrootlogin); pass=$(_ssh_hardening_effective passwordauthentication)
    groups=$(_ssh_hardening_effective allowgroups); keys=$(_ssh_hardening_keys)
    _ssh_hardening_is_high && strict=true
    if [[ "${ARG_json:-}" == "true" || "${1:-}" == "--json" ]]; then
        jq -n --arg level "$level" --arg root "$root" --arg pass "$pass" --arg groups "$groups" --argjson keys "${keys:-0}" --argjson strict "$strict" \
            '{level: $level, enforced: $strict,
              permit_root_login: (if $root == "" then null else $root end),
              password_authentication: (if $pass == "" then null else $pass end),
              allow_groups: ($groups | split(" ") | map(select(. != ""))), keys: $keys}'
        return 0
    fi
    printf "  %-16s ${CYAN}%s${NC}\n" "Level" "$level$([[ "$level" == "low" ]] && echo "  — SSH as this server had it (raise: cipi ssh hardening high)")"
    printf "  %-16s ${CYAN}%s${NC}\n" "Root login" "${root:-?}"
    printf "  %-16s ${CYAN}%s${NC}\n" "Passwords" "${pass:-?}$([[ "$pass" == "no" ]] && echo "  (app users with SSH access enabled excepted)")"
    printf "  %-16s ${CYAN}%s${NC}\n" "Who may log in" "${groups:-anyone with an account}$([[ -n "$groups" ]] && echo "  (AllowGroups)")"
    printf "  %-16s ${CYAN}%s${NC}\n" "Keys" "${keys:-0} on the cipi user (cipi ssh list)"
    if [[ "$level" == "high" && "$strict" != true ]]; then
        warn "The level on record is high and sshd applies less: something changed ${SSH_HARDENING_CONFIG} (or a file in /etc/ssh/sshd_config.d comes first). Apply it again: cipi ssh hardening high"
    fi
    return 0
}

# The global part of sshd_config with high's settings: each one replaced where
# it is (commented or not), written before the first Match where it is not —
# after it a line would belong to that Match — and AllowUsers taken out, as
# the installer does. Match blocks, Cipi's included, are copied as they are.
_ssh_hardening_config() {   # <sshd_config> → the new file, on stdout
    awk -v SET='PermitRootLogin=no
PasswordAuthentication=no
PubkeyAuthentication=yes
PermitEmptyPasswords=no
MaxAuthTries=3
LoginGraceTime=20
X11Forwarding=no
AllowGroups=cipi-ssh cipi-apps
ExposeAuthInfo=yes' '
        BEGIN {
            n = split(SET, kv, "\n")
            for (i = 1; i <= n; i++) { eq = index(kv[i], "="); k = substr(kv[i], 1, eq - 1); order[i] = tolower(k); want[tolower(k)] = k " " substr(kv[i], eq + 1) }
        }
        function flush(   i) { for (i = 1; i <= n; i++) if (!(order[i] in done)) { print want[order[i]]; done[order[i]] = 1 } }
        {
            # The global part ends at the first Match, or at the header of
            # the section for app users, which cipi ssh apps sync rewrites whole.
            if (!inmatch && ($0 ~ /^[[:space:]]*[Mm][Aa][Tt][Cc][Hh][[:space:]]/ || $0 ~ /^# >>> cipi ssh apps/)) { flush(); inmatch = 1 }
            if (!inmatch) {
                line = $0; sub(/^[[:space:]]*#*[[:space:]]*/, "", line); split(line, w, /[[:space:]]+/); k = tolower(w[1])
                if (k in want) { if (!(k in done)) { print want[k]; done[k] = 1 }; next }
                if (k == "allowusers" && $0 !~ /^[[:space:]]*#/) next
            }
            print
        }
        END { if (!inmatch) flush() }
    ' "$1"
}

_ssh_hardening_raise() {
    parse_args "$@"
    local cfg="$SSH_HARDENING_CONFIG" keys new level
    [[ -f "$cfg" ]] || { error "${cfg} not found"; exit 1; }
    level=$(_ssh_hardening_level)
    if [[ "$level" == "high" ]] && _ssh_hardening_is_high; then
        success "SSH hardening is high already: root cannot log in over SSH, passwords are off"
        return 0
    fi
    # With root login and passwords off, a key of the cipi user is the way in.
    keys=$(_ssh_hardening_keys)
    if [[ ! "$keys" =~ ^[0-9]+$ || "$keys" -lt 1 ]]; then
        error "The cipi user has no SSH key: with root login and passwords off, nobody could log in"
        echo -e "  ${DIM}Add yours first, then run this again: cipi ssh add \"ssh-ed25519 AAAA… you@machine\"${NC}"
        exit 1
    fi

    new=$(mktemp "${cfg}.XXXXXX" 2>/dev/null) || new=""
    [[ -n "$new" ]] || { error "Could not create a working copy of ${cfg}"; exit 1; }
    if ! cp -p "$cfg" "$new" 2>/dev/null || ! _ssh_hardening_config "$cfg" > "$new" 2>/dev/null || [[ ! -s "$new" ]]; then
        rm -f "$new"; error "Could not prepare the new ${cfg} — nothing changed"; exit 1
    fi
    if ! _ssh_apps_sshd -t -f "$new" >/dev/null 2>&1; then
        rm -f "$new"; error "sshd rejected the new configuration — nothing changed (check: sshd -t)"; exit 1
    fi
    # sshd takes the first value it reads, and the files of sshd_config.d are
    # read before the rest: one of them that says otherwise would leave the
    # level high on record and low in fact.
    if ! _ssh_hardening_is_high "$new"; then
        rm -f "$new"
        error "sshd would not apply it: a setting read before ${cfg} says otherwise — nothing changed"
        local f
        f=$(grep -rliE '^[[:space:]]*(PermitRootLogin|PasswordAuthentication|AllowGroups|AllowUsers)[[:space:]]' /etc/ssh/sshd_config.d 2>/dev/null | paste -sd' ' - || true)
        echo -e "  ${DIM}Look at: ${f:-the Include lines of ${cfg}} — take PermitRootLogin, PasswordAuthentication and AllowGroups out of there, then run this again.${NC}"
        exit 1
    fi

    echo ""
    echo -e "  ${BOLD}SSH hardening → high${NC}"
    echo -e "  Root:        ${RED}no SSH login${NC} — ssh cipi@<server>, then su root (or sudo cipi …)"
    echo -e "  Passwords:   ${RED}off${NC} for SSH — app users with SSH access enabled excepted"
    echo -e "  Who:         the cipi user (${keys} key$([[ "$keys" == 1 ]] || echo s)) and the app users; any other account loses its SSH login"
    echo -e "  ${YELLOW}Keep this session open, and try a new one — ssh cipi@<server> — before you close it.${NC}"
    echo ""
    if [[ "${ARG_yes:-}" != "true" ]]; then
        confirm_yes "Apply?" || { rm -f "$new"; info "Nothing changed"; return 0; }
    fi

    cp -p "$cfg" "${cfg}.bak.$(date +%s)" 2>/dev/null || true
    if ! mv -f "$new" "$cfg" 2>/dev/null; then
        rm -f "$new"; error "Could not replace ${cfg} — nothing changed"; exit 1
    fi
    # reload, not restart: sessions that are open stay open
    systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null \
        || warn "Could not reload sshd — run: systemctl reload ssh"

    # server.json holds the server's passwords: read whole, checked, written back.
    local sj
    if sj=$(vault_read server.json 2>/dev/null) && sj=$(jq '.ssh_hardening = "high"' <<< "$sj" 2>/dev/null) \
       && jq -e 'type == "object" and length > 0' <<< "$sj" >/dev/null 2>&1; then
        printf '%s\n' "$sj" | vault_write server.json
    else
        warn "Could not update server.json — sshd is hardened, the level on record is not: run this again"
    fi
    log_action "SSH HARDENING: high"
    success "SSH hardening: high — root login and passwords are off, the cipi user is the way in"
    if [[ -z "$(vault_read server.json 2>/dev/null | jq -r '.root_password // empty' 2>/dev/null || true)" ]]; then
        echo -e "  ${DIM}Root keeps the password it had, which Cipi does not know. One that Cipi keeps with the others: cipi reset root-password${NC}"
    fi
}
