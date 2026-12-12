#!/bin/bash
#############################################
# Cipi — Vault (AES-256-CBC config encryption at rest)
#############################################

[[ -z "${VAULT_KEY:-}" ]]    && readonly VAULT_KEY="${CIPI_CONFIG}/.vault_key"
[[ -z "${VAULT_CIPHER:-}" ]] && readonly VAULT_CIPHER="aes-256-cbc"
# init's entry in /proc: its mount namespace and its mounts are what a
# sandboxed caller's are compared with (below). A test names another process.
[[ -z "${_CIPI_INIT_PROC:-}" ]] && readonly _CIPI_INIT_PROC="/proc/1"

# True when a directory accepts writes (false on remount-ro even if mode bits look writable).
_cipi_path_writable() {
    local dir="$1" probe
    [[ -n "$dir" ]] || return 1
    [[ -d "$dir" ]] || mkdir -p "$dir" 2>/dev/null || return 1
    probe="${dir}/.cipi-writable-$$"
    touch "$probe" 2>/dev/null || return 1
    rm -f "$probe" 2>/dev/null || true
    return 0
}

# True when /etc/cipi accepts writes.
_cipi_config_writable() {
    _cipi_path_writable "${CIPI_CONFIG}"
}

# Remount the filesystem backing $path as read-write.
# Uses mount -n so util-linux does not need to rewrite /etc/mtab while still RO.
# Prefers findmnt SOURCE+TARGET — bare `remount /` can fail on broken fstab UUIDs.
# Sets _CIPI_REMOUNT_ERR on failure (best-effort message for callers).
_cipi_remount_rw() {
    local path="${1:-/}" target="/" source="" err
    _CIPI_REMOUNT_ERR=""
    # A file of root's own (it was /tmp/cipi-remount-err.<pid>, a name another
    # local user could have put there first). No temp file — a read-only
    # /tmp — is no reason not to try: the message is then the generic one.
    err=$(mktemp 2>/dev/null) || err="/dev/null"

    if command -v findmnt >/dev/null 2>&1; then
        target=$(findmnt -n -o TARGET --target "$path" 2>/dev/null || echo "/")
        source=$(findmnt -n -o SOURCE --target "$path" 2>/dev/null || true)
    fi
    [[ -z "$target" ]] && target="/"

    if mount -n -o remount,rw "$target" >"$err" 2>&1; then
        [[ "$err" == /dev/null ]] || rm -f "$err" 2>/dev/null || true
        return 0
    fi
    if [[ -n "$source" ]] && mount -n -o remount,rw "$source" "$target" >"$err" 2>&1; then
        [[ "$err" == /dev/null ]] || rm -f "$err" 2>/dev/null || true
        return 0
    fi
    if mount -n -o remount,rw / >"$err" 2>&1; then
        [[ "$err" == /dev/null ]] || rm -f "$err" 2>/dev/null || true
        return 0
    fi
    if mount -o remount,rw / >"$err" 2>&1; then
        [[ "$err" == /dev/null ]] || rm -f "$err" 2>/dev/null || true
        return 0
    fi

    _CIPI_REMOUNT_ERR=$(tr '\n' ' ' <"$err" 2>/dev/null | sed 's/[[:space:]]*$//')
    [[ "$err" == /dev/null ]] || rm -f "$err" 2>/dev/null || true
    [[ -z "${_CIPI_REMOUNT_ERR:-}" ]] && _CIPI_REMOUNT_ERR="mount -n -o remount,rw ${target} failed"
    return 1
}

# For *mutating* ops only: if /etc/cipi is not writable, try remounting rw.
# Read paths must keep using _cipi_config_writable alone — never call this
# from vault_init / source init.
_cipi_ensure_config_writable() {
    mkdir -p "${CIPI_CONFIG}" 2>/dev/null || true
    _cipi_config_writable && return 0
    _cipi_remount_rw "${CIPI_CONFIG}" || _cipi_remount_rw / || true
    mkdir -p "${CIPI_CONFIG}" 2>/dev/null || true
    _cipi_config_writable
}

# ── A caller in a sandbox of systemd's ───────────────────────
# The panel runs `sudo cipi …` from php-fpm. Since May 2026 the PHP packages a
# Cipi server has (deb.sury.org, ppa:ondrej/php) ship that unit with
# ProtectSystem=full: a mount namespace of its own, where /usr, /boot, /efi and
# /etc are read-only — for php-fpm and for everything it starts, root through
# sudo included. Run from there, cipi could write its own config (the remount
# of _cipi_ensure_config_writable) and nothing under /usr: no package, no file
# in /usr/local. Saving an SMTP provider in the panel stopped at `apt-get
# install msmtp` (exit 100), an S3 destination at AWS's installer (exit 1).

