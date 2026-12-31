#!/bin/bash
#############################################
# Cipi — Queue Workers (Supervisor)
#############################################

# The time of a notification is common.sh's (and follows `cipi notification
# timezone`); loaded on its own, this file still has a clock.
declare -f notify_now >/dev/null 2>&1 || notify_now() { date "$@" '+%Y-%m-%d %H:%M:%S %Z'; }

worker_command() {
    local sub="${1:-}"; shift||true
    case "$sub" in
        add)     _worker_add "$@" ;;
        list|ls) _worker_list "$@" ;;
        remove)  _worker_remove "$@" ;;
        stop)    _worker_stop "$@" ;;
        restart) _worker_restart "$@" ;;
        edit)    _worker_edit "$@" ;;
        horizon) _worker_horizon "$@" ;;
        redis)   _worker_redis "$@" ;;
        *) error "Use: add list remove stop restart edit horizon redis"; exit 1 ;;
    esac
}

_worker_horizon() {
    local action="${1:-}"; shift || true
    case "$action" in
        enable)  _horizon_enable "$@" ;;
        disable) _horizon_disable "$@" ;;
        status)  _horizon_status "$@" ;;
        *) error "Usage: cipi worker horizon enable|disable|status <app>"; exit 1 ;;
    esac
}

_horizon_enable() {
    local app="${1:-}"
    [[ -z "$app" ]] && { error "Usage: cipi worker horizon enable <app>"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }
    [[ "$(app_get "$app" custom)" == "true" ]] && { error "Horizon is only for Laravel apps"; exit 1; }
    if [[ "$(app_get "$app" horizon)" == "true" ]]; then
        info "Horizon already enabled for '${app}'"
        _horizon_status "$app"
        return 0
    fi

    local php_ver conf
    php_ver=$(app_get "$app" php)
    [[ -z "$php_ver" ]] && { error "App config incomplete (php). Run: cipi app edit ${app}"; exit 1; }
    conf="/etc/supervisor/conf.d/${app}.conf"
    [[ -f "$conf" ]] || echo "" > "$conf"

    step "Enabling Horizon for '${app}' (replaces queue:work workers)..."
    # Stop and remove all queue:work programs
    local prog
    for prog in $(grep '^\[program:' "$conf" 2>/dev/null | sed 's/\[program://;s/\]//' | grep -- "-worker-" || true); do
        supervisorctl stop "${prog}:"* 2>/dev/null || true
        _supervisor_remove_program "$app" "$prog"
    done
    _supervisor_remove_program "$app" "${app}-horizon"
    _create_supervisor_horizon "$app" "$php_ver"
    # Keep octane/reverb programs intact (they are separate)

    # `reload_supervisor` returns 1 when supervisorctl reread/update complains
    # (a common, usually harmless condition). Under `set -e` that aborted the
    # function right here: the supervisor program was written but apps.json was
    # never updated, so `enable` printed nothing and `status` still said
    # "disabled". Never let a supervisor hiccup skip the state write.
    local reload_rc=0
    reload_supervisor || reload_rc=$?
    supervisorctl start "${app}-horizon" 2>/dev/null || true

    app_set "$app" horizon "true"
    app_unset "$app" horizon_auto
    log_action "HORIZON ENABLE: $app"

    # Report what supervisor actually did, rather than assuming it worked.
    local state; state=$(_horizon_supervisor_state "$app")
    if [[ "$state" == "RUNNING" ]]; then
        success "Horizon enabled and running for '${app}'"
    else
        success "Horizon enabled for '${app}'"
        warn "Supervisor reports '${app}-horizon' as ${state:-UNKNOWN}."
        if (( reload_rc != 0 )); then
            warn "supervisorctl reread/update reported a problem — check: supervisorctl status"
        fi
        warn "Horizon starts once the app has been deployed, laravel/horizon is required"
        warn "in composer.json, and QUEUE_CONNECTION=redis is set in .env."
        warn "Log: /home/${app}/logs/horizon.log"
    fi
    info "Use QUEUE_CONNECTION=redis (Valkey) in .env. Require laravel/horizon in the app."
}

# Supervisor's own view of the program: RUNNING, STOPPED, FATAL, NOT-FOUND, ...
_horizon_supervisor_state() {
    local app="$1" line
    line=$(supervisorctl status "${app}-horizon" 2>/dev/null | head -1 || true)
    [[ -z "$line" ]] && { echo "NOT-FOUND"; return 0; }
    echo "$line" | awk '{print $2}'
}

