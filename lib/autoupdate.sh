#!/bin/bash
#############################################
# Cipi — Automatic patch updates of the stack
#
# unattended-upgrades installs Ubuntu's security pocket and `cipi php
# upgrade` the PHP packages. Neither touches what Cipi installs from somewhere
# else or holds back on purpose: nginx (nginx.org), MariaDB, PostgreSQL and
# Valkey — blacklisted, because apt restarts them — the Node.js runtimes and
# Composer. Until 5.9.0 those waited for someone to run `cipi … upgrade`,
# and nothing said there was something to run.
#
# `cipi autoupdate run` (root cron, nightly) applies the patch releases of
# every component that is switched on, one after the other, with the code
# the manual commands use: only packages already installed (`apt
# --only-upgrade`), Cipi's configuration files kept, nginx tested before it
# is reloaded, a Node runtime checked against its published SHA-256.
#
#   cipi autoupdate                      what is on, what ran last
#   cipi autoupdate on|off [component]   all of them, or one
#   cipi autoupdate run [component]      now (what cron runs)
#
# Components: nginx mariadb pgsql valkey node composer frankenphp
#             crowdsec cloudflared tailscale netbird
#
# frankenphp (5.10.0): the FrankenPHP build of each Octane app, moved to the
# newest build on the app's own PHP minor and FrankenPHP major
# (`cipi frankenphp upgrade --all --cron`). A release on another PHP minor or
# a new major is announced once, never applied: the PHP an app answers on
# changes only when someone asks for it. Octane restarts, is checked, and
# goes back to the previous build when it does not answer.
#
# crowdsec, cloudflared, tailscale, netbird (5.32.0, issue #628): the tools
# that guard the server and give access to it come from their vendors' apt
# repositories, which unattended-upgrades does not follow, and none of them
# updates itself (Cipi starts cloudflared with --no-autoupdate). Each is
# patched only while its feature is on — CrowdSec installed, Cloudflare Zero
# Trust enabled, this server's mesh network — and only its own packages,
# from its own repository. A tool that does not come back is put back on the
# version it had: with port 22 closed behind a tunnel or a mesh, an update
# that broke it would lock everybody out. The way in is checked, not only
# the service: cloudflared registers its connections again, the mesh client
# is on its network again, CrowdSec's engine answers and its bouncer runs.
#############################################

# The time of a notification is common.sh's (and follows `cipi notification
# timezone`); loaded on its own, this file still has a clock.
declare -f notify_now >/dev/null 2>&1 || notify_now() { date "$@" '+%Y-%m-%d %H:%M:%S %Z'; }

[[ -z "${AUTOUPDATE_CRON:-}" ]]  && readonly AUTOUPDATE_CRON="/etc/cron.d/cipi-autoupdate"
[[ -z "${AUTOUPDATE_STATE:-}" ]] && readonly AUTOUPDATE_STATE="/var/lib/cipi/autoupdate.state"
[[ -z "${AUTOUPDATE_LOCK:-}" ]]  && readonly AUTOUPDATE_LOCK="/run/cipi-autoupdate.lock"
# Cheapest and least disruptive first; the databases last, so a night in
# which one of them fails has already patched everything else.
# The tools that guard the server and give access to it come after the
# runtimes and before the stack: one at a time, each checked before the next.
[[ -z "${AUTOUPDATE_COMPONENTS:-}" ]] && readonly AUTOUPDATE_COMPONENTS="composer node frankenphp crowdsec cloudflared tailscale netbird nginx valkey pgsql mariadb"
# What `cipi autoupdate` shows, in the order people look for them.
[[ -z "${AUTOUPDATE_SHOWN:-}" ]] && readonly AUTOUPDATE_SHOWN="nginx mariadb pgsql valkey node composer frankenphp crowdsec cloudflared tailscale netbird"
[[ -z "${AUTOUPDATE_NAMES:-}" ]] && readonly AUTOUPDATE_NAMES="nginx mariadb pgsql valkey node composer frankenphp crowdsec cloudflared tailscale netbird"
# Seconds a vendor tool has to come back (its connections, its network).
[[ -z "${AUTOUPDATE_VENDOR_WAIT:-}" ]] && AUTOUPDATE_VENDOR_WAIT=60
[[ -z "${AUTOUPDATE_VENDOR_POLL:-}" ]] && AUTOUPDATE_VENDOR_POLL=3

