#!/bin/bash
#############################################
# Cipi — API & MCP Server Management
#############################################

# The time of a notification is common.sh's (and follows `cipi notification
# timezone`); loaded on its own, this file still has a clock.
declare -f notify_now >/dev/null 2>&1 || notify_now() { date "$@" '+%Y-%m-%d %H:%M:%S %Z'; }

# When sourced inside migrations, CIPI_API_* may already be readonly — only assign when unset.
if [[ -z "${CIPI_API_ROOT:-}" ]]; then
    readonly CIPI_API_ROOT="/opt/cipi/api"
fi
if [[ -z "${CIPI_API_CONFIG:-}" ]]; then
    readonly CIPI_API_CONFIG="${CIPI_CONFIG}/api.json"
fi
if [[ -z "${CIPI_API_IP_WHITELIST:-}" ]]; then
    readonly CIPI_API_IP_WHITELIST="${CIPI_CONFIG}/api-ip-whitelist"
fi
if [[ -z "${CIPI_API_REPO:-}" ]]; then
    readonly CIPI_API_REPO="https://github.com/cipi-sh/api"
fi
if [[ -z "${CIPI_API_BRANCH:-}" ]]; then
    readonly CIPI_API_BRANCH="main"
fi

# Composer VCS repository for cipi/api (https://github.com/cipi-sh/api).
_api_composer_prepare_github() {
    if declare -f _cipi_composer_prepare_github >/dev/null 2>&1; then
        _cipi_composer_prepare_github "$@"
        return
    fi
    # Self-update may source this file before common.sh is reloaded (v5.0.7 → 5.0.8).
    local dir="$1"
    [[ -n "$dir" && -d "$dir" ]] || return 0
    local ssh_dir="/root/.ssh"
    local kh="${ssh_dir}/known_hosts"
    mkdir -p "$ssh_dir"
    chmod 700 "$ssh_dir"
    if ! grep -qE '(^|[,[:space:]])github\.com[,[:space:]]' "$kh" 2>/dev/null; then
        if command -v timeout >/dev/null 2>&1; then
            timeout --foreground 10 ssh-keyscan -T 5 -H github.com >> "$kh" 2>/dev/null || true
        else
            ssh-keyscan -T 5 -H github.com >> "$kh" 2>/dev/null || true
        fi
        if ! grep -qE '(^|[,[:space:]])github\.com[,[:space:]]' "$kh" 2>/dev/null; then
            cat >> "$kh" <<'EOF'
github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl
github.com ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBEmKSENjQEezOmxkZMy7opKgwFB9nkt5YRrYMjNuG5N87uRgg6CLrbo5wAdT/y6v0mKV0U2w0WZ2YB/++Tpockg=
github.com ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQCj7ndNxQowgcQnjshcLrqPEiiphnt+VTTvDP6mHBL9j1aNUkY4Ue1gvwnGLVlOhGeYrnZaMgRK6+PKCUXaDbC7qtbW8gIkhL7aGCsOr/C56SJMy/BCZfxd1nWzAOxSDPgVsmerOBYfNqltV9/hWCqBywINIR+5dIg6JTJ72pcEpEjcYgXkE2YEFXV1JHnsKgbLWNlhScqb2UmyRkQyytRLtL+38TGxkxCflmO+5Z8CSSNY7GidjMIZ7Q4zMjA2n1nGrlTDkzwDCsw+wqFPGQA179cnfGWOWRVruj16z6XyvxvjJwbz0wQZ75XK5tKSb7FNyeIEs4TT4jk+S4dhPeAUC5y+bDYirYgM4GC7uEnztnZyaVWQ7B381AK4Qdrwt51ZqExKbQpTUNn+EjqoTwvqNj4kqx5QUCI0ThS/YkOxJCXmPUWZbhjpCg56i+2aB6CmK2JGhn57K5mj0MNdBXA4/WnwH6XoPWJzK5Nyu2zB3nAZp+S5hpQs+p1vN1/wsjk=
EOF
        fi
    fi
    chmod 600 "$kh" 2>/dev/null || true
    export GIT_TERMINAL_PROMPT=0
    export COMPOSER_PROCESS_TIMEOUT="${COMPOSER_PROCESS_TIMEOUT:-300}"
    export COMPOSER_ALLOW_SUPERUSER=1
    if declare -f panel_composer >/dev/null 2>&1; then
        panel_composer "$dir" config --json github-protocols '["https"]' 2>/dev/null || true
        panel_composer "$dir" config preferred-install dist 2>/dev/null || true
    fi
}

# Stop queue (and force-kill if stop hangs) before composer/migrate so panel
# SQLite is not locked forever by cipi-queue.
_api_stop_queue_for_update() {
    if ! systemctl is-active --quiet cipi-queue 2>/dev/null; then
        return 0
    fi
    if declare -f _cipi_run_timed >/dev/null 2>&1; then
        _cipi_run_timed 45 systemctl stop cipi-queue 2>/dev/null || true
    else
        _api_timeout 45 systemctl stop cipi-queue 2>/dev/null || true
    fi
    if systemctl is-active --quiet cipi-queue 2>/dev/null; then
        systemctl kill -s SIGKILL cipi-queue 2>/dev/null || true
    fi
}

_api_composer_vcs_repo() {
    local dir="$1"
    [[ -d "$dir" ]] || return 0
    _api_composer_prepare_github "$dir"
    panel_composer "$dir" config repositories.cipi-api \
        "{\"type\":\"vcs\",\"url\":\"${CIPI_API_REPO}\"}" 2>/dev/null || true
}

# ability|description — sourced from the API package (token-abilities.txt / artisan)
_api_ability_lines() {
    local f src out=""
    for f in \
        "${CIPI_API_ROOT}/token-abilities.txt" \
        "${CIPI_API_ROOT}/vendor/cipi/api/token-abilities.txt"; do
        if [[ -f "$f" ]]; then
            # A file in the panel's tree is read as the panel's user: these
            # lines end up as arguments of a command www-data runs.
            if [[ "$f" == "${CIPI_API_ROOT}/"* ]]; then
                out=$(panel_env_read "$f") || out=""
                [[ -n "$out" ]] || continue
                printf '%s\n' "$out"
            else
                cat "$f"
            fi
            return
        fi
    done
    out=""
    if [[ -d "${CIPI_API_ROOT}" && -f "${CIPI_API_ROOT}/artisan" ]]; then
        out=$(cd "${CIPI_API_ROOT}" && _api_timeout 15 sudo -u www-data php artisan cipi:token-abilities 2>/dev/null) || true
    fi
    if [[ -n "$out" ]]; then
        echo "$out"
        return
    fi
    cat <<'EOF'
apps-view|Read apps
apps-create|Create apps
apps-edit|Edit apps
apps-delete|Delete apps
apps-suspend|Suspend / unsuspend apps
apps-basicauth|HTTP Basic Auth
deploy-manage|Deploy, rollback, unlock
ssl-manage|SSL certificates
aliases-view|Read aliases
aliases-create|Add aliases
aliases-delete|Remove aliases
dbs-view|List databases
dbs-create|Create databases
dbs-delete|Delete databases
dbs-manage|Backup, restore, DB password
status-view|Server status
mcp-access|MCP server
EOF
}

_api_sync_token_abilities_file() {
    local dest="${CIPI_API_ROOT}/token-abilities.txt"
    local src="${CIPI_API_ROOT}/vendor/cipi/api/token-abilities.txt"
    if [[ -f "$src" ]]; then
        # Written by the tree's owner: root's cp and chown followed
        # whatever this name was.
        if _panel_tree_is_www "${CIPI_API_ROOT}"; then
            app_as www-data cp -f -- "$src" "$dest" 2>/dev/null < /dev/null && return 0
        else
            cp "$src" "$dest"
            chown -h www-data:www-data "$dest" 2>/dev/null || true
            return 0
        fi
    fi
    if [[ -d "${CIPI_API_ROOT}" && -f "${CIPI_API_ROOT}/artisan" ]] && _panel_tree_is_www "${CIPI_API_ROOT}"; then
        # The redirection too is www-data's: it is inside the command.
        app_sh www-data 'cd "$1" && exec timeout 15 php artisan cipi:token-abilities > "$2"' \
            "${CIPI_API_ROOT}" "$dest" 2>/dev/null < /dev/null && return 0
    fi
    return 1
}

# The abilities a token has only when it names them: `*` does not cover them
# (the API checks), and nothing gives them by default — not the checklist, not
# a token made without a terminal. dbs-download takes a whole database off the
# server (#642), and the tokens made before it existed were not made for that.
_API_ABILITIES_BY_NAME=" dbs-download "
_api_ability_by_name() { [[ "$_API_ABILITIES_BY_NAME" == *" ${1:-} "* ]]; }

_api_token_abilities_default() {
    local a out=""
    while IFS= read -r a; do
        [[ -n "$a" ]] || continue
        _api_ability_by_name "$a" || out+="${out:+,}${a}"
    done < <(_api_ability_lines | cut -d'|' -f1)
    printf '%s\n' "$out"
}

# Run $@ with a wall-clock limit when GNU `timeout` exists (prevents hung `cipi api status`).
_api_timeout() {
    local secs="$1"
    shift
    if command -v timeout >/dev/null 2>&1; then
        timeout "$secs" "$@"
    else
        "$@"
    fi
}

# Apply SQLite pragmas needed by the panel API:
# - WAL: many concurrent readers + 1 writer (FPM children + cipi-queue + artisan)
# - busy_timeout: 15s instead of Laravel's default ~5s; eliminates the
#   "database is locked" 500s under bursty traffic without user-visible delay
# - synchronous=NORMAL: pairs with WAL; durable on commit, faster on writes
# Idempotent: PRAGMAs are settings, not schema changes.
_api_apply_sqlite_pragmas() {
    local db; db=$(_api_panel_sqlite_path 2>/dev/null) || return 0
    [[ -z "$db" || ! -f "$db" ]] && return 0
    command -v sqlite3 >/dev/null 2>&1 || return 0
    sudo -u www-data sqlite3 "$db" <<'SQL' 2>/dev/null || true
PRAGMA journal_mode=WAL;
PRAGMA synchronous=NORMAL;
PRAGMA busy_timeout=15000;
SQL
}

# Force LOG_STACK=single,stderr so:
# - "single" keeps the human-readable laravel.log
# - "stderr" mirrors errors to FPM stdout/stderr → caught by
#   catch_workers_output and visible in journalctl when a worker is killed
#   mid-request (the case where laravel.log alone is not enough).
# Idempotent: replaces the line in .env or appends it.
_api_ensure_log_stack_env() {
    local envf="${CIPI_API_ROOT}/.env"
    [[ -f "$envf" ]] || return 0
    # As the tree's owner (panel_env_set in common.sh): root's sed, `>>` and
    # chown on this name went wherever www-data had made it lead.
    panel_env_set "$envf" LOG_STACK "single,stderr" LOG_CHANNEL stack || true
}

# PsySH (artisan tinker) writes under www-data's home; ensure the dir exists to avoid slow/failed first runs.
_api_ensure_psysh_home() {
    local h
    h=$(getent passwd www-data 2>/dev/null | cut -d: -f6)
    [[ -z "$h" || ! -d "$h" ]] && return 0
    mkdir -p "${h}/.config/psysh" 2>/dev/null || true
    chown -h -R www-data:www-data "${h}/.config" 2>/dev/null || true
}

# Package version from composer.lock — no php artisan / composer (avoids Laravel bootstrap hang on api status).
_api_lock_package_version() {   # <package> [<dir>]
    local pkg="$1" lock="${2:-${CIPI_API_ROOT}}/composer.lock"
    [[ -f "$lock" ]] && command -v jq >/dev/null 2>&1 || return 1
    jq -r --arg n "$pkg" '.packages[] | select(.name == $n) | .version' "$lock" 2>/dev/null | head -1
}

# What is actually installed: every locked package with its version and the
# exact dist/source reference, hashed. `composer require` rewrites the lock's
# content-hash even when it resolves to the same packages, so the lock file
# itself cannot tell "updated" from "already current" — this can.
_api_lock_fingerprint() {
    local lock="${CIPI_API_ROOT}/composer.lock"
    [[ -f "$lock" ]] && command -v jq >/dev/null 2>&1 || { echo ""; return 0; }
    jq -r '[(.packages // [])[], (.["packages-dev"] // [])[]]
        | map("\(.name)@\(.version)#\(.dist.reference // .source.reference // "")")
        | sort | .[]' "$lock" 2>/dev/null | sha256sum | awk '{print $1}'
}

# Absolute path to panel SQLite DB from .env (default Laravel relative path).
_api_panel_sqlite_path() {
    local envf="${CIPI_API_ROOT}/.env" raw
    [[ -f "$envf" ]] || return 1
    grep -q '^DB_CONNECTION=sqlite' "$envf" 2>/dev/null || return 1
    raw=$(grep '^DB_DATABASE=' "$envf" 2>/dev/null | head -1 | cut -d= -f2- | tr -d '[:space:]"\r')
    [[ -z "$raw" || "$raw" == "null" ]] && raw="database/database.sqlite"
    if [[ "$raw" =~ ^/ ]]; then
        echo "$raw"
    else
        echo "${CIPI_API_ROOT}/${raw}"
    fi
}

# Pending Cipi API jobs: direct sqlite3 when possible; tinker only as fallback (short timeout).
_api_pending_jobs_count() {
    local envf="${CIPI_API_ROOT}/.env" db c
    if [[ -f "$envf" ]] && grep -q '^DB_CONNECTION=sqlite' "$envf" 2>/dev/null; then
        db=$(_api_panel_sqlite_path) || true
        if [[ -n "$db" && -f "$db" ]] && command -v sqlite3 >/dev/null 2>&1; then
            c=$(sqlite3 "$db" "SELECT COUNT(*) FROM cipi_jobs WHERE status IN ('pending','running');" 2>/dev/null)
            [[ -n "$c" && "$c" =~ ^[0-9]+$ ]] && { echo "$c"; return; }
        fi
    fi
    c=$(cd "${CIPI_API_ROOT}" && _api_timeout 20 sudo -u www-data env HOME=/tmp php artisan tinker --execute="echo \CipiApi\Models\CipiJob::whereIn('status',['pending','running'])->count();" 2>/dev/null) || c="?"
    [[ -z "$c" ]] && c="?"
    echo "$c"
}