_horizon_disable() {
    local app="${1:-}"
    [[ -z "$app" ]] && { error "Usage: cipi worker horizon disable <app>"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }
    if [[ "$(app_get "$app" horizon)" != "true" ]]; then
        info "Horizon already disabled for '${app}'"
        return 0
    fi

    local php_ver
    php_ver=$(app_get "$app" php)
    step "Disabling Horizon for '${app}'..."
    supervisorctl stop "${app}-horizon" 2>/dev/null || true
    _supervisor_remove_program "$app" "${app}-horizon"
    # Horizon needs QUEUE_CONNECTION=redis, and the .env still says it: a
    # worker on the database here left every new job waiting on Redis.
    if _worker_env_is_redis "$app"; then app_set "$app" queue_redis "true"; else app_unset "$app" queue_redis; fi
    # Restore default queue:work worker
    if ! grep -q "\[program:${app}-worker-default\]" "/etc/supervisor/conf.d/${app}.conf" 2>/dev/null; then
        [[ -f "/etc/supervisor/conf.d/${app}.conf" ]] || echo "" > "/etc/supervisor/conf.d/${app}.conf"
        _create_supervisor_worker "$app" "$php_ver" "default"
    fi
    # Same guard as _horizon_enable: a supervisor hiccup must not leave
    # apps.json claiming Horizon is still on.
    reload_supervisor || warn "supervisorctl reread/update reported a problem — check: supervisorctl status"
    app_unset "$app" horizon
    # Someone decided: a deploy that finds laravel/horizon installed does
    # not switch it on again (_deploy_horizon_detect in deploy.sh).
    app_set "$app" horizon_auto "off"
    log_action "HORIZON DISABLE: $app"
    success "Horizon disabled — default queue worker restored"
    if [[ "$(app_get "$app" queue_redis)" == "true" ]]; then
        info "It reads Redis, as QUEUE_CONNECTION says. Back to the database: cipi worker redis disable ${app}"
    fi
}

_horizon_status() {
    local app="${1:-}"
    [[ -z "$app" ]] && { error "Usage: cipi worker horizon status <app>"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }
    local configured state
    configured=$(app_get "$app" horizon)
    state=$(_horizon_supervisor_state "$app")

    if [[ "$configured" == "true" ]]; then
        echo -e "  Horizon: ${GREEN}enabled${NC}"
    else
        echo -e "  Horizon: ${DIM}disabled${NC}"
    fi
    echo -e "  Supervisor: ${CYAN}${state}${NC}"
    supervisorctl status "${app}-horizon" 2>/dev/null | sed 's/^/  /' || true

    # Surface drift between what apps.json claims and what supervisor holds —
    # the state that used to be reachable when enable aborted halfway.
    if [[ "$configured" == "true" && "$state" == "NOT-FOUND" ]]; then
        warn "Config says enabled but supervisor has no '${app}-horizon' program."
        warn "Repair: cipi worker horizon disable ${app} && cipi worker horizon enable ${app}"
    elif [[ "$configured" != "true" && "$state" != "NOT-FOUND" ]]; then
        warn "Supervisor still runs '${app}-horizon' but config says disabled."
        warn "Repair: cipi worker horizon disable ${app}"
    elif [[ "$configured" == "true" && "$state" == "FATAL" ]]; then
        warn "Horizon keeps crashing — check /home/${app}/logs/horizon.log"
        warn "Common causes: laravel/horizon not installed, no deploy yet, QUEUE_CONNECTION not redis."
    fi
}

# ── The queues on Redis, with queue:work ─────────────────────
#
# A Laravel app starts with its queues in the database. To have them on Redis
# there was Horizon, which is a package the app has to require, or a recipe:
# QUEUE_CONNECTION in the .env, `queue:work database` changed by hand in
# Supervisor's file, config:cache, reread, update. With the .env alone nothing
# read the jobs — the connection on a worker's command line wins — and what
# was changed by hand was lost the next time Cipi wrote the worker (`cipi app
# limits`, cipi.yml, a new queue).
#
# `cipi worker redis enable <app>` does the whole of it and remembers it
# (queue_redis in apps.json, read by _worker_queue_connection in common.sh),
# so every worker written from then on is on Redis too. The app is asked first
# whether its Redis works; until then nothing is changed.

_worker_redis() {
    local action="${1:-}"; shift || true
    case "$action" in
        enable)  _worker_redis_enable "$@" ;;
        disable) _worker_redis_disable "$@" ;;
        status)  _worker_redis_status "$@" ;;
        *) error "Usage: cipi worker redis enable|disable|status <app>"; exit 1 ;;
    esac
}

_worker_redis_libs() {
    declare -f _valkey_app_target >/dev/null 2>&1 || source "${CIPI_LIB}/valkey.sh"
    declare -f _env_set_key >/dev/null 2>&1 || source "${CIPI_LIB}/app.sh"
}

_worker_env_is_redis() {   # <app>
    _worker_redis_libs
    [[ "$(_valkey_env_get "$(_valkey_env_text "$1")" QUEUE_CONNECTION)" == "redis" ]]
}