_autoupdate_normalize() {
    case "${1:-}" in
        nginx) echo nginx ;;
        mariadb|mysql) echo mariadb ;;
        pgsql|postgres|postgresql) echo pgsql ;;
        valkey|valkey-server|redis) echo valkey ;;
        node|nodejs) echo node ;;
        composer) echo composer ;;
        frankenphp|franken|octane) echo frankenphp ;;
        crowdsec|cscli) echo crowdsec ;;
        cloudflared|cloudflare|tunnel) echo cloudflared ;;
        tailscale) echo tailscale ;;
        netbird) echo netbird ;;
        *) return 1 ;;
    esac
}

_autoupdate_label() {
    case "${1:-}" in
        nginx) echo "Nginx" ;;
        mariadb) db_mysql_label ;;
        pgsql) echo "PostgreSQL" ;;
        valkey) echo "Valkey" ;;
        node) echo "Node.js" ;;
        composer) echo "Composer" ;;
        frankenphp) echo "FrankenPHP" ;;
        crowdsec) echo "CrowdSec" ;;
        cloudflared) echo "cloudflared" ;;
        tailscale) echo "Tailscale" ;;
        netbird) echo "NetBird" ;;
        *) echo "${1:-unknown}" ;;
    esac
}

# On unless switched off: a component nobody decided about is patched.
autoupdate_enabled() {
    local v
    v=$(vault_read autoupdate.json 2>/dev/null | jq -r --arg c "$1" '.[$c] != false' 2>/dev/null) || v="true"
    [[ "$v" != "false" ]]
}

_autoupdate_set() {   # <component> <true|false>
    local j
    j=$(vault_read autoupdate.json 2>/dev/null) || j=""
    [[ -n "$j" ]] || j='{}'
    j=$(jq --arg c "$1" --argjson v "$2" 'if type == "object" then . else {} end | .[$c] = $v' <<< "$j" 2>/dev/null) || j=""
    [[ -n "$j" ]] || { error "Could not update autoupdate.json"; return 1; }
    printf '%s\n' "$j" | vault_write autoupdate.json
}

autoupdate_installed() {
    case "${1:-}" in
        nginx|mariadb|pgsql|valkey) _stack_upgrade_present "$1" ;;
        node)     [[ -x /usr/bin/node ]] || compgen -G "${NODE_ROOT}/[0-9]*" >/dev/null ;;
        composer) [[ -x /usr/local/bin/composer ]] ;;
        frankenphp) vault_read apps.json 2>/dev/null | jq -e 'any(.[]; .octane == "frankenphp")' &>/dev/null ;;
        crowdsec|cloudflared|tailscale|netbird) _autoupdate_vendor_on "$1" ;;
        *) return 1 ;;
    esac
}

# The nightly job. A file in /etc/cron.d, not a line in root's crontab:
# switching it on and off never rewrites what else is in there.
autoupdate_cron_write() {
    [[ -d /etc/cron.d ]] || return 0
    cat > "$AUTOUPDATE_CRON" <<'EOF'
# Cipi — nightly patch updates of nginx, MariaDB, PostgreSQL, Valkey, Node.js,
# Composer, FrankenPHP, CrowdSec, cloudflared, Tailscale and NetBird
# (cipi autoupdate). Per component: cipi autoupdate off <name>.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
20 4 * * * root /usr/local/bin/cipi-cron-notify autoupdate /usr/local/bin/cipi autoupdate run >> /var/log/cipi/autoupdate.log 2>&1
EOF
    chmod 644 "$AUTOUPDATE_CRON"
}

_autoupdate_any_enabled() {
    local c
    for c in $AUTOUPDATE_COMPONENTS; do
        autoupdate_enabled "$c" && return 0
    done
    return 1
}