# Terminal checklist (no whiptail): toggle numbers, Enter to confirm. Default: all on,
# but the ones given by name alone (_API_ABILITIES_BY_NAME).
# NOTE: This is often run inside $(...) for assignment; stdout is captured, so all UI must go to stderr.
#       Reads must use /dev/tty so input is not lost when stdin is not the TTY in a subshell.
_api_token_select_abilities() {
    local -a keys descs
    local k d
    while IFS='|' read -r k d; do
        [[ -z "$k" ]] && continue
        keys+=("$k")
        descs+=("$d")
    done < <(_api_ability_lines)

    local n=${#keys[@]}
    local -a sel=()
    local i
    for ((i = 0; i < n; i++)); do
        sel[i]=1
        if _api_ability_by_name "${keys[i]}"; then sel[i]=0; fi
    done

    while true; do
        echo "" >&2
        echo -e "${BOLD}Token abilities${NC}  ${DIM}· toggle number(s) · ${BOLD}a${DIM}=all · ${BOLD}n${DIM}=none · ${BOLD}f${DIM}=full access · ${BOLD}Enter${DIM}=confirm${NC}" >&2
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" >&2
        for ((i = 0; i < n; i++)); do
            local mark
            if [[ ${sel[i]} -eq 1 ]]; then
                mark="${GREEN}✓${NC}"
            else
                mark="${DIM}·${NC}"
            fi
            printf "  %b  %2d  ${CYAN}%-18s${NC} %s\n" "$mark" "$((i + 1))" "${keys[i]}" "${descs[i]}" >&2
        done
        echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" >&2
        printf "${CYAN}›${NC} " >&2
        local choice=""
        if [[ -r /dev/tty ]]; then
            read -r choice </dev/tty || true
        else
            read -r choice || true
        fi
        choice=$(echo "$choice" | tr '[:upper:]' '[:lower:]' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        [[ -z "$choice" ]] && break
        case "$choice" in
            f | full | full-access)
                # Not "all of the above": the wildcard, which also covers
                # what later versions of the API add.
                echo -e "  ${GREEN}✓${NC} Full access — every ability, including the ones later versions add" >&2
                # An ability full access does not cover stays as it was ticked.
                local full="*"
                for ((i = 0; i < n; i++)); do
                    _api_ability_by_name "${keys[i]}" || continue
                    if [[ ${sel[i]} -eq 1 ]]; then full+=",${keys[i]}"
                    else echo -e "  ${DIM}·${NC} not ${CYAN}${keys[i]}${NC}: it is given by name (tick it, then f)" >&2; fi
                done
                echo "$full"
                return 0
                ;;
            a | all)
                for ((i = 0; i < n; i++)); do
                    sel[i]=1
                done
                ;;
            n | none)
                for ((i = 0; i < n; i++)); do
                    sel[i]=0
                done
                ;;
            *)
                local tok
                for tok in $choice; do
                    tok=${tok//,/}
                    [[ "$tok" =~ ^[0-9]+$ ]] || continue
                    local idx=$((tok - 1))
                    if ((idx >= 0 && idx < n)); then
                        sel[idx]=$((1 - sel[idx]))
                    fi
                done
                ;;
        esac
    done

    local out=()
    for ((i = 0; i < n; i++)); do
        [[ ${sel[i]} -eq 1 ]] && out+=("${keys[i]}")
    done
    if ((${#out[@]} == 0)); then
        error "Select at least one ability."
        return 1
    fi
    local IFS=,
    echo "${out[*]}"
}

# The addresses the API answers, for a first install: --allow-ips=, or asked at
# a terminal. Never guessed — the address of whoever installs is often not the
# one of the panel that will call, and it changes. Nothing said: everyone, as
# before. Comes back empty for that, else a comma-separated list, checked.
_api_setup_allow_ips() {   # <variable>
    local __var="$1" given="" e hint
    local -a list=() out=()
    if [[ -n "${ARG_allow_ips+x}" ]]; then
        given="${ARG_allow_ips}"
        [[ -n "$given" && "$given" != "true" ]] || { error "--allow-ips takes addresses: --allow-ips=203.0.113.7,10.0.0.0/8 (or --allow-ips='*' for everyone)"; return 1; }
    elif [[ -t 0 && ! -f "${CIPI_API_IP_WHITELIST}" ]]; then
        echo ""
        echo -e "${BOLD}Who may call the API?${NC}"
        echo -e "  ${DIM}The address of each server or office that calls it: the one with the GUI, CI, yours.${NC}"
        hint=$(_api_ipwl_public_ip_hint)
        [[ -z "$hint" ]] || echo -e "  ${DIM}A GUI on this server calls from ${hint}.${NC}"
        echo -e "  ${DIM}Changed at any time: cipi api ip-whitelist${NC}"
        read_input "IP addresses or CIDR, separated by commas (* = everyone)" "*" given
    fi
    IFS=', ' read -r -a list <<< "$given"
    for e in "${list[@]}"; do
        [[ -n "$e" ]] || continue
        _api_ipwl_valid_entry "$e" || { error "Not an IP address or a CIDR: ${e}"; return 1; }
        [[ "$e" == '*' ]] && { printf -v "$__var" '%s' ""; [[ ! -f "${CIPI_API_IP_WHITELIST}" ]] || printf -v "$__var" '%s' '*'; return 0; }
        out+=("$e")
    done
    printf -v "$__var" '%s' "$(IFS=,; echo "${out[*]}")"
}

# ── API SETUP (cipi api [domain]) ──────────────────────────────

# cipi api <domain> [--no-ssl] [--no-token] [--skip-dns-check]
#                  [--cert=<file> --key=<file> [--chain=<file>] | --pem-stdin]
#                  [--allow-ips=<ip|cidr>,…]
# From nothing to a working API in one command: the DNS check first (a name
# that does not point here stops it before anything is installed), the
# install, the certificate, then a token offered on a terminal. Each piece
# stays available on its own: cipi api ssl, cipi api token create.
api_setup() {
    local domain="${1:-}"
    shift || true
    unset ARG_no_ssl ARG_no_token ARG_skip_dns_check ARG_cert ARG_key ARG_chain ARG_pem_stdin ARG_allow_ips
    parse_args "$@"
    [[ -z "$domain" || "$domain" == --* ]] && { error "Usage: cipi api <domain> [--allow-ips=<ip|cidr>,…] [--no-ssl] [--no-token] [--skip-dns-check] [--cert=<file> --key=<file> [--chain=<file>] | --pem-stdin]"; exit 1; }
    validate_domain "$domain" || { error "Invalid domain '${domain}'"; exit 1; }

    # Re-running setup on another domain used to rewrite the vhost without its
    # certificate and leave the old one renewing: changing domain is `move`.
    local cur
    if cur=$(panel_domain api) && [[ "$cur" != "$domain" ]]; then
        error "The API is already configured at ${cur}"
        echo -e "  ${DIM}Change domain: cipi api move ${domain}${NC}"
        echo -e "  ${DIM}Start over:    cipi api remove, then cipi api ${domain}${NC}"
        exit 1
    fi
    panel_domain_check "$domain" api || exit 1
    # The certificate is requested at the end of this command: a name that
    # does not point here yet stops it now, with nothing installed.
    [[ "${ARG_no_ssl:-}" == "true" ]] || panel_dns_check "$domain" || exit 1
    # Asked before anything is installed too: a typo stops it here.
    local _API_SETUP=true allow_ips=""
    _api_setup_allow_ips allow_ips || exit 1

    echo ""; info "Configuring Cipi API at ${domain}..."; echo ""

    # Save config
    mkdir -p "${CIPI_CONFIG}"
    echo "{\"domain\": \"${domain}\"}" | vault_write api.json
    success "Config saved"

    # The www-data sudoers whitelist the panel runs cipi through. Not written
    # by setup.sh any more (5.9.0): it exists only while a panel is installed.
    _panel_sudoers_ensure
    success "Sudoers whitelist for www-data ready"

    # Who may call the API: what was asked, else everyone (*) — readable by www-data
    if [[ -n "$allow_ips" ]]; then
        local -a allow_list=(); IFS=',' read -r -a allow_list <<< "$allow_ips"
        _api_ipwl_write "${allow_list[@]}" || exit 1
        log_action "API IP WHITELIST SET: ${allow_ips}"
    else
        _api_ipwl_ensure_file
    fi
    success "API IP whitelist ready (${CIPI_API_IP_WHITELIST})"

    # Ensure Laravel API app exists
    _api_ensure_laravel_app

    ensure_cipi_api_permissions
    _api_ensure_psysh_home

    # Allow www-data (PHP-FPM) to read apps.json for API endpoints
    step "Configuring apps.json access for API..."
    ensure_apps_json_api_access
    success "apps.json readable by API"

    # Update APP_URL and CIPI_APPS_JSON in Laravel .env
    if [[ -f "${CIPI_API_ROOT}/.env" ]]; then
        panel_env_set "${CIPI_API_ROOT}/.env" APP_URL "https://${domain}" \
            CIPI_APPS_JSON "${CIPI_CONFIG}/apps-public.json" || true
    fi
    _api_ensure_log_stack_env
    _api_ensure_session_driver_env
    _api_apply_sqlite_pragmas

    # PHP-FPM pool for API
    step "PHP-FPM pool..."
    _api_create_fpm_pool
    reload_php_fpm "$(php_system_version)"
    success "PHP-FPM pool (cipi-api)"

    # Nginx vhost for API (no aliases)
    step "Nginx vhost..."
    _api_create_nginx_vhost "$domain"
    ln -sf /etc/nginx/sites-available/cipi-api /etc/nginx/sites-enabled/cipi-api
    reload_nginx
    success "Nginx → ${domain}"

    # Queue worker (systemd) + scheduler & maintenance crons
    step "Queue worker..."
    _api_setup_queue_worker
    success "Queue worker (cipi-queue)"
    step "Scheduler & maintenance cron..."
    _api_setup_cron
    success "Cron (schedule:run + daily maintenance)"

    log_action "API CONFIGURED: $domain"
    cipi_notify \
        "Cipi API configured: ${domain} on $(hostname)" \
        "The panel API was configured.\n\nServer: $(hostname)\nDomain: ${domain}\nTime: $(notify_now)" \
        api_configure

    local ssl_ok=false
    if [[ "${ARG_no_ssl:-}" != "true" ]]; then
        echo ""
        _api_ssl_issue "$domain" && ssl_ok=true
    fi
    local scheme=https
    [[ "$ssl_ok" == "true" ]] || scheme=http

    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "  ${GREEN}${BOLD}Cipi API configured${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "  Domain:     ${CYAN}${scheme}://${domain}${NC}"
    echo -e "  API:        ${CYAN}${scheme}://${domain}/api${NC}"
    echo -e "  Docs:       ${CYAN}${scheme}://${domain}/docs${NC}"
    echo -e "  MCP:        ${CYAN}${scheme}://${domain}/mcp${NC}"
    if _api_ipwl_is_allow_all; then
        echo -e "  Callers:    ${YELLOW}any address, with a token${NC}  ${DIM}(cipi api ip-whitelist set --ips=…)${NC}"
    else
        echo -e "  Callers:    ${CYAN}$(_api_ipwl_entries | paste -sd' ' -)${NC}  ${DIM}(cipi api ip-whitelist)${NC}"
    fi
    _api_access_line
    if [[ "$ssl_ok" != "true" ]]; then
        echo ""
        if [[ "${ARG_no_ssl:-}" == "true" ]]; then
            echo -e "  ${YELLOW}No certificate (--no-ssl).${NC} When ${domain} points here: ${CYAN}cipi api ssl${NC}"
        else
            echo -e "  ${YELLOW}No certificate yet.${NC} Fix what is reported above, then: ${CYAN}cipi api ssl${NC}"
        fi
    fi
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""

    # A token is what every client of this server presents: the GUI panel,
    # cipi-cli, CI, an MCP client. Offered here, on a terminal, so a first
    # install ends ready to use; a script (no terminal) and --no-token get
    # the command instead.
    if [[ "${ARG_no_token:-}" != "true" && -t 0 ]]; then
        echo -e "  ${DIM}An API token is what the GUI panel, cipi-cli, CI and MCP clients use to reach this server.${NC}"
        if confirm_yes "Create an API token now?"; then
            api_token_create
        else
            echo -e "  ${DIM}Later: cipi api token create${NC}"
            echo ""
        fi
    else
        echo -e "  ${BOLD}Next:${NC} cipi api token create  (a token for the GUI, cipi-cli or CI)"
        echo ""
    fi
    [[ "$ssl_ok" == "true" || "${ARG_no_ssl:-}" == "true" ]] || exit 1
}

_api_ensure_laravel_app() {
    if [[ ! -f "${CIPI_API_ROOT}/artisan" ]]; then
        step "Installing Laravel API app..."
        # A private build directory: the fixed /tmp/cipi-api-build could be
        # pre-created by any local user between its removal and the build (5.9.0).
        rm -rf /tmp/cipi-api-build /var/tmp/cipi-api-build.* 2>/dev/null || true
        local build
        build=$(mktemp -d /var/tmp/cipi-api-build.XXXXXXXX) && [[ -n "$build" && -d "$build" ]] || {
            error "Cannot create a build directory under /var/tmp"
            exit 1
        }
        chmod 700 "$build"

        # 1. Create fresh Laravel project
        (cd "$(dirname "$build")" && composer create-project laravel/laravel "$build" --no-interaction --prefer-dist 2>/dev/null) || {
            error "Failed to create Laravel app. Ensure composer is available."
            rm -rf "$build"
            exit 1
        }

        # 2. The cipi/api package, at its latest release
        _api_composer_prepare_github "$build"
        _api_require_release "$build" || {
            error "Failed to install cipi/api from Packagist"
            rm -rf "$build"
            exit 1
        }
        (cd "${build}" && composer require laravel/mcp --no-interaction 2>/dev/null) || true

        # 3. Configure .env
        sed -i "s|^APP_ENV=.*|APP_ENV=production|" "${build}/.env"
        sed -i "s|^APP_DEBUG=.*|APP_DEBUG=false|" "${build}/.env"
        sed -i "s|^QUEUE_CONNECTION=.*|QUEUE_CONNECTION=database|" "${build}/.env"
        if grep -q '^LOG_CHANNEL=' "${build}/.env" 2>/dev/null; then
            sed -i 's|^LOG_CHANNEL=.*|LOG_CHANNEL=stack|' "${build}/.env"
        else
            echo 'LOG_CHANNEL=stack' >> "${build}/.env"
        fi
        if grep -q '^LOG_STACK=' "${build}/.env" 2>/dev/null; then
            sed -i 's|^LOG_STACK=.*|LOG_STACK=single,stderr|' "${build}/.env"
        else
            echo 'LOG_STACK=single,stderr' >> "${build}/.env"
        fi
        if grep -q '^SESSION_DRIVER=' "${build}/.env" 2>/dev/null; then
            sed -i 's|^SESSION_DRIVER=.*|SESSION_DRIVER=array|' "${build}/.env"
        else
            echo 'SESSION_DRIVER=array' >> "${build}/.env"
        fi
        grep -q '^CIPI_APPS_JSON=' "${build}/.env" 2>/dev/null \
            && sed -i "s|^CIPI_APPS_JSON=.*|CIPI_APPS_JSON=${CIPI_CONFIG}/apps-public.json|" "${build}/.env" \
            || echo "CIPI_APPS_JSON=${CIPI_CONFIG}/apps-public.json" >> "${build}/.env"

        # 4. Publish assets and run setup
        (cd "${build}" && php artisan vendor:publish --tag=cipi-assets --force 2>/dev/null) || true
        (cd "${build}" && php artisan key:generate --force 2>/dev/null) || true
        (cd "${build}" && php artisan migrate --force 2>/dev/null) || true
        (cd "${build}" && php artisan cipi:seed-user 2>/dev/null) || true

        # 5. Ensure User model has HasApiTokens trait
        _api_patch_user_model "${build}"

        # 6. Replace default / route with cipi welcome
        [[ -f "${build}/routes/web.php" ]] && \
            sed -i "s/view('welcome')/view('cipi::welcome')/g" "${build}/routes/web.php"

        # 7. Move to final location
        rm -rf "${CIPI_API_ROOT}" 2>/dev/null
        chmod 755 "${build}"  # private (0700) only while it was being built
        mv "${build}" "${CIPI_API_ROOT}"
        chown -R www-data:www-data "${CIPI_API_ROOT}"
        success "Laravel API app + cipi-api package"
    else
        step "Updating cipi-api package..."
        _api_update_package
    fi
}

# cipi/api at its latest release on Packagist, in a Laravel app: the install,
# `cipi api update` (every night) and `cipi api upgrade` all come through here.
# Only a release: up to 6.0.4 a copy in /opt/cipi/cipi-api, which the first
# versions of setup.sh left there, was installed as cipi/api:@dev in its place,
# and a panel that had once required a branch stayed on it. Never a GitHub VCS
# repository either: Composer cloned and scanned the whole repo and hung soft
# updates, while Packagist already had the current release.
_api_require_release() {   # <dir>
    local dir="$1" ver other rc=0
    panel_composer "$dir" config --unset repositories.cipi-api 2>/dev/null || true
    panel_composer "$dir" config minimum-stability stable 2>/dev/null || true
    panel_composer "$dir" config prefer-stable true 2>/dev/null || true
    # One API, under one name. It was andreapollastri/cipi-api up to 4.2.5, and
    # until December 2026 Packagist had cipi-sh/api as well, from the same
    # repository. Cipi never asked for that one, but where somebody did,
    # Composer kept both: two copies of the same classes, one of them never
    # updated. Out of composer.json only: the require below takes it out of
    # vendor/, and if that fails the API goes on with what it has.
    for other in andreapollastri/cipi-api cipi-sh/api; do
        jq -e --arg n "$other" '.require[$n]' "${dir}/composer.json" >/dev/null 2>&1 || continue
        step "Taking off ${other}: the API is cipi/api"
        panel_composer "$dir" remove "$other" --no-update --no-interaction --no-ansi || warn "${other} is still in ${dir}/composer.json"
    done
    step "Composer require cipi/api from Packagist (timeout ${CIPI_COMPOSER_TIMEOUT:-600}s)..."
    panel_composer "$dir" require cipi/api --no-interaction --prefer-dist --no-ansi || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        warn "Composer require cipi/api failed (exit ${rc})"
        return "$rc"
    fi
    ver=$(_api_lock_package_version "cipi/api" "$dir" 2>/dev/null) || ver=""
    if [[ ! "$ver" =~ ^v?[0-9]+(\.[0-9]+)+$ ]]; then
        warn "cipi/api went in as ${ver:-nothing}, which is not a release"
        return 1
    fi
    return 0
}

# Soft-update cipi/api in the installed app (_api_require_release).
_api_update_package() {
    local composer_rc=0

    _api_stop_queue_for_update
    _api_composer_prepare_github "${CIPI_API_ROOT}"

    # The tree is www-data's, and so is everything Composer runs from it: its
    # plugins, the scripts in composer.json. Composer runs there as www-data
    # (panel_composer in common.sh) — as root it ran whatever the panel's
    # user had put in that tree. What root left in it over the years goes
    # back to www-data first: -h -R changes a link, never what it points at.
    chown -h -R www-data:www-data "${CIPI_API_ROOT}" 2>/dev/null || true

    _api_require_release "${CIPI_API_ROOT}" || composer_rc=$?

    step "Reclaiming API permissions & running migrations..."
    chown -h -R www-data:www-data "${CIPI_API_ROOT}" 2>/dev/null || true
    (cd "${CIPI_API_ROOT}" && _api_timeout 120 sudo -u www-data php artisan vendor:publish --tag=cipi-assets --force) || true
    (cd "${CIPI_API_ROOT}" && _api_timeout 180 sudo -u www-data php artisan migrate --force) || true
    _api_sync_token_abilities_file 2>/dev/null || true
    systemctl start cipi-queue 2>/dev/null || systemctl restart cipi-queue 2>/dev/null || true
    if [[ "$composer_rc" -ne 0 ]]; then
        return "$composer_rc"
    fi
    success "cipi-api package updated"
    return 0
}

_api_patch_user_model() {
    local base="$1"
    local user_model="${base}/app/Models/User.php"
    [[ ! -f "$user_model" ]] && return
    if ! grep -q 'HasApiTokens' "$user_model"; then
        sed -i '/^use Illuminate\\Foundation\\Auth\\User as Authenticatable;/a use Laravel\\Sanctum\\HasApiTokens;' "$user_model"
        sed -i 's/use HasFactory, Notifiable;/use HasApiTokens, HasFactory, Notifiable;/' "$user_model"
    fi
}

_api_setup_queue_worker() {
    # --max-time/--max-jobs recycle the worker periodically: PHP long-running
    # processes leak memory; without recycling, the queue degrades silently.
    cat > /etc/systemd/system/cipi-queue.service <<SYSTEMD
[Unit]
Description=Cipi API Queue Worker
After=network.target

[Service]
User=www-data
Group=www-data
WorkingDirectory=${CIPI_API_ROOT}
ExecStart=/usr/bin/php artisan queue:work database --sleep=3 --tries=1 --timeout=600 --queue=default --max-time=3600 --max-jobs=200 --rest=1
Restart=always
RestartSec=5
StandardOutput=append:/var/log/cipi-queue.log
StandardError=append:/var/log/cipi-queue.log

[Install]
WantedBy=multi-user.target
SYSTEMD
    systemctl daemon-reload
    systemctl enable cipi-queue 2>/dev/null
    systemctl restart cipi-queue 2>/dev/null
}

# Wire the Laravel scheduler for /opt/cipi/api into system cron and lay down
# a daily maintenance cron. Without this, the cipi-api package's scheduled
# commands (cipi:prune-job-logs daily, cipi:record-server-metrics every
# minute) never fire on the panel app — only on user apps, which have their
# own per-user crontab. Consequences pre-4.5.1:
#  - storage/app/cipi-job-logs/{uuid}.log accumulates forever (one file per
#    deploy / artisan / MCP / sudo cipi call), eventually filling disk →
#    fopen() failures surface as opaque 500s on the panel
#  - cipi_jobs / failed_jobs rows accumulate forever in the panel SQLite
#  - WAL never gets a TRUNCATE checkpoint so database.sqlite-wal stays huge
# Idempotent: full file rewrite each time; no per-line dedup needed.
_api_setup_cron() {
    cat > /etc/cron.d/cipi-api <<CRON
# === CIPI API CRON ===
# Managed by 'cipi api'. Do not edit by hand — rewritten on each setup/update/upgrade.
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# Laravel scheduler — drives the cipi-api package's scheduled commands
# (cipi:prune-job-logs daily @ 03:30, cipi:record-server-metrics every minute).
# Goes to /dev/null because per-command output already lands in laravel.log.
* * * * * www-data /usr/bin/php ${CIPI_API_ROOT}/artisan schedule:run >> /dev/null 2>&1

# Daily maintenance @ 04:15 — keeps the panel SQLite small and snappy:
#  - prune Laravel failed_jobs older than 14 days
#  - prune cipi_jobs (completed/failed) older than 14 days
#  - prune the server-metrics table (cipi:record-server-metrics writes one
#    row/minute → ~1440/day; left unbounded it slows every dashboard query
#    until FPM workers hit request_terminate_timeout and 500)
#  - WAL checkpoint(TRUNCATE) so database.sqlite-wal doesn't grow unbounded
15 4 * * * www-data /usr/local/bin/cipi-api-maintain >> /var/log/cipi-api-maintain.log 2>&1

# Nightly soft update @ 04:30 — composer update + migrations (after cipi self-update @ 03:50).
30 4 * * * root /usr/local/bin/cipi-cron-notify api-update /usr/local/bin/cipi-api-update >> /var/log/cipi-api-update.log 2>&1
CRON
    chmod 644 /etc/cron.d/cipi-api

    # Maintenance helper kept out of the crontab itself so we can extend it
    # later without re-touching cron.d. Runs as www-data via cron.d above.
    cat > /usr/local/bin/cipi-api-maintain <<'MAINTAIN'
#!/bin/bash
# Cipi API daily maintenance — see /etc/cron.d/cipi-api.
set -u
API_ROOT="/opt/cipi/api"
DB_FILE=""
if [[ -f "${API_ROOT}/.env" ]] && grep -q '^DB_CONNECTION=sqlite' "${API_ROOT}/.env" 2>/dev/null; then
    raw=$(grep '^DB_DATABASE=' "${API_ROOT}/.env" 2>/dev/null | head -1 | cut -d= -f2- | tr -d '[:space:]"\r')
    [[ -z "$raw" || "$raw" == "null" ]] && raw="database/database.sqlite"
    if [[ "$raw" =~ ^/ ]]; then
        DB_FILE="$raw"
    else
        DB_FILE="${API_ROOT}/${raw}"
    fi
fi

echo "[$(date '+%F %T')] cipi-api-maintain start"

# Prune failed_jobs older than 14 days (built-in Laravel command).
if [[ -f "${API_ROOT}/artisan" ]]; then
    (cd "${API_ROOT}" && /usr/bin/php artisan queue:prune-failed --hours=336 2>&1) || true
fi

# Prune cipi_jobs older than 14 days (completed/failed only — never running/pending).
# Direct sqlite3 keeps this independent of the cipi-api package version.
if [[ -n "$DB_FILE" && -f "$DB_FILE" ]] && command -v sqlite3 >/dev/null 2>&1; then
    deleted=$(/usr/bin/sqlite3 "$DB_FILE" \
        "DELETE FROM cipi_jobs WHERE status IN ('completed','failed') AND created_at < datetime('now','-14 days'); SELECT changes();" 2>/dev/null)
    echo "  cipi_jobs pruned: ${deleted:-0}"

    # Jobs whose output holds a password — app create (SSH + database), db
    # create, db password — are kept one day, not fourteen (5.8.3). The panel,
    # cipi-cli and the SDK read the result as the job completes; nothing reads
    # it later. Same guard: finished jobs only, never running/pending.
    sdeleted=$(/usr/bin/sqlite3 "$DB_FILE" \
        "DELETE FROM cipi_jobs WHERE status IN ('completed','failed') AND type IN ('app-create','db-create','db-password') AND created_at < datetime('now','-1 day'); SELECT changes();" 2>/dev/null)
    echo "  cipi_jobs with credentials pruned: ${sdeleted:-0}"

    # Prune the server-metrics table. cipi:record-server-metrics inserts one
    # row every minute; nothing in the package prunes it, so over weeks it
    # grows to hundreds of thousands of rows and every dashboard/server query
    # full-scans it until FPM hits request_terminate_timeout → opaque 500s.
    # Table/column names are discovered from the schema so this stays correct
    # across cipi-api package versions (mirrors the cipi_jobs approach).
    mtable=$(/usr/bin/sqlite3 "$DB_FILE" \
        "SELECT name FROM sqlite_master WHERE type='table' AND name LIKE '%metric%' ORDER BY (name='cipi_server_metrics') DESC, length(name) LIMIT 1;" 2>/dev/null)
    if [[ -n "$mtable" ]]; then
        mcol=$(/usr/bin/sqlite3 "$DB_FILE" \
            "SELECT name FROM pragma_table_info('${mtable}') WHERE name IN ('created_at','recorded_at','timestamp','measured_at','created') ORDER BY (name='created_at') DESC LIMIT 1;" 2>/dev/null)
        if [[ -n "$mcol" ]]; then
            mdeleted=$(/usr/bin/sqlite3 "$DB_FILE" \
                "DELETE FROM \"${mtable}\" WHERE \"${mcol}\" < datetime('now','-14 days'); SELECT changes();" 2>/dev/null)
            echo "  ${mtable} pruned: ${mdeleted:-0}"
        else
            echo "  ${mtable}: no known timestamp column — skipped"
        fi
    fi

    # WAL checkpoint — reclaims space from database.sqlite-wal that 'PASSIVE'
    # checkpoints don't reclaim under concurrent FPM+queue writers.
    /usr/bin/sqlite3 "$DB_FILE" "PRAGMA wal_checkpoint(TRUNCATE);" >/dev/null 2>&1 || true
    echo "  WAL checkpoint: ok"
fi

echo "[$(date '+%F %T')] cipi-api-maintain done"
MAINTAIN
    chmod 755 /usr/local/bin/cipi-api-maintain
    chown root:root /usr/local/bin/cipi-api-maintain

    cat > /usr/local/bin/cipi-api-update <<'UPDATE'
#!/bin/bash
# Cipi API nightly soft update (cipi api update) — see /etc/cron.d/cipi-api.
set -u

LOCK=/run/cipi-api-update.lock
exec 9>"$LOCK"
flock -n 9 || { echo "[$(date '+%F %T')] already running — skip"; exit 0; }

if [[ ! -f /etc/cipi/api.json ]]; then
    echo "[$(date '+%F %T')] API not configured — skip"
    exit 0
fi
if [[ ! -f /opt/cipi/api/artisan ]]; then
    echo "[$(date '+%F %T')] Panel API not installed — skip"
    exit 0
fi

echo "[$(date '+%F %T')] cipi-api-update start"
/usr/local/bin/cipi api update
rc=$?
if [[ $rc -eq 0 ]]; then
    echo "[$(date '+%F %T')] cipi-api-update done"
else
    echo "[$(date '+%F %T')] cipi-api-update failed (exit $rc)"
fi
exit $rc
UPDATE
    chmod 755 /usr/local/bin/cipi-api-update
    chown root:root /usr/local/bin/cipi-api-update

    # Logrotate for the maintenance log (don't grow forever).
    if [[ -d /etc/logrotate.d ]]; then
        cat > /etc/logrotate.d/cipi-api-maintain <<'LR'
/var/log/cipi-api-maintain.log {
    su root adm
    weekly
    missingok
    rotate 8
    compress
    delaycompress
    notifempty
    copytruncate
}
LR
        cat > /etc/logrotate.d/cipi-api-update <<'LR'
/var/log/cipi-api-update.log {
    su root adm
    weekly
    missingok
    rotate 8
    compress
    delaycompress
    notifempty
    copytruncate
}
LR
    fi
}

# The panel is token-only (Sanctum). The 'web' middleware group on Laravel's
# default welcome route still runs StartSession, which writes one file per
# anonymous hit under the 'file' driver — bots and uptime checks accumulate
# thousands over weeks until scandir() on the sessions dir stalls FPM
# workers past request_terminate_timeout, surfacing as 500s on '/'. Switching
# to the 'array' driver keeps sessions in-memory for the lifetime of the
# request and writes nothing to disk; CSRF for any future form would need to
# be revisited, but there are no stateful forms in the panel.
_api_ensure_session_driver_env() {
    local envf="${CIPI_API_ROOT}/.env"
    [[ -f "$envf" ]] || return 0
    panel_env_set "$envf" SESSION_DRIVER array || true
}

_api_create_fpm_pool() {
    # Sized for a panel API that fans out to long sync ops (deploy, artisan,
    # MCP, sudo cipi …). Old defaults (max_children=10, no slowlog) led to
    # silent 500s when workers were SIGKILL'd at request_terminate_timeout
    # before Laravel could write to laravel.log.
    #
    # Optional $1 = PHP version (default: current system CLI, fallback 8.5).
    # `cipi php switch` has a twin writer in php.sh (_php_write_api_fpm_pool)
    # that also re-homes the pool and recreates /run/php/cipi-api.sock.
    local v="${1:-}" pv
    if [[ -z "$v" ]]; then
        v=$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;' 2>/dev/null || echo "8.5")
    fi
    mkdir -p "/etc/php/${v}/fpm/pool.d" /run/php
    cat > "/etc/php/${v}/fpm/pool.d/cipi-api.conf" <<POOL
[cipi-api]
user = www-data
group = www-data
listen = /run/php/cipi-api.sock
listen.owner = www-data
listen.group = www-data
listen.mode = 0660
listen.backlog = 1024
pm = dynamic
pm.max_children = 25
pm.start_servers = 4
pm.min_spare_servers = 2
pm.max_spare_servers = 8
pm.max_requests = 200
pm.process_idle_timeout = 60s
pm.status_path = /cipi-api-fpm-status
request_terminate_timeout = 300
request_slowlog_timeout = 30
slowlog = /var/log/cipi-api-fpm-slow.log
catch_workers_output = yes
decorate_workers_output = no
php_admin_value[open_basedir] = ${CIPI_API_ROOT}/:/tmp/:/etc/cipi/:/proc/:/usr/local/bin/
php_admin_value[upload_max_filesize] = 64M
php_admin_value[post_max_size] = 64M
php_admin_value[memory_limit] = 256M
php_admin_value[max_execution_time] = 300
php_admin_value[error_log] = /var/log/cipi-api-php-error.log
php_admin_flag[log_errors] = on
$(fpm_pool_hardening "$v")
POOL
    for pv in 7.4 8.0 8.1 8.2 8.3 8.4 8.5 8.6; do
        [[ "$pv" == "$v" ]] && continue
        rm -f "/etc/php/${pv}/fpm/pool.d/cipi-api.conf" 2>/dev/null || true
    done
    : > /var/log/cipi-api-fpm-slow.log 2>/dev/null || true
    : > /var/log/cipi-api-php-error.log 2>/dev/null || true
    chown www-data:adm /var/log/cipi-api-fpm-slow.log /var/log/cipi-api-php-error.log 2>/dev/null || true
    chmod 640 /var/log/cipi-api-fpm-slow.log /var/log/cipi-api-php-error.log 2>/dev/null || true
}

_api_create_nginx_vhost() {
    local domain="$1" tun="" https=""
    if panel_on_cf_tunnel api "$domain"; then
        tun=$'\n'"$(panel_tunnel_block)"
        https=$'\n        fastcgi_param HTTPS $cipi_https if_not_empty;'
    fi
    cat > /etc/nginx/sites-available/cipi-api <<EOF
server {
    listen 80;
    listen [::]:80;
    server_name ${domain};
    root ${CIPI_API_ROOT}/public;${tun}
    index index.php;
    access_log /var/log/nginx/cipi-api-access.log;
    error_log /var/log/nginx/cipi-api-error.log;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    client_max_body_size 256M;
    # No `alias` here: the server's root is already .../public, and try_files
    # under an alias is the combination CVE-2026-125283 was in (nginx < 1.31.9).
    location /api-docs {
        try_files \$uri =404;
    }
    # FPM status page (used by 'cipi api status' to report active/idle
    # workers, queue depth, slow requests). Local-only.
    location = /cipi-api-fpm-status {
        allow 127.0.0.1;
        allow ::1;
        deny all;
        fastcgi_pass unix:/run/php/cipi-api.sock;
        fastcgi_param SCRIPT_FILENAME \$fastcgi_script_name;
        include fastcgi_params;
    }
    location / {
        try_files \$uri \$uri/ /index.php?\$query_string;
    }
    location ~ \.php$ {
        fastcgi_pass unix:/run/php/cipi-api.sock;
        fastcgi_param SCRIPT_FILENAME \$realpath_root\$fastcgi_script_name;${https}
        include fastcgi_params;
        fastcgi_hide_header X-Powered-By;
        fastcgi_read_timeout 300;
        fastcgi_send_timeout 300;
        fastcgi_connect_timeout 60;
        fastcgi_buffers 16 32k;
        fastcgi_buffer_size 64k;
        fastcgi_busy_buffers_size 128k;
        fastcgi_intercept_errors off;
    }
    location ~ /\.(?!well-known) { deny all; }
    error_page 404 /index.php;
}
EOF
}

# ── API UPDATE (cipi api update) ───────────────────────────────

api_update() {
    [[ ! -f "${CIPI_API_CONFIG}" ]] && { error "API not configured. Run: cipi api <domain>"; exit 1; }
    [[ ! -f "${CIPI_API_ROOT}/artisan" ]] && { error "Laravel API app not found."; exit 1; }

    echo ""; info "Updating API (cipi/api via Packagist, same as upgrade)..."; echo ""

    ensure_cipi_api_permissions

    local fp_before ver_before
    fp_before=$(_api_lock_fingerprint)
    ver_before=$(_api_lock_package_version "cipi/api" 2>/dev/null || true)

    # Soft update = package bump only. Full Laravel rebuild: cipi api upgrade.
    if ! _api_update_package; then
        error "Composer update failed (timed out or error). Try: cipi api upgrade"
        systemctl start cipi-queue 2>/dev/null || true
        exit 1
    fi

    step "API runtime hardening..."
    _api_ensure_log_stack_env
    _api_ensure_session_driver_env
    _api_apply_sqlite_pragmas
    _api_setup_cron
    reload_php_fpm "$(php_system_version)"

    _api_show_versions

    # The nightly cron runs this every day: only a change in the locked
    # packages is an update worth logging and announcing. An unreadable lock
    # (empty fingerprint) counts as a change rather than hiding a real one.
    local fp_after ver_after
    fp_after=$(_api_lock_fingerprint)
    if [[ -n "$fp_before" && "$fp_before" == "$fp_after" ]]; then
        echo ""; success "API already up to date — no package changed"; echo ""
        return 0
    fi
    ver_after=$(_api_lock_package_version "cipi/api" 2>/dev/null || true)

    log_action "API UPDATED: cipi/api ${ver_before:-?} → ${ver_after:-?}"
    cipi_notify \
        "Cipi API updated on $(hostname)" \
        "The panel API was updated.\n\nServer: $(hostname)\ncipi/api: ${ver_before:-?} → ${ver_after:-?}\nTime: $(notify_now)" \
        api_update
    echo ""; success "API updated successfully"; echo ""
}

# ── API UPGRADE (cipi api upgrade) ────────────────────────────

api_upgrade() {
    [[ ! -f "${CIPI_API_CONFIG}" ]] && { error "API not configured. Run: cipi api <domain>"; exit 1; }
    [[ ! -f "${CIPI_API_ROOT}/artisan" ]] && { error "Laravel API app not found."; exit 1; }

    local domain; domain=$(vault_read api.json | jq -r '.domain')

    echo ""
    echo -e "${YELLOW}${BOLD}Full rebuild: fresh Laravel + cipi-api package${NC}"
    echo -e "${YELLOW}Preserves: .env, database (SQLite), SSL, tokens${NC}"
    echo ""

    # Stop queue worker
    systemctl stop cipi-queue 2>/dev/null || true

    # 1. Backup critical data
    step "Backing up..."
    # mktemp, not a name built from the clock: a dir under /tmp that any user
    # could pre-create would have handed them the panel .env and token DB.
    local backup_dir
    backup_dir=$(mktemp -d /var/tmp/cipi-api-backup.XXXXXXXX) && [[ -n "$backup_dir" && -d "$backup_dir" ]] || {
        error "Cannot create a backup directory under /var/tmp"
        systemctl start cipi-queue 2>/dev/null || true
        exit 1
    }
    chmod 700 "$backup_dir"
    # Read as www-data: what root copies from these two names ends up in the
    # new tree, owned by www-data — whatever file they had been made to
    # point at.
    panel_backup_file "${CIPI_API_ROOT}/.env" "${backup_dir}/.env"
    panel_backup_file "${CIPI_API_ROOT}/database/database.sqlite" "${backup_dir}/database.sqlite"
    success "Backup → $backup_dir"

    # 2. Build new Laravel project
    step "Creating fresh Laravel project..."
    # A private build directory: the fixed /tmp/cipi-api-build could be
    # pre-created by any local user between its removal and the build (5.9.0).
    rm -rf /tmp/cipi-api-build /var/tmp/cipi-api-build.* 2>/dev/null || true
    local build
    build=$(mktemp -d /var/tmp/cipi-api-build.XXXXXXXX) && [[ -n "$build" && -d "$build" ]] || {
        error "Cannot create a build directory under /var/tmp"
        systemctl start cipi-queue 2>/dev/null || true
        exit 1
    }
    chmod 700 "$build"
    (cd "$(dirname "$build")" && composer create-project laravel/laravel "$build" --no-interaction --prefer-dist 2>/dev/null) || {
        error "Failed to create Laravel app."
        rm -rf "$build"
        systemctl start cipi-queue 2>/dev/null || true
        exit 1
    }
    success "Fresh Laravel installed"

    # 3. Install cipi-api package
    step "Installing cipi-api package..."
    # Without it there is nothing to put in the place of the API that runs.
    _api_composer_prepare_github "$build"
    _api_require_release "$build" || {
        error "Failed to install cipi/api from Packagist — the API stays as it is"
        rm -rf "$build"
        systemctl start cipi-queue 2>/dev/null || true
        exit 1
    }
    (cd "${build}" && composer require laravel/mcp --no-interaction 2>/dev/null) || true
    success "cipi-api package installed"

    # 4. Restore .env (keeps APP_KEY, DB credentials, QUEUE_CONNECTION)
    step "Restoring .env..."
    if [[ -f "${backup_dir}/.env" ]]; then
        cp "${backup_dir}/.env" "${build}/.env"
    else
        sed -i "s|^APP_ENV=.*|APP_ENV=production|" "${build}/.env"
        sed -i "s|^APP_DEBUG=.*|APP_DEBUG=false|" "${build}/.env"
        sed -i "s|^QUEUE_CONNECTION=.*|QUEUE_CONNECTION=database|" "${build}/.env"
        (cd "${build}" && php artisan key:generate --force 2>/dev/null) || true
    fi
    if grep -q '^LOG_STACK=' "${build}/.env" 2>/dev/null; then
        sed -i 's|^LOG_STACK=.*|LOG_STACK=single,stderr|' "${build}/.env"
    else
        echo 'LOG_STACK=single,stderr' >> "${build}/.env"
    fi
    success ".env restored"

    # 5. Restore database
    step "Restoring database..."
    if [[ -f "${backup_dir}/database.sqlite" ]]; then
        cp "${backup_dir}/database.sqlite" "${build}/database/database.sqlite"
    fi
    success "Database restored"

    # 6. Patch User model, publish assets, run new migrations
    _api_patch_user_model "${build}"
    (cd "${build}" && php artisan vendor:publish --tag=cipi-assets --force 2>/dev/null) || true
    (cd "${build}" && php artisan migrate --force 2>/dev/null) || true
    (cd "${build}" && php artisan cipi:seed-user 2>/dev/null) || true
    if [[ -f "${build}/vendor/cipi/api/token-abilities.txt" ]]; then
        cp "${build}/vendor/cipi/api/token-abilities.txt" "${build}/token-abilities.txt"
    fi
    [[ -f "${build}/routes/web.php" ]] && \
        sed -i "s/view('welcome')/view('cipi::welcome')/g" "${build}/routes/web.php"
    success "Migrations & assets"

    # 7. Swap in the new build
    step "Swapping..."
    rm -rf "${CIPI_API_ROOT}.old" 2>/dev/null
    mv "${CIPI_API_ROOT}" "${CIPI_API_ROOT}.old" 2>/dev/null || true
    chmod 755 "${build}"  # private (0700) only while it was being built
    mv "${build}" "${CIPI_API_ROOT}"
    chown -R www-data:www-data "${CIPI_API_ROOT}"
    _api_sync_token_abilities_file 2>/dev/null || true
    _api_ensure_log_stack_env
    _api_ensure_session_driver_env
    _api_apply_sqlite_pragmas
    _api_setup_cron
    success "App replaced"

    # 8. Restart services
    systemctl restart cipi-queue 2>/dev/null || true
    reload_php_fpm "$(php_system_version)"

    # 9. Show result
    _api_show_versions

    log_action "API UPGRADED (full rebuild)"
    cipi_notify \
        "Cipi API upgraded on $(hostname)" \
        "The panel API was fully rebuilt.\n\nServer: $(hostname)\nTime: $(notify_now)" \
        api_upgrade
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "  ${GREEN}${BOLD}Upgrade complete${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "  Old version kept at: ${CYAN}${CIPI_API_ROOT}.old${NC}"
    echo -e "  Backup:              ${CYAN}${backup_dir}${NC}"
    echo ""
    echo -e "  Remove after testing:  ${DIM}rm -rf ${CIPI_API_ROOT}.old${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
}

# ── API STATUS (cipi api status) ──────────────────────────────

api_status() {
    [[ ! -f "${CIPI_API_CONFIG}" ]] && { error "API not configured. Run: cipi api <domain>"; exit 1; }
    [[ ! -f "${CIPI_API_ROOT}/artisan" ]] && { error "Laravel API app not found."; exit 1; }

    ensure_cipi_api_permissions
    _api_ensure_psysh_home

    local domain; domain=$(vault_read api.json | jq -r '.domain' 2>/dev/null)

    echo ""
    echo -e "${BOLD}Cipi API Status${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "  Domain:     ${CYAN}https://${domain}${NC}"
    if [[ -n "$domain" && "$domain" != "null" ]] && domain_is_used_by_other_app "$domain"; then
        echo -e "  ${YELLOW}Shares its domain with app '${DOMAIN_USED_BY_APP}' — nginx serves only one of them.${NC}"
        echo -e "  ${DIM}Give the API a subdomain of its own: cipi api move <domain>${NC}"
    fi

    # Queue first (no DB) so output is useful even if artisan is slow or stuck
    local queue_status
    if systemctl is-active cipi-queue &>/dev/null; then
        queue_status="${GREEN}running${NC}"
    else
        queue_status="${RED}stopped${NC}"
    fi
    echo -e "  Queue:      ${queue_status}"
    _api_access_line

    _api_show_versions

    local pending
    pending=$(_api_pending_jobs_count)
    echo -e "  Jobs:       ${CYAN}${pending} pending${NC}"

    _api_show_fpm_summary

    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
}

# Read /cipi-api-fpm-status (local) via the unix socket and extract a 1-line
# summary: active/idle workers and listen queue. Falls back gracefully when
# the endpoint is not configured (older installs pre-4.5.0).
_api_show_fpm_summary() {
    command -v curl >/dev/null 2>&1 || return 0
    local domain status active idle queue slow_count
    domain=$(vault_read api.json | jq -r '.domain' 2>/dev/null)
    [[ -z "$domain" || "$domain" == "null" ]] && return 0
    status=$(_api_timeout 5 curl -sk --max-time 4 \
        --resolve "${domain}:443:127.0.0.1" \
        --resolve "${domain}:80:127.0.0.1" \
        "https://${domain}/cipi-api-fpm-status" 2>/dev/null) || status=""
    # The header: on the Cloudflare tunnel :80 answers what came through it only.
    [[ -z "$status" ]] && status=$(_api_timeout 5 curl -s --max-time 4 \
        -H 'CF-Ray: cipi' --resolve "${domain}:80:127.0.0.1" \
        "http://${domain}/cipi-api-fpm-status" 2>/dev/null) || true
    if [[ -n "$status" ]] && echo "$status" | grep -q '^pool:'; then
        active=$(echo "$status" | awk -F: '/^active processes:/   {gsub(/ /,"",$2); print $2}')
        idle=$(echo   "$status" | awk -F: '/^idle processes:/     {gsub(/ /,"",$2); print $2}')
        queue=$(echo  "$status" | awk -F: '/^listen queue:/       {gsub(/ /,"",$2); print $2}')
        echo -e "  Workers:    ${CYAN}${active:-?} active · ${idle:-?} idle · queue ${queue:-0}${NC}"
    fi
    if [[ -f /var/log/cipi-api-fpm-slow.log ]]; then
        slow_count=$(grep -c '^\[' /var/log/cipi-api-fpm-slow.log 2>/dev/null || echo 0)
        if [[ -n "$slow_count" && "$slow_count" -gt 0 ]]; then
            echo -e "  Slowlog:    ${YELLOW}${slow_count} slow request(s)${NC} ${DIM}/var/log/cipi-api-fpm-slow.log${NC}"
        fi
    fi
}

_api_show_versions() {
    local laravel_ver cipi_api_ver
    laravel_ver=$(_api_lock_package_version "laravel/framework")
    laravel_ver="${laravel_ver#v}"
    [[ -z "$laravel_ver" ]] && laravel_ver=$(_api_timeout 12 bash -c "cd \"${CIPI_API_ROOT}\" && sudo -u www-data env HOME=/tmp php artisan --version 2>/dev/null" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
    [[ -z "$laravel_ver" ]] && laravel_ver="unknown"

    cipi_api_ver=$(_api_lock_package_version "cipi/api")
    [[ -z "$cipi_api_ver" ]] && cipi_api_ver=$(panel_composer "${CIPI_API_ROOT}" show cipi/api 2>/dev/null < /dev/null | sed -n 's/^[[:space:]]*versions[[:space:]]*:[[:space:]]*//p' | head -1)
    cipi_api_ver="${cipi_api_ver#v}"
    [[ -z "$cipi_api_ver" ]] && cipi_api_ver="dev"
    echo -e "  Laravel:    ${CYAN}${laravel_ver}${NC}"
    echo -e "  cipi-api:   ${CYAN}${cipi_api_ver}${NC}"
}

# ── API SSL (cipi api ssl) ─────────────────────────────────────

# Request (or re-install) the certificate of the API domain and switch the
# vhost to HTTPS. Returns 1 when certbot fails; the DNS check is the caller's.
_api_ssl_issue() {
    local domain="$1" pre=0 own=false
    # A certificate of the operator's own (--cert= --key=, --pem-stdin) in
    # place of Let's Encrypt's; one that is in use is replaced only when told
    # to (--replace-custom). lib/custom-cert.sh — read only when one is given
    # or on this server: without one, this is the Let's Encrypt path as it was.
    if [[ -n "${ARG_cert:-}${ARG_key:-}${ARG_chain:-}${ARG_pem_stdin:-}" \
        || -s "${CIPI_CUSTOM_CERT_DIR:-/etc/ssl/cipi-custom}/cipi-api/cert.pem" ]]; then
        own=true
        # shellcheck source=/dev/null
        source "${CIPI_LIB}/custom-cert.sh"
        panel_custom_cert_before api "$domain" || pre=$?
        case "$pre" in 1) return 1 ;; 2) return 0 ;; esac
    fi
    local -a ca=()
    mapfile -t ca < <(certbot_ca_args)
    step "Installing SSL for ${domain} ($(certbot_ca_label))..."
    echo ""
    if certbot --nginx -d "${domain}" "${ca[@]}" \
        --cert-name "${domain}" \
        --non-interactive \
        --agree-tos \
        --register-unsafely-without-email \
        --redirect 2>&1 | certbot_output_filter; then
        [[ "$own" == true ]] && panel_custom_cert_after api 0
        # On the tunnel, certbot's redirect on :80 would send it round in circles.
        if panel_on_cf_tunnel api "$domain"; then panel_vhost_sync api || true
        else nginx -t 2>&1 && systemctl reload nginx 2>/dev/null || true; fi
        log_action "API SSL INSTALLED: $domain"
        cipi_notify \
            "Cipi API SSL installed: ${domain} on $(hostname)" \
            "SSL was installed for the panel API.\n\nServer: $(hostname)\nDomain: ${domain}\nTime: $(notify_now)" \
            api_ssl
        echo ""; success "SSL installed for ${domain}"
        return 0
    fi
    echo ""
    [[ "$own" == true ]] && panel_custom_cert_after api 1
    error "SSL failed for ${domain}. Check: the name points here, port 80 is open, no rate limit at $(certbot_ca_label)."
    echo -e "  ${DIM}Then: cipi api ssl — or a certificate of your own: cipi api ssl --cert=<file> --key=<file>${NC}"
    return 1
}

# cipi api ssl [--skip-dns-check]                               Let's Encrypt
# cipi api ssl --cert=<file> --key=<file> [--chain=<file>]      a certificate of your own
# cipi api ssl --pem-stdin                                      the same, on standard input
# cipi api ssl --replace-custom                                 from one of your own to Let's Encrypt
api_ssl() {
    unset ARG_skip_dns_check ARG_cert ARG_key ARG_chain ARG_pem_stdin ARG_replace_custom
    parse_args "$@"
    [[ ! -f "${CIPI_API_CONFIG}" ]] && { error "API not configured. Run: cipi api <domain>"; exit 1; }
    local domain; domain=$(vault_read api.json | jq -r '.domain')
    [[ -z "$domain" || "$domain" == "null" ]] && { error "No domain in api.json"; exit 1; }

    echo ""
    panel_dns_check "$domain" || exit 1
    _api_ssl_issue "$domain" || exit 1
    echo ""
}

# ── API MOVE (cipi api move <domain>) ─────────────────────────

_api_set_app_url() {
    local envf="${CIPI_API_ROOT}/.env"
    [[ -f "$envf" ]] || return 0
    panel_env_set "$envf" APP_URL "https://${1}" || true
}

# The tunnel's route, DNS record and Access application are tied to the domain
# the API has now: with 80/443 closed, a move would have left it unreachable.
_api_require_off_tunnel() {   # [move]
    local zd; zd=$(vault_read zt.json 2>/dev/null | jq -r '.api.domain // empty' 2>/dev/null) || zd=""
    [[ -z "$zd" ]] && return 0
    error "The API (${zd}) is routed through Cloudflare Zero Trust"
    echo -e "  ${DIM}First: cipi zt hostname remove --api${NC}"
    [[ "${1:-}" == move ]] && echo -e "  ${DIM}After the move: cipi zt hostname add --api (and cipi zt access enable --api)${NC}"
    return 1
}

# Same app, tokens, database and IP whitelist on a new domain. The old
# certificate is deleted and one is issued for the new domain (--no-ssl skips
# it), since a vhost rewritten from scratch no longer carries certbot's lines.
api_move() {
    local new="${1:-}"
    shift || true
    unset ARG_no_ssl ARG_skip_dns_check
    parse_args "$@"
    [[ -z "$new" || "$new" == --* ]] && { error "Usage: cipi api move <new-domain> [--no-ssl] [--skip-dns-check]"; exit 1; }
    validate_domain "$new" || { error "Invalid domain '${new}'"; exit 1; }
    [[ -f "${CIPI_API_CONFIG}" && -f "${CIPI_API_ROOT}/artisan" ]] \
        || { error "API not configured. Run: cipi api <domain>"; exit 1; }

    local old cfg
    old=$(panel_domain api) || old=""
    [[ "$new" == "$old" ]] && { info "The API is already at ${new}"; return 0; }
    panel_domain_check "$new" api || exit 1
    _api_require_off_tunnel move || exit 1
    # The new name must already point here, or the move ends on http://
    # with the old certificate gone. --no-ssl is a move staged on purpose.
    [[ "${ARG_no_ssl:-}" == "true" ]] || panel_dns_check "$new" || exit 1
    cfg=$(vault_read api.json | jq -c --arg d "$new" '.domain = $d') && [[ -n "$cfg" ]] \
        || { error "Cannot read ${CIPI_API_CONFIG}"; exit 1; }

    echo ""; info "Moving Cipi API: ${old:-?} → ${new}"; echo ""

    # Nginx first: a config that fails `nginx -t` puts the old vhost back and
    # leaves the API where it was.
    step "Nginx vhost..."
    local vhost=/etc/nginx/sites-available/cipi-api saved
    saved=$(mktemp) || { error "mktemp failed"; exit 1; }
    [[ -f "$vhost" ]] && cp -p "$vhost" "$saved"
    _api_create_nginx_vhost "$new"
    ln -sf "$vhost" /etc/nginx/sites-enabled/cipi-api
    if ! reload_nginx; then
        [[ -s "$saved" ]] && cp -p "$saved" "$vhost"
        rm -f "$saved"
        reload_nginx || true
        error "Nginx rejected the new vhost — the API is still at ${old}"
        exit 1
    fi
    rm -f "$saved"
    success "Nginx → ${new}"

    echo "$cfg" | vault_write api.json
    _api_set_app_url "$new"
    (cd "${CIPI_API_ROOT}" && _api_timeout 60 sudo -u www-data php artisan config:clear >/dev/null 2>&1) || true
    systemctl restart cipi-queue 2>/dev/null || true
    success "Config and APP_URL → https://${new}"

    if [[ -n "$old" ]]; then
        step "Old certificate (${old})..."
        panel_cert_delete "$old" api
    fi

    local ssl_ok=false
    if [[ "${ARG_no_ssl:-}" != "true" ]]; then
        _api_ssl_issue "$new" && ssl_ok=true
    fi

    log_action "API MOVED: ${old:-?} → ${new}"
    cipi_notify \
        "Cipi API moved to ${new} on $(hostname)" \
        "The panel API changed domain.\n\nServer: $(hostname)\nOld domain: ${old:-?}\nNew domain: ${new}\nTime: $(notify_now)" \
        api_configure
    local scheme=https
    [[ "$ssl_ok" == "true" ]] || scheme=http
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "  ${GREEN}${BOLD}Cipi API moved${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "  API:        ${CYAN}${scheme}://${new}/api${NC}"
    echo -e "  MCP:        ${CYAN}${scheme}://${new}/mcp${NC}"
    if [[ "$ssl_ok" != "true" ]]; then
        echo ""
        echo -e "  ${YELLOW}No certificate yet.${NC} Point ${new} at this server, then: cipi api ssl"
    fi
    echo ""
    echo -e "  Tokens and the IP whitelist are unchanged. Update the URL in every"
    echo -e "  client of this server: GUI panel (Connections), cipi-cli, PHP SDK, MCP."
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
}

# ── API REMOVE (cipi api remove) ──────────────────────────────

_api_is_installed() {
    local pv
    [[ -f "${CIPI_API_ROOT}/artisan" ]] && return 0
    [[ -f "${CIPI_API_CONFIG}" ]] && return 0
    [[ -f /etc/nginx/sites-available/cipi-api ]] && return 0
    [[ -f /etc/systemd/system/cipi-queue.service ]] && return 0
    [[ -f /etc/cron.d/cipi-api ]] && return 0
    for pv in 7.4 8.0 8.1 8.2 8.3 8.4 8.5 8.6; do
        [[ -f "/etc/php/${pv}/fpm/pool.d/cipi-api.conf" ]] && return 0
    done
    return 1
}

# Everything `cipi api <domain>` set up. Apps, databases and the rest of the
# server are untouched. /etc/sudoers.d/cipi-api is removed with the last
# panel (API or GUI) and written again by the next `cipi api` / `cipi gui`.
api_remove() {
    unset ARG_force
    parse_args "$@"

    if ! _api_is_installed; then
        info "API is not installed — nothing to remove"
        return 0
    fi

    _api_require_off_tunnel || exit 1

    local domain
    domain=$(panel_domain api) || domain=""

    if [[ "${ARG_force:-}" != "true" ]]; then
        echo ""
        warn "Will remove the Cipi API and MCP server: tokens, job history and config"
        [[ -n "$domain" ]] && echo -e "  ${DIM}Domain: ${domain}${NC}"
        echo -e "  ${DIM}GUI panels, cipi-cli and MCP clients that use this server lose access.${NC}"
        confirm "Remove API?" || { info "Cancelled"; return; }
    fi

    step "Queue worker..."
    systemctl stop cipi-queue 2>/dev/null || true
    systemctl disable cipi-queue 2>/dev/null || true
    rm -f /etc/systemd/system/cipi-queue.service
    systemctl daemon-reload 2>/dev/null || true

    step "Nginx..."
    rm -f /etc/nginx/sites-enabled/cipi-api /etc/nginx/sites-available/cipi-api
    reload_nginx 2>/dev/null || true

    step "PHP-FPM..."
    local pv
    for pv in 7.4 8.0 8.1 8.2 8.3 8.4 8.5 8.6; do
        if [[ -f "/etc/php/${pv}/fpm/pool.d/cipi-api.conf" ]]; then
            rm -f "/etc/php/${pv}/fpm/pool.d/cipi-api.conf"
            reload_php_fpm "$pv" 2>/dev/null || true
        fi
    done
    rm -f /run/php/cipi-api.sock 2>/dev/null || true

    step "Cron..."
    rm -f /etc/cron.d/cipi-api /usr/local/bin/cipi-api-maintain /usr/local/bin/cipi-api-update \
        /etc/logrotate.d/cipi-api-maintain /etc/logrotate.d/cipi-api-update

    if [[ -n "$domain" ]]; then
        step "SSL..."
        panel_cert_delete "$domain" api
        # One of the operator's own goes with the API: its key is not left behind.
        rm -rf "${CIPI_CUSTOM_CERT_DIR:-/etc/ssl/cipi-custom}/cipi-api"
    fi

    # The upgrade backups hold the panel .env (APP_KEY) and the token database.
    step "Application..."
    rm -rf "${CIPI_API_ROOT:?}" "${CIPI_API_ROOT:?}.old" /tmp/cipi-api-build /tmp/cipi-api-backup-[0-9]* \
        /var/tmp/cipi-api-build.* /var/tmp/cipi-api-backup.* 2>/dev/null || true

    step "Config..."
    rm -f "${CIPI_API_CONFIG:?}" "${CIPI_API_IP_WHITELIST:?}" 2>/dev/null || true

    rm -f /var/log/cipi-api-fpm-slow.log /var/log/cipi-api-php-error.log /var/log/cipi-queue.log \
        /var/log/cipi-api-maintain.log* /var/log/cipi-api-update.log* \
        /var/log/nginx/cipi-api-access.log* /var/log/nginx/cipi-api-error.log* 2>/dev/null || true

    # The www-data sudoers whitelist goes with the last panel: kept while the
    # GUI is still installed, removed otherwise (5.9.0).
    step "Sudoers..."
    _panel_sudoers_ensure

    log_action "API REMOVED${domain:+: $domain}"
    success "API removed"
    echo -e "  ${DIM}Reinstall with: cipi api <domain>${NC}"
}

# ── TOKEN LIST ─────────────────────────────────────────────────

api_token_list() {
    [[ ! -f "${CIPI_API_CONFIG}" ]] && { error "API not configured. Run: cipi api <domain>"; exit 1; }
    [[ ! -f "${CIPI_API_ROOT}/artisan" ]] && { error "Laravel API app not found."; exit 1; }

    ensure_cipi_api_permissions

    echo -e "\n${BOLD}API Tokens${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    sudo -u www-data php "${CIPI_API_ROOT}/artisan" cipi:token-list 2>/dev/null || {
        echo "  No tokens or run: cipi api token create"
    }
    echo ""
}

# ── TOKEN CREATE ───────────────────────────────────────────────

api_token_create() {
    [[ ! -f "${CIPI_API_CONFIG}" ]] && { error "API not configured. Run: cipi api <domain>"; exit 1; }
    [[ ! -f "${CIPI_API_ROOT}/artisan" ]] && { error "Laravel API app not found."; exit 1; }

    # cipi api token create [--name=<slug>] [--full-access | --abilities=a,b,…] [--expires=YYYY-MM-DD]
    # Without flags it asks, as it always did. --full-access is the role that
    # may do everything: the wildcard ability `*`, which also covers the
    # abilities later versions of the API add — not the ones given by name
    # (_API_ABILITIES_BY_NAME): --full-access --abilities=dbs-download has both.
    parse_args "$@"
    local flags=false
    [[ -n "${ARG_name:-}${ARG_abilities:-}${ARG_expires:-}${ARG_full_access:-}" ]] && flags=true

    echo ""; info "Create API token"; echo ""

    # Name (slug)
    local name="${ARG_name:-}"
    if [[ -n "$name" ]]; then
        [[ "$name" =~ ^[a-z0-9][a-z0-9-]*[a-z0-9]$|^[a-z0-9]$ ]] \
            || { error "Invalid --name. Use lowercase letters, numbers, hyphens only."; exit 1; }
    else
        while true; do
            read_input "Token name (slug: a-z, 0-9, hyphens)" "" name
            if [[ "$name" =~ ^[a-z0-9][a-z0-9-]*[a-z0-9]$|^[a-z0-9]$ ]]; then
                break
            fi
            error "Invalid slug. Use lowercase letters, numbers, hyphens only."
        done
    fi

    # Abilities: --full-access, --abilities=, the terminal checklist, or —
    # with no terminal and no flag — every ability by name, as before.
    local abilities_str a known
    if [[ "${ARG_full_access:-}" == "true" || "${ARG_abilities:-}" == "*" || "${ARG_abilities:-}" == "full-access" ]]; then
        abilities_str="*"
        # --full-access --abilities=dbs-download: what full access does not cover.
        local -a named=()
        IFS=, read -ra named <<< "${ARG_abilities:-}"
        for a in "${named[@]}"; do
            if _api_ability_by_name "$a"; then abilities_str+=",${a}"; fi
        done
    elif [[ -n "${ARG_abilities:-}" ]]; then
        [[ "${ARG_abilities}" =~ ^[a-z][a-z0-9-]*(,[a-z][a-z0-9-]*)*$ ]] \
            || { error "Invalid --abilities. A comma-separated list such as apps-view,deploy-manage — or --full-access"; exit 1; }
        known=$(_api_ability_lines | cut -d'|' -f1)
        for a in ${ARG_abilities//,/ }; do
            grep -qxF -- "$a" <<< "$known" || { error "Unknown ability: ${a}. The list: cipi api token create (no flags), or --full-access"; exit 1; }
        done
        abilities_str="${ARG_abilities}"
    elif [[ -t 0 ]]; then
        abilities_str=$(_api_token_select_abilities) || exit 1
    else
        abilities_str=$(_api_token_abilities_default)
    fi

    # Expiry date (YYYY-MM-DD, empty = no expiry)
    local expiry="${ARG_expires:-}"
    [[ "$expiry" == "true" || "$expiry" == "never" ]] && expiry=""
    if [[ "$flags" != true ]]; then
        read_input "Expiry date (YYYY-MM-DD, empty = never)" "" expiry
    fi
    if [[ -n "$expiry" ]]; then
        if ! date -d "$expiry" &>/dev/null; then
            error "Invalid date format. Use YYYY-MM-DD"; exit 1
        fi
    fi

    ensure_cipi_api_permissions

    echo ""
    step "Creating token..."
    local out rc
    out=$(cd "${CIPI_API_ROOT}" && sudo -u www-data php artisan cipi:token-create --name="$name" --abilities="$abilities_str" --expires-at="${expiry}" 2>&1) && rc=0 || rc=$?
    if [[ $rc -eq 0 ]]; then
        echo ""; success "Token created"
        echo ""; echo "$out"; echo ""
        echo -e "${YELLOW}${BOLD}⚠ Save the token — it will not be shown again${NC}"
        echo ""
    else
        error "$out"; exit 1
    fi
}

# ── TOKEN REVOKE ───────────────────────────────────────────────

api_token_revoke() {
    local name="${1:-}"
    [[ -z "$name" ]] && { error "Usage: cipi api token revoke <name>"; exit 1; }
    [[ ! -f "${CIPI_API_ROOT}/artisan" ]] && { error "Laravel API app not found."; exit 1; }

    ensure_cipi_api_permissions

    local out rc
    out=$(cd "${CIPI_API_ROOT}" && sudo -u www-data php artisan cipi:token-revoke --name="$name" 2>&1) && rc=0 || rc=$?
    if [[ $rc -eq 0 ]]; then
        success "Token '${name}' revoked"
    else
        error "Failed to revoke: $out"; exit 1
    fi
}

# ── IP WHITELIST ───────────────────────────────────────────────
# Plain file (not vault): www-data must read it on every API/MCP request.
# Missing file or "*" = allow all (default / safe for upgrades).

# Default file (*) when missing. Best-effort: a read path must survive a
# read-only /etc/cipi — readers treat a missing file as allow all, as the
# API middleware does.
_api_ipwl_ensure_file() {
    [[ -f "${CIPI_API_IP_WHITELIST}" ]] && return 0
    _cipi_path_writable "$(dirname "${CIPI_API_IP_WHITELIST}")" || return 0
    printf '%s\n' '*' > "${CIPI_API_IP_WHITELIST}" 2>/dev/null || return 0
    chmod 644 "${CIPI_API_IP_WHITELIST}" 2>/dev/null || true
}

# True when this process does not share init's mount namespace: a systemd
# unit sandboxed with ProtectSystem= / ReadOnlyPaths= (php-fpm as the PHP
# packages ship it, for one) runs its children, sudo cipi included, in a namespace where
# /etc is read-only for them alone. Linux only; unknown elsewhere → false.
_api_ipwl_in_private_mount_ns() {
    local mine init
    mine=$(readlink /proc/self/ns/mnt 2>/dev/null) || return 1
    init=$(readlink /proc/1/ns/mnt 2>/dev/null) || return 1
    [[ -n "$mine" && -n "$init" && "$mine" != "$init" ]]
}

# The systemd unit this process runs under (from its cgroup), empty when unknown.
_api_ipwl_caller_unit() {
    local unit
    unit=$(grep -oE '[^/]+\.service' /proc/self/cgroup 2>/dev/null | head -1) || true
    echo "${unit:-}"
}

# One error for a whitelist write that cannot happen, naming the cause and the
# next step. Two causes look the same from inside (EROFS): a root filesystem
# the kernel remounted read-only after a disk error, or a caller in a mount
# namespace of its own where /etc is read-only for that process only — the
# directory looks fine from a shell on the same server.
_api_ipwl_ro_error() {
    local reason="${1:-}" dir mnt unit
    dir=$(dirname "${CIPI_API_IP_WHITELIST}")
    error "Cannot write ${CIPI_API_IP_WHITELIST}: ${dir} is read-only${reason:+ — ${reason}}"
    if command -v findmnt >/dev/null 2>&1; then
        mnt=$(findmnt -n -o SOURCE,TARGET,OPTIONS --target "$dir" 2>/dev/null | head -1) || true
        [[ -n "$mnt" ]] && echo "  Mount: ${mnt}" >&2
    fi
    [[ -n "${_CIPI_REMOUNT_ERR:-}" ]] && echo "  Remount read-write failed: ${_CIPI_REMOUNT_ERR}" >&2
    if _api_ipwl_in_private_mount_ns; then
        unit=$(_api_ipwl_caller_unit)
        echo "  cipi runs in a mount namespace of its own${unit:+ (started by ${unit})}: /etc is read-only for this" >&2
        echo "  process alone — systemd ProtectSystem= or ReadOnlyPaths= on that unit. The panel API runs cipi from" >&2
        echo "  php-fpm, which must not sandbox /etc. Check: systemctl show ${unit:-<unit>} -p ProtectSystem -p ReadOnlyPaths" >&2
        echo "  (drop-ins: /etc/systemd/system/${unit:-<unit>}.d/), or run this command from a shell on the server." >&2
    else
        echo "  The kernel remounts / read-only after a disk error (errors=remount-ro). Check:" >&2
        echo "    dmesg | grep -iE 'remount|read-only|I/O error'    then    mount -o remount,rw /" >&2
        echo "  and fsck on the next boot if it happens again. The whitelist was not changed." >&2
    fi
    return 1
}

# Mutating path only: the same remount attempt as vault_write, then a clear
# error. Read paths keep _api_ipwl_ensure_file (never a remount).
_api_ipwl_ensure_writable() {
    local dir; dir=$(dirname "${CIPI_API_IP_WHITELIST}")
    if [[ "$dir" == "${CIPI_CONFIG}" ]]; then
        _cipi_ensure_config_writable && return 0
    else
        _cipi_path_writable "$dir" && return 0
        _cipi_remount_rw "$dir" || true
        _cipi_path_writable "$dir" && return 0
    fi
    _api_ipwl_ro_error
    return 1
}

# Returns 0 if entry is * / valid IPv4 / IPv6 / CIDR.
_api_ipwl_valid_entry() {
    local e="${1:-}"
    [[ -z "$e" ]] && return 1
    [[ "$e" == "*" ]] && return 0
    if command -v php >/dev/null 2>&1; then
        php -r '
$e = $argv[1];
if ($e === "*") { exit(0); }
if (str_contains($e, "/")) {
    [$ip, $prefix] = explode("/", $e, 2);
    if (!ctype_digit($prefix) && !(is_string($prefix) && preg_match("/^\d+$/", $prefix))) { exit(1); }
    $prefix = (int) $prefix;
    if (filter_var($ip, FILTER_VALIDATE_IP, FILTER_FLAG_IPV4)) { exit($prefix >= 0 && $prefix <= 32 ? 0 : 1); }
    if (filter_var($ip, FILTER_VALIDATE_IP, FILTER_FLAG_IPV6)) { exit($prefix >= 0 && $prefix <= 128 ? 0 : 1); }
    exit(1);
}
exit(filter_var($e, FILTER_VALIDATE_IP) ? 0 : 1);
' "$e" 2>/dev/null
        return $?
    fi
    # Fallback without PHP: IPv4 (+ optional /0-32) only
    if [[ "$e" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}(/([0-9]|[12][0-9]|3[0-2]))?$ ]]; then
        return 0
    fi
    # Loose IPv6 (hex + : + optional /prefix)
    if [[ "$e" =~ ^[0-9a-fA-F:]+(/([0-9]|[1-9][0-9]|1[01][0-9]|12[0-8]))?$ ]] && [[ "$e" == *:* ]]; then
        return 0
    fi
    return 1
}

# Print normalized entries (no comments/blanks), one per line.
_api_ipwl_entries() {
    _api_ipwl_ensure_file
    [[ -f "${CIPI_API_IP_WHITELIST}" ]] || return 0
    local line
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%%#*}"
        line="$(echo "$line" | tr -d '[:space:]')"
        [[ -z "$line" ]] && continue
        echo "$line"
    done < "${CIPI_API_IP_WHITELIST}"
}

_api_ipwl_is_allow_all() {
    local e has=false
    while IFS= read -r e; do
        has=true
        [[ "$e" == "*" ]] && return 0
    done < <(_api_ipwl_entries)
    # Missing / empty → allow all (safe default)
    [[ "$has" == "false" ]] && return 0
    return 1
}

# Replace the list atomically: the new content is written next to the file
# and renamed over it, so a crash leaves the old list or the new one. A temp
# under /tmp made the rename cross filesystems whenever /tmp is one of its own
# (tmpfs, or a service's private /tmp): mv then removed the live file and
# copied — no whitelist at all for a moment, allow-all for the API — and on a
# read-only /etc it stopped at "inter-device move failed … unable to remove
# target", the only message the panel got. Returns 1 with a clear error when
# the directory cannot be written; the callers exit on it.
_api_ipwl_write() {
    local -a entries=("$@")
    local dir tmp err was now
    was=$(_api_ipwl_entries | sort -u); [[ -n "$was" ]] || was='*'
    now=$(printf '%s\n' "${entries[@]:-*}" | sort -u)
    # The panel may shorten the list; an address let in is one of the commands
    # that give access — whoever holds a token would let their own in.
    if _api_ipwl_widens "$was" "$now"; then
        panel_access_guard "api ip-whitelist add <ip|cidr>"
    fi
    dir=$(dirname "${CIPI_API_IP_WHITELIST}")
    _api_ipwl_ensure_writable || return 1
    tmp=$(mktemp "${dir}/.api-ip-whitelist.XXXXXX" 2>/dev/null) \
        || { _api_ipwl_ro_error "no temporary file in ${dir}"; return 1; }
    {
        echo "# Cipi API IP whitelist — managed by: cipi api ip-whitelist"
        echo "# * = allow all | otherwise one IPv4/IPv6 or CIDR per line"
        if [[ ${#entries[@]} -eq 0 ]]; then
            echo '*'
        else
            local e
            for e in "${entries[@]}"; do
                echo "$e"
            done
        fi
    } > "$tmp" 2>/dev/null || { rm -f "$tmp"; _api_ipwl_ro_error "write to ${tmp} failed"; return 1; }
    chmod 644 "$tmp" 2>/dev/null || true
    if ! err=$(mv -f "$tmp" "${CIPI_API_IP_WHITELIST}" 2>&1); then
        rm -f "$tmp"
        _api_ipwl_ro_error "${err:-rename failed}"
        return 1
    fi
    # Not while the API is being installed: it has its own notification.
    if [[ "$was" != "$now" && "${_API_SETUP:-}" != true ]]; then
        cipi_notify \
            "Who may call the API changed on $(hostname)" \
            "The API's IP whitelist was changed (cipi api ip-whitelist, by $(notify_actor)).\n\nServer: $(hostname)\nNow: $(_api_ipwl_said "$now")\nIt was: $(_api_ipwl_said "$was")\nTime: $(notify_now)" \
            api_access || true
    fi
}

# An address the list did not let in, or everyone. An address inside a network
# of the list is not new: the API adds its caller's own to every list it is
# sent, so that nobody locks themselves out.
_api_ipwl_widens() {   # <the list before> <the list after>, one entry per line
    grep -qxF '*' <<< "$1" && return 1
    grep -qxF '*' <<< "$2" && return 0
    local new
    new=$(grep -vxFf <(printf '%s\n' "$1") <<< "$2" || true)
    [[ -n "$new" ]] || return 1
    ! python3 - "$1" "$new" 2>/dev/null <<'PY_NETS'
import ipaddress, sys
was, new = ([ipaddress.ip_network(e, strict=False) for e in a.split()] for a in sys.argv[1:3])
sys.exit(0 if all(any(n.version == w.version and n.subnet_of(w) for w in was) for n in new) else 1)
PY_NETS
}
_api_ipwl_said() { grep -qxF '*' <<< "$1" && printf 'everyone (*)' || printf '%s' "$(paste -sd' ' - <<< "$1")"; }

_api_ipwl_public_ip_hint() {
    local ip=""
    ip=$(server_public_ip) || true
    if [[ -n "$ip" ]] && _api_ipwl_valid_entry "$ip"; then
        echo "$ip"
    fi
}

api_ip_whitelist_show() {
    parse_args "$@"
    _api_ipwl_ensure_file

    local -a entries=()
    local e
    while IFS= read -r e; do
        entries+=("$e")
    done < <(_api_ipwl_entries)

    local allow_all=false
    _api_ipwl_is_allow_all && allow_all=true

    if [[ "${ARG_json:-}" == "true" ]]; then
        local json_entries
        if [[ "$allow_all" == "true" ]]; then
            json_entries='["*"]'
        else
            json_entries=$(printf '%s\n' "${entries[@]}" | jq -R . | jq -s .)
        fi
        jq -n \
            --argjson allow_all "$allow_all" \
            --argjson entries "$json_entries" \
            --arg file "${CIPI_API_IP_WHITELIST}" \
            '{allow_all:$allow_all, entries:$entries, file:$file}'
        return 0
    fi

    echo ""
    echo -e "${BOLD}API IP whitelist${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "  File: ${DIM}${CIPI_API_IP_WHITELIST}${NC}"
    if [[ "$allow_all" == "true" ]]; then
        echo -e "  Mode: ${GREEN}allow all (*)${NC}"
    else
        echo -e "  Mode: ${YELLOW}restricted${NC} (${#entries[@]} entr$([[ ${#entries[@]} -eq 1 ]] && echo y || echo ies))"
        local i=0
        for e in "${entries[@]}"; do
            (( i++ )) || true
            echo -e "    ${CYAN}${i}${NC}  ${e}"
        done
    fi
    echo ""
    echo -e "  ${DIM}Add:    cipi api ip-whitelist add <ip|cidr>${NC}"
    echo -e "  ${DIM}Remove: cipi api ip-whitelist remove <ip|cidr>${NC}"
    echo -e "  ${DIM}Reset:  cipi api ip-whitelist allow-all${NC}"
    # The public-IP hint costs a curl (up to 5 s): only for a person at a
    # terminal. The panel API runs add/remove/set through this summary and
    # discards it — it was waiting for nothing.
    local hint=""
    [[ -t 1 ]] && hint=$(_api_ipwl_public_ip_hint)
    if [[ -n "$hint" ]]; then
        echo -e "  ${DIM}This server public IP (often needed for same-host GUI): ${hint}${NC}"
    fi
    echo ""
}

api_ip_whitelist_add() {
    parse_args "$@"
    _api_ipwl_ensure_file

    local -a to_add=()
    local a
    for a in "$@"; do
        [[ "$a" == --* ]] && continue
        to_add+=("$a")
    done
    if [[ -n "${ARG_ips:-}" ]]; then
        IFS=',' read -r -a _extra <<< "${ARG_ips}"
        local x
        for x in "${_extra[@]}"; do
            x="$(echo "$x" | tr -d '[:space:]')"
            [[ -n "$x" ]] && to_add+=("$x")
        done
    fi
    [[ ${#to_add[@]} -eq 0 ]] && { error "Usage: cipi api ip-whitelist add <ip|cidr> [...] [--ips=a,b]"; exit 1; }

    local -a current=()
    local allow_all=false
    _api_ipwl_is_allow_all && allow_all=true

    if [[ "$allow_all" == "false" ]]; then
        while IFS= read -r e; do
            current+=("$e")
        done < <(_api_ipwl_entries)
    fi

    local added=0
    for a in "${to_add[@]}"; do
        a="$(echo "$a" | tr -d '[:space:]')"
        [[ -z "$a" ]] && continue
        if ! _api_ipwl_valid_entry "$a"; then
            error "Invalid IP or CIDR: ${a}"; exit 1
        fi
        if [[ "$a" == "*" ]]; then
            _api_ipwl_write '*' || exit 1
            log_action "API IP WHITELIST: allow-all"
            success "Whitelist set to allow all (*)"
            return 0
        fi
        local exists=false
        local c
        for c in "${current[@]}"; do
            [[ "$c" == "$a" ]] && exists=true && break
        done
        if [[ "$exists" == "false" ]]; then
            current+=("$a")
            (( added++ )) || true
        fi
    done

    if [[ ${#current[@]} -eq 0 ]]; then
        _api_ipwl_write '*' || exit 1
    else
        _api_ipwl_write "${current[@]}" || exit 1
    fi
    log_action "API IP WHITELIST ADD: ${to_add[*]}"
    if [[ "$allow_all" == "true" && $added -gt 0 ]]; then
        warn "Switched from allow-all (*) to restricted mode."
        warn "Include the GUI server IP and any operator IPs, or you may lock yourself out."
        warn "Escape hatch on the server: cipi api ip-whitelist allow-all"
    fi
    success "Added ${added} entr$([[ $added -eq 1 ]] && echo y || echo ies)"
    api_ip_whitelist_show
}

api_ip_whitelist_remove() {
    parse_args "$@"
    _api_ipwl_ensure_file

    local -a to_remove=()
    local a
    for a in "$@"; do
        [[ "$a" == --* ]] && continue
        to_remove+=("$a")
    done
    if [[ -n "${ARG_ips:-}" ]]; then
        IFS=',' read -r -a _extra <<< "${ARG_ips}"
        local x
        for x in "${_extra[@]}"; do
            x="$(echo "$x" | tr -d '[:space:]')"
            [[ -n "$x" ]] && to_remove+=("$x")
        done
    fi
    [[ ${#to_remove[@]} -eq 0 ]] && { error "Usage: cipi api ip-whitelist remove <ip|cidr> [...] [--ips=a,b]"; exit 1; }

    if _api_ipwl_is_allow_all; then
        warn "Already allow-all (*); nothing to remove."
        exit 0
    fi

    local -a current=() next=()
    while IFS= read -r e; do
        current+=("$e")
    done < <(_api_ipwl_entries)

    local removed=0
    local c r skip
    for c in "${current[@]}"; do
        skip=false
        for r in "${to_remove[@]}"; do
            r="$(echo "$r" | tr -d '[:space:]')"
            if [[ "$c" == "$r" ]]; then
                skip=true
                (( removed++ )) || true
                break
            fi
        done
        [[ "$skip" == "false" ]] && next+=("$c")
    done

    if [[ ${#next[@]} -eq 0 ]]; then
        _api_ipwl_write '*' || exit 1
        log_action "API IP WHITELIST: allow-all (last entry removed)"
        success "Last entry removed — whitelist reset to allow all (*)"
    else
        _api_ipwl_write "${next[@]}" || exit 1
        log_action "API IP WHITELIST REMOVE: ${to_remove[*]}"
        success "Removed ${removed} entr$([[ $removed -eq 1 ]] && echo y || echo ies)"
    fi
    api_ip_whitelist_show
}

api_ip_whitelist_set() {
    parse_args "$@"
    _api_ipwl_ensure_file

    if [[ "${ARG_allow_all:-}" == "true" ]]; then
        api_ip_whitelist_allow_all
        return 0
    fi

    local -a entries=()
    if [[ -n "${ARG_ips:-}" ]]; then
        IFS=',' read -r -a _raw <<< "${ARG_ips}"
        local x
        for x in "${_raw[@]}"; do
            x="$(echo "$x" | tr -d '[:space:]')"
            [[ -n "$x" ]] && entries+=("$x")
        done
    else
        # Positional IPs
        local a
        for a in "$@"; do
            [[ "$a" == --* ]] && continue
            entries+=("$a")
        done
    fi

    # Interactive multiline when nothing provided and TTY
    if [[ ${#entries[@]} -eq 0 ]]; then
        if [[ ! -t 0 ]]; then
            error "Usage: cipi api ip-whitelist set --ips=1.2.3.4,10.0.0.0/8 | --allow-all"
            exit 1
        fi
        echo ""
        echo -e "${BOLD}Set API IP whitelist${NC}"
        echo -e "${DIM}Paste one IP or CIDR per line. Use * alone for allow all.${NC}"
        echo -e "${DIM}Empty line to finish.${NC}"
        local hint
        hint=$(_api_ipwl_public_ip_hint)
        [[ -n "$hint" ]] && echo -e "${DIM}Hint — this server public IP: ${hint}${NC}"
        echo ""
        local line
        while true; do
            read -r line || break
            line="${line%%#*}"
            line="$(echo "$line" | tr -d '[:space:]')"
            [[ -z "$line" ]] && break
            entries+=("$line")
        done
    fi

    [[ ${#entries[@]} -eq 0 ]] && { error "No entries provided"; exit 1; }

    local e
    for e in "${entries[@]}"; do
        if ! _api_ipwl_valid_entry "$e"; then
            error "Invalid IP or CIDR: ${e}"; exit 1
        fi
    done

    # If * is present, allow-all wins
    for e in "${entries[@]}"; do
        if [[ "$e" == "*" ]]; then
            _api_ipwl_write '*' || exit 1
            log_action "API IP WHITELIST: allow-all"
            success "Whitelist set to allow all (*)"
            api_ip_whitelist_show
            return 0
        fi
    done

    # Deduplicate preserving order
    local -a unique=()
    local u seen
    for e in "${entries[@]}"; do
        seen=false
        for u in "${unique[@]}"; do
            [[ "$u" == "$e" ]] && seen=true && break
        done
        [[ "$seen" == "false" ]] && unique+=("$e")
    done

    _api_ipwl_write "${unique[@]}" || exit 1
    log_action "API IP WHITELIST SET: ${unique[*]}"
    warn "Restricted mode — clients not on this list get HTTP 403."
    warn "Escape hatch: cipi api ip-whitelist allow-all"
    success "Whitelist updated (${#unique[@]} entries)"
    api_ip_whitelist_show
}

api_ip_whitelist_allow_all() {
    _api_ipwl_ensure_file
    _api_ipwl_write '*' || exit 1
    log_action "API IP WHITELIST: allow-all"
    success "Whitelist set to allow all (*)"
    api_ip_whitelist_show
}

_api_ip_whitelist_command() {
    local sub="${1:-show}"; shift || true
    case "$sub" in
        ""|show|list|status) api_ip_whitelist_show "$@" ;;
        add)                 api_ip_whitelist_add "$@" ;;
        remove|rm|delete)    api_ip_whitelist_remove "$@" ;;
        set|replace)         api_ip_whitelist_set "$@" ;;
        allow-all|reset|clear) api_ip_whitelist_allow_all "$@" ;;
        *)
            error "Usage: cipi api ip-whitelist show|add|remove|set|allow-all"
            exit 1
            ;;
    esac
}

# ── ACCESS COMMANDS (cipi api access-commands) ─────────────────
# What the panel — the API, and the GUI of this server — may do to the server
# itself (cipi-sh/gui#50). Changed from a shell of the server only.

_api_access_line() {
    if ! panel_access_on; then
        echo -e "  Access:     ${GREEN}commands that give access to the server are off for the panel${NC}  ${DIM}(cipi api access-commands)${NC}"
    else
        echo -e "  Access:     ${YELLOW}the panel may give access to this server${NC}  ${DIM}(cipi api access-commands off)${NC}"
    fi
}

_api_access_json() {
    local state=off chosen=true
    cipi_panel_access_on && state=on
    cipi_panel_access_kept && chosen=false
    { _cipi_access_commands
      printf '%s\n' 'backup configure --bucket=*' 'backup sftp add *' 'backup sftp edit *' 'backup sftp remove *' \
          'self-update policy --verify=off' 'self-update policy --delay=<shorter>' 'api ip-whitelist add *'
    } | jq -R . | jq -s --arg s "$state" --argjson c "$chosen" '{access_commands: $s, enabled: ($s == "on"), chosen: $c, commands: .}'
}

_api_access_command() {
    local to="${1:-status}"; shift || true
    if [[ "$to" == --* ]]; then set -- "$to" "$@"; to=status; fi
    unset ARG_json ARG_yes
    parse_args "$@"
    _panel_access_lib || { error "cipi-api-sudoers.sh is missing — run: cipi self-update"; exit 1; }
    case "$to" in
        status|show)
            if [[ "${ARG_json:-}" == true ]]; then _api_access_json; return 0; fi
            echo ""
            echo -e "${BOLD}Commands that give access to the server, from the panel${NC}"
            echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
            if ! _cipi_panel_installed; then
                echo -e "  ${DIM}No panel on this server. The next one starts with them off.${NC}\n"
                return 0
            fi
            if ! cipi_panel_access_on; then
                echo -e "  ${GREEN}●${NC} ${BOLD}Off${NC} — a stolen session or token of the panel cannot make itself a way into the server."
            elif cipi_panel_access_kept; then
                echo -e "  ${YELLOW}●${NC} ${BOLD}On${NC} — left as it was by the update; nobody has chosen it yet."
            else
                echo -e "  ${YELLOW}●${NC} ${BOLD}On${NC} — whoever takes over the panel, or a token with those abilities, can take the server."
            fi
            echo ""
            echo "  SSH keys of the cipi user (cipi ssh add)"
            echo "  Apps sent to another server, its key trusted here (cipi sync push, trust)"
            echo "  A mesh network joined, Tailscale SSH turned on (cipi zt tailscale, netbird)"
            echo "  Backup destinations changed, the backup key shown (cipi backup destination, key show)"
            echo "  Updates made less strict (cipi self-update policy), an address let into the API (cipi api ip-whitelist)"
            echo ""
            echo -e "  ${DIM}Always there from a shell of this server. Change: sudo cipi api access-commands on|off${NC}"
            echo ""
            ;;
        on|off)
            [[ "${SUDO_USER:-}" != "www-data" ]] || { error "Changed from a shell of the server, never from the panel: sudo cipi api access-commands ${to}"; exit 1; }
            _cipi_panel_installed || { error "No panel on this server (cipi api <domain>, cipi gui <domain>)"; exit 1; }
            local was=off; cipi_panel_access_on && was=on
            if [[ "$was" == "$to" ]] && ! cipi_panel_access_kept; then
                success "Already ${to}"; return 0
            fi
            if [[ "$to" == on && "$was" == off && "${ARG_yes:-}" != true ]]; then
                [[ -t 0 ]] || { error "This lets the panel give access to the server: --yes to go ahead"; exit 1; }
                echo -e "  ${DIM}Whoever takes over the panel, or a token with those abilities, could then add an SSH key of their own.${NC}"
                confirm "Let the panel run the commands that give access to this server?" || { info "Nothing changed"; return 0; }
            fi
            panel_access_write "$to" || { error "Could not write $(cipi_panel_access_file) — nothing changed"; exit 1; }
            # The whitelist is the lock: a refusal of visudo is not a success.
            if ! write_cipi_api_sudoers; then
                error "The panel's sudoers could not be rewritten (above). The commands refuse the panel while this is off, whatever the sudoers say."
                exit 1
            fi
            log_action "PANEL ACCESS COMMANDS: ${was} → ${to}"
            # Chosen now: `cipi status` reads yesterday's list of what waits.
            local waiting="${PENDING_CACHE:-/var/lib/cipi/pending.cache}"
            [[ ! -f "$waiting" ]] || sed -i '/^[a-z]*\tpanel-access\t/d' "$waiting" 2>/dev/null || true
            if [[ "$was" != "$to" ]]; then
                cipi_notify \
                    "The panel $([[ "$to" == on ]] && echo may || echo "may no longer") give access to $(hostname)" \
                    "The commands that give access to the server (SSH keys, apps sent to another server, a mesh network, backup destinations) were turned ${to} for the panel (cipi api access-commands, by $(notify_actor)).\n\nServer: $(hostname)\nTime: $(notify_now)" \
                    api_access || true
            fi
            if [[ "$to" == on ]]; then
                success "On: the panel may run the commands that give access to this server"
            else
                success "Off: the panel can no longer give access to this server"
                echo -e "  ${DIM}What the panel already did stays: check cipi ssh list, cipi backup status and cipi zt status.${NC}"
            fi
            ;;
        *) error "Usage: cipi api access-commands [on [--yes] | off | --json]"; exit 1 ;;
    esac
}

# ── ROUTER ─────────────────────────────────────────────────────

api_fix_permissions() {
    [[ ! -f "${CIPI_API_ROOT}/artisan" ]] && { error "Laravel API app not found at ${CIPI_API_ROOT}"; exit 1; }
    ensure_cipi_api_permissions
    _api_ensure_psysh_home
    success "Panel API storage/database/bootstrap/cache + .env → www-data; psysh config dir ready"
}

api_command() {
    local sub="${1:-}"; shift || true
    case "$sub" in
        ""|--*)
            # No domain given: on a server that has its own (cipi server
            # domain), api.<that domain> — suggested, never taken unasked
            # where somebody can answer.
            local sug=""
            if ! panel_domain api >/dev/null 2>&1; then sug=$(server_domain_host api); fi
            if [[ -z "$sug" ]]; then
                error "Usage: cipi api <domain> [--allow-ips=<ip|cidr>,…] [--no-ssl] [--no-token] [--skip-dns-check]"
                [[ -n "$(panel_domain api 2>/dev/null || true)" ]] || echo -e "  ${DIM}With a server domain (cipi server domain set *.example.com) the name is suggested: api.<domain>${NC}"
                exit 1
            fi
            local api_dom="$sug"
            if [[ -t 0 ]]; then
                read_input "API domain" "$sug" api_dom
            else
                info "No domain given: the server's domain gives ${sug}"
            fi
            validate_domain "$api_dom" || { error "Invalid domain '${api_dom}'"; exit 1; }
            api_setup "$api_dom" ${sub:+"$sub"} "$@" ;;
        ssl)     api_ssl "$@" ;;
        move)    api_move "$@" ;;
        remove|uninstall) api_remove "$@" ;;
        update)  api_update ;;
        upgrade) api_upgrade ;;
        status)  api_status ;;
        fix-permissions|fixperms) api_fix_permissions ;;
        token)   _api_token_command "$@" ;;
        ip-whitelist|ipwhitelist|whitelist) _api_ip_whitelist_command "$@" ;;
        access-commands|access) _api_access_command "$@" ;;
        *)
            if validate_domain "$sub" 2>/dev/null; then
                api_setup "$sub" "$@"
            else
                error "Unknown: $sub"; echo "Use: <domain> [--no-ssl --no-token --skip-dns-check] | ssl | move <domain> | remove | update | upgrade | status | fix-permissions | token list|create|revoke | ip-whitelist | access-commands"; exit 1
            fi ;;
    esac
}

_api_token_command() {
    local sub="${1:-}"; shift || true
    case "$sub" in
        list)   api_token_list ;;
        create) api_token_create "$@" ;;
        revoke) api_token_revoke "$@" ;;
        *)      error "Usage: cipi api token list | create [--name= --full-access|--abilities= --expires=] | revoke <name>"; exit 1 ;;
    esac
}