# The queues the app's workers serve, less the ones on SQS: one per line.
_worker_queues() {   # <app>
    local app="$1" q
    while IFS= read -r q; do
        [[ -n "$q" && "$(_worker_queue_connection "$app" "$q")" != "sqs" ]] && echo "$q"
    done < <(sed -n "s/^\[program:${app}-worker-\(.*\)\]$/\1/p" "/etc/supervisor/conf.d/${app}.conf" 2>/dev/null || true)
    return 0
}

# "<queue> <connection>" of every worker whose command names one.
_worker_connections() {   # <app>
    awk -v a="[program:${1}-worker-" '
        /^\[program:/ { q = ""; if (index($0, a) == 1) { q = substr($0, length(a) + 1); sub(/\]$/, "", q) } }
        q != "" && /^command=.*artisan queue:work (database|redis|sqs)( |$)/ {
            c = $0; sub(/.*artisan queue:work /, "", c); sub(/ .*/, "", c); print q, c }
    ' "/etc/supervisor/conf.d/${1}.conf" 2>/dev/null || true
}

# Every worker of the file put on the connection its queue has now. Processes,
# tries and times stay as they are; a command that names no connection reads
# the .env and is left alone.
_worker_connections_write() {   # <app>
    local app="$1" conf="/etc/supervisor/conf.d/${1}.conf" q c want tmp list
    list=$(_worker_connections "$app")
    [[ -n "$list" ]] || return 0
    tmp=$(mktemp) || return 1
    while read -r q c; do
        want=$(_worker_queue_connection "$app" "$q")
        [[ "$c" != "$want" ]] || continue
        awk -v p="[program:${app}-worker-${q}]" -v c="$want" '
            /^\[program:/ { b = ($0 == p) }
            b && /^command=/ { sub(/artisan queue:work (database|redis|sqs)/, "artisan queue:work " c) }
            { print }' "$conf" > "$tmp" && [[ -s "$tmp" ]] || { rm -f "$tmp"; return 1; }
        # Into the file, not over it: it keeps its owner and mode.
        cat "$tmp" > "$conf"
    done <<< "$list"
    rm -f "$tmp"
    return 0
}

# Asks the app, as it is deployed, how many jobs wait on a connection — which
# is also whether that connection works: the client, the address, the
# password, the table. Its cached config is not read (APP_CONFIG_CACHE), so
# the answer is about the .env as it is now. Prints:
#   ok <n>      it answered, with n jobs in those queues
#   no <why>    it did not
#   none        no release to ask
_worker_queue_ask() {   # <app> <connection> <queue,queue>
    local app="$1" php out code
    php=$(app_get "$app" php)
    [[ "$php" =~ ^[0-9]\.[0-9]$ ]] || { echo none; return 0; }
    code='
        try {
            require "vendor/autoload.php";
            $app = require "bootstrap/app.php";
            $app->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap();
            $queue = $app->make("queue")->connection($argv[1]);
            $n = 0;
            foreach (explode(",", $argv[2]) as $name) { $n += (int) $queue->size($name); }
            echo "\nCIPI_QUEUE=ok ", $n, "\n";
        } catch (Throwable $e) {
            echo "\nCIPI_QUEUE=no ", substr(preg_replace("/[^\x20-\x5b\x5d-\x7e]+/", " ", $e->getMessage()), 0, 240), "\n";
        }'
    out=$(app_sh "$app" '
        cd "$1/current" 2>/dev/null && [[ -f artisan && -f vendor/autoload.php && -f bootstrap/app.php ]] || { echo "CIPI_QUEUE=none"; exit 0; }
        APP_CONFIG_CACHE=/nonexistent/config.php exec timeout 60 "/usr/bin/php$2" -r "$3" -- "$4" "$5"' \
        "/home/${app}" "$php" "$code" "$2" "$3" 2>/dev/null < /dev/null || true)
    out=$(sed -n 's/^CIPI_QUEUE=//p' <<< "$out" | tail -n 1)
    echo "${out:-no the app does not start: cipi app artisan ${app} about}"
}

# Both ways: what has to be true of the app.
_worker_redis_check() {   # <app> <enable|disable|status>
    local app="${1:-}"
    [[ -n "$app" ]] || { error "Usage: cipi worker redis ${2} <app>"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }
    if [[ "$(app_kind "$app")" != "laravel" ]]; then
        error "Only for Laravel apps on PHP: '${app}' has no queue:work workers of Cipi's"
        exit 1
    fi
    _worker_redis_libs
    [[ "$2" != "status" ]] || return 0
    if [[ "$(app_get "$app" horizon)" == "true" ]]; then
        error "'${app}' runs Horizon, which has its queues on Redis already. For queue:work workers: cipi worker horizon disable ${app}"
        exit 1
    fi
    if [[ "$(vault_read apps.json | jq -r --arg a "$app" '.[$a].aws.queues.attached // false')" == "true" ]]; then
        error "'${app}' has its queues on SQS. First: cipi aws queues ${app} off"
        exit 1
    fi
    [[ -n "$(_valkey_env_text "$app")" ]] || { error "/home/${app}/shared/.env not found or empty"; exit 1; }
}

_worker_redis_prefix() {   # <env text>
    local p; p=$(_valkey_env_get "$1" REDIS_PREFIX)
    printf '%s' "${p:-name:$(_valkey_env_get "$1" APP_NAME)}"
}

# An app on the shared Valkey whose jobs this one would run, and the other way
# round: Laravel keeps them under a prefix made of REDIS_PREFIX or APP_NAME,
# and a preview has the APP_NAME of its app.
_worker_redis_twin() {   # <app> <its .env>
    local app="$1" other text mine
    mine=$(_worker_redis_prefix "$2")
    while IFS= read -r other; do
        [[ -n "$other" && "$other" != "$app" ]] || continue
        text=$(_valkey_env_text "$other")
        [[ "$(_valkey_env_get "$text" QUEUE_CONNECTION)" == "redis" && "$(_worker_redis_prefix "$text")" == "$mine" ]] || continue
        echo "$other"; return 0
    done < <(valkey_shared_apps)
    return 0
}

# QUEUE_CONNECTION, the config cached from it, and the workers. The .env goes
# back to what it said when the config cannot be cached again: the app would
# go on sending its jobs to one place and the workers would read the other.
_worker_redis_move() {   # <app> <redis|database>
    local app="$1" to="$2" env="/home/${1}/shared/.env" was="" had=true php prog
    was=$(_env_read_key "$env" QUEUE_CONNECTION 2>/dev/null) || had=false
    _env_set_key "$env" QUEUE_CONNECTION "$to" || { error "Could not write ${env}"; exit 1; }
    app_as "$app" chmod 640 "$env" < /dev/null
    if _valkey_config_cached "$app"; then
        if ! _valkey_artisan "$app" config:cache; then
            if [[ "$had" == true ]]; then _env_set_key "$env" QUEUE_CONNECTION "$was"; else _env_unset_key "$env" QUEUE_CONNECTION; fi
            error "config:cache failed: the .env and the workers of '${app}' are as they were (cipi app artisan ${app} config:cache says why)"
            exit 1
        fi
        # OPcache may hold the config file that was there.
        php=$(app_get "$app" php)
        systemctl reload "php${php}-fpm" >/dev/null 2>&1 || true
    fi

    if [[ "$to" == redis ]]; then app_set "$app" queue_redis "true"; else app_unset "$app" queue_redis; fi
    _worker_connections_write "$app" || { error "Could not write the workers of '${app}' — run the command again"; exit 1; }
    if [[ "$to" == redis && -z "$(_worker_queues "$app")" ]]; then
        [[ -f "/etc/supervisor/conf.d/${app}.conf" ]] || echo "" > "/etc/supervisor/conf.d/${app}.conf"
        _create_supervisor_worker "$app" "$(app_get "$app" php)" "default"
    fi
    # `update` restarts the workers whose command changed, each after the job
    # it is on. Octane and Reverb keep the config they started with.
    reload_supervisor >/dev/null || warn "supervisorctl reread/update reported a problem — check: supervisorctl status"
    for prog in octane reverb; do
        grep -qF "[program:${app}-${prog}]" "/etc/supervisor/conf.d/${app}.conf" 2>/dev/null || continue
        supervisorctl restart "${app}-${prog}" >/dev/null 2>&1 || true
    done
    return 0
}

# Jobs that were waiting where no worker looks any more.
_worker_redis_left() {   # <app> <connection> <queue,queue>
    local app="$1" conn="$2" queues="$3" said n where
    said=$(_worker_queue_ask "$app" "$conn" "$queues")
    [[ "$said" =~ ^ok\ ([0-9]+)$ ]] || return 0
    n="${BASH_REMATCH[1]}"
    (( n > 0 )) || return 0
    where=$([[ "$conn" == redis ]] && echo "on Redis" || echo "in the database")
    warn "${n} job(s) queued before are still ${where}, and no worker reads them there now. To run them:"
    echo -e "    ${CYAN}cipi app artisan ${app} queue:work ${conn} --queue=${queues} --stop-when-empty${NC}"
    echo -e "    ${DIM}A delayed job waits for its time: run it again after that.${NC}"
}

_worker_redis_enable() {
    local app="${1:-}" env text target port="" pass="" twin said queues policy
    _worker_redis_check "$app" enable
    env="/home/${app}/shared/.env"
    text=$(_valkey_env_text "$app")
    if [[ "$(app_get "$app" queue_redis)" == "true" && "$(_valkey_env_get "$text" QUEUE_CONNECTION)" == "redis" \
          && -n "$(_worker_queues "$app")" && -z "$(_worker_connections "$app" | awk '$2 == "database"')" ]]; then
        info "The queues of '${app}' are on Redis already"
        _worker_redis_status "$app"
        return 0
    fi

    target=$(_valkey_app_target "$app" "$text")
    case "$target" in
        own)      port=$(valkey_instance_port "$app"); pass=$(valkey_instance_pass "$app") ;;
        shared|none)
            port="${VALKEY_SHARED_PORT}"; pass=$(valkey_shared_pass)
            [[ -n "$pass" ]] || { error "'${app}' has no Redis: its .env names none (REDIS_HOST, REDIS_PASSWORD) and this server has no Valkey of Cipi's"; exit 1; }
            twin=$(_worker_redis_twin "$app" "$text")
            if [[ -n "$twin" ]]; then
                error "'${app}' and '${twin}' are on the server's shared Valkey with the same key prefix (APP_NAME, REDIS_PREFIX): each would run the other's jobs"
                echo -e "  A Valkey of its own first: ${CYAN}cipi valkey isolate ${app} --no-copy${NC}"
                exit 1
            fi ;;
    esac
    if [[ -n "$port" && "$(_valkey_cli "$port" "$pass" PING 2>/dev/null || true)" != "PONG" ]]; then
        error "The Valkey of '${app}' does not answer on 127.0.0.1:${port}: nothing was changed"
        exit 1
    fi
    if [[ "$target" == none ]]; then
        _env_apply_group "$env" false "Valkey (Redis)" "REDIS_HOST=127.0.0.1" "REDIS_PORT=${port}" "REDIS_PASSWORD=${pass}" \
            || { error "Could not write ${env}"; exit 1; }
    fi

    queues=$(_worker_queues "$app" | paste -sd, -); queues="${queues:-default}"
    step "Trying Redis from '${app}'..."
    said=$(_worker_queue_ask "$app" redis "$queues")
    if [[ "$said" == no\ * ]]; then
        error "'${app}' cannot use Redis: ${said#no }"
        echo -e "  Its queues and workers are as they were."
        exit 1
    fi

    step "Moving the queues of '${app}' to Redis (each worker finishes the job it is on)..."
    _worker_redis_move "$app" redis
    log_action "WORKER REDIS ENABLE: $app queues=${queues}"
    success "The queues of '${app}' are on Redis — workers: ${queues//,/, }"
    [[ "$said" != none ]] || info "The workers start with the first deploy: cipi deploy ${app}"
    _worker_redis_left "$app" database "$queues"

    # A cache may be thrown away when the memory is full; a job may not.
    if [[ -n "$port" ]]; then
        policy=$(_valkey_cli "$port" "$pass" CONFIG GET maxmemory-policy 2>/dev/null | tail -n 1 | tr -d '\r' || true)
        if [[ "$policy" == allkeys-* && "$(_valkey_cli "$port" "$pass" CONFIG GET maxmemory 2>/dev/null | tail -n 1 | tr -d '\r' || true)" != 0 ]]; then
            warn "This Valkey drops keys when its memory is full (maxmemory-policy ${policy}): queued jobs too. For queues: noeviction, or a volatile-* policy"
        fi
    fi
    return 0
}