# Keeps the cron file in step with the switches: there while anything is on.
autoupdate_cron_sync() {
    if _autoupdate_any_enabled; then
        autoupdate_cron_write
    else
        rm -f "$AUTOUPDATE_CRON"
    fi
}

# ── state of the last run, one line per component ────────────
# "<component> <ok|failed|skipped> <epoch> <note…>"
_autoupdate_state_set() {
    local c="$1" st="$2" note="${3:-}" tmp
    mkdir -p "$(dirname "$AUTOUPDATE_STATE")" 2>/dev/null || return 0
    tmp=$(mktemp "${AUTOUPDATE_STATE}.XXXXXX") || return 0
    { grep -v "^${c} " "$AUTOUPDATE_STATE" 2>/dev/null || true
      printf '%s %s %s %s\n' "$c" "$st" "$(date +%s)" "$note"; } > "$tmp"
    chmod 644 "$tmp" 2>/dev/null || true
    mv -f "$tmp" "$AUTOUPDATE_STATE" 2>/dev/null || rm -f "$tmp"
}

autoupdate_state_get() {   # <component> → "<status> <epoch> <note…>" or nothing
    [[ -f "$AUTOUPDATE_STATE" ]] || return 0
    awk -v c="$1" '$1 == c { $1 = ""; sub(/^ /, ""); print; exit }' "$AUTOUPDATE_STATE" 2>/dev/null || true
}

# ── what must not be interrupted ─────────────────────────────
# A database restarted under a dump leaves a truncated backup, and under a
# deploy a half-run migration. Either way it can wait for tomorrow night.
_autoupdate_db_busy() {
    if pgrep -x 'mariadb-dump|mysqldump|mariabackup|mariadb-backup|pg_dump|pg_dumpall|pg_basebackup|pg_restore' >/dev/null 2>&1; then
        echo "a database dump is running"; return 0
    fi
    if pgrep -f '/usr/local/bin/dep (deploy|rollback) ' >/dev/null 2>&1; then
        echo "a deploy is running"; return 0
    fi
    return 1
}

# ── Composer ─────────────────────────────────────────────────
_autoupdate_composer_version() {
    COMPOSER_ALLOW_SUPERUSER=1 /usr/local/bin/composer --version --no-ansi 2>/dev/null \
        | sed -n 's/.*Composer version \([0-9][0-9.]*\).*/\1/p' | head -1
}

# `self-update --2` stays on Composer 2's stable channel and checks the
# download against Composer's own signing keys. A phar that then does not
# start is rolled back to the one that did.
_autoupdate_composer() {
    local before after out rc=0
    export COMPOSER_ALLOW_SUPERUSER=1
    [[ -n "${HOME:-}" ]] || export HOME=/root
    before=$(_autoupdate_composer_version || true)
    [[ -n "$before" ]] || { error "composer --version failed — not touched"; return 1; }
    out=$(/usr/local/bin/composer self-update --2 --no-interaction --no-ansi 2>&1) || rc=$?
    after=$(_autoupdate_composer_version || true)
    if [[ -z "$after" ]]; then
        /usr/local/bin/composer self-update --rollback --no-interaction >/dev/null 2>&1 || true
        after=$(_autoupdate_composer_version || true)
        error "Composer did not start after the update — rolled back to ${after:-?}"
        return 1
    fi
    if [[ "$rc" -ne 0 ]]; then
        printf '%s\n' "$out" | tail -n 5
        error "composer self-update failed (still ${after})"
        return 1
    fi
    if [[ "$after" == "$before" ]]; then
        info "Composer is up to date (${after})"
        return 0
    fi
    log_action "COMPOSER UPGRADE: ${before} → ${after}"
    cipi_notify \
        "Cipi Composer upgraded on $(hostname)" \
        "Composer was upgraded.\n\nServer: $(hostname)\nFrom: ${before}\nTo: ${after}\nTime: $(notify_now)" \
        composer_upgrade
    success "Composer upgraded (${before} → ${after})"
}

