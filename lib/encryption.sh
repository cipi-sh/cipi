#!/bin/bash
#############################################
# Cipi — encryption at rest: the apps, the databases and the logs on a volume that is unreadable without its key
#
#   cipi encryption [status] [--json]
#   cipi encryption check [--size=<N>G | --device=/dev/…] [--only=apps,db,logs]
#                                         can this server do it, how much room it takes, what it would move
#   cipi encryption enable --size=<N>G | --device=/dev/…  [--key=keyfile|passphrase] [--only=apps,db,logs] [--yes]
#   cipi encryption unlock                after a reboot, when the key is a passphrase
#   cipi encryption lock                  stop what uses the data, and close the volume
#   cipi encryption mount                 the data back in its places (what the boot runs)
#   cipi encryption passphrase            add a passphrase next to the key file (a way in if the file is lost)
#   cipi encryption grow --size=<N>G      a bigger volume (file-backed), with everything running
#   cipi encryption finish [--yes]        delete the unencrypted copies kept by enable
#   cipi encryption disable [--yes]       the data back on the plain disk
#   cipi encryption benchmark             how fast this CPU encrypts
#
# One LUKS2 volume (AES-XTS, the CPU's own AES instructions), an ext4 file
# system in it, and each place that holds data — an app's home, the
# databases' folders, the apps' logs — mounted from it over the path it
# always had (a bind mount). Nothing above the file system changes: the same
# paths, the same owners, modes, ACLs and extended attributes, copied as they
# are. A program never knows.
#
# The volume is a file on the server's disk (--size) or a disk of its own
# (--device: an attached volume, emptied). The key:
#   keyfile     kept on the server's own disk (/etc/cipi/encryption.key): the
#               server restarts by itself. It protects the volume wherever it
#               goes without that disk — a detached or re-sold volume, its
#               snapshots and backups — not a copy of the whole server.
#   passphrase  kept by you. After a reboot the apps and the databases wait
#               for `cipi encryption unlock`; SSH, the panel and nginx are up.
#
# The SSH user's home (/home/cipi) is never on the volume: with it locked,
# the server is still reached. enable copies, checks the copy, and only then
# puts the volume in place — the plain copies are kept until `finish`.
# enable, unlock, lock, passphrase and disable are for a shell on the server:
# a disk's key does not go through a panel.
#############################################

[[ -z "${ENC_STATE:-}" ]]    && readonly ENC_STATE="${CIPI_CONFIG:-/etc/cipi}/encryption.json"
[[ -z "${ENC_KEYFILE:-}" ]]  && readonly ENC_KEYFILE="${CIPI_CONFIG:-/etc/cipi}/encryption.key"
[[ -z "${ENC_NAME:-}" ]]     && readonly ENC_NAME="cipi-data"
[[ -z "${ENC_MOUNT:-}" ]]    && readonly ENC_MOUNT="/srv/cipi-encrypted"
[[ -z "${ENC_IMAGE:-}" ]]    && readonly ENC_IMAGE="/var/lib/cipi-encrypted.img"
[[ -z "${ENC_PLAIN:-}" ]]    && readonly ENC_PLAIN="/var/lib/cipi-plain"
[[ -z "${ENC_CRYPTTAB:-}" ]] && readonly ENC_CRYPTTAB="/etc/crypttab"
[[ -z "${ENC_FSTAB:-}" ]]    && readonly ENC_FSTAB="/etc/fstab"
[[ -z "${ENC_UNIT_DIR:-}" ]] && readonly ENC_UNIT_DIR="/etc/systemd/system"
[[ -z "${ENC_HOME:-}" ]]     && readonly ENC_HOME="/home"
[[ -z "${ENC_DB_DIRS:-}" ]]  && readonly ENC_DB_DIRS="/var/lib/mysql /var/lib/postgresql /var/lib/valkey"
[[ -z "${ENC_LOG_DIRS:-}" ]] && readonly ENC_LOG_DIRS="/var/log/cipi-apps"
[[ -z "${ENC_MAPPER:-}" ]]   && readonly ENC_MAPPER="/dev/mapper"
[[ -z "${ENC_MIN_BYTES:-}" ]] && readonly ENC_MIN_BYTES=1073741824
readonly ENC_UNIT="cipi-encryption-mounts.service"

_enc_state() { if [[ -s "$ENC_STATE" ]]; then jq -c . "$ENC_STATE" 2>/dev/null || echo '{}'; else echo '{}'; fi; }
encryption_enabled() { [[ "$(_enc_state | jq -r '.enabled // false')" == true ]]; }
_enc_save() {   # <state json>
    mkdir -p "$(dirname "$ENC_STATE")"
    printf '%s\n' "$1" | jq . > "${ENC_STATE}.tmp" && chmod 600 "${ENC_STATE}.tmp" && mv -f "${ENC_STATE}.tmp" "$ENC_STATE"
}
_enc_open() { [[ -e "${ENC_MAPPER}/${ENC_NAME}" ]]; }
_enc_mounted() { mountpoint -q "$ENC_MOUNT" 2>/dev/null; }
_enc_bytes() {   # 20G, 512M, 2T → bytes
    local v="${1^^}" n
    [[ "$v" =~ ^([0-9]{1,6})([MGT])B?$ ]] || return 1
    n="${BASH_REMATCH[1]}"
    case "${BASH_REMATCH[2]}" in M) echo $(( n * 1048576 )) ;; G) echo $(( n * 1073741824 )) ;; T) echo $(( n * 1099511627776 )) ;; esac
}
_enc_human() { awk -v b="${1:-0}" 'BEGIN { if (b >= 1073741824) printf "%.1fG", b / 1073741824; else printf "%dM", b / 1048576 }'; }
_enc_du() { local b; b=$(du -sxB1 "$1" 2>/dev/null | awk '{ print $1 }' || true); echo "${b:-0}"; }