# True when this process does not share init's mount namespace.
_cipi_private_mount_ns() {
    local mine init
    mine=$(readlink /proc/self/ns/mnt 2>/dev/null) || return 1
    init=$(readlink "${_CIPI_INIT_PROC}/ns/mnt" 2>/dev/null) || return 1
    [[ -n "$mine" && -n "$init" && "$mine" != "$init" ]]
}

# The systemd unit this process runs under (from its cgroup), empty when unknown.
_cipi_caller_unit() {
    local unit
    unit=$(grep -oE '[^/]+\.service' /proc/self/cgroup 2>/dev/null | head -n 1) || true
    echo "${unit:-}"
}

# The mounts at or under <dir>… that are read-only for this namespace alone:
# read-only here, on a filesystem that is not, and not read-only for init.
# A disk the kernel remounted read-only is not one (the filesystem is), nor a
# folder the server's admin mounted read-only for everybody (init sees it so).
_cipi_sandbox_ro_mounts() {   # <mountinfo of this process> <mountinfo of init> <dir>…
    local mine="$1" init="$2"; shift 2
    [[ -r "$mine" && -r "$init" ]] || return 0
    awk -v dirs="$*" '
        function has(list, o) { return index("," list ",", "," o ",") > 0 }
        {
            sb = ""
            for (i = 7; i <= NF; i++) if ($i == "-") { sb = $(i + 3); break }
            if (FILENAME == ARGV[1]) { init_ro[$5] = has($6, "ro") }
            else { seen[$5] = 1; ro[$5] = (has($6, "ro") && has(sb, "rw")) }
        }
        END {
            n = split(dirs, d, " ")
            for (m in seen) {
                if (!ro[m] || init_ro[m]) continue
                for (k = 1; k <= n; k++) if (m == d[k] || index(m, d[k] "/") == 1) { print m; break }
            }
        }' "$init" "$mine" 2>/dev/null | sort
}