# ── Node.js ──────────────────────────────────────────────────
# The runtimes under /opt/cipi/node (one per major, from nodejs.org) and the
# system package (NodeSource — a repository unattended-upgrades does not
# follow). An SSR app is restarted, blue/green, only when the runtime it runs
# on actually changed: `cipi node upgrade --restart` restarts them all.
_autoupdate_node() {
    local l m before after app rc=0 changed=""
    for l in "${NODE_ROOT}"/[0-9]*; do
        [[ -L "$l" ]] || continue
        m=$(basename "$l")
        node_is_installed "$m" || continue
        before=$(node_full_version "$m" || true)
        if ! _node_install_major "$m"; then
            rc=1; continue
        fi
        after=$(node_full_version "$m" || true)
        [[ -n "$after" && "$after" != "$before" ]] || continue
        changed="${changed} ${before}→${after}"
        for app in $(_node_apps_on "$m"); do
            [[ "$(app_get "$app" node_mode)" == "ssr" ]] || continue
            step "Restarting ${app} on Node ${after} (blue/green)..."
            _node_switch "$app" current \
                || { warn "${app}: restart failed — still on the previous process (cipi node restart ${app})"; rc=1; }
        done
        _node_prune_major "$m"
    done

    if dpkg-query -W -f='${db:Status-Status}' nodejs 2>/dev/null | grep -qx installed; then
        before=$(/usr/bin/node --version 2>/dev/null | tr -d v || true)
        if DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 update -qq \
           && DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 install -y -qq \
                -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" \
                --only-upgrade nodejs >/dev/null 2>&1; then
            after=$(/usr/bin/node --version 2>/dev/null | tr -d v || true)
            if [[ -n "$after" && "$after" != "$before" ]]; then
                changed="${changed} system:${before}→${after}"
            fi
        else
            error "apt could not upgrade the system nodejs package"
            rc=1
        fi
    fi

    if [[ -n "$changed" ]]; then
        log_action "NODE UPGRADE:${changed}"
        cipi_notify \
            "Cipi Node.js upgraded on $(hostname)" \
            "Node.js runtimes were upgraded.\n\nServer: $(hostname)\nChanged:${changed}\nTime: $(notify_now)" \
            node_upgrade
        success "Node.js upgraded:${changed}"
    elif [[ "$rc" -eq 0 ]]; then
        info "Node.js runtimes are up to date"
    fi
    return "$rc"
}

# ── CrowdSec, cloudflared, Tailscale, NetBird ────────────────
_autoupdate_apt() {
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 "$@"
}

_autoupdate_pkg_version() {   # <package> → its installed version, or nothing
    local st
    st=$(dpkg-query -W -f='${db:Status-Status} ${Version}' "$1" 2>/dev/null) || return 0
    [[ "$st" == "installed "* ]] && printf '%s' "${st#installed }"
    return 0
}

_autoupdate_pkg_candidate() {   # <package> → what apt would install
    local out
    out=$(LC_ALL=C apt-cache policy "$1" 2>/dev/null) || true
    awk '/^[[:space:]]*Candidate:/ && !f { print $2; f = 1 }' <<< "$out"
}

# The feature is on: what the tool is there for, not only its package. A
# cloudflared or a Tailscale someone installed for something else is theirs.
_autoupdate_vendor_on() {
    case "$1" in
        crowdsec)
            command -v cscli >/dev/null 2>&1 && systemd_unit_exists crowdsec ;;
        cloudflared)
            [[ "$(vault_read zt.json 2>/dev/null | jq -r '.enabled // false' 2>/dev/null)" == "true" ]] \
                && [[ -n "$(_autoupdate_pkg_version cloudflared)" ]] ;;
        tailscale|netbird)
            [[ "$(vault_read zt-mesh.json 2>/dev/null | jq -r 'if .enabled == true then (.provider // "") else "" end' 2>/dev/null)" == "$1" ]] \
                && [[ -n "$(_autoupdate_pkg_version "$1")" ]] ;;
        *) return 1 ;;
    esac
}