# The places that hold data: "<group>\t<path>\t<folder on the volume>", one per line.
_enc_paths() {   # <groups, comma separated>
    local groups=",$1," a p
    if [[ "$groups" == *,apps,* ]]; then
        while IFS= read -r a; do
            [[ "$a" =~ ^[a-z][a-z0-9]{2,31}$ && -d "${ENC_HOME}/${a}" ]] && printf 'apps\t%s\t%s\n' "${ENC_HOME}/${a}" "home/${a}"
        done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]?' 2>/dev/null || true)
    fi
    if [[ "$groups" == *,db,* ]]; then for p in $ENC_DB_DIRS; do [[ -d "$p" ]] && printf 'db\t%s\t%s\n' "$p" "data${p}"; done; fi
    if [[ "$groups" == *,logs,* ]]; then for p in $ENC_LOG_DIRS; do [[ -d "$p" ]] && printf 'logs\t%s\t%s\n' "$p" "data${p}"; done; fi
    return 0
}
_enc_groups_ok() { local g; for g in ${1//,/ }; do [[ "$g" == apps || "$g" == db || "$g" == logs ]] || return 1; done; [[ -n "$1" ]]; }

# What reads and writes the data, running now: stopped for a move, started after.
_enc_services() {
    systemctl list-units --type=service --state=active --plain --no-legend 2>/dev/null | awk '{ print $1 }' \
        | grep -E '^(php[0-9.]+-fpm|mariadb|mysql|postgresql(@.+)?|valkey.*|redis.*|supervisor|frankenphp.*)\.service$' || true
}
# The same, installed: they wait for the data at boot.
_enc_units_installed() {
    systemctl list-unit-files --type=service --plain --no-legend 2>/dev/null | awk '{ print $1 }' \
        | grep -E '^(php[0-9.]+-fpm|mariadb|mysql|postgresql|valkey-server|supervisor)\.service$' || true
}
_enc_stop() { local u; for u in "$@"; do systemctl stop "$u" >/dev/null 2>&1 || true; done; }
_enc_start() { local u bad=""; for u in "$@"; do systemctl start "$u" >/dev/null 2>&1 || bad+=" ${u}"; done; [[ -z "$bad" ]] || warn "Did not start:${bad} — systemctl status <unit>"; return 0; }

# ── boot: crypttab, fstab, the unit that puts the data in its places ─────
_enc_boot_write() {   # <state>
    local st="$1" src key opts fs u d
    src=$(jq -r 'if .backing == "device" then "UUID=" + .uuid else .device end' <<< "$st"); key=$(jq -r '.key' <<< "$st")
    _enc_boot_remove
    if [[ "$key" == keyfile ]]; then opts="luks,discard,nofail"; fs="defaults,noatime,nofail,x-systemd.device-timeout=15s"
    else opts="luks,discard,noauto"; fs="defaults,noatime,nofail,noauto"; fi
    printf '%s\n' "# cipi-encryption — written by Cipi (cipi encryption)" "${ENC_NAME} ${src} $([[ "$key" == keyfile ]] && echo "$ENC_KEYFILE" || echo none) ${opts}" "# cipi-encryption-end" >> "$ENC_CRYPTTAB"
    printf '%s\n' "# cipi-encryption — written by Cipi (cipi encryption)" "${ENC_MAPPER}/${ENC_NAME} ${ENC_MOUNT} ext4 ${fs} 0 2" "# cipi-encryption-end" >> "$ENC_FSTAB"
    mkdir -p "$ENC_UNIT_DIR"
    printf '%s\n' "[Unit]" "Description=Cipi — the encrypted data in its places (cipi encryption)" "After=local-fs.target" \
        "$([[ "$key" == keyfile ]] && echo "RequiresMountsFor=${ENC_MOUNT}" || echo "# passphrase: the volume is opened by hand — cipi encryption unlock")" "" \
        "[Service]" "Type=oneshot" "RemainAfterExit=yes" "ExecStart=/usr/local/bin/cipi encryption mount --boot" "" "[Install]" "WantedBy=multi-user.target" > "${ENC_UNIT_DIR}/${ENC_UNIT}"
    printf '%s\n' "[Unit]" "Description=Cipi — the folders nginx logs into, while the encrypted volume is locked (cipi encryption)" "Before=nginx.service" "After=local-fs.target" "" \
        "[Service]" "Type=oneshot" "ExecStart=/usr/local/bin/cipi encryption skeleton" "" "[Install]" "WantedBy=multi-user.target" > "${ENC_UNIT_DIR}/cipi-encryption-skeleton.service"
    # What uses the data starts after it is there, and not without it.
    while IFS= read -r u; do
        [[ -n "$u" ]] || continue
        d="${ENC_UNIT_DIR}/${u}.d"; mkdir -p "$d"
        printf '%s\n' "# Written by Cipi (cipi encryption): this service's data is on the encrypted volume." "[Unit]" "Requires=${ENC_UNIT}" "After=${ENC_UNIT}" > "${d}/cipi-encryption.conf"
    done < <(_enc_units_installed)
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl enable "$ENC_UNIT" cipi-encryption-skeleton.service >/dev/null 2>&1 || true
}
_enc_boot_remove() {
    local f
    for f in "$ENC_CRYPTTAB" "$ENC_FSTAB"; do
        [[ -f "$f" ]] && grep -q '^# cipi-encryption ' "$f" && sed -i '/^# cipi-encryption /,/^# cipi-encryption-end$/d' "$f"
    done
    systemctl disable "$ENC_UNIT" cipi-encryption-skeleton.service >/dev/null 2>&1 || true
    rm -f "${ENC_UNIT_DIR}/${ENC_UNIT}" "${ENC_UNIT_DIR}/cipi-encryption-skeleton.service" "${ENC_UNIT_DIR}"/*.service.d/cipi-encryption.conf 2>/dev/null || true
    return 0
}

# ── one place: onto the volume, and back ─────────────────────────
# Where the plain copy of a path is kept: next to Cipi's own, when that is the
# same disk (a rename, instant); else next to the path itself.
_enc_plain_of() {   # <path>
    mkdir -p "$ENC_PLAIN" 2>/dev/null || true
    if [[ "$(stat -c %d "$(dirname "$1")" 2>/dev/null)" == "$(stat -c %d "$ENC_PLAIN" 2>/dev/null)" ]]; then echo "${ENC_PLAIN}/$(printf '%s' "${1#/}" | tr '/' '_')"
    else echo "${1}.cipi-plain"; fi
}

# Copy, check the copy, keep the original aside, mount the volume's folder in its place.
_enc_adopt() {   # <path> <folder on the volume> → 0, or 1 with nothing changed for that path
    local path="$1" dst="${ENC_MOUNT}/$2" plain diff
    [[ -d "$path" ]] || return 1
    mountpoint -q "$path" 2>/dev/null && { warn "${path} is already a mount: left as it is"; return 1; }
    mkdir -p "$dst" || return 1
    rsync -aHAXS --numeric-ids "${path}/" "${dst}/" < /dev/null || { error "The copy of ${path} did not finish"; return 1; }
    diff=$(rsync -aHAXSn --numeric-ids --delete --itemize-changes "${path}/" "${dst}/" 2>/dev/null < /dev/null | grep -v '^\.[dfL]\.\.t\.\.\.\.\.\.' | head -n 5 || true)
    if [[ -n "$diff" ]]; then error "The copy of ${path} is not the same as the original — nothing moved"; printf '%s\n' "$diff" | sed 's/^/  /' >&2; return 1; fi
    chown --reference="$path" "$dst" && chmod --reference="$path" "$dst" || return 1
    plain=$(_enc_plain_of "$path")
    [[ ! -e "$plain" ]] || { error "${plain} is in the way (a copy kept by an earlier run): cipi encryption finish, or move it"; return 1; }
    mv "$path" "$plain" || return 1
    if ! { mkdir "$path" && chown --reference="$plain" "$path" && chmod --reference="$plain" "$path"; }; then
        rmdir "$path" 2>/dev/null || true; mv "$plain" "$path"
        error "Could not make ${path} again — it is back as it was"; return 1
    fi
    # The logs' folders stay under the mount, empty: with the volume locked
    # nginx still finds where each app's log goes, and starts.
    [[ "${3:-}" == logs ]] && { rsync -aAX -f '+ */' -f '- *' "${plain}/" "${path}/" < /dev/null 2>/dev/null || true; }
    if ! mount --bind "$dst" "$path"; then
        _enc_clear_underlay "$path" "$plain" || true; mv "$plain" "$path"
        error "Could not mount the volume's copy over ${path} — it is back as it was"; return 1
    fi
    return 0
}

# Is this path on the server's own disk, with nothing mounted on it? The
# volume is another device than the folder that holds the path: a path that
# shows the volume's content is never taken for what lies under it.
_enc_on_plain_disk() {   # <path>
    [[ -d "$1" ]] || return 1
    mountpoint -q "$1" 2>/dev/null && return 1
    [[ "$(stat -c %d "$1" 2>/dev/null)" == "$(stat -c %d "$(dirname "$1")" 2>/dev/null)" ]]
}
# What lies under a mount once it is gone — the empty folders kept for the
# logs, and what nginx wrote there while the volume was locked — joins the
# plain copy, and the path is free again. 1 when the path is not free.
_enc_clear_underlay() {   # <path> <plain copy>
    local path="$1" plain="$2"
    [[ -e "$path" ]] || return 0
    _enc_on_plain_disk "$path" || return 1
    find "$path" -xdev -depth -type d -empty -delete 2>/dev/null || true
    [[ -e "$path" ]] || return 0
    # A log nginx wrote there while the volume was locked is added to the
    # log of the same name; a file that has no namesake is kept as it is.
    local f
    while IFS= read -r -d '' f; do
        [[ -f "${plain}/${f}" && ! -L "${plain}/${f}" ]] && cat "${path}/${f}" >> "${plain}/${f}" 2>/dev/null || true
    done < <(cd "$path" && find . -xdev -type f -print0 2>/dev/null)
    rsync -aAX --ignore-existing "${path}/" "${plain}/" < /dev/null 2>/dev/null || return 1
    _enc_on_plain_disk "$path" || return 1
    find "$path" -xdev -depth -delete 2>/dev/null || true
    [[ ! -e "$path" ]]
}

# With the volume locked: the folders nginx writes each app's log into. They
# are under the mount once it is unlocked, and nginx is told to open its logs again.
encryption_skeleton() {
    local st p a; st=$(_enc_state)
    [[ "$(jq -r '.enabled // false' <<< "$st")" == true ]] || return 0
    while IFS= read -r p; do
        [[ -n "$p" ]] || continue
        mountpoint -q "$p" 2>/dev/null && continue
        mkdir -p "$p" 2>/dev/null || true
        [[ "$p" == /var/log/cipi-apps ]] || continue
        while IFS= read -r a; do
            [[ "$a" =~ ^[a-z][a-z0-9]{2,31}$ ]] && declare -f app_log_dir_ensure >/dev/null 2>&1 && { app_log_dir_ensure "$a" || true; }
        done < <(vault_read apps.json 2>/dev/null | jq -r 'keys[]?' 2>/dev/null || true)
    done < <(jq -r '.paths[]? | select(.group == "logs") | .path' <<< "$st")
    return 0
}
_enc_nginx_reopen() { nginx -s reopen >/dev/null 2>&1 || true; }

# The opposite: the plain copy back in its place (the one kept, or what the volume holds now).
_enc_release() {   # <path> <folder on the volume> <copy back: true|false>
    local path="$1" src="${ENC_MOUNT}/$2" plain; plain=$(_enc_plain_of "$path")
    if [[ "$3" == true ]]; then
        mkdir -p "$plain" && rsync -aHAXS --numeric-ids --delete "${src}/" "${plain}/" < /dev/null || { error "Could not copy ${path} back from the volume"; return 1; }
        chown --reference="$src" "$plain" && chmod --reference="$src" "$plain" || true
    fi
    [[ -d "$plain" ]] || { error "No plain copy of ${path} to put back"; return 1; }
    mountpoint -q "$path" 2>/dev/null && { umount "$path" || umount -l "$path" || return 1; }
    _enc_clear_underlay "$path" "$plain" || { error "${path} could not be freed under the mount — left as it is (the plain copy is ${plain})"; return 1; }
    mv "$plain" "$path"
}

# ── status, check ────────────────────────────────────────────────
encryption_status_json() {
    local st open=false mounted=false total=0 used=0 aes=false n=0 kept=0 p plain
    st=$(_enc_state)
    _enc_open && open=true; _enc_mounted && mounted=true
    grep -qm1 -w aes /proc/cpuinfo 2>/dev/null && aes=true
    if [[ "$mounted" == true ]]; then read -r total used < <(df -B1 --output=size,used "$ENC_MOUNT" 2>/dev/null | tail -n 1) || true; fi
    while IFS= read -r p; do
        [[ -n "$p" ]] || continue
        mountpoint -q "$p" 2>/dev/null && n=$((n + 1))
        plain=$(_enc_plain_of "$p"); [[ -e "$plain" ]] && kept=$((kept + 1))
    done < <(jq -r '.paths[]?.path' <<< "$st")
    jq -n -c --argjson st "$st" --argjson open "$open" --argjson mounted "$mounted" --argjson total "${total:-0}" --argjson used "${used:-0}" --argjson aes "$aes" --argjson n "$n" --argjson kept "$kept" '
        { enabled: ($st.enabled // false), backing: ($st.backing // null), device: ($st.device // null), key: ($st.key // null),
          cipher: ($st.cipher // null), groups: ($st.groups // []), unlocked: ($open and $mounted),
          paths: (($st.paths // []) | length), mounted_paths: $n, plain_copies: $kept,
          size_bytes: $total, used_bytes: $used, cpu_aes: $aes, created_at: ($st.created_at // null),
          apps: [($st.paths // [])[] | select(.group == "apps") | (.path | split("/") | last)] }'
}

_enc_status() {
    local j; j=$(encryption_status_json)
    if [[ " $* " == *" --json "* ]]; then jq . <<< "$j"; return 0; fi
    echo -e "\n${BOLD}Encryption at rest${NC}"
    if [[ "$(jq -r '.enabled' <<< "$j")" != true ]]; then
        printf "  %-10s %s\n" "State" "off — the apps, the databases and the logs are on the plain disk"
        printf "  %-10s %s\n" "CPU" "$(jq -r 'if .cpu_aes then "has AES instructions: encryption costs little" else "no AES instructions: encryption would be slow here" end' <<< "$j")"
        echo -e "\n  ${DIM}What it would take:${NC} ${CYAN}cipi encryption check --size=40G${NC}\n"; return 0
    fi
    printf "  %-10s %b\n" "State" "$(jq -r 'if .unlocked then "on, unlocked" else "LOCKED" end' <<< "$j" | sed "s/LOCKED/${YELLOW}locked — the apps and the databases wait: cipi encryption unlock${NC}/")"
    printf "  %-10s %s\n" "Volume" "$(jq -r '.device + " (" + .backing + ", " + .cipher + ")"' <<< "$j")"
    printf "  %-10s %s\n" "Key" "$(jq -r 'if .key == "keyfile" then "a file on this server ('"$ENC_KEYFILE"'): it unlocks by itself at boot" else "a passphrase: after a reboot, cipi encryption unlock" end' <<< "$j")"
    [[ "$(jq -r '.unlocked' <<< "$j")" == true ]] && printf "  %-10s %s\n" "Room" "$(_enc_human "$(jq -r '.used_bytes' <<< "$j")") of $(_enc_human "$(jq -r '.size_bytes' <<< "$j")") used"
    printf "  %-10s %s\n" "On it" "$(jq -r '"\(.mounted_paths) of \(.paths) places (" + (.groups | join(", ")) + ")"' <<< "$j")"
    [[ "$(jq -r '.plain_copies' <<< "$j")" == 0 ]] || printf "  %-10s %b\n" "Kept" "${YELLOW}$(jq -r '.plain_copies' <<< "$j") unencrypted copies from before${NC} — once all is well: cipi encryption finish"
    echo ""
}

# What enable would do, and whether it can: prints the plan, 1 when it cannot.
_enc_plan() {   # <size|""> <device|""> <groups> → sets ENC_PLAN_BYTES
    local size="$1" dev="$2" groups="$3" need=0 b g p s ok=0 free vol
    echo -e "\n${BOLD}Encryption at rest — what it takes${NC}"
    if grep -qm1 -w aes /proc/cpuinfo 2>/dev/null; then echo -e "  ${GREEN}✓${NC} The CPU has AES instructions: a few percent on disk-heavy work, nothing a visitor sees"
    else echo -e "  ${YELLOW}!${NC} The CPU has no AES instructions: every read and write would be slow — think twice"; fi
    command -v cryptsetup >/dev/null 2>&1 && echo -e "  ${GREEN}✓${NC} cryptsetup is installed" || echo -e "  ${DIM}·${NC} cryptsetup is not installed: enable installs it (apt)"
    command -v rsync >/dev/null 2>&1 || { echo -e "  ${RED}✗${NC} rsync is not installed"; ok=1; }
    echo ""
    while IFS=$'\t' read -r g p s; do
        [[ -n "$p" ]] || continue
        b=$(_enc_du "$p"); need=$((need + b))
        printf "  %-6s %-34s %s\n" "$g" "$p" "$(_enc_human "$b")"
    done < <(_enc_paths "$groups")
    (( need > 0 )) || { echo "  Nothing to move for: ${groups}"; }
    ENC_PLAN_BYTES="$need"
    echo -e "\n  Data to move: $(_enc_human "$need") — the volume should be at least $(_enc_human $(( need * 13 / 10 + 1073741824 ))) (room to grow)"
    if [[ -n "$dev" ]]; then
        if [[ ! -b "$dev" ]]; then echo -e "  ${RED}✗${NC} ${dev} is not a disk"; ok=1
        else
            vol=$(blockdev --getsize64 "$dev" 2>/dev/null || echo 0)
            findmnt -rn -S "$dev" >/dev/null 2>&1 && { echo -e "  ${RED}✗${NC} ${dev} is mounted: it is in use"; ok=1; }
            [[ -z "$(lsblk -nro NAME "$dev" 2>/dev/null | sed 1d)" ]] || { echo -e "  ${RED}✗${NC} ${dev} has partitions: give an empty disk"; ok=1; }
            [[ -z "$(blkid -o value -s TYPE "$dev" 2>/dev/null || true)" ]] || { echo -e "  ${RED}✗${NC} ${dev} holds a $(blkid -o value -s TYPE "$dev") file system: empty it first (wipefs -a ${dev}) — Cipi does not erase a disk that holds something"; ok=1; }
            (( vol >= need * 11 / 10 )) && echo -e "  ${GREEN}✓${NC} ${dev}: $(_enc_human "$vol")" || { echo -e "  ${RED}✗${NC} ${dev} is $(_enc_human "$vol"): too small"; ok=1; }
        fi
    elif [[ -n "$size" ]]; then
        vol=$(_enc_bytes "$size") || { echo -e "  ${RED}✗${NC} --size is a number and a unit: 40G, 500G, 2T"; return 1; }
        free=$(df -B1 --output=avail "$(dirname "$ENC_IMAGE")" 2>/dev/null | tail -n 1 | tr -d ' ' || echo 0)
        (( vol >= need * 11 / 10 )) || { echo -e "  ${RED}✗${NC} ${size} is too small for $(_enc_human "$need") of data"; ok=1; }
        (( vol >= ENC_MIN_BYTES )) || { echo -e "  ${RED}✗${NC} ${size} is too small: a volume is at least $(_enc_human "$ENC_MIN_BYTES")"; ok=1; }
        # The plain copies stay until finish: the disk holds the data twice for a while.
        (( free >= vol + 1073741824 )) && echo -e "  ${GREEN}✓${NC} ${size} as a file on this disk ($(_enc_human "$free") free; the plain copies stay until cipi encryption finish)" \
            || { echo -e "  ${RED}✗${NC} Not enough room on this disk for a ${size} file ($(_enc_human "$free") free): a smaller --size, or an attached disk (--device=)"; ok=1; }
    else
        echo -e "  ${DIM}Where: --size=<N>G (a file on this disk) or --device=/dev/… (an attached, empty disk)${NC}"
    fi
    echo -e "  ${DIM}While it moves, the apps and the databases are stopped: about a minute per 5–10 GB on SSD. nginx, SSH and the panel stay up.${NC}\n"
    return "$ok"
}

_enc_check() {
    unset ARG_size ARG_device ARG_only 2>/dev/null || true; parse_args "$@"
    local groups="${ARG_only:-apps,db,logs}"
    _enc_groups_ok "$groups" || { error "--only is a list of: apps, db, logs"; exit 1; }
    encryption_enabled && { info "Encryption is already on — cipi encryption status"; return 0; }
    _enc_plan "${ARG_size:-}" "${ARG_device:-}" "$groups" || exit 1
}

# ── enable ───────────────────────────────────────────────────────
_enc_enable() {
    unset ARG_size ARG_device ARG_only ARG_key ARG_yes 2>/dev/null || true; parse_args "$@"
    local groups="${ARG_only:-apps,db,logs}" key="${ARG_key:-}" dev="${ARG_device:-}" size="${ARG_size:-}" backing src
    encryption_enabled && { error "Encryption is already on — cipi encryption status"; exit 1; }
    _enc_groups_ok "$groups" || { error "--only is a list of: apps, db, logs"; exit 1; }
    [[ -n "$dev" && -n "$size" ]] && { error "--size (a file on this disk) or --device (a disk of its own): one of the two"; exit 1; }
    [[ -n "$dev" || -n "$size" ]] || { error "Where does the volume live? --size=40G (a file on this disk) or --device=/dev/sdb (an attached, empty disk) — cipi encryption check"; exit 1; }
    [[ "${SUDO_USER:-}" != "www-data" ]] || { error "Encryption is turned on from a shell on the server: a disk's key does not go through the panel"; exit 1; }
    [[ -z "$key" || "$key" == keyfile || "$key" == passphrase ]] || { error "--key=keyfile (the server restarts by itself) or --key=passphrase (you unlock it after a reboot)"; exit 1; }
    _enc_plan "$size" "$dev" "$groups" || { error "Not possible as asked — see above"; exit 1; }
    if [[ -z "$key" ]]; then
        [[ -t 0 ]] || { error "Which key? --key=keyfile (the server restarts by itself) or --key=passphrase (you unlock it after every reboot)"; exit 1; }
        echo "  The key:"
        echo "    1) a file on this server — it restarts by itself; protects the volume, its snapshots and backups, not a copy of the whole server"
        echo "    2) a passphrase you keep — after every reboot the apps wait for: cipi encryption unlock"
        local c; read -r -p "  1 or 2 [1]: " c
        [[ "$c" == 2 ]] && key=passphrase || key=keyfile
    fi
    [[ "$key" == keyfile || -t 0 ]] || { error "A passphrase is typed on a terminal"; exit 1; }
    if [[ "${ARG_yes:-}" != true ]]; then
        [[ -t 0 ]] || { error "This stops the apps and the databases while the data moves: --yes to go ahead"; exit 1; }
        confirm "Stop the apps and the databases now, and move $(_enc_human "$ENC_PLAN_BYTES") onto an encrypted volume?" || { info "Nothing changed"; return 0; }
    fi

    if ! command -v cryptsetup >/dev/null 2>&1; then
        step "Installing cryptsetup..."
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq cryptsetup-bin >/dev/null 2>&1 || { error "Could not install cryptsetup (apt-get install cryptsetup-bin)"; exit 1; }
    fi
    modprobe dm_crypt >/dev/null 2>&1 || true

    if [[ -n "$dev" ]]; then backing=device; src="$dev"
    else
        backing=file; src="$ENC_IMAGE"
        [[ ! -e "$src" ]] || { error "${src} is already there (an earlier try?): remove it, or cipi encryption disable"; exit 1; }
        step "A ${size} file for the volume..."
        ( umask 077; fallocate -l "$(_enc_bytes "$size")" "$src" ) || { rm -f "$src"; error "Could not make ${src}"; exit 1; }
    fi
    _enc_undo_volume() { umount "$ENC_MOUNT" 2>/dev/null || true; cryptsetup close "$ENC_NAME" 2>/dev/null || true; [[ "$backing" == file ]] && rm -f "$src"; [[ "$key" == keyfile ]] && rm -f "$ENC_KEYFILE"; return 0; }

    step "LUKS2, AES-XTS 512..."
    local -a fmt=(--type luks2 --cipher aes-xts-plain64 --key-size 512 --hash sha256 --pbkdf argon2id --batch-mode)
    if [[ "$key" == keyfile ]]; then
        ( umask 077; head -c 64 /dev/urandom > "$ENC_KEYFILE" ) && chmod 400 "$ENC_KEYFILE" || { _enc_undo_volume; error "Could not write the key file"; exit 1; }
        cryptsetup luksFormat "${fmt[@]}" --key-file "$ENC_KEYFILE" "$src" || { _enc_undo_volume; error "cryptsetup could not format the volume"; exit 1; }
        cryptsetup open --key-file "$ENC_KEYFILE" --allow-discards --perf-no_read_workqueue --perf-no_write_workqueue --persistent "$src" "$ENC_NAME" \
            || cryptsetup open --key-file "$ENC_KEYFILE" --allow-discards "$src" "$ENC_NAME" || { _enc_undo_volume; error "cryptsetup could not open the volume"; exit 1; }
    else
        echo "  Choose the passphrase. There is no way back in without it: no reset, no support line."
        cryptsetup luksFormat "${fmt[@]}" --verify-passphrase "$src" || { _enc_undo_volume; error "cryptsetup could not format the volume"; exit 1; }
        echo "  Once more, to open it:"
        cryptsetup open --allow-discards --perf-no_read_workqueue --perf-no_write_workqueue --persistent "$src" "$ENC_NAME" \
            || cryptsetup open --allow-discards "$src" "$ENC_NAME" || { _enc_undo_volume; error "cryptsetup could not open the volume"; exit 1; }
    fi
    step "File system..."
    mkfs.ext4 -q -L cipi-data -m 1 "${ENC_MAPPER}/${ENC_NAME}" || { _enc_undo_volume; error "mkfs.ext4 failed"; exit 1; }
    mkdir -p "$ENC_MOUNT" && chmod 700 "$ENC_MOUNT" && mount -o noatime "${ENC_MAPPER}/${ENC_NAME}" "$ENC_MOUNT" || { _enc_undo_volume; error "Could not mount the volume"; exit 1; }
    chmod 711 "$ENC_MOUNT"

    local uuid services g p s done_paths="[]" failed=""
    uuid=$(cryptsetup luksUUID "$src" 2>/dev/null || true)
    services=$(_enc_services)
    step "Stopping what uses the data..."
    # shellcheck disable=SC2086
    _enc_stop $services
    while IFS=$'\t' read -r g p s; do
        [[ -n "$p" ]] || continue
        step "${p} → the volume..."
        if _enc_adopt "$p" "$s" "$g"; then done_paths=$(jq -c --arg g "$g" --arg p "$p" --arg s "$s" '. + [{group: $g, path: $p, sub: $s}]' <<< "$done_paths")
        else failed="$p"; break; fi
    done < <(_enc_paths "$groups")
    if [[ -n "$failed" ]]; then
        warn "Stopped at ${failed}: putting everything back"
        while IFS=$'\t' read -r p s; do [[ -n "$p" ]] && { _enc_release "$p" "$s" false || true; }; done < <(jq -r '.[] | [.path, .sub] | @tsv' <<< "$done_paths")
        _enc_undo_volume
        # shellcheck disable=SC2086
        _enc_start $services
        error "Encryption was not turned on — the data is where it was, and the services are started again"; exit 1
    fi
    local st
    st=$(jq -n -c --arg b "$backing" --arg d "$src" --arg u "$uuid" --arg k "$key" --arg m "$ENC_MOUNT" --arg g "$groups" --argjson p "$done_paths" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '{enabled: true, backing: $b, device: $d, uuid: $u, key: $k, mount: $m, cipher: "aes-xts-plain64", groups: ($g | split(",")), paths: $p, created_at: $t}')
    _enc_save "$st"
    _enc_boot_write "$st"
    _enc_nginx_reopen
    step "Starting the services again..."
    # shellcheck disable=SC2086
    _enc_start $services
    log_action "ENCRYPTION: on (${backing} ${src}, key ${key}, $(jq 'length' <<< "$done_paths") places)"
    success "Encryption at rest is on: $(jq 'length' <<< "$done_paths") places on ${src}"
    echo -e "  ${DIM}Check your sites. The unencrypted copies are kept until:${NC} ${CYAN}cipi encryption finish${NC}"
    if [[ "$key" == keyfile ]]; then
        echo -e "  ${DIM}The key is ${ENC_KEYFILE}. Keep a copy somewhere else — or add a passphrase as a second way in:${NC} ${CYAN}cipi encryption passphrase${NC}"
    else
        echo -e "  ${BOLD}After every reboot:${NC} ${CYAN}cipi encryption unlock${NC} ${DIM}— the apps and the databases wait for it. SSH and the panel are up.${NC}"
    fi
    return 0
}

# ── mount, unlock, lock ──────────────────────────────────────────
# The data in its places: every folder of the volume over its path. 1 when the volume is not there.
encryption_mount() {
    local st p s bad=0 boot=false; [[ " $* " == *" --boot "* ]] && boot=true
    st=$(_enc_state)
    [[ "$(jq -r '.enabled // false' <<< "$st")" == true ]] || return 0
    if ! _enc_mounted; then
        _enc_open && mount "$ENC_MOUNT" >/dev/null 2>&1 || true
        if ! _enc_mounted; then
            [[ "$boot" == true ]] || error "The encrypted volume is not open — cipi encryption unlock"
            return 1
        fi
    fi
    while IFS=$'\t' read -r p s; do
        [[ -n "$p" ]] || continue
        mountpoint -q "$p" 2>/dev/null && continue
        [[ -d "${ENC_MOUNT}/${s}" ]] || { bad=1; continue; }
        mkdir -p "$p" 2>/dev/null || true
        mount --bind "${ENC_MOUNT}/${s}" "$p" || bad=1
    done < <(jq -r '.paths[]? | [.path, .sub] | @tsv' <<< "$st")
    return "$bad"
}

_enc_unlock() {
    local st src key; st=$(_enc_state)
    [[ "$(jq -r '.enabled // false' <<< "$st")" == true ]] || { error "Encryption is not on"; exit 1; }
    [[ "${SUDO_USER:-}" != "www-data" ]] || { error "The volume is unlocked from a shell on the server: its key does not go through the panel"; exit 1; }
    src=$(jq -r '.device' <<< "$st"); key=$(jq -r '.key' <<< "$st")
    if ! _enc_open; then
        if [[ "$key" == keyfile && -s "$ENC_KEYFILE" ]]; then cryptsetup open --key-file "$ENC_KEYFILE" "$src" "$ENC_NAME" || { error "The key file does not open the volume"; exit 1; }
        else cryptsetup open "$src" "$ENC_NAME" || { error "The volume did not open"; exit 1; }; fi
    fi
    _enc_mounted || mount -o noatime "${ENC_MAPPER}/${ENC_NAME}" "$ENC_MOUNT" || { error "Could not mount the volume"; exit 1; }
    encryption_mount || warn "Some places could not be mounted — cipi encryption status"
    _enc_nginx_reopen
    systemctl start "$ENC_UNIT" >/dev/null 2>&1 || true
    local u
    while IFS= read -r u; do [[ -n "$u" ]] && { systemctl start "$u" >/dev/null 2>&1 || warn "Did not start: ${u}"; }; done < <(_enc_units_installed)
    log_action "ENCRYPTION: unlocked"
    success "Unlocked: the data is in its places, the apps and the databases are started"
}

_enc_lock() {
    unset ARG_yes 2>/dev/null || true; parse_args "$@"
    local st p; st=$(_enc_state)
    [[ "$(jq -r '.enabled // false' <<< "$st")" == true ]] || { error "Encryption is not on"; exit 1; }
    [[ "${SUDO_USER:-}" != "www-data" ]] || { error "The volume is locked from a shell on the server"; exit 1; }
    if [[ "${ARG_yes:-}" != true ]]; then
        [[ -t 0 ]] || { error "This takes every app and database down until the volume is unlocked: --yes to go ahead"; exit 1; }
        confirm "Stop the apps and the databases, and close the volume?" || { info "Left as it is"; return 0; }
    fi
    # shellcheck disable=SC2046
    _enc_stop $(_enc_services)
    systemctl stop "$ENC_UNIT" >/dev/null 2>&1 || true
    while IFS= read -r p; do [[ -n "$p" ]] && mountpoint -q "$p" 2>/dev/null && { umount "$p" 2>/dev/null || umount -l "$p" || true; }; done < <(jq -r '.paths[]?.path' <<< "$st" | sort -r)
    umount "$ENC_MOUNT" 2>/dev/null || { error "The volume is still in use (lsof +f -- ${ENC_MOUNT}) — nothing was closed"; exit 1; }
    cryptsetup close "$ENC_NAME" || { error "cryptsetup could not close the volume"; exit 1; }
    encryption_skeleton; _enc_nginx_reopen
    log_action "ENCRYPTION: locked"
    success "Locked: the data cannot be read until: cipi encryption unlock"
}

_enc_passphrase() {
    local st; st=$(_enc_state)
    [[ "$(jq -r '.enabled // false' <<< "$st")" == true ]] || { error "Encryption is not on"; exit 1; }
    [[ "${SUDO_USER:-}" != "www-data" && -t 0 ]] || { error "A passphrase is typed on a terminal, in a shell on the server"; exit 1; }
    if [[ "$(jq -r '.key' <<< "$st")" == keyfile ]]; then
        echo "  A passphrase next to the key file: a second way in, if the file is ever lost."
        cryptsetup luksAddKey --key-file "$ENC_KEYFILE" "$(jq -r '.device' <<< "$st")" || { error "No passphrase was added"; exit 1; }
    else
        echo "  A new passphrase next to the one you have (the old one keeps working: cryptsetup luksRemoveKey takes one away)."
        cryptsetup luksAddKey "$(jq -r '.device' <<< "$st")" || { error "No passphrase was added"; exit 1; }
    fi
    log_action "ENCRYPTION: a passphrase was added"
    success "The passphrase opens the volume too"
}

_enc_grow() {
    unset ARG_size 2>/dev/null || true; parse_args "$@"
    local st src now want; st=$(_enc_state)
    [[ "$(jq -r '.enabled // false' <<< "$st")" == true ]] || { error "Encryption is not on"; exit 1; }
    src=$(jq -r '.device' <<< "$st")
    _enc_mounted || { error "The volume is locked — cipi encryption unlock first"; exit 1; }
    if [[ "$(jq -r '.backing' <<< "$st")" == file ]]; then
        want=$(_enc_bytes "${ARG_size:-}") || { error "cipi encryption grow --size=80G  (the new size of the whole volume)"; exit 1; }
        now=$(stat -c %s "$src"); (( want > now )) || { error "The volume is already $(_enc_human "$now"): --size is its new, bigger size"; exit 1; }
        (( $(df -B1 --output=avail "$(dirname "$src")" | tail -n 1) > want - now + 536870912 )) || { error "Not enough room on this disk for $(_enc_human $(( want - now ))) more"; exit 1; }
        fallocate -l "$want" "$src" || { error "Could not grow ${src}"; exit 1; }
        losetup -c "$(losetup -j "$src" | cut -d: -f1 | head -n 1)" 2>/dev/null || true
    fi
    # A disk of its own: grown at the provider first; here its new size is taken.
    cryptsetup resize "$ENC_NAME" && resize2fs "${ENC_MAPPER}/${ENC_NAME}" >/dev/null 2>&1 || { error "The volume could not be grown — cryptsetup resize ${ENC_NAME}; resize2fs ${ENC_MAPPER}/${ENC_NAME}"; exit 1; }
    log_action "ENCRYPTION: volume grown"
    success "The volume is now $(_enc_human "$(df -B1 --output=size "$ENC_MOUNT" | tail -n 1)")"
}

# The unencrypted copies kept by enable: gone for good.
_enc_finish() {
    unset ARG_yes 2>/dev/null || true; parse_args "$@"
    local st p plain n=0 bad=0; st=$(_enc_state)
    [[ "$(jq -r '.enabled // false' <<< "$st")" == true ]] || { error "Encryption is not on"; exit 1; }
    _enc_mounted || { error "The volume is locked: the kept copies are the only readable ones right now — unlock first"; exit 1; }
    while IFS= read -r p; do
        [[ -n "$p" ]] || continue
        mountpoint -q "$p" 2>/dev/null || { error "${p} is not served from the volume: nothing is deleted until every place is (cipi encryption mount)"; exit 1; }
        plain=$(_enc_plain_of "$p"); [[ -e "$plain" ]] && n=$((n + 1))
    done < <(jq -r '.paths[]?.path' <<< "$st")
    (( n > 0 )) || { info "No unencrypted copy is kept"; return 0; }
    if [[ "${ARG_yes:-}" != true ]]; then
        [[ -t 0 ]] || { error "This deletes the ${n} unencrypted copies for good: --yes to go ahead"; exit 1; }
        confirm "Delete the ${n} unencrypted copies kept from before? From then on the data exists on the encrypted volume only." || { info "Kept"; return 0; }
    fi
    while IFS= read -r p; do
        [[ -n "$p" ]] || continue
        plain=$(_enc_plain_of "$p")
        # Only a copy Cipi made, by its place or its name — never anything else.
        [[ -d "$plain" && ( "$plain" == "${ENC_PLAIN}/"?* || "$plain" == *?.cipi-plain ) && "$plain" != "$p" ]] || continue
        rm -rf -- "$plain" || bad=1
    done < <(jq -r '.paths[]?.path' <<< "$st")
    rmdir "$ENC_PLAIN" 2>/dev/null || true
    log_action "ENCRYPTION: the unencrypted copies were deleted"
    [[ "$bad" == 0 ]] && success "The unencrypted copies are deleted: the data is on the encrypted volume only" || warn "Some copies could not be deleted — look in ${ENC_PLAIN}"
    echo -e "  ${DIM}Deleted is not erased: on an SSD, run fstrim -av; the blocks are then the provider's to recycle.${NC}"
}

_enc_disable() {
    unset ARG_yes 2>/dev/null || true; parse_args "$@"
    local st p s services bad=0; st=$(_enc_state)
    [[ "$(jq -r '.enabled // false' <<< "$st")" == true ]] || { error "Encryption is not on"; exit 1; }
    [[ "${SUDO_USER:-}" != "www-data" ]] || { error "Encryption is turned off from a shell on the server"; exit 1; }
    _enc_mounted || { error "The volume is locked — cipi encryption unlock first: the data has to be read to be moved back"; exit 1; }
    if [[ "${ARG_yes:-}" != true ]]; then
        [[ -t 0 ]] || { error "This stops the apps and the databases and moves the data back to the plain disk: --yes to go ahead"; exit 1; }
        confirm "Move everything back to the plain disk? The apps and the databases stop while it moves." || { info "Left as it is"; return 0; }
    fi
    services=$(_enc_services)
    # shellcheck disable=SC2086
    _enc_stop $services
    systemctl stop "$ENC_UNIT" >/dev/null 2>&1 || true
    while IFS=$'\t' read -r p s; do
        [[ -n "$p" ]] || continue
        step "${p} → the plain disk..."
        _enc_release "$p" "$s" true || bad=1
    done < <(jq -r '.paths[]? | [.path, .sub] | @tsv' <<< "$st")
    if [[ "$bad" != 0 ]]; then
        encryption_mount || true
        # shellcheck disable=SC2086
        _enc_start $services
        error "Some places could not be moved back: encryption stays on for them — cipi encryption status"; exit 1
    fi
    _enc_boot_remove
    _enc_nginx_reopen
    umount "$ENC_MOUNT" 2>/dev/null || true; cryptsetup close "$ENC_NAME" 2>/dev/null || true
    _enc_save "$(jq -c '.enabled = false | .disabled_at = $t' --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" <<< "$st")"
    # shellcheck disable=SC2086
    _enc_start $services
    log_action "ENCRYPTION: off"
    success "Encryption is off: the data is on the plain disk again"
    echo -e "  ${DIM}The volume still exists, closed: $(jq -r '.device' <<< "$st")$([[ "$(jq -r '.key' <<< "$st")" == keyfile ]] && echo " — with its key, ${ENC_KEYFILE}" || true). Delete them when you are sure.${NC}"
}

# ── apps made and removed while encryption is on (lib/app.sh) ────
# A new app's home goes onto the volume like the others'.
encryption_adopt_app() {   # <app>
    local app="$1" st; st=$(_enc_state)
    [[ "$(jq -r '(.enabled // false) and ((.groups // []) | index("apps") != null)' <<< "$st")" == true ]] || return 0
    [[ "$app" =~ ^[a-z][a-z0-9]{2,31}$ && -d "${ENC_HOME}/${app}" ]] || return 0
    jq -e --arg p "${ENC_HOME}/${app}" '[.paths[]? | select(.path == $p)] | length > 0' <<< "$st" >/dev/null && return 0
    _enc_mounted || { warn "Encryption is on but the volume is locked: '${app}' is on the plain disk until it is moved (cipi encryption adopt ${app})"; return 0; }
    if _enc_adopt "${ENC_HOME}/${app}" "home/${app}"; then
        _enc_save "$(jq -c --arg p "${ENC_HOME}/${app}" --arg s "home/${app}" '.paths += [{group: "apps", path: $p, sub: $s}]' <<< "$st")"
        # A new app has nothing worth keeping in the clear.
        local plain; plain=$(_enc_plain_of "${ENC_HOME}/${app}")
        [[ -d "$plain" && ( "$plain" == "${ENC_PLAIN}/"?* || "$plain" == *?.cipi-plain ) ]] && rm -rf -- "$plain"
        return 0
    fi
    warn "'${app}' could not be put on the encrypted volume: it is on the plain disk (cipi encryption adopt ${app})"
    return 0
}
# An app that is deleted leaves the volume too. Called before its home is removed.
encryption_release_app() {   # <app>
    local app="$1" st p; st=$(_enc_state); p="${ENC_HOME}/${app}"
    [[ "$(jq -r '.enabled // false' <<< "$st")" == true && "$app" =~ ^[a-z][a-z0-9]{2,31}$ ]] || return 0
    jq -e --arg p "$p" '[.paths[]? | select(.path == $p)] | length > 0' <<< "$st" >/dev/null || return 0
    mountpoint -q "$p" 2>/dev/null && { umount "$p" 2>/dev/null || umount -l "$p" || true; }
    if _enc_mounted && [[ -d "${ENC_MOUNT}/home/${app}" ]]; then rm -rf -- "${ENC_MOUNT:?}/home/${app:?}"; fi
    _enc_save "$(jq -c --arg p "$p" '.paths |= map(select(.path != $p))' <<< "$st")"
    return 0
}

encryption_command() {
    local sub="${1:-status}"; shift || true
    case "$sub" in
        status|--json) [[ "$sub" == --json ]] && set -- --json "$@"; _enc_status "$@" ;;
        check)      _enc_check "$@" ;;
        enable|on)  _enc_enable "$@" ;;
        mount)      encryption_mount "$@"; [[ " $* " == *" --boot "* ]] && _enc_nginx_reopen || true ;;
        skeleton)   encryption_skeleton ;;
        unlock)     _enc_unlock "$@" ;;
        lock)       _enc_lock "$@" ;;
        passphrase) _enc_passphrase "$@" ;;
        grow)       _enc_grow "$@" ;;
        finish)     _enc_finish "$@" ;;
        disable|off) _enc_disable "$@" ;;
        adopt)      [[ "${1:-}" =~ ^[a-z][a-z0-9]{2,31}$ ]] || { error "cipi encryption adopt <app>"; exit 1; }; encryption_adopt_app "$1"; success "Done — cipi encryption status" ;;
        benchmark)  command -v cryptsetup >/dev/null 2>&1 || { error "cryptsetup is not installed (apt-get install cryptsetup-bin)"; exit 1; }; cryptsetup benchmark -c aes-xts-plain64 -s 512 ;;
        *) error "Use: cipi encryption status|check|enable|unlock|lock|mount|passphrase|grow|finish|disable|benchmark"; exit 1 ;;
    esac
}
