#!/bin/bash
#############################################
# Cipi — Service Management
#############################################

# The time of a notification is common.sh's (and follows `cipi notification
# timezone`); loaded on its own, this file still has a clock.
declare -f notify_now >/dev/null 2>&1 || notify_now() { date "$@" '+%Y-%m-%d %H:%M:%S %Z'; }

readonly CIPI_SERVICES=(nginx mariadb valkey-server supervisor fail2ban)

_svc_label() {
    local svc="$1"
    printf "%-20s" "$svc"
}

_svc_status_line() {
    local svc="$1"
    if systemctl is-active --quiet "$svc" 2>/dev/null; then
        local since; since=$(systemctl show "$svc" --property=ActiveEnterTimestamp --value 2>/dev/null | sed 's/ [A-Z]*$//')
        printf "  $(_svc_label "$svc") ${GREEN}● running${NC}"
        [[ -n "$since" ]] && printf "  ${DIM}since %s${NC}" "$since"
        echo
    elif systemd_unit_exists "$svc"; then
        printf "  $(_svc_label "$svc") ${RED}● stopped${NC}\n"
    else
        printf "  $(_svc_label "$svc") ${DIM}● not installed${NC}\n"
    fi
}

_resolve_services() {
    local name="$1"
    case "$name" in
        all|"")
            local list=("${CIPI_SERVICES[@]}")
            # Port 3306 runs MariaDB or MySQL (cipi db switch).
            local i
            for i in "${!list[@]}"; do [[ "${list[$i]}" == "mariadb" ]] && list[$i]=$(db_mysql_unit); done
            # No server on port 3306 by choice (cipi db uninstall … --remove):
            # not a service of this machine, and not one the monitor may call
            # down every five minutes.
            if [[ "$(vault_read server.json 2>/dev/null | jq -r '.db_engines.mariadb.installed == false' 2>/dev/null)" == "true" ]] \
                    && ! systemd_unit_exists "$(db_mysql_unit)"; then
                local -a kept=()
                for i in "${!list[@]}"; do [[ "${list[$i]}" == "$(db_mysql_unit)" ]] || kept+=("${list[$i]}"); done
                list=("${kept[@]}")
            fi
            systemd_unit_exists postgresql && list+=("postgresql")
            systemd_unit_exists meilisearch && list+=("meilisearch")
            systemd_unit_exists crowdsec && list+=("crowdsec")
            systemd_unit_exists crowdsec-firewall-bouncer && list+=("crowdsec-firewall-bouncer")
            systemd_unit_exists cloudflared && list+=("cloudflared")
            for v in 7.4 8.0 8.1 8.2 8.3 8.4 8.5 8.6; do
                systemd_unit_exists "php${v}-fpm" && list+=("php${v}-fpm")
            done
            # The apps' own Valkey instances (cipi valkey).
            local vc
            for vc in /etc/cipi-valkey/*.conf; do
                [[ -f "$vc" ]] || continue
                vc="${vc##*/}"; vc="${vc%.conf}"
                [[ "$vc" =~ ^[a-z][a-z0-9]{2,31}$ ]] && list+=("cipi-valkey@${vc}")
            done
            echo "${list[@]}"
            ;;
        php)
            # Status 0 whichever versions are installed: the callers read a
            # failure here as an unknown service (`|| return 1`).
            for v in 7.4 8.0 8.1 8.2 8.3 8.4 8.5 8.6; do
                if systemd_unit_exists "php${v}-fpm"; then echo -n "php${v}-fpm "; fi
            done
            ;;
        nginx|valkey-server|supervisor|fail2ban|postgresql|meilisearch|crowdsec|crowdsec-firewall-bouncer|cloudflared)
            echo "$name"
            ;;
        mariadb|mysql)
            db_mysql_unit
            ;;
        pgsql|postgres)
            echo "postgresql"
            ;;
        search|meili)
            echo "meilisearch"
            ;;
        redis-server|valkey|redis)
            echo "valkey-server"
            ;;
        php*-fpm)
            echo "$name"
            ;;
        cipi-valkey@*)
            [[ "$name" =~ ^cipi-valkey@[a-z][a-z0-9]{2,31}$ ]] || { error "Unknown service: ${name}"; return 1; }
            echo "$name"
            ;;
        *)
            error "Unknown service: ${name}"
            echo -e "  Valid names: ${CYAN}nginx mariadb|mysql postgresql valkey-server supervisor fail2ban meilisearch crowdsec cloudflared php<ver>-fpm all${NC}" >&2
            return 1
            ;;
    esac
}