# The packages of a tool, as apt knows them (those installed are patched).
_autoupdate_vendor_pkgs() {
    case "$1" in
        crowdsec)    echo "crowdsec crowdsec-firewall-bouncer-nftables crowdsec-firewall-bouncer-iptables crowdsec-firewall-bouncer" ;;
        cloudflared) echo "cloudflared" ;;
        tailscale)   echo "tailscale" ;;
        netbird)     echo "netbird" ;;
    esac
}

# The repository Cipi added for it: its index alone is read. Empty when the
# tool came from somewhere else (CrowdSec from Ubuntu's universe, a client
# that was on the server before Cipi) — then apt reads every source.
_autoupdate_vendor_list() {
    case "$1" in
        crowdsec)    echo "/etc/apt/sources.list.d/crowdsec.list" ;;
        cloudflared) echo "/etc/apt/sources.list.d/cloudflared.list" ;;
        tailscale)   echo "${MESH_TS_LIST:-/etc/apt/sources.list.d/tailscale.list}" ;;
        netbird)     echo "${MESH_NB_LIST:-/etc/apt/sources.list.d/netbird.list}" ;;
    esac
}

# The service a package runs.
_autoupdate_vendor_unit() {   # <package>
    case "$1" in
        crowdsec) echo crowdsec ;;
        crowdsec-firewall-bouncer*) echo crowdsec-firewall-bouncer ;;
        cloudflared) echo "${ZT_UNIT:-cloudflared}" ;;
        tailscale) echo tailscaled ;;
        netbird) echo netbird ;;
    esac
}

_autoupdate_unit_started() {   # <unit> → when it last started (monotonic µs), 0 if never
    local v
    v=$(systemctl show -p ActiveEnterTimestampMonotonic --value "$1" 2>/dev/null) || v=""
    [[ "$v" =~ ^[0-9]+$ ]] && printf '%s' "$v" || printf '0'
}

# The way in works again, not only the service. <since>: when the restarts
# began (epoch), for the journal of cloudflared.
_autoupdate_vendor_ok() {   # <component> <since>
    local c="$1" since="$2" unit live
    case "$c" in
        crowdsec)
            systemctl is-active --quiet crowdsec 2>/dev/null || return 1
            if systemd_unit_exists crowdsec-firewall-bouncer; then
                systemctl is-active --quiet crowdsec-firewall-bouncer 2>/dev/null || return 1
            fi
            _cipi_run_timed 15 cscli lapi status >/dev/null 2>&1 ;;
        cloudflared)
            unit="${ZT_UNIT:-cloudflared}"
            systemctl is-active --quiet "$unit" 2>/dev/null || return 1
            # cloudflared logs each connection it holds to Cloudflare's edge.
            # (A herestring: grep -q leaving a pipe early is a SIGPIPE under pipefail.)
            grep -q 'Registered tunnel connection' <<< "$(journalctl -u "$unit" --since "@${since}" --no-pager -q 2>/dev/null || true)" ;;
        tailscale|netbird)
            declare -f _mesh_live >/dev/null 2>&1 || source "${CIPI_LIB}/zt-mesh.sh" 2>/dev/null || return 1
            live=$(_mesh_live "$c" 2>/dev/null) || live=""
            [[ "$(jq -r '.running and .connected' <<< "$live" 2>/dev/null)" == "true" ]] ;;
        *) return 1 ;;
    esac
}

_autoupdate_vendor_wait() {   # <component> <since>
    local waited=0 poll="$AUTOUPDATE_VENDOR_POLL"
    [[ "$poll" =~ ^[0-9]+$ ]] && (( poll > 0 )) || poll=1
    while (( waited <= AUTOUPDATE_VENDOR_WAIT )); do
        _autoupdate_vendor_ok "$1" "$2" && return 0
        sleep "$poll"
        waited=$(( waited + poll ))
    done
    return 1
}

# Restarts what the package left running on the old binary. A unit the
# package restarted itself (its start time moved) is not restarted again.
_autoupdate_vendor_restart() {   # <unit:started-before>…
    local pair unit was
    for pair in "$@"; do
        unit="${pair%%:*}"; was="${pair#*:}"
        systemd_unit_exists "$unit" || continue
        [[ "$(_autoupdate_unit_started "$unit")" != "$was" ]] && continue
        systemctl restart "$unit" 2>/dev/null || true
    done
}