_worker_redis_disable() {
    local app="${1:-}" said queues
    _worker_redis_check "$app" disable
    if [[ "$(app_get "$app" queue_redis)" != "true" ]] && ! _worker_env_is_redis "$app" \
       && [[ -z "$(_worker_connections "$app" | awk '$2 == "redis"')" ]]; then
        info "The queues of '${app}' are not on Redis"
        return 0
    fi
    queues=$(_worker_queues "$app" | paste -sd, -); queues="${queues:-default}"
    said=$(_worker_queue_ask "$app" database "$queues")
    if [[ "$said" == no\ * ]]; then
        error "'${app}' cannot keep its queues in the database: ${said#no }"
        echo -e "  Its queues stay on Redis. No jobs table: php artisan make:queue-table (queue:table before Laravel 11), then deploy."
        exit 1
    fi
    step "Moving the queues of '${app}' to the database (each worker finishes the job it is on)..."
    _worker_redis_move "$app" database
    log_action "WORKER REDIS DISABLE: $app queues=${queues}"
    success "The queues of '${app}' are in the database — workers: ${queues//,/, }"
    _worker_redis_left "$app" redis "$queues"
    return 0
}

_worker_redis_status() {
    local app="${1:-}" text on env_says q c st target port="" pass="" said queues drift=false
    _worker_redis_check "$app" status
    text=$(_valkey_env_text "$app"); on=$(app_get "$app" queue_redis)
    env_says=$(_valkey_env_get "$text" QUEUE_CONNECTION)
    if [[ "$(app_get "$app" horizon)" == "true" ]]; then
        echo -e "  Queues: ${GREEN}Horizon${NC}, on Redis ${DIM}(cipi worker horizon status ${app})${NC}"
        return 0
    fi
    if [[ "$on" == "true" ]]; then echo -e "  Queues on Redis: ${GREEN}enabled${NC}"
    else echo -e "  Queues on Redis: ${DIM}disabled${NC}"; fi
    echo -e "  .env: ${CYAN}QUEUE_CONNECTION=${env_says:-(not set)}${NC}"
    while read -r q c; do
        [[ -n "$q" ]] || continue
        st=$(supervisorctl status "${app}-worker-${q}:*" 2>/dev/null | awk 'NR == 1 { print $2 }' || true)
        echo -e "  Worker ${q}: ${CYAN}${c}${NC}, ${st:-UNKNOWN}"
        [[ "$c" == sqs || "$c" == "$env_says" ]] || drift=true
    done < <(_worker_connections "$app")

    if [[ "$on" == "true" || "$env_says" == "redis" ]]; then
        target=$(_valkey_app_target "$app" "$text")
        case "$target" in
            own)    port=$(valkey_instance_port "$app"); pass=$(valkey_instance_pass "$app") ;;
            shared) port="${VALKEY_SHARED_PORT}"; pass=$(valkey_shared_pass) ;;
        esac
        if [[ -z "$port" ]]; then
            echo -e "  Valkey: ${CYAN}$([[ "$target" == external ]] && echo "elsewhere ($(_valkey_env_get "$text" REDIS_HOST))" || echo "none in the .env")${NC}"
        elif [[ "$(_valkey_cli "$port" "$pass" PING 2>/dev/null || true)" == "PONG" ]]; then
            echo -e "  Valkey: ${CYAN}${target}, 127.0.0.1:${port}${NC}"
        else
            warn "The Valkey of '${app}' (${target}) does not answer on 127.0.0.1:${port}"
        fi
        queues=$(_worker_queues "$app" | paste -sd, -)
        said=$(_worker_queue_ask "$app" redis "${queues:-default}")
        case "$said" in
            ok\ *) echo -e "  Waiting on Redis: ${CYAN}${said#ok }${NC} job(s)" ;;
            no\ *) warn "'${app}' cannot use Redis: ${said#no }" ;;
        esac
    fi

    if [[ "$on" == "true" && ( "$env_says" != "redis" || "$drift" == true ) && "$env_says" != "sqs" ]]; then
        warn "The .env and the workers do not say the same. Repair: cipi worker redis enable ${app}"
    elif [[ "$on" != "true" && "$env_says" == "redis" ]]; then
        warn "The .env sends the jobs to Redis and Cipi writes the workers for the database. Repair: cipi worker redis enable ${app}"
    elif [[ "$drift" == true ]]; then
        warn "The .env and the workers do not say the same. Repair: cipi worker redis disable ${app}"
    fi
    return 0
}