service_status() {
    parse_args "$@"
    local target="all"
    for arg in "$@"; do
        [[ "$arg" == --* ]] && continue
        target="$arg"
        break
    done
    local services; services=$(_resolve_services "$target") || return 1

    if [[ "${ARG_json:-}" == "true" ]]; then
        local items="[]"
        for svc in $services; do
            local st="not_installed"
            local since=""
            if systemctl is-active --quiet "$svc" 2>/dev/null; then
                st="running"
                since=$(systemctl show "$svc" --property=ActiveEnterTimestamp --value 2>/dev/null | sed 's/ [A-Z]*$//')
            elif systemd_unit_exists "$svc"; then
                st="stopped"
            fi
            items=$(echo "$items" | jq -c --arg n "$svc" --arg s "$st" --arg since "$since" \
                '. + [{name:$n, status:$s, since:(if $since == "" then null else $since end)}]')
        done
        jq -n --argjson services "$items" '{services: $services}'
        return 0
    fi

    echo -e "\n${BOLD}Services${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    for svc in $services; do
        _svc_status_line "$svc"
    done
    echo
}

service_restart() {
    local target="${1:-all}"
    local services; services=$(_resolve_services "$target") || return 1

    for svc in $services; do
        if ! systemd_unit_exists "$svc"; then
            warn "Service ${svc} is not installed — skipping"
            continue
        fi
        step "Restarting ${svc}..."
        if [[ "$svc" == "nginx" ]]; then
            reload_nginx && success "${svc} reloaded" || error "Failed to reload ${svc}"
        else
            systemctl restart "$svc" 2>/dev/null \
                && success "${svc} restarted" \
                || error "Failed to restart ${svc}"
        fi
        log_action "service restart ${svc}"
        cipi_notify \
            "Cipi service restarted: ${svc} on $(hostname)" \
            "A system service was restarted.\n\nServer: $(hostname)\nService: ${svc}\nTime: $(notify_now)" \
            service_restart
    done
}

service_start() {
    local svc="${1:-}"
    [[ -z "$svc" ]] && { error "Usage: cipi service start <service>"; return 1; }
    _resolve_services "$svc" > /dev/null || return 1

    step "Starting ${svc}..."
    systemctl start "$svc" 2>/dev/null \
        && success "${svc} started" \
        || error "Failed to start ${svc}"
    log_action "service start ${svc}"
    cipi_notify \
        "Cipi service started: ${svc} on $(hostname)" \
        "A system service was started.\n\nServer: $(hostname)\nService: ${svc}\nTime: $(notify_now)" \
        service_start
}

service_stop() {
    local svc="${1:-}"
    [[ -z "$svc" ]] && { error "Usage: cipi service stop <service>"; return 1; }
    _resolve_services "$svc" > /dev/null || return 1

    [[ "$svc" == "nginx" ]] && warn "Stopping nginx will make all sites unreachable"
    confirm "Stop ${svc}?" || { info "Aborted"; return 0; }

    step "Stopping ${svc}..."
    systemctl stop "$svc" 2>/dev/null \
        && success "${svc} stopped" \
        || error "Failed to stop ${svc}"
    log_action "service stop ${svc}"
    cipi_notify \
        "Cipi service stopped: ${svc} on $(hostname)" \
        "A system service was stopped.\n\nServer: $(hostname)\nService: ${svc}\nTime: $(notify_now)" \
        service_stop
}

service_command() {
    local subcmd="${1:-list}"; shift || true

    case "$subcmd" in
        list|status)  service_status  "$@" ;;
        restart)      service_restart "${1:-all}" ;;
        start)        service_start   "${1:-}" ;;
        stop)         service_stop    "${1:-}" ;;
        upgrade)
            # shellcheck source=/dev/null
            source "${CIPI_LIB}/stack-upgrade.sh"
            _stack_upgrade_service "$@"
            ;;
        *)
            error "Unknown service subcommand: ${subcmd}"
            echo -e "  Usage: ${CYAN}cipi service <list|restart|start|stop|upgrade> [service] [--json]${NC}"
            exit 1
            ;;
    esac
}