_autoupdate_vendor() {   # crowdsec|cloudflared|tailscale|netbird
    local c="$1" label list pkg v cand since changed="" back="" ok=false
    local -a pkgs=() up=() units=() pins=()
    local -A was=()
    label=$(_autoupdate_label "$c")
    for pkg in $(_autoupdate_vendor_pkgs "$c"); do
        v=$(_autoupdate_pkg_version "$pkg")
        [[ -n "$v" ]] && { pkgs+=("$pkg"); was[$pkg]="$v"; }
    done
    [[ ${#pkgs[@]} -gt 0 ]] || { info "${label} is not installed"; return 0; }

    list=$(_autoupdate_vendor_list "$c")
    if [[ -n "$list" && -f "$list" ]]; then
        _autoupdate_apt update -qq -o Dir::Etc::sourcelist="$list" -o Dir::Etc::sourceparts="-" \
            -o APT::Get::List-Cleanup="0" >/dev/null 2>&1 \
            || { error "apt could not read ${label}'s repository (${list}) — nothing changed"; return 1; }
    else
        _autoupdate_apt update -qq >/dev/null 2>&1 || { error "apt-get update failed — ${label} not touched"; return 1; }
    fi
    for pkg in "${pkgs[@]}"; do
        cand=$(_autoupdate_pkg_candidate "$pkg")
        [[ -n "$cand" && "$cand" != "(none)" && "$cand" != "${was[$pkg]}" ]] && up+=("$pkg")
    done
    if [[ ${#up[@]} -eq 0 ]]; then
        info "${label} is up to date (${pkgs[0]} ${was[${pkgs[0]}]})"
        return 0
    fi

    for pkg in "${up[@]}"; do
        v=$(_autoupdate_vendor_unit "$pkg")
        [[ -n "$v" ]] && units+=("${v}:$(_autoupdate_unit_started "$v")")
    done
    since=$(date +%s)
    step "${label}: $(for pkg in "${up[@]}"; do printf '%s %s → %s  ' "$pkg" "${was[$pkg]}" "$(_autoupdate_pkg_candidate "$pkg")"; done)"
    if ! _autoupdate_apt install -y -qq -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" \
            --only-upgrade "${up[@]}" >/dev/null 2>&1; then
        error "apt could not upgrade ${label} (${up[*]})"
        # A half-done install still has to leave the way in working.
        _autoupdate_vendor_restart "${units[@]}"
        _autoupdate_vendor_wait "$c" "$since" || warn "${label} does not answer after the failed upgrade — systemctl status $(_autoupdate_vendor_unit "${up[0]}")"
        return 1
    fi
    _autoupdate_vendor_restart "${units[@]}"
    for pkg in "${up[@]}"; do
        changed="${changed} ${pkg} ${was[$pkg]}→$(_autoupdate_pkg_version "$pkg")"
    done

    if _autoupdate_vendor_wait "$c" "$since"; then
        log_action "${c^^} UPGRADE:${changed}"
        cipi_notify \
            "Cipi ${label} upgraded on $(hostname)" \
            "${label} was upgraded, and works.\n\nServer: $(hostname)\nChanged:${changed}\nTime: $(notify_now)" \
            security_upgrade
        success "${label} upgraded:${changed}"
        return 0
    fi

    # It did not come back: the version it had, from the same repository.
    warn "${label} did not come back within ${AUTOUPDATE_VENDOR_WAIT}s — putting back the version it had"
    for pkg in "${up[@]}"; do pins+=("${pkg}=${was[$pkg]}"); done
    units=()
    for pkg in "${up[@]}"; do
        v=$(_autoupdate_vendor_unit "$pkg")
        [[ -n "$v" ]] && units+=("${v}:$(_autoupdate_unit_started "$v")")
    done
    since=$(date +%s)
    if _autoupdate_apt install -y -qq --allow-downgrades -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" \
            "${pins[@]}" >/dev/null 2>&1; then
        _autoupdate_vendor_restart "${units[@]}"
        _autoupdate_vendor_wait "$c" "$since" && ok=true
        back="put back on ${pins[*]}"
    else
        back="could not be put back on ${pins[*]}: the repository may not have it any more"
    fi
    log_action "${c^^} UPGRADE ROLLED BACK:${changed} — ${back}"
    cipi_notify \
        "Cipi ${label} upgrade failed on $(hostname)" \
        "${label} did not work after its upgrade (${changed# }) and was ${back}.\n$([[ "$ok" == true ]] && echo "It works again on that version." || echo "It does not answer yet: systemctl status $(_autoupdate_vendor_unit "${up[0]}")")\n\nThe nightly update tries again tomorrow. To stop it: cipi autoupdate off ${c}\n\nServer: $(hostname)\nTime: $(notify_now)" \
        security_upgrade_fail
    if [[ "$ok" == true ]]; then
        error "${label}: the upgrade did not work — ${back}, and it works again"
    else
        error "${label}: the upgrade did not work, and it ${back} — check it now: systemctl status $(_autoupdate_vendor_unit "${up[0]}")"
    fi
    return 1
}

# ── one component ────────────────────────────────────────────
_autoupdate_one() {
    local c="$1" why
    case "$c" in
        composer) _autoupdate_composer ;;
        node)     _autoupdate_node ;;
        crowdsec|cloudflared|tailscale|netbird) _autoupdate_vendor "$c" ;;
        frankenphp)
            # A deploy in progress would link the old pin into its release
            # and restart Octane under the upgrade: tomorrow night.
            if pgrep -f '/usr/local/bin/dep (deploy|rollback) ' >/dev/null 2>&1; then
                info "FrankenPHP: a deploy is running — left for the next run"
                return 75
            fi
            declare -f frankenphp_command >/dev/null 2>&1 || source "${CIPI_LIB}/frankenphp.sh"
            _fphp_upgrade --cron --yes
            ;;
        nginx)    _stack_upgrade nginx --yes ;;
        valkey)   _stack_upgrade valkey --yes ;;
        mariadb|pgsql)
            if why=$(_autoupdate_db_busy); then
                info "$(_autoupdate_label "$c"): ${why} — left for the next run"
                return 75
            fi
            _stack_upgrade "$c" --yes
            ;;
    esac
}