_worker_add() {
    local app="${1:-}"; shift||true
    [[ -z "$app" ]] && { error "Usage: cipi worker add <app> [--queue=Q] [--processes=N]"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }
    # A worker is `php artisan queue:work` in ~/current: Laravel's. On a
    # custom, Node, WordPress or Symfony app it was written all the same, and
    # Supervisor restarted a command that could not start until it gave up.
    # A Symfony app has Messenger: the worker is `messenger:consume` of a
    # transport, which --queue names.
    if [[ "$(app_framework "$app")" == "symfony" ]]; then
        _worker_add_messenger "$app" "$@"
        return $?
    fi
    if [[ "$(app_get "$app" custom)" == "true" ]]; then
        if [[ "$(app_get "$app" node_framework)" == "laravel-rust" ]]; then
            error "'${app}' is a Laravel Rust app: its worker is the app's own binary — cipi app edit ${app} --queue=on"
        elif [[ "$(app_get "$app" node_framework)" == "laravel-go" ]]; then
            error "'${app}' is a Laravel Go app: its worker is the app's own binary — cipi app edit ${app} --queue=on"
        else
            error "Queue workers are for Laravel and Symfony apps: '${app}' has no artisan and no bin/console"
        fi
        exit 1
    fi
    if [[ "$(app_get "$app" horizon)" == "true" ]]; then
        error "Horizon is enabled for '${app}'. Disable it first: cipi worker horizon disable ${app}"
        exit 1
    fi
    parse_args "$@"
    local queue="${ARG_queue:-}" procs="${ARG_processes:-1}" tries="${ARG_tries:-3}" timeout="${ARG_timeout:-3600}"
    [[ -z "$queue" ]] && read_input "Queue name" "" queue
    [[ -z "$queue" ]] && { error "Queue name required"; exit 1; }
    grep -q "\[program:${app}-worker-${queue}\]" "/etc/supervisor/conf.d/${app}.conf" 2>/dev/null && \
        { error "Worker '${queue}' already exists"; exit 1; }
    local v; v=$(app_get "$app" php)
    _create_supervisor_worker "$app" "$v" "$queue" "$procs" "$tries" "$timeout"
    reload_supervisor
    supervisorctl start "${app}-worker-${queue}:*" 2>/dev/null
    log_action "WORKER ADD: $app queue=$queue procs=$procs"
    cipi_notify \
        "Cipi worker added: ${app} (${queue}) on $(hostname)" \
        "A queue worker was added.\n\nServer: $(hostname)\nApp: ${app}\nQueue: ${queue}\nProcesses: ${procs}\nTime: $(notify_now)" \
        worker_add
    success "Worker '${queue}' added (${procs} processes)"
}