# /usr, /boot, /efi and /etc opened for writing again in this namespace — what
# ProtectSystem= closes, and where root alone writes: PHP's workers could not
# write there before the sandbox and cannot after. For that unit, until it
# restarts; the server's own mounts are not touched, and nothing that is
# read-only for another reason is. What was opened is left in
# _CIPI_SANDBOX_OPENED. Never fails the caller.
_cipi_sandbox_open() {   # [<dir>…]
    local m
    local -a dirs=("$@")
    (( ${#dirs[@]} > 0 )) || dirs=(/usr /boot /efi /etc)
    _CIPI_SANDBOX_OPENED=""
    while IFS= read -r m; do
        [[ -n "$m" ]] || continue
        if mount -n -o remount,rw,bind "$m" 2>/dev/null || mount -n -o remount,rw "$m" 2>/dev/null; then
            _CIPI_SANDBOX_OPENED+="${_CIPI_SANDBOX_OPENED:+ }${m}"
        fi
    done < <(_cipi_sandbox_ro_mounts /proc/self/mountinfo "${_CIPI_INIT_PROC}/mountinfo" "${dirs[@]}")
    return 0
}

# Under an error about a folder that takes no file: the mount, what a remount
# answered, and which of the two causes that look the same from inside it is —
# a caller in a mount namespace of its own, or a disk gone read-only.
_cipi_readonly_why() {   # <dir>
    local d="$1" at="$1" mnt="" unit
    while [[ ! -e "$at" && "$at" != "/" ]]; do at=$(dirname "$at"); done
    if command -v findmnt >/dev/null 2>&1; then
        mnt=$(findmnt -n -o SOURCE,TARGET,OPTIONS --target "$at" 2>/dev/null | head -n 1) || true
    fi
    if [[ -n "$mnt" ]]; then echo "  Mount: ${mnt}" >&2; fi
    if [[ -n "${_CIPI_REMOUNT_ERR:-}" ]]; then echo "  Remount read-write failed: ${_CIPI_REMOUNT_ERR}" >&2; fi
    if _cipi_private_mount_ns; then
        unit=$(_cipi_caller_unit)
        echo "  This command runs in a mount namespace of its own${unit:+ (started by ${unit})}: ${d} is read-only for it alone —" >&2
        echo "  systemd ProtectSystem= or ReadOnlyPaths= on that unit, which the PHP packages set for php-fpm, where the panel" >&2
        echo "  runs cipi from. Check: systemctl show ${unit:-<unit>} -p ProtectSystem -p ReadOnlyPaths -p CapabilityBoundingSet" >&2
        echo "  Run the same command from a shell on the server, or lift it for that unit: systemctl edit ${unit:-<unit>}" >&2
    else
        echo "  The kernel remounts / read-only after a disk error. Check:" >&2
        echo "    dmesg | grep -iE 'remount|read-only|I/O error'    then    mount -o remount,rw /" >&2
    fi
    return 0
}

# A folder that must take files before something is installed in it: as it is,
# or after the remount every other writer of Cipi's tries. 1, with the cause
# said, when it does not.
_cipi_dir_takes_files() {   # <dir> <what cannot be done>
    local d="$1" at="$1"
    _cipi_path_writable "$d" && return 0
    while [[ ! -e "$at" && "$at" != "/" ]]; do at=$(dirname "$at"); done
    _cipi_remount_rw "$at" >/dev/null 2>&1 || true
    _cipi_path_writable "$d" && return 0
    error "${2}: ${d} is read-only — nothing changed"
    _cipi_readonly_why "$d"
    return 1
}

# Best-effort chmod: no-op when /etc/cipi is read-only (never abort the caller).
_cipi_safe_chmod() {
    _cipi_config_writable || return 0
    chmod "$@" 2>/dev/null || true
}

vault_init() {
    [[ -f "$VAULT_KEY" ]] && return 0
    _cipi_config_writable || return 0
    openssl rand -base64 32 > "$VAULT_KEY" 2>/dev/null || return 0
    chmod 400 "$VAULT_KEY" 2>/dev/null || true
}

# Decrypt a config file and write JSON to stdout.
# Transparently handles both plaintext (legacy) and encrypted files.
vault_read() {
    local file="${CIPI_CONFIG}/$1"
    [[ ! -f "$file" ]] && { echo "{}"; return 0; }

    if jq empty "$file" 2>/dev/null; then
        cat "$file"
    else
        openssl enc -d -"${VAULT_CIPHER}" -pbkdf2 -pass "file:${VAULT_KEY}" -in "$file" 2>/dev/null \
            || { echo "vault: failed to decrypt $1" >&2; return 1; }
    fi
}

# Read JSON from stdin, encrypt, and write to a config file.
# Optional second arg overrides chmod (default 600).
vault_write() {
    local file="${CIPI_CONFIG}/$1"
    local perms="${2:-600}"
    if ! _cipi_ensure_config_writable; then
        echo "vault: cannot write $1 (read-only ${CIPI_CONFIG})" >&2
        return 1
    fi
    # Written next to the file and renamed over it: atomic, and never across
    # filesystems. A temp under /tmp (tmpfs on recent Ubuntu and Debian, or a
    # service's private /tmp) made mv remove the live file and copy — no
    # apps.json at all until the copy ended. A failed encryption leaves nothing.
    local tmp
    tmp=$(mktemp "$(dirname "$file")/.$(basename "$file").XXXXXX") \
        || { echo "vault: cannot create a temporary file in ${CIPI_CONFIG}" >&2; return 1; }
    if ! openssl enc -"${VAULT_CIPHER}" -salt -pbkdf2 -pass "file:${VAULT_KEY}" -out "$tmp"; then
        rm -f "$tmp"
        echo "vault: encryption of $1 failed" >&2
        return 1
    fi
    mv -f "$tmp" "$file" || { rm -f "$tmp"; return 1; }
    _cipi_safe_chmod "$perms" "$file"
}

# Encrypt an existing plaintext config file in-place.
# No-op if the file is already encrypted or missing.
vault_seal() {
    local file="${CIPI_CONFIG}/$1"
    [[ ! -f "$file" ]] && return 0
    jq empty "$file" 2>/dev/null || return 0

    local tmp
    tmp=$(mktemp "$(dirname "$file")/.$(basename "$file").XXXXXX") \
        || { echo "vault: cannot create a temporary file in ${CIPI_CONFIG}" >&2; return 1; }
    if ! openssl enc -"${VAULT_CIPHER}" -salt -pbkdf2 -pass "file:${VAULT_KEY}" -in "$file" -out "$tmp"; then
        rm -f "$tmp"
        echo "vault: sealing $1 failed" >&2
        return 1
    fi
    mv -f "$tmp" "$file" || { rm -f "$tmp"; return 1; }
    _cipi_safe_chmod 600 "$file"
}