_autoupdate_run() {
    local only="" c rc st failed="" had_e
    if [[ -n "${1:-}" && "${1:-}" != --* ]]; then
        only=$(_autoupdate_normalize "$1") || { error "Unknown component: $1 (${AUTOUPDATE_NAMES})"; return 1; }
    fi
    exec 8>"$AUTOUPDATE_LOCK"
    if ! flock -n 8; then
        info "An automatic update is already running — skip"
        return 0
    fi
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] cipi autoupdate run${only:+ ${only}}"
    for c in $AUTOUPDATE_COMPONENTS; do
        [[ -n "$only" && "$c" != "$only" ]] && continue
        if [[ -z "$only" ]] && ! autoupdate_enabled "$c"; then
            continue
        fi
        if ! autoupdate_installed "$c"; then
            [[ -n "$only" ]] && info "$(_autoupdate_label "$c") is not installed"
            continue
        fi
        step "$(_autoupdate_label "$c")..."
        # In a subshell: `exit` in the code this borrows ends that component,
        # not the run. Not as one side of `||`: errexit would then be off
        # inside, and the manual commands this reuses are written to stop at
        # the first failure. The lock is not passed on (8>&-): a service apt
        # restarts would otherwise hold it for as long as it lives.
        had_e=false; [[ $- == *e* ]] && had_e=true
        set +e
        ( set -e; _autoupdate_one "$c" ) 8>&-
        rc=$?
        [[ "$had_e" == true ]] && set -e
        case "$rc" in
            0)  st=ok ;;
            75) st=skipped ;;
            *)  st=failed; failed="${failed} ${c}" ;;
        esac
        _autoupdate_state_set "$c" "$st"
    done
    if [[ -n "$failed" ]]; then
        error "Automatic update failed for:${failed} — see /var/log/cipi/autoupdate.log; by hand: cipi autoupdate run <component>"
        return 1
    fi
    return 0
}