# Symfony Messenger: one worker for one transport of config/packages/messenger.yaml
# (async, by Symfony's own recipe). The Scheduler component is a transport
# too — scheduler_default — so `cipi worker add <app> --queue=scheduler_default`
# is what runs a Symfony schedule.
_worker_valid_transport() { [[ "${1:-}" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,62}$ ]]; }
_worker_add_messenger() {
    local app="$1"; shift || true
    parse_args "$@"
    local transport="${ARG_queue:-${ARG_transport:-}}" procs="${ARG_processes:-1}" timeout="${ARG_timeout:-3600}" memory="${ARG_memory:-256M}"
    [[ -z "$transport" ]] && read_input "Transport name" "async" transport
    _worker_valid_transport "$transport" \
        || { error "Invalid transport '${transport}': a name of framework.messenger.transports, e.g. async"; exit 1; }
    [[ "$procs" =~ ^[0-9]{1,2}$ && "$procs" -ge 1 ]] || { error "--processes must be a number from 1 to 99"; exit 1; }
    [[ "$timeout" =~ ^[0-9]{2,6}$ ]] || { error "--timeout is a number of seconds (the worker leaves after it, and starts again)"; exit 1; }
    [[ "$memory" =~ ^[0-9]{2,5}[MG]$ ]] || { error "--memory is a size such as 256M or 1G"; exit 1; }
    local conf="/etc/supervisor/conf.d/${app}.conf" v
    grep -q "\[program:${app}-worker-${transport}\]" "$conf" 2>/dev/null \
        && { error "Worker '${transport}' already exists"; exit 1; }
    [[ -f "$conf" ]] || echo "" > "$conf"
    v=$(app_get "$app" php)
    _create_supervisor_messenger_worker "$app" "$v" "$transport" "$procs" "$timeout" "$memory"
    reload_supervisor || true
    supervisorctl start "${app}-worker-${transport}:*" >/dev/null 2>&1 || true
    log_action "WORKER ADD: $app transport=$transport procs=$procs"
    cipi_notify \
        "Cipi worker added: ${app} (${transport}) on $(hostname)" \
        "A Messenger worker was added.\n\nServer: $(hostname)\nApp: ${app}\nTransport: ${transport}\nProcesses: ${procs}\nTime: $(notify_now)" \
        worker_add
    success "Worker '${transport}' added (${procs} process$([[ "$procs" == 1 ]] || echo es): messenger:consume ${transport})"
    if [[ ! -e "/home/${app}/current/bin/console" ]]; then
        info "It starts with the first deploy: cipi deploy ${app}"
    elif [[ ! -d "/home/${app}/current/vendor/symfony/messenger" ]]; then
        warn "symfony/messenger is not in this release: the worker cannot start until it is (composer require symfony/messenger)"
    fi
}