_autoupdate_status() {
    local c label state st ts note when
    echo -e "\n${BOLD}Automatic updates${NC} ${DIM}(nightly, 04:20 — patch releases only)${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    for c in $AUTOUPDATE_SHOWN; do
        label=$(_autoupdate_label "$c")
        if ! autoupdate_installed "$c"; then
            case "$c" in
                crowdsec|cloudflared|tailscale|netbird) printf "  ${DIM}○${NC} %-12s ${DIM}not in use${NC}\n" "$label" ;;
                *) printf "  ${DIM}○${NC} %-12s ${DIM}not installed${NC}\n" "$label" ;;
            esac
            continue
        fi
        state=$(autoupdate_state_get "$c")
        when=""
        if [[ -n "$state" ]]; then
            read -r st ts note <<< "$state"
            when="last run $(date -d "@${ts}" '+%Y-%m-%d %H:%M' 2>/dev/null || echo '?'): ${st}"
        fi
        if autoupdate_enabled "$c"; then
            printf "  ${GREEN}●${NC} %-12s ${GREEN}on${NC}   ${DIM}%s${NC}\n" "$label" "$when"
        else
            printf "  ${YELLOW}●${NC} %-12s ${YELLOW}off${NC}  ${DIM}%s${NC}\n" "$label" "${when:-patch by hand — cipi pending lists what is waiting}"
        fi
    done
    echo ""
    echo -e "  ${DIM}PHP: ${NC}${CYAN}cipi php upgrade${NC}${DIM} (daily 03:30).  $(cipi_os_name) security updates: unattended-upgrades.${NC}"
    echo -e "  ${DIM}Kernel updates need a reboot: ${NC}${CYAN}cipi reboot${NC}"
    if [[ ! -f "$AUTOUPDATE_CRON" ]] && _autoupdate_any_enabled; then
        echo -e "  ${YELLOW}The nightly job is missing (${AUTOUPDATE_CRON}) — cipi autoupdate on${NC}"
    fi
    echo ""
    echo -e "  ${DIM}CrowdSec, cloudflared, Tailscale, NetBird: from their vendors' repositories, patched while in use;${NC}"
    echo -e "  ${DIM}one that does not come back (its connections, its network) is put back on the version it had.${NC}"
    echo -e "  ${CYAN}cipi autoupdate on|off [${AUTOUPDATE_NAMES// /|}]${NC}"
    echo -e "  ${CYAN}cipi autoupdate run [component]${NC}"
    echo ""
}

_autoupdate_switch() {   # <on|off> [component]
    local to="$1" raw="${2:-}" c val list
    [[ "$to" == "on" ]] && val=true || val=false
    if [[ -n "$raw" ]]; then
        c=$(_autoupdate_normalize "$raw") || { error "Unknown component: ${raw} (${AUTOUPDATE_NAMES})"; return 1; }
        list="$c"
    else
        list="$AUTOUPDATE_COMPONENTS"
    fi
    for c in $list; do
        _autoupdate_set "$c" "$val" || return 1
    done
    autoupdate_cron_sync
    log_action "AUTOUPDATE ${to^^}: ${raw:-all}"
    if [[ "$to" == "on" ]]; then
        success "Automatic updates on: ${raw:-all components} (nightly, 04:20)"
    else
        success "Automatic updates off: ${raw:-all components}"
        info "What is waiting is listed by: cipi pending"
    fi
}

autoupdate_command() {
    local sub="${1:-status}"; shift || true
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/stack-upgrade.sh"
    # shellcheck source=/dev/null
    source "${CIPI_LIB}/node.sh"
    case "$sub" in
        status|"") _autoupdate_status ;;
        on|enable)   _autoupdate_switch on "$@" ;;
        off|disable) _autoupdate_switch off "$@" ;;
        run)       _autoupdate_run "$@" ;;
        *) error "Use: cipi autoupdate [status|on|off|run] [${AUTOUPDATE_NAMES// /|}]"; return 1 ;;
    esac
}