_worker_list() {
    local app="${1:-}"; [[ -z "$app" ]] && { error "Usage: cipi worker list <app>"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }
    local conf="/etc/supervisor/conf.d/${app}.conf"
    [[ ! -f "$conf" ]] && { info "No workers"; _worker_stray_note "$app"; return 0; }
    echo -e "\n${BOLD}Workers for '${app}'${NC}"
    if [[ "$(app_get "$app" horizon)" == "true" ]]; then
        echo -e "  ${CYAN}Mode: Horizon${NC}"
    elif [[ "$(app_get "$app" queue_redis)" == "true" ]]; then
        echo -e "  ${CYAN}Queues on Redis${NC}"
    fi
    tbl_start
    tbl_head "PROGRAM" "QUEUE" "PROCS" "STATUS"
    local prog q np st c
    while read -r prog; do
        [[ -n "$prog" ]] || continue
        if [[ "$prog" == "${app}-horizon" ]]; then
            q="horizon"
        elif [[ "$prog" == "${app}-octane" ]]; then
            q="octane"
        elif [[ "$prog" == "${app}-reverb" ]]; then
            q="reverb"
        else
            q=$(echo "$prog"|sed "s/${app}-worker-//")
        fi
        np=$(grep -A20 "\[program:${prog}\]" "$conf"|grep numprocs|head -1|cut -d= -f2)
        st=$(supervisorctl status "${prog}:*" 2>/dev/null|head -1|awk '{print $2}'||echo "?")
        [[ -z "$st" || "$st" == "?" ]] && st=$(supervisorctl status "${prog}" 2>/dev/null|awk '{print $2}'||echo "?")
        c="${GREEN}"; [[ "$st" != "RUNNING" ]] && c="${RED}"
        tbl_row "$prog" "$q" "${np:-1}" "${c}${st}${NC}"
    done < <(grep "^\[program:" "$conf" | sed 's/\[program://;s/\]//')
    tbl_print
    echo ""
    _worker_stray_note "$app"
}

# What Supervisor runs for the app from a file that is not Cipi's
# (supervisor_stray_programs, common.sh): not in the table above, because no
# command here starts, stops or restarts it — and no deploy does.
_worker_stray_note() {   # <app>
    local app="$1" prog file user cmd
    while IFS=$'\t' read -r prog file user cmd; do
        [[ -n "$prog" ]] || continue
        warn "Not Cipi's: Supervisor also runs '${prog}' for this app, as ${user}, from ${file}"
        echo -e "    ${DIM}${cmd}${NC}"
        if [[ "$user" != "$app" ]]; then
            echo -e "    No deploy restarts it, and what it writes in the app is ${user}'s. To be rid of it: ${CYAN}$(supervisor_stray_remove_cmd "$prog" "$file")${NC}"
        else
            echo -e "    No deploy restarts it: it keeps running the release it was started on."
        fi
    done < <(supervisor_stray_programs "$app")
    return 0
}

_worker_remove() {
    local app="${1:-}"; shift||true
    [[ -z "$app" ]] && { error "Usage: cipi worker remove <app> <queue>"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }
    if [[ "$(app_get "$app" horizon)" == "true" ]]; then
        error "Horizon is enabled. Use: cipi worker horizon disable ${app}"
        exit 1
    fi
    parse_args "$@"
    local queue="${ARG_queue:-${1:-}}"
    [[ -z "$queue" ]] && { error "Queue name required"; exit 1; }
    [[ "$queue" == "default" ]] && confirm "Remove default worker?" || { [[ "$queue" == "default" ]] && return; }
    supervisorctl stop "${app}-worker-${queue}:*" 2>/dev/null||true
    _supervisor_remove_program "$app" "${app}-worker-${queue}"
    reload_supervisor
    log_action "WORKER REMOVE: $app queue=$queue"
    cipi_notify \
        "Cipi worker removed: ${app} (${queue}) on $(hostname)" \
        "A queue worker was removed.\n\nServer: $(hostname)\nApp: ${app}\nQueue: ${queue}\nTime: $(notify_now)" \
        worker_remove
    success "Worker '${queue}' removed"
}

_worker_stop() {
    local app="${1:-}"; [[ -z "$app" ]] && { error "Usage: cipi worker stop <app>"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }
    if [[ "$(app_get "$app" horizon)" == "true" ]]; then
        supervisorctl stop "${app}-horizon" 2>/dev/null||true
    else
        supervisorctl stop "${app}-worker-*" 2>/dev/null||true
    fi
    success "Workers stopped for '${app}'"
}

_worker_restart() {
    local app="${1:-}"; [[ -z "$app" ]] && { error "Usage: cipi worker restart <app>"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }
    if [[ "$(app_get "$app" horizon)" == "true" ]]; then
        supervisorctl restart "${app}-horizon" 2>/dev/null||true
    else
        supervisorctl restart "${app}-worker-*" 2>/dev/null||true
    fi
    success "Workers restarted for '${app}'"
}

_worker_edit() {
    local app="${1:-}"; shift||true
    [[ -z "$app" ]] && { error "Usage: cipi worker edit <app> --queue=Q --processes=N"; exit 1; }
    app_exists "$app" || { error "Not found"; exit 1; }
    parse_args "$@"
    local queue="${ARG_queue:-}" procs="${ARG_processes:-}"
    [[ -z "$queue" ]] && { error "Need --queue"; exit 1; }
    local conf="/etc/supervisor/conf.d/${app}.conf"
    grep -q "\[program:${app}-worker-${queue}\]" "$conf" 2>/dev/null || { error "Worker '${queue}' not found"; exit 1; }
    if [[ -n "$procs" ]]; then
        local tmp; tmp=$(mktemp)
        awk -v p="[program:${app}-worker-${queue}]" -v n="numprocs=${procs}" \
            '$0==p{b=1}/^\[program:/&&$0!=p{b=0} b&&/^numprocs=/{$0=n}{print}' "$conf">"$tmp"
        mv "$tmp" "$conf"; reload_supervisor
        supervisorctl restart "${app}-worker-${queue}:*" 2>/dev/null
        success "Worker '${queue}' → ${procs} processes"
    fi
}
